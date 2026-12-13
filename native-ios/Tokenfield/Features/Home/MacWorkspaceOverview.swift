#if os(macOS)
import SwiftUI
import TokenfieldCore

// MARK: - Equal-Weight Multi-Agent Overview Card Model

struct OverviewMetricSlot: Equatable {
    let label: String
    let value: String
    let detail: String?
    let warning: Bool
}

struct OverviewQuotaGroup: Identifiable {
    let id: String
    let title: String
    let fiveHour: OverviewMetricSlot
    let weekly: OverviewMetricSlot
}

struct OverviewAgentCardModel: Identifiable {
    let source: DevTaskSource
    let displayName: String
    let symbol: String
    let isConnected: Bool
    let isActive: Bool
    let needsAttention: Bool
    let statusBadge: String
    let statusDetail: String?
    var activeStageLabel: String? = nil
    var activeStageSymbol: String? = nil
    var activeStepCount: Int = 0
    var activeStartedAt: Date? = nil
    let ringTopProgress: Double?
    let ringBottomProgress: Double?
    let ringTopWarning: Bool
    let ringBottomWarning: Bool
    let primarySlot: OverviewMetricSlot
    let secondarySlot: OverviewMetricSlot?
    var quotaGroups: [OverviewQuotaGroup] = []
    var usageSummary: String? = nil
    let stamp: String?

    var id: String { source.rawValue }
}

// MARK: - Unified Adaptive Palette

private struct OverviewPalette {
    let dark: Bool
    let high: Bool

    init(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) {
        dark = scheme == .dark
        high = contrast == .increased
    }

    var accent: Color { BrandPalette.accent }
    var warning: Color { BrandPalette.warning }
    var hairline: Color { BrandPalette.hairline(increasedContrast: high) }
    var meterTrack: Color { BrandPalette.meterTrack(increasedContrast: high) }
}

// MARK: - Equal-Weight Liquid Glass Agent Bento Card

private struct OverviewAgentCard: View {
    let item: OverviewAgentCardModel
    let onOpenQuota: () -> Void
    let onFocusHost: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var metricSize: CGFloat = 30

    var body: some View {
        let p = OverviewPalette(scheme, contrast)
        let tone: Color = item.needsAttention ? p.warning : (item.isActive ? p.accent : Color.secondary)

        ContinuumCard(padding: 20, cornerRadius: 22, interactive: true) {
            // Top Bar: Agent Name + Live Dot + Action
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill((item.needsAttention ? p.warning : p.accent).opacity(item.isConnected ? 0.14 : 0.08))
                        .frame(width: 32, height: 32)
                    Image(systemName: item.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(item.isConnected ? (item.needsAttention ? p.warning : p.accent) : Color.secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: item.displayName)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        ContinuumPulseDot(color: tone, active: item.isActive, dotSize: 6)
                    }
                    Text(verbatim: AppLocalization.localize(item.statusBadge))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(item.needsAttention ? p.warning : .secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if item.isActive && !item.source.isThirdParty {
                    Button(action: onFocusHost) {
                        HStack(spacing: 3) {
                            Text(item.needsAttention ? "去处理" : "切到窗口")
                            Image(systemName: "arrow.up.forward")
                                .font(.caption2.weight(.bold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(item.needsAttention ? Color.white : p.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            item.needsAttention ? p.warning : p.accent.opacity(0.12),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: onOpenQuota) {
                        HStack(spacing: 3) {
                            Text("详情")
                            Image(systemName: "arrow.up.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(p.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if item.quotaGroups.isEmpty {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    metricSummary(palette: p)
                    Spacer(minLength: 0)
                }
            } else {
                groupedQuota(palette: p)
            }

            if let usageSummary = item.usageSummary {
                Text(AppLocalization.localize(usageSummary))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Footer: Live Stage Telemetry Pill or Stamp (replaces meaningless bouncing bars)
            if let statusDetail = item.statusDetail, !statusDetail.isEmpty {
                HStack(spacing: 8) {
                    if item.isActive, let stageLabel = item.activeStageLabel {
                        LiveStageCompactBadge(
                            label: stageLabel,
                            symbol: item.activeStageSymbol ?? (item.needsAttention ? "exclamationmark.triangle.fill" : "bolt.fill"),
                            tone: tone,
                            startedAt: item.activeStartedAt,
                            stepCount: item.activeStepCount
                        )
                    }
                    Text(AppLocalization.localize(statusDetail))
                        .font(.caption)
                        .foregroundStyle(item.needsAttention ? p.warning : .secondary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let stamp = item.stamp, !stamp.isEmpty {
                        Text(AppLocalization.localize(stamp))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 2)
            } else if let stamp = item.stamp, !stamp.isEmpty {
                HStack {
                    Spacer()
                    Text(AppLocalization.localize(stamp))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.agent.\(item.source.rawValue)")
    }

    private func metricSummary(palette p: OverviewPalette) -> some View {
        HStack(alignment: .center, spacing: 16) {
            if item.ringTopProgress != nil || item.ringBottomProgress != nil {
                SplitQuotaArcRing(
                    topProgress: item.ringTopProgress,
                    bottomProgress: item.ringBottomProgress,
                    topTint: item.ringTopWarning ? p.warning : p.accent,
                    bottomTint: item.ringBottomWarning ? p.warning : p.accent.opacity(0.76),
                    track: p.meterTrack,
                    size: 62,
                    lineWidth: 5.5,
                    centerSymbol: item.symbol,
                    centerTint: (item.needsAttention ? p.warning : p.accent).opacity(0.75)
                )
            }

            HStack(alignment: .top, spacing: 16) {
                metricColumn(item.primarySlot, palette: p)
                    .overlay(alignment: .trailing) {
                        if item.secondarySlot != nil {
                            Rectangle()
                                .fill(p.hairline)
                                .frame(width: 1)
                                .padding(.vertical, 4)
                                .offset(x: 8)
                                .accessibilityHidden(true)
                        }
                    }
                if let secondary = item.secondarySlot {
                    metricColumn(secondary, palette: p)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }

    private func groupedQuota(palette: OverviewPalette) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(item.quotaGroups) { group in
                VStack(alignment: .leading, spacing: 7) {
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    HStack(alignment: .top, spacing: 16) {
                        metricColumn(group.fiveHour, palette: palette)
                        metricColumn(group.weekly, palette: palette)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("home.agent.\(item.source.rawValue).quota.\(group.id)")
            }
        }
    }

    private func metricColumn(_ slot: OverviewMetricSlot, palette p: OverviewPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: AppLocalization.localize(slot.label))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            renderedValue(slot.value, warning: slot.warning, palette: p)

            if let detail = slot.detail, !detail.isEmpty {
                Text(verbatim: AppLocalization.localize(detail))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func renderedValue(_ raw: String, warning: Bool, palette p: OverviewPalette) -> some View {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let num = trimmed.hasSuffix("%") ? String(trimmed.dropLast()) : ""
        if !num.isEmpty, num.allSatisfy({ $0.isNumber || $0 == "." }) {
            (
                Text(verbatim: num)
                    .font(.system(size: metricSize, weight: .bold, design: .default))
                    .tracking(-0.6)
                    .foregroundStyle(warning ? p.warning : Color.primary)
                + Text(verbatim: "%")
                    .font(.system(size: metricSize * 0.48, weight: .semibold, design: .default))
                    .foregroundStyle(warning ? p.warning.opacity(0.78) : Color.secondary)
            )
            .monospacedDigit()
            .modifier(NativeNumericFeedback())
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        } else {
            Text(verbatim: AppLocalization.localize(trimmed))
                .font(.system(size: metricSize * 0.78, weight: .bold, design: .default))
                .monospacedDigit()
                .modifier(NativeNumericFeedback())
                .foregroundStyle(warning ? p.warning : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }
}

// MARK: - Redesigned Multi-Agent Overview Bento Deck (macOS 26/27 Liquid Glass)

struct MacWorkspaceOverview: View {
    let width: CGFloat
    let agentCards: [OverviewAgentCardModel]
    let heatmapObservations: [CodexQuotaObservation]
    let heatmapUsages: [Usage]
    let now: Date
    let liveActiveCount: Int
    let liveStatus: String
    let liveDetail: String?
    let liveActive: Bool
    let liveNeedsAttention: Bool
    var liveActivityKind: CodexActivity.Kind? = nil
    var liveStepCount: Int = 0
    var liveStartedAt: Date? = nil
    let primaryActiveSource: DevTaskSource?
    let onOpenQuota: () -> Void
    let onOpenTrends: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var gridColumns: [GridItem] {
        let column = GridItem(.flexible(), spacing: 16, alignment: .topLeading)
        return width < 680 || agentCards.count <= 1 ? [column] : [column, column]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 1. Live Attention / Active Strip (compact, jumps straight to host when active)
            if liveActive {
                liveStrip
            }

            // 2. Equal-Weight Multi-Agent Grid (all user-enabled agents shown fairly)
            if !agentCards.isEmpty {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                    ForEach(agentCards) { card in
                        OverviewAgentCard(
                            item: card,
                            onOpenQuota: onOpenQuota,
                            onFocusHost: {
                                if !HostAppActivator.activate(source: card.source) {
                                    onOpenQuota()
                                }
                            }
                        )
                    }
                }
            }

            // 3. Full-Width Interactive 12-Week Consumption Heatmap + 24h Distribution
            ActivityHeatmapCard(
                observations: heatmapObservations,
                usages: heatmapUsages,
                now: now,
                showHourlyDistribution: true,
                title: "近 12 周消耗热力图",
                onOpenTrends: onOpenTrends
            )
            .continuumScrollBand()
        }
        .frame(width: width, alignment: .topLeading)
    }

    private var liveStrip: some View {
        let p = OverviewPalette(scheme, contrast)
        let tone = liveNeedsAttention ? p.warning : p.accent

        return ContinuumCard(padding: 16, cornerRadius: 20, interactive: true) {
            HStack(spacing: 12) {
                ContinuumPulseDot(color: tone, active: true, dotSize: 7.5)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(AppLocalization.localize(liveStatus))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(liveNeedsAttention ? p.warning : .primary)
                        if liveActiveCount > 1 {
                            Text("\(liveActiveCount) 项任务并行")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(tone)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(tone.opacity(0.13), in: Capsule())
                        }
                    }
                    if let liveDetail, !liveDetail.isEmpty {
                        Text(AppLocalization.localize(liveDetail))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 10)

                LiveExecutionStageStrip(
                    currentStage: Self.resolveStage(kind: liveActivityKind, needsAttention: liveNeedsAttention),
                    needsAttention: liveNeedsAttention,
                    stepCount: liveStepCount,
                    startedAt: liveStartedAt,
                    compact: true
                )

                if let source = primaryActiveSource, !source.isThirdParty {
                    Button {
                        if !HostAppActivator.activate(source: source) {
                            onOpenQuota()
                        }
                    } label: {
                        Label(liveNeedsAttention ? "立即审批" : "切到窗口", systemImage: "arrow.up.forward")
                    }
                    .buttonStyle(ContinuumGlassButtonStyle(prominent: liveNeedsAttention))
                }

                Button(action: onOpenQuota) {
                    Label("实时看板", systemImage: "waveform.path.ecg")
                }
                .buttonStyle(ContinuumGlassButtonStyle())
                .accessibilityIdentifier("home.live-progress")
            }
        }
    }

    private static func resolveStage(kind: CodexActivity.Kind?, needsAttention: Bool) -> LiveExecutionStageStrip.Stage {
        if needsAttention { return .review }
        switch kind {
        case .fileChange: return .edit
        case .command, .tool: return .execute
        case .message, .completed: return .review
        default: return .analyze
        }
    }
}

// MARK: - Empty ledger

struct MacEmptyLedger: View {
    let onAdd: () -> Void
    let onCompare: () -> Void
    let onImport: () -> Void

    init(onAdd: @escaping () -> Void, onCompare: @escaping () -> Void, onImport: @escaping () -> Void) {
        self.onAdd = onAdd
        self.onCompare = onCompare
        self.onImport = onImport
    }

    var body: some View {
        ContinuumCard(padding: 22, cornerRadius: 22) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(BrandPalette.accent.opacity(0.12))
                        .frame(width: 44, height: 44)
                    Image(systemName: "rectangle.stack.badge.plus")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(BrandPalette.accent)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("还没有订阅账户")
                        .font(.title3.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("连接本机工具后会自动导入，也可手动添加你在用的 AI 服务。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { addButton; compareButton; importButton }
                VStack(alignment: .leading, spacing: 10) {
                    addButton
                    HStack(spacing: 10) { compareButton; importButton }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var addButton: some View {
        Button(action: onAdd) {
            Label("添加服务", systemImage: "plus")
        }
        .buttonStyle(ContinuumGlassButtonStyle(prominent: true))
        .accessibilityIdentifier("home.empty-add-account")
    }

    private var compareButton: some View {
        Button(action: onCompare) {
            Label("费用对比", systemImage: "chart.bar.xaxis")
        }
        .buttonStyle(ContinuumGlassButtonStyle())
        .accessibilityIdentifier("home.compare")
    }

    private var importButton: some View {
        Button(action: onImport) {
            Label("导入备份", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(ContinuumGlassButtonStyle())
        .accessibilityIdentifier("home.import-backup")
    }
}
#endif
