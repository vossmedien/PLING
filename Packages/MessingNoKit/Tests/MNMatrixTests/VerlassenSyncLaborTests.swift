import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Opt-in only: lauf.sh supplies a fresh loopback Tuwunel. Two independent real SDK stores, one invented account.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLING_VERLASSEN_LAB"] == "1"))
@MainActor struct VerlassenSyncLaborTests {
    @Test func zweiGeraeteUndKanal() async throws {
        let base = try #require(URL(string: ProcessInfo.processInfo.environment["LAB_URL"] ?? ""))
        try #require(base.host == "127.0.0.1" && base.port == 28052)
        let password = "erfunden-\(UUID())"
        var owner = VerlassenAPI(base: base)
        var bot = VerlassenAPI(base: base)
        var matrix = VerlassenAPI(base: base)
        let userID = try await owner.register("leave-owner", password)
        _ = try await bot.register("whatsappbot", password)
        _ = try await matrix.register("matrix-admin", password)
        try await owner.login("leave-owner", password)
        try await bot.login("whatsappbot", password)
        try await matrix.login("matrix-admin", password)
        let a = try VerlassenUmgebung()
        let b = try VerlassenUmgebung()
        let summaryTor = VerlassenTor()
        var labRooms: Set<String> = []
        var joinedAfterRestart: Set<String> = []
        var noticesAfterRestart: Set<String> = []
        do {
            await a.inbox.login(homeserver: base.absoluteString, username: "leave-owner", password: password)
            await b.inbox.login(homeserver: base.absoluteString, username: "leave-owner", password: password)
            // A group and a read-only channel shaped by the bridge's metadata, plus ban and kick boundaries.
            for kind in ["gruppe", "kanal", "tombstone", "matrix", "ban", "kick", "entfernen", "einladung"] {
                let channel = kind == "kanal" || kind == "entfernen"
                let isMatrixRoom = kind == "matrix" || kind == "einladung"
                let creator = isMatrixRoom ? matrix : bot
                let id = try await creator.room(kind, userID: userID, channel: channel)
                labRooms.insert(id)
                _ = try await owner.request("POST", "/rooms/\(id)/join", [:])
                let visible = await Warten.bis {
                    a.inbox.rooms.contains { $0.id == id && $0.membership == .joined && ($0.isGroup || isMatrixRoom) }
                        && b.inbox.rooms.contains { $0.id == id && $0.membership == .joined && ($0.isGroup || isMatrixRoom) }
                }
                try #require(visible, "\(kind): A=\(a.inbox.state), B=\(b.inbox.state)")
                if isMatrixRoom {
                    try #require(a.inbox.rooms.first { $0.id == id }?.network == .matrix)
                    try #require(b.inbox.rooms.first { $0.id == id }?.network == .matrix)
                }
                if channel {
                    let badge = await Warten.bis {
                        a.inbox.rooms.first { $0.id == id }?.isFollowed == true
                            && b.inbox.rooms.first { $0.id == id }?.isFollowed == true
                    }
                    try #require(badge)
                }
                if kind == "tombstone" {
                    _ = try await bot.request("PUT", "/rooms/\(id)/state/m.room.tombstone/", [
                        "body": "Erfundener Ersatz", "replacement_room": "!nachfolger:lab.invalid",
                    ])
                    let replaced = await Warten.bis {
                        a.inbox.rooms.first { $0.id == id }?.hasTombstone == true
                            && b.inbox.rooms.first { $0.id == id }?.hasTombstone == true
                    }
                    try #require(replaced)
                }
                // Hold the expensive summary pass: the first list diff must already hide the row while scrolling.
                ScrollActivity.shared.setzen(true)
                var oldRefresh: Task<Void, Never>?
                if kind == "matrix" {
                    // Suspend a genuine detached joined summary before publication, then deliver a leave diff.
                    b.inbox.labNachRaumLesung = { await summaryTor.warten() }
                    oldRefresh = Task { await b.inbox.refreshSummaries() }
                    let read = await Warten.bis { summaryTor.wartet }
                    try #require(read)
                    b.inbox.labNachRaumLesung = nil
                }
                if kind == "ban" || kind == "kick" {
                    _ = try await bot.request("POST", "/rooms/\(id)/\(kind)", ["user_id": userID])
                } else if kind == "tombstone" || isMatrixRoom {
                    // Own leave on another device, outside either running inbox.
                    _ = try await owner.request("POST", "/rooms/\(id)/leave", [:])
                } else {
                    let action: ChatAction = kind == "entfernen" ? .removeChat : .leave
                    a.inbox.requestChatAction(action, on: id)
                    try #require(a.inbox.pendingChatAction?.action == action)
                    // Requesting alone must not send /leave.
                    let before = try await bot.membership(id, userID)
                    try #require(before == "join")
                    await a.inbox.confirmPendingChatAction()
                }
                let membership = try await creator.membership(id, userID)
                try #require(membership == (kind == "ban" ? "ban" : "leave"))
                if kind == "ban" || kind == "kick" {
                    try #require(a.inbox.rooms.contains { $0.id == id })
                    try #require(b.inbox.rooms.contains { $0.id == id })
                    ScrollActivity.shared.setzen(false)
                    let kept = await Warten.bis {
                        a.inbox.rooms.first { $0.id == id }?.removalNotice == ChatRemovalRule.removedNotice
                            && b.inbox.rooms.first { $0.id == id }?.removalNotice == ChatRemovalRule.removedNotice
                    }
                    try #require(kept)
                    noticesAfterRestart.insert(id)
                    print("LAB \(kind) membership=\(membership) A=kept B=kept notice=removed")
                } else {
                    let removed = await Warten.bis {
                        !a.inbox.rooms.contains { $0.id == id } && !b.inbox.rooms.contains { $0.id == id }
                    }
                    try #require(removed)
                    if let oldRefresh {
                        summaryTor.oeffnen()
                        await oldRefresh.value
                        try #require(!b.inbox.rooms.contains { $0.id == id })
                        print("LAB stale_joined_summary=discarded leave_diff=winner")
                    }
                    print("LAB \(kind) membership=\(membership) A=absent B=absent scroll=held")
                    ScrollActivity.shared.setzen(false)
                }
                // Own bridge invites are auto-joined by the existing marker route. A plain Matrix invite must
                // remain invited on both devices; do not confuse that boundary with the bridge auto-join race.
                if kind == "kanal" || kind == "entfernen" || kind == "einladung" {
                    _ = try await creator.request("POST", "/rooms/\(id)/invite", ["user_id": userID])
                    let invited = await Warten.bis {
                        @MainActor func visible(_ inbox: InboxModel) -> Bool {
                            guard let row = inbox.rooms.first(where: { $0.id == id }) else { return false }
                            return row.membership == .invited || (!isMatrixRoom && row.membership == .joined)
                        }
                        return visible(a.inbox) && visible(b.inbox)
                    }
                    try #require(invited, "\(kind): A=\(String(describing: a.inbox.rooms.first { $0.id == id }?.membership)), B=\(String(describing: b.inbox.rooms.first { $0.id == id }?.membership))")
                    if isMatrixRoom { print("LAB matrix_invite A=invited B=invited before_join=1") }
                    _ = try await owner.request("POST", "/rooms/\(id)/join", [:])
                    let rejoined = await Warten.bis {
                        a.inbox.rooms.contains { $0.id == id && $0.membership == .joined }
                            && b.inbox.rooms.contains { $0.id == id && $0.membership == .joined }
                    }
                    try #require(rejoined)
                    joinedAfterRestart.insert(id)
                    // Keep this rejoined control for the restart check below.
                }
            }
            await b.inbox.labAbandonClient()
            await b.inbox.restore()
            // Tuwunel can also create its admin room for the first registered user. Assert the exact set of
            // our eight rooms, not an unrelated total count that includes server-created rooms.
            let restored = await Warten.bis {
                Set(b.inbox.rooms.map(\.id)).intersection(labRooms) == joinedAfterRestart.union(noticesAfterRestart)
            }
            try #require(restored, "Restart: state=\(b.inbox.state), listed=\(b.inbox.rooms.count), expected=\(joinedAfterRestart.count)")
            let noticesRestored = await Warten.bis {
                b.inbox.rooms.filter { noticesAfterRestart.contains($0.id) }.count == noticesAfterRestart.count
                    && b.inbox.rooms.filter { noticesAfterRestart.contains($0.id) }
                        .allSatisfy { $0.removalNotice == ChatRemovalRule.removedNotice }
            }
            try #require(noticesRestored)
            #expect(b.inbox.rooms.filter { joinedAfterRestart.contains($0.id) }.allSatisfy { $0.membership == .joined })
            print("LAB restart joined=3 own_leave=absent kick_ban=kept_with_notice")
        } catch {
            summaryTor.oeffnen()
            b.inbox.labNachRaumLesung = nil
            ScrollActivity.shared.setzen(false)
            await a.inbox.logout()
            await b.inbox.logout()
            a.entferneDateien()
            b.entferneDateien()
            throw error
        }
        await a.inbox.logout()
        await b.inbox.logout()
        a.entferneDateien()
        b.entferneDateien()
        print("LAB PASS verlassen-sync")
    }
}

/// Same public Matrix endpoints as ChatRemovalLab; credentials and room names exist only in this disposable server.
@MainActor private struct VerlassenAPI {
    let base: URL
    var token: String?

    func register(_ user: String, _ password: String) async throws -> String {
        let result = try await request("POST", "/register?kind=user", [
            "username": user, "password": password,
            "auth": ["type": "m.login.registration_token", "token": "cockpit-lab-registration-token-2026"],
        ])
        return try #require(result["user_id"] as? String)
    }

    mutating func login(_ user: String, _ password: String) async throws {
        let result = try await request("POST", "/login", [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": user],
            "password": password, "initial_device_display_name": "Verlassen-Labor",
        ])
        token = try #require(result["access_token"] as? String)
    }

    func room(_ kind: String, userID: String, channel: Bool) async throws -> String {
        let state: [[String: Any]] = [
            ["type": "m.bridge", "state_key": "mautrix-whatsapp", "content": [
                "com.beeper.room_type.v2": "group", "protocol": ["id": "whatsapp", "displayname": "WhatsApp"],
            ]],
            ["type": "io.element.functional_members", "state_key": "", "content": [
                "service_members": ["@whatsappbot:cockpit-lab.local"],
            ]],
        ]
        let result = try await request("POST", "/createRoom", [
            "name": "Erfunden \(kind)", "preset": "private_chat", "invite": [userID], "initial_state": (kind == "matrix" || kind == "einladung") ? [] : state,
            "power_level_content_override": ["events_default": channel ? 50 : 0],
        ])
        return try #require(result["room_id"] as? String)
    }

    func membership(_ id: String, _ userID: String) async throws -> String {
        let result = try await request("GET", "/rooms/\(id)/state/m.room.member/\(userID)", nil)
        return try #require(result["membership"] as? String)
    }

    func request(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> [String: Any] {
        let url = try #require(URL(string: base.absoluteString + "/_matrix/client/v3" + path))
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        try #require((200..<300).contains(status), "Labor-HTTP \(method) -> \(status)")
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
