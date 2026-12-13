import Foundation

/// What the homeserver itself accepts per upload: `GET /_matrix/client/v1/media/config` → `m.upload.size`.
/// It is the server side of the same question the app answers for its own limit — and the number that decides whether
/// a large video even has a chance before anything is read from disk.
public struct Medienkonfiguration: Equatable, Sendable {
    /// Bytes per upload, nil when the server did not say.
    public let uploadSize: Int64?
    /// When the answer was read; `nil` for the built-in unknown state.
    public let gelesen: Date?

    public init(uploadSize: Int64?, gelesen: Date? = nil) {
        self.uploadSize = uploadSize
        self.gelesen = gelesen
    }

    public static let unbekannt = Medienkonfiguration(uploadSize: nil)
}

public enum MedienkonfigurationAbruf {
    public enum Failure: Error, Equatable {
        case badHomeserver
    }

    /// The one place the endpoint is named. An older homeserver answers 404; that is an unknown limit, not an error.
    public static func request(homeserver: String, accessToken: String) throws -> URLRequest {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/_matrix/client/v1/media/config") else {
            throw Failure.badHomeserver
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Read by hand: an answer without the key, with a wrong type or a zero stays "unknown" instead of blocking sends.
    public static func decode(_ data: Data, gelesen: Date = Date()) -> Medienkonfiguration {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .unbekannt
        }
        let roh = json["m.upload.size"] as? NSNumber
        guard let groesse = roh?.int64Value, groesse > 0 else { return .unbekannt }
        return Medienkonfiguration(uploadSize: groesse, gelesen: gelesen)
    }

    /// Reads the limit once. A missing session, a 404 or a transport error yields `.unbekannt`: the send then falls
    /// back to app and service limit, exactly as before this check existed.
    public static func laden(homeserver: String, accessToken: String,
                             transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
                             = { try await URLSession(configuration: .ephemeral).data(for: $0) }) async -> Medienkonfiguration {
        guard let request = try? request(homeserver: homeserver, accessToken: accessToken) else { return .unbekannt }
        guard let (data, response) = try? await transport(request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return .unbekannt }
        return decode(data)
    }
}
