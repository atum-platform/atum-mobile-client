import CryptoKit
import Foundation
import OSLog
import SwiftUI
import UIKit
import AtumNativeAPI
import AtumChat
import AtumDesign

@MainActor
extension LiveAppModel {
    // MARK: Open listing hire (desktop PR #100, D9 slice 1)

    /// The open listings this person can hire, read each time the New
    /// assistant sheet opens. Any failure is an empty shelf, and the sheet is
    /// then exactly what it was before (desktop `useOpenListings`).
    func openAgentListings() async -> [OpenAgentListing] {
        guard canCreateAssistant, let client = domainClient else { return [] }
        do {
            let listings = try await client.openAgentListings()
            guard domainClient === client else { return [] }
            return listings
        } catch {
            LiveFlowLog.creation(.assistant, outcome: "listings_unread")
            return []
        }
    }

    /// The signed-in account a listing hire is picked under (its Matrix ID),
    /// or nil when signed out. A hire belongs to this account alone.
    var listingHireAccount: String? { context?.runtime.ticket.session.userID }

    /// The names the catalog's apps go by (desktop `appCatalogNames`): each
    /// app's name in every language, its bot's name and its slug as words.
    var appCatalogNames: [String] {
        var names: [String] = []
        for app in appsRead.value?.apps ?? [] {
            let candidates: [String?] = app.name.values.values.map { Optional($0) }
                + [app.bot?.displayName, app.app.replacingOccurrences(of: "-", with: " ")]
            for name in candidates {
                if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                   !names.contains(name) { names.append(name) }
            }
        }
        return names
    }

    /// Whether a hired assistant's chat opens from Home: the roster's own
    /// projection (`productRooms`, `LiveRosterRows.rows`) has an openable,
    /// joined row for that assistant, the same test a pushed room uses
    /// (`canOpenPushedRoom`). A room Home suppresses (a duplicate plain room,
    /// a hidden or quarantined one) or the "getting ready" row doesn't count.
    func hiredAssistantChatReady(_ assistantID: NativeID) -> Bool {
        ListingHireChat.opens(assistantID, in: productRooms(),
                              quarantined: { companyWorkspace.isQuarantinedConversation($0) })
    }

    /// Hires an open listing under `name` with `POST /agents` and its
    /// `listingId` (the route desktop's `hireAgent` uses). An unfinished hire
    /// of the same listing resumes under its stored request and name, so a
    /// Retry, a confirmation or a relaunch never hires twice; a confirmation
    /// given now carries over. The platform seeds the persona and skills and
    /// always places it in the cloud, so no definition write follows.
    ///
    /// `account` is the account the hire was picked under: anything else
    /// signed in now is refused before any request is read or sent. A
    /// hire requires beta access. A confirmed request (confirmed now or
    /// stored with it) can spend, so it also requires open Apple checkout
    /// (REL-15). The transport checks both right before each send.
    ///
    /// The request ledger follows the Store journal (`StoreFileJournal`): an
    /// unreadable ledger mints nothing and sends nothing, the request is
    /// written before the POST (a failed write sends nothing), and a sent
    /// request stays until Home opens its assistant's chat. A hire that
    /// succeeded records its assistant there, so a later pick waits for that
    /// chat instead of buying another seat.
    func hireListing(_ listing: OpenAgentListing, name: String,
                     hireConfirmed: Bool, account: String) async -> ListingHireResult {
        guard let current = context, current.runtime.ticket.session.userID == account else {
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "account_changed")
            return .refused(.account)
        }
        guard let client = domainClient, let session = liveMatrix, session.isReady else { return .refused(.retry) }
        let store = LiveListingHireStore(matrixUserID: account)
        var earlier: LiveListingHireStore.Pending?
        do { earlier = try store.pending(listing.listingID) } catch {
            // Unknown, not empty: a request may be in there.
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "ledger_unreadable")
            return .refused(.retry)
        }
        if let stored = earlier, let hired = stored.assistantID.flatMap({ try? NativeID($0) }) {
            // That hire succeeded. Until Home opens its chat, this pick is
            // still that hire; once it does, this pick is a new one.
            guard hiredAssistantChatReady(hired) else { return .settingUp(assistantID: hired) }
            do { try store.clear(listing.listingID, requestID: stored.requestID) } catch {
                LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "ledger_unwritable")
                return .refused(.retry)
            }
            earlier = nil
        }
        guard betaFeatures else { return .refused(.retry) }
        let plan = ListingHireRequestPlan.make(
            earlier: earlier, name: name, hireConfirmed: hireConfirmed,
            checkoutOpen: applePurchases.checkoutOpen,
            newRequestID: { (try? NativeID(UUID().uuidString.lowercased()))?.rawValue })
        let pending: LiveListingHireStore.Pending
        let fresh: Bool
        switch plan {
        case nil: return .refused(.retry)
        case .checkoutClosed?:
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "checkout_closed")
            return .checkoutClosed
        case let .send(value, fresh: isFresh)?:
            pending = value
            fresh = isFresh
        }
        let request: AgentCreateRequest
        do {
            request = try AgentCreateRequest(
                requestId: NativeID(pending.requestID), displayName: pending.name,
                listingId: listing.listingID, hireConfirmed: pending.hireConfirmed,
                disclosureVersion: assistantLifecycleCapability?.disclosureVersion)
        } catch {
            // Nothing was sent for a new request; a stored one may already
            // have been charged, so it stays for the next try.
            return fresh ? .refused(.name) : .refused(.retry)
        }
        // Written before the POST, so a lost answer or a relaunch resumes
        // this request. A write that fails sends nothing.
        do { try store.save(pending, for: listing.listingID) } catch {
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "ledger_unwritable")
            return .refused(.retry)
        }
        // Asked right before each send (the first and the resend after a 401
        // refresh): the same client and account with beta access, and open
        // checkout for a request that can spend. A blocked request stays stored.
        let confirmed = pending.hireConfirmed
        let gate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.domainClient === client
                && self.context?.runtime.ticket.session.userID == account
                && self.betaFeatures
                && ListingHireGate.allowsRequest(confirmed: confirmed,
                                                 checkoutOpen: self.applePurchases.checkoutOpen)
        }
        LiveFlowLog.creation(.assistant, outcome: "hire_begin")
        let created: AgentCreateResponse
        do {
            created = try await client.createAgentPlaced(request, dispatchGate: gate)
        } catch is NativeDispatchBlocked {
            let sameAccount = domainClient === client && context?.runtime.ticket.session.userID == account
            if sameAccount && !betaFeatures { return .refused(.retry) }
            LiveFlowLog.creation(.assistant, outcome: "hire_refused",
                                 code: sameAccount ? "checkout_closed" : "account_changed")
            return sameAccount ? .checkoutClosed : .refused(.retry)
        } catch {
            let refusal = OpenAgentHireRefusal.from(error)
            // The request was sent, so it stays (it may have been charged).
            // A name refusal lets the next try carry another name under it.
            if refusal.letsNameChange {
                var renamable = pending
                renamable.nameRefused = true
                try? store.save(renamable, for: listing.listingID)
            }
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: refusal.logCode)
            return .refused(refusal)
        }
        // The seat is bought: the request stays, now naming its assistant,
        // until Home opens that assistant's chat. If this write fails the
        // stored request still resolves to the same hire on its next send.
        var hiredEntry = pending
        hiredEntry.assistantID = created.agent.id.rawValue
        try? store.save(hiredEntry, for: listing.listingID)
        LiveFlowLog.creation(.assistant, outcome: "hired", code: created.placement?.rawValue)
        guard domainClient === client, liveMatrix === session,
              context?.runtime.ticket.session.userID == account else {
            // Replaced mid-POST: nothing here has adopted it yet.
            return .settingUp(assistantID: created.agent.id)
        }
        await adoptHiredAssistant(created.agent, name: pending.name, client: client, session: session)
        // `capacity` and `pending_trust` come back before the room exists,
        // and Home may not list a room it has yet: the sheet waits for an
        // openable Home row instead of saying the chat is there.
        if created.placement == .placed || created.placement == nil,
           hiredAssistantChatReady(created.agent.id) {
            try? store.clear(listing.listingID, requestID: pending.requestID)
            return .hired
        }
        return .settingUp(assistantID: created.agent.id)
    }

    /// The hired assistant joins the roster as a made one does: `/agents` is
    /// read again, its owner room's invite is accepted (an invite that came
    /// before the roster knew the inviter is tried again), and its handle is
    /// claimed in the background. Any failure is left to the assistant's card.
    private func adoptHiredAssistant(_ agent: AgentsResponse.Agent, name: String,
                                     client: NativeDomainClient, session: LiveMatrixSession) async {
        _ = await refreshAgentRoster(using: client)
        guard liveMatrix === session, domainClient === client, !signOutInProgress else { return }
        if let user = agent.matrixUser?.rawValue {
            roomCreation.attemptedInvites.subtract(session.invites.filter { $0.inviterID == user }.map(\.roomID))
        }
        acceptKnownInvites(session.invites, session: session)
        let handles = assistantHandleActions(assistantID: agent.id)
        Task { @MainActor in
            _ = await AgentHandleClaimWalk.run(
                assistantID: handles.assistantID,
                groups: AgentHandleRules.candidates(name: name),
                calls: handles.directoryCalls,
                requestID: { (try? NativeID(UUID().uuidString.lowercased()))! })
        }
    }

    func finishAssistantLifecycle(_ first: AgentLifecycleSnapshot,
                                          requestID: NativeID,
                                          client: NativeDomainClient,
                                          session: LiveMatrixSession,
                                          store: LiveAssistantLifecycleStore,
                                          generation: UInt64) async -> HomeAssistantCreateResult {
        var snapshot = first
        var authoritativeAgent: AgentsResponse.Agent?
        var didSubmitExactJoin = false
        let deadline = ProcessInfo.processInfo.systemUptime + 90
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                              session: session, store: store,
                                              generation: generation),
                  !Task.isCancelled else { return .starting }
            if let assistant = snapshot.assistant {
                if authoritativeAgent == nil {
                    let response = await refreshAgentRoster(using: client)
                    guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                                      session: session, store: store,
                                                      generation: generation),
                          !Task.isCancelled else { return .starting }
                    if let response {
                        authoritativeAgent = HomeAssistantLifecyclePolicy.authoritativeAgent(
                            for: snapshot, in: response.agents
                        )
                    }
                }
                if let roomID = snapshot.roomID,
                   let matrixUser = assistant.matrixUser?.rawValue {
                    if let invite = session.invites.first(where: {
                        $0.roomID == roomID && $0.inviterID == matrixUser
                    }), !didSubmitExactJoin {
                        // A lifecycle invite can arrive before `/agents`
                        // publishes the new assistant. Generic invite handling
                        // may then classify it as human-owned; the exact
                        // lifecycle authority is allowed to reclaim only this
                        // room/inviter pair.
                        roomCreation.attemptedInvites.insert(invite.roomID)
                        let joined = await session.acceptInvite(roomID: invite.roomID)
                        guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                                          session: session, store: store,
                                                          generation: generation),
                              !Task.isCancelled else { return .starting }
                        if joined {
                            didSubmitExactJoin = true
                        } else {
                            roomCreation.attemptedInvites.remove(invite.roomID)
                        }
                    }
                    if let joinedRoomID = HomeAssistantLifecyclePolicy.joinedRoomID(
                        for: snapshot, authoritativeAgent: authoritativeAgent,
                        rooms: session.rooms
                    ) {
                        store.clear(requestID)
                        LiveFlowLog.creation(.assistant, outcome: "ready")
                        return .openRoom(joinedRoomID)
                    }
                }
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return .starting }
            do {
                snapshot = try await client.resumeAgentLifecycle(
                    AgentLifecycleResume(requestId: requestID)
                )
            } catch let failure as NativeDomainClientFailure {
                if case let .http(http) = failure, http.response.error == .notFound {
                    guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                                      session: session, store: store,
                                                      generation: generation),
                          !Task.isCancelled else { return .starting }
                    store.clear(requestID)
                    LiveFlowLog.creation(.assistant, outcome: "missing", code: "matrix_404")
                    return .failed
                }
                LiveFlowLog.creation(.assistant, outcome: "starting", code: "resume_pending")
                return .starting
            } catch {
                LiveFlowLog.creation(.assistant, outcome: "starting", code: "resume_pending")
                return .starting
            }
        }
        LiveFlowLog.creation(.assistant, outcome: "starting", code: "room_pending")
        return .starting
    }

    /// A launch or foreground return resumes the one retained UUID when both
    /// account services are ready. A definitive 404 clears it; every transient
    /// outcome keeps it for the next attempt.
    func startPendingAssistantLifecycleResume() {
        guard assistantLifecycleTask == nil,
              assistantLifecycleOperationToken == nil,
              let requestID = assistantLifecycleStore?.pending(),
              let client = domainClient, let session = liveMatrix,
              let store = assistantLifecycleStore, session.isReady else { return }
        let generation = assistantLifecycleGeneration
        assistantLifecycleTask = Task { @MainActor [weak self, weak session] in
            defer {
                if self?.assistantLifecycleGeneration == generation {
                    self?.assistantLifecycleTask = nil
                }
            }
            guard let self, let session,
                  self.liveMatrix === session,
                  self.assistantLifecycleGeneration == generation else { return }
            do {
                let snapshot = try await client.resumeAgentLifecycle(
                    AgentLifecycleResume(requestId: requestID)
                )
                guard self.assistantLifecycleGeneration == generation,
                      self.liveMatrix === session else { return }
                _ = await self.finishAssistantLifecycle(snapshot, requestID: requestID,
                                                        client: client, session: session,
                                                        store: store, generation: generation)
            } catch let failure as NativeDomainClientFailure {
                if case let .http(http) = failure, http.response.error == .notFound {
                    guard !Task.isCancelled,
                          self.assistantLifecycleIsCurrent(
                            requestID: requestID, client: client, session: session,
                            store: store, generation: generation
                          ) else { return }
                    store.clear(requestID)
                }
            } catch { }
        }
    }

    func assistantLifecycleIsCurrent(requestID: NativeID,
                                             client: NativeDomainClient,
                                             session: LiveMatrixSession,
                                             store: LiveAssistantLifecycleStore,
                                             generation: UInt64) -> Bool {
        assistantLifecycleGeneration == generation
            && domainClient === client
            && liveMatrix === session
            && store.pending() == requestID
    }

    /// Cancel the in-flight observer and fence everything it may still return.
    /// The retained UUID itself lives in the account-scoped defaults ledger, so
    /// signing out does not lose a pending setup for that same account.
    func cancelAssistantLifecycle() {
        assistantLifecycleTask?.cancel()
        assistantLifecycleTask = nil
        assistantLifecycleOperationToken = nil
        assistantLifecycleGeneration &+= 1
    }

    func clearAssistantLifecycle() {
        cancelAssistantLifecycle()
        assistantLifecycleCapability = nil
        assistantLifecycleStore = nil
    }

    /// Find people by exact email, public handle, or Matrix directory name.

    func appBotPresentation(roomID: String) -> AppBotPresentation? {
        guard conversation?.roomID == roomID,
              let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              let botUserID = botUserID(for: room),
              let app = appsRead.value?.apps.first(where: { $0.bot?.userID.rawValue == botUserID })
        else { return nil }
        return appBotPresentation(app)
    }

    func chatAttachmentCapability(roomID: String, kind: RoomKind) -> ChatAttachmentCapability {
        let transport: AppChatTransport? = switch appBotPresentation(roomID: roomID)?.transportMode {
        case .botAPI: .botAPI
        case .legacyTurn: .legacyTurn
        case nil: nil
        }
        return ChatAttachmentCapability.resolve(
            kind: kind,
            isConversation: conversationChat(roomID: roomID) != nil,
            appTransport: transport
        )
    }

    func appBotCatalogPresentation() -> AppBotCatalogPresentation {
        appBotCatalogMemo.value
    }

    func computeAppBotCatalogPresentation() -> AppBotCatalogPresentation {
        let apps = appsRead.value?.apps ?? []
        let fulfilled = providerNoticeHistory.suppressed
        var roomsBySlug = [String: String]()
        var workspaces = [AppWorkspaceSnapshot?]()
        workspaces.reserveCapacity(apps.count)
        for app in apps {
            workspaces.append(appWorkspaceReads.workspace(for: app))
            guard let bot = app.bot else { continue }
            if let choice = botChatChoice(forBot: bot.userID.rawValue, appID: app.appID.rawValue) {
                roomsBySlug[app.app] = choice.roomID
            }
        }
        let key = AppBotCatalogMemoKey(
            apps: apps, appLanguage: appLanguage, workspaces: workspaces,
            roomIDBySlug: roomsBySlug, fulfilledSetupNotices: fulfilled
        )
        if let cached = appBotCatalogCache, cached.key == key {
            return cached.value
        }
        var byUserID = [String: AppBotPresentation]()
        for app in apps {
            guard let bot = app.bot,
                  let presentation = appBotPresentation(app) else { continue }
            byUserID[bot.userID.rawValue] = presentation
        }
        let value = AppBotCatalogPresentation(appsByBotUserID: byUserID,
                                              roomIDBySlug: roomsBySlug,
                                              fulfilledSetupNotices: fulfilled)
        appBotCatalogCache = (key, value)
        return value
    }

    private func appCopyTermsState(for slug: String) -> AppCopyTermsState {
        guard let catalog = copyCatalog else { return .absent }
        let locale = catalog.locales.contains(appLanguage) ? appLanguage : "en"
        return AppOnboardingCopy.exportTermsState(catalog: catalog, slug: slug, locale: locale)
    }

    func appCopyTermsStates(for apps: [AppDescriptor]) -> [String: AppCopyTermsState] {
        guard let copyCatalog else { return [:] }
        let locale = copyCatalog.locales.contains(appLanguage) ? appLanguage : "en"
        var states = [String: AppCopyTermsState]()
        for app in apps {
            states[app.app] = AppOnboardingCopy.exportTermsState(catalog: copyCatalog, slug: app.app,
                                                                 locale: locale)
        }
        return states
    }

    private func appBotPresentation(_ app: AppDescriptor) -> AppBotPresentation? {
        let name = app.name.localized(locale: appLanguage, fallback: app.bot?.displayName ?? app.app)
        let copyTerms = appCopyTermsState(for: app.app)
        let onboardingCopy: AppOnboardingCopy?
        if let bot = app.bot,
           AppOnboardingPolicy.supports(disclosureVersion: bot.disclosureVersion, for: app.app),
           AppOnboardingPolicy.hasRequiredLegalURL(for: app, copyTerms: copyTerms) {
            onboardingCopy = copyCatalog.flatMap {
                AppOnboardingCopy(catalog: $0, locale: appLanguage, slug: app.app, appName: name,
                                  usesLegacyIntake: app.intakeProfile == nil,
                                  catalogTermsURL: app.legalURL,
                                  hasMalformedCatalogLegalURL: app.hasMalformedLegalURL)
            }
        } else {
            onboardingCopy = nil
        }
        return AppBotPresentation(app: app, locale: appLanguage,
                                  workspace: appWorkspaceReads.workspace(for: app),
                                  onboardingCopy: onboardingCopy)
    }

    /// The slug of the catalog app a roster row (`app:<id>`) stands for when it
    /// has no chat yet and the phone can start it; nil for every other row.
    func startableAppSlug(forRowID rowID: String) -> String? {
        guard rowID.hasPrefix("app:"),
              productRooms().first(where: { $0.id == rowID })?.awaitsStart == true else { return nil }
        let appID = String(rowID.dropFirst("app:".count))
        return appsRead.value?.apps.first(where: { $0.appID.rawValue == appID })?.app
    }

    func appBotPresentation(slug: String) -> AppBotPresentation? {
        guard let app = appsRead.value?.apps.first(where: { $0.app == slug }) else { return nil }
        return appBotPresentation(app)
    }

    /// Returns false only when the exact P1 reader/copy/API capability is not
    /// present, so the caller can retain the existing P0 continue-on-computer
    /// sheet. A supported attempt owns all later transient failures itself.
    func beginAppOnboarding(_ requested: AppBotPresentation, notice: AppBotSetupNotice? = nil) -> Bool {
        if let notice, notice.appID != requested.appID || notice.roomID != conversation?.roomID { return false }
        return prepareAppOnboarding(requested, notice: notice)
    }

    /// Everything `prepareAppOnboarding` checks before it starts, and nothing
    /// it does: the panel's slice 5 reachability reads the same guard
    /// (`appOnboardingReachable`), so the panel offers exactly the flow that runs.
    private struct AppOnboardingStart {
        let client: NativeDomainClient
        let descriptor: AppDescriptor
        let bot: AppBotDescriptor
        let legalURL: URL
        let app: AppBotPresentation
        let copy: AppOnboardingCopy
        let locale: AppBotConsentLocale
    }

    private func appOnboardingStart(_ requested: AppBotPresentation,
                                    requireDirectIntake: Bool = false) -> AppOnboardingStart? {
        guard let client = domainClient,
              let descriptor = appsRead.value?.apps.first(where: {
                  $0.appID.rawValue == requested.appID && $0.app == requested.slug
              }), let bot = descriptor.bot else { return nil }
        if requireDirectIntake {
            guard appsRead.condition == .fresh,
                  descriptor.intakeProfile == ProviderDirectIntake.profile else { return nil }
        }
        let copyTerms = appCopyTermsState(for: descriptor.app)
        guard descriptor.intakeProfile == nil
                || AppStartPolicy.action(for: descriptor, existingRoomID: nil,
                                         copyTerms: copyTerms) == .startChat,
              AppOnboardingPolicy.supports(disclosureVersion: bot.disclosureVersion,
                                           for: descriptor.app),
              AppOnboardingPolicy.hasRequiredLegalURL(for: descriptor, copyTerms: copyTerms),
              let resolvedLegalURL = AppOnboardingPolicy.resolvedLegalURL(for: descriptor,
                                                                          copyTerms: copyTerms),
              let app = appBotPresentation(descriptor),
              let copy = copyCatalog.flatMap({
                  AppOnboardingCopy(catalog: $0, locale: appLanguage,
                                    slug: descriptor.app, appName: app.name,
                                    usesLegacyIntake: descriptor.intakeProfile == nil,
                                    catalogTermsURL: descriptor.legalURL,
                                    hasMalformedCatalogLegalURL: descriptor.hasMalformedLegalURL)
              }),
              copy.termsURL == resolvedLegalURL,
              let locale = AppBotConsentLocale(designLocale: appLanguage),
              case .signedIn = stage else { return nil }
        return AppOnboardingStart(client: client, descriptor: descriptor, bot: bot, legalURL: resolvedLegalURL,
                                  app: app, copy: copy, locale: locale)
    }

    private func prepareAppOnboarding(_ requested: AppBotPresentation,
                                      notice: AppBotSetupNotice? = nil,
                                      requireDirectIntake: Bool = false,
                                      requiresExplicitDisclosure: Bool = false) -> Bool {
        guard let start = appOnboardingStart(requested, requireDirectIntake: requireDirectIntake) else { return false }
        let app = start.app
        var knownSetupNotices = Set<AppBotSetupNotice>()
        if app.hasProviderDirectIntake {
            if let store = conversation {
                knownSetupNotices = AppBotNoticeProjection.knownSetupNotices(
                    rows: store.snapshot.rows, app: app, roomID: store.roomID, roomIsEncrypted: store.roomIsEncrypted
                )
            }
            if let notice { knownSetupNotices.insert(notice) }
        }
        startAppOnboarding(app: app, descriptor: start.descriptor, legalURL: start.legalURL,
                           copy: start.copy, locale: start.locale,
                           disclosureVersion: start.bot.disclosureVersion,
                           knownSetupNotices: knownSetupNotices, client: start.client,
                           automaticallyContinue: false,
                           requiresExplicitDisclosure: requireDirectIntake || requiresExplicitDisclosure)
        return true
    }

    /// Account-settings slice 5 (plan §4.4): the panel offers Connect,
    /// Reconnect or Agree again only when the phone's one onboarding flow can
    /// run for the app: the declared-facts gate (`AppManageReachability`) and
    /// everything `prepareAppOnboarding` checks, side-effect free.
    private func appOnboardingReachable(slug: String, appID: AppCatalogID) -> Bool {
        guard let descriptor = appsRead.value?.apps.first(where: { $0.app == slug }), descriptor.appID == appID,
              AppManageReachability.onboardingReachable(descriptor, copyTerms: appCopyTermsState(for: slug)),
              let app = appBotPresentation(descriptor) else { return false }
        return appOnboardingStart(app) != nil
    }

    @discardableResult
    func beginRoomlessAppOnboarding(_ slug: String) -> Bool {
        guard let descriptor = appsRead.value?.apps.first(where: { $0.app == slug }),
              let app = appBotPresentation(descriptor) else { return false }
        if descriptor.intakeProfile == nil, descriptor.bot?.transportMode == .botAPI {
            return beginBotAPIDirectChat(descriptor)
        }
        return prepareAppOnboarding(app)
    }

    func isEligibleForBotAPIDirectStart(
        pinned: AppDescriptor,
        session: LiveMatrixSession,
        generation: UInt64
    ) -> Bool {
        guard liveMatrix === session,
              appAccountGeneration == generation,
              case .signedIn = stage,
              !signOutInProgress,
              appsRead.condition == .fresh,
              let live = appsRead.value?.apps.first(where: {
                  $0.appID == pinned.appID && $0.app == pinned.app
              }) else {
            return false
        }
        let copyTerms = appCopyTermsState(for: live.app)
        return live.appVersionID == pinned.appVersionID
            && live.intakeProfile == nil
            && live.bot?.userID == pinned.bot?.userID
            && live.bot?.transportMode == .botAPI
            && !live.hasMalformedLegalURL
            && !pinned.hasMalformedLegalURL
            && live.termsURL == pinned.termsURL
            && live.privacyURL == pinned.privacyURL
            && live.legalURL == pinned.legalURL
            && AppOnboardingPolicy.hasRequiredLegalURL(for: live, copyTerms: copyTerms)
            && AppStartPolicy.action(for: live, existingRoomID: nil, copyTerms: copyTerms) == .startDirect
    }

    /// Catalog-selected Bot API entry deliberately bypasses every legacy
    /// platform setup call. The existing Matrix port joins a known direct
    /// room or creates the same plain direct room the phone already uses for
    /// app bots, then hands it to AppRoot to open.
    private func beginBotAPIDirectChat(_ descriptor: AppDescriptor) -> Bool {
        let generation = appAccountGeneration
        guard let session = liveMatrix,
              isEligibleForBotAPIDirectStart(pinned: descriptor, session: session,
                                             generation: generation) else { return false }
        cancelAppOnboarding()
        setAppOnboardingReadyRoomID(nil)
        let directAttemptID = UUID()
        let creationGeneration = roomCreation.generation
        let copyTerms = appCopyTermsState(for: descriptor.app)
        activeBotAPIDirectStart = BotAPIDirectStartAttempt(
            id: directAttemptID, app: descriptor, session: session, generation: generation
        )
        appOnboardingTaskID = directAttemptID
        appOnboardingTask = Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            let isEligible: @MainActor @Sendable () -> Bool = { [weak self, weak session] in
                guard let self, let session, !Task.isCancelled,
                      self.appOnboardingTaskID == directAttemptID,
                      self.activeBotAPIDirectStart?.id == directAttemptID else { return false }
                return self.isEligibleForBotAPIDirectStart(
                    pinned: descriptor, session: session, generation: generation
                )
            }
            do {
                let roomID = try await AppBotDirectStart.run(
                    app: descriptor,
                    chats: AppStartChatPort(model: self, session: session, generation: creationGeneration,
                                            isAttemptCurrent: isEligible),
                    copyTerms: copyTerms,
                    isEligible: isEligible
                )
                guard isEligible() else {
                    if self.activeBotAPIDirectStart?.id == directAttemptID {
                        self.activeBotAPIDirectStart = nil
                    }
                    if self.appOnboardingTaskID == directAttemptID {
                        self.appOnboardingTask = nil
                        self.appOnboardingTaskID = nil
                    }
                    return
                }
                self.activeBotAPIDirectStart = nil
                self.appOnboardingTask = nil
                self.appOnboardingTaskID = nil
                self.setAppOnboardingReadyRoomID(roomID)
            } catch is CancellationError {
                if self.activeBotAPIDirectStart?.id == directAttemptID {
                    self.activeBotAPIDirectStart = nil
                }
                if self.appOnboardingTaskID == directAttemptID {
                    self.appOnboardingTask = nil
                    self.appOnboardingTaskID = nil
                }
                return
            } catch {
                guard self.appOnboardingTaskID == directAttemptID,
                      self.activeBotAPIDirectStart?.id == directAttemptID else { return }
                self.activeBotAPIDirectStart = nil
                self.appOnboardingTask = nil
                self.appOnboardingTaskID = nil
                guard self.liveMatrix === session,
                      self.appAccountGeneration == generation else { return }
                LiveFlowLog.botRoom(.open, outcome: "bot_api_direct_failed", roomID: nil)
            }
        }
        return true
    }

    func continueAppOnboarding() {
        guard let attempt = appOnboardingAttempt,
              appOnboarding?.id == attempt.id,
              appOnboarding?.phase == .consent,
              let client = domainClient,
              appOnboardingAttempt?.gate.startPressed() == true else { return }
        appOnboardingTask?.cancel()
        appOnboardingTaskID = nil
        appOnboardingTask = Task { @MainActor [weak self] in
            await self?.runAppConnection(client: client, attemptID: attempt.id, acceptConsent: true)
        }
    }

    func retryAppOnboarding() {
        guard let current = appOnboarding, current.phase == .failed,
              let client = domainClient, let attempt = appOnboardingAttempt else { return }
        let live = appsRead.value?.apps.first(where: {
            $0.appID == attempt.app.appID && $0.app == attempt.app.app
        })
        let copyTerms = appCopyTermsState(for: live?.app ?? attempt.app.app)
        switch AppOnboardingPolicy.retryDecision(
            pinned: attempt.app,
            pinnedLegalURL: attempt.legalURL,
            legacyIntakeRefused: attempt.legacyIntakeRefused,
            providerIntakeStarted: attempt.providerIntakeStarted,
            consentStarted: attempt.gate.retried().consentStarted,
            catalogIsFresh: appsRead.condition == .fresh,
            live: live,
            copyTerms: copyTerms
        ) {
        case .resumeProviderIntake:
            // A response may have been lost after the provider saved answers
            // or after Atum accepted a receipt. Resume this link from status.
            modifyAppOnboarding { $0.phase = .providerConnecting }
            appOnboardingTask?.cancel()
            appOnboardingTaskID = nil
            appOnboardingTask = Task { @MainActor [weak self] in
                await self?.runAppConnection(client: client, attemptID: attempt.id, acceptConsent: false)
            }
        case .retryPinned(let resumes):
            // Only a person who already pressed Start gets the flow resumed for
            // them; a failure while the disclosure was still loading comes back to
            // the disclosure and accepts nothing.
            startAppOnboarding(app: current.app, descriptor: attempt.app, legalURL: attempt.legalURL,
                               copy: current.copy, locale: current.locale,
                               disclosureVersion: current.disclosureVersion,
                               knownSetupNotices: attempt.knownSetupNotices,
                               client: client, automaticallyContinue: resumes,
                               requiresExplicitDisclosure: attempt.requiresExplicitDisclosure && !resumes)
        case .restartFromDisclosure:
            _ = prepareAppOnboarding(
                current.app,
                requireDirectIntake: attempt.legacyIntakeRefused,
                requiresExplicitDisclosure: attempt.legacyIntakeRefused || attempt.requiresExplicitDisclosure
            )
        case .stayFailed(let refreshCatalog):
            if refreshCatalog {
                requestCatalogRefreshForOnboardingRetry()
            }
        }
    }

    private func requestCatalogRefreshForOnboardingRetry() {
        guard appCatalogRetryRefreshTask == nil else { return }
        let generation = appAccountGeneration
        appCatalogRetryRefreshTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.appAccountGeneration == generation {
                    self.appCatalogRetryRefreshTask = nil
                }
            }
            await self?.refreshDomainReads()
        }
    }

    func updateAppIntake(name: String, value: String) {
        guard var presentation = appOnboarding, let client = domainClient,
              isCurrentAppAttempt(presentation.id, client: client) else { return }
        switch presentation.phase {
        case .intake(let fields) where fields.contains(where: { $0.name == name }): break
        case .providerIntake(let form) where form.fields.contains(where: { $0.name == name }): break
        default: return
        }
        presentation.values[name] = value
        presentation.fieldErrors.remove(name)
        presentation.formFailed = false
        setAppOnboarding(presentation)
    }

    func submitAppIntake() {
        guard var presentation = appOnboarding,
              let attempt = appOnboardingAttempt,
              attempt.id == presentation.id,
              let client = domainClient, isCurrentAppAttempt(attempt.id, client: client) else { return }
        if case .providerIntake(let form) = presentation.phase,
           let session = attempt.providerIntakeSession {
            submitProviderIntake(form: form, session: session, presentation: presentation, client: client)
            return
        }
        guard case let .intake(fields) = presentation.phase,
              attempt.app.intakeProfile == nil,
              !attempt.legacyIntakeRefused else { return }
        let blanks = Set(fields.compactMap { field in
            (presentation.values[field.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? field.name : nil
        })
        guard blanks.isEmpty else {
            presentation.fieldErrors = blanks
            setAppOnboarding(presentation)
            return
        }
        let submission: AppIntakeSubmission
        do { submission = try AppIntakeSubmission(values: presentation.values, fields: fields) }
        catch {
            presentation.formFailed = true
            setAppOnboarding(presentation)
            return
        }
        appOnboardingTask?.cancel()
        appOnboardingTaskID = nil
        let dispatchGate = appOnboardingDispatchGate(attempt.id, client: client)
        appOnboardingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await client.submitAppIntake(
                    slug: attempt.slug, value: submission, dispatchGate: dispatchGate
                )
                guard self.isCurrentAppAttempt(attempt.id, client: client) else { return }
                guard AppOnboardingPolicy.acceptsIntake(result, for: attempt.slug) else {
                    throw AppOnboardingFlowFailure.failed
                }
                if result.complete {
                    try await self.finishAppOnboarding(client: client, attemptID: attempt.id)
                } else {
                    try self.presentAppIntake(result, attemptID: attempt.id)
                }
            } catch let AppIntakeSubmissionFailure.invalid(field) {
                guard self.isCurrentAppAttempt(attempt.id, client: client),
                      var current = self.appOnboarding else { return }
                if let field, fields.contains(where: { $0.name == field }) {
                    current.fieldErrors = [field]
                } else {
                    current.formFailed = true
                }
                self.setAppOnboarding(current)
            } catch AppIntakeSubmissionFailure.directIntakeRequired {
                guard self.appOnboardingAttempt?.id == attempt.id,
                      self.appOnboarding?.id == attempt.id else { return }
                self.appOnboardingAttempt?.legacyIntakeRefused = true
                self.failAppOnboarding(attempt.id)
                self.requestCatalogRefreshForOnboardingRetry()
            } catch is CancellationError {
                return
            } catch {
                self.failAppOnboarding(attempt.id)
            }
        }
    }

    private func submitProviderIntake(form: ProviderIntakeForm, session: ProviderIntakeSession,
                                      presentation: AppOnboardingPresentation, client: NativeDomainClient) {
        let invalid = form.invalidFields(in: presentation.values)
        guard invalid.isEmpty else {
            modifyAppOnboarding { $0.fieldErrors = invalid }
            return
        }
        let id = presentation.id
        let isCurrent = appOnboardingDispatchGate(id, client: client)
        modifyAppOnboarding { $0.phase = .providerConnecting }
        modifyAppOnboarding { $0.values = [:] }
        appOnboardingTask?.cancel()
        appOnboardingTaskID = nil
        appOnboardingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let state = try await client.submitProviderIntake(
                    session, form: form, values: presentation.values, isCurrent: isCurrent
                )
                try await self.applyProviderIntake(state, session: session, client: client, attemptID: id)
            } catch let AppIntakeSubmissionFailure.invalid(field) {
                guard isCurrent() else { self.failAppOnboarding(id); return }
                var rejected = presentation
                rejected.fieldErrors = field.map { [$0] } ?? []
                rejected.formFailed = field == nil
                self.setAppOnboarding(rejected)
                self.appOnboardingTask = nil
                self.appOnboardingTaskID = nil
            } catch {
                self.failAppOnboarding(id)
            }
        }
    }

    func cancelAppOnboarding() {
        appOnboardingTask?.cancel()
        appOnboardingTask = nil
        appOnboardingTaskID = nil
        activeBotAPIDirectStart = nil
        appLinkPresenter?.cancel()
        appLinkPresenter = nil
        appOnboardingAttempt = nil
        setAppOnboarding(nil)
    }

    func consumeAppOnboardingReadyRoom() -> String? {
        defer { setAppOnboardingReadyRoomID(nil) }
        return appOnboardingReadyRoomID
    }

    /// REQ-APP-PAGE-UNIFIED-LAUNCH-01: a route opened from the chat (the
    /// composer's `+`, a chip, a Bot API route button, a notice) opens in the
    /// side panel's browser sheet: presented at once, minting its own fresh
    /// signed launch, on the app's panel look, with the app's `⋯` pages and
    /// Stage A4-S2I container reuse. The gate is the composer route's
    /// (`AppPanelPagesPolicy.opensChatRoute`: accepted consent, linked,
    /// launchable manifest, a declared session route, never commerce or the
    /// purchase route, `AppOnboardingPolicy.allowsLaunch`), checked here and
    /// again on every mint. Nil when it cannot open here.
    ///
    /// `startParam` (a Bot API 1.2 route button's) is appended to the
    /// validated signed launch URL as `#atum_start_param=…` by the sheet, for
    /// this route's launches only (`AppContentStartParamScope`): a fragment, so
    /// it never reaches a server, never alters the signed query and never
    /// travels to another origin or another route.
    func appRoutePage(_ requested: AppBotPresentation, routeID: String,
                      startParam: String?) -> AppBotPageRequest? {
        guard domainClient != nil,
              let descriptor = appsRead.value?.apps.first(where: {
                  $0.appID.rawValue == requested.appID && $0.app == requested.slug
              }),
              AppPanelPagesPolicy.opensChatRoute(routeID, workspace: appWorkspaceReads.workspace(for: descriptor),
                                                 app: descriptor),
              (try? AppLaunchRequest(appVersionID: descriptor.appVersionID, routeID: routeID)) != nil,
              case .signedIn = stage,
              // The sheet mints only under a live container authority (ready,
              // linked, consented): without one the caller falls back now
              // instead of presenting a sheet that can only fail.
              appContentAuthority(slug: descriptor.app) != nil else { return nil }
        // The signed launch belongs to the chat that asked: a slow response
        // never opens over the next conversation.
        let actions = appPanelActions(descriptor: descriptor, roomID: conversation?.roomID,
                                      chatRouteID: routeID)
        let appID = descriptor.appID
        let slug = descriptor.app
        return AppBotPageRequest(routeID: routeID, startParam: startParam, actions: actions) { [weak self] appearance in
            guard let self, case .signedIn = self.stage,
                  let app = self.appsRead.value?.apps.first(where: { $0.appID == appID && $0.app == slug })
            else { return nil }
            return LookResolver.appPanel(pack: self.appWorkspaceReads.look(for: app), appearance: appearance)
        }
    }

    func chipsBot(for scope: AppBotChatChipsController.Scope, client: NativeDomainClient) -> String? {
        guard case .signedIn = stage, !signOutInProgress, domainClient === client,
              appAccountGeneration == scope.accountGeneration,
              let descriptor = appDescriptor(roomID: scope.roomID), descriptor.app == scope.slug,
              let bot = descriptor.bot?.userID.rawValue else { return nil }
        if conversation?.roomID == scope.roomID {
            guard conversation?.chatChipsRoomEvidence(expectedBotUserID: bot) == .verified else { return nil }
        } else {
            // Background reconciliation of an offline dismissal.
            guard let room = liveMatrix?.rooms.first(where: { $0.roomID == scope.roomID }),
                  room.isEncrypted == false, room.membersConfirmed, room.memberUserIDs == [bot],
                  appBotChatChips.verifiedBots[scope] == bot else { return nil }
        }
        return bot
    }

    // Shell can re-provision a bot without changing Matrix membership. The
    // cached room permits a concurrent GET, never an unchecked result or POST.
    func verifyChipsRoom(_ scope: AppBotChatChipsController.Scope,
                                 client: NativeDomainClient, bot: String) async throws {
        let revision = appBotCanonicalRoomCache.revision
        let status = try await client.appBotStatus(slug: scope.slug)
        guard !Task.isCancelled, chipsBot(for: scope, client: client) == bot else {
            throw NativeDomainClientFailure.cancelled
        }
        guard revision == appBotCanonicalRoomCache.revision else { throw ChipsReadInvalidated() }
        guard status.roomID?.rawValue == scope.roomID, status.bot?.userID.rawValue == bot else {
            appBotCanonicalRoomCache.invalidate(accountGeneration: scope.accountGeneration, slug: scope.slug)
            appBotChatChips.invalidate(scope)
            throw NativeDomainClientFailure.cancelled
        }
        appBotCanonicalRoomCache.store(scope.roomID, accountGeneration: scope.accountGeneration, slug: scope.slug)
    }

    private struct ChipsReadInvalidated: Error {}

    func fetchChips(_ scope: AppBotChatChipsController.Scope, client: NativeDomainClient,
                            bot: String) async throws -> AppBotChatChipsResponse {
        let locale = appLanguage
        let revision = appBotCanonicalRoomCache.revision
        let response: AppBotChatChipsResponse
        if appBotCanonicalRoomCache.roomID(accountGeneration: scope.accountGeneration, slug: scope.slug) == scope.roomID {
            async let read = client.appBotChatChips(slug: scope.slug, roomID: scope.roomID, locale: locale)
            try await verifyChipsRoom(scope, client: client, bot: bot)
            response = try await read
        } else {
            try await verifyChipsRoom(scope, client: client, bot: bot)
            response = try await client.appBotChatChips(slug: scope.slug, roomID: scope.roomID, locale: locale)
        }
        guard !Task.isCancelled, chipsBot(for: scope, client: client) == bot else {
            throw NativeDomainClientFailure.cancelled
        }
        guard revision == appBotCanonicalRoomCache.revision else { throw ChipsReadInvalidated() }
        if appBotChatChips.verifiedBots[scope] != bot { appBotChatChips.confirmRoom(scope, botUserID: bot) }
        return response
    }

    func chipsFailure(_ error: Error, scope: AppBotChatChipsController.Scope) {
        guard !Task.isCancelled, appAccountGeneration == scope.accountGeneration else { return }
        if let failure = error as? NativeDomainClientFailure, failure == .cancelled { return }
        if error is ChipsReadInvalidated {
            // A roster/catalog publication raced the initial fetch. Coalesce
            // a fresh read only while this exact live room is still eligible.
            if conversation?.roomID == scope.roomID, let client = domainClient,
               chipsBot(for: scope, client: client) != nil {
                appBotChatChips.scheduleRefresh(scope)
            }
            return
        }
        appBotCanonicalRoomCache.invalidate(accountGeneration: scope.accountGeneration, slug: scope.slug)
        if case let NativeDomainClientFailure.http(http) = error, [403, 404].contains(http.response.error.status) {
            appBotChatChips.invalidate(scope)
        }
    }

    func appBotChatChipsContext(roomID: String) -> AppBotChatChipsContext? {
        guard case .signedIn = stage, conversation?.roomID == roomID,
              let descriptor = appDescriptor(roomID: roomID), let bot = descriptor.bot else { return nil }
        let workspace = appWorkspaceReads.workspace(for: descriptor)
        let launches = bot.consent == .accepted && descriptor.link.state == .linked
        let gate = launches
            ? AppBotChatChipsRouteGate(workspace: workspace, purchaseRouteID: bot.purchaseRouteID) : .closed
        return AppBotChatChipsContext(
            scope: .init(accountGeneration: appAccountGeneration, slug: descriptor.app, roomID: roomID),
            botUserID: bot.userID.rawValue, gate: gate, starters: workspace?.starterChips ?? [],
            controller: appBotChatChips)
    }

    // MARK: App side panel (AS-11; desktop `matrix/app-bots/panel.tsx`)

    /// Engine seams for the transcript, picker and app side panel.
    func chatLookChoices(atumTitle: String) -> [LookPickerChoice] {
        guard case .signedIn = stage else { return [] }
        return LookResolver.pickerChoices(gallery: lookGallery, appPacks: appLookPacks(),
                                          locale: appLanguage, atumTitle: atumTitle)
    }

    func conversationLook(roomID: String, appearance: LookAppearance,
                          selection: RoomLookSelection? = nil) -> ResolvedConversationLook? {
        guard case .signedIn(let account) = stage, conversation?.roomID == roomID else { return nil }
        let room = liveMatrix?.rooms.first { $0.roomID == roomID }
        let app = room.flatMap { room -> AppDescriptor? in
            guard room.memberCount == 2 else { return nil }
            return LookResolver.identityApp(in: appsRead.value?.apps ?? [], direct: room.isDirect,
                joined: true, ownUserID: account.matrixUserID,
                activeMemberIDs: Set(room.memberProfiles.map(\.userID)))
        }
        return LookResolver.conversation(selection: selection ?? openRoomLook,
                                         identity: app.flatMap { appWorkspaceReads.look(for: $0) },
                                         available: lookGallery + appLookPacks().map(\.pack),
                                         appearance: appearance)
    }

    func appPanelLook(roomID: String, appearance: LookAppearance) -> ResolvedAppPanelLook? {
        guard case .signedIn = stage, let app = appDescriptor(roomID: roomID) else { return nil }
        return LookResolver.appPanel(pack: appWorkspaceReads.look(for: app), appearance: appearance)
    }

    func materializeLookGround(_ ground: ResolvedLookGround, viewportPixels: CGSize) async -> MaterializedLookGround? {
        guard case .signedIn = stage, !signOutInProgress, let account = appAccountInstallationID else { return nil }
        let scope = lookAssets.beginAccountScope(account)
        return await lookAssets.materialize(ground, viewportPixels: viewportPixels, scope: scope)
    }

    func warmLookGround(_ ground: ResolvedLookGround, roomID: String, reduceTransparency: Bool) async {
        guard case .signedIn = stage, !signOutInProgress, conversation?.roomID == roomID,
              let account = appAccountInstallationID, nativeDisplay.generation != nil else { return }
        let scope = lookAssets.beginAccountScope(account)
        await lookAssets.warm(ground, scope: scope, reduceTransparency: reduceTransparency)
    }

    func appLookPacks() -> [(app: AppDescriptor, pack: LookPack)] {
        (appsRead.value?.apps ?? []).compactMap { app in
            appWorkspaceReads.look(for: app).map { (app, $0) }
        }
    }

    func setConversationLook(roomID: String, selection: RoomLookSelection) async -> Bool {
        guard case .signedIn = stage, conversation?.roomID == roomID, let liveMatrix,
              roomLookWrites[roomID] == nil else { return false }
        let operation = UUID()
        roomLookWrites[roomID] = operation
        defer {
            if roomLookWrites[roomID] == operation { roomLookWrites[roomID] = nil }
        }
        do {
            try await liveMatrix.setRoomLook(roomID: roomID, selection: selection)
            // The sync echo is authoritative and also carries edits from desktop.
            return roomLookWrites[roomID] == operation && self.liveMatrix === liveMatrix
        } catch {
            return false
        }
    }

    /// After a successful save: the room's look as the homeserver holds it,
    /// read once with a bound (review r1). It becomes the open chat's look at
    /// once, so a desktop write that conflicted with ours wins over the
    /// phone's preview. Nil when the read failed or the chat moved on.
    func confirmConversationLook(roomID: String) async -> RoomLookSelection? {
        guard case .signedIn = stage, conversation?.roomID == roomID, let liveMatrix else { return nil }
        guard let value = try? await liveMatrix.readRoomLookFromServer(roomID: roomID),
              self.liveMatrix === liveMatrix, conversation?.roomID == roomID else { return nil }
        openRoomLook = value
        return value
    }

    /// The catalog app behind a chat, by the room's bot.
    func appDescriptor(roomID: String) -> AppDescriptor? {
        guard let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              let botUserID = botUserID(for: room) else { return nil }
        return appsRead.value?.apps.first { $0.bot?.userID.rawValue == botUserID }
    }

    /// The catalog app a Home row stands for: `app:<id>` before its chat
    /// exists, otherwise the room's bot.
    func appDescriptor(rowID: String) -> AppDescriptor? {
        if rowID.hasPrefix("app:") {
            let appID = String(rowID.dropFirst("app:".count))
            return appsRead.value?.apps.first { $0.appID.rawValue == appID }
        }
        return appDescriptor(roomID: rowID)
    }

    /// The app chat's panel pages: what the phone holds now, a fresh manifest
    /// read when the panel opens, and each page's signed launch.
    func appPanelActions(roomID: String) -> AppPanelActions? {
        guard let descriptor = appDescriptor(roomID: roomID) else { return nil }
        return appPanelActions(descriptor: descriptor, roomID: roomID)
    }

    /// The one set of page actions the side panel and a chat route's sheet
    /// share (REQ-APP-PAGE-UNIFIED-LAUNCH-01). `chatRouteID` is the route a
    /// chat opened, which launches behind the composer route's gate; every
    /// other route (the `⋯` pages) behind the panel page's.
    private func appPanelActions(descriptor: AppDescriptor, roomID: String?,
                                 chatRouteID: String? = nil) -> AppPanelActions {
        let slug = descriptor.app
        let appID = descriptor.appID
        return AppPanelActions(
            current: { [weak self] failed in
                guard let self,
                      let app = self.appsRead.value?.apps.first(where: { $0.app == slug }) else {
                    return .unavailable(retry: false)
                }
                let state = AppPanelPagesPolicy.state(app: app,
                                                      workspace: self.appWorkspaceReads.workspace(for: app),
                                                      readFailed: failed)
                return self.appManagePending(app) ? AppManagePolicy.closingPages(state) : state
            },
            refresh: { [weak self] in await self?.refreshAppWorkspace(slug: slug) ?? false },
            launch: { [weak self] routeID in
                await self?.launchAppPage(slug: slug, appID: appID, routeID: routeID, roomID: roomID,
                                          menuOnly: routeID != chatRouteID)
            },
            defaultPage: { [weak self] failed in
                guard let self,
                      let app = self.appsRead.value?.apps.first(where: { $0.app == slug }),
                      !self.appManagePending(app) else { return nil }
                return AppPanelPagesPolicy.defaultPage(app: app,
                                                       workspace: self.appWorkspaceReads.workspace(for: app),
                                                       readFailed: failed)
            },
            authority: { [weak self] in
                self?.appContentAuthority(slug: slug)
            },
            withdrawn: { [weak self] in
                guard let self,
                      let app = self.appsRead.value?.apps.first(where: { $0.app == slug }) else { return false }
                return self.appManagePending(app)
            }
        )
    }

    /// Stage A4-S2I: opaque continuity keys only (installation UUID, account
    /// generation, catalog app ID, version + link/availability/consent state);
    /// compared in memory, never logged. Nil whenever signed out, disconnected,
    /// withdrawn from the catalog, unavailable, unstartable, unlinked, or
    /// missing accepted consent.
    private func appContentAuthority(slug: String) -> AppContentContainerAuthority? {
        guard case .signedIn = stage, domainClient != nil,
              let accountKey = appAccountInstallationID?.uuidString,
              let app = appsRead.value?.apps.first(where: { $0.app == slug }),
              AppPanelPagesPolicy.isReady(app),
              app.bot?.consent == .accepted,
              app.link.state == .linked,
              !appManagePending(app) else { return nil }
        return AppContentContainerAuthority(
            accountKey: accountKey,
            accountGeneration: appAccountGeneration,
            appID: app.appID.rawValue,
            bindingKey: app.appVersionID.rawValue + "|" + app.link.state.rawValue + "|" + app.availability.rawValue
        )
    }

    /// Account-settings slice 1: the app's pages stay closed on this phone
    /// while a Disconnect or Withdraw may have reached the platform and no
    /// fresh catalog and status read has settled it.
    private func appManagePending(_ app: AppDescriptor) -> Bool {
        guard let accountKey = appAccountInstallationID?.uuidString else { return false }
        return appManageMemory.isWithdrawalPending(
            AppManageBinding(accountGeneration: appAccountGeneration, accountKey: accountKey,
                             appID: app.appID.rawValue, appVersionID: app.appVersionID.rawValue, roomID: nil))
    }

    /// The standard Account and Settings sections of an app chat's panel
    /// (account-settings plan slice 1): live reads of the Atum connection and
    /// the chat permission, Disconnect and Withdraw. Nothing here names an app;
    /// the binding is the account generation and installation, the app, its
    /// version and this room.
    func appManageActions(roomID: String) -> AppManagePort? {
        guard let descriptor = appDescriptor(roomID: roomID) else { return nil }
        let slug = descriptor.app
        let appID = descriptor.appID
        let live: @MainActor () -> AppDescriptor? = { [weak self] in
            guard let self, let app = self.appsRead.value?.apps.first(where: { $0.app == slug }),
                  app.appID == appID else { return nil }
            return app
        }
        return AppManagePort(
            facts: { live().map(AppManageFacts.init(app:)) },
            binding: { [weak self] in
                guard let self, case .signedIn = self.stage, self.domainClient != nil,
                      let accountKey = self.appAccountInstallationID?.uuidString,
                      let app = live(), self.appDescriptor(roomID: roomID)?.appID == appID else { return nil }
                return AppManageBinding(accountGeneration: self.appAccountGeneration, accountKey: accountKey,
                                        appID: appID.rawValue, appVersionID: app.appVersionID.rawValue,
                                        roomID: roomID)
            },
            // The chat open now: a confirmation from a room the person left is
            // dropped even while that room still maps to the app (review R1 P1-2).
            activeRoomID: { [weak self] in self?.conversation?.roomID },
            readConnection: { [weak self] in
                guard let client = self?.domainClient else { return nil }
                return try? await client.appConnection(slug: slug).connection
            },
            readStatus: { [weak self] in
                guard let client = self?.domainClient else { return nil }
                return try? await client.appBotStatus(slug: slug)
            },
            disconnect: { [weak self] gate in
                guard let client = self?.domainClient else { return .failed }
                do { return .answered(try await client.disconnectApp(slug: slug, dispatchGate: gate)) }
                catch { return .failed }
            },
            withdraw: { [weak self] gate in
                guard let client = self?.domainClient else { return .failed }
                do { return .answered(try await client.revokeAppBotConsent(slug: slug, dispatchGate: gate)) }
                catch { return .failed }
            },
            closeLocalAuthority: { [weak self] _ in
                // The page closure itself is the memory's mark (read by
                // `appContentAuthority`); a Connect attempt for this app stops.
                guard let self, self.appOnboardingAttempt?.slug == slug else { return }
                self.cancelAppOnboarding()
            },
            refreshCatalog: { [weak self] in
                guard let self else { return false }
                // The catalog alone (review R1 P2-3): its own revision fencing,
                // without waiting on the roster, store, wallet or other reads.
                return await self.refreshAppCatalogOnly()
            },
            memory: appManageMemory,
            onboardingReachable: { [weak self] in
                self?.appOnboardingReachable(slug: slug, appID: appID) == true
            },
            beginOnboarding: { [weak self] in
                guard let self, self.appOnboardingReachable(slug: slug, appID: appID),
                      let app = self.appBotPresentation(slug: slug) else { return }
                _ = self.prepareAppOnboarding(app)
            },
            onboardingRevision: { [weak self] in self?.appOnboardingRevision ?? 0 },
            about: { live().flatMap(AppAboutPresentation.init(app:)) }
        )
    }

    /// R19 fix round: the `+` manifest read's task key. The presentation alone
    /// omitted readiness and the manifest version, so a chat opened before
    /// the app or the account was ready never started the read.
    func appComposerReadKey(roomID: String) -> AppComposerReadKey? {
        guard let slug = appDescriptor(roomID: roomID)?.app,
              let app = appsRead.value?.apps.first(where: { $0.app == slug }) else { return nil }
        var signedIn = false
        if case .signedIn = stage { signedIn = true }
        return AppComposerReadKey(
            roomID: roomID, slug: slug, appVersionID: app.appVersionID.rawValue,
            needsWorkspace: AppComposerActionsPolicy.needsWorkspace(app, workspace: appWorkspaceReads.workspace(for: app)),
            canRead: signedIn && domainClient != nil)
    }

    /// An app chat's `+` needs its app's manifest (desktop
    /// `useAppBotComposerActions`). While the chat is open and the app is
    /// ready without a manifest for its current version, read it; after a
    /// failed read, try again at 3, 10 and 30 s, then wait for the chat to
    /// change. The open chat and the panel share the versioned manifest.
    func loadAppComposerActions(roomID: String) async {
        guard let slug = appDescriptor(roomID: roomID)?.app else { return }
        var retries = AppComposerActionsPolicy.readRetryDelays[...]
        while !Task.isCancelled {
            guard let app = appsRead.value?.apps.first(where: { $0.app == slug }),
                  AppComposerActionsPolicy.needsWorkspace(app, workspace: appWorkspaceReads.workspace(for: app))
            else { return }
            if await refreshAppWorkspace(slug: slug) { return }
            guard let delay = retries.popFirst() else { return }
            try? await Task.sleep(for: delay)
        }
    }

    /// Panel opens and onboarding can await this app's manifest. A failed
    /// refresh leaves any matching last good workspace available.
    func refreshAppWorkspace(slug: String) async -> Bool {
        guard canLoadDomains, let client = domainClient,
              let descriptor = appsRead.value?.apps.first(where: { $0.app == slug }) else { return false }
        return await appWorkspaceReads.refresh(descriptor, fetch: client.appWorkspace(slug:))
    }

    /// One panel page's signed launch URL, behind the same gate as the
    /// composer's route (`AppPanelPagesPolicy.opens`). Nil when it cannot open.
    /// A chat-opened route (`menuOnly == false`) need not be a menu page; it
    /// still needs every other gate, here and after the launch returns.
    private func launchAppPage(slug: String, appID: AppCatalogID, routeID: String, roomID: String?,
                               menuOnly: Bool = true) async -> URL? {
        guard let client = domainClient, case .signedIn = stage,
              let descriptor = appsRead.value?.apps.first(where: { $0.app == slug }),
              descriptor.appID == appID,
              AppPanelPagesPolicy.isReady(descriptor),
              !appManagePending(descriptor),
              let workspace = appWorkspaceReads.workspace(for: descriptor),
              let route = workspace.routes.first(where: { $0.id == routeID }),
              !menuOnly || route.placements.contains(.menu),
              AppPanelPagesPolicy.opens(route, workspace: workspace, app: descriptor),
              let request = try? AppLaunchRequest(appVersionID: descriptor.appVersionID,
                                                  routeID: routeID) else { return nil }
        let generation = appAccountGeneration
        let requestedAuthority = appContentAuthority(slug: slug)
        let requestedAppID = descriptor.appID
        let requestedVersionID = descriptor.appVersionID
        let requestedLinkState = descriptor.link.state
        do {
            let response = try await client.launchApp(slug: slug, value: request)
            // A slow launch never opens over the next conversation, or after
            // the catalog withdrew the app, revoked availability/consent/link,
            // rolled its version, or removed route eligibility.
            guard domainClient === client, appAccountGeneration == generation,
                  case .signedIn = stage, conversation?.roomID == roomID,
                  let liveDescriptor = appsRead.value?.apps.first(where: { $0.app == slug }),
                  liveDescriptor.appID == requestedAppID,
                  liveDescriptor.appVersionID == requestedVersionID,
                  liveDescriptor.link.state == requestedLinkState,
                  AppPanelPagesPolicy.isReady(liveDescriptor),
                  let liveWorkspace = appWorkspaceReads.workspace(for: liveDescriptor),
                  let liveRoute = liveWorkspace.routes.first(where: { $0.id == routeID }),
                  !menuOnly || liveRoute.placements.contains(.menu),
                  AppPanelPagesPolicy.opens(liveRoute, workspace: liveWorkspace, app: liveDescriptor),
                  // A launch still minting when Disconnect or Withdraw left
                  // the phone never opens (account-settings plan §4.2 step 2).
                  !appManagePending(liveDescriptor),
                  appContentAuthority(slug: slug) == requestedAuthority else { return nil }
            return response.launchURL
        } catch {
            return nil
        }
    }

    /// An official app's read-only card for a Home row's "Info" (desktop
    /// `assistant-card/app-card.tsx`); nil for a row that is not an app.
    func appCardPresentation(rowID: String) -> AppCardPresentation? {
        guard let descriptor = appDescriptor(rowID: rowID) else { return nil }
        let room = productRooms().first { $0.id == rowID }
        return AppCardPresentation(app: descriptor, rowID: rowID, locale: appLanguage,
                                   avatar: room?.avatar, matrixAvatarURI: room?.matrixAvatarURL,
                                   avatarSHA256: room?.avatarSHA256,
                                   avatarCandidates: room?.avatarCandidates ?? [])
    }

    func dismissAppContent() { setAppContentPage(nil) }
    func openAppTerms(_ url: URL) { setAppContentPage(AppContentPage(url: url)) }

    private func startAppOnboarding(app: AppBotPresentation, descriptor: AppDescriptor, legalURL: URL,
                                    copy: AppOnboardingCopy,
                                    locale: AppBotConsentLocale, disclosureVersion: Int64,
                                    knownSetupNotices: Set<AppBotSetupNotice>,
                                    client: NativeDomainClient,
                                    automaticallyContinue: Bool,
                                    requiresExplicitDisclosure: Bool = false) {
        cancelAppOnboarding()
        setAppOnboardingReadyRoomID(nil)
        let id = UUID()
        appOnboardingAttempt = AppOnboardingAttempt(
            id: id, app: descriptor, legalURL: legalURL, accountGeneration: appAccountGeneration,
            disclosureVersion: disclosureVersion, knownSetupNotices: knownSetupNotices,
            requiresExplicitDisclosure: requiresExplicitDisclosure,
            gate: AppOnboardingGate(automaticallyContinue: automaticallyContinue)
        )
        setAppOnboarding(AppOnboardingPresentation(
            id: id, app: app, disclosureVersion: disclosureVersion,
            locale: locale, copy: copy, phase: .loading
        ))
        appOnboardingTaskID = nil
        appOnboardingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let status = try await client.appBotStatus(slug: app.slug)
                guard self.isCurrentAppAttempt(id, client: client),
                      status.bot?.userID == descriptor.bot?.userID,
                      status.consent.disclosureVersion == disclosureVersion,
                      AppOnboardingPolicy.supports(disclosureVersion: disclosureVersion,
                                                   for: app.slug) else {
                    throw AppOnboardingFlowFailure.stale
                }
                let isDirect = descriptor.intakeProfile == ProviderDirectIntake.profile
                let mode: AppStartPolicy.Mode? = isDirect ? .linked : AppStartPolicy.mode(for: descriptor, status: status)
                guard let mode else { throw AppOnboardingFlowFailure.failed }
                self.appOnboardingAttempt?.mode = mode
                self.modifyAppOnboarding { $0.phase = .consent }
                let resumeAcceptedConsent = AppOnboardingPolicy.shouldResumeAcceptedConsent(
                    isDirectIntake: isDirect,
                    requiresExplicitDisclosure: self.appOnboardingAttempt?.requiresExplicitDisclosure ?? false,
                    consentState: status.consent.state
                )
                if self.appOnboardingAttempt?.gate.statusLoaded(consentAlreadyAccepted: resumeAcceptedConsent) == true {
                    await self.runAppConnection(client: client, attemptID: id, acceptConsent: !resumeAcceptedConsent)
                }
            } catch is CancellationError {
                return
            } catch {
                self.failAppOnboarding(id)
            }
        }
    }

    private func runAppConnection(client: NativeDomainClient, attemptID: UUID, acceptConsent: Bool) async {
        guard let attempt = appOnboardingAttempt, attempt.id == attemptID,
              let presentation = appOnboarding else { return }
        do {
            try requireCurrentAppAttempt(attemptID, client: client)
            let consent = try AppBotConsentRequest(disclosureVersion: attempt.disclosureVersion,
                                                   locale: presentation.locale)
            if attempt.mode == .guest {
                try await runGuestStart(client: client, attemptID: attemptID, consent: consent)
                return
            }
            let direct = attempt.app.intakeProfile == ProviderDirectIntake.profile
            modifyAppOnboarding { $0.phase = direct ? .providerConnecting : .authenticating }
            let gate = appOnboardingDispatchGate(attemptID, client: client)
            if acceptConsent {
                guard attempt.gate.consentStarted else { throw AppOnboardingFlowFailure.failed }
                _ = try await client.acceptAppBotConsent(slug: attempt.slug, value: consent, dispatchGate: gate)
            } else if direct, attempt.providerIntakeStarted {
                // A retry may outlive consent withdrawn on another device.
                guard try await hasCurrentProviderConsent(attempt, client: client) else { return }
            }
            try requireCurrentAppAttempt(attemptID, client: client)
            if direct {
                appOnboardingAttempt?.providerIntakeStarted = true
                try await awaitProviderSetup(client: client, attemptID: attemptID)
            } else {
                try await connectAppAccount(attempt, client: client)
                try await awaitAppProvider(client: client, attemptID: attemptID)
            }
        } catch let failure as AppLinkWebAuthFailure where failure == .cancelled {
            if isCurrentAppAttempt(attemptID, client: client) { cancelAppOnboarding() }
        } catch is CancellationError {
            return
        } catch let failure as NativeDomainClientFailure where failure == .cancelled {
            return
        } catch {
            failAppOnboarding(attemptID)
        }
    }

    private func connectAppAccount(_ attempt: AppOnboardingAttempt, client: NativeDomainClient) async throws {
        let gate = appOnboardingDispatchGate(attempt.id, client: client)
        let direct = attempt.app.intakeProfile == ProviderDirectIntake.profile
        modifyAppOnboarding { $0.phase = direct ? .providerAuthenticating : .authenticating }
        let nonce = try AppLinkNonce.random()
        let connection = try await client.beginAppConnection(
            slug: attempt.slug, value: AppLinkConnectRequest(nonce: nonce), dispatchGate: gate
        )
        try requireCurrentAppAttempt(attempt.id, client: client)
        let presenter = try makeAppLinkPresenter()
        appLinkPresenter = presenter
        let proof = try await presenter.authorize(
            at: connection.authorizationURL, nonce: nonce, initiationID: connection.initiationID
        )
        try requireCurrentAppAttempt(attempt.id, client: client)
        appLinkPresenter = nil
        modifyAppOnboarding { $0.phase = direct ? .providerConnecting : .connecting }
        if direct {
            appOnboardingAttempt?.providerLink.beganConfirming(connection.initiationID)
        } else {
            appOnboardingAttempt?.initiationID = connection.initiationID
        }
        let confirmation = try AppLinkConfirmRequest(proof: proof, disclosureVersion: attempt.disclosureVersion)
        if direct {
            try await client.confirmAppConnectionForIntake(slug: attempt.slug, value: confirmation, isCurrent: gate)
        } else {
            _ = try await client.confirmAppConnection(slug: attempt.slug, value: confirmation, dispatchGate: gate)
        }
    }

    private func awaitProviderSetup(client: NativeDomainClient, attemptID: UUID) async throws {
        let isCurrent = appOnboardingDispatchGate(attemptID, client: client)
        guard let pinned = appOnboardingAttempt, pinned.id == attemptID, let account = appAccountInstallationID else {
            throw AppOnboardingFlowFailure.stale
        }
        let delays: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(4),
                                  .seconds(6), .seconds(8), .seconds(10), .seconds(10)]
        for delay in delays {
            if delay != .zero { try await Task.sleep(for: delay) }
            let setup = try await client.providerIntakeSetup(
                app: pinned.app,
                copyTerms: appCopyTermsState(for: pinned.app.app),
                isCurrent: isCurrent
            )
            try requireCurrentAppAttempt(attemptID, client: client)
            providerNoticeHistory.reconcile(app: pinned.app, setup: setup)
            try providerRoomStarts.reconcile(account: account, app: pinned.app, setup: setup)
            guard let next = appOnboardingAttempt?.providerLink.observe(setup),
                  let attempt = appOnboardingAttempt else { throw AppOnboardingFlowFailure.stale }
            switch next {
            case .connect:
                try await connectAppAccount(attempt, client: client)
            case .waiting:
                continue
            case .retryConnect:
                throw AppOnboardingFlowFailure.failed
            case .linkChanged:
                appOnboardingAttempt?.providerLink = ProviderIntakeLinkProgress()
                appOnboardingAttempt?.providerIntakeSession = nil
                throw AppOnboardingFlowFailure.stale
            case .intake:
                guard try await hasCurrentProviderConsent(attempt, client: client) else { return }
                try await loadProviderIntake(client: client, attemptID: attemptID)
                return
            }
        }
        throw AppOnboardingFlowFailure.failed
    }

    private func hasCurrentProviderConsent(_ attempt: AppOnboardingAttempt, client: NativeDomainClient) async throws -> Bool {
        let status = try await client.appBotStatus(slug: attempt.slug)
        try requireCurrentAppAttempt(attempt.id, client: client)
        guard status.bot?.userID == attempt.app.bot?.userID,
              status.consent.disclosureVersion == attempt.disclosureVersion else {
            throw AppOnboardingFlowFailure.stale
        }
        guard status.consent.state == .accepted else {
            var gate = AppOnboardingGate(automaticallyContinue: false)
            _ = gate.statusLoaded()
            appOnboardingAttempt?.gate = gate
            appOnboardingAttempt?.providerLink = ProviderIntakeLinkProgress()
            appOnboardingAttempt?.providerIntakeSession = nil
            appOnboardingAttempt?.providerIntakeStarted = false
            appOnboardingTask = nil
            appOnboardingTaskID = nil
            modifyAppOnboarding { $0.phase = .consent }
            return false
        }
        return true
    }

    private func awaitAppProvider(client: NativeDomainClient, attemptID: UUID) async throws {
        let delays: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(4),
                                  .seconds(6), .seconds(8), .seconds(10), .seconds(10)]
        for delay in delays {
            if delay != .zero { try await Task.sleep(for: delay) }
            try requireCurrentAppAttempt(attemptID, client: client)
            guard let attempt = appOnboardingAttempt,
                  let initiationID = attempt.initiationID else { throw AppOnboardingFlowFailure.stale }
            let connection = try await client.appConnection(slug: attempt.slug)
            let status = try await client.appBotStatus(slug: attempt.slug)
            try requireCurrentAppAttempt(attemptID, client: client)
            guard connection.initiation.initiationID == initiationID,
                  status.consent.disclosureVersion == attempt.disclosureVersion,
                  status.consent.state == .accepted else { throw AppOnboardingFlowFailure.stale }
            if connection.connection.readiness == .unavailable { throw AppOnboardingFlowFailure.failed }
            guard connection.connection.state == .linked,
                  connection.connection.available,
                  connection.connection.readiness == .ready,
                  status.link.state == .linked, status.link.available, status.link.ready,
                  status.roomID != nil else { continue }
            let intake = try await client.appIntake(
                slug: attempt.slug, dispatchGate: appOnboardingDispatchGate(attemptID, client: client)
            )
            try requireCurrentAppAttempt(attemptID, client: client)
            guard AppOnboardingPolicy.acceptsIntake(intake, for: attempt.slug) else {
                throw AppOnboardingFlowFailure.failed
            }
            if intake.complete {
                try await finishAppOnboarding(client: client, attemptID: attemptID)
            } else {
                try presentAppIntake(intake, attemptID: attemptID)
            }
            return
        }
        throw AppOnboardingFlowFailure.failed
    }

    private func loadProviderIntake(client: NativeDomainClient, attemptID: UUID) async throws {
        let isCurrent = appOnboardingDispatchGate(attemptID, client: client)
        guard isCurrent(), let attempt = appOnboardingAttempt, let initiationID = attempt.providerLink.readyID,
              let account = appAccountInstallationID,
              let locale = appOnboarding?.locale else { throw AppOnboardingFlowFailure.stale }
        let session = try await client.beginProviderIntake(
            app: attempt.app, initiationID: initiationID, locale: locale,
            copyTerms: appCopyTermsState(for: attempt.app.app),
            resuming: attempt.providerIntakeSession, isCurrent: isCurrent
        )
        guard isCurrent() else { throw AppOnboardingFlowFailure.stale }
        try providerRoomStarts.reconcile(account: account, app: attempt.app, session: session)
        appOnboardingAttempt?.providerIntakeSession = session
        let state = try await client.providerIntake(session, isCurrent: isCurrent)
        try await applyProviderIntake(state, session: session, client: client, attemptID: attemptID)
    }

    private func applyProviderIntake(_ state: ProviderIntakeState, session: ProviderIntakeSession,
                                     client: NativeDomainClient, attemptID: UUID) async throws {
        let isCurrent = appOnboardingDispatchGate(attemptID, client: client)
        guard isCurrent(), var presentation = appOnboarding else { throw AppOnboardingFlowFailure.stale }
        switch state {
        case .form(let form):
            presentation.phase = .providerIntake(form)
            presentation.values = [:]
            presentation.fieldErrors = []
            presentation.formFailed = false
            setAppOnboarding(presentation)
            appOnboardingTask = nil
            appOnboardingTaskID = nil
        case .complete(let receipt):
            guard let attempt = appOnboardingAttempt, let account = appAccountInstallationID,
                  let initiationID = attempt.providerLink.readyID, let matrix = liveMatrix else {
                throw AppOnboardingFlowFailure.stale
            }
            let chats = AppStartChatPort(model: self, session: matrix, generation: roomCreation.generation,
                                         isAttemptCurrent: isCurrent)
            let roomID = try await client.redeemProviderIntake(
                session, receipt: receipt, app: attempt.app, chats: chats,
                account: account, journal: providerRoomStarts, isCurrent: isCurrent
            )
            guard isCurrent() else { throw AppOnboardingFlowFailure.stale }
            providerNoticeHistory.fulfill(attempt.knownSetupNotices, app: attempt.app,
                                          initiationID: initiationID, account: account)
            if !matrix.rooms.contains(where: { $0.roomID == roomID.rawValue }) {
                guard await chats.open(roomID: roomID.rawValue), isCurrent() else {
                    throw AppOnboardingFlowFailure.failed
                }
            }
            try await completeAppOnboarding(roomID: roomID.rawValue, client: client, attemptID: attemptID)
        }
    }

    private func appOnboardingDispatchGate(_ id: UUID, client: NativeDomainClient) -> NativeDispatchGate {
        { [weak self] in
            self?.isCurrentAppAttempt(id, client: client) == true
        }
    }

    private func presentAppIntake(_ intake: AppIntakeStatus, attemptID: UUID) throws {
        guard appOnboardingAttempt?.id == attemptID, !intake.complete else {
            throw AppOnboardingFlowFailure.failed
        }
        let fields = intake.missingFields
        guard !fields.isEmpty,
              var presentation = appOnboarding else { throw AppOnboardingFlowFailure.failed }
        presentation.phase = .intake(fields)
        presentation.values = presentation.values.filter { key, _ in
            fields.contains(where: { $0.name == key })
        }
        presentation.fieldErrors = []
        presentation.formFailed = false
        setAppOnboarding(presentation)
    }

    private func finishAppOnboarding(client: NativeDomainClient, attemptID: UUID) async throws {
        try requireCurrentAppAttempt(attemptID, client: client)
        guard let attempt = appOnboardingAttempt,
              let expectedInitiation = attempt.initiationID else { throw AppOnboardingFlowFailure.stale }
        let connection = try await client.appConnection(slug: attempt.slug)
        let status = try await client.appBotStatus(slug: attempt.slug)
        try requireCurrentAppAttempt(attemptID, client: client)
        guard connection.initiation.initiationID == expectedInitiation,
              connection.connection.state == .linked,
              connection.connection.readiness == .ready,
              connection.connection.available,
              status.consent.state == .accepted,
              status.consent.disclosureVersion == attempt.disclosureVersion,
              status.link.state == .linked, status.link.ready, status.link.available,
              let roomID = status.roomID?.rawValue else { throw AppOnboardingFlowFailure.failed }
        try await completeAppOnboarding(roomID: roomID, client: client, attemptID: attemptID)
    }

    /// Guest entry: the disclosure, the platform's `ready` guest state, then the
    /// person's one chat with the bot (found, or created once). No provider
    /// account and no browser. Everything app-specific came from the catalog.
    private func runGuestStart(client: NativeDomainClient, attemptID: UUID,
                               consent: AppBotConsentRequest) async throws {
        guard let attempt = appOnboardingAttempt, attempt.id == attemptID,
              let descriptor = appsRead.value?.apps.first(where: { $0.app == attempt.slug }),
              let session = liveMatrix else { throw AppOnboardingFlowFailure.failed }
        modifyAppOnboarding { $0.phase = .connecting }
        let roomID = try await AppGuestStart.run(
            app: descriptor, consent: consent, backend: client,
            chats: AppStartChatPort(model: self, session: session, generation: roomCreation.generation,
                                    isAttemptCurrent: { [weak self] in
                                        self?.isCurrentAppAttempt(attemptID, client: client) == true
                                    }),
            copyTerms: appCopyTermsState(for: descriptor.app)
        )
        try requireCurrentAppAttempt(attemptID, client: client)
        try await completeAppOnboarding(roomID: roomID, client: client, attemptID: attemptID)
    }

    /// Both entries end here: the chat is refreshed into the roster, awaited in
    /// the room list, and handed to the root to open.
    private func completeAppOnboarding(roomID: String, client: NativeDomainClient,
                                       attemptID: UUID) async throws {
        try requireCurrentAppAttempt(attemptID, client: client)
        await refreshDomainReads(prioritizingWorkspace: appOnboardingAttempt?.slug)
        await refreshAppBotPointers()
        await refreshAppShortcuts()
        for _ in 0..<30 {
            try requireCurrentAppAttempt(attemptID, client: client)
            if liveMatrix?.rooms.contains(where: { $0.roomID == roomID }) == true { break }
            try await Task.sleep(for: .seconds(1))
        }
        try requireCurrentAppAttempt(attemptID, client: client)
        guard liveMatrix?.rooms.contains(where: { $0.roomID == roomID }) == true else {
            throw AppOnboardingFlowFailure.failed
        }
        appOnboardingTask = nil
        appOnboardingTaskID = nil
        appOnboardingAttempt = nil
        setAppOnboarding(nil)
        setAppOnboardingReadyRoomID(roomID)
        // An open app panel reads its connection and permission again (slice 5, R1 P2-1).
        bumpAppOnboardingRevision()
    }

    private func makeAppLinkPresenter() throws -> AppLinkWebAuthPresenter {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let anchor = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow,
              anchor.isKeyWindow else { throw AppLinkWebAuthFailure.browserUnavailable }
        return AppLinkWebAuthPresenter(anchor: anchor)
    }

    private func isCurrentAppAttempt(_ id: UUID, client: NativeDomainClient) -> Bool {
        guard let attempt = appOnboardingAttempt, attempt.id == id,
              attempt.accountGeneration == appAccountGeneration, domainClient === client,
              appOnboarding?.id == id, case .signedIn = stage, !signOutInProgress else { return false }
        return appsRead.condition == .fresh && appOnboardingCatalogMatches(attempt)
    }

    func appOnboardingCatalogMatches(_ attempt: AppOnboardingAttempt) -> Bool {
        let pinned = attempt.app
        guard let live = appsRead.value?.apps.first(where: { $0.appID == pinned.appID && $0.app == pinned.app }) else {
            return false
        }
        let copyTerms = appCopyTermsState(for: live.app)
        guard AppOnboardingPolicy.catalogEntryMatchesAttempt(
            live: live,
            pinned: pinned,
            pinnedLegalURL: attempt.legalURL,
            copyTerms: copyTerms
        ) else {
            return false
        }
        if let presentation = appOnboarding, presentation.id == attempt.id,
           presentation.copy.termsURL != attempt.legalURL {
            return false
        }
        return true
    }

    /// A linked catalog row can survive a relink. Keep the last confirmed
    /// suppression while a refresh is unavailable, then reconcile fresh setup.
    func refreshFulfilledProviderNotices(catalog: AppCatalogResponse, client: NativeDomainClient,
                                                 catalogRevision: UInt64) {
        providerNoticeRefresh?.cancel()
        providerNoticeHistory.reconcile(catalog: catalog)
        let records = providerNoticeHistory.records
        guard !records.isEmpty else { return }
        let generation = appAccountGeneration
        providerNoticeRefresh = Task { @MainActor [weak self] in
            guard let self else { return }
            let isCurrent: NativeDispatchGate = { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.appAccountGeneration == generation
                    && self.appCatalogRefresh.canPublish(catalogRevision)
            }
            for (appID, record) in records {
                guard isCurrent(), !Task.isCancelled else { return }
                guard self.providerNoticeHistory.records[appID] == record,
                      let app = catalog.apps.first(where: { $0.appID.rawValue == appID }) else { continue }
                guard let setup = try? await client.providerIntakeSetup(
                          app: app,
                          copyTerms: self.appCopyTermsState(for: app.app),
                          isCurrent: isCurrent
                      ),
                      isCurrent(), self.providerNoticeHistory.records[appID] == record else { continue }
                self.providerNoticeHistory.reconcile(app: app, setup: setup)
                if let account = self.appAccountInstallationID {
                    try? self.providerRoomStarts.reconcile(account: account, app: app, setup: setup)
                }
            }
        }
    }

    private func requireCurrentAppAttempt(_ id: UUID,
                                          client: NativeDomainClient) throws {
        try Task.checkCancellation()
        guard isCurrentAppAttempt(id, client: client) else { throw AppOnboardingFlowFailure.stale }
    }

    func failAppOnboarding(_ id: UUID) {
        guard appOnboardingAttempt?.id == id, appOnboarding?.id == id else { return }
        appOnboardingAttempt?.gate.failed()
        modifyAppOnboarding { $0.values = [:] }
        appLinkPresenter = nil
        appOnboardingTask = nil
        appOnboardingTaskID = nil
        modifyAppOnboarding { $0.phase = .failed }
    }

    private enum AppOnboardingFlowFailure: Error { case stale, failed }

    /// A synced room that can never be an app bot's chat: encrypted, a
    /// conversation-type room, retired for this bot (and app, when known),
    /// more than two members, or members other than the bot. A room whose
    /// encryption state or direct flag has not arrived yet is not disqualified,
    /// so a freshly created plain room is not rejected while sync catches up.
    static func isSyncedAppBotRoomDisqualified(
        _ room: LiveMatrixRoomRow,
        appID: String?,
        botUserID: String
    ) -> Bool {
        if room.isEncrypted == true { return true }
        if TeamSpaceRoomType.isClaimed(room.roomType) { return true }
        if let move = room.legacyAppBotMove,
           move.botUserID == botUserID,
           appID == nil || move.appID == appID {
            return true
        }
        if room.memberCount > 2 { return true }
        if !room.memberUserIDs.isEmpty && room.memberUserIDs != [botUserID] { return true }
        return false
    }

    /// `AppStartChatPort.createChat`'s cached-room branch: the bot room this
    /// session already made, unless sync shows it can never be the bot's chat.
    /// Its missing records are written before it is returned.
    static func repairCachedAppBotChat(
        made: String,
        appID: String,
        botUserID: String,
        roomCreation: RoomCreationSessionState,
        generation: UInt64,
        isCurrent: @MainActor () -> Bool,
        syncedRoom: @MainActor (String) -> LiveMatrixRoomRow?,
        writeRecords: @MainActor (String) async -> Bool
    ) async -> String? {
        guard isCurrent() else { return nil }
        if let synced = syncedRoom(made),
           isSyncedAppBotRoomDisqualified(synced, appID: appID, botUserID: botUserID) {
            return nil
        }
        if !roomCreation.recordedAppBotChatRecords.contains(made), await writeRecords(made) {
            roomCreation.noteAppBotRecordsWritten(made, generation: generation)
        }
        return isCurrent() ? made : nil
    }

    /// The existing-chat decision of a bot start (`AppStartChatPort.existingChat`),
    /// with every effect passed in so tests drive the real code path.
    ///
    /// Without an earlier or in-flight create for this bot, the resolver's
    /// answer is returned as before (unhidden, no record writes). With one
    /// (a remembered room, a latched ambiguous create, or a dispatched create),
    /// the resolved room must be the room the `verifiedChat` selector would
    /// open (joined, plain, not retired); a joined invitation is first awaited
    /// in the room list. Only then are its missing records written and the
    /// room returned. A pointer fallback to an encrypted or retired room, or a
    /// room other than the one this session made, is never repaired or
    /// returned: the caller goes on to the guarded create path instead.
    static func resolveExistingAppBotChat(
        botUserID: String,
        roomCreation: RoomCreationSessionState,
        generation: UInt64,
        isCurrent: @MainActor () -> Bool,
        refreshPointer: @MainActor () async -> Void,
        currentChoice: @MainActor () -> MobileAppBotChatChoice?,
        pointerRoomID: @MainActor () -> String?,
        join: @MainActor (String) async -> Bool,
        appears: @MainActor (String) async -> Bool,
        writeRecords: @MainActor (String) async -> Bool,
        unhide: @MainActor (String) -> Void
    ) async -> String? {
        guard isCurrent() else { return nil }
        await refreshPointer()
        guard isCurrent() else { return nil }
        let localChoice = currentChoice()
        guard let roomID = await AppBotChatResolver.resolve(
            localChoice: localChoice,
            pointerRoomID: pointerRoomID(),
            join: { await join($0) },
            appears: { await appears($0) }
        ), isCurrent() else { return nil }
        let hasPriorOrActiveCreate =
            roomCreation.createdAppBotChats[botUserID] != nil
            || roomCreation.attemptedAppBotChatTargets.contains(botUserID)
            || roomCreation.dispatchedAppBotChatTargets.contains(botUserID)
        if hasPriorOrActiveCreate {
            if localChoice?.action == .join, localChoice?.roomID == roomID {
                guard await appears(roomID), isCurrent() else { return nil }
            }
            guard let choice = currentChoice(),
                  choice.action == .open,
                  choice.roomID == roomID else { return nil }
            if !roomCreation.recordedAppBotChatRecords.contains(roomID) {
                if await writeRecords(roomID) {
                    roomCreation.noteAppBotRecordsWritten(roomID, generation: generation)
                }
                guard isCurrent() else { return nil }
            }
        }
        unhide(roomID)
        return roomID
    }

    /// The Matrix side of a guest start: the chat this phone already holds
    /// with the bot, or the one chat it makes (once per bot and session).
    @MainActor private struct AppStartChatPort: AppBotChatPort {
        let model: LiveAppModel
        let session: LiveMatrixSession
        /// The `RoomCreationSessionState` generation this port was made in.
        /// A port that outlives a sign-out, a stranded session or a new
        /// product session does nothing and writes nothing back.
        let generation: UInt64
        /// The start attempt (guest start or Bot API direct start) that owns
        /// this port; nil when there is no narrower owner than the session.
        var isAttemptCurrent: (@MainActor () -> Bool)? = nil

        private var isCurrent: Bool {
            !Task.isCancelled && model.liveMatrix === session && model.roomCreation.generation == generation
                && (isAttemptCurrent?() ?? true)
        }

        func existingChat(appID: String, botUserID: String) async -> String? {
            let port = self
            return await LiveAppModel.resolveExistingAppBotChat(
                botUserID: botUserID,
                roomCreation: model.roomCreation,
                generation: generation,
                isCurrent: { port.isCurrent },
                // The account pointer is read again first: a room another device
                // made and named counts even before it reaches this phone's list.
                refreshPointer: { await model.refreshAppBotPointer(appID: appID, botUserID: botUserID) },
                currentChoice: { model.botChatChoice(forBot: botUserID, appID: appID) },
                pointerRoomID: { model.appBotPointers[appID] },
                join: { roomID in
                    guard port.isCurrent else { return false }
                    return await session.join(roomID: roomID, isCurrent: { port.isCurrent })
                },
                appears: { roomID in
                    guard port.isCurrent else { return false }
                    return await model.waitForRoom(roomID, session: session)
                },
                writeRecords: { roomID in
                    guard let bot = try? NativeMatrixUser(botUserID) else { return false }
                    return await session.writeAppBotChatRecords(roomID: roomID, appID: appID, bot: bot,
                                                                isCurrent: { port.isCurrent })
                },
                unhide: { roomID in
                    if model.hiddenRooms.unhide(roomID: roomID) {
                        model.hiddenRoomStore?.save(model.hiddenRooms)
                    }
                }
            )
        }

        // The platform's canonical-room arbitration (`AppBotRoomArbitration`).

        func verifiedChat(appID: String, botUserID: String) async -> String? {
            guard isCurrent else { return nil }
            // A room this session made counts once it shows in the room list,
            // unless sync shows it can never be the bot's chat.
            if let made = model.roomCreation.createdAppBotChats[botUserID],
               let synced = session.rooms.first(where: { $0.roomID == made }),
               !LiveAppModel.isSyncedAppBotRoomDisqualified(synced, appID: appID, botUserID: botUserID) {
                return made
            }
            // Only an open, joined, plain one-to-one chat is offered: the
            // candidate choice already refuses encrypted, group and invited rooms.
            guard let choice = model.botChatChoice(forBot: botUserID, appID: appID),
                  choice.action == .open else { return nil }
            return choice.roomID
        }

        /// Only a room the create call itself confirmed is ever handed to
        /// arbitration: an unconfirmed room is never recovered from sync,
        /// because arbitration may leave the room it is given and nothing on
        /// the phone can prove an unconfirmed room is not an older
        /// conversation. The gate still keeps an ambiguous create from being
        /// re-sent for `ambiguousCooldown`; after that a fresh room is made
        /// and arbitration settles the extra one.
        func createPlainChat(botUserID: String) async -> String? {
            guard isCurrent else { return nil }
            // A retry of this attempt names the room already made, not a second
            // one, unless sync shows it can never be the bot's chat.
            if let made = model.roomCreation.createdAppBotChats[botUserID] {
                if let synced = session.rooms.first(where: { $0.roomID == made }),
                   LiveAppModel.isSyncedAppBotRoomDisqualified(synced, appID: nil, botUserID: botUserID) {
                    return nil
                }
                return made
            }
            guard let bot = try? NativeMatrixUser(botUserID) else { return nil }
            let port = self
            guard let roomID = await model.roomCreation.appBot.run(
                key: botUserID,
                uptime: { ProcessInfo.processInfo.systemUptime },
                currentRoomIDs: { [] },
                existingRoom: { _ in nil },
                containsRoom: { id in session.rooms.contains(where: { $0.roomID == id }) },
                isSessionCurrent: { port.isCurrent },
                // Always a new room: an older DM is never handed to arbitration.
                create: {
                    guard port.isCurrent else { return .definiteFailure }
                    return await session.createDirectRoom(inviting: bot, reuseExisting: false,
                                                          isCurrent: { port.isCurrent })
                },
                waitForRoom: { preferredRoomID, _ in preferredRoomID }
            ) else { return nil }
            guard isCurrent, model.roomCreation.recordAppBotChat(
                roomID, for: botUserID, generation: generation, confirmedCreated: true
            ) else { return nil }
            return roomID
        }

        func writeChatRecords(roomID: String, appID: String, botUserID: String) async {
            guard isCurrent, let bot = try? NativeMatrixUser(botUserID) else { return }
            let port = self
            if await session.writeAppBotChatRecords(roomID: roomID, appID: appID, bot: bot,
                                                    isCurrent: { port.isCurrent }) {
                model.roomCreation.noteAppBotRecordsWritten(roomID, generation: generation)
            }
        }

        /// Arbitration's leave of the losing room. Refused unless this port
        /// is current and the room is one this session confirmed it created.
        func leave(roomID: String) async {
            guard isCurrent, model.roomCreation.mayLeaveAppBotRoom(roomID) else { return }
            _ = await session.leave(roomID: roomID)
            guard isCurrent else { return }
            model.roomCreation.forgetAppBotRoom(roomID)
        }

        func open(roomID: String) async -> Bool {
            let port = self
            guard isCurrent,
                  await session.join(roomID: roomID, isCurrent: { port.isCurrent }), isCurrent,
                  await model.waitForRoom(roomID, session: session), isCurrent else { return false }
            if model.hiddenRooms.unhide(roomID: roomID) {
                model.hiddenRoomStore?.save(model.hiddenRooms)
            }
            return true
        }

        func createChat(appID: String, botUserID: String) async -> String? {
            guard isCurrent, let bot = try? NativeMatrixUser(botUserID) else { return nil }
            let port = self
            let roomCreation = model.roomCreation
            let creationGeneration = generation
            if let made = roomCreation.createdAppBotChats[botUserID] {
                // A retry while (or after) the first call wrote the records:
                // the room exists, so finish its records instead of creating,
                // unless sync shows it can never be the bot's chat.
                return await LiveAppModel.repairCachedAppBotChat(
                    made: made, appID: appID, botUserID: botUserID,
                    roomCreation: roomCreation, generation: creationGeneration,
                    isCurrent: { port.isCurrent },
                    syncedRoom: { roomID in session.rooms.first { $0.roomID == roomID } },
                    writeRecords: { roomID in
                        await session.writeAppBotChatRecords(roomID: roomID, appID: appID, bot: bot,
                                                             isCurrent: { port.isCurrent })
                    }
                )
            }
            // A room an ambiguous create may have made: once an eligible one
            // (joined, plain, not retired) shows in sync, write both records
            // until they are recorded, even if the pointer already names it
            // (the marker may have failed while the pointer succeeded).
            let repairObserved: @MainActor (String?) async -> String? = { observed in
                guard port.isCurrent, let observed,
                      let choice = model.botChatChoice(forBot: botUserID, appID: appID),
                      choice.action == .open, choice.roomID == observed else { return nil }
                if !roomCreation.recordedAppBotChatRecords.contains(observed),
                   await session.writeAppBotChatRecords(roomID: observed, appID: appID, bot: bot,
                                                        isCurrent: { port.isCurrent }) {
                    roomCreation.noteAppBotRecordsWritten(observed, generation: creationGeneration)
                }
                return port.isCurrent ? observed : nil
            }
            if model.roomCreation.attemptedAppBotChatTargets.contains(botUserID) {
                // An earlier create's outcome was ambiguous and may still be
                // landing; observe sync, never re-issue.
                return await repairObserved(
                    await model.waitForAppBotRoom(appID: appID, botUserID: botUserID, session: session)
                )
            }
            let outcome = await session.createAppBotChat(
                appID: appID, bot: bot, isCurrent: { port.isCurrent },
                // Remember the room the moment it exists, before the records
                // are written, so a retry in between never creates a second one.
                onCreated: { roomID in
                    guard model.liveMatrix === session else { return }
                    roomCreation.noteLegacyAppBotCreate(.created(roomID), for: botUserID,
                                                        generation: creationGeneration)
                },
                onRecordsWritten: { roomID in
                    guard model.liveMatrix === session else { return }
                    roomCreation.noteAppBotRecordsWritten(roomID, generation: creationGeneration)
                },
                onDispatchCreateRoom: {
                    guard model.liveMatrix === session else { return }
                    roomCreation.noteAppBotCreateDispatched(for: botUserID, generation: creationGeneration)
                }
            )
            // Created: remember it. Ambiguous: latch so a retry observes sync.
            // Definite (including a stop before dispatch): no room, no latch.
            if model.liveMatrix === session {
                model.roomCreation.noteLegacyAppBotCreate(outcome, for: botUserID, generation: generation)
            }
            switch outcome {
            case let .created(roomID):
                return isCurrent ? roomID : nil
            case .definiteFailure:
                return nil
            case .ambiguousFailure:
                guard isCurrent else { return nil }
                return await repairObserved(
                    await model.waitForAppBotRoom(appID: appID, botUserID: botUserID, session: session)
                )
            }
        }
    }

    /// Existing-room open stays unchanged. AppRoot may separately start the
    /// typed room-less setup path when this returns nil; neither path creates
    /// or discovers a room locally.
    func openExistingAppBot(_ slug: String,
                            stillCurrent: @escaping @MainActor () -> Bool = { true }) async -> String? {
        guard let app = appsRead.value?.apps.first(where: { $0.app == slug && $0.bot != nil }),
              let choice = await botChatToOpen(forAppRow: "app:" + app.appID.rawValue),
              stillCurrent() else { return nil }
        if hiddenRooms.unhide(roomID: choice.roomID) { hiddenRoomStore?.save(hiddenRooms) }
        if choice.action == .join {
            guard let session = liveMatrix,
                  let presentation = AppBotPresentation(app: app, locale: appLanguage) else { return nil }
            startAppBotJoin(roomID: choice.roomID, app: presentation, session: session)
            return choice.roomID
        }
        let rows = productRooms()
        guard let row = rows.first(where: { $0.id == choice.roomID })
                ?? rows.first(where: { $0.id == "app:" + app.appID.rawValue }),
              stillCurrent() else { return nil }
        openConversation(roomID: choice.roomID, row: row)
        return conversation?.roomID
    }

    /// Server-authored names for the owner's agents (`/agents`) and catalog
    /// bots (`/apps`), keyed by Matrix user ID.
    var knownAgentAndBotNames: [String: String] {
        var names = [String: String]()
        for app in appsRead.value?.apps ?? [] {
            if let bot = app.bot {
                names[bot.userID.rawValue] = app.name.localized(locale: appLanguage,
                                                                fallback: app.app)
            }
        }
        for agent in agentsRead.value?.agents ?? [] {
            if let user = agent.matrixUser?.rawValue { names[user] = agent.displayName }
        }
        return names
    }

    var knownAgentAndBotUserIDs: Set<String> {
        Set(knownAgentAndBotNames.keys).union(catalogBotUserIDs)
    }

    var catalogBotUserIDs: Set<String> {
        LiveRosterRows.catalogBotUserIDs(appsRead.value?.apps ?? [])
    }

    func botUserID(for room: LiveMatrixRoomRow) -> String? {
        LiveRosterRows.botUserID(for: room, catalogBotUserIDs: catalogBotUserIDs)
    }

    /// The bot's one chat in desktop's order (`LiveRosterRows.botChatChoice`).
    func botChatChoice(forBot bot: String, appID: String) -> MobileAppBotChatChoice? {
        guard let liveMatrix else { return nil }
        return LiveRosterRows.botChatChoice(forBot: bot, appID: appID, rooms: liveMatrix.rooms,
                                            invites: liveMatrix.invites, pointers: appBotPointers,
                                            catalogBotUserIDs: catalogBotUserIDs)
    }

    /// The chat an app row opens, with the pointer read again first.
    func botChatToOpen(forAppRow rowID: String) async -> MobileAppBotChatChoice? {
        let appID = String(rowID.dropFirst("app:".count))
        guard let bot = appsRead.value?.apps.first(where: { $0.appID.rawValue == appID })?.bot?.userID.rawValue
        else { return nil }
        await refreshAppBotPointer(appID: appID, botUserID: bot)
        let choice = botChatChoice(forBot: bot, appID: appID)
        LiveFlowLog.botRoom(.pointer, outcome: (appBotPointers[appID] == nil ? "missing_" : "present_")
                                + (choice?.reason.rawValue ?? "no_choice"), roomID: appBotPointers[appID])
        return choice
    }

    /// Reads every catalog bot's pointer from the SDK's cached account data.
    func refreshAppBotPointers() async {
        for app in appsRead.value?.apps ?? [] {
            guard let bot = app.bot?.userID.rawValue else { continue }
            await refreshAppBotPointer(appID: app.appID.rawValue, botUserID: bot)
        }
    }

    private func refreshAppBotPointer(appID: String, botUserID: String) async {
        guard let current = context else { return }
        let pointer = await current.runtime.appBotPointerRoomID(appID: appID, botUserID: botUserID)
        guard context?.runtime === current.runtime, appBotPointers[appID] != pointer else { return }
        appBotPointers[appID] = pointer
        appBotCanonicalRoomCache.invalidateAll()
    }

    /// Reads every explicit app-shortcut preference that can produce a phone
    /// row (catalog bots) from the current
    /// SDK's synchronized account-data store. That read is a cache, not a
    /// network request, and a nil result before this session has completed
    /// its initial sync is a cache miss rather than proof of absence: until
    /// both readiness gates pass, every candidate stays `unknown` and no read
    /// is attempted. There is no custom-event observer in the pinned SDK, so
    /// this runs with the existing product/foreground/session-ready refresh
    /// and the first-sync completion callback. A wrong runtime/account
    /// generation drops late results; a failed or malformed read stays
    /// `unknown` and the row fails closed.
    func refreshAppShortcuts() async {
        guard case .signedIn = stage,
              let current = context,
              let matrix = liveMatrix,
              let catalog = appsRead.value else {
            appShortcutRefreshEpoch &+= 1
            appShortcuts.removeAll()
            return
        }
        let generation = appAccountGeneration
        let candidateIDs = catalog.apps.filter { $0.bot != nil }.map(\.appID)
        appShortcutRefreshEpoch &+= 1
        let refreshEpoch = appShortcutRefreshEpoch
        let canReadCachedAccountData = FirstRunMarkerReadiness.canRead(
            sessionReady: matrix.isReady,
            completedInitialSync: matrix.hasCompletedInitialSync
        )
        let next = await MobileAppShortcutRefreshPolicy.states(
            existing: appShortcuts,
            candidates: candidateIDs,
            canReadCachedAccountData: canReadCachedAccountData,
            read: { appID in
                await current.runtime.appShortcutState(
                    appID: appID.rawValue,
                    canReadCachedAccountData: canReadCachedAccountData
                )
            },
            isCurrent: {
                guard case .signedIn = stage else { return false }
                return context?.runtime === current.runtime
                    && liveMatrix === matrix
                    && appAccountGeneration == generation
                    && appShortcutRefreshEpoch == refreshEpoch
                    && FirstRunMarkerReadiness.canRead(
                        sessionReady: matrix.isReady,
                        completedInitialSync: matrix.hasCompletedInitialSync
                    )
            }
        )
        guard let next, appShortcutRefreshEpoch == refreshEpoch else { return }
        // Per app: a candidate the pass could not read keeps its last value.
        let candidateSet = Set(candidateIDs)
        var merged = appShortcuts.filter { candidateSet.contains($0.key) }
        for appID in candidateIDs {
            if let state = next[appID] { merged[appID] = state }
        }
        if merged != appShortcuts { appShortcuts = merged }
    }

    // MARK: REL-B2 third-party AI consent

    /// The signed-in account's answer to "Allow third-party AI for
    /// assistants?"; nil until asked. Read from the device cache on each
    /// access, so an account switch reads that account's own answer.
    var aiProviderConsent: AIProviderConsentChoice? {
        _ = aiConsentRevision
        guard case let .signedIn(account) = stage else { return nil }
        return aiConsentStore.choice(accountID: account.matrixUserID)
    }

    /// Whether the account's copy has been read this session (or the read
    /// gave up), so the post-sign-in question may ask without overriding an
    /// answer given on another device.
    var aiProviderConsentSettled: Bool {
        guard case let .signedIn(account) = stage else { return false }
        return aiConsentSettledAccount == account.matrixUserID
    }

    /// Allow or Not now, from the post-sign-in question, a chat's card or
    /// Settings. The device cache is written at once (nothing can fail or
    /// hold sign-in); the account's copy follows in the background, and a
    /// failed write is retried by the next sync (the device answer is newer).
    func setAIProviderConsent(_ choice: AIProviderConsentChoice) {
        guard case let .signedIn(account) = stage else { return }
        let record = AIProviderConsentRecord(choice: choice,
                                             updatedAt: Int64(Date().timeIntervalSince1970 * 1_000))
        aiConsentStore.store(record, accountID: account.matrixUserID)
        aiConsentSettledAccount = account.matrixUserID
        setAIConsentPromptRequested(false)
        aiConsentRevision &+= 1
        captureSession?.delivery.invalidatePreflightCache()
        LiveFlowLog.session(.aiProviderConsent, outcome: choice.rawValue)
        aiConsentInputsChanged(answerChanged: true)
        // An Allow wakes the session's queues once a server read confirms it.
        if choice == .allowed { Task { @MainActor [weak self] in _ = await self?.reconcileAIProviderConsent() } }
        guard let current = context else { return }
        Task { @MainActor in
            do {
                try await current.runtime.client.setAccountData(eventType: AIProviderConsentRecord.accountDataType,
                                                                content: record.accountDataJSON)
            } catch {
                LiveFlowLog.session(.aiProviderConsent, outcome: "account_write_failed")
            }
        }
    }

    /// Reads the account's copy and reconciles the device cache with it:
    /// on session readiness and initial sync, on foreground return and sync
    /// recovery, and right before every assistant handoff
    /// (`aiConsentFreshAnswer`). The SDK's account-data listener only takes
    /// the standard types (`AccountDataEventType`), not
    /// `io.atum.ai_provider_consent`, so the phone reads at these moments
    /// instead. Concurrent callers share one read. True when the
    /// homeserver's copy was read.
    @discardableResult
    func reconcileAIProviderConsent() async -> Bool {
        if let running = aiConsentSyncTask { return await running.value }
        // P0: an explicit `Task<Bool, Never>`; a closure ending in `self?.…`
        // would infer an optional result.
        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            return await self.syncAIProviderConsent()
        }
        aiConsentSyncTask = task
        let proven = await task.value
        if aiConsentSyncTask == task { aiConsentSyncTask = nil }
        return proven
    }

    /// R19 consent round 2 (F3): the account's CURRENT server decision,
    /// read now, for an assistant handoff (chat send, edit, retry, queue
    /// wake, Agent Screen). No cached window: a failed read is `unreadable`
    /// and the handoff waits. A device answer newer than the server's (an
    /// Allow tapped a moment ago whose upload is in flight) wins by time, as
    /// in `AIProviderConsentSync`.
    func aiConsentFreshAnswer() async -> AIProviderConsentFreshAnswer {
        guard case let .signedIn(account) = stage, !signOutInProgress else { return .unreadable }
        guard AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else { return .notAsked }
        let proven = await reconcileAIProviderConsent()
        guard proven, case let .signedIn(now) = stage, now.matrixUserID == account.matrixUserID,
              !signOutInProgress else { return .unreadable }
        return AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) ? .allowed : .notAllowed
    }

    /// After sign-in, once the Matrix session can read account data: adopt
    /// the account's answer when it is newer (a new phone never asks again),
    /// or upload the device's when the account lacks it or it is older.
    /// True when the homeserver's copy was read.
    private func syncAIProviderConsent() async -> Bool {
        guard case let .signedIn(account) = stage, !signOutInProgress,
              let current = context, let matrix = liveMatrix, matrix.isReady else { return false }
        let accountID = account.matrixUserID
        let remote: AIProviderConsentRecord?
        var proven = false
        do {
            // The homeserver's copy: authoritative even before this session
            // has synced, and current even when another device changed it
            // since the last sync.
            remote = AIProviderConsentRecord.decode(accountDataJSON: try await matrix.serverGlobalAccountData(
                eventType: AIProviderConsentRecord.accountDataType))
            proven = true
        } catch {
            // Offline or refused: the SDK's synced store still answers for
            // the post-sign-in question, but proves nothing for assistant
            // sends.
            guard FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                                  completedInitialSync: matrix.hasCompletedInitialSync) else {
                return false
            }
            do {
                remote = AIProviderConsentRecord.decode(accountDataJSON: try await current.runtime.client.accountData(
                    eventType: AIProviderConsentRecord.accountDataType))
            } catch {
                LiveFlowLog.session(.aiProviderConsent, outcome: "account_read_failed")
                settleAIProviderConsent(accountID: accountID)
                return false
            }
        }
        guard case let .signedIn(now) = stage, now.matrixUserID == accountID,
              context?.runtime === current.runtime, liveMatrix === matrix else { return false }
        let resolution = AIProviderConsentSync.resolve(local: aiConsentStore.record(accountID: accountID),
                                                       remote: remote)
        if let adopt = resolution.adopt {
            let changed = aiConsentStore.choice(accountID: accountID) != adopt.choice
            aiConsentStore.store(adopt, accountID: accountID)
            aiConsentRevision &+= 1
            captureSession?.delivery.invalidatePreflightCache()
            LiveFlowLog.session(.aiProviderConsent, outcome: "account_adopted")
            if changed { aiConsentInputsChanged(answerChanged: true) }
        }
        settleAIProviderConsent(accountID: accountID)
        if proven {
            matrix.lifecycle?.consentAnswerRead(
                allowed: AIProviderConsentPolicy.allowsAssistantContent(aiConsentStore.choice(accountID: accountID)))
        }
        if let upload = resolution.upload {
            do {
                try await current.runtime.client.setAccountData(eventType: AIProviderConsentRecord.accountDataType,
                                                                content: upload.accountDataJSON)
            } catch {
                LiveFlowLog.session(.aiProviderConsent, outcome: "account_write_failed")
            }
        }
        return proven
    }

    /// The account's copy could not be read in time: the device cache
    /// decides, so the question is never held back for good.
    func settleAIProviderConsent() {
        guard case let .signedIn(account) = stage else { return }
        settleAIProviderConsent(accountID: account.matrixUserID)
    }

    private func settleAIProviderConsent(accountID: String) {
        guard aiConsentSettledAccount != accountID else { return }
        aiConsentSettledAccount = accountID
    }

    /// Finalize (b), R19 consent round 2 (F4): whether this room's composer
    /// shows the consent card, and whether Share or Forward leaves it out.
    /// Only on POSITIVE identification by the shared rule
    /// (`AIProviderConsentPolicy.gatesRoom`): the person's assistant chat, a
    /// Chief of Staff room, a company thread bound to its agent, or a room
    /// with one of the account's agents or a company agent among its known
    /// members. A room whose members or agent roster are still loading is
    /// never gated here (a people chat never shows the AI question); its
    /// sends, Shares and Forwards meet the dispatch fence instead
    /// (`aiConsentDispatch`), which waits for the members and holds.
    ///
    /// `focusedContext` is a focused thread store's own context: a Team Space
    /// thread carries its company-agent binding there, not in the room's.
    func aiConsentGatesRoom(roomID: String, focusedContext: RoomContext? = nil) -> Bool {
        let choice = aiProviderConsent
        guard case let .signedIn(account) = stage,
              !AIProviderConsentPolicy.allowsAssistantContent(choice) else { return false }
        let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID })
        let present = room.map { Set($0.memberUserIDs).union($0.memberProfiles.map(\.userID)) } ?? []
        if let focusedContext,
           AIProviderConsentPolicy.gatesRoom(focusedContext, membership: .known(present),
                                             companyAgentUserIDs: companyAgentUserIDs, choice: choice) {
            return true
        }
        guard let room,
              let info = conversationInfo(roomID: roomID, title: room.displayName, ownUserID: account.matrixUserID)
        else {
            // Before the room row exists only an open assistant chat is known.
            return conversation?.roomID == roomID && conversation?.kind == .assistant
        }
        return AIProviderConsentPolicy.gatesRoom(info.context, membership: .known(present),
                                                 companyAgentUserIDs: companyAgentUserIDs, choice: choice)
    }

    /// How long the dispatch fence waits for the SDK's member read of a room
    /// whose member list is not complete yet (F4).
    static let aiConsentMemberReadTimeout: Duration = .seconds(3)

    /// The contexts the fence judges a room by: the sending store's own (a
    /// focused thread's binding) and the room's.
    private func aiConsentContexts(roomID: String, context: RoomContext?) -> [RoomContext] {
        var contexts: [RoomContext] = context.map { [$0] } ?? []
        if case let .signedIn(account) = stage,
           let row = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
           let info = conversationInfo(roomID: roomID, title: row.displayName, ownUserID: account.matrixUserID) {
            contexts.append(info.context)
        }
        return contexts
    }

    /// Whether an assistant reads this room, from what is already on the
    /// phone (the room row; no SDK read). The `/agents` roster still loading
    /// is `unknown`, never "no assistant".
    private func aiConsentReach(roomID: String, contexts: [RoomContext],
                                membership: AIProviderConsentMembership? = nil) -> AIProviderConsentReach {
        let row = liveMatrix?.rooms.first(where: { $0.roomID == roomID })
        let present = row.map { Set($0.memberUserIDs).union($0.memberProfiles.map(\.userID)) } ?? []
        let known: AIProviderConsentMembership = membership
            ?? (row?.membersConfirmed == true ? .known(present) : .unknown)
        return AIProviderConsentPolicy.reach(contexts, membership: known, presentUserIDs: present,
                                             agentRosterKnown: agentsRead.value != nil,
                                             companyAgentUserIDs: companyAgentUserIDs)
    }

    /// R19 consent round 2, the dispatch fence: a chat send, an edit, a
    /// failed send's retry, a token-parked retry, a queue wake, a Share
    /// delivery and a Forward each ask here right before the SDK gets the
    /// message. A room proven free of assistants always passes, without a
    /// consent read. A room whose members are not complete first waits
    /// briefly for the SDK's member read (`provenMemberUserIDs`); still
    /// unknown (or the agent roster still loading), the item is held, never
    /// bounced. An assistant room needs Allow confirmed by a read of the
    /// account's server copy made now (`aiConsentFreshAnswer`); otherwise the
    /// item goes back to the composer whole. `context` is the sending
    /// store's own; nil derives the room's.
    func aiConsentDispatch(roomID: String, context: RoomContext? = nil) async -> AIProviderConsentDispatch {
        guard case let .signedIn(account) = stage, !signOutInProgress else { return .restore }
        var reach = aiConsentReach(roomID: roomID, contexts: aiConsentContexts(roomID: roomID, context: context))
        if reach == .unknown {
            let membership = await aiConsentProvenMembership(roomID: roomID)
            guard case let .signedIn(now) = stage, now.matrixUserID == account.matrixUserID, !signOutInProgress
            else { return .restore }
            reach = aiConsentReach(roomID: roomID, contexts: aiConsentContexts(roomID: roomID, context: context),
                                   membership: membership)
        }
        if reach == .none { return .admit }
        let answer = await aiConsentFreshAnswer()
        guard case let .signedIn(now) = stage, now.matrixUserID == account.matrixUserID, !signOutInProgress
        else { return .restore }
        let decision = AIProviderConsentPolicy.dispatch(reach: reach, freshAnswer: answer)
        switch decision {
        case .admit: break
        case .restore: LiveFlowLog.session(.aiProviderConsent, outcome: "dispatch_held")
        case .hold: LiveFlowLog.session(.aiProviderConsent, outcome: "dispatch_unresolved")
        }
        return decision
    }

    /// Share delivery and Forward: only an admitted room receives. A held
    /// Share waits in its queue and is retried; a Forward reports failure.
    func aiConsentAdmitsDispatch(roomID: String, context: RoomContext? = nil) async -> Bool {
        await aiConsentDispatch(roomID: roomID, context: context) == .admit
    }

    /// The SDK's complete member list, waiting at most
    /// `aiConsentMemberReadTimeout`; `unknown` when it is not complete.
    private func aiConsentProvenMembership(roomID: String) async -> AIProviderConsentMembership {
        guard let session = liveMatrix, let room = try? session.room(id: roomID) else { return .unknown }
        // The SDK read may not observe cancellation, so the first of the read
        // and the deadline answers (both on the main actor: no race).
        let read = AIConsentMemberRead()
        Task { @MainActor in
            let members = try? await session.provenMemberUserIDs(of: room)
            read.finish(members)
        }
        Task { @MainActor in
            try? await Task.sleep(for: Self.aiConsentMemberReadTimeout)
            read.finish(nil)
        }
        let members = await read.value()
        guard let members else { return .unknown }
        return .known(members)
    }

    /// Wires a chat store into the dispatch fence and the held-send retry.
    func registerAIConsentFence(_ store: LiveConversationStore, roomID: String) {
        store.allowsOrdinarySend = { [weak self, weak store] in
            guard let self, let store, !self.signOutInProgress else { return false }
            guard store.admitsWorkConsent else { return true }
            return self.context?.runtime.ticket.session.userID == store.ownUserID
                && !self.chatMemoryStore.requiresProtectedSendAuthorization(roomID: roomID)
        }
        store.aiConsentDispatch = { [weak self] context in
            await self?.aiConsentDispatch(roomID: roomID, context: context) ?? .restore
        }
        aiConsentStores.add(store)
    }

    /// F2/F4: the answer, a member list or the agent roster changed. Open
    /// chats ask the fence again about held sends, and the session's send
    /// queues are re-evaluated (rooms now admitted wake; rooms now reaching
    /// an assistant without Allow sleep). Coalesced to one pass per turn of
    /// the main actor.
    func aiConsentInputsChanged(answerChanged: Bool = false) {
        if answerChanged {
            if !AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) {
                retireWorkModelPickers()
                modelBootstrapStore.revokeWorkAccess()
                assistantProjections.revokeWorkAccess()
            } else {
                modelBootstrapStore.invalidateAccount()
                wakeCaptureWork()
            }
            captureStateRevision &+= 1
            liveMatrix?.lifecycle?.reevaluateSendQueues(answerChanged: true)
        }
        guard aiConsentInputsTask == nil else { return }
        aiConsentInputsTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.aiConsentInputsTask = nil
            for store in self.aiConsentStores.allObjects { store.retryHeldDispatch() }
            self.liveMatrix?.lifecycle?.reevaluateSendQueues(answerChanged: false)
        }
    }

    /// F2: which send queues a session start, foreground return, sync
    /// recovery or consent change may wake. Every room on an Allow confirmed
    /// by a server read made now (`readsServer`; a later successful read
    /// reports through `SessionLifecycle.consentAnswerRead`); otherwise only
    /// rooms proven to reach no assistant (complete members and agent
    /// roster). The rest stay asleep until `aiConsentInputsChanged`
    /// re-evaluates. Sign-in is never held:
    /// this runs inside the session's own lifecycle, after it started.
    func aiConsentSendQueueScope(readsServer: Bool) async -> SendQueueWakeScope {
        guard case .signedIn = stage, !signOutInProgress, let session = liveMatrix else { return .rooms([]) }
        var answer = AIProviderConsentFreshAnswer.notAsked
        if readsServer { answer = await aiConsentFreshAnswer() }
        if answer == .allowed { return .all }
        guard liveMatrix === session else { return .rooms([]) }
        let admitted = session.rooms.compactMap { row -> String? in
            let reach = aiConsentReach(roomID: row.roomID, contexts: aiConsentContexts(roomID: row.roomID,
                                                                                       context: nil))
            return AIProviderConsentPolicy.wakesSendQueue(reach: reach, freshAnswer: answer) ? row.roomID : nil
        }
        return .rooms(Set(admitted))
    }

    /// The rooms among `roomIDs` that wait for Allow (Share and Forward):
    /// positively identified assistant rooms only (F4).
    func aiConsentGatedRoomIDs(_ roomIDs: [String]) -> Set<String> {
        guard !AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else { return [] }
        return Set(roomIDs.filter { aiConsentGatesRoom(roomID: $0) })
    }

    /// Company agents the account can see: the Chief of Staff bindings.
    private var companyAgentUserIDs: Set<String> {
        Set(companyWorkspace.privateCosStates.values.compactMap { $0.view.binding?.agentUserId })
    }

    /// The Store shelf and wallet, for `StoreTabHost` and `AccountSheetHost`,
    /// over `cachedProductRooms()`.
    func storePresentation(rooms: [LiveProductRoom]) -> LiveProductStoreRead {
        let openableRooms = Set(rooms.lazy.filter {
            $0.canOpen && !$0.isInvitation && !$0.id.hasPrefix("app:")
        }.map(\.id))
        let items = (storeCatalogRead.value?.items ?? [])
            .filter(\.isVisibleInStore)
            .sorted { left, right in
                left.sortOrder == right.sortOrder
                    ? left.itemID < right.itemID
                    : left.sortOrder < right.sortOrder
            }
            .map { item in
                let kind: LiveProductStoreItemKind = switch item.kind {
                case .agent: .agent
                case .skill: .skill
                case .pet: .pet
                }
                return LiveProductStoreItem(
                    id: item.itemID,
                    kind: kind,
                    title: item.title.localized(locale: Self.currentLocale, fallback: item.itemID),
                    summary: item.summary.localized(locale: Self.currentLocale),
                    glyph: item.glyph,
                    featured: item.featured,
                    price: item.offer.map {
                        MicroProtonFormat.string($0.priceMicroProtons,
                                                 locale: Locale.current.identifier)
                    },
                    accent: Self.catalogAccent(item.accent),
                    art: Self.installedStoreArt[item.itemID],
                    detailDescription: item.description.localized(locale: Self.currentLocale),
                    tryPrompt: item.tryPrompt.localized(locale: Self.currentLocale),
                    offer: item.offer, ownership: item.ownership, deliverable: item.deliverable,
                    needs: item.needs, install: item.install
                )
            }
        let catalogApps = appsRead.value?.apps ?? []
        let listedApps = Self.storeListedApps(catalogApps)
        let choices = LiveRosterRows.botChatChoices(for: listedApps, rooms: liveMatrix?.rooms ?? [],
                                                   invites: liveMatrix?.invites ?? [], pointers: appBotPointers,
                                                   catalogBotUserIDs: LiveRosterRows.catalogBotUserIDs(catalogApps))
        let apps = listedApps
            .map { app in
                let choice = choices[app.appID]
                let roomID = choice.flatMap {
                    $0.action == .open && openableRooms.contains($0.roomID) ? $0.roomID : nil
                }
                let verification: LiveProductAppVerification? = switch app.verification {
                case .official?: .official
                case .verified?: .verified
                case nil: nil
                }
                let canStartChat = AppStartPolicy.canStartChat(app,
                                                               copyTerms: appCopyTermsState(for: app.app))
                    && roomID == nil
                return LiveProductStoreApp(
                    id: app.appID.rawValue,
                    title: app.name.localized(locale: Self.currentLocale, fallback: app.app),
                    subtitle: app.subtitle?.localized(locale: Self.currentLocale),
                    avatarCandidates: app.displayAvatarCandidates.map {
                        LiveProductRemoteArt(url: $0.url, sha256: $0.sha256)
                    },
                    accent: Self.catalogAccent(app.accent),
                    isAvailable: app.availability == .available,
                    isVerified: app.verification != nil,
                    verification: verification,
                    roomID: roomID,
                    canStartChat: canStartChat,
                    slug: app.app,
                    isInChats: app.link.state == .linked,
                    isRosterDefault: app.rosterDefault,
                    shortcut: appShortcuts[app.appID] ?? .unknown
                )
            }
        let isWalletLoading = walletRead.condition == .loading && walletRead.value == nil
        if storeCatalogRead.condition == .loading && storeCatalogRead.value == nil {
            return LiveProductStoreRead(availability: .loading,
                                        walletMicroProtons: walletRead.value?.displayMicroProtons,
                                        isWalletLoading: isWalletLoading)
        }
        if walletRead.value != nil || appsRead.value != nil || storeCatalogRead.value != nil {
            let anyOffline = walletRead.condition == .offline || appsRead.condition == .offline
                || storeCatalogRead.condition == .offline
            let anyUnavailable = walletRead.condition == .unavailable || walletRead.condition == .failed
                || appsRead.condition == .unavailable || appsRead.condition == .failed
                || storeCatalogRead.condition == .unavailable || storeCatalogRead.condition == .failed
            let staleAvailability: LiveProductAvailability?
            if anyOffline {
                staleAvailability = .offline
            } else if anyUnavailable {
                staleAvailability = .unavailable
            } else {
                staleAvailability = nil
            }
            return LiveProductStoreRead(
                availability: .ready,
                walletMicroProtons: walletRead.value?.displayMicroProtons,
                items: items,
                apps: apps,
                staleAvailability: staleAvailability,
                isWalletLoading: isWalletLoading
            )
        }
        if walletRead.condition == .loading || appsRead.condition == .loading
            || storeCatalogRead.condition == .loading {
            return LiveProductStoreRead(availability: .loading, isWalletLoading: isWalletLoading)
        }
        if walletRead.condition == .offline || appsRead.condition == .offline
            || storeCatalogRead.condition == .offline {
            return LiveProductStoreRead(availability: .offline)
        }
        return LiveProductStoreRead(availability: .unavailable)
    }

    func availability<Value>(for condition: NativeRead<Value>.Condition) -> LiveProductAvailability {
        switch condition {
        case .loading: .loading
        case .fresh: .ready
        case .offline: .offline
        case .failed, .unavailable: .unavailable
        }
    }

    static var currentLocale: String {
        let identifier = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        return identifier.split(separator: "-", maxSplits: 1).first.map(String.init) ?? identifier
    }

    static func catalogAccent(_ hex: String?) -> Color? {
        guard let hex = AppBrand.resolve(accentHex: hex).avatarRingHex,
              let value = UInt64(hex.dropFirst(), radix: 16) else { return nil }
        return Color(.sRGB,
                     red: Double((value >> 16) & 0xff) / 255,
                     green: Double((value >> 8) & 0xff) / 255,
                     blue: Double(value & 0xff) / 255,
                     opacity: 1)
    }
}

/// The listing hires still unfinished, per account and listing: the request
/// UUID, the name it was sent under, whether its price was confirmed, and,
/// once the POST succeeded, the assistant it made. A hire resumes under
/// exactly these, so it is never made twice.
///
/// It follows the Store journal (`StoreFileJournal`,
/// `Sources/AtumNativeAPI/StoreAcquisition.swift`): one atomic, protected
/// file per account, named by the full SHA-256 of its Matrix ID (never the
/// 32-bit log fingerprint), so two accounts can't share a ledger. A missing
/// file is empty; an unreadable one throws, and the caller then mints and
/// sends nothing. Every write throws on failure. Sign-out never deletes it.
struct LiveListingHireStore {
    struct Pending: Codable, Equatable, Sendable {
        let requestID: String
        var name: String
        var hireConfirmed: Bool
        /// The platform refused `name`: the next try sends this request
        /// under the name it is picked with then.
        var nameRefused: Bool = false
        /// Set once the POST succeeded: the hire is made, and only waits for
        /// Home to open its chat.
        var assistantID: String? = nil
    }

    let file: URL

    init(matrixUserID: String, directory: URL = Self.defaultDirectory) {
        file = directory.appendingPathComponent(Self.fileName(matrixUserID: matrixUserID))
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ListingHires", isDirectory: true)
    }

    static func fileName(matrixUserID: String) -> String {
        SHA256.hash(data: Data(matrixUserID.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    func all() throws -> [String: Pending] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data = try Data(contentsOf: file)
        guard data.count <= 262_144 else { throw ContractViolation.invalidValue }
        let value = try JSONDecoder().decode([String: Pending].self, from: data)
        guard value.count <= 64 else { throw ContractViolation.invalidValue }
        return value
    }

    func write(_ value: [String: Pending]) throws {
        guard value.count <= 64 else { throw ContractViolation.invalidValue }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    func pending(_ listingID: String) throws -> Pending? { try all()[listingID] }

    func save(_ pending: Pending, for listingID: String) throws {
        var value = try all()
        value[listingID] = pending
        try write(value)
    }

    /// Clears only the request it observed, as the lifecycle store does.
    func clear(_ listingID: String, requestID: String) throws {
        var value = try all()
        guard value[listingID]?.requestID == requestID else { return }
        value[listingID] = nil
        try write(value)
    }
}

extension OpenAgentHireRefusal {
    /// A closed code for `LiveFlowLog`.
    var logCode: String {
        switch self {
        case .hireRequired: "hire_required"
        case .short: "short"
        case .name: "name"
        case .limit: "limit"
        case .account: "account"
        case .retry: "retry"
        }
    }
}

/// One opaque lifecycle UUID per account. Names, instructions, room IDs and
/// provider state remain authoritative on the platform and never enter
/// defaults. The key is derived from the owner's Matrix ID, so two accounts on
/// the same phone can never resume each other's setup.
struct LiveAssistantLifecycleStore {
    let key: String
    let defaults: UserDefaults

    init(matrixUserID: String, defaults: UserDefaults = .standard) {
        key = "atum.live.assistantLifecycle.v1." + LiveFlowLog.fingerprint(matrixUserID)
        self.defaults = defaults
    }

    func pending() -> NativeID? {
        defaults.string(forKey: key).flatMap { try? NativeID($0) }
    }

    func save(_ requestID: NativeID) {
        defaults.set(requestID.rawValue, forKey: key)
    }

    /// A completion may clear only the exact operation it observed. Together
    /// with the live generation fence this prevents an old A session from
    /// erasing a newer request after an A→B→A account sequence.
    func clear(_ requestID: NativeID) {
        guard pending() == requestID else { return }
        defaults.removeObject(forKey: key)
    }
}

/// F4: the first of the SDK member read and its deadline answers.
private final class AIConsentMemberRead: @unchecked Sendable {
    private let lock = NSLock()
    /// Outer nil: no answer yet.
    var result: Set<String>??
    private var waiter: CheckedContinuation<Set<String>?, Never>?

    func finish(_ members: Set<String>?) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = .some(members)
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(returning: members)
    }

    func value() async -> Set<String>? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
                return
            }
            waiter = continuation
            lock.unlock()
        }
    }
}
