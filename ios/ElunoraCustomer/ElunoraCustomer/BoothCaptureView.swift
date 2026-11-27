import SwiftUI
import UIKit
import AVFoundation
import CoreText
import Combine
import PhotosUI
import CoreImage.CIFilterBuiltins

private enum Atelier {
    static let olive = Color(red: 74/255, green: 75/255, blue: 54/255)
    static let cream = Color(red: 244/255, green: 242/255, blue: 239/255)
    static let ivory = Color(red: 231/255, green: 229/255, blue: 217/255)
    static let sand = Color(red: 214/255, green: 210/255, blue: 188/255)
    static let gold = Color(red: 177/255, green: 154/255, blue: 115/255)
}

private struct AtelierButton: ButtonStyle {
    var secondary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded)).tracking(0.3)
            .padding(.horizontal, 28).padding(.vertical, 17)
            .frame(minHeight: 56)
            .foregroundStyle(secondary ? Atelier.olive : Atelier.cream)
            .background(secondary ? Atelier.cream : Atelier.olive)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Atelier.olive.opacity(secondary ? 0.3 : 0), lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct BoothCaptureView: View {
    @ObservedObject var capture: CaptureModel
    @Binding var locked: Bool
    let requestUnlock: () -> Void
    let closeBooth: () -> Void
    var heartbeat:(() async -> Void)?=nil
    var readinessAuth:AzureSignInModel?=nil
    var supportsLock = true
    @StateObject private var cameras = CameraDiscovery()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSetup = false
    @State private var showingDesign = false
    @State private var showingOverlayChooser=false
    @State private var overlayChosen=false
    @State private var guestBorder:MagnetBorder?
    @AppStorage("boothGIFEnabled") private var gifEnabled = true
    @State private var presets: [WeddingBoothPreset] = []
    @State private var presetTitle = ""
    @State private var presetNotice: String?
    @State private var presetsLoaded = false
    @AppStorage("boothAutomaticHandoff") private var configuredAutomaticHandoff=false
    private var automaticHandoff:Bool {
        #if DEBUG && targetEnvironment(simulator)
        if simulatedCapture {return false}
        #endif
        return configuredAutomaticHandoff
    }
    @State private var border = MagnetBorder.plain
    @State private var artwork: Data?
    private var borderStore: MagnetBorderStore { MagnetBorderStore(directory: overlayStore.directory, eventKey: capture.artworkKey) }
    @State private var artworkItem: PhotosPickerItem?
    @State private var artworkError: String?
    @AppStorage("boothPhotoFilter") private var photoFilter = "original"
    @AppStorage("boothOverlayEvent") private var overlayEvent = ""
    @AppStorage("boothOverlayStyle") private var overlayStyle = "none"
    @AppStorage("boothOverlayNames") private var overlayNames = ""
    @AppStorage("boothOverlayDate") private var overlayDate = ""
    @State private var showingCamera = false
    @AppStorage("boothThreePhotoSession") private var threePhotoSession = true
    @State private var requestingCamera = false
    @State private var cameraError: String?
    @AppStorage("boothWelcomeEnabled") private var welcomeEnabled = true
    @AppStorage("boothWelcomeHeading") private var welcomeHeading = "A moment to keep."
    #if DEBUG && targetEnvironment(simulator)
    var simulatedCapture = false
    #endif
    @State private var completionReset = UUID()
    @State private var returnSeconds = 0
    @State private var contactExpanded = false
    @State private var guestPrivacyShield=false
    @State private var guestStarted = false
    @State private var guestComplete = false
    @State private var printerChecked = false
    @State private var testPhotoChecked = false
    @State private var testMode = false
    @State private var useCanon = false
    @AppStorage("captureCountdownSeconds") private var countdownSeconds = 5
    @AppStorage("captureFrontCamera") private var frontCamera = true
    @StateObject private var countdown = CaptureCountdown()
    @State private var preparingCapture = false
    @State private var prepareTask: Task<Void, Never>?
    @State private var captureAttempt = UUID()
    private var captureLocked: Bool { preparingCapture || countdown.isRunning || requestingCamera || showingCamera }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    header
                    Rectangle().fill(Atelier.sand).frame(height: 1).padding(.top, 24)
                    VStack(spacing: 22) {
                        eventBadge.padding(.top, 28)
                        sessionProgress
                        VStack(spacing: 10) {
                            Text(journey.title)
                                .brandFont(.heading, size: 48, relativeTo: .largeTitle).multilineTextAlignment(.center)
                            Text(journey.message)
                                .font(.body).multilineTextAlignment(.center).frame(maxWidth: 570)
                        }
                        if !automaticHandoff {sessionChoices}
                        if capture.pending != nil || capture.sessionPhotos.isEmpty || capture.sessionPhotos.count < 3 {
                            photoStage(maxHeight:geometry.size.height > 800 ? 400:280)
                        }
                        if let gif = capture.pending?.gif {
                            BoothGIFPreview(data: gif).frame(width: 240, height: 240).accessibilityLabel("Your three-photo animated keepsake")
                        }
                        if capture.sessionPhotos.count == 3, capture.pending != nil, capture.sharingAvailable {
                            Toggle("Include an animated keepsake", isOn: Binding(get: { capture.pending?.gif != nil }, set: { _ = capture.setAnimation($0) }))
                                .frame(maxWidth: 460).disabled(capture.busy || capture.pending?.attempted == true)
                            Text("A looping GIF of your three photos. Your chosen still photo is the one printed.").font(.footnote).multilineTextAlignment(.center)
                        }
                        VStack(spacing: 16) {
                            if capture.busy {
                                ProgressView("Sending your memory…").tint(Atelier.olive)
                            }
                            if automaticHandoff {
                                if capture.pending != nil {Button {Task{await sendToSharingStation()}} label:{Label(capture.busy ? "Sending to sharing iPad…" : "Retry handoff",systemImage:"arrow.right.circle").frame(maxWidth:.infinity)}.buttonStyle(AtelierButton()).disabled(capture.busy)} else {actions}
                            } else {if capture.pending == nil,capture.sessionPhotos.count < 3 {actions};contactEntry}
                            if useCanon {
                                Text(cameras.status).font(.callout).multilineTextAlignment(.center)
                                if cameras.liveViewRunning {
                                    Button("Stop live view") { cameras.stopLiveView() }.buttonStyle(CustomerSecondaryButtonStyle())
                                }
                                Button("Use iPad camera") { cameras.stop(); useCanon = false }.buttonStyle(CustomerSecondaryButtonStyle())
                                    .disabled(capture.busy)
                            }
                            if !locked || capture.pending?.attempted == true {
                                Text(capture.notice).font(.callout).multilineTextAlignment(.center)
                                    .frame(maxWidth:650).fixedSize(horizontal:false,vertical:true)
                                    .accessibilityAddTraits(.updatesFrequently)
                            }
                        }
                        footer.padding(.top, 12)
                    }
                }
                .padding(.horizontal, geometry.size.width > 650 ? 44 : 22)
                .padding(.vertical, 26).frame(maxWidth: 1040)
                .frame(maxWidth: .infinity)
            }
            .background(Atelier.cream.ignoresSafeArea())
            .foregroundStyle(Atelier.olive)
        }
        .accessibilityHidden(showGuestWelcome || (guestPrivacyShield && locked))
        .safeAreaInset(edge:.bottom) {
            if !automaticHandoff,capture.pending != nil,!guestPrivacyShield,!captureLocked {
                actions.padding(.horizontal,24).padding(.vertical,14).frame(maxWidth:.infinity)
                    .background(Atelier.cream.shadow(color:Atelier.olive.opacity(0.12),radius:12,y:-3))
            }
        }
        .overlay {
            if guestPrivacyShield && locked {
                ZStack{Atelier.cream.ignoresSafeArea();VStack(spacing:24){Image(systemName:"lock.shield").font(.largeTitle);Text("This session is saved privately.").font(.title2);Text("Ask the attendant to open owner controls and finish the saved session.").multilineTextAlignment(.center);Button("Owner controls",action:requestUnlock).buttonStyle(CustomerPrimaryButtonStyle())}.padding(32).foregroundStyle(Atelier.olive)}
            }else if showGuestWelcome {
                guestWelcome
            }
        }
        .task(id: completionKey) {
            guard guestComplete || capture.delivery != nil, !captureLocked, scenePhase == .active,
                  capture.pending == nil, !capture.sessionActive, !capture.busy else { return }
            returnSeconds = automaticHandoff ? 10 : 60
            while returnSeconds > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled, capture.pending == nil, !capture.sessionActive, !capture.busy else { return }
                returnSeconds -= 1
            }
            resetForNextGuest()
        }
        .sheet(isPresented:$showingOverlayChooser,onDismiss:{if overlayChosen{overlayChosen=false;beginCapture(overlayConfirmed:true)}}){if let library=capture.overlayLibrary,library.approved {BoothApprovedOverlayPicker(library:library,sample:BoothJourneyArtwork.sample()){choice in guard library.eventId==capture.artworkEventID,library.permits(choice) else{return};guestBorder=choice;overlayChosen=true}}}
        .sheet(isPresented: $showingDesign) {
            if let photo = capture.pending, let image = UIImage(data: photo.originalJPEG ?? photo.jpeg) {
                BoothDesignEditor(image: image, initial: photo.design ?? currentDesign, owner: !locked) { design in
                    if capture.applyDesign(design) { showingDesign = false }
                }
            }
        }
        .onChange(of:capture.sessionPhotos.count){_,count in if automaticHandoff,count==3,capture.pending==nil,let first=capture.sessionPhotos.first{_ = capture.chooseFavorite(first.id)}}
        .onChange(of: capture.pending?.requestId) { _, id in
            if id != nil,automaticHandoff {Task{await sendToSharingStation()}}
            else if id != nil, capture.pending?.attempted != true {
                if capture.pending?.originalJPEG == nil, (currentDesign.style != .none || currentDesign.filter != .original || currentDesign.artwork != nil || currentDesign.border != nil) { _ = capture.applyDesign(currentDesign) }
                if gifEnabled, capture.sharingAvailable, capture.sessionPhotos.count == 3 { _ = capture.setAnimation(true) }
            }
        }
        .onReceive(cameras.$receivedImage) { image in
            guard let image else { return }
            // Published emits before storage changes; consume on the next actor turn.
            Task { @MainActor in
                guard cameras.receivedImage === image, capture.canCapture else { return }
                if capture.acceptPhoto(image) { cameras.consumeImage() }
            }
        }
        .onChange(of: cameras.ready) { _, ready in
            if !ready { cancelCountdown(); useCanon = false }
        }
        .sheet(isPresented: $showingSetup) { if !locked { setupSheet.interactiveDismissDisabled(captureLocked) } }
        .onChange(of: locked) { _, value in if value { showingSetup = false } }
        .fullScreenCover(isPresented: $showingCamera) {
            IPadCamera(seconds: CaptureCountdown.validatedDelay(countdownSeconds), frontCamera: frontCamera, eventCaption: weddingCaption,
                       count: capture.sessionActive ? max(1, 3 - capture.sessionPhotos.count) : 1,
                       onPhoto: { capture.acceptPhoto($0) }) {
                showingCamera = false
            }.ignoresSafeArea()
        }
        .alert("Camera unavailable", isPresented: Binding(get: { cameraError != nil }, set: { if !$0 { cameraError = nil } })) {
            Button("OK", role: .cancel) { cameraError = nil }
            if !locked { Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } }
        } message: { Text(cameraError ?? "Please try again.") }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { completionReset=UUID();contactExpanded=false;cancelCountdown(); showingCamera = false;capture.protectGuestPrivacy();guestStarted=false;guestComplete=false;if capture.pending != nil || capture.sessionActive || capture.delivery != nil{guestPrivacyShield=true} }
            if phase == .background { cameras.stop(); if supportsLock { locked = true }; showingSetup = false }
        }
        .task(id:scenePhase){guard scenePhase == .active,let heartbeat else{return};while !Task.isCancelled {await heartbeat();do{try await Task.sleep(for:.seconds(15))}catch{return}}}
        .onDisappear { cancelCountdown(); cameras.stop() }
        .onChange(of:locked){_,value in if !value{guestPrivacyShield=false}}
        .onAppear {if locked,(capture.pending != nil || capture.sessionActive){guestPrivacyShield=true};if automaticHandoff,capture.pending != nil{Task{await sendToSharingStation()}};artwork=try? overlayStore.load();border=(try? borderStore.load()) ?? .plain;photoFilter=UserDefaults.standard.string(forKey:"boothFilter-"+capture.artworkKey) ?? "original"}
        .onChange(of:border){_,value in do {try borderStore.save(value)} catch {artworkError="Could not save the border. Try again before opening the booth."}}
        .onChange(of:photoFilter){_,value in UserDefaults.standard.set(value,forKey:"boothFilter-"+capture.artworkKey)}
        .onChange(of:artworkItem){_,item in Task {
            guard let item,capture.pending==nil,!capture.sessionActive else{return};let key=capture.artworkKey
            do {guard let data=try await item.loadTransferable(type:Data.self) else{throw StationFailure(message:"The artwork could not be opened.")};let png=try BoothArtworkStore.prepare(data)
                guard key==capture.artworkKey,capture.pending==nil,!capture.sessionActive else{return};try overlayStore.save(png);artwork=png;artworkError=nil
            }catch{artworkError=error.localizedDescription};artworkItem=nil
        }}
        .onChange(of: showingSetup) { _, open in if open { resetDesignForEvent(); loadPresets() } }
        .onChange(of: capture.eventName) { _, _ in
            resetDesignForEvent()
            guestStarted = false; guestComplete = false; printerChecked = false; testPhotoChecked = false
        }
        .overlay {
            if countdown.isRunning || preparingCapture {
                ZStack {
                    Atelier.cream.opacity(0.96).ignoresSafeArea()
                    VStack(spacing: 24) {
                        Text("ATELIER ELUNORA").brandFont(.emphasis, size: 26, relativeTo: .title2).tracking(3)
                        Text(weddingCaption).font(.title2).multilineTextAlignment(.center).padding(.horizontal)
                        Text(preparingCapture ? "Getting ready…" : "A moment to keep.")
                            .font(.custom("EdwardianScriptITCPro-Regular", size: 48))
                        if let remaining = countdown.remaining {
                            Text(String(remaining)).font(.system(size: 128, weight: .light, design: .rounded))
                                .monospacedDigit().accessibilityLabel("Photo in \(remaining) seconds")
                                .accessibilityAddTraits(.updatesFrequently)
                        } else { ProgressView() }
                        Text("Look at the camera and smile.")
                        Button("Cancel") { cancelCountdown() }.buttonStyle(AtelierButton(secondary: true))
                    }.foregroundStyle(Atelier.olive)
                }
            }
        }
    }

    @ViewBuilder private func deliveryCard(_ delivery: BoothDelivery) -> some View {
        VStack(spacing: 16) {
            if let receipt = delivery.receipt, receipt.usable {
                BoothDownloadCard(receipt: receipt, photo: UIImage(data: delivery.photo))
            } else {
                Text("Your photo is saved. Please ask the attendant if you need help receiving it.").font(.footnote).multilineTextAlignment(.center)
            }
            if delivery.receipt?.usable == true {
                Text("Scan before the next guest. A scanned link keeps working until its expiry date.")
                    .font(.footnote).multilineTextAlignment(.center)
            }
        }
    }
    private var presetSection: some View {
        Section("Wedding booth presets") {
            HStack {
                Button("Classic wedding") { applyPreset(.classic) }.buttonStyle(CustomerSecondaryButtonStyle())
                Spacer()
                Button("Simple keepsake") { applyPreset(.simple) }.buttonStyle(CustomerSecondaryButtonStyle())
            }.buttonStyle(CustomerSecondaryButtonStyle())
            ForEach(presets) { preset in
                HStack {
                    Button { applyPreset(preset) } label: { Label(preset.title, systemImage: "sparkles") }.buttonStyle(CustomerSecondaryButtonStyle())
                    Spacer()
                    Button(role: .destructive) { removePreset(preset) } label: { Image(systemName: "trash") }.buttonStyle(CustomerSecondaryButtonStyle()).accessibilityLabel("Delete preset \(preset.title)")
                }
            }
            TextField("Name this setup", text: $presetTitle).onChange(of: presetTitle) { _, value in presetTitle = String(value.prefix(60)) }
            Button("Save current setup as a preset", action: savePreset).buttonStyle(CustomerSecondaryButtonStyle()).disabled(!presetsLoaded || presetTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || presets.count >= 20)
            if let presetNotice { Text(presetNotice).font(.footnote) }
            Text("Presets save the overlay style, welcome screen, countdown, camera choice, and session options. Couple names, dates, event connections, and guest photos are kept separate.").font(.footnote)
        }.disabled(capture.pending != nil || capture.sessionActive || capture.busy || captureLocked)
    }
    private func loadPresets() {
        do { presets = try capture.presetStore.load(); presetsLoaded = true }
        catch { presetsLoaded = false; presetNotice = error.localizedDescription }
    }
    private func applyPreset(_ value: WeddingBoothPreset) {
        guard !locked, capture.pending == nil, !capture.sessionActive, !capture.busy, !captureLocked else { return }
        resetDesignForEvent(); overlayStyle = value.style.rawValue
        welcomeHeading = value.heading; welcomeEnabled = value.welcome
        countdownSeconds = value.countdown; frontCamera = value.frontCamera
        threePhotoSession = value.threePhotos; gifEnabled = value.animation
        presetNotice = "Applied \(value.title). Enter or check this event’s couple names and date."
    }
    private func savePreset() {
        let value = WeddingBoothPreset(id: UUID(), title: presetTitle.trimmingCharacters(in: .whitespacesAndNewlines), style: BoothOverlayStyle(rawValue: overlayStyle) ?? .none, heading: String(welcomeHeading.prefix(100)), countdown: CaptureCountdown.validatedDelay(countdownSeconds), frontCamera: frontCamera, threePhotos: threePhotoSession, animation: gifEnabled, welcome: welcomeEnabled)
        do { let list = presets + [value]; try capture.presetStore.save(list); presets = list; presetTitle = ""; presetNotice = "Preset saved on this device." }
        catch { presetNotice = error.localizedDescription }
    }
    private func removePreset(_ value: WeddingBoothPreset) {
        do { let list = presets.filter { $0.id != value.id }; try capture.presetStore.save(list); presets = list; presetNotice = "Preset removed." }
        catch { presetNotice = error.localizedDescription }
    }

    private func resetDesignForEvent() {
        artwork = try? overlayStore.load()
        guard overlayEvent != capture.designEventKey else { return }
        border=(try? borderStore.load()) ?? .plain
        photoFilter="original"
        overlayEvent = capture.designEventKey; overlayStyle = "none"; overlayNames = ""; overlayDate = ""
    }
    private var overlayStore: BoothArtworkStore {BoothArtworkStore(directory:capture.presetStore.url.deletingLastPathComponent(),eventKey:capture.artworkKey)}
    private var currentDesign: BoothPhotoDesign {
        if let saved=capture.pending?.design{return saved}
        if capture.sessionActive,let saved=capture.sessionDesign{return saved}
        if locked,capture.overlayLibrary?.configured == true {return BoothPhotoDesign(names:overlayNames,date:overlayDate,filter:BoothFilter(rawValue:photoFilter) ?? .original,border:guestBorder)}
        guard !capture.designEventKey.isEmpty, overlayEvent == capture.designEventKey else { return BoothPhotoDesign() }
        return BoothPhotoDesign(style: BoothOverlayStyle(rawValue: overlayStyle) ?? .none, names: overlayNames, date: overlayDate, filter: BoothFilter(rawValue:photoFilter) ?? .original, artwork:artwork, border:border.enabled ? border : nil)
    }
    private var showGuestWelcome:Bool {
        ((locked && welcomeEnabled) || capture.delivery != nil || guestComplete) && capture.pending == nil && !capture.sessionActive && !guestStarted && !captureLocked
    }
    private var journey: BoothGuestJourney {
        BoothGuestJourney(hasPhoto:capture.pending != nil, choosingFavorite:capture.pending == nil && !capture.sessionPhotos.isEmpty,
                          attempted:capture.pending?.attempted == true, busy:capture.busy, handoff:automaticHandoff)
    }
    private var completionKey:String {
        "\(guestComplete)-\(capture.delivery?.savedAt.timeIntervalSince1970 ?? 0)-\(completionReset)-\(scenePhase == .active)-\(captureLocked)"
    }
    private var sessionProgress: some View { BoothJourneySteps(selected:journey.step,handoff:automaticHandoff) }
    private func resetForNextGuest() {
        guard capture.finishGuestDisplay() else{return}
        guestStarted=false;guestComplete=false;contactExpanded=false;returnSeconds=0;guestBorder=nil
    }
    private func startGuest() {
        guard capture.connected, capture.canCapture, !capture.sessionActive, !captureLocked else{return}
        guestStarted=true;guestComplete=false;contactExpanded=false
        beginCapture()
    }
    private var weddingNames:String {
        let names=currentDesign.names.trimmingCharacters(in:.whitespacesAndNewlines)
        return names.isEmpty ? (capture.eventName.isEmpty ? "Your celebration" : capture.eventName) : names
    }
    private var weddingCaption:String {
        [weddingNames,currentDesign.date.trimmingCharacters(in:.whitespacesAndNewlines)].filter{!$0.isEmpty}.joined(separator:" · ")
    }
    private func sendToSharingStation() async {
        await capture.handoff(design:currentDesign)
        if capture.pending == nil && capture.canCapture {guestStarted=false;guestComplete=true}
    }
    private var guestWelcome: some View {
        WeddingGuestScreen(names:weddingNames,date:currentDesign.date,heading:welcomeHeading,
                           complete:guestComplete || capture.delivery != nil,handoff:automaticHandoff,
                           ready:capture.connected && capture.canCapture,owner:requestUnlock,begin:{
            if guestComplete || capture.delivery != nil { resetForNextGuest() } else { startGuest() }
        }) {
            if let delivery=capture.delivery{deliveryCard(delivery)}
            if guestComplete || capture.delivery != nil {
                Text("Welcome screen returns in \(returnSeconds) seconds.").font(.footnote).monospacedDigit()
                if capture.delivery?.receipt?.usable == true {
                    Button { completionReset=UUID() } label:{Label("Give me more time to scan",systemImage:"clock.arrow.circlepath")}.buttonStyle(AtelierButton(secondary:true))
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 18) {
            HStack {
                Label(locked ? "ATELIER ELUNORA" : (testMode ? "TEST EXPERIENCE" : (useCanon ? "CANON · EXPERIMENTAL" : "IPAD CAMERA")), systemImage: testMode ? "sparkles" : "camera")
                    .font(.caption2.weight(.semibold)).tracking(1.4)
                Spacer()
                Button { if locked { requestUnlock() } else { showingSetup = true } } label: {
                    Label(locked ? "Owner controls" : "Station setup", systemImage: locked ? "lock" : "slider.horizontal.3")
                        .font(.callout).padding(.vertical, 12)
                }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(captureLocked).accessibilityHint("Open event connection and camera controls")
            }
            if !locked { VStack(spacing: 8) {
                Image("AEMonogram").resizable().scaledToFit()
                    .frame(width: 76, height: 76).accessibilityHidden(true)
                Text("ATELIER ELUNORA")
                    .brandFont(.emphasis, size: 24, relativeTo: .title).tracking(3)
                    .multilineTextAlignment(.center)
                Text("MOMENTS, MADE TANGIBLE")
                    .font(.caption2.weight(.medium)).tracking(2.2)
            }.padding(.vertical, 6) }
        }
    }

    private var eventBadge: some View {
        Label(capture.eventName.isEmpty ? "Your keepsake studio" : capture.eventName,
              systemImage: capture.eventName.isEmpty ? "heart" : "checkmark.circle")
            .font(.subheadline).multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Atelier.ivory, in: Capsule())
    }

    private func photoStage(maxHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let image = capture.preview {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity).frame(maxHeight: maxHeight)
                    .padding(16).accessibilityLabel("Your photo preview")
            } else if useCanon, let image = cameras.liveImage {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity).frame(maxHeight: maxHeight).padding(16)
                    .accessibilityLabel("Experimental Canon live preview")
            } else {
                VStack(spacing: 18) {
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 54, weight: .ultraLight)).accessibilityHidden(true)
                    Text("Every celebration has a story.")
                        .brandFont(.heading, size: 26, relativeTo: .title2).multilineTextAlignment(.center)
                    Text("Let’s make a little piece of yours.")
                        .font(.body).multilineTextAlignment(.center)
                }
                .padding(32).frame(maxWidth: .infinity)
                .frame(minHeight: maxHeight * 0.75)
                .background(Atelier.ivory)
            }
            HStack(spacing: 8) {
                Image(systemName: capture.preview == nil ? "camera" : "photo")
                Text(capture.preview == nil ? (testMode ? "Test-photo mode" : (useCanon ? "Canon · Ready for your moment" : "iPad camera · Ready when you are")) : (capture.previewIsTest ? "Test photo · Preview before sending" : "Your photo · Preview before sending"))
                    .font(.footnote)
            }.padding(14).frame(maxWidth: .infinity).background(Atelier.cream)
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Atelier.sand, lineWidth: 1))
        .shadow(color: Atelier.olive.opacity(0.06), radius: 18, x: 0, y: 8)
        .frame(maxWidth: 760)
    }

    @ViewBuilder private var sessionChoices: some View {
        if capture.sessionActive || !capture.sessionPhotos.isEmpty {
            VStack(spacing: 14) {
                Text("Choose your favorite").brandFont(.heading, size: 28, relativeTo: .title2)
                Text("Only the photo you choose will be sent and queued for printing.").font(.footnote)
                HStack(spacing: 12) {
                    ForEach(Array(capture.sessionPhotos.enumerated()), id: \.element.id) { index, photo in
                        Button {
                            _ = capture.chooseFavorite(photo.id)
                        } label: {
                            VStack {
                                if let image = UIImage(data: photo.jpeg) { Image(uiImage: image).resizable().scaledToFit().frame(height: 88).clipShape(RoundedRectangle(cornerRadius: 8)) }
                                Label("Photo \(index + 1)",systemImage:photo.id == capture.pending?.sourcePhotoID ? "checkmark.circle.fill":"circle").font(.caption.bold())
                            }
                        }.buttonStyle(CustomerSecondaryButtonStyle()).accessibilityLabel("Choose photo \(index + 1)")
                    }
                }.disabled(capture.busy || capture.pending?.attempted == true || captureLocked)
                Button("Retake session") { capture.discardSession(); if capture.pending == nil && !capture.sessionActive {beginCapture()} }.buttonStyle(CustomerSecondaryButtonStyle())
                    .disabled(capture.busy || capture.pending?.attempted == true || captureLocked)
            }.padding().background(Atelier.ivory, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder private var actions: some View {
        if capture.pending == nil {
            Button { beginCapture() } label: {
                Label(testMode ? "Create test photo" : capture.sessionActive ? "Continue session" : threePhotoSession ? "Take three photos" : "Take photo",systemImage:"camera")
            }.buttonStyle(AtelierButton()).disabled(!capture.canCapture || capture.sessionPhotos.count >= 3 || captureLocked || cameras.busy || (useCanon && !cameras.canOperate && !cameras.liveViewRunning))
        } else {
            VStack(spacing:10) {
                Button {Task {
                    await capture.submit()
                    if capture.pending == nil {guestStarted=false;guestComplete=true}
                }} label:{Label(capture.pending?.attempted == true ? "Retry saved photo":"Keep photo",systemImage:capture.pending?.attempted == true ? "arrow.clockwise":"checkmark.circle.fill").frame(maxWidth:.infinity)}
                    .buttonStyle(AtelierButton()).accessibilityIdentifier("booth.photo.keep")
                if capture.pending?.attempted != true {
                    ViewThatFits(in:.horizontal) {HStack(spacing:12){reviewTools};VStack(spacing:10){reviewTools}}
                }
                if capture.pending?.received == true {
                    Button("Finish at booth") {capture.finishReceivedPhoto();if capture.pending == nil {guestStarted=false;guestComplete=true}}.buttonStyle(AtelierButton(secondary:true))
                }
            }.frame(maxWidth:760).disabled(capture.busy)
        }
    }
    @ViewBuilder private var reviewTools:some View {
        Button {showingDesign=true} label:{Label("Crop & finish",systemImage:"crop.rotate").frame(maxWidth:.infinity)}.buttonStyle(AtelierButton(secondary:true)).accessibilityIdentifier("booth.design.open")
        Button {
            capture.retake()
            if capture.pending == nil && !capture.sessionActive {beginCapture()}
        } label:{Label(capture.sessionActive || !capture.sessionPhotos.isEmpty ? "Choose another":"Retake photo",systemImage:"arrow.counterclockwise").frame(maxWidth:.infinity)}.buttonStyle(AtelierButton(secondary:true))
    }

    @ViewBuilder private var contactEntry: some View {
        if capture.pending != nil && !capture.invitationChannels.isEmpty {
            DisclosureGroup(isExpanded:$contactExpanded) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle("Send me access to my photo", isOn: $capture.wantsInvitation)
                if capture.wantsInvitation {
                    Picker("Send invitation by", selection: $capture.invitationChannel) {
                        if capture.invitationChannels.contains("email") { Text("Email").tag("email") }
                        if capture.invitationChannels.contains("sms") { Text("Text message").tag("sms") }
                    }.pickerStyle(.segmented)
                    TextField(capture.invitationChannel == "email" ? "Your email address" : "Phone number with country code (+1…)", text: $capture.recipient)
                        .keyboardType(capture.invitationChannel == "email" ? .emailAddress : .phonePad)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        .accessibilityLabel(capture.invitationChannel == "email" ? "Email address" : "Phone number with country code")
                    Toggle("I agree to receive one private invitation for this photo.", isOn: $capture.invitationConsent)
                    Text("One private photo invitation. No marketing and no access to the full gallery.").font(.footnote)
                }
            }.padding().background(Atelier.sand.opacity(0.4)).clipShape(RoundedRectangle(cornerRadius: 14))
                .disabled(capture.busy || capture.pending?.attempted == true)
            } label:{Label(capture.wantsInvitation ? "Photo invitation selected" : "Email me a copy · optional",systemImage:"envelope") .font(.headline)}
                .padding(16).frame(maxWidth:650).background(Atelier.ivory,in:RoundedRectangle(cornerRadius:14))
        }
    }

    private var footer: some View {
        VStack(spacing: 12) {
            Rectangle().fill(Atelier.gold).frame(width: 42, height: 1)
            Text("CAPTURE  ·  CREATE  ·  CHERISH")
                .font(.caption2.weight(.medium)).tracking(2)
            if capture.pending != nil {
                Text("Saving sends your photo to the event gallery and print queue. The attendant can confirm printing.")
                    .font(.footnote).multilineTextAlignment(.center)
            }
        }.padding(.bottom, 12)
    }

    @MainActor private func cancelCountdown() {
        captureAttempt = UUID(); prepareTask?.cancel(); prepareTask = nil
        countdown.cancel(); preparingCapture = false
    }

    @MainActor private func beginCapture(overlayConfirmed:Bool=false) {
        if locked,capture.isAzure,!capture.sessionActive,!overlayConfirmed {
            guard !preparingCapture,!capture.busy,capture.pending==nil else{return}
            preparingCapture=true
            Task { @MainActor in
                defer{preparingCapture=false}
                do {try await capture.refreshOverlayLibrary();guard scenePhase == .active else{return}
                    if let library=capture.overlayLibrary,library.configured {
                        guard library.approved else{cameraError="The couple needs to approve this event’s designs before the booth can open.";return}
                        showingOverlayChooser=true
                    }else{preparingCapture=false;beginCapture(overlayConfirmed:true)}
                }catch{cameraError="Could not refresh this event’s designs. Check the connection and try again."}
            };return
        }
        if locked,let library=capture.overlayLibrary,library.configured,!library.permits(guestBorder){cameraError="Choose an approved design for this event.";return}

        do { _ = try border.validated() } catch { cameraError = error.localizedDescription; return }
        guard capture.canCapture, !captureLocked, !cameras.busy, capture.beginGuest() else { return }
        if threePhotoSession && !capture.sessionActive { capture.sessionDesign=currentDesign;guard capture.startSession() else { return } }
        #if DEBUG && targetEnvironment(simulator)
        if simulatedCapture {
            capture.makeTestPhoto()
            if capture.sessionActive { capture.makeTestPhoto(); capture.makeTestPhoto() }
            return
        }
        #endif
        if !testMode && !useCanon {
            Task { await openCamera() }
            return
        }
        let canon = useCanon && !testMode
        let epoch = UUID(); captureAttempt = epoch; preparingCapture = true
        prepareTask = Task { @MainActor in
            if canon {
                let ready = await cameras.prepareForCapture()
                guard captureAttempt == epoch, !Task.isCancelled else { return }
                guard ready else {
                    preparingCapture = false
                    cameraError = "Canon is not ready. Reconnect it or select the iPad camera."
                    return
                }
            }
            guard captureAttempt == epoch, !Task.isCancelled, scenePhase == .active else { return }
            preparingCapture = false
            countdown.start(seconds: countdownSeconds) {
                guard captureAttempt == epoch, scenePhase == .active, capture.canCapture else { return }
                if canon {
                    guard useCanon, cameras.canOperate else { return }
                    // Reserve the UI until capture() marks the camera busy.
                    preparingCapture = true
                    prepareTask = Task { @MainActor in
                        guard captureAttempt == epoch, !Task.isCancelled else { return }
                        preparingCapture = false
                        await cameras.capture()
                    }
                } else { capture.makeTestPhoto() }
            }
        }
    }

    @MainActor private func openCamera() async {
        do { _ = try border.validated() } catch { cameraError = error.localizedDescription; return }
        guard capture.canCapture, !requestingCamera else { return }
        requestingCamera = true; defer { requestingCamera = false }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            cameraError = "This device has no available camera. Camera capture requires a physical iPad."; return
        }
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
        default: allowed = false
        }
        guard allowed else {
            cameraError = "Allow camera access in Settings to use the iPad camera."; return
        }
        guard scenePhase == .active, capture.canCapture else { return }
        showingCamera = true
    }

    private var setupSheet: some View {
        NavigationStack {
            Form {
                if let auth=readinessAuth,let event=capture.artworkEventID {
                    Section {NavigationLink {EventControlCenterView(auth:auth,eventID:event,capture:capture).id(event)} label:{Label("Event control center",systemImage:"slider.horizontal.3")}.buttonStyle(CustomerSecondaryButtonStyle())}
                }
                Section("Your guest experience") {
                    Label(automaticHandoff ? "Two iPads · Capture → Review → Download" : "One iPad · Capture → Review → Download",systemImage:automaticHandoff ? "ipad.landscape.and.ipad":"ipad")
                    Text("\(threePhotoSession ? "Three photos, one favourite" : "One photo") · \(CaptureCountdown.validatedDelay(countdownSeconds)) second countdown").font(.subheadline)
                    BoothDesignPreview(image:BoothJourneyArtwork.sample(),design:currentDesign,guides:false).frame(maxHeight:220).frame(maxWidth:.infinity)
                    Text("Sample artwork preview · Check a real capture and physical print before opening.").font(.footnote)
                }
                presetSection
                Section("Themed photo borders") {
                    if let library=capture.overlayLibrary,library.configured {Label(library.approved ? "Couple-approved guest choices":"Awaiting couple approval",systemImage:library.approved ? "checkmark.seal":"clock");Text("Guests choose from this event’s approved collection. Local artwork is not added to those designs.").font(.footnote)}
                    MagnetBorderControls(border: $border).id(capture.artworkKey)
                }.disabled(capture.pending != nil || capture.sessionActive)
                Section("Filters & custom artwork") {
                    Picker("Photo finish",selection:$photoFilter){ForEach(BoothFilter.allCases){Text($0.title).tag($0.rawValue)}}
                    PhotosPicker("Import transparent PNG overlay",selection:$artworkItem,matching:.images)
                    .buttonStyle(CustomerSecondaryButtonStyle())
                if artwork != nil {Button("Remove custom overlay",role:.destructive){do{try overlayStore.remove();artwork=nil}catch{artworkError=error.localizedDescription}}.buttonStyle(CustomerSecondaryButtonStyle())}
                    if let artworkError{Text(artworkError).foregroundStyle(.red)}
                    Text("Use square transparent PNG artwork with a clear centre. Artwork stays on this owner device for the connected event; it is not included in cloud presets.").font(.footnote)
                }.disabled(capture.pending != nil || capture.sessionActive)
                Section("Wedding photo design") {
                    Picker("Overlay", selection: $overlayStyle) {
                        ForEach(BoothOverlayStyle.allCases) { style in Text(style.label).tag(style.rawValue) }
                    }
                    TextField("Couple names", text: $overlayNames)
                        .onChange(of: overlayNames) { _, value in overlayNames = String(value.prefix(100)) }
                    TextField("Wedding date or caption", text: $overlayDate)
                        .onChange(of: overlayDate) { _, value in overlayDate = String(value.prefix(60)) }
                    Text("Choose the design before capture. The square preview is saved into the submitted photo; the dashed safe-area guide is never printed. Test the final size and alignment on your physical magnet stock.").font(.footnote)
                }
                Section("Sharing iPad handoff") {
                    Toggle("Review on a separate sharing iPad",isOn:$configuredAutomaticHandoff).disabled(capture.pending != nil || capture.sessionActive)
                    Text("Connect the second owner iPad to this event in Automatic sharing station first. Captures wait there for approval; nothing prints from this iPad in handoff mode.").font(.footnote)
                }
                Section("Guest experience") {
                    Toggle("Three-photo session with favorite selection", isOn: $threePhotoSession)
                    Toggle("Offer animated keepsakes", isOn: $gifEnabled)
                        .disabled(!threePhotoSession)
                    Text("Animations require three photos and private sharing support. Guests can turn off their GIF before saving.").font(.footnote)
                    Text("The iPad counts down before each photo. Canon and test mode capture one photo per tap. Only the selected favorite enters the gallery and print queue.").font(.footnote)
                    Toggle("Show welcome screen in guest mode", isOn: $welcomeEnabled)
                    TextField("Welcome heading", text: $welcomeHeading)
                        .onChange(of: welcomeHeading) { _, value in if value.count > 100 { welcomeHeading = String(value.prefix(100)) } }
                    Text("The couple names and date from Wedding photo design appear on the welcome, countdown and thank-you screens. If names are empty, the connected event name is used. These screens do not change the saved photo.").font(.footnote)
                }
                Section("Before guests arrive") {
                    Label(capture.connected ? "Event connected" : "Connect an event", systemImage: capture.connected ? "checkmark.circle" : "exclamationmark.circle")
                    Label(capture.canCapture ? "Ready to save the next photo" : "Resolve the saved photo or storage issue", systemImage: capture.canCapture ? "checkmark.circle" : "exclamationmark.circle")
                    Label(testMode ? "Generated test-photo mode is on" : "Real camera mode selected", systemImage: testMode ? "exclamationmark.circle" : "camera")
                    Text(useCanon ? "Canon connection: " + cameras.status : "Camera permission: " + (AVCaptureDevice.authorizationStatus(for: .video) == .authorized ? "allowed; test a capture on this device" : "not verified; take a test photo first"))
                        .font(.footnote)
                    Toggle("I checked a captured test photo", isOn: $testPhotoChecked)
                    Toggle("I checked a physical test print", isOn: $printerChecked)
                    Text("These two checks are attendant confirmations, not automatic hardware tests. Internet is still required for the existing gallery/print queue; this does not add printing without Wi-Fi.").font(.footnote)
                }
                Section("Booth mode") {
                    Button("Lock booth for guests") { showingSetup = false; guestStarted = false; guestComplete = false; locked = true }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!supportsLock || !capture.connected || !capture.canCapture || testMode)
                    Button("Return to owner dashboard") { showingSetup = false; closeBooth() }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(capture.busy || cameras.busy)
                    Text("Owner controls require a fresh authenticator code after locking. Use iOS Guided Access as well to keep guests inside this app.").font(.footnote)
                }
                Section("Capture camera") {
                    Toggle("Use connected Canon (experimental)", isOn: $useCanon)
                        .disabled(!cameras.ready || cameras.busy || capture.pending != nil || capture.busy)
                        .onChange(of: useCanon) { _, enabled in
                            if enabled { testMode = false } else { cameras.stopLiveView() }
                        }
                    Label("iPad camera · Default and backup", systemImage: "ipad")
                    Picker("iPad lens", selection: $frontCamera) {
                        Text("Front (selfie)").tag(true)
                        Text("Rear").tag(false)
                    }
                    Picker("Capture countdown", selection: $countdownSeconds) {
                        Text("Off").tag(0)
                        Text("3 seconds").tag(3)
                        Text("5 seconds").tag(5)
                        Text("10 seconds").tag(10)
                    }
                    Text("Tap Capture once. The iPad preview opens, counts down, and takes the photo automatically. Canon live view stops before its countdown. You can cancel before the shutter fires.").font(.footnote)
                    Toggle("Use generated test photos", isOn: $testMode)
                        .disabled(capture.busy || capture.pending != nil || useCanon)
                }
                Section("Event connection") {
                    SecureField("Paste capture station link", text: $capture.link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(capture.busy || capture.pending != nil || cameras.busy)
                    Button("Connect event") { Task { await capture.connect() } }.buttonStyle(CustomerSecondaryButtonStyle())
                        .disabled(capture.busy || capture.pending != nil || cameras.busy)
                    if !capture.eventName.isEmpty { Label(capture.eventName, systemImage: "checkmark.circle") }
                    Text(capture.isAzure ? "Approved photos enter this event’s gallery and print queue. The connected print helper prints queued sheets." : "Approved photos enter this event’s gallery and print queue. Use a test event while checking the app.")
                        .font(.footnote)
                    if capture.pending != nil {
                        Text("Finish the current photo before switching events.").font(.footnote)
                    }
                    Text(capture.notice).font(.callout).accessibilityAddTraits(.updatesFrequently)
                }
                Section("Canon connection") {
                    Text(cameras.status)
                    ForEach(Array(cameras.devices.enumerated()), id: \.offset) { _, name in
                        Label(name, systemImage: "camera")
                    }
                    Button("Connect Canon") { cameras.start() }.buttonStyle(CustomerSecondaryButtonStyle())
                    Button("Disconnect Canon / use iPad") { cameras.stop(); useCanon = false }.buttonStyle(CustomerSecondaryButtonStyle())
                    Toggle("Experimental EOS commands", isOn: $cameras.experimentalEOS)
                        .disabled(cameras.busy || cameras.liveViewRunning)
                    Button("Receive next JPEG from physical shutter") { useCanon = true; testMode = false; cameras.receiveNextPhoto() }.buttonStyle(CustomerSecondaryButtonStyle())
                        .disabled(!cameras.canOperate || !capture.canCapture)
                    Button("Request autofocus") { Task { await cameras.autofocus() } }.buttonStyle(CustomerSecondaryButtonStyle())
                        .disabled(!cameras.canOperate || !cameras.experimentalEOS || !capture.canCapture)
                    Button(cameras.liveViewRunning ? "Stop live view" : "Start experimental live view") {
                        if cameras.liveViewRunning { cameras.stopLiveView() }
                        else { Task { await cameras.startLiveView() } }
                    }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(cameras.busy || !cameras.ready || !cameras.experimentalEOS || !capture.canCapture)
                    Text("Use JPEG or RAW+JPEG, a memory card, and single-shot mode. Start with physical-shutter transfer. EOS control and live view require R100 testing. Live view stops automatically before the countdown.").font(.footnote)
                    if cameras.receivedImage != nil {
                        Button("Retry loading received photo") {
                            if let image = cameras.receivedImage, capture.acceptPhoto(image) { cameras.consumeImage() }
                        }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!capture.canCapture)
                    }
                    DisclosureGroup("Connection diagnostics") {
                        Text(cameras.diagnostics.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Section {
                    Text("Atelier Elunora · Capture").font(.footnote)
                }
            }
            .disabled(captureLocked)
            .scrollContentBackground(.hidden).background(Atelier.cream)
            .foregroundStyle(Atelier.olive).tint(Atelier.olive)
            .navigationTitle("Station setup").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingSetup = false }
                }
            }
        }.preferredColorScheme(.light)
    }
}


// A custom overlay keeps guest capture to one tap; UIKit returns the still directly
// to our existing review screen when its default camera controls are hidden.
@MainActor private struct IPadCamera: UIViewControllerRepresentable {
    var seconds: Int
    var frontCamera: Bool
    var eventCaption: String
    var count: Int
    var onPhoto: (UIImage) -> Bool
    var completion: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(seconds: seconds, count: count, eventCaption:eventCaption, onPhoto: onPhoto, completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.showsCameraControls = false
        let preferred: UIImagePickerController.CameraDevice = frontCamera ? .front : .rear
        if UIImagePickerController.isCameraDeviceAvailable(preferred) { picker.cameraDevice = preferred }
        picker.delegate = context.coordinator
        context.coordinator.attach(to: picker)
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    static func dismantleUIViewController(_ controller: UIImagePickerController, coordinator: Coordinator) {
        coordinator.invalidate(); controller.delegate = nil; controller.cameraOverlayView = nil
    }
    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let seconds: Int
        private let eventCaption:String
        private let completion: () -> Void
        private let onPhoto: (UIImage) -> Bool
        private let count: Int
        private var taken = 0
        private weak var overlay: CameraCountdownOverlay?
        private let countdown = CaptureCountdown()
        private weak var picker: UIImagePickerController?
        private var observation: AnyCancellable?
        private var inactiveObserver: AnyCancellable?
        private var warmup: Task<Void, Never>?
        private var watchdog: Task<Void, Never>?
        private var finished = false
        private var fired = false
        init(seconds: Int, count: Int, eventCaption:String, onPhoto: @escaping (UIImage) -> Bool, completion: @escaping () -> Void) {
            self.seconds = seconds;self.eventCaption=eventCaption; self.count = min(3, max(1, count)); self.onPhoto = onPhoto; self.completion = completion
        }
        func attach(to picker: UIImagePickerController) {
            self.picker = picker
            let overlay = CameraCountdownOverlay(frame: picker.view.bounds)
            self.overlay = overlay
            overlay.eventTitle.text=eventCaption
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.onAppear = { [weak self, weak overlay] in self?.start(overlay: overlay) }
            overlay.onCancel = { [weak self] in self?.finish(nil) }
            observation = countdown.$remaining.sink { [weak self, weak overlay] remaining in
                guard let self, let remaining else { return }
                overlay?.number.text = String(remaining)
                overlay?.caption.text = self.taken == 0 ? "Look at the camera. Make this moment yours." : (self.taken == 1 ? "Try a different pose for photo 2." : "One last smile for photo 3.")
                UIAccessibility.post(notification: .announcement, argument: String(remaining))
            }
            inactiveObserver = NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)
                .sink { [weak self] notification in
                    guard let self, let scene = self.picker?.view.window?.windowScene,
                          (notification.object as? UIScene) === scene else { return }
                    self.finish(nil)
                }
            picker.cameraOverlayView = overlay
        }
        private func start(overlay: CameraCountdownOverlay?) {
            guard warmup == nil, !finished else { return }
            warmup = Task { @MainActor [weak self, weak overlay] in
                // Allow presentation/layout to settle before the full guest countdown.
                do { try await Task.sleep(nanoseconds: 700_000_000) } catch { return }
                guard let self, !self.finished, self.picker?.view.window != nil,
                      self.picker?.view.window?.windowScene?.activationState == .foregroundActive else { return }
                self.countdown.start(seconds: self.seconds) { [weak self, weak overlay] in
                    guard let self, !self.finished, !self.fired,
                          let picker = self.picker, picker.view.window != nil,
                          picker.view.window?.windowScene?.activationState == .foregroundActive else { return }
                    self.fired = true
                    overlay?.number.text = "Smile!"
                    overlay?.caption.text = "Taking your photo…"
                    // Cancel after firing discards the result; it never starts another exposure.
                    picker.takePicture()
                    self.watchdog = Task { @MainActor [weak self, weak overlay] in
                        do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                        guard let self, !self.finished else { return }
                        overlay?.number.text = "Please retry"
                        overlay?.caption.text = "The camera did not return a photo. Tap Cancel, then Capture again."
                    }
                }
            }
        }
        func invalidate() {
            finished = true; countdown.cancel(); warmup?.cancel(); watchdog?.cancel()
            observation = nil; inactiveObserver = nil
        }
        private func finish(_ image: UIImage?) {
            guard !finished else { return }
            invalidate(); completion()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard !finished, let image = info[.originalImage] as? UIImage, onPhoto(image) else { finish(nil); return }
            taken += 1; watchdog?.cancel()
            if taken >= count { finish(nil) }
            else {
                fired = false; warmup = nil
                overlay?.number.text = "Lovely!"
                overlay?.caption.text = "Getting ready for photo \(taken + 1) of \(count)…"
                start(overlay: overlay)
            }
        }
    }
}

@MainActor private final class CameraCountdownOverlay: UIView {
    let number = UILabel()
    let caption = UILabel()
    let eventTitle=UILabel()
    var onAppear: (() -> Void)?
    var onCancel: (() -> Void)?
    private var appeared = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let brand = UILabel()
        brand.text = "ATELIER ELUNORA"
        brand.font = UIFont(name: "BrownCarolinaSans", size: 25) ?? .systemFont(ofSize: 25, weight: .medium)
        number.text = "Find your pose"
        number.font = .systemFont(ofSize: 110, weight: .light)
        number.adjustsFontSizeToFitWidth = true; number.minimumScaleFactor = 0.3
        number.accessibilityTraits.insert(.updatesFrequently)
        caption.text = "Opening your camera…"; caption.font = .preferredFont(forTextStyle: .title3)
        caption.numberOfLines = 0
        eventTitle.font = .preferredFont(forTextStyle:.title2);eventTitle.numberOfLines=0
        for label in [brand, eventTitle, number, caption] {
            label.textColor = UIColor(red: 244/255, green: 242/255, blue: 239/255, alpha: 1)
            label.textAlignment = .center
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.9; label.layer.shadowRadius = 4
            label.layer.shadowOffset = .zero
        }
        let cancel = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "Cancel"
        config.baseBackgroundColor = UIColor(red: 74/255, green: 75/255, blue: 54/255, alpha: 1)
        config.baseForegroundColor = .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 18, leading: 36, bottom: 18, trailing: 36)
        cancel.configuration = config
        cancel.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [eventTitle, number, caption])
        stack.axis = .vertical; stack.spacing = 16
        for view in [brand, stack, cancel] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            brand.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 28),
            brand.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
            brand.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
            brand.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor), stack.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, multiplier: 0.85),
            cancel.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
            cancel.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
            cancel.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),
            cancel.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -32)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, !appeared { appeared = true; onAppear?() }
    }
    @objc private func cancelTapped() { onCancel?() }
}


#if DEBUG && targetEnvironment(simulator)
// Layout-only fixture: no camera, capture timer, network, or printing.
struct CameraOverlayPreview: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let overlay = CameraCountdownOverlay(frame: .zero)
        overlay.backgroundColor = UIColor(red: 74/255, green: 75/255, blue: 54/255, alpha: 1)
        overlay.eventTitle.text = "Alex & Jordan · Sample event"
        overlay.number.text = "5"
        overlay.caption.text = "Camera layout preview — no photo will be taken."
        return overlay
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

// Isolated visual fixture: never contacts the production station or printer.
struct BoothExperiencePreview: View {
    @StateObject private var capture: CaptureModel
    @State private var locked = true
    init() {
        let namespace = "booth-ui-preview-" + UUID().uuidString + "@example.invalid"
        _capture = StateObject(wrappedValue: CaptureModel(ownerEmail: namespace, isAzure: true, parseToken: { _ in String(repeating: "0", count: 64) }, request: { _, action, _ in
            if action == "info" { return ["name": "Alex & Jordan · Wedding preview", "purpose": "capture", "invitationChannels": [String]()] }
            if action == "submit" { return ["received": true] }
            throw StationFailure(message: "Preview action unavailable")
        }))
    }
    var body: some View {
        BoothCaptureView(capture: capture, locked: $locked, requestUnlock: { locked = false }, closeBooth: { locked = true })
            .task { capture.link = "isolated-preview"; await capture.connect() }
    }
}
#endif

enum BoothOverlayStyle: String, Codable, CaseIterable, Identifiable {
    case none, classic, bordered
    var id: String { rawValue }
    var label: String { switch self { case .none: return "Plain square"; case .classic: return "Cream caption"; case .bordered: return "Olive border" } }
}
struct BoothPhotoDesign: Codable, Equatable {
    var style: BoothOverlayStyle = .none
    var names = ""
    var date = ""
    var filter: BoothFilter = .original
    var artwork: Data? = nil
    var border: MagnetBorder? = nil
    var zoom = 1.0
    var x = 50.0
    var y = 50.0
    enum CodingKeys:String,CodingKey{case style,names,date,zoom,x,y,filter,artwork,border}
    init(style:BoothOverlayStyle = .none,names:String = "",date:String = "",filter:BoothFilter = .original,artwork:Data? = nil,border:MagnetBorder? = nil){self.style=style;self.names=names;self.date=date;self.filter=filter;self.artwork=artwork;self.border=border}
    init(from decoder:Decoder)throws{let c=try decoder.container(keyedBy:CodingKeys.self);style=try c.decodeIfPresent(BoothOverlayStyle.self,forKey:.style) ?? .none;names=try c.decodeIfPresent(String.self,forKey:.names) ?? "";date=try c.decodeIfPresent(String.self,forKey:.date) ?? "";zoom=try c.decodeIfPresent(Double.self,forKey:.zoom) ?? 1;x=try c.decodeIfPresent(Double.self,forKey:.x) ?? 50;y=try c.decodeIfPresent(Double.self,forKey:.y) ?? 50;filter=try c.decodeIfPresent(BoothFilter.self,forKey:.filter) ?? .original;artwork=try c.decodeIfPresent(Data.self,forKey:.artwork);border=try c.decodeIfPresent(MagnetBorder.self,forKey:.border)}

}
@MainActor enum BoothPhotoRenderer {
    static func photoRect(_ style: BoothOverlayStyle) -> CGRect {
        switch style {
        case .none: return CGRect(x: 0, y: 0, width: 1600, height: 1600)
        case .classic: return CGRect(x: 70, y: 70, width: 1460, height: 1190)
        case .bordered: return CGRect(x: 95, y: 95, width: 1410, height: 1410)
        }
    }
    static func cropRect(_ image: UIImage, design: BoothPhotoDesign) -> CGRect {
        let destination = photoRect(design.style), ratio = destination.width / destination.height
        let zoom = CropGeometry.clamped(design.zoom, 1...3)
        let width = min(image.size.width, image.size.height * ratio) / zoom
        let height = width / ratio
        return CGRect(x: (image.size.width - width) * CropGeometry.clamped(design.x, 0...100) / 100,
                      y: (image.size.height - height) * CropGeometry.clamped(design.y, 0...100) / 100,
                      width: width, height: height)
    }
    static func render(_ image: UIImage, design: BoothPhotoDesign, side: CGFloat = 1600) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { output in
            let context = output.cgContext; context.scaleBy(x: side / 1600, y: side / 1600)
            let cream = UIColor(red: 244/255, green: 242/255, blue: 239/255, alpha: 1)
            let olive = UIColor(red: 74/255, green: 75/255, blue: 54/255, alpha: 1)
            (design.style == .bordered ? olive : cream).setFill(); context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1600))
            let destination = photoRect(design.style), crop = cropRect(image, design: design)
            guard crop.width > 0, crop.height > 0 else { return }
            context.saveGState(); context.clip(to: destination)
            let factor = destination.width / crop.width
            BoothFilterRenderer.apply(image,filter:design.filter).draw(in: CGRect(x: destination.minX - crop.minX * factor, y: destination.minY - crop.minY * factor,
                                  width: image.size.width * factor, height: image.size.height * factor))
            context.restoreGState()
            if design.style != .none {
                let panel = design.style == .classic ? CGRect(x: 70, y: 1260, width: 1460, height: 270) : CGRect(x: 95, y: 1245, width: 1410, height: 260)
                cream.setFill(); context.fill(panel)
                let name = String(design.names.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
                let date = String(design.date.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
                let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
                var size: CGFloat = 68
                while size > 30 && (name as NSString).size(withAttributes: [.font: UIFont(name: "Georgia", size: size) ?? UIFont.systemFont(ofSize: size)]).width > panel.width - 100 { size -= 2 }
                (name as NSString).draw(in: CGRect(x: panel.minX + 50, y: panel.minY + 40, width: panel.width - 100, height: 96), withAttributes: [.font: UIFont(name: "Georgia", size: size) ?? UIFont.systemFont(ofSize: size), .foregroundColor: olive, .paragraphStyle: paragraph])
                (date as NSString).draw(in: CGRect(x: panel.minX + 50, y: panel.minY + 147, width: panel.width - 100, height: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 35, weight: .medium), .foregroundColor: olive, .paragraphStyle: paragraph])
            }
            if let data=design.artwork,let overlay=UIImage(data:data){overlay.draw(in:CGRect(x:0,y:0,width:1600,height:1600))}
            if let border=design.border {MagnetBorderRenderer.draw(border,in:context,side:1600)}
        }
    }
}
struct BoothDesignPreview: View {
    let image: UIImage
    let design: BoothPhotoDesign
    var guides = true
    var body: some View {
        Image(uiImage: BoothPhotoRenderer.render(image, design: design, side: 640))
            .resizable().scaledToFit().aspectRatio(1, contentMode: .fit)
            .overlay { if guides { Rectangle().inset(by: 14).stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])).shadow(color: .black.opacity(0.7), radius: 1) } }
            .accessibilityLabel("Square magnet preview with \(design.style.label) design")
    }
}
struct BoothDesignEditor: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    let owner: Bool
    let apply: (BoothPhotoDesign) -> Void
    @State private var design: BoothPhotoDesign
    init(image: UIImage, initial: BoothPhotoDesign, owner: Bool, apply: @escaping (BoothPhotoDesign) -> Void) {
        self.image = image; self.owner = owner; self.apply = apply; _design = State(initialValue: initial)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Made to be kept.").brandFont(.heading, size: 32, relativeTo: .title)
                    BoothDesignPreview(image: image, design: design).clipShape(RoundedRectangle(cornerRadius: 8))
                    Picker("Photo finish",selection:$design.filter){ForEach(BoothFilter.allCases){Text($0.title).tag($0)}}.pickerStyle(.segmented)
                    Text("Keep faces and important details inside the dashed guide. The guide won’t appear on your saved photo.").font(.footnote)
                    if owner {
                        MagnetBorderControls(border: Binding(get: { design.border ?? .plain }, set: { design.border = $0.enabled ? $0 : nil }))
                        Picker("Wedding overlay", selection: $design.style) {
                            ForEach(BoothOverlayStyle.allCases) { style in Text(style.label).tag(style) }
                        }.pickerStyle(.segmented)
                        TextField("Couple names", text: $design.names).textFieldStyle(.roundedBorder)
                        TextField("Date or caption", text: $design.date).textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Zoom").font(.subheadline.weight(.semibold)); Slider(value: $design.zoom, in: 1...3).accessibilityLabel("Crop zoom")
                        Text("Move left / right").font(.subheadline.weight(.semibold)); Slider(value: $design.x, in: 0...100).accessibilityLabel("Horizontal crop position")
                        Text("Move up / down").font(.subheadline.weight(.semibold)); Slider(value: $design.y, in: 0...100).accessibilityLabel("Vertical crop position")
                        Button("Reset crop") { design.zoom = 1; design.x = 50; design.y = 50 }.buttonStyle(CustomerSecondaryButtonStyle())
                    }
                    Button("Use this magnet preview") { apply(design) }
                        .buttonStyle(AtelierButton()).frame(maxWidth: .infinity).accessibilityIdentifier("booth.design.apply").disabled(!(design.border ?? .plain).isComplete)
                    Text("This saves the square design into your photo. Your original stays on this booth until you send or retake it. Check a physical test print before opening to guests.").font(.footnote)
                }.padding(24)
            }.background(Atelier.cream).foregroundStyle(Atelier.olive)
                .navigationTitle("Magnet preview").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}


private struct WeddingGuestScreen<Delivery:View>:View {
    let names:String
    let date:String
    let heading:String
    let complete:Bool
    let handoff:Bool
    let ready:Bool
    let owner:()->Void
    let begin:()->Void
    @ViewBuilder var delivery:()->Delivery
    var body:some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing:24) {
                    HStack {Spacer();Button(action:owner){Label("Owner controls",systemImage:"lock.shield")}.buttonStyle(AtelierButton(secondary:true)).font(.footnote)}
                    VStack(spacing:24){
                        Image("AEMonogram").resizable().scaledToFit().frame(width:100,height:100).accessibilityHidden(true)
                        Text("ATELIER ELUNORA").brandFont(.emphasis,size:17,relativeTo:.headline).tracking(3)
                        HStack(spacing:16){Rectangle().frame(width:50,height:1);Image(systemName:complete ? "checkmark.seal":"heart");Rectangle().frame(width:50,height:1)}.foregroundStyle(Atelier.gold).accessibilityHidden(true)
                        Text(names).brandFont(.heading,size:52,relativeTo:.largeTitle).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                        if !date.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {Text(date).font(.subheadline).tracking(1).multilineTextAlignment(.center)}
                        Text(complete ? "Thank you for being part of the celebration." : (heading.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "A moment to keep." : String(heading.prefix(100))))
                            .brandFont(.emphasis,size:24,relativeTo:.title2).multilineTextAlignment(.center)
                        Text(complete ? (handoff ? "Your photos are saved for the sharing iPad. Head there to choose your favourite and keep your photo." : "Your photo has been saved. Take a little piece of this celebration with you.") : "Step in, share a smile, and make a memory.")
                            .font(.body).multilineTextAlignment(.center).frame(maxWidth:480)
                        delivery()
                        Button(action:begin){Label(complete ? "Next guest":"Tap to begin",systemImage:complete ? "arrow.right":"camera.fill").frame(maxWidth:.infinity)}
                            .buttonStyle(AtelierButton()).disabled(!ready).accessibilityIdentifier("booth.guest.begin")
                        if !ready {Text("Please ask the attendant to prepare the booth.").font(.footnote)}
                        if !complete {Text(handoff ? "TAKE YOUR PHOTO  ·  VISIT THE SHARING IPAD" : "CAPTURE  ·  REVIEW  ·  KEEP").font(.caption.weight(.medium)).tracking(1).multilineTextAlignment(.center)}
                    }.padding(32).frame(maxWidth:650)
                        .background(Atelier.ivory.opacity(0.5),in:RoundedRectangle(cornerRadius:28))
                        .overlay(RoundedRectangle(cornerRadius:28).stroke(Atelier.gold.opacity(0.5),lineWidth:1))
                    Text("MOMENTS, MADE TANGIBLE").font(.caption2).tracking(2)
                }.padding(24).frame(maxWidth:900).frame(minHeight:geometry.size.height).frame(maxWidth:.infinity)
            }.background(Atelier.cream.ignoresSafeArea()).foregroundStyle(Atelier.olive)
        }
    }
}
#if DEBUG && targetEnvironment(simulator)
struct WeddingWelcomePreview:View {
    @StateObject private var fonts=BrandFontStore()
    @State private var complete=false
    var body:some View {
        WeddingGuestScreen(names:"Alex & Jordan",date:"July 24, 2027",heading:"A moment to keep.",complete:complete,handoff:true,ready:true,owner:{},begin:{complete.toggle()}){EmptyView()}.environmentObject(fonts)
    }
}
#endif

// Presentation follows saved capture state; failed or unconfirmed work never becomes a new guest.
struct BoothGuestJourney:Equatable {
    let hasPhoto:Bool
    let choosingFavorite:Bool
    let attempted:Bool
    let busy:Bool
    let handoff:Bool
    var step:Int { busy || attempted ? 2 : (hasPhoto || choosingFavorite ? 1 : 0) }
    var title:String {
        if busy { return handoff ? "Over to the sharing iPad." : "Saving your keepsake." }
        if attempted { return "Your photo is safely saved here." }
        if hasPhoto { return "Make it a keeper." }
        if choosingFavorite { return "Pick your favourite moment." }
        return "Ready for your moment?"
    }
    var message:String {
        if busy { return "Please wait a moment while we confirm your photo." }
        if attempted { return "The connection needs another try. Retry the saved photo, or ask the attendant." }
        if hasPhoto { return "Love it? Keep your photo, adjust the crop, or take another." }
        if choosingFavorite { return "Tap a photo below, then keep the one you love." }
        return "Find your pose. Look at the camera. We’ll count you in."
    }
}
struct BoothJourneySteps:View {
    let selected:Int
    var handoff=false
    var body:some View {
        HStack(spacing:8) {
            ForEach(Array((handoff ? ["Capture","Sharing iPad","Keep"]:["Capture","Review","Keep"]).enumerated()),id:\.offset){index,title in
                HStack(spacing:6){Image(systemName:index < selected ? "checkmark.circle.fill":"\(index+1).circle\(index == selected ? ".fill":"")");Text(title).font(.caption.weight(index == selected ? .bold:.regular))}
                    .padding(.vertical,10).frame(maxWidth:.infinity)
                    .background(index == selected ? Color.white.opacity(0.85):Color.clear,in:Capsule())
                    .accessibilityLabel("Step \(index+1), \(title)\(index == selected ? ", current":"")")
            }
        }.foregroundStyle(olive).padding(5).background(olive.opacity(0.07),in:Capsule()).frame(maxWidth:650)
    }
}
@MainActor enum BoothJourneyArtwork {
    static func sample()->UIImage {
        let format=UIGraphicsImageRendererFormat();format.scale=1
        return UIGraphicsImageRenderer(size:CGSize(width:640,height:640),format:format).image{context in
            UIColor(red:0.84,green:0.82,blue:0.74,alpha:1).setFill();context.fill(CGRect(x:0,y:0,width:640,height:640))
            UIImage(systemName:"person.2.fill")?.withTintColor(UIColor(red:0.35,green:0.37,blue:0.25,alpha:1),renderingMode:.alwaysOriginal).draw(in:CGRect(x:130,y:130,width:380,height:340))
        }
    }
}
#if DEBUG && targetEnvironment(simulator)
struct SeamlessBoothPreview:View {
    @StateObject private var fonts=BrandFontStore()
    @StateObject private var capture:CaptureModel
    @State private var locked=true
    init(){
        _capture=StateObject(wrappedValue:CaptureModel(ownerEmail:"journey-preview-"+UUID().uuidString+"@example.invalid",isAzure:true,parseToken:{_ in String(repeating:"a",count:64)},request:{_,action,_ in
            if action=="info" {return ["name":"Alex & Jordan","purpose":"capture","invitationChannels":[String]() ]}
            if action=="submit" {return ["received":true]}
            throw StationFailure(message:"Isolated visual preview")
        }))
    }
    var body:some View {
        BoothCaptureView(capture:capture,locked:$locked,requestUnlock:{locked=false},closeBooth:{locked=true},simulatedCapture:true)
            .environmentObject(fonts)
            .task {capture.link="sample-only";await capture.connect()}
    }
}
#endif
