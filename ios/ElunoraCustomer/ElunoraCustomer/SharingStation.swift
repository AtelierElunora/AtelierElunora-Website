import SwiftUI
import VisionKit
import Vision

@MainActor final class SharingStationModel:ObservableObject {
    @Published var photo:UIImage?
    @Published var receipt:BoothShareReceipt?
    @Published var busy=false
    @Published var error:String?
    private var generation=UUID()
    func clear(){generation=UUID();photo=nil;receipt=nil;error=nil;busy=false}
    func open(_ value:String)async {
        guard !busy else{return};clear();let current=generation
        guard let url=BoothShareReceipt.verifiedURL(value),let token=URLComponents(url:url,resolvingAgainstBaseURL:false)?.fragment?.dropFirst(6) else{error="Scan a private Atelier Elunora photo QR, not a gallery or booking link.";return}
        busy=true
        do {
            let session=URLSession(configuration:.ephemeral);defer{session.invalidateAndCancel()}
            func fetch(_ path:String,_ body:[String:String])async throws->Data {
                var request=URLRequest(url:URL(string:"https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/booth-share/"+path)!);request.httpMethod="POST";request.timeoutInterval=30;request.setValue("1",forHTTPHeaderField:"x-elunora-request");request.setValue("application/json",forHTTPHeaderField:"Content-Type");request.httpBody=try JSONSerialization.data(withJSONObject:body)
                let(data,response)=try await session.data(for:request);guard (response as? HTTPURLResponse)?.statusCode==200,data.count<=6*1024*1024 else{throw StationFailure(message:"This photo link is unavailable or expired. Check the connection and try again.")};return data
            }
            struct Access:Decodable{let expiresAt:String;let hasGIF:Bool}
            let access=try JSONDecoder().decode(Access.self,from:await fetch("access",["token":String(token)]))
            guard let expiry=CustomerDates.parse(access.expiresAt),expiry>Date() else{throw StationFailure(message:"This photo link has expired.")}
            let bytes=try await fetch("file",["token":String(token),"kind":"photo"])
            guard current==generation else{return}
            guard let image=UIImage(data:bytes) else{throw StationFailure(message:"The photo could not be opened.")}
            photo=image;receipt=BoothShareReceipt(url:url,expiresAt:expiry,hasGIF:access.hasGIF);busy=false
        }catch{guard current==generation else{return};busy=false;self.error=error.localizedDescription}
    }
}
struct PrivatePhotoScanner:UIViewControllerRepresentable {
    let found:(String)->Void;let failed:(String)->Void
    func makeCoordinator()->Coordinator{Coordinator(found:found,failed:failed)}
    func makeUIViewController(context:Context)->DataScannerViewController {
        let controller=DataScannerViewController(recognizedDataTypes:[.barcode(symbologies:[.qr])],qualityLevel:.balanced,recognizesMultipleItems:false,isGuidanceEnabled:true,isHighlightingEnabled:true);controller.delegate=context.coordinator
        do{try controller.startScanning()}catch{DispatchQueue.main.async{failed("Camera scanning is unavailable. Paste the private photo link instead.")}}
        return controller
    }
    func updateUIViewController(_ controller:DataScannerViewController,context:Context){}
    static func dismantleUIViewController(_ controller:DataScannerViewController,coordinator:Coordinator){controller.stopScanning()}
    final class Coordinator:NSObject,DataScannerViewControllerDelegate {
        let found:(String)->Void;let failed:(String)->Void;var delivered=false
        init(found:@escaping(String)->Void,failed:@escaping(String)->Void){self.found=found;self.failed=failed}
        func dataScanner(_ scanner:DataScannerViewController,didAdd addedItems:[RecognizedItem],allItems:[RecognizedItem]){for item in addedItems{if case .barcode(let code)=item,let text=code.payloadStringValue,!delivered{delivered=true;scanner.stopScanning();found(text)}}}
        func dataScanner(_ scanner:DataScannerViewController,becameUnavailableWithError error:DataScannerViewController.ScanningUnavailable){failed("Camera scanning stopped. Paste the private photo link instead.")}
    }
}
struct BoothSharingStation:View {
    @StateObject private var model=SharingStationModel()
    @State private var scanning=false
    @State private var link=""
    @State private var scanError:String?
    @Environment(\.scenePhase) private var phase
    var body:some View {
        ScrollView{VStack(spacing:20){
            BrandHeading(title:"Your moment to keep.")
            if let image=model.photo,let receipt=model.receipt {
                Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:400)
                BoothDownloadCard(receipt:receipt,photo:nil)
                Button("Next guest"){model.clear();link=""}.buttonStyle(CustomerSecondaryButtonStyle())
            }else{
                Text("Scan the private photo QR shown after your booth session. Only that photo is opened here.")
                Button("Scan photo QR"){scanning=true}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!DataScannerViewController.isSupported || !DataScannerViewController.isAvailable || model.busy)
                TextField("Or paste your private photo link",text:$link).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                Button("Open my photo"){Task{await model.open(link);link=""}}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy || link.isEmpty)
            }
            if model.busy{ProgressView("Opening your photo…")}
            if let error=model.error ?? scanError{Text(error).foregroundStyle(.red)}
            Text("This screen clears after one minute or when the app leaves the foreground. Internet is required.").font(.footnote)
        }.padding(24)}.background(ivory).foregroundStyle(olive).navigationTitle("Sharing station")
        .sheet(isPresented:$scanning){PrivatePhotoScanner(found:{value in scanning=false;Task{await model.open(value)}},failed:{value in scanError=value;scanning=false}).ignoresSafeArea()}
        .onChange(of:phase){_,value in if value != .active{scanning=false;model.clear();link=""}}
        .onDisappear{model.clear();link=""}
        .task(id:model.receipt?.url){guard model.receipt != nil else{return};do{try await Task.sleep(for:.seconds(60));model.clear();link=""}catch{}}
    }
}

struct ReviewHandoff:Decodable {
    struct Session:Decodable {struct Payload:Decodable {let token:String;let frames:[Data];let design:BoothPhotoDesign};let id:String;let payload:Payload;let frozen:Bool}
    let session:Session?
}
@MainActor final class AutomaticReviewModel:ObservableObject {
    @Published var session:ReviewHandoff.Session?
    @Published var selected=0
    @Published var design=BoothPhotoDesign()
    @Published var gif=false
    @Published var email=""
    @Published var consent=false
    @Published var receipt:BoothShareReceipt?
    @Published private(set) var approvedPhoto:UIImage?
    @Published var approved=false
    @Published var retakeRequested=false
    @Published var busy=false
    @Published var error:String?
    @Published var frozen=false
    private let auth:AzureSignInModel
    private let account:UUID?
    let eventID:String
    private let device:String
    private let pendingURL:URL
    private var generation=UUID()
    private var requestData:Data?
    #if DEBUG && targetEnvironment(simulator)
    fileprivate var visualPreview=false
    #endif
    init(auth:AzureSignInModel,eventID:String){
        self.auth=auth;self.account=auth.accountID;self.eventID=eventID
        let key="handoff-device-"+(auth.accountID?.uuidString ?? "unverified");let saved=UserDefaults.standard.string(forKey:key) ?? UUID().uuidString.lowercased();device=saved;UserDefaults.standard.set(saved,forKey:key)
        pendingURL=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Handoff-"+(auth.accountID?.uuidString ?? "unverified")+"-"+eventID+".json")
        if let data=try? Data(contentsOf:pendingURL){requestData=data;frozen=true}
    }
    #if DEBUG && targetEnvironment(simulator)
    init(previewAuth:AzureSignInModel,downloadPreview:Bool=false) {
        auth=previewAuth;account=nil;eventID="visual-preview";device="preview"
        pendingURL=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        visualPreview=true
        let format=UIGraphicsImageRendererFormat();format.scale=1
        let photo=UIGraphicsImageRenderer(size:CGSize(width:1000,height:1000),format:format).image { context in
            UIColor(red:0.78,green:0.76,blue:0.68,alpha:1).setFill();context.fill(CGRect(x:0,y:0,width:1000,height:1000))
            UIImage(systemName:"person.2.fill")?.withTintColor(UIColor(red:0.32,green:0.35,blue:0.24,alpha:1),renderingMode:.alwaysOriginal).draw(in:CGRect(x:220,y:180,width:560,height:500))
            ("SAMPLE PHOTO" as NSString).draw(in:CGRect(x:345,y:745,width:400,height:60),withAttributes:[.font:UIFont.systemFont(ofSize:30,weight:.medium),.foregroundColor:UIColor.darkGray])
        }.jpegData(compressionQuality:0.9)!
        design=BoothPhotoDesign(style:.classic,names:"Alex & Jordan",date:"October 24, 2026")
        session=ReviewHandoff.Session(id:"sample",payload:.init(token:"preview",frames:[photo,photo,photo],design:design),frozen:false)
        if downloadPreview {
            approvedPhoto=BoothPhotoRenderer.render(UIImage(data:photo)!,design:design)
            receipt=BoothShareReceipt(url:URL(string:"https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/booth-share#token="+String(repeating:"a",count:43))!,expiresAt:Date().addingTimeInterval(14*86400),hasGIF:false)
            approved=true
        }
    }
    #endif
    func hide(){
        generation=UUID()
        // An acknowledged session must not reappear from its saved approval after foregrounding.
        if approved {
            clear()
            if approved { receipt=nil;approvedPhoto=nil;session=nil;email="";consent=false;return }
        }
        session=nil;receipt=nil;approvedPhoto=nil;approved=false;email="";consent=false;design=BoothPhotoDesign()
    }
    private var usable:Bool{auth.accountID==account && account != nil && auth.boothEnabled}
    private func call(_ body:[String:Any])async throws->Data {
        guard usable else{throw StationFailure(message:"Sign in as the paired owner again.")}
        let revision=generation
        let data=try await auth.authenticatedRequest(path:"owner/events/"+eventID+"/handoff",method:"POST",data:JSONSerialization.data(withJSONObject:body.merging(["deviceId":device]){_,new in new}),headers:["Content-Type":"application/json"])
        guard usable,revision==generation else{throw CancellationError()};return data
    }
    func pair()async throws{_ = try await call(["action":"pair"])}
    func poll()async {
        guard usable,!busy,session==nil,!approved,!retakeRequested else{return}
        if requestData != nil{await approve();return}
        busy=true;defer{busy=false}
        do{let value=try JSONDecoder().decode(ReviewHandoff.self,from:await call(["action":"poll"]));session=value.session;selected=0;gif=false;if let s=value.session{design=s.payload.design;frozen=s.frozen};error=nil}catch{self.error=error.localizedDescription}
    }
    func approve()async {
        guard usable,!busy else{return};busy=true;defer{busy=false}
        do {
            if requestData==nil {
                guard let session else{return}
                var body:[String:Any]=["action":"approve","sessionId":session.id]
                if session.frozen{body["retry"]=true}
                else {
                    guard session.payload.frames.indices.contains(selected),let image=UIImage(data:session.payload.frames[selected]),let jpeg=BoothPhotoRenderer.render(image,design:design).jpegData(compressionQuality:0.9),jpeg.count<=4_194_304 else{throw StationFailure(message:"The selected photo could not be prepared.")}
                    body["jpeg"]=jpeg.base64EncodedString();body["token"]=session.payload.token
                    if gif,session.payload.frames.count==3{let photos=session.payload.frames.map{BoothSessionPhoto(id:UUID(),jpeg:$0,isTest:false)};body["gif"]=try BoothGIFRenderer.make(photos:photos,design:design).base64EncodedString()}
                    if !email.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty{let contact=try BoothContact.validated(channel:"email",recipient:email,consent:consent);body["contact"]=["channel":contact.channel,"recipient":contact.recipient,"consent":contact.consent]}
                }
                let data=try JSONSerialization.data(withJSONObject:body);try data.write(to:pendingURL,options:[.atomic,.completeFileProtection]);var url=pendingURL;var flags=URLResourceValues();flags.isExcludedFromBackup=true;try url.setResourceValues(flags);requestData=data;frozen=true
            }
            guard let data=requestData,let body=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{return}
            let reply=try JSONSerialization.jsonObject(with:await call(body)) as? [String:Any]
            guard let result=reply?["receipt"] as? [String:Any],result["received"] as? Bool==true else{throw StationFailure(message:"Approval unconfirmed. Retry the saved approval.")}
            // Render exactly the bytes acknowledged by this saved approval, never a later selection.
            approvedPhoto=(body["jpeg"] as? String).flatMap{Data(base64Encoded:$0)}.flatMap{UIImage(data:$0)}
            receipt=(result["sharing"] as? [String:Any]).flatMap{BoothShareReceipt.parse($0)};approved=true;email="";consent=false;error=nil
        }catch{self.error=error.localizedDescription}
    }
    func decline()async {
        guard !busy,!frozen,let session else{return};busy=true
        do{_ = try await call(["action":"decline","sessionId":session.id]);clear();retakeRequested=true}catch{self.error=error.localizedDescription};busy=false
    }
    func clear(){guard approved || !frozen else{return};do{if FileManager.default.fileExists(atPath:pendingURL.path){try FileManager.default.removeItem(at:pendingURL)}}catch{self.error="Could not clear this session. Retry Next guest.";return};requestData=nil;session=nil;receipt=nil;approvedPhoto=nil;approved=false;retakeRequested=false;frozen=false;gif=false;email="";consent=false;error=nil}
}
@MainActor struct AutomaticReviewStation:View {
    @ObservedObject var auth:AzureSignInModel
    @StateObject private var model:AutomaticReviewModel
    @Environment(\.scenePhase) private var phase
    @State private var paired=false
    @State private var pairingError:String?
    @State private var editing=false
    @State private var downloadReset=UUID()
    @State private var guestPrivacyShield=false
    @State private var emailExpanded=false
    @State private var returnSeconds=60
    init(auth:AzureSignInModel,eventID:String){self.auth=auth;_model=StateObject(wrappedValue:AutomaticReviewModel(auth:auth,eventID:eventID))}
    #if DEBUG && targetEnvironment(simulator)
    init(previewAuth:AzureSignInModel,downloadPreview:Bool=false){self.auth=previewAuth;_model=StateObject(wrappedValue:AutomaticReviewModel(previewAuth:previewAuth,downloadPreview:downloadPreview));_paired=State(initialValue:true)}
    #endif
    var body:some View {
        ScrollView{VStack(spacing:20){
            BrandHeading(title:model.approved ? "A moment, made yours." : model.session == nil ? "Your photo belongs here." : "Make it a keeper.")
            BoothJourneySteps(selected:model.approved ? 2:1)
            if paired,!guestPrivacyShield {Label("Sharing iPad",systemImage:"ipad.landscape").font(.caption.weight(.semibold)).padding(.horizontal,16).padding(.vertical,8).background(olive.opacity(0.08),in:Capsule())}
            if guestPrivacyShield {Label("Session saved privately",systemImage:"lock.shield").font(.headline);Text("Open Owner controls to resume this sharing station. No guest photo or email is shown while it is paused.")}
            else if !paired {Button("Connect to this event"){Task{do{try await model.pair();paired=true;pairingError=nil}catch{pairingError=error.localizedDescription}}}.buttonStyle(CustomerSecondaryButtonStyle())}
            else if model.retakeRequested {Image(systemName:"camera.rotate").font(.system(size:48,weight:.light));Text("Let’s try another moment.").font(.title2);Text("Return to the camera iPad and tap to begin. Nothing from this session was approved.").multilineTextAlignment(.center);Text("Ready for the next guest in \(returnSeconds) seconds.").font(.footnote);Button {model.clear()} label:{Label("Next guest",systemImage:"arrow.right").frame(maxWidth:.infinity)}.buttonStyle(CustomerPrimaryButtonStyle())}
            else if model.approved {
                Label("Photo approved & saved",systemImage:"checkmark.seal.fill").font(.headline)
                Text("Scan below to take your photo with you. The attendant can help with your magnet.").multilineTextAlignment(.center)
                if let receipt=model.receipt {BoothDownloadCard(receipt:receipt,photo:model.approvedPhoto)}
                else {Text("Your download link needs attention. Ask the attendant.")}
                Button {model.clear()} label:{Label("Done · Next guest",systemImage:"arrow.right").frame(maxWidth:.infinity)}.buttonStyle(CustomerPrimaryButtonStyle()).accessibilityIdentifier("booth.nextGuest")
                Button {downloadReset=UUID()} label:{Label("Keep this code on screen longer",systemImage:"clock.arrow.circlepath").frame(maxWidth:.infinity)}.buttonStyle(CustomerSecondaryButtonStyle())
                Text("Clears for the next guest in \(returnSeconds) seconds. Scanned links keep working until their expiry date.").font(.footnote).multilineTextAlignment(.center)
            }else if let session=model.session {
                if session.payload.frames.indices.contains(model.selected),let image=UIImage(data:session.payload.frames[model.selected]) {
                    BoothDesignPreview(image:image,design:model.design,guides:false).frame(maxHeight:340)
                    if session.payload.frames.count==3 {Picker("Favourite photo",selection:$model.selected){ForEach(0..<3,id:\.self){Text("Photo \($0+1)").tag($0)}}.pickerStyle(.segmented).disabled(model.frozen)}
                    Button {editing=true} label:{Label("Adjust crop & finish",systemImage:"crop.rotate").frame(maxWidth:.infinity)}.buttonStyle(CustomerSecondaryButtonStyle()).controlSize(.large).disabled(model.frozen)
                    if session.payload.frames.count==3{Toggle("Include animated keepsake",isOn:$model.gif).disabled(model.frozen)}
                }
                DisclosureGroup(isExpanded:$emailExpanded) {
                VStack(alignment:.leading,spacing:10){
                    Text("Optional · You can also scan the download QR after approval.").font(.footnote)
                    TextField("you@example.com",text:$model.email)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.emailAddress).padding(14)
                        .background(.white,in:RoundedRectangle(cornerRadius:12))
                        .overlay(RoundedRectangle(cornerRadius:12).stroke(olive.opacity(0.45)))
                        .accessibilityLabel("Email address for your private photo invitation")
                        .disabled(model.frozen)
                    Toggle("Send my private photo invitation to this email",isOn:$model.consent).disabled(model.frozen)
                }.padding(.top,12)
                } label:{Label("Email me a copy · optional",systemImage:"envelope").font(.headline)}
                    .padding(18).background(.white.opacity(0.65),in:RoundedRectangle(cornerRadius:18))

                Button {Task{await model.decline()}} label:{Label("Retake on the capture iPad",systemImage:"camera.rotate").frame(maxWidth:.infinity)}
                    .buttonStyle(CustomerSecondaryButtonStyle()).controlSize(.large).disabled(model.busy || model.frozen)
            }else{
                VStack(spacing:22){
                    Image(systemName:"photo.on.rectangle.angled").font(.system(size:64,weight:.ultraLight)).accessibilityHidden(true)
                    Text("Take your photo on the camera iPad.").brandFont(.heading,size:30,relativeTo:.title2).multilineTextAlignment(.center)
                    Text("It will appear here automatically. Then choose your favourite, make it yours and scan to download.").multilineTextAlignment(.center)
                    Label("Ready for your next moment",systemImage:"checkmark.circle.fill").font(.subheadline)
                }.padding(32).frame(maxWidth:.infinity).background(.white.opacity(0.6),in:RoundedRectangle(cornerRadius:24))
            }
            if model.busy{ProgressView()}
            if let error=model.error ?? pairingError{Text(error).foregroundStyle(.red)}
        }.frame(maxWidth:model.approved ? 780:640).padding(24).frame(maxWidth:.infinity)}.buttonStyle(CustomerSecondaryButtonStyle()).background(ivory).foregroundStyle(olive).navigationTitle("Guest review")
        .safeAreaInset(edge:.bottom) {
            if paired,!guestPrivacyShield,model.session != nil,!model.approved,!model.retakeRequested {
                Button {Task{await model.approve()}} label:{Label(model.frozen ? "Retry saved approval":"Keep photo",systemImage:"checkmark.circle.fill").frame(maxWidth:.infinity)}
                    .buttonStyle(CustomerPrimaryButtonStyle()).disabled(model.busy)
                    .padding(20).frame(maxWidth:680).frame(maxWidth:.infinity).background(ivory)
            }
        }
        .sheet(isPresented:$editing){if let session=model.session,session.payload.frames.indices.contains(model.selected),let image=UIImage(data:session.payload.frames[model.selected]){BoothDesignEditor(image:image,initial:model.design,owner:false){model.design=$0;editing=false}}}
        .task(id:phase){
            #if DEBUG && targetEnvironment(simulator)
            if model.visualPreview{return}
            #endif
            guard phase == .active else{return};while !Task.isCancelled{if paired,!guestPrivacyShield{await BoothStationPresence.ping(auth:auth,eventID:model.eventID,role:"sharing")};do{try await Task.sleep(for:.seconds(15))}catch{return}}
        }
        .task(id: "\(model.approved)-\(model.retakeRequested)-\(model.receipt?.url.absoluteString ?? "none")-\(downloadReset)-\(phase == .active)") {
            guard phase == .active,model.approved || model.retakeRequested else{return}
            returnSeconds=model.approved ? 60:10
            while returnSeconds>0 {
                do{try await Task.sleep(for:.seconds(1))}catch{return}
                guard !Task.isCancelled,phase == .active,model.approved || model.retakeRequested else{return}
                returnSeconds-=1
            }
            model.clear();emailExpanded=false
        }
        .onChange(of:model.session?.id){_,_ in emailExpanded=false}
        .onDisappear{model.hide()}
        .onChange(of:auth.accountID){_,_ in paired=false;model.hide()}
        .onChange(of:phase){_,value in if value != .active{if !model.approved,(model.session != nil || model.frozen){guestPrivacyShield=true};editing=false;model.hide()}}
        .task{
            #if DEBUG && targetEnvironment(simulator)
            if model.visualPreview{return}
            #endif
            do{try await model.pair();paired=true}catch{pairingError=error.localizedDescription};while !Task.isCancelled {if paired,phase == .active,!guestPrivacyShield{await model.poll()};do{try await Task.sleep(for:.seconds(2))}catch{return}}}
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor struct SharingReviewPreview:View {
    @StateObject private var fonts=BrandFontStore()
    @StateObject private var auth=AzureSignInModel()
    var downloadPreview=false
    var body:some View {
        NavigationStack {
            AutomaticReviewStation(previewAuth:auth,downloadPreview:downloadPreview)
                .toolbar {ToolbarItem(placement:.topBarTrailing){Button("Owner controls",systemImage:"lock.shield"){}.buttonStyle(CustomerSecondaryButtonStyle())}}
        }.environmentObject(fonts)
    }
}
#endif
