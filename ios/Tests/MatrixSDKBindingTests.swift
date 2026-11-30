import Foundation
import XCTest
@testable import AtumNativeAPI

final class MatrixSDKBindingTests: XCTestCase {
    private let verified = #"{"issuer":"https://mas.example/","subject":"fixture-person-one","clientId":"fixture-ios-matrix","deviceId":"FIXTUREDEVICE","expiresAt":1900000120,"notBefore":1899999990,"scopeFamily":"matrix"}"#

    func testSuccessResponseAllowsAdditiveFieldsAndRequiresBindingFacts() throws {
        let proof = try MatrixSDKBinding.decode(Data(verified.utf8))
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        XCTAssertEqual(try proof.expiry(issuer: "https://mas.example/", subject: "fixture-person-one",
                                       clientID: "fixture-ios-matrix", deviceID: "FIXTUREDEVICE", now: now),
                       Date(timeIntervalSince1970: 1_900_000_120))
        let additive = verified.replacingOccurrences(of: "}", with: #","future":{"subject":"elsewhere"}}"#)
        XCTAssertEqual(try MatrixSDKBinding.decode(Data(additive.utf8)).subject, proof.subject)
        for invalid in [
            verified.replacingOccurrences(of: "}", with: #","subject":"fixture-person-one"}"#),
            verified.replacingOccurrences(of: "}", with: #","\u0073ubject":"fixture-person-one"}"#),
            verified.replacingOccurrences(of: "1900000120", with: "1900000120.0"),
            verified.replacingOccurrences(of: "1900000120", with: "true"),
            verified.replacingOccurrences(of: "1900000120", with: "1899999990"),
            verified.replacingOccurrences(of: #""scopeFamily":"matrix""#, with: #""scopeFamily":"openid""#),
            verified.replacingOccurrences(of: #","scopeFamily":"matrix""#, with: "")
        ] {
            XCTAssertThrowsError(try MatrixSDKBinding.decode(Data(invalid.utf8))) {
                XCTAssertEqual($0 as? MatrixSDKBindingFailure, .malformed)
            }
        }
    }

    func testRefusalResponseAllowsAdditiveFieldsAndRequiresMatchingError() {
        for status in [400, 401, 403, 404, 503] {
            XCTAssertEqual(MatrixSDKBinding.refusal(status: status, body: Data(#"{"error":"matrix_\#(status)"}"#.utf8)),
                           .refused(status))
        }
        XCTAssertEqual(MatrixSDKBinding.refusal(status: 404, body: Data(#"{"error":"matrix_404","extra":0}"#.utf8)),
                       .refused(404))
        for invalid in [#"{"error":"matrix_401"}"#,
                        #"{"error":"matrix_404","error":"matrix_404"}"#, #"{"error":404}"#] {
            XCTAssertEqual(MatrixSDKBinding.refusal(status: 404, body: Data(invalid.utf8)), .malformed)
        }
    }
}
