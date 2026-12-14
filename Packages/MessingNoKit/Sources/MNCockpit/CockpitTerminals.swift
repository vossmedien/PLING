import CryptoKit
import Foundation

/// Only a display label and opaque binding travel in the encrypted heartbeat. No account, thread or directory.
public struct CockpitRecipient: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let project: String
    public let provider: String
    public let status: String
    public let run: String

    public init(id: String, project: String, provider: String, status: String, run: String) {
        self.id = id
        self.project = project
        self.provider = provider
        self.status = status
        self.run = run
    }

    public var label: String { "\(project) · \(provider) \(id.suffix(4).uppercased())" }
    public var activity: String {
        switch status {
        case "busy": "arbeitet"
        case "waiting": "wartet"
        default: "bereit"
        }
    }
}

public struct TerminalSnapshot: Decodable, Sendable {
    struct Question: Decodable, Sendable {
        let id: String
        let text: String
        let options: [String]
    }
    struct Report: Decodable, Sendable {
        let at: TimeInterval
        let text: String
    }
    let id, project, provider, status, run: String
    let started: TimeInterval
    let ended: TimeInterval?
    let questions: [Question]
    let report: Report?

    init(id: String, project: String, provider: String, status: String, run: String, started: TimeInterval,
         ended: TimeInterval?, questions: [Question], report: Report? = nil) {
        self.id = id
        self.project = project
        self.provider = provider
        self.status = status
        self.run = run
        self.started = started
        self.ended = ended
        self.questions = questions
        self.report = report
    }

    var recipient: CockpitRecipient? {
        guard UUID(uuidString: id) != nil, let title = CockpitSessionAnzeige.label(project),
              ["Codex", "OpenCode", "Claude", "agy"].contains(provider) else { return nil }
        return .init(id: id, project: title, provider: provider, status: status, run: run)
    }
}

public struct TerminalSend: Encodable, Sendable {
    let id, provider, run, text, request: String
    let event: String?
    let imageJPEG: Data?
}

public protocol CockpitTerminalPort: Sendable {
    func snapshot() async throws -> [TerminalSnapshot]
    func send(_ message: TerminalSend) async throws -> String
    func receipt(_ request: String) async throws -> String
}

extension CockpitSessionRow {
    var recipient: CockpitRecipient? {
        guard let status, ["working", "ready", "waiting"].contains(status),
              let accountID, !accountID.isEmpty, let threadID, !threadID.isEmpty,
              UUID(uuidString: sessionID) != nil else { return nil }
        let binding = SHA256.hash(data: Data("\(sessionID)\u{0}\(accountID)\u{0}\(threadID)".utf8))
        return .init(id: sessionID, project: CockpitSessionAnzeige.label(project ?? "") ?? "Cockpit",
                     provider: "Cockpit", status: status == "working" ? "busy" : status == "waiting" ? "waiting" : "idle",
                     run: Data(binding).base64EncodedString())
    }
}

extension CockpitEngine {
    var recipients: [CockpitRecipient] {
        let managed = sessionRows.values.compactMap(\.recipient)
        return (managed + terminals.values.filter { $0.status != "closed" }).sorted {
            ($0.project, $0.provider, $0.id) < ($1.project, $1.provider, $1.id)
        }
    }

    func terminalDelivery(_ record: CockpitRequestRecord, imageJPEG: Data? = nil) async -> [CockpitOutbound] {
        let id = record.conversation.sessionID
        let request = record.requestID
        let event = record.intent == .answer ? record.target?.eventID : nil
        guard let adapter = configuration.terminals, let target = terminals[id],
              target.status != "closed", let text = record.text,
              now().timeIntervalSince(record.sentAt) < 300,
              event != nil || record.target?.binding == target.run,
              imageJPEG == nil || (record.intent == .note && event == nil && target.provider == "Codex"),
              serviceState == .running, !writingTerminals.contains(id) else {
            return [await finish(request, .failed, "Session nicht mehr verfügbar oder beschäftigt. Bitte erneut auswählen.")]
        }
        writingTerminals.insert(id)
        defer { writingTerminals.remove(id) }
        await store.mutate { state in
            state.requests[request]?.stage = .relaying
            state.requests[request]?.retryable = false
        }
        guard await store.health() == .ok else { return [await finish(request, .failed, "Speicher gesperrt")] }
        let command = TerminalSend(id: id, provider: target.provider, run: target.run, text: text,
                                   request: request, event: event, imageJPEG: imageJPEG)
        guard serviceState == .running, terminals[id]?.run == target.run else {
            return [await finish(request, .failed, "Die Verbindung hat sich geändert.")]
        }
        let result = try? await adapter.send(command)
        switch result {
        case "pending":
            return [await finish(request, .relayed, "Eingereiht, wartet auf Abholung")]
        case "accepted", "queued":
            let detail = result == "queued" ? "Eingereiht" : "Von der Session angenommen"
            var out = [await finish(request, .answered, detail)]
            if let event { out += await closeQuestion(event, text: "Antwort übergeben.") }
            return out
        case "rejected":
            return [await finish(request, .failed, "Session oder Frage nicht mehr aktuell.")]
        default:
            return [await finish(request, .unknown, "Übergabe unklar. Bitte in der Session prüfen.")]
        }
    }

    func terminalImageDelivery(_ record: CockpitRequestRecord, imageJPEG: Data) async -> [CockpitOutbound] {
        await terminalDelivery(record, imageJPEG: imageJPEG)
    }

    func checkMailbox(_ record: CockpitRequestRecord) async -> [CockpitOutbound] {
        let id = record.requestID
        guard let adapter = configuration.terminals else { return [] }
        let status = try? await adapter.receipt(id)
        if status == "accepted" {
            var out = [await finish(id, .answered, "Vom lokalen Agenten-Hook abgeholt")]
            if let event = record.target?.eventID { out += await closeQuestion(event, text: "Antwort übergeben.") }
            return out
        }
        if status == "expired", now().timeIntervalSince(record.sentAt) < 3600 {
            return [await finish(id, .failed, "Session beendet oder Zeit abgelaufen. Nachricht nicht abgeholt.")]
        }
        if now().timeIntervalSince(record.sentAt) > 320 {
            return [await finish(id, .unknown, "Abholung unklar. Bitte in der Session prüfen.")]
        }
        return []
    }

    func pollTerminals() async -> [CockpitOutbound] {
        guard let adapter = configuration.terminals else { return [] }
        guard let snapshots = try? await adapter.snapshot() else {
            terminals = [:]
            return []
        }
        let seconds = now().timeIntervalSince1970
        let slot = floor(seconds / 1800) * 1800
        let state = await store.load()
        var marks = state.terminalMarks ?? [:]
        var finishes = (state.recentFinishes ?? [:]).filter { $0.value > seconds - 600 }
        var live: [String: CockpitRecipient] = [:]
        var questions: [CockpitQuestionRow] = []
        var out: [CockpitOutbound] = []
        for s in snapshots {
            guard let target = s.recipient else { continue }
            let first = live[s.id] == nil
            if first { live[s.id] = target }
            let conversation = CockpitConversationID.session(s.id)
            let subtitle = "\(s.provider) \(s.id.suffix(4).uppercased())"
            let known = state.conversations[conversation.rawValue]
            if first, known?.title != target.project || known?.subtitle != subtitle {
                out.append(.meta(.init(conversation: conversation, title: target.project, subtitle: subtitle)))
            }
            var mark = marks[s.id] ?? TerminalMark()
            let report = first ? terminalReport(s, mark: mark, now: seconds) : nil
            if let report {
                mark.slot = slot
                mark.reportAt = report.at
                out.append(.reply(.init(conversation: conversation, kind: .answer, text: report.text,
                                        at: Date(timeIntervalSince1970: report.at))))
            } else if s.status == "busy", s.started > 0, s.started <= slot, seconds - slot < 90, mark.slot != slot {
                mark.slot = slot
                let minutes = max(0, Int((slot - s.started) / 60))
                let text = minutes == 0 ? "Arbeitet seit weniger als einer Minute." : "Arbeitet seit \(minutes) Min."
                out.append(.reply(.init(conversation: conversation, kind: .answer, text: text,
                                        at: Date(timeIntervalSince1970: slot))))
            }
            if let end = s.ended, mark.finished != s.run, finishes[s.run] == nil {
                if end > seconds - 600 { finishes[s.run] = end }
                if first { mark.finished = s.run }
                // Ignore older completed runs on first discovery. A short job can start and finish between ticks.
                if (mark.running == s.run || end >= seconds - 300), end <= seconds + 5, end >= s.started {
                    let duration = Int(end - s.started)
                    out.append(.reply(.init(conversation: conversation, kind: .completion,
                                            text: "Abgeschlossen nach \(duration / 60) Min. \(duration % 60) Sek.",
                                            at: Date(timeIntervalSince1970: end))))
                }
            }
            if s.status == "busy" || s.status == "waiting" { mark.running = s.run }
            marks[s.id] = mark
            for q in s.questions where q.id.hasPrefix("terminal:") {
                let prior = state.questions[q.id]
                let revision = (prior?.info.eventRevision ?? 1) + (prior?.missing == true ? 1 : 0)
                questions.append(.init(eventID: q.id, eventRevision: revision, sessionID: s.id, title: "Rückfrage",
                                       text: q.text, options: q.options))
            }
        }
        let completed = finishes
        let updates = marks
        let changes = out
        if !changes.isEmpty || state.terminalMarks != updates || state.recentFinishes != completed {
            await store.mutate { state in
                state.terminalMarks = updates
                state.recentFinishes = completed
                for case .meta(let meta) in changes {
                    state.ensureConversation(meta.conversation, title: meta.title, subtitle: meta.subtitle)
                }
            }
        }
        terminals = live
        out += await reconcile(questions, terminal: true)
        return out
    }

    private func terminalReport(_ snapshot: TerminalSnapshot, mark: TerminalMark, now: TimeInterval) -> TerminalSnapshot.Report? {
        let prefix = "PLING-Bericht · "
        guard snapshot.provider == "Codex", ["busy", "waiting"].contains(snapshot.status), snapshot.started > 0,
              let report = snapshot.report, report.at >= snapshot.started, report.at >= now - 180, report.at <= now + 5,
              report.at > (mark.reportAt ?? -.infinity), report.text.count <= 600,
              report.text.hasPrefix(prefix), !report.text.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !CockpitSessionAnzeige.revealsAddress(report.text),
              report.text.range(of: #"(?i)\b(?:password|passwort|secret|(?:access[-_ ]?)?token|api[-_ ]?key|private[-_ ]?key|authorization|bearer)\s*[:=]"#,
                                options: .regularExpression) == nil
        else { return nil }
        return report
    }
}

struct TerminalMark: Codable, Equatable, Sendable {
    var slot: TimeInterval?
    var finished: String?
    var running: String?
    var reportAt: TimeInterval?
}

extension CockpitEngine {
    /// Managed sessions use their native status. Waiting, sleeping or stopped never count as a completion.
    func managedUpdates() async -> [CockpitOutbound] {
        let state = await store.load()
        var marks = state.managedMarks ?? [:]
        let stamp = now()
        let seconds = stamp.timeIntervalSince1970
        let slot = floor(seconds / 1800) * 1800
        var out: [CockpitOutbound] = []
        let since = state.lastManagedPoll ?? stamp.addingTimeInterval(-30)
        let completions = sessionRows.isEmpty ? nil : try? await allCompletions(since: max(since, stamp.addingTimeInterval(-600)))
        var completedIDs = Set<String>()
        for item in (completions ?? []).sorted(by: { $0.endedAt < $1.endedAt }) where item.endedAt > since && item.endedAt <= stamp {
            guard let id = item.sessionID, sessionRows[id] != nil, item.result == "erfolg" else { continue }
            completedIDs.insert(id)
            if !state.watches.contains(where: { $0.sessionID == id }) {
                out.append(.reply(.init(conversation: .session(id), kind: .completion,
                                        text: "Die Cockpit-Session ist fertig.", at: item.endedAt)))
            }
        }
        for session in sessionRows.values {
            let id = session.sessionID
            let conversation = CockpitConversationID.session(id)
            var mark = marks[id] ?? TerminalMark()
            if let target = session.recipient, target.status == "busy" {
                mark.running = target.run
                if seconds - slot < 90, mark.slot != slot {
                    mark.slot = slot
                    out.append(.reply(.init(conversation: conversation, kind: .answer,
                                            text: "Die Cockpit-Session arbeitet weiter.", at: stamp)))
                }
            } else if session.status == "done", mark.running != nil {
                mark.running = nil
                if !completedIDs.contains(id), !state.watches.contains(where: { $0.sessionID == id }) {
                    out.append(.reply(.init(conversation: conversation, kind: .completion,
                                            text: "Die Cockpit-Session ist fertig.", at: stamp)))
                }
            } else if session.status != "waiting" {
                mark.running = nil
            }
            marks[id] = mark
        }
        if marks != state.managedMarks || completions != nil {
            let updated = marks
            await store.mutate {
                $0.managedMarks = updated
                if completions != nil { $0.lastManagedPoll = stamp }
            }
        }
        return out
    }
}
