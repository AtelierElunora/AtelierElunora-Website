import Combine
import Foundation
import UIKit
import CryptoKit

struct StationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct PendingPhoto: Codable {
    let requestId: UUID
    let token: String
    let eventName: String
    var jpeg: Data
    var handedOff:Bool? = nil
    var frames:[Data]? = nil
    var attempted = false
    var contact: BoothContact? = nil
    var received: Bool? = nil
    var isTest: Bool? = nil
    var originalJPEG: Data? = nil
    var sourcePhotoID:UUID? = nil
    var design: BoothPhotoDesign? = nil
    var gif: Data? = nil
    var sharing: BoothShareReceipt? = nil
}

struct BoothSessionPhoto: Codable, Identifiable {
    let id: UUID
    let jpeg: Data
    let isTest: Bool
}

struct BoothSession: Codable {
    let token: String
    let eventName: String
    var photos: [BoothSessionPhoto]
    var design:BoothPhotoDesign? = nil
}

struct StationAPI {
    static let endpoint = URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/station")!

    static func token(from link: String) throws -> String {
        guard let url = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.user == nil, url.password == nil, url.port == nil, url.path == "/pages/photo-station", ["atelierelunora.com", "www.atelierelunora.com", "v0j63n-ms.myshopify.com"].contains(url.host ?? ""),
              let fragment = url.fragment,
              let items = URLComponents(string: "https://local/?" + fragment)?.queryItems,
              !items.contains(where: { $0.name == "print" }), items.filter({ $0.name == "capture" }).count == 1,
              let value = items.first(where: { $0.name == "capture" })?.value,
              value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil
        else { throw StationFailure(message: "Paste an event capture link from the owner app.") }
        return value
    }

    static func call(token: String, action: String, photo: PendingPhoto? = nil) async throws -> [String: Any] {
        var body: [String: Any] = ["token": token, "purpose": "capture", "action": action, "sharingVersion": 1]
        if let photo { if let contact = photo.contact { body["contact"] = ["channel": contact.channel, "recipient": contact.recipient, "consent": contact.consent] }; body["requestId"] = photo.requestId.uuidString.lowercased(); if action == "submit" { body["jpeg"] = photo.jpeg.base64EncodedString() }; if let gif = photo.gif { body["gif"] = gif.base64EncodedString() } }
        var request = URLRequest(url: endpoint, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Elunora-Request")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StationFailure(message: "Invalid response. Keep this photo and retry.")
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw StationFailure(message: result["error"] as? String ?? "Upload unavailable. Keep this photo and retry.")
        }
        return result
    }
}

@MainActor final class CaptureModel: ObservableObject {
    @Published var overlayLibrary:EventBoothOverlayLibrary?
    @Published var link = ""
    @Published var eventName = ""
    @Published var notice = "Choose an event to connect this booth."
    @Published var pending: PendingPhoto?
    @Published var sessionDesign:BoothPhotoDesign?
    @Published private(set) var sessionPhotos: [BoothSessionPhoto] = []
    private var collectingSession = false
    var sessionActive: Bool { collectingSession || !sessionPhotos.isEmpty }
    private var sessionURL: URL { pendingURL.deletingLastPathComponent().appendingPathComponent("session.json") }
    @Published var invitationChannels: [String] = []
    @Published private(set) var sharingAvailable = false
    @Published private(set) var delivery: BoothDelivery?
    @Published private(set) var artworkEventID:String?
    var artworkKey:String {artworkEventID.map{SHA256.hash(data:Data($0.utf8)).map{String(format:"%02x",$0)}.joined()} ?? designEventKey}
    var presetStore: WeddingBoothPresetStore { WeddingBoothPresetStore(url: pendingURL.deletingLastPathComponent().appendingPathComponent("wedding-presets.json")) }
    private var deliveryURL: URL { pendingURL.deletingLastPathComponent().appendingPathComponent("guest-delivery.json") }
    @Published var wantsInvitation = false
    @Published var invitationChannel = "email"
    @Published var recipient = ""
    @Published var invitationConsent = false
    @Published var busy = false
    @Published var preview: UIImage?
    @Published var previewIsTest = false
    var canCapture: Bool { !busy && pending == nil && storageReady }
    private var token: String?
    var connected: Bool { token != nil && !eventName.isEmpty }
    var designEventKey: String { token.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() } ?? "" }
    private var storageReady = false
    private let pendingURL: URL
    private struct SavedStation: Codable { let token: String; let eventName: String; var invitationChannels: [String]? = nil; var sharingAvailable: Bool? = nil; var artworkEventID:String? = nil }
    private var stationURL: URL { pendingURL.deletingLastPathComponent().appendingPathComponent("station.json") }

    private let parseStationToken: (String) throws -> String
    private let stationRequest: (String, String, PendingPhoto?) async throws -> [String: Any]
    let isAzure: Bool
    init(ownerEmail: String, isAzure: Bool = false, parseToken: @escaping (String) throws -> String = StationAPI.token, request: @escaping (String, String, PendingPhoto?) async throws -> [String: Any] = { try await StationAPI.call(token: $0, action: $1, photo: $2) }) {
        self.isAzure = isAzure; self.parseStationToken = parseToken; self.stationRequest = request
        let ownerKey = SHA256.hash(data: Data(ownerEmail.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        pendingURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OwnerBooth", isDirectory: true).appendingPathComponent(ownerKey, isDirectory: true).appendingPathComponent("pending-capture.json")
        do {
            try FileManager.default.createDirectory(at: pendingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var directory = pendingURL.deletingLastPathComponent()
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            if let data = try? Data(contentsOf: stationURL), let saved = try? JSONDecoder().decode(SavedStation.self, from: data) { token = saved.token; artworkEventID=saved.artworkEventID; eventName = saved.eventName; invitationChannels = saved.invitationChannels ?? []; sharingAvailable = saved.sharingAvailable ?? false; notice = "Event connection restored. Submit a test photo before opening the booth to guests." }
            if FileManager.default.fileExists(atPath: pendingURL.path) {
                let recovered = try JSONDecoder().decode(PendingPhoto.self, from: Data(contentsOf: pendingURL))
                pending = recovered; preview = UIImage(data: recovered.jpeg)
                if let contact = recovered.contact { wantsInvitation = true; invitationChannel = contact.channel; recipient = contact.recipient; invitationConsent = contact.consent }
                previewIsTest = recovered.isTest ?? true
                eventName = recovered.eventName; token = recovered.token
                notice = "Recovered a pending photo. Retry to confirm its receipt."
            }
            if FileManager.default.fileExists(atPath: sessionURL.path) {
                let session = try JSONDecoder().decode(BoothSession.self, from: Data(contentsOf: sessionURL))
                guard session.photos.count <= 3, session.photos.allSatisfy({ UIImage(data: $0.jpeg) != nil }) else { throw StationFailure(message: "Invalid saved session.") }
                if pending == nil { token = session.token; eventName = session.eventName }
                guard token == session.token else { throw StationFailure(message: "Saved session belongs to a different event.") }
                sessionDesign=session.design;sessionPhotos = session.photos; collectingSession = pending == nil
                if pending == nil { notice = "Your photo session was recovered. Choose a favorite or finish capturing." }
            }
            if let data = try? Data(contentsOf: deliveryURL) {
                let saved = try JSONDecoder().decode(BoothDelivery.self, from: data)
                if saved.eventKey == designEventKey, saved.savedAt.addingTimeInterval(14 * 86400) > Date() { delivery = saved }
            }
            storageReady = true
        } catch { notice = "Cannot recover or save photos. Resolve device storage before capturing photos." }
    }

    private func save(_ photo: PendingPhoto) throws {
        try JSONEncoder().encode(photo).write(to: pendingURL, options: [.atomic, .completeFileProtection])
        pending = photo
    }

    func connect(eventID:String? = nil) async {
        guard !busy, pending == nil, !sessionActive, storageReady else { return }
        busy = true; defer { busy = false }
        overlayLibrary=nil
        artworkEventID=eventID.flatMap{UUID(uuidString:$0)?.uuidString.lowercased()};token = nil; eventName = ""
        do {
            let candidate = try parseStationToken(link)
            let info = try await stationRequest(candidate, "info", nil)
            guard let name = info["name"] as? String, info["purpose"] as? String == "capture" else {
                throw StationFailure(message: "This link is not a capture station.")
            }
            if isAzure,info["overlayLibrary"] != nil {try acceptOverlayLibrary(info,expected:eventID)}
            invitationChannels = info["invitationChannels"] as? [String] ?? []
            sharingAvailable = info["sharingAvailable"] as? Bool ?? false
            if !invitationChannels.contains(invitationChannel) { invitationChannel = invitationChannels.first ?? "email" }
            try JSONEncoder().encode(SavedStation(token: candidate, eventName: name, invitationChannels: invitationChannels, sharingAvailable: sharingAvailable, artworkEventID:artworkEventID)).write(to: stationURL, options: [.atomic, .completeFileProtection])
            try clearDelivery()
            token = candidate; eventName = name; link = ""
            notice = isAzure ? "Connected. Photos enter this event’s gallery and print queue." : "Connected. Approved photos will enter this event's gallery and print queue."
        } catch { notice = error.localizedDescription }
    }

    private func acceptOverlayLibrary(_ info:[String:Any],expected:String?) throws {
        guard let event=info["eventId"] as? String,UUID(uuidString:event) != nil,expected == nil || expected?.lowercased()==event.lowercased(),let raw=info["overlayLibrary"] else {throw StationFailure(message:"Refresh this event’s booth designs before opening to guests.")}
        let value=try JSONDecoder().decode(EventBoothOverlayLibrary.self,from:JSONSerialization.data(withJSONObject:raw))
        overlayLibrary=try value.validated(for:event);artworkEventID=event.lowercased()
    }
    func refreshOverlayLibrary() async throws {
        guard isAzure,let candidate=token,!busy,pending==nil,!sessionActive else {return}
        let key=designEventKey,event=artworkEventID
        let info=try await stationRequest(candidate,"info",nil)
        guard candidate==token,key==designEventKey,!Task.isCancelled else{throw CancellationError()}
        try acceptOverlayLibrary(info,expected:event)
    }

    func makeTestPhoto() {
        guard !busy, pending == nil, storageReady else { return }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 1200), format: format).image { context in
            UIColor(red: 0.92, green: 0.9, blue: 0.85, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1200))
            let text = "ATELIER ELUNORA\nTEST PHOTO\n\(Date().formatted())"
            text.draw(in: CGRect(x: 180, y: 380, width: 1440, height: 500), withAttributes: [.font: UIFont.systemFont(ofSize: 72), .foregroundColor: UIColor.darkGray])
        }
        acceptPhoto(image, isTest: true)
    }

    @discardableResult func acceptPhoto(_ image: UIImage, isTest: Bool = false) -> Bool {
        guard canCapture else { return false }
        do {
            try clearDelivery()
            // Redrawing applies UIImage orientation and bounds memory/upload size.
            guard image.size.width > 0, image.size.height > 0 else {
                throw StationFailure(message: "The camera returned an empty photo. Please try again.")
            }
            let scale = min(1, 2400 / max(image.size.width, image.size.height))
            let size = CGSize(width: max(1, floor(image.size.width * scale)), height: max(1, floor(image.size.height * scale)))
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
            let normalized = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            var encoded: Data?
            for quality in [CGFloat(0.90), 0.80, 0.65, 0.50, 0.35] {
                if let data = normalized.jpegData(compressionQuality: quality), data.count <= 4_194_304 {
                    encoded = data; break
                }
            }
            guard let jpeg = encoded else { throw StationFailure(message: "This photo is too large. Please try again.") }
            if collectingSession, let token {
                guard sessionPhotos.count < 3 else { return false }
                let photos = sessionPhotos + [BoothSessionPhoto(id: UUID(), jpeg: jpeg, isTest: isTest)]
                try JSONEncoder().encode(BoothSession(token: token, eventName: eventName, photos: photos,design:sessionDesign)).write(to: sessionURL, options: [.atomic, .completeFileProtection])
                sessionPhotos = photos
                notice = photos.count == 3 ? "Choose your favorite photo to make into a magnet." : "Photo \(photos.count) of 3 saved on this device."
                return true
            }
            if let token {
                try save(PendingPhoto(requestId: UUID(), token: token, eventName: eventName, jpeg: jpeg, isTest: isTest))
                notice = "Happy with your photo? Approve it to send it to your event."
            } else {
                notice = "Local preview only. Open Station setup and connect an event, then take a new photo to submit."
            }
            preview = UIImage(data: jpeg); previewIsTest = isTest
            return true
        } catch { notice = error.localizedDescription; return false }
    }

    @discardableResult func startSession() -> Bool {
        guard canCapture, connected, !sessionActive, let token else { return false }
        do {
            try JSONEncoder().encode(BoothSession(token: token, eventName: eventName, photos: [],design:sessionDesign)).write(to: sessionURL, options: [.atomic, .completeFileProtection])
            collectingSession = true; resetContact(); return true
        } catch { notice = "Cannot save a photo session. Check device storage."; return false }
    }

    @discardableResult func chooseFavorite(_ id: UUID) -> Bool {
        guard !busy, pending?.attempted != true, let token,
              let photo = sessionPhotos.first(where: { $0.id == id }) else { return false }
        do {
            // All candidates stay on this device until the chosen photo's receipt is confirmed.
            try save(PendingPhoto(requestId: UUID(), token: token, eventName: eventName, jpeg: photo.jpeg, isTest: photo.isTest, sourcePhotoID:photo.id))
            collectingSession = false; preview = UIImage(data: photo.jpeg); previewIsTest = photo.isTest
            notice = "Your favorite is selected. Adjust its magnet preview before saving."; return true
        } catch { notice = "Could not save your favorite. Your session photos are retained."; return false }
    }

    func discardSession() {
        guard !busy, pending?.attempted != true else { return }
        do {
            if FileManager.default.fileExists(atPath: sessionURL.path) { try FileManager.default.removeItem(at: sessionURL) }
            sessionPhotos = []; collectingSession = false;sessionDesign=nil; retake()
        } catch { notice = "Could not clear the saved session. Please retry." }
    }

    @discardableResult func applyDesign(_ design: BoothPhotoDesign) -> Bool {
        guard !busy, var photo = pending, !photo.attempted else { return false }
        do {
            let original = photo.originalJPEG ?? photo.jpeg
            guard let image = UIImage(data: original) else { throw StationFailure(message: "The original photo is unavailable.") }
            let rendered = BoothPhotoRenderer.render(image, design: design)
            guard let jpeg = rendered.jpegData(compressionQuality: 0.9), jpeg.count <= 4_194_304 else {
                throw StationFailure(message: "This design could not be saved. Try a simpler crop.")
            }
            photo.originalJPEG = original; photo.design = design; photo.jpeg = jpeg
            if photo.gif != nil { photo.gif = try BoothGIFRenderer.make(photos: sessionPhotos, design: design) }
            try save(photo)
            preview = UIImage(data: jpeg)
            notice = "Your magnet preview is saved. Keep it to send, or adjust it again."
            return true
        } catch { notice = error.localizedDescription; return false }
    }

    @discardableResult func setAnimation(_ included: Bool) -> Bool {
        guard !busy, var photo = pending, !photo.attempted, !included || sharingAvailable else { return false }
        do {
            photo.gif = included ? try BoothGIFRenderer.make(photos: sessionPhotos, design: photo.design ?? BoothPhotoDesign()) : nil
            try save(photo); return true
        } catch { notice = error.localizedDescription; return false }
    }
    @discardableResult func beginGuest() -> Bool {
        guard !busy, pending == nil else { return false }
        do { try clearDelivery(); resetContact();preview=nil;previewIsTest=false; return true }
        catch { notice = "Could not clear the previous guest's sharing screen. Please ask the attendant."; return false }
    }
    // Used only by completion timers/Next guest. Never abandons an unfinished session.
    @discardableResult func finishGuestDisplay() -> Bool {
        guard canCapture, !sessionActive else { return false }
        return beginGuest()
    }
    private func clearDelivery() throws {
        if FileManager.default.fileExists(atPath: deliveryURL.path) { try FileManager.default.removeItem(at: deliveryURL) }
        delivery = nil
    }

    func retake() {
        guard !busy, pending?.attempted != true else { return }
        do {
            if FileManager.default.fileExists(atPath: pendingURL.path) { try FileManager.default.removeItem(at: pendingURL) }
            pending = nil; preview = nil; collectingSession = !sessionPhotos.isEmpty; resetContact(); notice = "Ready for another photo."
        } catch { notice = "Could not clear the saved photo. Please retry." }
    }

    // Clear visible guest data; keep an unconfirmed request frozen for owner recovery.
    func protectGuestPrivacy() {
        resetContact()
        if pending==nil && !busy {
            do {try clearDelivery();preview=nil;previewIsTest=false} catch {notice="Saved guest display needs owner attention."}
        }
    }
    private func resetContact() { wantsInvitation = false; recipient = ""; invitationConsent = false }
    private func clearReceived() throws {
        if let photo = pending {
            let saved = BoothDelivery(photo: photo.jpeg, gif: photo.gif, receipt: photo.sharing, eventKey: designEventKey, savedAt: Date())
            try JSONEncoder().encode(saved).write(to: deliveryURL, options: [.atomic, .completeFileProtection])
            delivery = saved
        }
        if FileManager.default.fileExists(atPath: sessionURL.path) { try FileManager.default.removeItem(at: sessionURL) }
        try FileManager.default.removeItem(at: pendingURL)
        sessionPhotos = []; collectingSession = false;sessionDesign=nil
        pending = nil; preview = nil; resetContact()
    }
    func finishReceivedPhoto() {
        guard !busy, pending?.received == true else { return }
        do { try clearReceived(); notice = "Photo received. Ask the attendant if your invitation needs attention." }
        catch { notice = "Could not clear the saved photo. Please retry." }
    }

    func handoff(design:BoothPhotoDesign) async {
        guard !busy,var photo=pending else{return};busy=true;defer{busy=false}
        do {
            if photo.handedOff != true {
                guard !photo.attempted else{throw StationFailure(message:"Finish this photo on the capture iPad before changing modes.")}
                photo.jpeg=photo.originalJPEG ?? photo.jpeg;photo.design=design;photo.frames=sessionPhotos.count==3 ? sessionPhotos.map(\.jpeg):[photo.jpeg];photo.handedOff=true;photo.attempted=true;photo.contact=nil;photo.gif=nil;try save(photo)
            }
            let result=try await stationRequest(photo.token,"handoff",photo)
            guard result["handedOff"] as? Bool==true else{throw StationFailure(message:"Handoff receipt unconfirmed. Retry this session.")}
            photo.received=true;try save(photo);try clearReceived();try clearDelivery();notice="Sent to the sharing station. Ready for the next guest."
        }catch{notice="\(error.localizedDescription) The session stays saved for retry."}
    }
    func submit() async {
        guard !busy, var photo = pending else { return }
        busy = true; defer { busy = false }
        do {
            if !photo.attempted && wantsInvitation {
                guard invitationChannels.contains(invitationChannel) else { throw CustomerError(message: "This invitation option is not enabled. Choose another option or skip the invitation.") }
                photo.contact = try BoothContact.validated(channel: invitationChannel, recipient: recipient, consent: invitationConsent)
            }
            photo.attempted = true
            try save(photo) // Persist before networking; keep the same UUID and bytes on every retry.
            notice = "Sending photo…"
            if photo.handedOff == true {throw StationFailure(message:"Retry handoff instead of submitting this photo locally.")}
            let shareOnly = photo.received == true && photo.contact == nil && sharingAvailable
            let result = try await stationRequest(photo.token, shareOnly ? "share" : "submit", photo)
            guard result["received"] as? Bool == true else { throw StationFailure(message: "Receipt unconfirmed. Retry this photo.") }
            photo.received = true
            if let sharing = result["sharing"] as? [String: Any] { photo.sharing = BoothShareReceipt.parse(sharing) }
            try save(photo)
            if sharingAvailable && photo.sharing == nil { throw StationFailure(message: "Photo received, but its private sharing link is not ready. Retry to request it without creating another print job.") }
            if photo.contact != nil {
                guard let invitation = result["invitation"] as? [String: Any] else { throw CustomerError(message: "Photo received, but invitation support is unavailable. Ask the attendant.") }
                guard let status = invitation["status"] as? String, ["queued", "reserved", "accepted"].contains(status) else { throw CustomerError(message: invitation["message"] as? String ?? "Photo received. Ask the attendant about your invitation.") }
            }
            try clearReceived()
            notice = photo.contact == nil ? (isAzure ? "Photo received by the event gallery and saved in its print queue." : "Photo received by the event gallery and print queue.") : "Photo received. Your photo invitation is queued or being sent. Check your email."
        } catch { notice = "\(error.localizedDescription) The saved photo is retained for retry." }
    }
}
