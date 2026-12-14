import Foundation
import Testing
@testable import MNCore

/// The limits of an upload (Pling has none of its own): the homeserver's `m.upload.size` and the service's own ceiling.
/// The decision is made on the real file size before anything is copied or uploaded.
@Suite struct MedienGrenzenTests {
    private let mb: Int64 = 1024 * 1024

    private func dienst(_ id: String, medien: Int64, video: Int64, datei: Int64) -> DienstMediengrenze {
        DienstMediengrenze(dienstID: id, name: id.capitalized, medien: medien, video: video, datei: datei,
                           quelle: "Labor", stand: "2026-11-03")
    }

    @Test func theNarrowestLimitWins() {
        let whatsapp = DienstMediengrenzen.fuer(dienstID: "whatsapp")
        let entscheidung = MedienGrenzen.entscheide(groesse: 20 * mb, klasse: .bild, server: 256 * mb, dienst: whatsapp)
        guard case .zuGross(let grenze) = entscheidung else {
            Issue.record("20 MB über WhatsApps 16 MB muss abgelehnt werden"); return
        }
        #expect(grenze.bytes == 16 * mb)
        #expect(grenze.herkunft == .dienst)
        #expect(grenze.dienst == "WhatsApp")
    }

    @Test func theServerLimitRefusesWhatItCannotTake() {
        let entscheidung = MedienGrenzen.entscheide(groesse: 120 * mb, klasse: .video, server: 100 * mb, dienst: nil)
        guard case .zuGross(let grenze) = entscheidung else {
            Issue.record("120 MB über 100 MB Servergrenze muss abgelehnt werden"); return
        }
        #expect(grenze.bytes == 100 * mb)
        #expect(grenze.herkunft == .server)
    }

    @Test func aServerThatTakes256MegabytesCarriesThe120MegabyteVideo() {
        let entscheidung = MedienGrenzen.entscheide(groesse: 120 * mb, klasse: .video, server: 256 * mb,
                                                    dienst: DienstMediengrenzen.fuer(dienstID: "telegram"))
        guard case .erlaubt(let grenze) = entscheidung else {
            Issue.record("120 MB bei 256 MB Servergrenze muss durchgehen"); return
        }
        #expect(grenze?.bytes == 256 * mb)
        #expect(grenze?.herkunft == .server)
    }

    @Test func aHugeFileIsNotRefusedByAnInventedAppLimit() {
        // 900 MB: there is no Pling ceiling any more; a 1 GiB server takes it.
        let entscheidung = MedienGrenzen.entscheide(groesse: 900 * mb, klasse: .datei, server: 1024 * mb, dienst: nil)
        guard case .erlaubt = entscheidung else {
            Issue.record("900 MB bei 1 GiB Servergrenze muss durchgehen"); return
        }
    }

    @Test func aLongVideoGoesAsADocumentInsteadOfARefusal() {
        // WhatsApp takes 16 MB of video but 2 GB of documents: 120 MB is still sendable, as a file.
        let entscheidung = MedienGrenzen.entscheide(groesse: 120 * mb, klasse: .video, server: 256 * mb, dienst: DienstMediengrenzen.fuer(dienstID: "whatsapp"))
        guard case .alsDatei(let grenze) = entscheidung else {
            Issue.record("120 MB Video muss als Dokument durchgehen"); return
        }
        #expect(grenze.bytes == 256 * mb, "der Dateiweg nimmt 2 GB, der Server 256 MB")
    }

    @Test func aDocumentPathThatIsStillTooSmallRefuses() {
        let klein = dienst("labor", medien: 4 * mb, video: 4 * mb, datei: 8 * mb)
        let entscheidung = MedienGrenzen.entscheide(groesse: 20 * mb, klasse: .video, server: nil, dienst: klein)
        guard case .zuGross(let grenze) = entscheidung else {
            Issue.record("20 MB über beide Wege muss abgelehnt werden"); return
        }
        #expect(grenze.bytes == 4 * mb)
    }

    @Test func anUnknownLimitLetsTheFileThrough() {
        // No server answer and no bridge: nothing refuses, the upload is tried (a 413 is classified later).
        let entscheidung = MedienGrenzen.entscheide(groesse: 5000 * mb, klasse: .datei, server: nil, dienst: nil)
        #expect(entscheidung == .erlaubt(grenze: nil))
    }

    /// The refusal names the real size, the real limit and — in a bridged chat — the service. "Konnte nicht gesendet
    /// werden" alone was the bug: nobody could tell what to change.
    @Test func theMessageNamesSizeLimitAndService() {
        let whatsapp = MedienGrenzen.meldung(dateiname: "urlaub.mp4", groesse: 120 * mb,
                                             grenze: MedienGrenze(bytes: 16 * mb, herkunft: .dienst, dienst: "WhatsApp"))
        #expect(whatsapp.contains("urlaub.mp4"))
        #expect(whatsapp.contains("120 MB"))
        #expect(whatsapp.contains("WhatsApp"))
        #expect(whatsapp.contains("16 MB"))

        let server = MedienGrenzen.meldung(dateiname: "film.mp4", groesse: 150 * mb,
                                           grenze: MedienGrenze(bytes: 100 * mb, herkunft: .server))
        #expect(server.contains("Server"))
        #expect(server.contains("100 MB"))

    }

    @Test func sizesReadTheWayAUserSpeaks() {
        #expect(MedienGrenzen.groesse(16 * 1024 * 1024) == "16 MB")
        #expect(MedienGrenzen.groesse(200 * 1024 * 1024) == "200 MB")
        #expect(MedienGrenzen.groesse(2 * 1024 * 1024 * 1024) == "2 GB")
        #expect(MedienGrenzen.groesse(1536 * 1024 * 1024) == "1,5 GB")
    }

    /// Every number in the table carries its source and the day it was checked; an entry without both would be a guess.
    @Test func everyServiceLimitNamesItsSourceAndDate() {
        for eintrag in DienstMediengrenzen.alle {
            #expect(!eintrag.name.isEmpty)
            #expect(eintrag.quelle.hasPrefix("https://"))
            #expect(eintrag.stand == "2026-11-03")
            #expect(eintrag.datei >= eintrag.video)
            #expect(eintrag.video > 0)
        }
    }

    @Test func theReportedServicesAreCovered() {
        let ids = Set(DienstMediengrenzen.alle.map(\.dienstID))
        for erwartet in ["whatsapp", "signal", "telegram", "slack", "meta", "discord"] {
            #expect(ids.contains(erwartet))
        }
        // WhatsApp documents take far more than its videos: that is the path the send uses for a long video.
        let zweiGB: Int64 = 2 * 1024 * 1024 * 1024
        let sechzehnMB: Int64 = 16 * 1024 * 1024
        let whatsapp = DienstMediengrenzen.fuer(dienstID: "whatsapp")
        #expect(whatsapp?.datei == zweiGB)
        #expect(whatsapp?.video == sechzehnMB)
    }

    @Test func anUnknownOrMissingBridgeHasNoServiceLimit() {
        #expect(DienstMediengrenzen.fuer(dienstID: nil) == nil)
        #expect(DienstMediengrenzen.fuer(dienstID: "") == nil)
        #expect(DienstMediengrenzen.fuer(dienstID: "matrix") == nil)
    }
}
