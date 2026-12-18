# ATFWork

原生 macOS 多会话 Codex 客户端。使用 SwiftUI、AppKit 和 Foundation，无第三方包依赖。需要 macOS 14 或以上、Swift 6 和已登录的 Codex CLI。本机验证使用 codex-cli 0.179.0。

## 开始使用

双击 `dist/ATFWork.app`，按 ⌘N 选择工作目录。Return 发送，Shift Return 换行。点击命令行可展开输出。每个会话可单独停止，已经写入磁盘的变更不会撤销。不同会话可同时工作，若指向同一目录，它们共享磁盘文件。

默认查找 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin` 和应用 PATH 中的 codex。登录失效时请在终端运行 `codex login`。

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
- Codex.swift 在指定目录运行 `codex exec --json --skip-git-repo-check -s workspace-write -C <目录> -`，消息经标准输入传入。后续轮次在末尾的短横线之前加入 `resume <线程 ID>`。续聊依赖本机 Codex 保留的线程记录。
- 按 CLI JSONL 事件更新消息，支持基础行内 Markdown 和围栏代码块。非交互执行不提供终端斜杠命令或提权审批，超出沙箱权限的操作可能失败。
- Tests/ATFWorkTests 使用临时可执行脚本验证进程通信与会话恢复，测试不消耗模型额度。
