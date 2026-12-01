import CryptoKit
import Foundation

public enum VoiceNoteTranscription {
    public enum Decision: Equatable, Sendable {
        case unavailable
        case required(VoiceNoteProvider)
        case allowed(VoiceNoteProvider)
    }

    public static let grantJSON = #"{"allowed":true}"#

    /// Same per-assistant/provider SHA-256 input as desktop's JSON.stringify.
    public static func accountDataType(assistantID: String, provider: VoiceNoteProvider) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let target = try encoder.encode([assistantID, provider.rawValue])
        let digest = SHA256.hash(data: target).map { String(format: "%02x", $0) }.joined()
        return VoiceNoteFormat.consentPrefix + digest
    }

    public static func hasGrant(_ content: String?) -> Bool {
        struct Grant: Decodable { let allowed: Bool }
        guard let content else { return false }
        return (try? JSONDecoder().decode(Grant.self, from: Data(content.utf8)))?.allowed == true
    }

    @MainActor
    public static func decide(
        assistantID: String,
        currentProvider: VoiceNoteProvider?,
        confirmed: VoiceNoteProvider?,
        read: (String) async throws -> String?,
        writeGrant: (String) async throws -> Void
    ) async throws -> Decision {
        guard let currentProvider else { return .unavailable }
        if let confirmed, confirmed != currentProvider { return .required(currentProvider) }
        let type = try accountDataType(assistantID: assistantID, provider: currentProvider)
        if confirmed != nil {
            try await writeGrant(type)
        } else if !hasGrant(try await read(type)) {
            return .required(currentProvider)
        }
        return .allowed(currentProvider)
    }
}
