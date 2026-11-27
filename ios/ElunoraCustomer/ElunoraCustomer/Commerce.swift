import Foundation
import Combine
import Security
import UIKit
import ImageIO
import CryptoKit
import WebKit

struct CustomerSession: Codable {
    var access_token: String
    var refresh_token: String
    var expires_at: Double
    var email: String?
    var is_anonymous: Bool?
}
struct UploadReceipt: Codable { var requestId: String; var filename: String; var photoId: String?; var reservedPhotoId: String? }
struct Workspace: Codable { var link: String; var eventId: String; var session: String }
private struct CheckoutAttempt: Codable { var fingerprint: String; var revision: Int; var receipt: CheckoutReceipt? }
struct PendingCustomerCheckout: Codable, Equatable {
    let entries: [PhotoDraft]
    let pack: MagnetPack
    let orderId: String
}
private struct Connection: Codable { var auth: CustomerSession; var workspace: Workspace?; var uploads: [String: UploadReceipt]; var attempt: CheckoutAttempt?; var galleryOrders: [String: OrderDraft]?; var checkoutAttempts: [String: CheckoutAttempt]?; var favorites: [String: Set<String>]?; var pendingCheckout: PendingCustomerCheckout? }
struct MagnetPack: Codable, Identifiable, Equatable {
    var count: Int; var cents: Int; var variant: String
    var id: String { variant }
    var price: String { (Double(cents)/100).formatted(.currency(code: "USD")) }
}
struct PackPricing: Decodable { var packs: [MagnetPack]; var enabled: Bool; var currency: String; var verification: Bool? }
struct CheckoutReceipt: Codable, Identifiable {
    var checkoutUrl: String; var reference: String
    var id: String { reference }
    var date: Date = Date()
    var eventId: String?
    var draft: OrderDraft?
    var localPhotos: Bool?
    var checkoutCompletion: CheckoutCompletion?
    enum CodingKeys: String, CodingKey { case checkoutUrl, reference, date, eventId, draft, localPhotos, checkoutCompletion }
    init(checkoutUrl: String, reference: String) { self.checkoutUrl = checkoutUrl; self.reference = reference }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        checkoutUrl = try values.decode(String.self, forKey: .checkoutUrl)
        reference = try values.decode(String.self, forKey: .reference)
        date = try values.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        eventId = try values.decodeIfPresent(String.self, forKey: .eventId)
        draft = try values.decodeIfPresent(OrderDraft.self, forKey: .draft)
        localPhotos = try values.decodeIfPresent(Bool.self, forKey: .localPhotos)
        checkoutCompletion = try values.decodeIfPresent(CheckoutCompletion.self, forKey: .checkoutCompletion)
    }
}
struct AssignedGallery: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let event_date: String?
    let is_sample: Bool?
    var booking_available: Bool? = nil
}
struct GalleryPhoto: Decodable, Identifiable, Sendable { let id: String; let filename: String; let hasOriginal: Bool? }
struct GalleryListReply: Decodable { let events: [AssignedGallery] }
struct GalleryDetailReply: Decodable, Sendable { let event: AssignedGallery; let photos: [GalleryPhoto]; let expiresAt: String? }
private struct SelectionItem: Decodable { var photoId: String; var quantity: Int; var x: Double; var y: Double; var zoom: Double; var border: MagnetBorder? }
private struct SelectionState: Decodable { var revision: Int; var items: [SelectionItem]? }
private struct Studio: Decodable { var link: String; var eventId: String }
private struct Reservation: Decodable { var photoId: String; var uploadUrl: String?; var ready: Bool? }
private struct Finished: Decodable { var status: String; var photoId: String? }
private struct Identity: Decodable { var email: String?; var owner: Bool; var mfaRequired: Bool; var aal: String }
private struct EmptyReply: Decodable {}
struct CustomerError: LocalizedError { let message: String; var status: Int? = nil; var errorDescription: String? { message } }

@MainActor protocol CustomerConnectionStorage {
    func read() -> Data?
    func write(_ data: Data) throws
    func clear()
}
private struct KeychainCustomerConnection: CustomerConnectionStorage {
    func read() -> Data? { SecureConnection.read() }
    func write(_ data: Data) throws { try SecureConnection.write(data) }
    func clear() { SecureConnection.clear() }
}
private enum SecureConnection {
    static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Bundle.main.bundleIdentifier ?? "ElunoraCustomer", kSecAttrAccount as String: "customer-connection-v1"] }
    static func read() -> Data? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?; return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
    }
    static func write(_ data: Data) throws {
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var q = query; q[kSecValueData as String] = data; q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw CustomerError(message: "Could not save your secure session. Please retry.") }
        } else if status != errSecSuccess { throw CustomerError(message: "Could not update your secure session. Please retry.") }
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
}

@MainActor final class CommerceModel: ObservableObject {
    @Published private(set) var accessRole: AppAccessRole = .unverified
    @Published var roleError: String?
    @Published var customerPreview = false
    private var authGeneration = UUID()
    @Published private(set) var session: CustomerSession?
    @Published private(set) var pricing: PackPricing?
    @Published private(set) var busy = false
    @Published private(set) var progress = ""
    @Published private(set) var pendingCheckout: PendingCustomerCheckout?
    @Published private(set) var activeCheckoutTransfer: String?
    @Published var message: String?
    @Published private(set) var galleryOrders: [String: OrderDraft] = [:]
    @Published private(set) var previewVersion = 0
    private let previewCache = NSCache<NSString, UIImage>()
    private var previewTimes: [String: Date] = [:]
    private var previewTasks: [String: Task<UIImage, Error>] = [:]
    @Published private(set) var checkouts: [CheckoutReceipt] = []
    @Published private(set) var favorites: [String: Set<String>] = [:]
    private var workspace: Workspace?
    private var uploads: [String: UploadReceipt] = [:]
    private var attempt: CheckoutAttempt?
    private var attempts: [String: CheckoutAttempt] = [:]
    private var refreshTask: Task<CustomerSession, Error>?
    var azureAuth: AzureSignInModel?
    var isAzure: Bool { azureAuth != nil }
    private let base: URL
    private let apiSession: URLSession
    private let fileTransfers: any CustomerFileTransfers
    private let restoresSavedSession: Bool
    private let connectionStore: (any CustomerConnectionStorage)?
    private var historyURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("checkout-history.json") }
    init(base: URL = URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/")!, network: URLSession = .shared, restoresSavedSession: Bool = true, fileTransfers: (any CustomerFileTransfers)? = nil, connectionStore: (any CustomerConnectionStorage)? = nil) {
        self.base = base; self.apiSession = network; self.restoresSavedSession = restoresSavedSession; self.fileTransfers = fileTransfers ?? BackgroundTransfers.shared
        self.connectionStore = connectionStore ?? (restoresSavedSession ? KeychainCustomerConnection() : nil)
        if let data = self.connectionStore?.read(), let saved = try? JSONDecoder().decode(Connection.self, from: data) { session = saved.auth; workspace = saved.workspace; uploads = saved.uploads; attempt = saved.attempt; galleryOrders = saved.galleryOrders ?? [:]; attempts = saved.checkoutAttempts ?? [:]; favorites = saved.favorites ?? [:]; pendingCheckout = saved.pendingCheckout }
        if restoresSavedSession, let data = try? Data(contentsOf: historyURL), let history = try? JSONDecoder().decode([CheckoutReceipt].self, from: data) { checkouts = history }
    }
    private func persist() throws {
        guard let connectionStore, let session else { return }
        var savedAuth = session; if isAzure { savedAuth.access_token = "" }
        try connectionStore.write(JSONEncoder().encode(Connection(auth: savedAuth, workspace: workspace, uploads: uploads, attempt: attempt, galleryOrders: galleryOrders, checkoutAttempts: attempts, favorites: favorites, pendingCheckout: pendingCheckout)))
    }
    private func raw<T: Decodable>(_ path: String, body: [String: Any]?, token: String?, as type: T.Type) async throws -> T {
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        var components = URLComponents(url: base.appendingPathComponent(parts[0]), resolvingAgainstBaseURL: false)!
        if parts.count == 2 { components.percentEncodedQuery = parts[1] }
        guard let url = components.url else { throw CustomerError(message: "Invalid request address.") }
        var request = URLRequest(url: url); request.timeoutInterval = 100
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("1", forHTTPHeaderField: "X-Elunora-Request")
        // Same authenticated contracts as the existing storefront. Origin is transport filtering, never authorization.
        request.setValue("https://www.atelierelunora.com", forHTTPHeaderField: "Origin")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body { request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await apiSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CustomerError(message: "Could not reach Atelier Elunora. Please retry.") }
        guard (200..<300).contains(http.statusCode) else {
            let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if http.statusCode == 401 { message = "Your connection expired. Reconnect through the security check." }
            let step = parts[0] == "experience" ? (body?["action"] as? String ?? "workspace") : parts[0].hasSuffix("/pricing") ? "pricing" : parts[0].hasSuffix("/checkout") ? "checkout" : "request"
            throw CustomerError(message: (error?["error"] as? String ?? "Could not complete the request. Please retry.") + " (\(step), \(http.statusCode))", status: http.statusCode)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func useAzureAccount() async {
        guard let auth = azureAuth else { return }
        let identity = auth.accountID?.uuidString
        if identity != session?.refresh_token {
            await stopCheckoutTransfers(); workspace = nil; uploads = [:]; pricing = nil; attempt = nil; attempts = [:]; galleryOrders = [:]; favorites = [:]; pendingCheckout = nil; clearPreviews(); clearHistory(); authGeneration = UUID()
        }
        guard let identity, let email = auth.email else { session = nil; accessRole = .unverified; return }
        // Token acquisition stays in MSAL. This session is an in-memory presentation
        // bridge for the original views, never a fabricated Azure access token.
        session = CustomerSession(access_token: "", refresh_token: identity, expires_at: 0, email: email)
        accessRole = auth.boothEnabled ? .owner : .customer
    }
    private func renew() async throws {
        if let auth = azureAuth {
            guard auth.accountID?.uuidString == session?.refresh_token else { throw CustomerError(message: "Sign in to your Azure account first.") }
            session?.access_token = try await auth.accessToken()
            return
        }
        guard let current = session else { throw CustomerError(message: "Connect your private workspace first.") }
        let generation = authGeneration
        guard current.expires_at < Date().timeIntervalSince1970 + 90 else { return }
        if refreshTask == nil { refreshTask = Task { try await self.raw("refresh", body: ["refresh_token": current.refresh_token], token: nil, as: CustomerSession.self) } }
        guard let task = refreshTask else { return }
        do { let refreshed = try await task.value; guard generation == authGeneration else { throw CancellationError() }; session = refreshed; refreshTask = nil; try persist() }
        catch { if generation == authGeneration { refreshTask = nil }; throw error }
    }
    private func call<T: Decodable>(_ path: String, _ body: [String: Any]? = nil, as type: T.Type) async throws -> T {
        let generation = authGeneration
        try await renew()
        let result = try await raw(path, body: body, token: session?.access_token, as: type)
        guard generation == authGeneration else { throw CancellationError() }
        return result
    }
    func accept(_ candidate: CustomerSession) async throws {
        guard !isAzure else { throw CustomerError(message: "Use the app’s Azure sign-in. Website sessions cannot connect to this build.") }
        guard !busy, candidate.access_token.count < 8192, !candidate.access_token.isEmpty, !candidate.refresh_token.isEmpty, candidate.refresh_token.count < 2049 else { throw CustomerError(message: "Finish the website security check or sign in first.") }
        let identity: Identity = try await raw("session", body: nil, token: candidate.access_token, as: Identity.self)

        // User changes never inherit another session's upload mappings.
        if session?.refresh_token != candidate.refresh_token { await stopCheckoutTransfers(); workspace = nil; uploads = [:]; pricing = nil; attempt = nil; attempts = [:]; galleryOrders = [:]; favorites = [:]; pendingCheckout = nil; clearPreviews(); clearHistory() }
        var verified = candidate; verified.email = identity.email
        refreshTask?.cancel(); refreshTask = nil; authGeneration = UUID(); accessRole = .unverified
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        session = verified; try persist()
        accessRole = AppAccessRole.verified(owner: identity.owner, aal: identity.aal)
        roleError = nil; customerPreview = false
    }
    func nativeProductCatalog() async throws -> NativeShopCatalog {
        try await raw("native-shop/catalog", body: nil, token: nil, as: NativeShopCatalog.self)
    }
    func prepareDeferredProduct(product: String, variant: String, reference: UUID) async throws -> NativeShopCheckout {
        try await call("native-shop/deferred-checkouts", ["version": 1, "product": product, "variant": variant, "reference": reference.uuidString, "consent": true], as: NativeShopCheckout.self)
    }
    func prepareNativeProduct(_ body: [String: Any]) async throws -> NativeShopCheckout {
        do { return try await call("native-shop/checkouts", body, as: NativeShopCheckout.self) }
        catch let error as CustomerError where error.status == 404 || error.status == 503 {
            throw CustomerError(message: "Ordering is temporarily unavailable. Your design is saved on this device; please try again shortly.", status: error.status)
        }
    }
    func loadPackPricing() async throws {
        guard isAzure else { try await connectWorkspace(); return }
        let generation = authGeneration
        var remote: PackPricing = try await raw("magnet-packs", body: nil, token: nil, as: PackPricing.self)
        guard generation == authGeneration else { throw CancellationError() }
        guard remote.currency == "USD", !remote.packs.isEmpty else { throw CustomerError(message: "Pack prices are unavailable. Please retry.") }
        remote.enabled = false; remote.verification = false
        pricing = remote
        if session != nil {
            struct Access: Decodable { let enabled: Bool; let verification: Bool }
            let access: Access = try await call("customer/checkout-access", as: Access.self)
            guard generation == authGeneration else { throw CancellationError() }
            remote.enabled = access.enabled; remote.verification = access.verification
            pricing = remote
        }
    }

    func connectWorkspace() async throws {
        guard !busy else { return }; busy = true; defer { busy = false; progress = "" }
        try await prepareWorkspace()
    }
    private func openWorkspace() async throws {
        progress = "Opening your private workspace…"
        let oldEvent = workspace?.eventId
        let studio: Studio = try await call("experience", ["action": "studio"], as: Studio.self)
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CustomerError(message: "Could not create a secure upload session.") }
        // Finished photos belong to the stable studio event. Pending reservations belong to the old upload session.
        uploads = oldEvent == studio.eventId ? uploads.filter { $0.value.photoId != nil } : [:]
        if oldEvent != studio.eventId { attempt = nil }
        workspace = Workspace(link: studio.link, eventId: studio.eventId, session: bytes.map { String(format: "%02x", $0) }.joined())
        try persist()
    }
    private func joinWorkspace() async throws {
        guard let workspace else { throw CustomerError(message: "Could not open your workspace.") }
        let _: EmptyReply = try await call("experience", ["action": "join", "link": workspace.link, "session": workspace.session, "consent": true], as: EmptyReply.self)
    }
    private func prepareWorkspace() async throws {
        if workspace == nil { try await openWorkspace() }
        do { try await joinWorkspace() }
        catch let error as CustomerError where error.status == 403 {
            // Website use can rotate the studio link; renew it once using the authenticated account.
            try await openWorkspace(); try await joinWorkspace()
        }
        guard let workspace else { throw CustomerError(message: "Could not open your workspace.") }
        let _: EmptyReply = try await call("experience", ["action": "claim", "session": workspace.session], as: EmptyReply.self)
        let pricingPath = "events/\(workspace.eventId)/pricing" + (isAzure ? "" : "?variant=52214866018592")
        let remote: PackPricing = try await call(pricingPath, as: PackPricing.self)
        guard remote.currency == "USD", !remote.packs.isEmpty else { throw CustomerError(message: "Magnet pricing is unavailable. Please retry.") }
        pricing = remote
    }
    func prepareCheckout(entries: [PhotoDraft], photos: [SavedPhoto], pack: MagnetPack, imageStore: PhotoStore, consent: Bool, orderId: String) async throws -> CheckoutReceipt {
        guard !busy else { throw CustomerError(message: "Please wait for the current request.") }
        guard consent, !entries.isEmpty, entries.count <= 50, entries.reduce(0, { $0 + $1.quantity }) == pack.count,
              entries.allSatisfy({ (1...12).contains($0.quantity) && (0...100).contains($0.x) && (0...100).contains($0.y) && (1...3).contains($0.zoom) }), Set(entries.map(\.id)).count == entries.count else { throw CustomerError(message: "Review your photos and choose exactly \(pack.count) magnets.") }
        let pending = PendingCustomerCheckout(entries: entries, pack: pack, orderId: orderId)
        guard pendingCheckout == nil || pendingCheckout == pending else { throw CustomerError(message: "Resume or cancel the saved checkout upload before starting a different selection.") }
        busy = true; defer { busy = false; progress = ""; activeCheckoutTransfer = nil }
        pendingCheckout = pending; try persist()
        try await prepareWorkspace()
        guard let workspace, let confirmed = pricing?.packs.first(where: { $0.variant == pack.variant }), confirmed == pack, pricing?.enabled == true else { throw CustomerError(message: "Pricing or availability changed. Review the current packs before checkout.") }
        var selection: [[String: Any]] = []
        for (index, draft) in entries.enumerated() {
            progress = "Uploading photo \(index + 1) of \(entries.count)…"
            guard let photo = photos.first(where: { $0.id == draft.id }) else { throw CustomerError(message: "A selected photo was removed. Review your selection.") }
            let staged = try await imageStore.uploadFile(photo)
            let resumingReservation = uploads[photo.id] != nil
            var receipt = uploads[photo.id] ?? UploadReceipt(requestId: UUID().uuidString.lowercased(), filename: staged.lastPathComponent)
            uploads[photo.id] = receipt; try persist()
            let transferID = "checkout-" + receipt.requestId
            if receipt.photoId == nil {
                // A PUT can reach storage even when its response or finalization is lost.
                // Probe finalization before asking storage for another signed upload URL.
                if resumingReservation {
                    do {
                        let done: Finished = try await call("experience", ["action": "finish", "session": workspace.session, "requestId": receipt.requestId], as: Finished.self)
                        guard ["approved", "received"].contains(done.status) else { throw CustomerError(message: "This photo is awaiting review. Retry after it has been approved.") }
                        receipt.photoId = done.photoId ?? receipt.reservedPhotoId
                        uploads[photo.id] = receipt; try persist()
                        fileTransfers.acknowledge(transferID)
                    } catch let error as CustomerError where error.status == 503 {
                        // A reservation with no stored original returns 503 from finish.
                        // Reserve with the same ID to resume that incomplete PUT below.
                    }
                }
            }
            if receipt.photoId == nil {
                let size = (try staged.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                guard size > 0, size <= 15 * 1024 * 1024 else { throw CustomerError(message: "Choose a smaller photo (15 MB maximum).") }
                let reservation: Reservation = try await call("experience", ["action": "reserve", "session": workspace.session, "requestId": receipt.requestId, "filename": receipt.filename, "mime": "image/jpeg", "bytes": size], as: Reservation.self)
                receipt.reservedPhotoId = reservation.photoId; uploads[photo.id] = receipt; try persist()
                if reservation.ready != true {
                    guard let address = reservation.uploadUrl, let url = URL(string: address), url.scheme == "https", url.host == base.host, url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
                          (isAzure ? url.path == "/api/uploads/" + receipt.requestId : url.path.hasPrefix("/storage/v1/object/upload/sign/gallery-originals/")) else { throw CustomerError(message: "Could not verify the private upload address.") }
                    var put = URLRequest(url: url); put.httpMethod = "PUT"; put.timeoutInterval = 120; put.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
                    if isAzure { try await renew(); put.setValue("Bearer " + (session?.access_token ?? ""), forHTTPHeaderField: "Authorization") }
                    activeCheckoutTransfer = transferID
                    let status = try await fileTransfers.upload(id: transferID, request: put, file: staged)
                    guard (200..<300).contains(status) || status == 409 else { throw CustomerError(message: "Photo upload interrupted. Retry to resume your saved selection.") }
                    let done: Finished = try await call("experience", ["action": "finish", "session": workspace.session, "requestId": receipt.requestId], as: Finished.self)
                    guard ["approved", "received"].contains(done.status) else { throw CustomerError(message: "This photo is awaiting review. Retry after it has been approved.") }
                }
                receipt.photoId = reservation.photoId; uploads[photo.id] = receipt; try persist()
                fileTransfers.acknowledge(transferID); activeCheckoutTransfer = nil
            }
            guard let id = receipt.photoId else { throw CustomerError(message: "Could not confirm the uploaded photo.") }
            selection.append(try draft.selectionPayload(photoID:id))
        }
        var receipt = try await finishSelection(eventId: workspace.eventId, selection: selection, pack: pack, orderId: orderId)
        receipt.eventId = workspace.eventId; receipt.draft = OrderDraft(orderId: orderId, count: pack.count, items: entries, consent: false); receipt.localPhotos = true
        saveReceipt(receipt)
        pendingCheckout = nil; try persist()
        return receipt
    }
    func resumeCheckout(imageStore: PhotoStore) async throws -> CheckoutReceipt {
        guard let pending = pendingCheckout else { throw CustomerError(message: "No checkout upload is pending.") }
        return try await prepareCheckout(entries: pending.entries, photos: imageStore.photos, pack: pending.pack, imageStore: imageStore, consent: true, orderId: pending.orderId)
    }
    func cancelPendingCheckout() async throws {
        guard !busy else { throw CustomerError(message: "Wait for the current request before cancelling.") }
        // Cancellation stops unfinished file transfers. Photos already received by the
        // private workspace remain there; it never cancels a Shopify order.
        busy = true; defer { busy = false }
        await stopCheckoutTransfers()
        pendingCheckout = nil; try persist()
    }
    private func stopCheckoutTransfers() async {
        for receipt in uploads.values where receipt.photoId == nil {
            await fileTransfers.cancel(prefix: "checkout-" + receipt.requestId)
            fileTransfers.acknowledge("checkout-" + receipt.requestId)
        }
    }
    private func finishSelection(eventId: String, selection: [[String: Any]], pack: MagnetPack, orderId: String) async throws -> CheckoutReceipt {
        attempt = attempts[eventId] ?? attempt
        progress = "Saving your reviewed selection…"
        let previous: SelectionState = try await call("events/\(eventId)/selection", as: SelectionState.self)
        let fingerprintData = try JSONSerialization.data(withJSONObject: ["event": eventId, "order": orderId, "pack": pack.variant, "items": selection], options: .sortedKeys)
        let fingerprint = SHA256.hash(data: fingerprintData).map { String(format: "%02x", $0) }.joined()
        let matches = previous.items?.count == selection.count && (previous.items ?? []).enumerated().allSatisfy { index, item in
            let expected = selection[index]
            return item.photoId == (expected["photoId"] as? String) && item.quantity == (expected["quantity"] as? Int) && item.x == (expected["x"] as? Double) && item.y == (expected["y"] as? Double) && item.zoom == (expected["zoom"] as? Double) && ((try? item.border?.payload()) as NSDictionary?) == (expected["border"] as? NSDictionary)
        }
        let revision: Int
        if let attempt, attempt.fingerprint == fingerprint, attempt.revision == previous.revision, matches {
            if let receipt = attempt.receipt {
                guard receipt.checkoutCompletion == nil,
                      !checkouts.contains(where: { $0.reference == receipt.reference && $0.checkoutCompletion != nil }) else {
                    throw CustomerError(message: "This checkout is complete. Check order status or start a new order.")
                }
                return receipt
            }
            revision = previous.revision
        }
        else {
            // Persist the expected revision before the write. An interrupted response can be recovered with GET.
            attempt = CheckoutAttempt(fingerprint: fingerprint, revision: previous.revision + 1); attempts[eventId] = attempt; try persist()
            let saved: SelectionState = try await call("events/\(eventId)/selection", ["revision": previous.revision, "items": selection], as: SelectionState.self)
            revision = saved.revision
        }
        progress = "Preparing secure checkout…"
        let checkout: CheckoutReceipt = try await call("events/\(eventId)/checkout", ["revision": revision, "count": pack.count, "cents": pack.cents, "variant": pack.variant], as: CheckoutReceipt.self)
        guard let url = URL(string: checkout.checkoutUrl), url.scheme == "https", url.user == nil, url.password == nil,
              ["v0j63n-ms.myshopify.com", "www.atelierelunora.com", "atelierelunora.com"].contains(url.host ?? "") else { throw CustomerError(message: "Checkout returned an unexpected address.") }
        attempt?.receipt = checkout; attempts[eventId] = attempt; try persist()
        saveReceipt(checkout)
        return checkout
    }
    func connectAnonymous(captcha: String) async throws {
        let candidate: CustomerSession = try await raw("shop-session", body: ["captchaToken": captcha], token: nil, as: CustomerSession.self)
        try await accept(candidate)
    }
    func signIn(email: String, password: String, captcha: String) async throws {
        let candidate: CustomerSession = try await raw("password-login", body: ["email": email, "password": password, "captchaToken": captcha], token: nil, as: CustomerSession.self)
        try await accept(candidate)
    }
    func requestCode(email: String, captcha: String) async throws {
        let _: EmptyReply = try await raw("login", body: ["email": email, "captchaToken": captcha], token: nil, as: EmptyReply.self)
    }
    func verifyCode(email: String, code: String) async throws {
        let candidate: CustomerSession = try await raw("verify", body: ["email": email, "token": code], token: nil, as: CustomerSession.self)
        try await accept(candidate)
    }
    func saveGalleryDraft(_ draft: OrderDraft, eventId: String) {
        galleryOrders[eventId] = draft
        do { try persist() } catch { message = "Could not save the gallery draft. Please retry." }
    }
    func toggleGalleryPhoto(_ photoId: String, eventId: String) {
        var draft = galleryOrders[eventId] ?? OrderDraft()
        if draft.items.contains(where: { $0.id == photoId }) { draft.items.removeAll { $0.id == photoId } }
        else if draft.items.count < 50 { draft.items.append(PhotoDraft(id: photoId)) }
        saveGalleryDraft(draft, eventId: eventId)
    }
    func galleryPricing(_ eventId: String) async throws -> PackPricing {
        try await call("events/\(eventId)/pricing", as: PackPricing.self)
    }
    func checkoutGallery(eventId: String, draft: OrderDraft, pack: MagnetPack) async throws -> CheckoutReceipt {
        guard !busy, draft.checkoutCompletion == nil, draft.consent, !draft.items.isEmpty, draft.items.count <= 50,
              Set(draft.items.map(\.id)).count == draft.items.count,
              draft.items.reduce(0, { $0 + $1.quantity }) == pack.count,
              draft.items.allSatisfy({ UUID(uuidString: $0.id) != nil && (1...12).contains($0.quantity) && (0...100).contains($0.x) && (0...100).contains($0.y) && (1...3).contains($0.zoom) }) else { throw CustomerError(message: "Review your selection and choose exactly \(pack.count) magnets.") }
        busy = true; defer { busy = false; progress = "" }
        let prices = try await galleryPricing(eventId)
        guard prices.enabled, prices.packs.contains(pack) else { throw CustomerError(message: "Pricing or availability changed. Refresh the packs.") }
        let selection: [[String: Any]] = try draft.items.map { try $0.selectionPayload() }
        var receipt = try await finishSelection(eventId: eventId, selection: selection, pack: pack, orderId: draft.orderId)
        receipt.eventId = eventId; receipt.draft = draft; receipt.draft?.consent = false; receipt.localPhotos = false
        saveReceipt(receipt)
        return receipt
    }
    func clearPreviews() {
        previewCache.removeAllObjects(); previewTimes = [:]; previewTasks.values.forEach { $0.cancel() }; previewTasks = [:]; previewVersion += 1
    }
    func assignedGalleries() async throws -> [AssignedGallery] {
        guard session?.email?.isEmpty == false else { throw CustomerError(message: "Sign in with the email that received your gallery invitation.") }
        let result: GalleryListReply = try await call("events", as: GalleryListReply.self)
        return result.events
    }
    func galleryDetail(_ id: String) async throws -> GalleryDetailReply {
        guard UUID(uuidString: id) != nil else { throw CustomerError(message: "Gallery unavailable.") }
        return try await call("events/\(id)", as: GalleryDetailReply.self)
    }
    private let previewSession = URLSession(configuration: .ephemeral)
    func galleryPreview(eventId: String, photoId: String) async throws -> UIImage {
        let key = "\(session?.email ?? ""):\(eventId):\(photoId)"
        if let date = previewTimes[key], Date().timeIntervalSince(date) < 60, let image = previewCache.object(forKey: key as NSString) { return image }
        if let task = previewTasks[key] { return try await task.value }
        let generation = previewVersion
        let task = Task { try await self.fetchGalleryPreview(eventId: eventId, photoId: photoId) }
        previewTasks[key] = task
        defer { if generation == previewVersion { previewTasks[key] = nil } }
        let image = try await task.value
        guard generation == previewVersion else { throw CancellationError() }
        previewCache.totalCostLimit = 40 * 1024 * 1024
        previewTimes[key] = Date()
        previewCache.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 4))
        return image
    }
    private func fetchGalleryPreview(eventId: String, photoId: String) async throws -> UIImage {
        guard UUID(uuidString: eventId) != nil, UUID(uuidString: photoId) != nil else { throw CustomerError(message: "Photo unavailable.") }
        try await renew()
        var request = URLRequest(url: base.appendingPathComponent("events/\(eventId)/photos/\(photoId)"), cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 45
        request.setValue("https://www.atelierelunora.com", forHTTPHeaderField: "Origin")
        request.setValue("1", forHTTPHeaderField: "X-Elunora-Request")
        request.setValue("Bearer " + (session?.access_token ?? ""), forHTTPHeaderField: "Authorization")
        let (data, response) = try await previewSession.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType?.hasPrefix("image/") == true, let image = UIImage(data: data) else {
            throw CustomerError(message: "Photo unavailable. Refresh the gallery or check your connection.")
        }
        return image
    }
    private func saveReceipt(_ receipt: CheckoutReceipt) {
        var receipt = receipt
        if let completed = checkouts.first(where: { $0.reference == receipt.reference })?.checkoutCompletion {
            receipt.checkoutCompletion = completed
        }
        checkouts.removeAll { $0.reference == receipt.reference }; checkouts.insert(receipt, at: 0)
        guard restoresSavedSession else { return }
        do { try JSONEncoder().encode(Array(checkouts.prefix(30))).write(to: historyURL, options: [.atomic, .completeFileProtection]) }
        catch { message = "Could not save checkout history. Your selection is still saved securely." }
    }
    func completeCheckout(_ receipt: CheckoutReceipt, imageStore: PhotoStore? = nil) {
        var completed = checkouts.first { $0.reference == receipt.reference } ?? receipt
        completed.checkoutCompletion = completed.checkoutCompletion ?? CheckoutCompletion(reference: receipt.reference)
        completed.draft?.finishCheckout(reference: receipt.reference)
        saveReceipt(completed)
        if completed.localPhotos == true, let imageStore, imageStore.order.orderId == completed.draft?.orderId {
            imageStore.order.finishCheckout(reference: receipt.reference)
        }
        if completed.localPhotos == false, let event = completed.eventId,
           var draft = galleryOrders[event], draft.orderId == completed.draft?.orderId {
            draft.finishCheckout(reference: receipt.reference); galleryOrders[event] = draft
        }
        if attempt?.receipt?.reference == receipt.reference { attempt?.receipt = completed }
        for event in Array(attempts.keys) where attempts[event]?.receipt?.reference == receipt.reference {
            attempts[event]?.receipt = completed
        }
        do { try persist() } catch { message = "Could not save checkout completion. Keep this screen open and try again." }
    }
    func isFavorite(_ id: String, eventId: String) -> Bool { favorites[eventId]?.contains(id) == true }
    func toggleFavorite(_ id: String, eventId: String) {
        let previous = favorites
        if isFavorite(id, eventId: eventId) { favorites[eventId]?.remove(id) }
        else { favorites[eventId, default: []].insert(id) }
        do { try persist() } catch { favorites = previous; message = "Could not save favorite. Retry when the phone is unlocked." }
    }
    func customerOrders() async throws -> [VerifiedCustomerOrder] {
        let reply: CustomerOrdersReply = try await call("customer/orders", as: CustomerOrdersReply.self)
        return reply.orders
    }
    func downloadOriginal(eventId: String, photo: GalleryPhoto) async throws -> URL {
        guard UUID(uuidString: eventId) != nil, UUID(uuidString: photo.id) != nil, photo.hasOriginal == true else { throw CustomerError(message: "Original download is unavailable.") }
        let generation = authGeneration
        try await renew()
        var request = URLRequest(url: base.appendingPathComponent("events/\(eventId)/photos/\(photo.id)/original"), cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + (session?.access_token ?? ""), forHTTPHeaderField: "Authorization")
        request.setValue("1", forHTTPHeaderField: "X-Elunora-Request")
        request.setValue("https://www.atelierelunora.com", forHTTPHeaderField: "Origin")
        let (temporary, response) = try await previewSession.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard generation == authGeneration else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.mimeType?.hasPrefix("image/") == true else { throw CustomerError(message: "Original unavailable. Refresh your gallery or check your access.") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (photo.filename as NSString).lastPathComponent
        let target = folder.appendingPathComponent(name.isEmpty || name == "." || name == ".." ? "photo.jpg" : name)
        try FileManager.default.moveItem(at: temporary, to: target)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
        return target
    }
    private func clearHistory() { checkouts = []; if restoresSavedSession { try? FileManager.default.removeItem(at: historyURL) } }
    func signOut() async throws {
        guard !busy else { return }
        if let auth = azureAuth { await auth.signOutOwner(); await useAzureAccount(); return }
        do {
            try await renew()
            if let session { let _: EmptyReply = try await raw("logout", body: ["refresh_token": session.refresh_token], token: session.access_token, as: EmptyReply.self) }
        } catch let error as CustomerError where error.status == 401 {
            // A revoked/expired session can still be removed from this device.
        }
        await stopCheckoutTransfers()
        UserDefaults.standard.set(false, forKey: "ownerBoothActive")
        refreshTask?.cancel(); refreshTask = nil; authGeneration = UUID(); accessRole = .unverified; roleError = nil; customerPreview = false
        connectionStore?.clear(); session = nil; workspace = nil; uploads = [:]; pricing = nil; attempt = nil; attempts = [:]; galleryOrders = [:]; favorites = [:]; pendingCheckout = nil; clearPreviews(); clearHistory()
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

extension CommerceModel {
    func checkAccess() async {
        guard session != nil else { accessRole = .unverified; roleError = nil; return }
        let generation = authGeneration
        do {
            let identity: Identity = try await call("session", as: Identity.self)
            guard generation == authGeneration else { return }
            accessRole = AppAccessRole.verified(owner: identity.owner, aal: identity.aal)
            roleError = nil
            if !identity.owner { customerPreview = false }
        } catch {
            guard generation == authGeneration else { return }
            accessRole = .unverified; roleError = error.localizedDescription; customerPreview = false
        }
    }
    func ownerMFAStatus() async throws -> OwnerMFAStatus {
        let result: OwnerMFAStatus = try await call("mfa/status", as: OwnerMFAStatus.self)
        guard result.owner else { accessRole = .customer; throw CustomerError(message: "Owner access is required.") }
        return result
    }
    func verifyOwner(factorID: String, code: String) async throws {
        guard UUID(uuidString: factorID) != nil, code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw CustomerError(message: "Enter the six-digit authenticator code.") }
        let generation = authGeneration
        let result: CustomerSession = try await call("mfa/verify", ["factorId": factorID, "code": code], as: CustomerSession.self)
        let identity: Identity = try await raw("session", body: nil, token: result.access_token, as: Identity.self)
        guard generation == authGeneration, identity.owner, identity.aal == "aal2", identity.email?.lowercased() == session?.email?.lowercased() else { throw CustomerError(message: "Could not verify this owner session.") }
        var verified = result; verified.email = identity.email
        refreshTask?.cancel(); refreshTask = nil; authGeneration = UUID()
        session = verified; try persist(); accessRole = .owner; roleError = nil
    }
    private func requireOwner() async throws {
        let identity: Identity = try await call("session", as: Identity.self)
        accessRole = AppAccessRole.verified(owner: identity.owner, aal: identity.aal)
        guard accessRole == .owner else { throw CustomerError(message: "Verify your owner authenticator to continue.") }
    }
    func ownerEvents() async throws -> [OwnerEvent] {
        try await requireOwner()
        let reply: OwnerEventsReply = try await call("owner", as: OwnerEventsReply.self)
        return reply.events.filter { $0.active && $0.deleted_at == nil && $0.purge_started_at == nil }
    }
    func createCaptureStation(eventID: String) async throws -> OwnerStationReply {
        guard UUID(uuidString: eventID) != nil else { throw CustomerError(message: "Select a valid event.") }
        try await requireOwner()
        return try await call("owner/station/" + eventID, ["action": "create", "purpose": "capture"], as: OwnerStationReply.self)
    }
}

extension CommerceModel {
    func claimBoothPhoto(_ token: String) async throws -> BoothClaimReply {
        try await call("customer/booth/claim", ["token": token], as: BoothClaimReply.self)
    }
    func loadBoothPhotos() async throws -> BoothPhotosReply {
        try await call("customer/booth/photos", as: BoothPhotosReply.self)
    }

    func boothPhotoData(_ id: String, original: Bool = false) async throws -> Data {
        guard UUID(uuidString: id) != nil else { throw CustomerError(message: "Photo unavailable.") }
        let generation = authGeneration
        try await renew()
        var request = URLRequest(url: base.appendingPathComponent("customer/booth/photos/\(id)/\(original ? "original" : "preview")"))
        request.setValue("1", forHTTPHeaderField: "X-Elunora-Request")
        request.setValue("https://www.atelierelunora.com", forHTTPHeaderField: "Origin")
        request.setValue("Bearer \(session?.access_token ?? "")", forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let configuration = URLSessionConfiguration.ephemeral; configuration.httpShouldSetCookies = false
        let taskSession = URLSession(configuration: configuration); defer { taskSession.finishTasksAndInvalidate() }
        let (data, response) = try await taskSession.data(for: request)
        try Task.checkCancellation()
        guard generation == authGeneration else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.mimeType == "image/jpeg", data.count <= (original ? 25 * 1024 * 1024 : 1024 * 1024) else { throw CustomerError(message: "Photo unavailable. Refresh or check your invitation access.") }
        return data
    }
}

extension CommerceModel {
    func eventOverlayLibrary(eventID:String,data:Data?) async throws -> EventBoothOverlayLibrary {
        let body = try data.map{try JSONSerialization.jsonObject(with:$0) as! [String:Any]}
        return try await call("events/"+eventID+"/booth-overlays",body,as:EventBoothOverlayLibrary.self)
    }
}
