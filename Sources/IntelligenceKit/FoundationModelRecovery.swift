#if canImport(FoundationModels)
import FoundationModels

/// The system-model failures a summary can recover from.
///
/// A build linked against the macOS 27 SDK throws new error types on macOS 27
/// and never the `GenerationError` cases they replace, so callers match here.
@available(macOS 26.0, iOS 26.0, *)
enum FoundationModelRecovery: Equatable {
    case shrinkPrompt
    case retryWithoutSchema

    /// nil when the error must propagate, cancellation included.
    init?(_ error: any Error) {
        #if compiler(>=6.4)
        if #available(macOS 27.0, iOS 27.0, *) {
            if error is GeneratedContent.ParsingError {
                self = .retryWithoutSchema
                return
            }
            switch error as? LanguageModelError {
            case .contextSizeExceeded:
                self = .shrinkPrompt
                return
            case .unsupportedGenerationGuide:
                self = .retryWithoutSchema
                return
            default:
                break
            }
        }
        #endif
        switch error as? LanguageModelSession.GenerationError {
        case .exceededContextWindowSize:
            self = .shrinkPrompt
        case .decodingFailure, .unsupportedGuide:
            self = .retryWithoutSchema
        default:
            return nil
        }
    }
}
#endif
