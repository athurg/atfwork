import Foundation

enum Worktree {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func create(in directory: String, under parent: URL) throws -> String {
        func git(_ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", directory] + arguments
            process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            process.standardInput = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            var result = String(decoding: data, as: UTF8.self)
            if result.last == "\n" { result.removeLast() }
            guard process.terminationStatus == 0 else { throw Failure(result) }
            return result
        }

        guard try git(["rev-parse", "--is-inside-work-tree"]) == "true" else {
            throw Failure("请选择 Git 工作目录。")
        }
        let prefix = try git(["rev-parse", "--show-prefix"])
        let commit = try git(["rev-parse", "--verify", "HEAD^{commit}"])
        if !prefix.isEmpty {
            guard try git(["cat-file", "-t", commit + ":" + prefix.dropLast()]) == "tree" else {
                throw Failure("当前提交中没有所选子目录。")
            }
        }
        let name = String(UUID().uuidString.lowercased().prefix(12))
        let root = parent.appending(path: name)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        _ = try git(["worktree", "add", "-b", "atfwork/" + name, root.path, commit])
        let path = root.appending(path: prefix).path
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), folder.boolValue else {
            throw Failure("新工作树中缺少所选目录。已保留工作树：\(root.path)")
        }
        return path
    }
}
