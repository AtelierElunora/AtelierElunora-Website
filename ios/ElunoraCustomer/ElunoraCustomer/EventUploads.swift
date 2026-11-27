import SwiftUI
import Combine
import Security
import CryptoKit
import VisionKit
import AVFoundation

struct EventInvite: Codable {
    let name: String
    let eventId: String
    let welcome: String
    let moderation: Bool
    let guestLimit: Int
    let closesAt: String
    let studio: Bool
    let uploadLater: Bool
    var borderPolicy: MagnetBorderPolicy? = nil
}
struct EventGuestPhoto: Decodable, Identifiable {
    let id: String
    let filename: String
    let status: String?
    let crop:EventPhotoCrop?
    let url: String?
}
private struct EventGuestSession: Codable {
    var invite: EventInvite
    var token: String
    var requests: [String: String] = [:]
    var completed: Set<String> = []
    var queued: [String]?
    var failures: [String: String]?
    var retries: [String: Int]?
    var retryAfter: [String: Date]?
    var crops:[String:PhotoDraft]?
}
private struct EventVault: Codable {
    var sessions: [String: EventGuestSession] = [:]
    var active: String?
}
private struct EventPhotoPage: Decodable { let photos: [EventGuestPhoto]; let next: Int? }
private struct EventReservation: Decodable { let ready: Bool?; let uploadUrl: String? }
private struct EventFinished: Decodable { let status: String }
private struct EventJoined: Decodable { let joined: Bool; let eventId: String }

// A QR is an invitation, never a guest session credential. Every installation/profile
// generates its own random session, stored only in this device's Keychain.
@MainActor final class EventUploadModel: ObservableObject {
    let connectivity = Connectivity()
    @Published private(set) var active: EventInvite?
    @Published private(set) var queueRevision = 0
    private var retryTask: Task<Void, Never>?
    private var queueRunning = false
    var hasQueuedUploads: Bool { vault.sessions.values.contains { !($0.queued ?? []).isEmpty } }
    var queuedIDs: [String] { vault.active.flatMap { vault.sessions[$0]?.queued } ?? [] }
    var remainingAllowance: Int { max(0, (active?.guestLimit ?? 0) - max(photos.count, (vault.active.flatMap { vault.sessions[$0]?.completed.count } ?? 0))) }
    var eventClosed: Bool { active.flatMap { CustomerDates.parse($0.closesAt) }.map { $0 <= Date() } ?? false }
    func uploadFailure(_ id: String) -> String? { vault.active.flatMap { vault.sessions[$0]?.failures?[id] } }
    func transferID(_ id: String) -> String { SHA256.hash(data: Data((scope + ":" + (vault.active ?? "") + ":" + id).utf8)).map { String(format: "%02x", $0) }.joined() }
    @Published private(set) var photos: [EventGuestPhoto] = []
    @Published private(set) var busy = false
    @Published var message: String?
    @Published var error: String?
    #if DEBUG && targetEnvironment(simulator)
    private var visualPreview=false
    private var previewCrops:[String:PhotoDraft]=[:]
    #endif
    private var vault = EventVault()
    private var scope = ""
    private var generation = UUID()
    private var network: URLSession
    private let networkFactory: () -> URLSession
    private let azureAuth: AzureSignInModel?
    init(azureAuth: AzureSignInModel? = nil, networkFactory: @escaping () -> URLSession = { URLSession(configuration: .ephemeral) }) {
        self.azureAuth = azureAuth; self.networkFactory = networkFactory; self.network = networkFactory()
    }
    private let endpoint = URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/guest-experience")!
    private var query: [String: Any] {
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Bundle.main.bundleIdentifier ?? "ElunoraCustomer", kSecAttrAccount as String: "event-guest-v1-" + digest]
    }
    func useProfile(_ identity: String) {
        retryTask?.cancel(); retryTask = nil; queueRunning = false
        generation = UUID(); network.invalidateAndCancel(); network = networkFactory()
        scope = identity.lowercased(); photos = []; active = nil; vault = EventVault(); busy = false; message = nil; error = nil
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            do { vault = try JSONDecoder().decode(EventVault.self, from: data) }
            catch { self.error = "Could not restore your event connection. Reopen the app before joining again." }
        } else if status != errSecItemNotFound { error = "Unlock your phone and reopen the app to restore your event connection." }
        if let key = vault.active { active = vault.sessions[key]?.invite }
    }
    private func persist() throws {
        let data = try JSONEncoder().encode(vault)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query; q[kSecValueData as String] = data; q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw CustomerError(message: "Could not save your private event connection.") }; return
        }
        guard status == errSecSuccess else { throw CustomerError(message: "Could not save your private event connection.") }
    }
    static func linkToken(_ text: String, azure: Bool = false) throws -> String {
        guard let u = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme == "https",
              (azure ? u.host == "api-elunora-production-nvo32m3ban2cc.azurewebsites.net" : ["www.atelierelunora.com", "atelierelunora.com"].contains(u.host ?? "")), u.user == nil, u.password == nil,
              u.port == nil, u.query == nil, u.path == (azure ? "/api/event-share" : "/pages/share-photos"), let fragment = u.fragment,
              let parts = URLComponents(string: "https://event.invalid/?" + fragment)?.queryItems,
              parts.count == 1, parts[0].name == "event",
              let token = parts.first(where: { $0.name == "event" })?.value,
              token.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw CustomerError(message: "Scan the Atelier Elunora event QR code or paste its complete sharing link.")
        }
        return token
    }
    private func call<T: Decodable>(_ body: [String: Any]) async throws -> T {
        let current = generation
        var request = URLRequest(url: azureAuth == nil ? endpoint : Self.azureEndpoint.appendingPathComponent("guest-experience")); request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.atelierelunora.com", forHTTPHeaderField: "Origin")
        request.setValue("1", forHTTPHeaderField: "X-Elunora-Request")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data; let response: URLResponse
        do { (data, response) = try await network.data(for: request) } catch { if azureAuth != nil { OwnerDiagnostics.shared.record(.event, error: error) }; throw error }
        guard current == generation else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            if azureAuth != nil { OwnerDiagnostics.shared.record(.event, status: (response as? HTTPURLResponse)?.statusCode, code: detail) }
            let status = (response as? HTTPURLResponse)?.statusCode
            let messages = ["event_unavailable": "This event connection has expired or was revoked. Ask the host for a new link.", "event_closed": "This event is closed for uploads.", "event_access_denied": "This event is closed or your sharing permission is unavailable.", "guest_photo_limit": "You have reached this event’s photo allowance.", "event_limit_reached": "The event’s connection limit was reached. Wait a minute and retry, or ask the host for help.", "photo_rejected": "The host has declined this photo.", "upload_not_received": "Your upload has not arrived yet. Retry this photo.", "request_id_already_used": "This upload no longer matches its saved request. Ask the host for help."]
            throw CustomerError(message: azureAuth == nil ? (detail ?? "Could not reach the event. Check your connection and retry.") : (detail.flatMap { messages[$0] } ?? "Could not reach the event. Check your connection and retry."), status: status)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func inspect(_ text: String) async throws -> EventInvite {
        let info: EventInvite = try await call(["action": "info", "link": Self.linkToken(text, azure: azureAuth != nil)])
        guard !info.studio, !info.uploadLater else { throw CustomerError(message: "Use an event sharing QR code here. This link belongs to a different upload service.") }
        return info
    }
    func join(_ text: String) async throws {
        guard !busy else { return }
        busy = true; let current = generation
        defer { if current == generation { busy = false } }
        let invite = try await inspect(text)
        // Include the invitation hash so a rotated QR cannot revive an old revoked session.
        let link = try Self.linkToken(text, azure: azureAuth != nil)
        let key = SHA256.hash(data: Data(link.utf8)).map { String(format: "%02x", $0) }.joined()
        if vault.sessions[key] == nil {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CustomerError(message: "Could not create a secure event connection. Retry.") }
            vault.sessions[key] = EventGuestSession(invite: invite, token: bytes.map { String(format: "%02x", $0) }.joined())
        }
        try persist() // Save before sending: a lost response can safely be retried.
        guard let session = vault.sessions[key] else { return }
        let result: EventJoined = try await call(["action": "join", "link": link, "session": session.token, "consent": true])
        guard result.joined, result.eventId == invite.eventId else { throw CustomerError(message: "The event changed. Scan its QR again.") }
        vault.sessions[key]?.invite = invite; vault.active = key; try persist()
        active = invite; photos = []; message = nil
    }
    func leave() {
        guard !busy, queuedIDs.isEmpty else { error = "Finish or cancel queued uploads before leaving this event."; return }
        let previous = vault.active; vault.active = nil
        do { try persist(); active = nil; photos = []; message = nil }
        catch { vault.active = previous; self.error = error.localizedDescription }
    }
    func refresh() async {
        guard !busy, let key = vault.active, let guest = vault.sessions[key] else { return }
        busy = true; error = nil; photos = []; let current = generation
        defer { if current == generation { busy = false } }
        do {
            var cursor = 0; var result: [EventGuestPhoto] = []
            repeat {
                let page: EventPhotoPage = try await call(["action": "photos", "session": guest.token, "cursor": cursor])
                result += page.photos
                guard let next = page.next, next > cursor, next <= 20000 else { break }
                cursor = next
            } while true
            photos = result
        } catch { if current == generation { self.error = error.localizedDescription } }
    }
    func uploaded(_ id: String) -> Bool { vault.active.flatMap { vault.sessions[$0] }?.completed.contains(id) == true }
    func crop(_ id:String)->PhotoDraft?{
        #if DEBUG && targetEnvironment(simulator)
        if visualPreview{return previewCrops[id]}
        #endif
        return vault.active.flatMap{vault.sessions[$0]?.crops?[id]}
    }
    func canCrop(_ id:String)->Bool{!busy && !uploaded(id) && !queuedIDs.contains(id) && vault.active.flatMap{vault.sessions[$0]?.requests[id]} == nil}
    func saveCrop(_ crop:PhotoDraft,eventID:String)throws {
        #if DEBUG && targetEnvironment(simulator)
        if visualPreview{previewCrops[crop.id]=crop;queueRevision += 1;return}
        #endif
        guard active?.eventId==eventID,canCrop(crop.id),let key=vault.active else{throw CustomerError(message:"This photo's upload has started or the event changed. Refresh before editing.")}
        guard crop.x.isFinite,crop.y.isFinite,crop.zoom.isFinite,(0...100).contains(crop.x),(0...100).contains(crop.y),(1...3).contains(crop.zoom) else{throw CustomerError(message:"Choose a valid crop.")}
        if let border=crop.border { _ = try border.validated() }; guard (active?.borderPolicy ?? MagnetBorderPolicy()).permits(crop.border) else {throw CustomerError(message:"Choose a border enabled by your event host.")}
        let old=vault;var crops=vault.sessions[key]?.crops ?? [:];crops[crop.id]=crop;vault.sessions[key]?.crops=crops
        do{try persist();queueRevision += 1}catch{vault=old;throw error}
    }
    func enqueue(_ selected: [SavedPhoto], store: PhotoStore) async {
        error = nil
        guard let key = vault.active, !eventClosed else { error = "This event is closed for uploads."; return }
        guard !selected.isEmpty else { error = "Tap a photo to select it before uploading."; return }
        let newIDs = selected.map(\.id).filter { !uploaded($0) && !queuedIDs.contains($0) }
        guard queuedIDs.count + newIDs.count <= remainingAllowance else { error = "This selection exceeds the event’s remaining photo allowance."; return }
        let old = vault
        let combined = queuedIDs + newIDs
        vault.sessions[key]?.queued = combined
        do {
            try persist(); queueRevision += 1
            message = connectivity.online ? "Your photos are queued for upload." : "Your photos are saved in the queue. Uploading will resume when you’re online."
            await resumeQueue(store: store, force: true)
        }
        catch { vault = old; self.error = error.localizedDescription }
    }
    func cancelQueued(_ id: String) async {
        guard let key = vault.active else { return }
        // Canceling stops retries. A transfer already received by the server may
        // still be present in the event; refresh remains authoritative.
        await BackgroundTransfers.shared.cancel(prefix: transferID(id))
        vault.sessions[key]?.queued?.removeAll { $0 == id }
        vault.sessions[key]?.failures?[id] = nil
        do { try persist(); queueRevision += 1 } catch { self.error = error.localizedDescription }
    }
    func resumeQueue(store: PhotoStore, force: Bool = false) async {
        guard !queueRunning, !busy, connectivity.online, let key = vault.active, let guest = vault.sessions[key], !queuedIDs.isEmpty else { return }
        queueRunning = true; busy = true; let current = generation
        defer { if current == generation { busy = false; queueRunning = false } }
        let ids = queuedIDs
        for (index, id) in ids.enumerated() {
            guard current == generation else { return }
            if !force, let date = vault.sessions[key]?.retryAfter?[id], date > Date() { continue }
            if !force, vault.sessions[key]?.failures?[id] != nil, vault.sessions[key]?.retryAfter?[id] == nil { continue }
            guard queuedIDs.contains(id) else { continue }
            guard let photo = store.photo(id) else {
                var failures = vault.sessions[key]?.failures ?? [:]; failures[id] = "The local photo is missing. Cancel this upload."; vault.sessions[key]?.failures = failures; try? persist(); continue
            }
            message = "Uploading \(index + 1) of \(ids.count)…"
            do {
                let file = try await store.uploadFile(photo)
                guard current == generation, queuedIDs.contains(id) else { return }
                let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard bytes > 0, bytes <= 15728640 else { throw CustomerError(message: "Choose a smaller photo (15 MB maximum).", status: 400) }
                let requestID = vault.sessions[key]?.requests[id] ?? UUID().uuidString
                vault.sessions[key]?.requests[id] = requestID; try persist()
                var reservationBody:[String:Any]=["action":"reserve","session":guest.token,"requestId":requestID,"filename":id+".jpg","mime":"image/jpeg","bytes":bytes]
                if let crop=guest.crops?[id]{var value=try crop.cropPayload();if crop.border==nil{value.removeValue(forKey:"border")};reservationBody["crop"]=value}
                let reservation:EventReservation=try await call(reservationBody)
                if reservation.ready != true {
                    guard let address = reservation.uploadUrl, let url = verifiedURL(address, upload: true) else { throw CustomerError(message: "The upload address could not be verified.", status: 400) }
                    var put = URLRequest(url: url); put.httpMethod = "PUT"; put.setValue("image/jpeg", forHTTPHeaderField: "Content-Type"); put.setValue(String(bytes), forHTTPHeaderField: "Content-Length"); if azureAuth != nil { put.setValue(guest.token, forHTTPHeaderField: "X-Elunora-Guest") }
                    let status = try await BackgroundTransfers.shared.upload(id: transferID(id), request: put, file: file)
                    guard current == generation else { return }
                    guard (200..<300).contains(status) || status == 409 else { throw CustomerError(message: "Photo upload interrupted. Retry this photo.", status: status) }
                }
                guard queuedIDs.contains(id) else { continue }
                let finished: EventFinished = try await call(["action": "finish", "session": guest.token, "requestId": requestID])
                guard ["approved", "pending"].contains(finished.status) else { throw CustomerError(message: "This photo is no longer available for sharing.", status: 403) }
                vault.sessions[key]?.completed.insert(id)
                vault.sessions[key]?.queued?.removeAll { $0 == id }
                vault.sessions[key]?.failures?[id] = nil; vault.sessions[key]?.retryAfter?[id] = nil
                try persist(); BackgroundTransfers.shared.acknowledge(transferID(id)); queueRevision += 1
            } catch {
                guard current == generation else { return }
                let attempt = (vault.sessions[key]?.retries?[id] ?? 0) + 1
                var retries = vault.sessions[key]?.retries ?? [:]; retries[id] = attempt; vault.sessions[key]?.retries = retries
                var failures = vault.sessions[key]?.failures ?? [:]; failures[id] = error.localizedDescription; vault.sessions[key]?.failures = failures
                if UploadRetryPolicy.retryable(status: (error as? CustomerError)?.status) {
                    var dates = vault.sessions[key]?.retryAfter ?? [:]; dates[id] = Date().addingTimeInterval(UploadRetryPolicy.delay(attempt: attempt)); vault.sessions[key]?.retryAfter = dates
                } else { vault.sessions[key]?.retryAfter?[id] = nil }
                do { try persist() } catch { self.error = "Could not save upload recovery state. Keep the app open and retry." }
                queueRevision += 1
            }
        }
        guard current == generation else { return }
        busy = false
        message = queuedIDs.isEmpty ? "Your photos have been shared with the event." : "Pending photos are saved for retry."
        await refresh()
        retryTask?.cancel()
        if let next = vault.sessions[key]?.retryAfter?.values.min(), !queuedIDs.isEmpty {
            let delay = max(2, next.timeIntervalSinceNow)
            retryTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, self.generation == current else { return }
                await self.resumeQueue(store: store)
            }
        }
    }
    static let azureEndpoint = URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/")!
    static func productionEventURL(_ url: URL) -> String? {
        let candidate: String
        if url.scheme == "elunoraazureproduction", url.host == "event", url.path.isEmpty,
           url.query == nil, url.user == nil, url.password == nil, url.port == nil, let fragment = url.fragment {
            candidate = azureEndpoint.appendingPathComponent("event-share").absoluteString + "#" + fragment
        } else { candidate = url.absoluteString }
        return (try? linkToken(candidate, azure: true)) == nil ? nil : candidate
    }
    static func azureStorageURL(_ address: String, upload: Bool) -> URL? {
        guard let u = URLComponents(string: address), u.scheme == "https", u.host == azureEndpoint.host,
            u.port == nil, u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
            u.path.hasPrefix(upload ? "/api/event-uploads/" : "/api/event-preview/"),
            UUID(uuidString: String(u.path.split(separator: "/").last ?? "")) != nil,
            u.path.split(separator: "/").count == 3 else { return nil }
        return u.url
    }
    private func verifiedURL(_ address: String, upload: Bool) -> URL? {
        azureAuth == nil ? Self.storageURL(address, upload: upload) : Self.azureStorageURL(address, upload: upload)
    }
    func preview(_ address: String) async throws -> Data {
        guard let url = verifiedURL(address, upload: false) else { throw CustomerError(message: "Preview address unavailable.") }
        let current = generation
        var request = URLRequest(url: url)
        if azureAuth != nil {
            guard let key = vault.active, let guest = vault.sessions[key] else { throw CancellationError() }
            request.setValue(guest.token, forHTTPHeaderField: "X-Elunora-Guest")
        }
        let (data, response) = try await network.data(for: request)
        guard current == generation else { throw CancellationError() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CustomerError(message: "Preview unavailable. Refresh and retry.") }
        return data
    }
    static func storageURL(_ address: String, upload: Bool) -> URL? {
        // This production app never accepts a legacy storage transport.
        return nil
    }
}

struct EventUploadPage: View {
    @Environment(\.dynamicTypeSize) private var textSize
    var initialLink: String? = nil
    @ObservedObject private var transfers = BackgroundTransfers.shared
    @EnvironmentObject private var event: EventUploadModel
    @EnvironmentObject private var store: PhotoStore
    @EnvironmentObject private var commerce: CommerceModel
    @State private var link = ""
    @State private var invite: EventInvite?
    @State private var inspectedLink = ""
    @State private var consent = false
    @State private var checking = false
    @State private var scanner = false
    @State private var capturing = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: Set<String> = []
    @State private var cropping:PhotoDraft?
    @State private var cropEventID=""
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 16) {
            BrandHeading(title: event.active?.name ?? "Share the celebration.")
            if let active = event.active {
                Label("Sharing with \(active.name)", systemImage: "lock.shield")
                if let closes = CustomerDates.parse(active.closesAt) { Text("\(event.eventClosed ? "Closed" : "Closes") \(closes.formatted(date: .abbreviated, time: .shortened))").font(.footnote) }
                Text("\(event.remainingAllowance) of \(active.guestLimit) uploads remaining").font(.subheadline)
                if event.eventClosed { Text("The upload deadline has passed. You can still view your available submissions.").font(.footnote) }
                Text("Only photos you upload through this app’s event connection appear here. The host can review your submissions.").brandFont(size: 13, relativeTo: .footnote)
                Button { capturing = true } label:{Label("Take or import photos",systemImage:"camera.fill").frame(maxWidth:.infinity)}.buttonStyle(CustomerPrimaryButtonStyle()).disabled(event.busy).accessibilityIdentifier("event-add-photos")
                Text("Choose photos to share").brandFont(.emphasis)
                if store.photos.isEmpty { Text("Take or import photos first, then return here to select them.") }
                LazyVGrid(columns: adaptivePhotoColumns(accessibility: textSize.isAccessibilitySize)) {
                    ForEach(store.photos) { photo in
                        VStack(spacing:10){Button {
                            if selection.contains(photo.id) { selection.remove(photo.id) } else { selection.insert(photo.id) }
                        } label: {
                            VStack {
                                LocalPhotoImage(photo: photo,crop:event.crop(photo.id)).frame(height: 130)
                                Label(event.uploaded(photo.id) ? "Uploaded" : selection.contains(photo.id) ? "Selected" : "Select", systemImage: event.uploaded(photo.id) || selection.contains(photo.id) ? "checkmark.circle.fill" : "circle")
                            }.frame(maxWidth: .infinity).contentShape(Rectangle())
                        }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(event.busy || event.uploaded(photo.id) || event.queuedIDs.contains(photo.id) || event.eventClosed)
                        Button {cropEventID=active.eventId;cropping=event.crop(photo.id) ?? PhotoDraft(id:photo.id)} label:{Label("Crop & border",systemImage:"crop")}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!event.canCrop(photo.id) || event.eventClosed)
                        }
                    }
                }
                Button(event.busy ? "Uploading…" : selection.isEmpty ? "Select photos above to upload" : "Upload \(selection.count) selected photos") {
                    let chosen = store.photos.filter { selection.contains($0.id) }
                    Task { await event.enqueue(chosen, store: store); selection = selection.filter { !event.uploaded($0) && !event.queuedIDs.contains($0) } }
                }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory).disabled(event.busy || selection.isEmpty || event.eventClosed)
                if selection.isEmpty && event.queuedIDs.isEmpty && !event.busy && !event.eventClosed && store.photos.contains(where: { !event.uploaded($0.id) }) {
                    Text("Tap a photo above to select it, then upload your selection.").brandFont(size: 13, relativeTo: .footnote)
                }
                if let message = event.message { Text(message).brandFont(size: 13, relativeTo: .footnote) }
                if !event.queuedIDs.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Upload queue").font(.headline)
                        ForEach(event.queuedIDs, id: \.self) { id in
                            VStack(alignment: .leading) {
                                ProgressView(value: transfers.progress[event.transferID(id)] ?? 0)
                                Text(event.uploadFailure(id) ?? "Queued or transferring").font(.footnote)
                                Button("Cancel this upload") { Task { await event.cancelQueued(id) } }.buttonStyle(CustomerSecondaryButtonStyle())
                            }
                        }
                        Button("Retry pending photos") { Task { await event.resumeQueue(store: store, force: true) } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(event.busy)
                    }
                }
                Divider()
                HStack { Text("Your event photos").brandFont(.emphasis); Spacer(); Button("Refresh",systemImage:"arrow.clockwise") { Task { await event.refresh() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(event.busy) }
                if event.photos.isEmpty && !event.busy { Text("Your uploaded photos will appear here.").brandFont(size: 13, relativeTo: .footnote) }
                LazyVGrid(columns: adaptivePhotoColumns(accessibility: textSize.isAccessibilitySize)) {
                    ForEach(event.photos) { photo in
                        VStack {
                            EventPreview(address: photo.url,crop:photo.crop).frame(height: 150).clipped()
                            Text(photo.status == "pending" ? "Awaiting host review" : photo.status == "rejected" ? "Not shared by host" : "Shared").brandFont(size: 12, relativeTo: .caption)
                        }
                    }
                }
                Button(role:.destructive) { event.leave(); selection = [] } label:{Label("Leave event",systemImage:"rectangle.portrait.and.arrow.right").frame(maxWidth:.infinity)}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(event.busy || !event.queuedIDs.isEmpty)
            } else {
                Text("Scan the event’s QR code to share photos with your host. Other guests’ uploads stay private.")
                Button { Task { await openScanner() } } label: { Label("Scan event QR", systemImage: "qrcode.viewfinder") }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory).disabled(checking)
                TextField("Or paste the event sharing link", text: $link).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                Button("Find event") { Task { await inspect(link) } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(checking || link.isEmpty)
                if checking { ProgressView("Checking event…") }
                if let invite {
                    Text(invite.name).brandFont(.heading, size: 22, relativeTo: .title2)
                    if !invite.welcome.isEmpty { Text(invite.welcome) }
                    Text("Up to \(invite.guestLimit) photos. \(invite.moderation ? "Uploads are reviewed by the host." : "Uploads are shared with the host immediately.")").brandFont(size: 13, relativeTo: .footnote)
                    Toggle("I have permission to share these photos with the event host for this event.", isOn: $consent)
                    Button("Join event") {
                        Task {
                            do { try await event.join(inspectedLink); self.invite = nil; link = ""; consent = false; await event.refresh() }
                            catch { event.error = error.localizedDescription }
                        }
                    }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory).disabled(!consent || event.busy || link != inspectedLink)
                }
            }
            if event.busy { ProgressView("Connecting…") }
            if let error = event.error { Text(error).foregroundStyle(.red).brandFont(size: 13, relativeTo: .footnote) }
        }.padding(24) }.background(ivory).foregroundStyle(olive)
            .navigationTitle("Event sharing").navigationBarTitleDisplayMode(.inline)
            .task { if let initialLink { link = initialLink; await inspect(initialLink) }; await event.refresh(); await event.resumeQueue(store: store) }
            .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await event.refresh() } } }
            .sheet(item:$cropping){draft in EventPhotoCropEditor(draft:draft,explanation:"Choose the square crop for your magnet. Your original photo is kept. The crop is locked once uploading starts.",load:{guard let photo=store.photo(draft.id),let image=await store.loadThumbnail(photo) else{throw CustomerError(message:"Photo unavailable.")};return image},save:{try event.saveCrop($0,eventID:cropEventID)},borderPolicy:event.active?.borderPolicy ?? MagnetBorderPolicy(),allowCustomBorders:false)}
            .onChange(of:event.active?.eventId){_,_ in cropping=nil}
            .onChange(of:store.photoSessionID){_,_ in cropping=nil}
            .sheet(isPresented: $capturing) {
                CapturePage(eventPhotosOnly: true)
            }
            .onChange(of: commerce.session?.email) { _, _ in invite = nil; link = ""; consent = false; selection = [] }
            .sheet(isPresented: $scanner) { NavigationStack {
                EventQRScanner { value in scanner = false; link = value; Task { await inspect(value) } }
                    .navigationTitle("Scan event QR").toolbar { Button("Cancel") { scanner = false } }
            } }
    }
    private func inspect(_ value: String) async {
        checking = true; invite = nil; consent = false; event.error = nil
        defer { checking = false }
        do { let found = try await event.inspect(value); inspectedLink = value; invite = found }
        catch { event.error = error.localizedDescription }
    }
    private func openScanner() async {
        var allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
        guard allowed, DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
            event.error = "QR scanning is unavailable. Allow camera access in Settings, or paste the event link above."; return
        }
        scanner = true
    }
}

private struct EventPreview: View {
    @EnvironmentObject private var event: EventUploadModel
    let address: String?
    var crop:EventPhotoCrop?=nil
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image {if let crop{var design:BoothPhotoDesign{var d=BoothPhotoDesign();d.x=crop.x;d.y=crop.y;d.zoom=crop.zoom;d.border=crop.border;return d};BoothDesignPreview(image:image,design:design,guides:false)}else{Image(uiImage:image).resizable().scaledToFit()}}
            else if failed { Text("Tap Refresh to reload preview").brandFont(size: 12, relativeTo: .caption) }
            else { ProgressView() }
        }.task(id: address) {
            image = nil; failed = false
            guard let address else { failed = true; return }
            do {
                let data = try await event.preview(address)
                try Task.checkCancellation()
                guard let decoded = UIImage(data: data) else { failed = true; return }
                image = decoded
            } catch { failed = true }
        }
    }
}

private struct EventQRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(found: found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, recognizesMultipleItems: false, isGuidanceEnabled: true, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() } catch { context.coordinator.failed(scanner) }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) { controller.stopScanning() }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        var delivered = false
        init(found: @escaping (String) -> Void) { self.found = found }
        func failed(_ scanner: DataScannerViewController) {
            guard !delivered else { return }; delivered = true
            DispatchQueue.main.async { self.found("") }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !delivered else { return }
            for item in addedItems { if case .barcode(let code) = item, let value = code.payloadStringValue {
                delivered = true; dataScanner.stopScanning(); found(value); return
            } }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) { failed(dataScanner) }
    }
}

#if DEBUG && targetEnvironment(simulator)
extension EventUploadModel {
    static func buttonPreview()->EventUploadModel {
        let model=EventUploadModel()
        model.visualPreview=true
        model.scope="button-preview-"+UUID().uuidString
        model.active=EventInvite(name:"Wedding test event",eventId:"preview",welcome:"",moderation:true,guestLimit:50,closesAt:"2099-07-24T23:00:00Z",studio:false,uploadLater:false)
        return model
    }
}
struct EventButtonsPreview:View {
    var captureRoot = false
    @StateObject private var event=EventUploadModel.buttonPreview()
    @StateObject private var store:PhotoStore
    init(withPhoto:Bool=false, captureRoot:Bool=false){
        self.captureRoot = captureRoot
        let store=PhotoStore(directory:FileManager.default.temporaryDirectory.appendingPathComponent("buttons-"+UUID().uuidString))
        if withPhoto{let image=UIGraphicsImageRenderer(size:CGSize(width:1200,height:800)).image{context in
            UIColor(red:0.76,green:0.79,blue:0.66,alpha:1).setFill();context.fill(CGRect(x:0,y:0,width:1200,height:800))
            UIColor(red:0.62,green:0.55,blue:0.40,alpha:1).setFill();context.fill(CGRect(x:600,y:0,width:600,height:800))
            UIImage(systemName:"person.2.fill")?.withTintColor(.white,renderingMode:.alwaysOriginal).draw(in:CGRect(x:220,y:120,width:650,height:500))
            ("SAMPLE PHOTO" as NSString).draw(at:CGPoint(x:430,y:690),withAttributes:[.font:UIFont.systemFont(ofSize:28),.foregroundColor:UIColor.white])
        };store.save(image)}
        _store=StateObject(wrappedValue:store)
    }
    @StateObject private var commerce=CommerceModel(restoresSavedSession:false)
    @StateObject private var fonts=BrandFontStore()
    @StateObject private var journey=CustomerJourney()
    var body:some View {
        Group {
            if captureRoot { CapturePage() }
            else { NavigationStack { EventUploadPage() } }
        }
            .environmentObject(event).environmentObject(store).environmentObject(commerce).environmentObject(fonts).environmentObject(journey)
            .tint(olive)
    }
}
#endif

struct EventPhotoCrop:Codable,Equatable {
    let x:Double;let y:Double;let zoom:Double;let revision:Int;var border:MagnetBorder?=nil
    func draft(_ id:String)->PhotoDraft{PhotoDraft(id:id,x:x,y:y,zoom:zoom,border:border)}
}
struct EventPhotoCropReply:Decodable {let crop:EventPhotoCrop;let updatedSheets:Int?}
struct EventPhotoCropEditor:View {
    @Environment(\.dismiss) private var dismiss
    @State var draft:PhotoDraft
    let explanation:String
    let load:() async throws->UIImage
    let save:(PhotoDraft) async throws->Void
    var borderPolicy:MagnetBorderPolicy?=nil
    var allowCustomBorders=true
    @State private var image:UIImage?
    @State private var error:String?
    @State private var working=false
    @State private var pending:PhotoDraft?
    var body:some View {
        NavigationStack {
            ScrollView {VStack(spacing:20){
                if let image {InteractiveCrop(image:image,draft:$draft).disabled(pending != nil)}
                else {ProgressView("Loading photo…")}
                CropSliders(draft:$draft).disabled(image==nil || pending != nil)
                MagnetBorderControls(border:Binding(get:{draft.border ?? .plain},set:{draft.border=$0.enabled ? $0:nil}),allowCustom:allowCustomBorders,policy:borderPolicy).disabled(image==nil || pending != nil)
                Text(explanation).font(.footnote)
                if let error {Text(error).foregroundStyle(.red)}
                Button {Task{await commit()}} label:{Label(working ? "Saving…":pending == nil ? "Save crop":"Retry saved crop",systemImage:"crop").frame(maxWidth:.infinity)}
                    .buttonStyle(CustomerPrimaryButtonStyle()).disabled(working || image==nil || !(draft.border ?? .plain).isComplete)
                if pending != nil && !working {Text("The last save is unconfirmed. Retry the same crop, or close and refresh before editing again.").font(.footnote)}
            }.readableContent().padding(24)}.background(ivory).foregroundStyle(olive).navigationTitle("Crop & border").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}.disabled(working)}
                    ToolbarItem(placement:.confirmationAction){Button(working ? "Saving…":pending == nil ? "Save crop":"Retry save"){Task{await commit()}}.buttonStyle(CustomerPrimaryButtonStyle()).disabled(working || image==nil || !(draft.border ?? .plain).isComplete)}
                }
                .task {do{image=try await load()}catch{self.error="Could not load the photo. Close and try again."}}
                .interactiveDismissDisabled(working)
        }
    }
    private func commit()async {
        guard !working,image != nil else{return};working=true;defer{working=false}
        let snapshot=pending ?? draft;error=nil
        do{_ = try (snapshot.border ?? .plain).validated();pending=snapshot;try await save(snapshot);dismiss()}catch{self.error=error.localizedDescription}
    }
}
