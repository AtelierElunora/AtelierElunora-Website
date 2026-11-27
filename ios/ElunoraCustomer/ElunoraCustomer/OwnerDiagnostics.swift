import Foundation
import Combine
import SwiftUI

// Diagnostics contain only fixed operation labels and recognized codes, never
// request URLs, bodies, identities, image data, headers or localized error text.
enum DiagnosticOperation: String, Codable {
    case account = "Account", signIn = "Sign-in", verification = "Owner verification"
    case ownerStudio = "Owner studio", printRoom = "Print room"
    case ownerEvents = "Owner events", moderation = "Guest moderation", sharing = "Guest sharing"
    case photos = "Private photos", invitations = "Photo invitations", checkout = "Order and checkout"
    case booth = "Booth capture", event = "Event connection", upload = "Photo upload", api = "App request"
    static func route(_ path: String) -> Self {
        if path == "owner/studio" { return .ownerStudio }
        if path == "owner/print-queue" { return .printRoom }
        if path == "owner" { return .ownerEvents }
        if path.hasPrefix("owner/verification") { return .verification }
        if path.hasPrefix("owner/events") {
            if path.contains("submissions") { return .moderation }
            if path.contains("sharing") { return .sharing }
            return .ownerEvents
        }
        if path.hasPrefix("customer/account") { return .account }
        if path.contains("invitations") { return .invitations }
        if path.hasPrefix("customer/photos") { return .photos }
        if path.contains("checkout") || path.contains("selection") || path.contains("orders") { return .checkout }
        if path.hasPrefix("station") || path.hasPrefix("booth") { return .booth }
        return .api
    }
}
struct DiagnosticEntry: Codable, Identifiable {
    let id: UUID
    var date: Date
    let operation: DiagnosticOperation
    let status: Int?
    let code: String
    var count: Int
    var explanation: String {
        if code == "photo_too_large" { return "The photo exceeded the upload limit. Choose a smaller photo." }
        if code == "owner_verification_required" { return "Owner verification expired. Verify with your authenticator again." }
        if code == "invalid_event_connection" { return "The event connection could not be verified. Join with a fresh event link." }
        if code == "network_error_-1009" { return "The phone was offline. Reconnect, then retry." }
        if code == "network_error_-1001" { return "The request timed out. Check the connection, then retry." }
        if code.hasPrefix("network_error_") { return "The network request failed. Check the connection, then retry." }
        if status == 401 { return "Sign-in could not be verified. Refresh your account or sign in again." }
        if status == 403 { return "The request was denied. Check your account and owner verification." }
        if let status, status >= 500 { return "The service could not finish the request. Retry after a moment." }
        return "The operation could not finish. Use the status and code when reporting the problem."
    }
}
@MainActor final class OwnerDiagnostics: ObservableObject {
    static let shared = OwnerDiagnostics()
    @Published private(set) var entries: [DiagnosticEntry] = []
    @Published private(set) var storageUnavailable = false
    private let file: URL
    private let now: () -> Date
    private static let knownCodes: Set<String> = ["azure_checkout_not_enabled", "checkout_needs_review", "consent_required", "content_length_required", "email_claim_required", "event_closed", "event_id_already_used", "event_unavailable", "guest_photo_limit", "incorrect_content_length", "invalid_capture_request", "invalid_contact", "invalid_cursor", "invalid_event_connection", "invalid_event_id", "invalid_event_name", "invalid_invitation", "invalid_jpeg", "invalid_moderation", "invalid_pack", "invalid_photo_id", "invalid_request", "invalid_selection", "invalid_share_id", "invalid_share_settings", "invalid_upload", "invalid_upload_request", "invalid_upload_session", "invalid_workspace_action", "invitation_delivery_not_enabled", "invitation_unavailable", "jpeg_required", "order_status_migration_in_progress", "owner_booth_required", "owner_verification_not_enabled", "owner_verification_required", "owner_verification_unavailable", "owner_verification_unconfigured", "photo_event_already_used", "photo_id_already_used", "photo_not_found", "photo_rejected", "photo_too_large", "pricing_changed", "pricing_unavailable", "prototype_event_limit", "prototype_feature_unavailable", "prototype_photo_limit", "request_id_already_used", "request_temporarily_unavailable", "request_too_large", "selection_changed", "selection_photo_unavailable", "six_digit_code_required", "station_unavailable", "upload_not_finished", "upload_not_received", "upload_request_already_used", "upload_session_already_used", "upload_unavailable", "workflow_migration_in_progress", "workspace_not_connected"]
    init(file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("owner-diagnostics.json"), now: @escaping () -> Date = Date.init) {
        self.file = file; self.now = now
        if FileManager.default.fileExists(atPath: file.path) {
            do { entries = try JSONDecoder().decode([DiagnosticEntry].self, from: Data(contentsOf: file)) }
            catch { storageUnavailable = true }
        }
        prune(); save()
    }
    private func prune() {
        entries = Array(entries.filter { now().timeIntervalSince($0.date) <= 7 * 86400 }.prefix(100))
    }
    func record(_ operation: DiagnosticOperation, status: Int? = nil, code: String? = nil, error: Error? = nil) {
        if error is CancellationError || ((error as NSError?)?.domain == NSURLErrorDomain && (error as NSError?)?.code == NSURLErrorCancelled) { return }
        let network = error as NSError?
        let safeCode: String
        if let code, Self.knownCodes.contains(code) { safeCode = code }
        else if let network, network.domain == NSURLErrorDomain { safeCode = "network_error_" + String(network.code) }
        else { safeCode = "operation_failed" }
        let safeStatus = status.flatMap { (100...599).contains($0) ? $0 : nil }
        prune()
        if let first = entries.first, first.operation == operation, first.status == safeStatus, first.code == safeCode, now().timeIntervalSince(first.date) < 60 {
            entries[0].date = now(); entries[0].count += 1
        } else { entries.insert(DiagnosticEntry(id: UUID(), date: now(), operation: operation, status: safeStatus, code: safeCode, count: 1), at: 0) }
        prune(); save()
    }
    func refresh() { prune(); save() }
    func clear() { entries = []; save() }
    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var url = file; var values = URLResourceValues(); values.isExcludedFromBackup = true; try url.setResourceValues(values)
            storageUnavailable = false
        } catch { storageUnavailable = true }
    }
    var report: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return "Atelier Elunora · Azure preview · Build " + build + "\nDevice errors (last 7 days, up to 100 entries)\n" + entries.map {
            "\($0.date.formatted(date: .numeric, time: .standard)) · \($0.operation.rawValue) · \($0.status.map { "HTTP " + String($0) } ?? "No HTTP response") · \($0.code) · \($0.count) occurrence(s)"
        }.joined(separator: "\n")
    }
}
struct OwnerDiagnosticsView: View {
    @ObservedObject var auth: AzureSignInModel
    var body: some View {
        Group {
            if auth.boothEnabled && auth.ownerVerified { OwnerDiagnosticsContent(diagnostics: .shared) }
            else { Text("Verify your owner account to view diagnostics.").padding().foregroundStyle(olive) }
        }.navigationTitle("Diagnostics").background(ivory)
    }
}

struct OwnerDiagnosticsContent: View {
    @ObservedObject var diagnostics: OwnerDiagnostics
    @State private var copied = false
    @State private var clearing = false
    var body: some View {
        Group {
                List {
                    Section {
                        Text("Recent errors on this device").brandFont(.heading, size: 25, relativeTo: .title2)
                        Text("Errors are recorded automatically from this build onward. This page shows this device’s requests and uploads, including failures during guest use. It does not show all Azure server logs.").font(.footnote)
                        Text("Build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown") · Azure preview").font(.footnote)
                        Text("Last 7 days · Up to 100 entries · Repeated errors within a minute are grouped.").font(.footnote)
                    }.listRowBackground(ivory)
                    Section {
                        Button(copied ? "Diagnostics copied" : "Copy diagnostics") { UIPasteboard.general.string = diagnostics.report; copied = true }.buttonStyle(CustomerSecondaryButtonStyle())
                        ShareLink("Share diagnostics", item: diagnostics.report)
                        .buttonStyle(CustomerSecondaryButtonStyle())
                Button("Clear recorded errors", role: .destructive) { clearing = true }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(diagnostics.entries.isEmpty)
                        if diagnostics.storageUnavailable { Text("Diagnostics could not be saved on this phone. Displayed entries may not survive reopening the app.").foregroundStyle(.red) }
                    }
                    Section("Recent errors") {
                        if diagnostics.entries.isEmpty { Text("No recorded errors yet.") }
                        ForEach(diagnostics.entries) { entry in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(entry.operation.rawValue).font(.headline)
                                Text(entry.date.formatted(date: .abbreviated, time: .standard)).font(.footnote)
                                Text(entry.status.map { "HTTP " + String($0) } ?? "No HTTP response")
                                Text(entry.code).font(.footnote).textSelection(.enabled)
                                Text(entry.explanation).font(.footnote)
                                if entry.count > 1 { Text("\(entry.count) occurrences").font(.footnote) }
                            }.padding(.vertical, 4)
                        }
                    }
                }.scrollContentBackground(.hidden).background(ivory).foregroundStyle(olive)
                .refreshable { diagnostics.refresh() }
        }.navigationTitle("Diagnostics").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear recorded errors?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear errors", role: .destructive) { diagnostics.clear(); copied = false }
        }.onAppear { diagnostics.refresh() }.onReceive(diagnostics.$entries) { _ in copied = false }
    }
}

#if DEBUG
@MainActor private func diagnosticPreview(withErrors: Bool) -> OwnerDiagnostics {
    let store = OwnerDiagnostics(file: FileManager.default.temporaryDirectory.appendingPathComponent("diagnostic-preview-" + UUID().uuidString).appendingPathComponent("errors.json"), now: { Date(timeIntervalSince1970: 1_800_000_000) })
    if withErrors {
        store.record(.upload, status: 413, code: "photo_too_large")
        store.record(.moderation, error: URLError(.notConnectedToInternet))
    }
    return store
}
#Preview("Owner diagnostics — empty") {
    NavigationStack { OwnerDiagnosticsContent(diagnostics: diagnosticPreview(withErrors: false)) }
}
#Preview("Owner diagnostics — recent errors") {
    NavigationStack { OwnerDiagnosticsContent(diagnostics: diagnosticPreview(withErrors: true)) }
}
#endif
