# ATFWork

原生 macOS 多会话 Codex 客户端。使用 SwiftUI、AppKit 和 Foundation，无第三方包依赖。需要 macOS 14 或以上、Swift 6 和已登录的 Codex CLI。本机验证使用 codex-cli 0.179.0。

## 开始使用

双击 `dist/ATFWork.app`，按 ⌘N 选择工作目录。Return 发送，Shift Return 换行。点击命令行可展开输出。每个会话可单独停止，已经写入磁盘的变更不会撤销。不同会话可同时工作，若指向同一目录，它们共享磁盘文件。

默认查找 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin` 和应用 PATH 中的 codex。登录失效时请在终端运行 `codex login`。

## 会话设置

在输入框上方选择模型、思考深度与审批方式。每个会话独立保存，下一轮生效。模型和支持的深度来自本机 Codex。选择默认模型时沿用 Codex 配置，单独指定深度会同时选定模型列表中的默认模型。

- 请求批准（默认）会在 Codex 请求额外授权时显示审批卡片。工作区内已获许可的操作可直接执行。
- 帮我批准会将支持的请求交给 Codex 自动评估，可能批准或拒绝。仍需人工处理的请求会显示卡片。暂不支持填写 MCP 表单或跳转登录，此类请求会被拒绝。

## 用 ATFWork 迭代自身

新建会话，选择本仓库根目录。可以直接在对话里要求 Codex 修改源码，执行以下测试和构建命令。

```sh
./swift-local test
./build.sh
```

等本轮执行结束后，按 ⌘Q 退出旧版本，再双击 `dist/ATFWork.app` 加载新版本。构建脚本使用本机签名。SwiftPM 的编译缓存保存在项目的 .build 目录。也可以用 Xcode 打开 Package.swift。

## 实现与边界

- Sources/ATFWork/App.swift 负责窗口、目录切换入口、富文本和代码块展示。
- Store.swift 管理会话、草稿、并发任务和历史。历史与命令输出以明文保存在 `~/Library/Application Support/ATFWork/chats.json`，请注意其中可能有敏感内容。每条命令最多展示和保存前 32000 个字符。
- Codex.swift 通过 codex app-server 的标准输入输出进行 JSON-RPC 通信。使用 thread/start 或 thread/resume 后调用 turn/start，保持 workspace-write 沙箱与 on-request 审批策略。两种模式分别设置 approvalsReviewer 为 user 或 auto_review。
- Tests/ATFWorkTests 使用临时脚本模拟服务，覆盖并发、续聊、审批和模型设置，无需模型额度。
