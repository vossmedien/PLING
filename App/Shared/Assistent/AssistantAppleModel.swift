import Foundation
import MNAsk

#if canImport(FoundationModels)
import FoundationModels
#endif

/// The only model adapter of the assistant (`docs/MCP-PLAN.md` §10.7): Apple's `SystemLanguageModel`, and Private
/// Cloud Compute only behind the N13 switch. No provider package, no general `LanguageModel` import, no tools.
struct AssistantAppleModel: AskModel {
    func availability(allowCloud: Bool) async -> AskModelAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            if allowCloud, #available(macOS 27.0, iOS 27.0, *), PrivateCloudComputeLanguageModel().isAvailable {
                return .cloud
            }
            if case .available = SystemLanguageModel.default.availability { return .onDevice }
            return .unavailable("Apple Intelligence ist aus oder dieses Gerät kann das Modell nicht ausführen.")
        }
        #endif
        return .unavailable("Dieses System bringt kein lokales Modell mit.")
    }

    func read(_ section: AskSection, question: String, allowCloud: Bool) async -> AskModelRead {
        if Task.isCancelled { return .unavailable("abgebrochen") }
        #if canImport(FoundationModels)
        if allowCloud, #available(macOS 27.0, iOS 27.0, *), PrivateCloudComputeLanguageModel().isAvailable {
            do {
                let text = try await Self.cloud(section: section, question: question)
                if Task.isCancelled { return .unavailable("abgebrochen") }
                return Self.classify(text)
            } catch {
                if Task.isCancelled { return .unavailable("abgebrochen") }
                return .unavailable("Private Cloud Compute hat nicht geantwortet.")
            }
        }
        if #available(macOS 26.0, iOS 26.0, *) {
            do {
                let text = try await Self.local(section: section, question: question)
                if Task.isCancelled { return .unavailable("abgebrochen") }
                return Self.classify(text)
            } catch {
                if Task.isCancelled { return .unavailable("abgebrochen") }
                // A generation error here is a guardrail refusal or a filter hit. The section counts as not read and
                // its excerpt stays visible; the run continues without AI text.
                return .refused(nil)
            }
        }
        #endif
        return .unavailable("Kein lokales Modell.")
    }

    /// The chat answer: one session over the narrowed sections, streamed so the bubble fills while the model writes.
    func answer(_ request: AskAnswerRequest, allowCloud: Bool,
                onPartial: AskAnswerObserver) async -> AskAnswerResult {
        if Task.isCancelled { return .unavailable("abgebrochen") }
        #if canImport(FoundationModels)
        if allowCloud, #available(macOS 27.0, iOS 27.0, *), PrivateCloudComputeLanguageModel().isAvailable {
            do {
                return try await Self.cloudAnswer(request, onPartial: onPartial)
            } catch {
                if Task.isCancelled { return .unavailable("abgebrochen") }
                // N13: a failed PCC request never silently becomes a cloud answer; the caller falls back locally.
                return .unavailable("Private Cloud Compute hat nicht geantwortet.")
            }
        }
        if #available(macOS 26.0, iOS 26.0, *) {
            do {
                return try await Self.localAnswer(request, onPartial: onPartial)
            } catch {
                if Task.isCancelled { return .unavailable("abgebrochen") }
                // A generation error is a guardrail refusal. The excerpts stay; the chat says the model could not read.
                return .refused
            }
        }
        #endif
        return .unavailable("Kein lokales Modell.")
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, *)
    private static func localAnswer(_ request: AskAnswerRequest,
                                    onPartial: AskAnswerObserver) async throws -> AskAnswerResult {
        // N14: text only, the open guardrail level. Structured output stays blocked for intimate content.
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        let session = LanguageModelSession(model: model, instructions: AskAnswerPrompt.instructions())
        return try await stream(session: session, request: request, onPartial: onPartial)
    }

    @available(macOS 27.0, iOS 27.0, *)
    private static func cloudAnswer(_ request: AskAnswerRequest,
                                    onPartial: AskAnswerObserver) async throws -> AskAnswerResult {
        let session = LanguageModelSession(model: PrivateCloudComputeLanguageModel(),
                                           instructions: AskAnswerPrompt.instructions())
        return try await stream(session: session, request: request, onPartial: onPartial)
    }

    @available(macOS 26.0, iOS 26.0, *)
    private static func stream(session: LanguageModelSession, request: AskAnswerRequest,
                               onPartial: AskAnswerObserver) async throws -> AskAnswerResult {
        var text = ""
        for try await snapshot in session.streamResponse(to: AskAnswerPrompt.request(request)) {
            try Task.checkCancellation()
            // `content` is the text so far, not a delta; the bubble replaces its text instead of appending twice.
            text = snapshot.content
            await onPartial(text)
        }
        try Task.checkCancellation()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        if AskRefusal.looksLikeRefusal(trimmed) { return .refused }
        return .text(trimmed)
    }

    @available(macOS 26.0, iOS 26.0, *)
    private static func local(section: AskSection, question: String) async throws -> String {
        // N14: text only, the open guardrail level. Structured output stays blocked for intimate content.
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        let session = LanguageModelSession(model: model, instructions: AskPrompt.instructions())
        let response = try await session.respond(to: AskPrompt.request(section: section, question: question))
        return response.content
    }

    @available(macOS 27.0, iOS 27.0, *)
    private static func cloud(section: AskSection, question: String) async throws -> String {
        let session = LanguageModelSession(model: PrivateCloudComputeLanguageModel(),
                                          instructions: AskPrompt.instructions())
        let response = try await session.respond(to: AskPrompt.request(section: section, question: question))
        return response.content
    }
    #endif

    /// For the lab and the settings: whether Apple's larger model is reachable here. It needs an entitlement and
    /// stays behind N13; this never changes the room rules.
    static func cloudAvailability() -> String {
        #if canImport(FoundationModels)
        if #available(macOS 27.0, iOS 27.0, *) {
            return PrivateCloudComputeLanguageModel().isAvailable ? "verfuegbar" : "nicht-verfuegbar"
        }
        #endif
        return "system-zu-alt"
    }

    static func classify(_ text: String) -> AskModelRead {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .nothing }
        if AskRefusal.looksLikeRefusal(trimmed) { return .refused(nil) }
        let points = AskText.points(from: trimmed)
        return points.isEmpty ? .nothing : .points(points)
    }
}
