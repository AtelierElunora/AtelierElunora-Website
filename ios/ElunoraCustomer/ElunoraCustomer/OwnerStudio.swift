import SwiftUI
import CryptoKit

struct OwnerStudioReply: Decodable {
    let events: [StudioEvent]
    let jobs: [StudioPrintJob]
    let orders: [StudioOrder]
    let helperConnected: Bool
    let limits: StudioLimits?
}
struct StudioLimits: Decodable { let events: Int; let orders: Int; let jobs: Int }
struct StudioEvent: Decodable, Identifiable {
    let id: String
    let name: String
    let active: Bool
    let createdAt: String
    let photoCount: Int
    let pendingReview: Int
    let event_date: String?
    var date: Date? {
        guard let event_date else { return nil }
        if event_date.count == 10 {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
            return formatter.date(from: event_date)
        }
        return CustomerDates.parse(event_date)
    }
}
struct StudioPrintJob: Decodable, Identifiable {
    let id: String
    let eventId: String
    let eventName: String
    let status: String
    let createdAt: String
}
struct StudioOrder: Decodable, Identifiable {
    let id: String
    let eventId: String
    let createdAt: String
    let count: Int
    let cents: Int
    let state: String
    let payment: String
    let orderName: String?
    let fulfillment: String?
    let items: [VerifiedOrderItem]
    let preparation: String?
    let preparationRevision: Int?
    let note: String?
    let photosDeleted: Bool?
    var cardDetails: [String: String]? = nil
    var singleDesign: Bool? = nil
    var title: String { orderName ?? "Selection \(id.prefix(8))" }
    var needsPreparation: Bool {
        payment == "paid" && fulfillment != "fulfilled" && !["completed", "cancelled"].contains(preparation ?? "submitted") && photosDeleted != true
    }
}
enum OwnerStudioPage: String {
    case overview = "Studio overview", events = "Events and galleries", orders = "Orders and selections", printing = "Print room"
}

@MainActor struct OwnerStudioView: View {
    @ObservedObject var auth: AzureSignInModel
    let page: OwnerStudioPage
    @State private var studio: OwnerStudioReply?
    @State private var loading = false
    @State private var error: String?
    @State private var editing: StudioEvent?
    @State private var query = ""
    @State private var eventFilter = "all"
    @State private var paymentFilter = "all"
    @State private var printFilter = "all"
    var body: some View {
        List {
            if page == .overview { Section { BrandHeading(title: "Your studio, at a glance.") }.listRowBackground(ivory) }
            if let studio, auth.ownerVerified {
                if page == .events || page == .orders || page == .printing {
                    Section("Find in your studio") {
                        TextField(searchPrompt, text: $query)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if page == .events {
                            Picker("Guest access", selection: $eventFilter) {
                                Text("All events").tag("all")
                                Text("Open").tag("open")
                                Text("Paused").tag("paused")
                            }
                        }
                        if page == .orders {
                            Picker("Payment status", selection: $paymentFilter) {
                                Text("All payment states").tag("all")
                                ForEach(Array(Set(studio.orders.map(\.payment))).sorted(), id: \.self) { state in
                                    Text(label(state)).tag(state)
                                }
                            }
                        }
                        if page == .printing {
                            Picker("Print status", selection: $printFilter) {
                                Text("All print states").tag("all")
                                ForEach(Array(Set(studio.jobs.map(\.status))).sorted(), id: \.self) { state in
                                    Text(label(state)).tag(state)
                                }
                            }
                        }
                        Text("Search covers the records loaded into this page.").font(.footnote)
                    }
                }
                if page == .overview {
                    Section("Your studio") {
                        LabeledContent("Event galleries", value: String(studio.events.count))
                        LabeledContent("Open to guests", value: String(studio.events.filter(\.active).count))
                        LabeledContent("Awaiting host review", value: String(studio.events.reduce(0) { $0 + $1.pendingReview }))
                        LabeledContent("Verified paid selections", value: String(studio.orders.filter { $0.payment == "paid" }.count))
                        LabeledContent("Queued booth prints", value: String(studio.jobs.filter { $0.status == "queued" }.count))
                        Text("Counts reflect the records loaded from your production studio.").font(.footnote)
                    }
                    Section("Workspace") {
                        NavigationLink("Events and galleries") { OwnerStudioView(auth: auth, page: .events) }.buttonStyle(CustomerSecondaryButtonStyle())
                        NavigationLink("Orders and selections") { OwnerStudioView(auth: auth, page: .orders) }.buttonStyle(CustomerSecondaryButtonStyle())
                        NavigationLink("Print room") { OwnerStudioView(auth: auth, page: .printing) }.buttonStyle(CustomerSecondaryButtonStyle())
                    }
                }
                if page == .events || page == .overview {
                    Section("Event collections") {
                        if studio.events.isEmpty { Text("Create your first event from the owner booth.") }
                        if page == .events && !studio.events.isEmpty && visibleEvents(studio).isEmpty { Text("No events match your search or access filter.") }
                        ForEach(visibleEvents(studio)) { event in
                            NavigationLink { OwnerEventDetailView(auth: auth, event: event) } label: {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(event.name).font(.headline)
                                    if let date = event.date { Text(date.formatted(date: .abbreviated, time: .omitted)).font(.subheadline) }
                                    OwnerStatusBadge(text: event.active ? "Guest access open" : "Guest access paused")
                                    Label("\(event.photoCount) photos · \(event.pendingReview) awaiting review", systemImage: "photo.on.rectangle").font(.footnote)
                                }.padding(.vertical, 10)
                            }.buttonStyle(CustomerSecondaryButtonStyle())
                        }
                    }
                }
                if page == .orders {
                    Section("Orders and selections") {
                        Text("A saved checkout is not a paid order. Payment changes only after a verified Shopify notification.").font(.footnote)
                        if studio.orders.isEmpty { Text("No selections have reached checkout yet.") }
                        if !studio.orders.isEmpty && visibleOrders(studio).isEmpty { Text("No selections match your search or payment filter.") }
                        ForEach(visibleOrders(studio)) { order in
                            NavigationLink {
                                OwnerOrderDetailView(auth: auth, order: order)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(order.title).font(.headline)
                                    Text("\(order.count) magnets · \(Double(order.cents) / 100, format: .currency(code: "USD"))")
                                    HStack { OwnerStatusBadge(text: label(order.payment)); OwnerStatusBadge(text: label(order.preparation ?? "submitted")) }
                                    if let date = CustomerDates.parse(order.createdAt) { Text(date.formatted(date: .abbreviated, time: .shortened)).font(.footnote) }
                                }.padding(.vertical, 4)
                            }.buttonStyle(CustomerSecondaryButtonStyle())
                        }
                    }
                }
                if page == .printing {
                    Section("Print connection") {
                        Text(studio.helperConnected ? "Print helper connected" : "Azure print helper is not connected")
                        Text("The helper must be connected to this production workspace to print queued sheets. You can also print reviewed PDFs from the website dashboard.").font(.footnote)
                    }
                    Section("Booth print queue") {
                        if studio.jobs.isEmpty { Text("No booth prints queued yet.") }
                        if !studio.jobs.isEmpty && visibleJobs(studio).isEmpty { Text("No print jobs match your search or status filter.") }
                        ForEach(visibleJobs(studio)) { job in
                            NavigationLink {
                                OwnerBoothPrintView(auth: auth, jobID: job.id)
                            } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(job.eventName).font(.headline)
                                Text(label(job.status))
                                if let date = CustomerDates.parse(job.createdAt) { Text(date.formatted(date: .abbreviated, time: .shortened)).font(.footnote) }
                                Text("Job \(job.id.prefix(8))").font(.caption)
                            }.padding(.vertical, 4)
                            }.buttonStyle(CustomerSecondaryButtonStyle())
                        }
                    }
                }
            }
            if loading { ProgressView("Refreshing your studio…") }
            if let error { Section { Text(error).foregroundStyle(.red); Button("Try again") { Task { await refresh() } }.buttonStyle(CustomerSecondaryButtonStyle()) } }
        }.foregroundStyle(olive).textCase(nil).scrollContentBackground(.hidden).background(ivory).navigationTitle(page == .events ? "Events" : page == .orders ? "Orders" : page.rawValue).navigationBarTitleDisplayMode(.inline)
            .task { await refresh() }.refreshable { await refresh() }
            .toolbar { Button("Refresh") { Task { await refresh() } }.disabled(loading) }
            .onChange(of: auth.accountID) { _, _ in clearStudio() }
            .onChange(of: auth.ownerVerified) { _, verified in if !verified { clearStudio() } }
            .sheet(item: $editing) { event in OwnerEventSettingsView(auth: auth, event: event) { Task { await refresh() } } }
    }
    private var searchPrompt: String {
        switch page {
        case .events: "Event name or reference"
        case .orders: "Order name or selection reference"
        case .printing: "Event name or print reference"
        case .overview: "Search your studio"
        }
    }
    private func matches(_ values: String...) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || values.contains { $0.localizedStandardContains(term) }
    }
    private func visibleEvents(_ studio: OwnerStudioReply) -> [StudioEvent] {
        studio.events.filter { page == .overview || (matches($0.name, $0.id) && (eventFilter == "all" || $0.active == (eventFilter == "open"))) }
    }
    private func visibleOrders(_ studio: OwnerStudioReply) -> [StudioOrder] {
        studio.orders.filter { matches($0.orderName ?? "", $0.id) && (paymentFilter == "all" || $0.payment == paymentFilter) }
    }
    private func visibleJobs(_ studio: OwnerStudioReply) -> [StudioPrintJob] {
        studio.jobs.filter { matches($0.eventName, $0.id) && (printFilter == "all" || $0.status == printFilter) }
    }
    private func clearStudio() {
        studio = nil; editing = nil; error = nil; query = ""
        eventFilter = "all"; paymentFilter = "all"; printFilter = "all"
    }
    private func label(_ value: String) -> String { value.replacingOccurrences(of: "_", with: " ").capitalized }
    private func refresh() async {
        guard !loading, auth.ownerVerified else { return }
        let account = auth.accountID
        loading = true; error = nil
        defer { loading = false }
        do {
            let reply = try JSONDecoder().decode(OwnerStudioReply.self, from: await auth.authenticatedRequest(path: "owner/studio"))
            guard account == auth.accountID, auth.ownerVerified else { studio = nil; return }
            studio = reply
            if !reply.orders.contains(where: { $0.payment == paymentFilter }) { paymentFilter = "all" }
            if !reply.jobs.contains(where: { $0.status == printFilter }) { printFilter = "all" }
        } catch {
            guard account == auth.accountID, auth.ownerVerified, !Task.isCancelled else { return }
            studio = nil; self.error = error.localizedDescription
        }
    }
}

@MainActor struct OwnerEventSettingsView: View {
    @ObservedObject var auth: AzureSignInModel
    let event: StudioEvent
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var active: Bool
    @State private var working = false
    @State private var error: String?
    init(auth: AzureSignInModel, event: StudioEvent, saved: @escaping () -> Void) {
        self.auth = auth; self.event = event; self.saved = saved
        _name = State(initialValue: event.name); _active = State(initialValue: event.active)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Event") { TextField("Event name", text: $name); Toggle("Guest access open", isOn: $active) }
                Section("Photo designs") {NavigationLink {OwnerPhotoBordersView(auth:auth,eventID:event.id)} label:{Label("Themes & custom borders",systemImage:"photo.artframe")}}
                Section {
                    Text("Pausing closes guest uploads and revokes booth capture links. Existing photos stay saved. Reconnect the event from the booth when you reopen it.").font(.footnote)
                    Button("Save changes") { Task { await save() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(working || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if working { ProgressView() }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }.foregroundStyle(olive).scrollContentBackground(.hidden).background(ivory).navigationTitle("Event settings")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) } }
        }.interactiveDismissDisabled(working)
    }
    private func save() async {
        working = true; error = nil; defer { working = false }
        do {
            let body = try JSONSerialization.data(withJSONObject: ["name": name, "active": active])
            _ = try await auth.authenticatedRequest(path: "owner/events/" + event.id + "/settings", method: "POST", data: body, headers: ["Content-Type": "application/json"])
            saved(); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct OwnerEventPhotosReply: Decodable { let photos: [OwnerEventPhoto] }
private struct OwnerEventPhoto: Decodable, Identifiable { let id: String; let createdAt: String;let crop:EventPhotoCrop? }
@MainActor struct OwnerEventPhotosView: View {
    @ObservedObject var auth: AzureSignInModel
    let eventID: String
    let eventName: String
    @State private var photos: [OwnerEventPhoto] = []
    @State private var loading = false
    @State private var error: String?
    var body: some View {
        List {
            Section("Event photos") {
                Text("Booth photos and approved guest uploads appear here. Review waiting photos in Guest sharing and moderation.").font(.footnote)
                if photos.isEmpty && !loading && error == nil { Text("No approved photos yet.") }
                ForEach(photos) { photo in
                    OwnerEventPhotoRow(auth: auth, eventID: eventID, photo: photo)
                }
            }
            if loading { ProgressView("Loading photos…") }
            if let error { Text(error).foregroundStyle(.red); Button("Try again") { Task { await load() } }.buttonStyle(CustomerSecondaryButtonStyle()) }
        }.foregroundStyle(olive).scrollContentBackground(.hidden).background(ivory).navigationTitle(eventName)
            .task { await load() }.refreshable { await load() }
            .onChange(of: auth.accountID) { _, _ in photos = [] }
    }
    private func load() async {
        guard !loading, auth.ownerVerified else { return }
        let account = auth.accountID
        loading = true; error = nil; defer { loading = false }
        do {
            let reply = try JSONDecoder().decode(OwnerEventPhotosReply.self, from: await auth.authenticatedRequest(path: "owner/events/" + eventID + "/photos"))
            guard account == auth.accountID, auth.ownerVerified else { photos = []; return }
            photos = reply.photos
        } catch { photos = []; self.error = error.localizedDescription }
    }
}
@MainActor private struct OwnerEventPhotoRow: View {
    @ObservedObject var auth: AzureSignInModel
    let eventID: String
    let photo: OwnerEventPhoto
    @State private var image: UIImage?
    @State private var error: String?
    @State private var crop:EventPhotoCrop?
    @State private var cropping=false
    @State private var opening=false
    @State private var cropRequest=UUID()
    @State private var message:String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let image {
                Button {Task{await openCrop()}} label:{VStack{BoothDesignPreview(image:image,design:previewDesign,guides:false).frame(maxHeight:280);Label("Crop & border",systemImage:"crop")}}
                    .buttonStyle(CustomerSecondaryButtonStyle()).disabled(opening)
            }
            else if let error { Text(error).font(.footnote); Button("Retry preview") { Task { await load() } }.buttonStyle(CustomerSecondaryButtonStyle()) }
            else { ProgressView("Loading preview…") }
            if let date = CustomerDates.parse(photo.createdAt) { Text(date.formatted(date: .abbreviated, time: .shortened)).font(.footnote) }
            if opening{ProgressView("Loading crop…")}
            if let message{Text(message).font(.footnote)}
        }.padding(.vertical, 8).task(id: photo.id) {crop=photo.crop;await load()}
            .onChange(of:photo.crop){_,value in crop=value}
            .onChange(of: auth.accountID) { _, _ in image = nil;cropping=false }
            .onChange(of: auth.ownerVerified){_,value in if !value{image=nil;cropping=false}}
            .sheet(isPresented:$cropping){if let image,let crop{EventPhotoCropEditor(draft:crop.draft(photo.id),explanation:"Updates this photo's magnet crop for waiting, unclaimed sheets and future prints. Originals and started or completed sheets stay unchanged.",load:{image},save:{draft in
                let account=auth.accountID
                var body=try draft.cropPayload();body["expectedRevision"]=crop.revision;body["requestId"]=cropRequest.uuidString.lowercased()
                let reply=try JSONDecoder().decode(EventPhotoCropReply.self,from:await auth.authenticatedRequest(path:cropPath,method:"POST",data:JSONSerialization.data(withJSONObject:body),headers:["Content-Type":"application/json"]))
                guard account==auth.accountID,auth.ownerVerified else{throw CancellationError()};self.crop=reply.crop;message="Crop saved. Updated \(reply.updatedSheets ?? 0) waiting sheet(s)."
            })}}
    }
    private var cropPath:String{"owner/events/"+eventID+"/photos/"+photo.id+"/crop"}
    private var previewDesign:BoothPhotoDesign{var d=BoothPhotoDesign();d.x=crop?.x ?? 50;d.y=crop?.y ?? 50;d.zoom=crop?.zoom ?? 1;d.border=crop?.border;return d}
    private func openCrop()async {
        guard !opening,auth.ownerVerified else{return};opening=true;defer{opening=false};let account=auth.accountID
        do{let value=try JSONDecoder().decode(EventPhotoCropReply.self,from:await auth.authenticatedRequest(path:cropPath));guard account==auth.accountID,auth.ownerVerified else{return};crop=value.crop;cropRequest=UUID();cropping=true;message=nil}
        catch{message="Could not load the crop. Refresh your owner sign-in and try again."}
    }
    private func load() async {
        let account = auth.accountID
        error = nil
        do {
            let data = try await auth.authenticatedRequest(path: "events/" + eventID + "/photos/" + photo.id)
            guard account == auth.accountID, auth.ownerVerified else { image = nil; return }
            guard let decoded = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
            image = decoded
        } catch { image = nil; self.error = "Photo preview is unavailable. Please retry." }
    }
}


struct EventReadinessReply:Decodable {
    struct Device:Decodable,Identifiable {let id:String;let role:String;let names:String;let dateCaption:String;let lastSeen:String}
    struct Count:Decodable {let status:String;let count:Int}
    let checkedAt:String
    let configuration:EventSetupReply
    let devices:[Device]
    let queue:[Count]
    let sessions:[Count]
    let freshSeconds:Int
    func active(_ role:String,at now:Date)->[Device]{devices.filter{$0.role==role && EventConnectionFreshness.recent($0.lastSeen,at:now,seconds:freshSeconds)}}
}
@MainActor enum BoothStationPresence {
    static func ping(auth:AzureSignInModel,eventID:String,role:String,eventKey:String?=nil) async {
        guard auth.accountID != nil,auth.boothEnabled,!eventID.isEmpty else{return}
        let key="handoff-device-"+(auth.accountID?.uuidString ?? "unverified")
        let device=UserDefaults.standard.string(forKey:key) ?? UUID().uuidString.lowercased();UserDefaults.standard.set(device,forKey:key)
        let matching=eventKey != nil && UserDefaults.standard.string(forKey:"boothOverlayEvent")==eventKey
        let body:[String:String]=["deviceId":device,"role":role,"names":matching ? String((UserDefaults.standard.string(forKey:"boothOverlayNames") ?? "").prefix(100)):"","dateCaption":matching ? String((UserDefaults.standard.string(forKey:"boothOverlayDate") ?? "").prefix(60)):""]
        _ = try? await auth.authenticatedRequest(path:"owner/events/"+eventID+"/event-readiness",method:"POST",data:JSONSerialization.data(withJSONObject:body),headers:["Content-Type":"application/json"])
    }
}
@MainActor struct OwnerBoothReadinessView:View {
    @ObservedObject var auth:AzureSignInModel
    let eventID:String
    @Environment(\.scenePhase) private var phase
    @StateObject private var connection=Connectivity()
    @State private var reply:EventReadinessReply?
    @State private var loading=false
    @State private var error:String?
    @State private var now=Date()
    @State private var requiresSharing=UserDefaults.standard.bool(forKey:"boothAutomaticHandoff")
    @State private var requiresPrinting=true
    @State private var artworkChecked=false
    @State private var downloadChecked=false
    @State private var captured=false
    @State private var approved=false
    @State private var printed=false
    #if DEBUG && targetEnvironment(simulator)
    var preview=false
    #endif
    private var visible:Bool {
        #if DEBUG && targetEnvironment(simulator)
        if preview{return true}
        #endif
        return auth.ownerVerified
    }
    private var fingerprint:String {
        guard let reply else{return ""}
        return String(reply.configuration.setup.revision)+reply.configuration.event.id+reply.configuration.setup.names+reply.configuration.setup.dateCaption+String(reply.configuration.print.enabled)+String(reply.configuration.print.helperConnected)+reply.active("camera",at:now).map{$0.id+$0.names+$0.dateCaption}.joined()+reply.active("sharing",at:now).map(\.id).joined()
    }
    var body:some View {
        ScrollView {VStack(alignment:.leading,spacing:20){
            BrandHeading(title:"Ready for the celebration.")
            if visible,let reply {
                let config=reply.configuration
                let camera=reply.active("camera",at:now)
                let sharing=reply.active("sharing",at:now)
                let live=connection.online && error==nil && EventConnectionFreshness.recent(reply.checkedAt,at:now)
                let ready=live && !camera.isEmpty && (!requiresSharing || !sharing.isEmpty) && (!requiresPrinting || config.print.helperConnected && config.print.enabled && printed) && captured && approved && artworkChecked && downloadChecked
                VStack(alignment:.leading,spacing:10){
                    Text(config.event.name).font(.title2.weight(.semibold))
                    Label(ready ? "Event checks complete":"Before guests arrive",systemImage:ready ? "checkmark.seal.fill":"checklist").font(.headline)
                    Text(ready ? "Connections are recent and you confirmed the test session." : "Check the live connections, then complete one real test session.").font(.subheadline)
                }.padding(20).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.65),in:RoundedRectangle(cornerRadius:18))
                readinessRow("Internet & event service",symbol:"network",ready:live,detail:live ? "Authenticated status received. Last checked "+ownerHealthDate(reply.checkedAt) : "Status unavailable or out of date. Reconnect and refresh.")
                readinessRow("Camera iPad",symbol:"camera",ready:live && !camera.isEmpty,detail:deviceDetail(role:"camera",devices:camera,reply:reply)+" Camera permission, focus and photo quality still need a test capture.")
                if requiresSharing{readinessRow("Sharing iPad",symbol:"ipad",ready:live && !sharing.isEmpty,detail:deviceDetail(role:"sharing",devices:sharing,reply:reply)+" Keep its sharing screen open.")}
                if requiresPrinting{readinessRow("Printer helper",symbol:"printer",ready:live && config.print.helperConnected && config.print.enabled,detail:(config.print.helperConnected ? "Helper checked in recently. " : "No recent helper connection. ")+(config.print.enabled ? "Automatic printing is enabled." : "Automatic printing is paused.")+" Paper, ink and physical output require your confirmation.")}
                VStack(alignment:.leading,spacing:10){
                    Text("Waiting work").font(.headline)
                    Text(reply.queue.isEmpty ? "No print jobs for this event." : reply.queue.map{"\($0.count) \($0.status)"}.joined(separator:" · "))
                    Text(reply.sessions.isEmpty ? "No guest sessions waiting for review." : "Guest sessions: "+reply.sessions.map{"\($0.count) \($0.status)"}.joined(separator:" · ")).font(.subheadline)
                }.padding(18).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.5),in:RoundedRectangle(cornerRadius:18))
                branding(config,camera:camera.first)
                VStack(alignment:.leading,spacing:16){
                    Label("Run one test session",systemImage:"checklist").font(.headline)
                    Text("Use the normal booth flow: take a photo, approve it on the sharing iPad, then inspect the print. This screen never sends photos or starts printing by itself.").font(.subheadline)
                    Toggle("Using a separate sharing iPad",isOn:$requiresSharing)
                    Toggle("Printing magnets at this event",isOn:$requiresPrinting)
                    Toggle("1. I checked the camera photo and lighting",isOn:$captured)
                    Toggle("2. I approved the correct photo",isOn:$approved).disabled(!captured)
                    Toggle("3. I checked the names, date and artwork",isOn:$artworkChecked).disabled(!approved)
                    Toggle("4. I scanned the QR and downloaded the right photo",isOn:$downloadChecked).disabled(!approved)
                    if requiresPrinting{Toggle("5. I inspected the physical magnet print",isOn:$printed).disabled(!captured || !approved)}
                    Button("Reset test checklist",systemImage:"arrow.counterclockwise"){resetChecks()}.buttonStyle(CustomerSecondaryButtonStyle())
                    Text("Your confirmations apply to this visit. Recheck after changing the event, station connection, design or print settings.").font(.footnote)
                }.padding(20).background(.white.opacity(0.65),in:RoundedRectangle(cornerRadius:18))
            } else if !visible {Text("Verify your owner account to check this event.")}
            if loading {ProgressView("Checking event…")}
            if let error {Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(.red)}
            Button("Refresh checks",systemImage:"arrow.clockwise"){Task{await refresh()}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading || !visible)
            Text("Device check-ins run every 15 seconds while each station is active. Check-ins older than 45 seconds are marked disconnected. A check-in confirms the app connection, not camera or printer hardware.").font(.footnote)
        }.frame(maxWidth:700).padding(24).frame(maxWidth:.infinity)}
        .foregroundStyle(olive).background(ivory).navigationTitle("Event readiness").navigationBarTitleDisplayMode(.inline)
        .onChange(of:fingerprint){old,new in if !old.isEmpty && old != new{resetChecks()}}
        .onChange(of:requiresSharing){_,_ in resetChecks()}
        .onChange(of:requiresPrinting){_,_ in resetChecks()}
        .onChange(of:connection.online){_,online in if !online{resetChecks()}}
        .onChange(of:captured){_,value in if !value{approved=false;printed=false}}
        .onChange(of:approved){_,value in if !value{printed=false;artworkChecked=false;downloadChecked=false}}
        .onChange(of:auth.accountID){_,_ in reply=nil;resetChecks()}
        .onChange(of:auth.ownerVerified){_,value in if !value{reply=nil;resetChecks()}}
        .task(id:phase){
            #if DEBUG && targetEnvironment(simulator)
            if preview {reply=Self.sample;now=Date();return}
            #endif
            guard phase == .active else{return}
            while !Task.isCancelled {now=Date();await refresh();do{try await Task.sleep(for:.seconds(15))}catch{return}}
        }
    }
    private func resetChecks(){captured=false;approved=false;printed=false;artworkChecked=false;downloadChecked=false}
    private func readinessRow(_ title:String,symbol:String,ready:Bool,detail:String)->some View {
        HStack(alignment:.top,spacing:14){Image(systemName:symbol).font(.title2).frame(width:30);VStack(alignment:.leading,spacing:6){Text(title).font(.headline);Label(ready ? "Connected":"Needs attention",systemImage:ready ? "checkmark.circle.fill":"exclamationmark.circle").font(.subheadline.weight(.semibold));Text(detail).font(.footnote)}}.padding(18).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.55),in:RoundedRectangle(cornerRadius:18))
    }
    private func deviceDetail(role:String,devices:[EventReadinessReply.Device],reply:EventReadinessReply)->String {
        if let device=devices.first{return "\(devices.count) active · last seen "+ownerHealthDate(device.lastSeen)+"."}
        if let last=reply.devices.first(where:{$0.role==role}){return "No recent check-in. Last seen "+ownerHealthDate(last.lastSeen)+"."}
        return role=="camera" ? "Open the booth for this event on the camera iPad." : "Start automatic sharing station for this event on the second iPad."
    }
    private func branding(_ config:EventSetupReply,camera:EventReadinessReply.Device?)->some View {
        VStack(alignment:.leading,spacing:12){
            Label("Wedding branding",systemImage:"heart").font(.headline)
            Text(camera?.names.isEmpty==false ? camera!.names : config.setup.names.isEmpty ? config.event.name : config.setup.names).font(.title2)
            Text(camera?.dateCaption.isEmpty==false ? camera!.dateCaption : config.setup.dateCaption)
            if let image=UIImage(systemName:"person.2.fill") {
                BoothDesignPreview(image:image,design:BoothPhotoDesign(style:config.setup.settings.overlayStyle,names:config.setup.names,date:config.setup.dateCaption),guides:false).frame(height:180).frame(maxWidth:.infinity)
            }
            Text("Saved overlay: "+config.setup.settings.overlayStyle.label+" · "+config.print.profile).font(.subheadline)
            Text("Sample preview of the saved event design. Custom artwork and any unsaved changes on the camera iPad must be checked on the actual test photo.").font(.footnote)
        }.padding(20).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.5),in:RoundedRectangle(cornerRadius:18))
    }
    private func refresh() async {
        guard !loading,auth.ownerVerified else{return};let account=auth.accountID;loading=true;defer{loading=false}
        do {let value=try JSONDecoder().decode(EventReadinessReply.self,from:await auth.authenticatedRequest(path:"owner/events/"+eventID+"/event-readiness"));guard account==auth.accountID,auth.ownerVerified,!Task.isCancelled else{return};reply=value;error=nil;now=Date()}
        catch {guard account==auth.accountID,auth.ownerVerified,!Task.isCancelled else{return};self.error="Could not refresh event status. Check your connection and owner sign-in.";resetChecks()}
    }
}
#if DEBUG && targetEnvironment(simulator)
extension OwnerBoothReadinessView {
    static var sample:EventReadinessReply {
        let data:[String:Any]=["checkedAt":ISO8601DateFormatter().string(from:Date()),"freshSeconds":45,"configuration":["event":["id":"preview","name":"Alex & Jordan","eventDate":"2027-07-24"],"setup":["revision":1,"names":"Alex & Jordan","dateCaption":"July 24, 2027","settings":["version":1,"overlayStyle":"classic","welcomeHeading":"A moment to keep.","welcomeEnabled":true,"countdownSeconds":5,"frontCamera":true,"threePhotoSession":false,"gifEnabled":false,"printProfile":"letter-six","partialSeconds":120]],"print":["enabled":true,"profile":"letter-six","partialSeconds":120,"helperConnected":true,"cutInches":3.25,"edgeTextEnabled":true]],"devices":[["id":"sample-camera","role":"camera","names":"Alex & Jordan","dateCaption":"July 24, 2027","lastSeen":ISO8601DateFormatter().string(from:Date())],["id":"sample-sharing","role":"sharing","names":"","dateCaption":"","lastSeen":ISO8601DateFormatter().string(from:Date())]],"queue":[],"sessions":[]]
        return try! JSONDecoder().decode(EventReadinessReply.self,from:JSONSerialization.data(withJSONObject:data))
    }
}
struct EventReadinessPreview:View {
    @StateObject private var auth=AzureSignInModel()
    @StateObject private var fonts=BrandFontStore()
    var body:some View {NavigationStack{OwnerBoothReadinessView(auth:auth,eventID:"preview",preview:true)}.environmentObject(fonts).buttonStyle(CustomerSecondaryButtonStyle())}
}
#endif

private struct OwnerDeliveryReply: Decodable {
    struct Record: Decodable, Identifiable {
        struct Event: Decodable { let type: String; let at: String }
        let id: String; let recipient: String?; let orderName: String?; let status: String
        let attemptedAt: String?; let expiresAt: String; let resendAllowed: Bool; let resendReason: String; let events: [Event]
    }
    let records: [Record]; let next: Int?; let scope: String
}
private func ownerHealthDate(_ value: String) -> String {
    CustomerDates.parse(value)?.formatted(date: .abbreviated, time: .shortened) ?? value
}
@MainActor struct OwnerEmailDeliveryView: View {
    @ObservedObject var auth: AzureSignInModel
    @State private var reply: OwnerDeliveryReply?
    @State private var page = 0
    @State private var loading = false
    @State private var error: String?
    @State private var notice: String?
    @State private var selected: OwnerDeliveryReply.Record?
    var body: some View {
        List {
            Section { Text("Delivered means the recipient’s mail server accepted the email. It may still be in junk.") }
            if auth.ownerVerified, let reply {
                Section { Text(reply.scope).font(.footnote) }
                ForEach(reply.records) { item in
                    Section(item.orderName ?? "Order upload") {
                        Text(item.status.replacingOccurrences(of: "_", with: " ").capitalized).font(.headline)
                        Text(item.recipient ?? "No email address")
                        Text("Attempt: " + (item.attemptedAt.map(ownerHealthDate) ?? "Not yet attempted")).font(.footnote)
                        Text("Link expires: " + ownerHealthDate(item.expiresAt)).font(.footnote)
                        ForEach(Array(item.events.enumerated()), id: \.offset) { _, event in
                            Text(event.type.replacingOccurrences(of: "email.", with: "") + " · " + ownerHealthDate(event.at)).font(.footnote)
                        }
                        if !item.resendReason.isEmpty { Text(item.resendReason).font(.footnote) }
                        if item.resendAllowed { Button("Resend upload email") { selected = item }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading) }
                    }
                }
                if reply.records.isEmpty { Text("No order-upload emails recorded yet.") }
                Section {
                    Button("Previous page") { Task { await refresh(max(0, page - 50)) } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading || page == 0)
                    Button("Next page") { if let next = reply.next { Task { await refresh(next) } } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading || reply.next == nil)
                }
            }
            if loading { ProgressView("Checking delivery…") }
            if let notice { Text(notice) }
            if let error { Text(error).foregroundStyle(.red) }
        }.foregroundStyle(olive).textCase(nil).scrollContentBackground(.hidden).background(ivory).navigationTitle("Email delivery")
            .task { await refresh(0) }.refreshable { await refresh(page) }
            .toolbar { Button("Refresh") { Task { await refresh(page) } }.disabled(loading) }
            .alert("Resend private upload link?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
                Button("Send again") { if let record = selected { selected = nil; Task { await resend(record) } } }
                Button("Cancel", role: .cancel) { selected = nil }
            } message: { Text("Send this link again to " + (selected?.recipient ?? "the recipient") + "?") }
            .onChange(of: auth.accountID) { _, _ in clear() }
            .onChange(of: auth.ownerVerified) { _, verified in if !verified { clear() } }
    }
    private func clear() { reply = nil; selected = nil; error = nil; notice = nil; page = 0 }
    private func refresh(_ offset: Int) async {
        guard !loading, auth.ownerVerified else { return }
        let account = auth.accountID
        loading = true; error = nil
        defer { loading = false }
        do {
            let value = try JSONDecoder().decode(OwnerDeliveryReply.self, from: await auth.authenticatedRequest(path: "owner/email-delivery?page=" + String(offset)))
            guard account == auth.accountID, auth.ownerVerified, !Task.isCancelled else { return }
            reply = value; page = offset
        } catch {
            guard account == auth.accountID, auth.ownerVerified, !Task.isCancelled else { return }
            reply = nil; self.error = error.localizedDescription
        }
    }
    private func resend(_ record: OwnerDeliveryReply.Record) async {
        guard !loading, auth.ownerVerified else { return }
        let account = auth.accountID
        loading = true; error = nil; notice = nil
        do {
            _ = try await auth.authenticatedRequest(path: "owner/email-delivery", method: "POST", data: JSONSerialization.data(withJSONObject: ["id": record.id, "confirm": true]), headers: ["Content-Type": "application/json"])
            guard account == auth.accountID, auth.ownerVerified else { loading = false; return }
            notice = "Email queued. Refresh to follow delivery."
        } catch {
            if account == auth.accountID, auth.ownerVerified { self.error = error.localizedDescription }
        }
        loading = false
        if error == nil { await refresh(page) }
    }
}


struct BoothPrintControlIntent: Codable, Equatable {
    let requestId: UUID
    let action: String
    let quantity: Int?
    let checked: Bool
    let reason: String?
    let profile: String?
    static func make(action: String, quantity: Int = 1, checked: Bool = false, reason: String = "guest_request", profile: String = "letter-six") throws -> Self {
        guard ["copies", "reprint", "retry", "cancel", "confirm"].contains(action),
              !(action == "copies" || action == "reprint") || (1...6).contains(quantity),
              ["photo-4x6-single", "letter-four", "letter-six", "ds820-8x12"].contains(profile),
              quantity <= (profile == "photo-4x6-single" ? 1 : profile == "letter-four" ? 4 : 6),
              !(action == "reprint" || action == "confirm") || checked,
              action != "reprint" || ["guest_request", "damaged_print", "test_print"].contains(reason)
        else { throw CustomerError(message: "Review the print and choose between one and six copies.") }
        return Self(requestId: UUID(), action: action, quantity: ["copies", "reprint"].contains(action) ? quantity : nil, checked: checked, reason: action == "reprint" ? reason : nil, profile: ["copies", "reprint"].contains(action) ? profile : nil)
    }
}
struct BoothPrintIntentStore {
    let url: URL
    init(account: String, job: String, root: URL? = nil) {
        let key = SHA256.hash(data: Data((account + ":" + job).utf8)).map { String(format: "%02x", $0) }.joined()
        url = (root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]).appendingPathComponent("OwnerPrintRequests", isDirectory: true).appendingPathComponent(key + ".json")
    }
    func load() throws -> BoothPrintControlIntent? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(BoothPrintControlIntent.self, from: Data(contentsOf: url))
    }
    func save(_ intent: BoothPrintControlIntent) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var directory = url.deletingLastPathComponent(); var values = URLResourceValues(); values.isExcludedFromBackup = true; try directory.setResourceValues(values)
        try JSONEncoder().encode(intent).write(to: url, options: [.atomic, .completeFileProtection])
    }
    func clear() throws { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) } }
}
private struct BoothPrintControlReply: Decodable {
    struct Job: Decodable {
        struct Snapshot: Decodable { let count: Int?; let profile: String? }
        let id: String; let eventId: String; let photoId: String; let status: String
        let eventName: String; let attemptId: String?; let spoolerJob: String?
        let snapshot: Snapshot?
    }
    let job: Job
    let supported: Bool
}
@MainActor private struct OwnerBoothPrintView: View {
    @ObservedObject var auth: AzureSignInModel
    let jobID: String
    @State private var reply: BoothPrintControlReply?
    @State private var image: UIImage?
    @State private var copies = 1
    @State private var paper = "letter-six"
    @State private var reason = "guest_request"
    @State private var checked = false
    @State private var loading = false
    @State private var error: String?
    @State private var notice: String?
    @State private var intent: BoothPrintControlIntent?
    @State private var confirmation: String?
    private var canChangeCopies: Bool { reply?.supported == true && reply?.job.status == "queued" && reply?.job.attemptId == nil }
    var body: some View {
        Form {
            if auth.ownerVerified, let reply {
                Section(reply.job.eventName) {
                    if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 280).accessibilityLabel("Photo for this print job") }
                    LabeledContent("Status", value: reply.job.status.replacingOccurrences(of: "_", with: " ").capitalized)
                    LabeledContent("Current copies", value: String(reply.job.snapshot?.count ?? 1))
                    if let reference = reply.job.spoolerJob { LabeledContent("Printer reference", value: reference) }
                }
                if !reply.supported {
                    Section { Text("Order sheets and automatic batches use their own print controls. This screen manages individual booth photos.") }
                } else {
                    if canChangeCopies || reply.job.status == "printed" {
                        Section(reply.job.status == "printed" ? "Reprint this photo" : "Copies for this photo") {
                            Picker("Paper layout", selection: $paper) {
                                Text("Letter · six magnets").tag("letter-six")
                                Text("Letter · four magnets").tag("letter-four")
                                Text("DS820 · 8 × 12").tag("ds820-8x12")
                                Text("4 × 6 · single magnet").tag("photo-4x6-single")
                            }.onChange(of: paper) { _, value in copies = min(copies, value == "photo-4x6-single" ? 1 : value == "letter-four" ? 4 : 6) }
                            Stepper("\(copies) \(copies == 1 ? "copy" : "copies")", value: $copies, in: 1...(paper == "photo-4x6-single" ? 1 : paper == "letter-four" ? 4 : 6))
                            if reply.job.status == "printed" {
                                Picker("Reason", selection: $reason) {
                                    Text("Guest requested more").tag("guest_request")
                                    Text("Damaged print").tag("damaged_print")
                                    Text("Test print").tag("test_print")
                                }
                                Toggle("I checked the completed print and want additional copies", isOn: $checked)
                                Button("Queue reviewed reprint") { confirmation = "reprint" }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!checked)
                            } else {
                                Button("Update queued copies") { confirmation = "copies" }.buttonStyle(CustomerSecondaryButtonStyle())
                                Text("Copy count can change only before a printer starts this job.").font(.footnote)
                            }
                        }.disabled(loading || intent != nil)
                    }
                    Section("Print review") {
                        if reply.job.status == "failed" && reply.job.attemptId == nil {
                            Button("Retry failed job") { confirmation = "retry" }.buttonStyle(CustomerSecondaryButtonStyle())
                        }
                        if ["queued", "failed"].contains(reply.job.status) && reply.job.attemptId == nil {
                            Button("Cancel queued job", role: .destructive) { confirmation = "cancel" }.buttonStyle(CustomerSecondaryButtonStyle())
                        }
                        if ["printing", "uncertain", "awaiting_confirmation"].contains(reply.job.status) {
                            Toggle("I checked the physical print and all copies are complete", isOn: $checked)
                            Button("Confirm physical print complete") { confirmation = "confirm" }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!checked)
                            Text("An uncertain print is never retried automatically. Check the printer and its queue before confirming completion.").font(.footnote)
                        }
                        Text("Queued means saved for printing. It does not confirm a physical print. Reprints require your owner access and are recorded separately in the request history.").font(.footnote)
                    }.disabled(loading || intent != nil)
                }
            }
            if loading { ProgressView("Updating print room…") }
            if let notice { Text(notice) }
            if let error { Text(error).foregroundStyle(.red) }
            if intent != nil { Button("Retry the same request") { Task { await sendIntent() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading); Text("The saved request is reused so a lost response cannot queue extra copies.").font(.footnote) }
        }.foregroundStyle(olive).scrollContentBackground(.hidden).background(ivory).navigationTitle("Booth print")
            .task { await load() }.refreshable { await load() }
            .toolbar { Button("Refresh") { Task { await load() } }.disabled(loading) }
            .alert("Confirm print change", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })) {
                Button("Confirm") { if let action = confirmation { confirmation = nil; Task { await prepare(action) } } }
                Button("Keep current job", role: .cancel) { confirmation = nil }
            } message: { Text(confirmation == "reprint" ? "Queue \(copies) additional copies of this photo?" : confirmation == "copies" ? "Set this queued job to \(copies) copies?" : confirmation == "confirm" ? "Mark this job complete based on your physical print check?" : confirmation == "retry" ? "Retry this failed job?" : "Cancel this queued job?") }
            .onChange(of: auth.accountID) { _, _ in clear() }
            .onChange(of: auth.ownerVerified) { _, value in if !value { clear() } }
    }
    private func clear() { reply = nil; image = nil; intent = nil; confirmation = nil; checked = false; error = nil; notice = nil }
    private func load() async {
        guard !loading, auth.ownerVerified else { return }
        guard let account = auth.accountID else { return }; loading = true; error = nil
        defer { loading = false }
        do {
            if intent == nil { intent = try BoothPrintIntentStore(account: account.uuidString, job: jobID).load() }
            let value = try JSONDecoder().decode(BoothPrintControlReply.self, from: await auth.authenticatedRequest(path: "owner/booth-print-controls/" + jobID))
            guard account == auth.accountID, auth.ownerVerified else { return }
            reply = value; paper = value.job.snapshot?.profile ?? "letter-six"; copies = min(paper == "photo-4x6-single" ? 1 : paper == "letter-four" ? 4 : 6, max(1, value.job.snapshot?.count ?? 1)); checked = false
            if image == nil {
                let data = try await auth.authenticatedRequest(path: "events/" + value.job.eventId + "/photos/" + value.job.photoId)
                guard account == auth.accountID, auth.ownerVerified else { return }
                image = UIImage(data: data)
            }
        } catch { if account == auth.accountID, auth.ownerVerified { self.error = error.localizedDescription } }
    }
    private func prepare(_ action: String) async {
        guard !loading, intent == nil, auth.ownerVerified, let account = auth.accountID else { return }
        do { let value = try BoothPrintControlIntent.make(action: action, quantity: copies, checked: checked, reason: reason, profile: paper); try BoothPrintIntentStore(account: account.uuidString, job: jobID).save(value); intent = value; await sendIntent() }
        catch { self.error = error.localizedDescription }
    }
    private func sendIntent() async {
        guard !loading, auth.ownerVerified, let intent else { return }
        guard let account = auth.accountID else { return }; loading = true; error = nil; notice = nil
        do {
            let encoder = JSONEncoder(); var object = try JSONSerialization.jsonObject(with: encoder.encode(intent)) as! [String: Any]
            object["requestId"] = intent.requestId.uuidString.lowercased()
            _ = try await auth.authenticatedRequest(path: "owner/booth-print-controls/" + jobID, method: "POST", data: JSONSerialization.data(withJSONObject: object), headers: ["Content-Type": "application/json"])
            guard account == auth.accountID, auth.ownerVerified else { loading = false; return }
            try BoothPrintIntentStore(account: account.uuidString, job: jobID).clear()
            self.intent = nil; checked = false; notice = "Print change saved. Refreshing the job status."
        } catch {
            if account == auth.accountID, auth.ownerVerified {
                self.error = error.localizedDescription
                if let failure = error as? AzurePhotoFailure, [400, 403, 409].contains(failure.status ?? 0) {
                    do { try BoothPrintIntentStore(account: account.uuidString, job: jobID).clear(); self.intent = nil; notice = failure.localizedDescription }
                    catch { self.error = "Could not clear the rejected request. Please retry." }
                }
            }
        }
        loading = false
        if self.intent == nil { await load() }
    }
}

// MARK: Event operations
struct EventOperationsReply: Decodable {
    struct Event: Decodable { let id:String; let name:String; let active:Bool }
    struct Total: Decodable { let status:String;let jobs:Int;let magnets:Int;let unknownCounts:Int }
    struct Job: Decodable,Identifiable {let id:String;let status:String;let automatic:Bool;let orderId:String?;let attemptId:String?;let spoolerJob:String?;let createdAt:String;let magnets:Int?;let canRetry:Bool}
    struct Email: Decodable,Identifiable {let id:String;let photoId:String;let status:String;let createdAt:String;let expiresAt:String;let recipientHint:String;let superseded:Bool;let canRetry:Bool}
    let checkedAt:String;let event:Event;let photos:Int;let printTotals:[Total];let waitingMagnets:Int;let moderationPending:Int;let incompleteUploads:Int;let sessions:[EventReadinessReply.Count];let recoveryJobs:[Job];let hasMoreJobs:Bool;let recoveryEmails:[Email];let emailTotals:[EventReadinessReply.Count];let emailHistoryLimited:Bool
    var openSheets:Int {printTotals.filter{!["printed","cancelled"].contains($0.status)}.reduce(0){$0+$1.jobs}}
    var queuedMagnets:Int {waitingMagnets+printTotals.filter{$0.status=="queued"}.reduce(0){$0+$1.magnets}}
    var completedMagnets:Int {printTotals.filter{$0.status=="printed"}.reduce(0){$0+$1.magnets}}
    var cancelledSheets:Int {printTotals.filter{$0.status=="cancelled"}.reduce(0){$0+$1.jobs}}
    var unknownCounts:Int {printTotals.filter{$0.status != "cancelled"}.reduce(0){$0+$1.unknownCounts}}
    var reviewSessions:Int {sessions.reduce(0){$0+$1.count}}
    var emailNeedsAttention:Int {emailTotals.filter{!["accepted","claimed","pending","reserved","cancelled"].contains($0.status)}.reduce(0){$0+$1.count}}
    var pendingEmails:Int {emailTotals.filter{["pending","reserved"].contains($0.status)}.reduce(0){$0+$1.count}}
    var hasOutstandingWork:Bool {openSheets>0 || waitingMagnets>0 || moderationPending>0 || incompleteUploads>0 || reviewSessions>0 || emailNeedsAttention>0 || pendingEmails>0 || unknownCounts>0}
    func isFresh(at now:Date)->Bool {guard let checked=CustomerDates.parse(checkedAt) else{return false};let age=now.timeIntervalSince(checked);return age>=0 && age<45}
    func summary(at now:Date)->String {
        "Atelier Elunora — Event wrap-up\n\(event.name)\nStatus checked: \(checkedAt)\nSummary saved: \(now.ISO8601Format())\nApproved photos: \(photos)\nMagnets marked printed: \(completedMagnets)\nQueued/waiting magnets: \(queuedMagnets)\nOpen print sheets: \(openSheets)\nCancelled sheets (excluded from active work): \(cancelledSheets)\nGuest sessions waiting: \(reviewSessions)\nGuest uploads unfinished: \(incompleteUploads)\nPhotos awaiting moderation: \(moderationPending)\nPhoto invitations waiting/sending: \(pendingEmails)\nPhoto invitations needing review: \(emailNeedsAttention)\nUnknown print counts: \(unknownCounts)\nEmail history limited: \(emailHistoryLimited ? "yes":"no")\nDevice queues checked separately. Physical output checked by owner.\n"
    }
}
struct EventEmailRetryIntent:Codable,Equatable {let id:String;let requestId:UUID;let action:String;let confirm:Bool;let guestRequested:Bool;init(id:String){self.id=id;requestId=UUID();action="resend-email";confirm=true;guestRequested=true}}
struct EventOperationsStore {
    let directory:URL
    init(account:String,event:String,root:URL?=nil){let key=SHA256.hash(data:Data((account+":"+event).utf8)).map{String(format:"%02x",$0)}.joined();directory=(root ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]).appendingPathComponent("EventOperations/"+key)}
    private var retryURL:URL{directory.appendingPathComponent("email-retry.json")}
    private func prepare()throws{try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true);var url=directory;var flags=URLResourceValues();flags.isExcludedFromBackup=true;try url.setResourceValues(flags)}
    func readRetry()throws->EventEmailRetryIntent?{guard FileManager.default.fileExists(atPath:retryURL.path) else{return nil};let i=try JSONDecoder().decode(EventEmailRetryIntent.self,from:Data(contentsOf:retryURL));guard UUID(uuidString:i.id) != nil,i.action=="resend-email",i.confirm,i.guestRequested else{throw StationFailure(message:"Saved email request needs owner review.")};return i}
    func saveRetry(_ i:EventEmailRetryIntent)throws{try prepare();try JSONEncoder().encode(i).write(to:retryURL,options:[.atomic,.completeFileProtection])}
    func clearRetry()throws{if FileManager.default.fileExists(atPath:retryURL.path){try FileManager.default.removeItem(at:retryURL)}}
    func saveSummary(_ text:String)throws{try prepare();try Data(text.utf8).write(to:directory.appendingPathComponent("last-wrap-up.txt"),options:[.atomic,.completeFileProtection])}
}
@MainActor final class EventControlModel:ObservableObject {
    @Published var operations:EventOperationsReply?
    @Published var readiness:EventReadinessReply?
    @Published var error:String?
    @Published var notice:String?
    @Published var busy=false
    @Published var pendingEmail:EventEmailRetryIntent?
    private let auth:AzureSignInModel;let eventID:String;private var generation=UUID()
    init(auth:AzureSignInModel,eventID:String){self.auth=auth;self.eventID=eventID}
    func clear(){generation=UUID();operations=nil;readiness=nil;pendingEmail=nil;error=nil;notice=nil}
    private var store:EventOperationsStore?{auth.accountID.map{EventOperationsStore(account:$0.uuidString,event:eventID)}}
    func refresh()async {
        guard !busy,auth.ownerVerified else{return};let account=auth.accountID,revision=generation;busy=true;defer{busy=false}
        do {
            let ops=try JSONDecoder().decode(EventOperationsReply.self,from:await auth.authenticatedRequest(path:"owner/events/"+eventID+"/event-operations"))
            let ready=try? JSONDecoder().decode(EventReadinessReply.self,from:await auth.authenticatedRequest(path:"owner/events/"+eventID+"/event-readiness"))
            guard account==auth.accountID,auth.ownerVerified,revision==generation,!Task.isCancelled else{return}
            operations=ops;readiness=ready;pendingEmail=try store?.readRetry();error=nil
        }catch{guard account==auth.accountID,auth.ownerVerified,revision==generation,!Task.isCancelled else{return};self.error="Status could not refresh. Reconnect and verify owner access; displayed totals may be out of date."}
    }
    func resend(_ email:EventOperationsReply.Email?)async {
        guard !busy,auth.ownerVerified,let store else{return};let account=auth.accountID,revision=generation;busy=true;defer{busy=false}
        do {
            let intent:EventEmailRetryIntent
            if let saved=try store.readRetry(){intent=saved}else{guard let email,email.canRetry else{return};intent=EventEmailRetryIntent(id:email.id);try store.saveRetry(intent)}
            pendingEmail=intent
            var object=try JSONSerialization.jsonObject(with:JSONEncoder().encode(intent)) as! [String:Any];object["requestId"]=intent.requestId.uuidString.lowercased()
            _ = try await auth.authenticatedRequest(path:"owner/events/"+eventID+"/event-operations",method:"POST",data:JSONSerialization.data(withJSONObject:object),headers:["Content-Type":"application/json"])
            guard account==auth.accountID,auth.ownerVerified,revision==generation else{return}
            try store.clearRetry();pendingEmail=nil;notice="Photo email request acknowledged. Refresh to see its current status.";error=nil
        }catch{guard account==auth.accountID,auth.ownerVerified,revision==generation else{return};self.error=error.localizedDescription;if let f=error as? AzurePhotoFailure,[400,403,409].contains(f.status ?? 0){do{try store.clearRetry();pendingEmail=nil}catch{self.error="Could not clear the rejected request. Retry the saved request."}}}
    }
    func saveSummary(at date:Date)throws{guard auth.ownerVerified,let ops=operations,ops.isFresh(at:date),let store else{throw StationFailure(message:"Refresh the event status before saving the wrap-up.")};try store.saveSummary(ops.summary(at:date));notice="Wrap-up snapshot saved on this iPad."}
}
private enum EventControlTab:String,CaseIterable,Identifiable {case connections="Connections",recovery="Recovery",wrap="Wrap-up";var id:String{rawValue}}
@MainActor struct EventControlCenterView:View {
    @ObservedObject var auth:AzureSignInModel
    let eventID:String
    var capture:CaptureModel?=nil
    @StateObject private var model:EventControlModel
    @StateObject private var network=Connectivity()
    @Environment(\.scenePhase) private var phase
    @State private var tab:EventControlTab = .connections
    @State private var now=Date()
    @State private var selectedJob:EventOperationsReply.Job?
    @State private var selectedEmail:EventOperationsReply.Email?
    @State private var checkedDevices=false
    @State private var checkedOutput=false
    @State private var savedSummary:String?
    #if DEBUG && targetEnvironment(simulator)
    var preview=false
    #endif
    init(auth:AzureSignInModel,eventID:String,capture:CaptureModel?=nil){self.auth=auth;self.eventID=eventID;self.capture=capture;_model=StateObject(wrappedValue:EventControlModel(auth:auth,eventID:eventID))}
    #if DEBUG && targetEnvironment(simulator)
    init(previewAuth:AzureSignInModel,tab:String="Connections"){auth=previewAuth;eventID="preview";capture=nil;_model=StateObject(wrappedValue:EventControlModel(auth:previewAuth,eventID:"preview"));preview=true;_tab=State(initialValue:EventControlTab(rawValue:tab) ?? .connections)}
    #endif
    private var isPreview:Bool{
        #if DEBUG && targetEnvironment(simulator)
        return preview
        #else
        return false
        #endif
    }
    private var fresh:Bool{network.online && model.error==nil && model.operations?.isFresh(at:now)==true}
    var body:some View {
        ScrollView{VStack(alignment:.leading,spacing:20){
            BrandHeading(title:"Your event, in hand.")
            if auth.ownerVerified || isPreview {
                Text(model.operations?.event.name ?? "Checking event…").font(.title2.bold())
                Label(fresh ? "Live event status":"Reconnect or refresh status",systemImage:fresh ? "checkmark.circle.fill":"exclamationmark.triangle.fill").font(.headline)
                NavigationLink {checklist} label:{Label("Start-event checklist",systemImage:"checklist").frame(maxWidth:.infinity)}.buttonStyle(CustomerPrimaryButtonStyle())
                Picker("Event controls",selection:$tab){ForEach(EventControlTab.allCases){Text($0.rawValue).tag($0)}}.pickerStyle(.segmented)
                switch tab {case .connections:connectionCards;case .recovery:recoveryCards;case .wrap:wrapCards}
                if model.busy{ProgressView("Updating event status…")}
                if let error=model.error{Text(error).foregroundStyle(.red)}
                if let notice=model.notice{Text(notice).font(.callout).accessibilityAddTraits(.updatesFrequently)}
                Button {Task{await model.refresh();now=Date()}} label:{Label("Refresh event status",systemImage:"arrow.clockwise").frame(maxWidth:.infinity)}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy || isPreview)
                Text("Station check-ins expire after 45 seconds. A recent check-in confirms the app connection; your physical test confirms camera and print quality.").font(.footnote)
            }else{Text("Verify your owner account to open event controls.")}
        }.frame(maxWidth:760).padding(24).frame(maxWidth:.infinity)}.foregroundStyle(olive).background(ivory).navigationTitle("Event control center").navigationBarTitleDisplayMode(.inline)
        .sheet(item:$selectedJob){job in NavigationStack{EventRecoveryPrintView(auth:auth,eventID:eventID,initial:job)}}
        .alert("Guest requested this email again?",isPresented:Binding(get:{selectedEmail != nil},set:{if !$0{selectedEmail=nil}})){
            Button("Send requested photo email"){let item=selectedEmail;selectedEmail=nil;Task{await model.resend(item)}}
            Button("Cancel",role:.cancel){selectedEmail=nil}
        }message:{Text("Only a definitely failed email is eligible. Sending again records a new guest-requested delivery. Unknown delivery outcomes must be checked first.")}
        .onChange(of:auth.accountID){_,_ in clearView()}
        .onChange(of:auth.ownerVerified){_,ok in if !ok{clearView()}}
        .onChange(of:model.operations?.hasOutstandingWork){_,_ in checkedDevices=false;checkedOutput=false;savedSummary=nil}
        .onChange(of:network.online){_,online in if !online{checkedDevices=false;checkedOutput=false}}
        .onChange(of:phase){_,p in if p != .active{selectedEmail=nil;selectedJob=nil;checkedDevices=false;checkedOutput=false;savedSummary=nil;model.clear()}}
        .task(id:phase){
            #if DEBUG && targetEnvironment(simulator)
            if preview{model.operations=Self.sample;model.readiness=OwnerBoothReadinessView.sample;now=Date();return}
            #endif
            guard phase == .active else{return};while !Task.isCancelled{now=Date();await model.refresh();now=Date();do{try await Task.sleep(for:.seconds(15))}catch{return}}
        }
    }
    @ViewBuilder private var checklist:some View {
        #if DEBUG && targetEnvironment(simulator)
        if preview{OwnerBoothReadinessView(auth:auth,eventID:eventID,preview:true)}else{OwnerBoothReadinessView(auth:auth,eventID:eventID)}
        #else
        OwnerBoothReadinessView(auth:auth,eventID:eventID)
        #endif
    }
    private func clearView(){selectedJob=nil;selectedEmail=nil;checkedDevices=false;checkedOutput=false;savedSummary=nil;model.clear()}
    private func card<Content:View>(_ title:String,symbol:String,@ViewBuilder content:()->Content)->some View{VStack(alignment:.leading,spacing:12){Label(title,systemImage:symbol).font(.headline);content()}.padding(20).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.6),in:RoundedRectangle(cornerRadius:18))}
    private func connection(_ title:String,_ symbol:String,_ ready:Bool,_ detail:String)->some View{card(title,symbol:symbol){Label(ready ? "Connected":"Needs attention",systemImage:ready ? "checkmark.circle.fill":"exclamationmark.circle");Text(detail).font(.subheadline)}}
    private var connectionCards:some View {
        VStack(spacing:16){
            connection("Internet & event service","network",fresh,fresh ? "The event service responded recently.":"Check Wi-Fi or cellular, then refresh. Old totals are not a live connection.")
            connection("Camera iPad","camera",fresh && model.readiness?.active("camera",at:now).isEmpty==false,"Open this event’s capture screen on the camera iPad. Confirm focus and lighting with a test capture.")
            connection("Sharing iPad","ipad",fresh && model.readiness?.active("sharing",at:now).isEmpty==false,"Needed when using a separate review iPad. Keep its sharing screen open for this same event.")
            connection("Printer helper","printer",fresh && model.readiness?.configuration.print.helperConnected==true,(model.readiness?.configuration.print.enabled==true ? "Automatic printing is enabled. ":"Automatic printing is paused. ")+"Inspect paper, ink and a physical test print before opening the booth.")
            card("Guest privacy",symbol:"lock.shield"){Text("Completed photos and email fields clear for the next guest. Interrupted sessions stay saved behind owner controls when a station leaves the foreground.");Text("Private download links open only the selected keepsakes.").font(.footnote)}
        }
    }
    private var recoveryCards:some View {
        VStack(spacing:16){
            if let capture,capture.artworkEventID==eventID{BoothLocalRecoveryView(capture:capture)}else{card("Saved uploads on each iPad",symbol:"icloud.and.arrow.up"){Text("Open Event control center from the camera’s Station setup to retry its saved photo. Offline photos on another iPad cannot appear here until that iPad reconnects.")}}
            if let ops=model.operations {
                card("Guest review & uploads",symbol:"person.crop.rectangle.stack"){LabeledContent("Sessions waiting or being reviewed",value:String(ops.reviewSessions));LabeledContent("Guest uploads not finished",value:String(ops.incompleteUploads));LabeledContent("Photos awaiting moderation",value:String(ops.moderationPending));Text("Resume the sharing station for waiting sessions. Finish guest uploads on the device that selected them.").font(.footnote);NavigationLink{AzureEventSharingView(auth:auth,eventID:eventID,eventName:ops.event.name)}label:{Label("Review uploaded guest photos",systemImage:"person.crop.rectangle.stack").frame(maxWidth:.infinity)}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!fresh || isPreview || !ops.event.active)}
                card("Print recovery",symbol:"printer.fill"){
                    LabeledContent("Magnets waiting or queued",value:String(ops.queuedMagnets));LabeledContent("Open print sheets",value:String(ops.openSheets))
                    ForEach(ops.recoveryJobs){job in Button{selectedJob=job}label:{VStack(alignment:.leading,spacing:6){Label(job.status.replacingOccurrences(of:"_",with:" ").capitalized,systemImage:"doc.text");Text("Sheet \(job.id.prefix(8)) · \(job.magnets.map{String($0)+" magnets"} ?? "count needs review")").font(.footnote);Text(job.canRetry ? "Review & retry failed sheet":"Review this sheet").font(.callout)}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!fresh || isPreview)}
                    if ops.hasMoreJobs{Text("Showing the oldest 50 open sheets. Totals cover the whole event.").font(.footnote)}
                    if ops.openSheets==0{Text("No open print sheets.")}
                    Text("An uncertain sheet is never retried automatically. Review the physical output and computer queue first.").font(.footnote)
                    Link(destination:URL(string:"https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/owner-preview/")!){Label("Open full Print desk",systemImage:"arrow.up.right.square").frame(maxWidth:.infinity)}.buttonStyle(CustomerSecondaryButtonStyle())
                }
                card("Photo email recovery",symbol:"envelope"){
                    if model.pendingEmail != nil{Button("Retry saved email request"){Task{await model.resend(nil)}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!fresh || model.busy || isPreview)}
                    ForEach(ops.recoveryEmails.filter{!$0.superseded && !["accepted","claimed","cancelled"].contains($0.status)}){item in VStack(alignment:.leading,spacing:8){Text(item.recipientHint+" · "+item.status.replacingOccurrences(of:"_",with:" "));if item.canRetry{Button("Guest requested resend…"){selectedEmail=item}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!fresh || model.busy || model.pendingEmail != nil || isPreview)}}}
                    if ops.emailNeedsAttention==0 && ops.pendingEmails==0{Text("No photo invitation deliveries need attention.")}
                    Text("Sending or unknown outcomes need review, not automatic resending. Guests can also scan their private download QR.").font(.footnote)
                    if ops.emailHistoryLimited{Text("The list shows the latest 100 email records. Event totals include all current photo invitations.").font(.footnote)}
                }
            }
        }
    }
    private var wrapCards:some View {
        VStack(spacing:16){if let ops=model.operations{
            card("Event totals",symbol:"chart.bar"){LabeledContent("Approved photos in gallery",value:String(ops.photos));LabeledContent("Magnets marked printed",value:String(ops.completedMagnets));LabeledContent("Magnets waiting or queued",value:String(ops.queuedMagnets));LabeledContent("Cancelled sheets · history only",value:String(ops.cancelledSheets));Text("Printed totals follow confirmed job status. Cancelled sheets are excluded from outstanding work.").font(.footnote)}
            card("Before packing up",symbol:"checklist"){
                Label(ops.hasOutstandingWork ? "Work still needs attention":"Event queues are clear",systemImage:ops.hasOutstandingWork ? "exclamationmark.triangle":"checkmark.circle")
                Text("\(ops.openSheets) open sheets · \(ops.reviewSessions) guest sessions · \(ops.incompleteUploads) unfinished uploads · \(ops.moderationPending) photos awaiting review · \(ops.emailNeedsAttention+ops.pendingEmails) photo invitations waiting or needing review").font(.subheadline)
                if ops.unknownCounts>0{Text("\(ops.unknownCounts) print sheets have an unknown magnet count.").foregroundStyle(.red)}
                Toggle("I checked all station devices for saved work",isOn:$checkedDevices)
                Toggle("I checked the physical prints and computer queue",isOn:$checkedOutput)
                Button("Save wrap-up summary"){do{try model.saveSummary(at:now);savedSummary=ops.summary(at:now)}catch{model.error=error.localizedDescription}}.buttonStyle(CustomerPrimaryButtonStyle()).disabled(!fresh || !checkedDevices || !checkedOutput || isPreview)
                if let savedSummary{ShareLink(item:savedSummary){Label("Share saved summary",systemImage:"square.and.arrow.up")}.buttonStyle(CustomerSecondaryButtonStyle())}
                Text("Outstanding work stays listed in the saved snapshot. Saving does not close guest gallery access.").font(.footnote)
            }
        }}
    }
}
@MainActor private struct BoothLocalRecoveryView:View {
    @ObservedObject var capture:CaptureModel
    var body:some View{VStack(alignment:.leading,spacing:12){Label("Saved on this camera iPad",systemImage:"icloud.and.arrow.up").font(.headline)
        if let pending=capture.pending{Text(pending.received==true ? "Photo received; download or email receipt still needs attention.":pending.handedOff==true ? "Session saved for the sharing station.":"A photo is saved and waiting to finish uploading.");if pending.attempted{Button(pending.handedOff==true ? "Retry saved handoff":"Retry saved photo request"){Task{if pending.handedOff==true{await capture.handoff(design:pending.design ?? BoothPhotoDesign())}else{await capture.submit()}}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(capture.busy);Text("The original request and photo bytes are reused.").font(.footnote)}else{Text("This photo still needs approval. Return to capture to review and save it.")}}else{Text(capture.sessionActive ? "A capture session is in progress. Return to the camera to finish it.":"No photo upload is waiting on this iPad.")}
    }.padding(20).background(.white.opacity(0.6),in:RoundedRectangle(cornerRadius:18))}
}
@MainActor private struct EventRecoveryPrintView:View {
    @ObservedObject var auth:AzureSignInModel
    let eventID:String;let initial:EventOperationsReply.Job
    @Environment(\.dismiss) private var dismiss
    @State private var current:EventOperationsReply.Job?
    @State private var checked=false
    @State private var busy=false
    @State private var resolved=false
    @State private var error:String?
    @State private var action:String?
    var body:some View{Form{
        if let job=current,auth.ownerVerified{Section("Sheet \(job.id.prefix(8))"){LabeledContent("State",value:job.status.replacingOccurrences(of:"_",with:" "));LabeledContent("Magnets",value:job.magnets.map(String.init) ?? "Needs review");if let ref=job.spoolerJob{LabeledContent("Computer queue reference",value:ref)};Text("Created "+ownerHealthDate(job.createdAt)).font(.footnote)}
            Section("Physical review"){Toggle("I checked this sheet and the computer printer queue",isOn:$checked)
                if job.canRetry{Button("Retry this failed sheet"){action="retry"}.buttonStyle(CustomerPrimaryButtonStyle()).disabled(!checked || busy)}
                if ["printing","uncertain","awaiting_confirmation"].contains(job.status){Button("Confirm all magnets physically printed"){action="confirm"}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!checked || busy)}
                if ["queued","failed"].contains(job.status),job.attemptId==nil{Button("Cancel this unstarted sheet",role:.destructive){action="cancel"}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!checked || busy)}
                Text("Uncertain work cannot be resent here. Confirm only after inspecting the physical output. An unconfirmed network response should be refreshed before another action.").font(.footnote)}
        }
        if resolved{Text("This sheet is no longer in the active recovery list. Its current state may be complete or cancelled.")}
        if busy{ProgressView("Checking print status…")};if let error{Text(error).foregroundStyle(.red)}
        Button("Refresh sheet status"){Task{await refresh()}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy)
    }.navigationTitle("Review print sheet").toolbar{Button("Done"){dismiss()}}.task{await refresh()}
        .alert("Apply reviewed print change?",isPresented:Binding(get:{action != nil},set:{if !$0{action=nil}})){
            Button("Apply change"){let chosen=action;action=nil;if let chosen{Task{await perform(chosen)}}};Button("Keep current state",role:.cancel){action=nil}
        }message:{Text("This changes only sheet \(initial.id.prefix(8)). Proceed only after checking its physical output and computer queue.")}
        .onChange(of:auth.accountID){_,_ in current=nil;checked=false;action=nil}
        .onChange(of:auth.ownerVerified){_,ok in if !ok{current=nil;checked=false;action=nil}}
    }
    private func refresh()async{guard !busy,auth.ownerVerified else{return};busy=true;let account=auth.accountID;defer{busy=false};do{let r=try JSONDecoder().decode(EventOperationsReply.self,from:await auth.authenticatedRequest(path:"owner/events/"+eventID+"/event-operations"));guard account==auth.accountID,auth.ownerVerified else{return};current=r.recoveryJobs.first{$0.id==initial.id};resolved=current==nil;checked=false;error=nil}catch{self.error="Sheet status could not refresh. Check the connection before changing it.";current=nil}}
    private func perform(_ chosen:String)async{guard !busy,checked,auth.ownerVerified,current != nil else{return};busy=true;let account=auth.accountID;do{_ = try await auth.authenticatedRequest(path:"owner/print-jobs/"+initial.id,method:"POST",data:JSONSerialization.data(withJSONObject:["action":chosen,"checked":true]),headers:["Content-Type":"application/json"]);guard account==auth.accountID,auth.ownerVerified else{busy=false;return};error=nil}catch{if account==auth.accountID{self.error="Change was not confirmed. Refresh the sheet before doing anything else."}};checked=false;current=nil;busy=false;await refresh()}
}
#if DEBUG && targetEnvironment(simulator)
extension EventControlCenterView {
    static var sample:EventOperationsReply{let id="ef000000-0000-4000-8000-000000000004",date=Date().ISO8601Format();let d:[String:Any]=["checkedAt":date,"event":["id":"preview","name":"Alex & Jordan","active":true],"photos":128,"printTotals":[["status":"printed","jobs":20,"magnets":120,"unknownCounts":0],["status":"queued","jobs":1,"magnets":6,"unknownCounts":0],["status":"cancelled","jobs":1,"magnets":6,"unknownCounts":0],["status":"uncertain","jobs":1,"magnets":2,"unknownCounts":0]],"waitingMagnets":1,"moderationPending":3,"incompleteUploads":1,"sessions":[["status":"waiting","count":2]],"recoveryJobs":[["id":id,"status":"uncertain","automatic":true,"magnets":2,"canRetry":false,"createdAt":date,"spoolerJob":"printer-42"]],"hasMoreJobs":false,"recoveryEmails":[["id":id,"photoId":id,"status":"failed","recipientHint":"a•••@outlook.com","superseded":false,"canRetry":true,"expiresAt":Date().addingTimeInterval(86400).ISO8601Format(),"createdAt":date]],"emailTotals":[["status":"failed","count":1]],"emailHistoryLimited":false];return try! JSONDecoder().decode(EventOperationsReply.self,from:JSONSerialization.data(withJSONObject:d))}
}
struct EventControlPreview:View{@StateObject private var auth=AzureSignInModel();@StateObject private var fonts=BrandFontStore();var body:some View{NavigationStack{EventControlCenterView(previewAuth:auth,tab:ProcessInfo.processInfo.arguments.contains("--event-recovery-preview") ? "Recovery":ProcessInfo.processInfo.arguments.contains("--event-wrap-preview") ? "Wrap-up":"Connections")}.environmentObject(fonts)}}
#endif


enum EventConnectionFreshness {
    static func recent(_ stamp:String,at now:Date,seconds:Int=45)->Bool {
        guard (1...45).contains(seconds),let date=CustomerDates.parse(stamp) else{return false}
        let age=now.timeIntervalSince(date);return age>=0 && age<Double(seconds)
    }
}
