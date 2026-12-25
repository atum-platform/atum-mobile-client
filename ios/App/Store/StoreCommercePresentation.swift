import AtumChat
import AtumNativeAPI
import Combine
import Foundation

/// Every visible word on the Store's item, review, Purchased and renewal
/// surfaces: existing five-locale exports only, never a Swift literal. Copy the
/// export does not have yet stays off screen (see `docs/ports/store-parity.md`).
enum StoreCopyKey {
    private static let device = "src.matrix.mobile-device-copy.mobileDeviceCopy."

    static let detailTitle = device + "storeDetailTitle"
    static let detailPending = device + "storeDetailStatesDeliveryPendingText"
    static let detailNoAssistant = device + "storeDetailStatesNoAssistantText"
    static let detailNoOffer = device + "storeDetailStatesNoOfferText"
    static let assistantChoiceTitle = device + "storeAssistantChoiceTitle"
    static let assistantChoiceBody = device + "storeAssistantChoiceBody"
    static let assistantChoiceOwned = device + "storeAssistantChoiceStatesAlreadyOwnedText"
    static let assistantChoiceNone = device + "storeAssistantChoiceStatesNoAssistantText"
    static let reviewTitle = device + "storeReviewTitle"
    static let reviewBody = device + "storeReviewBody"
    static let reviewItem = device + "storeReviewRows0Label"
    static let reviewAssistant = device + "storeReviewRows1Label"
    static let reviewPrice = device + "storeReviewRows2Label"
    static let walletLabel = device + "accountRowsWalletLabel"
    static let deliveryTitle = device + "storeDeliveryTitle"
    static let deliveryDelivered = device + "storeDeliveryStatesDeliveredText"
    static let deliveryPending = device + "storeDeliveryStatesDeliveryPendingText"
    static let deliveryRecorded = device + "storeDeliveryStatesRecordedText"
    static let deliveryRefunded = device + "storeDeliveryStatesRefundedText"
    static let deliveryUncertain = device + "storeDeliveryStatesUncertainText"
    static let purchasedTitle = device + "storePurchasedTitle"
    static let purchasedCancelledRenewal = device + "storePurchasedStatesCancelledRenewalText"
    static let purchasedRevoked = device + "storePurchasedStatesRevokedText"
    static let renewal = device + "uiRenewal"
    static let historyTitle = device + "walletHistoryTitle"
    static let storeUnavailable = device + "storeStatesUnavailableText"

    static let buyFor = "desktop.atum.discover.buyFor"
    static let protons = "desktop.atum.discover.protons"
    static let owned = "desktop.atum.discover.owned"
    static let ownedEmpty = "desktop.atum.discover.ownedEmpty"
    static let free = "desktop.atum.discover.free"
    static let notForSale = "desktop.atum.discover.unavailable"
    static let insufficient = "desktop.atum.discover.insufficientProtons"
    static let offerChanged = "desktop.atum.discover.offerChanged"
    static let uncertain = "desktop.atum.discover.purchaseUncertain"
    static let failed = "desktop.atum.discover.purchaseFailed"
    static let purchaseUnavailable = "desktop.atum.discover.purchaseUnavailable"
    static let checkStatus = "desktop.atum.discover.checkPurchase"
    static let tryExample = "desktop.atum.discover.tryExample"
    static let open = "desktop.atum.discover.open"
    static let comingSoon = "desktop.atum.discover.comingSoon"
    static let loading = "desktop.atum.discover.catalogLoading"
    static let confirm = "desktop.common.confirm"
    static let cancel = "desktop.common.cancel"
    static let back = "desktop.common.back"
    static let close = "desktop.common.close"
    static let done = "desktop.common.done"
    static let busy = "desktop.common.loading"
    static let retry = "src.matrix.chat-copy.copies.retry"
    static let offline = "src.matrix.chat-copy.copies.errorOffline"
    static let genericError = "src.matrix.chat-copy.copies.errorGeneric"
    static let denied = "desktop.dm.artifact.state.denied.title"
    /// "Purchases are not available yet": the paid Get's place while the
    /// App Store gate is closed (`StorePurchaseGate`). The pack sheet's own key.
    static let purchasesClosed = "src.matrix.mobile-copy.mobilePhoneCopy.noPurchasesTitle"

    /// Every key above, for the five-locale presence test.
    static let all: [String] = [
        detailTitle, detailPending, detailNoAssistant, detailNoOffer, assistantChoiceTitle,
        assistantChoiceBody, assistantChoiceOwned, assistantChoiceNone, reviewTitle, reviewBody, reviewItem,
        reviewAssistant, reviewPrice, walletLabel, deliveryTitle, deliveryDelivered,
        deliveryPending, deliveryRecorded, deliveryRefunded, deliveryUncertain, purchasedTitle,
        purchasedCancelledRenewal, purchasedRevoked, renewal, historyTitle, storeUnavailable,
        buyFor, protons, owned, ownedEmpty, free, notForSale, insufficient, offerChanged,
        uncertain, failed, purchaseUnavailable, checkStatus, tryExample, open, comingSoon,
        loading, confirm, cancel, back, close, done, busy, retry, offline, genericError, denied,
        purchasesClosed,
    ]
}

/// The App Store gate (REL-15): a paid item is spent on only while Apple
/// checkout for Protons is open on this device, i.e.
/// `ApplePurchaseCoordinator.checkoutOpen` — the server's
/// `apple_checkout_enabled` switch and catalogue, matched to the device's
/// verified StoreKit environment, with its products loaded. It is false while
/// loading, closed, mismatched or without a coordinator, so a public build
/// fails closed. Free items and already-owned Open are never gated.
enum StorePurchaseGate {
    static func allowsSpend(priceMicroProtons: Int64, checkoutOpen: Bool) -> Bool {
        priceMicroProtons <= 0 || checkoutOpen
    }

    /// Where Apple checkout stands, for what the Store shows (never for what
    /// it allows: only `checkoutOpen` opens a spend path). `settling` is the
    /// coordinator before its first answer (idle) or while it loads the
    /// catalogue, so an open build doesn't flash the closed line first.
    enum Checkout: Equatable, Sendable {
        case settling, closed, open

        init(state: ApplePurchaseCoordinator.State, checkoutOpen: Bool) {
            if checkoutOpen { self = .open; return }
            switch state {
            case .idle, .loading: self = .settling
            default: self = .closed
            }
        }
    }

    /// What stands in a paid item's action place when checkout isn't open:
    /// nil while open (the sheet's own Get/top-up rules apply), the neutral
    /// wait while settling, the closed line once the coordinator said no.
    enum PaidAction: Equatable, Sendable { case wait, closed }

    static func paidAction(_ checkout: Checkout) -> PaidAction? {
        switch checkout {
        case .open: nil
        case .settling: .wait
        case .closed: .closed
        }
    }

    /// The header balance opens the Proton packs only once checkout is open
    /// (fails closed: hidden while settling or closed). The balance stays.
    static func showsTopUpEntry(_ checkout: Checkout) -> Bool { checkout == .open }

    /// The coordinator's checkout as it changes; `.closed` where no top-up
    /// context is installed. `@Published` replays the current values.
    @MainActor static func checkoutUpdates(_ context: ProtonTopUpContext?) -> AnyPublisher<Checkout, Never> {
        guard let purchases = context?.purchases else { return Just(.closed).eraseToAnyPublisher() }
        return purchases.$state.combineLatest(purchases.$checkoutOpen)
            .map { Checkout(state: $0, checkoutOpen: $1) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}

/// Hires and skills are per-account features (desktop #132
/// `storeItemComingSoon`, owner 2026-11-25), switched on by the account's
/// entitlement (`LiveAppModel.betaFeatures`, false when unknown). An entitled
/// account, including the App Review account, can see and get every listed
/// assistant and skill. An account without the entitlement gets no
/// placeholder shelf: an assistant or skill it doesn't own is not listed
/// (`listsRow`), and a sheet reached for one directly keeps what the item is
/// with a disabled action in place of any way to get it. Pets and apps are the
/// same for everyone, and anything already owned stays usable.
/// LiveStoreCommerce also checks the entitlement before dispatching skill
/// purchases.
enum StoreBetaGate {
    /// Desktop `.atum-store-card--soon`: the art and the price button at 55%.
    static let dimmedOpacity = 0.55

    static func requiresBeta(_ kind: LiveProductStoreItemKind) -> Bool {
        kind == .agent || kind == .skill
    }

    /// `owned` is the account's ownership for a row (a skill on any of its
    /// assistants) and the chosen assistant's in a sheet.
    static func comingSoon(_ kind: LiveProductStoreItemKind, betaFeatures: Bool, owned: Bool) -> Bool {
        !betaFeatures && !owned && requiresBeta(kind)
    }

    /// A row's trailing value: only a price gives way to "Coming soon". Open
    /// and a delivery under way are something the account already has.
    static func rowStatus(_ status: StoreItemRow.Status, kind: LiveProductStoreItemKind,
                          betaFeatures: Bool, owned: Bool) -> StoreItemRow.Status {
        status == .price && comingSoon(kind, betaFeatures: betaFeatures, owned: owned) ? .comingSoon : status
    }

    /// The assistants a per-assistant skill's sheet lists. With beta features,
    /// every eligible one. Without, only those that already have the skill, so
    /// each owner's chat stays one tap away and nothing new can be got (desktop
    /// `store-detail.tsx`: "What is already owned stays usable").
    static func assistantChoices<Target>(all: [Target], eligible: [Target], betaFeatures: Bool,
                                         owned: (Target) -> Bool) -> [Target] {
        betaFeatures ? eligible : all.filter(owned)
    }

    /// REL-B1 (App Review 2.1): without beta features a row that would read
    /// "Coming soon" is not listed at all. Owned items keep their rows.
    static func listsRow(_ status: StoreItemRow.Status, betaFeatures: Bool) -> Bool {
        betaFeatures || status != .comingSoon
    }

    /// REL-B1: the New assistant sheet's "Ready to hire" shelf. Without beta
    /// features there is no shelf, so the sheet is the make-your-own form.
    static func hireShelf<Listing>(_ listings: [Listing], betaFeatures: Bool) -> [Listing] {
        betaFeatures ? listings : []
    }
}

/// A notice's meaning, kept apart from SwiftUI so each outcome's wording is
/// tested: a definite refusal says nothing was charged; an unanswered write
/// never does, and keeps its original key for Check status.
struct StoreNotice: Equatable, Sendable {
    enum Tone: Equatable, Sendable { case neutral, warning, danger, done }
    let key: String
    let tone: Tone
}

enum StoreOutcome: Equatable, Sendable {
    /// The item can be used (or is owned already): the sheet offers Done.
    case settled
    /// Delivery or a refund is still to land; nothing more to confirm.
    case recorded
    /// The original intent may have been charged: offer Check status, never a new purchase.
    case recover
    /// The offer changed: the person must confirm the new price.
    case requote
    /// Definite: nothing was sent or nothing was charged.
    case stopped
}

enum StoreOutcomePresentation {
    static func completedPurchase(for state: StoreAcquireState?) -> Bool {
        guard case .result(.purchased(let purchase, _))? = state else { return false }
        return purchase.state == .granted || purchase.state == .completed
    }

    static func notice(for state: StoreAcquireState, kind: LiveProductStoreItemKind) -> StoreNotice? {
        switch state {
        case .idle, .working: return nil
        case .insufficientBalance: return .init(key: StoreCopyKey.insufficient, tone: .neutral)
        case .offline: return .init(key: StoreCopyKey.offline, tone: .warning)
        case .forbidden: return .init(key: StoreCopyKey.denied, tone: .danger)
        case .unavailable: return .init(key: StoreCopyKey.purchaseUnavailable, tone: .danger)
        case .uncertain: return .init(key: StoreCopyKey.uncertain, tone: .warning)
        case .result(let result):
            switch result {
            case .purchased(let purchase, _):
                return .init(key: purchaseKey(purchase.state, detail: true),
                             tone: purchase.state == .reversed || purchase.state == .deliveryPending ? .neutral : .done)
            case .alreadyOwned:
                return .init(key: kind == .skill ? StoreCopyKey.assistantChoiceOwned : StoreCopyKey.owned, tone: .done)
            case .offerChanged: return .init(key: StoreCopyKey.offerChanged, tone: .warning)
            case .refused(let code):
                switch code {
                case .insufficientProtons: return .init(key: StoreCopyKey.insufficient, tone: .neutral)
                case .offerUnavailable, .featureUnavailable:
                    return .init(key: StoreCopyKey.purchaseUnavailable, tone: .danger)
                case .forbidden, .petCreditReserved: return .init(key: StoreCopyKey.failed, tone: .danger)
                }
            }
        }
    }

    /// What the review step offers next. Forbidden and offline keep a saved
    /// intent recoverable: a denial does not prove an earlier send was uncharged.
    static func outcome(for state: StoreAcquireState, hasSavedAttempt: Bool) -> StoreOutcome? {
        switch state {
        case .idle, .working: return nil
        case .uncertain: return .recover
        case .forbidden, .offline: return hasSavedAttempt ? .recover : .stopped
        case .insufficientBalance, .unavailable: return .stopped
        case .result(let result):
            switch result {
            case .purchased(let purchase, _):
                switch purchase.state {
                case .granted, .completed: return .settled
                case .deliveryPending, .reversed: return .recorded
                }
            case .alreadyOwned: return .settled
            case .offerChanged: return .requote
            case .refused: return .stopped
            }
        }
    }

    /// One purchase record's state. The item sheet speaks of the item; the
    /// Purchased history speaks of delivery.
    static func purchaseKey(_ state: StorePurchase.State, detail: Bool = false) -> String {
        switch state {
        case .deliveryPending: detail ? StoreCopyKey.detailPending : StoreCopyKey.deliveryPending
        case .granted: detail ? StoreCopyKey.deliveryDelivered : StoreCopyKey.deliveryRecorded
        case .completed: StoreCopyKey.deliveryDelivered
        case .reversed: StoreCopyKey.deliveryRefunded
        }
    }

    /// Review gate failures: plain status, never a top-up or a way around it.
    static func notice(for failure: LiveStoreCommerce.ReviewFailure, kind: LiveProductStoreItemKind,
                       hasEligibleAssistant: Bool) -> StoreNotice {
        switch failure {
        case .unavailable: .init(key: StoreCopyKey.purchaseUnavailable, tone: .neutral)
        case .alreadyOwned: .init(key: kind == .skill ? StoreCopyKey.assistantChoiceOwned : StoreCopyKey.owned, tone: .done)
        case .unresolvedPurchase: .init(key: StoreCopyKey.deliveryUncertain, tone: .warning)
        case .noEligibleAssistant:
            .init(key: hasEligibleAssistant ? StoreCopyKey.detailNoAssistant : StoreCopyKey.assistantChoiceNone,
                  tone: .neutral)
        case .insufficientBalance: .init(key: StoreCopyKey.insufficient, tone: .neutral)
        }
    }

    /// A price in the Store's one Proton format (`ProtonAmountFormat`).
    static func protons(_ microProtons: Int64, locale: String) -> String {
        ProtonAmountFormat.price(microProtons, locale: locale)
    }

    /// Store timestamps are RFC 3339 with up to six fractional digits; a date
    /// is shown to the day, so the fraction is dropped before parsing.
    static func date(_ timestamp: NativeTimestamp) -> Date? {
        let whole = timestamp.rawValue.replacingOccurrences(of: #"\.[0-9]+"#, with: "",
                                                            options: .regularExpression)
        return try? Date.ISO8601FormatStyle().parse(whole)
    }
}

/// Desktop storePriceParts (store-card.tsx:129–146), using the export for words.
/// Monthly keys arrive with the wave 1 copy repin (desktop `c14d74a`); until then the placeholders
/// name the missing key and retain the exact amount instead of hiding a cost.
enum StorePricePresentation {
    enum CopyKey {
        // PENDING-COPY:src.matrix.mobile-copy.mobileScreensCopy.store.monthly
        static let monthly = "src.matrix.mobile-copy.mobileScreensCopy.store.monthly"
        // PENDING-COPY:src.matrix.mobile-copy.mobileScreensCopy.store.monthlyFirst
        static let monthlyFirst = "src.matrix.mobile-copy.mobileScreensCopy.store.monthlyFirst"
        // PENDING-COPY:src.matrix.mobile-copy.mobileScreensCopy.store.monthlyFreeFirst
        static let monthlyFreeFirst = "src.matrix.mobile-copy.mobileScreensCopy.store.monthlyFreeFirst"
        // PENDING-COPY:src.matrix.mobile-copy.mobileScreensCopy.store.monthlyThen
        static let monthlyThen = "src.matrix.mobile-copy.mobileScreensCopy.store.monthlyThen"
        static let pending = [monthly, monthlyFirst, monthlyFreeFirst, monthlyThen]
    }

    static func parts(_ offer: StoreCatalogOffer, locale: String,
                      copy: (String, [String]) -> String) -> [String] {
        func amount(_ value: Int64) -> String { ProtonAmountFormat.price(value, locale: locale) }
        return offer.priceParts.map { part in
            switch part {
            case .free: return copy(StoreCopyKey.free, [])
            case .amount(let value): return copy(StoreCopyKey.protons, [amount(value)])
            case .monthly(let value):
                return copy(StoreCopyKey.protons, [amount(value)]) + " " + copy(CopyKey.monthly, [])
            case .firstMonth(let value): return copy(CopyKey.monthlyFirst, [amount(value)])
            case .freeFirstMonth: return copy(CopyKey.monthlyFreeFirst, [])
            case .thenMonthly(let value): return copy(CopyKey.monthlyThen, [amount(value)])
            }
        }
    }

    @MainActor static func text(_ offer: StoreCatalogOffer, design: LiveDesign) -> String {
        parts(offer, locale: design.locale) { key, arguments in
            if CopyKey.pending.contains(key),
               (try? design.copy.text(key, locale: design.locale,
                                      arguments: arguments.map { .text($0) })) == nil {
                return ([key] + arguments).joined(separator: " ")
            }
            return design.text(key, arguments: arguments.map { .text($0) })
        }.joined(separator: " · ")
    }
}

/// One Store row as the shelves list it: a catalog item, or the one Hatch
/// card the two hatch rows fold into. `regularOffer` is set only while the
/// first-hatch price stands in for a higher regular one (desktop
/// `hatch-listing.ts:26-47`), so the row can strike the regular price through.
struct StoreListing: Identifiable, Equatable {
    let item: LiveProductStoreItem
    var regularOffer: StoreCatalogOffer? = nil
    var id: String { item.id }
}

/// Desktop's Store shelves (`store-sidebar.tsx:14-21`, `discover-view.tsx:498-560`)
/// on one phone list: Featured, Skills, Assistants, Apps, Pets, then Purchased.
/// Featured items also sit in their kind's shelf. A query filters every shelf
/// (accent- and đ-insensitive, `StoreSearch`).
struct StoreShelfPlan: Equatable {
    static let regularHatchID = "pet/hatch"
    static let firstHatchID = "pet/hatch-first"

    /// The catalog IDs one row stands for: the folded Hatch card is both
    /// Hatch items, so ownership and pending purchases count across both.
    static func itemIDs(for id: String) -> Set<String> {
        id == firstHatchID || id == regularHatchID ? [firstHatchID, regularHatchID] : [id]
    }

    enum FeaturedRow: Identifiable, Equatable {
        case app(LiveProductStoreApp)
        case item(StoreListing)

        var id: String {
            switch self {
            case .app(let app): "store.featured.app.\(app.id)"
            case .item(let listing): "store.featured.\(listing.id)"
            }
        }
    }

    let featured: [FeaturedRow]
    let skills: [StoreListing]
    let assistants: [StoreListing]
    let apps: [LiveProductStoreApp]
    let pets: [StoreListing]
    let searching: Bool

    var isEmpty: Bool {
        featured.isEmpty && skills.isEmpty && assistants.isEmpty && apps.isEmpty && pets.isEmpty
    }

    /// `listed` drops rows the account must not see (REL-B1: a hire or skill
    /// that would read "Coming soon" without beta features).
    init(items: [LiveProductStoreItem], apps: [LiveProductStoreApp], query: String,
         listed: (LiveProductStoreItem) -> Bool = { _ in true },
         canStartApps: Bool, isComingSoon: (LiveProductStoreItem) -> Bool) {
        searching = !StoreSearch.normalized(query).isEmpty
        let listings = Self.listings(items).filter { listing in
            listed(listing.item)
                && StoreSearch.matches(query, fields: [Self.kindWord(listing.item.kind), listing.item.title,
                                                       listing.item.summary])
        }
        skills = listings.filter { $0.item.kind == .skill }
        assistants = listings.filter { $0.item.kind == .agent }
        pets = listings.filter { $0.item.kind == .pet }
        self.apps = apps.filter { StoreSearch.matches(query, fields: [$0.slug, $0.title, $0.subtitle ?? ""]) }
        let featuredApps = StoreFeaturedSelection.apps(self.apps, isInChats: \.isInChats,
                                                       isRosterDefault: \.isRosterDefault) { app in
            app.isAvailable && (app.roomID != nil || (canStartApps && app.canStartChat))
        }
        let featuredItems = [assistants, skills].flatMap { shelf in
            StoreFeaturedSelection.items(shelf, isFeatured: \.item.featured) { !isComingSoon($0.item) }
        }
        let featuredPets = pets.filter { $0.item.featured && !isComingSoon($0.item) }
        featured = featuredApps.map(FeaturedRow.app) + (featuredItems + featuredPets).map(FeaturedRow.item)
    }

    /// Desktop matches the wire kind word, not a localized label.
    static func kindWord(_ kind: LiveProductStoreItemKind) -> String {
        switch kind {
        case .skill: "skill"
        case .agent: "agent"
        case .pet: "pet"
        }
    }

    /// The two hatch rows are one card while the catalog lists the first-hatch
    /// offer (the server lists it only to an account that hasn't used it). The
    /// card keeps the first-hatch item, so a review quotes the price shown, and
    /// wears the regular card's words and art; an owned row wins.
    static func listings(_ items: [LiveProductStoreItem]) -> [StoreListing] {
        guard let first = items.first(where: { $0.id == firstHatchID }), let firstOffer = first.offer,
              let regular = items.first(where: { $0.id == regularHatchID }) else {
            return items.map { StoreListing(item: $0) }
        }
        let ownership = [regular, first].first { $0.ownership?.state == .owned }?.ownership ?? first.ownership
        let card = LiveProductStoreItem(
            id: first.id, kind: regular.kind, title: regular.title, summary: regular.summary,
            glyph: regular.glyph, featured: regular.featured || first.featured, price: first.price,
            accent: regular.accent, art: regular.art ?? first.art,
            detailDescription: regular.detailDescription, tryPrompt: regular.tryPrompt,
            offer: firstOffer, ownership: ownership, deliverable: first.deliverable,
            needs: regular.needs, install: first.install)
        let regularOffer = regular.offer.flatMap { $0.priceMicroProtons > firstOffer.priceMicroProtons ? $0 : nil }
        let position = min(items.firstIndex { $0.id == first.id }!, items.firstIndex { $0.id == regular.id }!)
        var result = items.filter { $0.id != first.id && $0.id != regular.id }.map { StoreListing(item: $0) }
        result.insert(StoreListing(item: card, regularOffer: regularOffer), at: min(position, result.count))
        return result
    }
}

/// Desktop `storeRequirements` (`store-copy.ts:791-793`): the requirement
/// tokens the export can name, in catalog order; unknown tokens are not shown.
enum StoreRequirementPresentation {
    static let keys: [String: String] = [
        "internet": "desktop.atum.discover.needsInternet",
        "runs-scripts": "desktop.atum.discover.needsScripts",
    ]

    static func keys(for needs: [String]) -> [String] {
        var seen = Set<String>()
        return needs.compactMap { keys[$0] }.filter { seen.insert($0).inserted }
    }
}

/// Shelf and action words from the current desktop Store copy
/// (`store-copy.ts`, exported under `mobileScreensCopy.store`, wave 1 repin).
enum StoreShelfCopyKey {
    private static let store = "src.matrix.mobile-copy.mobileScreensCopy.store."

    static let featured = store + "featured"
    static let skills = store + "skills"
    static let assistants = store + "assistants"
    static let apps = store + "apps"
    static let pets = store + "pets"
    static let getWithPrice = store + "getWithPrice"
    static let get = store + "get"
    // PENDING-COPY: desktop `search` ("Search the store") is not exported; the
    // device "Search" word stands in.
    static let search = "src.matrix.mobile-device-copy.mobileDeviceCopy.uiSearch"
    static let empty = "src.matrix.mobile-copy.mobilePhoneCopy.storeEmpty"

    static let all: [String] = [featured, skills, assistants, apps, pets, getWithPrice, get, search, empty]
        + StoreRequirementPresentation.keys.values.sorted()
}
