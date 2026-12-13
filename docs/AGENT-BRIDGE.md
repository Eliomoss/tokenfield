# Tokenfield 第三方 Agent 本机只读接入

适用版本为 Tokenfield 1.3.1 及以后。Tokenfield 监听你授权的本机数据目录，从 Agent 平时生成的会话文件或数据库中读出记录。这个过程没有模型请求、额外模型 Token、额外上报文件或插件安装。

## 给 Agent 发送提示词（自动发现接入）

打开 Mac 上的「额度终端」，进入「设置 → 显示的 Agent → 第三方 Agent · 本机只读」。点「预览完整提示词」可查看接入要求。点「复制提示词」，再粘贴给你使用的 Agent（例如 DeepSeek Harness）。

Tokenfield 会自动监听 `~/.tokenfield/agent-bridge/<agent-id>.json`（Agent Bridge v1，本机只读，模型调用 0 次，额外消耗 0 Token）。接入后：
- 「设置 → 显示的 Agent」会自动出现该 Agent 的独立开关；
- 实时进度、概览卡片与菜单栏胶囊会实时显示它的运行阶段与当日用量；
- 「GitHub 卡片」中会自动出现该 Agent 的工具选项，可自由勾选并汇入统计与每日热力图。

## 连接已有目录

1. 进入同一张卡片的「已有目录连接」。
2. 找到你实际使用的 Agent，点击「选择目录…」。
3. 在 macOS 文件选择器按 **⌘⇧G**，输入数据目录路径并回车，然后点「连接此目录」。每款 Agent 分别授权。用过自定义数据目录时，选你配置的实际目录。
4. 回到「概览」或「实时进度」查看记录。「实时进度」底部的「第三方 Agent 额度与用量」可展开每日 Token 和已记录的请求数。菜单栏胶囊显示当日用量，也会纳入本机文件明确记录的活跃任务。

| Agent | 选择的默认目录 | Tokenfield 从中读取 |
| --- | --- | --- |
| Qwen Code | `~/.qwen` | `projects/<项目>/chats/` 的会话 JSONL。读取已记录的 Token 和请求数。版本写有请求开始与结束事件时，可以显示正在处理的请求。 |
| MiniMax Code | `~/.minimax` | `v2/sessions/` 下的会话记录，或 `v2/sqlite/runtime-state.sqlite`、`v2/chats/local-runtime.sqlite` 的计数和任务状态。 |
| WorkBuddy | `~/.workbuddy` | `projects/<项目>/` 的会话 JSONL。使用独立数据目录的 WorkBuddy AI 可选实际目录，例如 `~/.workbuddy-ai`。诊断日志目录 `logs/` 不作为用量来源。 |
| DeepSeek Harness | `~/Library/Mobile Documents/com~apple~CloudDocs/DeepSeek Harness` | `会话状态/storages/session_projcache/sessions/*.json` 的明文投影快照。读取会话阶段、每日输入／缓存／输出 Token 和请求数；不读会话正文、标题、凭据或压缩事件日志。详见 [DeepSeek Harness 接入](integrations/deepseek-harness.md)。 |

1.3.0 的「选择上报文件夹」已由上面的每 Agent 数据目录替代。升级后为需要显示的 Agent 选择实际数据目录即可。

## 界面没有数据时

- **找不到默认目录**：核对客户端和实际路径。这里的 Qwen 指 Qwen Code，MiniMax 指 MiniMax Code；正常使用时客户端会写入自己的数据。Qwen Code 可用内置 `/status paths` 查看当前会话文件位置。
- **目录已连接，但暂无可识别记录**：确认结构与表格相符。只有 WorkBuddy 诊断日志时，需要等日常会话自然生成会话文件。已经生成记录后，回到「实时进度」点击「刷新」可立即再读一次。
- **有用量，但没有剩余额度**：界面上的 Token 是已经发生并写入本机的用量。当前本机解析器将套餐剩余额度标为「本机未提供」。
- **只显示最近活跃**：历史记录能证明近期有活动。实时阶段以文件中明确写入的请求或任务状态为准。
- **历史范围**：已记录用量按 Mac 本地日期展示最近 90 天。MiniMax 优先采用会话用量，未找到会话用量时读数据库统计，避免两份来源重复累计。WorkBuddy 的缓存读取包含在输入 Token 内。

关闭一款 Agent 的显示开关可以隐藏其状态和用量。点其右侧「管理连接」菜单，可更换目录，或选择「断开」停止读取并撤销 Tokenfield 保存的目录连接。Agent 的原文件仍由 Agent 管理。

## 接入更多 Agent

通过应用内的完整提示词收集产品版本、文件的相对路径和仅含时间、事件类型及计数字段的脱敏样例。在 `TokenfieldCore/Codex/LocalAgentLogReader.swift` 和 `LocalAgentRecords.swift` 中复用已有目录适配与字段解析。Tokenfield 统一管理只读授权、文件监听、按日统计和显示。
