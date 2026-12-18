import AppKit
import UpdateCore

@MainActor
func run() throws {
    let args = CommandLine.arguments
    guard args.count == 3, let parent = pid_t(args[1]), parent > 1,
          let data = Data(base64Encoded: args[2]) else { return }
    let plan = try JSONDecoder().decode(UpdatePlan.self, from: data)
    while kill(parent, 0) == 0 { Thread.sleep(forTimeInterval: 0.1) }
    let outcome = plan.perform { plan.launchUpdatedApp() }
    guard outcome != .installed else { return }
    let workspace = NSWorkspace.shared
    let message: String
    switch outcome {
    case .restored:
        workspace.open(plan.target)
        message = "新版启动失败，已恢复旧版。"
    case .conflict:
        message = "应用文件发生变化或无法交换，已停止更新。请检查保留的文件。"
    case .unconfirmed:
        message = "新版仍在运行，但未确认启动。已保留旧版备份。"
    case .installed: return
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = message
    if outcome != .restored {
        alert.informativeText = plan.stage.path
        alert.addButton(withTitle: "在访达中显示")
        alert.addButton(withTitle: "关闭")
    }
    if alert.runModal() == .alertFirstButtonReturn && outcome != .restored {
        workspace.activateFileViewerSelecting([plan.stage])
    }
}

try run()
