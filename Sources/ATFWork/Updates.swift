import SwiftUI

struct AppRelease: Decodable, Equatable {
    let tag: String
    let commit: String
    var preview: Bool { tag == "main-latest" }
    var label: String { preview ? "开发版 · \(commit.prefix(7))" : "正式版 \(tag)" }
    var url: URL { URL(string: "https://github.com/athurg/atfwork/releases/tag/\(tag)")! }

    static func version(_ tag: String) -> [Int]? {
        let text = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ part in
            guard let n = Int(part) else { return false }
            return n >= 0 && String(n) == part
        }) else { return nil }
        return parts.compactMap { Int($0) }
    }

    static func choose(_ releases: [Self], installed: Self, includePreview: Bool,
                       ahead: (String, String) throws -> Bool) throws -> Self? {
        guard let local = version(installed.tag) else { throw UpdateError.invalid }
        let stable = releases.compactMap { release -> (Self, [Int])? in
            version(release.tag).map { (release, $0) }
        }.max { $0.1.lexicographicallyPrecedes($1.1) }
        if let (_, number) = stable, number.lexicographicallyPrecedes(local) { return nil }
        var candidate: Self?
        if let (release, number) = stable, local.lexicographicallyPrecedes(number) {
            candidate = release
        }
        // The rolling release keeps its original publication date. Compare Git history instead.
        if includePreview, let preview = releases.first(where: { $0.preview }),
           preview.commit != installed.commit, preview.commit != stable?.0.commit,
           !installed.commit.isEmpty {
            let base = stable?.0.commit ?? installed.commit
            if try base == installed.commit || ahead(base, preview.commit),
               try ahead(installed.commit, preview.commit) {
                return preview
            }
        }
        guard let candidate else { return nil }
        if installed.commit == candidate.commit || installed.commit.isEmpty { return candidate }
        return try ahead(installed.commit, candidate.commit) ? candidate : nil
    }
}

enum UpdateError: LocalizedError {
    case missingCLI, unavailable, invalid
    var errorDescription: String? {
        switch self {
        case .missingCLI: "请安装 GitHub CLI，并通过 gh auth login 登录有仓库访问权限的账号。"
        case .unavailable: "无法访问 GitHub。请检查网络、gh auth status 和 athurg/atfwork 仓库权限。"
        case .invalid: "无法识别版本或提交信息。"
        }
    }
}

enum GitHubUpdates {
    static func query(_ endpoint: String, filter: String, paginate: Bool = false) throws -> String {
        let paths = Codex.path.split(separator: ":").map { "\($0)/gh" }
        guard let gh = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw UpdateError.missingCLI
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh)
        process.arguments = ["api", "--hostname", "github.com", "repos/athurg/atfwork/" + endpoint,
                             "--jq", filter] + (paginate ? ["--paginate"] : [])
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
            if process.isRunning { process.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.unavailable }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func check(installed: AppRelease, includePreview: Bool) throws -> AppRelease? {
        let rows = try query("releases?per_page=100", filter: #"""
        .[] | select(.draft == false and (.prerelease == false or .tag_name == "main-latest"))
        | select(any(.assets[]; .name == "ATFWork.zip" and .state == "uploaded"))
        | {tag: .tag_name, commit: ((.body // "") | split("\n") | map(select(startswith("Commit: "))) | first // "" | ltrimstr("Commit: "))}
        """#, paginate: true)
        let releases = try rows.split(separator: "\n").map {
            try JSONDecoder().decode(AppRelease.self, from: Data($0.utf8))
        }
        guard !releases.isEmpty else { throw UpdateError.invalid }
        return try AppRelease.choose(releases, installed: installed, includePreview: includePreview) { base, head in
            guard [base, head].allSatisfy({ $0.count == 40 && $0.allSatisfy(\.isHexDigit) }) else {
                throw UpdateError.invalid
            }
            let status = try query("compare/\(base)...\(head)?per_page=1", filter: ".status")
            switch status {
            case "ahead": return true
            case "behind", "identical": return false
            default: throw UpdateError.invalid
            }
        }
    }
}

@MainActor @Observable
final class UpdateChecker {
    private(set) var checking = false
    private var lastNotice: AppRelease?
    private let installed = AppRelease(
        tag: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        commit: Bundle.main.object(forInfoDictionaryKey: "ATFWorkRevision") as? String ?? ""
    )

    func monitor(includePreview: Bool) async {
        while !Task.isCancelled {
            if checking {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                continue
            }
            await check(includePreview: includePreview, manual: false)
            do { try await Task.sleep(for: .seconds(6 * 3600)) } catch { return }
        }
    }

    func check(includePreview: Bool, manual: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let result = await Task.detached(priority: .utility) { [installed] in
            try GitHubUpdates.check(installed: installed, includePreview: includePreview)
        }.result
        guard !Task.isCancelled else { return }
        let alert = NSAlert()
        switch result {
        case .success(let release?):
            guard manual || release != lastNotice else { return }
            lastNotice = release
            alert.messageText = "发现新版本：\(release.label)"
            alert.informativeText = "当前版本 \(installed.tag) · \(installed.commit.prefix(7))。可前往 GitHub 下载 ATFWork.zip。"
            alert.addButton(withTitle: "查看发布页")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.url) }
            return
        case .success(nil):
            alert.messageText = "当前检查范围内没有新版本"
            alert.informativeText = "当前版本 \(installed.tag) · \(installed.commit.prefix(7))"
        case .failure(let error):
            alert.messageText = "检查更新失败"
            alert.informativeText = error.localizedDescription
        }
        if manual { alert.runModal() }
    }
}
