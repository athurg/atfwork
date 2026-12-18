import SwiftUI

struct AppRelease: Equatable {
    let tag: String
    let commit: String
    var preview: Bool { tag == "main-latest" }
    var label: String { preview ? "开发版 · \(commit.prefix(7))" : "正式版 \(tag)" }
    var digest: String? = nil

    var installable: Bool {
        guard let digest, digest.hasPrefix("sha256:"), digest.count == 71,
              digest.dropFirst(7).allSatisfy(\.isHexDigit),
              commit.count == 40, commit.allSatisfy(\.isHexDigit) else { return false }
        return preview || Self.version(tag) != nil
    }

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
                       ahead: (String, String) async throws -> Bool) async throws -> Self? {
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
            let newerThanStable = base == installed.commit ? true : try await ahead(base, preview.commit)
            if newerThanStable, try await ahead(installed.commit, preview.commit) {
                return preview
            }
        }
        guard let candidate else { return nil }
        if installed.commit == candidate.commit || installed.commit.isEmpty { return candidate }
        return try await ahead(installed.commit, candidate.commit) ? candidate : nil
    }
}

enum UpdateError: LocalizedError {
    case rateLimited, unavailable, invalid
    var errorDescription: String? {
        switch self {
        case .rateLimited: "GitHub 请求次数已达上限，请稍后再试。"
        case .unavailable: "无法获取 GitHub 发布信息，请稍后再试。"
        case .invalid: "无法识别版本或提交信息。"
        }
    }
}

enum GitHubUpdates {
    struct Release: Decodable {
        struct Asset: Decodable {
            let name, state: String
            var digest: String? = nil
        }
        let tagName: String
        let draft, prerelease: Bool
        let body: String?
        let assets: [Asset]

        var candidate: AppRelease? {
            guard !draft, !prerelease || tagName == "main-latest",
                  let asset = assets.first(where: { $0.name == "ATFWork.zip" && $0.state == "uploaded" })
            else { return nil }
            let line = body?.split(whereSeparator: \.isNewline).first { $0.hasPrefix("Commit: ") }
            let commit = line.map { String($0.dropFirst("Commit: ".count)).trimmingCharacters(in: .whitespaces) }
            let release = AppRelease(tag: tagName, commit: commit ?? "", digest: asset.digest)
            return release.installable ? release : nil
        }
    }

    private struct Comparison: Decodable { let status: String }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private static func query<T: Decodable>(_ endpoint: String, as type: T.Type) async throws -> T {
        let url = URL(string: "https://api.github.com/repos/athurg/atfwork/" + endpoint)!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("ATFWork", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.unavailable }
        if http.statusCode == 429 || (http.statusCode == 403 && http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0") {
            throw UpdateError.rateLimited
        }
        guard http.statusCode == 200 else { throw UpdateError.unavailable }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(type, from: data) }
        catch { throw UpdateError.invalid }
    }

    static func check(installed: AppRelease, includePreview: Bool) async throws -> AppRelease? {
        var releases: [AppRelease] = []
        var page = 1
        while true {
            let items = try await query("releases?per_page=100&page=\(page)", as: [Release].self)
            releases += items.compactMap(\.candidate)
            if items.count < 100 { break }
            page += 1
        }
        guard !releases.isEmpty else { throw UpdateError.invalid }
        return try await AppRelease.choose(releases, installed: installed, includePreview: includePreview) { base, head in
            guard [base, head].allSatisfy({ $0.count == 40 && $0.allSatisfy(\.isHexDigit) }) else {
                throw UpdateError.invalid
            }
            let comparison = try await query("compare/\(base)...\(head)?per_page=1", as: Comparison.self)
            switch comparison.status {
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

    func monitor(store: Store, includePreview: Bool) async {
        while !Task.isCancelled {
            if checking {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                continue
            }
            await check(store: store, includePreview: includePreview, manual: false)
            do { try await Task.sleep(for: .seconds(6 * 3600)) } catch { return }
        }
    }

    func check(store: Store, includePreview: Bool, manual: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let result: Result<AppRelease?, Error>
        do {
            result = .success(try await GitHubUpdates.check(installed: installed, includePreview: includePreview))
        } catch {
            result = .failure(error)
        }
        guard !Task.isCancelled else { return }
        let alert = NSAlert()
        switch result {
        case .success(let release?):
            guard manual || release != lastNotice else { return }
            lastNotice = release
            alert.messageText = "发现新版本：\(release.label)"
            alert.informativeText = "当前版本 \(installed.tag) · \(installed.commit.prefix(7))。更新将自动下载、安装并重启应用，重启会停止正在运行的任务。"
            alert.addButton(withTitle: "立即更新")
            alert.addButton(withTitle: "稍后")
            alert.addButton(withTitle: "查看发布页")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                guard store.pending.text.isEmpty, store.pending.images?.isEmpty != false,
                      !store.creatingWorktree else {
                    let warning = NSAlert()
                    warning.messageText = "更新已推迟"
                    warning.informativeText = store.creatingWorktree
                        ? "请等工作树创建完成后再检查更新。"
                        : "重启会清除新建会话中未发送的文字和图片。请先处理草稿，再检查更新。"
                    warning.runModal()
                    lastNotice = nil
                    return
                }
                await install(release, store: store)
            case .alertThirdButtonReturn:
                NSWorkspace.shared.open(URL(string: "https://github.com/athurg/atfwork/releases/tag/\(release.tag)")!)
            default: break
            }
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

    private func install(_ release: AppRelease, store: Store) async {
        // Keep editing blocked from the draft check through termination.
        guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) else {
            lastNotice = nil
            let warning = NSAlert()
            warning.messageText = "请打开主窗口后再检查更新"
            warning.runModal()
            return
        }
        let progress = NSAlert()
        progress.messageText = "正在下载并验证更新…"
        progress.informativeText = release.label
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 240, height: 16))
        spinner.startAnimation(nil)
        progress.accessoryView = spinner
        progress.addButton(withTitle: "取消")
        let target = Bundle.main.bundleURL
        let task = Task { try await UpdateInstaller.install(release, at: target, store: store) }
        progress.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { task.cancel() }
        }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: { task.cancel() }
        progress.window.sheetParent?.endSheet(progress.window)
        switch result {
        case .success:
            NSApp.terminate(nil)
        case .failure(let error):
            lastNotice = nil
            guard !task.isCancelled else { return }
            let alert = NSAlert()
            alert.messageText = "更新失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
