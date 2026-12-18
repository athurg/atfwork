import Foundation
import CryptoKit
import Darwin
import UpdateCore
import AppKit

enum UpdateInstaller {
    private enum Failure: LocalizedError {
        case package, location, save
        var errorDescription: String? {
            switch self {
            case .package: "安装包下载或校验失败，请重新检查更新。"
            case .location: "无法写入应用所在目录，请将应用移到个人「应用程序」目录后重试。"
            case .save: "会话未能保存或仍有新建会话草稿，已停止更新。"
            }
        }
    }

    static func install(_ release: AppRelease, at target: URL, store: Store) async throws {
        let files = FileManager.default
        let parent = target.deletingLastPathComponent()
        guard target.pathExtension == "app", files.isWritableFile(atPath: parent.path),
              ["local.atfwork.mac", Edition.developmentID].contains(Edition.current)
        else { throw Failure.location }
        guard release.installable, let digest = release.digest,
              let url = URL(string: "https://github.com/athurg/atfwork/releases/download/\(release.tag)/ATFWork.zip")
        else { throw Failure.package }

        let original = try AppIdentity(target)
        let (zip, response) = try await URLSession.shared.download(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        defer { try? files.removeItem(at: zip) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.package }
        try verifyDigest(of: zip, expected: digest)
        try Task.checkCancellation()

        // Stage on the same volume so the bundle exchange is atomic.
        let token = UUID()
        let stage = parent.appending(path: ".atfwork-update-" + token.uuidString)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var handedOff = false
        defer { if !handedOff { try? files.removeItem(at: stage) } }
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, stage.path])
        let app = stage.appending(path: "ATFWork.app")
        try verify(app)
        let plist = app.appending(path: "Contents/Info.plist")
        guard var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "local.atfwork.mac",
              info["CFBundleExecutable"] as? String == "ATFWork",
              info["ATFWorkRevision"] as? String == release.commit,
              let version = info["CFBundleShortVersionString"] as? String,
              AppRelease.version(version) != nil,
              release.preview || AppRelease.version(version) == AppRelease.version(release.tag)
        else { throw Failure.package }

        // Both GitHub channels ship the standard bundle. Preserve local dev isolation.
        if Edition.current == Edition.developmentID {
            info["CFBundleIdentifier"] = Edition.current
            info["CFBundleName"] = Edition.name
            info["CFBundleDisplayName"] = Edition.name
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
            let icon = "Contents/Resources/ATFWork.icns"
            try Data(contentsOf: target.appending(path: icon)).write(to: app.appending(path: icon))
            try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
            try verify(app)
        }

        let helper = "Contents/Helpers/UpdateHelper"
        guard files.isExecutableFile(atPath: app.appending(path: helper).path) else { throw Failure.package }
        let plan = try UpdatePlan(target: target, token: token, expected: original)
        let payload = try JSONEncoder().encode(plan).base64EncodedString()
        try await MainActor.run {
            try Task.checkCancellation()
            guard store.prepareForUpdate() else { throw Failure.save }
            let process = Process()
            process.executableURL = target.appending(path: helper)
            process.currentDirectoryURL = parent
            process.arguments = [String(getpid()), payload]
            try process.run()
        }
        handedOff = true
    }

    static func verifyDigest(of zip: URL, expected digest: String) throws {
        let hash = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
        guard "sha256:" + hash.map({ String(format: "%02x", $0) }).joined() == digest.lowercased() else { throw Failure.package }
    }

    @MainActor static func confirmStartup() {
        let args = CommandLine.arguments
        guard args.count >= 3, args[1] == "--atfwork-update",
              let token = UUID(uuidString: args[2]) else { return }
        // The helper may already have timed out. A closed pipe must not kill the app.
        guard fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1) == 0 else { return }
        try? FileHandle.standardOutput.write(contentsOf: Data(token.uuidString.utf8))
        if let sink = FileHandle(forWritingAtPath: "/dev/null") {
            dup2(sink.fileDescriptor, STDOUT_FILENO)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func verify(_ app: URL) throws {
        try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", app.path])
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.package }
    }
}
