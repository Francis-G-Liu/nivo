import XCTest
@testable import Nivo

final class WebSearchTests: XCTestCase {
    private let page = """
    <html><body><table>
    <tr><td>&nbsp;</td><td>
      <a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fone%3Fa%3D1" class='result-link'>First &amp; Best</a>
    </td></tr>
    <tr><td>&nbsp;</td><td class='result-snippet'>
      A <b>bold</b> summary&#x27;s text.
    </td></tr>
    <tr><td>&nbsp;</td><td>
      <a rel="nofollow" href="https://example.org/two" class='result-link'>Second result</a>
    </td></tr>
    <tr><td>&nbsp;</td><td class='result-snippet'>Another summary &amp;lt;kept&amp;gt;.</td></tr>
    <tr><td>&nbsp;</td><td>
      <a href="https://duckduckgo.com/y.js?ad_provider=x" class='result-link'>An advertisement</a>
    </td></tr>
    <tr><td>&nbsp;</td><td class='result-snippet'>Not a result.</td></tr>
    </table></body></html>
    """

    func testReadsTitlesAddressesAndSnippetsInPageOrder() {
        let results = WebSearch.parse(page)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].title, "First & Best")
        XCTAssertEqual(results[0].url, "https://example.com/one?a=1", "a DuckDuckGo redirect is unwrapped")
        XCTAssertEqual(results[0].snippet, "A bold summary's text.")
        XCTAssertEqual(results[1].title, "Second result")
        XCTAssertEqual(results[1].url, "https://example.org/two")
        XCTAssertEqual(results[1].snippet, "Another summary &lt;kept&gt;.", "an escaped entity is decoded once")
    }

    func testOnlyWebAddressesAreResults() {
        XCTAssertEqual(WebSearch.target(for: "https://example.com/a?b=1"), "https://example.com/a?b=1")
        XCTAssertEqual(WebSearch.target(for: "http://example.com/plain"), "http://example.com/plain")
        XCTAssertNil(WebSearch.target(for: "javascript:alert(1)"))
        XCTAssertNil(WebSearch.target(for: "mailto:sam@example.com"))
        XCTAssertNil(WebSearch.target(for: "https://duckduckgo.com/y.js?ad_provider=x"), "an advertisement link stays on DuckDuckGo")
    }

    func testEntitiesAndSpacingAreReadable() {
        XCTAssertEqual(WebSearch.decodeEntities("a &amp; b &#39;c&#39; &#x27;d&#x27; &#8230;"), "a & b 'c' 'd' …")
        XCTAssertEqual(WebSearch.decodeEntities("&amp;lt;tag&amp;gt;"), "&lt;tag&gt;", "no double decoding")
        XCTAssertEqual(WebSearch.flat("<b>One</b>\n\t <i>two</i>  &amp; three"), "One two & three")
    }

    func testTheQueryIsCarriedExactly() throws {
        let url = try XCTUnwrap(WebSearch.address(for: "swift ui & more"))
        XCTAssertEqual(url.host, "lite.duckduckgo.com")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        XCTAssertEqual(query, "swift ui & more")
    }
}
