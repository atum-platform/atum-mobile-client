@testable import AtumChat
@testable import AtumDesign
import XCTest

/// Every voice-note word the phone draws comes from the pinned desktop export
/// (wave 4p, `src.matrix.voice-note.copy.copies.*`), in every locale.
final class VoiceNoteCopyTests: XCTestCase {
    func testEveryVoiceNoteKeyResolvesInEveryLocale() throws {
        let copy = try AtumCopy()
        for word in VoiceNotePresentation.Copy.allCases {
            XCTAssertTrue(copy.contains(word.key), word.key)
            for locale in copy.locales {
                let arguments: [AtumCopy.Argument] = word == .transcribeWith ? [.text("Groq")] : []
                XCTAssertFalse(try copy.text(word.key, locale: locale, arguments: arguments).isEmpty, word.key)
            }
        }
        XCTAssertEqual(copy.parameterKinds(VoiceNotePresentation.Copy.transcribeWith.key), ["string"])
        XCTAssertEqual(try copy.text(VoiceNotePresentation.Copy.microphoneDeniedPhone.key, locale: "en"),
                       "Allow microphone access in Settings, then try again.")
        XCTAssertEqual(try copy.text(VoiceNotePresentation.Copy.transcribeWith.key, locale: "en",
                                     arguments: [.text("Groq")]), "Transcribe with Groq?")
    }

    /// Wave 4r (desktop `c0db677f`): `copies.notNow` and the provider names
    /// are the export's, desktop's English in every locale.
    func testNotNowAndProviderNamesAreDesktopsInEveryLocale() throws {
        let copy = try AtumCopy()
        let names: [VoiceNoteProvider: String] = [
            .deepinfra: "DeepInfra", .elevenlabs: "ElevenLabs", .groq: "Groq", .local: "Local speech model",
            .mistral: "Mistral", .nous: "External speech provider", .openai: "OpenAI", .openrouter: "OpenRouter",
            .xai: "xAI",
        ]
        XCTAssertEqual(Set(names.keys), Set(VoiceNoteProvider.allCases))
        for locale in copy.locales {
            XCTAssertEqual(try copy.text(VoiceNotePresentation.Copy.notNow.key, locale: locale), "Not now", locale)
            for (provider, name) in names {
                // REQ-CAPTURE-DELIVERY-01: a provider the pin does not carry
                // yet draws its pending name; once the export carries the key,
                // the exported name must agree with it.
                guard copy.contains(provider.displayNameKey) else {
                    XCTAssertEqual(provider.pendingDisplayName, name, "\(locale) \(provider) has no name to draw")
                    continue
                }
                XCTAssertEqual(try copy.text(provider.displayNameKey, locale: locale,
                                             arguments: [.text(provider.rawValue)]), name, "\(locale) \(provider)")
            }
        }
        // Every provider the pin already names keeps drawing the export's word.
        for provider in VoiceNoteProvider.allCases where provider.pendingDisplayName == nil {
            XCTAssertTrue(copy.contains(provider.displayNameKey), "\(provider)")
        }
        XCTAssertEqual(try copy.text(VoiceNotePresentation.Copy.transcribeWith.key, locale: "en",
                                     arguments: [.text(try XCTUnwrap(VoiceNoteProvider.openrouter.pendingDisplayName))]),
                       "Transcribe with OpenRouter?")
        // The choice argument must be the one the key was exported for.
        XCTAssertThrowsError(try copy.text(VoiceNoteProvider.groq.displayNameKey, locale: "en",
                                           arguments: [.text("openai")]))
    }
}
