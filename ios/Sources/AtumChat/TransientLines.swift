import Foundation

/// The client side of `atum.agent-turns/1.4` §3 (A7): a working line — the
/// agent's `io.atum.progress` notice — lives only while its turn works. A
/// client hides it once the turn has ended, even before the publisher's
/// redaction lands, so old history never shows "Đã chờ máy Mac của bạn."
///
/// This is the phone port of desktop's `shared/matrix-transient-lines.ts`:
/// pure, dependency-free, and the same rules. The app layer only renders what
/// this returns.
public enum TransientLines {
    private struct SenderThread: Hashable {
        let sender: String
        let root: String?
    }

    private struct ReplySource: Hashable {
        let lane: SenderThread
        let eventID: String
    }
    /// The fixed "waiting/waited for your Mac" status lines older builds
    /// posted as ordinary notices (no marker). They are working text, so they
    /// are transient too.
    public static let retiredWaitLines: Set<String> = [
        "Waiting for your Mac.", "Đang chờ máy Mac của bạn.", "Macを待っています。", "正在等待你的 Mac。",
        "Waited for your Mac.", "Đã chờ máy Mac của bạn.", "Macを待ちました。", "已等待你的 Mac。",
        // Desktop `shared/matrix-status-line-copy.ts` (`waiting`, `waited`):
        // matched as retired working text, never shown by this rule.
        "Waiting for you on your Mac.", "Waited for you on your Mac.",
        "Đang chờ bạn trả lời trên máy Mac.", "Đã chờ bạn trả lời trên máy Mac.",
        "Macでの応答を待っています。", "Macでの応答を待ちました。",
        "正在等待你在 Mac 上回复。", "已等待你在 Mac 上回复。",
        "正在等待你在 Mac 上回覆。", "已等待你在 Mac 上回覆。"
    ]

    /// A progress line, or one of the retired fixed wait lines, sent by an
    /// agent.
    public static func isTransientLine(_ item: ChatItem, agents: Set<String>) -> Bool {
        guard !item.isOwn, agents.contains(item.sender), item.kind == .notice, !item.isRedacted else {
            return false
        }
        return item.isProgressLine || retiredWaitLines.contains(item.body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Keep abandoned cron notices for at most three quiet heartbeats,
    /// matching the desktop company-progress display timeout.
    static func scheduleExpiry(_ item: ChatItem) -> Date? {
        guard let progress = item.progress, progress.isScheduled else { return nil }
        return (progress.scheduledRevisedAt ?? item.timestamp).addingTimeInterval(540.001)
    }

    /// What the chat shows of `items`, in timeline order:
    /// - an agent's redacted message shows nothing, not a "deleted" tombstone
    ///   (the agent removes only its own working lines and a duplicated
    ///   interim remark); nor does a line its own sender removed with the
    ///   reason `Turn ended`, even from a sender this chat does not list as
    ///   an agent (desktop #42). Other redactions keep their placeholder;
    /// - an agent's working line is hidden once its turn has ended: its marker
    ///   says `settled`, or the same agent posted a later message that is
    ///   neither a working line nor an interim remark (the answer, an outcome
    ///   notice). A line that is still the newest thing the agent said stays.
    public static func visibleItems(_ items: [ChatItem], agents: Set<String>, now: Date? = nil,
                                    settledSchedules: Set<ChatScheduleExecution> = []) -> [ChatItem] {
        if agents.isEmpty {
            var visible = items
            visible.removeAll { item in
                item.kind.isEventContent && item.kind != .roomState && !item.isOwn
                    && item.isRedacted && item.redactedAsEndedTurn
            }
            return visible
        }
        var ended = Set<SenderThread>()
        var closedSources = Set<ReplySource>()
        var nextAnswer = [ReplySource: String]()
        var kept: [ChatItem] = []
        kept.reserveCapacity(items.count)
        for item in items.reversed() {
            guard item.kind.isEventContent, item.kind != .roomState else {
                kept.append(item)
                continue
            }
            if item.isRedacted && item.redactedAsEndedTurn && !item.isOwn { continue }
            if item.isOwn || !agents.contains(item.sender) {
                kept.append(item)
                continue
            }
            if item.isRedacted {
                continue
            }
            let lane = SenderThread(sender: item.sender, root: item.threadRoot)
            let source = (item.companyTurn?.trigger ?? item.replyTo).flatMap {
                $0.hasPrefix("$") ? ReplySource(lane: lane, eventID: $0) : nil
            }
            if isTransientLine(item, agents: agents) {
                if let execution = item.progress?.schedule, settledSchedules.contains(execution) { continue }
                if let now, let expiry = scheduleExpiry(item), now >= expiry { continue }
                // Exact company and cron progress lines settle independently
                // of ordinary messages, including another execution's result.
                let exact = item.companyTurn != nil || item.progress?.schedule != nil
                if item.progress?.phase == .settled
                    || (!exact && (ended.contains(lane) || source.map(closedSources.contains) == true)) {
                    continue
                }
            } else if !isPending(item) && !isFailed(item) && !isUndecryptable(item) {
                if item.kind == .message, let source, !item.body.isEmpty {
                    // A publisher may redact a repeated remark after the
                    // answer arrives. Suppress the duplicate immediately if
                    // the next answer explicitly names the same source.
                    // Unlinked narration uses the publisher's redaction.
                    if item.interim {
                        if nextAnswer[source] == item.body { continue }
                    } else {
                        nextAnswer[source] = item.body
                    }
                }
                if let status = item.turnStatus {
                    if status.closesTurn, let source { closedSources.insert(source) }
                } else if !item.interim {
                    ended.insert(lane)
                }
            }
            kept.append(item)
        }
        return kept.reversed()
    }

    /// The one working line a chat shows under the typing bubble right now:
    /// the newest agent line that still lives. A line whose turn ended is
    /// already gone, so this is only what the turn is doing at this moment
    /// (or the fixed "waiting" line a legacy build posted).
    public static func workingLine(_ items: [ChatItem], agents: Set<String>,
                                   sender: String? = nil) -> ChatItem? {
        visibleItems(items, agents: agents).last { item in
            isTransientLine(item, agents: agents) && (sender == nil || item.sender == sender)
        }
    }

    private static func isPending(_ item: ChatItem) -> Bool {
        if case .sending = item.delivery { return true }
        return false
    }

    private static func isFailed(_ item: ChatItem) -> Bool {
        if case .failed = item.delivery { return true }
        return false
    }

    private static func isUndecryptable(_ item: ChatItem) -> Bool {
        switch item.kind {
        case .placeholder(.undecryptable), .placeholder(.undecryptableOldHistory): true
        default: false
        }
    }
}
