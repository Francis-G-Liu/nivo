import XCTest
@testable import Nivo

/// The feed's own words, chosen in code, in all three languages the app ships: the kinds and stages
/// the page shows, every failure's title and message, and the sample feed's copy.
@MainActor
final class FeedLocalizationTests: XCTestCase {
    private var original: String!

    override func setUp() async throws {
        original = AppLocalization.shared.preference
    }

    override func tearDown() async throws {
        AppLocalization.shared.preference = original
    }

    func testSourceKindsInSimplifiedAndTraditionalChinese() {
        let expected: [FeedSourceKind: (hans: String, hant: String)] = [
            .guide: ("指南", "指南"),
            .news: ("新闻", "新聞"),
            .blog: ("博客", "部落格"),
            .docs: ("文档", "文件"),
            .review: ("评测", "評測"),
            .report: ("报告", "報告"),
            .analysis: ("分析", "分析"),
            .tutorial: ("教程", "教學"),
            .article: ("文章", "文章"),
        ]
        AppLocalization.shared.preference = "zh-Hans"
        for kind in FeedSourceKind.allCases {
            XCTAssertEqual(FeedCopy.kind(kind), expected[kind]?.hans ?? "", "\(kind) in zh-Hans")
        }
        AppLocalization.shared.preference = "zh-Hant"
        for kind in FeedSourceKind.allCases {
            XCTAssertEqual(FeedCopy.kind(kind), expected[kind]?.hant ?? "", "\(kind) in zh-Hant")
        }
    }

    func testStagesInSimplifiedAndTraditionalChinese() {
        let stages: [(FeedStage, String, String)] = [
            (.interests, "正在阅读你的对话", "正在閱讀你的對話"),
            (.searching(done: 0, total: 3), "正在搜索网络", "正在搜尋網路"),
            (.reading(done: 0, total: 3), "正在阅读来源", "正在閱讀來源"),
            (.gathering, "正在寻找更多来源", "正在尋找更多來源"),
            (.writing, "正在撰写你的动态", "正在撰寫你的動態"),
            (.pictures, "正在添加配图", "正在新增配圖"),
        ]
        AppLocalization.shared.preference = "zh-Hans"
        for (stage, hans, _) in stages {
            XCTAssertEqual(FeedCopy.stage(stage), hans)
        }
        AppLocalization.shared.preference = "zh-Hant"
        for (stage, _, hant) in stages {
            XCTAssertEqual(FeedCopy.stage(stage), hant)
        }
    }

    func testEveryProblemHasAChineseTitleAndMessage() {
        let problems: [FeedProblem] = [.noModel, .noSignals, .cancelled, .modelTimeout, .model,
                                       .interests, .humanCheck, .noResults, .sources(read: 1, of: 3),
                                       .network, .unverified]
        for language in ["zh-Hans", "zh-Hant"] {
            AppLocalization.shared.preference = language
            for problem in problems {
                let title = FeedCopy.problemTitle(problem)
                let message = FeedCopy.problemMessage(problem)
                XCTAssertFalse(title.isEmpty, "\(problem) has no \(language) title")
                XCTAssertFalse(message.isEmpty, "\(problem) has no \(language) message")
                XCTAssertNotEqual(title, String(describing: problem),
                                  "\(problem) kept its code name as its \(language) title")
            }
        }
    }

    func testTheCoreWordsFollowTheGlossary() {
        AppLocalization.shared.preference = "zh-Hans"
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("Feed")), "动态")
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("Interests")), "兴趣")
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("Discuss")), "讨论")
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("Not Interested")), "不感兴趣")
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("No model set up")), "未设置模型")

        AppLocalization.shared.preference = "zh-Hant"
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("Feed")), "動態")
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("Interests")), "興趣")
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("Discuss")), "討論")
        XCTAssertEqual(AppLocalization.text(LocalizedStringResource("Not Interested")), "不感興趣")
    }

    func testTheSampleFeedIsWrittenInTheAppsLanguage() throws {
        AppLocalization.shared.preference = "zh-Hans"
        let hans = FeedSamples.build()
        XCTAssertEqual(hans.brief, "今日看点：智能体、独立应用、太空与习惯，都是你最近在留意的事。")
        let firstHans = try XCTUnwrap(hans.stories.first)
        XCTAssertEqual(firstHans.headline, "小智能体如何度过一个大周末")
        XCTAssertFalse(firstHans.summary.isEmpty)
        XCTAssertFalse(firstHans.leadText.isEmpty)

        AppLocalization.shared.preference = "zh-Hant"
        let hant = FeedSamples.build()
        XCTAssertEqual(hant.brief, "今日看點：智慧體、獨立應用、太空與習慣，都是你最近在留意的事。")
        let firstHant = try XCTUnwrap(hant.stories.first)
        XCTAssertEqual(firstHant.headline, "小智慧體如何度過一個大週末")
        XCTAssertNotEqual(firstHans.headline, firstHant.headline,
                          "the two Chinese languages show the same sample headline")
    }

    func testTheInterestPillHasItsPromptWords() {
        for language in ["zh-Hans", "zh-Hant"] {
            AppLocalization.shared.preference = language
            let text = AppLocalization.text(LocalizedStringResource("A feed shaped around what I care about…"))
            XCTAssertFalse(text.isEmpty)
            XCTAssertTrue(text.contains("动态") || text.contains("動態"),
                          "the interest prompt lost the word for the feed in \(language): \(text)")
        }
    }
}
