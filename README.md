# ATFWork

原生 macOS 多会话 Codex 客户端。使用 SwiftUI、AppKit 和 Foundation，无第三方包依赖。需要 macOS 14 或以上、Swift 6 和已登录的 Codex CLI。本机验证使用 codex-cli 0.179.0。

## 开始使用

双击 `dist/ATFWork.app` 打开应用。

- ⌘N 打开新建会话页。可先选模型、思考深度和审批方式。发送第一条消息时才创建会话，未发送的新会话草稿只在本次运行期间保留。
- 默认不选目录，发送后使用独立的随机临时目录。聊天记录会保留，重要文件请通过工具栏的访达按钮打开目录并另存。若系统清理了目录，可创建空目录继续。
- 点击「选择项目或目录」可选择已有项目，或通过「其他目录…」选择新项目（⇧⌘N）。项目右侧的「＋」会预选该目录，临时会话右侧的「＋」会清除目录选择。
- 拖动项目或右键选择上移、下移来调整项目顺序，顺序会自动保存。新项目排在末尾。临时会话和各项目内的会话分别按创建或最近消息更新时间倒序排列。打开会话和编辑草稿不会改变排序。

输入框中可编辑 Markdown，点击眼睛图标预览，点击铅笔继续编辑。双方消息使用相同的 Markdown 渲染，支持标题、列表、引用、表格和代码块。

将图片文件拖到输入框，或按 ⌘V 粘贴截图和图片。点击缩略图打开图片，点击右上角的 × 移除附件。可一次发送多张图片，也可以只发送图片。图片以 PNG 副本保存在会话数据目录下的 Images 文件夹，最长边限制为 8192 像素，动图仅保留首帧。

Return 发送，Shift Return 换行。点击命令行可展开输出。每个会话可单独停止，已经写入磁盘的变更不会撤销。不同会话可同时工作，若指向同一目录，它们共享磁盘文件。

默认查找 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin` 和应用 PATH 中的 codex。登录失效时请在终端运行 `codex login`。

## 会话设置

在输入框上方选择模型、思考深度与审批方式。每个会话独立保存，下一轮生效。模型和支持的深度来自本机 Codex。选择默认模型时沿用 Codex 配置，单独指定深度会同时选定模型列表中的默认模型。

- 请求批准（默认）会在 Codex 请求额外授权时显示审批卡片。工作区内已获许可的操作可直接执行。
- 帮我批准会将支持的请求交给 Codex 自动评估，可能批准或拒绝。仍需人工处理的请求会显示卡片。暂不支持填写 MCP 表单或跳转登录，此类请求会被拒绝。

## 用 ATFWork 迭代自身

在正式版里新建项目会话，选择本仓库根目录。修改代码后，先测试并构建橙色图标的开发版。

```sh
./swift-local test
./build.sh dev
open "dist/ATFWork Dev.app"
```

正式版和开发版可以同时运行，每个版本只允许一个实例。开发版将会话保存在 `~/Library/Application Support/ATFWork Dev/chats.json`，使用同一套 Codex CLI 登录配置。两个版本选择相同目录时会操作同一批文件，请避免同时修改同一文件。

验证有问题时，按 ⌘Q 退出开发版，回到正式版原会话继续修改，再次构建开发版。验证通过后执行 `./build.sh` 更新正式版。等本轮任务完成后退出正式版，再打开 `dist/ATFWork.app`。两版均使用本机签名，SwiftPM 缓存位于项目的 .build 目录。

## 实现与边界

- Sources/ATFWork/App.swift 负责窗口、目录切换入口、富文本和代码块展示。
- Store.swift 管理会话、草稿、并发任务和历史。历史与命令输出以明文保存在 `~/Library/Application Support/ATFWork/chats.json`，请注意其中可能有敏感内容。每条命令最多展示和保存前 32000 个字符。
- Codex.swift 通过 codex app-server 的标准输入输出进行 JSON-RPC 通信。使用 thread/start 或 thread/resume 后调用 turn/start，保持 workspace-write 沙箱与 on-request 审批策略。两种模式分别设置 approvalsReviewer 为 user 或 auto_review。
- Tests/ATFWorkTests 使用临时脚本模拟服务，覆盖并发、续聊、审批和模型设置，无需模型额度。
