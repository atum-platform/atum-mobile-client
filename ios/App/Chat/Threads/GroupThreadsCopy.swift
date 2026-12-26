import AtumChat
import AtumDesign
import AtumNativeAPI
import Foundation

/// The words of group threads and shared pins (chat parity S4/S5). Every
/// value is an exported desktop key in `ios/Vendor/AtumDesign/Localizable.xcstrings`.
@MainActor
struct GroupThreadsCopy {
    let design: LiveDesign

    private var threads: CompanyThreadsCopy { CompanyThreadsCopy(design: design) }
    private static let pinned = "src.matrix.mobile-copy.mobileScreensCopy.teamSpace.pinned."

    // MARK: Threads

    var thread: String { threads.thread }
    var threadsTitle: String { threads.threads }
    var follow: String { threads.follow }
    var unfollow: String { threads.unfollow }
    var unread: String { threads.unread }
    var noThreads: String { threads.noThreads }
    var threadUnavailable: String { threads.threadUnavailable }
    var threadOptions: String { threads.threadOptions }
    /// M2 thread composer: "Reply in thread".
    var replyInThread: String { design.text("src.matrix.thread-copy.copy.replyInThread") }
    /// "N replies", the exported plural.
    func replies(_ count: Int) -> String { threads.panelReplies(count) }
    var allThreads: String { design.text("src.matrix.thread-copy.copy.allThreads") }
    var loadMore: String { threads.loadMore }

    // MARK: Pins

    var pinnedMessages: String { design.text(Self.pinned + "pinnedMessages") }
    var noPinnedMessages: String { design.text(Self.pinned + "noPinnedMessages") }
    var pinnedMessageUnavailable: String { design.text(Self.pinned + "pinnedMessageUnavailable") }
    var unpinMessage: String { design.text(Self.pinned + "unpinMessage") }
    var showPinnedMessage: String { design.text(Self.pinned + "showPinnedMessage") }
    func pinnedCount(_ count: Int) -> String {
        design.text(Self.pinned + "pinnedMessageCount", arguments: [.number(Int64(count))])
    }

    // MARK: Shared

    var tryAgain: String { design.text("src.matrix.person-info-copy.copy.tryAgain") }
    var errorGeneric: String { design.text("src.matrix.chat-copy.copies.errorGeneric") }
    var dismiss: String { ChatCopy.text(design, .dismiss) }
}
