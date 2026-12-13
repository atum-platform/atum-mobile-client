@testable import AtumChat
import CryptoKit
import Foundation
import XCTest

/// REQ-CAPTURE-DELIVERY-01: the assistant profile advertised
/// `io.atum.voice_transcription_provider = "openrouter"`, which the phone
/// decoded to nil, so every capture stayed "Not sent yet · will try again".
/// `openrouter` is now a provider of its own: it never borrows another
/// provider's grant, and an unfamiliar provider stays unavailable.
final class VoiceNoteProviderConsentTests: XCTestCase {
    private let assistant = "@raymond:test"

    func testOpenRouterDecodesAndUnfamiliarProvidersStayNil() throws {
        XCTAssertEqual(VoiceNoteProvider(rawValue: "openrouter"), .openrouter)
        for raw in ["OpenRouter", "open_router", "openrouter ", "", "whisper", "future-provider", "local2"] {
            XCTAssertNil(VoiceNoteProvider(rawValue: raw), raw)
        }
        let decoded = try JSONDecoder().decode([VoiceNoteProvider].self, from: Data(#"["openrouter","local"]"#.utf8))
        XCTAssertEqual(decoded, [.openrouter, .local])
        XCTAssertThrowsError(try JSONDecoder().decode(VoiceNoteProvider.self, from: Data(#""future""#.utf8)))
    }

    func testOpenRouterDisplayKeyAndPendingName() {
        XCTAssertEqual(VoiceNoteProvider.openrouter.displayNameKey,
                       "src.matrix.voice-note.copy.copies.transcriptionProvider.provider=openrouter")
        XCTAssertEqual(VoiceNoteProvider.openrouter.pendingDisplayName, "OpenRouter")
        for provider in VoiceNoteProvider.allCases where provider != .openrouter {
            XCTAssertNil(provider.pendingDisplayName, "\(provider) is already in the pinned export")
        }
    }

    /// Same SHA-256 input as desktop's `JSON.stringify([assistantID, provider])`.
    func testOpenRouterGrantKeyIsItsOwnDesktopDigest() throws {
        let type = try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .openrouter)
        let input = #"["@raymond:test","openrouter"]"#
        let digest = SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(type, VoiceNoteFormat.consentPrefix + digest)
        for other in VoiceNoteProvider.allCases where other != .openrouter {
            XCTAssertNotEqual(try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: other), type)
        }
        XCTAssertNotEqual(try VoiceNoteTranscription.accountDataType(assistantID: "@other:test", provider: .openrouter),
                          type)
    }

    @MainActor
    func testExistingLocalOrOpenAIGrantNeverAuthorizesOpenRouter() async throws {
        var grants = [
            try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .local): VoiceNoteTranscription.grantJSON,
            try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .openai): VoiceNoteTranscription.grantJSON,
            try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .groq): VoiceNoteTranscription.grantJSON,
        ]
        let before = grants
        var writes: [String] = []
        let decision = try await VoiceNoteTranscription.decide(
            assistantID: assistant, currentProvider: .openrouter, confirmed: nil,
            read: { grants[$0] }, writeGrant: { writes.append($0); grants[$0] = VoiceNoteTranscription.grantJSON }
        )
        XCTAssertEqual(decision, .required(.openrouter))
        XCTAssertEqual(writes, [])
        XCTAssertEqual(grants, before)
    }

    @MainActor
    func testOnlyAnExplicitOpenRouterConfirmationWritesTheOpenRouterGrant() async throws {
        var grants: [String: String] = [
            try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .local): VoiceNoteTranscription.grantJSON,
        ]
        var reads: [String] = []
        var writes: [String] = []
        func decide(_ current: VoiceNoteProvider?, _ confirmed: VoiceNoteProvider?) async throws -> VoiceNoteTranscription.Decision {
            try await VoiceNoteTranscription.decide(
                assistantID: assistant, currentProvider: current, confirmed: confirmed,
                read: { reads.append($0); return grants[$0] },
                writeGrant: { writes.append($0); grants[$0] = VoiceNoteTranscription.grantJSON }
            )
        }
        let openRouter = try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .openrouter)

        // A confirmation of a provider the server no longer advertises fails closed.
        let mismatched = try await decide(.openrouter, .openai)
        XCTAssertEqual(mismatched, .required(.openrouter))
        XCTAssertEqual(writes, [])
        XCTAssertEqual(reads, [])

        // An unfamiliar provider is unavailable before any read or write.
        let unknown = try await decide(nil, nil)
        XCTAssertEqual(unknown, .unavailable)
        let unknownConfirmed = try await decide(nil, .openrouter)
        XCTAssertEqual(unknownConfirmed, .unavailable)
        XCTAssertEqual(reads, [])
        XCTAssertEqual(writes, [])

        // The deliberate confirmation writes exactly the openrouter grant.
        let confirmed = try await decide(.openrouter, .openrouter)
        XCTAssertEqual(confirmed, .allowed(.openrouter))
        XCTAssertEqual(writes, [openRouter])
        XCTAssertEqual(grants[openRouter], #"{"allowed":true}"#)

        // Later checks read that grant; nothing else is written.
        let later = try await decide(.openrouter, nil)
        XCTAssertEqual(later, .allowed(.openrouter))
        XCTAssertEqual(reads, [openRouter])
        XCTAssertEqual(writes, [openRouter])

        // A provider switch after the grant needs its own confirmation again.
        let switched = try await decide(.openai, nil)
        XCTAssertEqual(switched, .required(.openai))
        XCTAssertEqual(writes, [openRouter])
    }
}
