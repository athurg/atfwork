import AppKit

// This helper runs outside the development process so it can also restart itself
// when the user clicks the link from a development window.
@main
struct RestartDev {
    @MainActor static func main() async {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let target = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("ATFWork Dev.app")
        let identifier = "local.atfwork.mac.dev"
        guard Bundle(url: target)?.bundleIdentifier == identifier,
              let executable = Bundle(url: target)?.executablePath,
              FileManager.default.isExecutableFile(atPath: executable) else {
            showError("找不到可运行的开发版，请先构建开发版。")
            return
        }

        for running in NSRunningApplication.runningApplications(withBundleIdentifier: identifier) {
            guard running.bundleURL?.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path else {
                showError("另一个目录的开发版正在运行，请先退出该版本。")
                return
            }
            if running.isTerminated { continue }
            guard running.terminate() else {
                showError("无法请求开发版退出，请手动退出后重试。")
                return
            }
            for _ in 0..<100 {
                if running.isTerminated { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard running.isTerminated else {
                showError("开发版尚未退出，已取消重新打开。")
                return
            }
        }

        do {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let launched = try await NSWorkspace.shared.openApplication(at: target, configuration: config)
            launched.unhide()
            launched.activate(options: [.activateAllWindows])
        } catch {
            showError(error.localizedDescription)
        }
    }

    @MainActor private static func showError(_ detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "无法重新打开开发版"
        alert.informativeText = detail
        alert.runModal()
    }
}
