import Foundation
import UIKit
import Network
import Combine

extension Notification.Name { static let backgroundTransferFinished = Notification.Name("ElunoraBackgroundTransferFinished") }

@MainActor final class Connectivity: ObservableObject {
    @Published private(set) var online = true
    private let monitor = NWPathMonitor()
    init() {
        monitor.pathUpdateHandler = { [weak self] path in Task { @MainActor in self?.online = path.status == .satisfied } }
        monitor.start(queue: DispatchQueue(label: "ElunoraConnectivity"))
    }
    deinit { monitor.cancel() }
}

@MainActor protocol CustomerFileTransfers: AnyObject {
    func upload(id: String, request: URLRequest, file: URL) async throws -> Int
    func acknowledge(_ id: String)
    func cancel(prefix: String) async
}

// Keep only a bounded error response in memory. No URLs, credentials or image
// bytes are retained in receipts or diagnostics.
private final class UploadResponseCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String: Data] = [:]
    func append(_ data: Data, id: String) {
        lock.lock(); defer { lock.unlock() }
        let remaining = max(0, 8192 - (bodies[id]?.count ?? 0))
        if remaining > 0 { bodies[id, default: Data()].append(data.prefix(remaining)) }
    }
    func takeCode(_ id: String) -> String? {
        lock.lock(); let data = bodies.removeValue(forKey: id); lock.unlock()
        struct Reply: Decodable { let error: String }
        guard let data, let code = try? JSONDecoder().decode(Reply.self, from: data).error,
              code.range(of: "^[a-z0-9_]{1,80}$", options: .regularExpression) != nil else { return nil }
        return code
    }
}
struct UploadFailureDescription {
    static func message(status: Int, code: String?) -> String {
        let descriptions = [
            "invalid_jpeg": "Azure could not read this prepared photo. Import it again or try another photo.",
            "jpeg_required": "The upload was not received as a JPEG photo.",
            "photo_too_large": "Azure rejected the upload size. Choose a photo under 15 MB.",
            "incorrect_content_length": "The transferred photo did not match its saved size. Retry this photo.",
            "prototype_photo_limit": "The event host has reached the preview storage limit. Ask the host to remove test photos.",
            "event_unavailable": "This event connection has expired or was revoked. Ask the host for a new link.",
            "event_closed": "This event is closed for uploads.",
            "event_limit_reached": "Too many upload requests. Wait a minute before retrying.",
            "photo_id_already_used": "This upload conflicts with its saved photo. Ask the host for help.",
            "invalid_event_connection": "The private event connection could not be verified. Join the event again."
        ]
        let message = code.flatMap { descriptions[$0] } ?? "Azure could not finish this upload. Retry this photo."
        return message + " (HTTP \(status)" + (code.map { ", " + $0 } ?? "") + ")"
    }
}

// The OS owns file PUTs. Reserve/finish still use the existing scoped API and
// saved request ID; completion receipts survive an app relaunch.
@MainActor final class BackgroundTransfers: NSObject, ObservableObject, URLSessionDataDelegate, CustomerFileTransfers {
    static let shared = BackgroundTransfers()
    static let identifier = "com.atelierelunora.customer.event-transfers.v1"
    @Published private(set) var progress: [String: Double] = [:]
    nonisolated private let responseCollector = UploadResponseCollector()
    private var callbacks: [String: CheckedContinuation<Int, Error>] = [:]
    private var receipts: [String: Int] = [:]
    var backgroundCompletion: (() -> Void)?
    private var receiptsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("transfer-receipts.json")
    }
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.waitsForConnectivity = true
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()
    override init() {
        super.init()
        if let data = try? Data(contentsOf: receiptsURL), let saved = try? JSONDecoder().decode([String: Int].self, from: data) { receipts = saved }
    }
    func reconnect() { _ = session }
    func upload(id: String, request: URLRequest, file: URL) async throws -> Int {
        if let status = receipts[id] {
            if (200..<300).contains(status) || status == 409 { return status }
            receipts[id] = nil; saveReceipts()
        }
        guard callbacks[id] == nil else { throw CustomerError(message: "This photo is already uploading.") }
        let tasks = await session.allTasks
        return try await withCheckedThrowingContinuation { continuation in
            callbacks[id] = continuation
            if let existing = tasks.first(where: { $0.taskDescription == id }) { existing.resume() }
            else {
                let task = session.uploadTask(with: request, fromFile: file)
                task.taskDescription = id; progress[id] = 0; task.resume()
            }
        }
    }
    func acknowledge(_ id: String) { receipts[id] = nil; progress[id] = nil; saveReceipts() }
    func cancel(prefix: String) async {
        for task in await session.allTasks where task.taskDescription?.hasPrefix(prefix) == true { task.cancel() }
    }
    private func saveReceipts() {
        do {
            try FileManager.default.createDirectory(at: receiptsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(receipts).write(to: receiptsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { /* A missing receipt is safely recovered by reserve with the same request ID. */ }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let id = task.taskDescription, totalBytesExpectedToSend > 0 else { return }
        Task { @MainActor in self.progress[id] = Double(totalBytesSent) / Double(totalBytesExpectedToSend) }
    }
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let id = dataTask.taskDescription else { return }
        responseCollector.append(data, id: id)
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let serverCode = responseCollector.takeCode(id)
        let legacyStorageConflict = status == 409 && task.originalRequest?.url?.path.hasPrefix("/storage/v1/object/upload/sign/") == true
        Task { @MainActor in
            if let error { OwnerDiagnostics.shared.record(.upload, error: error); self.callbacks.removeValue(forKey: id)?.resume(throwing: error) }
            else if let status {
                if (200..<300).contains(status) || legacyStorageConflict {
                    self.receipts[id] = status; self.saveReceipts()
                    self.callbacks.removeValue(forKey: id)?.resume(returning: status)
                } else {
                    OwnerDiagnostics.shared.record(.upload, status: status, code: serverCode)
                    self.receipts[id] = nil; self.saveReceipts()
                    self.callbacks.removeValue(forKey: id)?.resume(throwing: CustomerError(message: UploadFailureDescription.message(status: status, code: serverCode), status: status))
                }
            } else { self.callbacks.removeValue(forKey: id)?.resume(throwing: CustomerError(message: "Upload receipt unavailable. Retry this photo.")) }
            NotificationCenter.default.post(name: .backgroundTransferFinished, object: nil)
        }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            let completion = self.backgroundCompletion; self.backgroundCompletion = nil
            completion?()
        }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Never forward an upload capability through an unexpected redirect.
        completionHandler(nil)
    }
}

final class TransferAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == BackgroundTransfers.identifier else { completionHandler(); return }
        BackgroundTransfers.shared.backgroundCompletion = completionHandler
        BackgroundTransfers.shared.reconnect()
    }
}
