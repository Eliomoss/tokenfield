import Foundation

/// Keeps each model pool's short and weekly limits together, including the bridge-only case.
public struct AntigravityLiveQuota: Equatable, Sendable {
    public struct Pool: Identifiable, Equatable, Sendable {
        public let id: String
        public let readings: QuotaUsabilityResolver.Readings

        public var title: String {
            switch id {
            case "gemini": "Gemini"
            case "3p": "Claude / GPT"
            case "claude": "Claude"
            case "gpt": "GPT"
            default: id
            }
        }
    }

    public let pools: [Pool]
    public let activePoolID: String?

    public init(account: AntigravityAccountQuotaSnapshot?, bridge: AntigravityQuotaBridgeSnapshot?, now: Date) {
        func readings(_ fiveHour: AntigravityQuotaWindow?, _ weekly: AntigravityQuotaWindow?, reportAt: Date?) -> QuotaUsabilityResolver.Readings {
            func reading(_ window: AntigravityQuotaWindow?) -> QuotaUsabilityResolver.Reading? {
                guard let window, let observed = window.observedAt ?? reportAt,
                      observed <= now, window.remainingPercent.isFinite,
                      (0...100).contains(window.remainingPercent) else { return nil }
                if window.remainingPercent > 0 {
                    guard now.timeIntervalSince(observed) <= 12 * 3_600, window.isCurrent(at: now) else { return nil }
                }
                return .init(remaining: window.remainingPercent, resetsAt: window.resetsAt, observedAt: observed)
            }
            return .init(fiveHour: reading(fiveHour), weekly: reading(weekly))
        }

        let reportPools = account?.pools ?? []
        var resolved = reportPools.map { pool in
            Pool(id: pool.id, readings: readings(pool.fiveHour, pool.weekly, reportAt: account?.updatedAt))
        }
        let modelPool = Self.poolID(for: bridge?.activeModel) ?? Self.poolID(for: bridge?.poolName)
        if let bridge {
            let bridgeReadings = readings(bridge.fiveHour, bridge.weekly, reportAt: bridge.updatedAt)
            let id = modelPool ?? "antigravity"
            if !bridgeReadings.isEmpty, modelPool != nil || resolved.isEmpty,
               !resolved.contains(where: { $0.id == id }) {
                resolved.append(.init(id: id, readings: bridgeReadings))
            }
        }
        pools = resolved
        activePoolID = modelPool ?? (resolved.count == 1 ? resolved.first?.id : nil)
    }

    public static func poolID(for model: String?) -> String? {
        guard let name = model?.lowercased() else { return nil }
        if name == "3p" || name.contains("claude") || name.contains("gpt") { return "3p" }
        if name.contains("gemini") { return "gemini" }
        return nil
    }
}
