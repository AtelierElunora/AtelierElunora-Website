import SwiftUI
import Combine
import CryptoKit

enum EventPrintLayout: String, Codable, CaseIterable, Identifiable {
    case letterSix = "letter-six", letterFour = "letter-four", single = "photo-4x6-single", ds820 = "ds820-8x12"
    var id: String { rawValue }
    var title: String { switch self { case .letterSix: "Letter · six magnets"; case .letterFour: "Letter · four magnets"; case .single: "4 × 6 · single magnet"; case .ds820: "DS820 · 8 × 12" } }
}
struct EventSetupSettings: Codable, Equatable {
    var version = 1
    var overlayStyle: BoothOverlayStyle = .classic
    var welcomeHeading = "A moment to keep."
    var welcomeEnabled = true
    var countdownSeconds = 5
    var frontCamera = true
    var threePhotoSession = false
    var gifEnabled = false
    var printProfile: EventPrintLayout = .letterSix
    var partialSeconds = 120
    var valid: Bool { version == 1 && welcomeHeading.count <= 100 && !welcomeHeading.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } && [0,3,5,10].contains(countdownSeconds) && [0,60,120,300].contains(partialSeconds) && (!gifEnabled || threePhotoSession) }
}
struct CloudEventPreset: Codable, Identifiable, Equatable { let id: String; let title: String; let settings: EventSetupSettings; let revision: Int }
struct SetupGallery: Codable, Identifiable {
    let id:String;let name:String;let eventDate:String?
    var dateLabel:String? {
        guard let eventDate else{return nil};let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX");formatter.timeZone=TimeZone(secondsFromGMT:0);formatter.dateFormat="yyyy-MM-dd"
        guard let date=formatter.date(from:String(eventDate.prefix(10))) else{return eventDate}
        formatter.locale=Locale.current;formatter.dateFormat=nil;formatter.dateStyle = .long;formatter.timeStyle = .none;return formatter.string(from:date)
    }
}
struct SetupCatalogue: Decodable { let presets: [CloudEventPreset]; let events: [SetupGallery] }
struct EventSetupConfiguration: Codable, Equatable {
    let revision: Int
    let settings: EventSetupSettings
    let names: String
    let dateCaption: String
    var eventId: String? = nil
    var valid: Bool { revision >= 0 && settings.valid && names.count <= 100 && dateCaption.count <= 40 }
    @MainActor func applyToBooth(eventKey: String, defaults: UserDefaults = .standard) throws {
        guard valid, !eventKey.isEmpty else { throw StationFailure(message: "Connect the intended event before applying its setup.") }
        defaults.set(eventKey, forKey: "boothOverlayEvent")
        defaults.set(settings.overlayStyle.rawValue, forKey: "boothOverlayStyle")
        defaults.set(names, forKey: "boothOverlayNames"); defaults.set(dateCaption, forKey: "boothOverlayDate")
        defaults.set(settings.welcomeHeading, forKey: "boothWelcomeHeading"); defaults.set(settings.welcomeEnabled, forKey: "boothWelcomeEnabled")
        defaults.set(settings.countdownSeconds, forKey: "captureCountdownSeconds"); defaults.set(settings.frontCamera, forKey: "captureFrontCamera")
        defaults.set(settings.threePhotoSession, forKey: "boothThreePhotoSession"); defaults.set(settings.gifEnabled, forKey: "boothGIFEnabled")
    }
}
struct EventSetupReply: Decodable {
    struct Print: Decodable { let enabled: Bool; let profile: String; let partialSeconds: Int; let helperConnected: Bool; let cutInches: Double; let edgeTextEnabled: Bool }
    let event: SetupGallery
    let setup: EventSetupConfiguration
    let print: Print
}
struct EventSetupIntent: Codable, Equatable {
    let eventId: String
    let requestId: UUID
    let expectedRevision: Int
    let settings: EventSetupSettings
    let names: String
    let dateCaption: String
}
struct EventPresetIntent: Codable { let id:UUID;let title:String;let settings:EventSetupSettings;let expectedRevision:Int }
struct EventPreparationStore {
    let directory: URL
    init(account: String, root: URL? = nil) {
        let key=SHA256.hash(data:Data(account.utf8)).map{String(format:"%02x",$0)}.joined()
        directory=(root ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]).appendingPathComponent("OwnerEventPreparation",isDirectory:true).appendingPathComponent(key,isDirectory:true)
    }
    private var url: URL { directory.appendingPathComponent("pending-setup.json") }
    func read() throws -> EventSetupIntent? {
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        let value=try JSONDecoder().decode(EventSetupIntent.self,from:Data(contentsOf:url))
        guard UUID(uuidString:value.eventId) != nil, value.settings.valid else { throw StationFailure(message:"The saved event request needs attention. It has been retained on this device.") }
        return value
    }
    func save(_ value: EventSetupIntent) throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var folder=directory;var flags=URLResourceValues();flags.isExcludedFromBackup=true;try folder.setResourceValues(flags)
        try JSONEncoder().encode(value).write(to:url,options:[.atomic,.completeFileProtection])
    }
    private var presetURL:URL {directory.appendingPathComponent("pending-preset.json")}
    func readPreset() throws -> EventPresetIntent? {guard FileManager.default.fileExists(atPath:presetURL.path) else{return nil};return try JSONDecoder().decode(EventPresetIntent.self,from:Data(contentsOf:presetURL))}
    func savePreset(_ value:EventPresetIntent) throws {try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true);var folder=directory;var flags=URLResourceValues();flags.isExcludedFromBackup=true;try folder.setResourceValues(flags);try JSONEncoder().encode(value).write(to:presetURL,options:[.atomic,.completeFileProtection])}
    func clearPreset() throws {if FileManager.default.fileExists(atPath:presetURL.path){try FileManager.default.removeItem(at:presetURL)}}
    func clear() throws { if FileManager.default.fileExists(atPath:url.path){try FileManager.default.removeItem(at:url)} }
}
@MainActor final class EventPreparationModel: ObservableObject {
    @Published var selectedEvent = ""
    @Published var settings = EventSetupSettings()
    @Published var names = ""
    @Published var dateCaption = ""
    @Published var presetTitle = ""
    @Published private(set) var galleries: [SetupGallery] = []
    @Published private(set) var presets: [CloudEventPreset] = []
    @Published private(set) var reply: EventSetupReply?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published private(set) var pending: EventSetupIntent?
    @Published private(set) var needsRefresh = false
    @Published private(set) var pendingPreset:EventPresetIntent?
    @Published private(set) var recoveryError:String?
    private let request: (String,String,Data?) async throws -> Data
    private let canUse: () -> Bool
    private let store: EventPreparationStore
    init(account: String, initialEvent: String = "", root: URL? = nil, canUse: @escaping () -> Bool = {true}, request: @escaping (String,String,Data?) async throws -> Data) {
        self.request=request;self.canUse=canUse;store=EventPreparationStore(account:account,root:root)
        selectedEvent=initialEvent
        do { if let saved=try store.read(){pending=saved;selectedEvent=saved.eventId;restore(saved)};pendingPreset=try store.readPreset();if let pendingPreset{settings=pendingPreset.settings;presetTitle=pendingPreset.title} }
        catch { self.error=error.localizedDescription;recoveryError=error.localizedDescription }
    }
    var frozen: Bool { pending != nil || pendingPreset != nil || recoveryError != nil }
    var canSave: Bool { !busy && !frozen && !needsRefresh && reply?.event.id.lowercased() == selectedEvent.lowercased() && reply != nil && settings.valid && names.count <= 100 && dateCaption.count <= 40 && reply?.print.enabled == false }
    var matchesSaved: Bool { guard let reply else{return false};return reply.setup.revision>0 && settings==reply.setup.settings && names.trimmingCharacters(in:.whitespacesAndNewlines)==reply.setup.names && dateCaption.trimmingCharacters(in:.whitespacesAndNewlines)==reply.setup.dateCaption }
    private func restore(_ value: EventSetupIntent) { settings=value.settings;names=value.names;dateCaption=value.dateCaption }
    private func body<T: Encodable>(_ value:T)throws->Data {try JSONEncoder().encode(value)}
    private func json(_ value:[String:Any])throws->Data {try JSONSerialization.data(withJSONObject:value)}
    func clear() { galleries=[];presets=[];reply=nil;settings=EventSetupSettings();presetTitle="";names="";dateCaption="";selectedEvent="";pending=nil;pendingPreset=nil;error=nil;notice=nil }
    func load(keepDraft: Bool = false) async {
        guard !busy,canUse() else{return};busy=true;error=nil
        do {
            let value=try JSONDecoder().decode(SetupCatalogue.self,from:await request("owner/event-setups","GET",nil))
            guard canUse() else{busy=false;return};galleries=value.events;presets=value.presets
        }catch{if canUse(){self.error=error.localizedDescription}}
        busy=false
        if !selectedEvent.isEmpty {await loadEvent(keepDraft:keepDraft)}
    }
    func loadEvent(keepDraft: Bool = false) async {
        guard !busy,canUse(),UUID(uuidString:selectedEvent) != nil else{return};let selected=selectedEvent;busy=true;error=nil
        defer{busy=false}
        do {
            let value=try JSONDecoder().decode(EventSetupReply.self,from:await request("owner/events/"+selected+"/setup","GET",nil))
            guard canUse(), selected==selectedEvent, value.event.id.lowercased()==selected.lowercased(),value.setup.valid else{return}
            reply=value;needsRefresh=false
            if let pending {restore(pending)}
            else if let pendingPreset {settings=pendingPreset.settings;presetTitle=pendingPreset.title}
            else if !keepDraft { settings=value.setup.settings;names=value.setup.names;dateCaption=value.setup.dateCaption }
        }catch{if canUse(),selected==selectedEvent{reply=nil;self.error=error.localizedDescription}}
    }
    func usePreset(_ value: CloudEventPreset) {
        guard !busy,!frozen,value.settings.valid else{return};settings=value.settings
        notice="Applied \(value.title). This gallery, couple names and date stay unchanged."
    }
    func savePreset() async {
        guard !busy,!frozen,canUse(),settings.valid,!presetTitle.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,presetTitle.count<=60 else{return}
        do {let value=EventPresetIntent(id:UUID(),title:presetTitle.trimmingCharacters(in:.whitespacesAndNewlines),settings:settings,expectedRevision:0);try store.savePreset(value);pendingPreset=value}
        catch {self.error=error.localizedDescription;return}
        await retryPreset()
    }
    func retryPreset() async {
        guard !busy,canUse(),let pendingPreset else{return};busy=true;error=nil;notice=nil
        do {
            var raw=try JSONSerialization.jsonObject(with:body(pendingPreset)) as! [String:Any];raw["id"]=pendingPreset.id.uuidString.lowercased()
            struct Saved:Decodable{let preset:CloudEventPreset}
            let saved=try JSONDecoder().decode(Saved.self,from:await request("owner/event-setups/presets","POST",json(raw)))
            guard canUse() else{busy=false;return}
            guard saved.preset.id.lowercased()==pendingPreset.id.uuidString.lowercased(),saved.preset.settings==pendingPreset.settings,saved.preset.title==pendingPreset.title else {throw StationFailure(message:"Preset receipt could not be verified. Retry the saved request.")}
            try store.clearPreset();self.pendingPreset=nil;presetTitle="";notice="Preset saved to your owner account."
        }catch{
            if canUse(){self.error=error.localizedDescription
                if let failed=error as? AzurePhotoFailure,[400,403,404,409].contains(failed.status ?? 0){do{try store.clearPreset();self.pendingPreset=nil}catch{self.error="The preset request has been retained. Retry it."}}
            }
        }
        busy=false;if error==nil{await load(keepDraft:true)}
    }
    func removePreset(_ value:CloudEventPreset) async {
        guard !busy,!frozen,canUse() else{return};busy=true;error=nil
        do {_=try await request("owner/event-setups/presets","POST",json(["action":"remove","id":value.id,"expectedRevision":value.revision]));guard canUse() else{busy=false;return}}
        catch{if canUse(){self.error=error.localizedDescription}}
        busy=false;if error==nil{await load(keepDraft:true)}
    }
    func saveEvent() async -> String? {
        guard canSave,canUse(),let reply else{return nil}
        do {
            let value=EventSetupIntent(eventId:selectedEvent.lowercased(),requestId:UUID(),expectedRevision:reply.setup.revision,settings:settings,names:names.trimmingCharacters(in:.whitespacesAndNewlines),dateCaption:dateCaption.trimmingCharacters(in:.whitespacesAndNewlines))
            try store.save(value);pending=value
        }catch{self.error=error.localizedDescription;return nil}
        return await retry()
    }
    func retry() async -> String? {
        guard !busy,canUse(),let pending else{return nil};busy=true;error=nil;notice=nil
        defer{busy=false}
        do {
            var value=try JSONSerialization.jsonObject(with:body(pending)) as! [String:Any];value["requestId"]=pending.requestId.uuidString.lowercased()
            struct Saved:Decodable{let setup:EventSetupConfiguration}
            let saved=try JSONDecoder().decode(Saved.self,from:await request("owner/events/"+pending.eventId+"/setup","POST",json(value)))
            guard canUse() else{return nil}
            guard saved.setup.eventId?.lowercased()==pending.eventId,saved.setup.valid else{throw StationFailure(message:"Setup receipt could not be verified. Retry the saved request.")}
            try store.clear();self.pending=nil;notice="Event prepared. Printing remains paused until you start it."
            return pending.eventId
        }catch{
            guard canUse() else{return nil};self.error=error.localizedDescription
            if let failed=error as? AzurePhotoFailure,[400,403,404,409].contains(failed.status ?? 0){
                do{try store.clear();self.pending=nil;needsRefresh=true}catch{self.error="The request is retained. Please retry."}
            }
            return nil
        }
    }
    func printing(_ action:String) async {
        guard ["start","pause"].contains(action),!busy,!frozen,canUse(),let reply,reply.event.id.lowercased()==selectedEvent.lowercased(),reply.setup.revision>0 || action=="pause" else{return};let event=selectedEvent;busy=true;error=nil
        do {_=try await request("owner/events/"+event+"/automatic","POST",json(["action":action]));guard canUse() else{busy=false;return};notice=action=="pause" ? "Printing paused. You can now prepare the event." : "Automatic printing started for this event."}
        catch{if canUse(){self.error=error.localizedDescription}}
        busy=false;if error==nil{await loadEvent(keepDraft:true)}
    }
}

@MainActor struct OwnerEventSetupView: View {
    @ObservedObject var auth: AzureSignInModel
    @StateObject private var model: EventPreparationModel
    @Environment(\.dismiss) private var dismiss
    @State private var printerChecked = false
    @State private var deleting: CloudEventPreset?
    let prepared: (String) async -> Void
    init(auth: AzureSignInModel, event: String, prepared: @escaping (String) async -> Void) {
        self.auth=auth;self.prepared=prepared
        let account=auth.accountID
        _model=StateObject(wrappedValue:EventPreparationModel(account:account?.uuidString ?? "unverified",initialEvent:event,canUse:{auth.ownerVerified && auth.accountID==account},request:{path,method,data in
            try await auth.authenticatedRequest(path:path,method:method,data:data,headers:["Content-Type":"application/json"])
        }))
    }
    #if DEBUG && targetEnvironment(simulator)
    init(previewModel:EventPreparationModel) {
        self.auth=AzureSignInModel();self.prepared={_ in};_model=StateObject(wrappedValue:previewModel)
    }
    #endif
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BrandHeading(title:"Ready for their celebration.")
                    Text("Prepare a gallery, booth style and print layout together.").font(.callout)
                }.listRowBackground(ivory)
                Section("Wedding gallery") {
                    Picker("Event",selection:$model.selectedEvent) {
                        Text("Choose a gallery").tag("")
                        ForEach(model.galleries){Text($0.name).tag($0.id)}
                    }.disabled(model.busy || model.frozen)
                    if let date=model.reply?.event.dateLabel { LabeledContent("Booked date",value:date) }
                    Text("This prepares the existing gallery. It does not change the booking date.").font(.footnote)
                }
                Section("Your reusable presets") {
                    if model.presets.isEmpty {Text("Save your usual booth and paper settings once, then reuse them for another wedding.").font(.callout)}
                    ForEach(model.presets){preset in
                        HStack {
                            Button {model.usePreset(preset);printerChecked=false} label:{VStack(alignment:.leading){Text(preset.title);Text(preset.settings.printProfile.title).font(.caption)}}.buttonStyle(CustomerSecondaryButtonStyle())
                            Spacer()
                            Button {deleting=preset} label:{Image(systemName:"trash").accessibilityLabel("Delete "+preset.title)}.buttonStyle(CustomerSecondaryButtonStyle())
                        }.disabled(model.busy || model.frozen)
                    }
                    TextField("Preset name, e.g. Classic wedding",text:$model.presetTitle)
                    Button("Save current settings as a preset"){Task{await model.savePreset()}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.presetTitle.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || model.presetTitle.count>60 || model.presets.count>=20 || !model.settings.valid)
                    Text("Saved to your owner account. Names, date and gallery are kept out of presets.").font(.footnote)
                }.disabled(model.busy || model.frozen)
                Section("This celebration") {
                    LabeledContent("Couple names"){TextField("Couple names",text:$model.names).multilineTextAlignment(.trailing)}
                    LabeledContent("Date caption"){TextField("Date caption",text:$model.dateCaption).multilineTextAlignment(.trailing)}
                    Text("Use up to 100 characters for names and 40 for the date caption. These appear on the overlay and any enabled print edge text.").font(.footnote)
                    preview
                }.disabled(model.busy || model.frozen)
                Section("Booth experience") {
                    Picker("Photo style",selection:$model.settings.overlayStyle){ForEach(BoothOverlayStyle.allCases){Text($0.label).tag($0)}}
                    Toggle("Show welcome screen",isOn:$model.settings.welcomeEnabled)
                    LabeledContent("Welcome heading"){TextField("Welcome heading",text:$model.settings.welcomeHeading).multilineTextAlignment(.trailing)}
                    Picker("Capture",selection:$model.settings.threePhotoSession){Text("One photo").tag(false);Text("Three photos · choose a favourite").tag(true)}
                    if model.settings.threePhotoSession {Toggle("Offer a digital GIF",isOn:$model.settings.gifEnabled)}
                    Picker("Countdown",selection:$model.settings.countdownSeconds){ForEach([0,3,5,10],id:\.self){Text($0==0 ? "No countdown" : "\($0) seconds").tag($0)}}
                    Toggle("Use front camera",isOn:$model.settings.frontCamera)
                    Text("The selected photo prints. A GIF is a digital extra.").font(.footnote)
                }.disabled(model.busy || model.frozen)
                Section("Paper & printing") {
                    Picker("Paper layout",selection:$model.settings.printProfile){ForEach(EventPrintLayout.allCases){Text($0.title).tag($0)}}.disabled(model.busy || model.frozen || model.reply?.print.enabled==true)
                    Picker("Partial sheet",selection:$model.settings.partialSeconds){Text("Wait for a full sheet").tag(0);ForEach([60,120,300],id:\.self){Text("After \($0/60) minute\($0==60 ? "" : "s")").tag($0)}}.disabled(model.busy || model.frozen || model.reply?.print.enabled==true)
                    if let status=model.reply?.print {
                        LabeledContent("Existing cut size",value:String(format:"%.2f inches",status.cutInches))
                        Label(status.enabled ? "Automatic printing is running" : "Automatic printing is paused",systemImage:status.enabled ? "printer.fill":"pause.circle")
                        Text("Your existing cut and edge design are preserved. Preparing does not send anything to the printer.").font(.footnote)
                        if status.enabled {
                            Button("Pause printing to edit setup"){Task{await model.printing("pause");printerChecked=false}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy || model.frozen)
                        } else if (model.reply?.setup.revision ?? 0)>0 {
                            Label(status.helperConnected ? "Print helper connected":"Print helper not connected",systemImage:status.helperConnected ? "checkmark.circle":"wifi.exclamationmark")
                            Toggle("I checked the paper, printer and test print",isOn:$printerChecked)
                            Button("Start automatic printing"){Task{await model.printing("start");printerChecked=false}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!printerChecked || !status.helperConnected || !model.matchesSaved || model.busy || model.frozen)
                            if !model.matchesSaved {Text("Prepare your changes before starting printing.").font(.footnote)}
                            Text("Starting printing can print approved photos already waiting in this gallery.").font(.footnote)
                        }
                    }
                }
                Section {
                    if let issue=model.recoveryError {Text(issue).foregroundStyle(.red)}
                    else if model.pendingPreset != nil {
                        Text("A preset is waiting for confirmation. Retry it to avoid creating a duplicate.")
                        Button("Retry saved preset"){Task{await model.retryPreset()}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy)
                    } else if model.frozen {
                        Text("A preparation request is waiting for confirmation. Retry it before making further changes.")
                        Button("Retry saved preparation"){Task{await finish(retry:true)}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy)
                    } else {
                        Button("Prepare selected event"){Task{await finish(retry:false)}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!model.canSave)
                    }
                    if model.needsRefresh {Button("Refresh event settings"){Task{await model.loadEvent()}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy)}
                    if model.busy {ProgressView("Updating event setup…")}
                    if let notice=model.notice {Text(notice).font(.callout)}
                    if let error=model.error {Text(error).foregroundStyle(.red)}
                }
            }.foregroundStyle(olive).scrollContentBackground(.hidden).background(ivory).navigationTitle("Event setup")
                .toolbar {ToolbarItem(placement:.confirmationAction){Button("Done"){dismiss()}.disabled(model.busy || model.frozen)}}
                .task{await model.load()}
                .onChange(of:model.selectedEvent){_,_ in printerChecked=false;Task{await model.loadEvent()}}
                .onChange(of:model.settings.threePhotoSession){_,enabled in if !enabled{model.settings.gifEnabled=false}}
                .onChange(of:auth.ownerVerified){_,verified in if !verified{model.clear();dismiss()}}
                .interactiveDismissDisabled(model.busy || model.frozen)
                .alert("Delete preset?",isPresented:Binding(get:{deleting != nil},set:{if !$0{deleting=nil}})) {
                    Button("Delete",role:.destructive){if let value=deleting{Task{await model.removePreset(value)}};deleting=nil}
                    Button("Cancel",role:.cancel){deleting=nil}
                } message:{Text("Prepared events keep their settings.")}
        }
    }
    private var preview: some View {
        VStack(spacing:12) {
            Image(systemName:"camera").font(.system(size:36)).frame(maxWidth:.infinity,minHeight:120).background(olive.opacity(0.12))
            if model.settings.overlayStyle != .none {
                Text(model.names.isEmpty ? "Couple names" : model.names).brandFont(.emphasis,size:22,relativeTo:.title2)
                Text(model.dateCaption.isEmpty ? "Celebration date" : model.dateCaption).font(.caption)
            }
        }.padding(model.settings.overlayStyle == .bordered ? 14:8).background(ivory).overlay{if model.settings.overlayStyle == .bordered{Rectangle().stroke(olive,lineWidth:3)}}.accessibilityElement(children:.combine).accessibilityLabel("Overlay preview. "+model.names+". "+model.dateCaption)
    }
    private func finish(retry:Bool) async {
        let event=retry ? await model.retry() : await model.saveEvent()
        if let event {printerChecked=false;await model.loadEvent(keepDraft:true);await prepared(event)}
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor struct EventSetupPreview:View {
    @StateObject private var fonts=BrandFontStore()
    @StateObject private var model:EventPreparationModel
    init() {
        let event="ec000000-0000-4000-8000-000000000091"
        _model=StateObject(wrappedValue:EventPreparationModel(account:"synthetic-preview",initialEvent:event,root:FileManager.default.temporaryDirectory.appendingPathComponent("EventSetupPreview")){path,method,data in
            let settings=try JSONSerialization.jsonObject(with:JSONEncoder().encode(EventSetupSettings()))
            if path=="owner/event-setups"{return try JSONSerialization.data(withJSONObject:["events":[["id":event,"name":"Alex & Jordan","eventDate":"2027-07-24"]],"presets":[["id":"ec000000-0000-4000-8000-000000000092","title":"Classic wedding","settings":settings,"revision":1]]])}
            guard method=="GET" else{throw StationFailure(message:"Visual preview only. No cloud changes are made.")}
            return try JSONSerialization.data(withJSONObject:["event":["id":event,"name":"Alex & Jordan","eventDate":"2027-07-24"],"setup":["revision":1,"settings":settings,"names":"Alex & Jordan","dateCaption":"24 July 2027"],"print":["enabled":false,"profile":"letter-six","partialSeconds":120,"helperConnected":false,"cutInches":3.25,"edgeTextEnabled":true]])
        })
    }
    var body:some View{OwnerEventSetupView(previewModel:model).environmentObject(fonts)}
}
#endif
