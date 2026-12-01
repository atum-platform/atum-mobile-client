import AtumNativeAPI
import Foundation
import Observation

// Team Space wave 1 (phone): the channel-admission state the Workplace list and
// a channel's chrome read, and every channel command they send. It holds no
// authority: each value is the platform's last answer (wire 1.4/1.6), each
// command is decided on a fresh read (`CompanyChannelCommandRunner`), and a
// lost answer replays under the same request id. Server calls go only through
// `CompanyChannelAdmissionAPI` (`NativeDomainClient+ChannelAdmission.swift`).
//
// Behaviour follows Mattermost mobile: browse and join a public channel and
// land in it (`app/screens/browse_channels`), create public or private
// (`app/screens/create_or_edit_channel`), members and remove
// (`app/screens/manage_channel_members`), leave / archive / restore and edit
// (`app/screens/channel_info`). A removed member's channel leaves the sidebar
// and its open screen closes on the next authoritative read.

/// What one channel action came to, for the screen's one status line.
enum TeamSpaceChannelResult: Equatable {
    /// Done. `roomID` is the channel's room once this phone has joined it and the
    /// current admitted directory carries it (open it); nil when there is nothing
    /// to open (left, archived, edited).
    case done(roomID: String?)
    /// Admitted, but the room is still being prepared or joined after the bounded
    /// wait: nothing opens; the channel list shows it once the directory has it.
    case preparing
    /// The platform refused (its typed reason, when it named one).
    case refused(CompanyAPIError)
    /// Nothing was sent, or the answer was lost: the same press may be tried
    /// again (a lost answer replays the same request with the same input).
    case unavailable

    var isStale: Bool {
        if case let .refused(.refused(.conflict, reason, _)) = self { return reason == "admission_generation_conflict" }
        return false
    }
}

/// The channel's member list as this viewer may read it.
enum TeamSpaceChannelMembersRead: Equatable {
    case loaded(CompanyChannelMembers)
    /// The platform refused the list (the viewer is no longer in the channel).
    case hidden
    case failed
}

/// How current this phone's admitted directory for one company is.
enum TeamSpaceChannelAuthority: Equatable {
    /// The last read succeeded and was the newest answer.
    case current
    /// The last read failed for a reason that may pass (offline, 503, a lost
    /// answer): the committed directory stays, and sensitive content is withheld
    /// (search targets, rich push) until a read succeeds.
    case uncertain
    /// The platform definitively refused the directory: no channel is admitted.
    case denied
}

@MainActor
@Observable
final class TeamSpaceChannelStore {
    /// Each company's admitted directory (wire 1.4): the only channels shown while channel admission is on.
    private(set) var directories = [String: CompanyAdmittedChannelDirectory]()
    private(set) var authority = [String: TeamSpaceChannelAuthority]()
    /// When each company's directory was last read successfully (the push authority stamp).
    private(set) var verifiedAt = [String: Date]()
    private(set) var browses = [String: CompanyPublicChannelBrowse]()
    private(set) var browseFailed = Set<String>()
    /// Companies whose install advertised visibility conversion on a `GET H`.
    private(set) var visibilityConversion = Set<String>()
    private(set) var revision: UInt64 = 0

    /// Set by the company model.
    @ObservationIgnored var clientProvider: () -> CompanyChannelAdmissionAPI? = { nil }
    @ObservationIgnored var profile: () -> CompanyTeamSpaceProfile = { .legacy }
    /// The viewer's own member ref and whether they are a company admin, from the company snapshot.
    @ObservationIgnored var viewer: (_ companyID: String) -> (ref: String?, isAdmin: Bool) = { _ in (nil, false) }
    /// A fresh admitted directory for a company: the model replaces the company's
    /// room claims with it and closes any room whose admission ended.
    @ObservationIgnored var applyDirectory: (_ companyID: String, _ directory: CompanyAdmittedChannelDirectory) -> Void
        = { _, _ in }
    /// Matrix presence of a room, and the join of a room the platform invited this phone to.
    @ObservationIgnored var presence: (String) -> CompanyRoomPresence = { _ in .unknown }
    @ObservationIgnored var join: (String) async -> Bool = { _ in false }
    /// After a command changed the company's channels: the model reads the company again.
    @ObservationIgnored var afterChange: (String) async -> Void = { _ in }
    @ObservationIgnored var newRequestID: () -> NativeID = {
        // A v4 UUID lowercased is always a valid NativeID.
        (try? NativeID(UUID().uuidString.lowercased()))!
    }
    /// The platform id of a company (the debug scripted host maps its short ids here).
    @ObservationIgnored var nativeID: (String) -> NativeID? = { try? NativeID($0) }
    @ObservationIgnored var sleep: (Int) async throws -> Void = { milliseconds in
        try await Task.sleep(for: .milliseconds(milliseconds))
    }
    @ObservationIgnored var now: () -> Date = { Date() }

    /// Commands whose answer was lost, by company, channel and operation, so
    /// the same press replays the same request instead of a second command.
    @ObservationIgnored private var replays = [String: (requestID: NativeID, command: CompanyChannelCommand)]()
    /// A create whose answer was lost, by company: replayed under its request id
    /// only with exactly the same input (route, headers and body); any change is a
    /// new request id.
    @ObservationIgnored private var pendingCreates = [String: (requestID: NativeID, command: CompanyChannelCommand)]()
    /// Email invitations whose answer was lost, by company and address.
    @ObservationIgnored private var emailRequests = [String: NativeID]()
    /// Bumped on every account scope; an answer from an older scope is dropped.
    @ObservationIgnored private var epoch: UInt64 = 0
    /// Directory reads in issue order: an older answer never replaces a newer one.
    @ObservationIgnored private var readCounter: UInt64 = 0
    @ObservationIgnored private var appliedRead = [String: UInt64]()

    var isOn: Bool { profile().channels }

    // MARK: Reads

    func directory(companyID: String) -> CompanyAdmittedChannelDirectory? {
        isOn ? directories[companyID] : nil
    }

    /// Whether the company's directory is the current truth (not withheld).
    func isVerified(companyID: String) -> Bool { isOn && authority[companyID] == .current }

    /// Whether the platform has answered for the company's channels: a current
    /// directory, or a definitive refusal (no channel admitted). Room
    /// classification may settle on either; only a transient failure, or no
    /// answer yet, keeps it incomplete.
    func isSettled(companyID: String) -> Bool {
        guard isOn, let state = authority[companyID] else { return false }
        return state == .current || state == .denied
    }

    /// The admitted channel a Matrix room belongs to, with its company.
    func snapshot(roomID: String) -> (companyID: String, snapshot: CompanyAdmittedChannelSnapshot)? {
        guard isOn else { return nil }
        for (companyID, directory) in directories {
            if let snapshot = directory.channels.first(where: {
                $0.readyRoomID == roomID && $0.selfAdmission.state == .active
            }) {
                return (companyID, snapshot)
            }
        }
        return nil
    }

    func snapshot(companyID: String, channelID: String) -> CompanyAdmittedChannelSnapshot? {
        directory(companyID: companyID)?.channels.first { $0.channel.id.rawValue == channelID }
    }

    func abilities(companyID: String, snapshot: CompanyAdmittedChannelSnapshot) -> CompanyChannelAbilities {
        let viewer = viewer(companyID)
        return .resolve(profile: profile(), viewerIsAdmin: viewer.isAdmin, viewerRef: viewer.ref,
                        snapshot: snapshot, visibilityConversion: visibilityConversion.contains(companyID))
    }

    func viewerRef(companyID: String) -> String? { viewer(companyID).ref }

    /// Reads the company's admitted directory. On a reconnect this is what takes
    /// a removed device out of a channel. Reads are applied in issue order, so a
    /// slow older success never restores what a newer answer removed. A
    /// definitive refusal admits nothing; a transient failure keeps the committed
    /// directory and marks it uncertain. True only when this read became current.
    @discardableResult
    func refresh(companyID: String) async -> Bool {
        guard isOn, let client = clientProvider(), let id = nativeID(companyID) else { return false }
        let epoch = epoch
        readCounter &+= 1
        let ticket = readCounter
        do {
            let directory = try await client.companyAdmittedChannels(companyID: id)
            guard epoch == self.epoch, clientProvider() === client,
                  ticket > appliedRead[companyID, default: 0] else { return false }
            appliedRead[companyID] = ticket
            commit(directory, companyID: companyID, authority: .current)
            verifiedAt[companyID] = now()
            return true
        } catch {
            guard epoch == self.epoch, clientProvider() === client,
                  ticket > appliedRead[companyID, default: 0] else { return false }
            if Self.endsAuthority(error) {
                appliedRead[companyID] = ticket
                verifiedAt.removeValue(forKey: companyID)
                commit(.empty, companyID: companyID, authority: .denied)
            } else if authority[companyID] != .denied {
                authority[companyID] = .uncertain
                revision &+= 1
            }
            return false
        }
    }

    /// A refusal that ends channel authority: denied, missing, a sign-in refusal
    /// that survived the refresh, or an answer that is not the closed shape.
    static func endsAuthority(_ error: Error) -> Bool {
        guard let error = error as? CompanyAPIError else { return false }
        switch error {
        case .invalid: return true
        case let .refused(refusal, _, _): return [.denied, .missing, .authentication].contains(refusal)
        case .unavailable, .transport: return false
        }
    }

    private func commit(_ directory: CompanyAdmittedChannelDirectory, companyID: String,
                        authority state: TeamSpaceChannelAuthority) {
        directories[companyID] = directory
        authority[companyID] = state
        revision &+= 1
        applyDirectory(companyID, directory)
    }

    func loadBrowse(companyID: String) async {
        guard isOn, let client = clientProvider(), let id = nativeID(companyID) else { return }
        let epoch = epoch
        do {
            let browse = try await client.companyPublicChannels(companyID: id)
            guard epoch == self.epoch else { return }
            browses[companyID] = browse
            browseFailed.remove(companyID)
        } catch {
            guard epoch == self.epoch else { return }
            browseFailed.insert(companyID)
        }
    }

    /// One channel's current snapshot (`GET H`), which also says whether the
    /// install converts visibility. Channel info reads it when it opens.
    @discardableResult
    func loadChannel(companyID: String, channelID: String) async -> CompanyAdmittedChannelSnapshot? {
        guard isOn, let client = clientProvider(), let company = nativeID(companyID),
              let channel = try? NativeID(channelID) else { return nil }
        let epoch = epoch
        guard let fresh = try? await client.companyAdmittedChannel(companyID: company, channelID: channel),
              epoch == self.epoch else { return nil }
        note(fresh, companyID: companyID)
        return fresh
    }

    private func note(_ fresh: CompanyAdmittedChannelSnapshot, companyID: String) {
        let advertised = fresh.publishExposesPriorHistory
        if advertised != visibilityConversion.contains(companyID) {
            if advertised { visibilityConversion.insert(companyID) } else { visibilityConversion.remove(companyID) }
            revision &+= 1
        }
    }

    func members(companyID: String, channelID: String) async -> TeamSpaceChannelMembersRead {
        guard let snapshot = snapshot(companyID: companyID, channelID: channelID) else { return .failed }
        guard abilities(companyID: companyID, snapshot: snapshot).seeMembers else { return .hidden }
        guard let client = clientProvider(), let company = nativeID(companyID),
              let channel = try? NativeID(channelID) else { return .failed }
        do {
            return .loaded(try await client.companyChannelMembers(companyID: company, channelID: channel))
        } catch let error as CompanyAPIError {
            if case let .refused(refusal, _, _) = error, refusal == .denied || refusal == .missing { return .hidden }
            return .failed
        } catch {
            return .failed
        }
    }

    // MARK: Commands

    /// Join a public channel from Browse, then land in it (Mattermost: tapping a
    /// channel in Browse joins and switches to it). An already-joined channel just
    /// opens, after the platform confirms the admission and room again. A stale
    /// generation reloads Browse, so the next tap decides on the new one.
    func join(companyID: String, channel: CompanyPublicChannel) async -> TeamSpaceChannelResult {
        if channel.joined, snapshot(companyID: companyID, channelID: channel.id.rawValue) != nil {
            return await land(companyID: companyID, channelID: channel.id.rawValue)
        }
        let outcome = await command(companyID: companyID, channelID: channel.id.rawValue, operation: "join") { fresh in
            fresh.selfAdmission.state == .active ? nil : .join(channelGeneration: fresh.channel.channelGeneration)
        } fallbackBuild: {
            // Not admitted yet: the fresh read refuses, so decide on the browse's own generation.
            .join(channelGeneration: channel.channelGeneration)
        }
        switch outcome {
        case .done:
            await afterChange(companyID)
            return await land(companyID: companyID, channelID: channel.id.rawValue)
        case .notStartedButAdmitted:
            return await land(companyID: companyID, channelID: channel.id.rawValue)
        case let .failed(result):
            if result.isStale { await loadBrowse(companyID: companyID) }
            return result
        }
    }

    func leave(companyID: String, channelID: String) async -> TeamSpaceChannelResult {
        await simple(companyID: companyID, channelID: channelID, operation: "leave") { fresh in
            .leave(channelGeneration: fresh.channel.channelGeneration,
                   admissionGeneration: fresh.selfAdmission.admissionGeneration)
        }
    }

    func archive(companyID: String, channelID: String) async -> TeamSpaceChannelResult {
        await simple(companyID: companyID, channelID: channelID, operation: "archive") { fresh in
            .archive(channelGeneration: fresh.channel.channelGeneration)
        }
    }

    func restore(companyID: String, channelID: String) async -> TeamSpaceChannelResult {
        await simple(companyID: companyID, channelID: channelID, operation: "restore") { fresh in
            .restore(channelGeneration: fresh.channel.channelGeneration)
        }
    }

    /// Convert to private or public (team-space-authority v1). Decided on a fresh
    /// read like every command; already that visibility sends nothing. The room,
    /// its history, files and admissions stay.
    func setVisibility(companyID: String, channelID: String,
                       visibility: CompanyChannelVisibility) async -> TeamSpaceChannelResult {
        await simple(companyID: companyID, channelID: channelID, operation: "set_visibility:" + visibility.rawValue) {
            fresh in
            fresh.channel.visibility == visibility
                ? nil : .setVisibility(visibility: visibility, channelGeneration: fresh.channel.channelGeneration)
        }
    }

    /// Rename, purpose and header (Mattermost `edit_channel`). Only the fields
    /// that differ from the fresh read are sent; nothing changed sends nothing.
    func update(companyID: String, channelID: String, name: String, purpose: String,
                header: String) async -> TeamSpaceChannelResult {
        guard let name = CompanyChannelName.normalized(name), let purpose = CompanyChannelText.purpose(purpose),
              let header = CompanyChannelText.topic(header) else {
            return .refused(.refused(.invalid, reason: nil, retryAfter: nil))
        }
        return await simple(companyID: companyID, channelID: channelID, operation: "update_metadata") { fresh in
            let changedName = fresh.channel.displayName == name ? nil : name
            let changedPurpose = fresh.channel.purpose == purpose ? nil : purpose
            let changedHeader = fresh.channel.topic == header ? nil : header
            guard changedName != nil || changedPurpose != nil || changedHeader != nil else { return nil }
            return .updateMetadata(channelGeneration: fresh.channel.channelGeneration, displayName: changedName,
                                   topic: changedHeader, purpose: changedPurpose)
        }
    }

    /// Remove an active member on the channel's generation now and the person's
    /// admission generation from the list. After a stale refusal the caller reads
    /// the roster again before anything else is sent.
    func remove(companyID: String, channelID: String, admission: CompanyChannelAdmission) async
        -> TeamSpaceChannelResult {
        guard admission.state == .active else { return .refused(.refused(.invalid, reason: nil, retryAfter: nil)) }
        return await simple(companyID: companyID, channelID: channelID,
                            operation: "remove:" + admission.memberRef) { fresh in
            .remove(memberRef: admission.memberRef, channelGeneration: fresh.channel.channelGeneration,
                    admissionGeneration: admission.admissionGeneration)
        }
    }

    /// Add a company member now (Mattermost `channel_add_members`): company
    /// channel command 1.1 `add`, public and private alike. An install without the
    /// profile refuses it, and the refusal is shown: the pinned profile forbids
    /// turning an add into an invitation the person would have to accept.
    func add(companyID: String, channelID: String, memberRef: String) async -> TeamSpaceChannelResult {
        await simple(companyID: companyID, channelID: channelID, operation: "add:" + memberRef) { fresh in
            .add(memberRef: memberRef, channelGeneration: fresh.channel.channelGeneration)
        }
    }

    /// Create a public or private channel, with its first people in one atomic
    /// command (profile 1.1), then land in it. A lost answer keeps the exact
    /// command: Retry with the same input replays the same request id; any change
    /// to name, kind, purpose, header or people is a new request. Nothing falls
    /// back to a create without people.
    func create(companyID: String, name typed: String, visibility: CompanyChannelVisibility, purpose: String,
                header: String, people: [String]) async -> TeamSpaceChannelResult {
        guard isOn, let client = clientProvider(), let company = nativeID(companyID),
              let name = CompanyChannelName.normalized(typed), let purpose = CompanyChannelText.purpose(purpose),
              let header = CompanyChannelText.topic(header) else {
            return .refused(.refused(.invalid, reason: nil, retryAfter: nil))
        }
        let refs = Array(Set(people)).sorted()
        let command = CompanyChannelCommand.create(displayName: name, visibility: visibility,
                                                   topic: header.isEmpty ? nil : header,
                                                   purpose: purpose.isEmpty ? nil : purpose,
                                                   initialMemberRefs: refs.isEmpty ? nil : refs)
        let requestID = Self.createRequestID(pending: pendingCreates[companyID], command: command,
                                             newRequestID: newRequestID)
        pendingCreates[companyID] = (requestID, command)
        let epoch = epoch
        let outcome = await CompanyChannelCommandRunner.create(api: client, companyID: company, requestID: requestID,
                                                               command: command)
        guard epoch == self.epoch else { return .unavailable }
        switch outcome {
        case let .done(answer):
            pendingCreates.removeValue(forKey: companyID)
            let channelID = answer.channelID.rawValue
            await refresh(companyID: companyID)
            await afterChange(companyID)
            return await land(companyID: companyID, channelID: channelID)
        case let .refused(refusal, reason):
            pendingCreates.removeValue(forKey: companyID)
            return .refused(.refused(refusal, reason: reason, retryAfter: nil))
        case .notStarted:
            pendingCreates.removeValue(forKey: companyID)
            return .unavailable
        case .uncertain:
            return .unavailable
        }
    }

    /// The request id for a create: the pending one only for an identical command.
    nonisolated static func createRequestID(pending: (requestID: NativeID, command: CompanyChannelCommand)?,
                                            command: CompanyChannelCommand,
                                            newRequestID: () -> NativeID) -> NativeID {
        if let pending, pending.command == command { return pending.requestID }
        return newRequestID()
    }

    /// Invite one email address to the company (wire 1.9). The answer is the same
    /// for an existing account and a new one, so the sheet never says which. A lost
    /// answer replays the same request for the same address.
    func inviteByEmail(companyID: String, email: String, locale: String) async -> CompanyInviteOutcome {
        guard let client = clientProvider(), let company = nativeID(companyID) else { return .unavailable }
        let key = companyID + "\nemail\n" + email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let requestID = emailRequests[key] ?? newRequestID()
        guard let request = CompanyEmailInvitationCreateRequest(requestId: requestID, email: email, locale: locale) else {
            return .refused(.invalid, reason: nil)
        }
        emailRequests[key] = requestID
        let epoch = epoch
        do {
            _ = try await client.createCompanyEmailInvitation(companyID: company, request: request)
            guard epoch == self.epoch else { return .unavailable }
            emailRequests.removeValue(forKey: key)
            await afterChange(companyID)
            return .invited
        } catch let error as CompanyAPIError {
            guard epoch == self.epoch else { return .unavailable }
            switch error {
            case let .refused(refusal, reason, _):
                emailRequests.removeValue(forKey: key)
                return .refused(refusal, reason: reason)
            case .transport, .unavailable, .invalid:
                return .unavailable
            }
        } catch {
            return .unavailable
        }
    }

    func reset() {
        epoch &+= 1
        directories.removeAll()
        authority.removeAll()
        verifiedAt.removeAll()
        appliedRead.removeAll()
        browses.removeAll()
        browseFailed.removeAll()
        visibilityConversion.removeAll()
        replays.removeAll()
        pendingCreates.removeAll()
        emailRequests.removeAll()
        revision &+= 1
    }

    func retain(companies: Set<String>) {
        directories = directories.filter { companies.contains($0.key) }
        authority = authority.filter { companies.contains($0.key) }
        verifiedAt = verifiedAt.filter { companies.contains($0.key) }
        browses = browses.filter { companies.contains($0.key) }
        browseFailed.formIntersection(companies)
        visibilityConversion.formIntersection(companies)
    }

    // MARK: Plumbing

    private enum CommandResult {
        case done
        /// The join's fresh read says the viewer is already in: nothing to send.
        case notStartedButAdmitted
        case failed(TeamSpaceChannelResult)
    }

    /// One command on an existing channel, then the company is read again.
    private func simple(companyID: String, channelID: String, operation: String,
                        build: @escaping (CompanyAdmittedChannelSnapshot) -> CompanyChannelCommand?) async
        -> TeamSpaceChannelResult {
        switch await command(companyID: companyID, channelID: channelID, operation: operation, build: build) {
        case .done, .notStartedButAdmitted:
            await refresh(companyID: companyID)
            await afterChange(companyID)
            return .done(roomID: nil)
        case let .failed(result):
            // Someone changed the channel first: read the directory again before anything else.
            if result.isStale { await refresh(companyID: companyID) }
            return result
        }
    }

    private func command(companyID: String, channelID: String, operation: String,
                         build: @escaping (CompanyAdmittedChannelSnapshot) -> CompanyChannelCommand?,
                         fallbackBuild: (() -> CompanyChannelCommand)? = nil) async -> CommandResult {
        guard isOn, let client = clientProvider(), let company = nativeID(companyID),
              let channel = try? NativeID(channelID) else { return .failed(.unavailable) }
        let key = companyID + "\n" + channelID + "\n" + operation
        let epoch = epoch
        var built: CompanyChannelCommand?
        var outcome = await CompanyChannelCommandRunner.run(api: client, companyID: company, channelID: channel,
                                                            replay: replays[key], newRequestID: newRequestID) { fresh in
            built = build(fresh)
            return built
        }
        guard epoch == self.epoch else { return .failed(.unavailable) }
        if case .notStarted = outcome, replays[key] == nil {
            // The fresh read answered and there was nothing to send (already in, nothing changed).
            if built == nil, let snapshot = try? await client.companyAdmittedChannel(companyID: company,
                                                                                     channelID: channel),
               snapshot.selfAdmission.state == .active {
                note(snapshot, companyID: companyID)
                return .notStartedButAdmitted
            }
            // A public channel the viewer is not in yet cannot be read as admitted: join on the browse's generation.
            if let fallbackBuild {
                let request = newRequestID()
                let command = fallbackBuild()
                replays[key] = (request, command)
                outcome = await CompanyChannelCommandRunner.run(api: client, companyID: company, channelID: channel,
                                                                replay: (request, command),
                                                                newRequestID: newRequestID) { _ in nil }
                guard epoch == self.epoch else { return .failed(.unavailable) }
            }
        }
        switch outcome {
        case .done:
            replays.removeValue(forKey: key)
            return .done
        case let .refused(refusal, reason):
            replays.removeValue(forKey: key)
            return .failed(.refused(.refused(refusal, reason: reason, retryAfter: nil)))
        case let .uncertain(requestID):
            if let command = replays[key]?.command ?? built { replays[key] = (requestID, command) }
            return .failed(.unavailable)
        case .notStarted:
            return .failed(.unavailable)
        }
    }

    /// Waits, bounded, until the platform still admits this person, the
    /// channel's room is ready, the current admitted directory carries that room
    /// (so it classifies as this company's channel) and this phone is in it (the
    /// platform's room controller invites; the phone accepts), as the
    /// accepted-invitation convergence does. Every attempt reads the channel
    /// again: a room id from an earlier read is never trusted across a removal.
    private func land(companyID: String, channelID: String) async -> TeamSpaceChannelResult {
        guard let client = clientProvider(), let company = nativeID(companyID),
              let channel = try? NativeID(channelID) else { return .preparing }
        let epoch = epoch
        for attempt in 0..<CompanyConvergence.attempts {
            if Task.isCancelled || epoch != self.epoch { return .preparing }
            do {
                let fresh = try await client.companyAdmittedChannel(companyID: company, channelID: channel)
                guard epoch == self.epoch else { return .preparing }
                note(fresh, companyID: companyID)
                guard fresh.selfAdmission.state == .active else {
                    await refresh(companyID: companyID)
                    return .refused(.refused(.missing, reason: "channel_unavailable", retryAfter: nil))
                }
                if let room = fresh.readyRoomID {
                    if snapshot(roomID: room)?.companyID != companyID { await refresh(companyID: companyID) }
                    if snapshot(roomID: room)?.companyID == companyID {
                        switch presence(room) {
                        case .joined: return .done(roomID: room)
                        case .invited: if await join(room), epoch == self.epoch { return .done(roomID: room) }
                        case .absent, .unknown: break
                        }
                    }
                }
            } catch {
                guard epoch == self.epoch else { return .preparing }
                if Self.endsAuthority(error) {
                    await refresh(companyID: companyID)
                    return .refused(error as? CompanyAPIError ?? .invalid)
                }
            }
            if attempt + 1 < CompanyConvergence.attempts {
                do { try await sleep(CompanyConvergence.delayMilliseconds) } catch { return .preparing }
            }
        }
        await refresh(companyID: companyID)
        return .preparing
    }
}
