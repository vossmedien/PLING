import Foundation

extension CockpitEngine {
    // MARK: - Watches (N3, N4, P5)

    func startWatch(_ record: CockpitRequestRecord, session: CockpitSessionInfo) async -> [CockpitOutbound] {
        let since = session.goalStart ?? now().addingTimeInterval(-Double(configuration.watchDays) * 86_400)
        let rows: [CockpitCompletionRow]
        do {
            rows = try await allCompletions(since: since).filter { $0.sessionID == session.sessionID }
        } catch {
            return await keepWaiting(record.requestID, error: error)
        }
        // "Already done" only after the current start; an older record (before a reopen) is baseline only.
        if let start = session.goalStart,
           let done = rows.filter({ $0.endedAt >= start || ($0.startedAt ?? .distantPast) >= start })
           .max(by: { $0.endedAt < $1.endedAt }) {
            return await fazit(done, requestID: record.requestID, conversation: record.conversation, prefix: "Ist schon fertig")
        }
        let days = min(record.target?.watchDays ?? configuration.watchDays, configuration.watchDays)
        let watch = CockpitWatch(requestID: record.requestID, sessionID: session.sessionID, since: since,
                                 baseline: rows.map(\.delegationID), createdAt: now(),
                                 expiresAt: now().addingTimeInterval(Double(max(days, 1)) * 86_400))
        await store.mutate { state in
            state.watches.removeAll { $0.requestID == record.requestID }
            state.watches.append(watch)
        }
        let finished = await finish(record.requestID, .relayed, "Ich melde mich, sobald das Cockpit die Session abschließt.")
        return [finished]
    }

    func allCompletions(since: Date) async throws -> [CockpitCompletionRow] {
        var rows: [CockpitCompletionRow] = []
        var cursor: String?
        for _ in 0..<40 {
            let page = try await port.completions(since: since, cursor: cursor)
            rows += page.rows
            guard let next = page.nextCursor, next != cursor, !page.rows.isEmpty else { break }
            cursor = next
        }
        return rows
    }

    private func fireWatches() async -> [CockpitOutbound] {
        let watches = await store.load().watches
        guard !watches.isEmpty else { return [] }
        var out: [CockpitOutbound] = []
        for watch in watches {
            let conversation = CockpitConversationID.session(watch.sessionID)
            if watch.expiresAt <= now() {
                await store.mutate { $0.watches.removeAll { $0.id == watch.id } }
                out.append(await finish(watch.requestID, .expired, "Wache abgelaufen, ohne dass die Session abschloss."))
                continue
            }
            guard let rows = try? await allCompletions(since: watch.since) else { continue }
            guard let hit = rows.filter({ $0.sessionID == watch.sessionID && !watch.baseline.contains($0.delegationID) })
                .max(by: { $0.endedAt < $1.endedAt }) else { continue }
            await store.mutate { $0.watches.removeAll { $0.id == watch.id } }
            // The card shows when the session finished, also when the service read it hours later (it was off, or the
            // Cockpit was unreachable). Never later than now. "Ist schon fertig" keeps now: it must not sort before
            // its own order.
            out += await fazit(hit, requestID: watch.requestID, conversation: conversation, prefix: "Fertig",
                               at: min(hit.endedAt, now()))
        }
        return out
    }

    /// Result plus summary of the completion, without a model, exactly once.
    private func fazit(_ row: CockpitCompletionRow, requestID: String, conversation: CockpitConversationID,
                       prefix: String, at: Date? = nil) async -> [CockpitOutbound] {
        let at = at ?? now()
        let summary = row.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = "\(prefix) (\(row.result)). Fazit: \(summary.isEmpty ? "ohne Zusammenfassung" : summary)"
        await store.mutate { state in
            state.requests[requestID]?.stage = .answered
            state.requests[requestID]?.detail = "Wache erfüllt"
            state.requests[requestID]?.updatedAt = self.now()
            state.append(CockpitMessage(date: at, role: .cockpit, text: text, kind: .completion, requestID: requestID),
                         to: conversation)
        }
        return [.reply(CockpitReplyEvent(requestID: requestID, conversation: conversation, kind: .completion,
                                         text: text, at: at)),
                stage(requestID, conversation, .answered, "Wache erfüllt")]
    }

    // MARK: - Tick

    /// `identityChanged`: the coupled service no longer holds its owner as verified (§1.3 Nr. 3, #39). The gate of
    /// `ingest` only stops new events; an order accepted before the reset, an open question or a watch would still
    /// move here. So the tick starts nothing either: no call to the Cockpit, no new event for the room besides the
    /// status, which reports `recouple`. What is open waits; the new coupling restarts the service's runtime, and
    /// its first tick goes on. The tick asks every time, so one wrong reading does not leave `recouple` standing.
    /// Ceiling: events already in the service's backlog still go out; they are encrypted for trusted devices only
    /// (§1.3 Nr. 4).
    public func tick(identityChanged: Bool = false) async -> [CockpitOutbound] {
        guard await store.health() == .ok else {
            serviceState = .storeFailed
            return [statusEvent(force: false)].compactMap { $0 }
        }
        if serviceState == .storeFailed { serviceState = .running }
        if identityChanged {
            serviceState = .recouple
            return [statusEvent(force: false)].compactMap { $0 }
        }
        if serviceState == .recouple { serviceState = .running }
        var out: [CockpitOutbound] = []
        out += await pollTerminals()
        let state = await store.load()
        let busy = !state.watches.isEmpty || !state.openQuestions.isEmpty
            || state.requests.values.contains { $0.stage.isOpen && $0.stage != .awaitingConfirmation }
        let boundary = now().timeIntervalSince1970.truncatingRemainder(dividingBy: 1800) < 20
        let tracking = configuration.terminals != nil && (boundary || sessionRows.values.contains { $0.status == "working" })
        let elapsed = lastQueryAt.map { now().timeIntervalSince($0) >= configuration.idleQueryInterval } ?? true
        let requested = refreshRequested
        refreshRequested = false
        let due = requested || busy || tracking || elapsed
        if due {
            lastQueryAt = now()
            if let tasksOut = try? await refreshTasks(readingSessions: true) { out += tasksOut }
            if configuration.terminals != nil { out += await managedUpdates() }
            if reachability != .notRunning { out += await refreshQuestions() }
            out += await moveRecords()
            if reachability == .connected || reachability == .controlOff { out += await fireWatches() }
        }
        if requested, serviceState == .running {
            // A newly paired phone may have missed the original questions. Same revision updates the
            // reply target on devices that already have a card. Do not send new cards twice on this tick.
            let announced = Set(out.compactMap { event -> String? in
                if case .reply(let reply) = event { return reply.question?.eventID }
                return nil
            })
            let current = await store.load()
            for q in current.openQuestions where !announced.contains(q.info.eventID)
                && offeneFragen?.contains(q.info.eventID) == true && missingQuestions[q.info.eventID] == nil {
                let conversation = CockpitConversationID.session(q.sessionID)
                if let meta = current.conversations[conversation.rawValue] {
                    out.append(.meta(.init(conversation: conversation, title: meta.displayTitle,
                                           subtitle: CockpitSessionAnzeige.roomSubtitle(meta))))
                }
                out.append(.reply(.init(conversation: conversation, kind: .question, text: q.text,
                                        question: q.info, at: now())))
            }
        }
        if let status = statusEvent(force: requested) { out.append(status) }
        return out
    }

    private func moveRecords() async -> [CockpitOutbound] {
        var out: [CockpitOutbound] = []
        let records = await store.load().requests.values.sorted { $0.sentAt < $1.sentAt }
        let open = records.filter { $0.stage.isOpen }.count
        for record in records where !inFlight.contains(record.requestID) && !imageHandoffs.contains(record.requestID) {
            switch record.stage {
            case .accepted where now().timeIntervalSince(record.sentAt) > configuration.staleAfter:
                out.append(await finish(record.requestID, .expired,
                                        "Auftrag vom \(Self.day(record.sentAt)) ist verfallen; bitte neu senden."))
            case .accepted where record.isImageNote:
                // Codex sessions do not need the Cockpit; an incomplete picture ends after its five minutes.
                out += await advance(record.requestID)
            case .accepted where record.retryable && open <= configuration.openLimit && reachability != .notRunning:
                out += await advance(record.requestID)
            case .relayed where record.intent != .watch
                && now().timeIntervalSince(record.sentAt) > configuration.staleAfter:
                // F8: a status that never answers must not keep the query alive forever. A watch has its own end.
                out.append(await finish(record.requestID, .unknown,
                                        "Übergabe unklar: keine Rückmeldung des Cockpits seit \(Self.day(record.sentAt))."))
            case .relaying where !record.receiptSeen, .relayed:
                out += await readStatus(record)
            default:
                continue
            }
        }
        return out
    }

    /// `relaying` after a crash reads the status first; `REQUEST_NOT_FOUND` there means it never arrived and
    /// is sent once more. From `relayed` it means `unknown` (N7). The tick never touches
    /// `awaitingConfirmation` or `expired` (B1).
    private func readStatus(_ record: CockpitRequestRecord) async -> [CockpitOutbound] {
        guard record.intent != .watch else { return [] }
        if record.target?.eventID?.hasPrefix("terminal:") == true ||
            (record.target?.binding != nil && record.sessionThreadID == nil) {
            if record.stage == .relayed { return await checkMailbox(record) }
            return [await finish(record.requestID, .unknown, "Übergabe unterbrochen. Bitte in der Session prüfen.")]
        }
        do {
            let receipt = try await port.status(requestID: record.requestID, intent: record.intent)
            return await apply(receipt, to: record.requestID)
        } catch CockpitPortError.requestNotFound {
            if record.stage == .relaying, !record.resentAfterNotFound {
                await store.mutate { state in
                    state.requests[record.requestID]?.resentAfterNotFound = true
                    state.requests[record.requestID]?.stage = .accepted
                    state.requests[record.requestID]?.retryable = true
                }
                return await advance(record.requestID)
            }
            return [await finish(record.requestID, .unknown, "Übergabe unklar (REQUEST_NOT_FOUND).")]
        } catch {
            return []
        }
    }

    // MARK: - Cockpit state into the room

    /// `cockpit_tasks` is both the reachability check and the session source (N2, §1.1). The tick also reads
    /// `cockpit_sessions`, which names the project of the sessions no task lists (#65).
    @discardableResult
    func refreshTasks(readingSessions: Bool = false) async throws -> [CockpitOutbound] {
        // Sessions first: the task rows below go into the store without another await, so a slower (paged) sessions
        // read cannot write an older account/thread over one a concurrent order already stored.
        // A helper from before §4.1 or a stale snapshot gives no rows: the names stay as they are.
        if readingSessions {
            let listed = (try? await port.sessions()) ?? []
            sessionRows = Dictionary(listed.map { ($0.sessionID, $0) }, uniquingKeysWith: { $1 })
        }
        let rows: [CockpitTaskRow]
        do {
            rows = try await port.tasks()
        } catch let error as CockpitPortError {
            if case .controlOff = error {} else { setReachability(.notRunning) }
            throw error
        }
        if reachability != .controlOff { setReachability(.connected) }
        let named = sessionRows
        let now = now()
        return await store.mutate { state in
            var meta: [CockpitOutbound] = []
            var tasked: Set<String> = []
            for row in rows where row.isVisible {
                guard let id = row.sessionID else { continue }
                tasked.insert(id)
                let firstSeen = state.sessions[id]?.firstSeen ?? now
                state.sessions[id] = CockpitSessionInfo(sessionID: id, accountID: row.accountID, threadID: row.threadID,
                                                        objective: row.objective, goalStart: row.goalStart,
                                                        addressable: row.isAddressable, firstSeen: firstSeen)
                let conversation = CockpitConversationID.session(id)
                let display = CockpitSessionAnzeige(task: row, session: named[id],
                                                    known: state.conversations[conversation.rawValue], firstSeen: firstSeen)
                meta += Self.rename(conversation, to: display, in: &state)
            }
            // Conversations of sessions without a task: the fallback of an earlier question, also a stored one from
            // before #65, gives way to the project as soon as `cockpit_sessions` lists the session.
            for known in state.conversations.values.sorted(by: { $0.id < $1.id }) where known.kind == .session {
                let conversation = known.conversationID
                guard !tasked.contains(conversation.sessionID), let row = named[conversation.sessionID] else { continue }
                meta += Self.rename(conversation, to: CockpitSessionAnzeige(unlisted: row, known: known, at: now),
                                    in: &state)
            }
            return meta
        }
    }

    /// The meta event goes out only when project or label changed.
    private static func rename(_ conversation: CockpitConversationID, to display: CockpitSessionAnzeige,
                               in state: inout CockpitState) -> [CockpitOutbound] {
        let known = state.conversations[conversation.rawValue]
        guard known?.title != display.project || known?.subtitle != display.session else { return [] }
        state.ensureConversation(conversation, title: display.project, subtitle: display.session)
        return [.meta(CockpitMetaEvent(conversation: conversation, title: display.project, subtitle: display.session))]
    }

    private func refreshQuestions() async -> [CockpitOutbound] {
        let rows: [CockpitQuestionRow]
        do {
            rows = try await port.questions()
        } catch CockpitPortError.controlOff {
            setReachability(.controlOff)
            return []
        } catch {
            return []
        }
        if reachability == .controlOff { setReachability(.connected) }
        let current = rows.filter { row in
            guard !row.eventID.hasPrefix("terminal:") else { return false }
            guard let status = sessionRows[row.sessionID]?.status else { return true }
            return !["scope_stopped", "stopped", "done", "archived"].contains(status)
        }
        return await reconcile(current, terminal: false)
    }

    func reconcile(_ rows: [CockpitQuestionRow], terminal: Bool) async -> [CockpitOutbound] {
        var out: [CockpitOutbound] = []
        let current = Dictionary(rows.map { ($0.eventID, $0) }, uniquingKeysWith: { $1 })
        let known = await store.load().questions
        let others = known.values.filter { $0.open && $0.info.eventID.hasPrefix("terminal:") != terminal }
        var openIDs = Set(others.map { $0.info.eventID })
        if terminal {
            missingQuestions = missingQuestions.filter { known[$0.key]?.open == true && current[$0.key] == nil }
        }
        for row in rows {
            let previous = known[row.eventID]
            let info = CockpitQuestionInfo(eventID: row.eventID, eventRevision: row.eventRevision, title: row.title,
                                           options: row.options)
            if previous?.open != false || previous?.info.eventRevision != row.eventRevision {
                openIDs.insert(row.eventID)
            }
            if let previous, previous.info.eventRevision == row.eventRevision {
                // Same revision: only options delivered later are taken over, as the same question (#58).
                if previous.open, !row.options.isEmpty, previous.info.options != row.options {
                    out += await publishOptions(info, of: previous)
                }
                // A question we closed (answered) stays closed until the Cockpit publishes a new revision.
                continue
            }
            let conversation = CockpitConversationID.session(row.sessionID)
            let text = previous == nil ? row.text : "Frage hat sich geändert: \(row.text)"
            // A session nobody listed before: its project from `cockpit_sessions`, else the fallback until a later
            // tick knows it. An existing conversation keeps its name; `refreshTasks` is the one place that renames.
            let display = CockpitSessionAnzeige(unlisted: sessionRows[row.sessionID], questionTitle: row.title, at: now())
            let created = await store.mutate { state -> Bool in
                state.questions[row.eventID] = CockpitQuestionState(info: info, sessionID: row.sessionID, text: row.text)
                let created = state.conversations[conversation.rawValue] == nil
                if created { state.ensureConversation(conversation, title: display.project, subtitle: display.session) }
                state.append(CockpitMessage(role: .cockpit, text: text, kind: .question, question: info), to: conversation)
                return created
            }
            if created {
                out.append(.meta(CockpitMetaEvent(conversation: conversation, title: display.project,
                                                   subtitle: display.session)))
            }
            out.append(.reply(CockpitReplyEvent(conversation: conversation, kind: .question, text: text,
                                                question: info, at: now())))
        }
        for question in known.values where question.open && question.info.eventID.hasPrefix("terminal:") == terminal && current[question.info.eventID] == nil {
            // A missing provider is not evidence that an answer arrived. Keep the card through brief outages.
            let event = question.info.eventID
            if terminal, terminals[question.sessionID] == nil {
                let since = missingQuestions[event] ?? now()
                if now().timeIntervalSince(since) < 90 {
                    missingQuestions[event] = since
                    openIDs.insert(event)
                    continue
                }
            }
            out += await closeQuestion(event, text: "Rückfrage ist nicht mehr offen.", missing: terminal)
        }
        offeneFragen = openIDs.sorted()
        return out
    }

    /// The question is republished with its options; the app updates the open question instead of adding a second
    /// one, and the transport records the new room event as the one an answer replies to (N12).
    private func publishOptions(_ info: CockpitQuestionInfo, of question: CockpitQuestionState) async -> [CockpitOutbound] {
        await store.mutate { $0.questions[info.eventID]?.info = info }
        return [.reply(CockpitReplyEvent(conversation: .session(question.sessionID), kind: .question,
                                         text: question.text, question: info, at: now()))]
    }

    func closeQuestion(_ eventID: String, text: String, missing: Bool = false) async -> [CockpitOutbound] {
        guard let question = await store.load().questions[eventID], question.open else { return [] }
        let conversation = CockpitConversationID.session(question.sessionID)
        await store.mutate { state in
            state.questions[eventID]?.open = false
            if missing { state.questions[eventID]?.missing = true }
            state.append(CockpitMessage(role: .system, text: text, kind: .questionClosed, question: question.info),
                         to: conversation)
        }
        return [.reply(CockpitReplyEvent(conversation: conversation, kind: .questionClosed, text: text,
                                         question: question.info, at: now()))]
    }

    // MARK: - Status and heartbeat (§1.3 Nr. 7, §1.7)

    func setReachability(_ value: CockpitReachability) {
        guard value != reachability else { return }
        reachability = value
        reachabilitySince = now()
    }

    func statusEvent(force: Bool) -> CockpitOutbound? {
        let event = currentStatus()
        let changed = lastStatusSent.map {
            $0.service != event.service || $0.cockpit != event.cockpit || $0.open != event.open || $0.recipients != event.recipients
        } ?? true
        let beat = lastStatusSent.map { now().timeIntervalSince($0.at) >= configuration.heartbeat } ?? true
        guard force || changed || beat else { return nil }
        lastStatusSent = event
        return .status(event)
    }

    public func currentStatus() -> CockpitStatusEvent {
        var event = CockpitStatusEvent(service: serviceState, cockpit: reachability, since: reachabilitySince, at: now(),
                           open: offeneFragen)
        event.recipients = recipients
        return event
    }
}
