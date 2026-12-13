import Foundation
import ImageIO
import MNCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A decoded animated picture. The picker and the chat share this type, so a GIF looks and behaves the same on
/// Mac and iPhone: it loops without sound and can be frozen for "Bewegung reduzieren".
struct AnimiertesBild: @unchecked Sendable {
    /// One entry per frame; at least two.
    let bilder: [PlattformAnimBild]
    /// Delay of each frame in seconds.
    let verzoegerungen: [TimeInterval]
    /// The first frame, shown while the row is off screen or motion is reduced.
    let standbild: PlattformAnimBild
    /// Bytes of the source file; the cache evicts by this cost.
    let kosten: Int

    var gesamt: TimeInterval { verzoegerungen.reduce(0, +) }
}

#if os(macOS)
typealias PlattformAnimBild = NSImage
typealias PlattformBild = NSImage
#else
typealias PlattformAnimBild = UIImage
typealias PlattformBild = UIImage
#endif

/// Decodes a GIF once, off the main actor. A file with a single frame is no animation and returns nil; the caller
/// then keeps its static thumbnail instead of starting a loop that never moves.
enum AnimiertesBildLader {
    /// A GIF above this is not animated in a chat row; the static thumbnail stays. The send path already caps at 2 MB,
    /// so this only guards media that arrived from another client.
    nonisolated static let maxBytes = AnimierteGrenze.maxBytes
    /// A frame set is held in memory while visible. Above this the file would cost more than it shows.
    nonisolated static let maxFrames = 200

    nonisolated static func laden(_ daten: Data) async -> AnimiertesBild? {
        await Task.detached(priority: .userInitiated) { dekodiere(daten) }.value
    }

    nonisolated static func dekodiere(_ daten: Data) -> AnimiertesBild? {
        guard daten.count <= maxBytes,
              let quelle = CGImageSourceCreateWithData(daten as CFData, nil),
              CGImageSourceGetCount(quelle) > 1,
              let eigenschaften = CGImageSourceCopyPropertiesAtIndex(quelle, 0, nil) as? [CFString: Any],
              let breite = eigenschaften[kCGImagePropertyPixelWidth] as? Int,
              let hoehe = eigenschaften[kCGImagePropertyPixelHeight] as? Int,
              AnimierteGrenze.erlaubt(width: breite, height: hoehe, frames: CGImageSourceGetCount(quelle)) else {
            return nil
        }
        let anzahl = min(CGImageSourceGetCount(quelle), maxFrames)
        // Keep the decoded frame set inside the same pixel budget even for many small frames.
        let maxFrame = max(128, min(1024, Int(sqrt(Double(AnimierteGrenze.maxPixel) / Double(anzahl)))))
        var bilder: [PlattformAnimBild] = []
        var verzoegerungen: [TimeInterval] = []
        bilder.reserveCapacity(anzahl)
        verzoegerungen.reserveCapacity(anzahl)
        for index in 0 ..< anzahl {
            guard let cg = CGImageSourceCreateThumbnailAtIndex(quelle, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxFrame,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary) else { continue }
            #if os(macOS)
            bilder.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            #else
            bilder.append(UIImage(cgImage: cg))
            #endif
            verzoegerungen.append(verzoegerung(quelle, index))
        }
        guard bilder.count > 1, let standbild = bilder.first else { return nil }
        return AnimiertesBild(bilder: bilder, verzoegerungen: verzoegerungen,
                              standbild: standbild, kosten: daten.count)
    }

    /// Delay of one frame, with the same floor the whole loop uses.
    nonisolated static func verzoegerung(_ quelle: CGImageSource, _ index: Int) -> TimeInterval {
        let eigenschaften = CGImageSourceCopyPropertiesAtIndex(quelle, index, nil) as? [CFString: Any]
        let gif = eigenschaften?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let unclamped = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
        let clamped = gif?[kCGImagePropertyGIFDelayTime] as? Double
        return max(0.02, unclamped ?? clamped ?? 0.1)
    }
}

/// Bounded memory cache: a long picker session or a chat with many GIFs must not keep every frame set alive.
/// `NSCache` evicts under memory pressure; the explicit limits keep the normal case predictable.
final class AnimiertesBildCache: @unchecked Sendable {
    static let shared = AnimiertesBildCache()

    private final class Kasten {
        let bild: AnimiertesBild
        init(_ bild: AnimiertesBild) { self.bild = bild }
    }

    private let speicher = NSCache<NSString, Kasten>()

    private init() {
        speicher.countLimit = 40
        speicher.totalCostLimit = 24 * 1024 * 1024
    }

    func bild(schluessel: String, daten: Data) async -> AnimiertesBild? {
        if let vorhanden = speicher.object(forKey: schluessel as NSString) { return vorhanden.bild }
        guard let geladen = await AnimiertesBildLader.laden(daten) else { return nil }
        speicher.setObject(Kasten(geladen), forKey: schluessel as NSString, cost: geladen.kosten)
        return geladen
    }

    func leeren() { speicher.removeAllObjects() }
}

/// Draws an animated picture natively, because SwiftUI's `Image` shows only the first frame of a GIF. When `spielt`
/// is false (row scrolled away, reduce motion, viewer covered) the static first frame is shown: no timer keeps
/// running for pictures nobody sees.
struct AnimiertesBildFlaeche: View {
    let bild: AnimiertesBild
    let spielt: Bool

    var body: some View {
        #if os(macOS)
        MacAnimBild(bild: bild, spielt: spielt)
        #else
        IOSAnimBild(bild: bild, spielt: spielt)
        #endif
    }
}

#if os(macOS)
/// AppKit's `NSImageView` stops a GIF loop after one pass; this loop keeps going and stops when the row leaves the
/// screen. `Task.sleep` only runs while `spielt` is true, so an off-screen tile costs nothing.
private struct MacAnimBild: View {
    let bild: AnimiertesBild
    let spielt: Bool
    @State private var index = 0

    var body: some View {
        Image(nsImage: spielt ? bild.bilder[min(index, bild.bilder.count - 1)] : bild.standbild)
            .resizable()
            .scaledToFill()
            .clipped()
            .task(id: spielt) { await laufen() }
    }

    private func laufen() async {
        guard spielt, bild.bilder.count > 1 else { return }
        while !Task.isCancelled, spielt {
            let delay = bild.verzoegerungen[min(index, bild.verzoegerungen.count - 1)]
            try? await Task.sleep(for: .seconds(max(0.02, delay)))
            guard !Task.isCancelled, spielt else { return }
            index = (index + 1) % bild.bilder.count
        }
    }
}
#else
/// `UIImageView` loops `animationImages` indefinitely; stopping it on a hidden row is one call.
private struct IOSAnimBild: UIViewRepresentable {
    let bild: AnimiertesBild
    let spielt: Bool

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        if spielt {
            view.image = nil
            if view.animationImages?.count != bild.bilder.count {
                view.animationImages = bild.bilder
            }
            view.animationDuration = max(0.02, bild.gesamt)
            view.animationRepeatCount = 0
            if !view.isAnimating { view.startAnimating() }
        } else {
            view.stopAnimating()
            view.animationImages = nil
            view.image = bild.standbild
        }
    }
}
#endif
