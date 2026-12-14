import CoreGraphics
import Foundation
import ImageIO
import MNCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A prepared Cockpit image is in-memory only. The caller owns it until sending or removal;
/// no original path, metadata or persistent draft is retained.
nonisolated struct CockpitFotoAnhang: Equatable, Sendable {
    let jpeg: Data
}

nonisolated enum CockpitFotoFehler: Error, LocalizedError, Sendable {
    case quelleZuGross
    case zuVielePixel
    case unlesbar
    case zuGrossNachNormalisierung

    var errorDescription: String? {
        switch self {
        case .quelleZuGross: "Die Bilddatei ist zu groß."
        case .zuVielePixel: "Das Bild hat zu viele Pixel."
        case .unlesbar: "Das Bild konnte nicht vorbereitet werden."
        case .zuGrossNachNormalisierung: "Das Bild lässt sich nicht klein genug vorbereiten."
        }
    }
}

/// One narrow trust boundary for Cockpit pictures. It limits bytes before decoding, rejects image bombs by their
/// declared pixels, bakes orientation into a fresh bitmap and emits only a new JPEG, so EXIF/GPS never crosses into
/// the order draft. It intentionally never writes a temporary file.
nonisolated enum CockpitFotoNormalisierung {
    static let maxQuellBytes = 16 * 1024 * 1024
    static let maxQuellPixel = 50_000_000 // an iPhone photo has up to 48.8 MP
    static let maxKante = 2_048
    static let maxJpegBytes = 320_000

    nonisolated static func vorbereiten(_ quelle: Data) -> Result<CockpitFotoAnhang, CockpitFotoFehler> {
        guard !quelle.isEmpty, quelle.count <= maxQuellBytes else { return .failure(.quelleZuGross) }
        guard let source = CGImageSourceCreateWithData(quelle as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let eigenschaften = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let breite = eigenschaften[kCGImagePropertyPixelWidth] as? Int,
              let hoehe = eigenschaften[kCGImagePropertyPixelHeight] as? Int,
              breite > 0, hoehe > 0 else { return .failure(.unlesbar) }
        guard breite <= maxQuellPixel / hoehe else { return .failure(.zuVielePixel) }

        // A smaller rendering retry is preferable to storing a larger source or weakening the byte ceiling.
        for kante in [maxKante, 1_600, 1_280, 1_024, 800] {
            guard let bild = MedienBild.cgBild(quelle, maxPixel: kante) else { return .failure(.unlesbar) }
            for qualitaet in [0.82, 0.70, 0.58, 0.46, 0.34] {
                guard let jpeg = jpeg(bild, qualitaet: qualitaet) else { return .failure(.unlesbar) }
                if jpeg.count <= maxJpegBytes { return .success(CockpitFotoAnhang(jpeg: jpeg)) }
            }
        }
        return .failure(.zuGrossNachNormalisierung)
    }

    private nonisolated static func jpeg(_ bild: CGImage, qualitaet: CGFloat) -> Data? {
        let daten = NSMutableData()
        guard let ziel = CGImageDestinationCreateWithData(daten, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        // No source properties are copied: the new JPEG has pixels, orientation 1 and no source metadata.
        CGImageDestinationAddImage(ziel, bild, [
            kCGImageDestinationLossyCompressionQuality: qualitaet,
            kCGImagePropertyOrientation: 1
        ] as CFDictionary)
        return CGImageDestinationFinalize(ziel) ? (daten as Data) : nil
    }
}

/// Compact local image control for the Cockpit composer. `istGesperrt` freezes selection and removal while an order
/// is sent; errors stay visible near the control and the only handoff is the prepared JPEG binding.
@MainActor
struct CockpitFotoAuswahl: View {
    @Binding var anhang: CockpitFotoAnhang?
    /// True from the choice until the picture is ready: sending now would drop it.
    @Binding var bereitetVor: Bool
    let istGesperrt: Bool

    @State private var fotoAuswahl: PhotosPickerItem?
    @State private var dateiImporterOffen = false
    @State private var laden: Task<Void, Never>?
    @State private var fehler: CockpitFotoFehler?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let anhang {
                CockpitFotoVorschau(anhang: anhang, gesperrt: istGesperrt || bereitetVor) {
                    self.anhang = nil
                    fehler = nil
                }
            } else {
                auswahl
            }

            if bereitetVor {
                Label("Bild wird vorbereitet …", systemImage: "photo")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("cockpit.foto.vorbereitung")
            }
            if let fehler {
                Label(fehler.errorDescription ?? "Das Bild konnte nicht vorbereitet werden.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(Theme.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cockpit.foto.fehler")
            }
        }
        .disabled(istGesperrt || bereitetVor)
        .onChange(of: fotoAuswahl) { _, auswahl in
            guard let auswahl else { return }
            lade { try? await auswahl.loadTransferable(type: Data.self) }
        }
        // The view belongs to one recipient: a picture still loading must not reach the next one.
        .onDisappear {
            laden?.cancel()
            if laden != nil { bereitetVor = false }
        }
        #if os(macOS)
        .fileImporter(isPresented: $dateiImporterOffen, allowedContentTypes: [.image], allowsMultipleSelection: false) { ergebnis in
            guard case .success(let urls) = ergebnis, let url = urls.first else { return }
            let zugriff = url.startAccessingSecurityScopedResource()
            defer { if zugriff { url.stopAccessingSecurityScopedResource() } }
            guard let daten = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                fehler = .unlesbar
                return
            }
            lade { daten }
        }
        #endif
    }

    @ViewBuilder private var auswahl: some View {
        #if os(macOS)
        HStack(spacing: 8) {
            PhotosPicker(selection: $fotoAuswahl, matching: .images) {
                Label("Fotos", systemImage: "photo.on.rectangle")
            }
            Button {
                dateiImporterOffen = true
            } label: {
                Label("Bilddatei", systemImage: "doc.badge.plus")
            }
        }
        .buttonStyle(.bordered)
        #else
        PhotosPicker(selection: $fotoAuswahl, matching: .images) {
            Label("Foto auswählen", systemImage: "photo.badge.plus")
        }
        .buttonStyle(.bordered)
        #endif
    }

    private func lade(_ quelle: @escaping () async -> Data?) {
        bereitetVor = true
        fehler = nil
        laden = Task {
            let daten = await quelle()
            let ergebnis = await Task.detached(priority: .userInitiated) {
                daten.map(CockpitFotoNormalisierung.vorbereiten) ?? .failure(.unlesbar)
            }.value
            guard !Task.isCancelled else { return }
            laden = nil
            fotoAuswahl = nil
            bereitetVor = false
            switch ergebnis {
            case .success(let anhang): self.anhang = anhang
            case .failure(let fehler): self.fehler = fehler
            }
        }
    }
}

private struct CockpitFotoVorschau: View {
    let anhang: CockpitFotoAnhang
    let gesperrt: Bool
    let entfernen: () -> Void

    private var bild: CGImage? { MedienBild.cgBild(anhang.jpeg, maxPixel: 160) }

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if let bild {
                    Image(decorative: bild, scale: 1)
                        .resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: 44, height: 44)
            .background(Theme.bgBase, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Bild bereit").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text("JPEG · \(anhang.jpeg.count / 1_000) KB")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
            }
            Spacer(minLength: 8)
            Button("Entfernen", action: entfernen)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(gesperrt)
                .accessibilityIdentifier("cockpit.foto.entfernen")
        }
        .padding(8)
        .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line))
        // Combining would hide "Entfernen" from VoiceOver.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bild bereit, JPEG, \(anhang.jpeg.count / 1_000) Kilobyte")
    }
}
