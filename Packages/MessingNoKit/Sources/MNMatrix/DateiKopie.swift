import Foundation

/// Copies an attachment without a second full write where the filesystem allows it: on the same APFS volume
/// `copyfile(COPYFILE_CLONE_FORCE)` shares the blocks. FORCE matters: the plain CLONE flag silently falls back to a
/// full copy, which would skip the free-space check below. Neither path loads the file's bytes into memory.
enum DateiKopie {
    enum Ergebnis: Equatable {
        case ok
        /// The plain-copy fallback needs `groesse` bytes plus a reserve; only `frei` are left.
        case keinPlatz(groesse: Int64, frei: Int64)
        case fehler
    }

    /// Clone first; otherwise check the room and copy. Whatever goes wrong, no partial file stays at `ziel`: a later
    /// "Erneut senden" must never send a truncated copy.
    static func kopiere(von quelle: URL, nach ziel: URL, reserve: Int64 = Sendeausgang.platzReserve,
                        klonen: (URL, URL) -> Bool = DateiKopie.klone,
                        freierPlatz: (URL) -> Int64? = DateiKopie.freierPlatz,
                        kopieren: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }) -> Ergebnis {
        try? FileManager.default.removeItem(at: ziel)
        if klonen(quelle, ziel) { return .ok }
        try? FileManager.default.removeItem(at: ziel)
        let groesse = (try? quelle.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        if let frei = freierPlatz(ziel.deletingLastPathComponent()), frei < groesse + reserve {
            return .keinPlatz(groesse: groesse, frei: frei)
        }
        do {
            try kopieren(quelle, ziel)
            return .ok
        } catch {
            try? FileManager.default.removeItem(at: ziel)
            return .fehler
        }
    }

    /// A block clone on the same APFS volume; false when the pair is on different volumes or not APFS.
    static func klone(_ quelle: URL, _ ziel: URL) -> Bool {
        let erfolg = quelle.withUnsafeFileSystemRepresentation { von in
            ziel.withUnsafeFileSystemRepresentation { nach in
                guard let von, let nach else { return false }
                return copyfile(von, nach, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE | COPYFILE_ALL)) == 0
            } ?? false
        } ?? false
        if !erfolg { try? FileManager.default.removeItem(at: ziel) }
        return erfolg
    }

    /// Free bytes the destination volume still offers for an important write; nil when the system cannot say.
    static func freierPlatz(_ ordner: URL) -> Int64? {
        (try? ordner.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }
}
