import Foundation
import AtumNativeAPI
import AtumChat
import AtumDesign

@MainActor
extension LiveAppModel {
    func configureCompanyWorkspace(copy: CompanyCopy) {
        configureCompanyWorkspaceIfNeeded()
        companyWorkspace.copy = copy
    }

    func configureCompanyWorkspaceIfNeeded() {
        guard !companyConfigured else { return }
        companyConfigured = true
        companyWorkspace.clientProvider = { [weak self] in self?.domainClient }
        companyWorkspace.privateCosProvider = { [weak self] in self?.domainClient }
        companyWorkspace.onboardingProvider = { [weak self] in self?.domainClient }
        companyWorkspace.privateCosRoomTitle = { [weak self] roomID in
            self?.liveMatrix?.rooms.first(where: { $0.roomID == roomID })?.displayName
                ?? self?.liveMatrix?.invites.first(where: { $0.roomID == roomID })?.displayName
        }
        companyWorkspace.conversationsProvider = { [weak self] in self?.domainClient }
        companyWorkspace.invitesProvider = { [weak self] in self?.domainClient }
        companyWorkspace.channelAdmissionProvider = { [weak self] in self?.domainClient }
        companyWorkspace.presence = { [weak self] roomID in
            guard let self, let matrix = self.liveMatrix else { return .unknown }
            if matrix.rooms.contains(where: { $0.roomID == roomID }) { return .joined }
            if matrix.invites.contains(where: { $0.roomID == roomID }) { return .invited }
            return .absent
        }
        companyWorkspace.join = { [weak self] roomID in
            guard let self, let matrix = self.liveMatrix else { return false }
            return await matrix.acceptInvite(roomID: roomID)
        }
        // Only the directory-confirmed conversation convergence may join a conversation-type room.
        companyWorkspace.conversationJoin = { [weak self] roomID in
            guard let self, let matrix = self.liveMatrix else { return false }
            return await matrix.acceptInvite(roomID: roomID, directoryConfirmedConversation: true)
        }
        // Selection, list reads and leaves re-bind People & roles, Company Bot Profile, and Company Work at once.
        widgetRouter.onTeamSpaceChange = { [weak self] in self?.syncCompanyBotProfile() }
        companyWorkspace.onActiveCompanyMayChange = { [weak self] in
            self?.syncCompanyPeopleRoles()
            self?.syncCompanyWork(probeCapabilities: true)
        }
        companyWorkspace.onLeft = { [weak self] rooms in
            guard let self else { return }
            self.setCompanyLeftRooms(rooms)
            self.bumpCompanyLeftToken()
            if let roomID = self.conversation?.roomID, rooms.contains(roomID) {
                self.closeConversation()
            }
        }
    }

    func beginCompanyAccountScope(_ accountID: String) {
        // Decoded faces (Matrix photos read with this account's session)
        // belong to the account; another account's are dropped here.
        AtumAvatarArtMemo.shared.beginAccountScope(accountID)
        guard companyAccountID != accountID else { return }
        threadDrafts.clear()
        unsentReplies.removeAll()
        retireWorkModelPickers()
        companyWorkspace.beginAccountScope(accountID)
        companyAccountID = accountID
        setCompanyLeftRooms([])
        bumpCompanyLeftToken()
        bumpAccountScopeGeneration()
        cancelScheduledDomainReads()
        syncCompanyPeopleRoles()
        resetCompanyWorkForAccountSwitch()
        syncCompanyWork(probeCapabilities: true)
    }

    func clearCompanyAccountScope() {
        threadDrafts.clear()
        unsentReplies.removeAll()
        retireWorkModelPickers()
        // Retire both avatar caches together on every account-ending route.
        MatrixAvatarThumbnailCache.shared.endAccountScope()
        AtumAvatarArtMemo.shared.endAccountScope()
        companyWorkspace.clear()
        companyAccountID = nil
        setCompanyLeftRooms([])
        bumpCompanyLeftToken()
        bumpAccountScopeGeneration()
        cancelScheduledDomainReads()
        syncCompanyPeopleRoles()
        resetCompanyWorkForSignOut()
    }

    /// The non-E2EE line above the composer: company channels only, until
    /// this phone has sent something in the open chat.
    func companyChatNotice(roomID: String) -> String? {
        guard let claim = companyWorkspace.claim(roomID: roomID),
              conversation?.roomID == roomID,
              let copy = companyWorkspace.copy else { return nil }
        let required = CompanyChannelNotice.isRequired(isCompanyChannel: true,
                                                       roomEncrypted: conversation?.roomIsEncrypted)
        let hasOwn = conversation?.snapshot.rows.contains(where: { $0.item.isOwn }) ?? false
        guard CompanyChannelNotice.showsAboveComposer(required: required,
                                                      hasOwnMessage: hasOwn) else { return nil }
        _ = claim
        return copy.notEncrypted
    }

    /// What the open chat shows for a company DM or group DM: the platform's
    /// name for it, the privacy note until the first message, the read-only
    /// banner in place of the composer, and who is already in (for Add people).
    func conversationChat(roomID: String) -> ConversationChatPresentation? {
        guard conversation?.roomID == roomID,
              let claim = companyWorkspace.conversationClaim(roomID: roomID),
              let record = companyWorkspace.conversations.conversation(roomID: roomID),
              let kept = companyWorkspace.conversations.kept(roomID: roomID),
              let copy = companyWorkspace.copy else { return nil }
        let text = ConversationCopy(design: copy.design)
        let readOnly = record.isReadOnly
        let required = CompanyChannelNotice.isRequired(isCompanyChannel: true,
                                                       roomEncrypted: conversation?.roomIsEncrypted)
        let hasOwn = conversation?.snapshot.rows.contains(where: { $0.item.isOwn }) ?? false
        // A stale list (the last read failed) keeps the transcript readable and closes the composer
        // and every write until a read succeeds.
        let stale = !companyWorkspace.conversations.isFresh(roomID: roomID)
        let showsNote = !readOnly && !stale
            && CompanyChannelNotice.showsAboveComposer(required: required, hasOwnMessage: hasOwn)
        return ConversationChatPresentation(
            companyID: claim.companyID, conversationID: claim.conversationID, title: claim.title,
            isReadOnly: readOnly, isStale: stale,
            canAddPeople: !readOnly && !stale
                && companyWorkspace.conversations.addPeopleMode(roomID: roomID) != .none,
            addPeopleMode: companyWorkspace.conversations.addPeopleMode(roomID: roomID),
            canHide: !stale,
            note: showsNote ? text.note : nil,
            banner: stale ? text.failed : (readOnly ? text.readOnlyBanner : nil),
            kept: kept)
    }

    /// The info sheet's company block: the platform roster, never the Matrix
    /// member list, plus the leave path.
    func companyChatInfo(roomID: String) -> CompanyChatInfo? {
        guard let claim = companyWorkspace.claim(roomID: roomID) else { return nil }
        return CompanyChatInfo(
            companyID: claim.companyID,
            companyName: companyWorkspace.companyName(claim.companyID) ?? claim.displayName,
            channelName: companyWorkspace.copy?.channelName(claim.displayName, isDefault: claim.isDefault)
                ?? claim.displayName,
            members: companyWorkspace.members(companyID: claim.companyID),
            membersLoading: companyWorkspace.membersLoading.contains(claim.companyID),
            leavePending: companyWorkspace.isLeavePending(companyID: claim.companyID),
            notice: companyWorkspace.copy?.notEncrypted ?? "",
            memberCount: companyWorkspace.channelMemberCount(roomID: roomID),
            isDefaultChannel: claim.isDefault)
    }

    /// Both a full product refresh and Team Space pull-to-refresh can change
    /// the company logo without changing the selected company.
    func refreshCompanyDirectory() async {
        let theme = companyWorkspaceTheme
        let generation = theme.generation
        let companyID = theme.activeCompanyID
        let marketplace = companyMarketplace
        let marketplaceGeneration = marketplace.generation
        let marketplaceCompanyID = marketplace.activeCompanyID
        let board = companyBoard
        let boardGeneration = board.generation
        let boardCompanyID = board.activeCompanyID
        await companyWorkspace.refresh()
        // A refresh can change or remove the open company (left, removed).
        syncCompanyPeopleRoles()
        // A new binding already scheduled its own read.
        if generation == theme.generation, companyID == theme.activeCompanyID {
            theme.scheduleRefresh()
        }
        // Start the board alongside the Store so one slow read cannot delay the other.
        let boardRead = boardGeneration == board.generation && boardCompanyID == board.activeCompanyID
            ? board.scheduleRefresh() : nil
        // P-4b: the company Store can change (a hire, a visit ending) without a company switch.
        if marketplaceGeneration == marketplace.generation, marketplaceCompanyID == marketplace.activeCompanyID {
            await marketplace.refreshNow()
        }
        await boardRead?.value
    }

    func refreshCompanyWorkspace() async {
        configureCompanyWorkspaceIfNeeded()
        await refreshCompanyDirectory()
        // REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: any bound company re-reads its
        // bot (a failed first read too), so a server rename reaches Team Space
        // without a visit to Settings › AI.
        if companyBotProfile.companyID != nil {
            let generation = companyBotProfile.currentGeneration
            Task { @MainActor [weak self] in
                guard let self, self.companyBotProfile.currentGeneration == generation else { return }
                await self.companyBotProfile.refresh()
            }
        }
        syncCompanyWork(probeCapabilities: true, forceReprobe: true)
        await refreshCompanyNotesSelf()
    }

    /// client retires in-flight work and keeps the roster; another or no open
    /// company wipes it. Idempotent: called on every scope, client and company
    /// change and before every People & roles read.
    func syncCompanyPeopleRoles() {
        if companyPeopleRoles.externalScopeCheck == nil {
            // Checked by the store at every dispatch and adoption, so a read or
            // save for a company the app has just left or switched away from
            // (room routing, a leave) never goes out or lands, even before
            // this re-bind runs.
            companyPeopleRoles.externalScopeCheck = { [weak self] owner, companyID in
                guard let self else { return false }
                return self.companyAccountID == owner && self.companyPeopleRolesLiveCompanyID == companyID.rawValue
            }
        }
        let owner = companyAccountID
        if companyPeopleRoles.owner != owner {
            companyPeopleRoles.bind(owner: owner)
            companyPeopleRolesClient = nil
        }
        let client = owner == nil ? nil : domainClient
        if companyPeopleRolesClient !== client {
            companyPeopleRolesClient = client
            companyPeopleRoles.setAPI(client)
        }
        companyPeopleRoles.selectCompany(owner == nil ? nil
            : companyPeopleRolesLiveCompanyID.flatMap { try? NativeID($0) })
        syncCompanyBotProfile()
    }

    private var botCompanyID: String? {
        guard !signOutInProgress, !accountAccessFenced, !widgetRouter.hidesTeamSpace,
              let companyID = companyPeopleRolesLiveCompanyID else { return nil }
        if companyPeopleRoles.activeCompanyID?.rawValue == companyID, companyPeopleRoles.membershipDenied {
            return nil
        }
        if widgetRouter.spaceSwitchEnabled {
            return activeSpaceScope.companyID == companyID ? companyID : nil
        }
        return widgetRouter.selectedTab == .teamSpace ? companyID : nil
    }

    /// Binds the bot profile store like `syncCompanyPeopleRoles` (and is called
    /// from it), then reads the open company's profile once when nothing is held.
    func syncCompanyBotProfile() {
        let store = companyBotProfile
        if store.externalScopeCheck == nil {
            store.externalScopeCheck = { [weak self] owner, companyID in
                guard let self else { return false }
                return self.companyAccountID == owner && self.botCompanyID == companyID.rawValue
            }
            // People & roles can report removal or demotion before the next
            // profile GET. Retire the old editor and any outstanding owner work.
            companyPeopleRoles.onChange = { [weak self] state in
                guard let self, self.companyPeopleRoles.owner == self.companyAccountID,
                      self.companyPeopleRoles.activeCompanyID?.rawValue == self.companyPeopleRolesLiveCompanyID else { return }
                if case let .loaded(company, viewer, _, _) = state,
                   !self.companyPeopleRoles.isStale, viewer.role != .owner,
                   self.companyBotProfile.companyID == company, self.companyBotProfile.canEdit {
                    self.companyBotProfile.selectCompany(nil)
                }
                self.syncCompanyBotProfile()
            }
            // Every state change (wipe included) re-projects the Team Space identity.
            store.onChange = { [weak self] _ in self?.publishCompanyBotIdentity() }
        }
        let owner = signOutInProgress || accountAccessFenced ? nil : companyAccountID
        if store.accountID != owner {
            store.bind(accountID: owner)
            companyBotProfileClient = nil
        }
        let client = owner == nil ? nil : domainClient
        if companyBotProfileClient !== client {
            companyBotProfileClient = client
            store.setAPI(client)
        }
        store.selectCompany(owner == nil ? nil : botCompanyID.flatMap { try? NativeID($0) })
        publishCompanyBotIdentity()
        syncCompanyWorkspaceTheme(owner: owner, client: client)
        syncCompanyWorkspaceAdmin(owner: owner, client: client)
        syncCompanyMarketplace(owner: owner, client: client)
        syncCompanyBoard(owner: owner, client: client)
        if store.state == .idle, store.companyID != nil, client != nil {
            let generation = store.currentGeneration
            Task { @MainActor [weak store] in
                guard let store, store.currentGeneration == generation, store.state == .idle else { return }
                await store.refresh()
            }
        }
    }

    private func syncCompanyWorkspaceTheme(owner: String?, client: NativeDomainClient?) {
        let theme = companyWorkspaceTheme
        theme.bind(accountID: owner, api: client)
        let companyID = owner == nil ? nil : botCompanyID.flatMap { try? NativeID($0) }
        guard theme.activeCompanyID != companyID else { return }
        theme.select(companyID: companyID)
        // Opening or switching to a company re-reads its theme; the cached one paints meanwhile.
        theme.scheduleRefresh()
    }

    private func syncCompanyWorkspaceAdmin(owner: String?, client: NativeDomainClient?) {
        companyWorkspaceAdmin.bind(accountID: owner, api: client)
    }

    /// A prepared company logo (JPEG or PNG), uploaded to this account's Matrix
    /// media. Only an `mxc://` answer the company wire accepts is returned, and
    /// only while the same session and admin scope hold.
    func uploadCompanyLogo(_ data: Data, mimeType: String) async -> String? {
        let admin = companyWorkspaceAdmin
        guard let matrix = liveMatrix, admin.accountID == matrix.runtime.ticket.session.userID,
              ["image/jpeg", "image/png"].contains(mimeType), !data.isEmpty else { return nil }
        let generation = admin.generation
        let session = matrix.sessionEpoch
        do {
            try matrix.runtime.requireCurrent()
            let uri = try await matrix.runtime.client.uploadMedia(mimeType: mimeType, data: data,
                                                                  progressWatcher: nil)
            guard !Task.isCancelled, liveMatrix === matrix, matrix.sessionEpoch == session,
                  admin.isCurrent(generation: generation),
                  CompanyWorkspaceAdminContract.isValidAvatarURI(uri) else { return nil }
            return uri
        } catch {
            return nil
        }
    }

    /// A saved logo moves the company's avatar revision: re-read the open
    /// company's workspace accent so Match company logo writes against it.
    func companyLogoUpdated(companyID: String) {
        let theme = companyWorkspaceTheme
        guard theme.activeCompanyID?.rawValue == companyID else { return }
        // The new logo is a new URI, so its swatches are a new cache entry.
        theme.scheduleRefresh()
    }

    private func syncCompanyMarketplace(owner: String?, client: NativeDomainClient?) {
        let marketplace = companyMarketplace
        marketplace.bind(accountID: owner, api: client)
        let companyID = owner == nil ? nil : botCompanyID.flatMap { try? NativeID($0) }
        guard marketplace.activeCompanyID != companyID else { return }
        marketplace.select(companyID: companyID)
        // Opening or switching to a company re-reads its Marketplace; the cached one shows meanwhile.
        marketplace.scheduleRefresh()
    }

    private func syncCompanyBoard(owner: String?, client: NativeDomainClient?) {
        let board = companyBoard
        board.bind(accountID: owner, api: client)
        let companyID = owner == nil ? nil : botCompanyID.flatMap { try? NativeID($0) }
        guard board.activeCompanyID != companyID else { return }
        board.select(companyID: companyID)
        // Opening or switching to a company re-reads its Board; the cached one shows meanwhile.
        board.scheduleRefresh()
    }

    func bindCompanyBot(_ store: LiveConversationStore, roomID: String) {
        let account = accountScopeGeneration
        store.companyBotProvider = { [weak self] in
            guard let self, self.accountScopeGeneration == account else { return .legacyFallback }
            return self.companyWorkspace.botIdentity(roomID: roomID)
        }
    }

    /// Hands the store's identity for its own company to the Team Space model;
    /// every other company reads the legacy fallback.
    private func publishCompanyBotIdentity() {
        let companyID = companyBotProfile.companyID?.rawValue
        companyWorkspace.setBotIdentity(CompanyBotIdentity.resolve(companyBotProfile.profile, companyID: companyID),
                                        companyID: companyID)
    }

    /// A preset portrait's PNG, uploaded to this account's Matrix media. Only an
    /// `mxc://` answer is returned; the profile write never carries anything else.
    func uploadCompanyBotPortrait(_ png: Data) async -> String? {
        guard let matrix = liveMatrix, companyBotProfile.canEdit else { return nil }
        let generation = companyBotProfile.currentGeneration
        let session = matrix.sessionEpoch
        do {
            try matrix.runtime.requireCurrent()
            let uri = try await matrix.runtime.client.uploadMedia(mimeType: "image/png", data: png,
                                                                  progressWatcher: nil)
            guard !Task.isCancelled, liveMatrix === matrix, matrix.sessionEpoch == session,
                  companyBotProfile.currentGeneration == generation, companyBotProfile.canEdit,
                  CompanyBotProfileContract.isValidMxc(uri) else { return nil }
            return uri
        } catch {
            return nil
        }
    }

    /// The open company for People & roles: none while a leave of it is in
    /// flight or acknowledged (the company list refresh that drops it is
    /// asynchronous).
    private var companyPeopleRolesLiveCompanyID: String? {
        CompanyPeopleRolesScope.liveCompanyID(activeCompanyID: companyWorkspace.activeCompanyID,
                                              leaving: companyWorkspace.leavePending,
                                              departed: companyWorkspace.departedCompanies)
    }

    /// The scope for `companyID` when the store is already bound to it as the
    /// open company, without re-binding (safe while a view draws).
    func currentCompanyPeopleRolesScope(companyID: String) -> CompanyPeopleRolesScope? {
        guard companyAccountID != nil, companyPeopleRolesLiveCompanyID == companyID,
              let id = companyPeopleRoles.activeCompanyID, id.rawValue == companyID,
              companyPeopleRoles.owner == companyAccountID else { return nil }
        return CompanyPeopleRolesScope(accountGeneration: accountScopeGeneration, companyID: id)
    }

    /// The fence for a People & roles sheet, read or save started now for
    /// `companyID`: nil unless it is the open company of this account scope.
    func companyPeopleRolesScope(companyID: String) -> CompanyPeopleRolesScope? {
        syncCompanyPeopleRoles()
        return currentCompanyPeopleRolesScope(companyID: companyID)
    }

    /// Still the account scope and open company `scope` was taken in (and
    /// that company is not being left).
    func isCompanyPeopleRolesScopeCurrent(_ scope: CompanyPeopleRolesScope) -> Bool {
        scope.isCurrent(accountGeneration: accountScopeGeneration,
                        activeCompanyID: companyPeopleRolesLiveCompanyID,
                        storeCompanyID: companyPeopleRoles.activeCompanyID)
    }

    // MARK: Team Space › Work (`atum.company-work/1`, Mobile M1c)

    private func configureCompanyWorkIfNeeded() {
        guard !companyWorkConfigured else { return }
        companyWorkConfigured = true
        companyWorkBinding.clientBridge.provider = { [weak self] in
            guard let self, self.companyWorkScopeIsCurrent else { return nil }
            return self.companyWorkClient
        }
        companyWorkBinding.signerBridge.credentialsProvider = { [weak self] in
            await self?.resolveCompanyWorkSignerCredentials()
        }
    }

    /// Registers the shell router's active Team Space company reader (nil in
    /// Personal space or when Team Space is hidden) so `companyWorkStore`
    /// switches companies and wipes memory immediately on space changes.
    func bindCompanyWorkContextProvider(_ provider: @escaping @MainActor () -> String?) {
        companyWorkShellCompanyProvider = provider
        syncCompanyWork(probeCapabilities: true)
    }

    /// Active Team Space company eligible for Company Work, or `nil` in Personal
    /// space, while signed out/fenced, or while leaving/departed from the company.
    private var companyWorkLiveCompanyID: String? {
        guard !signOutInProgress, !accountAccessFenced,
              case let .signedIn(account) = stage, let context,
              appAccountInstallationID == context.installation.id,
              account.matrixUserID == context.runtime.ticket.session.userID,
              companyAccountID == account.matrixUserID,
              domainClient != nil else { return nil }
        let raw = companyWorkShellCompanyProvider?()
        return CompanyPeopleRolesScope.liveCompanyID(
            activeCompanyID: raw,
            leaving: companyWorkspace.leavePending,
            departed: companyWorkspace.departedCompanies
        )
    }

    private var companyWorkScopeIsCurrent: Bool {
        guard isSceneActive, let companyID = companyWorkStore.activeCompanyID else { return false }
        return companyID.rawValue == companyWorkLiveCompanyID
    }

    /// Actor attribution roster for `companyID` (§6.6): `.loaded(members)` only
    /// when the company snapshot loaded cleanly; `.unavailable` on failed or
    /// absent reads so UI renders "Unknown member", never "Former member".
    func companyWorkRoster(companyID: String) -> CompanyWorkRosterLookup {
        guard !companyWorkspace.isSnapshotStale(companyID: companyID),
              let snapshot = companyWorkspace.snapshotsByCompany[companyID] else {
            return .unavailable
        }
        return .loaded(snapshot.members)
    }

    func syncCompanyWork(probeCapabilities: Bool, forceReprobe: Bool = false) {
        configureCompanyWorkIfNeeded()
        let owner = (!signOutInProgress && !accountAccessFenced) ? companyAccountID : nil
        let client = (owner != nil) ? domainClient : nil
        var clientChanged = false
        if let client, let owner {
            if companyWorkDomainClient !== client || companyWorkBoundAccountID != owner {
                companyWorkDomainClient = client
                companyWorkBoundAccountID = owner
                setCompanyWorkClient(CompanyWorkClient(
                    domainClient: client,
                    isOffline: { [weak self] in self?.accountConnection == .offline },
                    isCurrent: { [weak self] in
                        guard let self else { return false }
                        return self.companyWorkScopeIsCurrent
                            && self.domainClient === client
                            && self.companyAccountID == owner
                    }
                ))
                clientChanged = true
            }
        } else {
            if companyWorkClient != nil { clientChanged = true }
            companyWorkDomainClient = nil
            companyWorkBoundAccountID = nil
            setCompanyWorkClient(nil)
        }

        let targetCompanyID: NativeID? = (client != nil)
            ? companyWorkLiveCompanyID.flatMap { try? NativeID($0) }
            : nil
        let previousCompanyID = companyWorkStore.activeCompanyID
        if previousCompanyID != targetCompanyID {
            companyWorkCapabilityGeneration &+= 1
            companyWorkCapabilityTask?.cancel()
            companyWorkCapabilityTask = nil
            companyWorkProbedCompanyID = nil
            companyWorkProbedClientID = nil
            companyWorkStore.switchCompany(to: targetCompanyID)
        }

        guard let targetCompanyID, let client, isSceneActive else { return }
        let clientID = ObjectIdentifier(client)
        let alreadyProbed = !forceReprobe && !clientChanged
            && companyWorkProbedCompanyID == targetCompanyID
            && companyWorkProbedClientID == clientID
        guard probeCapabilities, !alreadyProbed else { return }

        companyWorkProbedCompanyID = targetCompanyID
        companyWorkProbedClientID = clientID
        companyWorkCapabilityGeneration &+= 1
        let generation = companyWorkCapabilityGeneration
        companyWorkCapabilityTask?.cancel()
        companyWorkCapabilityTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.companyWorkStore.loadCapabilities(for: targetCompanyID)
            guard !Task.isCancelled, self.companyWorkCapabilityGeneration == generation else { return }
        }
    }

    func handleCompanyWorkDidEnterBackground() {
        companyWorkCapabilityGeneration &+= 1
        companyWorkCapabilityTask?.cancel()
        companyWorkCapabilityTask = nil
        companyWorkProbedCompanyID = nil
        companyWorkProbedClientID = nil
        companyWorkStore.handleDidEnterBackground()
    }

    func resetCompanyWorkForAccountSwitch() {
        companyWorkCapabilityGeneration &+= 1
        companyWorkCapabilityTask?.cancel()
        companyWorkCapabilityTask = nil
        companyWorkProbedCompanyID = nil
        companyWorkProbedClientID = nil
        companyWorkDomainClient = nil
        companyWorkBoundAccountID = nil
        setCompanyWorkClient(nil)
        companyWorkStore.handleAccountSwitch()
    }

    func resetCompanyWorkForSignOut() {
        companyWorkCapabilityGeneration &+= 1
        companyWorkCapabilityTask?.cancel()
        companyWorkCapabilityTask = nil
        companyWorkProbedCompanyID = nil
        companyWorkProbedClientID = nil
        companyWorkDomainClient = nil
        companyWorkBoundAccountID = nil
        setCompanyWorkClient(nil)
        companyWorkStore.handleSignOut()
    }

    func handleCompanyWorkPhoneApprovalChanged() {
        // Any enrollment change, removal, or active setup/removal mutation
        // immediately invalidates in-memory read assertions and reply drafts.
        companyWorkStore.invalidateSignerSession()
    }

    /// Resolves active, verified phone-approval credentials for Team Space › Work
    /// (`MintRequest`, `Reply`, `Deny` — strictly `.identity` key only). Fails
    /// closed (`nil`) if phone approval is not enrolled/verified, busy, fenced,
    /// signing out, in Personal space, or missing the Secure Enclave identity key.
    private func resolveCompanyWorkSignerCredentials() async -> CompanyWorkPhoneApprovalCredentials? {
        guard isSceneActive, !Task.isCancelled, !signOutInProgress, !accountAccessFenced,
              case let .signedIn(account) = stage,
              let current = context,
              appAccountInstallationID == current.installation.id,
              account.matrixUserID == current.runtime.ticket.session.userID,
              let owner = companyAccountID, owner == account.matrixUserID,
              let activeCompanyID = companyWorkStore.activeCompanyID,
              activeCompanyID.rawValue == companyWorkLiveCompanyID,
              let approvals = phoneApprovals,
              approvals.owner == owner,
              approvals.busy == nil,
              case .on = approvals.status else {
            return nil
        }
        let installation = current.installation
        let generation = companyWorkStore.generation
        let registration = await PhoneApprovalLive.registration(owner: owner)
        guard isSceneActive, !Task.isCancelled, companyWorkStore.generation == generation,
              !signOutInProgress, !accountAccessFenced,
              case let .signedIn(stillActive) = stage,
              stillActive.matrixUserID == owner,
              appAccountInstallationID == installation.id,
              context?.installation == installation,
              context?.runtime.ticket.session.userID == owner,
              companyAccountID == owner,
              companyWorkStore.activeCompanyID == activeCompanyID,
              activeCompanyID.rawValue == companyWorkLiveCompanyID,
              let currentApprovals = phoneApprovals, currentApprovals === approvals,
              currentApprovals.owner == owner,
              currentApprovals.busy == nil,
              case let .on(since) = currentApprovals.status,
              let registration,
              registration.owner == owner, registration.since == since,
              let deviceID = try? NativeID(registration.deviceServiceId.uuidString.lowercased()) else {
            return nil
        }
        let keyStore = SecureEnclavePhoneKeyStore(namespace: registration.namespace)
        guard keyStore.exists(.identity), let publicKey = try? keyStore.publicKey(.identity),
              PhoneEnrollment.keyID(spki: publicKey) == registration.identityKeyId else {
            return nil
        }
        return CompanyWorkPhoneApprovalCredentials(
            deviceID: deviceID,
            enrollmentEpoch: registration.enrollmentEpoch,
            keyStore: keyStore
        )
    }

    private func notesSelfCandidates(_ matrix: LiveMatrixSession) async -> [CompanyNotesSelf.Candidate] {
        var candidates = [CompanyNotesSelf.Candidate]()
        for row in matrix.rooms where MobileRoomTypePolicy.isNotesSelf(row.roomType) {
            var facts = notesSelfCreates[row.roomID]
            if facts == nil {
                facts = await matrix.notesSelfCreateFacts(roomID: row.roomID)
                if let facts { notesSelfCreates[row.roomID] = facts }
            }
            guard let facts, liveMatrix === matrix else { continue }
            candidates.append(CompanyNotesSelf.Candidate(
                roomID: row.roomID, createContentJSON: facts.contentJSON, creatorUserID: facts.sender,
                createdAtMilliseconds: facts.timestamp, isJoined: true,
                activeMemberCount: row.memberCount, otherMemberUserIDs: row.memberUserIDs))
        }
        return candidates
    }

    /// Names each listed company's notes room from the rooms this device has synced.
    private func refreshCompanyNotesSelf() async {
        guard let matrix = liveMatrix, let owner = context?.runtime.ticket.session.userID else { return }
        let candidates = await notesSelfCandidates(matrix)
        guard liveMatrix === matrix else { return }
        var rooms = [String: String]()
        for company in companyWorkspace.list?.companies ?? [] {
            let id = company.id.rawValue
            if let winner = CompanyNotesSelf.inspect(candidates, ownerUserID: owner, companyID: id).winner {
                rooms[id] = winner
            }
        }
        companyWorkspace.reconcileNotesSelf(rooms)
    }

    /// A notes-typed room appeared or went: name the companies' rooms again.
    func notesSelfRoomsChanged(_ rooms: [LiveMatrixRoomRow]) {
        let next = Set(rooms.filter { MobileRoomTypePolicy.isNotesSelf($0.roomType) }.map(\.roomID))
        guard next != notesSelfRoomSet else { return }
        notesSelfRoomSet = next
        Task { @MainActor [weak self] in await self?.refreshCompanyNotesSelf() }
    }

    /// "You": the company's notes room, made on this device only when no device has one
    /// (`CompanyNotesSelf.openDecision`). One open per company at a time.
    func companyNotesSelfRoom(companyID: String) async -> String? {
        if let running = notesSelfOpens[companyID] { return await running.value }
        let task = Task { @MainActor [weak self] () -> String? in
            await self?.resolveCompanyNotesSelf(companyID: companyID)
        }
        notesSelfOpens[companyID] = task
        let room = await task.value
        notesSelfOpens[companyID] = nil
        return room
    }

    private func resolveCompanyNotesSelf(companyID: String) async -> String? {
        guard CompanyNotesSelf.isCompanyID(companyID), let matrix = liveMatrix,
              let owner = context?.runtime.ticket.session.userID else { return nil }
        let eventType = CompanyNotesSelf.accountDataType(companyID: companyID)
        func inspection() async -> CompanyNotesSelf.Inspection {
            CompanyNotesSelf.inspect(await notesSelfCandidates(matrix), ownerUserID: owner, companyID: companyID)
        }
        var found = await inspection()
        let pointer: CompanyNotesSelf.PointerRead
        if found.winner != nil {
            pointer = .absent
        } else {
            do { pointer = CompanyNotesSelf.readPointer(json: try await matrix.freshGlobalAccountData(eventType: eventType)) }
            catch { return nil }
        }
        guard liveMatrix === matrix else { return nil }
        switch CompanyNotesSelf.openDecision(inspection: found, pointer: pointer,
                                             initialSyncComplete: matrix.hasCompletedInitialSync) {
        case let .open(roomID):
            await repairNotesSelfPointer(matrix, eventType: eventType, roomID: roomID)
            await refreshCompanyNotesSelf()
            return roomID
        case .refuse:
            return nil
        case .wait:
            break
        case .create:
            guard let created = try? await matrix.createCompanyNotesSelfRoom(companyID: companyID),
                  liveMatrix === matrix else { return nil }
            // The pointer goes up at once so another device that reads it waits instead of creating.
            if let json = CompanyNotesSelf.pointerJSON(roomID: created) {
                try? await matrix.writeGlobalAccountData(eventType: eventType, content: json)
            }
        }
        // Wait, bounded, for the room to arrive by sync and prove itself by its create content.
        for _ in 0..<30 {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
            guard liveMatrix === matrix else { return nil }
            found = await inspection()
            if let winner = found.winner {
                await refreshCompanyNotesSelf()
                return winner
            }
        }
        return nil
    }

    /// A known v1 pointer naming another room is repaired; unknown data is never overwritten.
    private func repairNotesSelfPointer(_ matrix: LiveMatrixSession, eventType: String, roomID: String) async {
        guard let raw = try? await matrix.freshGlobalAccountData(eventType: eventType) else { return }
        switch CompanyNotesSelf.readPointer(json: raw) {
        case let .known(current) where current == roomID: return
        case .readonly: return
        case .absent, .known: break
        }
        if let json = CompanyNotesSelf.pointerJSON(roomID: roomID) {
            try? await matrix.writeGlobalAccountData(eventType: eventType, content: json)
        }
    }

    /// REQ-WORK-CONSENT-UX-01: Work consent actions belong to a personal
    /// room only: none of the rooms without personal exits
    /// (`offersPersonalExits`: the Chief of Staff and notes rooms), and no
    /// company room, conversation or quarantined room. A room the directory
    /// has not classified yet keeps them; `ChatScreen` gates on the room's
    /// own context (`RoomContext.admitsWorkConsent`) too.
}
