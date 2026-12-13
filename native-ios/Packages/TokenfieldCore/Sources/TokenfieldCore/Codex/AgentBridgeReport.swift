import Darwin
import Foundation

/// Version 1 of the local JSON interface for independently developed Agent adapters.
public struct AgentBridgeReport: Equatable, Identifiable, Sendable {
    public struct QuotaWindow: Decodable, Equatable, Identifiable, Sendable {
        public let id: String
        public let label: String
        public let observedAt: Date
        public let resetsAt: Date?
        public let remainingPercent: Double?
        public let remaining: Double?
        public let limit: Double?
        public let unit: String?

        public var remainingRatio: Double? {
            if let remainingPercent { return remainingPercent / 100 }
            guard let remaining, let limit else { return nil }
            return remaining / limit
        }

        public func isCurrent(at now: Date) -> Bool {
            (-30 ... 12 * 3_600).contains(now.timeIntervalSince(observedAt)) &&
                (resetsAt.map { now < $0 } ?? true)
        }

        fileprivate func isValid(at reportTime: Date) -> Bool {
            guard AgentBridgeReport.isRecordID(id),
                  AgentBridgeReport.isShortText(label, maximum: 48),
                  observedAt <= reportTime,
                  remainingPercent != nil || remaining != nil,
                  remainingPercent.map({ $0.isFinite && (0...100).contains($0) }) ?? true else {
                return false
            }
            if let remaining {
                guard remaining.isFinite, remaining >= 0,
                      let unit, AgentBridgeReport.isShortText(unit, maximum: 20) else { return false }
            }
            if let limit {
                guard let remaining, limit.isFinite, limit > 0, remaining <= limit else { return false }
            }
            return unit == nil || remaining != nil
        }
    }

    public struct DailyUsage: Decodable, Equatable, Identifiable, Sendable {
        public let date: String
        public let totalTokens: Int64?
        public let requests: Int64?
        public let inputTokens: Int64?
        public let cachedTokens: Int64?
        public let outputTokens: Int64?
        public let model: String?

        public var id: String { date }

        public init(
            date: String, totalTokens: Int64?, requests: Int64?,
            inputTokens: Int64? = nil, cachedTokens: Int64? = nil,
            outputTokens: Int64? = nil, model: String? = nil
        ) {
            self.date = date
            self.totalTokens = totalTokens
            self.requests = requests
            self.inputTokens = inputTokens
            self.cachedTokens = cachedTokens
            self.outputTokens = outputTokens
            self.model = model
        }

        fileprivate var isValid: Bool {
            guard totalTokens != nil || requests != nil,
                  totalTokens.map({ $0 >= 0 }) ?? true,
                  requests.map({ $0 >= 0 }) ?? true,
                  inputTokens.map({ $0 >= 0 }) ?? true,
                  cachedTokens.map({ $0 >= 0 }) ?? true,
                  outputTokens.map({ $0 >= 0 }) ?? true,
                  model.map({ AgentBridgeReport.isShortText($0, maximum: 80) }) ?? true,
                  let parsed = try? AgentBridgeReport.dayFormat(timeZone: .gmt).parse(date) else { return false }
            return AgentBridgeReport.dayKey(for: parsed, timeZone: .gmt) == date
        }
    }

    public let id: String
    public let displayName: String
    public let updatedAt: Date
    public let providesSessionStatus: Bool
    public let sessions: [ExternalAgentSessionSnapshot]
    public let quotaWindows: [QuotaWindow]
    public let dailyUsage: [DailyUsage]

    public var source: DevTaskSource { .thirdParty(id: id, name: displayName) }

    /// Returns a copy with a user-customized display name applied to both the report and its sessions.
    public func withDisplayName(_ customName: String) -> Self {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != displayName else { return self }
        let updatedSource = DevTaskSource.thirdParty(id: id, name: trimmed)
        let updatedSessions = sessions.map { session in
            session.withRenamedSource(updatedSource, oldDisplayName: displayName, newDisplayName: trimmed)
        }
        return Self(
            id: id,
            displayName: trimmed,
            updatedAt: updatedAt,
            providesSessionStatus: providesSessionStatus,
            sessions: updatedSessions,
            quotaWindows: quotaWindows,
            dailyUsage: dailyUsage
        )
    }

    public func activeSessions(at now: Date) -> [ExternalAgentSessionSnapshot] {
        sessions.filter { [.running, .waitingForApproval, .waitingForInput].contains($0.phase(at: now)) }
    }

    public func usage(for day: Date, timeZone: TimeZone = .current) -> DailyUsage? {
        let key = Self.dayKey(for: day, timeZone: timeZone)
        return dailyUsage.first { $0.date == key }
    }

    private struct Envelope: Decodable {
        let schemaVersion: Int
        let agentId: String
        let displayName: String
        let updatedAt: Date
        let sessions: [SessionRecord]?
        let quotaWindows: [QuotaWindow]?
        let dailyUsage: [DailyUsage]?
    }

    private struct SessionRecord: Decodable {
        let id: String
        let phase: CodexTaskPhase
        let startedAt: Date?
        let updatedAt: Date
        let activity: CodexActivity.Kind?

        func isValid(at reportTime: Date) -> Bool {
            AgentBridgeReport.isRecordID(id) && updatedAt <= reportTime &&
                (startedAt.map { $0 <= updatedAt } ?? true)
        }
    }

    static let maximumFileBytes = 128 * 1_024

    static func isAgentID(_ id: String) -> Bool {
        let bytes = id.utf8
        guard (1...48).contains(bytes.count), let first = bytes.first, let last = bytes.last,
              isLowercaseOrDigit(first), isLowercaseOrDigit(last) else { return false }
        return bytes.allSatisfy { isLowercaseOrDigit($0) || $0 == 45 }
    }

    private static func isLowercaseOrDigit(_ byte: UInt8) -> Bool {
        (97...122).contains(byte) || (48...57).contains(byte)
    }

    private static func isRecordID(_ id: String) -> Bool {
        (1...96).contains(id.utf8.count) &&
            id.utf8.allSatisfy { isLowercaseOrDigit($0) || (65...90).contains($0) || [45, 46, 95].contains($0) }
    }

    private static func isShortText(_ value: String, maximum: Int) -> Bool {
        (1...maximum).contains(value.count) &&
            value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
            value.rangeOfCharacter(from: .controlCharacters) == nil &&
            value.rangeOfCharacter(from: .newlines) == nil
    }

    private static func dayFormat(timeZone: TimeZone) -> Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day().dateSeparator(.dash)
    }

    private static func dayKey(for date: Date, timeZone: TimeZone) -> String {
        dayFormat(timeZone: timeZone).format(date)
    }

    static func decode(_ data: Data, expectedID: String, now: Date) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let timestamp = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp) {
                return date
            }
            if let date = try? Date.ISO8601FormatStyle().parse(timestamp) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an ISO 8601 timestamp")
        }
        let value = try decoder.decode(Envelope.self, from: data)
        let sessions = value.sessions ?? []
        let quotas = value.quotaWindows ?? []
        let usage = value.dailyUsage ?? []
        guard value.schemaVersion == 1, value.agentId == expectedID, isAgentID(value.agentId),
              isShortText(value.displayName, maximum: 40), value.updatedAt <= now.addingTimeInterval(30),
              sessions.count <= 32, Set(sessions.map(\.id)).count == sessions.count,
              sessions.allSatisfy({ $0.isValid(at: value.updatedAt) }),
              quotas.count <= 16, Set(quotas.map(\.id)).count == quotas.count,
              quotas.allSatisfy({ $0.isValid(at: value.updatedAt) }),
              usage.count <= 90, Set(usage.map(\.date)).count == usage.count,
              usage.allSatisfy(\.isValid) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid Tokenfield Agent Bridge v1 report"))
        }
        let source = DevTaskSource.thirdParty(id: value.agentId, name: value.displayName)
        let projectedSessions = sessions.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }.map { session in
            ExternalAgentSessionSnapshot(
                id: session.id,
                source: source,
                title: value.displayName,
                startedAt: session.startedAt,
                lastActivityAt: session.updatedAt,
                activities: session.activity.map { [.init(timestamp: session.updatedAt, kind: $0)] } ?? [],
                phase: session.phase
            )
        }
        return Self(id: value.agentId, displayName: value.displayName, updatedAt: value.updatedAt,
                    providesSessionStatus: value.sessions != nil,
                    sessions: projectedSessions, quotaWindows: quotas, dailyUsage: usage.sorted { $0.date > $1.date })
    }
}

public actor AgentBridgeReader {
    public struct Snapshot: Equatable, Sendable {
        public let reports: [AgentBridgeReport]
        public let rejectedAgentIDs: [String]
    }

    public nonisolated let rootURL: URL

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    public func refresh(now: Date = Date()) throws -> Snapshot {
        let files = try FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var reports: [AgentBridgeReport] = []
        var rejected: [String] = []
        for url in files where url.pathExtension == "json" {
            try Task.checkCancellation()
            let id = url.deletingPathExtension().lastPathComponent
            guard AgentBridgeReport.isAgentID(id) else { continue }
            do {
                let data = try Self.readReport(at: url)
                reports.append(try AgentBridgeReport.decode(data, expectedID: id, now: now))
            } catch {
                rejected.append(id)
            }
        }
        return Snapshot(reports: reports, rejectedAgentIDs: rejected)
    }

    private static func readReport(at url: URL) throws -> Data {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1
        }
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }

        var info = stat()
        let maximum = AgentBridgeReport.maximumFileBytes
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= maximum,
              let data = try handle.read(upToCount: maximum + 1), data.count <= maximum else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }
}
