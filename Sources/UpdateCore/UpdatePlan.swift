import Foundation
import Darwin

// A local build can replace the executable without replacing the bundle.
public struct AppIdentity: Codable, Equatable, Sendable {
    let device: dev_t
    let bundle, executable, plist: ino_t

    public init(_ app: URL) throws {
        func info(_ url: URL, _ kind: mode_t) throws -> stat {
            var value = stat()
            guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == kind else {
                throw CocoaError(.fileReadUnknown)
            }
            return value
        }
        let directory = try info(app, S_IFDIR)
        device = directory.st_dev
        bundle = directory.st_ino
        executable = try info(app.appending(path: "Contents/MacOS/ATFWork"), S_IFREG).st_ino
        plist = try info(app.appending(path: "Contents/Info.plist"), S_IFREG).st_ino
    }
}

public struct UpdatePlan: Codable, Sendable {
    public let target: URL
    public let token: UUID
    private let original, replacement: AppIdentity
    public var stage: URL { target.deletingLastPathComponent().appending(path: ".atfwork-update-" + token.uuidString) }
    var backup: URL { stage.appending(path: "ATFWork.app") }

    public init(target: URL, token: UUID, expected: AppIdentity) throws {
        self.target = target
        self.token = token
        original = try AppIdentity(target)
        guard original == expected else { throw CocoaError(.fileWriteFileExists) }
        replacement = try AppIdentity(target.deletingLastPathComponent()
            .appending(path: ".atfwork-update-" + token.uuidString + "/ATFWork.app"))
    }

    public enum Outcome: Equatable { case installed, restored, conflict, unconfirmed }
    public enum Startup { case ready, exited, unknown }

    private func matches(_ current: AppIdentity, _ other: AppIdentity) -> Bool {
        (try? AppIdentity(target)) == current && (try? AppIdentity(backup)) == other
    }

    private func swap(_ current: AppIdentity, _ other: AppIdentity) -> Bool {
        guard matches(current, other),
              renamex_np(target.path, backup.path, UInt32(RENAME_SWAP)) == 0 else { return false }
        // Never clean up if a concurrent replacement raced the exchange.
        return matches(other, current)
    }

    public func perform(launch: () -> Startup) -> Outcome {
        guard swap(original, replacement) else { return .conflict }
        let result = launch()
        guard matches(replacement, original) else { return .conflict }
        switch result {
        case .unknown: return .unconfirmed
        case .ready:
            try? FileManager.default.removeItem(at: stage)
            return .installed
        case .exited:
            guard swap(replacement, original) else { return .conflict }
            try? FileManager.default.removeItem(at: stage)
            return .restored
        }
    }

    // A private pipe ties the acknowledgement to this launch. No state from
    // the downloaded archive or a previous process can signal success.
    public func launchUpdatedApp(timeout: TimeInterval = 60) -> Startup {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = target.appending(path: "Contents/MacOS/ATFWork")
        process.arguments = ["--atfwork-update", token.uuidString]
        process.standardOutput = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return .exited }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let expected = Data(token.uuidString.utf8)
        var received = Data()
        var descriptor = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while ProcessInfo.processInfo.systemUptime < deadline {
            if poll(&descriptor, 1, 100) > 0 {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                received.append(chunk)
                if received == expected {
                    // Allow an immediate crash in initial view setup to surface.
                    Thread.sleep(forTimeInterval: 0.5)
                    return process.isRunning ? .ready : .exited
                }
                if !expected.starts(with: received) { break }
            } else if !process.isRunning { break }
        }
        // Never roll back under a live process, even if the handshake failed.
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        return process.isRunning ? .unknown : .exited
    }
}
