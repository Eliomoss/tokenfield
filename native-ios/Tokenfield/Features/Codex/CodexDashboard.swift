#if os(macOS)
import SwiftUI
import TokenfieldCore

private enum LiveSourceFilter: String, CaseIterable {
    case all = "all"
    case antigravity = "antigravity"
    case codex = "codex"
    case claudeCode = "claudeCode"
    case geminiCLI = "geminiCLI"
    case cursor = "cursor"
    case thirdParty
}

struct CodexDashboard: View {
    @Environment(AppStore.self) private var store
    @Environment(CodexMonitorStore.self) private var monitor
    @Environment(AntigravityMonitorStore.self) private var antigravity
    @Environment(ClaudeCodeMonitorStore.self) private var claudeCode
    @Environment(GeminiCLIMonitorStore.self) private var geminiCLI
    @Environment(CursorMonitorStore.self) private var cursorMonitor
    @Environment(AgentBridgeMonitorStore.self) private var agentBridge
    @Environment(TelemetryHub.self) private var telemetryHub
    @Environment(AgentVisibilityPreferences.self) private var agentVisibility
    @Environment(DynamicIslandPreferences.self) private var islandPreferences
    @Environment(NotificationService.self) private var notifications
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isPageActive) private var isPageActive
    @State private var selectedID: String?
    @State private var showingQuotaAlerts = false
    @State private var showingAIPromptImport = false
    @State private var editingAccount: Account?
    @State private var sourceFilter: LiveSourceFilter = .all
    @State private var historyExpanded = false
    @AppStorage("codex.dashboard.pane.v1") private var selectedPane = "realtime"
    @Namespace private var sessionHighlight
    var focusRequest = 0
    var alertsRequest = 0
    var trendsRequest = 0

    var body: some View {
        ScrollViewReader { proxy in
            ContinuumPageShell(
                eyebrow: "LIVE · TELEMETRY",
                title: "实时进度",
                subtitle: connectionSubtitle
            ) {
                headerActions
            } content: { width in
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        CohesiveSegmentedBar(
                            items: [
                                .init("realtime", title: "实时进度", symbol: "waveform.path.ecg"),
                                .init("trends", title: "额度趋势", symbol: "chart.xyaxis.line")
                            ],
                            selection: $selectedPane
                        )
                        .accessibilityIdentifier("codex.pane")
                        .id("codex.top")

                        Spacer(minLength: 8)
                    }

                    ZStack(alignment: .topLeading) {
                        if selectedPane == "trends" {
                            CodexQuotaTrendsView()
                                .id("pane.trends")
                                .transition(TokenfieldMotion.paneTransition(forward: true, reduceMotion: reduceMotion))
                        } else {
                            PageSnapshot(refreshID: sourceFilter, read: realtimeReadout) { readout in
                                realtimeContent(width: width, readout: readout)
                            }
                            .id("pane.realtime")
                            .transition(TokenfieldMotion.paneTransition(forward: false, reduceMotion: reduceMotion))
                        }
                    }
                    .animation(TokenfieldMotion.page(reduceMotion: reduceMotion), value: selectedPane)
                }
            }
            .onChange(of: focusRequest) { _, _ in presentRequestedDestination(proxy) }
            .onChange(of: isPageActive, initial: true) { _, active in
                if active { presentRequestedDestination(proxy) }
                else { showingQuotaAlerts = false }
            }
            .onChange(of: alertsRequest) { _, _ in presentRequestedDestination(proxy) }
            .onChange(of: trendsRequest) { _, _ in presentRequestedDestination(proxy) }
        }
        .accessibilityIdentifier("codex.dashboard")
        .sheet(isPresented: $showingQuotaAlerts) { CodexQuotaAlertSettingsView() }
        .sheet(item: $editingAccount) { AccountEditor(account: $0) }
        .onChange(of: showingQuotaAlerts) { _, visible in notifications.codexNavigation.alertsSheetVisible = visible }
        .onDisappear { notifications.codexNavigation.alertsSheetVisible = false }
    }

    private var connectionSubtitle: String {
        var sources: [String] = []
        if agentVisibility.isEnabled(.antigravity), antigravity.hasHealthyLog { sources.append("Antigravity") }
        if agentVisibility.isEnabled(.codex), monitor.hasHealthyLog { sources.append("Codex") }
        if agentVisibility.isEnabled(.claudeCode), claudeCode.hasHealthyLog { sources.append("Claude Code") }
        if agentVisibility.isEnabled(.geminiCLI), geminiCLI.hasHealthyLog { sources.append("Gemini CLI") }
        if agentVisibility.isEnabled(.cursor), cursorMonitor.hasHealthyLog { sources.append("Cursor") }
        sources.append(contentsOf: telemetryHub.thirdPartyReports.map(\.displayName))
        if !sources.isEmpty {
            return "已接入 \(sources.joined(separator: " · ")) · 事件驱动低耗监测"
        }
        return "连接本机开发工具或在设置中接入第三方 Agent"
    }

    @ViewBuilder
    private var headerActions: some View {
        Button {
            Task {
                async let codexLogs: Void = monitor.refresh()
                async let agyLogs: Void = antigravity.refresh()
                async let claudeLogs: Void = claudeCode.refresh()
                async let geminiLogs: Void = geminiCLI.refresh()
                async let cursorLogs: Void = cursorMonitor.refresh()
                async let bridgeLogs: Void = agentBridge.refresh()
                await monitor.refreshAccountQuota(force: true)
                _ = await (codexLogs, agyLogs, claudeLogs, geminiLogs, cursorLogs, bridgeLogs)
            }
        } label: { Label("刷新", systemImage: "arrow.clockwise") }
            .buttonStyle(ContinuumGlassButtonStyle())
            .disabled(monitor.isRefreshing && antigravity.isRefreshing && claudeCode.isRefreshing)
            .accessibilityIdentifier("codex.refresh")

        if monitor.directory == nil && antigravity.directory == nil && claudeCode.directory == nil {
            Button {
                Task {
                    async let a: Void = antigravity.connectAutomatically()
                    async let c: Void = monitor.connectAutomatically()
                    async let cl: Void = claudeCode.connectAutomatically()
                    async let g: Void = geminiCLI.connectAutomatically()
                    async let cu: Void = cursorMonitor.connectAutomatically()
                    _ = await (a, c, cl, g, cu)
                }
            } label: { Label("自动连接", systemImage: "bolt.horizontal") }
                .buttonStyle(ContinuumGlassButtonStyle(prominent: true))
                .disabled(monitor.isConnecting && antigravity.isConnecting && claudeCode.isConnecting)
                .accessibilityIdentifier("codex.autoconnect")
        }
    }

    private struct RealtimeReadout {
        let now: Date
        let progress: DevLiveProgressSnapshot
        let latest: UnifiedTaskItem?
        let liveItems: [UnifiedTaskItem]
        let historyItems: [UnifiedTaskItem]
    }

    private func realtimeReadout() -> RealtimeReadout {
        let now = Date()
        let items = unifiedSessions()
        return RealtimeReadout(
            now: now, progress: telemetryHub.progress, latest: items.first,
            liveItems: items.filter { $0.isLiveOrRecent(at: now) },
            historyItems: Array(items.filter { !$0.isLiveOrRecent(at: now) }.prefix(8))
        )
    }

    private func realtimeContent(width: CGFloat, readout: RealtimeReadout) -> some View {
        let now = readout.now
        let liveItems = readout.liveItems

        return VStack(alignment: .leading, spacing: 18) {
            missionControlHero(
                progress: readout.progress, status: readout.progress.statusSummary, primaryLive: liveItems.first, latest: readout.latest,
                now: now, wide: width >= 880
            )
                .continuumScrollBand()

            if agentVisibility.isEnabled(.codex), let issue = monitor.issue { issueBanner("Codex：\(issue)") }
            if agentVisibility.isEnabled(.antigravity), let agyIssue = antigravity.issue { issueBanner("Antigravity：\(agyIssue)") }
            if agentVisibility.isEnabled(.claudeCode), let claudeIssue = claudeCode.issue { issueBanner("Claude Code：\(claudeIssue)") }

            if !liveItems.isEmpty || sourceFilter != .all {
                liveSection(items: liveItems, now: now, width: width)
                    .continuumScrollBand()
            } else if monitor.isConnecting || antigravity.isConnecting || claudeCode.isConnecting {
                ContinuumCard {
                    ProgressView("正在读取实时状态…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                }
            } else if monitor.directory == nil && antigravity.directory == nil && claudeCode.directory == nil &&
                        geminiCLI.directory == nil && cursorMonitor.directory == nil && telemetryHub.thirdPartyReports.isEmpty {
                ContinuumCard {
                    SectionHeading(
                        title: "连接本机开发软件",
                        subtitle: "点击右上角「自动连接」会查找本机 ~/.gemini/antigravity、~/.codex 与 ~/.claude，也可在连接菜单中手动指定目录。"
                    )
                }
            } else {
                idleStandbyCard(latestCompleted: readout.latest, now: now)
                    .continuumScrollBand()
            }

            if !readout.historyItems.isEmpty {
                collapsedHistorySection(readout.historyItems, now: now)
            }

            if !telemetryHub.thirdPartyReports.isEmpty {
                Text("第三方 Agent 额度与用量").font(.headline)
                PageTimeline(interval: 20) { date in
                    VStack(spacing: 12) {
                        ForEach(telemetryHub.thirdPartyReports) { report in
                            AgentBridgeUsageView(report: report, now: date)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Unified Adaptive Mission Control Cockpit (No Obsidian Black)

    private func missionControlHero(
        progress: DevLiveProgressSnapshot, status: CodexStatusSummary,
        primaryLive: UnifiedTaskItem?, latest: UnifiedTaskItem?, now: Date, wide: Bool
    ) -> some View {
        let isActive = progress.isActive
        let needsAttention = progress.activeTaskState?.phase == .waitingForApproval || progress.activeTaskState?.phase == .waitingForInput
        let signal: Color = needsAttention ? .orange : BrandPalette.accent

        return ContinuumCard(padding: 20, cornerRadius: 20) {
            if wide {
                HStack(alignment: .center, spacing: 22) {
                    missionStatusColumn(progress: progress, primaryLive: primaryLive, latest: latest, signal: signal)
                    Spacer(minLength: 10)
                    Rectangle()
                        .fill(Color.primary.opacity(0.09))
                        .frame(width: 1, height: 74)
                    dualResetStrip(status: status, now: now)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    missionStatusColumn(progress: progress, primaryLive: primaryLive, latest: latest, signal: signal)
                    Divider()
                    dualResetStrip(status: status, now: now)
                }
            }
        }
        .accessibilityIdentifier("codex.quota")
        .animation(TokenfieldMotion.interactive(reduceMotion: reduceMotion), value: isActive)
        .animation(TokenfieldMotion.interactive(reduceMotion: reduceMotion), value: progress.activityStepLabel)
    }

    private func missionStatusColumn(
        progress: DevLiveProgressSnapshot, primaryLive: UnifiedTaskItem?, latest: UnifiedTaskItem?, signal: Color
    ) -> some View {
        let isActive = progress.isActive
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ContinuumPulseDot(color: isActive ? signal : Color.secondary.opacity(0.45), active: isActive, dotSize: 7)
                Text(isActive ? "LIVE · \(progress.sourceHeadline.uppercased())" : "STANDBY · MONITOR")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(isActive ? signal : Color.secondary)
                if isActive {
                    Text("\(progress.totalActiveCount) 个活动")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(signal, in: Capsule())
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(isActive ? AppLocalization.localize(progress.latestActivityDetail ?? progress.activityStepLabel) : AppLocalization.tr("当前空闲 · 等待新任务"))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isActive {
                        let needsAttention = progress.activeTaskState?.phase == .waitingForApproval || progress.activeTaskState?.phase == .waitingForInput
                        let stage: LiveExecutionStageStrip.Stage = {
                            if needsAttention { return .review }
                            switch progress.latestActivityKind {
                            case .fileChange: return .edit
                            case .command, .tool: return .execute
                            case .message, .completed: return .review
                            default: return .analyze
                            }
                        }()
                        LiveExecutionStageStrip(
                            currentStage: stage,
                            needsAttention: needsAttention,
                            stepCount: primaryLive?.activitiesCount ?? 0,
                            startedAt: primaryLive?.startedAt,
                            workspace: primaryLive?.workspaceName ?? progress.latestActivityModule
                        )
                    } else if let latest {
                        HStack(spacing: 6) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text("最近任务：\(latest.source.displayName) · \(latest.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                if agentVisibility.isEnabled(.antigravity) {
                    heroSourceChip(name: "Antigravity", symbol: "sparkles", connected: antigravity.hasHealthyLog,
                                   count: progress.antigravityActiveCount) {
                        if antigravity.directory == nil { Task { await antigravity.connectAutomatically() } }
                        else { Task { await antigravity.refresh() } }
                    }
                }
                if agentVisibility.isEnabled(.codex) {
                    heroSourceChip(name: "Codex", symbol: "terminal", connected: monitor.hasHealthyLog,
                                   count: progress.codexActiveCount) {
                        if monitor.directory == nil { Task { await monitor.connectAutomatically() } }
                        else { Task { await monitor.refresh() } }
                    }
                }
                if agentVisibility.isEnabled(.claudeCode) {
                    heroSourceChip(name: "Claude Code", symbol: "chevron.left.forwardslash.chevron.right", connected: claudeCode.hasHealthyLog,
                                   count: progress.claudeCodeActiveCount) {
                        if claudeCode.directory == nil { Task { await claudeCode.connectAutomatically() } }
                        else { Task { await claudeCode.refresh() } }
                    }
                }
                if agentVisibility.isEnabled(.geminiCLI) {
                    heroSourceChip(name: "Gemini CLI", symbol: "command", connected: geminiCLI.hasHealthyLog,
                                   count: progress.geminiCLIActiveCount) {
                        if geminiCLI.directory == nil { Task { await geminiCLI.connectAutomatically() } }
                        else { Task { await geminiCLI.refresh() } }
                    }
                }
                if agentVisibility.isEnabled(.cursor) {
                    heroSourceChip(name: "Cursor", symbol: "cursorarrow.rays", connected: cursorMonitor.hasHealthyLog,
                                   count: progress.cursorActiveCount) {
                        if cursorMonitor.directory == nil { Task { await cursorMonitor.connectAutomatically() } }
                        else { Task { await cursorMonitor.refresh() } }
                    }
                }
            }
        }
    }

    private func heroSourceChip(name: String, symbol: String, connected: Bool, count: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(connected ? BrandPalette.accent : Color.secondary.opacity(0.35))
                    .frame(width: 6, height: 6)
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
                Text(name)
                    .font(.caption.weight(.medium))
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(BrandPalette.accent, in: Capsule())
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.055), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Displays enabled Codex / Antigravity unified asymmetric 5h/7d split-arc cards side-by-side.
    private func dualResetStrip(status: CodexStatusSummary, now: Date) -> some View {
        HStack(spacing: 12) {
            if agentVisibility.isEnabled(.codex) {
                codexQuotaCard(status: status, now: now)
            }
            if agentVisibility.isEnabled(.antigravity) {
                antigravityQuotaCard(now: now)
            }
        }
    }

    private func codexQuotaCard(status: CodexStatusSummary, now: Date) -> some View {
        func isWindowActive(_ item: CodexStatusSummary.QuotaReading) -> Bool {
            if let resetsAt = item.observation.resetsAt {
                return now < resetsAt
            }
            return item.isCurrent
        }
        func reading(_ item: CodexStatusSummary.QuotaReading?) -> QuotaUsabilityResolver.Reading? {
            guard let item, isWindowActive(item) || item.observation.remaining == 0 else { return nil }
            return item.observation.usabilityReading
        }
        let timing = QuotaUsabilityResolver.resolve(.init(fiveHour: reading(status.fiveHour), weekly: reading(status.weekly)), at: now)
        let fiveDate = timing.resets.first { $0.window == .fiveHour }?.at
        let weekDate = timing.resets.first { $0.window == .weekly }?.at
        let weeklyExhausted = timing.exhausted.contains(.weekly)

        let topProgress: Double?
        let topTint: Color
        let topValue: String
        let topReset: String?
        let topDimmed: Bool

        if weeklyExhausted && fiveDate == nil {
            topProgress = nil
            topTint = Color.secondary.opacity(0.45)
            topValue = "待周重置"
            topReset = nil
            topDimmed = true
        } else if let five = status.fiveHour {
            let active = isWindowActive(five)
            let rem = five.observation.remaining
            let warn = active && rem <= 20
            topProgress = active ? rem / 100 : nil
            topTint = warn ? .orange : BrandPalette.accent
            topValue = active ? WorkspaceUsageLabel.percent(rem) : AppLocalization.localize("上次 \(WorkspaceUsageLabel.percent(rem))")
            topReset = fiveDate.map { compactResetStamp($0, now: now) }
            topDimmed = !active
        } else {
            topProgress = nil
            topTint = BrandPalette.accent
            topValue = "--"
            topReset = nil
            topDimmed = true
        }

        let bottomProgress: Double?
        let bottomTint: Color
        let bottomValue: String
        let bottomReset: String?
        let bottomDimmed: Bool

        if let week = status.weekly {
            let active = isWindowActive(week)
            let rem = week.observation.remaining
            let warn = weeklyExhausted || (active && rem <= 20)
            bottomProgress = active ? rem / 100 : nil
            bottomTint = warn ? .orange : BrandPalette.accent
            bottomValue = active ? WorkspaceUsageLabel.percent(rem) : AppLocalization.localize("上次 \(WorkspaceUsageLabel.percent(rem))")
            bottomReset = weekDate.map { compactResetStamp($0, now: now) }
            bottomDimmed = !active
        } else {
            bottomProgress = nil
            bottomTint = BrandPalette.accent
            bottomValue = "--"
            bottomReset = nil
            bottomDimmed = true
        }

        let topWarning = !weeklyExhausted && (status.fiveHour.map { isWindowActive($0) && $0.observation.remaining <= 20 } ?? false)
        let bottomWarning = weeklyExhausted || (status.weekly.map { isWindowActive($0) && $0.observation.remaining <= 20 } ?? false)

        return unifiedQuotaCard(
            title: "Codex",
            centerSymbol: "terminal",
            centerTint: BrandPalette.accent,
            topProgress: topProgress,
            bottomProgress: bottomProgress,
            topTint: topTint,
            bottomTint: bottomTint,
            topValue: topValue,
            topReset: topReset,
            topValueColor: topWarning ? .orange : (topDimmed ? .secondary : .primary),
            bottomValue: bottomValue,
            bottomReset: bottomReset,
            bottomValueColor: bottomWarning ? .orange : (bottomDimmed ? .secondary : .primary)
        )
        .help("上方短弧为 Codex 5h 窗口，下方长弧为 7d 周限额窗口")
    }

    private func antigravityQuotaCard(now: Date) -> some View {
        let bridge = antigravity.snapshot?.quotaBridge
        let live = AntigravityLiveQuota(account: antigravity.snapshot?.accountQuota, bridge: bridge, now: now)
        let readings = live.pools.first { $0.id == live.activePoolID }?.readings ?? .init()
        let timing = QuotaUsabilityResolver.resolve(readings, at: now)
        let fiveDate = timing.resets.first { $0.window == .fiveHour }?.at
        let weekDate = timing.resets.first { $0.window == .weekly }?.at
        let agyAccounts = store.accounts.filter { $0.localQuotaSource == .antigravity }
        let primaryAccount = agyAccounts.first
        let fiveHourAccount = agyAccounts.first { $0.resetKind == .hours }
        let weeklyAccount = agyAccounts.first { $0.weeklyResetAnchor != nil || $0.resetKind == .weekly }
            ?? agyAccounts.first { $0.resetKind == .monthly }

        let fiveReset = fiveHourAccount.flatMap { Schedule.nextReset($0, now: now) }
        let weekReset = weeklyAccount.flatMap { acc -> Date? in
            if let weekly = Schedule.nextWeeklyReset(acc, now: now) { return weekly }
            return acc.resetKind == .monthly ? Schedule.nextReset(acc, now: now) : nil
        }

        let todayTokens = max(
            bridge?.todayUsage?.effectiveTotalTokens ?? 0,
            antigravity.snapshot?.dailyTokenUsage.first(where: { $0.date == DateCodec.day(now) })?.effectiveTotalTokens ?? 0
        )
        let todayRequests = bridge?.todayUsage?.requests
            ?? antigravity.snapshot?.dailyTokenUsage.first(where: { $0.date == DateCodec.day(now) })?.requests
            ?? 0
        let sevenDayCutoff = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: now)) ?? now
        let sevenDayCutoffKey = DateCodec.day(sevenDayCutoff)
        let native7dTokens = (antigravity.snapshot?.dailyTokenUsage ?? [])
            .filter { $0.date >= sevenDayCutoffKey }
            .reduce(Int64(0)) { $0 + $1.effectiveTotalTokens }
        let native7dRequests = (antigravity.snapshot?.dailyTokenUsage ?? [])
            .filter { $0.date >= sevenDayCutoffKey }
            .reduce(0) { $0 + $1.requests }
        let weekTokens = max(bridge?.window7dUsage?.effectiveTotalTokens ?? 0, native7dTokens)
        let weekRequests = max(bridge?.window7dUsage?.requests ?? 0, native7dRequests)

        let topProgress: Double?
        let topTint: Color
        let topValue: String
        let topReset: String?
        let topColor: Color
        if timing.exhausted.contains(.weekly) && fiveDate == nil {
            topProgress = nil
            topTint = .secondary
            topValue = "待周重置"
            topReset = nil
            topColor = .secondary
        } else if let reading = readings.fiveHour {
            let rem = reading.remaining
            let warn = rem <= 20
            topProgress = rem / 100
            topTint = warn ? .orange : BrandPalette.accent
            topValue = WorkspaceUsageLabel.percent(rem)
            topReset = fiveDate.map { compactResetStamp($0, now: now) }
            topColor = warn ? .orange : .primary
        } else if todayTokens > 0 {
            topProgress = nil
            topTint = BrandPalette.accent
            topValue = AntigravityQuotaBridgeSnapshot.formatTokens(todayTokens)
            topReset = todayRequests > 0 ? "今日 \(todayRequests) 次" : "今日"
            topColor = .primary
        } else if let bridgeFive = bridge?.fiveHour {
            let rem = bridgeFive.remainingPercent
            topProgress = nil
            topTint = BrandPalette.accent
            topValue = AppLocalization.localize("上次 \(WorkspaceUsageLabel.percent(rem))")
            topReset = nil
            topColor = .secondary
        } else if let fiveReset, let fiveHourAccount, live.pools.isEmpty {
            let period = max((fiveHourAccount.resetHours ?? 5) * 3600, 60)
            let left = max(0, fiveReset.timeIntervalSince(now))
            topProgress = min(max(left / period, 0), 1)
            topTint = BrandPalette.accent
            topValue = compactCountdown(fiveReset, now: now)
            topReset = compactResetStamp(fiveReset, now: now)
            topColor = .primary
        } else {
            topProgress = nil
            topTint = BrandPalette.accent
            topValue = "未设"
            topReset = nil
            topColor = .secondary
        }

        let bottomProgress: Double?
        let bottomTint: Color
        let bottomValue: String
        let bottomReset: String?
        let bottomColor: Color
        if let reading = readings.weekly {
            let rem = reading.remaining
            let warn = rem <= 20
            bottomProgress = rem / 100
            bottomTint = warn ? .orange : BrandPalette.accent
            bottomValue = WorkspaceUsageLabel.percent(rem)
            bottomReset = weekDate.map { compactResetStamp($0, now: now) }
            bottomColor = warn ? .orange : .primary
        } else if weekTokens > 0 {
            bottomProgress = nil
            bottomTint = BrandPalette.accent
            bottomValue = AntigravityQuotaBridgeSnapshot.formatTokens(weekTokens)
            bottomReset = weekRequests > 0 ? "7天 \(weekRequests) 次" : "近 7 天"
            bottomColor = .primary
        } else if let bridgeWeek = bridge?.weekly {
            let rem = bridgeWeek.remainingPercent
            bottomProgress = nil
            bottomTint = BrandPalette.accent
            bottomValue = AppLocalization.localize("上次 \(WorkspaceUsageLabel.percent(rem))")
            bottomReset = nil
            bottomColor = .secondary
        } else if let weekReset, let weeklyAccount, live.pools.isEmpty {
            let isWeekly = (weeklyAccount.weeklyResetAnchor != nil) || (weeklyAccount.resetKind == .weekly)
            let period: TimeInterval = isWeekly ? (7 * 86400) : (30 * 86400)
            let left = max(0, weekReset.timeIntervalSince(now))
            bottomProgress = min(max(left / period, 0), 1)
            bottomTint = BrandPalette.accent
            bottomValue = compactCountdown(weekReset, now: now)
            bottomReset = compactResetStamp(weekReset, now: now)
            bottomColor = .primary
        } else if fiveReset != nil {
            bottomProgress = nil
            bottomTint = BrandPalette.accent
            bottomValue = "未设"
            bottomReset = "点此设置"
            bottomColor = .secondary
        } else {
            bottomProgress = nil
            bottomTint = BrandPalette.accent
            bottomValue = "点此设置"
            bottomReset = nil
            bottomColor = BrandPalette.accent
        }

        let helpText: String
        if let bridge, bridge.hasAnyUsage {
            var parts = ["Antigravity 插件直连实时额度"]
            if let five = bridge.fiveHour, five.isCurrent(at: now) {
                parts.append("5h 已耗 \(Int(five.usedPercent.rounded()))%（剩 \(Int(five.remainingPercent.rounded()))%）")
            }
            if let week = bridge.weekly, week.isCurrent(at: now) {
                parts.append("7d 已耗 \(Int(week.usedPercent.rounded()))%（剩 \(Int(week.remainingPercent.rounded()))%）")
            }
            if todayTokens > 0 {
                parts.append("今日 \(AntigravityQuotaBridgeSnapshot.formatTokens(todayTokens)) tok")
            }
            if weekTokens > 0 {
                parts.append("近 7 天 \(AntigravityQuotaBridgeSnapshot.formatTokens(weekTokens)) tok")
            }
            helpText = parts.joined(separator: " · ")
        } else if todayTokens > 0 || weekTokens > 0 {
            helpText = "Antigravity 本地日志统计 · 今日 \(AntigravityQuotaBridgeSnapshot.formatTokens(todayTokens)) tok · 近 7 天 \(AntigravityQuotaBridgeSnapshot.formatTokens(weekTokens)) tok"
        } else {
            helpText = "上方短弧为 Antigravity 5h 重置窗口，下方长弧为 7d 窗口；通过插件自动同步（右键可编辑账本）"
        }

        return Button {
            Task { await antigravity.refresh() }
        } label: {
            unifiedQuotaCard(
                title: "Antigravity",
                centerSymbol: "sparkles",
                centerTint: BrandPalette.accent.opacity(0.85),
                topProgress: topProgress,
                bottomProgress: bottomProgress,
                topTint: topTint,
                bottomTint: bottomTint,
                topValue: topValue,
                topReset: topReset,
                topValueColor: topColor,
                bottomValue: bottomValue,
                bottomReset: bottomReset,
                bottomValueColor: bottomColor
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("手动编辑 Antigravity 账本…") {
                if let primaryAccount {
                    editingAccount = primaryAccount
                } else {
                    var blank = Account.blank(catalog: store.catalog, now: now)
                    blank.name = "Antigravity (Gemini)"
                    blank.provider = "gemini"
                    blank.planId = "gemini-pro"
                    blank.monthlyCost = 19.99
                    blank.resetKind = .hours
                    blank.resetHours = 5
                    editingAccount = blank
                }
            }
        }
        .help(helpText)
    }

    private func unifiedQuotaCard(
        title: String,
        centerSymbol: String?,
        centerTint: Color,
        topProgress: Double?,
        bottomProgress: Double?,
        topTint: Color,
        bottomTint: Color,
        topValue: String,
        topReset: String?,
        topValueColor: Color,
        bottomValue: String,
        bottomReset: String?,
        bottomValueColor: Color
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 11) {
            SplitQuotaArcRing(
                topProgress: topProgress,
                bottomProgress: bottomProgress,
                topTint: topTint,
                bottomTint: bottomTint,
                size: 46,
                lineWidth: 4.5,
                centerSymbol: centerSymbol,
                centerTint: centerTint
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                quotaWindowRow(
                    badge: "5h",
                    value: topValue,
                    reset: topReset,
                    valueColor: topValueColor
                )

                quotaWindowRow(
                    badge: "7d",
                    value: bottomValue,
                    reset: bottomReset,
                    valueColor: bottomValueColor
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.035), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.065), lineWidth: 0.75))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，5小时 \(topValue)\(topReset.map { "，\($0) 重置" } ?? "")，7天 \(bottomValue)\(bottomReset.map { "，\($0)" } ?? "")")
    }

    private func quotaWindowRow(badge: String, value: String, reset: String?, valueColor: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(badge)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 17, alignment: .leading)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Text(AppLocalization.localize(value))
                .font(.system(size: 13, weight: .bold, design: .default))
                .monospacedDigit()
                .modifier(NativeNumericFeedback())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if let reset {
                Text(AppLocalization.localize(reset))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func compactCountdown(_ target: Date, now: Date) -> String {
        let seconds = target.timeIntervalSince(now)
        guard seconds.isFinite, seconds >= 0 else { return AppLocalization.tr("已重置") }
        let mins = Int(floor(seconds / 60))
        if mins < 60 { return AppLocalization.isEnglish() ? "\(mins)m" : "\(mins)分" }
        let hours = mins / 60
        if hours < 24 { return AppLocalization.isEnglish() ? "\(hours)h \(mins % 60)m" : "\(hours)时\(mins % 60)分" }
        return AppLocalization.isEnglish() ? "\(hours / 24)d \(hours % 24)h" : "\(hours / 24)天\(hours % 24)时"
    }

    private func compactResetStamp(_ date: Date, now: Date) -> String {
        let locale = AppLocalization.locale(for: AppLocalization.currentPreference)
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        }
        return date.formatted(Date.FormatStyle().month(.defaultDigits).day(.defaultDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(locale))
    }

    // MARK: - Live Focused Section (Zero Endless History Scroll)

    private func idleStandbyCard(latestCompleted: UnifiedTaskItem?, now: Date) -> some View {
        ContinuumCard(padding: 20, cornerRadius: 20) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(BrandPalette.accent.opacity(0.10))
                        .frame(width: 42, height: 42)
                    Image(systemName: "checkmark.circle")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(BrandPalette.accent)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前没有运行中的 Agent 任务")
                        .font(.headline)
                    if let latest = latestCompleted {
                        let timeText = latest.lastActivityAt.map { $0.formatted(.relative(presentation: .named)) } ?? ""
                        Text("上一轮：[\(latest.source.displayName)] \(latest.title) · \(DashboardTaskLabels.phase(latest.phase(at: now), source: latest.source)) \(timeText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("在 Antigravity 或 Codex 启动新任务后，这里与右上角菜单栏胶囊会即时同步。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func liveSection(items: [UnifiedTaskItem], now: Date, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("正在进行与刚刚活跃")
                    .font(.headline)
                Spacer()
                CohesiveSegmentedBar(
                    items: visibleFilterItems,
                    selection: $sourceFilter
                )
            }

            if items.isEmpty {
                Text("此来源暂无活跃任务")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                liveTaskColumns(items: items, now: now, width: width)
            }
        }
    }

    private func liveTaskColumns(items: [UnifiedTaskItem], now: Date, width: CGFloat) -> some View {
        AdaptiveColumns(wide: width >= 740 && !typeSize.isAccessibilitySize, width: width) {
            CodexSessionListView(
                items: items,
                now: now,
                selectedID: $selectedID,
                namespace: sessionHighlight,
                reduceMotion: reduceMotion
            )
        } trailing: {
            if let selected = resolvedSelection(in: items) {
                CodexSessionDetailCard(item: selected, now: now, reduceMotion: reduceMotion)
                    .id(selected.id)
                    .transition(TokenfieldMotion.stageTransition(forward: true, reduceMotion: reduceMotion))
            }
        }
        .animation(TokenfieldMotion.interactive(reduceMotion: reduceMotion), value: selectedID)
        .animation(TokenfieldMotion.interactive(reduceMotion: reduceMotion), value: sourceFilter)
    }

    private func collapsedHistorySection(_ items: [UnifiedTaskItem], now: Date) -> some View {
        ContinuumCard(padding: 16, cornerRadius: 18) {
            DisclosureGroup(isExpanded: $historyExpanded) {
                VStack(spacing: 6) {
                    ForEach(items) { item in
                        HStack(spacing: 10) {
                            Label(item.source.displayName, systemImage: item.source.symbolName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(item.source == .antigravity ? BrandPalette.accent : Color.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.055), in: Capsule())
                            Text(item.title)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(LocalizedStringKey(DashboardTaskLabels.phase(item.phase(at: now), source: item.source)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let date = item.lastActivityAt {
                                Text(date, style: .relative)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("最近已完成记录（\(items.count)）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func issueBanner(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .textSelection(.enabled)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.orange.opacity(0.25), lineWidth: 1))
    }

    private func presentRequestedDestination(_ proxy: ScrollViewProxy) {
        guard isPageActive else { return }
        let navigation = notifications.codexNavigation
        var handled = false
        if navigation.takeQuotaPresentation() {
            withAnimation(TokenfieldMotion.page(reduceMotion: reduceMotion)) { selectedPane = "realtime" }
            showingQuotaAlerts = false
            handled = true
        }
        if navigation.takeAlertsPresentation() {
            withAnimation(TokenfieldMotion.page(reduceMotion: reduceMotion)) { selectedPane = "realtime" }
            showingQuotaAlerts = true
            handled = true
        }
        if navigation.takeTrendsPresentation() {
            withAnimation(TokenfieldMotion.page(reduceMotion: reduceMotion)) { selectedPane = "trends" }
            showingQuotaAlerts = false
            handled = true
        }
        if handled { proxy.scrollTo("codex.top", anchor: .top) }
    }

    private func unifiedSessions() -> [UnifiedTaskItem] {
        var result: [UnifiedTaskItem] = []
        if agentVisibility.isEnabled(.antigravity), sourceFilter == .all || sourceFilter == .antigravity, let agy = antigravity.snapshot {
            result.append(contentsOf: agy.sessions.map { .antigravity($0) })
        }
        if agentVisibility.isEnabled(.codex), sourceFilter == .all || sourceFilter == .codex, let codex = monitor.snapshot {
            result.append(contentsOf: codex.sessions.map { .codex($0) })
        }
        if agentVisibility.isEnabled(.claudeCode), sourceFilter == .all || sourceFilter == .claudeCode, let claude = claudeCode.snapshot {
            result.append(contentsOf: claude.sessions.map { .claudeCode($0) })
        }
        if agentVisibility.isEnabled(.geminiCLI), sourceFilter == .all || sourceFilter == .geminiCLI, let gemini = geminiCLI.snapshot {
            result.append(contentsOf: gemini.sessions.map { .external($0) })
        }
        if agentVisibility.isEnabled(.cursor), sourceFilter == .all || sourceFilter == .cursor, let cursor = cursorMonitor.snapshot {
            result.append(contentsOf: cursor.sessions.map { .external($0) })
        }
        if sourceFilter == .all || sourceFilter == .thirdParty {
            result.append(contentsOf: telemetryHub.thirdPartyReports.flatMap(\.sessions).map(UnifiedTaskItem.external))
        }
        result.sort { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
        return Array(result.prefix(16))
    }

    private var visibleFilterItems: [CohesiveSegmentedBar<LiveSourceFilter>.Item] {
        var items: [CohesiveSegmentedBar<LiveSourceFilter>.Item] = [.init(.all, title: "全部")]
        if agentVisibility.isEnabled(.antigravity) {
            items.append(.init(.antigravity, title: "Antigravity", symbol: "sparkles"))
        }
        if agentVisibility.isEnabled(.codex) {
            items.append(.init(.codex, title: "Codex", symbol: "terminal"))
        }
        if agentVisibility.isEnabled(.claudeCode) {
            items.append(.init(.claudeCode, title: "Claude", symbol: "chevron.left.forwardslash.chevron.right"))
        }
        if agentVisibility.isEnabled(.geminiCLI) {
            items.append(.init(.geminiCLI, title: "Gemini", symbol: "command"))
        }
        if agentVisibility.isEnabled(.cursor) {
            items.append(.init(.cursor, title: "Cursor", symbol: "cursorarrow.rays"))
        }
        if !telemetryHub.thirdPartyReports.isEmpty || sourceFilter == .thirdParty {
            items.append(.init(.thirdParty, title: "第三方", symbol: "puzzlepiece.extension"))
        }
        return items
    }

    private func resolvedSelection(in items: [UnifiedTaskItem]) -> UnifiedTaskItem? {
        items.first(where: { $0.id == selectedID }) ?? items.first
    }
}
#endif
