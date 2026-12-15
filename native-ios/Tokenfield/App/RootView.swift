import SwiftUI
import TokenfieldCore
#if os(macOS)
import AppKit
#endif

struct RootView: View {
    #if os(macOS)
    let macEnvironmentBundle: MacPageEnvironmentBundle
    #endif
    @Environment(AppStore.self) private var store
    @Environment(NotificationService.self) private var notifications
    @Environment(CloudSyncService.self) private var cloud
    @Environment(FolderSyncService.self) private var folderSync
    @Environment(ExchangeRateStore.self) private var exchangeRates
    @Environment(BackupCenterStore.self) private var backupCenter
    @Environment(AppUpdateService.self) private var updateService
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @Environment(CodexMonitorStore.self) private var codexMonitor
    @Environment(AntigravityMonitorStore.self) private var antigravityMonitor
    @Environment(ClaudeCodeMonitorStore.self) private var claudeCodeMonitor
    @Environment(GeminiCLIMonitorStore.self) private var geminiCLIMonitor
    @Environment(CursorMonitorStore.self) private var cursorMonitor
    @Environment(AgentBridgeMonitorStore.self) private var agentBridge
    @Environment(CodexQuotaAlertStore.self) private var quotaAlerts
    @Environment(CodexQuotaResetReminderStore.self) private var quotaResetReminders
    @Environment(CodexQuotaHistoryStore.self) private var quotaHistory
    @State private var codexSignals = CodexDashboardSignals()
    @State private var containerCommand: MacPageContainerCommand?
    @State private var commandRevision = 0
    @Namespace private var sidebarRail
    #endif
    @State private var tab = 0
    @State private var settingsEditing = SettingsEditSession()
    @State private var newAccount: Account?
    @AppStorage("experience.welcome.completed.v1") private var welcomeCompleted = false
    @AppStorage("experience.onboarding.mac.v1.completed") private var macOnboardingCompleted = false
    @AppStorage("experience.welcome.test.completed.v1") private var testWelcomeCompleted = false
    @AppStorage("features.billing-planning.enabled.v1") private var billingPlanningEnabled = true
    @State private var checkedWelcome = false
    @State private var showingWelcome = false
    @State private var addAfterWelcome = false
    #if os(iOS)
    @AppStorage("mobile-usage-reminders") private var mobileUsageReminders = false
    #endif

    var body: some View {
        navigation
        .task { prepareWelcome() }
        #if DEBUG && os(macOS)
        .onAppear {
            if Bundle.main.bundleIdentifier == "space.lysandra.quotakeeper.localrun",
               let raw = ProcessInfo.processInfo.environment["TOKENFIELD_PREVIEW_TAB"],
               let initialTab = Int(raw) {
                tab = initialTab
            }
        }
        #endif
        .task { await refreshExchangeRate() }
        #if os(macOS)
        .task {
            if codexMonitor.isExplicitlyDisconnected {
                quotaResetReminders.updateContext(quota: nil, directory: nil, healthy: false, disconnected: true)
            }
            async let codexRestore: Void = codexMonitor.restore()
            async let agyRestore: Void = antigravityMonitor.restore()
            async let claudeRestore: Void = claudeCodeMonitor.restore()
            async let geminiRestore: Void = geminiCLIMonitor.restore()
            async let cursorRestore: Void = cursorMonitor.restore()
            async let bridgeRestore: Void = agentBridge.restore()
            _ = await (codexRestore, agyRestore, claudeRestore, geminiRestore, cursorRestore, bridgeRestore)
            autoImportLocalAccountsIfDetected()
            await quotaResetReminders.refresh()
        }
        .onChange(of: codexMonitor.hasHealthyLog) { _, _ in autoImportLocalAccountsIfDetected() }
        .onChange(of: antigravityMonitor.hasHealthyLog) { _, _ in autoImportLocalAccountsIfDetected() }
        .onChange(of: claudeCodeMonitor.hasHealthyLog) { _, _ in autoImportLocalAccountsIfDetected() }
        .onChange(of: codexMonitor.accountUsage.codex?.observedAt) { _, _ in autoImportLocalAccountsIfDetected() }
        .task {
            if notifications.codexNavigation.hasPendingRequest { openCodexQuota() }
        }
        .onChange(of: notifications.codexNavigation.revision) { _, _ in openCodexQuota() }
        #endif
        #if os(iOS)
        #if DEBUG && targetEnvironment(simulator)
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            guard arguments.contains("--ui-testing") else { return }
            if arguments.contains("--schedule-quota-test-notification") {
                await notifications.scheduleMobileQuotaTestNotification()
            }
            if arguments.contains("--quota-layout-fixture") { await connectQuotaLayoutFixture() }
        }
        #endif
        .onChange(of: notifications.mobileUsageNavigation, initial: true) { _, request in
            if request > 0 { tab = 4 }
        }
        .onChange(of: folderSync.sharedUsage) { _, usage in
            Task { await notifications.refreshMobileUsage(usage, enabled: mobileUsageReminders) }
        }
        .onChange(of: folderSync.folderName) { old, new in
            if old != new && new == nil {
                Task { await notifications.refreshMobileUsage(.init(), enabled: false) }
            }
        }
        #endif
        .sheet(isPresented: $showingWelcome, onDismiss: {
            rememberWelcomeDismissal()
            if addAfterWelcome {
                addAfterWelcome = false
                newAccount = .blank(catalog: store.catalog)
            }
        }) {
            WelcomeView(onAddAccount: { finishWelcome(addAccount: true) }, onDismiss: { finishWelcome(addAccount: false) })
        }
        .sheet(item: $newAccount) { AccountEditor(account: $0) }
        .task {
            if CloudSyncService.signedForCloudKit && folderSync.folderName == nil { await cloud.start(store: store) }
            else { await folderSync.start(store: store) }
        }
        .task { await backupCenter.start(store: store) }
        .task(id: store.revision) { await notifications.refresh(backup: store.backup) }
        .onChange(of: store.revision) { _, _ in
            Task { await cloud.localDataChanged(store: store) }
            Task { await folderSync.sync(store: store) }
            Task { await backupCenter.observe(store: store) }
        }
        .onChange(of: backupCenter.lastRestoreRevision) { _, revision in
            if revision != nil { settingsEditing.acceptReplacement(store.settings) }
        }
        .onChange(of: scenePhase) { _, phase in
            #if os(macOS)
            codexMonitor.setForeground(phase == .active)
            antigravityMonitor.setForeground(phase == .active)
            claudeCodeMonitor.setForeground(phase == .active)
            geminiCLIMonitor.setForeground(phase == .active)
            cursorMonitor.setForeground(phase == .active)
            agentBridge.setForeground(phase == .active)
            #endif
            if phase == .active {
                prepareWelcome()
                Task { await refreshExchangeRate() }
                Task {
                    await notifications.refresh(backup: store.backup)
                    #if os(macOS)
                    await quotaAlerts.refresh()
                    await quotaResetReminders.refresh()
                    await quotaHistory.refresh()
                    #endif
                    await cloud.syncNow(store: store)
                    await folderSync.sync(store: store)
                    #if os(iOS)
                    if folderSync.folderName != nil {
                        await notifications.refreshMobileUsage(folderSync.sharedUsage, enabled: mobileUsageReminders)
                    }
                    #endif
                    await backupCenter.refresh()
                }
            }
        }
        .onChange(of: billingPlanningEnabled) { _, enabled in
            if !enabled && (tab == 1 || tab == 2) {
                tab = 0
            }
        }
        .alert("需要处理", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("知道了", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    @ViewBuilder private var navigation: some View {
        #if os(macOS)
        NavigationSplitView {
            macSidebar
                .navigationSplitViewColumnWidth(min: 204, ideal: 224, max: 272)
        } detail: {
            let page = activeMacTab
            MacPageContainerRepresentable(
                activePage: page,
                allowedPages: Set(allowedMacTabs),
                reduceMotion: reduceMotion,
                command: containerCommand,
                environmentBundle: macEnvironmentBundle,
                onJumpToTab: { target in navigateTo(target) },
                pageBuilder: { pageID in AnyView(macPage(pageID)) },
                detailBuilder: { route in AnyView(macDetailDestination(route)) }
            )
            .background { ContinuumCanvasBackdrop(usesMaterial: false) }
            .modifier(TransparentWindowToolbarModifier())
            .tint(BrandPalette.accent)
        }
        .localizedNavigationTitle(macPageTitle)
        .navigationSplitViewStyle(.balanced)
        .background { MainWindowConfiguration().frame(width: 0, height: 0).accessibilityHidden(true) }
        .focusedSceneValue(\.navigateDestination, { navigateTo($0) })
        .focusedSceneValue(\.newAccountAction, billingPlanningEnabled ? { newAccount = .blank(catalog: store.catalog) } : nil)
        .focusedSceneValue(\.refreshAllAgentsAction, {
            Task {
                async let c: Void = codexMonitor.refresh()
                async let a: Void = antigravityMonitor.refresh()
                async let cl: Void = claudeCodeMonitor.refresh()
                async let g: Void = geminiCLIMonitor.refresh()
                async let cu: Void = cursorMonitor.refresh()
                async let ab: Void = agentBridge.refresh()
                await codexMonitor.refreshAccountQuota(force: true)
                _ = await (c, a, cl, g, cu, ab)
            }
        })
        .focusedSceneValue(\.openAboutAction, {
            navigateTo(3)
            sendContainerCommand(.push(page: 3, route: .about))
        })
        .focusedSceneValue(\.openGuideAction, {
            navigateTo(3)
            sendContainerCommand(.push(page: 3, route: .gettingStartedGuide))
        })
        .focusedSceneValue(\.checkUpdatesAction, {
            navigateTo(3)
            Task { await updateService.checkNow() }
        })
        .environment(\.tokenfieldJumpToTab, { target in
            navigateTo(target)
        })
        #else
        TabView(selection: $tab) {
            NavigationStack {
                HomeView(onShowReport: { tab = 2 }, onShowCompare: { tab = 1 }, onShowSettings: { tab = 3 }, onShowCodex: { tab = 4 })
            }
                .tabItem { Label("概览", systemImage: "square.grid.2x2") }.tag(0)
            NavigationStack { MobileQuotaView(onShowSettings: { tab = 3 }) }
                .tabItem { Label("额度", systemImage: "gauge.with.dots.needle.50percent") }.tag(4)
            if billingPlanningEnabled {
                NavigationStack { CompareView() }
                    .tabItem { Label("比价", systemImage: "chart.bar.xaxis") }.tag(1)
                NavigationStack { ReportView() }
                    .tabItem { Label("月报", systemImage: "doc.richtext") }.tag(2)
            }
            NavigationStack { SettingsView(editing: $settingsEditing, onOpenModeWizard: { showingWelcome = true }) }
                .tabItem { Label("设置", systemImage: "gearshape") }.tag(3)
        }
        #endif
    }

    #if os(macOS)
    private var activeMacTab: Int { normalizedMacTab(tab) }

    private func normalizedMacTab(_ raw: Int) -> Int {
        let migrated: Int
        switch raw {
        case 2: migrated = 1
        default: migrated = raw
        }
        return allowedMacTabs.contains(migrated) ? migrated : 0
    }

    private var allowedMacTabs: [Int] {
        var allowed = [0, 4, 10]
        if billingPlanningEnabled { allowed.append(1) }
        allowed.append(3)
        return allowed
    }

    private var macPageTitle: String {
        switch activeMacTab {
        case 1: "订阅账本"
        case 3: "设置"
        case 4: "实时进度"
        case 10: "GitHub 卡片"
        default: "概览"
        }
    }

    @ViewBuilder
    private func macPage(_ page: Int) -> some View {
        switch page {
        case 1:
            MacSubscriptionLedgerView()
        case 3:
            SettingsView(
                editing: $settingsEditing,
                onOpenModeWizard: { showingWelcome = true }
            )
        case 4:
            CodexDashboardHost(signals: codexSignals)
        case 10:
            GitHubCardSettingsView()
        default:
            HomeView(
                onShowReport: { navigateTo(1) },
                onShowCompare: { navigateTo(1) },
                onShowSettings: { navigateTo(3) },
                onShowCodex: { navigateTo(4) },
                onShowTrends: { notifications.codexNavigation.openTrends() }
            )
        }
    }

    private func sendContainerCommand(_ kind: MacPageContainerCommand.Kind) {
        commandRevision &+= 1
        containerCommand = MacPageContainerCommand(revision: commandRevision, kind: kind)
    }

    private func navigateTo(_ target: Int) {
        let destination = normalizedMacTab(target)
        if destination == activeMacTab {
            sendContainerCommand(.popToRoot(destination))
            return
        }
        withAnimation(TokenfieldMotion.selection(reduceMotion: reduceMotion)) {
            tab = destination
        }
    }

    @ViewBuilder
    private func macDetailDestination(_ route: MacDetailRoute) -> some View {
        switch route {
        case .codexApprovalReminders:
            CodexApprovalReminderSettings()
        case .aiServicesUsage:
            AIServicesUsageView()
        case .backupCenter(let openImport):
            BackupCenterView(openImportOnAppear: openImport)
        case .githubCard:
            GitHubCardSettingsView()
        case .pricingCatalog:
            PricingCatalogSettingsView(service: store.pricing)
        case .pricingSources:
            PricingSourcesView(catalog: store.catalog)
        case .gettingStartedGuide:
            GettingStartedGuide()
        case .about:
            AboutView()
        case .privacy:
            PrivacyView()
        case .disclaimer:
            DisclaimerView(catalog: store.catalog)
        }
    }

    private var macSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarBrandHeader
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sidebarSection("监测") {
                        ContinuumSidebarItem(
                            title: "概览",
                            symbol: "square.grid.2x2",
                            shortcut: "⌘1",
                            badgeText: nil,
                            livePulse: false,
                            isSelected: activeMacTab == 0,
                            selectionNamespace: sidebarRail
                        ) { navigateTo(0) }

                        SidebarLiveProgressItem(
                            isSelected: activeMacTab == 4,
                            selectionNamespace: sidebarRail
                        ) { navigateTo(4) }
                            .accessibilityIdentifier("sidebar.live-progress")
                    }

                    sidebarSection("分享") {
                        ContinuumSidebarItem(
                            title: "GitHub 卡片",
                            symbol: "chart.bar.doc.horizontal",
                            shortcut: "⌘3",
                            badgeText: nil,
                            livePulse: false,
                            isSelected: activeMacTab == 10,
                            selectionNamespace: sidebarRail
                        ) { navigateTo(10) }
                            .accessibilityIdentifier("sidebar.github-card")
                    }

                    if billingPlanningEnabled {
                        sidebarSection("账本") {
                            ContinuumSidebarItem(
                                title: "订阅账本",
                                symbol: "creditcard",
                                shortcut: "⌘4",
                                badgeText: store.accounts.isEmpty ? nil : "\(store.accounts.count)",
                                livePulse: false,
                                isSelected: activeMacTab == 1,
                                selectionNamespace: sidebarRail
                            ) { navigateTo(1) }
                        }
                    }

                    sidebarSection("偏好") {
                        ContinuumSidebarItem(
                            title: "设置",
                            symbol: "gearshape",
                            shortcut: "⌘,",
                            badgeText: nil,
                            livePulse: false,
                            isSelected: activeMacTab == 3,
                            selectionNamespace: sidebarRail
                        ) { navigateTo(3) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            Spacer(minLength: 8)
            SidebarLiveDock { navigateTo(4) }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var sidebarBrandHeader: some View {
        HStack(spacing: 10) {
            #if os(macOS)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            #else
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(BrandPalette.control.opacity(0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(BrandPalette.accent)
            }
            #endif
            VStack(alignment: .leading, spacing: 1) {
                Text("额度终端")
                    .font(.system(size: 14, weight: .bold))
                Text("TOKENFIELD")
                    .font(.system(size: 9.5, weight: .semibold, design: .default))
                    .tracking(1.0)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func sidebarSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(title))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
            content()
        }
    }

    private func autoImportLocalAccountsIfDetected() {
        guard billingPlanningEnabled else { return }
        let codexDetected = codexMonitor.hasHealthyLog
            || (codexMonitor.snapshot?.sessions.isEmpty == false)
            || codexMonitor.accountUsage.codex != nil
            || codexMonitor.accountUsage.codexWeekly != nil
        let agyDetected = antigravityMonitor.hasHealthyLog
            || (antigravityMonitor.snapshot?.sessions.isEmpty == false)
        let claudeDetected = claudeCodeMonitor.hasHealthyLog
            || (claudeCodeMonitor.snapshot?.sessions.isEmpty == false)
        store.autoImportDetectedLocalAccounts(
            codexDetected: codexDetected,
            antigravityDetected: agyDetected,
            claudeCodeDetected: claudeDetected
        )
    }

    private func openCodexQuota() {
        let navigation = notifications.codexNavigation
        guard navigation.hasPendingRequest else { return }
        if navigation.alertsSheetVisible && navigation.destination == .alerts {
            navigation.markHandled()
            return
        }
        guard navigation.alertsSheetVisible || !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        if navigation.destination == .settings || navigation.destination == .dispatch {
            navigateTo(3)
            navigation.markHandled()
            return
        }
        navigateTo(4)
        if navigation.destination == .alerts { codexSignals.alertsRequest &+= 1 }
        else if navigation.destination == .trends { codexSignals.trendsRequest &+= 1 }
        else { codexSignals.focusRequest &+= 1 }
        navigation.markHandled(prepareAlerts: navigation.destination == .alerts, prepareTrends: navigation.destination == .trends,
                               prepareQuota: navigation.destination == .quota)
    }
    #endif

    #if DEBUG && targetEnvironment(simulator)
    private func connectQuotaLayoutFixture() async {
        let folder = URL.temporaryDirectory.appendingPathComponent("TokenfieldQuotaFixture", isDirectory: true)
        let writer = UUID(uuidString: "b6db9df3-6041-4088-917c-97637659e461")!
        let now = Date()
        let month = now.formatted(.iso8601.year().month().dateSeparator(.dash))
        let gateway = SharedUsageSummary.Gateway(month: month, deepSeek: 1.25, claude: 12.75, limit: 100, observedAt: now, accounts: [
            "deepseek": .init(wallet: true, balance: 20.50, remaining: nil, today: 0.35),
            "claude": .init(wallet: false, balance: nil, remaining: 8.75, today: 1.40, resets: [
                "5h": now.addingTimeInterval(7200)
            ])
        ], daily: [
            .init(date: month + "-01", deepSeek: 0.35, claude: 1.40),
            .init(date: month + "-02", deepSeek: 0.90, claude: 11.35),
        ])
        let usage = SharedUsageSummary(gateway: gateway,
            codex: .init(remaining: 1, resetsAt: now.addingTimeInterval(3600), observedAt: now),
            codexWeekly: .init(remaining: 76.5, resetsAt: now.addingTimeInterval(3 * 86_400), observedAt: now))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FolderSyncExchange(folder: folder, writer: writer).publish([], usage: usage)
            await folderSync.connect(folder, store: store)
        } catch {
            assertionFailure("Quota UI fixture failed: \(error)")
        }
    }
    #endif

    private func prepareWelcome() {
        guard !checkedWelcome else { return }
        let arguments = ProcessInfo.processInfo.arguments
        let testing = arguments.contains("--ui-testing")
        if testing && arguments.contains("--reset-onboarding") { testWelcomeCompleted = false }
        guard !(testing && arguments.contains("--skip-onboarding")) else {
            checkedWelcome = true
            return
        }
        #if os(macOS)
        if MacLaunchAndDockManager.isSilentBackgroundLaunch() && !NSApp.isActive {
            return
        }
        checkedWelcome = true
        if testing {
            showingWelcome = WelcomePolicy.shouldPresent(
                backup: store.backup,
                completed: testWelcomeCompleted,
                hasLoadError: store.errorMessage != nil
            )
            if !showingWelcome && store.errorMessage == nil && !testWelcomeCompleted {
                rememberWelcomeDismissal()
            }
        } else {
            showingWelcome = !macOnboardingCompleted && store.errorMessage == nil
        }
        #else
        checkedWelcome = true
        showingWelcome = WelcomePolicy.shouldPresent(backup: store.backup,
            completed: testing ? testWelcomeCompleted : welcomeCompleted, hasLoadError: store.errorMessage != nil)
        if !showingWelcome && store.errorMessage == nil && !(testing ? testWelcomeCompleted : welcomeCompleted) {
            rememberWelcomeDismissal()
        }
        #endif
    }

    private func refreshExchangeRate() async {
        guard !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        await exchangeRates.refreshAllRatesIfNeeded(apply: store.applyExchangeRateTable)
    }

    private func finishWelcome(addAccount: Bool) {
        rememberWelcomeDismissal()
        showingWelcome = false
        #if os(macOS)
        if addAccount { newAccount = .blank(catalog: store.catalog) }
        #else
        addAfterWelcome = addAccount
        #endif
    }

    private func rememberWelcomeDismissal() {
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            testWelcomeCompleted = true
        } else {
            welcomeCompleted = true
            #if os(macOS)
            macOnboardingCompleted = true
            #endif
        }
    }
}

#if os(macOS)
private struct CodexDashboardHost: View {
    let signals: CodexDashboardSignals

    var body: some View {
        CodexDashboard(
            focusRequest: signals.focusRequest,
            alertsRequest: signals.alertsRequest,
            trendsRequest: signals.trendsRequest
        )
    }
}

private struct MacSubscriptionLedgerView: View {
    private enum Segment: String, CaseIterable, Hashable {
        case report
        case compare
    }

    @State private var segment: Segment = .report

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CohesiveSegmentedBar(
                    items: [
                        .init(Segment.report, title: "月度账单", symbol: "doc.richtext"),
                        .init(Segment.compare, title: "费用对比", symbol: "chart.bar.xaxis")
                    ],
                    selection: $segment
                )
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, 4)

            if segment == .report {
                ReportView()
            } else {
                CompareView()
            }
        }
        .background(Color.clear)
    }
}

private struct SidebarLiveProgressItem: View {
    @Environment(TelemetryHub.self) private var telemetryHub
    let isSelected: Bool
    let selectionNamespace: Namespace.ID
    let action: () -> Void

    var body: some View {
        let progress = telemetryHub.progress
        ContinuumSidebarItem(
            title: "实时进度", symbol: "waveform.path.ecg", shortcut: "⌘2",
            badgeText: progress.isActive ? String(progress.totalActiveCount) : nil,
            livePulse: progress.isActive, isSelected: isSelected,
            selectionNamespace: selectionNamespace, action: action
        )
    }
}

private struct SidebarLiveDock: View {
    @Environment(TelemetryHub.self) private var telemetryHub
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: () -> Void

    var body: some View {
        let progress = telemetryHub.progress
        let isActive = progress.isActive
        let accent: Color = {
            switch progress.activeTaskState?.phase {
            case .waitingForApproval, .waitingForInput: return .orange
            case .running, .none: return BrandPalette.accent
            }
        }()
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    ContinuumPulseDot(color: isActive ? accent : Color.secondary.opacity(0.5), active: isActive, dotSize: 6.5)
                    Group {
                        if isActive {
                            Text(LocalizedStringKey(progress.sourceHeadline))
                        } else {
                            Text("实时联动就绪")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    if isActive {
                        let stageTag: String = {
                            if progress.activeTaskState?.phase == .waitingForApproval { return "待审批" }
                            if progress.activeTaskState?.phase == .waitingForInput { return "待确认" }
                            if progress.totalActiveCount > 1 { return "\(progress.totalActiveCount) 并行" }
                            return progress.latestActivityKind?.capsuleLabel ?? "运行中"
                        }()
                        Text(LocalizedStringKey(stageTag))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.14), in: Capsule())
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                Group {
                    if isActive {
                        Text(LocalizedStringKey(progress.activityStepLabel))
                    } else if telemetryHub.connectedSourcesLabel.isEmpty {
                        Text("等待接入开发软件")
                    } else {
                        Text("已连接 \(telemetryHub.connectedSourcesLabel)")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .continuumGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .cohesiveInteractive(cornerRadius: 14)
        .animation(TokenfieldMotion.interactive(reduceMotion: reduceMotion), value: isActive)
    }
}

private struct ContinuumSidebarItem: View {
    let title: String
    let symbol: String
    let shortcut: String
    let badgeText: String?
    let livePulse: Bool
    let isSelected: Bool
    let selectionNamespace: Namespace.ID
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    if isSelected {
                        Capsule(style: .continuous)
                            .fill(BrandPalette.accent)
                            .frame(width: 3, height: 16)
                            .matchedGeometryEffect(id: "sidebar.rail", in: selectionNamespace)
                    } else {
                        Color.clear.frame(width: 3, height: 16)
                    }
                }

                Image(systemName: symbol)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? BrandPalette.accent : Color.secondary)
                    .frame(width: 18)

                Text(LocalizedStringKey(title))
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.84))

                Spacer(minLength: 4)

                if livePulse {
                    ContinuumPulseDot(color: BrandPalette.accent, active: true, dotSize: 6)
                }

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 10.5, weight: .semibold, design: .default))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? BrandPalette.accent : Color.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            (isSelected ? BrandPalette.accent.opacity(0.14) : Color.primary.opacity(0.07)),
                            in: Capsule()
                        )
                } else if isHovered {
                    Text(shortcut)
                        .font(.system(size: 10, weight: .medium, design: .default))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(BrandPalette.accent.opacity(scheme == .dark ? 0.22 : 0.13))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(BrandPalette.accent.opacity(scheme == .dark ? 0.32 : 0.20), lineWidth: 0.75)
                        )
                        .matchedGeometryEffect(id: "sidebar.pill", in: selectionNamespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055))
                }
            }
            .offset(x: !isSelected && isHovered && !reduceMotion ? 2 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(TokenfieldMotion.interactive(reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif

struct AppBackdrop: View {
    var body: some View {
        ContinuumCanvasBackdrop()
    }
}

#if os(macOS)
enum MacDetailRoute: Hashable {
    case codexApprovalReminders
    case aiServicesUsage
    case backupCenter(openImport: Bool = false)
    case githubCard
    case pricingCatalog
    case pricingSources
    case gettingStartedGuide
    case about
    case privacy
    case disclaimer
}

private struct TransparentWindowToolbarModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}
#endif

private struct PageActiveKey: EnvironmentKey {
    static let defaultValue = true
}

private struct JumpToTabKey: EnvironmentKey {
    static let defaultValue: ((Int) -> Void)? = nil
}

private struct StartWalkthroughKey: EnvironmentKey {
    static let defaultValue: ((Int) -> Void)? = nil
}

extension EnvironmentValues {
    var isPageActive: Bool {
        get { self[PageActiveKey.self] }
        set { self[PageActiveKey.self] = newValue }
    }

    var tokenfieldJumpToTab: ((Int) -> Void)? {
        get { self[JumpToTabKey.self] }
        set { self[JumpToTabKey.self] = newValue }
    }

    var tokenfieldStartWalkthrough: ((Int) -> Void)? {
        get { self[StartWalkthroughKey.self] }
        set { self[StartWalkthroughKey.self] = newValue }
    }
}
