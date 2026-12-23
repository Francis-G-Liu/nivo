import XCTest
@testable import NivoCore

/// Numbers that arrive as JSON: a value too big for an `Int`, or not a number at all, must answer
/// `nil` instead of trapping. A relay frame or a WebDriverAgent answer with an absurd field once
/// crashed the app.
final class JSONTests: XCTestCase {
    func testANumberTooBigForAnIntIsNotAnInt() {
        XCTAssertNil(JSON.number(1e300).int)
        XCTAssertNil(JSON.number(-1e300).int)
    }

    func testANumberThatIsNotFiniteIsNotAnInt() {
        XCTAssertNil(JSON.number(.infinity).int)
        XCTAssertNil(JSON.number(-.infinity).int)
        XCTAssertNil(JSON.number(.nan).int)
    }

    func testANumericStringTooBigForAnIntIsNotAnInt() throws {
        let value = try JSON.parse(#"{"n":"1e400","s":"99999999999999999999"}"#)
        XCTAssertNil(value["n"]?.int)
        XCTAssertNil(value["s"]?.int)
    }

    func testAnIntKeepsItsIntegerPart() throws {
        XCTAssertEqual(JSON.number(42.9).int, 42)
        XCTAssertEqual(JSON.number(-42.9).int, -42)
        XCTAssertEqual(try JSON.parse(#"{"n":7}"#)["n"]?.int, 7)
    }
}
