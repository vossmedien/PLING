import Foundation
import Testing
@testable import MNCore

@Suite struct NextcloudTalkTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test func baseAddressOpensTalk() {
        #expect(NextcloudTalk.talkURL(for: url("https://cloud.example.com"))?.absoluteString == "https://cloud.example.com/apps/spreed/")
        #expect(NextcloudTalk.talkURL(for: url("https://cloud.example.com/"))?.absoluteString == "https://cloud.example.com/apps/spreed/")
        #expect(NextcloudTalk.talkURL(for: url("https://cloud.example.com:8443"))?.absoluteString == "https://cloud.example.com:8443/apps/spreed/")
    }

    @Test func subPathStaysInFront() {
        #expect(NextcloudTalk.talkURL(for: url("https://example.com/nextcloud"))?.absoluteString == "https://example.com/nextcloud/apps/spreed/")
        #expect(NextcloudTalk.talkURL(for: url("https://example.com/nextcloud/"))?.absoluteString == "https://example.com/nextcloud/apps/spreed/")
        #expect(NextcloudTalk.talkURL(for: url("https://example.com/cloud/index.php"))?.absoluteString == "https://example.com/cloud/index.php/apps/spreed/")
    }

    @Test func existingTalkLinkKeepsItsRoom() {
        #expect(NextcloudTalk.talkURL(for: url("https://cloud.example.com/apps/spreed"))?.absoluteString == "https://cloud.example.com/apps/spreed/")
        #expect(NextcloudTalk.talkURL(for: url("https://cloud.example.com/apps/spreed/#/room/abc"))?.absoluteString == "https://cloud.example.com/apps/spreed/#/room/abc")
        #expect(NextcloudTalk.talkURL(for: url("https://cloud.example.com/index.php/apps/spreed/"))?.absoluteString == "https://cloud.example.com/index.php/apps/spreed/")
    }

    @Test func baseQueryIsDroppedButRoomFragmentIsKept() {
        #expect(NextcloudTalk.talkURL(for: url("https://cloud.example.com/?dir=/"))?.absoluteString == "https://cloud.example.com/apps/spreed/")
        #expect(NextcloudTalk.talkURL(for: url("https://cloud.example.com/apps/spreed/?call=1#/room/abc"))?.absoluteString == "https://cloud.example.com/apps/spreed/?call=1#/room/abc")
    }

    @Test func recognisesNextcloudAddresses() {
        #expect(NextcloudTalk.looksLikeNextcloud(url("https://nextcloud.example.com")))
        #expect(NextcloudTalk.looksLikeNextcloud(url("https://cloud.example.com/nextcloud")))
        #expect(NextcloudTalk.looksLikeNextcloud(url("https://cloud.example.com/apps/spreed/")))
        #expect(!NextcloudTalk.looksLikeNextcloud(url("https://cloud.example.com")))
        #expect(!NextcloudTalk.looksLikeNextcloud(url("https://teams.cloud.microsoft")))
    }

    @Test func statusURLPointsAtTheInstallationRoot() {
        #expect(NextcloudTalk.statusURL(for: url("https://cloud.example.com"))?.absoluteString == "https://cloud.example.com/status.php")
        #expect(NextcloudTalk.statusURL(for: url("https://example.com/nextcloud/apps/spreed/#/room/a"))?.absoluteString == "https://example.com/nextcloud/status.php")
        #expect(NextcloudTalk.statusURL(for: url("https://example.com/cloud/index.php/apps/spreed/"))?.absoluteString == "https://example.com/cloud/status.php")
    }

    @Test func onlyNextcloudsStatusCounts() {
        #expect(NextcloudTalk.isNextcloudStatus(Data(#"{"installed":true,"productname":"Nextcloud","versionstring":"31.0.2"}"#.utf8)))
        #expect(!NextcloudTalk.isNextcloudStatus(Data(#"{"installed":true,"productname":"ownCloud"}"#.utf8)))
        #expect(!NextcloudTalk.isNextcloudStatus(Data(#"{"installed":true}"#.utf8)))
        #expect(!NextcloudTalk.isNextcloudStatus(Data("<html>Login</html>".utf8)))
    }

    @Test func accountsStartInTalk() {
        let nextcloud = Account(serviceID: "nextcloud", displayName: "Wolke", url: url("https://cloud.example.com/nextcloud"))
        #expect(nextcloud.startURL?.absoluteString == "https://cloud.example.com/nextcloud/apps/spreed/")
        let custom = Account(serviceID: "custom", displayName: "Wolke", url: url("https://cloud.example.com/apps/spreed/"))
        #expect(custom.startURL?.absoluteString == "https://cloud.example.com/apps/spreed/")
        let unchanged = Account(serviceID: "custom", displayName: "Team", url: url("https://teams.cloud.microsoft/"))
        #expect(unchanged.startURL?.absoluteString == "https://teams.cloud.microsoft/")
    }

    @Test func catalogHasTheSelfHostedEntry() {
        let entry = ServiceCatalog.service(id: "nextcloud")
        #expect(entry?.name == "Nextcloud")
        #expect(entry?.integration == .bridge)
        #expect(entry?.webURL == nil)
    }
}
