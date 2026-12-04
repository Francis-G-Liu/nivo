import AVFoundation
import XCTest
@testable import Nivo

final class SpokenVoiceTests: XCTestCase {
    func testSystemDefaultCardComesFirst() {
        let cards = SpokenVoiceCatalog.cards(language: "zh-Hans", defaultName: "系统默认",
                                             defaultDetail: "这部 iPhone 的默认声音",
                                             enhanced: "增强", premium: "高保真")
        XCTAssertEqual(cards.first?.id, "")
        XCTAssertEqual(cards.first?.name, "系统默认")
        XCTAssertEqual(cards.first?.detail, "这部 iPhone 的默认声音")
    }

    func testInstalledVoicesFollowWithTheirQuality() {
        let voices = AppleSpeechSynthesizer.voices(language: "zh-Hans")
        guard !voices.isEmpty else { return } // a simulator may have no Chinese voices installed
        let cards = SpokenVoiceCatalog.cards(language: "zh-Hans", defaultName: "系统默认",
                                             defaultDetail: "默认", enhanced: "增强", premium: "高保真")
        XCTAssertEqual(cards.count, 1 + voices.count)
        XCTAssertEqual(cards.dropFirst().map(\.id), voices.map(\.identifier))
        XCTAssertEqual(cards.dropFirst().map(\.name), voices.map(\.name))
        for (card, voice) in zip(cards.dropFirst(), voices) {
            XCTAssertEqual(card.detail, SpokenVoiceCatalog.detail(language: voice.language,
                                                                  quality: voice.quality,
                                                                  enhanced: "增强", premium: "高保真"))
        }
        // The default card's identifier is reserved: no installed voice may share it.
        XCTAssertFalse(voices.contains { $0.identifier.isEmpty })
    }

    func testQualityDetailFormatting() {
        XCTAssertEqual(SpokenVoiceCatalog.detail(language: "zh-CN", quality: .premium, enhanced: "增强", premium: "高保真"),
                       "zh-CN · 高保真")
        XCTAssertEqual(SpokenVoiceCatalog.detail(language: "zh-CN", quality: .enhanced, enhanced: "增强", premium: "高保真"),
                       "zh-CN · 增强")
        XCTAssertEqual(SpokenVoiceCatalog.detail(language: "zh-CN", quality: .default, enhanced: "增强", premium: "高保真"),
                       "zh-CN")
    }

    func testVoiceListIsSortedBestFirst() {
        let voices = AppleSpeechSynthesizer.voices(language: "zh-Hans")
        guard voices.count > 1 else { return }
        // Same language wins over a same-script variant; within a language, better quality first.
        let wanted = AppleSpeechSynthesizer.identifier(for: "zh-Hans")
        for (a, b) in zip(voices, voices.dropFirst()) {
            if (a.language == wanted) != (b.language == wanted) {
                XCTAssertTrue(a.language == wanted)
            } else if a.language == b.language && a.quality != b.quality {
                XCTAssertTrue(a.quality.rawValue > b.quality.rawValue)
            }
        }
    }
}
