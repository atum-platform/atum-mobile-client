import Foundation

// Team Space wave 1 (phone): the one client module for channel admission and
// email invitations. Every call is a modern Shell route the desktop already
// uses for the same operation (atum-desktop `electron/matrix/company-team-space.ts`
// `teamSpaceRoute`), with the same `Atum-Company-Wire` value, and every answer
// is checked against the request that asked (`CompanyChannelAdmissionWire`).
//
// Routes used (base `https://api.atumplatform.com/api/matrix/v1`):
//   GET  /companies/{id}/channels                         wire 1.4  admitted directory
//   GET  /companies/{id}/channels/{channelId}             wire 1.4  one admitted channel
//   GET  /companies/{id}/channels/browse                  wire 1.6  joinable public browse
//   GET  /companies/{id}/channels/{channelId}/members     wire 1.4  channel members
//   POST /companies/{id}/channels                         wire 1.4  create (+ profile 1.1 with people)
//   POST /companies/{id}/channels/{channelId}/{join|leave|invite|accept|decline|cancel|remove|
//        update-metadata|archive|restore|set-visibility}  wire 1.4 (set-visibility: team-space-authority v1)
//   POST /companies/{id}/channels/{channelId}/members     wire 1.4 + `Atum-Company-Channel-Command: 1.1` (direct add)
//   POST /companies/{id}/email-invitations                wire 1.9  email invitation
//
// `set-visibility` is offered only where `GET H` advertises
// `Atum-Channel-Publish-Exposes-Prior-History: true` (PR #981).

extension NativeDomainClient: CompanyChannelAdmissionAPI {
    public func companyAdmittedChannels(companyID: NativeID) async throws -> CompanyAdmittedChannelDirectory {
        let directory = try decodeConversationAnswer(
            try await companyData(url: try companyURL(companyID, suffix: "channels"), method: "GET", body: nil,
                                  wire: .v1_4)
        ) { try NativeAPI.decode(CompanyAdmittedChannelDirectory.self, from: $0) }
        guard directory.channels.allSatisfy({ $0.channel.companyId == companyID }) else {
            throw CompanyAPIError.invalid
        }
        return directory
    }

    public func companyAdmittedChannel(companyID: NativeID, channelID: NativeID) async throws
        -> CompanyAdmittedChannelSnapshot {
        let answer = try await companyAnswer(url: try companyURL(companyID, suffix: "channels/" + channelID.rawValue),
                                             method: "GET", body: nil, wire: .v1_4)
        var snapshot = try decodeConversationAnswer(answer.body) {
            try NativeAPI.decode(CompanyAdmittedChannelSnapshot.self, from: $0)
        }
        guard snapshot.channel.companyId == companyID, snapshot.channel.id == channelID else {
            throw CompanyAPIError.invalid
        }
        snapshot.publishExposesPriorHistory =
            answer.headers[CompanyAdmittedChannelSnapshot.publishWarningHeader.lowercased()] == "true"
        return snapshot
    }

    public func companyPublicChannels(companyID: NativeID) async throws -> CompanyPublicChannelBrowse {
        let browse = try decodeConversationAnswer(
            try await companyData(url: try companyURL(companyID, suffix: "channels/browse"), method: "GET",
                                  body: nil, wire: .v1_6)
        ) { try NativeAPI.decode(CompanyPublicChannelBrowse.self, from: $0) }
        guard browse.channels.allSatisfy({ $0.companyId == companyID }) else { throw CompanyAPIError.invalid }
        return browse
    }

    public func companyChannelMembers(companyID: NativeID, channelID: NativeID) async throws
        -> CompanyChannelMembers {
        let members = try decodeConversationAnswer(
            try await companyData(url: try companyURL(companyID, suffix: "channels/" + channelID.rawValue + "/members"),
                                  method: "GET", body: nil, wire: .v1_4)
        ) { try NativeAPI.decode(CompanyChannelMembers.self, from: $0) }
        guard members.channelId == channelID else { throw CompanyAPIError.invalid }
        return members
    }

    public func companyChannelCommand(companyID: NativeID, channelID: NativeID?, requestID: NativeID,
                                      command: CompanyChannelCommand) async throws -> CompanyChannelCommandAnswer {
        // Create names no channel yet; every other operation names exactly one.
        let suffix: String
        switch (command.pathSegment, channelID) {
        case (nil, nil): suffix = "channels"
        case let (segment?, channel?): suffix = "channels/" + channel.rawValue + "/" + segment
        default: throw CompanyAPIError.invalid
        }
        guard let body = command.body(requestID: requestID) else { throw CompanyAPIError.invalid }
        let headers = command.usesCommandProfile
            ? [CompanyChannelCommand.profileHeader: CompanyChannelCommand.profile] : [:]
        let data = try await companyData(url: try companyURL(companyID, suffix: suffix), method: "POST", body: body,
                                         wire: .v1_4, extraHeaders: headers)
        return try decodeConversationAnswer(data) {
            try CompanyChannelAdmissionWire.decodeAnswer($0, command: command, channelID: channelID)
        }
    }

    public func createCompanyEmailInvitation(companyID: NativeID,
                                             request: CompanyEmailInvitationCreateRequest) async throws
        -> CompanyEmailInvitationAnswer {
        let body = try conversationBody(request)
        return try decodeConversationAnswer(
            try await companyData(url: try companyURL(companyID, suffix: "email-invitations"), method: "POST",
                                  body: body, wire: .v1_9)
        ) { try NativeAPI.decode(CompanyEmailInvitationAnswer.self, from: $0) }
    }
}
