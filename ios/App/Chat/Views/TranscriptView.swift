import AtumChat
import AtumNativeAPI
import Observation
import SwiftUI
import UIKit

/// Native UIKit `UICollectionView` transcript backed by `UICollectionViewDiffableDataSource`
/// and `UIHostingConfiguration` recycled cells (Element X iOS parity).
struct TranscriptView: View {
    let store: LiveConversationStore
    let chrome: ChatChrome
    var covered = false
    var search: ChatSearchSession? = nil
    var availability: ChatTranscriptAvailability = .automatic
    var appBotCatalog = AppBotCatalogPresentation.empty

    @Environment(\.self) private var environment
    @Environment(\.chatTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.chatFlatRuns) private var flatRuns
    @Environment(\.chatActions) private var actions

    @State private var rowRelay = ChatRowInteractionsRelay()
    @State private var appBotNoticeCache = AppBotNoticeProjectionCache()
    @State private var routedHighlightRowID: String?
    @State private var routeFocusFailed = 0
    @State private var mountedStore: ObjectIdentifier?
    @State private var nearTop = false
    @State private var followState = FollowState.following
    @State private var bridge = TranscriptBridge()

    var body: some View {
        let derived = store.transcript
        let rows = derived.contentRows
        let target = store.searchTargetEventID
        Group {
            if rows.isEmpty, mountedStore != ObjectIdentifier(store) {
                ZStack {
                    Color.clear
                        .accessibilityElement()
                        .accessibilityIdentifier(AccessibilityID.transcript)
                        .accessibilityValue(AccessibilityID.transcriptValue(followState))
                    if TranscriptColdOpen.waits(rows: rows, pagination: store.pagination, availability: availability) {
                        TranscriptColdLoadingMark()
                    }
                }
            } else {
                collectionHost(derived)
                    .overlay(alignment: .top) { loadingEarlierOverlay(derived.loadingEarlier && nearTop) }
                    .overlay {
                        if rows.isEmpty,
                           TranscriptColdOpen.waits(rows: rows, pagination: store.pagination, availability: availability) {
                            TranscriptColdLoadingMark()
                        }
                    }
            }
        }
        .task(id: target) { await focusRoutedMessage(target) }
        .onChange(of: store.timelineGeneration) { _, _ in releaseStaleRoutedPlacement() }
        .onChange(of: StoreRevisionKey(store, store.snapshotRevision)) { _, _ in snapshotChanged(to: store.snapshot) }
        .sensoryFeedback(.error, trigger: routeFocusFailed)
    }

    private func collectionHost(_ derived: TranscriptDerived) -> some View {
        let notices = appBotNoticeCache.displays(rows: derived.contentRows, catalog: appBotCatalog,
                                                 roomID: store.roomID, roomIsEncrypted: store.roomIsEncrypted)
        let inputs = TranscriptCollectionInputs(
            store: store, chrome: chrome, derived: derived, appBotNotices: notices,
            search: search, routedHighlightRowID: routedHighlightRowID,
            seenSlotRowID: derived.seenSlot(flat: flatRuns), covered: covered,
            scenePhase: scenePhase, dynamicTypeSize: dynamicTypeSize,
            environment: environment, rowRelay: rowRelay, openLink: actions.openLink,
            onFollowStateChanged: { state in DispatchQueue.main.async { if followState != state { followState = state } } },
            onFocusReleased: { DispatchQueue.main.async { routedHighlightRowID = nil } },
            onNearTopChanged: { near in DispatchQueue.main.async { if nearTop != near { nearTop = near } } }
        )
        // The outer reader and overlays stay between the bars. Measure only
        // the extra space the collection gets behind them, excluding the keyboard.
        return GeometryReader { viewport in
            GeometryReader { expanded in
                let frame = expanded.frame(in: .named("chat.viewport"))
                TranscriptCollectionRepresentable(
                    inputs: inputs, bridge: bridge,
                    barOverlap: UIEdgeInsets(top: max(0, -frame.minY), left: 0,
                                             bottom: max(0, frame.maxY - viewport.size.height), right: 0)
                )
                .id(ObjectIdentifier(store))
            }
            .ignoresSafeArea(.container, edges: .vertical)
        }
            .coordinateSpace(name: "chat.viewport")
            .onAppear {
                mountedStore = ObjectIdentifier(store)
                bridge.lastSnapshot = store.snapshot
                bridge.announcedLatestID = store.snapshot.rows.last(where: \.isLatest)?.id
                if let placement = bridge.routedPlacement { focusWhenMounted(placement.match) }
            }
            .onChange(of: search?.focus) { _, focus in
                store.searchTargetEventID = nil
                if let focus { bridge.controller?.focusRow(focus.rowID, animated: true, isRouted: false) }
                else { bridge.controller?.stopSearchPlacement() }
            }
            .onChange(of: store.scrollRequest) { _, req in bridge.controller?.applyFollowCommand(req.command) }
            .onChange(of: store.searchTargetEventID) { _, _ in bridge.controller?.updateBottomVisible() }
    }

    @ViewBuilder private func loadingEarlierOverlay(_ shows: Bool) -> some View {
        if shows {
            LoadingEarlierRow()
                .padding(.top, TranscriptRows.contentTopPadding + LoadingEarlierRow.topSpacing)
                .allowsHitTesting(false)
                #if DEBUG
                .onAppear { ChatBlipProbe.record("loading-indicator shown=true slot=overlay") }
                .onDisappear { ChatBlipProbe.record("loading-indicator shown=false slot=overlay") }
                #endif
        }
    }

    private var routedSearchSnapshot: Snapshot {
        let s = store.snapshot
        return s.generation == store.timelineGeneration ? s : .empty
    }

    private func releaseStaleRoutedPlacement() {
        guard let p = bridge.routedPlacement, !p.match.isCurrent(in: routedSearchSnapshot) else { return }
        stopRoutedPlacement()
    }

    private func focusRoutedMessage(_ eventID: String?) async {
        guard let eventID, !Task.isCancelled else { return }
        let answer = await ChatHistorySearch.find(
            eventID: eventID, snapshot: { store.snapshot }, timelineGeneration: { store.timelineGeneration },
            loadPage: { store.searchTargetEventID == eventID ? await store.loadOlderPageForSearch() : .failed },
            placeMatch: { try await placeRoutedMatch($0) }
        )
        guard answer.phase != .found, !Task.isCancelled, store.searchTargetEventID == eventID else { return }
        routeFocusFailed += 1
        store.searchTargetEventID = nil
        bridge.controller?.updateBottomVisible()
    }

    private func placeRoutedMatch(_ match: ChatHistorySearch.RoutedMatch) async throws -> Bool {
        guard !Task.isCancelled, store.searchTargetEventID == match.eventID,
              match.isCurrent(in: routedSearchSnapshot) else { return false }
        routedHighlightRowID = match.rowID
        defer { if bridge.routedPlacement?.match == match { stopRoutedPlacement() } }
        return try await ChatHistorySearch.waitForRoutedPlacement { completion in
            bridge.routedPlacement = (match, completion)
            focusWhenMounted(match)
        }
    }

    private func focusWhenMounted(_ match: ChatHistorySearch.RoutedMatch) {
        bridge.controller?.focusRow(match.rowID, animated: true, isRouted: true) {
            guard let current = bridge.routedPlacement, current.match == match,
                  store.searchTargetEventID == match.eventID, match.isCurrent(in: routedSearchSnapshot),
                  case .enqueued = current.completion.yield(()) else { return }
            bridge.routedPlacement = nil
            store.searchTargetEventID = nil
            current.completion.finish()
        }
    }

    private func stopRoutedPlacement() {
        let placement = bridge.routedPlacement
        bridge.routedPlacement = nil
        routedHighlightRowID = nil
        bridge.controller?.stopSearchPlacement()
        placement?.completion.finish()
    }

    private func snapshotChanged(to new: Snapshot) {
        releaseStaleRoutedPlacement()
        let old = bridge.lastSnapshot
        bridge.lastSnapshot = new
        #if DEBUG
        if store.pagination == .idle(hitTimelineStart: true),
           new.rows.contains(where: { $0.item.kind == .timelineStart }),
           !old.rows.contains(where: { $0.item.kind == .timelineStart }) {
            ProbeLog.markMemoryFootprint(label: "timeline.start")
        }
        #endif
        let latestID = new.rows.last(where: \.isLatest)?.id
        defer { bridge.announcedLatestID = latestID }
        guard voiceOver, store.follow.isFollowing, let theme, let previous = bridge.announcedLatestID,
              latestID != previous, Self.appendsAtEnd(new.change),
              let start = new.rows.firstIndex(where: { $0.id == previous }) else { return }
        for row in new.rows[(start + 1)...] where row.item.countsAsNewMessage {
            let text = theme.copy.text(.incomingAnnouncement,
                                       .text(ChatRowText.senderName(row, roomTitle: store.title, copy: theme.copy)),
                                       .text(ChatRowText.spokenBody(row, copy: theme.copy)))
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private static func appendsAtEnd(_ change: SnapshotChange) -> Bool {
        switch change {
        case .appendedAtEnd: true
        case let .mixed(appended, _): appended > 0
        case .reset, .prependedAtStart, .inPlace: false
        }
    }
}

// MARK: - Collection Bridge & Diff Helper

@MainActor private final class TranscriptBridge {
    weak var controller: TranscriptCollectionController?
    var lastSnapshot = Snapshot.empty
    var announcedLatestID: String?
    var routedPlacement: (match: ChatHistorySearch.RoutedMatch,
                          completion: AsyncThrowingStream<Void, Error>.Continuation)?
}

enum TranscriptRowDiff {
    static func reconfigureIDs<Value: Equatable>(
        previousIDs: [String], previousValues: [String: Value],
        nextIDs: [String], nextValues: [String: Value], environmentChanged: Bool
    ) -> [String] {
        let existing = Set(previousIDs)
        if environmentChanged { return nextIDs.filter { existing.contains($0) } }
        return nextIDs.filter { existing.contains($0) && previousValues[$0] != nextValues[$0] }
    }
}

private struct TranscriptRowModel: Equatable {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String
    let parsed: ParsedBody?
    let searchHighlight: ChatSearchHighlight?
    let isGrowing: Bool
    let isBotReplyActive: Bool
    let isRoutedHighlight: Bool
    let appBotNotice: AppBotNoticeDisplay?
    let seenSlotRowID: String?
}

private struct TranscriptEnvironmentStamp: Equatable {
    let direction: LayoutDirection
    let scale: CGFloat
    let designID: ObjectIdentifier?
    let atumID: ObjectIdentifier?
    let avatarSurface: AvatarSurface
    let thumbnailID: ObjectIdentifier?
    let actionsID: ObjectIdentifier?
    let canOpenThread: Bool
    let replyOpensThread: Bool
    let mediaPresenterID: ObjectIdentifier?
    let mediaNamespace: Namespace.ID?
    let botPresenterID: ObjectIdentifier?
    let look: ResolvedConversationLook?
    let colorScheme: ColorScheme
    let dynamicTypeSize: DynamicTypeSize
    let flatRuns: Bool
    let neutralPeerFace: Bool
    let reducesMotion: Bool
    let ownUserID: String
    let today: Date
    let locale: String
    let members: [String: ChatInfoMember]
    let roomFace: ChatFace?
    let pinContext: PinMenuContext?
    let forwardContext: ForwardMenuContext?
    let bubbleLook: ChatBubbleLook?
    let localMediaFiles: [String: URL]
    let mediaRetryGeneration: UInt64
    let appBot: AppBotPresentation?
    let companyBot: CompanyBotChatRows?
    let linkPreviewsID: ObjectIdentifier?
    let threads: [String: CompanyThread]?
    let threadRoot: String?
    let hasAgentScreenWatch: Bool
    let hasWorkConsentActions: Bool
    let companyWorkspaceTheme: CompanyWorkspaceThemeTokens?
    let colorSchemeContrast: ColorSchemeContrast
    let accessibilityReduceMotion: Bool
    let accessibilityVoiceOverEnabled: Bool
    let ownMacNames: [String: String]

    @MainActor init(_ env: EnvironmentValues) {
        direction = env.layoutDirection; scale = env.displayScale
        designID = env.chatTheme.map { ObjectIdentifier($0.design) }
        atumID = env.atum.map { ObjectIdentifier($0.design) }
        avatarSurface = env.atumAvatarSurface
        thumbnailID = env.chatLoadMatrixThumbnail.map(ObjectIdentifier.init)
        actionsID = env.messageActions.map(ObjectIdentifier.init)
        canOpenThread = env.messageActions?.openThread != nil
        replyOpensThread = env.messageActions?.replyOpensThread == true
        mediaPresenterID = env.chatMediaPresenter.map(ObjectIdentifier.init)
        mediaNamespace = env.chatMediaNamespace
        botPresenterID = env.appBotPresenter.map(ObjectIdentifier.init)
        look = env.chatLook
        colorScheme = env.colorScheme; dynamicTypeSize = env.dynamicTypeSize
        flatRuns = env.chatFlatRuns; neutralPeerFace = env.chatNeutralPeerFace
        reducesMotion = env.chatReducesMotion; ownUserID = env.chatOwnUserID
        today = env.chatToday; locale = env.chatTheme?.design.locale ?? ""
        members = env.chatMembers; roomFace = env.chatRoomFace
        pinContext = env.chatPinMenu?.context; forwardContext = env.chatForwardMenu?.context
        bubbleLook = env.chatBubbleLook; localMediaFiles = env.chatLocalMediaFiles
        mediaRetryGeneration = env.chatMediaRetryGeneration; appBot = env.appBotPresentation
        companyBot = env.chatCompanyBot; linkPreviewsID = env.chatLinkPreviews.map(ObjectIdentifier.init)
        threads = env.chatThreadSummaries?.threads
        if case let .insideThread(rootID)? = env.chatThreadSummaries?.mode { threadRoot = rootID }
        else { threadRoot = nil }
        hasAgentScreenWatch = env.agentScreenWatch != nil
        hasWorkConsentActions = env.workConsentActions != nil
        companyWorkspaceTheme = env.companyWorkspaceTheme
        colorSchemeContrast = env.colorSchemeContrast
        accessibilityReduceMotion = env.accessibilityReduceMotion
        accessibilityVoiceOverEnabled = env.accessibilityVoiceOverEnabled
        ownMacNames = env.chatOwnMacNames
    }
}

@MainActor private struct TranscriptCollectionInputs {
    let store: LiveConversationStore
    let chrome: ChatChrome
    let derived: TranscriptDerived
    let appBotNotices: [String: AppBotNoticeDisplay]
    let search: ChatSearchSession?
    let routedHighlightRowID: String?
    let seenSlotRowID: String?
    let covered: Bool
    let scenePhase: ScenePhase
    let dynamicTypeSize: DynamicTypeSize
    let environment: EnvironmentValues
    let rowRelay: ChatRowInteractionsRelay
    let openLink: @MainActor (String) -> Void
    let onFollowStateChanged: @MainActor (FollowState) -> Void
    let onFocusReleased: @MainActor () -> Void
    let onNearTopChanged: @MainActor (Bool) -> Void
}

private struct TranscriptCollectionRepresentable: UIViewControllerRepresentable {
    let inputs: TranscriptCollectionInputs
    let bridge: TranscriptBridge
    let barOverlap: UIEdgeInsets

    func makeUIViewController(context: Context) -> TranscriptCollectionController {
        let controller = TranscriptCollectionController()
        bridge.controller = controller
        controller.barOverlap = barOverlap
        controller.apply(inputs)
        return controller
    }

    func updateUIViewController(_ controller: TranscriptCollectionController, context: Context) {
        bridge.controller = controller
        controller.barOverlap = barOverlap
        controller.apply(inputs)
    }

    static func dismantleUIViewController(_ controller: TranscriptCollectionController, coordinator: ()) {
        controller.teardown()
    }
}

// MARK: - Native UIKit Collection Controller

/// Self-sizing invalidations can lay out just the collection, without a controller
/// layout or a scroll callback. Reconcile against the measured sizes in that pass.
private final class TranscriptCollection: UICollectionView {
    var didLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }
}

@MainActor
private final class TranscriptCollectionController: UIViewController, UICollectionViewDelegate, UIGestureRecognizerDelegate {
    private struct VisibleAnchor { let rowID: String; let viewportY: CGFloat }

    private lazy var collectionView: UICollectionView = {
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64))
        let section = NSCollectionLayoutSection(group: .vertical(layoutSize: size, subitems: [.init(layoutSize: size)]))
        section.contentInsets = NSDirectionalEdgeInsets(
            top: TranscriptRows.contentTopPadding, leading: ChatLayout.sideMargin,
            bottom: 12, trailing: ChatLayout.sideMargin
        )
        let view = TranscriptCollection(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section))
        view.didLayout = { [weak self] in self?.reconcileLayout() }
        view.atumSoftScrollEdges()
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.contentInsetAdjustmentBehavior = .automatic
        view.selfSizingInvalidation = .enabledIncludingConstraints
        view.delegate = self
        view.accessibilityIdentifier = AccessibilityID.transcript
        view.accessibilityValue = AccessibilityID.transcriptValue(.following)
        return view
    }()

    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private weak var store: LiveConversationStore?
    private weak var chrome: ChatChrome?
    private weak var rowRelay: ChatRowInteractionsRelay?
    private var latestEnvironment = EnvironmentValues()
    private var lastEnvStamp: TranscriptEnvironmentStamp?
    private var currentIDs: [String] = []
    private var modelsByID: [String: TranscriptRowModel] = [:]
    private var growingIDs: Set<String> = []
    private var scenePhase: ScenePhase = .active
    private var covered = false
    private var dynamicTypeSize: DynamicTypeSize = .large
    private var isOnScreen = false
    private var onFollowStateChanged: (@MainActor (FollowState) -> Void)?
    private var onFocusReleased: (@MainActor () -> Void)?
    private var lastFollowState: FollowState?
    private var geometryScheduled = false
    private var onNearTopChanged: (@MainActor (Bool) -> Void)?
    private var lastReportedNearTop: Bool?
    private var hasPerformedInitialScroll = false
    private var isAdjustingOffset = false
    private var pendingInputs: TranscriptCollectionInputs?
    private var heldAnchor: VisibleAnchor?
    private var activeSearchRowID: String?
    private var pendingSearchFocus: (rowID: String, animated: Bool, isRouted: Bool, onPlaced: (@MainActor () -> Void)?)?
    private weak var liftedCell: TranscriptRowCell?
    private var holdOpenTask: Task<Void, Never>?
    #if DEBUG
    private var lastProbedContentHeight: Double = 0
    private var lastLoggedInsetTop: Double?
    private var pendingHold: (anchor: VisibleAnchor, shift: CGFloat)?
    #endif

    private lazy var holdRecognizer: UILongPressGestureRecognizer = {
        let r = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        r.minimumPressDuration = MessageMenuInteraction.holdThreshold
        r.delegate = self
        return r
    }()
    private lazy var dismissTapRecognizer: UITapGestureRecognizer = {
        let r = UITapGestureRecognizer(target: self, action: #selector(handleDismissTap(_:)))
        r.cancelsTouchesInView = false; r.delaysTouchesBegan = false; r.delaysTouchesEnded = false
        r.delegate = self
        return r
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        setContentScrollView(collectionView, for: .all)
        collectionView.addGestureRecognizer(dismissTapRecognizer)
        collectionView.addGestureRecognizer(holdRecognizer)
        let reg = UICollectionView.CellRegistration<TranscriptRowCell, String> { [weak self] cell, _, id in
            self?.configure(cell, rowID: id)
        }
        dataSource = .init(collectionView: collectionView) { view, path, id in
            view.dequeueConfiguredReusableCell(using: reg, for: path, item: id)
        }
    }

    var barOverlap: UIEdgeInsets = .zero {
        didSet {
            if oldValue != barOverlap { viewIfLoaded?.setNeedsLayout() }
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard view.window != nil else { return }
        // SwiftUI's composer is a sibling, so UIKit may know only about
        // the home indicator. Supply just the missing part of each bar.
        let safe = view.safeAreaInsets
        let extra = additionalSafeAreaInsets
        let top = max(0, barOverlap.top - max(0, safe.top - extra.top))
        let bottom = max(0, barOverlap.bottom - max(0, safe.bottom - extra.bottom))
        if abs(top - extra.top) > 0.5 || abs(bottom - extra.bottom) > 0.5 {
            additionalSafeAreaInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isOnScreen = true
        reconcileLayout()
        #if DEBUG
        ProbeLog.markMemoryFootprint(label: "chat.open")
        #endif
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isOnScreen = false; cancelHold(); updateBottomVisible(); noteReading()
    }

    private func reconcileLayout() {
        guard !isAdjustingOffset, !isUserScrolling, !collectionView.isScrollAnimating,
              viewportHeight > 0, let store else { return }
        defer { scheduleGeometry() }
        if !hasPerformedInitialScroll, !currentIDs.isEmpty { performInitialBottomScroll() }
        if activeSearchRowID != nil {
            placeFocus()
        } else if store.follow.isFollowing {
            if !isOffsetPinnedToBottom { scrollToBottomImmediately() }
        } else if let anchor = heldAnchor {
            holdAnchorOffset(anchor, oldOffsetY: collectionView.contentOffset.y, wrapAdjusting: true)
        }
        #if DEBUG
        recordContentHeightIfNeeded()
        #endif
    }

    func teardown() {
        isOnScreen = false
        updateBottomVisible()
        noteReading()
        collectionView.delegate = nil
        cancelHold(); pendingInputs = nil; pendingSearchFocus = nil
        modelsByID.removeAll(); latestEnvironment = EnvironmentValues()
        store = nil; chrome = nil; rowRelay = nil
        onFollowStateChanged = nil; onNearTopChanged = nil; onFocusReleased = nil
    }

    func apply(_ inputs: TranscriptCollectionInputs) {
        let storeChanged = store !== inputs.store
        if storeChanged { hasPerformedInitialScroll = false }
        store = inputs.store; chrome = inputs.chrome; rowRelay = inputs.rowRelay
        covered = inputs.covered; scenePhase = inputs.scenePhase; dynamicTypeSize = inputs.dynamicTypeSize
        if covered || scenePhase != .active { cancelHold() }
        onFollowStateChanged = inputs.onFollowStateChanged; onNearTopChanged = inputs.onNearTopChanged
        onFocusReleased = inputs.onFocusReleased
        inputs.rowRelay.openLink = inputs.openLink
        inputs.rowRelay.showOriginal = { [weak self] in self?.showOriginal($0) }
        inputs.rowRelay.opening = { [weak self] in self?.rowOpening($0) }
        inputs.rowRelay.folded = { [weak self] in self?.rowFolded($0) }
        if !storeChanged, !inputs.store.follow.isFollowing, isUserScrolling { pendingInputs = inputs; return }
        pendingInputs = nil
        commit(inputs)
    }

    private func commit(_ inputs: TranscriptCollectionInputs) {
        loadViewIfNeeded()
        latestEnvironment = inputs.environment
        let envStamp = TranscriptEnvironmentStamp(inputs.environment)
        let envChanged = lastEnvStamp != nil && lastEnvStamp != envStamp
        lastEnvStamp = envStamp

        let derived = inputs.derived
        growingIDs = derived.growingIDs
        var nextIDs: [String] = []
        var nextModels: [String: TranscriptRowModel] = [:]
        nextIDs.reserveCapacity(derived.contentRows.count)
        nextModels.reserveCapacity(derived.contentRows.count)
        let highlights = inputs.search?.highlights ?? [:]
        for row in derived.contentRows where nextModels[row.id] == nil {
            nextIDs.append(row.id)
            nextModels[row.id] = TranscriptRowModel(
                row: row, kind: inputs.store.kind, roomTitle: inputs.store.title,
                parsed: inputs.store.parsed(for: row), searchHighlight: highlights[row.id],
                isGrowing: derived.growingIDs.contains(row.id), isBotReplyActive: derived.botReplyRowID == row.id,
                isRoutedHighlight: inputs.routedHighlightRowID == row.id,
                appBotNotice: inputs.appBotNotices[row.id], seenSlotRowID: inputs.seenSlotRowID == row.id ? row.id : nil
            )
        }

        let reconfigure = TranscriptRowDiff.reconfigureIDs(
            previousIDs: currentIDs, previousValues: modelsByID,
            nextIDs: nextIDs, nextValues: nextModels, environmentChanged: envChanged
        )
        guard nextIDs != currentIDs || !reconfigure.isEmpty || !hasPerformedInitialScroll else {
            scheduleGeometry(); return
        }

        let following = inputs.store.follow.isFollowing
        let anchorBefore = (!following && activeSearchRowID == nil && hasPerformedInitialScroll)
            ? captureVisibleAnchor(surviving: Set(nextIDs)) : nil
        let oldOffsetY = collectionView.contentOffset.y
        currentIDs = nextIDs; modelsByID = nextModels

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(nextIDs, toSection: 0)
        if !reconfigure.isEmpty { snapshot.reconfigureItems(reconfigure) }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isAdjustingOffset = true
        dataSource.apply(snapshot, animatingDifferences: false)
        collectionView.layoutIfNeeded()
        if !nextIDs.isEmpty {
            if !hasPerformedInitialScroll {
                performInitialBottomScroll()
            } else if following, activeSearchRowID == nil, !isUserScrolling, !collectionView.isScrollAnimating,
                      !isOffsetPinnedToBottom {
                scrollToBottomImmediately()
            } else if let anchor = anchorBefore {
                holdAnchorOffset(anchor, oldOffsetY: oldOffsetY, wrapAdjusting: false)
            }
        }
        isAdjustingOffset = false
        CATransaction.commit()

        reconcileLayout()
        #if DEBUG
        recordContentHeightIfNeeded()
        #endif
    }

    private func configure(_ cell: TranscriptRowCell, rowID: String) {
        guard let model = modelsByID[rowID] else { return }
        let env = latestEnvironment
        let highlight: Color = model.isRoutedHighlight
            ? (env.chatTheme?.color("ink", env.colorScheme).opacity(0.12) ?? .clear) : .clear
        let seenSlot = model.seenSlotRowID
        let relay = rowRelay
        cell.contentConfiguration = UIHostingConfiguration {
            ChatRowView(row: model.row, kind: model.kind, roomTitle: model.roomTitle, parsed: model.parsed,
                        searchHighlight: model.searchHighlight, isGrowing: model.isGrowing,
                        isBotReplyActive: model.isBotReplyActive, appBotNotice: model.appBotNotice)
                .equatable()
                .id(rowID)
                .background(RoundedRectangle(cornerRadius: 8).fill(highlight))
                .transformEnvironment(\.self) { target in
                    // Forward only app-owned keys and explicit look overrides; never assign
                    // `target = env`, which overwrites UIHostingConfiguration's private
                    // SwiftUI hosting and accessibility bridge keys.
                    target.colorScheme = env.colorScheme
                    target.dynamicTypeSize = env.dynamicTypeSize
                    target.layoutDirection = env.layoutDirection
                    target.atum = env.atum
                    target.atumKit = env.atumKit
                    target.atumAvatarSurface = env.atumAvatarSurface
                    target.atumAvatarBrandInset = env.atumAvatarBrandInset
                    target.companyWorkspaceTheme = env.companyWorkspaceTheme
                    target.chatTheme = env.chatTheme
                    target.chatActions = env.chatActions
                    target.messageActions = env.messageActions
                    target.chatOwnUserID = env.chatOwnUserID
                    target.chatRoomAvatar = env.chatRoomAvatar
                    target.chatRoomFace = env.chatRoomFace
                    target.chatMembers = env.chatMembers
                    target.chatLoadMatrixThumbnail = env.chatLoadMatrixThumbnail
                    target.appBotPresentation = env.appBotPresentation
                    target.appBotPresenter = env.appBotPresenter
                    target.chatMediaAccess = env.chatMediaAccess
                    target.chatAttachmentCapability = env.chatAttachmentCapability
                    target.chatMediaPresenter = env.chatMediaPresenter
                    target.chatLocalMediaFiles = env.chatLocalMediaFiles
                    target.chatMediaRetryGeneration = env.chatMediaRetryGeneration
                    target.chatMediaNamespace = env.chatMediaNamespace
                    target.chatToday = env.chatToday
                    target.chatReducesMotion = env.chatReducesMotion
                    target.chatFlatRuns = env.chatFlatRuns
                    target.chatNeutralPeerFace = env.chatNeutralPeerFace
                    target.chatCompanyBot = env.chatCompanyBot
                    target.companyBotChatContext = env.companyBotChatContext
                    target.chatLook = env.chatLook
                    target.chatBubbleLook = env.chatBubbleLook
                    target.chatSendAccent = env.chatSendAccent
                    target.chatPinMenu = env.chatPinMenu
                    target.chatForwardMenu = env.chatForwardMenu
                    target.chatLinkPreviews = env.chatLinkPreviews
                    target.chatThreadSummaries = env.chatThreadSummaries
                    target.agentScreenWatch = env.agentScreenWatch
                    target.workConsentActions = env.workConsentActions
                    target.assistantPlaces = env.assistantPlaces
                    target.atumGoogleProposals = env.atumGoogleProposals
                    target.atumAppleSources = env.atumAppleSources
                    target.appPageSurfaces = env.appPageSurfaces
                    target.chatOwnMacNames = env.chatOwnMacNames
                    target.chatSeenSlotRowID = seenSlot
                    if let relay {
                        target.chatRowInteractions = relay.interactions
                        target.chatOpenURL = relay.openURL
                        target.openURL = relay.openURL
                    }
                }
        }.margins(.all, 0)

        let swipeEnabled = env.messageActions.map { presenter in
            SwipeToReply.isAvailable(menuItems: MessageMenuInteraction.items(
                for: model.row, kind: model.kind, presenter: presenter,
                pins: env.chatPinMenu, forward: env.chatForwardMenu
            ))
        } ?? false
        let iconName = env.chatTheme?.design.symbol(MessageMenuActions.glyph(.reply).rawValue)
        let tintColor = env.chatTheme.map { UIColor($0.design.kit.color(.ink, scheme: env.colorScheme)) } ?? .label
        let actions = env.chatActions
        cell.configureSwipe(rowID: rowID, enabled: swipeEnabled, reduceMotion: env.chatReducesMotion,
                            iconName: iconName, tintColor: tintColor) { actions.reply(rowID) }
    }

    // MARK: Scroll Anchoring, Follow & Navigation

    // Tracking alone includes taps and holds, which never call didEndDragging.
    private var isUserScrolling: Bool { collectionView.isDragging || collectionView.isDecelerating }
    private var bottomOffsetY: CGFloat {
        let i = collectionView.adjustedContentInset
        return max(-i.top, collectionView.contentSize.height - (collectionView.bounds.height - i.top - i.bottom) - i.top)
    }
    private var isOffsetPinnedToBottom: Bool {
        abs(Double(collectionView.contentOffset.y - bottomOffsetY)) <= TranscriptRows.pinnedTolerance
    }
    private var distanceFromBottom: Double {
        max(0, Double(collectionView.contentSize.height - (collectionView.contentOffset.y + collectionView.bounds.height - collectionView.adjustedContentInset.bottom)))
    }
    private var distanceFromTop: Double { max(0, Double(collectionView.contentOffset.y + collectionView.adjustedContentInset.top)) }
    private var viewportHeight: Double {
        let i = collectionView.adjustedContentInset
        return max(0, Double(collectionView.bounds.height - i.top - i.bottom))
    }

    private func performInitialBottomScroll() {
        guard collectionView.bounds.height > 0, !currentIDs.isEmpty else { return }
        hasPerformedInitialScroll = true
        scrollToBottomImmediately()
        if activeSearchRowID == nil { store?.handle(.opened) }
        scheduleGeometry()
        #if DEBUG
        ChatBlipProbe.record("scroll-applied reason=open")
        #endif
    }

    private func scrollToBottomImmediately() {
        let target = bottomOffsetY
        guard target.isFinite else { return }
        let was = isAdjustingOffset
        isAdjustingOffset = true
        collectionView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        isAdjustingOffset = was
    }

    func applyFollowCommand(_ command: FollowCommand) {
        guard case let .scrollToBottom(animated) = command, let store else { return }
        if activeSearchRowID != nil { guard store.follow.isFollowing else { return }; stopSearchPlacement() }
        guard store.follow.isFollowing, animated || (!isUserScrolling && !collectionView.isScrollAnimating) else { return }
        if !animated, viewportHeight > 0,
           distanceFromBottom <= TranscriptRows.pinnedTolerance,
           !store.snapshot.rows.contains(where: { row in
               guard row.item.isOwn, case .sending = row.item.delivery else { return false }
               return true
           }) {
            #if DEBUG
            ChatBlipProbe.record("scroll-skipped reason=pinned")
            #endif
            return
        }
        #if DEBUG
        ChatBlipProbe.record("scroll-applied reason=\(animated ? "jump" : "follow")")
        #endif
        heldAnchor = nil
        collectionView.layoutIfNeeded()
        let target = bottomOffsetY
        guard target.isFinite else { return }
        if animated, abs(target - collectionView.contentOffset.y) > 0.5,
           !ChatMotion.disabledForUITests, !latestEnvironment.chatReducesMotion {
            collectionView.setContentOffset(CGPoint(x: 0, y: target), animated: true)
        } else {
            scrollToBottomImmediately()
        }
        scheduleGeometry()
    }

    private func captureVisibleAnchor(surviving: Set<String>? = nil) -> VisibleAnchor? {
        let topEdge = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        for path in collectionView.indexPathsForVisibleItems.sorted(by: { $0.item < $1.item }) {
            guard let id = dataSource.itemIdentifier(for: path), TranscriptRows.canAnchor(id), surviving?.contains(id) != false,
                  let attrs = collectionView.layoutAttributesForItem(at: path), attrs.frame.maxY > topEdge else { continue }
            return VisibleAnchor(rowID: id, viewportY: attrs.frame.minY - topEdge)
        }
        return heldAnchor.flatMap { surviving?.contains($0.rowID) != false ? $0 : nil }
    }

    private func holdAnchorOffset(_ anchor: VisibleAnchor, oldOffsetY: CGFloat, wrapAdjusting: Bool) {
        guard let path = dataSource.indexPath(for: anchor.rowID),
              let attrs = collectionView.layoutAttributesForItem(at: path) else {
            if !wrapAdjusting { heldAnchor = nil }
            return
        }
        let insets = collectionView.adjustedContentInset
        let clamped = min(max(attrs.frame.minY - insets.top - anchor.viewportY, -insets.top), bottomOffsetY)
        heldAnchor = anchor
        guard clamped.isFinite else { return }
        if abs(clamped - collectionView.contentOffset.y) > 0.5 {
            if wrapAdjusting { isAdjustingOffset = true }
            collectionView.setContentOffset(CGPoint(x: 0, y: clamped), animated: false)
            if wrapAdjusting { isAdjustingOffset = false }
        }
        #if DEBUG
        if UITestProbe.folder != nil, abs(clamped - oldOffsetY) > 0.5 {
            UITestProbe.append("held row=\(anchor.rowID)", to: "geometry.txt")
            pendingHold = (anchor, clamped - oldOffsetY)
        }
        #endif
    }

    func focusRow(_ rowID: String, animated: Bool, isRouted: Bool, onPlaced: (@MainActor () -> Void)? = nil) {
        guard let store else { return }
        activeSearchRowID = rowID; heldAnchor = nil
        pendingSearchFocus = (rowID, animated, isRouted, onPlaced)
        collectionView.stopScrollingAndZooming()
        store.handle(.geometry(distanceFromBottom: max(distanceFromBottom, FollowPolicy.nearBottomPoints + 1),
                               distanceFromTop: distanceFromTop, viewportHeight: viewportHeight, motion: .user))
        syncFollowChrome()
        if let pending = pendingInputs, !isUserScrolling { pendingInputs = nil; commit(pending) }
        collectionView.layoutIfNeeded()
        reconcileLayout()
    }

    // A diffable index can exist before the cell is measured. Keep the start of
    // even a very tall match visible and confirm placement only after layout.
    private func placeFocus() {
        guard let id = activeSearchRowID, let path = dataSource.indexPath(for: id),
              let attrs = collectionView.layoutAttributesForItem(at: path) else { return }
        let top = collectionView.adjustedContentInset.top
        let target = min(bottomOffsetY, max(-top, attrs.frame.minY - top - CGFloat(viewportHeight) * 0.3))
        guard target.isFinite, abs(target - collectionView.contentOffset.y) > 0.5 else { return }
        let animate = pendingSearchFocus?.animated == true && !ChatMotion.disabledForUITests && !latestEnvironment.chatReducesMotion
        pendingSearchFocus?.animated = false
        isAdjustingOffset = true
        collectionView.setContentOffset(CGPoint(x: 0, y: target), animated: animate)
        isAdjustingOffset = false
    }

    private func confirmFocus() {
        guard let pending = pendingSearchFocus, let path = dataSource.indexPath(for: pending.rowID),
              collectionView.indexPathsForVisibleItems.contains(path),
              let attrs = collectionView.layoutAttributesForItem(at: path) else { return }
        let y = attrs.frame.minY - collectionView.contentOffset.y - collectionView.adjustedContentInset.top
        guard y >= -1, y < CGFloat(viewportHeight) else { return }
        pendingSearchFocus = nil
        store?.handle(.geometry(distanceFromBottom: max(distanceFromBottom, FollowPolicy.nearBottomPoints + 1),
                                distanceFromTop: distanceFromTop, viewportHeight: viewportHeight, motion: .user))
        #if DEBUG
        if UITestProbe.folder != nil {
            UITestProbe.append("search.placed row=\(pending.rowID) routed=\(pending.isRouted)", to: "search-placement.txt")
        }
        #endif
        pending.onPlaced?()
    }

    func stopSearchPlacement() {
        pendingSearchFocus = nil
        guard activeSearchRowID != nil else { return }
        activeSearchRowID = nil
        if collectionView.isScrollAnimating { collectionView.stopScrollingAndZooming() }
        onFocusReleased?()
        if let store, isOnScreen, viewportHeight > 0 {
            heldAnchor = captureVisibleAnchor()
            store.handle(.searchPlacementReleased(distanceFromBottom: distanceFromBottom, viewportHeight: viewportHeight))
            syncFollowChrome()
        }
        updateBottomVisible()
    }

    private func showOriginal(_ eventID: String) {
        guard let row = store?.snapshot.rows.first(where: { $0.item.eventID == eventID }),
              dataSource.indexPath(for: row.id) != nil else { return }
        focusRow(row.id, animated: true, isRouted: false) { [weak self] in self?.stopSearchPlacement() }
    }

    private func rowOpening(_ rowID: String) {
        guard let store, isOnScreen, viewportHeight > 0 else { return }
        stopSearchPlacement()
        if store.follow.isFollowing {
            store.handle(.geometry(distanceFromBottom: max(distanceFromBottom, FollowPolicy.nearBottomPoints + 1),
                                   distanceFromTop: distanceFromTop, viewportHeight: viewportHeight, motion: .user))
            syncFollowChrome()
        }
        if let path = dataSource.indexPath(for: rowID), let attrs = collectionView.layoutAttributesForItem(at: path) {
            heldAnchor = VisibleAnchor(rowID: rowID, viewportY: attrs.frame.minY - (collectionView.contentOffset.y + collectionView.adjustedContentInset.top))
        }
    }

    private func rowFolded(_ rowID: String) {
        guard store?.follow.isFollowing == false else { return }
        heldAnchor = nil
        // SwiftUI publishes the smaller intrinsic height after the button returns.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.store?.follow.isFollowing == false, !self.isUserScrolling else { return }
            self.collectionView.layoutIfNeeded()
            guard let path = self.dataSource.indexPath(for: rowID),
                  self.collectionView.numberOfSections > path.section,
                  path.item < self.collectionView.numberOfItems(inSection: path.section) else { return }
            self.collectionView.scrollToItem(at: path, at: .bottom, animated: false)
            self.heldAnchor = self.captureVisibleAnchor()
            self.scheduleGeometry()
        }
    }

    // MARK: UIScrollViewDelegate & Gestures

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        store?.searchTargetEventID = nil
        stopSearchPlacement()
        cancelHold()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isAdjustingOffset, hasPerformedInitialScroll else { return }
        if isUserScrolling { reportGeometry() }
        else { scheduleGeometry() }
    }

    // A short transcript may never scroll. Deliver its first geometry to the
    // pager and refresh it after a prepend even when UIKit preserves the offset.
    private func scheduleGeometry() {
        guard !geometryScheduled, isOnScreen, hasPerformedInitialScroll else { return }
        geometryScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.collectionView.layoutIfNeeded()
            self.geometryScheduled = false
            guard !self.isUserScrolling, !self.collectionView.isScrollAnimating else { return }
            self.reportGeometry()
        }
    }

    private func reportGeometry() {
        guard let store, isOnScreen, viewportHeight > 0 else { return }
        let near = distanceFromTop < TranscriptRows.loadingSlotHeight
        if near != lastReportedNearTop { lastReportedNearTop = near; onNearTopChanged?(near) }
        if let id = activeSearchRowID, pendingSearchFocus == nil, modelsByID[id] == nil {
            stopSearchPlacement()
        }
        if activeSearchRowID != nil {
            confirmFocus()
            syncFollowChrome(); updateBottomVisible(); noteReading()
            return
        }
        #if DEBUG
        if let hold = pendingHold, let path = dataSource.indexPath(for: hold.anchor.rowID),
           let attrs = collectionView.layoutAttributesForItem(at: path) {
            pendingHold = nil
            let actual = attrs.frame.minY - collectionView.contentOffset.y - collectionView.adjustedContentInset.top
            let residual = Double(hold.anchor.viewportY - actual)
            UITestProbe.append(String(format: "hold moving=%d shift=%.1f residual=%.1f motion=0.0 kept=%d",
                                      isUserScrolling ? 1 : 0, Double(hold.shift), residual, abs(residual) <= 4 ? 1 : 0),
                               to: "holds.txt")
        }
        #endif
        let motion: ScrollMotion = isUserScrolling ? .user : .idle
        store.handle(.geometry(distanceFromBottom: distanceFromBottom, distanceFromTop: distanceFromTop,
                               viewportHeight: viewportHeight, motion: motion))
        heldAnchor = store.follow.isFollowing ? nil : captureVisibleAnchor()
        syncFollowChrome(); updateBottomVisible(); noteReading()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { flushPendingAfterScroll() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { flushPendingAfterScroll() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        reconcileLayout()
    }

    func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        #if DEBUG
        let insetTop = Double(scrollView.adjustedContentInset.top)
        if UITestProbe.folder != nil, insetTop != lastLoggedInsetTop {
            lastLoggedInsetTop = insetTop
            UITestProbe.append(String(format: "insetTop=%.1f", insetTop), to: "geometry.txt")
        }
        #endif
        reconcileLayout()
    }

    private func flushPendingAfterScroll() {
        if let pending = pendingInputs { pendingInputs = nil; commit(pending) }
        scrollViewDidScroll(collectionView)
    }

    private func syncFollowChrome() {
        guard let store else { return }
        if lastFollowState != store.follow.state {
            lastFollowState = store.follow.state
            onFollowStateChanged?(store.follow.state)
        }
        let value = AccessibilityID.transcriptValue(store.follow.state)
        if collectionView.accessibilityValue != value { collectionView.accessibilityValue = value }
        if let chrome, chrome.pill != store.follow.pill { chrome.pill = store.follow.pill }
    }

    func updateBottomVisible() {
        guard let store else { return }
        let visible = isOnScreen && scenePhase == .active && !covered && store.searchTargetEventID == nil
            && viewportHeight > 0 && distanceFromBottom <= FollowPolicy.nearBottomPoints
        if store.bottomVisible != visible { store.bottomVisible = visible }
    }

    private func noteReading() {
        guard !growingIDs.isEmpty, let store else { return }
        var reading = Set<String>()
        if isOnScreen, !store.follow.isFollowing {
            let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
            let bottom = top + CGFloat(viewportHeight)
            let foldLine = MessageFoldMeasure.foldedHeight(dynamicTypeSize)
            for id in growingIDs {
                guard let path = dataSource.indexPath(for: id),
                      let attrs = collectionView.layoutAttributesForItem(at: path),
                      max(attrs.frame.minY + foldLine, top) < min(attrs.frame.maxY, bottom) else { continue }
                reading.insert(id)
            }
        }
        MessageFoldStore.session.readerSees(reading, among: growingIDs)
    }

    @objc private func handleDismissTap(_ recognizer: UITapGestureRecognizer) {
        if recognizer.state == .ended { TranscriptKeyboardDismissal.dismiss() }
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard isOnScreen, !covered,
                  let path = collectionView.indexPathForItem(at: recognizer.location(in: collectionView)),
                  let rowID = dataSource.itemIdentifier(for: path), let model = modelsByID[rowID],
                  let cell = collectionView.cellForItem(at: path) as? TranscriptRowCell, cell.rowID == rowID,
                  let theme = latestEnvironment.chatTheme, let presenter = latestEnvironment.messageActions,
                  !MessageMenuInteraction.items(for: model.row, kind: model.kind, presenter: presenter,
                                                pins: latestEnvironment.chatPinMenu,
                                                forward: latestEnvironment.chatForwardMenu).isEmpty else { return }
            liftedCell = cell
            cell.setLifted(true, reduceMotion: latestEnvironment.chatReducesMotion)
            holdOpenTask?.cancel()
            holdOpenTask = Task { @MainActor [weak self, weak cell] in
                try? await Task.sleep(for: MessageMenuInteraction.openDelay)
                guard !Task.isCancelled, let self, self.isOnScreen, !self.covered,
                      let cell, cell === self.liftedCell, cell.rowID == rowID,
                      let path = self.collectionView.indexPath(for: cell),
                      self.dataSource.itemIdentifier(for: path) == rowID,
                      let cur = self.modelsByID[rowID] else { return }
                let env = self.latestEnvironment
                MessageMenuInteraction.openOverlay(
                    row: cur.row, kind: cur.kind, roomTitle: cur.roomTitle,
                    ownUserID: env.chatOwnUserID.isEmpty ? nil : env.chatOwnUserID,
                    parsedBody: cur.parsed?.attributed, design: theme.design, presenter: presenter,
                    pins: env.chatPinMenu, forward: env.chatForwardMenu, roomFace: env.chatRoomFace,
                    members: env.chatMembers, loadMatrixThumbnail: env.chatLoadMatrixThumbnail
                )
            }
        case .ended, .cancelled, .failed: cancelHold()
        default: break
        }
    }

    private func cancelHold() {
        holdOpenTask?.cancel(); holdOpenTask = nil
        liftedCell?.setLifted(false, reduceMotion: latestEnvironment.chatReducesMotion)
        liftedCell = nil
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        if cell === liftedCell { cancelHold() }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard g === holdRecognizer else { return true }
        guard !covered, !isUserScrolling,
              let path = collectionView.indexPathForItem(at: touch.location(in: collectionView)),
              let cell = collectionView.cellForItem(at: path) as? TranscriptRowCell,
              let id = dataSource.itemIdentifier(for: path), cell.rowID == id,
              let model = modelsByID[id], let presenter = latestEnvironment.messageActions,
              cell.acceptsMessageGesture(touch) else { return false }
        return !MessageMenuInteraction.items(for: model.row, kind: model.kind, presenter: presenter,
                                             pins: latestEnvironment.chatPinMenu,
                                             forward: latestEnvironment.chatForwardMenu).isEmpty
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g === dismissTapRecognizer
    }

    #if DEBUG
    private func recordContentHeightIfNeeded() {
        guard ChatBlipProbe.enabled else { return }
        let height = Double(collectionView.contentSize.height)
        guard abs(height - lastProbedContentHeight) > 0.5 else { return }
        let prev = lastProbedContentHeight; lastProbedContentHeight = height
        if prev > 0 { ChatBlipProbe.record("content h=\(Int(height.rounded())) rows=\(currentIDs.count)") }
    }
    #endif
}

// MARK: - Recycled Cell (Swipe-to-Reply & Active Lift Shadow)

@MainActor
private final class TranscriptRowCell: UICollectionViewCell, UIGestureRecognizerDelegate {
    private(set) var rowID: String?
    private var swipeEnabled = false, reduceMotion = false
    private var onSwipeReply: (@MainActor () -> Void)?
    private var tracker = SwipeToReply.Tracker()
    private var currentOffset: CGFloat = 0
    private static let haptic = UIImpactFeedbackGenerator(style: .heavy)

    private lazy var replyIconView: UIImageView = {
        let v = UIImageView()
        v.contentMode = .center; v.alpha = 0; v.isUserInteractionEnabled = false; v.isAccessibilityElement = false
        return v
    }()
    private lazy var replyPan: ReplyPanGestureRecognizer = {
        let pan = ReplyPanGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        pan.maximumNumberOfTouches = 1; pan.delegate = self
        return pan
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; contentView.backgroundColor = .clear
        clipsToBounds = false; contentView.clipsToBounds = false
        addSubview(replyIconView); addGestureRecognizer(replyPan)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        rowID = nil
        replyPan.isEnabled = false
        swipeEnabled = false; onSwipeReply = nil; tracker.reset(); currentOffset = 0
        layer.removeAnimation(forKey: "shadowOpacity")
        contentView.layer.removeAllAnimations()
        replyIconView.layer.removeAllAnimations()
        contentView.transform = .identity; layer.shadowOpacity = 0; replyIconView.alpha = 0
        layer.shadowRadius = 0; replyIconView.image = nil
        contentConfiguration = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = CGFloat(SwipeToReply.threshold)
        replyIconView.frame = CGRect(x: -w + min(currentOffset, w), y: 0, width: w, height: bounds.height)
    }

    func configureSwipe(rowID: String, enabled: Bool, reduceMotion: Bool, iconName: String?, tintColor: UIColor,
                        onReply: @escaping @MainActor () -> Void) {
        self.rowID = rowID
        replyPan.isEnabled = enabled
        swipeEnabled = enabled; self.reduceMotion = reduceMotion; onSwipeReply = enabled ? onReply : nil
        replyIconView.image = iconName.flatMap { UIImage(named: $0)?.withRenderingMode(.alwaysTemplate) }
        replyIconView.tintColor = tintColor
    }

    func setLifted(_ lifted: Bool, reduceMotion: Bool) {
        let apply = {
            self.contentView.transform = lifted ? CGAffineTransform(scaleX: MessageMenuInteraction.liftedScale,
                                                                    y: MessageMenuInteraction.liftedScale) : .identity
            self.layer.shadowColor = UIColor.black.cgColor
            self.layer.shadowOpacity = lifted ? 0.18 : 0
            self.layer.shadowRadius = lifted ? 10 : 0
            self.layer.shadowOffset = .zero
        }
        if reduceMotion || ChatMotion.disabledForUITests { apply() }
        else { UIView.animate(withDuration: lifted ? 0.35 : 0.25, delay: lifted ? 0.1 : 0,
                              usingSpringWithDamping: 0.85, initialSpringVelocity: 0, options: [.beginFromCurrentState],
                              animations: apply) }
    }

    @objc private func handleSwipe(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began: Self.haptic.prepare(); tracker.reset(); follow(pan)
        case .changed: follow(pan)
        case .ended:
            let shouldReply = SwipeToReply.replies(offset: Double(currentOffset))
            settleSwipe()
            if shouldReply { onSwipeReply?() }
        case .cancelled, .failed: settleSwipe()
        default: break
        }
    }

    private func follow(_ pan: UIPanGestureRecognizer) {
        let t = pan.translation(in: nil)
        let offset = SwipeToReply.offset(translationX: Double(t.x), translationY: Double(t.y))
        currentOffset = CGFloat(offset)
        contentView.transform = CGAffineTransform(translationX: currentOffset, y: 0)
        replyIconView.alpha = CGFloat(SwipeToReply.iconOpacity(offset: offset))
        setNeedsLayout()
        if tracker.update(offset: offset) { Self.haptic.impactOccurred() }
    }

    private func settleSwipe() {
        tracker.reset(); currentOffset = 0
        let reset = { self.contentView.transform = .identity; self.replyIconView.alpha = 0; self.layoutIfNeeded() }
        if ChatMotion.disabledForUITests { reset() }
        else if reduceMotion { UIView.animate(withDuration: 0.2, animations: reset) }
        else { UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8,
                              initialSpringVelocity: 0, options: [.beginFromCurrentState], animations: reset) }
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === replyPan else { return super.gestureRecognizerShouldBegin(g) }
        guard swipeEnabled else { return false }
        let v = replyPan.velocity(in: replyPan.view), t = replyPan.translation(in: replyPan.view)
        return SwipeToReply.shouldBegin(velocityX: Double(v.x), velocityY: Double(v.y),
                                        translationX: Double(t.x), translationY: Double(t.y))
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard g === replyPan else { return true }
        let x = touch.location(in: window).x
        let leading = effectiveUserInterfaceLayoutDirection == .rightToLeft ? (window?.bounds.width ?? bounds.width) - x : x
        return swipeEnabled && !SwipeToReply.startsInBackSwipeEdge(x: Double(leading)) && acceptsMessageGesture(touch)
    }

    func acceptsMessageGesture(_ touch: UITouch) -> Bool {
        var hit = touch.view
        while let view = hit, view !== self {
            if view is UIScrollView || view is UIControl || view.accessibilityTraits.contains(.link)
                || view.accessibilityTraits.contains(.button) { return false }
            hit = view.superview
        }
        guard hit === self else { return false }
        return MessageGestureRegion.accepts(touch.location(in: contentView), in: contentView)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
}

private final class ReplyPanGestureRecognizer: UIPanGestureRecognizer {
    override func shouldRequireFailure(of other: UIGestureRecognizer) -> Bool {
        Self.nav(for: other)?.interactivePopGestureRecognizer === other || super.shouldRequireFailure(of: other)
    }
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        Self.nav(for: other)?.interactiveContentPopGestureRecognizer === other || super.shouldBeRequiredToFail(by: other)
    }
    private static func nav(for recognizer: UIGestureRecognizer) -> UINavigationController? {
        var r: UIResponder? = recognizer.view
        while let current = r { if let nav = current as? UINavigationController { return nav }; r = current.next }
        return nil
    }
}

// MARK: - Supporting Types

@MainActor @Observable final class ChatChrome { var pill = JumpPill.hidden }

struct StoreRevisionKey: Equatable {
    let store: ObjectIdentifier
    let revision: UInt64
    init(_ store: AnyObject, _ revision: UInt64) { self.store = ObjectIdentifier(store); self.revision = revision }
}

@MainActor final class ChatRowInteractionsRelay {
    var showOriginal: @MainActor (String) -> Void = { _ in }
    var opening: @MainActor (String) -> Void = { _ in }
    var folded: @MainActor (String) -> Void = { _ in }
    var openLink: @MainActor (String) -> Void = { _ in }
    private(set) var interactions = ChatRowInteractions()
    private(set) var openURL = OpenURLAction { _ in .handled }

    init() {
        interactions = ChatRowInteractions(showOriginal: { [weak self] in self?.showOriginal($0) },
                                           opening: { [weak self] in self?.opening($0) },
                                           folded: { [weak self] in self?.folded($0) })
        openURL = OpenURLAction { [weak self] url in self?.openLink(url.absoluteString); return .handled }
    }
}

enum TranscriptKeyboardDismissal {
    @MainActor static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

enum TranscriptRows {
    static let contentTopPadding: CGFloat = 8
    @MainActor static var loadingSlotHeight: Double { Double(contentTopPadding + LoadingEarlierRow.topSpacing + LoadingEarlierRow.height) }
    static let pinnedTolerance: Double = 0.5
    static func content(_ rows: [ChatRow]) -> [ChatRow] {
        rows.contains(where: { $0.id == Projection.loadingEarlierRowID }) ? rows.filter { $0.id != Projection.loadingEarlierRowID } : rows
    }
    static func canAnchor(_ id: String) -> Bool { id != DisplayIdentityTable.readMarkerID && id != Projection.loadingEarlierRowID }
}

struct TranscriptDerived: Equatable, Sendable {
    let loadingEarlier: Bool
    let rowIDs: [String]
    let growingIDs: Set<String>
    let seenSlotRowID: String?
    let botReplyRowID: String?
    let contentRows: [ChatRow]

    static let empty = TranscriptDerived()
    private init() { loadingEarlier = false; rowIDs = []; growingIDs = []; seenSlotRowID = nil; botReplyRowID = nil; contentRows = [] }

    @MainActor init(rows: [ChatRow], kind: RoomKind, botReplyRowID: ([ChatRow]) -> String?) {
        let content = TranscriptRows.content(rows)
        loadingEarlier = content.count != rows.count; rowIDs = content.map(\.id)
        growingIDs = MessageFold.growingIDs(in: content)
        seenSlotRowID = DeliveryLine.seenSlotRowID(in: content, kind: kind, flat: false)
        self.botReplyRowID = botReplyRowID(content); contentRows = content
    }

    /// Reuses unchanged `rowIDs` on in-place `.set` updates without rebuilding the ID list.
    @MainActor init(inPlaceFrom previous: TranscriptDerived, rows: [ChatRow], kind: RoomKind,
                    botReplyRowID: ([ChatRow]) -> String?) {
        let content = TranscriptRows.content(rows)
        loadingEarlier = content.count != rows.count
        rowIDs = content.count == previous.rowIDs.count ? previous.rowIDs : content.map(\.id)
        growingIDs = MessageFold.growingIDs(in: content)
        seenSlotRowID = DeliveryLine.seenSlotRowID(in: content, kind: kind, flat: false)
        self.botReplyRowID = botReplyRowID(content)
        contentRows = content
    }

    func seenSlot(flat: Bool) -> String? { flat ? nil : seenSlotRowID }
}

enum TranscriptColdOpen {
    static let delay: Duration = .milliseconds(500)
    static func waits(rows: [ChatRow], pagination: PaginationState, availability: ChatTranscriptAvailability) -> Bool {
        availability == .automatic && rows.isEmpty && pagination != .idle(hitTimelineStart: true)
    }
}

struct TranscriptColdLoadingMark: View {
    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var shows = false
    static let identifier = "chat.transcript.loading"
    static let loadingKey = "desktop.common.loading"

    var body: some View {
        ZStack {
            if shows {
                AtomWait()
                    .foregroundStyle(theme?.color("muted", scheme) ?? .secondary)
                    .frame(width: 22, height: 22)
                    .accessibilityElement()
                    .accessibilityLabel(theme?.design.text(Self.loadingKey) ?? "")
                    .accessibilityAddTraits(.updatesFrequently)
                    .accessibilityIdentifier(Self.identifier)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .task {
            try? await Task.sleep(for: TranscriptColdOpen.delay)
            if !Task.isCancelled { shows = true }
        }
    }
}
