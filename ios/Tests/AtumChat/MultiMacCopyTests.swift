import CryptoKit
import Foundation
import XCTest
@testable import AtumChat

/// The multi-Mac copy lock (EN and VI), byte for byte.
final class MultiMacCopyTests: XCTestCase {
    private func shipped() throws -> [String: [String: String]] {
        let url = try XCTUnwrap(AtumCopyTable.resourceBundle?.url(forResource: "MultiMacCopy", withExtension: "json"))
        return try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: url))
    }

    func testEveryStringIsTheLocksOwnBytes() throws {
        let table = try shipped()
        XCTAssertEqual(Set(table.keys), Set(MultiMacCopy.Key.allCases.map(\.rawValue)))
        XCTAssertEqual(table.count, 55)
        // The digest of the lock's 55 pairs: key, locale and text in key
        // order. A changed, normalized or invented byte changes it.
        var canonical = Data()
        for key in table.keys.sorted() {
            XCTAssertEqual(Set(table[key]!.keys), ["en", "vi"], key)
            for locale in ["en", "vi"] {
                canonical.append(Data("\(key)\u{1F}\(locale)\u{1F}\(table[key]![locale]!)\u{1E}".utf8))
            }
        }
        XCTAssertEqual(SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined(),
                       "0103cfcfa76deb813e19039c2a4950232d9a188664fd67ff25b62ea5c8007c7c")
    }

    func testEveryStringIsNFCAndResolvesFromTheTable() throws {
        let table = try shipped()
        for key in MultiMacCopy.Key.allCases {
            for locale in MultiMacCopy.locales {
                let value = try XCTUnwrap(table[key.rawValue]?[locale])
                XCTAssertEqual(Data(value.utf8), Data(value.precomposedStringWithCanonicalMapping.utf8), key.rawValue)
                XCTAssertEqual(MultiMacCopy.text(key, locale: locale), value)
            }
        }
        // A language the lock has no words in reads English, never a key.
        XCTAssertEqual(MultiMacCopy.text(.priorityAutomatic, locale: "ja"), "Automatic")
    }

    func testNoStringCarriesJargonOrAnIdentifier() throws {
        let banned = ["peer", "epoch", "assertion", "cookie", "token", "jwt", "webview", "cas", "revision", "uuid",
                      "device id", "relay", "failover", "endpoint", "tunnel", "enrollment", "daemon", "api",
                      "http", "server", "401", "403", "409", "503", "t3", "hermes", "matrix"]
        for (key, values) in try shipped() {
            for (locale, value) in values {
                let words = value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                let line = " " + words.joined(separator: " ") + " "
                for term in banned { XCTAssertFalse(line.contains(" \(term) "), "\(key).\(locale): \(term)") }
                XCTAssertFalse(value.contains("%"), "\(key).\(locale)")
            }
        }
    }

    func testPlaceholdersMatchAcrossLanguagesAndFillInOnePass() throws {
        for (key, values) in try shipped() {
            let used = ["{macName}", "{rank}"].filter { values["en"]!.contains($0) }
            XCTAssertEqual(used, ["{macName}", "{rank}"].filter { values["vi"]!.contains($0) }, key)
        }
        XCTAssertEqual(MultiMacCopy.text(.priorityDragHandleA11y, locale: "en", macName: "Studio Mac", rank: 2),
                       "Reorder Studio Mac, currently #2")
        XCTAssertEqual(MultiMacCopy.text(.servedOnMac, locale: "vi", macName: "Studio Mac"), "Trả lời trên Studio Mac")
        // A Mac named like a placeholder stays as named.
        XCTAssertEqual(MultiMacCopy.text(.priorityDragHandleA11y, locale: "en", macName: "{rank}", rank: 2),
                       "Reorder {rank}, currently #2")
    }

    func testMacNamesAreCleanedAndNeverAnIdentifier() {
        XCTAssertEqual(MacDisplayName.sanitized("  Studio\n Mac\u{202E} "), "Studio Mac")
        XCTAssertEqual(MacDisplayName.sanitized("Máy của Lan"), "Máy của Lan")
        for bad in [nil, "", " \n", "@owner:atum.test", "11111111-1111-4111-8111-111111111111",
                    "Mac 11111111-1111-4111-8111-111111111111", String(repeating: "a", count: 65)] {
            XCTAssertNil(MacDisplayName.sanitized(bad), bad ?? "nil")
        }
    }
}
