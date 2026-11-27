import SwiftUI
import PhotosUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

enum MagnetBorderTheme: String, Codable, CaseIterable, Identifiable {
    case none, fineLine, christmas, winter, celebration, botanical, custom
    var id: String { rawValue }
    var title: String { switch self {
        case .none: "No border"
        case .fineLine: "Fine line"
        case .christmas: "Christmas"
        case .winter: "Winter"
        case .celebration: "Celebration"
        case .botanical: "Botanical"
        case .custom: "Custom PNG"
    } }
    var color: String { switch self {
        case .christmas: "#8B2536"
        case .winter: "#53788B"
        case .celebration: "#B59B62"
        case .botanical: "#576248"
        default: "#4A4B36"
    } }
}
struct MagnetBorder: Codable, Equatable {
    var theme: MagnetBorderTheme = .none
    var color = "#4A4B36"
    var width = 0.045
    var artwork: Data? = nil
    var enabled: Bool { theme != .none }
    var isComplete: Bool { theme != .custom || artwork != nil }
    static let plain = MagnetBorder()
    func validated() throws -> MagnetBorder {
        guard color.range(of: "^#[A-Fa-f0-9]{6}$", options: .regularExpression) != nil,
              width.isFinite, (0.015...0.12).contains(width),
              (artwork?.count ?? 0) <= 128 * 1024 else { throw CustomerError(message: "Choose a valid photo border.") }
        if theme == .custom { guard let artwork else { throw CustomerError(message: "Upload a transparent PNG for this border.") }; try MagnetBorderArtwork.validate(artwork) }
        return self
    }
}
extension UIColor {
    convenience init(borderHex: String) {
        let n = UInt32(borderHex.dropFirst(), radix: 16) ?? 0x4A4B36
        self.init(red: CGFloat((n >> 16) & 255) / 255, green: CGFloat((n >> 8) & 255) / 255, blue: CGFloat(n & 255) / 255, alpha: 1)
    }
}
@MainActor enum MagnetBorderRenderer {
    static func render(_ image: UIImage, border: MagnetBorder, side: CGFloat = 1600) -> UIImage {
        guard border.enabled else { return image }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { out in
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            draw(border, in: out.cgContext, side: side)
        }
    }
    static func draw(_ b: MagnetBorder, in c: CGContext, side: CGFloat) {
        guard b.enabled else { return }
        c.saveGState(); defer { c.restoreGState() }
        if b.theme == .custom {
            if let data = b.artwork, let image = UIImage(data: data) { image.draw(in: CGRect(x: 0, y: 0, width: side, height: side)) }
            return
        }
        let width = side * CGFloat(CropGeometry.clamped(b.width, 0.015...0.12))
        let color = UIColor(borderHex: b.color)
        c.setStrokeColor(color.cgColor); c.setLineWidth(width)
        c.stroke(CGRect(x: width / 2, y: width / 2, width: side - width, height: side - width))
        c.setStrokeColor(UIColor.white.withAlphaComponent(0.8).cgColor); c.setLineWidth(side * 0.002)
        c.stroke(CGRect(x: width * 0.7, y: width * 0.7, width: side - width * 1.4, height: side - width * 1.4))
        if b.theme == .fineLine { return }
        let corners: [CGPoint] = [.init(x: width, y: width), .init(x: side - width, y: width), .init(x: side - width, y: side - width), .init(x: width, y: side - width)]
        for (i, p) in corners.enumerated() {
            c.saveGState(); c.translateBy(x: p.x, y: p.y); c.rotate(by: CGFloat(i) * .pi / 2)
            let unit = max(side * 0.018, width * 0.34)
            switch b.theme {
            case .christmas, .botanical:
                c.setFillColor(UIColor(borderHex: b.theme == .christmas ? "#2D593D" : b.color).cgColor)
                for angle in [-0.6, 0.6] { c.saveGState(); c.rotate(by: angle); c.fillEllipse(in: CGRect(x: -unit * 0.35, y: -unit * 2, width: unit * 0.7, height: unit * 2)); c.restoreGState() }
                c.setFillColor(UIColor(borderHex: b.theme == .christmas ? "#C63D46" : "#DDD4AA").cgColor)
                for x in [-0.55, 0.55] { c.fillEllipse(in: CGRect(x: unit * x - unit * 0.4, y: -unit * 0.15, width: unit * 0.8, height: unit * 0.8)) }
            case .winter:
                c.setStrokeColor(UIColor.white.cgColor); c.setLineWidth(side * 0.004)
                for j in 0..<6 { let a = CGFloat(j) * .pi / 3; c.move(to: .zero); c.addLine(to: CGPoint(x: cos(a) * unit * 1.6, y: sin(a) * unit * 1.6)); c.strokePath() }
            case .celebration:
                c.setFillColor(UIColor(borderHex: "#FFF5CF").cgColor)
                for j in 0..<5 { let a = CGFloat(j) * .pi * 0.4; c.fillEllipse(in: CGRect(x: cos(a) * unit * 1.4 - unit * 0.25, y: sin(a) * unit * 1.4 - unit * 0.25, width: unit * 0.5, height: unit * 0.5)) }
            default: break
            }
            c.restoreGState()
        }
    }
}
struct MagnetBorderControls: View {
    @Binding var border: MagnetBorder
    var allowCustom = true
    var policy: MagnetBorderPolicy? = nil
    @State private var imported: PhotosPickerItem?
    @State private var importingFile=false
    @State private var error: String?
    @State private var loading = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Photo border", systemImage: "photo.artframe").font(.headline)
            Text("Choose a theme or keep your photo plain. Borders become part of the saved magnet design.").font(.footnote)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 125))], spacing: 10) {
                ForEach(MagnetBorderTheme.allCases.filter { theme in theme == .none || ((policy?.enabled ?? true) && (theme == .custom ? allowCustom : policy?.themes.contains(theme) ?? true)) }) { theme in
                    Button { border.theme = theme; if theme != .custom { border.color = theme.color } } label: {
                        Label(theme.title, systemImage: border.theme == theme ? "checkmark.circle.fill" : "circle").frame(maxWidth: .infinity, minHeight: 28)
                    }.buttonStyle(CustomerSecondaryButtonStyle()).accessibilityAddTraits(border.theme == theme ? .isSelected : [])
                }
            }
            if let policy, policy.enabled {
                ForEach(policy.custom, id: \.name) { item in Button { border = item.border } label: { Label(item.name, systemImage: border == item.border ? "checkmark.circle.fill" : "photo.artframe") }.buttonStyle(CustomerSecondaryButtonStyle()) }
            }
            if border.enabled && border.theme != .custom {
                ColorPicker("Border color", selection: Binding(get: { Color(uiColor: UIColor(borderHex: border.color)) }, set: { color in
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                    UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
                    border.color = String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
                }), supportsOpacity: false)
                Text("Border width · \(Int(border.width * 100))% per edge").font(.subheadline)
                Slider(value: $border.width, in: 0.015...0.12, step: 0.005).accessibilityLabel("Border width")
            }
            if allowCustom && border.theme == .custom {
                PhotosPicker(selection: $imported, matching: .images) { Label(loading ? "Preparing border…" : "Upload transparent PNG border", systemImage: "square.and.arrow.up") }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading)
                Button {importingFile=true} label:{Label("Choose border from Files",systemImage:"folder")}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading)
                Text("Use a square PNG with a transparent centre. Up to 10 MB; artwork is optimized for upload. Keep the middle clear.").font(.footnote)
                if border.artwork != nil { Label("Custom border ready", systemImage: "checkmark.circle").font(.footnote) }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }.fileImporter(isPresented:$importingFile,allowedContentTypes:[.png]) {result in
            do {let url=try result.get();let access=url.startAccessingSecurityScopedResource();defer{if access{url.stopAccessingSecurityScopedResource()}};let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0;guard size>0,size<=10*1024*1024 else{throw CustomerError(message:"Choose a PNG border up to 10 MB.")};let png=try MagnetBorderArtwork.prepare(Data(contentsOf:url));if border.theme == .custom {border.artwork=png;error=nil}}
            catch {self.error=error.localizedDescription}
        }.task(id: imported) {
            guard let item=imported else { return };loading=true;error=nil
            defer { loading=false }
            do {guard let data=try await item.loadTransferable(type:Data.self) else{throw CustomerError(message:"This border could not be opened.")};try Task.checkCancellation();let png=try MagnetBorderArtwork.prepare(data);try Task.checkCancellation();if border.theme == .custom {border.artwork=png}}
            catch is CancellationError {} catch {self.error=error.localizedDescription}
        }
    }
}
#if DEBUG
struct MagnetBorderPreviewPage: View {
    @State private var border = MagnetBorder(theme: .christmas, color: "#8B2536")
    var body: some View {
        NavigationStack { ScrollView { VStack(spacing: 22) {
            Image(uiImage: MagnetBorderRenderer.render(BoothJourneyArtwork.sample(), border: border, side: 900)).resizable().scaledToFit().frame(maxWidth: 440)
            MagnetBorderControls(border: $border)
            Text("Sample only · no upload, order or print is created.").font(.footnote)
        }.readableContent().padding(24) }.background(ivory).foregroundStyle(olive).navigationTitle("Make it yours") }
    }
}
#endif

extension MagnetBorderRenderer {
    static func overlay(_ border: MagnetBorder, side: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { out in draw(border, in: out.cgContext, side: side) }
    }
}
struct MagnetBorderStore {
    let directory: URL
    let eventKey: String
    private var url: URL { directory.appendingPathComponent("border-" + eventKey + ".json") }
    func load() throws -> MagnetBorder? {
        guard !eventKey.isEmpty, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(MagnetBorder.self, from: Data(contentsOf: url))
    }
    func save(_ border: MagnetBorder) throws {
        guard !eventKey.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory; var flags = URLResourceValues(); flags.isExcludedFromBackup = true; try folder.setResourceValues(flags)
        try JSONEncoder().encode(border.validated()).write(to: url, options: [.atomic, .completeFileProtection])
    }
}

struct MagnetBorderPolicy: Codable, Equatable {
    struct Custom: Codable, Equatable { var name: String; var border: MagnetBorder }
    var enabled = true
    var themes = MagnetBorderTheme.allCases.filter { $0 != .custom }
    var custom: [Custom] = []
    func permits(_ value: MagnetBorder?) -> Bool {
        guard let value, value.enabled else { return true }
        return enabled && (value.theme == .custom ? custom.contains { $0.border.artwork == value.artwork } : themes.contains(value.theme))
    }
}
enum MagnetBorderArtwork {
    static func validate(_ data: Data) throws {
        guard data.count <= 131072, data.starts(with: [137,80,78,71,13,10,26,10]), let image=UIImage(data:data)?.cgImage,
              image.width == image.height, (100...1600).contains(image.width) else { throw CustomerError(message:"Use a square PNG border with a transparent centre (128 KB after preparation).") }
        let side=100; var pixels=[UInt8](repeating:0,count:side*side*4)
        let valid=pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx=CGContext(data:raw.baseAddress,width:side,height:side,bitsPerComponent:8,bytesPerRow:side*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return false}
            ctx.draw(image,in:CGRect(x:0,y:0,width:side,height:side));return true
        }
        let covered=(35..<65).reduce(0) { n,y in n+(35..<65).filter { pixels[(y*side+$0)*4+3]>25 }.count }
        guard valid, covered <= 45 else { throw CustomerError(message:"The middle of your border must be transparent so the photo stays visible.") }
    }
    @MainActor static func prepare(_ data: Data) throws -> Data {
        guard data.count <= 10*1024*1024, data.starts(with:[137,80,78,71,13,10,26,10]), let image=UIImage(data:data),image.size.width==image.size.height else{throw CustomerError(message:"Choose a square transparent PNG border, up to 10 MB.")}
        for side in [1600,1200,900,600] {
            let size=CGFloat(min(side,Int(image.size.width*image.scale)))
            let format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=false
            let png=UIGraphicsImageRenderer(size:CGSize(width:size,height:size),format:format).pngData { _ in image.draw(in:CGRect(x:0,y:0,width:size,height:size)) }
            if png.count<=131072 {try validate(png);return png}
        }
        throw CustomerError(message:"Simplify this border artwork so it can be saved under 128 KB.")
    }
}
extension MagnetBorder {
    func payload() throws -> [String:Any] {
        try JSONSerialization.jsonObject(with:JSONEncoder().encode(validated())) as! [String:Any]
    }
}
extension PhotoDraft {
    func selectionPayload(photoID:String?=nil) throws -> [String:Any] {
        var item:[String:Any]=["photoId":photoID ?? id,"quantity":quantity,"x":x,"y":y,"zoom":zoom]
        if let border,border.enabled {item["border"]=try border.payload()}
        return item
    }
    func cropPayload() throws -> [String:Any] {
        var item:[String:Any]=["x":x,"y":y,"zoom":zoom,"border":NSNull()]
        if let border,border.enabled {item["border"]=try border.payload()}
        return item
    }
}

@MainActor struct OwnerPhotoBordersView: View {
    @ObservedObject var auth:AzureSignInModel
    let eventID:String
    @State private var policy=MagnetBorderPolicy()
    @State private var custom=MagnetBorder(theme:.custom)
    @State private var name=""
    @State private var applyAll=false
    @State private var loaded=false
    @State private var busy=false
    @State private var message:String?
    private struct Reply:Decodable {let policy:MagnetBorderPolicy}
    private var path:String {"owner/events/"+eventID+"/photo-borders"}
    var body:some View {
        ScrollView {VStack(alignment:.leading,spacing:20){
            NavigationLink {EventOverlayReviewView(eventID:eventID,owner:true,request:{data in try JSONDecoder().decode(EventBoothOverlayLibrary.self,from:await auth.authenticatedRequest(path:"owner/events/"+eventID+"/booth-overlays",method:data == nil ? "GET":"POST",data:data,headers:["Content-Type":"application/json"]))})} label:{Label("Prepare couple-approved booth designs",systemImage:"photo.artframe").frame(maxWidth:.infinity)}.buttonStyle(CustomerSecondaryButtonStyle())
            Toggle("Offer borders for event uploads",isOn:$policy.enabled)
            Text("Guests can keep their photo plain or choose the designs you enable. You can also change a border from the event photos screen.").font(.footnote)
            if policy.enabled {
                ForEach(MagnetBorderTheme.allCases.filter{$0 != .none && $0 != .custom}){theme in
                    Toggle(theme.title,isOn:Binding(get:{policy.themes.contains(theme)},set:{value in if value{policy.themes.append(theme)}else{policy.themes.removeAll{$0==theme}}}))
                }
                ForEach(policy.custom,id:\.name){item in HStack{Text(item.name);Spacer();Button("Remove"){policy.custom.removeAll{$0.name==item.name}}.buttonStyle(CustomerSecondaryButtonStyle())}}
                if policy.custom.count<4 {
                    TextField("Custom border name",text:$name).textFieldStyle(.roundedBorder)
                    MagnetBorderControls(border:$custom)
                    Button("Add to event choices") {if let border=try? custom.validated(),border.theme == .custom,!name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {policy.custom.removeAll{$0.name==name};policy.custom.append(.init(name:String(name.prefix(60)),border:border));name="";custom=MagnetBorder(theme:.custom)}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(custom.artwork==nil || name.isEmpty)
                }
            }
            Toggle("Use these choices for all my events",isOn:$applyAll)
            Text("Also sets the default for future events. Saved photo designs and paid orders keep their original borders.").font(.footnote)
            Button(busy ? "Saving…":"Save event border choices"){Task{await save()}}.buttonStyle(CustomerPrimaryButtonStyle()).disabled(!loaded || busy)
            if let message{Text(message).font(.footnote)}
        }.readableContent().padding(24).disabled(!loaded || busy)}.background(ivory).foregroundStyle(olive).navigationTitle("Photo borders")
        .task {await load()}
    }
    private func load()async {
        let account=auth.accountID
        do {let r=try JSONDecoder().decode(Reply.self,from:await auth.authenticatedRequest(path:path));guard account==auth.accountID,auth.ownerVerified else{return};policy=r.policy;loaded=true}
        catch{message="Border settings could not load. Return and try again."}
    }
    private func save()async {
        guard !busy,auth.ownerVerified else{return};busy=true;defer{busy=false};let account=auth.accountID
        do {var body=try JSONSerialization.jsonObject(with:JSONEncoder().encode(policy)) as! [String:Any];body["applyAll"]=applyAll;let data=try JSONSerialization.data(withJSONObject:body);let r=try JSONDecoder().decode(Reply.self,from:await auth.authenticatedRequest(path:path,method:"POST",data:data,headers:["Content-Type":"application/json"]));guard account==auth.accountID,auth.ownerVerified else{return};policy=r.policy;message="Event border choices saved."}
        catch{message=error.localizedDescription}
    }
}

struct EventBoothOverlay: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var border: MagnetBorder
}
struct EventBoothOverlayLibrary: Codable, Equatable {
    var eventId: String
    var eventName: String
    var configured: Bool
    var revision: Int
    var status: String
    var allowPlain: Bool
    var designs: [EventBoothOverlay]
    var approvedAt: String?
    var canApprove: Bool
    var approved: Bool { configured && status == "approved" }
    func permits(_ border: MagnetBorder?) -> Bool {
        guard approved else { return false }
        guard let border, border.enabled else { return allowPlain }
        return designs.contains { $0.border == border }
    }
    func validated(for eventID: String) throws -> Self {
        guard eventId.lowercased() == eventID.lowercased(), designs.count <= 8,
              Set(designs.map(\.id)).count == designs.count,
              designs.allSatisfy({UUID(uuidString:$0.id) != nil && !$0.name.isEmpty && $0.name.count<=60}) else {throw CustomerError(message:"The booth designs do not match this event.")}
        for design in designs {_ = try design.border.validated()}
        return self
    }
}

struct EventOverlayReviewView: View {
    let eventID: String
    var owner = false
    let request: (Data?) async throws -> EventBoothOverlayLibrary
    @State private var library: EventBoothOverlayLibrary?
    @State private var newBorder = MagnetBorder(theme:.fineLine)
    @State private var name = ""
    @State private var dirty = false
    @State private var consent = false
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        ScrollView { VStack(alignment:.leading,spacing:20) {
            Text("Made for your celebration.").brandFont(.heading,size:32,relativeTo:.title)
            Text(owner ? "Prepare this wedding’s collection. The couple approves it in their private gallery." : "Review the designs guests can choose at your wedding’s photo booth.")
            if let library {
                Label(dirty ? "Unsaved changes" : library.approved ? "Approved for this event" : "Awaiting the couple’s approval",systemImage:library.approved && !dirty ? "checkmark.seal.fill":"clock").font(.headline)
                LazyVGrid(columns:[GridItem(.adaptive(minimum:140))],spacing:16) {
                    ForEach(library.designs) { design in VStack {
                        Image(uiImage:MagnetBorderRenderer.render(BoothJourneyArtwork.sample(),border:design.border,side:300)).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:10))
                        Text(design.name).font(.headline)
                        Button("Remove design",role:.destructive){self.library?.designs.removeAll{$0.id==design.id};changed()}.buttonStyle(CustomerSecondaryButtonStyle())
                    }}
                }
                Toggle("Allow a photo without a border",isOn:Binding(get:{self.library?.allowPlain ?? true},set:{self.library?.allowPlain=$0;changed()}))
                if library.designs.count<8 {
                    Text("Add an event design").font(.headline)
                    TextField("Design name",text:$name).textFieldStyle(.roundedBorder)
                    MagnetBorderControls(border:$newBorder)
                    Button("Add this design") {add()}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !newBorder.enabled || !newBorder.isComplete)
                }
                Button("Save designs for review"){Task{await save()}}.buttonStyle(CustomerPrimaryButtonStyle()).disabled(!dirty || (!library.allowPlain && library.designs.isEmpty))
                if !owner && library.canApprove {
                    Toggle("I approve these exact designs for our event’s photo booth.",isOn:$consent)
                    Button("Approve these designs"){Task{await approve()}}.buttonStyle(CustomerPrimaryButtonStyle()).disabled(dirty || !consent || !library.configured || library.approved)
                }
                Text("Saved changes require approval again. These designs are available only at this event.").font(.footnote)
            } else if busy {ProgressView("Loading designs…")}
            if let message {Text(message).font(.footnote).accessibilityIdentifier("booth.overlays.status")}
            Button("Refresh designs"){Task{await load()}}.buttonStyle(CustomerSecondaryButtonStyle())
        }.readableContent().padding(24).disabled(busy)}.background(ivory).foregroundStyle(olive).navigationTitle("Booth designs").navigationBarTitleDisplayMode(.inline)
            .task(id:eventID){await load()}
    }
    private func changed(){dirty=true;consent=false}
    private func add(){do{_ = try newBorder.validated();let label=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(60));guard !label.isEmpty else{return};guard library?.designs.contains(where:{$0.name.lowercased()==label.lowercased()}) != true else{message="Use a different name for each design.";return};library?.designs.append(.init(id:UUID().uuidString.lowercased(),name:label,border:newBorder));name="";newBorder=MagnetBorder(theme:.fineLine);changed()}catch{message=error.localizedDescription}}
    private func load()async{guard !busy else{return};busy=true;defer{busy=false};do{let value=try await request(nil);try Task.checkCancellation();library=try value.validated(for:eventID);dirty=false;consent=false;message=nil}catch is CancellationError{}catch{message=error.localizedDescription}}
    private func post(_ action:String)async{guard !busy,let library else{return};busy=true;defer{busy=false};do{var payload:[String:Any]=["action":action,"revision":library.revision];if action=="save"{payload["allowPlain"]=library.allowPlain;payload["designs"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(library.designs))};let value=try await request(JSONSerialization.data(withJSONObject:payload));try Task.checkCancellation();self.library=try value.validated(for:eventID);dirty=false;consent=false;message=action=="approve" ? "Approved. Your booth will offer these designs." : "Saved for the couple’s review."}catch is CancellationError{}catch{message=error.localizedDescription}}
    private func save()async{await post("save")}
    private func approve()async{guard consent,!dirty else{return};await post("approve")}
}

struct BoothApprovedOverlayPicker: View {
    let library: EventBoothOverlayLibrary
    let sample: UIImage
    let choose: (MagnetBorder?) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {ScrollView {VStack(alignment:.leading,spacing:20){
            Text("Choose your keepsake.").brandFont(.heading,size:34,relativeTo:.title)
            Text("Designs chosen for \(library.eventName).")
            LazyVGrid(columns:[GridItem(.adaptive(minimum:180))],spacing:20){
                if library.allowPlain {choice("Photo only",border:nil)}
                ForEach(library.designs){design in choice(design.name,border:design.border)}
            }
        }.readableContent().padding(24)}.background(ivory).foregroundStyle(olive).navigationTitle("Your event designs").navigationBarTitleDisplayMode(.inline).toolbar{ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}}}}
    }
    private func choice(_ title:String,border:MagnetBorder?)->some View {
        Button {choose(border);dismiss()} label:{VStack(spacing:12){Image(uiImage:MagnetBorderRenderer.render(sample,border:border ?? .plain,side:400)).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:10));Label(title,systemImage:"arrow.right.circle.fill").frame(maxWidth:.infinity)}}.buttonStyle(CustomerSecondaryButtonStyle()).accessibilityIdentifier("booth.overlay.choice.\(title)")
    }
}
