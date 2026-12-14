import XCTest
@testable import MNMatrix

/// The original-app catalog is pure URL logic: every case here runs without a network, an account or a real app.
final class OriginalAppTests: XCTestCase {
    // MARK: - WhatsApp

    func testWhatsAppDirectChatUsesThePhoneFromTheGhost() {
        let kennung = OriginalAppKatalog.kennung(heroes: ["@whatsapp_15550100:server"],
                                                 serviceMembers: ["@whatsappbot:server"], inviter: "@whatsappbot:server",
                                                 netzwerk: .whatsapp, topic: nil)
        XCTAssertEqual(kennung, "15550100")

        let ziel = OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: kennung, plattform: .ios,
                                           aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ziel?.url.absoluteString, "https://wa.me/15550100")
        XCTAssertEqual(ziel?.erreichtChat, true)
        XCTAssertNil(ziel?.hinweis)
    }

    func testWhatsAppOnTheMacUsesTheRegisteredScheme() {
        let ziel = OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: "15550100", plattform: .mac,
                                           aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ziel?.url.absoluteString, "whatsapp://send?phone=15550100")
        XCTAssertEqual(ziel?.erreichtChat, true)
        XCTAssertNotNil(ziel?.hinweis, "the Mac scheme is not documented; the hint covers the app's own behaviour")
    }

    func testWhatsAppGroupNeverOpensAOneToOneChat() {
        let ziel = OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: "15550100", plattform: .ios,
                                           aktion: .oeffnen, istGruppe: true)
        XCTAssertEqual(ziel?.url.absoluteString, "whatsapp://")
        XCTAssertEqual(ziel?.erreichtChat, false)
        XCTAssertNotNil(ziel?.hinweis)
    }

    func testUnknownOrAmbiguousIdentifierOpensOnlyTheApp() {
        let ohne = OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: nil, plattform: .ios,
                                          aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ohne?.url.absoluteString, "whatsapp://")
        XCTAssertEqual(ohne?.erreichtChat, false)

        let zwei = OriginalAppKatalog.kennung(heroes: ["@whatsapp_15550100:server", "@whatsapp_15550199:server"],
                                              serviceMembers: [], inviter: nil, netzwerk: .whatsapp, topic: nil)
        XCTAssertNil(zwei, "two candidate ghosts are not an unambiguous person")
    }

    func testPhoneFormattingIsNormalisedAndInvalidNumbersAreRejected() {
        XCTAssertEqual(OriginalAppKatalog.telefonnummern("+1 (555) 010-0100"), "15550100100")
        XCTAssertNil(OriginalAppKatalog.telefonnummern("0176 1234 5678"), "a local number is not an international one")
        XCTAssertNil(OriginalAppKatalog.telefonnummern("15550100 letters"))
        XCTAssertNil(OriginalAppKatalog.telefonnummern("123"))
    }

    // MARK: - Signal

    func testSignalPhoneComesFromTheBridgeTopic() {
        let kennung = OriginalAppKatalog.kennung(heroes: ["@signal_0f0e0d0c:server"], serviceMembers: [],
                                                 inviter: nil, netzwerk: .signal,
                                                 topic: "Signal private chat with +15550100")
        XCTAssertEqual(kennung, "+15550100")

        let ios = OriginalAppKatalog.ziel(netzwerk: .signal, kennung: kennung, plattform: .ios,
                                           aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ios?.url.absoluteString, "https://signal.me/#p/+15550100")
        XCTAssertEqual(ios?.erreichtChat, true)
        XCTAssertNotNil(ios?.hinweis, "the share-link format is not in the official article; the app decides")

        let mac = OriginalAppKatalog.ziel(netzwerk: .signal, kennung: kennung, plattform: .mac,
                                           aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(mac?.url.absoluteString, "sgnl://signal.me/#p/+15550100")
        XCTAssertNotNil(mac?.hinweis)
    }

    func testSignalWithoutAPhoneInTheTopicOpensOnlyTheApp() {
        let kennung = OriginalAppKatalog.kennung(heroes: ["@signal_0f0e0d0c:server"], serviceMembers: [],
                                                 inviter: nil, netzwerk: .signal, topic: "Signal private chat")
        XCTAssertNil(kennung)

        let ziel = OriginalAppKatalog.ziel(netzwerk: .signal, kennung: nil, plattform: .ios,
                                           aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ziel?.url.absoluteString, "sgnl://")
        XCTAssertEqual(ziel?.erreichtChat, false)
    }

    // MARK: - Telegram, Slack, Meta

    func testTelegramUsesTheDocumentedUsernameLinks() {
        let ios = OriginalAppKatalog.ziel(netzwerk: .telegram, kennung: "@demo_user", plattform: .ios,
                                          aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ios?.url.absoluteString, "https://t.me/demo_user")
        XCTAssertEqual(ios?.erreichtChat, true)
        XCTAssertNil(ios?.hinweis, "Telegram documents this link")

        let mac = OriginalAppKatalog.ziel(netzwerk: .telegram, kennung: "demo_user", plattform: .mac,
                                          aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(mac?.url.absoluteString, "tg://resolve?domain=demo_user")

        let ungueltig = OriginalAppKatalog.ziel(netzwerk: .telegram, kennung: "demo user", plattform: .ios,
                                                aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ungueltig?.url.absoluteString, "tg://")
        XCTAssertEqual(ungueltig?.erreichtChat, false)
    }

    func testSlackUsesOnlyTheDocumentedTeamAndChannelTemplates() {
        let kanal = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: "T0123ABCD|C0456EFGH", plattform: .mac,
                                            aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(kanal?.url.absoluteString, "slack://channel?team=T0123ABCD&id=C0456EFGH")
        XCTAssertEqual(kanal?.erreichtChat, true)
        XCTAssertNil(kanal?.hinweis, "Slack documents this link")

        let person = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: "T0123ABCD|U0456EFGH", plattform: .ios,
                                             aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(person?.url.absoluteString, "slack://user?team=T0123ABCD&id=U0456EFGH")

        let ohneTeam = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: "C0456EFGH", plattform: .ios,
                                               aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ohneTeam?.url.absoluteString, "slack://open")

        let einschleusen = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: "T0123ABCD|C0456&x=y", plattform: .ios,
                                                   aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(einschleusen?.url.absoluteString, "slack://open")
    }

    func testSlackChannelUsesTeamAndChannelFromBridgeInfo() {
        // A channel needs no peer ghost: the team and channel come from the room's own `m.bridge`.
        let kennung = OriginalAppKatalog.kennung(heroes: [], serviceMembers: [], inviter: nil, netzwerk: .slack,
                                                 topic: nil, teamID: "T0123ABCD", channelID: "C0456EFGH")
        XCTAssertEqual(kennung, "T0123ABCD|C0456EFGH")

        let ziel = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: kennung, plattform: .mac,
                                           aktion: .oeffnen, istGruppe: true)
        XCTAssertEqual(ziel?.url.absoluteString, "slack://channel?team=T0123ABCD&id=C0456EFGH")
        XCTAssertEqual(ziel?.erreichtChat, true)
        XCTAssertNil(ziel?.hinweis, "Slack documents this link")
    }

    func testSlackDMUsesTeamAndPeerFromBridgeInfo() {
        let kennung = OriginalAppKatalog.kennung(heroes: ["@slack_U0456EFGH:server"], serviceMembers: [],
                                                 inviter: nil, netzwerk: .slack, topic: nil,
                                                 teamID: "T0123ABCD", channelID: "D0456EFGH")
        XCTAssertEqual(kennung, "T0123ABCD|U0456EFGH")

        let ziel = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: kennung, plattform: .ios,
                                           aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ziel?.url.absoluteString, "slack://user?team=T0123ABCD&id=U0456EFGH")
        XCTAssertEqual(ziel?.erreichtChat, true)
    }

    func testSlackChannelLinkIsAllowedForAGroupButNoOtherGroupIs() {
        let slack = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: "T0123ABCD|C0456EFGH", plattform: .ios,
                                            aktion: .oeffnen, istGruppe: true)
        XCTAssertEqual(slack?.erreichtChat, true)

        let whatsapp = OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: "15550100", plattform: .ios,
                                               aktion: .oeffnen, istGruppe: true)
        XCTAssertEqual(whatsapp?.erreichtChat, false)
    }

    func testSlackWithoutTeamOrChannelOpensOnlyTheApp() {
        let ohneTeam = OriginalAppKatalog.kennung(heroes: ["@slack_U0456EFGH:server"], serviceMembers: [],
                                                  inviter: nil, netzwerk: .slack, topic: nil,
                                                  channelID: "C0456EFGH")
        XCTAssertNil(ohneTeam)

        let ohneKanal = OriginalAppKatalog.kennung(heroes: ["@slack_U0456EFGH:server"], serviceMembers: [],
                                                   inviter: nil, netzwerk: .slack, topic: nil,
                                                   teamID: "T0123ABCD", channelID: "D0456EFGH")
        XCTAssertEqual(ohneKanal, "T0123ABCD|U0456EFGH")
    }

    func testMessengerAndInstagramOpenTheAppWithoutAGuessedChat() {
        for netzwerk in [Network.messenger, .instagram] {
            let ziel = OriginalAppKatalog.ziel(netzwerk: netzwerk, kennung: "1234567890", plattform: .ios,
                                               aktion: .oeffnen, istGruppe: false)
            XCTAssertEqual(ziel?.erreichtChat, false, "\(netzwerk) documents no chat link this identifier could fill")
            XCTAssertNotNil(ziel?.hinweis)
        }
    }

    // MARK: - Calls

    func testNoServiceClaimsADirectOneToOneCall() {
        for netzwerk in OriginalAppKatalog.dienste {
            for aktion in [OriginalAppAktion.anruf, .videoanruf] {
                let ohne = OriginalAppKatalog.ziel(netzwerk: netzwerk, kennung: nil, plattform: .ios,
                                                   aktion: aktion, istGruppe: false)
                XCTAssertNil(ohne, "\(netzwerk): no call entry without a reached chat")
                let mit = OriginalAppKatalog.ziel(netzwerk: netzwerk, kennung: "15550100", plattform: .ios,
                                                  aktion: aktion, istGruppe: false)
                XCTAssertNotEqual(mit?.loestAnrufAus, true, "\(netzwerk) has no documented one-to-one call link")
                if let mit { XCTAssertEqual(mit.erreichtChat, true) }
            }
        }
    }

    func testCallWithADirectChatOpensThatChatAndSaysWhereToTap() {
        let ziel = OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: "15550100", plattform: .ios,
                                           aktion: .anruf, istGruppe: false)
        XCTAssertEqual(ziel?.url.absoluteString, "https://wa.me/15550100")
        XCTAssertEqual(ziel?.erreichtChat, true)
        XCTAssertEqual(ziel?.loestAnrufAus, false)
        XCTAssertEqual(ziel?.hinweis, "In WhatsApp den Chat öffnen und oben auf Anrufen tippen.")
    }

    func testGroupCallOpensTheAppAndNeverADirectChat() {
        let anruf = OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: "15550100", plattform: .ios,
                                            aktion: .videoanruf, istGruppe: true)
        XCTAssertNil(anruf, "a group gets no call entry")

        let oeffnen = OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: "15550100", plattform: .ios,
                                              aktion: .oeffnen, istGruppe: true)
        XCTAssertEqual(oeffnen?.url.absoluteString, "whatsapp://")
        XCTAssertEqual(oeffnen?.erreichtChat, false)
        XCTAssertEqual(oeffnen?.loestAnrufAus, false)
        XCTAssertEqual(oeffnen?.beschriftung, "In WhatsApp öffnen")
        XCTAssertEqual(oeffnen?.hinweis, "In WhatsApp den Chat wählen und den Anruf oder Videoanruf dort starten.")
    }

    func testCallEntriesOnlyExistWhenTheChatIsReached() {
        XCTAssertNil(OriginalAppKatalog.ziel(netzwerk: .telegram, kennung: nil, plattform: .ios,
                                             aktion: .anruf, istGruppe: false))
        XCTAssertNil(OriginalAppKatalog.ziel(netzwerk: .messenger, kennung: "123456", plattform: .ios,
                                             aktion: .anruf, istGruppe: false))
        XCTAssertNil(OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: "15550100", plattform: .ios,
                                             aktion: .anruf, istGruppe: true))
        XCTAssertNotNil(OriginalAppKatalog.ziel(netzwerk: .whatsapp, kennung: "15550100", plattform: .ios,
                                                aktion: .anruf, istGruppe: false))
    }

    func testSlackCallHintNamesTheHuddle() {
        let kanal = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: "T0123ABCD|C0456EFGH", plattform: .mac,
                                            aktion: .anruf, istGruppe: true)
        XCTAssertEqual(kanal?.beschriftung, "Huddle in Slack")
        XCTAssertEqual(kanal?.hinweis, "In Slack den Kanal öffnen und oben den Huddle starten.")

        let dm = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: "T0123ABCD|U0456EFGH", plattform: .ios,
                                         aktion: .videoanruf, istGruppe: false)
        XCTAssertEqual(dm?.beschriftung, "Video-Huddle in Slack")
        XCTAssertEqual(dm?.hinweis, "In Slack den Chat öffnen und oben den Huddle starten.")
    }

    func testUnicodeDigitsAreRejected() {
        XCTAssertNil(OriginalAppKatalog.telefonnummern("٤٩١٧٦١٢٣٤٥٦٧٨"))
        XCTAssertNil(OriginalAppKatalog.signalNummer("+٤٩١٧٦١٢٣٤٥٦٧٨"))
        let slack = OriginalAppKatalog.ziel(netzwerk: .slack, kennung: "T٠١٢٣|C0456", plattform: .ios,
                                            aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(slack?.url.absoluteString, "slack://open")
    }

    // MARK: - Catalog boundaries

    func testCatalogCoversExactlyTheBriefingServices() {
        XCTAssertEqual(Set(OriginalAppKatalog.dienste), [.whatsapp, .signal, .telegram, .slack, .messenger, .instagram])
        for netzwerk in [Network.matrix, .discord, .linkedin] {
            XCTAssertFalse(OriginalAppKatalog.unterstuetzt(netzwerk))
            XCTAssertTrue(OriginalAppKatalog.aktionen(netzwerk: netzwerk, kennung: nil, plattform: .ios,
                                                      istGruppe: false).isEmpty)
        }
    }

    func testServiceMembersAndTheInviterAreNotMistakenForThePeer() {
        let kennung = OriginalAppKatalog.kennung(heroes: ["@whatsapp_15550100:server", "@whatsappbot:server"],
                                                 serviceMembers: ["@whatsappbot:server", "@whatsapp_15550198:server"],
                                                 inviter: "@whatsappbot:server", netzwerk: .whatsapp, topic: nil)
        XCTAssertEqual(kennung, "15550100")
    }

    func testLabelsNameTheServiceAndTheAction() {
        let ohneChat = OriginalAppKatalog.ziel(netzwerk: .signal, kennung: nil, plattform: .ios,
                                               aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(ohneChat?.beschriftung, "In Signal öffnen")
        let oeffnen = OriginalAppKatalog.ziel(netzwerk: .signal, kennung: "+15550100", plattform: .ios,
                                              aktion: .oeffnen, istGruppe: false)
        XCTAssertEqual(oeffnen?.beschriftung, "In Signal öffnen")
        let anruf = OriginalAppKatalog.ziel(netzwerk: .signal, kennung: "+15550100", plattform: .ios,
                                            aktion: .anruf, istGruppe: false)
        XCTAssertEqual(anruf?.beschriftung, "Anruf in Signal")
        let video = OriginalAppKatalog.ziel(netzwerk: .signal, kennung: "+15550100", plattform: .ios,
                                            aktion: .videoanruf, istGruppe: false)
        XCTAssertEqual(video?.beschriftung, "Videoanruf in Signal")
    }
}
