import AppKit
import Darwin

enum Edition {
    static let developmentID = "local.atfwork.mac.dev"
    static let current = Bundle.main.bundleIdentifier ?? developmentID

    static func directoryName(for identifier: String) -> String {
        identifier == developmentID ? "ATFWork Dev" : "ATFWork"
    }

    static let name = current == developmentID ? "ATFWorkDev" : "ATFWork"
    static let directory = URL.applicationSupportDirectory.appending(path: directoryName(for: current))
}

// Keep this descriptor open for the lifetime of the app. The kernel releases
// the lock on exit, including crashes. Codex children must never inherit it.
final class InstanceLock {
    private let descriptor: Int32

    init?(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: "instance.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            let code = errno
            if code == EWOULDBLOCK { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        descriptor = fd
    }

    deinit { close(descriptor) }

    @MainActor static func acquire() -> InstanceLock {
        do {
            if let lock = try InstanceLock(directory: Edition.directory) { return lock }
            let pid = ProcessInfo.processInfo.processIdentifier
            if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: Edition.current)
                .first(where: { $0.processIdentifier != pid }) {
                existing.activate(options: [.activateAllWindows])
            }
            exit(EXIT_SUCCESS)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法锁定会话目录，已停止启动 " + Edition.name
            alert.runModal()
            exit(EXIT_FAILURE)
        }
    }
}
