#if os(macOS)
import SwiftUI

private struct NavigateDestinationKey: FocusedValueKey {
    typealias Value = (Int) -> Void
}
private struct NewAccountActionKey: FocusedValueKey {
    typealias Value = () -> Void
}
private struct RefreshAllAgentsActionKey: FocusedValueKey {
    typealias Value = () -> Void
}
private struct OpenAboutActionKey: FocusedValueKey {
    typealias Value = () -> Void
}
private struct OpenGuideActionKey: FocusedValueKey {
    typealias Value = () -> Void
}
private struct CheckUpdatesActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var navigateDestination: ((Int) -> Void)? {
        get { self[NavigateDestinationKey.self] }
        set { self[NavigateDestinationKey.self] = newValue }
    }
    var newAccountAction: (() -> Void)? {
        get { self[NewAccountActionKey.self] }
        set { self[NewAccountActionKey.self] = newValue }
    }
    var refreshAllAgentsAction: (() -> Void)? {
        get { self[RefreshAllAgentsActionKey.self] }
        set { self[RefreshAllAgentsActionKey.self] = newValue }
    }
    var openAboutAction: (() -> Void)? {
        get { self[OpenAboutActionKey.self] }
        set { self[OpenAboutActionKey.self] = newValue }
    }
    var openGuideAction: (() -> Void)? {
        get { self[OpenGuideActionKey.self] }
        set { self[OpenGuideActionKey.self] = newValue }
    }
    var checkUpdatesAction: (() -> Void)? {
        get { self[CheckUpdatesActionKey.self] }
        set { self[CheckUpdatesActionKey.self] = newValue }
    }
}

struct DesktopCommands: Commands {
    @FocusedValue(\.navigateDestination) private var navigate
    @FocusedValue(\.newAccountAction) private var addAccount
    @FocusedValue(\.refreshAllAgentsAction) private var refreshAllAgents
    @FocusedValue(\.openAboutAction) private var openAbout
    @FocusedValue(\.openGuideAction) private var openGuide
    @FocusedValue(\.checkUpdatesAction) private var checkUpdates
    @Environment(\.openURL) private var openURL

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("关于额度终端") { openAbout?() }
                .disabled(openAbout == nil)
            Button("检查更新…") { checkUpdates?() }
                .disabled(checkUpdates == nil)
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { navigate?(3) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(navigate == nil)
        }
        CommandGroup(replacing: .newItem) {
            Button("添加 AI 服务…") { addAccount?() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(addAccount == nil)
            Button("立即刷新全部 Agent") { refreshAllAgents?() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(refreshAllAgents == nil)
        }
        CommandMenu("前往") {
            Button("概览") { navigate?(0) }.keyboardShortcut("1", modifiers: .command)
            Button("实时进度") { navigate?(4) }.keyboardShortcut("2", modifiers: .command)
            Button("GitHub 卡片") { navigate?(10) }.keyboardShortcut("3", modifiers: .command)
            Divider()
            Button("订阅账本") { navigate?(1) }.keyboardShortcut("4", modifiers: .command)
        }
        SidebarCommands()
        CommandGroup(replacing: .help) {
            Button("使用指南") { openGuide?() }
                .disabled(openGuide == nil)
            Divider()
            Button("Tokenfield 官网与文档") {
                if let url = URL(string: "https://lysandrazyq.github.io/tokenfield/") {
                    openURL(url)
                }
            }
            Button("GitHub 开源仓库") {
                if let url = URL(string: "https://github.com/Lysandrazyq/tokenfield") {
                    openURL(url)
                }
            }
        }
    }
}
#endif
