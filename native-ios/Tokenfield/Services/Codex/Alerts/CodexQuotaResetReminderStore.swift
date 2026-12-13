#if os(macOS)
import Foundation
import Observation
import TokenfieldCore

@MainActor @Observable
final class CodexQuotaResetReminderStore {
    private struct Preferences: Codable {
        var enabled = false
        var sourceID: String?
        var reportAfter: Date?
        var newestReport: Date?
        var confirmedSchedule: [CodexQuotaNotificationRequest]?
        var schedulePolicy: Int?
    }

    private struct Context: Equatable {
        var sourceID: String?
        var quota: CodexQuotaSnapshot?
        var accountUsage = SharedUsageSummary()
        var healthy = false
        var disconnected = false
    }

    private static let preferenceKey = "codex.quota-reset-reminders.v1"
    private static let prefix = CodexQuotaNotificationRequest.resetPrefix

    private(set) var permission = CodexQuotaNotificationPermission.notDetermined {
        didSet { if oldValue != permission { onCoverageChange?() } }
    }
    private(set) var isRequestingPermission = false
    private(set) var scheduledDates: [Date] = []
    private(set) var lastIssue: String?
    private var preferences: Preferences
    private var context = Context()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transport: any CodexQuotaResetNotificationTransport
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var workFinished = true
    @ObservationIgnored private var permissionRequest: UUID?
    @ObservationIgnored var onCoverageChange: (() -> Void)?

    var isEnabled: Bool { preferences.enabled }
    var isConnected: Bool { context.healthy && context.sourceID != nil && !context.disconnected }
    var ownsLiveResetSchedule: Bool { isEnabled && isConnected && !needsSourceConfirmation && permission == .allowed }
    var needsSourceConfirmation: Bool {
        isEnabled && context.sourceID.map { $0 != preferences.sourceID } == true
    }

    init(defaults: UserDefaults = .standard, transport: any CodexQuotaResetNotificationTransport,
         now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.transport = transport
        self.now = now
        preferences = defaults.data(forKey: Self.preferenceKey)
            .flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
    }

    func updateContext(quota: CodexQuotaSnapshot?, directory: URL?, healthy: Bool, disconnected: Bool,
                       accountUsage: SharedUsageSummary = .init()) {
        let source = directory.flatMap { $0.isFileURL ? CodexQuotaAlertStore.sourceID(for: $0) : nil }
        let next = Context(sourceID: source, quota: healthy ? quota : nil,
                           accountUsage: healthy ? accountUsage : .init(), healthy: healthy, disconnected: disconnected)
        guard context != next else { return }
        if disconnected && !context.disconnected && preferences.sourceID != nil {
            preferences.reportAfter = now()
            preferences.newestReport = nil
            preferences.confirmedSchedule = nil
            savePreferences()
        }
        context = next
        if isEnabled && (requiresCleanup || isConnected) { schedule() }
    }

    func setEnabled(_ enabled: Bool) async {
        guard enabled != isEnabled else { return }
        if enabled {
            guard isConnected, let source = context.sourceID else { return }
            if preferences.sourceID != source {
                preferences.reportAfter = preferences.sourceID == nil ? nil : now()
                preferences.newestReport = nil
                preferences.confirmedSchedule = nil
                preferences.sourceID = source
            }
        } else {
            permissionRequest = nil
            isRequestingPermission = false
            preferences.confirmedSchedule = nil
        }
        preferences.enabled = enabled
        lastIssue = nil
        savePreferences()
        if enabled { await requestPermission() }
        else { await schedule().value }
    }

    func reconfirmSource() async {
        guard isConnected, let source = context.sourceID else { return }
        preferences.sourceID = source
        preferences.reportAfter = now()
        preferences.newestReport = nil
        preferences.confirmedSchedule = nil
        lastIssue = nil
        savePreferences()
        await schedule(clear: true).value
    }

    func requestPermission() async {
        guard isEnabled, isConnected, !needsSourceConfirmation, !isRequestingPermission else { return }
        let request = UUID()
        let source = context.sourceID
        permissionRequest = request
        isRequestingPermission = true
        defer {
            if permissionRequest == request {
                permissionRequest = nil
                isRequestingPermission = false
            }
        }
        do {
            let current = await transport.authorization()
            guard permissionRequest == request, isConnected, context.sourceID == source else { return }
            let result = current == .notDetermined ? try await transport.requestAuthorization() : current
            guard permissionRequest == request, context.sourceID == source else { return }
            permission = result
            isRequestingPermission = false
            await schedule().value
        } catch {
            guard permissionRequest == request, context.sourceID == source else { return }
            lastIssue = "请求通知权限失败。请重试。"
        }
    }

    func refresh() async {
        if !workFinished, let work { await work.value }
        else { await schedule().value }
    }

    private var requiresCleanup: Bool { !isEnabled || context.disconnected || needsSourceConfirmation }

    @discardableResult private func schedule(clear: Bool = false) -> Task<Void, Never> {
        let previous = work
        previous?.cancel()
        generation &+= 1
        let ticket = generation
        workFinished = false
        let clearPending = clear || requiresCleanup
        if clearPending { scheduledDates = [] }
        let cleanup: Task<Void, Never>? = clearPending ? Task { @MainActor [transport] in
            await transport.cancelPending(prefix: Self.prefix)
        } : nil
        let next = Task { @MainActor [weak self] in
            defer { if self?.generation == ticket { self?.workFinished = true } }
            await cleanup?.value
            await previous?.value
            guard let self, !Task.isCancelled, !self.requiresCleanup else { return }
            await self.reconcile()
        }
        work = next
        return next
    }

    private func reconcile() async {
        guard !isRequestingPermission else { return }
        let result = await transport.authorization()
        guard !Task.isCancelled, !isRequestingPermission else { return }
        permission = result
        guard result == .allowed else {
            await transport.cancelPending(prefix: Self.prefix)
            if !Task.isCancelled { scheduledDates = [] }
            return
        }

        var pending = await transport.pendingResetReminders()
        guard !Task.isCancelled else { return }
        let current = now()
        if preferences.schedulePolicy != 2 {
            preferences.schedulePolicy = 2
            preferences.confirmedSchedule = nil
            preferences.newestReport = nil
            savePreferences()
            await transport.cancelPending(prefix: Self.prefix)
            guard !Task.isCancelled else { return }
            pending = [:]
        }
        scheduledDates = pending.values.filter { $0 > current }.sorted()
        guard isConnected, context.sourceID == preferences.sourceID else { return }
        let quota = CodexWorkspaceQuota(report: context.quota, accountUsage: context.accountUsage, now: current)
        let readings = quota.usabilityReadings(at: current)
        let lastReport = [quota.fiveHour?.observedAt, quota.weekly?.observedAt].compactMap { $0 }.max()
        if let lastReport, current.timeIntervalSince(lastReport) <= 300,
           preferences.reportAfter.map({ lastReport > $0 }) ?? true,
           preferences.newestReport.map({ lastReport >= $0 }) ?? true {
            let fresh = Self.requests(for: readings, now: current)
            if preferences.newestReport != lastReport || preferences.confirmedSchedule != fresh {
                preferences.newestReport = lastReport
                preferences.confirmedSchedule = fresh
                savePreferences()
            }
        }
        // macOS can drop pending requests during replacement. Replay a confirmed future date
        // for the same source while waiting for the next fresh quota report.
        guard let confirmed = preferences.confirmedSchedule else { return }
        let requests = confirmed.filter { request in
            request.identifier.hasPrefix(Self.prefix) &&
                request.deliveryDate.map { $0 > current } == true
        }
        let wanted = Set(requests.map(\.identifier))
        for id in pending.keys.sorted() where !wanted.contains(id) {
            await transport.cancelPending(identifier: id)
            guard !Task.isCancelled else { return }
            pending.removeValue(forKey: id)
        }
        lastIssue = nil
        for request in requests {
            guard let date = request.deliveryDate, date > now(), pending[request.identifier] != date else { continue }
            do {
                try await transport.enqueue(request)
                if Task.isCancelled {
                    await transport.cancelPending(identifier: request.identifier)
                    return
                }
                pending[request.identifier] = date
            } catch {
                guard !Task.isCancelled else { return }
                lastIssue = "部分重置提醒未能安排，请重试。"
            }
        }
        scheduledDates = pending.values.filter { $0 > now() }.sorted()
    }

    private static func requests(for readings: QuotaUsabilityResolver.Readings, now: Date) -> [CodexQuotaNotificationRequest] {
        let decision = QuotaUsabilityResolver.resolve(readings, at: now)
        func rounded(_ date: Date) -> Date {
            Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.up))
        }
        if let recovery = decision.recovery {
            let date = rounded(recovery.at)
            let id = "\(prefix)\(Int64(date.timeIntervalSince1970)).usable.\(recovery.window.rawValue)"
            return [.init(identifier: id, title: "Codex 额度预计恢复可用",
                          body: "受限窗口均已到预计重置时间。打开额度终端查看实时剩余额度。", deliveryDate: date)]
        }

        let grouped = Dictionary(grouping: decision.resets, by: { rounded($0.at) })
        return grouped.keys.sorted().map { date in
            let labels = grouped[date, default: []].map { $0.window == .fiveHour ? "主要" : "第二" }
            let windows = labels.count == 2 ? "两个额度窗口" : "\(labels[0])额度窗口"
            let id = "\(prefix)\(Int64(date.timeIntervalSince1970)).\(labels.joined(separator: "-"))"
            return .init(identifier: id, title: "Codex \(windows)预计重置",
                         body: "最近上报的预计重置时间已到。实际可用额度以 Codex 的新上报为准。",
                         deliveryDate: date)
        }
    }

    private func savePreferences() {
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: Self.preferenceKey) }
        onCoverageChange?()
    }
}
#endif
