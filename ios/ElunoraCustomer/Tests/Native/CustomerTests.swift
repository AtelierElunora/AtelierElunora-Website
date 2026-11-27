import ImageIO
import CoreImage
import XCTest
import UIKit
import Security
import CryptoKit
import MSAL
@testable import ElunoraCustomer

final class CustomerDomainTests: XCTestCase {
    @MainActor func testTakePhotoExitClosesOrderAndResetsCaptureNavigation() {
        let journey = CustomerJourney(), previous = journey.captureNavigationID
        journey.openOrder(); XCTAssertTrue(journey.showingOrder)
        journey.openCapture()
        XCTAssertEqual(journey.tab, .capture); XCTAssertFalse(journey.showingOrder)
        XCTAssertNotEqual(journey.captureNavigationID, previous)
    }
    func testLinksRejectForeignAndAmbiguousInvitations() {
        let token = String(repeating: "a", count: 64)
        XCTAssertEqual(CustomerLink.parse(URL(string: "https://www.atelierelunora.com/pages/share-photos#event=\(token)")!), .event("https://www.atelierelunora.com/pages/share-photos#event=\(token)"))
        for value in ["https://attacker.invalid/pages/client-gallery", "http://atelierelunora.com/pages/client-gallery", "https://user@atelierelunora.com/pages/client-gallery", "https://atelierelunora.com:443/pages/client-gallery", "https://atelierelunora.com/pages/share-photos#event=\(token)&event=\(token)"] {
            XCTAssertNil(CustomerLink.parse(URL(string: value)!))
        }
    }
    @MainActor func testAzureEventLinksAndTransferURLsRejectCredentialLeaks() throws {
        let token = String(repeating: "a", count: 64)
        let base = EventUploadModel.azureEndpoint.absoluteString
        XCTAssertEqual(try EventUploadModel.linkToken(base + "event-share#event=" + token, azure: true), token)
        for suffix in ["event-share?extra=1#event=" + token, "event-share#event=" + token + "&other=x", "event-share#event=" + token + "&event=" + token] {
            XCTAssertThrowsError(try EventUploadModel.linkToken(base + suffix, azure: true))
        }
        XCTAssertThrowsError(try EventUploadModel.linkToken("https://atelierelunora.com/pages/share-photos#event=" + token, azure: true))
        let upload = base + "event-uploads/00000000-0000-4000-8000-000000000031"
        XCTAssertNotNil(EventUploadModel.azureStorageURL(upload, upload: true))
        for value in [upload + "?token=" + token, upload + "#secret", upload.replacingOccurrences(of: "https://", with: "https://user@"), upload.replacingOccurrences(of: "event-uploads", with: "event-preview"), "https://attacker.invalid/api/event-uploads/00000000-0000-4000-8000-000000000031"] {
            XCTAssertNil(EventUploadModel.azureStorageURL(value, upload: true))
        }
    }
    func testUploadFailureIncludesServerReasonAndHTTPStatus() {
        XCTAssertTrue(UploadFailureDescription.message(status: 415, code: "invalid_jpeg").contains("Import it again"))
        XCTAssertTrue(UploadFailureDescription.message(status: 415, code: "invalid_jpeg").contains("HTTP 415"))
        XCTAssertTrue(UploadFailureDescription.message(status: 503, code: nil).contains("HTTP 503"))
    }
    func testCropEdgesAndUnmovableAxis() {
        XCTAssertEqual(CropGeometry.side(width: 4000, height: 2000, zoom: 2), 1000)
        XCTAssertEqual(CropGeometry.shifted(position: 50, translation: 5000, imageDimension: 4000, cropSide: 1000, viewSide: 300), 0)
        XCTAssertEqual(CropGeometry.shifted(position: 50, translation: -5000, imageDimension: 4000, cropSide: 1000, viewSide: 300), 100)
        XCTAssertEqual(CropGeometry.shifted(position: 50, translation: 100, imageDimension: 2000, cropSide: 2000, viewSide: 300), 50)
        XCTAssertEqual(CropGeometry.clamped(.nan, 1...3), 1)
    }
    func testRetryPolicyDoesNotAutomaticallyRetryAccessDenials() {
        XCTAssertFalse(UploadRetryPolicy.retryable(status: 403))
        XCTAssertFalse(UploadRetryPolicy.retryable(status: 400))
        XCTAssertTrue(UploadRetryPolicy.retryable(status: 503))
        XCTAssertTrue(UploadRetryPolicy.retryable(status: nil))
        XCTAssertLessThanOrEqual(UploadRetryPolicy.delay(attempt: 100), 300)
    }
    func testLegacyCheckoutReceiptAndDateRoundTrip() throws {
        let old = try JSONDecoder().decode(CheckoutReceipt.self, from: Data(#"{"checkoutUrl":"https://atelierelunora.com/checkout","reference":"r"}"#.utf8))
        XCTAssertNil(old.draft)
        var receipt = old; receipt.date = Date(timeIntervalSince1970: 1000)
        receipt.draft = OrderDraft(items: [PhotoDraft(id: "p")])
        let restored = try JSONDecoder().decode(CheckoutReceipt.self, from: JSONEncoder().encode(receipt))
        XCTAssertEqual(restored.date, receipt.date)
        XCTAssertEqual(restored.draft, receipt.draft)
        XCTAssertNil(restored.checkoutCompletion)
        receipt.checkoutCompletion = CheckoutCompletion(reference: receipt.reference)
        receipt.draft?.finishCheckout(reference: receipt.reference)
        let completed = try JSONDecoder().decode(CheckoutReceipt.self, from: JSONEncoder().encode(receipt))
        XCTAssertEqual(completed.checkoutCompletion?.reference, receipt.reference)
        let newOrder = try XCTUnwrap(completed.draft).newOrder()
        XCTAssertNil(newOrder.checkoutCompletion); XCTAssertFalse(newOrder.consent)
        XCTAssertNotEqual(newOrder.orderId, completed.draft?.orderId)
        XCTAssertEqual(newOrder.items, completed.draft?.items)
    }
}

@MainActor final class OwnerCardSetPrintingTests: XCTestCase {
    func testPaidCardSetReplyKeepsProofRevisionCountsAndSourceCrop() throws {
        let data = Data(#"{"id":"synthetic","count":150,"payment":"paid","preparation":"submitted","productId":"save-the-date-photo-magnets","details":{"style":"ae-french-baroque"},"revision":2,"approvedAt":null,"hasArtwork":true,"queuedSheets":0,"availableSources":["magnet"],"sourcePhotoId":"source","sourceCrop":{"x":25,"y":75,"zoom":1.5}}"#.utf8)
        let proof = try JSONDecoder().decode(OwnerCardSetProof.self, from: data)
        XCTAssertEqual(proof.count, 150); XCTAssertEqual(proof.revision, 2); XCTAssertNil(proof.approvedAt)
        XCTAssertEqual(proof.details["style"], "ae-french-baroque"); XCTAssertEqual(proof.sourceCrop?.zoom, 1.5)
    }
    func testFrenchBackingCardHasTheCurrentArtworkAndNoPrintedMagnet() throws {
        let product = NativeShopProduct(id: "save-the-date-photo-magnets", title: "Synthetic set", imageURL: nil, variants: [], currency: "USD")
        var draft = NativeProductDraft(product: product); draft.cardHeading = "Save the Date"
        let style = try XCTUnwrap(OwnerCardPrintStyles.all.first { $0.id == "ae-french-baroque" })
        XCTAssertNotNil(UIImage(named: try XCTUnwrap(style.asset)))
        let result = OwnerBackingCardRenderer.render(draft, details: ["names": "Emma & Oliver", "date": "September 18, 2027", "invitation": "Invitation to follow"], style: style, custom: nil)
        XCTAssertTrue(result.1); XCTAssertEqual(result.0.size, CGSize(width: 1500, height: 2100))
        let image = try XCTUnwrap(result.0.cgImage?.cropping(to: CGRect(x: 735, y: 1020, width: 30, height: 30)))
        let pixel = CIImage(cgImage: image).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: CGRect(x: 0, y: 0, width: 30, height: 30))])
        var rgba = [UInt8](repeating: 0, count: 4)
        CIContext().render(pixel, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertGreaterThan(rgba[0], 190); XCTAssertGreaterThan(rgba[1], 190); XCTAssertGreaterThan(rgba[2], 190)
    }
    func testProofFailuresExplainApprovalAndRefreshWithoutClaimingPrintingSucceeded() {
        XCTAssertTrue(AzurePhotoFailure.message(for: "customer_proof_approval_required", status: 409).text.contains("approval"))
        XCTAssertTrue(AzurePhotoFailure.message(for: "card_set_proof_changed", status: 409).text.contains("Refresh"))
    }
    func testCurrentOwnerPrintStylesDoNotChangeTheCustomerDesignerCatalog() {
        XCTAssertTrue(OwnerCardPrintStyles.all.contains { $0.id == "ae-french-baroque" })
        XCTAssertFalse(NativeCardStyle.all.contains { $0.id == "ae-french-baroque" })
    }
}

@MainActor final class CustomerPhotoTests: XCTestCase {
    var directory: URL!
    override func setUp() { directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }
    func testDraftRestorationAndMissingPhotos() throws {
        let first = PhotoStore(directory: directory)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800)).image { context in UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800)) }
        first.save(image)
        let photo = try XCTUnwrap(first.photos.first)
        first.toggleSelection(photo); first.order.items[0].zoom = 2; first.order.items[0].quantity = 6
        let restored = PhotoStore(directory: directory)
        XCTAssertEqual(restored.order, first.order)
        try FileManager.default.removeItem(at: photo.url)
        XCTAssertTrue(PhotoStore(directory: directory).order.items.isEmpty)
    }
    func testEventGuestConnectionUsesStableProfileAcrossRelaunchAndRotatesAtSignOut() throws {
        let first = PhotoStore(directory: directory, accountScoped: true)
        let guest = first.eventProfileID
        XCTAssertEqual(PhotoStore(directory: directory, accountScoped: true).eventProfileID, guest)
        let account = UUID()
        first.useAccount(account)
        XCTAssertEqual(first.eventProfileID, "account:" + account.uuidString)
        first.useAccount(nil)
        XCTAssertNotEqual(first.eventProfileID, guest)
        XCTAssertEqual(PhotoStore(directory: directory, accountScoped: true).eventProfileID, first.eventProfileID)
    }
    private func sampleImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800)).image { context in UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800)) }
    }
    func testSignOutHidesLocalPhotosAndDraftWithoutDeletingAccountFiles() throws {
        let account = UUID(), store = PhotoStore(directory: directory, accountScoped: true)
        store.useAccount(account); store.save(sampleImage())
        let photo = try XCTUnwrap(store.photos.first)
        store.order = OrderDraft(count: 6, items: [PhotoDraft(id: photo.id, quantity: 6)], consent: true)
        store.useAccount(nil)
        XCTAssertTrue(store.photos.isEmpty); XCTAssertTrue(store.order.items.isEmpty); XCTAssertFalse(store.order.consent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.url.path))
        store.useAccount(account)
        XCTAssertEqual(store.photos.map(\.id), [photo.id]); XCTAssertEqual(store.order.items.first?.quantity, 6)
    }
    func testAccountSwitchAndRelaunchKeepPrivatePhotoCollectionsSeparate() throws {
        let first = UUID(), second = UUID(), store = PhotoStore(directory: directory, accountScoped: true)
        store.useAccount(first); store.save(sampleImage()); let firstPhoto = try XCTUnwrap(store.photos.first)
        store.toggleSelection(firstPhoto)
        store.useAccount(second); XCTAssertTrue(store.photos.isEmpty); XCTAssertTrue(store.order.items.isEmpty)
        store.save(sampleImage()); let secondPhoto = try XCTUnwrap(store.photos.first)
        store.useAccount(first); XCTAssertEqual(store.photos.map(\.id), [firstPhoto.id]); XCTAssertEqual(store.order.items.map(\.id), [firstPhoto.id])
        let relaunched = PhotoStore(directory: directory, accountScoped: true)
        XCTAssertTrue(relaunched.photos.isEmpty)
        relaunched.useAccount(second); XCTAssertEqual(relaunched.photos.map(\.id), [secondPhoto.id])
        relaunched.useAccount(first); XCTAssertEqual(relaunched.photos.map(\.id), [firstPhoto.id])
    }
    func testAnonymousCaptureHandoffDoesNotFollowTheNextAccount() throws {
        let first = UUID(), second = UUID(), store = PhotoStore(directory: directory, accountScoped: true)
        store.save(sampleImage()); let guestPhoto = try XCTUnwrap(store.photos.first)
        store.order = OrderDraft(items: [PhotoDraft(id: guestPhoto.id)], consent: true)
        store.useAccount(first)
        XCTAssertEqual(store.photos.map(\.id), [guestPhoto.id]); XCTAssertFalse(store.order.consent)
        store.useAccount(nil); XCTAssertTrue(store.photos.isEmpty)
        store.save(sampleImage()); let nextGuestPhoto = try XCTUnwrap(store.photos.first)
        store.useAccount(second); XCTAssertEqual(store.photos.map(\.id), [nextGuestPhoto.id]); XCTAssertFalse(store.photos.contains { $0.id == guestPhoto.id })
        store.useAccount(first); XCTAssertEqual(store.photos.map(\.id), [guestPhoto.id])
    }
    func testLateCameraAndImportResultsCannotPopulateAnotherAccount() throws {
        let store = PhotoStore(directory: directory, accountScoped: true)
        store.useAccount(UUID()); let oldSession = store.photoSessionID
        let image = sampleImage(), jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        store.useAccount(nil); store.useAccount(UUID())
        store.save(image, expectedSession: oldSession); store.saveImported(jpeg, expectedSession: oldSession)
        XCTAssertTrue(store.photos.isEmpty)
        store.saveImported(jpeg, expectedSession: store.photoSessionID); XCTAssertEqual(store.photos.count, 1)
    }
    func testLegacyUnassignedPhotosArePreservedButNeverAutoAssigned() throws {
        let legacy = PhotoStore(directory: directory); legacy.save(sampleImage()); let photo = try XCTUnwrap(legacy.photos.first)
        let isolated = PhotoStore(directory: directory, accountScoped: true)
        XCTAssertTrue(isolated.photos.isEmpty)
        isolated.useAccount(UUID()); XCTAssertTrue(isolated.photos.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.url.path))
    }
    func testThumbnailAndOriginalQualityRemainDistinct() async throws {
        let store = PhotoStore(directory: directory)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2000, height: 1000)).image { _ in }
        store.save(image)
        let photo = try XCTUnwrap(store.photos.first)
        let loaded = await store.loadThumbnail(photo)
        let thumbnail = try XCTUnwrap(loaded)
        XCTAssertLessThanOrEqual(max(thumbnail.cgImage!.width, thumbnail.cgImage!.height), 900)
        let pixels = await store.pixelSide(photo, draft: PhotoDraft(id: photo.id, zoom: 2))
        XCTAssertGreaterThan(pixels ?? 0, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.url.path))
    }
}

struct StubHTTPReply { let status: Int; let body: Any }

final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> Any)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let value = try Self.handler!(request)
            let reply = value as? StubHTTPReply
            let data = try JSONSerialization.data(withJSONObject: reply?.body ?? value)
            let response = HTTPURLResponse(url: request.url!, statusCode: reply?.status ?? 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
    static func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }
}

@MainActor final class CustomerCommerceTests: XCTestCase {
    private let eventID = "00000000-0000-0000-0000-000000000001"
    private let photoID = "00000000-0000-0000-0000-000000000002"
    private var network: URLSession!
    override func setUp() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        network = URLSession(configuration: configuration)
    }
    override func tearDown() { network.invalidateAndCancel(); StubURLProtocol.handler = nil }
    private func session(_ token: String = "test") -> CustomerSession { CustomerSession(access_token: token, refresh_token: token, expires_at: Date().timeIntervalSince1970 + 3600, email: "owner@example.invalid") }
    func testEmailNeverGrantsOwnerAccessAndAccountSwitchClearsDrafts() async throws {
        StubURLProtocol.handler = { _ in ["email": "customer@example.invalid", "owner": false, "mfaRequired": false, "aal": "aal2"] }
        let model = CommerceModel(base: URL(string: "https://example.invalid/")!, network: network, restoresSavedSession: false)
        try await model.accept(session())
        XCTAssertEqual(model.accessRole, .customer)
        model.saveGalleryDraft(OrderDraft(items: [PhotoDraft(id: photoID)]), eventId: eventID)
        model.toggleFavorite(photoID, eventId: eventID)
        try await model.accept(session("different"))
        XCTAssertTrue(model.galleryOrders.isEmpty)
        XCTAssertTrue(model.favorites.isEmpty)
    }
    func testInterruptedCheckoutReusesSelectionRevisionAndUploadedPhoto() async throws {
        let event = eventID, photoID = photoID
        var selection: [[String: Any]] = [], revision = 0, posts = 0, reserves = 0, checkoutCalls = 0
        StubURLProtocol.handler = { request in
            let path = request.url!.path
            if path == "/session" { return ["email": "customer@example.invalid", "owner": false, "mfaRequired": false, "aal": "aal1"] }
            if path == "/experience" {
                let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(request)) as! [String: Any]
                switch body["action"] as? String {
                case "studio": return ["link": "test-link", "eventId": event]
                case "reserve": reserves += 1; return ["photoId": photoID, "ready": true]
                default: return [:]
                }
            }
            if path.hasSuffix("/pricing") { return ["currency": "USD", "enabled": true, "packs": [["count": 6, "cents": 2499, "variant": "variant"]]] }
            if path.hasSuffix("/selection") {
                if request.httpMethod == "POST" {
                    let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(request)) as! [String: Any]
                    selection = body["items"] as! [[String: Any]]; revision += 1; posts += 1
                }
                return ["revision": revision, "items": selection]
            }
            if path.hasSuffix("/checkout") {
                checkoutCalls += 1
                if checkoutCalls == 1 { throw URLError(.networkConnectionLost) }
                return ["checkoutUrl": "https://www.atelierelunora.com/checkout", "reference": "reference"]
            }
            throw URLError(.unsupportedURL)
        }
        let model = CommerceModel(base: URL(string: "https://example.invalid/")!, network: network, restoresSavedSession: false)
        try await model.accept(session())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let photos = PhotoStore(directory: directory)
        photos.save(UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { _ in })
        let draft = PhotoDraft(id: try XCTUnwrap(photos.photos.first).id, quantity: 6)
        let pack = MagnetPack(count: 6, cents: 2499, variant: "variant")
        do { _ = try await model.prepareCheckout(entries: [draft], photos: photos.photos, pack: pack, imageStore: photos, consent: true, orderId: "stable-order"); XCTFail("Expected interrupted checkout") }
        catch { XCTAssertTrue(error is URLError) }
        let receipt = try await model.prepareCheckout(entries: [draft], photos: photos.photos, pack: pack, imageStore: photos, consent: true, orderId: "stable-order")
        XCTAssertEqual(receipt.reference, "reference")
        XCTAssertEqual(posts, 1); XCTAssertEqual(reserves, 1); XCTAssertEqual(checkoutCalls, 2)
    }
}

@MainActor final class CustomerEventRecoveryTests: XCTestCase {
    func testQueueRestoresAndRetriesSameRequestWithoutDuplicatingPhoto() async throws { try await recovery(azure: false) }
    func testAzureAnonymousQueueRestoresAfterLostResponseWithoutSignIn() async throws { try await recovery(azure: true) }
    func testGuestCropSurvivesLostResponseAndCannotChangeAfterUploadStarts()async throws{try await recovery(azure:true,cropping:true)}
    func testBorderedGuestCropSurvivesLostResponse()async throws{try await recovery(azure:true,cropping:true,withBorder:true)}
    private func recovery(azure: Bool,cropping:Bool=false,withBorder:Bool=false) async throws {
        let profile = "test-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let digest = SHA256.hash(data: Data(profile.utf8)).map { String(format: "%02x", $0) }.joined()
        defer { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: Bundle.main.bundleIdentifier ?? "ElunoraCustomer", kSecAttrAccount: "event-guest-v1-" + digest] as CFDictionary) }
        let photos = PhotoStore(directory: directory)
        photos.save(UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { _ in })
        let photo = try XCTUnwrap(photos.photos.first)
        let eventID = "00000000-0000-0000-0000-000000000001"
        var finishCalls = 0, requestIDs: [String] = []
        StubURLProtocol.handler = { request in
            if azure {
                XCTAssertEqual(request.url?.path, "/api/guest-experience")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            }
            let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(request)) as! [String: Any]
            switch body["action"] as? String {
            case "info": return ["name": "Test event", "eventId": eventID, "welcome": "", "moderation": true, "guestLimit": 12, "closesAt": "2030-01-01T00:00:00Z", "studio": false, "uploadLater": false]
            case "join": return ["joined": true, "eventId": eventID]
            case "reserve":
                if cropping{let crop=try XCTUnwrap(body["crop"] as? [String:Any]);XCTAssertEqual(crop["x"] as? Double,18);XCTAssertEqual(crop["y"] as? Double,76);XCTAssertEqual(crop["zoom"] as? Double,1.6);XCTAssertEqual((crop["border"] as? [String:Any])?["theme"] as? String,withBorder ? "christmas":nil)}else{XCTAssertNil(body["crop"])}
                requestIDs.append(body["requestId"] as! String);return ["ready":true]
            case "finish":
                finishCalls += 1
                if finishCalls == 1 { throw URLError(.networkConnectionLost) }
                return ["status": "pending"]
            case "photos": return ["photos": []]
            default: throw URLError(.unsupportedURL)
            }
        }
        let factory = { () -> URLSession in
            let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [StubURLProtocol.self]
            return URLSession(configuration: configuration)
        }
        let first = EventUploadModel(azureAuth: azure ? AzureSignInModel() : nil, networkFactory: factory)
        first.useProfile(profile)
        try await first.join((azure ? EventUploadModel.azureEndpoint.absoluteString + "event-share" : "https://www.atelierelunora.com/pages/share-photos") + "#event=" + String(repeating: "a", count: 64))
        let original=try Data(contentsOf:photo.url)
        if cropping{try first.saveCrop(PhotoDraft(id:photo.id,x:18,y:76,zoom:1.6,border:withBorder ? MagnetBorder(theme:.christmas):nil),eventID:eventID)}
        await first.enqueue([photo], store: photos)
        if cropping{XCTAssertThrowsError(try first.saveCrop(PhotoDraft(id:photo.id,x:99,y:0,zoom:2),eventID:eventID))}
        XCTAssertEqual(try Data(contentsOf:photo.url),original)
        XCTAssertEqual(first.queuedIDs, [photo.id])
        first.useProfile("cancel-timer-" + UUID().uuidString)
        let restored = EventUploadModel(azureAuth: azure ? AzureSignInModel() : nil, networkFactory: factory)
        restored.useProfile(profile)
        XCTAssertEqual(restored.queuedIDs, [photo.id])
        if cropping{XCTAssertEqual(restored.crop(photo.id),PhotoDraft(id:photo.id,x:18,y:76,zoom:1.6,border:withBorder ? MagnetBorder(theme:.christmas):nil))}
        await restored.resumeQueue(store: photos, force: true)
        XCTAssertTrue(restored.queuedIDs.isEmpty)
        XCTAssertTrue(restored.uploaded(photo.id))
        XCTAssertEqual(requestIDs.count, 2); XCTAssertEqual(requestIDs[0], requestIDs[1])
        restored.useProfile("cancel-timer-" + UUID().uuidString)
        StubURLProtocol.handler = nil
    }
}

@MainActor final class MemoryCustomerConnection: CustomerConnectionStorage {
    var data: Data?
    func read() -> Data? { data }
    func write(_ data: Data) throws { self.data = data }
    func clear() { data = nil }
}
@MainActor final class ReceiptFileTransfers: CustomerFileTransfers {
    var receipts: [String: Int] = [:]
    var attempts: [String] = []
    var actualUploads = 0
    var failuresRemaining = 0
    var cancellations: [String] = []
    func upload(id: String, request: URLRequest, file: URL) async throws -> Int {
        attempts.append(id)
        if let receipt = receipts[id] { return receipt }
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        if failuresRemaining > 0 { failuresRemaining -= 1; throw URLError(.networkConnectionLost) }
        actualUploads += 1; receipts[id] = 200; return 200
    }
    func acknowledge(_ id: String) { receipts[id] = nil }
    func cancel(prefix: String) async { cancellations.append(prefix) }
}
@MainActor final class CustomerCheckoutRecoveryTests: XCTestCase {
    func testPaymentFromHistoryFinishesOnlyItsMatchingDraft() throws {
        let model = CommerceModel(restoresSavedSession: false)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let photos = PhotoStore(directory: directory)
        var local = CheckoutReceipt(checkoutUrl: "https://www.atelierelunora.com/checkouts/test", reference: "local-checkout")
        local.draft = photos.order; local.localPhotos = true
        model.completeCheckout(local, imageStore: photos)
        XCTAssertEqual(photos.order.checkoutCompletion?.reference, local.reference)
        photos.startNewOrder()
        model.completeCheckout(local, imageStore: photos)
        XCTAssertNil(photos.order.checkoutCompletion, "An older payment must not finish a new draft")
        var gallery = CheckoutReceipt(checkoutUrl: local.checkoutUrl, reference: "gallery-checkout")
        gallery.eventId = "event"; gallery.localPhotos = false; gallery.draft = OrderDraft()
        model.saveGalleryDraft(try XCTUnwrap(gallery.draft), eventId: "event")
        model.completeCheckout(gallery)
        XCTAssertEqual(model.galleryOrders["event"]?.checkoutCompletion?.reference, gallery.reference)
        model.saveGalleryDraft(OrderDraft(), eventId: "event")
        model.completeCheckout(gallery)
        XCTAssertNil(model.galleryOrders["event"]?.checkoutCompletion)
    }
    func testRelaunchResumesApprovedSnapshotAfterFinishFailureWithoutSecondPUT() async throws {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [StubURLProtocol.self]
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel(); StubURLProtocol.handler = nil }
        let storage = MemoryCustomerConnection(), transfers = ReceiptFileTransfers()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let photos = PhotoStore(directory: directory)
        photos.save(UIGraphicsImageRenderer(size: CGSize(width: 120, height: 100)).image { _ in })
        let approved = PhotoDraft(id: try XCTUnwrap(photos.photos.first).id, quantity: 6, x: 27, y: 63, zoom: 1.5)
        let pack = MagnetPack(count: 6, cents: 2499, variant: "variant")
        var finishCalls = 0, requestIDs: [String] = [], selection: [[String: Any]] = []
        StubURLProtocol.handler = { request in
            let path = request.url!.path
            if path == "/session" { return ["email": "customer@example.invalid", "owner": false, "mfaRequired": false, "aal": "aal1"] }
            if path == "/experience" {
                let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(request)) as! [String: Any]
                switch body["action"] as? String {
                case "studio": return ["link": "test-link", "eventId": "00000000-0000-0000-0000-000000000001"]
                case "reserve":
                    requestIDs.append(body["requestId"] as! String)
                    return ["photoId": "00000000-0000-0000-0000-000000000002", "ready": false, "uploadUrl": "https://example.invalid/storage/v1/object/upload/sign/gallery-originals/test"]
                case "finish":
                    finishCalls += 1
                    if finishCalls == 1 { throw URLError(.networkConnectionLost) }
                    return ["status": "approved"]
                default: return [:]
                }
            }
            if path.hasSuffix("/pricing") { return ["currency": "USD", "enabled": true, "packs": [["count": 6, "cents": 2499, "variant": "variant"]]] }
            if path.hasSuffix("/selection") {
                if request.httpMethod == "POST" {
                    let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(request)) as! [String: Any]
                    selection = body["items"] as! [[String: Any]]
                }
                return ["revision": selection.isEmpty ? 0 : 1, "items": selection]
            }
            if path.hasSuffix("/checkout") { return ["checkoutUrl": "https://www.atelierelunora.com/checkout", "reference": "saved-reference"] }
            throw URLError(.unsupportedURL)
        }
        func model() -> CommerceModel {
            CommerceModel(base: URL(string: "https://example.invalid/")!, network: network, restoresSavedSession: false, fileTransfers: transfers, connectionStore: storage)
        }
        let first = model()
        try await first.accept(CustomerSession(access_token: "test", refresh_token: "test", expires_at: Date().timeIntervalSince1970 + 3600))
        do { _ = try await first.prepareCheckout(entries: [approved], photos: photos.photos, pack: pack, imageStore: photos, consent: true, orderId: "same-order"); XCTFail("Expected interrupted finalization") }
        catch { XCTAssertTrue(error is URLError) }
        XCTAssertEqual(transfers.actualUploads, 1)
        let restored = model()
        XCTAssertEqual(restored.pendingCheckout?.entries, [approved])
        // A changed local draft cannot silently replace the previously approved snapshot.
        photos.order.items = [PhotoDraft(id: approved.id, quantity: 6, x: 99)]
        let receipt = try await restored.resumeCheckout(imageStore: photos)
        XCTAssertEqual(receipt.reference, "saved-reference")
        XCTAssertEqual(selection.first?["x"] as? Double, 27)
        XCTAssertEqual(requestIDs.count, 1)
        XCTAssertEqual(transfers.actualUploads, 1); XCTAssertEqual(transfers.attempts.count, 1)
        XCTAssertNil(restored.pendingCheckout); XCTAssertNil(model().pendingCheckout)
        XCTAssertTrue(transfers.receipts.isEmpty)
        restored.completeCheckout(receipt)
        XCTAssertEqual(restored.checkouts.first?.checkoutCompletion?.reference, receipt.reference)
        XCTAssertEqual(restored.checkouts.first?.draft?.checkoutCompletion?.reference, receipt.reference)
        let afterCompletion = model()
        do {
            _ = try await afterCompletion.prepareCheckout(entries: [approved], photos: photos.photos, pack: pack, imageStore: photos, consent: true, orderId: "same-order")
            XCTFail("A completed selection must not reopen its checkout after relaunch")
        } catch { XCTAssertTrue(error.localizedDescription.contains("checkout is complete")) }
    }
    func testLegacySavedConnectionDecodesWithoutPendingUpload() throws {
        let storage = MemoryCustomerConnection()
        storage.data = Data(#"{"auth":{"access_token":"a","refresh_token":"r","expires_at":2000000000},"uploads":{}}"#.utf8)
        let model = CommerceModel(restoresSavedSession: false, connectionStore: storage)
        XCTAssertEqual(model.session?.access_token, "a")
        XCTAssertNil(model.pendingCheckout)
    }
}


@MainActor final class CustomerPreflightRecoveryTests: XCTestCase {
    func testOfflinePreflightKeepsSnapshotAndResumesWithoutRotatingWorkspace() async throws {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [StubURLProtocol.self]
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel(); StubURLProtocol.handler = nil }
        let storage = MemoryCustomerConnection(), transfers = ReceiptFileTransfers()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let photos = PhotoStore(directory: directory)
        photos.save(UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { _ in })
        let draft = PhotoDraft(id: try XCTUnwrap(photos.photos.first).id, quantity: 6)
        let pack = MagnetPack(count: 6, cents: 2499, variant: "variant")
        transfers.failuresRemaining = 1
        var pricingCalls = 0, studioCalls = 0, finishCalls = 0, reserves = 0
        var reservedIDs: [String] = []
        var selection: [[String: Any]] = []
        StubURLProtocol.handler = { request in
            let path = request.url!.path
            if path == "/session" { return ["email": "customer@example.invalid", "owner": false, "mfaRequired": false, "aal": "aal1"] }
            if path == "/experience" {
                let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(request)) as! [String: Any]
                switch body["action"] as? String {
                case "studio": studioCalls += 1; return ["link": "test-link", "eventId": "00000000-0000-0000-0000-000000000001"]
                case "reserve":
                    reserves += 1; reservedIDs.append(body["requestId"] as! String)
                    return ["photoId": "00000000-0000-0000-0000-000000000002", "ready": false, "uploadUrl": "https://example.invalid/storage/v1/object/upload/sign/gallery-originals/test"]
                case "finish":
                    finishCalls += 1
                    if transfers.actualUploads == 0 { return StubHTTPReply(status: 503, body: ["error": "Could not complete this request. Please retry."]) }
                    return ["status": "approved"]
                default: return [:]
                }
            }
            if path.hasSuffix("/pricing") {
                pricingCalls += 1
                if pricingCalls == 1 { return StubHTTPReply(status: 503, body: ["error": "Could not complete this request. Please retry."]) }
                return ["currency": "USD", "enabled": true, "packs": [["count": 6, "cents": 2499, "variant": "variant"]]]
            }
            if path.hasSuffix("/selection") {
                if request.httpMethod == "POST" {
                    let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(request)) as! [String: Any]; selection = body["items"] as! [[String: Any]]
                }
                return ["revision": selection.isEmpty ? 0 : 1, "items": selection]
            }
            if path.hasSuffix("/checkout") { return ["checkoutUrl": "https://www.atelierelunora.com/checkout", "reference": "recovered"] }
            throw URLError(.unsupportedURL)
        }
        func model() -> CommerceModel { CommerceModel(base: URL(string: "https://example.invalid/")!, network: network, restoresSavedSession: false, fileTransfers: transfers, connectionStore: storage) }
        let first = model()
        try await first.accept(CustomerSession(access_token: "test", refresh_token: "test", expires_at: Date().timeIntervalSince1970 + 3600))
        do { _ = try await first.prepareCheckout(entries: [draft], photos: photos.photos, pack: pack, imageStore: photos, consent: true, orderId: "same-order"); XCTFail("Expected pricing failure") }
        catch { XCTAssertTrue(error.localizedDescription.contains("pricing, 503")) }
        let restored = model(); XCTAssertEqual(restored.pendingCheckout?.entries, [draft])
        do { _ = try await restored.resumeCheckout(imageStore: photos); XCTFail("Expected reservation interruption") } catch { XCTAssertTrue(error is URLError) }
        let receipt = try await model().resumeCheckout(imageStore: photos)
        XCTAssertEqual(receipt.reference, "recovered"); XCTAssertEqual(studioCalls, 1)
        XCTAssertEqual(reserves, 2); XCTAssertEqual(transfers.actualUploads, 1); XCTAssertEqual(finishCalls, 2)
        XCTAssertEqual(reservedIDs.first, reservedIDs.last)
        XCTAssertNil(model().pendingCheckout)
    }
}

final class BoothInvitationTests: XCTestCase {
    func testPendingCapturePreservesContactAndConfirmedReceipt() throws {
        let old = Data(#"{"requestId":"00000000-0000-4000-8000-000000000001","token":"station","eventName":"Event","jpeg":"aW1hZ2U=","attempted":true}"#.utf8)
        var pending = try JSONDecoder().decode(PendingPhoto.self, from: old)
        XCTAssertNil(pending.contact); XCTAssertNil(pending.received)
        pending.contact = try BoothContact.validated(channel: "email", recipient: "guest@example.test", consent: true)
        pending.received = true
        let restored = try JSONDecoder().decode(PendingPhoto.self, from: JSONEncoder().encode(pending))
        XCTAssertEqual(restored.contact, pending.contact); XCTAssertEqual(restored.received, true)
        XCTAssertEqual(restored.requestId, pending.requestId); XCTAssertEqual(restored.jpeg, pending.jpeg)
    }

    func testPrivateLinksRejectForeignHostsAndDuplicateTokens() {
        let token = String(repeating: "a", count: 64)
        XCTAssertEqual(BoothInviteLink.token("https://www.atelierelunora.com/pages/client-gallery#booth=\(token)"), token)
        XCTAssertEqual(BoothInviteLink.token("elunora://booth?booth=\(token)"), token)
        XCTAssertEqual(CustomerLink.parse(URL(string: "elunora://booth?booth=\(token)")!), .booth(token))
        for link in ["http://atelierelunora.com/pages/client-gallery#booth=\(token)", "https://evil.test/pages/client-gallery#booth=\(token)", "https://user@atelierelunora.com/pages/client-gallery#booth=\(token)", "elunora://booth?booth=\(token)&booth=\(token)"] { XCTAssertNil(BoothInviteLink.token(link)) }
    }
    func testContactRequiresConsentAndInternationalPhoneNumber() throws {
        XCTAssertEqual(try BoothContact.validated(channel: "email", recipient: " Guest@Example.test ", consent: true).recipient, "guest@example.test")
        XCTAssertEqual(try BoothContact.validated(channel: "sms", recipient: "+1 (555) 555-5555", consent: true).recipient, "+15555555555")
        XCTAssertThrowsError(try BoothContact.validated(channel: "sms", recipient: "5555555555", consent: true))
        XCTAssertThrowsError(try BoothContact.validated(channel: "email", recipient: "guest@example.test", consent: false))
    }
}

// Opt-in live regression: a disposable prototype password identity is prepared
// outside the app. Only the fixture path is passed to the test runner.
@MainActor final class AzureNativeSessionTests: XCTestCase {
    func testGuestDesignerSurvivesLiveSignInAndSessionRestore() async throws {
        guard let path = ProcessInfo.processInfo.environment["ELUNORA_NATIVE_JOURNEY_QA_PATH"] else {
            throw XCTSkip("Live designer sign-in fixture not requested")
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let auth = AzureSignInModel()
        try await waitForIdle(auth)
        if auth.email != nil { auth.signOut() }
        let guest = "guest:" + UUID().uuidString
        let product = try XCTUnwrap(NativeShopCatalog.bundled.products.first { $0.id == "christmas-photo-magnets" })
        let builder = NativeBuilderModel(product: product, profile: guest)
        let source = builder.folder
        var destination: URL?
        defer {
            auth.accountDidChange = nil
            auth.signOut()
            try? FileManager.default.removeItem(at: source.deletingLastPathComponent())
            if let destination { try? FileManager.default.removeItem(at: destination) }
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        try builder.importData(try XCTUnwrap(image.pngData()), forCard: false)
        builder.draft.names = "Sign-in continuity check"
        builder.setStep(.review)
        let draftID = builder.draft.id
        let journey = CustomerJourney(); journey.nativeBuilder = builder
        builder.beginSignIn()
        auth.accountDidChange = { identity in journey.accountWillChange(from: guest, to: identity) }
        auth.loginEmail = fixture.email; auth.password = fixture.password
        auth.begin()
        try await waitForIdle(auth)
        let account = try XCTUnwrap(auth.accountID, "The disposable customer fixture must sign in")
        destination = NativeDesignStorage.folder(profile: "account:" + account.uuidString, id: draftID)
        XCTAssertFalse(auth.boothEnabled)
        XCTAssertTrue(journey.nativeBuilder === builder)
        XCTAssertEqual(builder.draft.id, draftID)
        XCTAssertEqual(builder.step, .review)
        XCTAssertEqual(builder.profile, "account:" + account.uuidString)
        XCTAssertNil(builder.handoffError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let saved = try XCTUnwrap(NativeDesignStorage.drafts(profile: builder.profile).first { $0.id == draftID })
        XCTAssertEqual(saved.names, "Sign-in continuity check")
        XCTAssertEqual(saved.lastStep, .review)
        let restored = AzureSignInModel()
        try await waitForIdle(restored)
        XCTAssertEqual(restored.accountID, account)
        _ = try await restored.authenticatedRequest(path: "customer/photos")
        let reopened = NativeBuilderModel(product: product, profile: builder.profile, draft: saved)
        XCTAssertEqual(reopened.step, .review)
        XCTAssertNotNil(reopened.original)
    }
    func testPrivateKeychainSignInRestorationAndSignOut() async throws {
        guard let path = ProcessInfo.processInfo.environment["ELUNORA_NATIVE_QA_PATH"] else {
            throw XCTSkip("Live native auth fixture not requested")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        let auth = AzureSignInModel()
        try await waitForIdle(auth)
        if auth.email != nil { auth.signOut() }
        auth.loginEmail = fixture.email; auth.password = fixture.password
        auth.begin()
        try await waitForIdle(auth)
        let accountID = try XCTUnwrap(auth.accountID, "Native sign-in must connect to the account API")
        XCTAssertFalse(auth.boothEnabled, "Test customer must never acquire owner privileges")
        let restored = AzureSignInModel()
        try await waitForIdle(restored)
        XCTAssertEqual(restored.accountID, accountID, "Cached native sign-in must preserve account identity")
        let config = try MSALNativeAuthPublicClientApplicationConfig(clientId: "ae3f0867-acfd-4b78-8ea0-d20d039cfce8", tenantSubdomain: "elunoraprototype", challengeTypes: [.OOB, .password])
        config.cacheConfig.keychainSharingGroup = "com.atelierelunora.azureproduction"
        let client = try MSALNativeAuthPublicClientApplication(nativeAuthConfiguration: config)
        let cached = try XCTUnwrap(client.getNativeAuthUserAccount())
        let refreshed: String = try await withCheckedThrowingContinuation { continuation in
            let parameters = MSALSilentTokenParameters(scopes: ["api://d14bd791-fa8b-4688-a303-3d29b4ccddea/Customer.Access"], account: cached.account)
            parameters.forceRefresh = true
            client.acquireTokenSilent(with: parameters) { result, error in
                if let result { continuation.resume(returning: result.accessToken) }
                else { continuation.resume(throwing: URLError(.userAuthenticationRequired)) }
            }
        }
        XCTAssertFalse(refreshed.isEmpty)
        _ = try await restored.authenticatedRequest(path: "customer/photos")
        let storage = MemoryCustomerConnection()
        let originalScreens = CommerceModel(base: URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/")!, restoresSavedSession: false, connectionStore: storage)
        originalScreens.azureAuth = restored
        await originalScreens.useAzureAccount()
        XCTAssertEqual(originalScreens.accessRole, .customer)
        try await originalScreens.connectWorkspace()
        XCTAssertFalse(originalScreens.pricing?.packs.isEmpty ?? true)
        XCTAssertEqual(originalScreens.pricing?.enabled, false, "Shopify cutover must remain disabled")
        let privatePhotoID = UUID().uuidString.lowercased()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 64, height: 64)) }
        _ = try await restored.authenticatedRequest(path: "customer/photos", method: "POST", data: XCTUnwrap(image.jpegData(compressionQuality: 0.9)), headers: ["Content-Type": "image/jpeg", "X-Photo-ID": privatePhotoID])
        _ = try await restored.authenticatedRequest(path: "customer/photos")
        let galleries = try await originalScreens.assignedGalleries()
        XCTAssertEqual(galleries.count, 1, "Earlier Azure private uploads appear in the original gallery interface")
        let gallery = try XCTUnwrap(galleries.first)
        let detail = try await originalScreens.galleryDetail(gallery.id)
        XCTAssertEqual(detail.photos.first?.id, privatePhotoID)
        _ = try await originalScreens.galleryPreview(eventId: gallery.id, photoId: privatePhotoID)
        _ = try await restored.authenticatedRequest(path: "customer/photos/" + privatePhotoID, method: "DELETE")
        let saved = try JSONSerialization.jsonObject(with: XCTUnwrap(storage.data)) as? [String: Any]
        let savedAuth = saved?["auth"] as? [String: Any]
        XCTAssertEqual(savedAuth?["access_token"] as? String, "", "Native tokens stay in MSAL rather than the legacy session bridge")
        restored.signOut()
        await originalScreens.useAzureAccount()
        XCTAssertNil(originalScreens.session)

        let signedOut = AzureSignInModel()
        try await waitForIdle(signedOut)
        XCTAssertNil(signedOut.email)
        XCTAssertNil(signedOut.accountID)
    }
    private struct Fixture: Decodable { let email: String; let password: String }
    private func waitForIdle(_ model: AzureSignInModel) async throws {
        for _ in 0..<240 {
            if !model.busy { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("Native auth/account operation did not complete within 60 seconds")
        throw URLError(.timedOut)
    }
}

final class AzureInvitationHandoffTests: XCTestCase {
    @MainActor func testPendingInvitationSurvivesAccountSessionClearing() {
        let store = AzurePendingInvitationStore(service: "com.atelierelunora.azureproduction.qa." + UUID().uuidString)
        defer { store.clear() }
        let auth = AzureSignInModel()
        let model = AzurePhotosModel(auth: auth, invitationStore: store)
        let token = String(repeating: "a", count: 43)
        XCTAssertTrue(model.receiveInvitation(URL(string: "elunoraazureproduction://claim?token=\(token)")!))
        XCTAssertFalse(model.receiveInvitation(URL(string: "elunoraazureproduction://claim?token=bad")!))
        model.clearSession()
        XCTAssertEqual(model.invitationInput, token)
        let restored = AzurePhotosModel(auth: auth, invitationStore: store)
        XCTAssertEqual(restored.invitationInput, token)
        restored.forgetInvitation()
        XCTAssertTrue(AzurePhotosModel(auth: auth, invitationStore: store).invitationInput.isEmpty)
    }

    func testInvitationLinksRejectAmbiguousAndForeignInputs() {
        let token = String(repeating: "a", count: 43)
        XCTAssertEqual(AzureInvitationLink.token(token), token)
        XCTAssertEqual(AzureInvitationLink.token("elunoraazureproduction://claim?token=\(token)"), token)
        let web = "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/invitation"
        XCTAssertEqual(AzureInvitationLink.token(web + "#token=\(token)"), token)
        for invalid in [web + "#token=\(token)&token=\(token)", web + "?token=\(token)", web.replacingOccurrences(of: "https:", with: "http:") + "#token=\(token)", web.replacingOccurrences(of: "https://", with: "https://user@") + "#token=\(token)", web.replacingOccurrences(of: "/api/", with: ":443/api/") + "#token=\(token)", "elunoraazureproduction://claim/extra?token=\(token)", "elunoraazureproduction://claim?token=short", "elunoraazureproduction://claim?token=\(token)&other=value", "elunoraazureproduction://claim?token=\(token)#extra"] {
            XCTAssertNil(AzureInvitationLink.token(invalid))
        }
    }
    func testPendingSecretSurvivesStoreRecreationAndCanBeCleared() {
        let service = "com.atelierelunora.azureproduction.qa." + UUID().uuidString
        let store = AzurePendingInvitationStore(service: service)
        defer { store.clear() }
        let token = String(repeating: "a", count: 43)
        XCTAssertTrue(store.save(token))
        XCTAssertEqual(AzurePendingInvitationStore(service: service).load(), token)
        store.clear(); XCTAssertNil(store.load())
        XCTAssertTrue(store.save(token, receivedAt: Date().addingTimeInterval(-15 * 86400)))
        XCTAssertNil(store.load(), "Local invitation retention must expire")
        XCTAssertFalse(store.save("invalid"))
    }
}

@MainActor final class AzureBoothRecoveryTests: XCTestCase {
    func testQueuedInvitationClearsContactAndPhotoForTheNextGuest() async throws {
        let namespace = "azure-email-test-" + UUID().uuidString
        let ownerKey = SHA256.hash(data: Data(namespace.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(ownerKey)
        defer { try? FileManager.default.removeItem(at: directory) }
        var recipient: String?
        let request: (String, String, PendingPhoto?) async throws -> [String: Any] = { _, action, photo in
            if action == "info" { return ["name": "Email test event", "purpose": "capture", "invitationChannels": ["email"]] }
            recipient = photo?.contact?.recipient
            return ["received": true, "invitation": ["status": "queued"]]
        }
        let capture = CaptureModel(ownerEmail: namespace, isAzure: true, parseToken: { $0 }, request: request)
        capture.link = "test-token"; await capture.connect(); capture.makeTestPhoto()
        capture.wantsInvitation = true; capture.recipient = "qa@example.com"; capture.invitationConsent = true
        await capture.submit()
        XCTAssertEqual(recipient, "qa@example.com")
        XCTAssertNil(capture.pending); XCTAssertEqual(capture.recipient, "")
        XCTAssertFalse(capture.wantsInvitation); XCTAssertFalse(capture.invitationConsent)
        XCTAssertTrue(capture.notice.contains("queued"))
        let recovered = CaptureModel(ownerEmail: namespace, isAzure: true, parseToken: { $0 }, request: request)
        XCTAssertNil(recovered.pending); XCTAssertEqual(recovered.recipient, "")
    }
    func testOriginalCaptureRecoversAndRetriesTheSameRequestAfterNetworkFailure() async throws {
        let namespace = "azure-test-" + UUID().uuidString
        let ownerKey = SHA256.hash(data: Data(namespace.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(ownerKey)
        defer { try? FileManager.default.removeItem(at: directory) }
        var attempted: [UUID] = []
        var fail = true
        let request: (String, String, PendingPhoto?) async throws -> [String: Any] = { _, action, photo in
            if action == "info" { return ["name": "Azure test event", "purpose": "capture", "invitationChannels": []] }
            let photo = try XCTUnwrap(photo); attempted.append(photo.requestId)
            if fail { throw URLError(.networkConnectionLost) }
            return ["received": true]
        }
        let capture = CaptureModel(ownerEmail: namespace, isAzure: true, parseToken: { $0 }, request: request)
        capture.link = "test-token"; await capture.connect()
        XCTAssertTrue(capture.connected)
        capture.makeTestPhoto()
        let saved = try XCTUnwrap(capture.pending)
        await capture.submit()
        XCTAssertEqual(capture.pending?.requestId, saved.requestId)
        XCTAssertTrue(capture.pending?.attempted == true)
        let recovered = CaptureModel(ownerEmail: namespace, isAzure: true, parseToken: { $0 }, request: request)
        XCTAssertEqual(recovered.pending?.jpeg, saved.jpeg)
        XCTAssertEqual(recovered.pending?.requestId, saved.requestId)
        fail = false; await recovered.submit()
        XCTAssertNil(recovered.pending)
        XCTAssertEqual(attempted, [saved.requestId, saved.requestId])
        XCTAssertTrue(recovered.notice.contains("print queue"))
    }
}

@MainActor final class AzureEventLiveUploadTests: XCTestCase {
    func testPreparedCameraAndImportedPhotosTransferToAzureAsPending() async throws {
        guard let path = ProcessInfo.processInfo.environment["ELUNORA_EVENT_QA_PATH"] else { throw XCTSkip("Live event upload fixture not requested") }
        struct Fixture: Decodable { let url: String }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let profile = "live-upload-qa-" + UUID().uuidString.lowercased()
        let digest = SHA256.hash(data: Data(profile.utf8)).map { String(format: "%02x", $0) }.joined()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = PhotoStore(directory: directory)
        let model = EventUploadModel(azureAuth: AzureSignInModel())
        defer {
            model.useProfile("end-qa-" + UUID().uuidString)
            SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: Bundle.main.bundleIdentifier ?? "ElunoraCustomer", kSecAttrAccount: "event-guest-v1-" + digest] as CFDictionary)
            try? FileManager.default.removeItem(at: directory)
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 150, height: 100)).image { context in UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 150, height: 100)) }
        store.save(image); store.saveImported(try XCTUnwrap(image.pngData()))
        if ProcessInfo.processInfo.environment["ELUNORA_LARGE_EVENT_QA"] == "true" {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let large = UIGraphicsImageRenderer(size: CGSize(width: 4096, height: 3072), format: format).image { context in
                for y in stride(from: 0, to: 3072, by: 4) { for x in stride(from: 0, to: 4096, by: 4) {
                    let red = CGFloat((x * 37 + y * 13) % 255) / 255
                    let green = CGFloat((x * 7 + y * 41) % 255) / 255
                    let blue = CGFloat((x * 29 + y * 3) % 255) / 255
                    UIColor(red: red, green: green, blue: blue, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 4, height: 4))
                } }
            }
            store.saveImported(try XCTUnwrap(large.pngData()))
        }
        let expectedCount = store.photos.count
        model.useProfile(profile)
        try await model.join(fixture.url)
        let finished = expectation(description: "Native background file uploads completed")
        Task { await model.enqueue(store.photos, store: store); finished.fulfill() }
        await fulfillment(of: [finished], timeout: 90)
        let failures = store.photos.compactMap { model.uploadFailure($0.id) }
        XCTAssertEqual(model.queuedIDs.count, 0, failures.joined(separator: "; "))
        XCTAssertEqual(model.photos.count, expectedCount)
        XCTAssertTrue(model.photos.allSatisfy { $0.status == "pending" })
        for photo in model.photos { let preview = try await model.preview(try XCTUnwrap(photo.url)); XCTAssertNotNil(UIImage(data: preview)) }
        for id in model.queuedIDs { await model.cancelQueued(id) }
    }
}

@MainActor final class ImportedEventPhotoPreparationTests: XCTestCase {
    func testLargeImportedPhotoProducesBoundedJPEGForEventUpload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PhotoStore(directory: directory)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4096, height: 3072), format: format).image { context in
            for y in stride(from: 0, to: 3072, by: 32) { for x in stride(from: 0, to: 4096, by: 32) {
                UIColor(red: CGFloat((x * 37 + y * 13) % 255) / 255, green: CGFloat((x * 7 + y * 41) % 255) / 255, blue: CGFloat((x * 29 + y * 3) % 255) / 255, alpha: 1).setFill()
                context.fill(CGRect(x: x, y: y, width: 32, height: 32))
            } }
        }
        store.saveImported(try XCTUnwrap(image.pngData()))
        let file = try await store.uploadFile(try XCTUnwrap(store.photos.first))
        let bytes = try Data(contentsOf: file)
        XCTAssertLessThanOrEqual(bytes.count, 15728640)
        let result = try XCTUnwrap(UIImage(data: bytes)?.cgImage)
        XCTAssertEqual(result.width, 4096); XCTAssertEqual(result.height, 3072)
    }
}

@MainActor final class AzureUploadTransportErrorTests: XCTestCase {
    func testBackgroundPUTPreservesAzureErrorBodyAndStatus() async throws {
        guard ProcessInfo.processInfo.environment["ELUNORA_TRANSPORT_QA"] == "true" else { throw XCTSkip("Live transport error check not requested") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let bytes = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in }.jpegData(compressionQuality: 0.9))
        try bytes.write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        var request = URLRequest(url: EventUploadModel.azureEndpoint.appendingPathComponent("event-uploads/" + UUID().uuidString.lowercased()))
        request.httpMethod = "PUT"; request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type"); request.setValue(String(bytes.count), forHTTPHeaderField: "Content-Length"); request.setValue("invalid", forHTTPHeaderField: "X-Elunora-Guest")
        do { _ = try await BackgroundTransfers.shared.upload(id: "invalid-guest-qa-" + UUID().uuidString, request: request, file: file); XCTFail("Invalid capability unexpectedly uploaded") }
        catch let error as CustomerError { XCTAssertEqual(error.status, 400); XCTAssertTrue(error.message.contains("invalid_event_connection")); XCTAssertTrue(error.message.contains("HTTP 400")) }
        XCTAssertEqual(OwnerDiagnostics.shared.entries.first?.operation, .upload)
        XCTAssertEqual(OwnerDiagnostics.shared.entries.first?.status, 400)
        XCTAssertEqual(OwnerDiagnostics.shared.entries.first?.code, "invalid_event_connection")
    }
}


@MainActor final class OwnerDiagnosticsTests: XCTestCase {
    private func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("diagnostics.json") }
    func testDiagnosticReportAndSavedFileExcludeIdentityURLAndCredentials() throws {
        let url = file(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let diagnostics = OwnerDiagnostics(file: url)
        let secret = "https://private.example/photo#token=secret-person@example.com"
        diagnostics.record(.route("owner/events/" + secret + "/submissions"), status: 500, code: secret)
        diagnostics.record(.upload, error: NSError(domain: NSURLErrorDomain, code: -1009, userInfo: [NSLocalizedDescriptionKey:secret, NSURLErrorFailingURLStringErrorKey:secret]))
        XCTAssertEqual(diagnostics.entries.first?.code, "network_error_-1009")
        XCTAssertEqual(diagnostics.entries.last?.operation, .moderation)
        XCTAssertEqual(diagnostics.entries.last?.code, "operation_failed")
        let saved = try String(contentsOf: url, encoding: .utf8)
        for text in [saved, diagnostics.report] {
            XCTAssertFalse(text.contains("secret-person")); XCTAssertFalse(text.contains("private.example")); XCTAssertFalse(text.contains("token="))
        }
    }
    func testRetentionGroupingRestoreAndClear() throws {
        let url = file(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var clock = Date(timeIntervalSince1970: 2_000_000_000)
        let diagnostics = OwnerDiagnostics(file: url, now: { clock })
        diagnostics.record(.upload, status: 413, code: "photo_too_large")
        clock = clock.addingTimeInterval(1)
        diagnostics.record(.upload, status: 413, code: "photo_too_large")
        XCTAssertEqual(diagnostics.entries.count, 1); XCTAssertEqual(diagnostics.entries.first?.count, 2)
        for _ in 0..<110 { clock = clock.addingTimeInterval(61); diagnostics.record(.api, status: 500) }
        XCTAssertEqual(diagnostics.entries.count, 100)
        let restored = OwnerDiagnostics(file: url, now: { clock }); XCTAssertEqual(restored.entries.count, 100)
        clock = clock.addingTimeInterval(8 * 86400); restored.refresh(); XCTAssertTrue(restored.entries.isEmpty)
        restored.record(.verification, status: 403, code: "owner_verification_required")
        restored.clear(); XCTAssertTrue(OwnerDiagnostics(file: url, now: { clock }).entries.isEmpty)
    }
    func testCancelledRequestsAreNotReportedAsFailures() {
        let url = file(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let diagnostics = OwnerDiagnostics(file: url)
        diagnostics.record(.api, error: CancellationError())
        diagnostics.record(.api, error: URLError(.cancelled))
        XCTAssertTrue(diagnostics.entries.isEmpty)
        diagnostics.record(.account, status: 401)
        XCTAssertEqual(diagnostics.entries.first?.status, 401)
    }
}

@MainActor final class AzureAutomaticGallerySyncTests: XCTestCase {
    private func fixture() throws -> (URL, [SavedPhoto]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.green.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }.jpegData(compressionQuality: 0.9))
        let photos = try (0..<3).map { index -> SavedPhoto in
            let name = "170000000000\(index)-\(UUID().uuidString)." + (index == 0 ? "image" : "jpg")
            let url = root.appendingPathComponent(name); try data.write(to: url)
            return SavedPhoto(id: name, url: url)
        }
        return (root, photos)
    }
    func testCameraAndImportedFilenamesProduceStableAccountScopedCloudIDs() {
        let name = "1700000000000-\(UUID().uuidString).image", account = UUID()
        let id = AzureGalleryPhotoIdentity.id(localID: name, accountID: account)
        XCTAssertEqual(id, AzureGalleryPhotoIdentity.id(localID: name, accountID: account))
        XCTAssertNotEqual(id, AzureGalleryPhotoIdentity.id(localID: name, accountID: UUID()))
        XCTAssertNotEqual(id, AzureGalleryPhotoIdentity.id(localID: name + ".jpg", accountID: account))
    }
    func testBatchSyncAndRelaunchDoNotDuplicateUploads() async throws {
        let (root, photos) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let account = UUID(); var cloud: Set<UUID> = []; var posts = 0
        let transport: (String, String, Data?, [String: String]) async throws -> Data = { _, method, data, headers in
            if method == "POST" {
                posts += 1; cloud.insert(try XCTUnwrap(UUID(uuidString: try XCTUnwrap(headers["X-Photo-ID"]))))
                XCTAssertNotNil(UIImage(data: try XCTUnwrap(data)))
                return Data("{}".utf8)
            }
            return try JSONSerialization.data(withJSONObject: ["photos": cloud.map { ["id": $0.uuidString, "createdAt": "2026-10-03", "owned": true] }])
        }
        let model = AzurePhotosModel(auth: AzureSignInModel(), accountProvider: { account }, request: transport, pendingDirectory: root.appendingPathComponent("pending"))
        await model.syncLocalPhotos(photos, accountID: account)
        XCTAssertEqual(posts, 3); XCTAssertEqual(model.waitingPhotoCount, 0)
        let restored = AzurePhotosModel(auth: AzureSignInModel(), accountProvider: { account }, request: transport, pendingDirectory: root.appendingPathComponent("pending"))
        await restored.syncLocalPhotos(photos, accountID: account)
        XCTAssertEqual(posts, 3); XCTAssertEqual(restored.waitingPhotoCount, 0)
    }
    func testLostUploadResponseRetriesSamePhotoThenContinuesTheBatch() async throws {
        let (root, photos) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let account = UUID(); var requests: [String] = []; var interrupt = true; var cloud: Set<String> = []
        let transport: (String, String, Data?, [String: String]) async throws -> Data = { _, method, _, headers in
            if method == "POST" {
                let id = try XCTUnwrap(headers["X-Photo-ID"]); requests.append(id); cloud.insert(id)
                if interrupt { interrupt = false; throw URLError(.networkConnectionLost) }
                return Data("{}".utf8)
            }
            return try JSONSerialization.data(withJSONObject: ["photos": cloud.map { ["id": $0, "createdAt": "2026-10-03", "owned": true] }])
        }
        let model = AzurePhotosModel(auth: AzureSignInModel(), accountProvider: { account }, request: transport, pendingDirectory: root.appendingPathComponent("pending"))
        await model.syncLocalPhotos(photos, accountID: account)
        XCTAssertTrue(model.hasPendingUpload)
        let restored = AzurePhotosModel(auth: AzureSignInModel(), accountProvider: { account }, request: transport, pendingDirectory: root.appendingPathComponent("pending"))
        await restored.syncLocalPhotos(photos, accountID: account)
        XCTAssertEqual(requests.count, 4); XCTAssertEqual(requests[0], requests[1]); XCTAssertEqual(cloud.count, 3)
        XCTAssertFalse(restored.hasPendingUpload); XCTAssertEqual(restored.waitingPhotoCount, 0)
    }
    func testAccountSwitchDuringUploadCannotAdvanceAnotherAccountsQueue() async throws {
        let (root, photos) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let original = UUID(), next = UUID(); var account: UUID? = original; var posts = 0
        var model: AzurePhotosModel!
        model = AzurePhotosModel(auth: AzureSignInModel(), accountProvider: { account }, request: { _, method, _, _ in
            if method == "POST" { posts += 1; account = next; model.clearSession(); return Data("{}".utf8) }
            return Data("{\"photos\":[]}".utf8)
        }, pendingDirectory: root.appendingPathComponent("pending"))
        await model.syncLocalPhotos(photos, accountID: original)
        XCTAssertEqual(posts, 1); XCTAssertEqual(model.waitingPhotoCount, 0); XCTAssertTrue(model.syncedPhotoIDs.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("pending").appendingPathComponent(original.uuidString + ".json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("pending").appendingPathComponent(next.uuidString + ".json").path))
    }
}

@MainActor final class ProductionEventBoundaryTests: XCTestCase {
    func testWebAndAppEventLinksResolveToTheSameProductionEvent() throws {
        let token = String(repeating: "a", count: 64)
        let web = "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/event-share#event=\(token)"
        XCTAssertEqual(EventUploadModel.productionEventURL(URL(string: web)!), web)
        XCTAssertEqual(EventUploadModel.productionEventURL(URL(string: "elunoraazureproduction://event#event=\(token)")!), web)
        XCTAssertEqual(try EventUploadModel.linkToken(web, azure: true), token)
    }
    func testProductionAppRejectsPrototypeAndAmbiguousEventLinks() {
        let token = String(repeating: "b", count: 64)
        let web = "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/event-share#event=\(token)"
        let invalid = [web.replacingOccurrences(of: "production-nvo32m3ban2cc", with: "prototype-oipbbuddvizjw"), web.replacingOccurrences(of: "https:", with: "http:"), web + "&event=\(token)", web.replacingOccurrences(of: "#event", with: "?extra=x#event"), "elunoraazure://event#event=\(token)", "elunoraazureproduction://event/extra#event=\(token)", "elunoraazureproduction://event?extra=x#event=\(token)", "elunoraazureproduction://user@event#event=\(token)"]
        for value in invalid { XCTAssertNil(EventUploadModel.productionEventURL(URL(string: value)!), value) }
    }
}

final class OwnerWorkspaceTests: XCTestCase {
    private func studio(orders: String = "[]", events: String = "[]") throws -> OwnerStudioReply {
        try JSONDecoder().decode(OwnerStudioReply.self, from: Data("{\"events\":\(events),\"orders\":\(orders),\"jobs\":[],\"helperConnected\":false,\"limits\":{\"events\":100,\"orders\":200,\"jobs\":100}}".utf8))
    }
    func testProductionSummaryCountsOnlyPaidUnfulfilledActivePreparation() throws {
        let states: [(String,String,String,Bool)] = [("paid","unfulfilled","submitted",false),("paid","unfulfilled","preparing",false),("paid","fulfilled","submitted",false),("refunded","unfulfilled","submitted",false),("paid","unfulfilled","cancelled",false),("paid","unfulfilled","completed",false),("paid","unfulfilled","ready",true)]
        let rows = states.enumerated().map { index, state in
            "{\"id\":\"\(index)\",\"eventId\":\"event\",\"createdAt\":\"2026-10-13T12:00:00Z\",\"count\":3,\"cents\":1499,\"state\":\"ready\",\"payment\":\"\(state.0)\",\"fulfillment\":\"\(state.1)\",\"preparation\":\"\(state.2)\",\"photosDeleted\":\(state.3),\"items\":[]}"
        }
        let data = try studio(orders: "[" + rows.joined(separator: ",") + "]")
        XCTAssertEqual(OwnerOverviewSummary(studio: data).ordersNeedingPreparation.map(\.id), ["0", "1"])
        XCTAssertEqual(data.limits?.orders, 200)
    }
    func testUpcomingDatesUseLocalCalendarAndExcludeUndatedAndPastEvents() throws {
        let events = """
        [{"id":"future","name":"Later","active":true,"createdAt":"2026-10-13T12:00:00Z","photoCount":2,"pendingReview":3,"event_date":"2026-10-15"},
        {"id":"past","name":"Earlier","active":true,"createdAt":"2026-10-13T12:00:00Z","photoCount":2,"pendingReview":1,"event_date":"2026-10-12"},
        {"id":"today","name":"Today","active":false,"createdAt":"2026-10-13T12:00:00Z","photoCount":2,"pendingReview":0,"event_date":"2026-10-13"},
        {"id":"undated","name":"No date","active":true,"createdAt":"2026-10-13T12:00:00Z","photoCount":2,"pendingReview":0,"event_date":null}]
        """
        let data = try studio(events: events)
        let now = try XCTUnwrap(CustomerDates.parse("2026-10-13T17:00:00Z"))
        XCTAssertEqual(OwnerOverviewSummary(studio: data).upcomingEvents(now: now).map(\.id), ["today", "future"])
        XCTAssertEqual(OwnerOverviewSummary(studio: data).reviewCount, 4)
    }
    func testOldStudioResponseStillDecodesWithoutOptionalDashboardFields() throws {
        let data = Data("{\"events\":[],\"orders\":[],\"jobs\":[],\"helperConnected\":false}".utf8)
        XCTAssertNil(try JSONDecoder().decode(OwnerStudioReply.self, from: data).limits)
    }
}


final class CustomerBookingAccessTests: XCTestCase {
    func testBookingPortalRejectsUntrustedAndAmbiguousLinks() {
        let base = "https://app-elunora-bookings-nvo32m3ban2cc.azurewebsites.net"
        let token = String(repeating: "a", count: 64)
        XCTAssertNotNil(CustomerBookingLink.verified(base + "/portal/booking?token=" + token))
        for value in ["http://app-elunora-bookings-nvo32m3ban2cc.azurewebsites.net/portal/booking?token=" + token,
                      "https://attacker.invalid/portal/booking?token=" + token,
                      base + "/app?token=" + token,
                      base + "/portal/booking?token=short",
                      base + "/portal/booking?token=" + token + "&token=" + token,
                      base + "/portal/booking?token=" + token + "#extra",
                      "https://user@app-elunora-bookings-nvo32m3ban2cc.azurewebsites.net/portal/booking?token=" + token] {
            XCTAssertNil(CustomerBookingLink.verified(value))
        }
    }
    @MainActor func testMagnetOrderDeepLinkUsesPhotosWithoutHiddenTab() {
        let journey = CustomerJourney()
        journey.open(URL(string: "https://www.atelierelunora.com/pages/photo-magnets")!)
        XCTAssertEqual(journey.tab, .photos)
        XCTAssertTrue(journey.showingOrder)
    }
}


@MainActor final class BoothPhotoDesignTests: XCTestCase {
    private func sample() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1800)).image { output in
            let c = output.cgContext
            UIColor(red: 0.76, green: 0.79, blue: 0.69, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 1200, height: 1800))
            UIColor(red: 0.90, green: 0.87, blue: 0.78, alpha: 1).setFill(); c.fillEllipse(in: CGRect(x: 80, y: 80, width: 1040, height: 1500))
            UIColor(red: 0.40, green: 0.44, blue: 0.32, alpha: 1).setFill(); c.fillEllipse(in: CGRect(x: 140, y: 1100, width: 920, height: 450))
            UIColor(red: 0.32, green: 0.35, blue: 0.25, alpha: 1).setFill(); c.fill(CGRect(x: 290, y: 780, width: 270, height: 740))
            UIColor(red: 0.98, green: 0.96, blue: 0.90, alpha: 1).setFill(); c.move(to: CGPoint(x: 760,y: 780)); c.addLine(to: CGPoint(x: 1110,y: 1530)); c.addLine(to: CGPoint(x: 570,y: 1530)); c.closePath(); c.fillPath()
            UIColor(red: 0.69, green: 0.51, blue: 0.36, alpha: 1).setFill(); c.fillEllipse(in: CGRect(x: 300,y: 490,width: 250,height: 320)); c.fillEllipse(in: CGRect(x: 635,y: 490,width: 250,height: 320))
            UIColor(red: 0.23, green: 0.23, blue: 0.17, alpha: 1).setFill(); c.fillEllipse(in: CGRect(x: 290,y: 460,width: 270,height: 100)); c.fillEllipse(in: CGRect(x: 625,y: 465,width: 270,height: 110))
        }
    }
    func testDesignRendersSquareAndBoundsInvalidCropValues() {
        let image = sample()
        for style in BoothOverlayStyle.allCases {
            var d = BoothPhotoDesign(style: style, names: "Alex & Jordan", date: "JULY 24, 2027")
            d.zoom = .nan; d.x = .infinity; d.y = -100
            let crop = BoothPhotoRenderer.cropRect(image, design: d)
            XCTAssertTrue(crop.width > 0 && crop.height > 0)
            XCTAssertTrue(CGRect(origin: .zero,size: image.size).contains(crop))
            let result = BoothPhotoRenderer.render(image, design: d)
            XCTAssertEqual(result.size, CGSize(width: 1600,height: 1600))
        }
    }
    func testDesignPersistsOriginalAndCannotChangeAttemptedPhoto() async throws {
        let name = "design-test-" + UUID().uuidString
        let directory = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x",$0) }.joined())
        defer { try? FileManager.default.removeItem(at: directory) }
        let request: (String,String,PendingPhoto?) async throws -> [String:Any] = { _, action, _ in
            if action == "info" { return ["name":"Test wedding","purpose":"capture"] }
            throw URLError(.networkConnectionLost)
        }
        let model = CaptureModel(ownerEmail:name,isAzure:true,parseToken:{$0},request:request)
        model.link="test-token";await model.connect();XCTAssertTrue(model.acceptPhoto(sample()))
        let original=try XCTUnwrap(model.pending?.jpeg),id=model.pending?.requestId
        let design=BoothPhotoDesign(style:.classic,names:"Alex & Jordan",date:"July 24, 2027")
        XCTAssertTrue(model.applyDesign(design));XCTAssertEqual(model.pending?.originalJPEG,original);XCTAssertEqual(model.pending?.requestId,id)
        let recovered=CaptureModel(ownerEmail:name,isAzure:true,parseToken:{$0},request:request)
        XCTAssertEqual(recovered.pending?.design,design);XCTAssertEqual(recovered.pending?.originalJPEG,original)
        await recovered.submit();let frozen=recovered.pending?.jpeg
        XCTAssertFalse(recovered.applyDesign(BoothPhotoDesign(style:.bordered)));XCTAssertEqual(recovered.pending?.jpeg,frozen)
    }
    func testSaveDesignPreviewAttachments() {
        for style in [BoothOverlayStyle.classic,.bordered] {
            let d=BoothPhotoDesign(style:style,names:"Alex & Jordan",date:"JULY 24, 2027")
            let attachment=XCTAttachment(image:BoothPhotoRenderer.render(sample(),design:d,side:800))
            attachment.name="magnet-"+style.rawValue;attachment.lifetime = .keepAlways;add(attachment)
        }
    }
}

@MainActor final class BoothSessionTests: XCTestCase {
    func testSessionRecoveryFavoriteRetryAndReceiptCleanup() async throws {
        let name = "session-test-" + UUID().uuidString
        let directory = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x",$0) }.joined())
        defer { try? FileManager.default.removeItem(at: directory) }
        var fail = true
        var submitted: [PendingPhoto] = []
        let request: (String,String,PendingPhoto?) async throws -> [String:Any] = { _, action, photo in
            if action == "info" { return ["name":"Test wedding","purpose":"capture"] }
            submitted.append(try XCTUnwrap(photo))
            if fail { throw URLError(.networkConnectionLost) }
            return ["received":true]
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200,height: 300)).image { c in UIColor.blue.setFill(); c.fill(CGRect(x:0,y:0,width:200,height:300)) }
        let model = CaptureModel(ownerEmail:name,isAzure:true,parseToken:{$0},request:request)
        model.link="test-token"; await model.connect(); XCTAssertTrue(model.startSession())
        XCTAssertTrue(model.acceptPhoto(image)); XCTAssertNil(model.pending)
        let recovered = CaptureModel(ownerEmail:name,isAzure:true,parseToken:{$0},request:request)
        XCTAssertTrue(recovered.sessionActive); XCTAssertEqual(recovered.sessionPhotos.count,1)
        XCTAssertTrue(recovered.acceptPhoto(image)); XCTAssertTrue(recovered.acceptPhoto(image)); XCTAssertFalse(recovered.acceptPhoto(image))
        let favorite = recovered.sessionPhotos[1]
        XCTAssertTrue(recovered.chooseFavorite(favorite.id)); XCTAssertEqual(recovered.pending?.jpeg,favorite.jpeg)
        await recovered.submit(); let id = recovered.pending?.requestId
        XCTAssertFalse(recovered.chooseFavorite(recovered.sessionPhotos[0].id))
        recovered.discardSession(); XCTAssertEqual(recovered.sessionPhotos.count,3)
        fail = false; await recovered.submit()
        XCTAssertEqual(submitted.count,2); XCTAssertEqual(submitted[0].requestId,id); XCTAssertEqual(submitted[1].requestId,id)
        XCTAssertEqual(submitted[0].jpeg,submitted[1].jpeg); XCTAssertNil(recovered.pending); XCTAssertFalse(recovered.sessionActive)
        let cleared = CaptureModel(ownerEmail:name,isAzure:true,parseToken:{$0},request:request)
        XCTAssertTrue(cleared.sessionPhotos.isEmpty); XCTAssertNil(cleared.pending)
    }
    func testDiscardPartialSessionAllowsNewGuest() async {
        let name = "session-discard-" + UUID().uuidString
        let directory = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x",$0) }.joined())
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = CaptureModel(ownerEmail:name,parseToken:{$0},request:{_,_,_ in ["name":"Wedding","purpose":"capture"]})
        model.link="token"; await model.connect(); XCTAssertTrue(model.startSession())
        let image = UIGraphicsImageRenderer(size:CGSize(width:100,height:100)).image {_ in }
        XCTAssertTrue(model.acceptPhoto(image)); model.discardSession()
        XCTAssertFalse(model.sessionActive); XCTAssertNil(model.preview); XCTAssertTrue(model.startSession())
    }
}

final class BoothPrintControlTests: XCTestCase {
    func testBoundedCopiesAndReviewedReprint() throws {
        XCTAssertThrowsError(try BoothPrintControlIntent.make(action: "copies", quantity: 0))
        XCTAssertThrowsError(try BoothPrintControlIntent.make(action: "copies", quantity: 7))
        XCTAssertThrowsError(try BoothPrintControlIntent.make(action: "reprint", quantity: 1))
        XCTAssertThrowsError(try BoothPrintControlIntent.make(action: "reprint", quantity: 1, checked: true, reason: "unknown"))
        XCTAssertThrowsError(try BoothPrintControlIntent.make(action: "copies", quantity: 2, profile: "photo-4x6-single"))
        XCTAssertThrowsError(try BoothPrintControlIntent.make(action: "copies", quantity: 5, profile: "letter-four"))
        XCTAssertEqual(try BoothPrintControlIntent.make(action: "reprint", quantity: 2, checked: true).quantity, 2)
        XCTAssertEqual(AzurePhotoFailure.message(for: "print_state_changed_refresh_and_review", status: 409).status, 409)
    }
    func testPendingPrintRequestPersistsAndIsAccountAndJobScoped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BoothPrintIntentStore(account: "owner", job: "job1", root: root)
        let request = try BoothPrintControlIntent.make(action: "reprint", quantity: 2, checked: true)
        try store.save(request)
        XCTAssertEqual(try BoothPrintIntentStore(account: "owner", job: "job1", root: root).load(), request)
        XCTAssertNil(try BoothPrintIntentStore(account: "another-owner", job: "job1", root: root).load())
        XCTAssertNil(try BoothPrintIntentStore(account: "owner", job: "job2", root: root).load())
        try store.clear(); XCTAssertNil(try store.load())
    }
}

@MainActor final class BoothKeepsakeTests: XCTestCase {
    private func image(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).image { context in color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 800)) }
    }
    private func photos() -> [BoothSessionPhoto] {
        [UIColor.red, .green, .blue].map { BoothSessionPhoto(id: UUID(), jpeg: image($0).jpegData(compressionQuality: 0.9)!, isTest: true) }
    }
    func testGIFContainsThreeSquareFramesAndLoopTiming() throws {
        let data = try BoothGIFRenderer.make(photos: photos(), design: BoothPhotoDesign(style: .classic, names: "Test couple", date: "Test wedding"))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 3); XCTAssertLessThanOrEqual(data.count, 2 * 1024 * 1024)
        for index in 0..<3 {
            let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
            XCTAssertEqual(frame.width, 480); XCTAssertEqual(frame.height, 480)
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            XCTAssertEqual(gif?[kCGImagePropertyGIFDelayTime as String] as? Double, 0.8)
        }
        XCTAssertNotEqual(BoothGIFRenderer.frames(data)[0].pngData(), BoothGIFRenderer.frames(data)[2].pngData())
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.compuserve.gif"); attachment.name = "booth-session.gif"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testPhotoShareRejectsForeignAndAmbiguousLinks() {
        let url = "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/booth-share#token=" + String(repeating: "a", count: 43)
        XCTAssertNotNil(BoothShareReceipt.verifiedURL(url))
        for bad in [url.replacingOccurrences(of: "https:", with: "http:"), url.replacingOccurrences(of: "api-elunora-production-nvo32m3ban2cc.azurewebsites.net", with: "evil.example"), url + "&token=" + String(repeating: "b", count: 43), url.replacingOccurrences(of: "/api/booth-share#", with: "/api/booth-share?event=1#")] { XCTAssertNil(BoothShareReceipt.verifiedURL(bad)) }
        let now = Date(); XCTAssertNil(BoothShareReceipt.parse(["url": url, "expiresAt": now.addingTimeInterval(-1).ISO8601Format(), "hasGIF": true], now: now))
        XCTAssertNil(BoothShareReceipt.parse(["url": url, "expiresAt": now.addingTimeInterval(15 * 86400).ISO8601Format(), "hasGIF": true], now: now))
        let receipt = BoothShareReceipt.parse(["url": url, "expiresAt": now.addingTimeInterval(86400).ISO8601Format(), "hasGIF": true], now: now)!
        XCTAssertNotNil(BoothQRCode.make(receipt))
    }
    func testReceivedPhotoRetriesOnlySharingAndClearsForNextGuest() async throws {
        let name = "sharing-test-" + UUID().uuidString
        let directory = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x",$0) }.joined())
        defer { try? FileManager.default.removeItem(at: directory) }
        var actions: [String] = []; var sentGIF: Data?
        let request: (String,String,PendingPhoto?) async throws -> [String:Any] = { _, action, photo in
            if action == "info" { return ["name":"Test wedding","purpose":"capture","sharingAvailable":true] }
            actions.append(action); sentGIF = photo?.gif
            if action == "submit" { return ["received":true,"sharing":["status":"unavailable"]] }
            return ["received":true,"sharing":["url":"https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/booth-share#token=" + String(repeating:"a",count:43),"expiresAt":Date().addingTimeInterval(86400).ISO8601Format(),"hasGIF":true]]
        }
        let model = CaptureModel(ownerEmail:name,isAzure:true,parseToken:{$0},request:request)
        model.link="token";await model.connect(); XCTAssertTrue(model.startSession())
        for color in [UIColor.red,.green,.blue] { XCTAssertTrue(model.acceptPhoto(image(color))) }
        XCTAssertTrue(model.chooseFavorite(model.sessionPhotos[0].id)); XCTAssertTrue(model.setAnimation(true))
        let animation = try XCTUnwrap(model.pending?.gif)
        await model.submit(); XCTAssertEqual(model.pending?.received,true); XCTAssertFalse(model.setAnimation(false))
        await model.submit(); XCTAssertEqual(actions,["submit","share"]); XCTAssertEqual(sentGIF,animation)
        XCTAssertNil(model.pending); XCTAssertEqual(model.delivery?.gif,animation); XCTAssertTrue(model.delivery?.receipt?.usable == true)
        let recovered = CaptureModel(ownerEmail:name,isAzure:true,parseToken:{$0},request:request)
        XCTAssertTrue(recovered.delivery?.receipt?.usable == true)
        XCTAssertTrue(recovered.beginGuest()); XCTAssertNil(recovered.delivery)
        XCTAssertNil(CaptureModel(ownerEmail:name,isAzure:true,parseToken:{$0},request:request).delivery)
    }
    func testPresetsPersistWithoutEventOrGuestDetails() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer { try? FileManager.default.removeItem(at:root) }
        let store=WeddingBoothPresetStore(url:root.appendingPathComponent("owner-one/presets.json"))
        try store.save([.classic,.simple]); XCTAssertEqual(try store.load(),[.classic,.simple])
        XCTAssertTrue(try WeddingBoothPresetStore(url:root.appendingPathComponent("owner-two/presets.json")).load().isEmpty)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf:store.url)) as! [[String:Any]]
        for value in object { XCTAssertNil(value["token"]);XCTAssertNil(value["names"]);XCTAssertNil(value["date"]);XCTAssertNil(value["recipient"]) }
        let instant = WeddingBoothPreset(id: UUID(), title: "Instant", style: .none, heading: "A moment", countdown: 0, frontCamera: true, threePhotos: true, animation: true, welcome: true)
        XCTAssertTrue(instant.valid)
        XCTAssertThrowsError(try store.save([.classic,.classic]))
        var bad=WeddingBoothPreset.classic;bad.title="";XCTAssertThrowsError(try store.save([bad]))
    }
}

@MainActor final class EventPreparationTests: XCTestCase {
    private let event="ec000000-0000-4000-8000-000000000001"
    private var directory:URL!
    override func setUp(){directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)}
    override func tearDown(){try? FileManager.default.removeItem(at:directory)}
    private func reply(running:Bool=false) throws -> Data {
        let settings=try JSONSerialization.jsonObject(with:JSONEncoder().encode(EventSetupSettings()))
        return try JSONSerialization.data(withJSONObject:["event":["id":event,"name":"Wedding","eventDate":"2027-07-24"],"setup":["revision":0,"settings":settings,"names":"","dateCaption":""],"print":["enabled":running,"profile":"letter-six","partialSeconds":120,"helperConnected":false,"cutInches":2.5,"edgeTextEnabled":false]])
    }
    func testCloudPresetRefreshPreservesWeddingDraftAndDoesNotSaveGallery() async throws {
        let eventReply=try reply();var requests:[String]=[]
        let model=EventPreparationModel(account:"owner",initialEvent:event,root:directory){path,method,data in
            requests.append(method+" "+path)
            if path=="owner/event-setups"{return Data(#"{"presets":[],"events":[]}"#.utf8)}
            if path=="owner/event-setups/presets"{var raw=try JSONSerialization.jsonObject(with:data!) as! [String:Any];raw["revision"]=1;return try JSONSerialization.data(withJSONObject:["preset":raw])}
            return eventReply
        }
        await model.loadEvent();model.names="Alex & Jordan";model.dateCaption="24 July 2027";model.settings.countdownSeconds=10
        let preset=CloudEventPreset(id:UUID().uuidString,title:"Classic",settings:EventSetupSettings(),revision:1)
        model.usePreset(preset)
        XCTAssertEqual(model.names,"Alex & Jordan");XCTAssertEqual(model.dateCaption,"24 July 2027");XCTAssertEqual(model.selectedEvent,event)
        model.presetTitle="Classic";await model.savePreset()
        XCTAssertEqual(model.names,"Alex & Jordan");XCTAssertEqual(model.dateCaption,"24 July 2027")
        XCTAssertFalse(requests.contains("POST owner/events/"+event+"/setup"));XCTAssertFalse(requests.contains(where:{$0.contains("automatic")}))
    }
    func testDroppedPreparationPersistsExactRequestAcrossRelaunch() async throws {
        let eventReply=try reply();var sent:[Data]=[]
        let first=EventPreparationModel(account:"owner",initialEvent:event,root:directory){_,method,data in
            if method=="GET"{return eventReply};sent.append(data!);throw URLError(.networkConnectionLost)
        }
        await first.loadEvent();first.names="Alex & Jordan";first.dateCaption="24 July";first.settings.countdownSeconds=3
        let initialSave=await first.saveEvent();XCTAssertNil(initialSave);XCTAssertTrue(first.frozen)
        let next=EventPreparationModel(account:"owner",root:directory){_,_,data in
            sent.append(data!);var raw=try JSONSerialization.jsonObject(with:data!) as! [String:Any];raw["revision"]=1
            return try JSONSerialization.data(withJSONObject:["setup":raw])
        }
        XCTAssertEqual(next.names,"Alex & Jordan");XCTAssertTrue(next.frozen)
        let saved=await next.retry();XCTAssertEqual(saved,event);XCTAssertFalse(next.frozen)
        XCTAssertEqual(try JSONSerialization.jsonObject(with:sent[0]) as? NSDictionary,try JSONSerialization.jsonObject(with:sent[1]) as? NSDictionary)
        XCTAssertNil(try EventPreparationStore(account:"owner",root:directory).read());XCTAssertNil(try EventPreparationStore(account:"another",root:directory).read())
    }
    func testDroppedPresetSaveRestoresSnapshotAndUsesSameIdentity() async throws {
        var sent:[Data]=[];let first=EventPreparationModel(account:"owner",root:directory){_,_,data in sent.append(data!);throw URLError(.networkConnectionLost)}
        first.presetTitle="Classic wedding";first.settings.countdownSeconds=10;await first.savePreset();XCTAssertTrue(first.frozen)
        let next=EventPreparationModel(account:"owner",root:directory){path,_,data in
            if path=="owner/event-setups"{return Data(#"{"events":[],"presets":[]}"#.utf8)}
            sent.append(data!);var raw=try JSONSerialization.jsonObject(with:data!) as! [String:Any];raw["revision"]=1;return try JSONSerialization.data(withJSONObject:["preset":raw])
        }
        XCTAssertEqual(next.settings.countdownSeconds,10);XCTAssertEqual(next.presetTitle,"Classic wedding");await next.retryPreset();XCTAssertFalse(next.frozen)
        XCTAssertEqual(try JSONSerialization.jsonObject(with:sent[0]) as? NSDictionary,try JSONSerialization.jsonObject(with:sent[1]) as? NSDictionary)
        XCTAssertNil(try EventPreparationStore(account:"owner",root:directory).readPreset())
    }
    func testRunningPrinterAndWrongSelectedGalleryBlockPreparation() async throws {
        let data=try reply(running:true);var printCalls=0;let model=EventPreparationModel(account:"owner",initialEvent:event,root:directory){_,method,_ in if method=="POST"{printCalls+=1};return data}
        await model.loadEvent();XCTAssertFalse(model.canSave);let blockedSave=await model.saveEvent();XCTAssertNil(blockedSave)
        model.selectedEvent=UUID().uuidString;XCTAssertFalse(model.canSave);await model.printing("pause");XCTAssertEqual(printCalls,0)
    }
    func testInvalidatedOwnerIgnoresLateReply() async throws {
        var valid=true;let data=try reply()
        let model=EventPreparationModel(account:"owner",initialEvent:event,root:directory,canUse:{valid}){_,_,_ in valid=false;return data}
        await model.loadEvent();XCTAssertNil(model.reply);XCTAssertFalse(model.canSave)
    }
    func testEventSettingsApplyOnlyToConnectedBoothAndDefaultToSinglePhoto() throws {
        let suite="EventPresetTest-"+UUID().uuidString;let defaults=try XCTUnwrap(UserDefaults(suiteName:suite));defer{defaults.removePersistentDomain(forName:suite)}
        let config=EventSetupConfiguration(revision:1,settings:EventSetupSettings(),names:"Alex & Jordan",dateCaption:"24 July")
        XCTAssertThrowsError(try config.applyToBooth(eventKey:"",defaults:defaults))
        try config.applyToBooth(eventKey:"station-fingerprint",defaults:defaults)
        XCTAssertEqual(defaults.string(forKey:"boothOverlayNames"),"Alex & Jordan");XCTAssertEqual(defaults.string(forKey:"boothOverlayEvent"),"station-fingerprint")
        XCTAssertFalse(defaults.bool(forKey:"boothThreePhotoSession"));XCTAssertFalse(defaults.bool(forKey:"boothGIFEnabled"))
    }
}

@MainActor final class BoothFinishTests:XCTestCase {
    func testLegacyDesignRestoresAndNewFinishSurvivesRelaunch()throws {
        let legacy=try JSONDecoder().decode(BoothPhotoDesign.self,from:Data(#"{"style":"none","names":"","date":"","zoom":1,"x":50,"y":50}"#.utf8));XCTAssertEqual(legacy.filter,.original);XCTAssertNil(legacy.artwork)
        let design=BoothPhotoDesign(style:.classic,names:"Couple",filter:.warm,artwork:Data([1,2,3]));XCTAssertEqual(try JSONDecoder().decode(BoothPhotoDesign.self,from:JSONEncoder().encode(design)),design)
    }
    func testArtworkValidationAndEventIsolation()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:root)}
        let image=UIGraphicsImageRenderer(size:CGSize(width:200,height:200)).image{ctx in UIColor.red.setFill();ctx.fill(CGRect(x:0,y:0,width:30,height:30))}
        let png=try BoothArtworkStore.prepare(image.pngData()!);let first=BoothArtworkStore(directory:root,eventKey:"a"),second=BoothArtworkStore(directory:root,eventKey:"b")
        try first.save(png);XCTAssertEqual(try first.load(),png);XCTAssertNil(try second.load());XCTAssertThrowsError(try BoothArtworkStore.prepare(image.jpegData(compressionQuality:0.9)!));try first.remove();XCTAssertNil(try first.load())
    }
    func testFiltersChangePhotoAndArtworkIsComposited()throws {
        let image=UIGraphicsImageRenderer(size:CGSize(width:200,height:200)).image{ctx in UIColor.red.setFill();ctx.fill(CGRect(x:0,y:0,width:200,height:200))}
        XCTAssertNotEqual(BoothFilterRenderer.apply(image,filter:.monochrome).pngData(),image.pngData());XCTAssertNotEqual(BoothFilterRenderer.apply(image,filter:.warm).pngData(),image.pngData())
        let overlay=UIGraphicsImageRenderer(size:CGSize(width:200,height:200)).image{ctx in UIColor.blue.setFill();ctx.fill(CGRect(x:0,y:0,width:30,height:30))}
        XCTAssertNotEqual(BoothPhotoRenderer.render(image,design:BoothPhotoDesign()).pngData(),BoothPhotoRenderer.render(image,design:BoothPhotoDesign(artwork:overlay.pngData())).pngData())
    }
    func testSharingStationRejectsGalleryLinksAndClears()async {
        let model=SharingStationModel();await model.open("https://atelierelunora.com/pages/client-gallery");XCTAssertNotNil(model.error);XCTAssertNil(model.receipt);model.clear();XCTAssertNil(model.error);XCTAssertNil(model.photo)
    }
}

@MainActor final class AutomaticHandoffCaptureTests:XCTestCase {
    func testInterruptedHandoffRetriesFrozenSessionWithoutSubmittingOrPrinting()async throws {
        let name="handoff-test-"+UUID().uuidString;let path=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(SHA256.hash(data:Data(name.utf8)).map{String(format:"%02x",$0)}.joined());defer{try? FileManager.default.removeItem(at:path)}
        var interrupted=true;var sent:[PendingPhoto]=[];var submitCalls=0
        let request:(String,String,PendingPhoto?)async throws->[String:Any]={_,action,photo in
            if action=="info"{return ["name":"Test wedding","purpose":"capture"]}
            if action=="submit"{submitCalls+=1}
            sent.append(try XCTUnwrap(photo));if interrupted{throw URLError(.networkConnectionLost)};return ["received":true,"handedOff":true]
        }
        let first=CaptureModel(ownerEmail:name,parseToken:{_ in "test-token"},request:request);first.link="test";await first.connect()
        let image=UIGraphicsImageRenderer(size:CGSize(width:200,height:200)).image{ctx in UIColor.red.setFill();ctx.fill(CGRect(x:0,y:0,width:200,height:200))}
        XCTAssertTrue(first.acceptPhoto(image));let design=BoothPhotoDesign(style:.classic,names:"Test couple",filter:.warm)
        await first.handoff(design:design);XCTAssertNotNil(first.pending);XCTAssertEqual(first.pending?.handedOff,true)
        let next=CaptureModel(ownerEmail:name,parseToken:{_ in "test-token"},request:request);interrupted=false;await next.handoff(design:BoothPhotoDesign(filter:.monochrome))
        XCTAssertNil(next.pending);XCTAssertNil(next.delivery);XCTAssertEqual(submitCalls,0);XCTAssertEqual(sent.count,2);XCTAssertEqual(sent[0].requestId,sent[1].requestId);XCTAssertEqual(sent[0].frames,sent[1].frames);XCTAssertEqual(sent[0].design,sent[1].design)
    }
}

@MainActor final class EventReadinessTests:XCTestCase {
    func testStaleAndFutureDeviceCheckinsDoNotShowConnected() {
        let config=OwnerBoothReadinessView.sample.configuration
        let seen="2026-10-18T00:00:00Z"
        let reply=EventReadinessReply(checkedAt:seen,configuration:config,devices:[.init(id:"camera",role:"camera",names:"",dateCaption:"",lastSeen:seen),.init(id:"sharing",role:"sharing",names:"",dateCaption:"",lastSeen:"invalid")],queue:[],sessions:[],freshSeconds:45)
        let start=CustomerDates.parse(seen)!
        XCTAssertEqual(reply.active("camera",at:start.addingTimeInterval(44)).count,1)
        XCTAssertTrue(reply.active("camera",at:start.addingTimeInterval(45)).isEmpty)
        XCTAssertTrue(reply.active("camera",at:start.addingTimeInterval(-1)).isEmpty)
        XCTAssertTrue(reply.active("sharing",at:start).isEmpty)
    }
}


@MainActor final class BoothDownloadQRTests: XCTestCase {
    private func receipt(_ token: Character, expires: Date = Date().addingTimeInterval(86400)) -> BoothShareReceipt {
        BoothShareReceipt(url: URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/booth-share#token=" + String(repeating: String(token), count: 43))!, expiresAt: expires, hasGIF: false)
    }
    func testCameraDecodesDistinctSessionQRCodesToTheirOwnPrivateLinks() throws {
        var decoded: [String] = []
        for value in [receipt("a"), receipt("b")] {
            let image = try XCTUnwrap(BoothQRCode.make(value)?.cgImage)
            let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode,
                context: CIContext(options: [.useSoftwareRenderer: true]),
                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
            let feature = detector.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature
            let text = try XCTUnwrap(feature?.messageString)
            XCTAssertEqual(text, value.url.absoluteString)
            decoded.append(text)
        }
        XCTAssertNotEqual(decoded[0], decoded[1])
    }
    func testExpiredAndForeignReceiptsNeverRenderDownloadCodes() {
        XCTAssertNil(BoothQRCode.make(receipt("a", expires: .distantPast)))
        XCTAssertNil(BoothQRCode.make(BoothShareReceipt(url: URL(string:"https://example.invalid/gallery")!, expiresAt: .distantFuture, hasGIF: false)))
    }
    func testNextGuestAndBackgroundHideRemovePreviousPhotoAndQR() {
        let model = AutomaticReviewModel(previewAuth: AzureSignInModel(), downloadPreview: true)
        XCTAssertTrue(model.approved); XCTAssertNotNil(model.approvedPhoto); XCTAssertNotNil(model.receipt)
        model.clear()
        XCTAssertFalse(model.approved); XCTAssertNil(model.approvedPhoto); XCTAssertNil(model.receipt); XCTAssertNil(model.session)
        let background = AutomaticReviewModel(previewAuth: AzureSignInModel(), downloadPreview: true)
        background.hide()
        XCTAssertFalse(background.approved); XCTAssertNil(background.approvedPhoto); XCTAssertNil(background.receipt); XCTAssertNil(background.session)
    }
}

@MainActor final class EventControlTests:XCTestCase {
    func testQueueCountsSeparateCancelledSheetsAndMagnets() {
        let r=EventControlCenterView.sample
        XCTAssertEqual(r.queuedMagnets,7);XCTAssertEqual(r.completedMagnets,120);XCTAssertEqual(r.cancelledSheets,1);XCTAssertEqual(r.openSheets,2);XCTAssertTrue(r.hasOutstandingWork)
        XCTAssertTrue(r.summary(at:Date()).contains("Queued/waiting magnets: 7"))
    }
    func testFreshnessRejectsStaleFutureAndInvalidCheckins(){let now=Date();XCTAssertTrue(EventConnectionFreshness.recent(now.ISO8601Format(),at:now));XCTAssertFalse(EventConnectionFreshness.recent(now.addingTimeInterval(-46).ISO8601Format(),at:now));XCTAssertFalse(EventConnectionFreshness.recent(now.addingTimeInterval(10).ISO8601Format(),at:now));XCTAssertFalse(EventConnectionFreshness.recent("invalid",at:now));XCTAssertFalse(EventConnectionFreshness.recent(now.ISO8601Format(),at:now,seconds:999))}
    func testEmailRetryKeepsOneRequestAndIsScopedToOwnerAndEvent()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:root)}
        let store=EventOperationsStore(account:"owner1",event:"event1",root:root),i=EventEmailRetryIntent(id:UUID().uuidString)
        try store.saveRetry(i);XCTAssertEqual(try EventOperationsStore(account:"owner1",event:"event1",root:root).readRetry(),i)
        XCTAssertNil(try EventOperationsStore(account:"owner2",event:"event1",root:root).readRetry());XCTAssertNil(try EventOperationsStore(account:"owner1",event:"event2",root:root).readRetry())
        let payload=try JSONEncoder().encode(i);XCTAssertFalse(String(data:payload,encoding:.utf8)!.contains("@"));try store.clearRetry();XCTAssertNil(try store.readRetry())
    }
    func testPrivacyClearsVisibleContactButPreservesFrozenUploadForRecovery()async throws {
        let owner="privacy-recovery-"+UUID().uuidString
        let directory=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(SHA256.hash(data:Data(owner.utf8)).map{String(format:"%02x",$0)}.joined());defer{try? FileManager.default.removeItem(at:directory)}
        let model=CaptureModel(ownerEmail:owner,isAzure:true,parseToken:{$0},request:{_,action,_ in if action=="info"{return ["name":"Sample wedding","purpose":"capture","invitationChannels":["email"],"sharingAvailable":true]};throw URLError(.notConnectedToInternet)})
        model.link="fixture";await model.connect()
        let image=UIGraphicsImageRenderer(size:CGSize(width:500,height:500)).image{c in UIColor.gray.setFill();c.fill(CGRect(x:0,y:0,width:500,height:500))}
        XCTAssertTrue(model.acceptPhoto(image));model.wantsInvitation=true;model.recipient="guest@example.invalid";model.invitationConsent=true
        await model.submit();let request=try XCTUnwrap(model.pending?.requestId);XCTAssertEqual(model.pending?.contact?.recipient,"guest@example.invalid")
        model.protectGuestPrivacy();XCTAssertEqual(model.recipient,"");XCTAssertFalse(model.invitationConsent);XCTAssertFalse(model.wantsInvitation);XCTAssertEqual(model.pending?.requestId,request);XCTAssertEqual(model.pending?.contact?.recipient,"guest@example.invalid")
    }
}


@MainActor final class BoothJourneyTests:XCTestCase {
    private func makeModel(_ request:@escaping(String,String,PendingPhoto?)async throws->[String:Any]) -> (CaptureModel,URL) {
        let owner="journey-test-"+UUID().uuidString
        let directory=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("OwnerBooth").appendingPathComponent(SHA256.hash(data:Data(owner.utf8)).map{String(format:"%02x",$0)}.joined())
        return (CaptureModel(ownerEmail:owner,isAzure:true,parseToken:{$0},request:request),directory)
    }
    func testNextGuestCannotEraseUnapprovedFrozenOrCollectingSession()async throws {
        let(model,directory)=makeModel{_,action,_ in
            if action=="info"{return ["name":"Wedding","purpose":"capture"]}
            throw URLError(.notConnectedToInternet)
        };defer{try? FileManager.default.removeItem(at:directory)}
        model.link="fixture";await model.connect();XCTAssertTrue(model.startSession())
        model.makeTestPhoto();XCTAssertFalse(model.finishGuestDisplay());XCTAssertEqual(model.sessionPhotos.count,1)
        XCTAssertTrue(model.chooseFavorite(try XCTUnwrap(model.sessionPhotos.first?.id)))
        let saved=try XCTUnwrap(model.pending?.requestId)
        XCTAssertFalse(model.finishGuestDisplay());XCTAssertEqual(model.pending?.requestId,saved)
        await model.submit();XCTAssertEqual(model.pending?.attempted,true)
        XCTAssertFalse(model.finishGuestDisplay());XCTAssertEqual(model.pending?.requestId,saved)
    }
    func testConfirmedPhotoResetsForNextGuestWithoutAnotherSubmission()async throws {
        var requests:[UUID]=[]
        let(model,directory)=makeModel{_,action,photo in
            if action=="info"{return ["name":"Wedding","purpose":"capture"]}
            requests.append(try XCTUnwrap(photo?.requestId));return ["received":true]
        };defer{try? FileManager.default.removeItem(at:directory)}
        model.link="fixture";await model.connect();model.makeTestPhoto();await model.submit()
        XCTAssertNil(model.pending);XCTAssertNotNil(model.delivery)
        XCTAssertTrue(model.finishGuestDisplay());XCTAssertNil(model.delivery);XCTAssertNil(model.preview)
        XCTAssertEqual(model.recipient,"");XCTAssertFalse(model.invitationConsent);XCTAssertEqual(requests.count,1)
        model.makeTestPhoto();XCTAssertNotEqual(model.pending?.requestId,requests.first)
    }
    func testHandoffRetriesSameFrozenRequestThenAllowsGuestReset()async throws {
        var requests:[UUID]=[];var attempts=0
        let(model,directory)=makeModel{_,action,photo in
            if action=="info"{return ["name":"Wedding","purpose":"capture"]}
            XCTAssertEqual(action,"handoff");requests.append(try XCTUnwrap(photo?.requestId));attempts+=1
            if attempts==1{throw URLError(.networkConnectionLost)}
            return ["handedOff":true]
        };defer{try? FileManager.default.removeItem(at:directory)}
        model.link="fixture";await model.connect();model.makeTestPhoto()
        await model.handoff(design:BoothPhotoDesign());XCTAssertFalse(model.finishGuestDisplay())
        await model.handoff(design:BoothPhotoDesign());XCTAssertNil(model.pending)
        XCTAssertEqual(requests.count,2);XCTAssertEqual(requests[0],requests[1]);XCTAssertTrue(model.finishGuestDisplay())
    }
    func testIdenticalFramesStillHaveOneSelectedFavouriteAndPersistItsIdentity()async throws {
        let(model,directory)=makeModel{_,_,_ in ["name":"Wedding","purpose":"capture"]};defer{try? FileManager.default.removeItem(at:directory)}
        model.link="fixture";await model.connect();XCTAssertTrue(model.startSession())
        let image=BoothJourneyArtwork.sample()
        for _ in 0..<3{XCTAssertTrue(model.acceptPhoto(image))}
        let chosen=model.sessionPhotos[1].id;XCTAssertTrue(model.chooseFavorite(chosen))
        XCTAssertEqual(model.pending?.sourcePhotoID,chosen)
        let restored=try JSONDecoder().decode(PendingPhoto.self,from:JSONEncoder().encode(try XCTUnwrap(model.pending)))
        XCTAssertEqual(restored.sourcePhotoID,chosen)
        var legacy=try XCTUnwrap(try JSONSerialization.jsonObject(with:JSONEncoder().encode(restored)) as? [String:Any]);legacy.removeValue(forKey:"sourcePhotoID")
        XCTAssertNil(try JSONDecoder().decode(PendingPhoto.self,from:JSONSerialization.data(withJSONObject:legacy)).sourcePhotoID)
    }
    func testJourneyShowsRecoveryInsteadOfClaimingCompletion() {
        let retry=BoothGuestJourney(hasPhoto:true,choosingFavorite:false,attempted:true,busy:false,handoff:true)
        XCTAssertEqual(retry.step,2);XCTAssertTrue(retry.message.contains("Retry"))
        let choose=BoothGuestJourney(hasPhoto:false,choosingFavorite:true,attempted:false,busy:false,handoff:false)
        XCTAssertEqual(choose.step,1);XCTAssertEqual(choose.title,"Pick your favourite moment.")
    }
}

@MainActor final class PhotoBorderTests:XCTestCase {
    func testOldDraftAndBoothDesignDecodeWithoutBorder()throws {
        let draft=try JSONDecoder().decode(PhotoDraft.self,from:Data(#"{"id":"sample","quantity":1,"x":50,"y":50,"zoom":1}"#.utf8))
        XCTAssertNil(draft.border)
        let booth=try JSONDecoder().decode(BoothPhotoDesign.self,from:Data(#"{"style":"none","names":"","date":"","x":50,"y":50,"zoom":1}"#.utf8))
        XCTAssertNil(booth.border)
    }
    func testBorderPayloadAndBoothHandoffRoundTrip()throws {
        let border=MagnetBorder(theme:.christmas,color:"#8B2536")
        let draft=PhotoDraft(id:"sample",border:border)
        XCTAssertEqual((try draft.selectionPayload())["border"] as? NSDictionary,try border.payload() as NSDictionary)
        let payload=try draft.cropPayload();let decoded=try JSONDecoder().decode(EventPhotoCrop.self,from:JSONSerialization.data(withJSONObject:payload.merging(["revision":1]){a,_ in a}))
        XCTAssertEqual(decoded.border,border)
        let design=BoothPhotoDesign(border:border)
        XCTAssertEqual(try JSONDecoder().decode(BoothPhotoDesign.self,from:JSONEncoder().encode(design)).border,border)
    }
    func testTransparentCustomBorderAndOpaqueRejection()throws {
        let f=UIGraphicsImageRendererFormat();f.scale=1;f.opaque=false
        let png=UIGraphicsImageRenderer(size:CGSize(width:300,height:300),format:f).pngData {out in UIColor.red.setStroke();out.cgContext.setLineWidth(12);out.cgContext.stroke(CGRect(x:6,y:6,width:288,height:288))}
        XCTAssertNoThrow(try MagnetBorder(theme:.custom,artwork:png).validated())
        let opaque=UIGraphicsImageRenderer(size:CGSize(width:300,height:300)).pngData {out in UIColor.white.setFill();out.fill(CGRect(x:0,y:0,width:300,height:300))}
        XCTAssertThrowsError(try MagnetBorderArtwork.prepare(opaque))
    }
    func testDisabledEventPolicyAllowsOnlyPlainPhoto() {
        XCTAssertTrue(MagnetBorderPolicy(enabled:false).permits(nil))
        XCTAssertFalse(MagnetBorderPolicy(enabled:false).permits(MagnetBorder(theme:.winter)))
    }
    func testRenderingRetainsOriginalAndAddsVisibleBorder() {
        let original=UIGraphicsImageRenderer(size:CGSize(width:400,height:400)).image {out in UIColor.white.setFill();out.fill(CGRect(x:0,y:0,width:400,height:400))}
        let before=original.pngData()
        let rendered=MagnetBorderRenderer.render(original,border:MagnetBorder(theme:.fineLine),side:400)
        XCTAssertEqual(original.pngData(),before)
        XCTAssertNotEqual(rendered.pngData(),before)
        XCTAssertEqual(rendered.size,CGSize(width:400,height:400))
    }
}

@MainActor final class EventOverlayApprovalTests:XCTestCase {
    private func library(status:String="approved",allowPlain:Bool=true)->EventBoothOverlayLibrary {.init(eventId:"eb480000-0000-4000-8000-000000000001",eventName:"Wedding A",configured:true,revision:2,status:status,allowPlain:allowPlain,designs:[.init(id:"eb480000-0000-4000-8000-000000000002",name:"Approved winter",border:.init(theme:.winter,color:"#53788B"))],canApprove:true)}
    func testOnlyExactApprovedDesignsCanBeSelected(){let l=library(allowPlain:false);XCTAssertTrue(l.permits(l.designs[0].border));XCTAssertFalse(l.permits(nil));XCTAssertFalse(l.permits(.init(theme:.christmas)));var changed=l.designs[0].border;changed.color="#FFFFFF";XCTAssertFalse(l.permits(changed))}
    func testPendingRevisionAllowsNoGuestSelections(){let l=library(status:"awaiting_approval");XCTAssertFalse(l.permits(nil));XCTAssertFalse(l.permits(l.designs[0].border))}
    func testEventBindingRejectsAnotherWedding()throws{let l=library();XCTAssertNoThrow(try l.validated(for:l.eventId));XCTAssertThrowsError(try l.validated(for:"eb480000-0000-4000-8000-000000000099"))}
    func testInterruptedCaptureRetainsChosenEventDesign()async throws {
        let owner="overlay-recovery-"+UUID().uuidString,request: (String,String,PendingPhoto?)async throws->[String:Any]={_,_,_ in ["name":"Wedding A","purpose":"capture"]}
        let capture=CaptureModel(ownerEmail:owner,parseToken:{_ in "saved-token"},request:request)
        capture.link="sample";await capture.connect();capture.sessionDesign=BoothPhotoDesign(border:library().designs[0].border)
        XCTAssertTrue(capture.startSession());capture.makeTestPhoto()
        let recovered=CaptureModel(ownerEmail:owner,parseToken:{_ in "saved-token"},request:request)
        XCTAssertEqual(recovered.sessionDesign?.border,library().designs[0].border)
        XCTAssertEqual(recovered.sessionPhotos.count,1);recovered.discardSession()
    }
    func testStationRefreshCannotReplaceLibraryWithAnotherEventsDesigns()async throws {
        var value=library(),reply:[String:Any]=["name":"Wedding A","purpose":"capture"]
        reply["eventId"]=value.eventId;reply["overlayLibrary"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(value))
        let capture=CaptureModel(ownerEmail:"overlay-binding-"+UUID().uuidString,isAzure:true,parseToken:{_ in "saved-token"},request:{_,_,_ in reply})
        capture.link="sample";await capture.connect(eventID:value.eventId);XCTAssertEqual(capture.overlayLibrary?.eventId,value.eventId)
        value.eventId="eb480000-0000-4000-8000-000000000099";reply["eventId"]=value.eventId;reply["overlayLibrary"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(value))
        do{try await capture.refreshOverlayLibrary();XCTFail("another event was accepted")}catch{}
        XCTAssertNotEqual(capture.overlayLibrary?.eventId,value.eventId)
    }
    func testLibraryRoundTripPreservesApprovalAndEvent()throws{let l=library();XCTAssertEqual(try JSONDecoder().decode(EventBoothOverlayLibrary.self,from:JSONEncoder().encode(l)),l)}
}

@MainActor final class NativeProductBuilderTests: XCTestCase {
    private func checkout(_ reference: String = UUID().uuidString) -> NativeShopCheckout {
        NativeShopCheckout(reference: reference, checkoutUrl: "https://www.atelierelunora.com/checkouts/test", subtotalCents: 5900, currency: "USD", quantity: 1)
    }
    func testSavedStepSurvivesReopeningAndNavigationKeepsApprovedPrice() throws {
        let p = try product(), profile = "progress-test-" + UUID().uuidString
        let model = NativeBuilderModel(product: p, profile: profile)
        defer { try? FileManager.default.removeItem(at: model.folder.deletingLastPathComponent()) }
        try model.importData(try XCTUnwrap(image().pngData()), forCard: false)
        model.draft.consent = true; model.receipt = checkout()
        let previous = model.draft
        model.setStep(.review); model.edited(from: previous)
        XCTAssertTrue(model.draft.consent); XCTAssertNotNil(model.receipt)
        let saved = try XCTUnwrap(NativeDesignStorage.drafts(profile: profile).first)
        let resumed = NativeBuilderModel(product: p, profile: profile, draft: saved)
        XCTAssertEqual(resumed.step, .review); XCTAssertNotNil(resumed.original)
    }
    func testResumingUploadLaterProductBypassesOrderingChoice() throws {
        var p = try product(); p.uploadLater = true
        let profile = "resume-entry-test-" + UUID().uuidString
        let fresh = NativeBuilderModel(product: p, profile: profile)
        defer { try? FileManager.default.removeItem(at: fresh.folder.deletingLastPathComponent()) }
        XCTAssertFalse(fresh.startsInDesigner)
        fresh.setStep(.card)
        let resumed = NativeBuilderModel(product: p, profile: profile, draft: fresh.draft)
        XCTAssertTrue(resumed.startsInDesigner); XCTAssertEqual(resumed.step, .card)
    }
    func testLegacyDraftsDecodeAndCompleteDesignsResumeAtReview() throws {
        let p = try product(), profile = "legacy-test-" + UUID().uuidString
        let model = NativeBuilderModel(product: p, profile: profile)
        defer { try? FileManager.default.removeItem(at: model.folder.deletingLastPathComponent()) }
        try model.importData(try XCTUnwrap(image().pngData()), forCard: false)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(model.draft)) as! [String: Any]
        json.removeValue(forKey: "lastStep"); json.removeValue(forKey: "checkoutCompletion")
        let legacy = try JSONDecoder().decode(NativeProductDraft.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.lastStep); XCTAssertNil(legacy.checkoutCompletion)
        XCTAssertEqual(NativeBuilderModel(product: p, profile: profile, draft: legacy).step, .review)
        var incomplete = legacy; incomplete.id = UUID()
        XCTAssertEqual(NativeBuilderModel(product: p, profile: profile, draft: incomplete).step, .photo)
    }
    func testSignInCarriesOnlyTheActiveGuestDesignAndPreservesItsProgress() throws {
        let p = try product(), guest = "guest:" + UUID().uuidString, account = UUID()
        let target = "account:" + account.uuidString
        let model = NativeBuilderModel(product: p, profile: guest), other = NativeProductDraft(product: p)
        let sourceFolder = model.folder, targetFolder = NativeDesignStorage.folder(profile: target, id: model.draft.id)
        defer {
            try? FileManager.default.removeItem(at: sourceFolder.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: targetFolder.deletingLastPathComponent())
        }
        let artwork = try XCTUnwrap(image(.blue, transparent: true).pngData())
        try model.importData(artwork, forCard: false)
        try model.importData(try XCTUnwrap(image(.green).pngData()), forCard: true)
        model.draft.names = "Guest family"; model.setStep(.review); model.draft.consent = true; model.save()
        try NativeDesignStorage.save(other, folder: NativeDesignStorage.folder(profile: guest, id: other.id))
        let journey = CustomerJourney(); journey.nativeBuilder = model; model.beginSignIn()
        journey.accountWillChange(from: guest, to: account)
        XCTAssertTrue(journey.nativeBuilder === model)
        XCTAssertEqual(model.profile, target); XCTAssertEqual(model.step, .review)
        XCTAssertFalse(model.draft.consent); XCTAssertNil(model.handoffError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceFolder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetFolder.appendingPathComponent("original.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetFolder.appendingPathComponent("card-artwork.jpg").path))
        XCTAssertEqual(NativeDesignStorage.drafts(profile: guest).map(\.id), [other.id])
        let transferred = try XCTUnwrap(NativeDesignStorage.drafts(profile: target).first)
        XCTAssertEqual(transferred.names, "Guest family"); XCTAssertEqual(transferred.lastStep, .review)
    }
    func testAccountSwitchAndCanceledSignInNeverTransferAnotherProfilesDesign() throws {
        let p = try product(), guest = "guest:" + UUID().uuidString, account = UUID()
        let model = NativeBuilderModel(product: p, profile: guest)
        defer { try? FileManager.default.removeItem(at: model.folder.deletingLastPathComponent()) }
        model.save(); model.beginSignIn(); model.cancelSignIn()
        let journey = CustomerJourney(); journey.nativeBuilder = model
        journey.accountWillChange(from: guest, to: account)
        XCTAssertNil(journey.nativeBuilder)
        XCTAssertEqual(NativeDesignStorage.drafts(profile: guest).map(\.id), [model.draft.id])
        let signedIn = NativeBuilderModel(product: p, profile: "account:" + account.uuidString)
        signedIn.beginSignIn(); journey.nativeBuilder = signedIn
        journey.accountWillChange(from: signedIn.profile, to: UUID())
        XCTAssertNil(journey.nativeBuilder)
        XCTAssertThrowsError(try NativeDesignStorage.transferGuestDraft(model.draft, from: signedIn.profile, to: "account:" + UUID().uuidString))
    }
    func testSignInCollisionPreservesBothDesignsAndAllowsRetry() throws {
        let p = try product(), guest = "guest:" + UUID().uuidString, target = "account:" + UUID().uuidString
        let model = NativeBuilderModel(product: p, profile: guest)
        let sourceFolder = model.folder, targetFolder = NativeDesignStorage.folder(profile: target, id: model.draft.id)
        defer {
            try? FileManager.default.removeItem(at: sourceFolder.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: targetFolder.deletingLastPathComponent())
        }
        model.draft.names = "Guest"; model.save()
        var existing = model.draft; existing.names = "Existing account design"
        try NativeDesignStorage.save(existing, folder: targetFolder)
        model.beginSignIn(); model.finishGuestSignIn(to: target)
        XCTAssertNotNil(model.handoffError); XCTAssertEqual(model.profile, guest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceFolder.path))
        XCTAssertEqual(NativeDesignStorage.drafts(profile: target).first?.names, existing.names)
        try FileManager.default.removeItem(at: targetFolder)
        model.retryProfileHandoff()
        XCTAssertNil(model.handoffError); XCTAssertEqual(model.profile, target)
        XCTAssertEqual(NativeDesignStorage.drafts(profile: target).first?.names, "Guest")
    }
    func testCompletedCheckoutLeavesResumeListAndNewDesignGetsNewIdentity() throws {
        let p = try product(), profile = "completion-test-" + UUID().uuidString
        let model = NativeBuilderModel(product: p, profile: profile), previousID = model.draft.id
        let previousFolder = model.folder
        defer { try? FileManager.default.removeItem(at: model.folder.deletingLastPathComponent()) }
        try model.importData(try XCTUnwrap(image().pngData()), forCard: false)
        let receipt = checkout(previousID.uuidString); model.receipt = receipt; model.draft.consent = true
        model.completeCheckout(receipt)
        XCTAssertTrue(model.completed); XCTAssertNil(model.receipt); XCTAssertFalse(model.draft.consent)
        XCTAssertTrue(NativeDesignStorage.drafts(profile: profile).isEmpty)
        let saved = try JSONDecoder().decode(NativeProductDraft.self, from: Data(contentsOf: previousFolder.appendingPathComponent("draft.json")))
        XCTAssertEqual(saved.checkoutCompletion?.reference, receipt.reference)
        XCTAssertTrue(NativeBuilderModel(product: p, profile: profile, draft: saved).completed)
        model.startAnotherDesign()
        XCTAssertFalse(model.completed); XCTAssertNotEqual(model.draft.id, previousID)
        XCTAssertNil(model.original); XCTAssertFalse(model.draft.consent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: previousFolder.appendingPathComponent("original.jpg").path))
        XCTAssertEqual(NativeDesignStorage.drafts(profile: profile).map(\.id), [model.draft.id])
    }
    func testFailedGuestSaveCannotBeMistakenForAnEmptyDraftOnRetry() throws {
        let p = try product(), guest = "guest:" + UUID().uuidString, target = "account:" + UUID().uuidString
        let model = NativeBuilderModel(product: p, profile: guest)
        let source = model.folder, destination = NativeDesignStorage.folder(profile: target, id: model.draft.id)
        defer {
            try? FileManager.default.removeItem(at: source.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
        }
        try model.importData(try XCTUnwrap(image().pngData()), forCard: false)
        let draftFile = source.appendingPathComponent("draft.json")
        try FileManager.default.removeItem(at: draftFile)
        try FileManager.default.createDirectory(at: draftFile, withIntermediateDirectories: false)
        model.beginSignIn(); model.finishGuestSignIn(to: target)
        XCTAssertFalse(model.saved); XCTAssertNotNil(model.handoffError)
        model.retryProfileHandoff()
        XCTAssertEqual(model.profile, guest); XCTAssertNotNil(model.handoffError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("original.jpg").path))
        try FileManager.default.removeItem(at: draftFile)
        model.retryProfileHandoff()
        XCTAssertEqual(model.profile, target); XCTAssertNil(model.handoffError)
        XCTAssertNil(model.error)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("original.jpg").path))
    }
    func testNewDesignWaitsForCompletedCheckoutToBeSaved() throws {
        let p = try product(), profile = "completion-failure-test-" + UUID().uuidString
        let model = NativeBuilderModel(product: p, profile: profile)
        defer { try? FileManager.default.removeItem(at: model.folder.deletingLastPathComponent()) }
        model.save(); let previousID = model.draft.id
        let draftFile = model.folder.appendingPathComponent("draft.json")
        try FileManager.default.removeItem(at: draftFile)
        try FileManager.default.createDirectory(at: draftFile, withIntermediateDirectories: false)
        model.completeCheckout(checkout()); model.startAnotherDesign()
        XCTAssertTrue(model.completed); XCTAssertEqual(model.draft.id, previousID); XCTAssertFalse(model.saved)
        try FileManager.default.removeItem(at: draftFile)
        model.startAnotherDesign()
        XCTAssertFalse(model.completed); XCTAssertNotEqual(model.draft.id, previousID)
    }
    func testPhotoPackCompletionSurvivesReloadAndNewOrderClearsIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PhotoStore(directory: folder)
        let originalID = store.order.orderId
        store.order.consent = true; store.order.finishCheckout(reference: "paid-selection")
        let reopened = PhotoStore(directory: folder)
        XCTAssertEqual(reopened.order.checkoutCompletion?.reference, "paid-selection")
        XCTAssertFalse(reopened.order.consent)
        reopened.startNewOrder()
        XCTAssertNil(reopened.order.checkoutCompletion); XCTAssertNotEqual(reopened.order.orderId, originalID)
    }
    func testDeferredPreparationOpensPaymentAndCancelRetainsSameCheckout() async {
        let model = NativeDeferredCheckoutModel(), receipt = checkout()
        await model.prepare { _ in receipt }
        XCTAssertEqual(model.checkout, receipt); XCTAssertEqual(model.receipt, receipt)
        let reference = model.reference
        model.cancelPayment()
        XCTAssertNil(model.checkout); XCTAssertEqual(model.receipt, receipt); XCTAssertEqual(model.reference, reference)
        model.resetPackage()
        XCTAssertNil(model.receipt); XCTAssertNotEqual(model.reference, reference)
    }
    func testDeferredInvalidOrStalePricesNeverOpenPayment() async {
        let model = NativeDeferredCheckoutModel()
        let invalid = NativeShopCheckout(reference: "invalid", checkoutUrl: "https://foreign.invalid/checkouts/test", subtotalCents: 5900, currency: "USD", quantity: 1)
        await model.prepare { _ in invalid }
        XCTAssertNil(model.checkout); XCTAssertNil(model.receipt); XCTAssertNotNil(model.error)
        let valid = checkout()
        await model.prepare { _ in model.resetPackage(); return valid }
        XCTAssertNil(model.checkout); XCTAssertNil(model.receipt)
    }
    private func product(_ handle: String = "christmas-photo-magnets") throws -> NativeShopProduct {
        try XCTUnwrap(NativeShopCatalog.bundled.products.first { $0.id == handle })
    }
    private func image(_ color: UIColor = .red, transparent: Bool = false) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = !transparent
        return UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 800), format: format).image { context in
            color.setFill(); context.fill(CGRect(x: transparent ? 300 : 0, y: transparent ? 250 : 0, width: transparent ? 400 : 1000, height: transparent ? 300 : 800))
        }
    }
    func testUploadLaterCatalogDecodesOldAndNewServerResponses() throws {
        let old = try product()
        XCTAssertNil(old.uploadLater)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        json["uploadLater"] = true; json["freeShippingMinimumCents"] = 5000
        let updated = try JSONDecoder().decode(NativeShopProduct.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(updated.uploadLater, true)
        XCTAssertEqual(updated.firstAvailable?.cents, 5900)
        XCTAssertEqual(updated.packageLabel(try XCTUnwrap(updated.firstAvailable)), "25 magnets + 25 matching cards")
        XCTAssertTrue(updated.shippingNote.contains("after discounts"))
    }
    func testOptionalWordingDoesNotRequireAnOccasionDate() throws {
        for handle in ["christmas-photo-magnets", "holiday-photo-magnets", "personalized-photo-magnets"] {
            let p = try product(handle), draft = NativeProductDraft(product: p)
            XCTAssertTrue(draft.issues(product: p, hasImage: true, hasCardArtwork: false).isEmpty)
        }
        let p = try product("save-the-date-photo-magnets"); var draft = NativeProductDraft(product: p)
        XCTAssertTrue(draft.issues(product: p, hasImage: true, hasCardArtwork: false).contains { $0.contains("wedding date") })
        draft.bottom = "June 24, 2027"
        XCTAssertTrue(draft.issues(product: p, hasImage: true, hasCardArtwork: false).isEmpty)
    }
    func testBusinessNameLayoutAndQuantityValidation() throws {
        let p = try product("business-card-magnets"); var draft = NativeProductDraft(product: p)
        XCTAssertEqual(draft.ink, "#4A4B36")
        XCTAssertFalse(draft.issues(product: p, hasImage: false, hasCardArtwork: false).isEmpty)
        draft.logoLayout = true; draft.businessName = "Atelier Elunora"
        XCTAssertTrue(draft.issues(product: p, hasImage: false, hasCardArtwork: false).isEmpty)
        draft.quantity = 24
        XCTAssertTrue(draft.issues(product: p, hasImage: true, hasCardArtwork: false).contains { $0.contains("quantity") })
    }
    func testCardArtworkAndDesignRequestsCannotBeSubmittedIncomplete() throws {
        let p = try product(); var draft = NativeProductDraft(product: p)
        draft.cardMode = .upload
        XCTAssertTrue(draft.issues(product: p, hasImage: true, hasCardArtwork: false).contains { $0.contains("card artwork") })
        XCTAssertTrue(draft.issues(product: p, hasImage: true, hasCardArtwork: true).isEmpty)
        draft.cardMode = .atelier
        XCTAssertTrue(draft.issues(product: p, hasImage: true, hasCardArtwork: false).contains { $0.contains("custom card") })
        draft.notes = "A botanical design with our family name"
        XCTAssertTrue(draft.issues(product: p, hasImage: true, hasCardArtwork: false).isEmpty)
    }
    func testDraftArtworkAndEditsSurviveReopeningWithoutCrossingProfiles() throws {
        let p = try product(), profile = "native-test-" + UUID().uuidString
        let model = NativeBuilderModel(product: p, profile: profile)
        defer { try? FileManager.default.removeItem(at: model.folder.deletingLastPathComponent()) }
        try model.importData(try XCTUnwrap(image().pngData()), forCard: false)
        model.draft.names = "The Bennetts"; model.draft.crop.zoom = 1.4; model.draft.cardStyle = "xmas-holly"; model.save()
        let saved = try XCTUnwrap(NativeDesignStorage.drafts(profile: profile).first)
        let restored = NativeBuilderModel(product: p, profile: profile, draft: saved)
        XCTAssertNotNil(restored.original); XCTAssertEqual(restored.draft.crop.zoom, 1.4); XCTAssertEqual(restored.draft.names, "The Bennetts"); XCTAssertEqual(restored.draft.cardStyle, "xmas-holly")
        XCTAssertNotEqual(NativeDesignStorage.folder(profile: profile, id: saved.id), NativeDesignStorage.folder(profile: "another-profile", id: saved.id))
    }
    func testRemovingDraftPreservesArtworkAndRestoresItsSelections() throws {
        let p = try product(), profile = "native-removal-test-" + UUID().uuidString
        var draft = NativeProductDraft(product: p)
        draft.names = "Removal Test Family"; draft.message = "Keep this wording"; draft.cardStyle = "xmas-holly"; draft.crop.zoom = 1.4
        let folder = NativeDesignStorage.folder(profile: profile, id: draft.id)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try NativeDesignStorage.save(draft, folder: folder)
        let original = try XCTUnwrap(image(.blue).pngData()), card = try XCTUnwrap(image(.green).pngData())
        try original.write(to: folder.appendingPathComponent("original.png"))
        try card.write(to: folder.appendingPathComponent("card-artwork.png"))
        let libraryPhoto = folder.deletingLastPathComponent().appendingPathComponent("library-original.png")
        try original.write(to: libraryPhoto)

        try NativeDesignStorage.remove(draft, profile: profile)
        XCTAssertTrue(NativeDesignStorage.drafts(profile: profile).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let removed = try XCTUnwrap(NativeDesignStorage.removedDrafts(profile: profile).first)
        XCTAssertEqual(removed, draft)
        XCTAssertEqual(try Data(contentsOf: libraryPhoto), original)

        try NativeDesignStorage.restore(removed, profile: profile)
        XCTAssertTrue(NativeDesignStorage.removedDrafts(profile: profile).isEmpty)
        XCTAssertEqual(NativeDesignStorage.drafts(profile: profile).first, draft)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("original.png")), original)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("card-artwork.png")), card)
        let resumed = NativeBuilderModel(product: p, profile: profile, draft: removed)
        XCTAssertNotNil(resumed.original); XCTAssertNotNil(resumed.cardArtwork)
        XCTAssertEqual(resumed.draft.names, "Removal Test Family"); XCTAssertEqual(resumed.draft.cardStyle, "xmas-holly")
        XCTAssertEqual(resumed.draft.crop.zoom, 1.4)
    }
    func testRemovingOneDraftKeepsOtherDraftsAndProfilesUntouched() throws {
        let p = try product(), profile = "native-removal-test-" + UUID().uuidString, otherProfile = "native-removal-other-" + UUID().uuidString
        let selected = NativeProductDraft(product: p), remaining = NativeProductDraft(product: p)
        let selectedFolder = NativeDesignStorage.folder(profile: profile, id: selected.id)
        let otherFolder = NativeDesignStorage.folder(profile: otherProfile, id: selected.id)
        defer {
            try? FileManager.default.removeItem(at: selectedFolder.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: otherFolder.deletingLastPathComponent())
        }
        try NativeDesignStorage.save(selected, folder: selectedFolder)
        try NativeDesignStorage.save(remaining, folder: NativeDesignStorage.folder(profile: profile, id: remaining.id))
        try NativeDesignStorage.save(selected, folder: otherFolder)

        try NativeDesignStorage.remove(selected, profile: profile)
        XCTAssertEqual(NativeDesignStorage.drafts(profile: profile).map(\.id), [remaining.id])
        XCTAssertEqual(NativeDesignStorage.drafts(profile: otherProfile).map(\.id), [selected.id])
        XCTAssertTrue(NativeDesignStorage.removedDrafts(profile: otherProfile).isEmpty)
        XCTAssertThrowsError(try NativeDesignStorage.restore(selected, profile: otherProfile + "-missing"))
        XCTAssertEqual(NativeDesignStorage.removedDrafts(profile: profile).map(\.id), [selected.id])
    }
    func testMultipleRemovedDraftsRemainRecoverableAndMovesAreIdempotent() throws {
        let p = try product(), profile = "native-removal-test-" + UUID().uuidString
        var first = NativeProductDraft(product: p), second = NativeProductDraft(product: p)
        first.updatedAt = Date(timeIntervalSince1970: 100); second.updatedAt = Date(timeIntervalSince1970: 200)
        let parent = NativeDesignStorage.folder(profile: profile, id: first.id).deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        for draft in [first, second] {
            try NativeDesignStorage.save(draft, folder: NativeDesignStorage.folder(profile: profile, id: draft.id))
            try NativeDesignStorage.remove(draft, profile: profile)
        }
        try NativeDesignStorage.remove(first, profile: profile)
        XCTAssertEqual(NativeDesignStorage.removedDrafts(profile: profile).map(\.id), [second.id, first.id])
        try NativeDesignStorage.restore(first, profile: profile)
        try NativeDesignStorage.restore(first, profile: profile)
        XCTAssertEqual(NativeDesignStorage.drafts(profile: profile).map(\.id), [first.id])
        XCTAssertEqual(NativeDesignStorage.removedDrafts(profile: profile).map(\.id), [second.id])
    }
    func testRemovingMissingDraftDoesNotCreateOrHideAnotherDraft() throws {
        let p = try product(), profile = "native-removal-test-" + UUID().uuidString
        let missing = NativeProductDraft(product: p), saved = NativeProductDraft(product: p)
        let folder = NativeDesignStorage.folder(profile: profile, id: saved.id)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try NativeDesignStorage.save(saved, folder: folder)
        XCTAssertThrowsError(try NativeDesignStorage.remove(missing, profile: profile))
        XCTAssertEqual(NativeDesignStorage.drafts(profile: profile).map(\.id), [saved.id])
        XCTAssertTrue(NativeDesignStorage.removedDrafts(profile: profile).isEmpty)
    }
    func testTransparentLogoRemainsTransparentAfterDraftRestoration() throws {
        let p = try product("business-card-magnets"), profile = "native-test-" + UUID().uuidString
        let model = NativeBuilderModel(product: p, profile: profile)
        defer { try? FileManager.default.removeItem(at: model.folder.deletingLastPathComponent()) }
        try model.importData(try XCTUnwrap(image(transparent: true).pngData()), forCard: false); model.save()
        let restored = NativeBuilderModel(product: p, profile: profile, draft: model.draft)
        XCTAssertTrue(FileManager.default.fileExists(atPath: model.folder.appendingPathComponent("original.png").path))
        XCTAssertNotNil(restored.original)
    }
    func testPrintOutputDimensionsAndBackingCardContainsNoAttachedPhoto() throws {
        let p = try product(); let draft = NativeProductDraft(product: p), photo = image()
        let magnet = NativeProductRenderer.magnet(draft, image: photo, business: false)
        let style = NativeCardStyle.all.first { $0.id == "classic" }
        let card = NativeProductRenderer.card(draft, style: style, artwork: nil, magnet: magnet.0, includeMagnet: false)
        let set = NativeProductRenderer.card(draft, style: style, artwork: nil, magnet: magnet.0, includeMagnet: true)
        XCTAssertEqual(magnet.0.size, CGSize(width: 750, height: 750)); XCTAssertEqual(card.0.size, CGSize(width: 1500, height: 2100))
        XCTAssertNotEqual(card.0.pngData(), set.0.pngData()); XCTAssertTrue(card.1)
    }
    func testAllCardStylesHaveNativeArtworkAndOccasionChoices() throws {
        let styles = NativeCardStyle.all
        XCTAssertEqual(Set(styles.map(\.id)).count, styles.count); XCTAssertGreaterThanOrEqual(styles.count, 35)
        for style in styles { if let name = style.asset { XCTAssertNotNil(UIImage(named: name), "Missing native artwork for " + style.id) } }
        XCTAssertTrue(styles.contains { $0.matches(try! product("christmas-photo-magnets")) && $0.id == "xmas-holly" })
        XCTAssertTrue(styles.contains { $0.matches(try! product("holiday-photo-magnets")) && $0.id == "ae-holiday-hanukkah" })
    }
    func testImportsRejectInvalidAndOversizedFiles() {
        XCTAssertThrowsError(try NativeDesignImport.image(Data("not a photo".utf8)))
        XCTAssertThrowsError(try NativeDesignImport.image(Data(repeating: 0, count: 10 * 1024 * 1024 + 1)))
    }
    func testNativeCheckoutRejectsForeignAndAmbiguousURLs() {
        let urls = ["http://atelierelunora.com/checkouts/a", "https://attacker.invalid/checkouts/a", "https://atelierelunora.com.attacker.invalid/checkouts/a", "https://user@atelierelunora.com/checkouts/a", "https://atelierelunora.com:444/checkouts/a", "https://atelierelunora.com/products/a"]
        for url in urls { XCTAssertNil(NativeShopCheckout(reference: "test", checkoutUrl: url, subtotalCents: 5900, currency: "USD", quantity: 1).url) }
        XCTAssertNotNil(NativeShopCheckout(reference: "test", checkoutUrl: "https://v0j63n-ms.myshopify.com/cart/c/a?key=test", subtotalCents: 5900, currency: "USD", quantity: 1).url)
    }
}
