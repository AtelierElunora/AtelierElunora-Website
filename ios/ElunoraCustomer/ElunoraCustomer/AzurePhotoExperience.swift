import SwiftUI
import PhotosUI
import ImageIO
import AVFoundation
import Security
import CryptoKit

enum AzureInvitationLink {
    static func token(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil { return value }
        guard let parts = URLComponents(string: value), parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let items: [URLQueryItem]
        if parts.scheme == "elunoraazureproduction", parts.host == "claim", parts.path.isEmpty, parts.fragment == nil {
            items = parts.queryItems ?? []
        } else if parts.scheme == "https", parts.host == "api-elunora-production-nvo32m3ban2cc.azurewebsites.net", parts.path == "/api/invitation", parts.query == nil, let fragment = parts.fragment {
            items = URLComponents(string: "https://local.invalid/?" + fragment)?.queryItems ?? []
        } else { return nil }
        guard items.count == 1, items[0].name == "token", let token = items[0].value,
              token.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else { return nil }
        return token
    }
}

// Invitation secrets never go into UserDefaults or browser storage. This is a
// device-only, app-private item, separate from MSAL's account/token cache.
struct AzurePendingInvitationStore {
    let service: String
    init(service: String = "com.atelierelunora.azureproduction.pending-invitation") { self.service = service }
    private struct Saved: Codable { let token: String; let receivedAt: Date }
    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: "pending-photo"] }
    func load(now: Date = Date()) -> String? {
        var request = query; request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        guard now.timeIntervalSince(saved.receivedAt) < 14 * 86400, now >= saved.receivedAt,
              AzureInvitationLink.token(saved.token) == saved.token else { clear(); return nil }
        return saved.token
    }
    @discardableResult func save(_ token: String, receivedAt: Date = Date()) -> Bool {
        guard AzureInvitationLink.token(token) == token,
              let data = try? JSONEncoder().encode(Saved(token: token, receivedAt: receivedAt)) else { return false }
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        return SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }
    func clear() { SecItemDelete(query as CFDictionary) }
}

struct AzurePhotoFailure: LocalizedError {
    let text: String
    let status: Int?
    init(_ text: String, status: Int? = nil) { self.text = text; self.status = status }
    var errorDescription: String? { text }
    static func message(for code: String?, status: Int) -> AzurePhotoFailure {
        Self(displayMessage(for: code, status: status).text, status: status)
    }
    private static func displayMessage(for code: String?, status: Int) -> AzurePhotoFailure {
        switch code {
        case "card_set_printing_unavailable": return Self("Card-set printing is not enabled yet.")
        case "card_set_proof_changed": return Self("The proof changed on another device. Refresh and review both saved files.")
        case "card_set_proof_not_ready": return Self("Check the payment, preparation status and proof approval before printing.")
        case "customer_proof_approval_required": return Self("Record the customer's approval of both saved proof files before printing.")
        case "invalid_card_set_details": return Self("Check the card wording and field lengths before saving the proof.")
        case "print_dimensions_invalid": return Self("Use a 750 by 750 magnet image and a 1500 by 2100 backing card image.")
        case "event_setup_changed_refresh": return Self("This setup changed on another device, or the preset limit was reached. Refresh before saving again.",status:status)
        case "pause_before_event_setup": return Self("Pause automatic printing before changing this event setup.",status:status)
        case "event_setup_unavailable": return Self("This gallery is no longer available for preparation. Refresh your events.",status:status)
        case "event_setup_request_conflict": return Self("This request cannot be reused for different settings. Refresh the event and try again.",status:status)
        case "invalid_event_setup", "three_photos_required_for_gif": return Self("Check the names, date caption and booth options. GIFs need a three-photo session.",status:status)
        case "print_state_changed_refresh_and_review": return Self("This print job changed or already started. Refresh and review it before making another request.")
        case "print_request_conflict": return Self("This request does not match its saved print change. Refresh the job and review it again.")
        case "physical_print_review_required": return Self("Check the physical print before confirming completion or requesting more copies.")
        case "copies_exceed_selected_paper": return Self("Choose fewer copies or a larger paper layout.")
        case "invitation_unavailable": return Self("This invitation is expired, revoked, already claimed, or belongs to a different email. Sign in with the email used at the booth.")
        case "email_claim_required": return Self("Your sign-in does not include an email claim. Sign out and continue with email again.")
        case "delivery_resend_unavailable": return Self("This attempt cannot be resent. Refresh delivery status and review the reason.")
        case "email_delivery_paused": return Self("Email sending is paused in this environment.")
        case "preparation_changed": return Self("Preparation changed in another window. Refresh this order and review its latest status before saving again.")
        case "invalid_preparation": return Self("Choose a preparation status and keep the internal note within 1,000 characters.")
        case "cleanup_started": return Self("This gallery is being permanently deleted. Preparation can no longer be changed.")
        case "order_photo_unavailable": return Self("This order photo is no longer available. Refresh the order and review its gallery.")
        case "owner_booth_required": return Self("This account does not have owner booth access.")
        case "owner_verification_required": return Self("Verify a fresh authenticator code to continue using owner controls.")
        case "authenticator_code_invalid_or_used": return Self("This code is incorrect or has already been used. Wait for the next code in your authenticator, then try again.")
        case "owner_attempts_limited": return Self("Too many attempts. Wait fifteen minutes before trying again.")
        case "authenticator_setup_expired": return Self("This setup key has expired. Wait fifteen minutes from when setup began, then request a new key.")
        case "authenticator_already_enrolled": return Self("Your authenticator is already connected. Enter its current six-digit code.")
        case "authenticator_setup_required": return Self("Set up your authenticator before verifying owner access.")
        case "owner_verification_not_enabled", "owner_verification_unconfigured": return Self("Azure owner verification is not ready yet. Please try again after setup is complete.")
        case "consent_required": return Self("Ask the customer to agree to receive their photo invitation.")
        case "invalid_contact": return Self("Enter a valid email or an international phone number beginning with +.")
        case "photo_not_found": return Self("This photo is no longer available to your account.")
        case "prototype_photo_limit": return Self("Your account allows 100 photos. Remove a photo before uploading another.")
        case "photo_too_large", "invalid_jpeg": return Self("This photo could not be prepared for upload. Please choose another photo.")
        default: return Self(status == 401 ? "Your sign-in needs to be renewed. Sign out and continue with email again." : "We couldn’t complete the request. Check your connection and try again.")
        }
    }
}
struct AzureAPIError: Decodable { let error: String }
struct AzurePrivatePhoto: Decodable, Identifiable {
    let id: UUID
    let createdAt: String
    let owned: Bool
}
struct AzurePhotoInvitation: Decodable {
    let id: UUID
    let link: String
    let channel: String
    let deliveryStatus: String
    let claimingAvailable: Bool
}

enum AzureGalleryPhotoIdentity {
    static func id(localID: String, accountID: UUID) -> UUID {
        let bytes = SHA256.hash(data: Data(("private-gallery-v1:" + accountID.uuidString + ":" + localID).utf8))
        let hex = bytes.prefix(16).map { String(format: "%02x", $0) }.joined()
        let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { range in
            String(hex.dropFirst(range.lowerBound).prefix(range.count))
        }
        return UUID(uuidString: parts.joined(separator: "-"))!
    }
}

@MainActor
final class AzurePhotosModel: ObservableObject {
    @Published private(set) var photos: [AzurePrivatePhoto] = []
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var hasPendingUpload = false
    @Published private(set) var syncingPhotoID: UUID?
    @Published private(set) var syncedPhotoIDs: Set<UUID> = []
    @Published private(set) var waitingPhotoCount = 0
    private var localCandidates: [SavedPhoto] = []
    private let accountProvider: (() -> UUID?)?
    private let requestOverride: ((String, String, Data?, [String: String]) async throws -> Data)?
    private let pendingDirectory: URL?
    @Published var invitationInput = ""
    let auth: AzureSignInModel
    private struct Pending: Codable { let id: UUID; let data: Data }
    private var pending: Pending?
    private var sessionGeneration = UUID()
    private let invitationStore: AzurePendingInvitationStore
    init(auth: AzureSignInModel, invitationStore: AzurePendingInvitationStore = AzurePendingInvitationStore(),
         accountProvider: (() -> UUID?)? = nil,
         request: ((String, String, Data?, [String: String]) async throws -> Data)? = nil,
         pendingDirectory: URL? = nil) {
        self.auth = auth; self.invitationStore = invitationStore; self.accountProvider = accountProvider
        requestOverride = request; self.pendingDirectory = pendingDirectory
        invitationInput = invitationStore.load() ?? ""
    }
    private var currentAccountID: UUID? { accountProvider.map { $0() } ?? auth.accountID }
    private func photoRequest(path: String, method: String = "GET", data: Data? = nil, headers: [String: String] = [:]) async throws -> Data {
        if let requestOverride { return try await requestOverride(path, method, data, headers) }
        return try await auth.authenticatedRequest(path: path, method: method, data: data, headers: headers)
    }
    private func updateWaitingCount() {
        guard let account = currentAccountID else { waitingPhotoCount = 0; return }
        waitingPhotoCount = localCandidates.filter { !syncedPhotoIDs.contains(AzureGalleryPhotoIdentity.id(localID: $0.id, accountID: account)) }.count
    }
    func syncStatus(for photo: SavedPhoto) -> String {
        guard let account = currentAccountID else { return "Sign in to sync" }
        let id = AzureGalleryPhotoIdentity.id(localID: photo.id, accountID: account)
        return syncedPhotoIDs.contains(id) ? "In your gallery" : syncingPhotoID == id ? "Syncing to your gallery…" : "Waiting to sync"
    }
    func syncLocalPhotos(_ candidates: [SavedPhoto], accountID: UUID) async {
        guard currentAccountID == accountID else { return }
        localCandidates = candidates
        updateWaitingCount()
        guard !busy else { return }
        restorePending()
        guard hasPendingUpload || waitingPhotoCount > 0 else { return }
        let generation = sessionGeneration
        let current = { generation == self.sessionGeneration && self.currentAccountID == accountID && !Task.isCancelled }
        busy = true
        defer { if generation == sessionGeneration { busy = false; syncingPhotoID = nil; updateWaitingCount() } }
        restorePending()
        do {
            try await loadPhotos()
            guard current() else { return }
            while current() {
                if pending == nil {
                    guard let photo = localCandidates.first(where: { !syncedPhotoIDs.contains(AzureGalleryPhotoIdentity.id(localID: $0.id, accountID: accountID)) }) else { break }
                    let id = AzureGalleryPhotoIdentity.id(localID: photo.id, accountID: accountID)
                    syncingPhotoID = id
                    let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: photo.url) }.value
                    guard current() else { return }
                    let prepared = try Self.preparePrivateJPEG(data)
                    let next = Pending(id: id, data: prepared)
                    guard let url = queueURL else { throw AzurePhotoFailure("Could not save your pending photo.") }
                    try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtection])
                    pending = next; hasPendingUpload = true
                }
                guard let next = pending else { break }
                syncingPhotoID = next.id
                let pendingURL = queueURL
                _ = try await photoRequest(path: "customer/photos", method: "POST", data: next.data, headers: ["Content-Type": "image/jpeg", "X-Photo-ID": next.id.uuidString.lowercased()])
                guard current() else { return }
                if let pendingURL { try FileManager.default.removeItem(at: pendingURL) }
                pending = nil; hasPendingUpload = false; syncedPhotoIDs.insert(next.id); updateWaitingCount()
            }
            guard current() else { return }
            try await loadPhotos()
            if current() { message = waitingPhotoCount == 0 ? "Your photos are synced to your private gallery." : nil }
        } catch {
            guard current() else { return }
            message = "Your photos are saved on this phone. Gallery sync will retry. " + error.localizedDescription
        }
    }
    static func preparePrivateJPEG(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary) else { throw AzurePhotoFailure("Could not read this photo.") }
        guard let jpeg = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.82), jpeg.count <= 2 * 1024 * 1024 else { throw AzurePhotoFailure("Could not prepare this photo.") }
        return jpeg
    }

    private var queueURL: URL? {
        guard let id = currentAccountID else { return nil }
        let directory = pendingDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AzurePending", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = directory; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        return directory.appendingPathComponent(id.uuidString + ".json")
    }
    private func restorePending() {
        if let url = queueURL, let data = try? Data(contentsOf: url) { pending = try? JSONDecoder().decode(Pending.self, from: data) }
        hasPendingUpload = pending != nil
    }
    func clearSession() { sessionGeneration = UUID(); photos = []; pending = nil; hasPendingUpload = false; message = nil; busy = false; localCandidates = []; syncedPhotoIDs = []; syncingPhotoID = nil; waitingPhotoCount = 0 }
    private func loadPhotos() async throws {
        let generation = sessionGeneration
        struct Envelope: Decodable { let photos: [AzurePrivatePhoto] }
        let data = try await photoRequest(path: "customer/photos")
        guard generation == sessionGeneration else { throw CancellationError() }
        photos = try JSONDecoder().decode(Envelope.self, from: data).photos
        syncedPhotoIDs.formUnion(photos.map(\.id)); updateWaitingCount()
    }
    func refresh() async {
        guard !busy else { return }; let generation = sessionGeneration; busy = true; defer { if generation == sessionGeneration { busy = false } }
        restorePending()
        do { try await loadPhotos(); if generation == sessionGeneration { message = nil } } catch { if generation == sessionGeneration { message = error.localizedDescription } }
    }
    func uploadImported(_ data: Data, id: UUID = UUID()) async {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary) else {
            message = "Could not read this photo."; return
        }
        await uploadCaptured(UIImage(cgImage: thumbnail), id: id)
    }
    func uploadCaptured(_ image: UIImage, id: UUID = UUID()) async {
        guard !busy, pending == nil else { return }
        let factor = min(1, 1024 / max(image.size.width, image.size.height))
        let size = CGSize(width: max(1, image.size.width * factor), height: max(1, image.size.height * factor))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let prepared = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(origin: .zero, size: size)); image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = prepared.jpegData(compressionQuality: 0.82), data.count <= 2 * 1024 * 1024, let url = queueURL else { message = "Could not prepare this photo."; return }
        let upload = Pending(id: id, data: data)
        do { try JSONEncoder().encode(upload).write(to: url, options: [.atomic, .completeFileProtection]) }
        catch { message = "Could not save your photo on this phone. Please try again."; return }
        pending = upload; hasPendingUpload = true
        await retryUpload()
    }
    func retryUpload() async {
        guard !busy, let pending else { return }; let generation = sessionGeneration, pendingURL = queueURL; busy = true; defer { if generation == sessionGeneration { busy = false } }
        do {
            _ = try await photoRequest(path: "customer/photos", method: "POST", data: pending.data, headers: ["Content-Type": "image/jpeg", "X-Photo-ID": pending.id.uuidString.lowercased()])
            guard generation == sessionGeneration else { return }
            if let url = pendingURL { try? FileManager.default.removeItem(at: url) }
            self.pending = nil; hasPendingUpload = false
            try await loadPhotos(); message = "Photo uploaded privately."
        } catch {
            guard generation == sessionGeneration else { return }
            message = (hasPendingUpload ? "Your photo is saved on this phone. " : "Your photo uploaded, but the list could not refresh. ") + error.localizedDescription
        }
    }
    func discardPending() {
        guard !busy else { return }; if let url = queueURL { try? FileManager.default.removeItem(at: url) }
        pending = nil; hasPendingUpload = false; message = nil
    }
    func image(for photo: AzurePrivatePhoto) async throws -> UIImage {
        let data = try await photoRequest(path: "customer/photos/" + photo.id.uuidString.lowercased())
        guard let image = UIImage(data: data) else { throw AzurePhotoFailure("Could not load this photo.") }; return image
    }
    func remove(_ photo: AzurePrivatePhoto) async {
        guard !busy else { return }; let generation = sessionGeneration; busy = true; defer { if generation == sessionGeneration { busy = false } }
        do { _ = try await photoRequest(path: "customer/photos/" + photo.id.uuidString.lowercased(), method: "DELETE"); try await loadPhotos(); message = "Photo removed." }
        catch { message = error.localizedDescription }
    }
    @discardableResult func receiveInvitation(_ url: URL) -> Bool {
        guard let token = AzureInvitationLink.token(url.absoluteString) else { return false }
        invitationInput = token
        if !invitationStore.save(token) { message = "Keep your invitation link. It could not be saved for sign-in on this phone." }
        return true
    }
    func rememberInvitation() {
        guard let token = AzureInvitationLink.token(invitationInput) else { return }
        if invitationStore.load() == token { return }
        if !invitationStore.save(token) { message = "Keep your invitation link. It could not be saved on this phone." }
    }
    func forgetInvitation() { invitationStore.clear(); invitationInput = ""; message = nil }
    func claim() async {
        guard !busy else { return }
        guard let token = AzureInvitationLink.token(invitationInput) else { message = "Paste a valid photo invitation link or code."; return }
        rememberInvitation()
        busy = true; defer { busy = false }
        do {
            _ = try await photoRequest(path: "customer/invitations/claim", method: "POST", data: JSONSerialization.data(withJSONObject: ["token": token]), headers: ["Content-Type": "application/json"])
            forgetInvitation()
            do { try await loadPhotos(); message = "Your booth photo is now in your account." }
            catch { message = "Your booth photo was added. The list could not refresh; tap Refresh photos when your connection returns." }
        } catch { message = error.localizedDescription }
    }
    func invite(photo: AzurePrivatePhoto, channel: String, recipient: String, consent: Bool) async throws -> AzurePhotoInvitation {
        struct Envelope: Decodable { let invitation: AzurePhotoInvitation }
        let data = try JSONSerialization.data(withJSONObject: ["photoId": photo.id.uuidString.lowercased(), "channel": channel, "recipient": recipient, "consent": consent])
        let response = try await photoRequest(path: "booth/invitations", method: "POST", data: data, headers: ["Content-Type": "application/json"])
        return try JSONDecoder().decode(Envelope.self, from: response).invitation
    }
    func revoke(_ invitation: AzurePhotoInvitation) async throws {
        _ = try await photoRequest(path: "booth/invitations/" + invitation.id.uuidString.lowercased(), method: "DELETE")
    }
}

struct AzurePhotoSection: View {
    @ObservedObject var model: AzurePhotosModel
    let boothEnabled: Bool
    var showsCaptureControls = true
    var showsInvitationClaim = true
    @State private var chosen: PhotosPickerItem?
    @State private var camera = false
    @State private var cameraError: String?
    @FocusState private var invitationFocused: Bool
    @State private var inviting: AzurePrivatePhoto?
    @State private var deleting: AzurePrivatePhoto?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Divider()
            Text(boothEnabled ? "My photos · Owner booth" : "My private photos").font(.title2.bold())
            Text("Choose a test photo or take one. Uploads stay private to your account. Location metadata is removed before storage.").font(.footnote)
            if showsCaptureControls { HStack {
                PhotosPicker(selection: $chosen, matching: .images) { Label("Choose photo", systemImage: "photo") }.buttonStyle(CustomerSecondaryButtonStyle())
                Button { Task { await openCamera() } } label: { Label("Take photo", systemImage: "camera") }.buttonStyle(CustomerSecondaryButtonStyle())
            }.disabled(model.busy || model.hasPendingUpload) }
            if model.hasPendingUpload {
                Text("A photo is saved on this phone and waiting to upload.")
                Button("Retry saved upload") { Task { await model.retryUpload() } }.buttonStyle(CustomerPrimaryButtonStyle()).disabled(model.busy)
                Button("Discard saved upload", role: .destructive) { model.discardPending() }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy)
            }
            if model.busy { ProgressView("Working…") }
            if let message = model.message { Text(message).font(.callout) }
            Button("Refresh photos") { Task { await model.refresh() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy)
            if model.photos.isEmpty {
                Text(boothEnabled ? "To create a customer invitation, take a photo in Capture and wait for My photos to show In your gallery. It will appear here with Create photo invitation." : "No synced photos yet. Photos taken or imported in Capture sync automatically after sign-in. You can also add a booth invitation below.").font(.footnote)
            }
            ForEach(model.photos) { photo in
                VStack(alignment: .leading, spacing: 12) {
                    AzurePrivatePhotoImage(photo: photo, model: model)
                    Text(photo.owned ? "Your private upload" : "Your booth photo · access expires 14 days after capture").font(.footnote)
                    if photo.owned {
                        if boothEnabled { Button("Create photo invitation") { inviting = photo }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy) }
                        Button("Remove uploaded photo", role: .destructive) { deleting = photo }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy)
                    }
                }.padding(12).background(.white.opacity(0.6)).clipShape(RoundedRectangle(cornerRadius: 16))
            }
            if showsInvitationClaim {
            Divider()
            Text("Add a booth photo").font(.headline)
            SecureField("Paste invitation link or code", text: $model.invitationInput).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).focused($invitationFocused).submitLabel(.done).onSubmit { invitationFocused = false }
            Text("Sign in with the email entered at the booth. The invitation gives access to one photo.").font(.footnote)
            if !model.invitationInput.isEmpty { Button("Clear invitation on this phone") { model.forgetInvitation() }.buttonStyle(CustomerSecondaryButtonStyle()).font(.footnote) }
            Button("Add my booth photo") { Task { await model.claim() } }.buttonStyle(CustomerPrimaryButtonStyle()).disabled(model.busy || model.invitationInput.isEmpty)
            }
        }
        .onDisappear { invitationFocused = false; model.rememberInvitation() }
        .onChange(of: chosen) { _, item in
            guard let item else { return }
            Task { do { if let data = try await item.loadTransferable(type: Data.self) { await model.uploadImported(data) } } catch { cameraError = "Could not import this photo. Please try again." }; chosen = nil }
        }
        .fullScreenCover(isPresented: $camera) { PhoneCamera(onPhoto: { photo in camera = false; Task { await model.uploadCaptured(photo) } }, onCancel: { camera = false }).ignoresSafeArea() }
        .sheet(item: $inviting) { photo in AzureBoothInvitationView(photo: photo, model: model) }
        .confirmationDialog("Remove this uploaded photo?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let photo = deleting { Task { await model.remove(photo) } }; deleting = nil }
        } message: { Text("Customers with an invitation will also lose access. Your original in the Photos library is unaffected.") }
        .alert("Camera or import", isPresented: Binding(get: { cameraError != nil }, set: { if !$0 { cameraError = nil } })) { Button("OK") { cameraError = nil } } message: { Text(cameraError ?? "") }
    }
    private func openCamera() async {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { cameraError = "Use a physical iPhone for the camera, or choose a photo here."; return }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        var allowed = status == .authorized
        if status == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
        if allowed { camera = true } else { cameraError = "Allow camera access in Settings to take a photo." }
    }
}

struct AzurePrivatePhotoImage: View {
    let photo: AzurePrivatePhoto
    @ObservedObject var model: AzurePhotosModel
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        VStack {
            if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240).accessibilityLabel("Private uploaded photo") }
            else if failed { Text("Photo could not load."); Button("Retry photo") { Task { await load() } }.buttonStyle(CustomerSecondaryButtonStyle()) }
            else { ProgressView("Loading private photo…") }
        }.frame(maxWidth: .infinity).task(id: photo.id) { await load() }
    }
    private func load() async {
        failed = false
        do { let result = try await model.image(for: photo); try Task.checkCancellation(); image = result }
        catch { if !Task.isCancelled { failed = true } }
    }
}

struct AzureBoothInvitationView: View {
    let photo: AzurePrivatePhoto
    @ObservedObject var model: AzurePhotosModel
    @Environment(\.dismiss) private var dismiss
    @State private var channel = "email"
    @State private var recipient = ""
    @State private var consent = false
    @State private var working = false
    @State private var invitation: AzurePhotoInvitation?
    @State private var message: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Customer invitation") {
                    Picker("Contact method", selection: $channel) { Text("Email").tag("email"); Text("Text message").tag("sms") }
                    TextField(channel == "email" ? "Customer email" : "Phone number, including + country code", text: $recipient).keyboardType(channel == "email" ? .emailAddress : .phonePad).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("Customer agrees to receive this photo invitation", isOn: $consent)
                    Text("This consent covers access to this photo, not marketing. Invitations expire 14 days after capture.").font(.footnote)
                    Button(channel == "email" ? "Prepare email invitation" : "Save text invitation draft") { Task { await create() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(working || !consent || recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || invitation != nil)
                    Text("Invitations can be shared manually. Email and text delivery are not enabled yet.").font(.footnote)
                }.disabled(working || invitation != nil)
                if let invitation {
                    Section("Invitation prepared · not sent") {
                        if invitation.claimingAvailable {
                            Text("The customer must sign in with the email entered above.")
                            Button("Copy private invitation link") { UIPasteboard.general.string = invitation.link; message = "Link copied. No message was sent." }.buttonStyle(CustomerSecondaryButtonStyle())
                            if let url = URL(string: invitation.link) { ShareLink(item: url) { Label("Share private invitation", systemImage: "square.and.arrow.up") }.buttonStyle(CustomerSecondaryButtonStyle()) }
                        } else { Text("Text invitation draft saved. Phone verification and delivery are not configured yet.") }
                        Button("Revoke invitation", role: .destructive) { Task { do { working = true; defer { working = false }; try await model.revoke(invitation); self.invitation = nil; message = "Invitation revoked." } catch { message = error.localizedDescription } } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(working)
                    }
                }
                if working { ProgressView("Preparing…") }
                if let message { Section { Text(message) } }
            }.navigationTitle("Owner booth").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(working) } }
        }
    }
    private func create() async {
        guard !working else { return }; working = true; defer { working = false }
        do { invitation = try await model.invite(photo: photo, channel: channel, recipient: recipient, consent: consent); message = nil }
        catch { message = error.localizedDescription }
    }
}
