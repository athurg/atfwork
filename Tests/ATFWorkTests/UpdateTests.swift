import UpdateCore
import Foundation
import Testing
@testable import ATFWork

private let installed = AppRelease(tag: "1.0.0", commit: "b")
private let stable = AppRelease(tag: "v1.10.0", commit: "d")
private let preview = AppRelease(tag: "main-latest", commit: "e")

// Letter order models successive commits on main.
private func update(_ releases: [AppRelease], from local: AppRelease = installed,
                    previews: Bool = true) async throws -> AppRelease? {
    try await AppRelease.choose(releases, installed: local, includePreview: previews, ahead: <)
}

@Test func stableOnlyUsesNumericVersions() async throws {
    let older = AppRelease(tag: "v1.9.9", commit: "c")
    let beta = AppRelease(tag: "v2.0.0-beta", commit: "f")
    #expect(try await update([stable, preview, older, beta], previews: false) == stable)
    #expect(try await update([preview, beta], previews: false) == nil)
    #expect(try await update([AppRelease(tag: "v1.0.0", commit: "c")], previews: false) == nil)
}

@Test func previewMustLeadBothStableAndInstalled() async throws {
    #expect(try await update([stable, preview]) == preview)
    #expect(try await update([stable, AppRelease(tag: "main-latest", commit: "c")]) == stable)
    #expect(try await update([stable, AppRelease(tag: "main-latest", commit: "d")]) == stable)
    let currentPreview = AppRelease(tag: "1.0.0", commit: "e")
    #expect(try await update([stable, preview], from: currentPreview) == nil)
    #expect(try await update([stable], from: currentPreview, previews: false) == nil)
    #expect(try await update([preview], from: AppRelease(tag: "1.0.0", commit: "f")) == nil)
}

@Test func sameCommitDoesNotTriggerRepeatedPreview() async throws {
    let releases = [AppRelease(tag: "v1.0.0", commit: "b"), AppRelease(tag: "main-latest", commit: "b")]
    let result = try await AppRelease.choose(releases, installed: installed, includePreview: true) { _, _ in
        Issue.record("Identical commits should not require a comparison")
        return true
    }
    #expect(result == nil)
    #expect(try await update([stable], from: AppRelease(tag: "1.0.0", commit: "d")) == stable)
}

@Test func onlyPublishedReleasesWithReadyPackagesQualify() {
    let sha = String(repeating: "a", count: 40)
    func release(digest: String? = "sha256:" + String(repeating: "b", count: 64),
                 commit: String = String(repeating: "a", count: 40), tag: String = "v1.2.0", draft: Bool = false, prerelease: Bool = false,
                 name: String = "ATFWork.zip", state: String = "uploaded") -> AppRelease? {
        GitHubUpdates.Release(tagName: tag, draft: draft, prerelease: prerelease,
                              body: "Notes\r\nCommit: \(commit)\r\n", assets: [.init(name: name, state: state, digest: digest)]).candidate
    }
    #expect(release()?.commit == sha)
    #expect(release(digest: nil) == nil)
    #expect(release(digest: "sha256:abc") == nil)
    #expect(release(commit: "") == nil)
    #expect(release(commit: "abc123") == nil)
    #expect(release(draft: true) == nil)
    #expect(release(prerelease: true) == nil)
    #expect(release(tag: "main-latest", prerelease: true)?.preview == true)
    #expect(release(name: "Other.zip") == nil)
    #expect(release(state: "starter") == nil)
}

@Test func updateRejectsModifiedPackage() throws {
    let zip = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: zip) }
    let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    try Data("abc".utf8).write(to: zip)
    try UpdateInstaller.verifyDigest(of: zip, expected: digest)
    try Data("abcd".utf8).write(to: zip)
    #expect(throws: (any Error).self) { try UpdateInstaller.verifyDigest(of: zip, expected: digest) }
}

@Test(arguments: ["ready", "earlyExit", "failure", "crash", "wrongToken", "rebuild", "replaced", "timeout", "missing"])
func updateExchangeAndRestart(scenario: String) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "Update test " + UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let target = root.appending(path: "ATFWorkDev.app")
    let token = UUID()
    let stage = root.appending(path: ".atfwork-update-" + token.uuidString)
    let staged = stage.appending(path: "ATFWork.app")
    let binary = "Contents/MacOS/ATFWork"
    let plist = "Contents/Info.plist"
    func create(_ app: URL, _ version: String) throws {
        let executable = app.appending(path: binary)
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(version.utf8).write(to: app.appending(path: plist))
        let script = """
        #!/bin/zsh -f
        case \(scenario) in
          ready) printf '%s' "$2"; /bin/sleep 1 ;;
          earlyExit) printf '%s' "$2" ;;
          wrongToken) printf 'other' ;;
          timeout) /bin/sleep 1 ;;
          *) exit 1 ;;
        esac
        """
        try Data(script.utf8).write(to: executable)
        if scenario != "failure" {
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
    }
    try create(target, "old")
    try create(staged, "new")
    try files.createDirectory(at: stage.appending(path: "ready"), withIntermediateDirectories: false)
    let original = try AppIdentity(target)
    let data = try JSONEncoder().encode(UpdatePlan(target: target, token: token, expected: original))
    let plan = try JSONDecoder().decode(UpdatePlan.self, from: data)
    if scenario == "missing" { try files.removeItem(at: staged) }
    #expect(throws: (any Error).self) {
        try UpdatePlan(target: target, token: token, expected: AppIdentity(staged))
    }
    let result = plan.perform {
        #expect((try? Data(contentsOf: target.appending(path: plist))) == Data("new".utf8))
        do {
            if scenario == "rebuild" {
                try Data("later".utf8).write(to: target.appending(path: binary), options: .atomic)
                return .exited
            }
            if scenario == "replaced" {
                try files.moveItem(at: target, to: root.appending(path: "moved.app"))
                try create(target, "later")
                return .exited
            }
        } catch { Issue.record(error) }
        return plan.launchUpdatedApp(timeout: scenario == "timeout" ? 0.2 : 3)
    }
    func version(_ app: URL) throws -> String {
        try String(contentsOf: app.appending(path: plist), encoding: .utf8)
    }
    switch scenario {
    case "missing":
        #expect(result == .conflict)
        #expect(try version(target) == "old")
    case "replaced", "rebuild", "timeout":
        #expect(result == (scenario == "timeout" ? .unconfirmed : .conflict))
        #expect(try version(staged) == "old")
        #expect(try version(target) == (scenario == "replaced" ? "later" : "new"))
        if scenario == "rebuild" {
            #expect(try Data(contentsOf: target.appending(path: binary)) == Data("later".utf8))
        }
    default:
        #expect(result == (scenario == "ready" ? .installed : .restored))
        #expect(try version(target) == (scenario == "ready" ? "new" : "old"))
        #expect(!files.fileExists(atPath: stage.path))
    }
}

@MainActor @Test func updateRequiresSavedChats() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let store = Store(file: file, binary: nil)
    store.pending.text = "unsent"
    #expect(!store.prepareForUpdate())
    store.pending.text = ""
    #expect(store.prepareForUpdate())
    #expect(FileManager.default.fileExists(atPath: file.path))
    let blocked = Store(file: file.appending(path: "unwritable"), binary: nil)
    #expect(!blocked.prepareForUpdate())
}
