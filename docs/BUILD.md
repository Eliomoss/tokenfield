# 构建 Tokenfield

**简体中文** · [English](BUILD.en.md)

原生项目使用 SwiftUI 和本地 Swift Package，最低运行环境为 **macOS 14**、**iOS 17**。GitHub Releases 与 Homebrew Tap（`brew install --cask lysandrazyq/tap/tokenfield`）目前提供 Apple Silicon（`arm64`）Mac 安装包；iPhone 版可在 Xcode 中使用自己的签名编译安装。

## 运行与打包

打开 `native-ios/Tokenfield.xcodeproj`：
- macOS 选择 `TokenfieldMac` scheme
- iOS 选择 `Tokenfield` scheme

使用命令行构建 Apple Silicon（`arm64`）Mac Release 版本：

```sh
xcodebuild -project native-ios/Tokenfield.xcodeproj -scheme TokenfieldMac -configuration Release -destination 'generic/platform=macOS' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
```

如需正式 Developer ID 签名、公证或 iCloud 分发，请在本机自行配置签名团队，切勿提交私钥、证书或本地开发配置。

## 本地回归测试

```sh
zsh scripts/verify-tokenfield-native.zsh
```

或按包单独运行：

```sh
swift test --package-path native-ios/Packages/TokenfieldCore
swift test --package-path native-ios/Tests/MacMonitor
swift test --package-path native-ios/Tests/MacQuotaAlerts
swift test --package-path native-mac-installer
```

iOS 单元测试位于 `native-ios/TokenfieldTests`，UI 测试位于 `native-ios/TokenfieldUITests`，可在 Xcode Test 中运行。

## 数据与隐私边界

本地监测只读取各 AI 编程工具的会话状态元数据与聚合 Token 计数（含 Codex `~/.codex/sessions/`、Antigravity `~/.gemini/antigravity/`、Claude Code `~/.claude/projects/`、Gemini CLI `~/.gemini/tmp/` 与 Cursor 工作区元数据），绝不读取认证文件、对话正文、提示词或源码。自动汇率仅请求公开的固定货币对，不携带账本或账号信息。所有业务数据默认保存在本机。
