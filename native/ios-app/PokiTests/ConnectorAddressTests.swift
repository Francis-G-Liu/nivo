import XCTest
@testable import Poki

/// A connector's address: https anywhere, http only on the owner's own network, and no credentials
/// kept in the URL. The editor and the client apply the same rule.
final class ConnectorAddressTests: XCTestCase {
    func testHTTPSIsSavedAnywhere() {
        XCTAssertEqual(ConnectorAddress.url(" https://mcp.example.com/mcp ")?.absoluteString, "https://mcp.example.com/mcp")
        XCTAssertEqual(ConnectorAddress.url("https://mcp.example.com/mcp?key=1")?.absoluteString, "https://mcp.example.com/mcp?key=1")
    }

    func testUserInfoAndFragmentAreDropped() {
        XCTAssertEqual(ConnectorAddress.url("https://sam:secret@mcp.example.com/mcp#part")?.absoluteString,
                       "https://mcp.example.com/mcp")
        XCTAssertNil(ConnectorAddress.url("https://sam:secret@mcp.example.com/mcp")?.user)
        XCTAssertNil(ConnectorAddress.url("https://sam:secret@mcp.example.com/mcp")?.fragment)
    }

    func testHTTPIsForTheOwnersNetworkOnly() {
        XCTAssertNil(ConnectorAddress.url("http://mcp.example.com/mcp"))
        XCTAssertNotNil(ConnectorAddress.url("http://localhost:3000/mcp"))
        XCTAssertNotNil(ConnectorAddress.url("http://127.0.0.1:3000/mcp"))
        XCTAssertNotNil(ConnectorAddress.url("http://192.168.1.10:8080/mcp"))
        XCTAssertNotNil(ConnectorAddress.url("http://10.0.0.2/mcp"))
        XCTAssertNotNil(ConnectorAddress.url("http://172.20.0.2/mcp"))
        XCTAssertNotNil(ConnectorAddress.url("http://printer.local/mcp"))
        XCTAssertNotNil(ConnectorAddress.url("http://mac-mini/mcp"))
        XCTAssertNil(ConnectorAddress.url("http://172.32.0.2/mcp"))
        XCTAssertNil(ConnectorAddress.url("http://8.8.8.8/mcp"))
        XCTAssertNil(ConnectorAddress.url("http://2001:db8::1/mcp"), "a public IPv6 address is not the owner's network")
    }

    func testOtherSchemesAreRefused() {
        XCTAssertNil(ConnectorAddress.url("ws://mcp.example.com/mcp"))
        XCTAssertNil(ConnectorAddress.url("ftp://mcp.example.com/mcp"))
        XCTAssertNil(ConnectorAddress.url("mcp.example.com/mcp"))
        XCTAssertNil(ConnectorAddress.url(""))
    }

    func testSavedAddressesFollowTheSameRule() {
        XCTAssertTrue(ConnectorAddress.isAllowed(URL(string: "https://mcp.example.com/mcp")!))
        XCTAssertTrue(ConnectorAddress.isAllowed(URL(string: "http://192.168.1.10/mcp")!))
        XCTAssertFalse(ConnectorAddress.isAllowed(URL(string: "http://mcp.example.com/mcp")!))
        XCTAssertFalse(ConnectorAddress.isAllowed(URL(string: "ftp://mcp.example.com/mcp")!))
        XCTAssertFalse(ConnectorAddress.isAllowed(URL(string: "mcp.example.com/mcp")!))
    }

    func testLocalAddresses() {
        XCTAssertTrue(ConnectorAddress.isLocal("localhost"))
        XCTAssertTrue(ConnectorAddress.isLocal("mac-mini.local"))
        XCTAssertTrue(ConnectorAddress.isLocal("mac-mini"))
        XCTAssertTrue(ConnectorAddress.isLocal("127.0.0.1"))
        XCTAssertTrue(ConnectorAddress.isLocal("10.1.2.3"))
        XCTAssertTrue(ConnectorAddress.isLocal("172.16.0.1"))
        XCTAssertTrue(ConnectorAddress.isLocal("172.31.255.254"))
        XCTAssertTrue(ConnectorAddress.isLocal("192.168.0.1"))
        XCTAssertTrue(ConnectorAddress.isLocal("169.254.1.1"))
        XCTAssertTrue(ConnectorAddress.isLocal("::1"))
        XCTAssertTrue(ConnectorAddress.isLocal("[::1]"))
        XCTAssertTrue(ConnectorAddress.isLocal("fd12:3456::1"))
        XCTAssertTrue(ConnectorAddress.isLocal("fe80::1"))
        XCTAssertFalse(ConnectorAddress.isLocal("172.32.0.1"))
        XCTAssertFalse(ConnectorAddress.isLocal("8.8.8.8"))
        XCTAssertFalse(ConnectorAddress.isLocal("2001:db8::1"))
        XCTAssertFalse(ConnectorAddress.isLocal("mcp.example.com"))
    }
}
