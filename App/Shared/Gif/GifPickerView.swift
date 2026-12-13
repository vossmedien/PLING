import MNGif
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The GIF picker in the composer, shared by Mac and iPhone: same logic, the host only chooses popover or sheet.
///
/// GIPHY is called by `GifBrowserModel` only while this view exists. The search field is a field of its own; the
/// composer's draft is never sent to GIPHY.
struct GifPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var model: GifBrowserModel
    @State private var query = ""
    #if os(macOS)
    @FocusState private var searchFocused: Bool
    #endif

    private let imageLoader: (URL) async -> Data?
    private let onSend: (URL) async -> Bool
    private let onSent: () -> Void
    /// Builds the model of one kind. Nil for a picker that was handed a ready model: it has no switch.
    private let modellFuer: ((GifArt) -> GifBrowserModel)?
    @State private var art: GifArt

    init(model: GifBrowserModel,
         initialQuery: String = "",
         imageLoader: @escaping (URL) async -> Data? = GifPreviewLoader.load,
         onSend: @escaping (URL) async -> Bool,
         onSent: @escaping () -> Void = {}) {
        _model = State(initialValue: model)
        _art = State(initialValue: model.art)
        _query = State(initialValue: initialQuery)
        modellFuer = nil
        self.imageLoader = imageLoader
        self.onSend = onSend
        self.onSent = onSent
    }

    /// GIFs and stickers in one panel: the switch at the top builds a second model, so each kind has its own grid,
    /// search and „Zuletzt verwendet“. `dienst` and `rezent` let the lab replace GIPHY and the stored ids.
    init(apiKey: String?,
         dienst: ((GifArt) -> GifService)? = nil,
         rezent: ((GifArt) -> RecentGifStore)? = nil,
         downloader: GifDownloading = GifHTTPDownloader(),
         startArt: GifArt = .gif,
         initialQuery: String = "",
         imageLoader: @escaping (URL) async -> Data? = GifPreviewLoader.load,
         onSend: @escaping (URL) async -> Bool,
         onSent: @escaping () -> Void = {}) {
        let fuer: (GifArt) -> GifBrowserModel = { art in
            GifBrowserModel(apiKey: apiKey, service: dienst?(art), art: art, recentsStore: rezent?(art),
                            downloader: downloader)
        }
        _model = State(initialValue: fuer(startArt))
        _art = State(initialValue: startArt)
        _query = State(initialValue: initialQuery)
        modellFuer = fuer
        self.imageLoader = imageLoader
        self.onSend = onSend
        self.onSent = onSent
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
            Divider().overlay(Theme.line)
            content
            if let error = model.sendError {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 6)
                    .accessibilityIdentifier("gif.sendError")
            }
            footer
        }
        .background(Theme.bgBase)
        #if os(macOS)
        .frame(width: 380, height: 470)
        #endif
        .task {
            #if os(macOS)
            await Task.yield()
            searchFocused = true
            #endif
            await model.opened()
            if !query.isEmpty { model.updateQuery(query) }
        }
        .onChange(of: query) { _, value in model.updateQuery(value) }
        .onChange(of: art) { _, neu in wechsle(zu: neu) }
        .onDisappear { model.closed() }
        .accessibilityIdentifier("gif.picker")
    }

    private var header: some View {
        HStack(spacing: 8) {
            if modellFuer != nil {
                Picker("Art", selection: $art) {
                    ForEach(GifArt.allCases, id: \.self) { Text($0.plural).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 220)
                .accessibilityIdentifier("gif.art")
            } else {
                Text(art.plural).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            }
            Spacer()
            if model.isBusy {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            TextField("\(art.plural) suchen …", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                #if os(macOS)
                .focused($searchFocused)
                #endif
                .accessibilityIdentifier("gif.field")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Suche löschen")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.bgElevated))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line))
        .padding(.horizontal, 14).padding(.bottom, 10)
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle, .loading:
            stateBox { ProgressView().controlSize(.regular) }
        case .empty:
            stateBox {
                Image(systemName: "magnifyingglass").font(.system(size: 22)).foregroundStyle(Theme.textSecondary)
                Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "Gerade keine \(art.plural) verfügbar." : "Keine \(art.plural) gefunden.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        case let .failed(failure):
            stateBox {
                Image(systemName: failure == .offline ? "wifi.slash" : "exclamationmark.triangle")
                    .font(.system(size: 22)).foregroundStyle(Theme.textSecondary)
                Text(failure.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text(failure.message).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                if failure.canRetry {
                    Button("Erneut versuchen") { Task { await model.retry() } }
                        .buttonStyle(.bordered).controlSize(.small)
                        .accessibilityIdentifier("gif.retry")
                }
            }
        case let .results(items):
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !model.recents.isEmpty {
                        section("Zuletzt verwendet") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(model.recents) { item in tile(item, size: 84) }
                                }
                            }
                        }
                    }
                    section(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Trending" : "Ergebnisse") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 120), spacing: 6)], spacing: 6) {
                            ForEach(items) { item in tile(item, size: 108) }
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .accessibilityIdentifier("gif.results")
        }
    }

    private func section<Inhalt: View>(_ title: String, @ViewBuilder content: () -> Inhalt) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                .textCase(.uppercase)
            content()
        }
    }

    private func tile(_ item: GifItem, size: CGFloat) -> some View {
        Button { send(item) } label: {
            ZStack(alignment: .bottomLeading) {
                GifThumbnail(url: item.previewURL, loader: imageLoader)
                    .frame(width: size, height: size)
                if let attribution = item.attribution {
                    LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
                        .frame(height: 26)
                    Text(attribution).font(.system(size: 9, weight: .medium)).foregroundStyle(.white)
                        .lineLimit(1).padding(.horizontal, 5).padding(.bottom, 4)
                }
                if model.sendingID == item.id {
                    Rectangle().fill(.black.opacity(0.35))
                    ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line))
        }
        .buttonStyle(.plain)
        .disabled(model.isBusy)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityIdentifier("gif.tile.\(item.id)")
    }

    private func stateBox<Inhalt: View>(@ViewBuilder content: () -> Inhalt) -> some View {
        VStack(spacing: 8) { content() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 28)
            .accessibilityIdentifier("gif.state")
    }

    private var footer: some View {
        HStack {
            Spacer()
            Link(destination: URL(string: "https://giphy.com")!) {
                Image(colorScheme == .dark ? "giphy-attribution-dark" : "giphy-attribution-light")
                    .resizable().scaledToFit().frame(height: colorScheme == .dark ? 17 : 15)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Powered by GIPHY")
            .accessibilityIdentifier("gif.attribution")
            Spacer()
        }
        .padding(.vertical, 8)
        .background(Theme.bgSurface)
    }

    /// The other kind gets its own model and an empty field; the old one stops its requests first.
    private func wechsle(zu neu: GifArt) {
        guard let modellFuer, neu != model.art else { return }
        model.closed()
        query = ""
        model = modellFuer(neu)
        Task { await model.opened() }
    }

    private func send(_ item: GifItem) {
        Task {
            if await model.send(item, using: onSend) {
                onSent()
                dismiss()
            }
        }
    }
}

/// Draws one preview straight from GIPHY's media host. The session keeps no cache on disk. The tile animates only
/// while it is on screen; "Bewegung reduzieren" keeps the static first frame.
private struct GifThumbnail: View {
    let url: URL?
    let loader: (URL) async -> Data?
    @Environment(\.accessibilityReduceMotion) private var bewegungReduziert
    @State private var bild: AnimiertesBild?
    @State private var statisch: PlattformBild?
    @State private var sichtbar = false

    var body: some View {
        ZStack {
            Theme.bgElevated
            if let bild {
                AnimiertesBildFlaeche(bild: bild, spielt: sichtbar && !bewegungReduziert)
            } else if let statisch {
                bildAnsicht(statisch).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").font(.system(size: 16)).foregroundStyle(Theme.textSecondary)
            }
        }
        .clipped()
        .onAppear { sichtbar = true }
        .onDisappear { sichtbar = false }
        .task(id: url) {
            guard let url else { return }
            guard let data = await loader(url) else { return }
            // The static frame paints immediately; the animation replaces it when the decode is done.
            statisch = PlattformBild(data: data)
            bild = await AnimiertesBildCache.shared.bild(schluessel: url.absoluteString, daten: data)
        }
    }

    @ViewBuilder private func bildAnsicht(_ image: PlattformBild) -> Image {
        #if os(macOS)
        Image(nsImage: image)
        #else
        Image(uiImage: image)
        #endif
    }
}

/// The one preview loader for the app: direct from GIPHY, memory only, no URL cache.
enum GifPreviewLoader {
    /// A tile is small; a response above this is not a preview and would only cost memory.
    static let maxBytes = 4 * 1024 * 1024

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }()

    static func load(_ url: URL) async -> Data? {
        guard url.scheme == "https" else { return nil }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode),
              data.count <= maxBytes else { return nil }
        return data
    }
}
