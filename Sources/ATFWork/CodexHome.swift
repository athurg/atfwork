import Foundation

struct CodexHome {
    let directory: URL

    func configure(_ environment: inout [String: String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let loginDirectory = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? fm.homeDirectoryForCurrentUser.appending(path: ".codex")
        let auth = loginDirectory.appending(path: "auth.json")
        let link = directory.appending(path: "auth.json")
        if fm.fileExists(atPath: auth.path), !fm.fileExists(atPath: link.path) {
            do { try fm.createSymbolicLink(at: link, withDestinationURL: auth) }
            catch CocoaError.fileWriteFileExists { /* Another launch prepared it. */ }
        }
        environment["CODEX_HOME"] = directory.path
        environment["CODEX_SQLITE_HOME"] = directory.path
    }
}
