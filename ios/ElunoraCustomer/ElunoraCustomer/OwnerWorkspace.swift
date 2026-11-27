import SwiftUI

// The owner shell is shown only after the server grants the owner role and fresh
// verification. Customer screens keep their own navigation and tab selection.
enum OwnerWorkspaceTab: String, CaseIterable {
    case studio, events, orders, booth, more
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .studio: "square.grid.2x2"
        case .events: "rectangle.stack"
        case .orders: "bag"
        case .booth: "camera"
        case .more: "ellipsis.circle"
        }
    }
}

@MainActor struct OwnerWorkspaceView: View {
    @ObservedObject var auth: AzureSignInModel
    @ObservedObject var photos: AzurePhotosModel
    let switchToCustomer: () -> Void
    @State private var tab: OwnerWorkspaceTab = .studio
    @State private var boothBusy = false

    var body: some View {
        Group {
            if auth.ownerVerified {
                TabView(selection: $tab) {
                    NavigationStack {
                        OwnerOverviewView(auth: auth, select: { tab = $0 })
                    }.tabItem { Label("Studio", systemImage: OwnerWorkspaceTab.studio.symbol) }.tag(OwnerWorkspaceTab.studio)
                    NavigationStack {
                        OwnerStudioView(auth: auth, page: .events)
                    }.tabItem { Label("Events", systemImage: OwnerWorkspaceTab.events.symbol) }.tag(OwnerWorkspaceTab.events)
                    NavigationStack {
                        OwnerStudioView(auth: auth, page: .orders)
                    }.tabItem { Label("Orders", systemImage: OwnerWorkspaceTab.orders.symbol) }.tag(OwnerWorkspaceTab.orders)
                    AzureOriginalOwnerBooth(auth: auth, photos: photos, switchToCustomer: switchToCustomer, activityDidChange: { boothBusy = $0 })
                        .tabItem { Label("Booth", systemImage: OwnerWorkspaceTab.booth.symbol) }.tag(OwnerWorkspaceTab.booth)
                    NavigationStack {
                        OwnerMoreView(auth: auth, photos: photos, boothBusy: boothBusy, switchToCustomer: switchToCustomer)
                    }.tabItem { Label("More", systemImage: OwnerWorkspaceTab.more.symbol) }.tag(OwnerWorkspaceTab.more)
                }
            } else {
                AzureOwnerVerificationView(auth: auth, unlocking: false) {}
            }
        }
        .background(ivory.ignoresSafeArea())
        .onChange(of: auth.accountID) { _, _ in tab = .studio; boothBusy = false }
        .onChange(of: auth.ownerVerified) { _, verified in if !verified { tab = .studio } }
    }
}

struct OwnerOverviewSummary {
    let studio: OwnerStudioReply
    var reviewCount: Int { studio.events.reduce(0) { $0 + $1.pendingReview } }
    var ordersNeedingPreparation: [StudioOrder] { studio.orders.filter(\.needsPreparation) }
    var queuedPrints: Int { studio.jobs.filter { $0.status == "queued" }.count }
    var printsNeedingReview: Int { studio.jobs.filter { ["failed", "uncertain", "awaiting_confirmation"].contains($0.status) }.count }
    func upcomingEvents(now: Date = Date(), calendar: Calendar = .current) -> [StudioEvent] {
        let today = calendar.startOfDay(for: now)
        return studio.events.filter { $0.date.map { $0 >= today } ?? false }
            .sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
    }
}

struct OwnerStudioHero: View {
    var title = "Your studio,\nat a glance."
    var subtitle = "Every event. Every little keepsake."
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image("AEMonogram").resizable().scaledToFit().frame(width: 44, height: 44)
                Text("ATELIER ELUNORA").font(.caption.weight(.semibold)).tracking(1.8)
            }
            Text(title).font(.system(.largeTitle, design: .serif)).fixedSize(horizontal: false, vertical: true)
            Text(subtitle).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Label("Owner studio", systemImage: "checkmark.shield").font(.caption)
        }
        .foregroundStyle(ivory).frame(maxWidth: .infinity, alignment: .leading).padding(24)
        .background(olive, in: RoundedRectangle(cornerRadius: 24))
    }
}

struct OwnerPanel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 16, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background(Color.white.opacity(0.45), in: RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).stroke(olive.opacity(0.14), lineWidth: 1) }
    }
}

struct OwnerStatusBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.caption.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(olive).background(olive.opacity(0.09), in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct OwnerActionRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title3).frame(width: 40, height: 44)
                .background(olive.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(subtitle).font(.footnote).foregroundStyle(olive.opacity(0.8))
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
        }.foregroundStyle(olive).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(12)
            .background(.white.opacity(0.5),in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(olive.opacity(0.4)))
            .contentShape(Rectangle())
    }
}

@MainActor struct OwnerOverviewView: View {
    @ObservedObject var auth: AzureSignInModel
    let select: (OwnerWorkspaceTab) -> Void
    @State private var studio: OwnerStudioReply?
    @State private var loading = false
    @State private var error: String?
    @State private var refreshedAt: Date?
    @State private var recentActivity: [OwnerActivityRecord] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                OwnerStudioHero()
                if let studio, auth.ownerVerified {
                    OwnerOverviewContent(studio: studio, select: select)
                    if !recentActivity.isEmpty {
                        OwnerPanel {
                            Text("Recent activity").font(.title3.weight(.semibold))
                            ForEach(recentActivity) { record in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(record.title).font(.subheadline.weight(.medium))
                                    Text(record.eventName ?? "Studio workspace").font(.footnote)
                                    if let date = CustomerDates.parse(record.createdAt) { Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption) }
                                }
                            }
                        }
                    }
                    OwnerPanel {
                        NavigationLink { OwnerActivityView(auth: auth) } label: {
                            OwnerActionRow(title: "Studio activity", subtitle: "Changes, photo reviews and order updates", symbol: "clock.arrow.circlepath")
                        }.buttonStyle(.plain)
                        Divider()
                        NavigationLink { OwnerEmailDeliveryView(auth: auth) } label: {
                            OwnerActionRow(title: "Email delivery", subtitle: "Review upload-link delivery and retries", symbol: "envelope")
                        }.buttonStyle(.plain)
                    }
                    if let refreshedAt {
                        Text("Updated \(refreshedAt.formatted(date: .omitted, time: .shortened)) · Showing up to \(studio.limits?.events ?? 100) events, \(studio.limits?.orders ?? 200) selections and \(studio.limits?.jobs ?? 100) print jobs.")
                            .font(.caption).foregroundStyle(olive.opacity(0.75))
                    }
                }
                if loading { ProgressView("Loading your studio…").frame(maxWidth: .infinity).padding() }
                if let error { OwnerRetryPanel(message: error) { Task { await refresh() } } }
            }.padding(20)
        }.foregroundStyle(olive).background(ivory).navigationTitle("Studio").navigationBarTitleDisplayMode(.inline)
            .task { await refresh() }.refreshable { await refresh() }
            .toolbar { Button { Task { await refresh() } } label: { Label("Refresh studio", systemImage: "arrow.clockwise") }.disabled(loading) }
            .onChange(of: auth.accountID) { _, _ in clear() }
            .onChange(of: auth.ownerVerified) { _, verified in if !verified { clear() } }
    }
    private func clear() { studio = nil; refreshedAt = nil; recentActivity = []; error = nil }
    private func refresh() async {
        guard !loading, auth.ownerVerified else { return }
        let account = auth.accountID
        loading = true; error = nil
        defer { loading = false }
        do {
            let value = try JSONDecoder().decode(OwnerStudioReply.self, from: await auth.authenticatedRequest(path: "owner/studio"))
            guard account == auth.accountID, auth.ownerVerified, !Task.isCancelled else { return }
            studio = value; refreshedAt = Date(); recentActivity = []
            // Activity failure must not make the core overview unavailable.
            if let data = try? await auth.authenticatedRequest(path: "owner/activity"),
               let activity = try? JSONDecoder().decode(OwnerActivityReply.self, from: data),
               account == auth.accountID, auth.ownerVerified, !Task.isCancelled {
                recentActivity = Array(activity.records.prefix(3))
            }
        } catch {
            guard account == auth.accountID, auth.ownerVerified, !Task.isCancelled else { return }
            studio = nil; self.error = error.localizedDescription
        }
    }
}

struct OwnerOverviewContent: View {
    let studio: OwnerStudioReply
    let select: (OwnerWorkspaceTab) -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    private var summary: OwnerOverviewSummary { OwnerOverviewSummary(studio: studio) }
    private var columns: [GridItem] { adaptivePhotoColumns(accessibility: textSize.isAccessibilitySize, minimum: 220, spacing: 14) }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            LazyVGrid(columns: columns, spacing: 14) {
                metric("Event galleries", value: studio.events.count, symbol: "rectangle.stack", destination: .events)
                metric("Photos to review", value: summary.reviewCount, symbol: "photo.badge.checkmark", destination: .events)
                metric("Orders to prepare", value: summary.ordersNeedingPreparation.count, symbol: "bag", destination: .orders)
                metric("Queued sheets", value: summary.queuedPrints, symbol: "printer", destination: .more)
            }
            OwnerPanel {
                Text("Needs your attention").font(.title3.weight(.semibold))
                if summary.reviewCount == 0 && summary.ordersNeedingPreparation.isEmpty && summary.printsNeedingReview == 0 {
                    Label("You’re caught up.", systemImage: "checkmark.circle")
                    Text("New photo reviews and orders will appear here.").font(.subheadline)
                } else {
                    if summary.reviewCount > 0 { action("Review guest photos", subtitle: "\(summary.reviewCount) waiting for host review", symbol: "photo.on.rectangle", tab: .events) }
                    if !summary.ordersNeedingPreparation.isEmpty { action("Prepare customer orders", subtitle: "\(summary.ordersNeedingPreparation.count) paid orders needing preparation", symbol: "bag", tab: .orders) }
                    if summary.printsNeedingReview > 0 { action("Check print sheets", subtitle: "\(summary.printsNeedingReview) sheets need review", symbol: "printer", tab: .more) }
                }
            }
            OwnerPanel {
                HStack { Text("Upcoming events").font(.title3.weight(.semibold)); Spacer(); Button("View all") { select(.events) }.buttonStyle(CustomerSecondaryButtonStyle()).font(.subheadline) }
                let upcoming = Array(summary.upcomingEvents().prefix(3))
                if upcoming.isEmpty { Text("No upcoming dates are set. Your galleries are available in Events.").font(.subheadline) }
                ForEach(upcoming) { event in
                    Button { select(.events) } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(event.name).font(.headline)
                            if let date = event.date { Text(date.formatted(date: .abbreviated, time: .omitted)).font(.subheadline) }
                            HStack {OwnerStatusBadge(text: event.active ? "Guest access open" : "Guest access paused");Spacer();Image(systemName:"chevron.right").accessibilityHidden(true)}
                        }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(olive)
                    }.buttonStyle(CustomerSecondaryButtonStyle())
                }
            }
            Button { select(.booth) } label: {
                OwnerPanel { OwnerActionRow(title: "Open your booth", subtitle: "Choose an event and start capturing", symbol: "camera") }
            }.buttonStyle(.plain)
        }
    }
    private func metric(_ title: String, value: Int, symbol: String, destination: OwnerWorkspaceTab) -> some View {
        Button { select(destination) } label: {
            OwnerPanel {
                Image(systemName: symbol).font(.title3)
                Text(String(value)).font(.system(.largeTitle, design: .serif)).monospacedDigit()
                HStack {Text(title).font(.subheadline).fixedSize(horizontal: false, vertical: true);Spacer();Image(systemName:"arrow.up.right").accessibilityHidden(true)}
            }.frame(maxHeight: .infinity).foregroundStyle(olive)
        }.buttonStyle(.plain).accessibilityLabel("\(title), \(value)")
    }
    private func action(_ title: String, subtitle: String, symbol: String, tab: OwnerWorkspaceTab) -> some View {
        Button { select(tab) } label: { OwnerActionRow(title: title, subtitle: subtitle, symbol: symbol) }.buttonStyle(.plain)
    }
}

struct OwnerRetryPanel: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        OwnerPanel {
            Label("Couldn’t load this page", systemImage: "wifi.exclamationmark").font(.headline)
            Text(message).font(.subheadline)
            Button("Try again", action: retry).buttonStyle(CustomerSecondaryButtonStyle())
        }.accessibilityElement(children: .contain)
    }
}

@MainActor struct OwnerMoreView: View {
    @ObservedObject var auth: AzureSignInModel
    @ObservedObject var photos: AzurePhotosModel
    let boothBusy: Bool
    let switchToCustomer: () -> Void
    @State private var confirmingSignOut = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                OwnerStudioHero(title: "Every detail,\nin one place.", subtitle: "Printing, storage and your studio account.")
                OwnerPanel {
                    NavigationLink { OwnerStudioView(auth: auth, page: .printing) } label: { OwnerActionRow(title: "Print room", subtitle: "Sheet status and printer connection", symbol: "printer") }.buttonStyle(.plain)
                    Divider()
                    NavigationLink { OwnerEmailDeliveryView(auth: auth) } label: { OwnerActionRow(title: "Email delivery", subtitle: "Private upload links and delivery status", symbol: "envelope") }.buttonStyle(.plain)
                    Divider()
                    NavigationLink { OwnerActivityView(auth: auth) } label: { OwnerActionRow(title: "Activity history", subtitle: "Your studio’s recorded actions", symbol: "clock.arrow.circlepath") }.buttonStyle(.plain)
                    Divider()
                    NavigationLink { OwnerStorageView(auth: auth) } label: { OwnerActionRow(title: "Photo storage", subtitle: "Originals, retained trash and usage", symbol: "externaldrive") }.buttonStyle(.plain)
                }
                OwnerPanel {
                    Text("Your account").font(.title3.weight(.semibold))
                    if let email = auth.email { Text(email).font(.subheadline).textSelection(.enabled) }
                    Button(action: switchToCustomer) { OwnerActionRow(title: "Switch to customer view", subtitle: "See the app as a customer", symbol: "person.crop.circle") }.buttonStyle(.plain).disabled(boothBusy)
                    if boothBusy { Text("Finish sending the booth photo before switching views or signing out.").font(.footnote) }
                    Divider()
                    NavigationLink { OwnerDiagnosticsView(auth: auth) } label: { OwnerActionRow(title: "Diagnostics", subtitle: "Connection and request errors", symbol: "stethoscope") }.buttonStyle(.plain)
                    NavigationLink { BrandFontSettings() } label: { OwnerActionRow(title: "Brand fonts", subtitle: "Check the fonts installed with this build", symbol: "textformat") }.buttonStyle(.plain)
                    Button("Sign out", role: .destructive) { confirmingSignOut = true }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(boothBusy || auth.busy)
                    if let message = auth.message { Text(message).font(.footnote).foregroundStyle(.red) }
                }
            }.padding(20)
        }.foregroundStyle(olive).background(ivory).navigationTitle("More").navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Sign out of your studio?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await auth.signOutOwner(); if auth.accountID == nil { photos.clearSession() } } }
                Button("Cancel", role: .cancel) {}
            }
    }
}

struct OwnerActivityReply: Decodable {
    let records: [OwnerActivityRecord]
    let next: String?
    let coverage: String
}
struct OwnerActivityRecord: Decodable, Identifiable {
    let id: String
    let eventName: String?
    let actorId: String?
    let action: String
    let subjectId: String?
    let createdAt: String
    var title: String {
        switch action {
        case "events.insert": "Gallery created"
        case "events.update": "Gallery settings updated"
        case "event_photos.update": "Photo visibility changed"
        case "event_guest_uploads.update": "Guest photo review updated"
        case "gallery_invitations.insert": "Gallery invitation created"
        case "gallery_invitations.update": "Gallery access updated"
        case "print_jobs.insert": "Print sheet queued"
        case "print_jobs.update": "Print status updated"
        case "shopify_orders.insert": "Shopify order verified"
        case "shopify_orders.update": "Shopify order status updated"
        case "order_preparation.insert", "order_preparation.update": "Order preparation updated"
        case "gallery_email_queued": "Gallery invitation email queued"
        case "booth_email_queued": "Booth photo invitation queued"
        default: action.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " · ").capitalized
        }
    }
}

@MainActor struct OwnerActivityView: View {
    @ObservedObject var auth: AzureSignInModel
    @State private var reply: OwnerActivityReply?
    @State private var loading = false
    @State private var error: String?
    @State private var cursor: String?
    @State private var previous: [String?] = []
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let reply, auth.ownerVerified {
                    Text("Photo reviews, access changes and verified order updates.").font(.subheadline)
                    ForEach(reply.records) { record in
                        OwnerPanel {
                            Label(record.title, systemImage: "clock").font(.headline)
                            Text(record.eventName ?? "Studio workspace").font(.subheadline)
                            if let date = CustomerDates.parse(record.createdAt) { Text(date.formatted(date: .abbreviated, time: .shortened)).font(.footnote) }
                            if let reference = record.subjectId { Text("Reference: \(reference)").font(.caption).textSelection(.enabled) }
                            Text(record.actorId == nil ? "System / Shopify" : "Verified account").font(.caption)
                        }
                    }
                    if reply.records.isEmpty { ContentUnavailableView("No activity yet", systemImage: "clock", description: Text("Recorded studio actions will appear here.")) }
                    HStack {
                        Button("Newer") { Task { if let value = previous.last { await load(value, direction: -1) } } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading || previous.isEmpty)
                        Spacer()
                        Text("Page \(previous.count + 1)").font(.footnote)
                        Spacer()
                        Button("Older") { Task { if let next = reply.next { await load(next, direction: 1) } } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading || reply.next == nil)
                    }.buttonStyle(CustomerSecondaryButtonStyle())
                    Text(reply.coverage).font(.caption).foregroundStyle(olive.opacity(0.7))
                }
                if loading { ProgressView("Loading activity…").frame(maxWidth: .infinity) }
                if let error { OwnerRetryPanel(message: error) { Task { await load(cursor) } } }
            }.padding(20)
        }.foregroundStyle(olive).background(ivory).navigationTitle("Activity history").navigationBarTitleDisplayMode(.inline)
            .task { await load(nil) }.refreshable { await load(nil, direction: 0) }
            .onChange(of: auth.accountID) { _, _ in clear() }
            .onChange(of: auth.ownerVerified) { _, value in if !value { clear() } }
    }
    private func clear() { reply = nil; cursor = nil; previous = []; error = nil }
    private func load(_ before: String?, direction: Int? = nil) async {
        guard !loading, auth.ownerVerified else { return }
        let account = auth.accountID
        loading = true; error = nil; defer { loading = false }
        do {
            let data = try JSONSerialization.data(withJSONObject: before.map { ["before": $0] } ?? [:])
            let value = try JSONDecoder().decode(OwnerActivityReply.self, from: await auth.authenticatedRequest(path: "owner/activity", method: "POST", data: data, headers: ["Content-Type": "application/json"]))
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { return }
            if direction == 1 { previous.append(cursor) }
            if direction == -1 { previous.removeLast() }
            if direction == 0 { previous = [] }
            cursor = before; reply = value
        } catch {
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct OwnerStorageReply: Decodable {
    struct PhotoCounts: Decodable { let total: Int; let pending: Int }
    struct EventCounts: Decodable { let total: Int; let trashed: Int }
    let photos: PhotoCounts
    let events: EventCounts
    let bytes: Int64
    let objects: Int
    let measuredAt: String
    let scope: String
}
struct OwnerRetentionReply: Decodable { let trashDays: Int; let automaticDeletion: Bool; let policy: String }
@MainActor struct OwnerStorageView: View {
    @ObservedObject var auth: AzureSignInModel
    @State private var report: OwnerStorageReply?
    @State private var retention: OwnerRetentionReply?
    @State private var loading = false
    @State private var error: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let report, auth.ownerVerified {
                    OwnerPanel {
                        Label("Original photographs", systemImage: "externaldrive").font(.headline)
                        Text(ByteCountFormatter.string(fromByteCount: report.bytes, countStyle: .file)).font(.system(.largeTitle, design: .serif))
                        LabeledContent("Stored files", value: String(report.objects))
                        LabeledContent("Photos awaiting upload", value: String(report.photos.pending))
                        LabeledContent("Event galleries", value: String(report.events.total))
                        LabeledContent("Galleries in Trash", value: String(report.events.trashed))
                    }
                    OwnerPanel {
                        Text("What’s included").font(.title3.weight(.semibold))
                        Text(report.scope).font(.subheadline)
                        Text("Previews and print PDFs are generated on demand. Local printer-helper files are counted separately.").font(.footnote)
                        if let date = CustomerDates.parse(report.measuredAt) { Text("Measured \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption) }
                    }
                    if let retention {
                        OwnerPanel {
                            Text("Retention").font(.title3.weight(.semibold))
                            LabeledContent("Trash review period", value: "\(retention.trashDays) days")
                            Text(retention.policy).font(.subheadline)
                            Text(retention.automaticDeletion ? "Automatic deletion enabled" : "Permanent deletion requires a reviewed request.").font(.footnote)
                        }
                    }
                }
                if loading { ProgressView("Measuring photo storage…").frame(maxWidth: .infinity).padding() }
                if let error { OwnerRetryPanel(message: error) { Task { await refresh() } } }
            }.padding(20)
        }.foregroundStyle(olive).background(ivory).navigationTitle("Photo storage").navigationBarTitleDisplayMode(.inline)
            .task { await refresh() }.refreshable { await refresh() }
            .onChange(of: auth.accountID) { _, _ in clear() }
            .onChange(of: auth.ownerVerified) { _, value in if !value { clear() } }
    }
    private func clear() { report = nil; retention = nil; error = nil }
    private func refresh() async {
        guard !loading, auth.ownerVerified else { return }
        let account = auth.accountID
        loading = true; error = nil; defer { loading = false }
        do {
            let storage = try JSONDecoder().decode(OwnerStorageReply.self, from: await auth.authenticatedRequest(path: "owner/storage"))
            let policy = try JSONDecoder().decode(OwnerRetentionReply.self, from: await auth.authenticatedRequest(path: "owner/retention"))
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { return }
            report = storage; retention = policy
        } catch {
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { return }
            report = nil; retention = nil; self.error = error.localizedDescription
        }
    }
}

@MainActor struct OwnerEventDetailView: View {
    @ObservedObject var auth: AzureSignInModel
    let event: StudioEvent
    @State private var editing: StudioEvent?
    @State private var current: StudioEvent?
    private var displayed: StudioEvent { current ?? event }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                OwnerStudioHero(title: displayed.name, subtitle: displayed.date?.formatted(date: .long, time: .omitted) ?? "Your event collection")
                OwnerPanel {
                    OwnerStatusBadge(text: displayed.active ? "Guest access open" : "Guest access paused")
                    LabeledContent("Photographs", value: String(displayed.photoCount))
                    LabeledContent("Awaiting review", value: String(displayed.pendingReview))
                }
                OwnerPanel {
                    NavigationLink { OwnerEventPhotosView(auth: auth, eventID: event.id, eventName: displayed.name) } label: { OwnerActionRow(title: "Event photos", subtitle: "Booth photos and approved guest uploads", symbol: "photo.on.rectangle") }.buttonStyle(.plain)
                    Divider()
                    if displayed.active {
                        NavigationLink { AzureEventSharingView(auth: auth, eventID: event.id, eventName: displayed.name) } label: { OwnerActionRow(title: "Guest sharing & review", subtitle: "Event links and waiting photographs", symbol: "person.2") }.buttonStyle(.plain)
                    } else {
                        Label("Guest access is paused. Open it in Event settings to manage sharing.", systemImage: "pause.circle").font(.subheadline)
                    }
                    Divider()
                    NavigationLink { EventControlCenterView(auth: auth, eventID: event.id) } label: { OwnerActionRow(title: "Event control center", subtitle: "Connections, recovery and wrap-up", symbol: "checklist") }.buttonStyle(.plain)
                    Divider()
                    Button { editing = displayed } label: { OwnerActionRow(title: "Event settings", subtitle: "Name and guest access", symbol: "slider.horizontal.3") }.buttonStyle(.plain)
                }
            }.padding(20)
        }.foregroundStyle(olive).background(ivory).navigationTitle("Event studio").navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { item in OwnerEventSettingsView(auth: auth, event: item) { Task { await refresh() } } }
            .task { await refresh() }.refreshable { await refresh() }
            .onChange(of: auth.ownerVerified) { _, verified in if !verified { current = nil; editing = nil } }
    }
    private func refresh() async {
        guard auth.ownerVerified else { return }
        let account = auth.accountID
        if let data = try? await auth.authenticatedRequest(path: "owner/studio"),
           let reply = try? JSONDecoder().decode(OwnerStudioReply.self, from: data),
           auth.accountID == account, auth.ownerVerified, !Task.isCancelled {
            current = reply.events.first { $0.id == event.id }
        }
    }
}
