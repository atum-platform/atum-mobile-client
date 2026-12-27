import Foundation
import OSLog
import UIKit
import UserNotifications
import AtumNativeAPI
import AtumDrive
import AtumChat
import AtumDesign

@MainActor
extension LiveAppModel {
    /// The platform-named Founder, never a name or avatar heuristic.
    var founderUserID: String? { officialAccountsRead.value?.founder?.userID }

    var founderHandle: String? { officialAccountsRead.value?.founderHandle }

    var founderRoster: OfficialFounderRoster? { officialAccountsRead.value?.founderRoster }

    /// The Founder's own account has no Founder row, no automatic creation and
    /// no Contact us entry.
    var isFounderAccount: Bool {
        guard let founderUserID else { return false }
        return founderUserID == context?.runtime.ticket.session.userID
    }

    /// Contact us exists only for another person's account while the platform
    /// names a Founder. The server answer is the whole authority.
    var founderContactAvailable: Bool {
        guard founderUserID != nil, !isFounderAccount, let matrix = liveMatrix else {
            return false
        }
        return FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                               completedInitialSync: matrix.hasCompletedInitialSync)
    }

    /// The local Founder words from the pinned copy bundle. Missing copy keeps
    /// a safe English fallback; no invented disclosure or encryption claim.
    var founderName: String {
        founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.name", fallback: "Founder")
    }

    var founderSubtitle: String {
        founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.subtitle",
                    fallback: "Atum founder")
    }

    var founderContactTitle: String {
        founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.contactTitle",
                    fallback: "Contact us")
    }

    /// The Founder draft's words and its one row. Present only while the platform offers the
    /// Founder and this account has no chat: opening it is a local act, the first message makes
    /// the room (Element's create-the-DM-on-first-message).
    struct FounderDraftPresentation: Equatable {
        let name: String
        let subtitle: String
        let intro: String
        let unready: String
    }

    var founderDraftPresentation: FounderDraftPresentation? {
        guard founderDraftAvailable else { return nil }
        return FounderDraftPresentation(
            name: founderName,
            subtitle: founderSubtitle,
            intro: founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.intro",
                               fallback: "Questions, ideas or problems? Message me here. I usually reply within a day."),
            unready: founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.unready",
                                 fallback: "Founder can't receive messages yet. Nothing was sent; try again in a little while.")
        )
    }

    /// The Home row for the draft. Its row ID is not a room ID, so nothing can open, join,
    /// mute or pin it; tapping it presents the local draft.
    var founderDraftRow: LiveProductRoom? {
        guard let presentation = founderDraftPresentation else { return nil }
        return LiveProductRoom(
            id: MobileFounderPolicy.draftRowID,
            kind: .people,
            title: presentation.name,
            detail: presentation.subtitle,
            previewContent: .text(presentation.subtitle),
            avatar: .monogram(LiveProductAvatar.fallbackMonogram(for: presentation.name)),
            appVerification: .official,
            isFounder: true
        )
    }

    /// The draft's first send: its room (made here or found on another device), never a second.
    func openFounderDraftRoom() async -> String? {
        await founderDraftOpen.room()
    }

    /// Puts the person's first message into the chat that just opened for it. A chat opened
    /// in the gap (another row, a notification) is a different room and never receives it.
    @discardableResult
    func sendInOpenConversation(_ body: String, roomID: String) -> Bool {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let conversation,
              MobileFounderPolicy.draftSendAllowed(roomID: roomID,
                                                   conversationRoomID: conversation.roomID) else {
            return false
        }
        conversation.draft = text
        conversation.send()
        return true
    }

    /// The empty-chat card exists only for the one room bound from this
    /// account's marker to the platform-named Founder. It is not inferred
    /// from the room's display name, handle or avatar.
    func founderIntroPresentation(roomID: String) -> FounderIntroPresentation? {
        guard let founderUserID,
              let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              room.memberCount <= 2,
              room.memberUserIDs.isEmpty || room.memberUserIDs.contains(founderUserID) else {
            return nil
        }
        return FounderIntroPresentation.exactRoom(
            roomID: roomID,
            founderRoomID: founderRoomID,
            isFounderAccount: isFounderAccount,
            name: founderName,
            subtitle: founderSubtitle,
            intro: founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.intro",
                               fallback: "Questions, ideas or problems? Message me here. I usually reply within a day.")
        )
    }

    private func founderText(_ key: String, fallback: String) -> String {
        guard let copyCatalog else { return fallback }
        let locale = copyCatalog.locales.contains(appLanguage) ? appLanguage : "en"
        return (try? copyCatalog.text(key, locale: locale)) ?? fallback
    }

    /// Follow native sync state, including a failed startup.

    var pushRoutingReady: Bool {
        guard case .signedIn = stage, !signOutInProgress,
              !rosterAccessWithdrawn, let liveMatrix, let current = context,
              liveMatrix.isReady, !liveMatrix.isLoadingRooms, !current.runtime.isPaused,
              liveMatrix.error != .currentSessionInvalid else { return false }
        return liveMatrix.runtime === current.runtime && (try? current.runtime.requireCurrent()) != nil
    }

    /// Element X parity: tapping a push banner wakes sync
    /// immediately and awaits room remote echo when the room is not yet
    /// openable locally, so a newly pushed chat is never dropped by stale
    /// pre-background roster state.
    func prepareForPushRoomIntent(_ roomID: String, fromTap: Bool = false) {
        guard !signOutInProgress, case .signedIn = stage else { return }
        if fromTap { isSceneActive = true }
        guard isSceneActive else { return }
        if fromTap || widgetRouter.pendingDeepLinkRoomID != nil {
            domainReadScheduler.beginPushHydration(roomID: roomID, at: .now)
        }
        guard let liveMatrix else { return }
        guard pushRoutingReady else {
            liveMatrix.lifecycle?.wakeSyncNow()
            return
        }
        if !canOpenPushedRoom(roomID) {
            liveMatrix.wakeSyncForPushTap(roomID: roomID)
            Task { @MainActor [weak self, weak liveMatrix] in
                guard let self, let liveMatrix, self.liveMatrix === liveMatrix, self.isSceneActive else { return }
                await self.refreshDomainOnForeground()
            }
        } else {
            liveMatrix.cancelPushRoomObservation()
            liveMatrix.lifecycle?.wakeSyncNow()
        }
    }

    var joinedPinnedRoomCount: Int {
        var pinned = Set((liveMatrix?.rooms ?? [])
            .filter { $0.isFavourite && !LiveRosterRows.isRetiredCaptureLiveRoom($0, retiredCaptureRoomIDs: retiredCaptureRoomIDs) }
            .map(\.roomID))
        for (key, mutation) in pendingRoomMutations where key.kind == .pinned {
            guard liveMatrix?.rooms.contains(where: {
                $0.roomID == key.roomID && !LiveRosterRows.isRetiredCaptureLiveRoom($0, retiredCaptureRoomIDs: retiredCaptureRoomIDs)
            }) == true else { continue }
            if mutation.desired { pinned.insert(key.roomID) }
            else { pinned.remove(key.roomID) }
        }
        return pinned.count
    }

    func canOpenPushedRoom(_ roomID: String) -> Bool {
        // A Team Space room without current authority (revoked, or only claiming the type) never opens.
        guard !companyWorkspace.isWithheldTeamSpaceRoom(roomID),
              !companyWorkspace.isAwaitingOwnerDm(roomID),
              let liveMatrix,
              liveMatrix.roomMembership(roomID) == .joined else { return false }
        // A joined SDK handle alone has neither a route nor a conversation context.
        // Keep the tap pending while wakeSyncForPushTap reads this room from SQLite.
        guard liveMatrix.rooms.contains(where: { $0.roomID == roomID && $0.hasCreateState }) else { return false }
        return cachedProductRooms().contains { $0.id == roomID && $0.canOpen && !$0.isInvitation }
    }

    /// Whether a notification for this room may be shown in the foreground. A room that only claims
    /// the company conversation type has no directory record behind it, so nothing of it shows.
    func presentsNotification(roomID: String) -> Bool {
        !companyWorkspace.isWithheldTeamSpaceRoom(roomID)
    }

    // MARK: Push notifications

    /// Called once the chat list is on screen with rooms: the sensible moment
    /// to ask, after the person has seen what Atum is. Asked once per install.
    func chatListDidAppear() async {
        guard case .signedIn = stage, !pushConsidered else { return }
        pushConsidered = true
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            LiveFlowLog.push(.permission, outcome: "already_granted")
            UIApplication.shared.registerForRemoteNotifications()
        case .denied:
            LiveFlowLog.push(.permission, outcome: "denied_before")
        case .notDetermined:
            if pushPromptStore.wasShown {
                LiveFlowLog.push(.permission, outcome: "asked_before")
            } else {
                setNotificationPromptVisible(true)
                LiveFlowLog.push(.permission, outcome: "prompt_shown")
            }
        @unknown default:
            LiveFlowLog.push(.permission, outcome: "unknown_status")
        }
    }

    func answerNotificationPrompt(allow: Bool) async {
        guard notificationPromptVisible else { return }
        setNotificationPromptVisible(false)
        pushPromptStore.markShown()
        guard allow else {
            LiveFlowLog.push(.permission, outcome: "not_now")
            return
        }
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])
            LiveFlowLog.push(.permission, outcome: granted ? "granted" : "declined")
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        } catch {
            LiveFlowLog.push(.permission, outcome: "request_failed", code: LiveAuthDiagnostics.code(error))
        }
    }

    /// APNs gave this phone a token: register the Matrix pusher for it. The
    /// APNs environment comes from the signed `aps-environment` in the
    /// embedded profile, cross-checked against the build flag; a mismatch
    /// (for example a development-signed Release build) registers nothing.
    /// A rotated token sets the new pusher first and then deletes the old.
    func receiveRemoteNotificationToken(_ data: Data) async {
        guard let current = context else {
            LiveFlowLog.push(.pusher, outcome: "skipped_signed_out")
            return
        }
        LiveFlowLog.push(.apnsRegister, outcome: "token_received")
        let device: MobilePushDevice = UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        let outcome = await push.receive(
            tokenBytes: data,
            build: LivePushEnvironment.build,
            signed: LivePushEnvironment.signed(),
            device: device,
            locale: MobilePushLocale(languageTag: Locale.preferredLanguages.first ?? "vi"),
            using: current.runtime
        )
        switch outcome {
        case let .set(environment, _, previous):
            LiveFlowLog.push(.pusher,
                             outcome: previous == .removalFailed ? "set_previous_remove_failed" : "set",
                             code: environment == .sandbox ? "dev" : "prod")
        case .unchanged:
            break
        case let .refused(reason):
            LiveFlowLog.push(.pusher, outcome: "refused", code: reason.rawValue)
        case .invalidToken:
            LiveFlowLog.push(.pusher, outcome: "failed", code: "invalid_token")
        case .failed:
            LiveFlowLog.push(.pusher, outcome: "failed", code: "transport")
        }
    }

    /// S3: the pusher must not outlive the session it was created for.
    /// Best effort, while the client still authenticates; a failure is a
    /// closed log code and never blocks the sign-out itself.
    func removePushForSignOut(using runtime: MatrixLiveRuntime) async {
        switch await push.signOut(using: runtime) {
        case .removed: LiveFlowLog.push(.pusher, outcome: "removed_on_sign_out")
        case .nothingRegistered: break
        case .removalFailed: LiveFlowLog.push(.pusher, outcome: "sign_out_removal_failed")
        }
    }

    func remoteNotificationRegistrationFailed(_ error: any Error) {
        LiveFlowLog.push(.apnsRegister, outcome: "failed", code: LiveAuthDiagnostics.code(error))
    }

    func observeInvites(on matrix: LiveMatrixSession) {
        matrix.onInvitesChanged = { [weak self, weak matrix] invites in
            guard let self, let matrix, self.liveMatrix === matrix, !self.signOutInProgress else { return }
            let published = Set(invites.map(\.roomID))
            for roomID in self.invitationDeclinesAwaitingReplacement {
                if published.contains(roomID) {
                    self.suppressedInvitationIDs.remove(roomID)
                    self.recordRoomActionFailure(roomID)
                }
            }
            self.invitationDeclinesAwaitingReplacement.removeAll()
            self.suppressedInvitationIDs.formIntersection(published)
            self.acceptKnownInvites(invites, session: matrix)
        }
        matrix.onRoomsChanged = { [weak self, weak matrix] rooms in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            var roomSignature = [String: CanonicalRoomFacts]()
            for room in rooms {
                roomSignature[room.roomID] = CanonicalRoomFacts(encrypted: room.isEncrypted,
                    members: room.memberUserIDs, confirmed: room.membersConfirmed, count: room.memberCount,
                    retired: room.legacyAppBotMove != nil)
            }
            if roomSignature != self.lastCanonicalRoomListSignature {
                self.lastCanonicalRoomListSignature = roomSignature
                self.appBotCanonicalRoomCache.invalidateAll()
            }
            self.invalidateCachedRosterPreviews(using: matrix, rooms: rooms)
            if matrix.roomRosterProvenance == .synced {
                self.roomPublicationRevision &+= 1
                if let accountID = self.context?.runtime.ticket.session.userID {
                    LastPersonalChatStore(matrixUserID: accountID).pruneExitedRooms(membership: matrix.roomMembership)
                }
                self.reconcileRoomMutations(with: rooms, revision: self.roomPublicationRevision)
            }
            self.requestHandles(for: rooms.filter { $0.isDirect }.flatMap(\.memberUserIDs))
            self.reconcileFounderBindingFromKnownMarker()
            self.notesSelfRoomsChanged(rooms)
            self.reconcileRetiredCaptureRooms(rooms: rooms, matrix: matrix)
            self.refreshConversationIdentity()
            self.aiConsentInputsChanged()
        }
        matrix.onRoomMutationAcknowledged = { [weak self, weak matrix] id in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.roomPublicationRevision &+= 1
            self.reconcileRoomMutations(with: matrix.rooms, revision: self.roomPublicationRevision, acknowledgedRoomID: id)
        }
        matrix.sendQueueWakeScope = { [weak self, weak matrix] readsServer in
            guard let self, let matrix, self.liveMatrix === matrix else { return .rooms([]) }
            return await self.aiConsentSendQueueScope(readsServer: readsServer)
        }
        matrix.onSessionInvalid = { [weak self, weak matrix] in
            guard let self, let matrix else { return }
            self.deliverRefusal(matrix.runtime)
        }
        matrix.onRosterAuthorizationWithdrawn = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.withdrawRosterDisplay()
        }
        matrix.onSessionReady = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.wakeCaptureWork()
            if self.conversationAttachSession === matrix, self.conversationAttachEpoch == matrix.sessionEpoch,
               let roomID = self.conversation?.roomID {
                self.observeConversationLook(on: matrix, roomID: roomID)
            } else {
                self.attachConversation()
            }
            self.scheduleSessionAccountDataRefresh(for: matrix, includeFullBootstrap: true)
        }
        matrix.onInitialSyncCompleted = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.captureSyncObserved(matrix)
            // Once per Matrix session (sign-in or launch), after the first
            // sync: the account's silent rule for the chips signal. Off the
            // main actor and best effort; a failure retries next session.
            let client = matrix.runtime.client
            Task.detached(priority: .utility) {
                let outcome = await ChatChipsPushRuleSetup.ensure(client: client)
                await MainActor.run { LiveFlowLog.push(.chipsRule, outcome: outcome.rawValue) }
            }
            let key = (session: ObjectIdentifier(matrix), epoch: matrix.sessionEpoch)
            if self.sessionAccountDataRefreshed?.session != key.session
                || self.sessionAccountDataRefreshed?.epoch != key.epoch {
                self.scheduleSessionAccountDataRefresh(for: matrix, includeFullBootstrap: false)
            }
        }
        matrix.onSyncHealthChanged = { [weak self, weak matrix] healthy in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.modelBootstrapStore.isOffline = !healthy
            if !healthy {
                self.setFirstRunVerifiedRoomID(nil)
                self.firstRunVerificationEpoch &+= 1
                if self.firstRunMarker != .answered {
                    self.firstRunMarkerCoordinator?.reset()
                    self.firstRunMarkerCoordinator = nil
                    self.setFirstRunMarker(.unknown)
                }
            } else {
                let openRoomID = self.conversation?.roomID
                Task { @MainActor [weak self] in
                    await self?.refreshFirstRunMarker(forOpenedRoomID: openRoomID)
                }
            }
        }
        matrix.onSyncRecovered = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.captureSyncObserved(matrix)
            self.retiredCaptureRoomCache.clearRetryCooldowns()
            self.reconcileRetiredCaptureRooms(rooms: matrix.rooms, matrix: matrix)
            self.conversation?.resumeAfterReconnect()
            // RD-9: the network is back; Drive uploads paused offline resume
            // once Drive confirms the connection for this same account.
            let drive = self.drive
            Task { @MainActor in await drive.networkRecovered() }
            let startingEpoch = matrix.sessionEpoch
            let startingUserID = self.context?.runtime.ticket.session.userID
            let openRoomID = self.conversation?.roomID
            Task { @MainActor [weak self, weak matrix] in
                await self?.refreshFirstRunMarker(forOpenedRoomID: openRoomID)
                await self?.refreshFounderChat()
                // REL-B2: another device may have answered while offline.
                await self?.reconcileAIProviderConsent()
                // REQ-MOBILE-RELAY-10X-FULL-01: recheck live Matrix session, account identity,
                // and active room AFTER awaits before recovering stale/degraded model state.
                guard let self, let matrix,
                      self.liveMatrix === matrix,
                      matrix.sessionEpoch == startingEpoch,
                      case .signedIn = self.stage,
                      let startingUserID,
                      self.context?.runtime.ticket.session.userID == startingUserID,
                      self.modelBootstrapStore.accountID == startingUserID else { return }
                guard self.canLoadDomains else { return }
                if self.domainReadScheduler.isPushHydrationActive(
                    pendingDeepLink: self.widgetRouter.pendingDeepLinkRoomID != nil, at: .now
                ) {
                    self.scheduleTier1DomainReads()
                    return
                }
                let activePrincipal = self.conversation.flatMap { self.agentForRoom($0.roomID)?.principal }
                await self.modelBootstrapStore.recoverOnReconnect(
                    activeAgentPrincipals: activePrincipal.map { [$0] } ?? []
                )
            }
        }
        matrix.onForegroundReturn = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            // RD-9: Drive uploads paused offline resume once Drive confirms
            // the connection for this same account.
            let drive = self.drive
            Task { @MainActor in await drive.networkRecovered() }
            // The scene relay owns the domain refresh, even when it finishes
            // before this lifecycle's active event. Only reconcile consent here.
            Task { @MainActor [weak self] in
                guard let self, self.liveMatrix === matrix, !self.signOutInProgress else { return }
                await self.reconcileAIProviderConsent()
            }
        }
    }

    private func scheduleSessionAccountDataRefresh(for matrix: LiveMatrixSession, includeFullBootstrap: Bool) {
        sessionAccountDataTask?.cancel()
        let key = (session: ObjectIdentifier(matrix), epoch: matrix.sessionEpoch)
        sessionAccountDataRefreshed = key
        sessionAccountDataTask = Task { @MainActor [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix,
                  matrix.sessionEpoch == key.epoch, !Task.isCancelled else { return }
            if includeFullBootstrap {
                async let share = self.refreshShareActivity()
                async let pointers = self.refreshAppBotPointers()
                async let shortcuts = self.refreshAppShortcuts()
                async let firstRun = self.refreshFirstRunMarker()
                async let founder = self.refreshFounderChat()
                async let consent = self.reconcileAIProviderConsent()
                async let retired = self.refreshRetiredCaptureRoomAccountData(matrix: matrix)
                _ = await (share, pointers, shortcuts, firstRun, founder, consent, retired)
            } else {
                async let shortcuts = self.refreshAppShortcuts()
                async let firstRun = self.refreshFirstRunMarker()
                async let founder = self.refreshFounderChat()
                async let consent = self.reconcileAIProviderConsent()
                async let retired = self.refreshRetiredCaptureRoomAccountData(matrix: matrix)
                _ = await (shortcuts, firstRun, founder, consent, retired)
            }
        }
    }

    /// 0.20 agent and bot rooms arrive as invites. Accept those whose inviter
    /// is one of the owner's agents or a catalog bot; leave every other
    /// invite alone. Each invite is tried once per session.
    func acceptKnownInvites(_ invites: [LiveMatrixInvite], session: LiveMatrixSession) {
        guard liveMatrix === session, !signOutInProgress, session.isReady, !invites.isEmpty else { return }
        var known = catalogBotUserIDs
        for agent in agentsRead.value?.agents ?? [] {
            if let user = agent.matrixUser?.rawValue { known.insert(user) }
        }
        for invite in invites where !roomCreation.attemptedInvites.contains(invite.roomID) {
            guard MobileInvitePolicy.shouldAutoAccept(inviterID: invite.inviterID,
                                                      knownAgentAndBotUserIDs: known,
                                                      roomType: invite.roomType) else {
                // Never insert unattempted invites into `attemptedInvites`:
                // stale pre-background `/agents` or `/apps` may not include a
                // newly created assistant yet, so later refreshes must still
                // auto-accept it once the catalog updates.
                if agentsRead.value != nil, appsRead.value != nil,
                   roomCreation.loggedPersonInvites.insert(invite.roomID).inserted {
                    LiveFlowLog.roster(.invite, outcome: "left_for_person", roomID: invite.roomID)
                }
                continue
            }
            roomCreation.attemptedInvites.insert(invite.roomID)
            Task { @MainActor [weak self, weak session] in
                guard let self, let session, self.liveMatrix === session, !self.signOutInProgress else { return }
                guard session.isReady, session.roomMembership(invite.roomID) == .invited,
                      session.invites.contains(where: { $0.roomID == invite.roomID && $0.inviterID == invite.inviterID })
                else {
                    self.roomCreation.attemptedInvites.remove(invite.roomID)
                    return
                }
                let joined = await session.acceptInvite(roomID: invite.roomID)
                guard self.liveMatrix === session, !self.signOutInProgress else { return }
                LiveFlowLog.roster(.invite, outcome: joined ? "auto_joined" : "join_failed",
                                   roomID: invite.roomID)
                if !joined { self.roomCreation.attemptedInvites.remove(invite.roomID) }
            }
        }
    }

    func pruneRevealedHiddenRooms() {
        guard let rooms = liveMatrix?.rooms, !rooms.isEmpty else { return }
        var timestamps = [String: UInt64?]()
        for room in rooms { timestamps[room.roomID] = room.latestTimestamp }
        let revealed = hiddenRooms.pruneRevealed(latestTimestamps: timestamps)
        guard !revealed.isEmpty else { return }
        hiddenRoomStore?.save(hiddenRooms)
        for roomID in revealed {
            LiveFlowLog.botRoom(.unhide, outcome: "new_message", roomID: roomID)
        }
    }

    // MARK: Founder chat

    /// Applies the last good official-accounts answer. A different named
    /// Founder invalidates every binding from the previous one; a failed read
    /// keeps the last good answer and is never treated as "no Founder".
    func applyFounderRead() {
        let founder = founderUserID
        guard founder != founderBoundUserID else { return }
        founderBoundUserID = founder
        setFounderRoomID(nil)
        founderDraftOpen.reset()
        setFounderDraftAvailable(false)
        setFounderAvatarURL(nil)
        founderChatMarker = .unknown
        founderUnrecordedRoomID = nil
    }

    func resetFounderState() {
        setFounderRoomID(nil)
        founderDraftOpen.reset()
        setFounderDraftAvailable(false)
        setFounderAvatarURL(nil)
        founderBoundUserID = nil
        founderChatMarker = .unknown
        founderUnrecordedRoomID = nil
    }

    /// The person's explicit Contact us. It opens a usable chat or replaces a
    /// record whose chat was left. It is the only path that may create after a
    /// record exists, and it uses the same canonical recipe and fences.
    func contactFounder() async -> String? {
        if founderEnsureInFlight {
            let deadline = Date().addingTimeInterval(6)
            while founderEnsureInFlight, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !founderEnsureInFlight else { return founderRoomID }
        }
        founderEnsureInFlight = true
        defer { founderEnsureInFlight = false }

        guard case .signedIn = stage,
              let current = context,
              let matrix = liveMatrix,
              let founder = founderUserID,
              founder != current.runtime.ticket.session.userID,
              FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync) else {
            return nil
        }
        let generation = appAccountGeneration
        let marker = await current.runtime.founderChatMarker(canReadCachedAccountData: true)
        guard founderContextCurrent(current, matrix, generation) else { return nil }
        founderChatMarker = marker

        if case .absent = marker, let pending = founderUnrecordedRoomID {
            if await retryPendingFounderMarker(pending, founder: founder, current: current,
                                               matrix: matrix, generation: generation) {
                return pending
            }
            return nil
        }

        let usability = await founderMarkerRoomUsability(marker, founder: founder, current: current)
        guard founderContextCurrent(current, matrix, generation) else { return nil }
        switch MobileFounderPolicy.explicitAction(
            founder: founder,
            marker: marker,
            ownUserID: current.runtime.ticket.session.userID,
            sessionReady: matrix.isReady,
            completedInitialSync: matrix.hasCompletedInitialSync,
            existingRoomUsability: usability
        ) {
        case let .bindExisting(roomID):
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
            return roomID
        case .createReplacement:
            guard let roomID = await establishFounderRoom(founder: founder, current: current,
                                                          matrix: matrix, generation: generation) else {
                return nil
            }
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
            return roomID
        case .unavailable, .founderMode, .wait:
            return nil
        }
    }

    /// Reads the canonical account marker and binds a chat that already exists. It never
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
    /// the server's default it only offers the roster's local draft. Called on the existing
    /// sign-in/foreground/session-ready refreshes and on first-sync completion; never from a
    /// background ticker.
    func refreshFounderChat() async {
        guard !founderEnsureInFlight else { return }
        founderEnsureInFlight = true
        defer { founderEnsureInFlight = false }
        await performFounderEnsure()
    }

    private func performFounderEnsure() async {
        guard case .signedIn = stage,
              let current = context,
              let matrix = liveMatrix,
              let founder = founderUserID,
              founder != current.runtime.ticket.session.userID,
              FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync) else {
            return
        }
        let generation = appAccountGeneration
        let marker = await current.runtime.founderChatMarker(canReadCachedAccountData: true)
        guard founderContextCurrent(current, matrix, generation) else { return }
        founderChatMarker = marker

        if case .absent = marker, let pending = founderUnrecordedRoomID {
            _ = await retryPendingFounderMarker(pending, founder: founder, current: current,
                                                matrix: matrix, generation: generation)
            return
        }

        let usability = await founderMarkerRoomUsability(marker, founder: founder, current: current)
        guard founderContextCurrent(current, matrix, generation) else { return }
        setFounderDraftAvailable(false)
        switch MobileFounderPolicy.autoAction(
            founder: founder,
            roster: officialAccountsRead.value?.founderRoster,
            marker: marker,
            ownUserID: current.runtime.ticket.session.userID,
            sessionReady: matrix.isReady,
            completedInitialSync: matrix.hasCompletedInitialSync,
            existingRoomUsability: usability
        ) {
        case let .bindExisting(roomID):
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
        case .draft:
            // The roster's local draft row; nothing exists on the server yet.
            setFounderRoomID(nil)
            setFounderAvatarURL(nil)
            setFounderDraftAvailable(true)
        case .decline, .suppressed, .unavailable, .founderMode:
            setFounderRoomID(nil)
            setFounderAvatarURL(nil)
            setFounderDraftAvailable(false)
        case .wait:
            // Unknown/pre-sync never creates and never replaces the last good
            // binding established by an earlier completed read.
            break
        }
    }

    /// A room created before its account marker could be written. The marker
    /// write is retried on the next readiness callback; no second room is made.
    private func retryPendingFounderMarker(_ roomID: String, founder: String,
                                           current: Context, matrix: LiveMatrixSession,
                                           generation: UInt64) async -> Bool {
        do {
            try await current.runtime.writeFounderChatMarker(
                founder: founder, roomID: roomID,
                atMilliseconds: Int64(Date().timeIntervalSince1970 * 1_000)
            )
            guard founderContextCurrent(current, matrix, generation) else { return false }
            founderUnrecordedRoomID = nil
            founderChatMarker = .present(founder: founder, roomID: roomID)
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
            return true
        } catch {
            guard founderContextCurrent(current, matrix, generation) else { return false }
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
            LiveFlowLog.creation(.founder, outcome: "marker_refused", code: "account_data")
            return false
        }
    }

    private enum FounderRoomPortFailure: Error { case stale }

    /// The one adapter from the package-testable establishment state machine
    /// to this account's current SDK runtime and phone-hidden-room ledger.
    @MainActor
    private final class FounderRoomRuntimePort: MobileFounderPolicy.FounderRoomPort {
        unowned let owner: LiveAppModel
        let current: Context
        let matrix: LiveMatrixSession
        let generation: UInt64

        init(owner: LiveAppModel, current: Context, matrix: LiveMatrixSession,
             generation: UInt64) {
            self.owner = owner
            self.current = current
            self.matrix = matrix
            self.generation = generation
        }

        private var isCurrent: Bool {
            owner.founderContextCurrent(current, matrix, generation)
        }

        func serverMarker(anchorRoomID: String?) async -> MobileFounderPolicy.ChatMarker {
            var anchors = [String]()
            if let anchorRoomID { anchors.append(anchorRoomID) }
            if let recorded = owner.founderChatMarker.readableRoomID { anchors.append(recorded) }
            anchors.append(contentsOf: matrix.rooms.map(\.roomID))
            var seen = Set<String>()
            for roomID in anchors where seen.insert(roomID).inserted {
                let marker = await current.runtime.fetchFounderChatMarker(roomID: roomID)
                guard isCurrent else { return .unknown }
                if marker != .unknown { return marker }
            }
            return .unknown
        }

        func roomUsability(roomID: String, founder: String) async
            -> MobileFounderPolicy.RoomUsability {
            let value = await current.runtime.founderRoomUsability(roomID: roomID,
                                                                   founder: founder)
            return isCurrent ? value : .unknown
        }

        func adoptableRoomID(founder: String, ownUserID: String) async -> String? {
            let candidateRoomIDs = matrix.rooms
                .filter {
                    $0.memberCount <= 2
                        && ($0.memberUserIDs.isEmpty || $0.memberUserIDs.contains(founder))
                }
                .map(\.roomID)
            let roomID = await current.runtime.adoptableFounderRoom(
                founder: founder, ownUserID: ownUserID,
                candidateRoomIDs: candidateRoomIDs
            )
            return isCurrent ? roomID : nil
        }

        func createRoom(founder: String) async throws -> String {
            guard isCurrent else { throw FounderRoomPortFailure.stale }
            let roomID = try await current.runtime.createFounderChat(founder: founder)
            guard isCurrent else { throw FounderRoomPortFailure.stale }
            return roomID
        }

        func writeMarker(founder: String, roomID: String) async throws {
            guard isCurrent else { throw FounderRoomPortFailure.stale }
            try await current.runtime.writeFounderChatMarker(
                founder: founder, roomID: roomID,
                atMilliseconds: Int64(Date().timeIntervalSince1970 * 1_000)
            )
            guard isCurrent else { throw FounderRoomPortFailure.stale }
        }

        func rememberDirect(founder: String, roomID: String) async {
            guard isCurrent else { return }
            await matrix.rememberFounderDirect(roomID: roomID, founderUserID: founder)
        }

        func ownMessageState(roomID: String, ownUserID: String) async
            -> MobileFounderPolicy.OwnMessageState {
            _ = await owner.waitForFounderRoom(roomID, matrix: matrix, current: current,
                                               generation: generation)
            guard isCurrent,
                  let room = matrix.rooms.first(where: { $0.roomID == roomID }) else {
                return .unknown
            }
            if room.latestText == nil, room.latestPreviewContent == .none {
                return .absent
            }
            if room.latestSenderID == ownUserID {
                return .present
            }
            return .unknown
        }

        func leaveAndForget(roomID: String) async -> Bool {
            guard isCurrent else { return false }
            return await matrix.leaveAndForgetFounderRoom(roomID: roomID)
        }

        func hide(roomID: String) {
            guard isCurrent else { return }
            owner.hideFounderRaceLoser(roomID, matrix: matrix)
        }
    }

    /// Desktop's authoritative ensure recipe, executed through the fakeable
    /// port above. The server marker is read before any create and again after
    /// the write; only a proved message-free created loser is left+forgotten.
    private func establishFounderRoom(founder: String, current: Context,
                                      matrix: LiveMatrixSession, generation: UInt64) async -> String? {
        let port = FounderRoomRuntimePort(owner: self, current: current,
                                          matrix: matrix, generation: generation)
        let result = await MobileFounderPolicy.establishRoom(
            founder: founder,
            ownUserID: current.runtime.ticket.session.userID,
            port: port
        )
        guard founderContextCurrent(current, matrix, generation) else { return nil }
        switch result {
        case let .ready(roomID):
            founderUnrecordedRoomID = nil
            founderChatMarker = .present(founder: founder, roomID: roomID)
            _ = await waitForFounderRoom(roomID, matrix: matrix, current: current,
                                         generation: generation)
            return roomID
        case let .unrecorded(roomID):
            LiveFlowLog.creation(.founder, outcome: "marker_refused", code: "account_data")
            founderUnrecordedRoomID = roomID
            founderChatMarker = .present(founder: founder, roomID: roomID)
            _ = await waitForFounderRoom(roomID, matrix: matrix, current: current,
                                         generation: generation)
            return roomID
        case .failed:
            LiveFlowLog.creation(.founder, outcome: "room_refused", code: "matrix")
            return nil
        case .declined:
            setFounderRoomID(nil)
            setFounderAvatarURL(nil)
            return nil
        case .wait:
            return nil
        }
    }

    private func hideFounderRaceLoser(_ roomID: String, matrix: LiveMatrixSession) {
        let latest = matrix.rooms.first(where: { $0.roomID == roomID })?.latestTimestamp
        let now = UInt64(max(0, Date().timeIntervalSince1970 * 1_000))
        hiddenRooms.hide(roomID: roomID, latestTimestamp: latest, nowMillis: now)
        hiddenRoomStore?.save(hiddenRooms)
        discardRoomDrafts(roomID)
        if conversation?.roomID == roomID { closeConversation() }
        LiveFlowLog.creation(.founder, outcome: "race_loser_hidden", code: "message_state")
    }

    private func waitForFounderRoom(_ roomID: String, matrix: LiveMatrixSession,
                                    current: Context, generation: UInt64) async -> Bool {
        await matrix.waitForRoomUpdate(
            timeout: .seconds(5),
            stillCurrent: { [weak self, weak matrix] in
                guard let self, let matrix else { return false }
                return self.founderContextCurrent(current, matrix, generation)
            },
            match: { [weak matrix] in
                matrix?.rooms.contains(where: { $0.roomID == roomID }) == true ? true : nil
            }
        ) ?? false
    }

    private func founderMarkerRoomUsability(_ marker: MobileFounderPolicy.ChatMarker,
                                            founder: String, current: Context)
        async -> MobileFounderPolicy.RoomUsability {
        guard let roomID = marker.readableRoomID else { return .unusable }
        return await current.runtime.founderRoomUsability(roomID: roomID, founder: founder)
    }

    private func bindFounderRoom(_ roomID: String, founder: String, current: Context,
                                 matrix: LiveMatrixSession, generation: UInt64) {
        guard founderContextCurrent(current, matrix, generation) else { return }
        setFounderRoomID(roomID)
        setFounderDraftAvailable(false)
        setFounderAvatarURL(matrix.rooms.first(where: { $0.roomID == roomID })?.avatarURL)
        founderBoundUserID = founder
        if founderChatMarker.readableRoomID != roomID
            || founderChatMarker.readableFounder != founder {
            founderChatMarker = .present(founder: founder, roomID: roomID)
        }
        guard matrix.rooms.contains(where: { $0.roomID == roomID }) else { return }
        Task { @MainActor [weak self, weak matrix] in
            guard let self, let matrix else { return }
            let members = await matrix.members(roomID: roomID)
            guard self.liveMatrix === matrix,
                  self.context?.runtime === current.runtime,
                  self.appAccountGeneration == generation,
                  self.founderRoomID == roomID else { return }
            if let avatar = members?.first(where: { $0.userID == founder })?.avatarURL {
                self.setFounderAvatarURL(avatar)
            }
        }
    }

    private func founderContextCurrent(_ current: Context, _ matrix: LiveMatrixSession,
                                       _ generation: UInt64) -> Bool {
        guard case .signedIn = stage else { return false }
        return context?.runtime === current.runtime
            && liveMatrix === matrix
            && appAccountGeneration == generation
            && FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync)
    }

    /// A room publication can arrive after the marker read. Re-bind from the
    /// marker already observed; never perform a new account-data or network
    /// read from this callback.
    private func reconcileFounderBindingFromKnownMarker() {
        guard case .signedIn = stage, let matrix = liveMatrix,
              let founder = founderUserID else { return }
        guard founderChatMarker.readableFounder == founder,
              let roomID = founderChatMarker.readableRoomID else {
            if founderChatMarker.hasRecord {
                setFounderRoomID(nil)
                setFounderAvatarURL(nil)
            }
            return
        }
        if matrix.rooms.contains(where: { $0.roomID == roomID }) {
            if founderRoomID != roomID {
                setFounderRoomID(roomID)
                setFounderAvatarURL(nil)
            }
        } else if founderRoomID == roomID {
            setFounderRoomID(nil)
            setFounderAvatarURL(nil)
        }
    }

    // MARK: Tier 2 Lazy On-Demand Domain Reads

    /// Explicit pull-to-refresh on Store/Discover: refreshes Tier 0/1 product state
    /// and forces fresh Store catalog + Wallet reads in parallel.
    func refreshStoreSurface() async {
        async let product: Void = refreshProduct()
        async let storeAndWallet: Void = ensureStoreAndWalletLoaded(force: true)
        _ = await (product, storeAndWallet)
    }

    /// Tier 2 lazy loader for Store/Discover: fetches Store catalog and Wallet on demand,
    /// TTL-gated so repeated tab switches do not spam HTTP.
    func ensureStoreAndWalletLoaded(force: Bool = false) async {
        await ensureLazyStoreOrWallet(pipelines: [.storeCatalog, .wallet], force: force)
    }

    /// Tier 2 lazy loader for Wallet / Billing / Top-Up surfaces.
    func ensureWalletLoaded(force: Bool = false) async {
        await ensureLazyStoreOrWallet(pipelines: [.wallet], force: force)
    }

    private func ensureLazyStoreOrWallet(pipelines: Set<DomainReadScheduler.Pipeline>, force: Bool) async {
        guard canLoadDomains, !Task.isCancelled else { return }
        let account = accountScopeGeneration
        if domainClient == nil {
            guard !isRefreshingProduct, !isRefreshingDomainOnForeground else { return }
            await restoreDomainAccessSilentlyIfNeeded()
        }
        guard canLoadDomains, accountScopeGeneration == account, !Task.isCancelled else { return }
        guard let client = domainClient else {
            if pipelines.contains(.storeCatalog) { storeCatalogRead.fail(.unavailable) }
            if pipelines.contains(.wallet) { walletRead.fail(.unavailable) }
            return
        }
        let catalog: Task<Void, Never>?
        if pipelines.contains(.storeCatalog) {
            catalog = lazyRead(.storeCatalog, force: force) { model in
                if model.storeCatalogRead.value == nil { model.storeCatalogRead.clear() }
                let result = await model.readStoreCatalog(using: client)
                guard !Task.isCancelled else { return false }
                model.apply(result, to: &model.storeCatalogRead)
                return model.storeCatalogRead.condition == .fresh
            }
        } else {
            catalog = nil
        }
        if pipelines.contains(.wallet) {
            await lazyRead(.wallet, force: force) { model in
                if model.walletRead.value == nil { model.walletRead.clear() }
                let request = model.beginWalletRefresh()
                let result = await model.readWallet(using: client)
                guard !Task.isCancelled else { return false }
                model.applyWalletRefresh(result, request: request, client: client)
                return model.walletRead.condition == .fresh && request == model.walletRefreshGeneration
            }?.value
        }
        await catalog?.value
    }

    /// The model owns shared reads. A disappearing view may stop waiting but
    /// only a scope change cancels the flight for all of its consumers.
    private func lazyRead(_ pipeline: DomainReadScheduler.Pipeline, force: Bool,
                          read: @escaping @MainActor (LiveAppModel) async -> Bool) -> Task<Void, Never>? {
        if let task = lazyReads[pipeline] { return task }
        guard domainReadScheduler.beginLazy(pipeline, at: .now, force: force) else { return nil }
        let fence = domainReadScheduler.fence
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let succeeded = await read(self)
            guard !Task.isCancelled, self.domainReadScheduler.isCurrent(fence) else { return }
            self.lazyReads[pipeline] = nil
            self.domainReadScheduler.complete(pipeline, succeeded: succeeded, fence: fence, at: .now)
        }
        lazyReads[pipeline] = task
        return task
    }

    var lookGalleryLoading: Bool {
        nativeDisplay.lookGallery.entry == nil && nativeDisplay.lookGallery.condition == .refreshing
    }

    var legacyLookVersions: [String] {
        (appsRead.value?.apps ?? []).filter { $0.hasSurface && !$0.hasLookProjection }
            .map { $0.appVersionID.rawValue }
    }

    func ensureLookGalleryLoaded(includeLegacyAppWorkspaces: Bool, force: Bool = false) async {
        guard canLoadDomains, !Task.isCancelled else { return }
        let account = accountScopeGeneration
        if domainClient == nil, force, !isRefreshingProduct, !isRefreshingDomainOnForeground {
            await restoreDomainAccessSilentlyIfNeeded()
        }
        guard canLoadDomains, accountScopeGeneration == account, !Task.isCancelled, let client = domainClient else { return }
        let gallery = lazyRead(.lookGallery, force: force) { model in
            let request = model.nativeDisplay.begin(.lookGallery)
            let result: Result<[LookPack], NativeDisplayRefresh.Condition>
            do {
                if let gallery = try await client.lookGallery() { result = .success(gallery.items) }
                else { result = .failure(.unavailable) }
            } catch { result = .failure(model.displayCondition(for: error)) }
            guard !Task.isCancelled, model.nativeDisplay.finishLookGallery(result, request: request)
            else { return false }
            if case .success = result { return true }
            return false
        }
        if includeLegacyAppWorkspaces { await ensureLegacyRoomLook(force: force) }
        await gallery?.value
    }

    func ensureLegacyRoomLook(force: Bool = false) async {
        if canLoadDomains, let client = domainClient, let catalog = appsRead.value, !legacyLookVersions.isEmpty {
            await lazyRead(.appWorkspaces, force: force) { model in
                await model.appWorkspaceReads.loadLegacyLooks(catalog, fetch: client.appWorkspace(slug:))
            }?.value
        }
    }

    /// Publishes one catalog read (the domain reads' and the panel's
    /// catalog-only refresh): the roster, workspace and provider facts that
    /// follow the catalog, and an onboarding attempt the new catalog no longer matches.
    func publishAppCatalog(_ appsResult: Result<AppCatalogResponse, NativeDisplayRefresh.Condition>,
                                   account: UUID, client domainClient: NativeDomainClient,
                                   catalogRevision: UInt64) {
        appBotCanonicalRoomCache.invalidateAll()
        switch appsResult {
        case .success(let catalog):
            let previousVersions = legacyLookVersions
            appsRead.receive(catalog)
            if previousVersions != legacyLookVersions {
                lazyReads.removeValue(forKey: .appWorkspaces)?.cancel()
                domainReadScheduler.complete(.appWorkspaces, succeeded: false, fence: domainReadScheduler.fence, at: .now)
            }
            appCatalogPublishSerial &+= 1
            appWorkspaceReads.updateCatalog(catalog)
            if let roomID = conversation?.roomID { loadOpenRoomDomains(roomID) }
            if let liveMatrix { acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
            try? providerRoomStarts.reconcile(account: account, catalog: catalog)
            refreshFulfilledProviderNotices(catalog: catalog, client: domainClient, catalogRevision: catalogRevision)
        case .failure(.denied):
            appsRead.clear()
            appsRead.fail(.unavailable)
            appWorkspaceReads.updateCatalog(nil, withdrawDisplay: true)
        case .failure(.offline): appsRead.fail(.offline)
        case .failure(.unavailable): appsRead.fail(.unavailable)
        case .failure: appsRead.fail(.failed)
        }
        if let attempt = appOnboardingAttempt, !appOnboardingCatalogMatches(attempt) {
            appOnboardingTask?.cancel()
            appLinkPresenter?.cancel()
            failAppOnboarding(attempt.id)
        }
        if let directAttempt = activeBotAPIDirectStart,
           directAttempt.session.map({
               !isEligibleForBotAPIDirectStart(pinned: directAttempt.app, session: $0,
                                               generation: directAttempt.generation)
           }) ?? true {
            activeBotAPIDirectStart = nil
            if appOnboardingTaskID == directAttempt.id {
                appOnboardingTaskID = nil
            }
            appOnboardingTask?.cancel()
            appOnboardingTask = nil
        }
        refreshConversationIdentity()
    }

    /// Account-settings panel (iOS slice 1 review R1 P2-3): the catalog alone,
    /// under the same revision fencing as the domain reads, so a Disconnect or
    /// Withdraw's follow-up never waits on the roster, store or wallet. A new
    /// revision begins first, so a read begun before the action can no longer
    /// publish. True when a fresh catalog was published by this read.
    func refreshAppCatalogOnly() async -> Bool {
        let catalogRevision = appCatalogRefresh.begin()
        guard let domainClient, let current = context, case .signedIn = stage, !signOutInProgress else {
            return false
        }
        let generation = appAccountGeneration
        let serial = appCatalogPublishSerial
        let result = await readApps(using: domainClient)
        guard !Task.isCancelled, self.domainClient === domainClient, context?.runtime === current.runtime,
              appAccountGeneration == generation, !signOutInProgress,
              appCatalogRefresh.canPublish(catalogRevision) else { return false }
        publishAppCatalog(result, account: current.installation.id, client: domainClient,
                          catalogRevision: catalogRevision)
        return appCatalogPublishSerial != serial
    }

    @discardableResult
    func refreshAgentRoster(using client: NativeDomainClient) async -> AgentsResponse? {
        guard let current = context, domainClient === client, !signOutInProgress,
              let request = nativeDisplay.begin(.roster) else { return nil }
        let report = ownerTimeZone.report(deviceTimeZone: TimeZone.autoupdatingCurrent.identifier)
        let result: Result<AgentsResponse, NativeDisplayRefresh.Condition>
        do {
            let read = try await client.agents(timeZone: report?.zone)
            guard context?.runtime === current.runtime, domainClient === client,
                  !signOutInProgress, !Task.isCancelled else {
                return nil
            }
            ownerTimeZone.record(report, acknowledgement: read.timeZoneAck)
            let retired = assistantRoster.retiredIDs.union(read.response.agents.flatMap { agent in
                (agent.retiredAgents ?? []).map(\.id)
            })
            result = .success(read.response.retiring(retired))
        } catch {
            // A missing collection endpoint is not an assistant deletion or
            // an authorization refusal. Keep the last authorized projection.
            if case let .http(http)? = error as? NativeDomainClientFailure, http.response.error == .notFound {
                result = .failure(.unavailable)
            } else {
                result = .failure(displayCondition(for: error))
            }
        }
        guard context?.runtime === current.runtime, context?.installation == current.installation,
              domainClient === client, !signOutInProgress, liveMatrix?.rosterAuthorizationWithdrawn != true,
              nativeDisplay.finishRoster(result, request: request) else {
            return nil
        }
        switch result {
        case .success(let response):
            let resumingWithdrawnRoster = rosterAccessWithdrawn
            if resumingWithdrawnRoster { liveMatrix?.resumeRosterDisplay() }
            rosterAccessWithdrawn = false
            if resumingWithdrawnRoster { syncWidgetPublisherAuthorization() }
            if chatListSnapshotScope == nil { activateDisplayScopes(current) }
            assistantRoster.apply(response.agents)
            for row in savedChatList ?? [] where row.isAssistantConversation && snapshotAssistantRetired(row) {
                retiredAssistantRoomIDs.insert(row.roomID)
            }
            if let liveMatrix { invalidateCachedRosterPreviews(using: liveMatrix, rooms: liveMatrix.rooms) }
            agentsRead.receive(response)
            assistantTurnStopUnavailable.removeAll()
            syncPrimaryCaptureDestinationCache()
            if captureSession != nil { wakeCaptureWork() }
        case .failure(.denied):
            withdrawRosterDisplay()
            agentsRead.fail(.unavailable)
        case .failure(.offline): agentsRead.fail(.offline); return nil
        case .failure(.unavailable): agentsRead.fail(.unavailable); return nil
        case .failure: agentsRead.fail(.failed); return nil
        }
        assistantProjections.reconcileAssistants(assistantDisplayRoster.entry?.value ?? [])
        if let liveMatrix { acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
        refreshConversationIdentity()
        aiConsentInputsChanged()
        configureCommerceTargets(client: client, accountID: current.runtime.ticket.session.userID)
        return try? result.get()
    }

    func configureCommerceTargets(client: NativeDomainClient, accountID: String) {
        let targets = (agentsRead.value?.agents ?? []).filter { $0.status == .active }.map { agent in
            LiveStoreCommerce.Target(id: agent.id, principal: agent.principal, name: agent.displayName,
                roomID: liveMatrix?.rooms.first(where: { agentForRoom($0.roomID)?.id == agent.id })?.roomID)
        }
        storeCommerce.configure(account: accountID, client: client, targets: targets) { [weak self] in
            guard let self, self.context?.runtime.ticket.session.userID == accountID else { return false }
            return self.betaFeatures
        }
    }

    private func displayCondition(for error: any Error) -> NativeDisplayRefresh.Condition {
        if context?.runtime.ticket.usesCombinedGrant == true,
           case let .http(failure)? = error as? NativeDomainClientFailure, failure.response.error.status == 401 {
            return .unavailable
        }
        if NativeDisplaySnapshots.wasWithdrawn(error) { return .denied }
        switch domainCondition(for: error, value: AgentsResponse.self) {
        case .offline: return .offline
        case .unavailable: return .unavailable
        default: return .failed
        }
    }

    func readApps(using client: NativeDomainClient) async -> Result<AppCatalogResponse, NativeDisplayRefresh.Condition> {
        guard domainClient === client, let runtime = context?.runtime else { return .failure(.unavailable) }
        let generation = appAccountGeneration
        do {
            let catalog = try await client.apps()
            // Even a response superseded for display is positive bot evidence.
            if context?.runtime === runtime, generation == appAccountGeneration, !signOutInProgress {
                botIdentityCache = botIdentityCacheStore.absorb(
                    catalogBotUserIDs: catalog.apps.compactMap { $0.bot?.userID.rawValue },
                    scope: Self.botIdentityScope(runtime)
                )
            }
            return .success(catalog)
        } catch { return .failure(displayCondition(for: error)) }
    }

    func readOfficialAccounts(if shouldRead: Bool, using client: NativeDomainClient)
        async -> OfficialAccountsAttempt? {
        guard shouldRead else { return nil }
        do {
            return .completed(.success(try await client.officialAccounts()),
                              retryAfterSeconds: nil)
        } catch is CancellationError {
            return .abandoned
        } catch let error as URLError where error.code == .cancelled {
            return .abandoned
        } catch let failure as NativeDomainClientFailure where failure == .cancelled {
            return .abandoned
        } catch {
            let retryAfter: Int64? = if case let .http(http)? = error as? NativeDomainClientFailure,
                                         http.response.error == .rateLimited {
                http.retryAfterSeconds
            } else {
                nil
            }
            return .completed(
                .failure(domainCondition(for: error, value: OfficialAccountsResponse.self)),
                retryAfterSeconds: retryAfter
            )
        }
    }

    private func readStoreCatalog(using client: NativeDomainClient)
        async -> ProductReadResult<StoreCatalogResponse> {
        do { return .success(try await client.storeCatalog()) }
        catch { return .failure(domainCondition(for: error, value: StoreCatalogResponse.self)) }
    }

    func readWallet(using client: NativeDomainClient) async -> ProductReadResult<WalletResponse> {
        do { return .success(try await client.wallet()) }
        catch { return .failure(domainCondition(for: error, value: WalletResponse.self)) }
    }

    func beginWalletRefresh() -> Int {
        walletRefreshGeneration += 1
        return walletRefreshGeneration
    }

    func applyWalletRefresh(_ result: ProductReadResult<WalletResponse>,
                                    request: Int, client: NativeDomainClient) {
        guard request == walletRefreshGeneration, domainClient === client else { return }
        apply(result, to: &walletRead)
    }

    /// Capability is a closed read; an unavailable or invalid answer hides the
    /// action rather than inventing a disclosure version or a provider state.
    func readAssistantLifecycleCapability(using client: NativeDomainClient) async
        -> AgentLifecycleCapability? {
        try? await client.agentLifecycleCapability()
    }

    func apply<Value>(_ result: ProductReadResult<Value>, to read: inout NativeRead<Value>) {
        switch result {
        case let .success(value): read.receive(value)
        case let .failure(condition): read.fail(condition)
        }
    }

    func domainCondition<Value>(for error: any Error,
                                        value _: Value.Type) -> NativeRead<Value>.Condition {
        guard let failure = error as? NativeDomainClientFailure else { return .failed }
        switch failure {
        case .transportUnavailable:
            return .offline
        case let .http(http) where http.cloudUnavailable:
            return .unavailable
        case .cancelled:
            return .offline
        default:
            return .failed
        }
    }

    func isPrivateCosHomeRow(_ room: ChatListSnapshot.Room) -> Bool {
        LiveRosterRows.isPrivateCosHomeRow(room, agents: assistantRoster.agents,
                                           bindings: companyWorkspace.privateCosBindings)
    }

    func isRetiredCaptureRoom(_ room: ChatListSnapshot.Room) -> Bool {
        if let roomID = room.previewRoomKey ?? (room.roomID.hasPrefix("!") ? room.roomID : nil),
           let live = liveMatrix?.rooms.first(where: { $0.roomID == roomID }) {
            return LiveRosterRows.isRetiredCaptureLiveRoom(live, retiredCaptureRoomIDs: retiredCaptureRoomIDs)
        }
        return LiveRosterRows.isRetiredCaptureHomeRow(room, retiredCaptureRoomIDs: retiredCaptureRoomIDs)
    }

    var hasCachedChatList: Bool { savedChatList != nil }

    /// True once the room list and both catalog reads are fresh. Until then
    /// the cached projection stays, so a failed or slow `/agents` or `/apps`
    /// can never turn known photos back into initials. A list with no cached
    /// rows still paints live rows after the bounded hold.
    var chatListIsAuthoritative: Bool {
        guard !signOutInProgress, liveMatrix?.roomRosterProvenance == .synced else { return false }
        return agentsRead.condition == .fresh && appsRead.condition == .fresh
    }

    /// The first-launch bounded wait has elapsed; Home may paint partial
    /// rows rather than keep the skeleton forever.
    var chatListHoldExpired: Bool { homeHoldExpired }

    func activateDisplayScopes(_ current: Context) {
        let persistedRetired = RetiredCaptureRoomStore.load(for: current.installation.generation)
        if retiredCaptureRoomCache.absorbPersistedConfirmed(persistedRetired)
            || retiredCaptureRoomIDs != retiredCaptureRoomCache.retiredRoomIDs {
            setRetiredCaptureRoomIDs(retiredCaptureRoomCache.retiredRoomIDs)
        }
        let accountID = current.runtime.ticket.session.userID
        let scope = chatListSnapshots.begin(accountID: accountID, installationID: current.installation.id)
        if chatListSnapshotScope != scope {
            let loaded = chatListSnapshots.load(scope)?.rooms
            setChatListSnapshotScope(scope)
            if let loaded {
                let filtered = loaded.filter { !isRetiredCaptureRoom($0) }
                savedChatList = filtered
                if filtered != loaded {
                    try? chatListSnapshots.save(filtered, for: scope)
                }
            } else {
                savedChatList = nil
            }
        }
        nativeDisplay.activate(.init(matrixUserID: accountID, installationID: current.installation.id))
        for assistant in nativeDisplay.roster.entry?.value ?? [] where assistantRoster.retiredIDs.contains(assistant.id) {
            nativeDisplay.removeAssistant(assistant.identity)
        }
        bindNativeDisplayReaders()
    }

    func bindNativeDisplayReaders() {
        guard let generation = nativeDisplay.generation else { return }
        assistantProjections.bindDisplayCache(nativeDisplay.snapshots, generation: generation)
        appWorkspaceReads.bindDisplayCache(nativeDisplay.snapshots, generation: generation)
    }

    func retireDisplayScopes(clear: Bool, clearNative: Bool? = nil) {
        chatListSnapshots.retire(clear: clear)
        setChatListSnapshotScope(nil)
        lastAuthoritativeHome = nil
        if clear { savedChatList = nil }
        let removesNativeDisplay = clearNative ?? clear
        nativeDisplay.retire(clear: removesNativeDisplay)
        if removesNativeDisplay { lookAssets.endAccountScope() }
        assistantProjections.retire()
        appWorkspaceReads.cancelReads()
    }

    // MARK: Widget activation and publication

    var widgetRosterReady: Bool {
        pushRoutingReady && (liveMatrix?.roomRosterProvenance == .synced || liveMatrix?.error != nil)
    }

    var widgetAtumRoomID: String? {
        guard agentsRead.condition == .fresh else { return nil }
        let locale = Locale(identifier: appLanguage)
        return productRooms().first { $0.canOpen && HomeRow(product: $0, locale: locale).kind == .atum }?.id
    }

    var widgetGeneration: String? {
        guard let shareAccount else { return nil }
        return WidgetSnapshot.generation(for: shareAccount.generation)
    }

    var widgetRouteAdapter: WidgetRouteAdapter {
        WidgetRouteAdapter { [weak self] in self?.widgetStore?.readSnapshot()?.identity }
    }

    func holdWidgetActivation(_ destination: WidgetActivationStore.Destination) {
        switch stage {
        case .booting, .signedIn:
            widgetRouter.holdWidgetActivation(destination, generation: widgetGeneration)
        default: break
        }
    }

    func configureWidgetPublisher(design: LiveDesign) {
        guard widgetPublisher == nil else { return }
        do {
            let store = try WidgetSnapshotStore()
            widgetStore = store
            widgetPublisher = WidgetSnapshotPublisher(store: store, renderer: WidgetAvatarRenderer(
                design: design, loadMatrixThumbnail: { [weak self] uri, side in
                    await self?.avatarThumbnail(uri: uri, pixelSide: side)
                }))
            if let shareAccount { bindWidgetPublisher(shareAccount.generation) }
            else if rosterAccessWithdrawn { syncWidgetPublisherAuthorization() }
        } catch {
            Self.captureLog.error("Widget snapshot storage is unavailable")
        }
    }

    func syncWidgetPublisherAuthorization() {
        if rosterAccessWithdrawn {
            widgetRouter.cancelWidgetAction(reason: .signedOut)
            do { try widgetPublisher?.setAccountGeneration(nil) }
            catch { Self.captureLog.error("Widget snapshot withdrawal cleanup failed") }
        } else if let shareAccount {
            bindWidgetPublisher(shareAccount.generation)
        }
    }

    func bindWidgetPublisher(_ generation: UUID?) {
        if generation == nil {
            widgetRouter.cancelWidgetAction(reason: .signedOut)
            LiveCaptureRuntime.scheduleDelivery(at: nil)
        } else if rosterAccessWithdrawn {
            widgetRouter.cancelWidgetAction(reason: .signedOut)
            do { try widgetPublisher?.setAccountGeneration(nil) }
            catch { Self.captureLog.error("Widget snapshot withdrawal cleanup failed") }
            return
        }
        do { try widgetPublisher?.setAccountGeneration(generation) }
        catch { Self.captureLog.error("Widget snapshot account binding failed") }
        if let generation {
            let retired = retiredCaptureRoomIDs.union(RetiredCaptureRoomStore.load(for: generation))
            if !retired.isEmpty {
                widgetPublisher?.pruneRetiredRooms(
                    retired,
                    accountGeneration: generation,
                    recomputedAppIconCount: retiredScrubbedAppIconCount(excluding: retired)
                )
            }
        }
    }
}

/// Whether the one-time notification card was shown on this install. A flag
/// only; no identifiers or content.
struct LivePushPromptStore {
    let key = "atum.live.notificationPromptShown.v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var wasShown: Bool { defaults.bool(forKey: key) }
    func markShown() { defaults.set(true, forKey: key) }
}
