import AtumDesign
import Foundation
import XCTest

final class AtumCompiledCopyTests: XCTestCase {
    private struct Contract: Decodable {
        struct Parameter: Decodable {
            let kind: String
            let values: [String]?
        }
        let parameters: [String: [Parameter]]
    }

    func testCompiledCopyPreservesEveryShippedKeyAndLocale() throws {
        let source = try AtumCopy()
        let directory = try XCTUnwrap(Bundle.main.url(forResource: "AtumCopyTables", withExtension: "bundle"))
        let data = try AtumDesign.data(for: "copy-contract.json")
        let contract = try JSONDecoder().decode(Contract.self, from: data)
        let numbers: [Int64] = [.min, -12_345, -2, -1, 0, 1, 2, 12_345, .max]
        for locale in source.locales.sorted() {
            let compiled = try AtumCopy(compiledTablesAt: directory, contractData: data,
                                        locales: source.locales, primaryLocale: locale)
            XCTAssertFalse(compiled.contains("unknown.test.key"))
            let otherLocale = locale == "en" ? "vi" : "en"
            for count: Int64 in [-1, 1, 12_345] {
                let key = "desktop.atum.agents.photoUploading"
                XCTAssertEqual(try compiled.text(key, locale: otherLocale, arguments: [.number(count)]),
                               try source.text(key, locale: otherLocale, arguments: [.number(count)]))
            }
            for (key, parameters) in contract.parameters {
                guard compiled.contains(key) else { return XCTFail("Missing compiled key \(key) in \(locale)") }
                var cases: [[AtumCopy.Argument]] = [[]]
                for parameter in parameters {
                    let values: [AtumCopy.Argument]
                    switch parameter.kind {
                    case "number": values = numbers.map(AtumCopy.Argument.number)
                    case "choice":
                        let choice = try XCTUnwrap(parameter.values?.first { key.hasSuffix("=" + $0) || key.contains("=" + $0 + ".") })
                        values = [.text(choice)]
                    default: values = [.text("Mẫu 👨‍👩‍👧 100%")]
                    }
                    cases = cases.flatMap { prefix in values.map { prefix + [$0] } }
                }
                for arguments in cases {
                    let expected = try source.text(key, locale: locale, arguments: arguments)
                    let actual = try compiled.text(key, locale: locale, arguments: arguments)
                    guard actual == expected else {
                        return XCTFail("Compiled copy differs for \(key), \(locale), \(arguments): \(actual) / \(expected)")
                    }
                }
            }
        }
    }
}
