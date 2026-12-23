import Foundation

/// Where a feed build is, for the line under the page header.
enum FeedStage: Equatable, Sendable {
    case interests
    case searching(done: Int, total: Int)
    case reading(done: Int, total: Int)
    /// The model is searching and reading for itself because the build's own reading fell short.
    case gathering
    case writing
    case pictures
}

/// Why a build stopped, in words the reader can act on. The provider's own error text is never shown.
enum FeedProblem: Error, Equatable, Sendable {
    case noModel
    case noSignals
    case cancelled
    case modelTimeout
    case model
    case interests
    case humanCheck
    case noResults
    /// Pages the search found but Nivo could not read: how many it did read, and how many it tried.
    case sources(read: Int, of: Int)
    case network
    case unverified

    /// Cancelling is not a failure: the saved feed stays, and no warning is shown.
    var isQuiet: Bool { self == .cancelled }
}

/// Feed UI words that are chosen in code rather than written in a view. Every key here is also in
/// `Localizable.xcstrings` in English, Simplified Chinese and Traditional Chinese.
@MainActor
enum FeedCopy {
    static func kind(_ kind: FeedSourceKind) -> String {
        switch kind {
        case .guide: AppLocalization.text("Guide")
        case .news: AppLocalization.text("News")
        case .blog: AppLocalization.text("Blog")
        case .docs: AppLocalization.text("Docs")
        case .review: AppLocalization.text("Review")
        case .report: AppLocalization.text("Report")
        case .analysis: AppLocalization.text("Analysis")
        case .tutorial: AppLocalization.text("Tutorial")
        case .article: AppLocalization.text("Article")
        }
    }

    static func stage(_ stage: FeedStage) -> String {
        switch stage {
        case .interests: AppLocalization.text("Reading your conversations")
        case .searching: AppLocalization.text("Searching the web")
        case .reading: AppLocalization.text("Reading sources")
        case .gathering: AppLocalization.text("Finding more sources")
        case .writing: AppLocalization.text("Writing your feed")
        case .pictures: AppLocalization.text("Adding pictures")
        }
    }

    static func problemTitle(_ problem: FeedProblem) -> String {
        switch problem {
        case .noModel: AppLocalization.text("No model set up")
        case .noSignals: AppLocalization.text("Not enough to go on yet")
        case .cancelled: AppLocalization.text("Stopped")
        case .modelTimeout: AppLocalization.text("The model took too long")
        case .model: AppLocalization.text("The model could not write your feed")
        case .interests: AppLocalization.text("Nivo could not work out your interests")
        case .humanCheck: AppLocalization.text("The search engine asked for a check")
        case .noResults: AppLocalization.text("Nothing to read was found")
        case .sources: AppLocalization.text("Not enough sources could be read")
        case .network: AppLocalization.text("The web could not be reached")
        case .unverified: AppLocalization.text("Nivo could not verify enough stories")
        }
    }

    static func problemMessage(_ problem: FeedProblem) -> String {
        switch problem {
        case .noModel: AppLocalization.text("Choose a model in Settings, then build your feed.")
        case .noSignals: AppLocalization.text("Chat a little or add an interest, then build your feed.")
        case .cancelled: AppLocalization.text("The build stopped. Your saved feed is still here.")
        case .modelTimeout: AppLocalization.text("Try again, or choose a faster model in Settings.")
        case .model: AppLocalization.text("Nothing new was saved. Try again.")
        case .interests: AppLocalization.text("Try again, or add interests yourself.")
        case .humanCheck: AppLocalization.text("Open Safari, finish the check there, then try again.")
        case .noResults: AppLocalization.text("Try again later, or add another interest.")
        case .sources(let read, let of):
            // The count says what actually happened: the search found pages, Nivo could not read
            // enough of them. Never claim the web was unreachable when it was the pages that failed.
            String(format: AppLocalization.text("%1$lld of %2$lld sources could be read."), read, of)
        case .network: AppLocalization.text("Check your connection and try again.")
        case .unverified: AppLocalization.text("Nothing new was saved. Try again.")
        }
    }

    /// A page's date as the reading card shows it, in the app's language and region.
    static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocalization.locale
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: date)
    }
}
