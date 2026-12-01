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
    /// Done. `roomID` is the channel's room once this phone has joined it
    /// (open it); nil when there is nothing to open (left, archived, edited).
    case done(roomID: String?)
    /// The platform refused (its typed reason, when it named one).
    case refused(CompanyAPIError)
    /// Nothing was sent, or the answer was lost: the same press may be tried
    /// again (a lost answer replays the same request).
    case unavailable
}

/// The channel's member list as this viewer may read it.
enum TeamSpaceChannelMembersRead: Equatable {
    case loaded(CompanyChannelMembers)
    /// Only the channel's creator and company admins read the list; others see the count.
    case hidden
    case failed
}

@MainActor
@Observable
final class TeamSpaceChannelStore {
    /// Each company's admitted directory (wire 1.4): the only channels shown while channel admission is on.
    private(set) var directories = [String: CompanyAdmittedChannelDirectory]()
    private(set) var browses = [String: CompanyPublicChannelBrowse]()
    private(set) var browseFailed = Set<String>()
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

    /// Commands whose answer was lost, by company, channel and operation, so
    /// the same press replays the same request instead of a second command.
    @ObservationIgnored private var replays = [String: (requestID: NativeID, command: CompanyChannelCommand)]()
    /// Email invitations whose answer was lost, by company and address.
    @ObservationIgnored private var emailRequests = [String: NativeID]()
    /// Bumped on every account scope; an answer from an older scope is dropped.
    @ObservationIgnored private var epoch: UInt64 = 0

    var isOn: Bool { profile().channels }

    // MARK: Reads

    func directory(companyID: String) -> CompanyAdmittedChannelDirectory? {
        isOn ? directories[companyID] : nil
    }

    /// The admitted channel a Matrix room belongs to, with its company.
    func snapshot(roomID: String) -> (companyID: String, snapshot: CompanyAdmittedChannelSnapshot)? {
        guard isOn else { return nil }
        for (companyID, directory) in directories {
            if let snapshot = directory.channels.first(where: { $0.readyRoomID == roomID }) {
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
                        snapshot: snapshot)
    }

    func viewerRef(companyID: String) -> String? { viewer(companyID).ref }

    /// Reads the company's admitted directory. On a reconnect this is what takes
    /// a removed device out of a channel. False when it could not be read.
    @discardableResult
    func refresh(companyID: String) async -> Bool {
        guard isOn, let client = clientProvider(), let id = nativeID(companyID) else { return false }
        let epoch = epoch
        guard let directory = try? await client.companyAdmittedChannels(companyID: id),
              epoch == self.epoch, clientProvider() === client else { return false }
        directories[companyID] = directory
        revision &+= 1
        applyDirectory(companyID, directory)
        return true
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
    /// channel in Browse joins and switches to it). An already-joined channel just opens.
    func join(companyID: String, channel: CompanyPublicChannel) async -> TeamSpaceChannelResult {
        if channel.joined, let room = snapshot(companyID: companyID, channelID: channel.id.rawValue)?.readyRoomID {
            return await land(companyID: companyID, channelID: channel.id.rawValue, knownRoomID: room)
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
            return await land(companyID: companyID, channelID: channel.id.rawValue, knownRoomID: nil)
        case .notStartedButAdmitted:
            return await land(companyID: companyID, channelID: channel.id.rawValue, knownRoomID: nil)
        case let .failed(result):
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

    /// Remove someone (or withdraw a pending invitation) on the channel's
    /// generation now and the person's admission generation from the list.
    func remove(companyID: String, channelID: String, admission: CompanyChannelAdmission) async
        -> TeamSpaceChannelResult {
        await simple(companyID: companyID, channelID: channelID, operation: "remove:" + admission.memberRef) { fresh in
            .remove(memberRef: admission.memberRef, channelGeneration: fresh.channel.channelGeneration,
                    admissionGeneration: admission.admissionGeneration)
        }
    }

    /// Add a company member (Mattermost adds at once): company channel command
    /// 1.1 `add`. An install without the profile refuses it as a bad request; a
    /// private channel then sends the 1.4 invitation instead (the person accepts).
    func add(companyID: String, channelID: String, memberRef: String) async -> TeamSpaceChannelResult {
        let result = await simple(companyID: companyID, channelID: channelID, operation: "add:" + memberRef) { fresh in
            .add(memberRef: memberRef, channelGeneration: fresh.channel.channelGeneration)
        }
        guard case let .refused(error) = result, case let .refused(refusal, reason, _) = error,
              refusal == .invalid || (refusal == .missing && reason == nil),
              snapshot(companyID: companyID, channelID: channelID)?.channel.visibility == .private else {
            return result
        }
        return await simple(companyID: companyID, channelID: channelID, operation: "invite:" + memberRef) { fresh in
            .invite(memberRef: memberRef, channelGeneration: fresh.channel.channelGeneration)
        }
    }

    /// Create a public or private channel with its first people, then land in it.
    /// The same name, kind and people replay the same request after a lost answer.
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
        let key = [companyID, "create", visibility.rawValue, name, refs.joined(separator: ",")].joined(separator: "\n")
        let requestID = replays[key]?.requestID ?? newRequestID()
        replays[key] = (requestID, command)
        let epoch = epoch
        var outcome = await CompanyChannelCommandRunner.create(api: client, companyID: company, requestID: requestID,
                                                               command: command)
        guard epoch == self.epoch else { return .unavailable }
        // An install without company channel command 1.1 refuses the people as a bad
        // request: create the channel alone (a new request), then add them one by one.
        var addAfter = [String]()
        if case let .refused(.invalid, reason) = outcome, reason == nil, !refs.isEmpty {
            replays.removeValue(forKey: key)
            let plain = CompanyChannelCommand.create(displayName: name, visibility: visibility,
                                                     topic: header.isEmpty ? nil : header,
                                                     purpose: purpose.isEmpty ? nil : purpose, initialMemberRefs: nil)
            outcome = await CompanyChannelCommandRunner.create(api: client, companyID: company,
                                                               requestID: newRequestID(), command: plain)
            guard epoch == self.epoch else { return .unavailable }
            addAfter = refs
        }
        switch outcome {
        case let .done(answer):
            replays.removeValue(forKey: key)
            let channelID = answer.channelID.rawValue
            await refresh(companyID: companyID)
            for ref in addAfter { _ = await add(companyID: companyID, channelID: channelID, memberRef: ref) }
            await afterChange(companyID)
            return await land(companyID: companyID, channelID: channelID, knownRoomID: nil)
        case let .refused(refusal, reason):
            replays.removeValue(forKey: key)
            return .refused(.refused(refusal, reason: reason, retryAfter: nil))
        case .notStarted, .uncertain:
            return .unavailable
        }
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
        browses.removeAll()
        browseFailed.removeAll()
        replays.removeAll()
        emailRequests.removeAll()
        revision &+= 1
    }

    func retain(companies: Set<String>) {
        directories = directories.filter { companies.contains($0.key) }
        browses = browses.filter { companies.contains($0.key) }
        browseFailed.formIntersection(companies)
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

    /// Waits, bounded, for the channel's room to be ready and this phone to be in
    /// it (the platform's room controller invites; the phone accepts), as the
    /// accepted-invitation convergence does. The room id to open, else nil.
    private func land(companyID: String, channelID: String, knownRoomID: String?) async -> TeamSpaceChannelResult {
        guard let client = clientProvider(), let company = nativeID(companyID),
              let channel = try? NativeID(channelID) else { return .done(roomID: nil) }
        var roomID = knownRoomID
        for attempt in 0..<CompanyConvergence.attempts {
            if Task.isCancelled { return .done(roomID: nil) }
            if roomID == nil,
               let fresh = try? await client.companyAdmittedChannel(companyID: company, channelID: channel) {
                roomID = fresh.readyRoomID
            }
            if let room = roomID {
                switch presence(room) {
                case .joined: return .done(roomID: room)
                case .invited: if await join(room) { return .done(roomID: room) }
                case .absent, .unknown: break
                }
            }
            if attempt + 1 < CompanyConvergence.attempts {
                do { try await sleep(CompanyConvergence.delayMilliseconds) } catch { return .done(roomID: nil) }
            }
        }
        // Admitted, but the room is still being prepared: the list shows it when it is.
        await refresh(companyID: companyID)
        return .done(roomID: nil)
    }
}
