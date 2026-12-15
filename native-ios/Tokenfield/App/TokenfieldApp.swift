import SwiftUI
import TokenfieldCore
#if os(macOS)
import AppKit
import QuartzCore

@MainActor
private final class BackgroundMaintenanceCoordinator {
    private var periodicTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var isStarted = false
    private var inFlight = false
    private var cycleHandler: (@MainActor () async -> Void)?

    func configure(cycleHandler: @escaping @MainActor () async -> Void) {
        self.cycleHandler = cycleHandler
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleWakeCheck()
            }
        }

        periodicTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            while !Task.isCancelled {
                await self?.runCycle()
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
    }

    private func scheduleWakeCheck() {
        wakeTask?.cancel()
        wakeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            await self?.runCycle()
        }
    }

    private func runCycle() async {
        guard !inFlight, let handler = cycleHandler else { return }
        inFlight = true
        defer { inFlight = false }
        await handler()
    }

    func stop() {
        isStarted = false
        periodicTask?.cancel()
        periodicTask = nil
        wakeTask?.cancel()
        wakeTask = nil
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }
}

@MainActor
private final class TokenfieldApplicationDelegate: NSObject, NSApplicationDelegate {
    private weak var connectedMonitor: CodexMonitorStore?
    private weak var connectedAntigravity: AntigravityMonitorStore?
    private weak var connectedClaudeCode: ClaudeCodeMonitorStore?
    private var liveCapsule: LiveIslandStatusItemController?
    private let backgroundMaintenance = BackgroundMaintenanceCoordinator()
    #if TOKENFIELD_MAC_LIVE_ACTIVITY
    // The type itself is unavailable before 27.3; stored properties cannot be availability-gated.
    private var liveActivityStorage: AnyObject?
    @available(macOS 27.3, *)
    private var liveActivity: CodexLiveActivityController? {
        liveActivityStorage as? CodexLiveActivityController
    }
    private var finishingForTermination = false
    #endif

    static var pendingBootstrap: ((TokenfieldApplicationDelegate) -> Void)?

    private var onEnsureMainWindow: (() -> Void)?
    private var isBackgroundOnlyLaunch = false
    private var hasBootstrappedMonitors = false
    private var deferredBootstrap: (() -> Void)?

    func setMainWindowOpener(_ opener: @escaping () -> Void) {
        onEnsureMainWindow = opener
    }

    func registerBootstrap(_ action: @escaping () -> Void) {
        deferredBootstrap = action
        if !hasBootstrappedMonitors {
            action()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        isBackgroundOnlyLaunch = MacLaunchAndDockManager.isSilentBackgroundLaunch()
        MacLaunchAndDockManager.shared.startDynamicDockPolicyMonitoring()
        Self.pendingBootstrap?(self)
        if !hasBootstrappedMonitors {
            deferredBootstrap?()
        }
        if isBackgroundOnlyLaunch {
            hideInitialMainWindowsForBackgroundLaunch()
            DispatchQueue.main.async { [weak self] in
                self?.hideInitialMainWindowsForBackgroundLaunch()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.isBackgroundOnlyLaunch else { return }
                self.hideInitialMainWindowsForBackgroundLaunch()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bringMainWindowToFront()
        return false
    }

    private func hideInitialMainWindowsForBackgroundLaunch() {
        for window in NSApp.windows where window.canBecomeMain && !window.isSheet && !(window is NSPanel) {
            window.orderOut(nil)
        }
    }

    private func bringMainWindowToFront() {
        isBackgroundOnlyLaunch = false
        MacLaunchAndDockManager.shared.ensureRegularPolicyForVisibleWindow()
        NSApp.activate(ignoringOtherApps: true)
        if let mainWin = NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet && !($0 is NSPanel) }) {
            if mainWin.isMiniaturized { mainWin.deminiaturize(nil) }
            mainWin.makeKeyAndOrderFront(nil)
        } else {
            onEnsureMainWindow?()
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                if let mainWin = NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet && !($0 is NSPanel) }) {
                    mainWin.makeKeyAndOrderFront(nil)
                }
            }
        }
    }

    func connectLiveMonitors(
        store: AppStore,
        exchangeRates: ExchangeRateStore,
        githubCard: GitHubCardPublisherStore,
        codex monitor: CodexMonitorStore,
        antigravity: AntigravityMonitorStore,
        claudeCode: ClaudeCodeMonitorStore,
        geminiCLI: GeminiCLIMonitorStore,
        cursorMonitor: CursorMonitorStore,
        agentBridge: AgentBridgeMonitorStore,
        thirdPartyPricing: ThirdPartyAgentPricingStore,
        telemetryHub: TelemetryHub,
        wasteGuard: CodexQuotaWasteGuardStore,
        agentVisibility: AgentVisibilityPreferences,
        folderSync: FolderSyncService,
        statusBar: CodexStatusBarController,
        navigation: CodexNotificationNavigation,
        islandPreferences: DynamicIslandPreferences,
        publishCrossDeviceDigest: @escaping @MainActor () -> Void
    ) {
        guard connectedMonitor !== monitor || connectedAntigravity !== antigravity || connectedClaudeCode !== claudeCode else { return }
        hasBootstrappedMonitors = true
        connectedMonitor = monitor
        connectedAntigravity = antigravity
        connectedClaudeCode = claudeCode

        statusBar.onEnsureMainWindow = { [weak self] in
            self?.bringMainWindowToFront()
        }

        if liveCapsule == nil {
            let capsule = LiveIslandStatusItemController(
                onOpenDashboard: { [weak self] in
                    self?.bringMainWindowToFront()
                    navigation.openQuota()
                },
                onOpenSettings: { [weak self] in
                    self?.bringMainWindowToFront()
                    navigation.openSettings()
                },
                onRequestRefresh: { [weak monitor, weak antigravity, weak claudeCode, weak geminiCLI, weak cursorMonitor, weak agentBridge] in
                    let codexRef = monitor
                    let agyRef = antigravity
                    let claudeRef = claudeCode
                    let geminiRef = geminiCLI
                    let cursorRef = cursorMonitor
                    let bridgeRef = agentBridge
                    Task {
                        async let agy: Void = agyRef?.refresh() ?? ()
                        async let claude: Void = claudeRef?.refresh() ?? ()
                        async let gemini: Void = geminiRef?.refresh() ?? ()
                        async let cursor: Void = cursorRef?.refresh() ?? ()
                        async let bridge: Void = bridgeRef?.refresh() ?? ()
                        async let codexLogs: Void = codexRef?.refresh() ?? ()
                        await codexRef?.refreshAccountQuota(force: true)
                        _ = await (agy, claude, gemini, cursor, bridge, codexLogs)
                    }
                },
                onQuitApp: {
                    NSApp.terminate(nil)
                },
                publishStatus: { [weak islandPreferences] active, text in
                    guard let islandPreferences,
                          islandPreferences.mode == .menuBarCapsule || islandPreferences.mode == .menuBarOnTask else { return }
                    islandPreferences.isNativeActive = active
                    islandPreferences.areSystemActivitiesEnabled = true
                    islandPreferences.statusText = text
                }
            )
            capsule.setMode(islandPreferences.mode, autoHideWhenIdle: islandPreferences.autoHideWhenIdle)
            liveCapsule = capsule
        }

        #if TOKENFIELD_MAC_LIVE_ACTIVITY
        if #available(macOS 27.3, *), liveActivity == nil {
            let controller = CodexLiveActivityController(
                publishActive: { [weak statusBar] active in
                    statusBar?.setSystemActivityActive(active)
                },
                publishStatus: { [weak islandPreferences] active, enabled, text in
                    guard let islandPreferences, islandPreferences.mode == .systemLiveActivity else { return }
                    islandPreferences.isNativeActive = active
                    islandPreferences.areSystemActivitiesEnabled = enabled
                    islandPreferences.statusText = text
                }
            )
            controller.setMode(islandPreferences.mode)
            liveActivityStorage = controller
        }
        #endif

        islandPreferences.onPreview = { [weak self, weak islandPreferences] in
            guard let self, let mode = islandPreferences?.mode else { return }
            switch mode {
            case .menuBarCapsule, .menuBarOnTask:
                self.liveCapsule?.triggerPreview()
            case .systemLiveActivity:
                #if TOKENFIELD_MAC_LIVE_ACTIVITY
                if #available(macOS 27.3, *) {
                    self.liveActivity?.triggerPreview()
                }
                #endif
            case .disabled:
                islandPreferences?.isNativeActive = false
                islandPreferences?.statusText = "请先选择一个灵动胶囊或实时活动模式"
            }
        }

        let syncAll: @MainActor () -> Void = { [weak self, weak statusBar, weak store, weak monitor, weak antigravity, weak claudeCode, weak geminiCLI, weak cursorMonitor, weak agentBridge, weak thirdPartyPricing, weak telemetryHub, weak wasteGuard, weak agentVisibility, weak islandPreferences] in
            guard let monitor else { return }
            let now = Date()
            let showCodex = agentVisibility?.isEnabled(.codex) ?? true
            let showAgy = agentVisibility?.isEnabled(.antigravity) ?? true
            let showClaude = agentVisibility?.isEnabled(.claudeCode) ?? true
            let showGemini = agentVisibility?.isEnabled(.geminiCLI) ?? true
            let showCursor = agentVisibility?.isEnabled(.cursor) ?? true

            let codexSnap = showCodex ? monitor.snapshot : nil
            let codexHealthy = showCodex && monitor.hasHealthyLog
            let codexUsage = showCodex ? monitor.accountUsage : SharedUsageSummary()
            let agySnap = showAgy ? antigravity?.snapshot : nil
            let agyHealthy = showAgy && (antigravity?.hasHealthyLog == true)
            let claudeSnap = showClaude ? claudeCode?.snapshot : nil
            let claudeHealthy = showClaude && (claudeCode?.hasHealthyLog == true)
            let geminiSnap = showGemini ? geminiCLI?.snapshot : nil
            let geminiHealthy = showGemini && (geminiCLI?.hasHealthyLog == true)
            let cursorSnap = showCursor ? cursorMonitor?.snapshot : nil
            let cursorHealthy = showCursor && (cursorMonitor?.hasHealthyLog == true)
            let thirdPartyReports = (agentBridge?.reports ?? [])
                .filter { agentVisibility?.isEnabled($0.source) ?? true }
                .map { report -> AgentBridgeReport in
                    guard let customName = agentVisibility?.displayName(for: report.source) else { return report }
                    return report.withDisplayName(customName)
                }

            statusBar?.update(
                snapshot: codexSnap,
                connected: codexHealthy,
                accountUsage: codexUsage,
                antigravitySnapshot: agySnap,
                antigravityConnected: agyHealthy,
                claudeCodeSnapshot: claudeSnap,
                claudeCodeConnected: claudeHealthy
            )
            let progress = telemetryHub?.update(
                codexSnapshot: codexSnap,
                codexConnected: codexHealthy,
                antigravitySnapshot: agySnap,
                antigravityConnected: agyHealthy,
                claudeCodeSnapshot: claudeSnap,
                claudeCodeConnected: claudeHealthy,
                geminiCLISnapshot: geminiSnap,
                geminiCLIConnected: geminiHealthy,
                cursorSnapshot: cursorSnap,
                cursorConnected: cursorHealthy,
                thirdPartyReports: thirdPartyReports,
                accountUsage: codexUsage,
                now: now
            ) ?? DevLiveProgressSnapshot.make(
                codexSnapshot: codexSnap,
                codexConnected: codexHealthy,
                antigravitySnapshot: agySnap,
                antigravityConnected: agyHealthy,
                claudeCodeSnapshot: claudeSnap,
                claudeCodeConnected: claudeHealthy,
                geminiCLISnapshot: geminiSnap,
                geminiCLIConnected: geminiHealthy,
                cursorSnapshot: cursorSnap,
                cursorConnected: cursorHealthy,
                thirdPartySessions: thirdPartyReports.flatMap(\.sessions),
                accountUsage: codexUsage,
                now: now
            )
            if showCodex {
                wasteGuard?.evaluate(summary: progress.statusSummary)
            }
            let connectedLabel = telemetryHub?.connectedSourcesLabel ?? ""

            let thirdPartyTodaySpendLabels: [String: String] = {
                guard let store, let thirdPartyPricing else { return [:] }
                var map: [String: String] = [:]
                for report in thirdPartyReports {
                    guard let today = report.usage(for: now),
                          let resolved = thirdPartyPricing.resolveDayCost(
                            usage: today,
                            report: report,
                            catalog: store.catalog,
                            settings: store.settings
                          ) else { continue }
                    map[report.id] = AgentBridgeUsageLabels.formattedCost(resolved, settings: store.settings)
                }
                return map
            }()

            let currentMode = islandPreferences?.mode ?? .menuBarCapsule
            statusBar?.setLiveCapsuleActive(currentMode == .menuBarCapsule || currentMode == .menuBarOnTask)
            self?.liveCapsule?.setMode(currentMode, autoHideWhenIdle: islandPreferences?.autoHideWhenIdle ?? true)
            self?.liveCapsule?.update(
                progress: progress,
                codexSnapshot: codexSnap,
                codexConnected: codexHealthy,
                antigravitySnapshot: agySnap,
                antigravityConnected: agyHealthy,
                claudeCodeSnapshot: claudeSnap,
                claudeCodeConnected: claudeHealthy,
                geminiCLISnapshot: geminiSnap,
                geminiCLIConnected: geminiHealthy,
                cursorSnapshot: cursorSnap,
                cursorConnected: cursorHealthy,
                thirdPartyReports: thirdPartyReports,
                thirdPartyTodaySpendLabels: thirdPartyTodaySpendLabels,
                connectedSources: connectedLabel,
                enabledSources: agentVisibility?.enabledSources ?? DevTaskSource.allCases,
                shortTagResolver: { [weak agentVisibility] source in
                    agentVisibility?.shortTag(for: source) ?? AgentVisibilityPreferences.defaultShortTag(for: source)
                }
            )

            #if TOKENFIELD_MAC_LIVE_ACTIVITY
            if #available(macOS 27.3, *) {
                self?.liveActivity?.setMode(currentMode)
                self?.liveActivity?.update(progress: progress, connectedSources: connectedLabel)
            } else if currentMode == .systemLiveActivity {
                islandPreferences?.isNativeActive = false
                islandPreferences?.statusText = "当前 macOS 版本不支持系统原生实时活动（需要 macOS 27.3+）"
            }
            #else
            if currentMode == .systemLiveActivity {
                islandPreferences?.isNativeActive = false
                islandPreferences?.statusText = "当前构建未启用 macOS 27.3 系统实时活动"
            }
            #endif

            if currentMode == .disabled {
                islandPreferences?.isNativeActive = false
                islandPreferences?.areSystemActivitiesEnabled = true
                islandPreferences?.statusText = "已关闭菜单栏灵动胶囊与系统实时活动"
            }
        }

        monitor.onStatusChange = syncAll
        antigravity.onStatusChange = syncAll
        claudeCode.onStatusChange = syncAll
        geminiCLI.onStatusChange = syncAll
        cursorMonitor.onStatusChange = syncAll
        agentBridge.onStatusChange = syncAll
        thirdPartyPricing.onChange = { syncAll() }
        islandPreferences.onChange = { syncAll() }
        agentVisibility.onChange = { syncAll() }

        backgroundMaintenance.configure { [weak store, weak exchangeRates, weak githubCard, weak monitor, weak antigravity, weak claudeCode, weak geminiCLI, weak cursorMonitor, weak agentBridge, weak thirdPartyPricing, weak agentVisibility] in
            guard let store, let exchangeRates, let githubCard, let monitor, let antigravity,
                  let claudeCode, let geminiCLI, let cursorMonitor, let agentBridge,
                  let thirdPartyPricing, let agentVisibility else { return }
            if !ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                await exchangeRates.refreshAllRatesIfNeeded(apply: store.applyExchangeRateTable)
            }
            publishCrossDeviceDigest()
            let enabledThirdPartyReports = agentBridge.reports
                .filter { agentVisibility.isEnabled($0.source) }
                .map { $0.withDisplayName(agentVisibility.displayName(for: $0.source)) }
            let enabledDiscoveredAgents = agentBridge.discoveredAgents
                .filter { agentVisibility.isEnabled($0.source) }
                .map { agent -> DiscoveredThirdPartyAgent in
                    var copy = agent
                    copy.displayName = agentVisibility.displayName(for: agent.source)
                    return copy
                }
            let availableThirdParty = githubCard.availableThirdPartyAgents(
                from: enabledThirdPartyReports,
                discovered: enabledDiscoveredAgents
            )
            await githubCard.evaluateDailyAutoPublishIfNeeded(availableThirdPartyAgents: availableThirdParty) {
                GitHubCardAggregationInput(
                    codexSnapshot: monitor.snapshot,
                    antigravitySnapshot: antigravity.snapshot,
                    claudeCodeSnapshot: claudeCode.snapshot,
                    geminiCLISnapshot: geminiCLI.snapshot,
                    cursorSnapshot: cursorMonitor.snapshot,
                    thirdPartyReports: enabledThirdPartyReports,
                    thirdPartyPricing: thirdPartyPricing.configs,
                    accounts: store.accounts,
                    usages: store.usage,
                    catalog: store.catalog,
                    settings: store.settings
                )
            }
        }
        if !ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            backgroundMaintenance.start()
        }
        syncAll()
    }

    #if TOKENFIELD_MAC_LIVE_ACTIVITY
    func applicationDidBecomeActive(_ notification: Notification) {
        if #available(macOS 27.3, *) { liveActivity?.didBecomeActive() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        backgroundMaintenance.stop()
        liveCapsule?.finish()
        guard #available(macOS 27.3, *), let liveActivity else { return .terminateNow }
        guard !finishingForTermination else { return .terminateLater }
        finishingForTermination = true
        Task {
            await liveActivity.finish()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    #else
    func applicationWillTerminate(_ notification: Notification) {
        backgroundMaintenance.stop()
        liveCapsule?.finish()
    }
    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        Bundle.main.bundleIdentifier == "space.lysandra.quotakeeper.localrun"
    }
}
#endif

@main
struct TokenfieldApp: App {
    @State private var store: AppStore
    @State private var notifications: NotificationService
    @State private var backupCenter: BackupCenterStore
    @State private var cloud = CloudSyncService()
    @State private var folderSync = FolderSyncService()
    @State private var exchangeRates = ExchangeRateStore()
    @State private var agentVisibility = AgentVisibilityPreferences()
    @State private var updateService = AppUpdateService()
    @AppStorage("appearance") private var appearance = "system"
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(TokenfieldApplicationDelegate.self) private var applicationDelegate
    @State private var codexMonitor: CodexMonitorStore
    @State private var antigravityMonitor: AntigravityMonitorStore
    @State private var claudeCodeMonitor: ClaudeCodeMonitorStore
    @State private var geminiCLIMonitor = GeminiCLIMonitorStore()
    @State private var cursorMonitor = CursorMonitorStore()
    @State private var agentBridge = AgentBridgeMonitorStore()
    @State private var thirdPartyPricing = ThirdPartyAgentPricingStore()
    @State private var telemetryHub = TelemetryHub()
    @State private var quotaAlerts: CodexQuotaAlertStore
    @State private var quotaResetReminders: CodexQuotaResetReminderStore
    @State private var quotaWasteGuard: CodexQuotaWasteGuardStore
    @State private var approvalReminders: CodexApprovalReminderStore
    @State private var quotaHistory: CodexQuotaHistoryStore
    @State private var heatmapCache = ActivityHeatmapCache()
    @State private var codexStatusBar: CodexStatusBarController
    @State private var islandPreferences = DynamicIslandPreferences()
    @State private var githubCard = GitHubCardPublisherStore()
    #endif

    init() {
        let notifications = NotificationService()
        _notifications = State(initialValue: notifications)
        #if os(macOS)
        let alerts = CodexQuotaAlertStore(transport: notifications.quotaTransport())
        let resets = CodexQuotaResetReminderStore(transport: notifications.quotaTransport())
        _quotaWasteGuard = State(initialValue: CodexQuotaWasteGuardStore(transport: notifications.quotaTransport()))
        _approvalReminders = State(initialValue: CodexApprovalReminderStore(transport: notifications.quotaTransport()))
        let history = CodexQuotaHistoryStore(transport: notifications.quotaTransport())
        alerts.onSourceReconfirmed = { [weak history, weak resets] in
            await resets?.reconfirmSource()
            if let history, history.currentScope != nil { _ = await history.reconfirmSource() }
        }
        let isolatedQA = ProcessInfo.processInfo.environment["TOKENFIELD_ISOLATED_QA"] == "1"
        let monitor: CodexMonitorStore
        if isolatedQA {
            monitor = CodexMonitorStore()
        } else {
            monitor = CodexMonitorStore(accountUsageReader: { try await DispatchReader().codexUsage() })
        }
        let antigravity = AntigravityMonitorStore()
        let claudeCode = ClaudeCodeMonitorStore()
        let statusBar = CodexStatusBarController(navigation: notifications.codexNavigation)
        monitor.onQuotaContextChange = { [weak alerts, weak resets, weak history, weak monitor] quota, directory, healthy in
            alerts?.updateContext(quota: quota, directory: directory, healthy: healthy)
            resets?.updateContext(
                quota: quota,
                directory: directory,
                healthy: healthy,
                disconnected: monitor?.isExplicitlyDisconnected == true,
                accountUsage: monitor?.accountUsage ?? .init()
            )
            history?.updateContext(quota: quota, directory: directory, healthy: healthy)
        }
        statusBar.onRequestRefresh = { [weak monitor] force in
            Task { await monitor?.refreshAccountQuota(force: force) }
        }
        _codexStatusBar = State(initialValue: statusBar)
        _quotaAlerts = State(initialValue: alerts)
        _quotaResetReminders = State(initialValue: resets)
        _quotaHistory = State(initialValue: history)
        _codexMonitor = State(initialValue: monitor)
        _antigravityMonitor = State(initialValue: antigravity)
        _claudeCodeMonitor = State(initialValue: claudeCode)
        #endif
        let arguments = ProcessInfo.processInfo.arguments
        let testing = arguments.contains("--ui-testing")
        #if DEBUG && targetEnvironment(simulator)
        if testing, arguments.contains("--quota-layout-fixture"),
           let defaults = UserDefaults(suiteName: "tokenfield-quota-ui-fixture") {
            _folderSync = State(initialValue: FolderSyncService(defaults: defaults))
        }
        #endif
        let directory = URL.applicationSupportDirectory.appendingPathComponent("Tokenfield", isDirectory: true)
        let file = directory.appendingPathComponent(testing ? "ui-tests.json" : "data.json")
        if testing && arguments.contains("--reset-ui-data") { try? FileManager.default.removeItem(at: file) }
        _store = State(initialValue: AppStore(fileURL: file))
        let archives = directory.appendingPathComponent(testing ? "ui-tests.Backups-v1" : "Backups-v1", isDirectory: true)
        _backupCenter = State(initialValue: BackupCenterStore(repository: BackupArchiveRepository(directory: archives)))
        #if os(macOS)
        let gemini = _geminiCLIMonitor.wrappedValue
        let cursor = _cursorMonitor.wrappedValue
        let bridge = _agentBridge.wrappedValue
        let pricingStore = _thirdPartyPricing.wrappedValue
        let hub = _telemetryHub.wrappedValue
        let wasteGuard = _quotaWasteGuard.wrappedValue
        let visibility = _agentVisibility.wrappedValue
        let sync = _folderSync.wrappedValue
        let rates = _exchangeRates.wrappedValue
        let cardPublisher = _githubCard.wrappedValue
        let appStore = _store.wrappedValue
        let island = _islandPreferences.wrappedValue
        let approval = _approvalReminders.wrappedValue
        let publishDigest: @MainActor () -> Void = { [weak appStore, weak monitor, weak history, weak sync] in
            guard let appStore, let monitor, let history, let sync else { return }
            Self.publishCrossDeviceDigest(
                store: appStore,
                codexMonitor: monitor,
                quotaHistory: history,
                folderSync: sync
            )
        }
        TokenfieldApplicationDelegate.pendingBootstrap = { delegate in
            delegate.connectLiveMonitors(
                store: appStore,
                exchangeRates: rates,
                githubCard: cardPublisher,
                codex: monitor,
                antigravity: antigravity,
                claudeCode: claudeCode,
                geminiCLI: gemini,
                cursorMonitor: cursor,
                agentBridge: bridge,
                thirdPartyPricing: pricingStore,
                telemetryHub: hub,
                wasteGuard: wasteGuard,
                agentVisibility: visibility,
                folderSync: sync,
                statusBar: statusBar,
                navigation: notifications.codexNavigation,
                islandPreferences: island,
                publishCrossDeviceDigest: publishDigest
            )
            statusBar.startAfterWindow()
            approval.start()
        }
        Task { @MainActor in
            async let c: Void = monitor.restore()
            async let a: Void = antigravity.restore()
            async let cl: Void = claudeCode.restore()
            async let g: Void = gemini.restore()
            async let cu: Void = cursor.restore()
            async let b: Void = bridge.restore()
            _ = await (c, a, cl, g, cu, b)
        }
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        Window("额度终端", id: "tokenfield-main") {
            #if DEBUG
            if Bundle.main.bundleIdentifier == "space.lysandra.quotakeeper.localrun",
               ProcessInfo.processInfo.environment["TOKENFIELD_PREVIEW_SCREEN"] == "quota-trend" {
                CodexQuotaTrendPreviewHost()
            } else {
                mainWindow
            }
            #else
            mainWindow
            #endif
        }
        .defaultSize(width: 1100, height: 780)
        .commands { DesktopCommands() }
        #else
        WindowGroup(id: "tokenfield-main") {
            mainWindow
        }
        #endif
    }

    private var rootContent: RootView {
        #if os(macOS)
        RootView(
            macEnvironmentBundle: MacPageEnvironmentBundle(
                store: store,
                notifications: notifications,
                cloud: cloud,
                folderSync: folderSync,
                exchangeRates: exchangeRates,
                backupCenter: backupCenter,
                updateService: updateService,
                codexMonitor: codexMonitor,
                antigravityMonitor: antigravityMonitor,
                claudeCodeMonitor: claudeCodeMonitor,
                geminiCLIMonitor: geminiCLIMonitor,
                cursorMonitor: cursorMonitor,
                agentBridge: agentBridge,
                thirdPartyPricing: thirdPartyPricing,
                telemetryHub: telemetryHub,
                quotaAlerts: quotaAlerts,
                quotaResetReminders: quotaResetReminders,
                quotaHistory: quotaHistory,
                quotaWasteGuard: quotaWasteGuard,
                approvalReminders: approvalReminders,
                agentVisibility: agentVisibility,
                menuBarPreferences: codexStatusBar.preferences,
                islandPreferences: islandPreferences,
                githubCard: githubCard,
                heatmapCache: heatmapCache
            )
        )
        #else
        RootView()
        #endif
    }

    private var mainWindow: some View {
        rootContent
            .environment(store)
            .environment(notifications)
            .environment(cloud)
            .environment(folderSync)
            .environment(exchangeRates)
            .environment(backupCenter)
            .environment(agentVisibility)
            .environment(updateService)
            #if os(macOS)
            .environment(codexMonitor)
            .environment(antigravityMonitor)
            .environment(claudeCodeMonitor)
            .environment(geminiCLIMonitor)
            .environment(cursorMonitor)
            .environment(agentBridge)
            .environment(thirdPartyPricing)
            .environment(telemetryHub)
            .environment(quotaAlerts)
            .environment(quotaResetReminders)
            .environment(quotaWasteGuard)
            .environment(approvalReminders)
            .environment(quotaHistory)
            .environment(heatmapCache)
            .environment(codexStatusBar.preferences)
            .environment(islandPreferences)
            .environment(githubCard)
            .task {
                applicationDelegate.setMainWindowOpener {
                    openWindow(id: "tokenfield-main")
                }
                applicationDelegate.registerBootstrap {
                    applicationDelegate.connectLiveMonitors(
                        store: store,
                        exchangeRates: exchangeRates,
                        githubCard: githubCard,
                        codex: codexMonitor,
                        antigravity: antigravityMonitor,
                        claudeCode: claudeCodeMonitor,
                        geminiCLI: geminiCLIMonitor,
                        cursorMonitor: cursorMonitor,
                        agentBridge: agentBridge,
                        thirdPartyPricing: thirdPartyPricing,
                        telemetryHub: telemetryHub,
                        wasteGuard: quotaWasteGuard,
                        agentVisibility: agentVisibility,
                        folderSync: folderSync,
                        statusBar: codexStatusBar,
                        navigation: notifications.codexNavigation,
                        islandPreferences: islandPreferences,
                        publishCrossDeviceDigest: { publishCrossDeviceDigest() }
                    )
                    codexStatusBar.startAfterWindow()
                }
            }
            .task { approvalReminders.start() }
            .onChange(of: codexMonitor.accountUsage) { _, _ in
                publishCrossDeviceDigest()
            }
            #endif
            .tint(BrandPalette.control)
            .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
            .animation(.easeInOut(duration: 0.26), value: BrandThemeStore.shared.tone)
            .animation(.easeInOut(duration: 0.22), value: BrandThemeStore.shared.customHex)
            #if os(macOS)
            .onChange(of: appearance) { _, _ in
                Self.animateWindowAppearanceCrossfade()
            }
            #endif
    }

    #if os(macOS)
    private func publishCrossDeviceDigest() {
        Self.publishCrossDeviceDigest(
            store: store,
            codexMonitor: codexMonitor,
            quotaHistory: quotaHistory,
            folderSync: folderSync
        )
    }

    private static func publishCrossDeviceDigest(
        store: AppStore,
        codexMonitor: CodexMonitorStore,
        quotaHistory: CodexQuotaHistoryStore,
        folderSync: FolderSyncService
    ) {
        let now = Date()
        let heatmap = QuotaHeatmapEngine.build(
            observations: quotaHistory.observations,
            usages: store.usage,
            weeks: 12,
            now: now
        )
        let heatmapSnapshot = SharedUsageSummary.HeatmapSnapshot(
            weeks: heatmap.weeks,
            activeDaysCount: heatmap.activeDaysCount,
            currentStreakDays: heatmap.currentStreakDays,
            totalCapHits: heatmap.totalCapHits,
            peakHourLabel: heatmap.peakHourLabel,
            levels: heatmap.cells.map(\.level),
            observedAt: now
        )

        let codexSummary = CodexStatusSummary.make(
            snapshot: codexMonitor.snapshot,
            connected: codexMonitor.snapshot != nil || codexMonitor.accountUsage.codex != nil || codexMonitor.accountUsage.codexWeekly != nil,
            accountUsage: codexMonitor.accountUsage,
            now: now
        )
        let codexFive = codexSummary.fiveHour?.observation ?? folderSync.sharedUsage.codex
        let codexWeek = codexSummary.weekly?.observation ?? folderSync.sharedUsage.codexWeekly

        folderSync.publishInsights(budget: nil, heatmap: heatmapSnapshot, team: nil)
        WidgetSnapshotBridge.write(
            codex: codexFive,
            codexWeekly: codexWeek,
            budget: nil,
            heatmap: heatmapSnapshot
        )
    }

    private static func animateWindowAppearanceCrossfade() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for window in NSApp.windows where window.isVisible {
            guard let rootView = window.contentView?.superview ?? window.contentView else { continue }
            rootView.wantsLayer = true
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.28
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            rootView.layer?.add(transition, forKey: "tokenfield.appearanceCrossfade")
        }
    }
    #endif
}

#if DEBUG && os(macOS)
private struct CodexQuotaTrendPreviewHost: View {
    @State private var range = CodexQuotaTrendRange.today
    private var start: Date { Calendar.current.startOfDay(for: Date()) }
    private func at(_ hour: Double) -> Date { start.addingTimeInterval(hour * 3600) }
    private var points: [CodexQuotaObservation] {
        let rows: [(Double, Double, Double)] = [
            (7.65, 100, 12.65), (7.71, 97, 12.651), (7.78, 93, 12.65), (7.99, 85, 12.651),
            (8.06, 78, 12.65), (8.13, 71, 12.65), (8.2, 63, 12.651), (8.37, 52, 12.65),
            (8.44, 48, 12.65), (8.51, 36, 12.65), (8.58, 20, 12.651), (8.65, 2, 12.65),
            (15.2, 100, 20.2), (15.27, 90, 20.201), (15.34, 79, 20.2), (15.41, 74, 20.2),
            (15.48, 58, 20.201), (15.55, 37, 20.2), (15.62, 34, 20.201), (15.69, 26, 20.2),
            (17.5, 98, 22.5), (17.55, 84, 22.501), (17.60, 69, 22.5), (17.68, 41, 22.5)
        ]
        return rows.map { hour, left, reset in
            .init(scopeID: "preview", kind: .primary, reportedAt: at(hour), remainingPercent: left,
                  durationMinutes: 300, resetsAt: at(reset))
        }
    }
    var body: some View {
        ScrollView {
            NativeCard {
                VStack(alignment: .leading, spacing: 16) {
                    SectionHeading(title: "额度周期", subtitle: "查看每段的首末额度，点开可看详细走势。")
                    Picker("查看时段", selection: $range) {
                        ForEach(CodexQuotaTrendRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).frame(maxWidth: 230)
                    CodexQuotaTrendChart(observations: points, revision: 1, scopeID: "preview",
                                         kind: .primary, range: range, now: at(18))
                }
            }.padding(24)
        }.frame(minWidth: 480, minHeight: 570).localizedNavigationTitle("额度趋势 · 验收")
    }
}
#endif
