import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import TokenfieldCore

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(CloudSyncService.self) private var cloud
    @Environment(FolderSyncService.self) private var folderSync
    @Environment(NotificationService.self) private var notifications
    @Environment(ExchangeRateStore.self) private var exchangeRates
    @Environment(AppUpdateService.self) private var updateService
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @Environment(DynamicIslandPreferences.self) private var island
    @Environment(CodexMenuBarPreferences.self) private var menuBarPreferences
    @Environment(AgentVisibilityPreferences.self) private var agentVisibility
    @Environment(AgentBridgeMonitorStore.self) private var agentBridge
    @Environment(ThirdPartyAgentPricingStore.self) private var thirdPartyPricing
    @Environment(GitHubCardPublisherStore.self) private var githubCard
    @State private var selectingSyncFolder = false
    @State private var candidateSyncFolder: URL?
    @State private var confirmingSyncFolder = false
    @State private var syncPickerIssue: String?
    @State private var showingQuotaAlerts = false
    @State private var showingCustomCurrencySheet = false
    @State private var editingAgentSource: DevTaskSource?
    @State private var editingAgentDisplayName = ""
    @State private var editingAgentShortTag = ""
    @State private var editingPricingAgent: DiscoveredThirdPartyAgent?
    @State private var launchAndDock = MacLaunchAndDockManager.shared

    private enum DisplayCurrencyTab: Hashable {
        case cny, usd, custom
    }

    private var selectedDisplayCurrencyTab: DisplayCurrencyTab {
        if store.settings.useCustomDisplayCurrency {
            return .custom
        }
        return store.settings.displayCurrency == .usd ? .usd : .cny
    }

    private var exchangeRateCaption: String {
        let base = "1 USD ≈ ¥\(store.settings.usdRate.formatted(.number.precision(.fractionLength(2))))"
        guard store.settings.useCustomDisplayCurrency,
              let custom = store.settings.customDisplayCurrency,
              !custom.isPrimaryBuiltIn else {
            return base
        }
        if let rate = Finance.ratePerUSD(for: custom.code, settings: store.settings) {
            let formatted = rate.formatted(.number.precision(.fractionLength(custom.zeroFractionDigits ? 0...2 : 2...4)))
            return "\(base) · 1 USD ≈ \(custom.resolvedSymbol)\(formatted)"
        }
        return "\(base) · \(custom.code) 需手填汇率（当前回退 USD）"
    }
    #endif
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage(AppLocalization.storageKey) private var appLanguage = "system"
    @AppStorage("features.billing-planning.enabled.v1") private var billingPlanningEnabled = true
    @State private var statusText: String?
    @Binding var editing: SettingsEditSession
    var onOpenModeWizard: () -> Void = {}
    private var draft: AppSettings { editing.draft }
    private var settingsChanged: Bool { editing.hasChanges }
    private enum Field: Hashable { case reminder, handle }
    @FocusState private var editingSettings: Field?

    var body: some View {
        Group {
            #if os(macOS)
            macStudioBody
            #else
            iosFormBody
            #endif
        }
        .localizedNavigationTitle("设置")
        #if os(macOS)
        .task {
            launchAndDock.refreshLaunchStatus()
        }
        #endif
        .onAppear { editing.receive(store.settings) }
        .onChange(of: store.settings) { _, value in editing.receive(value) }
        .onChange(of: appLanguage) { _, next in
            AppLocalization.applyLanguagePreference(next)
            let targetCurrency = SystemLocaleDefaults.defaultCurrency(forLanguagePreference: next)
            if store.settings.displayCurrency != targetCurrency {
                _ = store.setDisplayCurrency(targetCurrency)
                editing.receive(store.settings)
            }
        }
    }

    // MARK: - macOS Balanced Two-Column Studio Settings

    #if os(macOS)
    private var macStudioBody: some View {
        ContinuumPageShell(
            eyebrow: "PREFERENCES · SYSTEM",
            title: "设置",
            subtitle: "外观与强调色、工作空间模式、Agent 监测与菜单栏胶囊"
        ) {
            if settingsChanged {
                Button("保存更改") { saveSettings() }
                    .buttonStyle(ContinuumGlassButtonStyle(prominent: true))
                    .accessibilityIdentifier("settings.save")
            }
            Button {
                island.previewIsland()
            } label: {
                Label(island.isNativeActive ? "预览灵动胶囊" : "启用灵动胶囊", systemImage: "sparkles.rectangle.stack")
            }
            .buttonStyle(ContinuumGlassButtonStyle(prominent: !island.isNativeActive))
            .accessibilityIdentifier("settings.dynamic-island.preview")
        } content: { width in
            let wide = width >= 760 && !typeSize.isAccessibilitySize
            VStack(alignment: .leading, spacing: 16) {
                AdaptiveColumns(wide: wide, width: width) {
                    VStack(spacing: 16) {
                        macAppearanceAndLaunchCard
                        macIslandAndMenuBarCard
                        macSyncAndBackupCard
                    }
                } trailing: {
                    VStack(spacing: 16) {
                        macAgentVisibilityCard
                        macUsageAndAlertsCard
                        if billingPlanningEnabled {
                            macCatalogAndReportCard
                        }
                    }
                }

                macCompactAboutBar
            }
        }
        .fileImporter(isPresented: $selectingSyncFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            do {
                syncPickerIssue = nil
                candidateSyncFolder = try result.get().first
                confirmingSyncFolder = candidateSyncFolder != nil
            } catch { syncPickerIssue = "暂时无法选择同步文件夹。" }
        }
        .confirmationDialog("连接账本同步文件夹？", isPresented: $confirmingSyncFolder, titleVisibility: .visible) {
            Button("连接并合并账本") {
                guard let candidateSyncFolder else { return }
                Task { await folderSync.connect(candidateSyncFolder, store: store) }
                self.candidateSyncFolder = nil
            }
            Button("取消", role: .cancel) { candidateSyncFolder = nil }
        } message: {
            Text("Tokenfield 会在「\(candidateSyncFolder?.lastPathComponent ?? "")」中合并账本与 Codex 额度摘要。请确认这是你自己的私有文件夹。")
        }
        .sheet(isPresented: $showingQuotaAlerts) {
            CodexQuotaAlertSettingsView()
        }
        .sheet(isPresented: $showingCustomCurrencySheet) {
            CustomDisplayCurrencySheet(
                initialCurrency: store.settings.customDisplayCurrency ?? DisplayCurrency(code: "EUR", symbol: "€"),
                settings: store.settings
            ) { chosen, manualRate in
                _ = store.setCustomDisplayCurrency(chosen, manualRatePerUSD: manualRate)
                editing.receive(store.settings)
                if manualRate == nil && chosen.isFrankfurterSupported && !Finance.hasRate(for: chosen.code, settings: store.settings) {
                    Task { await exchangeRates.refreshAllRatesIfNeeded(force: true, apply: store.applyExchangeRateTable) }
                }
            }
        }
        .sheet(item: $editingPricingAgent) { agent in
            ThirdPartyAgentPricingSheet(
                agentID: agent.id,
                agentDisplayName: agentVisibility.displayName(for: agent.source),
                liveReport: agentBridge.report(for: agent.id)
            )
        }
        .sheet(isPresented: Binding(
            get: { editingAgentSource != nil },
            set: { if !$0 { editingAgentSource = nil } }
        )) {
            if let source = editingAgentSource {
                agentLabelEditorSheet(for: source)
            }
        }
    }

    private var macAppearanceAndLaunchCard: some View {
        ContinuumCard(padding: 18, cornerRadius: 18) {
            SettingsCardHeader(title: "外观与启动", symbol: "paintbrush")
            CohesiveSegmentedBar(
                items: [
                    .init("system", title: "跟随系统", symbol: "circle.lefthalf.filled"),
                    .init("light", title: "浅色", symbol: "sun.max"),
                    .init("dark", title: "深色", symbol: "moon")
                ],
                selection: $appearance,
                expandsHorizontally: true
            )
            .accessibilityLabel("外观")
            .accessibilityIdentifier("settings.appearance")

            VStack(alignment: .leading, spacing: 6) {
                Text("应用语言")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                CohesiveSegmentedBar(
                    items: [
                        .init("system", title: "跟随系统", symbol: "globe"),
                        .init("zh-Hans", title: "简体中文"),
                        .init("en", title: "English")
                    ],
                    selection: $appLanguage,
                    expandsHorizontally: true
                )
                .accessibilityLabel("应用语言")
                .accessibilityIdentifier("settings.language")
                if AppLocalization.needsRestart(for: appLanguage) {
                    HStack(spacing: 8) {
                        Text("切换语言将在重启应用后生效")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("立即重启") {
                            AppLocalization.relaunchApp()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.top, 2)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("默认显示币种")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if selectedDisplayCurrencyTab == .custom {
                        Button("更改币种…") {
                            showingCustomCurrencySheet = true
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(BrandPalette.accent)
                    }
                    Button {
                        Task { await exchangeRates.refreshAllRatesIfNeeded(force: true, apply: store.applyExchangeRateTable) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(exchangeRates.isRefreshing)
                    .help("通过 Frankfurter (ECB) 更新参考汇率")
                }
                CohesiveSegmentedBar(
                    items: [
                        .init(DisplayCurrencyTab.cny, title: "人民币 ¥"),
                        .init(DisplayCurrencyTab.usd, title: "美元 $"),
                        .init(
                            DisplayCurrencyTab.custom,
                            title: store.settings.useCustomDisplayCurrency
                                ? (store.settings.customDisplayCurrency.map { "自定义 · \($0.code)" } ?? "自定义")
                                : "自定义"
                        )
                    ],
                    selection: Binding(
                        get: { selectedDisplayCurrencyTab },
                        set: { tab in
                            switch tab {
                            case .cny:
                                _ = store.setDisplayCurrency(.cny)
                                editing.receive(store.settings)
                            case .usd:
                                _ = store.setDisplayCurrency(.usd)
                                editing.receive(store.settings)
                            case .custom:
                                if let existing = store.settings.customDisplayCurrency, !existing.isPrimaryBuiltIn {
                                    _ = store.setCustomDisplayCurrency(existing)
                                    editing.receive(store.settings)
                                }
                                showingCustomCurrencySheet = true
                            }
                        }
                    ),
                    expandsHorizontally: true
                )
                .accessibilityLabel("默认显示币种")
                .accessibilityIdentifier("settings.display-currency")
                Text(exchangeRateCaption)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(
                        store.settings.useCustomDisplayCurrency
                            && store.settings.customDisplayCurrency.map({ !Finance.hasRate(for: $0.code, settings: store.settings) }) == true
                            ? Color.orange
                            : Color.secondary
                    )
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("主题强调色")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if BrandThemeStore.shared.tone == .custom {
                        Text(BrandThemeStore.shared.customHex)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                CohesiveSegmentedBar(
                    items: AppAccentTone.allCases.map { .init($0, title: $0.title, symbol: $0.symbol) },
                    selection: Binding(
                        get: { BrandThemeStore.shared.tone },
                        set: { BrandThemeStore.shared.tone = $0 }
                    ),
                    expandsHorizontally: true
                )
                .accessibilityLabel("主题强调色")
                .accessibilityIdentifier("settings.accent-tone")

                HStack(spacing: 8) {
                    ForEach(AppAccentSwatch.curated) { swatch in
                        let isPicked = BrandThemeStore.shared.tone == .custom
                            && BrandThemeStore.shared.customHex.caseInsensitiveCompare(swatch.hex) == .orderedSame
                        Button {
                            withAnimation(TokenfieldMotion.selection(reduceMotion: reduceMotion)) {
                                BrandThemeStore.shared.customHex = swatch.hex
                                BrandThemeStore.shared.tone = .custom
                            }
                        } label: {
                            Circle()
                                .fill(AppAccentTone.color(fromHex: swatch.hex))
                                .frame(width: 18, height: 18)
                                .overlay {
                                    Circle()
                                        .strokeBorder(Color.white.opacity(0.65), lineWidth: isPicked ? 2 : 0.6)
                                }
                                .overlay {
                                    if isPicked {
                                        Circle()
                                            .strokeBorder(AppAccentTone.color(fromHex: swatch.hex), lineWidth: 1.5)
                                            .padding(-2.5)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help("\(swatch.name) (\(swatch.hex))")
                        .accessibilityLabel("自定义颜色：\(swatch.name)")
                    }
                    Spacer(minLength: 4)
                    ColorPicker(
                        "自选颜色",
                        selection: Binding(
                            get: { BrandThemeStore.shared.customColor },
                            set: { BrandThemeStore.shared.customColor = $0 }
                        ),
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .help("打开系统取色器，自由选择任意强调色")
                    .accessibilityIdentifier("settings.accent-custom-picker")
                    Text("自选")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
                Text("液态玻璃透明度、对比度、动效与默认强调色已接入 macOS 系统「外观 / 辅助功能」实时调节")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("工作空间模式（可多选）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重开新手引导") {
                        onOpenModeWizard()
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BrandPalette.accent)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("账单与价格规划").font(.subheadline.weight(.medium))
                        Text("开启后展示订阅账本、费用对比、月度账单与多币种汇率统计")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    Toggle("", isOn: Binding(
                        get: { billingPlanningEnabled },
                        set: { value in
                            withAnimation(TokenfieldMotion.selection(reduceMotion: reduceMotion)) {
                                billingPlanningEnabled = value
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings.billing-planning.enabled")
                }
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("不常驻 Dock 栏").font(.subheadline.weight(.medium))
                    Text("隐藏程序坞图标，仅在顶部菜单栏灵动胶囊运行（点击胶囊或应用随时打开主窗口）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                Toggle("", isOn: Binding(get: {
                    launchAndDock.hideDockIcon
                }, set: { hidden in
                    launchAndDock.hideDockIcon = hidden
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityIdentifier("settings.hide-dock-icon")
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("开机自启（菜单栏胶囊）").font(.subheadline.weight(.medium))
                    Text(AppLocalization.localize(launchAndDock.launchStatusSummary))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                Toggle("", isOn: Binding(get: {
                    launchAndDock.isLaunchAtLoginEnabled
                }, set: { enabled in
                    Task { await launchAndDock.setLaunchAtLogin(enabled) }
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(launchAndDock.isUpdatingLaunch)
                .accessibilityIdentifier("settings.launch-at-login")
            }

            if launchAndDock.requiresSystemApproval {
                HStack {
                    Text("需要在系统登录项中允许开启").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("打开登录项设置") { launchAndDock.openSystemLoginItemsSettings() }
                        .buttonStyle(ContinuumGlassButtonStyle())
                }
            }
            if let launchIssue = launchAndDock.launchIssue {
                Label(launchIssue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var macAgentVisibilityCard: some View {
        let discovered = agentBridge.discoveredAgents
        return ContinuumCard(padding: 18, cornerRadius: 18) {
            SettingsCardHeader(title: "显示的 Agent", symbol: "slider.horizontal.3")
            Text("单独开关要在实时进度、菜单栏胶囊与 GitHub 卡片中显示的 AI 工具。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 10) {
                ForEach(DevTaskSource.allCases, id: \.rawValue) { source in
                    HStack(spacing: 10) {
                        Image(systemName: source.symbolName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(agentVisibility.isEnabled(source) ? BrandPalette.accent : .secondary)
                            .frame(width: 24, height: 24)
                            .background(
                                (agentVisibility.isEnabled(source) ? BrandPalette.accent : Color.secondary).opacity(0.11),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(agentVisibility.displayName(for: source))
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(agentVisibility.shortTag(for: source))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            Text(LocalizedStringKey(AgentVisibilityPreferences.subtitle(for: source)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .layoutPriority(1)
                        Spacer(minLength: 8)
                        Button {
                            beginEditingAgentLabels(for: source)
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("修改名称与菜单栏简称")
                        .accessibilityIdentifier("settings.agent-label.\(source.rawValue)")

                        Toggle("", isOn: agentVisibility.binding(for: source))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("settings.agent-visibility.\(source.rawValue)")
                    }
                }

                if !discovered.isEmpty {
                    Divider()
                        .padding(.vertical, 2)
                    ForEach(discovered) { agent in
                        discoveredThirdPartyAgentRow(agent)
                    }
                }
            }
            Divider()
            agentBridgeSettings
        }
    }

    private func discoveredThirdPartyAgentRow(_ agent: DiscoveredThirdPartyAgent) -> some View {
        let enabled = agentVisibility.isEnabled(agent.source)
        let liveReport = agentBridge.report(for: agent.id)
        let now = Date()
        let activeCount = liveReport?.activeSessions(at: now).count ?? 0
        let todayUsage = liveReport?.usage(for: now)
        let resolvedTodayCost: ResolvedAgentDayCost? = {
            guard let liveReport, let todayUsage else { return nil }
            return thirdPartyPricing.resolveDayCost(
                usage: todayUsage,
                report: liveReport,
                catalog: store.catalog,
                settings: store.settings
            )
        }()
        let pricingLabel = thirdPartyPricing.pricingSummaryLabel(
            for: agent.id,
            report: liveReport,
            catalog: store.catalog
        )
        let secondaryDetail: String = {
            var parts: [String] = []
            if activeCount > 0 {
                parts.append("运行中 \(activeCount) 项")
            }
            if let todayUsage {
                parts.append(AgentBridgeUsageLabels.compactTokensAndRequests(todayUsage))
            } else {
                parts.append("今日暂无用量")
            }
            parts.append(pricingLabel)
            return parts.joined(separator: " · ")
        }()

        return HStack(spacing: 10) {
            Image(systemName: agent.source.symbolName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(enabled ? BrandPalette.accent : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    (enabled ? BrandPalette.accent : Color.secondary).opacity(0.11),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(agentVisibility.displayName(for: agent.source))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(agentVisibility.shortTag(for: agent.source))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .fixedSize()
                }
                if let resolvedTodayCost {
                    HStack(spacing: 6) {
                        Text("今日花费 \(AgentBridgeUsageLabels.formattedCost(resolvedTodayCost, settings: store.settings))")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(BrandPalette.accent)
                            .fixedSize()
                        if activeCount > 0 {
                            Text("· 运行中 \(activeCount)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if todayUsage != nil {
                    Button {
                        editingPricingAgent = agent
                    } label: {
                        Text("今日花费未定价 · 点此设置模型价格")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
                Text(secondaryDetail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Button {
                editingPricingAgent = agent
            } label: {
                Image(systemName: "tag")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("设置模型价格（内置常用 / 手动修改 / AI 自动写入）")
            .accessibilityIdentifier("settings.third-party-agent.pricing.\(agent.id)")

            Menu {
                Button("设置模型价格…") {
                    editingPricingAgent = agent
                }
                Button("修改名称与简称…") {
                    beginEditingAgentLabels(for: agent.source)
                }
                Button("刷新状态") {
                    Task { await agentBridge.refresh() }
                }
                Divider()
                Button("移除此 Agent", role: .destructive) {
                    agentBridge.forgetDiscoveredAgent(id: agent.id)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityIdentifier("settings.third-party-agent.manage.\(agent.id)")

            Toggle("", isOn: agentVisibility.binding(for: agent.source))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityIdentifier("settings.agent-visibility.\(agent.source.rawValue)")
        }
    }

    private func beginEditingAgentLabels(for source: DevTaskSource) {
        editingAgentSource = source
        editingAgentDisplayName = agentVisibility.customDisplayName(for: source)
        editingAgentShortTag = agentVisibility.customShortTag(for: source)
    }

    private func agentLabelEditorSheet(for source: DevTaskSource) -> some View {
        let defaultName = source.displayName
        let defaultTag = AgentVisibilityPreferences.defaultShortTag(
            for: source,
            resolvedDisplayName: editingAgentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? defaultName
                : editingAgentDisplayName
        )
        let previewTag = editingAgentShortTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultTag
            : String(editingAgentShortTag.trimmingCharacters(in: .whitespacesAndNewlines).prefix(12))

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: source.symbolName)
                    .foregroundStyle(BrandPalette.accent)
                Text("自定义名称与菜单栏简称")
                    .font(.headline)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("显示名称（概览 / 实时进度 / GitHub 卡片）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField(defaultName, text: $editingAgentDisplayName)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("菜单栏简称（留空默认 \(defaultTag)）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField(defaultTag, text: $editingAgentShortTag)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }

            HStack(spacing: 6) {
                Text("菜单栏预览：")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Image(systemName: source.symbolName)
                        .font(.caption.weight(.semibold))
                    Text("\(previewTag)·思考")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.08), in: Capsule())
            }

            Divider()

            HStack {
                if agentVisibility.hasCustomLabels(for: source) || !editingAgentDisplayName.isEmpty || !editingAgentShortTag.isEmpty {
                    Button("恢复默认") {
                        agentVisibility.resetCustomLabels(for: source)
                        editingAgentSource = nil
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
                Button("取消") {
                    editingAgentSource = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("保存") {
                    agentVisibility.setCustomLabels(
                        for: source,
                        displayName: editingAgentDisplayName,
                        shortTag: editingAgentShortTag
                    )
                    editingAgentSource = nil
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var agentBridgeSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("第三方 Agent · 本机只读").font(.subheadline.weight(.semibold))
            ThirdPartyAgentPromptView()
            Divider()
            Text("已有目录连接")
                .font(.subheadline.weight(.medium))
            Text("选择 Agent 已有的数据目录，查看本机记录和用量。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(LocalAgentKind.allCases) { kind in
                localAgentRow(kind)
            }
        }
    }

    private func localAgentRow(_ kind: LocalAgentKind) -> some View {
        let directory = agentBridge.directory(for: kind)
        let connecting = agentBridge.isConnecting(kind)
        let path = directory.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "~/\(kind.defaultDirectory)"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.displayName).font(.subheadline.weight(.medium))
                    Text(path)
                        .font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(path)
                }
                Spacer(minLength: 6)
                if directory != nil {
                    Toggle("显示 \(kind.displayName)", isOn: agentVisibility.binding(for: kind.source))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("settings.local-agent.visible.\(kind.id)")

                    Menu {
                        Button("更换数据目录…") { agentBridge.chooseDirectory(for: kind) }
                        Button("断开") { agentBridge.disconnect(kind) }
                    } label: {
                        Label("管理连接", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(connecting)
                    .accessibilityIdentifier("settings.local-agent.manage.\(kind.id)")
                } else {
                    Button("选择目录…") { agentBridge.chooseDirectory(for: kind) }
                        .buttonStyle(.bordered)
                        .disabled(connecting)
                        .accessibilityIdentifier("settings.local-agent.choose.\(kind.id)")
                }
            }
            if connecting {
                Text("正在读取本机记录…").font(.caption).foregroundStyle(.secondary)
            } else if let issue = agentBridge.issue(for: kind) {
                Text(issue).font(.caption).foregroundStyle(.orange)
            } else if directory != nil, agentBridge.hasSkippedFiles(kind) {
                Text("有文件暂时无法读取。").font(.caption).foregroundStyle(.orange)
            } else if directory != nil, !agentBridge.hasRecords(kind) {
                Text("所选目录暂无可识别的会话或用量。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var macIslandAndMenuBarCard: some View {
        @Bindable var islandBind = island
        @Bindable var menuBind = menuBarPreferences
        return ContinuumCard(padding: 18, cornerRadius: 18) {
            SettingsCardHeader(title: "菜单栏灵动胶囊", symbol: "sparkles.rectangle.stack")

            HStack(spacing: 8) {
                ContinuumPulseDot(
                    color: island.isNativeActive ? BrandPalette.accent : Color.secondary.opacity(0.5),
                    active: island.isNativeActive,
                    dotSize: 6
                )
                Text(AppLocalization.localize(island.statusText))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(island.isNativeActive ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !island.areSystemActivitiesEnabled {
                    Button("系统设置") { PlatformSettings.openNotifications(using: openURL) }
                        .buttonStyle(ContinuumGlassButtonStyle())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用菜单栏胶囊")
                        .font(.subheadline.weight(.medium))
                    Text("使用原生加宽菜单栏胶囊，支持最多 4 项并发任务分格展示，点击展开实时进度与额度面板。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                Toggle("启用菜单栏胶囊", isOn: $islandBind.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings.dynamic-island.mode")
            }

            Divider()

            if island.isEnabled {
                Toggle(isOn: $islandBind.autoHideWhenIdle) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("空闲时自动隐藏")
                            .font(.subheadline.weight(.medium))
                        Text("已监测的 Agent 全部空闲 \(DynamicIslandPreferences.idleHideDelaySeconds) 秒后隐藏。有新任务、待审批或待回复时自动显示。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("settings.dynamic-island.auto-hide")

                HStack {
                    Text("灵动胶囊实时预览").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button("预览灵动胶囊") {
                        island.previewIsland()
                    }
                    .buttonStyle(ContinuumGlassButtonStyle())
                }
            } else {
                HStack {
                    Text("经典状态栏下拉布局").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    CohesiveSegmentedBar(
                        items: CodexMenuBarPreferences.Mode.allCases.map { .init($0, title: $0.title) },
                        selection: $menuBind.mode
                    )
                    .accessibilityIdentifier("settings.menu-bar.mode")
                }

                if menuBarPreferences.mode == .custom {
                    VStack(spacing: 6) {
                        ForEach(CodexMenuBarPreferences.Field.allCases, id: \.self) { field in
                            Toggle(field.title, isOn: Binding(get: {
                                menuBarPreferences.customFields.contains(field)
                            }, set: {
                                menuBarPreferences.set(field, visible: $0)
                            }))
                            .toggleStyle(.switch)
                            .disabled(menuBarPreferences.customFields == [field])
                            .accessibilityIdentifier("settings.menu-bar.\(field.rawValue)")
                        }
                    }
                }
            }
        }
    }

    private var macUsageAndAlertsCard: some View {
        ContinuumCard(padding: 18, cornerRadius: 18) {
            SettingsCardHeader(title: "通知与外部账单", symbol: "bell")
            VStack(spacing: 2) {
                Button {
                    showingQuotaAlerts = true
                } label: {
                    SettingsLinkRow(
                        title: "额度低位与重置提醒",
                        subtitle: "配置 5h / 7d 剩余 20% / 10% 低位预警与临近重置防浪费提醒",
                        symbol: "gauge.with.dots.needle.33percent"
                    )
                }.buttonStyle(.plain).accessibilityIdentifier("settings.quota-alerts")

                NavigationLink(value: MacDetailRoute.codexApprovalReminders) {
                    SettingsLinkRow(title: "Codex 审批提醒", subtitle: "需要人工批准时发出 Mac 通知", symbol: "hand.raised")
                }.buttonStyle(.plain).accessibilityIdentifier("settings.codex-approval-reminders")

                if billingPlanningEnabled {
                    NavigationLink(value: MacDetailRoute.aiServicesUsage) {
                        SettingsLinkRow(title: "AI 组织账单", subtitle: "官方组织管理密钥与花费", symbol: "chart.bar.xaxis")
                    }.buttonStyle(.plain).accessibilityIdentifier("settings.ai-services-usage")
                }
            }

            Divider()

            HStack {
                Label("系统通知", systemImage: "bell.badge").font(.subheadline.weight(.medium))
                Spacer()
                if notifications.isEnabled {
                    Text("已开启 · \(notifications.pendingCount) 条待发")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(BrandPalette.accent)
                } else if notifications.authorization == .denied {
                    Button("前往系统设置") { PlatformSettings.openNotifications(using: openURL) }
                        .buttonStyle(ContinuumGlassButtonStyle())
                } else {
                    Button("开启通知") { Task { await notifications.request(backup: store.backup) } }
                        .buttonStyle(ContinuumGlassButtonStyle())
                        .accessibilityIdentifier("settings.notifications")
                }
            }

            HStack {
                Text("到期提前提醒（小时）").font(.subheadline)
                Spacer()
                TextField("24", value: $editing.draft.remindHours, format: .number)
                    .focused($editingSettings, equals: .reminder)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 76)
                    .accessibilityLabel("提前提醒小时数")
            }
            if let error = notifications.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }

    private var macSyncAndBackupCard: some View {
        ContinuumCard(padding: 18, cornerRadius: 18) {
            SettingsCardHeader(title: "同步与备份", symbol: "externaldrive")
            if let folder = folderSync.folderName {
                LabeledContent("同步文件夹", value: folder).font(.subheadline)
            }
            Label(AppLocalization.localize(folderSync.detail), systemImage: "folder.badge.gearshape")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.folder-sync.status")
            if let syncPickerIssue { Text(syncPickerIssue).font(.caption).foregroundStyle(.red) }

            HStack(spacing: 8) {
                Button(folderSync.folderName == nil ? "选择同步文件夹…" : "更换文件夹…") { selectingSyncFolder = true }
                    .buttonStyle(ContinuumGlassButtonStyle())
                    .disabled(folderSync.isSyncing)
                    .accessibilityIdentifier("settings.folder-sync.select")
                if folderSync.folderName != nil {
                    Button("立即检查") { Task { await folderSync.sync(store: store) } }
                        .buttonStyle(ContinuumGlassButtonStyle())
                        .disabled(folderSync.isSyncing)
                    Button("断开") { folderSync.disconnect() }
                        .buttonStyle(ContinuumGlassButtonStyle())
                        .disabled(folderSync.isSyncing)
                }
            }

            Divider()

            NavigationLink(value: MacDetailRoute.backupCenter(openImport: false)) {
                SettingsLinkRow(title: "备份与恢复中心", subtitle: "自动快照、恢复预览与 JSON 迁移", symbol: "externaldrive.badge.timemachine")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.backup-center")

            Divider()

            NavigationLink(value: MacDetailRoute.githubCard) {
                SettingsLinkRow(
                    title: "GitHub 主页卡片",
                    subtitle: "5 工具每日 token SVG 卡片与本机 Git 推送（仅公开聚合数字）",
                    symbol: "chart.bar.doc.horizontal",
                    badge: githubCard.config.enabled ? "已开启" : nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.github-card")
        }
    }

    private var macCatalogAndReportCard: some View {
        ContinuumCard(padding: 18, cornerRadius: 18) {
            SettingsCardHeader(title: "目录与月报", symbol: "tag")

            NavigationLink(value: MacDetailRoute.pricingCatalog) {
                SettingsLinkRow(title: "价格目录", subtitle: "查看或刷新本机模型与套餐参考价", symbol: "tag")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.pricing")

            Divider()

            HStack {
                Text("月报署名").font(.subheadline)
                Spacer()
                TextField("选填，如 @你的昵称", text: $editing.draft.handle)
                    .focused($editingSettings, equals: .handle)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
            }

            if settingsChanged {
                Button("保存设置") { saveSettings() }
                    .buttonStyle(ContinuumGlassButtonStyle(prominent: true))
                    .accessibilityIdentifier("settings.save")
            }
        }
    }

    /// Clean aligned single-line footer (user-facing version omits internal Build number).
    private var macCompactAboutBar: some View {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.2beta2"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "11"
        let readiness = AppDistributionReadiness(
            version: version,
            build: build,
            isDeveloperIDSigned: false,
            sparkleFeedConfigured: false
        )
        return ContinuumCard(padding: 14, cornerRadius: 16) {
            HStack(alignment: .center, spacing: 12) {
                Text("额度终端 \(version)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .help(readiness.channelSummary)

                Button {
                    if let release = updateService.availableRelease, let url = URL(string: release.downloadURL) {
                        openURL(url)
                    } else {
                        Task { await updateService.checkNow() }
                    }
                } label: {
                    switch updateService.state {
                    case .checking:
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("检查中…")
                        }
                    case .upToDate:
                        Label("已是最新", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(BrandPalette.signal)
                    case .updateAvailable(let release):
                        Label("有新版 \(release.version) ↗", systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(BrandPalette.accent)
                    case .failed:
                        Label("重试检查", systemImage: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                    case .idle:
                        Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(BrandPalette.accent)
                    }
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .accessibilityIdentifier("settings.check-updates")

                Spacer(minLength: 12)

                HStack(alignment: .center, spacing: 8) {
                    NavigationLink("使用指南", value: MacDetailRoute.gettingStartedGuide)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.guide")
                    Text("·").font(.caption).foregroundStyle(.tertiary)
                    NavigationLink("关于", value: MacDetailRoute.about)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.about")
                    Text("·").font(.caption).foregroundStyle(.tertiary)
                    NavigationLink("隐私", value: MacDetailRoute.privacy)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.privacy")
                    Text("·").font(.caption).foregroundStyle(.tertiary)
                    NavigationLink("免责声明", value: MacDetailRoute.disclaimer)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.disclaimer")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    #endif

    // MARK: - iOS Grouped Form Settings

    #if !os(macOS)
    private var iosFormBody: some View {
        Form {
            Section("外观与功能") {
                if typeSize.isAccessibilitySize { appearancePicker.pickerStyle(.menu) }
                else { appearancePicker.pickerStyle(.segmented) }
                Picker("主题强调色", selection: Binding(
                    get: { BrandThemeStore.shared.tone },
                    set: { BrandThemeStore.shared.tone = $0 }
                )) {
                    ForEach(AppAccentTone.allCases) { tone in
                        Text(tone.title).tag(tone)
                    }
                }
                .accessibilityIdentifier("settings.accent-tone")
                HStack(spacing: 10) {
                    ForEach(AppAccentSwatch.curated) { swatch in
                        let isPicked = BrandThemeStore.shared.tone == .custom
                            && BrandThemeStore.shared.customHex.caseInsensitiveCompare(swatch.hex) == .orderedSame
                        Button {
                            BrandThemeStore.shared.customHex = swatch.hex
                            BrandThemeStore.shared.tone = .custom
                        } label: {
                            Circle()
                                .fill(AppAccentTone.color(fromHex: swatch.hex))
                                .frame(width: 22, height: 22)
                                .overlay {
                                    if isPicked {
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(0.65), lineWidth: 2)
                                            .padding(-2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    ColorPicker(
                        "自选颜色",
                        selection: Binding(
                            get: { BrandThemeStore.shared.customColor },
                            set: { BrandThemeStore.shared.customColor = $0 }
                        ),
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .accessibilityIdentifier("settings.accent-custom-picker")
                }
                Toggle(isOn: $billingPlanningEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("账单与价格规划")
                        Text("关闭后隐藏账本、比价与月报，仅保留额度与提醒")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("settings.billing-planning.enabled")
                Button {
                    onOpenModeWizard()
                } label: {
                    Label("重开工作空间模式向导", systemImage: "slider.horizontal.3")
                }
                if billingPlanningEnabled {
                    Picker("统一显示币种", selection: Binding(
                        get: { store.settings.effectiveDisplayCurrency.code == "USD" ? Currency.usd : Currency.cny },
                        set: { currency in
                            _ = store.setDisplayCurrency(currency)
                            editing.receive(store.settings)
                        }
                    )) {
                        Text(Currency.cny.shortLabel).tag(Currency.cny)
                        Text(Currency.usd.shortLabel).tag(Currency.usd)
                    }
                    .accessibilityIdentifier("settings.display-currency")
                }
            }
            Section {
                if billingPlanningEnabled {
                    NavigationLink { AIServicesUsageView() } label: {
                        Label("AI 组织账单", systemImage: "chart.bar.xaxis")
                    }.accessibilityIdentifier("settings.ai-services-usage")
                }
                HStack {
                    Label("通知", systemImage: "bell.badge")
                    Spacer()
                    if notifications.isEnabled {
                        Text("已开启").foregroundStyle(BrandPalette.accent)
                    } else if notifications.authorization == .denied {
                        Button("前往系统设置") { PlatformSettings.openNotifications(using: openURL) }
                            .modifier(SecondaryActionStyle())
                    } else {
                        Button("开启") { Task { await notifications.request(backup: store.backup) } }
                            .modifier(SecondaryActionStyle())
                            .accessibilityIdentifier("settings.notifications")
                    }
                }
                LabeledContent("提前提醒（小时）") {
                    TextField("24", value: $editing.draft.remindHours, format: .number)
                        .focused($editingSettings, equals: .reminder)
                        .nativeDecimalInput().labelsHidden().multilineTextAlignment(.trailing).frame(maxWidth: 100)
                        .accessibilityLabel("提前提醒小时数")
                }
                if let error = notifications.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
            } header: {
                SettingsSectionHeader(title: "额度与提醒", symbol: "bell")
            }

            if CloudSyncService.signedForCloudKit && folderSync.folderName == nil {
                CloudSyncSettingsSection(service: cloud, store: store)
            } else {
                FolderSyncSettingsSection(service: folderSync, store: store)
            }

            if billingPlanningEnabled {
                Section {
                    NavigationLink { PricingCatalogSettingsView(service: store.pricing) } label: {
                        Label("价格目录", systemImage: "tag")
                    }
                    .accessibilityIdentifier("settings.pricing")
                    TextField("月报署名（选填）", text: $editing.draft.handle).nativeNoCapitalization().focused($editingSettings, equals: .handle)
                    if settingsChanged {
                        Button("保存设置") { saveSettings() }
                            .accessibilityIdentifier("settings.save")
                    }
                } header: {
                    SettingsSectionHeader(title: "目录与月报", symbol: "chart.pie")
                }
            }

            Section {
                NavigationLink { BackupCenterView() } label: {
                    Label("备份与恢复", systemImage: "externaldrive.badge.timemachine")
                }.accessibilityIdentifier("settings.backup-center")
            } header: {
                SettingsSectionHeader(title: "同步与备份", symbol: "externaldrive")
            }

            Section("关于") {
                NavigationLink { GettingStartedGuide() } label: { Label("使用指南", systemImage: "book.closed") }
                    .accessibilityIdentifier("settings.guide")
                NavigationLink { AboutView() } label: { Label("关于应用", systemImage: "info.circle") }
                    .accessibilityIdentifier("settings.about")
                NavigationLink { PrivacyView() } label: { Label("数据隐私", systemImage: "hand.raised") }
                    .accessibilityIdentifier("settings.privacy")
            }
        }
        .nativeGroupedForm()
        .scrollContentBackground(.hidden)
        .background { AppBackdrop() }
        .nativeEditingBar(isEditing: editingSettings != nil) {
            Button { editingSettings = nil } label: { Image(systemName: "keyboard.chevron.compact.down") }
                .modifier(SecondaryActionStyle()).accessibilityLabel("收起键盘")
            Spacer()
            Button("完成") { editingSettings = nil; if settingsChanged { saveSettings() } }
                .modifier(PrimaryActionStyle())
        }
    }

    private var appearancePicker: some View {
        Group {
            Picker("显示模式", selection: $appearance) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }.accessibilityIdentifier("settings.appearance")
            Picker("应用语言", selection: $appLanguage) {
                Text("跟随系统").tag("system")
                Text("简体中文").tag("zh-Hans")
                Text("English").tag("en")
            }.accessibilityIdentifier("settings.language")
        }
    }
    #endif

    private func saveSettings() {
        var value = draft
        if exchangeRates.isAutomatic {
            value.usdRate = store.settings.usdRate
            value.jpyRate = store.settings.jpyRate
            value.exchangeRatesPerUSD = store.settings.exchangeRatesPerUSD
        }
        value.displayCurrency = store.settings.displayCurrency
        value.useCustomDisplayCurrency = store.settings.useCustomDisplayCurrency
        value.customDisplayCurrency = store.settings.customDisplayCurrency
        value.customCurrencyRatesPerUSD = store.settings.customCurrencyRatesPerUSD
        guard value.usdRate.isFinite, value.usdRate > 0, value.remindHours.isFinite, value.remindHours >= 0 else {
            store.errorMessage = "提前提醒小时数不能为负数。"; return
        }
        if store.updateSettings(value) { editing.acceptReplacement(store.settings); statusText = "设置已保存" }
    }
}
