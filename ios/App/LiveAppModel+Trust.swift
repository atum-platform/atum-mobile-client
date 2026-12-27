import Foundation
import OSLog
import AtumNativeAPI
import AtumChat
import AtumDesign

@MainActor
extension LiveAppModel {
    // MARK: ML5 trust UI hooks (coordinator integrates and gates the release)

    /// The live runtime behind `SecurityActions.live`; nil while signed out.
    var securityRuntime: MatrixLiveRuntime? { context?.runtime }

    /// Advisory only: the create calls recheck readiness at dispatch.
    func privateChatReady() async -> Bool {
        guard let runtime = context?.runtime else { return false }
        return (try? await runtime.securitySnapshot())?.canCreatePrivateChat == true
    }

    /// S9 private DM: exact handle lookup, positive human evidence, then the
    /// runtime's private path. Never reuses or converts a plain DM.
    func createPrivateDirect(_ rawHandle: String) async -> PrivateChatCreateResult {
        guard let handle = HomeAddFriendPolicy.handle(rawHandle), let client = domainClient,
              let session = liveMatrix, session.isReady else { return .failed }
        let lookup: AliasLookupResponse
        switch await privateLookup(handle, client: client) {
        case let .found(found): lookup = found
        case let .refused(result): return result
        }
        guard liveMatrix === session, domainClient === client, !Task.isCancelled else { return .failed }
        guard case .assigned = lookup else { return .notFound(handle.rawValue) }
        guard lookup.humanMessageTarget != nil else { return .peopleOnly }
        do {
            let roomID = try await session.createPrivateDirectRoom(inviting: lookup)
            return await waitForRoom(roomID, session: session) ? .openRoom(roomID) : .failed
        } catch {
            return Self.privateCreateResult(error)
        }
    }

    /// S9 private group. Each selected person, including one first inferred
    /// from room membership, needs a fresh lookup naming that exact MXID.
    func createPrivateGroup(_ typedName: String, selected: [HomeGroupCandidate],
                            requestID: UUID) async -> PrivateChatCreateResult {
        guard let client = domainClient, let session = liveMatrix, session.isReady,
              selected.count <= HomeGroupPolicy.maximumInvites,
              Set(selected.map(\.id)).count == selected.count,
              let name = HomeGroupPolicy.name(typed: typedName, selected: selected)
        else { return .failed }
        guard selected.allSatisfy({ $0.kind == .person }) else { return .peopleOnly }
        var lookups = [AliasLookupResponse]()
        for candidate in selected {
            guard let known = candidate.handle ?? handle(for: candidate.id),
                  let exact = HomeAddFriendPolicy.handle(known) else { return .peopleOnly }
            switch await privateLookup(exact, client: client) {
            case let .found(lookup):
                guard lookup.humanMessageTarget?.rawValue == candidate.id else { return .peopleOnly }
                lookups.append(lookup)
            case let .refused(result):
                return result == .notFound(exact.rawValue) ? .peopleOnly : result
            }
            guard liveMatrix === session, domainClient === client, !Task.isCancelled else { return .failed }
        }
        do {
            let roomID = try await session.createPrivateGroup(name: name, inviting: lookups,
                                                              requestID: requestID)
            return await waitForRoom(roomID, session: session) ? .openRoom(roomID) : .failed
        } catch {
            return Self.privateCreateResult(error)
        }
    }

    private func privateLookup(_ handle: NativeHandle,
                               client: NativeDomainClient) async -> PrivateLookup {
        do {
            return .found(try await client.aliasLookup(handle: handle))
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure, http.response.error == .rateLimited {
                return .refused(.rateLimited(http.retryAfterSeconds.flatMap(Int.init(exactly:))))
            }
            return .refused(.failed)
        } catch {
            return .refused(.failed)
        }
    }

    private static func privateCreateResult(_ error: Error) -> PrivateChatCreateResult {
        switch error as? MatrixSecurityFailure {
        case .notHuman?, .invalidParticipants?: .peopleOnly
        case .recoveryNotReady?, .sessionUnavailable?, .verificationRequired?: .notReady
        default: .failed
        }
    }

    /// With a confirmed `preferredRoomID`, waits for that exact room only: a
    /// newer group with the same name is never opened in its place. Without
    /// one (an ambiguous create), matches a new room by name AND exact
    /// participants.
    /// An unconfirmed candidate (right name and count, no known outsider) has
    /// its full membership requested once, so a lazily loaded room resolves to
    /// a confirmed member list instead of staying a candidate.
    func waitForGroup(named name: String,
                              participants: Set<String>,
                              preferredRoomID: String? = nil,
                              excluding baseline: Set<String>,
                              generation: UInt64,
                              session: LiveMatrixSession) async -> String? {
        var syncedCandidates = Set<String>()
        return await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session && self.roomCreation.generation == generation
            }
        ) { [weak self, weak session] in
            guard let self, let session else { return nil }
            if let preferredRoomID {
                return session.rooms.contains(where: { $0.roomID == preferredRoomID }) ? preferredRoomID : nil
            }
            if let roomID = HomeGroupPolicy.matchingRoomID(
                in: session.rooms, named: name, participants: participants, excluding: baseline
            ) {
                return roomID
            }
            for candidateID in HomeGroupPolicy.unresolvedCandidateIDs(
                in: session.rooms, named: name, participants: participants, excluding: baseline
            ) where syncedCandidates.insert(candidateID).inserted {
                _ = await session.members(roomID: candidateID, enrichRoster: true)
                guard self.liveMatrix === session, self.roomCreation.generation == generation, !Task.isCancelled else {
                    return nil
                }
                if let roomID = HomeGroupPolicy.matchingRoomID(
                    in: session.rooms, named: name, participants: participants, excluding: baseline
                ) {
                    return roomID
                }
            }
            return nil
        }
    }

    /// Waits (at most 10 s) for this exact room to appear in the session's room
    /// list. False when it did not, or the session was replaced.
    func waitForRoom(_ roomID: String, session: LiveMatrixSession) async -> Bool {
        await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session
            },
            match: { [weak session] in
                session?.rooms.contains(where: { $0.roomID == roomID }) == true ? true : nil
            }
        ) ?? false
    }

    /// With a confirmed `preferredRoomID`, waits for that exact room only.
    /// Otherwise matches any direct room with this user.
    func waitForDirectRoom(with matrixUserID: String,
                                   preferredRoomID: String? = nil,
                                   session: LiveMatrixSession) async -> String? {
        await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session
            },
            match: { [weak session] in
                guard let session else { return nil }
                if let preferredRoomID {
                    return session.rooms.contains(where: { $0.roomID == preferredRoomID }) ? preferredRoomID : nil
                }
                return HomeAddFriendPolicy.existingRoomID(in: session.rooms, matrixUserID: matrixUserID)
            }
        )
    }

    /// Waits for a joined, plain, non-retired one-to-one app-bot room to appear
    /// in sync, using the same eligibility selector as `verifiedChat` (never
    /// `HomeAddFriendPolicy`, which accepts encrypted or retired DMs).
    func waitForAppBotRoom(appID: String, botUserID: String,
                                   session: LiveMatrixSession) async -> String? {
        await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session
            },
            match: { [weak self] in
                guard let self, let choice = self.botChatChoice(forBot: botUserID, appID: appID),
                      choice.action == .open else { return nil }
                return choice.roomID
            }
        )
    }

    func scrollConversationToLatest() {
        conversation?.handle(.jumpTapped)
    }

    func setRoomUnread(_ roomID: String, isUnread: Bool) {
        let sharing = shareActivity
        beginRoomMutation(roomID: roomID, kind: .unread, desired: isUnread) { session in
            await session.setUnread(roomID: roomID, isUnread: isUnread, shareActivity: sharing)
        }
    }

    /// The owner changed Settings › Privacy. Optimistic: the switch moves
    /// now and goes back if the account-data write fails.
    func setShareActivity(_ sharing: Bool) async -> Bool {
        let previous = shareActivity
        setShareActivityState(sharing)
        conversation?.setShareActivity(sharing)
        guard let session = liveMatrix, session.isReady else {
            setShareActivityState(previous)
            conversation?.setShareActivity(previous)
            return false
        }
        let succeeded = await session.setShareActivity(sharing)
        guard liveMatrix === session else { return succeeded }
        if !succeeded {
            setShareActivityState(previous)
            conversation?.setShareActivity(previous)
        }
        return succeeded
    }

    func refreshShareActivity() async {
        guard let session = liveMatrix, session.isReady else { return }
        let value = await session.readShareActivity()
        guard liveMatrix === session else { return }
        setShareActivityState(value)
    }

    func setRoomPinned(_ roomID: String, isPinned: Bool) {
        if isPinned, joinedPinnedRoomCount >= RosterProjection.pinLimit {
            recordRoomActionFailure(roomID)
            return
        }
        beginRoomMutation(roomID: roomID, kind: .pinned, desired: isPinned) { session in
            await session.setPinned(roomID: roomID, isPinned: isPinned)
        }
    }

    func setRoomMuted(_ roomID: String, isMuted: Bool) {
        beginRoomMutation(roomID: roomID, kind: .muted, desired: isMuted) { session in
            await session.setMuted(roomID: roomID, isMuted: isMuted)
        }
    }

    func setRoomLowPriority(_ roomID: String, isLowPriority: Bool) {
        beginRoomMutation(roomID: roomID, kind: .lowPriority, desired: isLowPriority) { session in
            await session.setLowPriority(roomID: roomID, isLowPriority: isLowPriority)
        }
    }

    /// The side panel's facts for a chat (M2): when it began, the
    /// Team Spaces you share with the other person, the ignore list, and the
    /// room's power levels for the Members page. Nil when there's no session.
    func chatPanelDetails(roomID: String) async -> ChatInfoDetails? {
        guard let liveMatrix, let read = await liveMatrix.panelDetails(roomID: roomID),
              self.liveMatrix === liveMatrix else { return nil }
        let ownUserID = conversation?.ownUserID
        var details = ChatInfoDetails(
            startedAt: read.createdAt.map { Date(timeIntervalSince1970: Double($0) / 1_000) },
            ignoredUserIDs: read.ignoredUserIDs,
            members: read.members.map {
                .init(userID: $0.userID, name: $0.displayName, matrixAvatarURI: $0.avatarURL,
                      power: $0.power, membership: $0.membership)
            }
        )
        if let own = read.ownPower, let kick = read.kickLevel, let ban = read.banLevel {
            details.moderation = ChatMemberModeration(ownPower: own, kickLevel: kick, banLevel: ban)
        }
        // A person chat: the Team Spaces whose rooms you are both joined to.
        if conversation?.roomID == roomID, conversation?.kind == .person,
           let peer = read.members.first(where: { $0.userID != ownUserID && $0.membership == .joined }) {
            var names = [String]()
            for company in companyWorkspace.companyRooms()
            where await liveMatrix.isJoined(userID: peer.userID, inAnyOf: company.roomIDs) {
                names.append(company.name)
            }
            guard self.liveMatrix === liveMatrix else { return nil }
            details.teamSpaces = names
        }
        return details
    }

    /// Remove, ban or unban someone in a group's Members page.
    func moderateMember(roomID: String, userID: String, action: ChatMemberAction) async -> Bool {
        guard let liveMatrix else { return false }
        let succeeded = await liveMatrix.moderate(roomID: roomID, userID: userID, action: action)
        return succeeded && self.liveMatrix === liveMatrix
    }

    func declineInvitation(_ roomID: String) {
        Task { @MainActor [weak self] in
            _ = await self?.declineInvitationAndWait(roomID, reportsFailure: true)
        }
    }

    /// REQ-APPLE-INTEGRATIONS-01: binds the engine to this session's account
    /// (nil while the flag is off). Its inputs are read fresh per request, with
    /// cold-launch fallback to the account-scoped cached chat list before the
    /// first `/agents` HTTP read settles so first-turn `io.atum.origin` is never
    /// dropped.
    func bindAppleSources(for matrix: LiveMatrixSession?) -> AppleSourcesEngine? {
        guard let matrix, let current = context, current.runtime === matrix.runtime else { return nil }
        let session = current.runtime.ticket.session
        guard appleSources.bind(accountID: session.userID, deviceID: session.deviceID,
                                installGeneration: current.installation.generation.uuidString) else { return nil }
        appleSources.ownAssistantIDs = { [weak self] in self?.appleOwnAssistantIDs() ?? [] }
        appleSources.assistantForRoom = { [weak self] in self?.appleAssistantForRoom($0) }
        appleSources.aiConsentGranted = { [weak self] in
            AIProviderConsentPolicy.allowsAssistantContent(self?.aiProviderConsent)
        }
        appleSources.aiConsentDidChange()
        return appleSources
    }

    private func appleOwnAssistantIDs() -> Set<String> {
        if let agents = agentsRead.value?.agents {
            return Set(agents.filter { $0.status == .active }.compactMap { $0.matrixUser?.rawValue })
        }
        guard let context, chatListSnapshotScope?.accountID == context.runtime.ticket.session.userID,
              chatListSnapshotScope?.installationID == context.installation.id else { return [] }
        return Set(cachedChatList.compactMap { row in
            guard row.isAssistantConversation, !row.isFounder,
                  let matrixUserID = row.assistantMatrixUserID, !matrixUserID.isEmpty else { return nil }
            return matrixUserID
        })
    }

    private func appleAssistantForRoom(_ roomID: String) -> String? {
        if let live = agentForRoom(roomID)?.matrixUser?.rawValue { return live }
        guard let context, chatListSnapshotScope?.accountID == context.runtime.ticket.session.userID,
              chatListSnapshotScope?.installationID == context.installation.id,
              agentsRead.value == nil || liveMatrix?.rooms.contains(where: { $0.roomID == roomID }) != true
        else { return nil }
        guard let row = cachedChatList.first(where: { $0.roomID == roomID && $0.isAssistantConversation && !$0.isFounder }),
              let matrixUserID = row.assistantMatrixUserID, !matrixUserID.isEmpty else { return nil }
        return matrixUserID
    }

    func syncAppleSourcesAvailability() {
        let enabled = AppleSourcesFeatureFlag.isEnabled(betaFeatures: betaFeatures)
        appleSources.setFeatureEnabled(enabled)
        guard let session = liveMatrix else { return }
        session.appleSources = enabled ? bindAppleSources(for: session) : nil
        guard session.appleSources != nil, !session.hasAppleBridge else { return }
        Task { @MainActor [weak self] in
            guard self?.liveMatrix === session else { return }
            await session.syncAppleBridgeAvailability()
        }
    }

    /// Shared protected-account guard for `m.ignored_user_list` writes and the
    /// invite preview's Decline & Block button. Fails closed until agents, apps,
    /// and official accounts have loaded, and refuses self, own assistants,
    /// catalog app bots, and official accounts (including Founder).
    func canBlockUser(_ userID: String?) -> Bool {
        let assistants = agentsRead.value.map { Set($0.agents.compactMap { $0.matrixUser?.rawValue }) }
        let bots = appsRead.value.map { Set($0.apps.compactMap { $0.bot?.userID.rawValue }) }
        let officials = officialAccountsRead.value.map { response in
            var ids = Set(response.accounts.map(\.userID))
            if let founderID = response.founder?.userID { ids.insert(founderID) }
            return ids
        }
        return InvitePreview.canBlock(
            userID: userID,
            ownUserID: context?.runtime.ticket.session.userID,
            ownAssistantUserIDs: assistants,
            catalogBotUserIDs: bots,
            officialAccountUserIDs: officials
        )
    }

    /// Declines an invitation (Matrix leave) and reports the outcome, for the
    /// invite preview, which shows its own failure. With `blocking`, SDK
    /// membership (`.invited`, never `.joined`) and the room's inviter are
    /// verified first, then the inviter is added via guarded `setIgnored`
    /// before leaving: blocking is idempotent, so a retry after a failed leave
    /// succeeds when the SDK already reports `.left` or absent, even if Home's
    /// roster still lags.
    @discardableResult
    func declineInvitationAndWait(_ roomID: String, blocking inviterID: String? = nil,
                                  reportsFailure: Bool = false,
                                  onBlocked: (@MainActor (String) -> Void)? = nil) async -> Bool {
        guard let liveMatrix else { return false }
        return await performDeclineInvitation(
            roomID: roomID,
            blocking: inviterID,
            reportsFailure: reportsFailure,
            onBlocked: onBlocked,
            isCurrentSession: { [weak self, weak liveMatrix] in
                guard let self, let liveMatrix else { return false }
                return self.liveMatrix === liveMatrix
            },
            inviteState: { [weak liveMatrix] in
                await liveMatrix?.inviteDeclineState(roomID: roomID) ?? .unavailable
            },
            setIgnored: { [weak self] in
                await self?.setIgnored(userID: $0, ignored: true) ?? false
            },
            declineInvite: { [weak liveMatrix] in
                await liveMatrix?.declineInvite(roomID: roomID) ?? false
            }
        )
    }

    func performDeclineInvitation(
        roomID: String,
        blocking inviterID: String? = nil,
        reportsFailure: Bool = false,
        onBlocked: (@MainActor (String) -> Void)? = nil,
        isCurrentSession: @MainActor () -> Bool,
        inviteState: @MainActor () async -> LiveMatrixSession.InviteDeclineState,
        setIgnored: @MainActor (String) async -> Bool,
        declineInvite: @MainActor () async -> Bool
    ) async -> Bool {
        guard isCurrentSession() else { return false }
        let state = await inviteState()
        guard isCurrentSession() else { return false }

        let prior = inviteDeclineRetryInviters[roomID]
        switch state {
        case .joined:
            inviteDeclineRetryInviters.removeValue(forKey: roomID)
            return false
        case .unavailable:
            if reportsFailure { recordRoomActionFailure(roomID) }
            return false
        case .leftOrAbsent:
            guard let prior else { return false }
            if let inviterID {
                guard prior == inviterID else { return false }
            }
            suppressedInvitationIDs.insert(roomID)
            inviteDeclineRetryInviters.removeValue(forKey: roomID)
            return true
        case let .invited(resolvedInviterID):
            if let inviterID {
                let alreadyIgnored = prior.flatMap { $0 } == inviterID
                if let resolvedInviterID {
                    guard resolvedInviterID == inviterID else { return false }
                } else {
                    guard alreadyIgnored else { return false }
                }
                if !alreadyIgnored {
                    guard await setIgnored(inviterID), isCurrentSession() else { return false }
                    inviteDeclineRetryInviters[roomID] = inviterID
                    onBlocked?(inviterID)
                }
            } else if prior == nil {
                inviteDeclineRetryInviters.updateValue(nil, forKey: roomID)
            }
        }

        suppressedInvitationIDs.insert(roomID)
        let succeeded = await declineInvite()
        // A replacement session will authoritatively republish invitations;
        // keep the row suppressed until that publication resolves the
        // unknown outcome, and return false so the sheet never pretends
        // the decline succeeded or dismisses prematurely.
        guard isCurrentSession() else {
            invitationDeclinesAwaitingReplacement.insert(roomID)
            return false
        }
        if succeeded {
            inviteDeclineRetryInviters.removeValue(forKey: roomID)
        } else {
            suppressedInvitationIDs.remove(roomID)
            if reportsFailure { recordRoomActionFailure(roomID) }
        }
        return succeeded
    }

    /// The invite preview's read, with homeserver-checked inviter attribution
    /// and fail-closed block eligibility.
    func invitePreview(_ roomID: String) async -> InvitePreview.LoadResult {
        guard let liveMatrix else { return .failure(.unavailable) }
        let result = await liveMatrix.invitePreview(roomID: roomID)
        guard self.liveMatrix === liveMatrix else { return .failure(.unavailable) }
        let ownerUserID = context?.runtime.ticket.session.userID
        return result.map { details in
            var details = details
            details.attribution = InviterAttribution.classify(
                inviterID: details.inviterID,
                ownerUserID: ownerUserID,
                knownAssistantUserIDs: knownAgentAndBotUserIDs
            )
            details.canBlockInviter = canBlockUser(details.inviterID)
            return details
        }
    }

    /// "Delete chat" / "Leave group" (`ChatExitPolicy`). The row disappears once
    /// the room list publishes the leave; a failure says so on the row.
    ///
    /// Plug-and-Play A5 `I-a5`: decided when the action runs, not when the
    /// menu was built (`MobileRoomExitCoordinator`). A one-to-one room is left
    /// or forgotten only when positively resolved as a person's; until then,
    /// and for any room a bot hint names, it is only hidden on this phone.
    func exitRoom(_ roomID: String, _ action: ChatExitAction) {
        guard let liveMatrix, let accountID = context?.runtime.ticket.session.userID else { return }
        let store = LastPersonalChatStore(matrixUserID: accountID)
        let generation = appAccountGeneration
        let epoch = liveMatrix.sessionEpoch
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await MobileRoomExitCoordinator.perform(
                roomID: roomID, action: action,
                evidence: { await self.botRoomExitEvidence(roomID, matrix: liveMatrix) },
                session: liveMatrix,
                hide: { self.hideRoomInsteadOfExit($0, matrix: liveMatrix) },
                isCurrent: {
                    self.liveMatrix === liveMatrix && liveMatrix.sessionEpoch == epoch
                        && self.appAccountGeneration == generation && !self.signOutInProgress
                        && self.context?.runtime.ticket.session.userID == accountID
                },
                willExit: { store.beginExit(roomID) }
            )
            guard case let .exited(succeeded) = outcome, self.liveMatrix === liveMatrix,
                  liveMatrix.sessionEpoch == epoch, self.appAccountGeneration == generation else { return }
            if succeeded, action == .deleteChat { store.clearExit(roomID) }
            store.pruneExitedRooms(membership: liveMatrix.roomMembership)
            if !succeeded { self.recordRoomActionFailure(roomID) }
        }
    }

    static func botIdentityScope(_ runtime: MatrixLiveRuntime) -> BotIdentityCacheScope {
        BotIdentityCacheScope(accountUserID: runtime.ticket.session.userID,
                              homeserver: runtime.ticket.session.homeserver)
    }

    /// Everything that could name `roomID` as a bot's, read now.
    private func botRoomExitEvidence(_ roomID: String,
                                     matrix: LiveMatrixSession) async -> MobileBotRoomExitPolicy.Evidence? {
        guard self.liveMatrix === matrix, let current = context,
              let row = matrix.rooms.first(where: { $0.roomID == roomID }) else { return nil }
        let ownUserID = current.runtime.ticket.session.userID
        var hinted = Set(row.memberUserIDs).union(row.sampledMemberUserIDs)
        if let sender = row.latestSenderID, sender != ownUserID { hinted.insert(sender) }
        let marker = await matrix.appBotMarkerState(roomID: roomID)
        guard let others = await matrix.loadedOtherMembers(roomID: roomID),
              self.liveMatrix === matrix, context?.runtime === current.runtime else { return nil }
        hinted.formUnion(others)
        var pointers = MobileBotRoomExitPolicy.PointersState.loading
        if others.count == 1 {
            guard marker == .absent else { return nil }
            guard let read = await appBotPointersExitState(matrix: matrix, runtime: current.runtime)
            else { return nil }
            pointers = read
            // A positive sync can race the 404 or a later membership/pointer read.
            if await matrix.hasCachedAppBotMarker(roomID: roomID) { return nil }
            pointers.namedRoomIDs.formUnion(appBotPointers.values)
        }
        guard self.liveMatrix === matrix, context?.runtime === current.runtime,
              let latest = matrix.cachedJoinedRoomRow(roomID),
              latest.memberCount == row.memberCount,
              matrix.exitMembershipIsCurrent(roomID: roomID, count: latest.memberCount)
        else { return nil }
        hinted.formUnion(latest.memberUserIDs)
        hinted.formUnion(latest.sampledMemberUserIDs)
        if let sender = latest.latestSenderID, sender != ownUserID { hinted.insert(sender) }
        let peer = MobileBotRoomExitPolicy.Evidence.peer(others, memberCount: latest.memberCount)
        return MobileBotRoomExitPolicy.Evidence(
            roomID: roomID, memberCount: latest.memberCount, otherMember: peer,
            hintedUserIDs: hinted,
            liveCatalogBotUserIDs: Set(appsRead.value?.apps.compactMap { $0.bot?.userID.rawValue } ?? []),
            cachedBotUserIDs: botIdentityCache?.members ?? [],
            marker: marker, pointers: pointers
        )
    }

    /// Read keyed account data only after sync. A fresh v1 catalog can
    /// omit an app, so scanning its keys cannot prove *all* pointers absent.
    private func appBotPointersExitState(matrix: LiveMatrixSession,
                                         runtime: MatrixLiveRuntime) async -> MobileBotRoomExitPolicy.PointersState? {
        let serial = appCatalogPublishSerial
        return await MobileBotRoomExitPolicy.PointersState.scanCatalog(
            appIDs: appsRead.value?.apps.map { $0.appID.rawValue } ?? [],
            seen: Set(appBotPointers.values),
            canRead: {
                self.liveMatrix === matrix && self.context?.runtime === runtime
                    && self.appsRead.condition == .fresh && self.appCatalogPublishSerial == serial
                    && FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                                      completedInitialSync: matrix.hasCompletedInitialSync)
            },
            read: { try await runtime.appBotPointerNamedRoomID(appID: $0) }
        )
    }

    /// The exit became a hide: a bot room hides with its duplicates, any
    /// other room only on this phone, until a newer message.
    private func hideRoomInsteadOfExit(_ roomID: String, matrix: LiveMatrixSession) {
        guard self.liveMatrix === matrix else { return }
        let room = matrix.rooms.first(where: { $0.roomID == roomID })
        if let room, botUserID(for: room) != nil {
            hideAppRooms(startingAt: roomID, outcome: "hidden_from_exit")
            return
        }
        context.map { LastPersonalChatStore(matrixUserID: $0.runtime.ticket.session.userID) }?.forget(roomID)
        let nowMillis = UInt64(max(0, Date().timeIntervalSince1970 * 1000))
        hiddenRooms.hide(roomID: roomID, latestTimestamp: room?.latestTimestamp, nowMillis: nowMillis)
        discardRoomDrafts(roomID)
        hiddenRoomStore?.save(hiddenRooms)
        LiveFlowLog.botRoom(.hide, outcome: "exit_hidden_unresolved", roomID: roomID)
        if conversation?.roomID == roomID { closeConversation() }
    }

    /// Ignore or unignore a person (Matrix `m.ignored_user_list`).
    func setIgnored(userID: String, ignored: Bool) async -> Bool {
        guard let liveMatrix else { return false }
        return await performSetIgnored(
            userID: userID,
            ignored: ignored,
            isCurrentSession: { [weak self, weak liveMatrix] in
                guard let self, let liveMatrix else { return false }
                return self.liveMatrix === liveMatrix
            },
            canBlock: { [weak self] in self?.canBlockUser($0) ?? false },
            write: { [weak liveMatrix] uid, flag in
                await liveMatrix?.setIgnored(userID: uid, ignored: flag) ?? false
            }
        )
    }

    func performSetIgnored(
        userID: String,
        ignored: Bool,
        isCurrentSession: @MainActor () -> Bool,
        canBlock: @MainActor (String) -> Bool,
        write: @MainActor (String, Bool) async -> Bool
    ) async -> Bool {
        guard isCurrentSession() else { return false }
        if ignored, !canBlock(userID) { return false }
        let succeeded = await write(userID, ignored)
        return succeeded && isCurrentSession()
    }

    func ignoredPeople() async -> [IgnoredPerson]? {
        await liveMatrix?.ignoredPeople()
    }

    /// Hides an app room only in this phone's ledger. The Matrix room and its
    /// history stay intact, and every duplicate room for the same app bot is
    /// hidden with it so the synthetic app row reopens the canonical choice.
    func hideAppRoom(_ roomID: String) {
        hideAppRooms(startingAt: roomID, outcome: "hidden_from_delete")
    }

    /// The phone first run appears only in the real default assistant's open
    /// chat, only while the account-wide marker is still unseen, and only with
    /// a live, current marker owner. It never renames an existing assistant
    /// automatically and never manufactures `Atum Bot`.
    func firstRunContext(roomID: String) -> FirstRunContext? {
        guard firstRunMarker == .unseen,
              firstRunVerifiedRoomID == roomID,
              case let .signedIn(account) = stage,
              let current = context,
              let matrix = liveMatrix,
              FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync,
                                              syncHealthy: matrix.isSyncHealthy),
              let owner = firstRunMarkerCoordinator,
              owner.isCurrent,
              let agent = firstRunAgent(roomID: roomID),
              conversation?.roomID == roomID,
              conversation?.kind == .assistant,
              let room = matrix.rooms.first(where: { $0.roomID == roomID }),
              botUserID(for: room) == nil else { return nil }

        let accountID = current.runtime.ticket.session.userID
        let deviceID = current.runtime.ticket.session.deviceID
        let persistedName = agent.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !persistedName.isEmpty else { return nil }

        return FirstRunContext(
            accountID: accountID,
            deviceID: deviceID,
            assistantID: agent.id.rawValue,
            marker: firstRunMarker,
            personDisplayName: account.displayName,
            persistedAssistantName: persistedName,
            assistantIsDefault: agent.isDefault
        )
    }

    private func firstRunAgent(roomID: String) -> AgentsResponse.Agent? {
        guard let agent = agentForRoom(roomID), agent.isDefault, agent.status == .active else { return nil }
        return agent
    }

    func firstRunMarkerCoordinator(for current: Context,
                                           matrix: LiveMatrixSession) -> FirstRunMarkerCoordinator {
        if let existing = firstRunMarkerCoordinator, existing.isCurrent { return existing }
        let owner = FirstRunMarkerCoordinator(io: .init(
            readV2: { [weak self] in
                try await matrix.fetchFreshGlobalAccountData(
                    eventType: FirstRunMarkerRecord.v2EventType,
                    preferredRoomID: self?.conversation?.roomID
                )
            },
            readLegacyV1: { [weak self] in
                try await matrix.fetchFreshGlobalAccountData(
                    eventType: FirstRunMarkerRecord.legacyV1EventType,
                    preferredRoomID: self?.conversation?.roomID
                )
            },
            writeV2: { payload in
                try await current.runtime.client.setAccountData(
                    eventType: FirstRunMarkerRecord.v2EventType,
                    content: payload
                )
            },
            isCurrent: { [weak self] in
                guard let self, case .signedIn = self.stage,
                      self.context?.runtime === current.runtime,
                      self.liveMatrix === matrix,
                      FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                                      completedInitialSync: matrix.hasCompletedInitialSync,
                                                      syncHealthy: matrix.isSyncHealthy) else {
                    return false
                }
                return true
            },
            nowMilliseconds: {
                Int64(Date().timeIntervalSince1970 * 1_000)
            }
        ))
        firstRunMarkerCoordinator = owner
        setFirstRunMarker(.unknown)
        setFirstRunVerifiedRoomID(nil)
        return owner
    }

    /// Reads the account-wide marker from the homeserver on product/foreground
    /// refresh, chat entry, and sync recovery. A failure or offline sync state
    /// leaves an unseen account unknown (never an offer); an existing answer
    /// stays latched. When `forOpenedRoomID` is provided, presenting in that
    /// chat requires this live server read to confirm `.unseen`.
    func refreshFirstRunMarker(forOpenedRoomID openedRoomID: String? = nil) async {
        guard case .signedIn = stage, let current = context, let matrix = liveMatrix else {
            firstRunMarkerCoordinator?.reset()
            firstRunMarkerCoordinator = nil
            setFirstRunMarker(.unknown)
            setFirstRunVerifiedRoomID(nil)
            firstRunVerificationEpoch &+= 1
            return
        }
        guard FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync,
                                              syncHealthy: matrix.isSyncHealthy) else {
            setFirstRunVerifiedRoomID(nil)
            firstRunVerificationEpoch &+= 1
            if firstRunMarker != .answered {
                firstRunMarkerCoordinator?.reset()
                firstRunMarkerCoordinator = nil
                setFirstRunMarker(.unknown)
            }
            return
        }
        let verificationEpoch = firstRunVerificationEpoch
        let owner = firstRunMarkerCoordinator(for: current, matrix: matrix)
        await owner.refresh()
        guard firstRunMarkerCoordinator === owner, owner.isCurrent else { return }
        setFirstRunMarker(owner.state)
        if owner.state == .unseen {
            let targetRoomID = openedRoomID ?? conversation?.roomID
            if let targetRoomID,
               firstRunVerificationEpoch == verificationEpoch,
               conversation?.roomID == targetRoomID {
                setFirstRunVerifiedRoomID(targetRoomID)
            }
        } else {
            setFirstRunVerifiedRoomID(nil)
        }
    }

    func chatHeaderSeed(roomID: String) -> ChatHeaderSeed? {
        guard let conversation, conversation.roomID == roomID,
              let room = conversationOpenedRoom, room.id == roomID,
              companyWorkspace.personalChatRestoreClassification(roomID) == .personal else { return nil }
        let matrixRoom = liveMatrix?.rooms.first { $0.roomID == roomID }
        if let matrixRoom, !PersonalChatRestorePolicy.isLocalPersonalCandidate(matrixRoom) { return nil }
        let subtitle: String? = switch conversation.kind {
        case .assistant: room.isFounder ? founderSubtitle : agentForRoom(roomID)?.title
        case .group: matrixRoom?.topic
        case .person: room.isFounder ? founderSubtitle : nil
        case .appBot: nil
        }
        return ChatHeaderSeed(room: room, subtitle: subtitle)
    }

    var chatThumbnailLoader: ChatThumbnailLoader {
        if let cached = cachedThumbnailLoader, cached.generation == appAccountGeneration {
            return cached.loader
        }
        let generation = appAccountGeneration
        let loader = ChatThumbnailLoader { [weak self] uri, pixelSide in
            guard let self, self.appAccountGeneration == generation, case .signedIn = self.stage,
                  !self.signOutInProgress else { return nil }
            let data = await self.avatarThumbnail(uri: uri, pixelSide: pixelSide)
            guard self.appAccountGeneration == generation, case .signedIn = self.stage,
                  !self.signOutInProgress, !Task.isCancelled else { return nil }
            return data
        }
        cachedThumbnailLoader = (generation, loader)
        return loader
    }

    func chatInfoPresentation(roomID: String) -> ChatInfoPresentation? {
        // A company conversation has its own header and menu; its people are the platform's.
        guard !companyWorkspace.isConversationRoom(roomID) else { return nil }
        guard conversation?.roomID == roomID,
              let matrixRoom = liveMatrix?.rooms.first(where: { $0.roomID == roomID }) else { return nil }
        guard let room = cachedProductRooms().first(where: { $0.id == roomID })
            ?? conversationOpenedRoom.flatMap({ $0.id == roomID ? $0 : nil }) else { return nil }
        let appVerification = ChatInfoAppTier.presentation(room.appVerification)
        let company = companyChatInfo(roomID: roomID)
        let kind: ChatInfoPresentation.Kind = switch conversation?.kind {
        case .assistant?: .assistant
        case .appBot?: .app(appVerification)
        case .person?: .person
        case .group?:
            .group(memberCount: company.flatMap { $0.members.isEmpty ? nil : $0.members.count }
                   ?? Int(min(matrixRoom.memberCount, UInt64(Int.max))))
        case nil: .person
        }
        let knownAssistants = company == nil ? knownAgentAndBotUserIDs : []
        let appBots = company == nil ? catalogBotUserIDs : []
        let ownUserID = conversation?.ownUserID
        let assistant = kind == .assistant ? agentForRoom(roomID) : nil
        let assistantBotHandle: String? = (assistant?.slug ?? nil).flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        // Room-list publications carry fresh SDK member profiles too. A newer
        // member record (including a removed avatar) replaces the open-time one.
        let profiles = company == nil
            ? (matrixRoom.memberProfiles.isEmpty ? conversationMembers : matrixRoom.memberProfiles)
            : []
        let privateBot = conversation?.privateBot
        let title = privateBot == nil ? room.title : (conversation?.title ?? room.title)
        let subtitle = privateBot == nil ? (room.isFounder ? founderSubtitle
            : (kind == .assistant ? assistant?.title : nil)) : privateBot?.displayHandle
        let avatar = privateBot == nil ? room.avatar : nil
        let matrixAvatarURI = privateBot == nil ? room.matrixAvatarURL : privateBot?.avatarMxc
        let avatarSHA256 = privateBot == nil ? room.avatarSHA256 : nil
        let avatarCandidates = privateBot == nil ? room.avatarCandidates : []
        let roomIsEncrypted = matrixRoom.isEncrypted != false || conversation?.roomIsEncrypted == true
        let pinLimitReached = !room.isPinned && joinedPinnedRoomCount >= RosterProjection.pinLimit
        let actionFailureToken = roomActionFailure.roomID == roomID ? roomActionFailure.token : 0
        let resolvedFounderHandle = room.isFounder ? founderHandle : nil
        let isPrimaryAssistant = assistant?.isDefault ?? false
        let offersLowPriority = company == nil && Self.offersLowPriority(room, founderRoomID: founderRoomID)
        let key = ChatInfoMemoKey(
            roomID: roomID, title: title, subtitle: subtitle, kind: kind,
            avatar: avatar, matrixAvatarURI: matrixAvatarURI, avatarSHA256: avatarSHA256,
            avatarCandidates: avatarCandidates, appAccent: room.appAccent,
            isPinned: room.isPinned, isMuted: room.isMuted, roomIsEncrypted: roomIsEncrypted,
            pinLimitReached: pinLimitReached, profiles: profiles, knownAssistants: knownAssistants,
            appBots: appBots, ownUserID: ownUserID, appLanguage: appLanguage,
            actionFailureToken: actionFailureToken, company: company, isFounder: room.isFounder,
            founderHandle: resolvedFounderHandle, isPrimaryAssistant: isPrimaryAssistant,
            botHandle: assistantBotHandle, topic: matrixRoom.topic,
            isLowPriority: room.isLowPriority, offersLowPriority: offersLowPriority
        )
        if let cached = chatInfoCache, cached.key == key {
            return cached.value
        }
        let members = profiles.sorted { left, right in
            if (left.userID == ownUserID) != (right.userID == ownUserID) { return left.userID == ownUserID }
            let order = left.displayName.compare(right.displayName, options: [.caseInsensitive, .diacriticInsensitive],
                                                 locale: Locale(identifier: appLanguage))
            return order == .orderedSame ? left.userID < right.userID : order == .orderedAscending
        }.map { member in
            ChatInfoMember(userID: member.userID, name: member.displayName,
                           matrixAvatarURI: member.avatarURL,
                           isAssistant: knownAssistants.contains(member.userID),
                           isCurrentUser: member.userID == ownUserID,
                           isApp: appBots.contains(member.userID))
        }
        let value = ChatInfoPresentation(
            roomID: roomID, title: title, subtitle: subtitle, kind: kind,
            avatar: avatar, matrixAvatarURI: matrixAvatarURI,
            avatarSHA256: avatarSHA256, avatarCandidates: avatarCandidates,
            accent: Self.catalogAccent(room.appAccent),
            isPinned: room.isPinned, isMuted: room.isMuted,
            roomIsEncrypted: roomIsEncrypted, pinLimitReached: pinLimitReached,
            members: members, actionFailureToken: actionFailureToken,
            company: company, isFounder: room.isFounder, founderHandle: resolvedFounderHandle,
            isPrimaryAssistant: isPrimaryAssistant, botHandle: assistantBotHandle,
            topic: matrixRoom.topic, isLowPriority: room.isLowPriority,
            offersLowPriority: offersLowPriority
        )
        chatInfoCache = (key, value)
        return value
    }

    /// `RosterProjection.offersLowPriority` for one chat-list row.
    static func offersLowPriority(_ room: LiveProductRoom, founderRoomID: String?) -> Bool {
        let kind: RosterProjection.Room.Kind
        switch room.kind {
        case .people: kind = .person
        case .group: kind = .group
        case .agent: return false
        }
        let projected = RosterProjection.Room(id: room.id, kind: kind,
                                              membership: room.isInvitation ? .invited : .joined,
                                              isFavourite: room.isPinned, isLowPriority: room.isLowPriority)
        return RosterProjection.offersLowPriority(roomID: room.id, rooms: [projected],
                                                  founderRoomID: founderRoomID)
    }

    /// What each assistant is for (the one-line title it was given), by agent
    /// ID, for Settings > Assistants.
    var assistantTitles: [String: String] {
        assistantRoster.agents.reduce(into: [:]) { titles, agent in
            guard let title = agent.title, !title.isEmpty,
                  titles[agent.id.rawValue] == nil else { return }
            titles[agent.id.rawValue] = title
        }
    }

    var assistantDisplayRoster: NativeDisplayRefresh.State<[NativeDisplayAssistant]> {
        var roster = nativeDisplay.roster
        if let entry = roster.entry {
            let privatePrincipals = companyWorkspace.privateCosBindings.agentPrincipals
            var seen = Set<NativeID>()
            let rows = assistantRoster.agents.compactMap(NativeDisplayAssistant.init) + entry.value
            roster.entry = .init(value: rows.filter {
                seen.insert($0.id).inserted && !assistantRoster.retiredIDs.contains($0.id)
                    && !privatePrincipals.contains($0.identity.principal.rawValue)
            },
                                 observedAt: entry.observedAt)
        }
        return roster
    }

    func assistantDefinitionActions(roomID: String) -> AssistantDefinitionActions? {
        guard domainClient != nil, agentForRoom(roomID) != nil else { return nil }
        return AssistantDefinitionActions(
            read: { [weak self] in
                guard let self else { return .failed }
                return await self.readAssistantDefinition(roomID: roomID)
            },
            save: { [weak self] snapshot, definition in
                guard let self else { return .failed }
                return await self.saveAssistantDefinition(roomID: roomID,
                                                          snapshot: snapshot,
                                                          definition: definition)
            },
            rename: { [weak self] snapshot, name in
                guard let self else { return .failed }
                return await self.renameAssistantDefinition(roomID: roomID,
                                                            snapshot: snapshot, name: name)
            }
        )
    }

    /// The loaded place for this assistant, suitable for the card, chat title and roster.
    /// Falls back to persisted `NativeDisplaySnapshots` before the first live read
    /// resolves on cold launch; live reads always revalidate and replace it truthfully.
    func assistantPlace(roomID: String) -> AgentPlaceProjection? {
        if let binding = assistantProjectionBinding(roomID: roomID) {
            return assistantProjections.place(for: binding.agent)
        }
        guard case .signedIn = stage, !signOutInProgress, !rosterAccessWithdrawn,
              agentsRead.value == nil || liveMatrix?.rooms.contains(where: { $0.roomID == roomID }) != true,
              let saved = savedChatList?.first(where: { $0.roomID == roomID }),
              let rawID = saved.assistantID, let rawPrincipal = saved.assistantPrincipal,
              let id = try? NativeID(rawID), let principal = try? NativeID(rawPrincipal) else { return nil }
        let key = NativeDisplayAssistantID(id: id, principal: principal)
        guard nativeDisplay.roster.entry?.value.contains(where: { $0.identity == key }) == true else { return nil }
        return assistantProjections.place(forKey: key)
    }

    func loadAssistantPlace(roomID: String, refresh: Bool = false) async {
        guard let binding = assistantProjectionBinding(roomID: roomID) else { return }
        await assistantProjections.loadPlace(for: binding.agent, client: binding.client, accountID: binding.accountID,
                                             isCurrent: binding.isCurrent, refresh: refresh)
    }

    func assistantPlaceBindingID(roomID: String) -> AssistantPlaceBindingID? {
        assistantProjectionBinding(roomID: roomID)?.id
    }

    private typealias AssistantProjectionBinding = (
        agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
        id: AssistantPlaceBindingID, isCurrent: NativeDispatchGate
    )

    func assistantProjectionBinding(roomID: String) -> AssistantProjectionBinding? {
        guard let agent = agentForRoom(roomID) else { return nil }
        return assistantProjectionBinding(for: agent)
    }

    func assistantProjectionBinding(for agent: AgentsResponse.Agent) -> AssistantProjectionBinding? {
        guard case .signedIn = stage, !signOutInProgress,
              let accountID = context?.runtime.ticket.session.userID, let generation = nativeDisplay.generation,
              let client = domainClient, agent.status == .active else { return nil }
        let id = AssistantPlaceBindingID(accountID: accountID, generation: generation,
                                        client: ObjectIdentifier(client), agentID: agent.id,
                                        principal: agent.principal)
        return (agent, client, accountID, id, { [weak self] in
            guard let self, case .signedIn = self.stage, !self.signOutInProgress,
                  self.context?.runtime.ticket.session.userID == accountID, self.nativeDisplay.generation == generation,
                  self.domainClient === client else { return false }
            return self.agentsRead.value?.agents.contains {
                $0.id == agent.id && $0.principal == agent.principal && $0.status == .active
            } == true
        })
    }

    func refreshAssistantPlaceAfterChange(roomID: String, client: NativeDomainClient, principal: NativeID,
                                                 update: LiveAssistantProjections.PlaceUpdate? = nil,
                                                 extraFence: NativeDispatchGate? = nil) {
        guard extraFence?() != false,
              let binding = assistantProjectionBinding(roomID: roomID), binding.client === client,
              binding.agent.principal == principal else { return }
        refreshAssistantPlace(binding, update: update, extraFence: extraFence)
    }

    func refreshAssistantPlace(_ binding: AssistantProjectionBinding,
                                       update: LiveAssistantProjections.PlaceUpdate? = nil,
                                       extraFence: NativeDispatchGate? = nil) {
        let effectiveCurrent: NativeDispatchGate = if let extraFence {
            { binding.isCurrent() && extraFence() }
        } else {
            binding.isCurrent
        }
        Task { [assistantProjections] in
            await assistantProjections.loadPlace(for: binding.agent, client: binding.client,
                                                 accountID: binding.accountID, isCurrent: effectiveCurrent,
                                                 refresh: true, update: update)
        }
    }

    func assistantModelActions(roomID: String) -> AssistantModelActions? {
        guard let accountID = context?.runtime.ticket.session.userID,
              let client = domainClient, let agent = agentForRoom(roomID) else { return nil }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        return AssistantModelActions(
            matrixAccountID: accountID,
            read: { [weak self] in
                guard let self, current() else { return .failed }
                return await self.readAssistantModels(roomID: roomID)
            },
            save: { [weak self] snapshot, model, effort, requestID, work, selectionIsCurrent in
                guard let self, current() else { return .failed }
                return await self.saveAssistantModel(roomID: roomID, snapshot: snapshot,
                                                     model: model, effort: effort, requestID: requestID,
                                                     work: work, selectionIsCurrent: selectionIsCurrent)
            },
            faceKey: .init(accountID: accountID, roomID: roomID, principal: agent.principal.rawValue),
            isCurrent: current,
            // REQ-WORK-CONSENT-UX-01: the private assistant chat's consent card
            // and fallback-line Allow; never a company or Chief of Staff room.
            workConsent: admitsWorkConsent(roomID: roomID) ? workConsentActions() : nil,
            // The same chats only: Mac priority and "Answered on" are personal.
            ownMacs: admitsWorkConsent(roomID: roomID)
                ? OwnMacAccess(store: workRelayPriorityStore, agentPrincipal: agent.principal) : nil
        )
    }

    func assistantModelDestinationActions(roomID: String) -> AssistantModelDestinationActions? {
        guard let accountID = context?.runtime.ticket.session.userID,
              let client = domainClient, let agent = agentForRoom(roomID) else { return nil }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        return AssistantModelDestinationActions(
            matrixAccountID: accountID,
            isCurrent: current,
            read: { [weak self] in
                guard let self, current() else { return .unavailable }
                return await self.readAssistantModelDestinations(roomID: roomID)
            },
            readOffer: { [weak self] in
                guard let self, current() else { return .unavailable }
                return await self.readAssistantModels(roomID: roomID)
            },
            save: { [weak self] snapshot, destination, model, effort, requestID in
                guard let self, current() else { return .refused(nil) }
                return await self.saveAssistantModelDestination(
                    roomID: roomID, snapshot: snapshot, destination: destination,
                    model: model, effort: effort, requestID: requestID
                )
            },
            subscriptions: AssistantSubscriptionActions(
                read: PhoneSubscriptionAccountReads(
                    chatGPT: { try await client.chatGPTRelayStatus() },
                    openCodeGo: { try await client.providerConnectionsStatus() },
                    accountConnections: { try await client.accountConnections() },
                    isCurrent: current
                ),
                save: { [weak self] snapshot, source, model, effort, requestID, consent, isSelectionCurrent in
                    guard isSelectionCurrent() else { return .cancelled }
                    guard let self, current() else { return .refused(nil) }
                    return await self.saveAssistantModelSubscription(
                        roomID: roomID, snapshot: snapshot, source: source,
                        model: model, effort: effort, requestID: requestID, consent: consent,
                        isSelectionCurrent: isSelectionCurrent
                    )
                },
                // Bound to the client and scope this picker opened with: a
                // sign-out, account switch or another assistant never lends
                // its answer to this pick.
                training: ChatGPTTrainingActions(
                    read: { [weak self] in
                        guard let self, current() else { return nil }
                        return await self.readChatGPTTraining(client: client, isCurrent: current)
                    },
                    confirm: { [weak self] connectionID, isSelectionCurrent in
                        guard let self else { return .unavailable }
                        return await self.confirmChatGPTTraining(client: client, connectionID: connectionID) {
                            current() && isSelectionCurrent()
                        }
                    }
                ),
                makeConnectionsPoll: { Self.accountPlanPoll(client: client, isCurrent: current) }
            ),
            makeWorkSelection: { [weak self] in
                guard let self, current(),
                      AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent) else { return nil }
                let principal = agent.principal
                if let shared = self.modelBootstrapStore.sharedWorkSelection(for: principal) {
                    return shared
                }
                let calls = WorkSelectionCalls(
                    read: { targetPrincipal, isCurrent in
                        try await client.workSelection(agentPrincipal: targetPrincipal, isCurrent: isCurrent)
                    },
                    readEligibility: { targetPrincipal, isCurrent in
                        try await client.workPlanEligibility(agentPrincipal: targetPrincipal, isCurrent: isCurrent)
                    },
                    write: { [weak self] targetPrincipal, selection, revision, isCurrent in
                        guard let self, await self.aiConsentFreshAnswer() == .allowed, isCurrent() else {
                            throw NativeDomainClientFailure.cancelled
                        }
                        let consentRevision = self.aiConsentRevision
                        return try await client.setWorkSelection(
                            agentPrincipal: targetPrincipal, selection: selection,
                            expectedRevision: revision,
                            isCurrent: { [weak self] in
                                guard let self else { return false }
                                return isCurrent()
                                    && self.aiConsentRevision == consentRevision
                                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                            }
                        )
                    },
                    readMachines: { plan, isCurrent in
                        try await client.workPlanMachines(plan: plan, isCurrent: isCurrent)
                    }
                )
                let picker = PhoneModelPickerWorkSelection(
                    agentPrincipal: principal,
                    calls: calls,
                    isCurrent: current,
                    onSaveCompleted: { [weak self] reconciled, saveGate in
                        guard let self, current(), saveGate(),
                              AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent) else { return }
                        let consentRevision = self.aiConsentRevision
                        let liveFence: NativeDispatchGate = { [weak self] in
                            guard let self else { return false }
                            return current()
                                && saveGate()
                                && self.aiConsentRevision == consentRevision
                                && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                        }
                        self.modelBootstrapStore.recordWorkSelection(reconciled, for: principal)
                        self.refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: principal,
                                                              update: .work(reconciled), extraFence: liveFence)
                    },
                    onWriteInvalidated: { [weak self] in
                        guard let self, current() else { return }
                        self.modelBootstrapStore.invalidate(agentPrincipal: principal)
                    }
                )
                self.workModelPickers.add(picker)
                return picker
            },
            faceKey: .init(accountID: accountID, roomID: roomID, principal: agent.principal.rawValue),
            bootstrapStore: modelBootstrapStore,
            agentPrincipal: agent.principal
        )
    }

    func assistantHomeActions(roomID: String) -> AssistantHomeActions? {
        guard let accountID = context?.runtime.ticket.session.userID,
              let client = domainClient, agentForRoom(roomID) != nil else { return nil }
        return AssistantHomeActions(
            matrixAccountID: accountID,
            // Owner writes are bearer-authorized on the authenticated phone channel.
            read: { [weak self] in
                guard let self else { return .failed }
                return await self.readAssistantHome(roomID: roomID)
            },
            catalog: { [weak self] deviceID in
                guard let self else { return .failed }
                return await self.readAssistantHomeCatalog(roomID: roomID, deviceID: deviceID)
            },
            preflight: { [weak self] input, requestID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.preflightAssistantHome(roomID: roomID, input: input, requestID: requestID)
            },
            move: { [weak self] input, requestID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.moveAssistantHome(roomID: roomID, input: input, requestID: requestID)
            },
            cancel: { [weak self] input, requestID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.cancelAssistantHomeMove(roomID: roomID, input: input, requestID: requestID)
            },
            progress: { [weak self] moveID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.readAssistantHomeProgress(roomID: roomID, moveID: moveID)
            },
            writeModel: { [weak self] input, requestID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.writeAssistantHomeModel(roomID: roomID, input: input, requestID: requestID)
            },
            application: { [weak self] in
                guard let self else { return nil }
                return await self.readAssistantHomeApplication(roomID: roomID)
            }
        )
    }

    private func assistantTurnStopRoute(roomID: String) -> CloudAssistantTurnStop? {
        guard conversation?.roomID == roomID, conversation?.kind == .assistant,
              liveMatrix?.isReady == true, agentsRead.condition == .fresh,
              let agent = agentForRoom(roomID) else { return nil }
        return CloudAssistantTurnStop(agent: agent, roomID: roomID,
                                      routeAvailable: domainClient != nil)
    }

    func assistantTurnStopActions(roomID: String) -> AssistantTurnStopActions? {
        guard let store = conversation, let client = domainClient,
              let route = assistantTurnStopRoute(roomID: roomID) else { return nil }
        let generation = assistantLifecycleGeneration
        let accountGeneration = appAccountGeneration
        let unavailableTargets = assistantTurnStopUnavailable[route.agentPrincipal] ?? []
        return AssistantTurnStopActions(unavailableTargets: unavailableTargets,
                                        supportsScheduledStop: route.supportsScheduledStop) { [weak self, weak store] intent in
            guard let self, let store, self.conversation === store, self.domainClient === client,
                  self.appAccountGeneration == accountGeneration,
                  self.assistantLifecycleGeneration == generation,
                  self.assistantTurnStopRoute(roomID: roomID) == route else { return .failed }
            if self.appleSources.isFeatureEnabled, case let .turn(eventID) = intent.target {
                self.appleSources.cancelPending(ownerEventID: eventID)
            }
            var unavailableTarget: AssistantTurnStopIntent.Target?
            let result = await route.stop(intent, using: client,
                                          unavailableTargets: self.assistantTurnStopUnavailable[route.agentPrincipal] ?? [],
                                          onRouteUnavailable: { unavailableTarget = $0 })
            // The initiated request belongs to the account and exact target,
            // even when the app has since closed or reopened its room.
            guard self.appAccountGeneration == accountGeneration else { return .failed }
            if let unavailableTarget, self.domainClient === client,
               self.assistantLifecycleGeneration == generation {
                self.assistantTurnStopUnavailable[route.agentPrincipal, default: []].insert(unavailableTarget)
            }
            return result
        }
    }

    func assistantAvatarActions(roomID: String) -> AssistantAvatarActions? {
        guard domainClient != nil, agentForRoom(roomID) != nil else { return nil }
        return AssistantAvatarActions(save: { [weak self] image in
            guard let self else { return .failed }
            return await self.saveAssistantAvatar(roomID: roomID, image: image)
        })
    }

    // MARK: AS-4 retire, AS-5 handle, AS-3 create follow-ups

    /// Desktop's "Delete {name}…" (AS-4): non-primary only. Retiring is one
    /// platform transaction; only after it succeeds does the phone take this
    /// chat off the list (desktop `retired-agent-rooms.ts`: leave + forget, an
    /// account-wide Delete chat that keeps history on the server). A failure
    /// changes nothing here.
    func assistantRetireActions(roomID: String) -> AssistantRetireActions? {
        guard domainClient != nil, let agent = agentForRoom(roomID), !agent.isDefault else { return nil }
        let assistantID = agent.id
        return AssistantRetireActions(retire: { [weak self] in
            guard let self else { return .failed }
            return await self.retireAssistant(roomID: roomID, assistantID: assistantID)
        })
    }

    private func retireAssistant(roomID: String, assistantID: NativeID) async -> AssistantRetireResult {
        guard let current = context, !signOutInProgress, let client = domainClient, let agent = agentForRoom(roomID),
              agent.id == assistantID, !agent.isDefault else { return .failed }
        let installation = current.installation
        guard await aiConsentFreshAnswer() == .allowed,
              context?.installation == installation, !signOutInProgress,
              domainClient === client, agentForRoom(roomID)?.id == assistantID else { return .failed }
        let consentRevision = aiConsentRevision
        let oneToOne = (liveMatrix?.rooms.first(where: { $0.roomID == roomID })?.memberCount ?? 3) <= 2
            || cachedChatList.contains { $0.roomID == roomID && $0.isAssistantConversation }
        do {
            _ = try await client.retireAgent(assistantID: assistantID) { [weak self] in
                guard let self else { return false }
                return self.context?.installation == installation && !self.signOutInProgress
                    && self.domainClient === client && self.agentForRoom(roomID)?.id == assistantID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
        } catch {
            LiveFlowLog.creation(.assistant, outcome: "retire_failed")
            return .failed
        }
        LiveFlowLog.creation(.assistant, outcome: "retired")
        guard context?.installation == current.installation, !signOutInProgress else { return .retired }
        let identity = NativeDisplayAssistantID(agent)
        nativeDisplay.removeAssistant(identity)
        assistantProjections.removeAssistant(identity)
        assistantRoster.retire(agent)
        if oneToOne { retiredAssistantRoomIDs.insert(roomID) }
        if let liveMatrix { invalidateCachedRosterPreviews(using: liveMatrix, rooms: liveMatrix.rooms) }
        if let response = agentsRead.value {
            let condition = agentsRead.condition
            agentsRead.receive(response.retiring(assistantRoster.retiredIDs))
            if condition != .fresh { agentsRead.fail(condition) }
        }
        if let domainClient {
            configureCommerceTargets(client: domainClient, accountID: current.runtime.ticket.session.userID)
        }
        if oneToOne {
            LastPersonalChatStore(matrixUserID: current.runtime.ticket.session.userID).beginExit(roomID)
        } else {
            refreshConversationIdentity()
        }
        if let domainClient { _ = await refreshAgentRoster(using: domainClient) }
        // Only the owner's one-to-one chat with it leaves the list; a room
        // with anyone else in it stays, as on desktop.
        if oneToOne, context?.installation == current.installation, !signOutInProgress, let matrix = liveMatrix {
            if await matrix.exit(roomID: roomID, forget: true) == false, liveMatrix === matrix {
                _ = await matrix.exit(roomID: roomID, forget: true)
            }
        }
        return .retired
    }

    /// Settings › Account › Public handle: the signed-in person's own
    /// directory calls (no `assistantId`; the bearer names the person). Each
    /// call is bound to this account and this domain client: after sign-out,
    /// an account switch or a replaced session it refuses (`cancelled`)
    /// before sending, and a claim or rename stops at dispatch. Reads and
    /// changes run in order on `handleChanges`, whichever editor asked, so an
    /// older answer never lands over a newer one; answers update the
    /// verified-handle cache, so the header, the account menu and Settings
    /// show the new handle at once. A replayed change publishes a fresh
    /// `current`, never its historical answer.
    func accountHandleActions() -> AccountHandleActions? {
        guard let liveClient = domainClient, let owner = context?.runtime.ticket.session.userID else { return nil }
        let isCurrent: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.domainClient === liveClient && self.context?.runtime.ticket.session.userID == owner
        }
        let bound: @MainActor () throws -> NativeDomainClient = {
            guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
            return liveClient
        }
        let directory = AccountHandleDirectory(
            current: { try await bound().aliasCurrent() },
            claim: { try await bound().aliasClaim($0, isCurrent: isCurrent) },
            rename: { try await bound().aliasRename($0, isCurrent: isCurrent) },
            isCurrent: isCurrent,
            adopt: { [weak self] handle in self?.handleStore.adoptOwnHandle(handle, for: owner) },
            changeStarted: { [weak self] in self?.handleStore.ownChangeStarted(for: owner) },
            changeEnded: { [weak self] in self?.handleStore.ownChangeEnded(for: owner) })
        return AccountHandleActions(
            accountID: owner,
            changes: handleChanges,
            directory: directory,
            check: { try await bound().aliasCheck(handle: $0) })
    }

    /// The card's bot handle editor (AS-5): the directory calls for this
    /// assistant, by its directory ID. Every call goes through the current
    /// domain client; a replaced session refuses rather than writing as the
    /// old one.
    func assistantHandleActions(roomID: String) -> AssistantHandleActions? {
        guard domainClient != nil, let agent = agentForRoom(roomID) else { return nil }
        return assistantHandleActions(assistantID: agent.id)
    }

    func assistantHandleActions(assistantID: NativeID) -> AssistantHandleActions {
        let client: @MainActor () throws -> NativeDomainClient = { [weak self] in
            guard let client = self?.domainClient else { throw NativeDomainClientFailure.transportUnavailable }
            return client
        }
        return AssistantHandleActions(
            assistantID: assistantID,
            current: { try await client().aliasCurrent(assistantID: assistantID) },
            check: { try await client().aliasCheck(handle: $0, assistantID: assistantID) },
            claim: { [weak self] input in
                guard let self else { throw NativeDomainClientFailure.cancelled }
                let liveClient = try client()
                guard await self.aiConsentFreshAnswer() == .allowed, self.domainClient === liveClient else {
                    throw NativeDomainClientFailure.cancelled
                }
                let consentRevision = self.aiConsentRevision
                return try await liveClient.aliasClaim(input) { [weak self] in
                    guard let self else { return false }
                    return self.domainClient === liveClient
                        && self.aiConsentRevision == consentRevision
                        && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                }
            },
            rename: { [weak self] input in
                guard let self else { throw NativeDomainClientFailure.cancelled }
                let liveClient = try client()
                guard await self.aiConsentFreshAnswer() == .allowed, self.domainClient === liveClient else {
                    throw NativeDomainClientFailure.cancelled
                }
                let consentRevision = self.aiConsentRevision
                return try await liveClient.aliasRename(input) { [weak self] in
                    guard let self else { return false }
                    return self.domainClient === liveClient
                        && self.aiConsentRevision == consentRevision
                        && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                }
            }
        )
    }

    /// Checks a handle before the new assistant exists: the directory answers
    /// for "an assistant of this account", so the primary (or any of the
    /// owner's assistants) asks, as desktop's create sheet does. The platform
    /// checks again at claim time.
    var newAssistantHandleCheck: (@MainActor (NativeHandle) async throws -> AgentAliasCheck)? {
        let agents = agentsRead.value?.agents.filter { $0.status == .active } ?? []
        guard domainClient != nil,
              let checker = agents.first(where: \.isDefault) ?? agents.first else { return nil }
        let actions = assistantHandleActions(assistantID: checker.id)
        return { try await actions.check($0) }
    }

    /// The owner's assistants' names, for the create sheet's duplicate check.
    var assistantNames: [String] {
        (agentsRead.value?.agents ?? []).filter { $0.status == .active }.map(\.displayName)
    }

    /// What the create sheet finishes once the new assistant's room is open:
    /// its persona, its handle and its photo, each retried on its own.
    func assistantCreateFollowUp(roomID: String) -> AssistantCreateFollowUp? {
        guard agentForRoom(roomID) != nil else { return nil }
        return AssistantCreateFollowUp(definition: assistantDefinitionActions(roomID: roomID),
                                       avatar: assistantAvatarActions(roomID: roomID),
                                       handles: assistantHandleActions(roomID: roomID))
    }

    func assistantPresentationActions(roomID: String) -> AssistantPresentationActions? {
        guard domainClient != nil, agentForRoom(roomID) != nil else { return nil }
        return AssistantPresentationActions(
            read: { [weak self] in
                guard let self else { return .failed }
                return await self.readAssistantPresentation(roomID: roomID)
            },
            save: { [weak self] snapshot, title, mark in
                guard let self else { return .failed }
                return await self.saveAssistantPresentation(roomID: roomID, snapshot: snapshot,
                                                            title: title, mark: mark)
            }
        )
    }

    func assistantRoutineActions(roomID: String) -> AssistantRoutineActions? {
        guard domainClient != nil, let agent = agentForRoom(roomID) else { return nil }
        return AssistantRoutineActions(
            scope: agent.id.rawValue,
            read: { [weak self] in
                guard let self else { return .failed }
                return await self.readAssistantRoutines(roomID: roomID)
            },
            create: { [weak self] value in
                guard let self else { return .failed }
                return await self.createAssistantRoutine(roomID: roomID, value: value)
            },
            update: { [weak self] value in
                guard let self else { return .failed }
                return await self.updateAssistantRoutine(roomID: roomID, value: value)
            },
            run: { [weak self] value in
                guard let self else { return .failed }
                return await self.runAssistantRoutine(roomID: roomID, value: value)
            },
            delete: { [weak self] value in
                guard let self else { return .failed }
                return await self.deleteAssistantRoutine(roomID: roomID, value: value)
            },
            runs: { [weak self] routineID in
                guard let self else { return .failed }
                return await self.readAssistantRoutineRuns(roomID: roomID, routineID: routineID)
            }
        )
    }

    private func readAssistantDefinition(roomID: String) async -> AssistantDefinitionLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let value = try await client.agentDefinition(assistantID: agent.id)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id else { return .failed }
            return .value(value)
        } catch {
            return .failed
        }
    }

    private func saveAssistantDefinition(roomID: String,
                                         snapshot: AgentDefinitionSnapshot,
                                         definition: PortableAssistantDefinition)
        async -> AssistantDefinitionSaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.assistant.id == agent.id else { return .failed }
        let agentID = agent.id
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
        let consentRevision = aiConsentRevision
        do {
            let write = try AgentDefinitionWrite(snapshot: snapshot, definition: definition)
            let value = try await client.writeAgentDefinition(assistantID: agentID, value: write) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            return .saved(value)
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure, http.response.error == .conflict else { return .failed }
            let latest = try? await client.agentDefinition(assistantID: agentID)
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            return .conflict(latest)
        } catch {
            return .failed
        }
    }

    private func renameAssistantDefinition(roomID: String,
                                           snapshot: AgentDefinitionSnapshot,
                                           name: String) async -> AssistantRenameResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.assistant.id == agent.id,
              let definition = snapshot.definition else { return .failed }
        let agentID = agent.id
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
        let consentRevision = aiConsentRevision
        do {
            let write = try AgentDefinitionWrite(snapshot: snapshot, displayName: name,
                                                 definition: definition)
            let value = try await client.writeAgentDefinition(assistantID: agentID, value: write) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            return .renamed(value)
        } catch let failure as NativeDomainClientFailure {
            switch failure {
            case let .assistantName(reason):
                return .refused(reason)
            case let .http(http) where http.response.error == .conflict:
                let latest = try? await client.agentDefinition(assistantID: agentID)
                guard domainClient === client, agentForRoom(roomID)?.id == agentID else {
                    return .failed
                }
                return .conflict(latest)
            default:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    private func readAssistantModels(roomID: String) async -> AssistantModelLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        return await readAssistantModels(for: agent.principal, client: client, isCurrent: current)
    }

    private func readAssistantModels(for principal: NativeID,
                                     client: NativeDomainClient,
                                     isCurrent: @escaping NativeDispatchGate) async -> AssistantModelLoadResult {
        do {
            let value = try await modelOfferState(for: principal).read(isCurrent: isCurrent) {
                try await client.managedModels(agentPrincipal: principal)
            }
            return .value(value)
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure,
               http.response.error == .unavailable || http.response.error == .denied {
                return .unavailable
            }
            return .failed
        } catch {
            return .failed
        }
    }

    private func saveAssistantModel(roomID: String,
                                    snapshot: ManagedModelSnapshot,
                                    model: String,
                                    effort: ManagedModelEffort,
                                    requestID: NativeID, work: WorkModelSelectionSnapshot?,
                                    selectionIsCurrent: @escaping NativeDispatchGate) async -> AssistantModelSaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.agentPrincipal == agent.principal else { return .failed }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        guard await aiConsentFreshAnswer() == .allowed, current() else { return .failed }
        let consentRevision = aiConsentRevision
        let consentGatedSelection: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return selectionIsCurrent()
                && self.aiConsentRevision == consentRevision
                && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
        }
        let result = await modelOfferState(for: agent.principal).save(
            from: snapshot, choice: .offer(model: model, effort: effort), requestID: requestID,
            refreshAfterSecondConflict: false,
            isCurrent: current, fetch: { try await client.managedModels(agentPrincipal: agent.principal) },
            isSelectionCurrent: consentGatedSelection
        ) { fence, id, isCurrent in
            let write = try ManagedModelWrite(requestId: id, snapshot: fence, model: model, effort: effort)
            if let work {
                return try await client.writeManagedModelEffort(
                    agentPrincipal: agent.principal, value: write, work: work,
                    isCurrent: isCurrent
                )
            }
            return try await client.writeManagedModel(agentPrincipal: agent.principal, value: write, isCurrent: isCurrent)
        }
        switch result {
        case let .saved(value):
            modelBootstrapStore.recordOffer(value, for: agent.principal)
            modelBootstrapStore.recordWorkSelection(.init(revision: value.revision, selection: nil),
                                                    for: agent.principal)
            refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal,
                                             update: .work(.init(revision: value.revision, selection: nil)))
            return .saved(value)
        case let .refused(latest), let .preconditionChanged(latest): return .conflict(latest)
        case .failed, .cancelled: return .failed
        }
    }

    private func readAssistantModelDestinations(roomID: String) async
        -> AssistantModelDestinationLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        return await readAssistantModelDestinations(for: agent.principal, client: client, isCurrent: current)
    }

    private func readAssistantModelDestinations(for principal: NativeID,
                                                client: NativeDomainClient,
                                                isCurrent: @escaping NativeDispatchGate) async
        -> AssistantModelDestinationLoadResult {
        let destinationState = modelDestinationState(for: principal)
        do {
            let snapshot = try await destinationState.read(isCurrent: isCurrent) {
                try await client.managedModelDestinations(agentPrincipal: principal)
            }
            return .value(snapshot)
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure,
               [.notFound, .denied, .unavailable].contains(http.response.error) {
                return .unavailable
            }
            return .failed
        } catch {
            return .failed
        }
    }

    private func readAssistantHome(roomID: String) async -> AssistantHomeLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let snapshot = try await client.agentHome(agentPrincipal: agent.principal)
            async let destinationsRead = client.managedModelDestinations(agentPrincipal: agent.principal)
            async let cloudRead = client.managedModels(agentPrincipal: agent.principal)
            let application: AgentHomeModelApplication?
            if snapshot.placement.location.deviceID != nil {
                application = try? await client.agentHomeModelApplication(agentPrincipal: agent.principal)
            } else { application = nil }
            let destinations = try await destinationsRead
            let cloud = try await cloudRead
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal,
                  snapshot.placement.agentPrincipal == agent.principal,
                  application.map({ $0.homeID == snapshot.placement.homeID
                      && $0.homeEpoch == snapshot.placement.homeEpoch }) ?? true else { return .failed }
            return .value(AssistantHomeValue(snapshot: snapshot, destinations: destinations,
                                             cloudModels: cloud, application: application,
                                             choiceOverride: nil, pendingNextTurn: false))
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure,
               [.notFound, .denied, .unavailable].contains(http.response.error) { return .unavailable }
            return .failed
        } catch { return .failed }
    }

    private func readAssistantHomeCatalog(roomID: String, deviceID: NativeID) async
        -> AssistantHomeCatalogResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let catalog = try await client.agentHomeCatalog(agentPrincipal: agent.principal,
                                                            deviceServiceID: deviceID)
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else { return .failed }
            return .value(catalog)
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure,
               [.notFound, .denied, .unavailable].contains(http.response.error) { return .unavailable }
            return .failed
        } catch { return .failed }
    }

    private func preflightAssistantHome(roomID: String, input: AgentHomePreflightInput,
                                        requestID: NativeID) async
        -> Result<AgentHomeMovePreflight, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              input.agentPrincipal == agent.principal else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
            return .failure(NativeDomainClientFailure.cancelled)
        }
        let consentRevision = aiConsentRevision
        do {
            let result = try await client.preflightAgentHomeMove(input, requestID: requestID) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.principal == agent.principal
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal,
                  result.common.agentPrincipal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            guard aiConsentRevision == consentRevision,
                  AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else {
                return .failure(NativeDomainClientFailure.cancelled)
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func moveAssistantHome(roomID: String, input: AgentHomeMoveInput,
                                   requestID: NativeID) async
        -> Result<AgentHomeMoveCommandResult, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              input.agentPrincipal == agent.principal else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
            return .failure(NativeDomainClientFailure.cancelled)
        }
        let consentRevision = aiConsentRevision
        do {
            let result = try await client.moveAgentHome(input, requestID: requestID) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.principal == agent.principal
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            if case let .progress(progress) = result {
                if progress.baseStatus == .committed {
                    refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal,
                                                     update: .moved(progress))
                }
                return .success(result)
            }
            guard aiConsentRevision == consentRevision,
                  AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else {
                return .failure(NativeDomainClientFailure.cancelled)
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func cancelAssistantHomeMove(roomID: String, input: AgentHomeCancelInput,
                                         requestID: NativeID) async
        -> Result<AgentHomeMoveCommandResult, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              input.agentPrincipal == agent.principal else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        do {
            let result = try await client.cancelAgentHomeMove(input, requestID: requestID)
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            if case let .progress(progress) = result, progress.baseStatus == .committed {
                refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal,
                                                 update: .moved(progress))
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func readAssistantHomeProgress(roomID: String, moveID: NativeID) async
        -> Result<AgentHomeMoveProgress, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID) else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        do {
            let result = try await client.agentHomeMoveProgress(agentPrincipal: agent.principal,
                                                                moveID: moveID)
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            if result.baseStatus == .committed {
                refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal,
                                                 update: .moved(result))
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func writeAssistantHomeModel(roomID: String, input: AgentHomeModelChoiceInput,
                                         requestID: NativeID) async
        -> Result<AgentHomeModelChoiceResult, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              input.agentPrincipal == agent.principal else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
            return .failure(NativeDomainClientFailure.cancelled)
        }
        let consentRevision = aiConsentRevision
        do {
            let result = try await client.writeAgentHomeModelChoice(input, requestID: requestID) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.principal == agent.principal
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            guard aiConsentRevision == consentRevision,
                  AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else {
                return .failure(NativeDomainClientFailure.cancelled)
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func readAssistantHomeApplication(roomID: String) async -> AgentHomeModelApplication? {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return nil }
        let result = try? await client.agentHomeModelApplication(agentPrincipal: agent.principal)
        guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else { return nil }
        return result
    }

    private func saveAssistantModelDestination(roomID: String,
                                               snapshot: ManagedModelDestinationSnapshot,
                                               destination: ManagedModelDestinationID,
                                               model: String,
                                               effort: ManagedModelEffort?,
                                               requestID: NativeID) async
        -> AssistantModelDestinationSaveResult {
        let result = await saveAssistantDestinationChoice(roomID: roomID, snapshot: snapshot,
                                                          choice: .destination(destination, model: model, effort: effort),
                                                          requestID: requestID) {
            client, principal, fence, id, isCurrent in
            let write = try ManagedModelDestinationWrite(
                requestId: id, snapshot: fence, destination: destination, model: model, effort: effort
            )
            return try await client.writeManagedModelDestination(agentPrincipal: principal, value: write,
                                                                 isCurrent: isCurrent)
        }
        switch result {
        case let .saved(value): return .saved(value)
        case let .refused(latest), let .preconditionChanged(latest): return .refused(latest)
        case .cancelled: return .cancelled
        case .failed: return .refused(nil)
        }
    }

    private static func accountPlanPoll(client: NativeDomainClient?, isCurrent: @escaping @MainActor () -> Bool)
        -> AccountPlanPoll {
        AccountPlanPoll(isCurrent: isCurrent,
                        readReadiness: { await client?.workPlanReadiness() ?? .unavailable },
                        readRegistry: { try? await client?.accountConnections(.poll) })
    }

    /// Settings reads and sheet polls are bound to this account and client.
    func accountConnectionsActions() -> AccountConnectionsActions {
        let client = domainClient
        let generation = accountScopeGeneration
        let current: @MainActor () -> Bool = { [weak self] in
            self?.accountScopeGeneration == generation && self?.domainClient === client
        }
        return AccountConnectionsActions(
            scope: .init(generation: generation, client: client.map { ObjectIdentifier($0) }),
            isCurrent: current,
            read: { try? await client?.accountConnections() },
            readReadiness: { await client?.workPlanReadiness() ?? .unavailable },
            makePoll: { Self.accountPlanPoll(client: client, isCurrent: current) },
            readConsent: { plan in
                guard let client, current() else { return nil }
                return try? await client.workPlanConsent(plan: plan, isCurrent: current)
            },
            revokeConsent: { [weak self] plan in
                guard let client, current() else { return false }
                do {
                    try await client.revokeWorkPlanConsent(plan: plan, isCurrent: current)
                    self?.modelBootstrapStore.invalidateAccount()
                    return true
                } catch {
                    return false
                }
            },
            readAccountConsent: { [weak self] in
                guard let client, current() else { return nil }
                let record = try? await client.readWorkAccountConsent(isCurrent: current)
                guard current() else { return nil }
                return self?.noteWorkAccountConsent(record, generation: generation)
            },
            setAccountConsent: { [weak self] alsoWhenScheduled, resumePlan in
                guard let client, current() else { return nil }
                let record = try? await client.setWorkAccountConsent(alsoWhenScheduled: alsoWhenScheduled,
                                                                     resumePlan: resumePlan, isCurrent: current)
                guard current() else { return nil }
                if record != nil { self?.modelBootstrapStore.invalidateAccount() }
                return self?.noteWorkAccountConsent(record, generation: generation)
            },
            revokeAccountConsent: { [weak self] in
                guard let client, current() else { return nil }
                let record = try? await client.revokeWorkAccountConsent(isCurrent: current)
                guard current() else { return nil }
                if record != nil {
                    self?.modelBootstrapStore.invalidateAccount()
                    self?.modelBootstrapStore.clearDurableWorkFaces()
                }
                return self?.noteWorkAccountConsent(record, generation: generation)
            }
        )
    }

    private func currentWorkConsentSession(_ generation: UInt64) -> WorkConsentSession {
        guard generation == accountScopeGeneration else { return WorkConsentSession(generation: generation) }
        return workConsentSession.generation == generation ? workConsentSession
            : WorkConsentSession(generation: generation)
    }

    /// Keeps a server record for this scope and hands it back (nil stays nil:
    /// a failure never replaces the last record).
    private func noteWorkAccountConsent(_ record: WorkAccountConsentRecord?,
                                        generation: UInt64) -> WorkAccountConsentRecord? {
        guard let record, generation == accountScopeGeneration else { return record }
        var session = currentWorkConsentSession(generation)
        session.record = record
        workConsentSession = session
        return record
    }

    /// The chat's consent card and the fallback line's Allow, bound to this
    /// account and client. Allow always also covers scheduled routines
    /// (blueprint §2.3 Flow 2).
    func workConsentActions() -> WorkConsentActions? {
        guard let client = domainClient else { return nil }
        let generation = accountScopeGeneration
        let current: @MainActor () -> Bool = { [weak self] in
            self?.accountScopeGeneration == generation && self?.domainClient === client
        }
        return WorkConsentActions(
            read: { [weak self] in
                guard current() else { return nil }
                let record = try? await client.readWorkAccountConsent(isCurrent: current)
                guard current() else { return nil }
                return self?.noteWorkAccountConsent(record, generation: generation)
            },
            allow: { [weak self] resumePlan in
                guard current() else { return nil }
                let record = try? await client.setWorkAccountConsent(alsoWhenScheduled: true, resumePlan: resumePlan,
                                                                     isCurrent: current)
                guard current() else { return nil }
                if record != nil { self?.modelBootstrapStore.invalidateAccount() }
                return self?.noteWorkAccountConsent(record, generation: generation)
            },
            known: { [weak self] in self?.currentWorkConsentSession(generation).record },
            isResolved: { [weak self] eventID in
                self?.currentWorkConsentSession(generation).resolved.contains(eventID) == true
            },
            resolve: { [weak self] eventID in
                guard let self, current() else { return }
                var session = self.currentWorkConsentSession(generation)
                session.resolved.insert(eventID)
                self.workConsentSession = session
            }
        )
    }

    /// The account's ChatGPT-with-Google training-off confirmation, read from
    /// the platform each time a ChatGPT pick asks, with the client and scope
    /// the pick was made in. nil is "could not read", which the picker never
    /// treats as confirmed.
    private func readChatGPTTraining(client: NativeDomainClient,
                                     isCurrent: () -> Bool) async -> ChatGPTTrainingStatus? {
        guard isCurrent() else { return nil }
        let status = try? await client.chatGPTTraining()
        guard isCurrent() else { return nil }
        return status
    }

    /// Sends the person's explicit confirmation for the connection the card
    /// read. A sign-out, account switch or scope change mid-flight is "unavailable".
    private func confirmChatGPTTraining(client: NativeDomainClient, connectionID: String,
                                        isCurrent: @MainActor () -> Bool) async -> ChatGPTTrainingConfirmResult {
        guard isCurrent(), await aiConsentFreshAnswer() == .allowed, isCurrent() else { return .unavailable }
        let consentRevision = aiConsentRevision
        let result = await client.confirmChatGPTTraining(connectionID: connectionID) {
            isCurrent()
                && self.aiConsentRevision == consentRevision
                && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
        }
        guard isCurrent(), aiConsentRevision == consentRevision,
              AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else { return .unavailable }
        if case .confirmed = result {
            modelBootstrapStore.invalidateAccount()
        }
        return result
    }

    /// The cloud destination switched to a subscription model (1.4 / 1.5),
    /// with the same conflict readback as the Atum destination write. A
    /// ChatGPT write carries the consent decision the gate or card read; it
    /// is re-read before the automatic retry after a revision conflict and
    /// after any refusal, and a changed decision returns to the card instead
    /// of retrying. The PUT itself takes no consent precondition (platform
    /// 0336 closed key set); the atomic server check is a platform follow-up
    /// (`docs/ports/w4-e2-google-training-off.md`).
    private func saveAssistantModelSubscription(roomID: String,
                                                snapshot: ManagedModelDestinationSnapshot,
                                                source: ManagedModelDestinationSource,
                                                model: String,
                                                effort: ManagedModelEffort,
                                                requestID: NativeID,
                                                consent: ChatGPTTrainingConsent?,
                                                isSelectionCurrent: @escaping NativeDispatchGate) async
        -> AssistantModelDestinationSaveResult {
        var recheck: ChatGPTTrainingRecheck?
        if source == .chatGPTPlan {
            // Never a ChatGPT write without the decision it is made under.
            guard let consent, let client = domainClient, let agent = agentForRoom(roomID) else {
                return .refused(nil)
            }
            let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
            recheck = ChatGPTTrainingRecheck(consent: consent) { [weak self] in
                await self?.readChatGPTTraining(client: client, isCurrent: current)
            }
        }
        let revalidate: (() async -> Bool)? = recheck.map { check in { await check.stillCurrent() } }
        let result = await saveAssistantDestinationChoice(
            roomID: roomID, snapshot: snapshot, choice: .subscription(source, model: model, effort: effort),
            requestID: requestID, isSelectionCurrent: isSelectionCurrent, revalidate: revalidate
        ) { client, principal, fence, id, isCurrent in
            let write = try ManagedModelSubscriptionWrite(
                requestId: id, snapshot: fence, source: source, model: model, effort: effort
            )
            return try await client.writeManagedModelSubscription(agentPrincipal: principal, value: write,
                                                                  isCurrent: isCurrent)
        }
        switch result {
        case let .saved(value): return .saved(value)
        case let .refused(latest): return .refused(latest)
        case let .preconditionChanged(latest):
            // Ask again only when the platform says the confirmation is not
            // current; an unread or re-confirmed status is a plain refusal the
            // person retries through the gate.
            if let status = recheck?.latest, !status.current { return .consentRequired(status, latest: latest) }
            return .refused(latest)
        case .cancelled: return .cancelled
        case .failed: return .refused(nil)
        }
    }

    private func saveAssistantDestinationChoice(
        roomID: String, snapshot: ManagedModelDestinationSnapshot, choice: ManagedModelPickerChoice,
        requestID: NativeID, isSelectionCurrent: @escaping NativeDispatchGate = { true },
        revalidate: (() async -> Bool)? = nil,
        write: @MainActor (NativeDomainClient, NativeID, ManagedModelDestinationSnapshot, NativeID,
                           @escaping NativeDispatchGate) async throws -> ManagedModelDestinationSnapshot
    ) async -> ManagedModelPickerState<ManagedModelDestinationSnapshot>.SaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.agentPrincipal == agent.principal else { return .failed }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        guard await aiConsentFreshAnswer() == .allowed, current() else { return .cancelled }
        let consentRevision = aiConsentRevision
        let consentGatedSelection: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return isSelectionCurrent()
                && self.aiConsentRevision == consentRevision
                && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
        }
        let result = await modelDestinationState(for: agent.principal).save(
            from: snapshot, choice: choice, requestID: requestID, refreshAfterSecondConflict: true,
            isCurrent: current, fetch: { try await client.managedModelDestinations(agentPrincipal: agent.principal) },
            isSelectionCurrent: consentGatedSelection, revalidate: revalidate
        ) { fence, id, isCurrent in
            try await write(client, agent.principal, fence, id, isCurrent)
        }
        if case let .saved(saved) = result {
            modelBootstrapStore.recordDestination(saved, for: agent.principal)
            let affectsCloudRoute: Bool = switch choice {
            case .subscription: true
            case let .destination(destination, _, _): destination.isCloud
            case .offer: false
            }
            if affectsCloudRoute {
                refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal)
            }
        }
        return result
    }

    private func saveAssistantAvatar(roomID: String,
                                     image: AgentAvatarImage?) async -> AssistantAvatarSaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        let agentID = agent.id
        let agentPrincipal = agent.principal
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
        let consentRevision = aiConsentRevision
        do {
            _ = try await client.writeAgentAvatar(
                assistantID: agentID,
                value: AgentAvatarWrite(targetPrincipal: agentPrincipal, avatar: image)
            ) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            await refreshProduct()
            return .saved
        } catch {
            return .failed
        }
    }

    private func readAssistantPresentation(roomID: String) async -> AssistantPresentationLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let value = try await client.agentPresentation(assistantID: agent.id)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id,
                  value.assistantPrincipal == agent.principal else { return .failed }
            return .value(value)
        } catch {
            return .failed
        }
    }

    private func saveAssistantPresentation(roomID: String,
                                           snapshot: AgentPresentationSnapshot,
                                           title: String?, mark: AgentMark)
        async -> AssistantPresentationSaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.assistantID == agent.id,
              snapshot.assistantPrincipal == agent.principal else { return .failed }
        let agentID = agent.id
        let agentPrincipal = agent.principal
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
        let consentRevision = aiConsentRevision
        do {
            let write = try AgentPresentationWrite(snapshot: snapshot, title: title, mark: mark)
            let value = try await client.writeAgentPresentation(assistantID: agentID, value: write) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agentID,
                  value.assistantPrincipal == agentPrincipal else { return .failed }
            await refreshProduct()
            return .saved(value)
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure, http.response.error == .conflict else { return .failed }
            let latest = try? await client.agentPresentation(assistantID: agentID)
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            return .conflict(latest)
        } catch {
            return .failed
        }
    }

    private func readAssistantRoutines(roomID: String) async -> AssistantRoutineLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let value = try await client.agentRoutines(assistantID: agent.id)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id,
                  value.assistantPrincipal == agent.principal else { return .failed }
            routineSnapshots[agent.id] = value
            return .value(value)
        } catch { return .failed }
    }

    private func createAssistantRoutine(roomID: String, value: AgentRoutineCreate)
        async -> AssistantRoutineMutationResult {
        await mutateAssistantRoutine(roomID: roomID) { client, assistantID, isCurrent in
            .upsert(try await client.createAgentRoutine(assistantID: assistantID, value: value, isCurrent: isCurrent))
        }
    }

    private func updateAssistantRoutine(roomID: String, value: AgentRoutineUpdate)
        async -> AssistantRoutineMutationResult {
        await mutateAssistantRoutine(roomID: roomID) { client, assistantID, isCurrent in
            .upsert(try await client.updateAgentRoutine(assistantID: assistantID, value: value, isCurrent: isCurrent))
        }
    }

    private func runAssistantRoutine(roomID: String, value: AgentRoutineAction)
        async -> AssistantRoutineMutationResult {
        guard value.operation == .run else { return .failed }
        return await mutateAssistantRoutine(roomID: roomID) { client, assistantID, isCurrent in
            .upsert(try await client.runAgentRoutine(assistantID: assistantID, value: value, isCurrent: isCurrent))
        }
    }

    private func deleteAssistantRoutine(roomID: String, value: AgentRoutineAction)
        async -> AssistantRoutineMutationResult {
        guard value.operation == .delete else { return .failed }
        return await mutateAssistantRoutine(roomID: roomID, requiresAIConsent: false) { client, assistantID, isCurrent in
            try await client.deleteAgentRoutine(assistantID: assistantID, value: value, isCurrent: isCurrent)
            return .delete(value.routineId)
        }
    }

    private enum RoutineCacheChange { case upsert(AgentRoutine), delete(NativeID) }

    private func mutateAssistantRoutine(
        roomID: String,
        requiresAIConsent: Bool = true,
        operation: (NativeDomainClient, NativeID, @escaping NativeDispatchGate) async throws -> RoutineCacheChange
    ) async -> AssistantRoutineMutationResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        let agentID = agent.id
        let canDispatch: NativeDispatchGate
        if requiresAIConsent {
            guard await aiConsentFreshAnswer() == .allowed,
                  domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            let consentRevision = aiConsentRevision
            canDispatch = { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
        } else {
            canDispatch = { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
            }
        }
        do {
            let change = try await operation(client, agentID, canDispatch)
            let latest: AgentRoutinesSnapshot
            do {
                latest = try await client.agentRoutines(assistantID: agent.id)
            } catch {
                let current = routineSnapshots[agent.id]
                var rows = current?.routines ?? []
                switch change {
                case let .upsert(routine):
                    if let index = rows.firstIndex(where: { $0.id == routine.id }) { rows[index] = routine }
                    else { rows.append(routine) }
                case let .delete(id): rows.removeAll { $0.id == id }
                }
                latest = try AgentRoutinesSnapshot(
                    assistantID: agent.id, assistantPrincipal: agent.principal,
                    serverTime: Int64(Date().timeIntervalSince1970 * 1_000),
                    legacyState: current?.legacyState ?? .clear, routines: rows
                )
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id,
                  latest.assistantPrincipal == agent.principal else { return .failed }
            routineSnapshots[agent.id] = latest
            return .saved(latest)
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure, http.response.error == .conflict else { return .failed }
            let latest = try? await client.agentRoutines(assistantID: agent.id)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id else { return .failed }
            if let latest { routineSnapshots[agent.id] = latest }
            return .conflict(latest)
        } catch { return .failed }
    }

    private func readAssistantRoutineRuns(roomID: String, routineID: NativeID)
        async -> AssistantRoutineRunsResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let value = try await client.agentRoutineRuns(assistantID: agent.id, routineID: routineID)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id else { return .failed }
            return .value(value)
        } catch { return .failed }
    }

    /// W4-E3 read-only seam for the agent's desk (`Chat/AgentDeskLive.swift`):
    /// the signed-in domain client and the roster agent of this room, if any.
    func agentDeskContext(roomID: String) -> (client: NativeDomainClient, agent: AgentsResponse.Agent)? {
        guard let client = domainClient, case .signedIn = stage,
              let agent = agentForRoom(roomID), agent.canOpenChat else { return nil }
        return (client, agent)
    }

    func agentForRoom(_ roomID: String) -> AgentsResponse.Agent? {
        guard let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              !ConversationTypeGuard.excludedFromBotAndAgent(roomType: room.roomType) else { return nil }
        let candidates = MobileAgentRoomPolicy.candidateUserIDs(
            memberCount: room.memberCount,
            heroes: room.memberUserIDs,
            latestSenderID: room.latestSenderID
        )
        return (agentsRead.value?.agents ?? []).first { agent in
            agent.status == .active
                && agent.matrixUser.map { candidates.contains($0.rawValue) } == true
        }
    }
}
