#if os(macOS)
import Observation
import SwiftUI

/// Keep the same TimelineView and its content mounted when changing the schedule.
/// Avoids synchronous relayout/date-formatting bursts on rapid tab switches.
struct PageTimeline<Content: View>: View {
    @Environment(\.isPageActive) private var isPageActive
    @State private var resumedAt = Date()
    let interval: TimeInterval
    @ViewBuilder var content: (Date) -> Content

    var body: some View {
        TimelineView(Schedule(start: resumedAt, interval: interval, isActive: isPageActive)) { context in
            content(max(context.date, resumedAt))
        }
        .task(id: isPageActive) {
            guard isPageActive else { return }
            let elapsed = Date().timeIntervalSince(resumedAt)
            let staleThreshold = min(interval, 15)
            guard elapsed >= staleThreshold else { return }
            // Let the GPU page-switch spring finish before running a fresh tick.
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, isPageActive else { return }
            resumedAt = .now
        }
    }

    private struct Schedule: TimelineSchedule {
        let start: Date
        let interval: TimeInterval
        let isActive: Bool

        func entries(from startDate: Date, mode: Mode) -> AnySequence<Date> {
            if isActive {
                let schedule = PeriodicTimelineSchedule(from: start, by: interval)
                return AnySequence(schedule.entries(from: startDate, mode: mode))
            }
            let schedule = ExplicitTimelineSchedule([Date]())
            return AnySequence(schedule.entries(from: startDate, mode: mode))
        }
    }
}

/// Retain the last presentation while the page is hidden and resume observing its inputs on return.
/// Defers re-evaluation slightly on revisit so GPU transitions stay at 120fps, and skips redraws when unchanged.
struct PageSnapshot<ID: Equatable, Value, Content: View>: View {
    @Environment(\.isPageActive) private var isPageActive
    @State private var value: Value?
    let refreshID: ID
    let read: () -> Value
    let isEqual: (Value, Value) -> Bool
    @ViewBuilder var content: (Value) -> Content

    init(
        refreshID: ID,
        read: @escaping () -> Value,
        isEqual: @escaping (Value, Value) -> Bool = { _, _ in false },
        @ViewBuilder content: @escaping (Value) -> Content
    ) {
        self.refreshID = refreshID
        self.read = read
        self.isEqual = isEqual
        self.content = content
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let value {
                content(value)
            } else {
                Color.clear.frame(height: 1).accessibilityHidden(true)
            }
        }
        .task(id: isPageActive ? refreshID : nil) {
            guard isPageActive else { return }
            let (changes, updates) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            defer { updates.finish() }

            if value != nil {
                // Keep previously rendered page visible immediately; refresh after the transition finishes.
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, isPageActive else { return }
            }

            updates.yield()
            for await _ in changes {
                guard !Task.isCancelled else { return }
                // Observable writes signal before committing. Read again on the actor after the write.
                let next = withObservationTracking(read) { updates.yield() }
                if let current = value, isEqual(current, next) {
                    continue
                }
                value = next
            }
        }
    }
}

extension PageSnapshot where Value: Equatable {
    init(
        refreshID: ID,
        read: @escaping () -> Value,
        @ViewBuilder content: @escaping (Value) -> Content
    ) {
        self.init(refreshID: refreshID, read: read, isEqual: ==, content: content)
    }
}
#endif
