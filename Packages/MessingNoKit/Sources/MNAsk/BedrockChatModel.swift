import Foundation

/// Amazon Bedrock (EU) over the Converse API. No AWS SDK, no SigV4: HTTPS and a Bearer token, as in
/// `_Organisation/Codex/bedrock-chat-integration.md`. The key is read per call from the injected provider and never
/// stored, logged or put into an error text.
public struct BedrockConfiguration: Equatable, Sendable {
    /// Easy to change in one place when AWS moves the model.
    public static let defaultRegion = "eu-north-1"
    public static let defaultModelID = "qwen.qwen3-235b-a22b-2507-v1:0"

    public var region: String
    public var modelID: String
    /// Nil means the official endpoint. The lab points this at its local stub server.
    public var baseURL: URL?
    public var timeout: TimeInterval

    public init(region: String = BedrockConfiguration.defaultRegion,
                modelID: String = BedrockConfiguration.defaultModelID,
                baseURL: URL? = nil,
                timeout: TimeInterval = 45) {
        self.region = region
        self.modelID = modelID
        self.baseURL = baseURL
        self.timeout = timeout
    }

    public var endpoint: URL {
        let base = baseURL?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            ?? "https://bedrock-runtime.\(region).amazonaws.com"
        // A model ID may contain a colon (`…-v1:0`); it stays a path component and is not decoded as a scheme.
        return URL(string: "\(base)/model/\(modelID)/converse")!
    }

    /// N17: an override is only for the lab and only for loopback. The real app always uses the fixed HTTPS endpoint;
    /// a stray environment variable cannot redirect chat content to another host.
    public static func labBaseURL(_ text: String?, isLabor: Bool) -> URL? {
        guard isLabor, let text, let url = URL(string: text),
              url.scheme == "http", let host = url.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1"].contains(host) else { return nil }
        return url
    }
}

public enum BedrockCheck: Equatable, Sendable {
    case ok
    case missingKey
    case invalidKey
    case busy
    case unreachable
    case rejected
    case invalidAnswer

    public var text: String {
        switch self {
        case .ok: "Schlüssel gültig."
        case .missingKey: "Kein Schlüssel gespeichert."
        case .invalidKey: "Der Schlüssel ist ungültig."
        case .busy: "Die KI ist kurz ausgelastet."
        case .unreachable: "Die KI ist nicht erreichbar."
        case .rejected: "Die KI hat die Anfrage abgelehnt."
        case .invalidAnswer: "Die KI hat keine gültige Antwort geliefert."
        }
    }
}

public enum BedrockError: Error, Equatable {
    case missingKey
    case invalidKey
    case busy
    case unreachable
    /// The model or the request was rejected (HTTP 400/422), not a network problem.
    case rejected
    /// No connection, timeout or cancelled transport: the device model may answer instead.
    case network
    case invalidAnswer
    case cancelled

    /// What the user sees. Never contains the key or an AWS message.
    public var userMessage: String {
        switch self {
        case .missingKey: "Für die externe KI fehlt der Schlüssel. Bitte in der Einrichtung eintragen."
        case .invalidKey: "Der Schlüssel für die externe KI ist ungültig. Bitte in der Einrichtung prüfen."
        case .busy: "Die externe KI ist kurz ausgelastet. Bitte gleich noch einmal fragen."
        case .unreachable, .network: "Die externe KI ist nicht erreichbar. Bitte die Verbindung prüfen."
        case .rejected: "Die externe KI hat die Anfrage abgelehnt. Bitte später erneut versuchen."
        case .invalidAnswer: "Die externe KI hat keine gültige Antwort geliefert."
        case .cancelled: "Abgebrochen."
        }
    }
}

/// The Bedrock adapter: one Converse call per question, strict JSON answer, one retry on invalid JSON.
public struct BedrockChatModel: AskModel {
    public let keyProvider: @Sendable () -> String?
    public let configuration: BedrockConfiguration
    private let session: URLSession

    public init(keyProvider: @escaping @Sendable () -> String?,
                configuration: BedrockConfiguration = BedrockConfiguration(),
                session: URLSession = .shared) {
        self.keyProvider = keyProvider
        self.configuration = configuration
        self.session = session
    }

    public func availability(allowCloud: Bool) async -> AskModelAvailability {
        guard let key = keyProvider(), !key.isEmpty else { return .unavailable("Kein Schlüssel für die externe KI.") }
        return .external
    }

    /// The per-section read belongs to the local model. The external path always answers in one structured call.
    public func read(_ section: AskSection, question: String, allowCloud: Bool) async -> AskModelRead {
        .unavailable("Die externe KI antwortet nur über answer().")
    }

    public func answer(_ request: AskAnswerRequest, allowCloud: Bool,
                       onPartial: AskAnswerObserver) async -> AskAnswerResult {
        guard let key = keyProvider(), !key.isEmpty else { return .unavailable(BedrockError.missingKey.userMessage) }
        let allowed = Set(request.sections.flatMap { $0.lines.map(\.eventID) })
        let messages = Self.messages(for: request)
        do {
            let text = try await converse(key: key, system: AskAnswerPrompt.externalInstructions(),
                                          messages: messages, maxTokens: 2_000)
            if let parsed = Self.parse(text, allowed: allowed) {
                if let answer = parsed.answer, !answer.isEmpty {
                    await onPartial(answer)
                    return .structured(answer: answer, sourceEventIDs: parsed.sources)
                }
            }
            // One retry, with the format reminder in the conversation. A second invalid answer is reported honestly.
            let retryMessages = messages + [
                (role: "assistant", text: text.isEmpty ? " " : String(text.prefix(1_000))),
                (role: "user", text: "Deine Antwort war kein gültiges JSON. Antworte jetzt nur mit dem JSON-Objekt "
                    + "{\"answer\":\"…\",\"sources\":[\"event-id\"]}, ohne Codezaun und ohne weiteren Text."),
            ]
            let second = try await converse(key: key, system: AskAnswerPrompt.externalInstructions(),
                                            messages: retryMessages, maxTokens: 2_000)
            guard let parsed = Self.parse(second, allowed: allowed), let answer = parsed.answer, !answer.isEmpty else {
                return .failed(BedrockError.invalidAnswer.userMessage)
            }
            await onPartial(answer)
            return .structured(answer: answer, sourceEventIDs: parsed.sources)
        } catch let error as BedrockError {
            if error == .cancelled || error == .missingKey || error == .network {
                return .unavailable(error.userMessage)
            }
            return .failed(error.userMessage)
        } catch {
            if Task.isCancelled { return .unavailable(BedrockError.cancelled.userMessage) }
            return .failed(BedrockError.unreachable.userMessage)
        }
    }

    /// A small call that sends no chat content: the settings page uses it for „Prüfen“.
    public func checkKey() async -> BedrockCheck {
        guard let key = keyProvider(), !key.isEmpty else { return .missingKey }
        do {
            _ = try await converse(key: key, system: "Antworte nur mit dem Wort OK.",
                                   messages: [(role: "user", text: "OK?")], maxTokens: 8)
            return .ok
        } catch let error as BedrockError {
            switch error {
            case .invalidKey: return .invalidKey
            case .busy: return .busy
            case .missingKey: return .missingKey
            case .invalidAnswer: return .invalidAnswer
            case .rejected: return .rejected
            case .unreachable, .network, .cancelled: return .unreachable
            }
        } catch {
            return .unreachable
        }
    }

    private func converse(key: String, system: String, messages: [(role: String, text: String)],
                          maxTokens: Int) async throws -> String {
        var request = URLRequest(url: configuration.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = configuration.timeout
        request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let body = ConverseRequest(
            system: [.init(text: system)],
            messages: messages.map { .init(role: $0.role, content: [.init(text: $0.text)]) },
            inferenceConfig: .init(maxTokens: maxTokens))
        request.httpBody = try JSONEncoder().encode(body)

        let result = try await perform(request)
        switch result.status {
        case 200...299: break
        case 401, 403: throw BedrockError.invalidKey
        case 429: throw BedrockError.busy
        case 400, 422: throw BedrockError.rejected
        default: throw BedrockError.unreachable
        }
        let decoded: ConverseResponse
        do {
            decoded = try JSONDecoder().decode(ConverseResponse.self, from: result.data)
        } catch {
            throw BedrockError.invalidAnswer
        }
        if decoded.stopReason == "refusal" { throw BedrockError.invalidAnswer }
        return (decoded.output?.message?.content ?? []).compactMap(\.text).joined()
    }

    private struct HTTPResult: Sendable {
        var data: Data
        var status: Int
    }

    /// One total 45 s budget for the whole request, not only for the socket. Whichever task finishes first wins;
    /// the other one is cancelled, so a stalled DNS or read cannot exceed the bound.
    private func perform(_ request: URLRequest) async throws -> HTTPResult {
        let session = self.session
        let timeout = configuration.timeout
        return try await withThrowingTaskGroup(of: HTTPResult.self) { group in
            group.addTask {
                do {
                    let (data, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse else { throw BedrockError.unreachable }
                    return HTTPResult(data: data, status: http.statusCode)
                } catch let error as BedrockError {
                    throw error
                } catch {
                    if Task.isCancelled { throw BedrockError.cancelled }
                    throw BedrockError.network
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                throw BedrockError.network
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw BedrockError.network }
            return first
        }
    }

    private static func messages(for request: AskAnswerRequest) -> [(role: String, text: String)] {
        var messages: [(role: String, text: String)] = []
        for turn in request.previous.suffix(2) {
            messages.append((role: "user", text: String(turn.question.prefix(300))))
            messages.append((role: "assistant", text: String(turn.answer.prefix(600))))
        }
        messages.append((role: "user", text: AskAnswerPrompt.externalRequest(request)))
        return messages
    }

    struct ParsedAnswer: Equatable {
        var answer: String?
        var sources: [String]
    }

    /// Accepts only a JSON object, with or without a code fence around it. Source IDs must come from the excerpt.
    static func parse(_ text: String, allowed: Set<String>) -> ParsedAnswer? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("```") {
            value = value.replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = value.firstIndex(of: "{"), let end = value.lastIndex(of: "}"), start <= end else {
            return nil
        }
        let json = String(value[start...end])
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(AnswerJSON.self, from: data),
              let answer = decoded.answer?.trimmingCharacters(in: .whitespacesAndNewlines),
              !answer.isEmpty else {
            return nil
        }
        var seen = Set<String>()
        let sources = (decoded.sources ?? []).filter { allowed.contains($0) && seen.insert($0).inserted }.prefix(5)
        return ParsedAnswer(answer: answer, sources: Array(sources))
    }

    private struct AnswerJSON: Decodable {
        var answer: String?
        var sources: [String]?
    }

    private struct ConverseRequest: Encodable {
        struct Block: Encodable { var text: String }
        struct Message: Encodable { var role: String; var content: [Block] }
        struct Inference: Encodable { var maxTokens: Int }
        var system: [Block]
        var messages: [Message]
        var inferenceConfig: Inference
    }

    private struct ConverseResponse: Decodable {
        struct Block: Decodable { var text: String? }
        struct Output: Decodable {
            struct Message: Decodable { var content: [Block]? }
            var message: Message?
        }
        var output: Output?
        var stopReason: String?
    }
}
