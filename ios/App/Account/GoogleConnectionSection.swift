import AtumNativeAPI
import AuthenticationServices
import SwiftUI
import UIKit

// REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01 B-S3: Settings › Connections ›
// Google. One row says where Gmail and Google Calendar stand (Connected with
// the account's address, Needs attention, Not connected, disconnecting), with
// one action: Connect / Reconnect open Google's own sign-in in
// `ASWebAuthenticationSession` and come back on `atum://connections/google`;
// Disconnect asks first. `GoogleConnectionPresentation.row` decides every
// state; the status endpoint is the only source of truth and is read when the
// page opens, when the app returns, and after every sheet.

/// The Google page section, drawn only when the host passes the account's store.
struct GoogleConnectionSection: View {
    let design: LiveDesign
    let store: GoogleConnectionStore

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var attempt: GoogleConnectionAttempt?
    @State private var confirmsDisconnect = false
    @State private var confirmedRevision: Int?
    /// Google's sign-in sheet is up: the app's own return must not re-read under it.
    @State private var connectTask: Task<Void, Never>?
    private var authorizing: Bool { connectTask != nil }
    @State private var webAuth: GoogleWebAuthPresenter?

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    private var row: GoogleConnectionRow {
        GoogleConnectionPresentation.row(status: store.status, isLoading: store.isLoading,
                                         isConnecting: store.isConnecting || authorizing,
                                         isDisconnecting: store.isDisconnecting,
                                         lastError: store.lastError, lastAttempt: attempt)
    }

    var body: some View {
        let row = row
        Section {
            statusRow(row)
                .task(id: scenePhase) {
                    if scenePhase == .active, !authorizing { await read() }
                }
                .task(id: row.phase == .disconnecting && !store.isDisconnecting) {
                    // `revoking` settles on the server: read once more after a beat.
                    guard row.phase == .disconnecting, !store.isDisconnecting else { return }
                    do { try await Task.sleep(for: GoogleConnectionPresentation.revokingRecheck) } catch { return }
                    await read()
                }
                .onDisappear {
                    connectTask?.cancel()
                    connectTask = nil
                    webAuth?.cancel()
                    webAuth = nil
                }
            if row.actions.contains(.disconnect) {
                Button(role: .destructive) {
                    confirmedRevision = store.status?.revision
                    confirmsDisconnect = confirmedRevision != nil
                } label: {
                    Text(words(GoogleCopy.disconnect))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(row.busy)
                .accessibilityLabel(words(GoogleCopy.disconnectTitle(GoogleCopy.brand)))
                .accessibilityIdentifier("account.settings.connections.google.disconnect")
                .confirmationDialog(words(GoogleCopy.disconnectTitle(GoogleCopy.brand)),
                                    isPresented: $confirmsDisconnect, titleVisibility: .visible) {
                    Button(words(GoogleCopy.confirmDisconnect), role: .destructive) {
                        if let revision = confirmedRevision {
                            Task { await disconnect(revision: revision) }
                        }
                    }
                    .accessibilityIdentifier("account.settings.connections.google.disconnect.confirm")
                    Button(words(GoogleCopy.cancel), role: .cancel) {}
                } message: {
                    Text(words(GoogleCopy.disconnectBody(GoogleCopy.brand)))
                }
            }
        } header: {
            Text(words(GoogleCopy.google))
        }
    }

    // MARK: Row

    private func statusRow(_ row: GoogleConnectionRow) -> some View {
        let title = words(GoogleCopy.google)
        let line = row.email ?? words(row.line)
        let status = row.status.map(words)
        let text = VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Text(title)
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            if row.email != nil {
                Text(verbatim: line)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
            } else {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let status, dynamicTypeSize.isAccessibilitySize {
                Text(status).font(.subheadline).foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            if let failure = row.failure {
                Text(words(failure))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.danger, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("account.settings.connections.google.failed")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, line, status, row.failure.map(words)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("account.settings.connections.google")

        let lead = Image(atum.symbol(.globe))
            .font(.body)
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .frame(width: 28)
            .accessibilityHidden(true)

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: kit.space(.s2)) {
                    HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) { lead; text }
                    control(row)
                }
            } else {
                HStack(spacing: kit.space(.s3)) {
                    lead
                    text
                    if let status, !row.busy {
                        Text(status)
                            .font(.subheadline)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .accessibilityHidden(true)
                    }
                    control(row)
                }
            }
        }
        .padding(.vertical, kit.space(.s1))
        .frame(minHeight: 52)
    }

    @ViewBuilder private func control(_ row: GoogleConnectionRow) -> some View {
        if row.busy {
            AtomWait()
                .frame(width: 20, height: 20)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityLabel(words(GoogleCopy.checking))
                .accessibilityIdentifier("account.settings.connections.google.busy")
        } else if row.actions.contains(.connect) {
            actionButton(GoogleCopy.connect, id: "connect") { startConnect() }
        } else if row.actions.contains(.reconnect) {
            actionButton(GoogleCopy.reconnect, id: "reconnect") { startConnect() }
        } else if row.actions.contains(.retry) {
            actionButton(GoogleCopy.tryAgain, id: "retry") { Task { await read() } }
        }
    }

    private func actionButton(_ phrase: GoogleCopy.Phrase, id: String,
                              action: @escaping () -> Void) -> some View {
        Button(words(phrase), action: action)
            .buttonStyle(.atumSecondary)
            .accessibilityLabel(words(phrase) + ", " + words(GoogleCopy.google))
            .accessibilityIdentifier("account.settings.connections.google." + id)
    }

    // MARK: Calls

    private func read() async {
        // A disconnect in flight reads for itself and keeps its own failure line.
        guard !Task.isCancelled, !store.isDisconnecting else { return }
        attempt = .read
        await store.refresh()
    }

    /// Connect / Reconnect: Platform's `authorizeUrl` in Google's own sheet
    /// (the person's existing Safari Google session is reused), then the
    /// status endpoint decides what landed, whether the sheet came back on
    /// the callback or was closed.
    private func startConnect() {
        guard !authorizing else { return }
        let generation = store.accountGeneration
        connectTask = Task { @MainActor in
            defer { if !Task.isCancelled { connectTask = nil } }
            guard !Task.isCancelled, generation == store.accountGeneration else { return }
            await connect(generation: generation)
        }
    }

    private func connect(generation: UInt64) async {
        attempt = .connect
        let revision = store.status?.revision
        let url: URL
        do { url = try await store.beginConnect() } catch GoogleConnectionFailure.revisionConflict {
            // Someone changed it elsewhere: show what the server has now.
            await store.settle(.revisionConflict, sentAt: revision)
            return
        } catch { return }
        guard !Task.isCancelled, generation == store.accountGeneration,
              let operationID = store.pendingAuthorization?.operationId else { return }
        guard let presenter = GoogleWebAuthPresenter.make() else {
            await store.refresh()
            return
        }
        webAuth = presenter
        let callback = await presenter.authorize(at: url)
        guard !Task.isCancelled, webAuth === presenter, generation == store.accountGeneration,
              store.pendingAuthorization?.operationId == operationID else { return }
        webAuth = nil
        switch GoogleConnectionPresentation.callbackStep(for: callback) {
        case let .verifyCallback(callbackURL):
            _ = try? await store.completeCallbackAndRefresh(url: callbackURL, operationId: operationID)
        case .refreshOnly:
            await read()
        }
    }

    private func disconnect(revision: Int) async {
        attempt = .disconnect
        await store.disconnectAndSettle(expectedRevision: revision)
    }

    private func words(_ phrase: GoogleCopy.Phrase) -> String {
        AccountConnectionsWords.text(phrase, design: design)
    }
}

/// One `ASWebAuthenticationSession` for Google's sign-in, returning on the
/// custom `atum` scheme (`atum://connections/google`). The callback URL stays
/// in memory and is never logged. Nil callback: cancelled, closed, timed out
/// or unavailable, which the caller treats alike (re-read the status).
@MainActor
final class GoogleWebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL?, Never>?
    private var timeoutTask: Task<Void, Never>?

    init(anchor: ASPresentationAnchor) { self.anchor = anchor }

    /// The foreground key window, as the app-link presenter finds it.
    static func make() -> GoogleWebAuthPresenter? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let anchor = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow,
              anchor.isKeyWindow else { return nil }
        return GoogleWebAuthPresenter(anchor: anchor)
    }

    func authorize(at url: URL, timeout: Duration = .seconds(600)) async -> URL? {
        guard session == nil, GoogleConnectionContract.isValidAuthorizeURL(url) else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { pending in
                continuation = pending
                let browser = ASWebAuthenticationSession(
                    url: url, callback: .customScheme(GoogleConnectionContract.callbackScheme)
                ) { [weak self] callback, _ in
                    Task { @MainActor in self?.finish(callback) }
                }
                browser.presentationContextProvider = self
                // The person's existing Google session in Safari signs them in.
                browser.prefersEphemeralWebBrowserSession = false
                session = browser
                timeoutTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.cancel()
                }
                if !browser.start() { finish(nil) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }

    func cancel() {
        let browser = session
        finish(nil)
        browser?.cancel()
    }

    private func finish(_ callback: URL?) {
        guard let pending = continuation else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        session = nil
        continuation = nil
        pending.resume(returning: callback)
    }
}
