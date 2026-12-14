import Testing
@testable import MNCore

@Suite struct NotificationRuleTests {
    @Test func statusFeedsUseTheSameWordsAsTheInbox() {
        #expect(StatusFeedRule.isStatusFeed(name: "Familie", topic: "WhatsApp Status Updates"))
        #expect(StatusFeedRule.isStatusFeed(name: "WhatsApp Status Broadcast", topic: nil))
        #expect(!StatusFeedRule.isStatusFeed(name: "Familie", topic: "Urlaub"))
        #expect(!StatusFeedRule.isStatusFeed(name: "", topic: nil))
    }

    @Test func onlyRoomMuteRulesSilenceAChat() {
        let rules: [String: Any] = ["global": ["override": [
            ["rule_id": "!muted:hs", "actions": [String]()],
            ["rule_id": "!loud:hs", "actions": ["notify"]],
            ["rule_id": "org.example.pling.quiet.!quiet:hs", "actions": [String]()],
            ["rule_id": "!bad:hs", "actions": ["dont_notify"]],
        ]]]
        #expect(RoomMuteRules.mutedRoomIDs(pushRules: rules) == ["!muted:hs", "!bad:hs"])
    }
}
