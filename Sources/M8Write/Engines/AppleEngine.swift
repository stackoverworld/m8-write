import Foundation
import FoundationModels
import M8WriteCore
import NaturalLanguage

nonisolated struct AppleEngine: WritingEngine {
    static var status: EngineStatus {
        switch SystemLanguageModel.default.availability {
        case .available: .ready
        case .unavailable(.appleIntelligenceNotEnabled): .needsSetup("Turn on Apple Intelligence in System Settings.")
        case .unavailable(.modelNotReady): .needsSetup("macOS is still preparing the model. Try again later.")
        case .unavailable(.deviceNotEligible): .unavailable("This Mac does not support Apple Intelligence.")
        case .unavailable: .unavailable("Apple Intelligence is not available.")
        }
    }

    /// Changes with macOS, so M8 Write asks instead of keeping a list.
    static var languages: String {
        let names = SystemLanguageModel.default.supportedLanguages.compactMap { $0.languageCode?.identifier }
            .compactMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) }
        return Set(names).sorted().formatted(.list(type: .and).locale(Locale(identifier: "en")))
    }

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    if let note = Self.status.note { throw EngineError(note) }
                    // The stricter default guardrails refuse to edit ordinary text that mentions sensitive topics.
                    let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
                    try Self.checkLanguage(of: request.user, model: model)
                    let session = LanguageModelSession(model: model, instructions: request.system)
                    let options = GenerationOptions(temperature: 0.2)
                    for try await part in session.streamResponse(to: request.user, options: options) {
                        continuation.yield(part.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func checkLanguage(of text: String, model: SystemLanguageModel) throws {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence > 0.8 else { return }
        let locale = Locale(identifier: language.rawValue)
        guard !model.supportsLocale(locale) else { return }
        let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue) ?? language.rawValue
        throw EngineError("Apple Intelligence does not support \(name) yet. Pick another engine.")
    }
}
