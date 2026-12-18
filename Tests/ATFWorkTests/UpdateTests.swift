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
    func release(tag: String = "v1.2.0", draft: Bool = false, prerelease: Bool = false,
                 name: String = "ATFWork.zip", state: String = "uploaded") -> AppRelease? {
        GitHubUpdates.Release(tagName: tag, draft: draft, prerelease: prerelease,
                              body: "Notes\r\nCommit: abc123\r\n", assets: [.init(name: name, state: state)]).candidate
    }
    #expect(release()?.commit == "abc123")
    #expect(release(draft: true) == nil)
    #expect(release(prerelease: true) == nil)
    #expect(release(tag: "main-latest", prerelease: true)?.preview == true)
    #expect(release(name: "Other.zip") == nil)
    #expect(release(state: "starter") == nil)
}
