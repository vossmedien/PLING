import Foundation

/// Whether a file has to be uploaded again. In an encrypted room every file is encrypted for that room, so a URI from
/// an earlier upload cannot be reused there; only an unencrypted room may skip the upload.
public enum MedienWiederverwendung {
    @MainActor
    public static func treffer(index: MedienIndex?, konto: String?, hash: String?, groesse: Int64,
                               verschluesselt: Bool) -> MedienIndex.Eintrag? {
        guard !verschluesselt, let index, let konto, let hash else { return nil }
        return index.eintrag(konto: konto, hash: hash, size: groesse)
    }

    /// The short text a row shows when the bridge refused to fetch the media although the upload worked.
    public static let nichtZugestellt = "Nicht zugestellt"
    public static let erneutZustellen = "Erneut zustellen"
}
