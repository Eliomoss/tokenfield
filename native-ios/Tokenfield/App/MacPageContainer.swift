#if os(macOS)
import AppKit
import Observation
import QuartzCore
import SwiftUI
import TokenfieldCore

/// Per-page active flag injected into each isolated NSHostingController so hidden pages
/// suspend timers, snapshots, and background observers immediately on switch.
@MainActor
@Observable
final class PageActivity {
    var isActive: Bool
    init(isActive: Bool) { self.isActive = isActive }
}

/// Per-page isolated NavigationStack path so switching tabs never invalidates another tab's stack.
@MainActor
@Observable
final class PageRouteStack {
    var path: [MacDetailRoute] = []
}

/// Signal bus for cross-tab jump requests into CodexDashboard without recreating its hosting controller.
@MainActor
@Observable
final class CodexDashboardSignals {
    var focusRequest = 0
    var alertsRequest = 0
    var trendsRequest = 0
}

/// Stable reference bundle of open-source app-wide @Observable stores injected once into each isolated page host.
@MainActor
struct MacPageEnvironmentBundle {
    let store: AppStore
    let notifications: NotificationService
    let cloud: CloudSyncService
    let folderSync: FolderSyncService
    let exchangeRates: ExchangeRateStore
    let backupCenter: BackupCenterStore
    let updateService: AppUpdateService
    let codexMonitor: CodexMonitorStore
    let antigravityMonitor: AntigravityMonitorStore
    let claudeCodeMonitor: ClaudeCodeMonitorStore
    let geminiCLIMonitor: GeminiCLIMonitorStore
    let cursorMonitor: CursorMonitorStore
    let agentBridge: AgentBridgeMonitorStore
    let thirdPartyPricing: ThirdPartyAgentPricingStore
    let telemetryHub: TelemetryHub
    let quotaAlerts: CodexQuotaAlertStore
    let quotaResetReminders: CodexQuotaResetReminderStore
    let quotaHistory: CodexQuotaHistoryStore
    let quotaWasteGuard: CodexQuotaWasteGuardStore
    let approvalReminders: CodexApprovalReminderStore
    let agentVisibility: AgentVisibilityPreferences
    let menuBarPreferences: CodexMenuBarPreferences
    let islandPreferences: DynamicIslandPreferences
    let githubCard: GitHubCardPublisherStore
    let heatmapCache: ActivityHeatmapCache
}

/// Bridges per-page `PageActivity` and `PageRouteStack` into an isolated `NSHostingController`.
private struct IsolatedPageRoot<Content: View>: View {
    let activity: PageActivity
    @Bindable var routeStack: PageRouteStack
    let env: MacPageEnvironmentBundle
    let jumpToTab: (Int) -> Void
    @ViewBuilder let pageContent: () -> Content
    @ViewBuilder let detailDestination: (MacDetailRoute) -> AnyView
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        NavigationStack(path: $routeStack.path) {
            pageContent()
                .navigationDestination(for: MacDetailRoute.self) { route in
                    detailDestination(route)
                }
        }
        .background(Color.clear)
        .tint(BrandPalette.accent)
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        .environment(\.isPageActive, activity.isActive)
        .environment(\.tokenfieldJumpToTab, jumpToTab)
        .environment(env.store)
        .environment(env.notifications)
        .environment(env.cloud)
        .environment(env.folderSync)
        .environment(env.exchangeRates)
        .environment(env.backupCenter)
        .environment(env.updateService)
        .environment(env.codexMonitor)
        .environment(env.antigravityMonitor)
        .environment(env.claudeCodeMonitor)
        .environment(env.geminiCLIMonitor)
        .environment(env.cursorMonitor)
        .environment(env.agentBridge)
        .environment(env.thirdPartyPricing)
        .environment(env.telemetryHub)
        .environment(env.quotaAlerts)
        .environment(env.quotaResetReminders)
        .environment(env.quotaHistory)
        .environment(env.quotaWasteGuard)
        .environment(env.approvalReminders)
        .environment(env.agentVisibility)
        .environment(env.menuBarPreferences)
        .environment(env.islandPreferences)
        .environment(env.githubCard)
        .environment(env.heatmapCache)
    }
}

/// AppKit isolated per-page container:
/// - Each tab owns an isolated `NSHostingController` with its own `AttributeGraph` and `sizingOptions = []`.
/// - Only the active page stays attached to the window view hierarchy; hidden pages are removed via
///   `removeFromSuperview()`, eliminating hidden-page layout, constraint, and AttributeGraph churn.
/// - Page transitions run purely in Core Animation / `NSAnimationContext` at 120Hz with zero per-frame SwiftUI relayout.
@MainActor
final class MacPageContainerViewController: NSViewController {
    private final class Entry {
        let page: Int
        let controller: NSHostingController<AnyView>
        let activity: PageActivity
        let routeStack: PageRouteStack
        var lastHiddenAt: Date?

        init(page: Int, controller: NSHostingController<AnyView>, activity: PageActivity, routeStack: PageRouteStack) {
            self.page = page
            self.controller = controller
            self.activity = activity
            self.routeStack = routeStack
        }
    }

    private let permanentPages: Set<Int> = [0, 4]
    private let maxCachedTransientPages = 3
    private let transientEvictionSeconds: TimeInterval = 60

    private var entries: [Int: Entry] = [:]
    private var currentPage: Int?
    private var transitionGeneration: UInt64 = 0
    private var evictionTask: Task<Void, Never>?

    var pageBuilder: ((Int) -> AnyView)?
    var detailBuilder: ((MacDetailRoute) -> AnyView)?
    var environmentBundle: MacPageEnvironmentBundle?
    var onJumpToTab: ((Int) -> Void)?

    override func loadView() {
        let root = NSView(frame: .zero)
        root.wantsLayer = true
        root.autoresizingMask = [.width, .height]
        self.view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard let page = currentPage, let entry = entries[page] else { return }
        if entry.controller.view.frame != view.bounds {
            entry.controller.view.frame = view.bounds
        }
    }

    func show(page: Int, reduceMotion: Bool) {
        guard currentPage != page else { return }
        guard let incoming = entry(for: page) else { return }

        transitionGeneration &+= 1
        let gen = transitionGeneration

        let previousPage = currentPage
        let outgoing = previousPage.flatMap { entries[$0] }
        for subview in view.subviews where subview !== outgoing?.controller.view && subview !== incoming.controller.view {
            subview.layer?.removeAllAnimations()
            subview.alphaValue = 1
            subview.removeFromSuperview()
        }

        if let outgoing {
            outgoing.activity.isActive = false
            outgoing.lastHiddenAt = Date()
        }

        incoming.activity.isActive = true
        incoming.lastHiddenAt = nil
        currentPage = page

        let incomingView = incoming.controller.view
        incomingView.layer?.removeAllAnimations()
        incomingView.frame = view.bounds
        incomingView.autoresizingMask = [.width, .height]
        if incomingView.superview !== view {
            view.addSubview(incomingView)
        }
        incomingView.layoutSubtreeIfNeeded()

        guard let outgoing, outgoing.controller.view !== incomingView else {
            incomingView.alphaValue = 1
            incomingView.layer?.transform = CATransform3DIdentity
            trimAndScheduleEviction()
            return
        }

        let outgoingView = outgoing.controller.view
        outgoingView.layer?.removeAllAnimations()

        if reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            incomingView.alphaValue = 1
            incomingView.layer?.transform = CATransform3DIdentity
            outgoingView.removeFromSuperview()
            trimAndScheduleEviction()
            return
        }

        incomingView.wantsLayer = true
        outgoingView.wantsLayer = true
        incomingView.alphaValue = 0
        outgoingView.alphaValue = 1

        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        if let layer = incomingView.layer {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = -6.0
            slide.toValue = 0.0
            slide.duration = 0.19
            slide.timingFunction = timing
            layer.transform = CATransform3DIdentity
            layer.add(slide, forKey: "tokenfield.page.slide")
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.19
            context.timingFunction = timing
            context.allowsImplicitAnimation = true
            incomingView.animator().alphaValue = 1
            outgoingView.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak outgoingView] in
            Task { @MainActor in
                guard let self, let outgoingView else { return }
                if let active = self.currentPage, self.entries[active]?.controller.view === outgoingView {
                    outgoingView.alphaValue = 1
                    return
                }
                outgoingView.alphaValue = 1
                outgoingView.removeFromSuperview()
                if self.transitionGeneration == gen {
                    self.trimAndScheduleEviction()
                }
            }
        })
    }

    func popToRoot(page: Int) {
        guard let entry = entries[page], !entry.routeStack.path.isEmpty else { return }
        entry.routeStack.path = []
    }

    func push(route: MacDetailRoute, on page: Int) {
        guard let entry = entry(for: page) else { return }
        entry.routeStack.path = [route]
    }

    func invalidatePages(notIn allowed: Set<Int>) {
        for (page, entry) in entries where !allowed.contains(page) && page != currentPage {
            entry.activity.isActive = false
            entry.controller.view.removeFromSuperview()
            entry.controller.removeFromParent()
            entries.removeValue(forKey: page)
        }
    }

    private func entry(for page: Int) -> Entry? {
        if let existing = entries[page] {
            return existing
        }
        guard let pageBuilder, let detailBuilder, let env = environmentBundle else { return nil }
        let activity = PageActivity(isActive: false)
        let routeStack = PageRouteStack()
        let jump = onJumpToTab ?? { _ in }
        let root = IsolatedPageRoot(
            activity: activity,
            routeStack: routeStack,
            env: env,
            jumpToTab: jump,
            pageContent: { pageBuilder(page) },
            detailDestination: detailBuilder
        )
        let host = NSHostingController(rootView: AnyView(root))
        host.sizingOptions = []
        host.view.wantsLayer = true
        host.view.autoresizingMask = [.width, .height]
        addChild(host)
        let created = Entry(page: page, controller: host, activity: activity, routeStack: routeStack)
        entries[page] = created
        return created
    }

    private func trimAndScheduleEviction() {
        let transient = entries.values
            .filter { !permanentPages.contains($0.page) && $0.page != currentPage }
            .sorted { ($0.lastHiddenAt ?? .distantPast) > ($1.lastHiddenAt ?? .distantPast) }

        if transient.count > maxCachedTransientPages {
            for victim in transient.dropFirst(maxCachedTransientPages) {
                evict(victim)
            }
        }

        evictionTask?.cancel()
        let remaining = entries.values.filter { !permanentPages.contains($0.page) && $0.page != currentPage }
        guard !remaining.isEmpty else { return }

        evictionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, !Task.isCancelled else { return }
            let cutoff = Date().addingTimeInterval(-self.transientEvictionSeconds)
            for entry in self.entries.values where !self.permanentPages.contains(entry.page) && entry.page != self.currentPage {
                if let hiddenAt = entry.lastHiddenAt, hiddenAt <= cutoff {
                    self.evict(entry)
                }
            }
        }
    }

    private func evict(_ entry: Entry) {
        entry.activity.isActive = false
        entry.controller.view.removeFromSuperview()
        entry.controller.removeFromParent()
        entries.removeValue(forKey: entry.page)
    }
}

struct MacPageContainerCommand: Equatable {
    enum Kind: Equatable {
        case popToRoot(Int)
        case push(page: Int, route: MacDetailRoute)
    }
    let revision: Int
    let kind: Kind
}

struct MacPageContainerRepresentable: NSViewControllerRepresentable {
    let activePage: Int
    let allowedPages: Set<Int>
    let reduceMotion: Bool
    let command: MacPageContainerCommand?
    let environmentBundle: MacPageEnvironmentBundle
    let onJumpToTab: (Int) -> Void
    let pageBuilder: (Int) -> AnyView
    let detailBuilder: (MacDetailRoute) -> AnyView

    final class Coordinator {
        var lastCommandRevision: Int = -1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSViewController(context: Context) -> MacPageContainerViewController {
        let vc = MacPageContainerViewController()
        vc.environmentBundle = environmentBundle
        vc.onJumpToTab = onJumpToTab
        vc.pageBuilder = pageBuilder
        vc.detailBuilder = detailBuilder
        vc.show(page: activePage, reduceMotion: true)
        return vc
    }

    func updateNSViewController(_ vc: MacPageContainerViewController, context: Context) {
        vc.invalidatePages(notIn: allowedPages)
        vc.show(page: activePage, reduceMotion: reduceMotion)
        if let command, command.revision != context.coordinator.lastCommandRevision {
            context.coordinator.lastCommandRevision = command.revision
            switch command.kind {
            case .popToRoot(let page):
                vc.popToRoot(page: page)
            case .push(let page, let route):
                vc.push(route: route, on: page)
            }
        }
    }
}
#endif
