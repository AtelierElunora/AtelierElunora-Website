import SwiftUI
import MSAL
import PhotosUI
import AVFoundation
import CoreImage.CIFilterBuiltins
import Security

let olive = Color(red: 65/255, green: 72/255, blue: 39/255)
let ivory = Color(red: 235/255, green: 229/255, blue: 217/255)

@main struct ElunoraCustomerApp: App {
    @UIApplicationDelegateAdaptor(TransferAppDelegate.self) private var transfersDelegate
    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--magnet-shop-preview") { AzureCustomerHome() }
                else if ProcessInfo.processInfo.arguments.contains("--magnet-borders-preview") { MagnetBorderPreviewPage() }
                else if ProcessInfo.processInfo.arguments.contains("--camera-overlay-preview") { CameraOverlayPreview().ignoresSafeArea() }
                else if ProcessInfo.processInfo.arguments.contains("--adaptive-layout-preview") { AdaptiveLayoutPreview() }
                else if ProcessInfo.processInfo.arguments.contains("--seamless-booth-preview") {SeamlessBoothPreview()}
                else if ProcessInfo.processInfo.arguments.contains("--event-control-preview") || ProcessInfo.processInfo.arguments.contains("--event-recovery-preview") || ProcessInfo.processInfo.arguments.contains("--event-wrap-preview") { EventControlPreview() }
                else if ProcessInfo.processInfo.arguments.contains("--booth-download-preview") { SharingReviewPreview(downloadPreview:true) }
                else if ProcessInfo.processInfo.arguments.contains("--event-crop-preview") { EventButtonsPreview(withPhoto:true) }
                else if ProcessInfo.processInfo.arguments.contains("--event-buttons-preview") { EventButtonsPreview() }
                else if ProcessInfo.processInfo.arguments.contains("--event-navigation-preview") { EventButtonsPreview(captureRoot: true) }
                else if ProcessInfo.processInfo.arguments.contains("--event-readiness-preview") { EventReadinessPreview() }
                else if ProcessInfo.processInfo.arguments.contains("--wedding-welcome-preview") { WeddingWelcomePreview() }
                else if ProcessInfo.processInfo.arguments.contains("--sharing-review-preview") { SharingReviewPreview() }
                else if ProcessInfo.processInfo.arguments.contains("--event-setup-preview") || ProcessInfo.processInfo.environment["ELUNORA_EVENT_SETUP_PREVIEW"]=="1" {
                    EventSetupPreview()
                } else if ProcessInfo.processInfo.arguments.contains("--booth-experience-preview") || ProcessInfo.processInfo.environment["ELUNORA_BOOTH_UI_PREVIEW"] == "1" {
                    BoothExperiencePreview()
                } else { AzureCustomerHome() }
                #else
                AzureCustomerHome()
                #endif
            }
                .onOpenURL { if $0.scheme?.hasPrefix("msauth.") == true { MSALPublicClientApplication.handleMSALResponse($0, sourceApplication: nil) } }
                .tint(olive).preferredColorScheme(.light)
        }
    }
}

struct CustomerHome: View {
    @EnvironmentObject private var journey: CustomerJourney
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var commerce: CommerceModel
    @EnvironmentObject private var event: EventUploadModel
    @EnvironmentObject private var store: PhotoStore
    private var eventProfile: String {
        commerce.azureAuth == nil ? (commerce.session?.email ?? "") : store.eventProfileID
    }
    var body: some View {
        TabView(selection: $journey.tab) {
            CapturePage().id(journey.captureNavigationID).tabItem { Label("Capture", systemImage: "camera") }.tag(CustomerTab.capture)
            PhotosPage().tabItem { Label("My photos", systemImage: "photo.on.rectangle") }.tag(CustomerTab.photos)
            WeddingBookingPage().tabItem { Label("Weddings", systemImage: "calendar") }.tag(CustomerTab.weddings)
            GalleryPage().tabItem { Label("Galleries", systemImage: "rectangle.stack") }.tag(CustomerTab.galleries)
            MorePage().tabItem { Label("Account", systemImage: "person.crop.circle") }.tag(CustomerTab.account)
        }
        .sheet(isPresented: $journey.showingOrder) { OrderPage(presented: true) }
        .task(id: eventProfile) { event.useProfile(eventProfile); await event.resumeQueue(store: store) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await event.resumeQueue(store: store) } } }
        .onReceive(event.connectivity.$online) { online in if online { Task { await event.resumeQueue(store: store) } } }
        .onReceive(NotificationCenter.default.publisher(for: .backgroundTransferFinished)) { _ in Task { await event.resumeQueue(store: store) } }
        .sheet(item: $journey.eventLink) { target in NavigationStack { EventUploadPage(initialLink: target.value).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { journey.eventLink = nil } } } } }
        .alert("Photo library", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) { Button("OK") { store.errorMessage = nil } } message: { Text(store.errorMessage ?? "") }
    }
}

struct BrandHeading: View {
    let title: String
    var body: some View { VStack(alignment: .leading, spacing: 12) {
        HStack { Image("AEMonogram").resizable().scaledToFit().frame(width: 48, height: 48); Text("ATELIER ELUNORA").brandFont(.emphasis, size: 16, relativeTo: .callout).tracking(0.8) }
        Text(title).brandFont(.heading, size: 34, relativeTo: .largeTitle)
    }.foregroundStyle(olive) }
}

struct CapturePage: View {
    var eventPhotosOnly = false
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var journey: CustomerJourney
    @EnvironmentObject private var event: EventUploadModel
    @EnvironmentObject private var store: PhotoStore
    @State private var cameraVisible = false
    @State private var selected: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var cameraError: String?
    @State private var cameraOpening = false
    var body: some View {
        NavigationStack {
            ScrollView { VStack(alignment: .leading, spacing: 24) {
                BrandHeading(title: eventPhotosOnly ? "Add your event photos." : "Keep this moment.")
                if eventPhotosOnly {
                    if let active = event.active { Label("Adding photos for " + active.name, systemImage: "photo.on.rectangle") }
                } else {
                    MagnetShopLink()
                    NavigationLink(destination: EventUploadPage()) { Label(event.active.map { "Sharing with " + $0.name } ?? "Join an event", systemImage: "qrcode.viewfinder") }.buttonStyle(CustomerSecondaryButtonStyle()).accessibilityIdentifier("capture-shared-event")
                }
                Image(systemName: "camera.aperture").font(.system(size: 110, weight: .ultraLight)).frame(maxWidth: .infinity).padding(36)
                Text(eventPhotosOnly ? "Take or choose photos, then tap Done to return to your event and select which ones to share." : "Take a photo or choose one you already love. Your photos stay on this phone and sync to your private gallery after you sign in.")
                Button { Task { await openCamera() } } label: { Label("Take a photo", systemImage: "camera.fill").brandFont(.emphasis).foregroundStyle(ivory).frame(maxWidth: .infinity) }.buttonStyle(CustomerPrimaryButtonStyle()).tint(olive).disabled(cameraOpening || importing).accessibilityIdentifier("capture-take-photo")
                PhotosPicker(selection: $selected, maxSelectionCount: 12, matching: .images) { Label("Choose from phone", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity) }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(importing).accessibilityIdentifier("capture-import-photos")
                if importing { ProgressView("Saving your photos…") }
                Text("\(store.photos.count) photos saved in My photos").brandFont(size: 13, relativeTo: .footnote)
                if !eventPhotosOnly && !store.photos.isEmpty { Button { journey.tab = .photos } label: { Text("Choose photos for magnets →").font(.body.weight(.semibold)).foregroundStyle(ivory) }.buttonStyle(CustomerPrimaryButtonStyle()).tint(olive) }
            }.readableContent().padding(24) }.background(ivory).foregroundStyle(olive)
            .navigationTitle(eventPhotosOnly ? "Add event photos" : "Capture").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if eventPhotosOnly { ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.buttonStyle(.plain).lineLimit(1).fixedSize().frame(minWidth: 44, minHeight: 44)
                        .disabled(importing || cameraOpening).accessibilityIdentifier("event-photo-capture-done")
                } }
            }
            .interactiveDismissDisabled(importing || cameraOpening)
            .fullScreenCover(isPresented: $cameraVisible) { let session = store.photoSessionID; PhoneCamera(onPhoto: { store.save($0, expectedSession: session); cameraVisible = false }, onCancel: { cameraVisible = false }).ignoresSafeArea() }
            .onChange(of: selected) { _, items in
                guard !items.isEmpty else { return }
                let session = store.photoSessionID
                Task { importing = true; defer { importing = false; selected = [] }
                    for item in items { do {
                        let data = try await item.loadTransferable(type: Data.self)
                        guard session == store.photoSessionID else { return }
                        if let data { store.saveImported(data, expectedSession: session) } else { store.errorMessage = "A selected photo could not be loaded." }
                    } catch { guard session == store.photoSessionID else { return }; store.errorMessage = "Could not import photo: \(error.localizedDescription)" } }
                }
            }
            .alert("Camera", isPresented: Binding(get: { cameraError != nil }, set: { if !$0 { cameraError = nil } })) {
                Button("OK", role: .cancel) { cameraError = nil }
                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            } message: { Text(cameraError ?? "") }
        }
    }
    @MainActor private func openCamera() async {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { cameraError = "Use a physical iPhone to take photos. You can import photos in the simulator."; return }
        cameraOpening = true; defer { cameraOpening = false }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        var allowed = status == .authorized
        if status == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
        if allowed { cameraVisible = true } else { cameraError = "Allow camera access in Settings to take photos." }
    }
}

struct PhotosPage: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @EnvironmentObject private var event: EventUploadModel
    @EnvironmentObject private var journey: CustomerJourney
    @EnvironmentObject private var store: PhotoStore
    @EnvironmentObject private var commerce: CommerceModel
    @State private var deleting: SavedPhoto?
    @EnvironmentObject private var cloudPhotos: AzurePhotosModel
    @EnvironmentObject private var auth: AzureSignInModel

    var body: some View { NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 20) {
        BrandHeading(title: "Your little keepsakes.")
        MagnetShopLink()
        Text("Choose your photos, then continue to select a pack and review your crops.")
        Button { journey.openOrder() } label: { Text(store.order.items.isEmpty ? "Order photo magnets" : "Continue with \(store.order.items.count) photos →").font(.body.weight(.semibold)).foregroundStyle(ivory) }.buttonStyle(CustomerPrimaryButtonStyle()).tint(olive)
        if auth.accountID == nil {
            Text("Sign in from Account to sync these photos to your private gallery.").brandFont(size: 13, relativeTo: .footnote)
        } else {
            Text("Your photos sync automatically to your private online gallery.").brandFont(size: 13, relativeTo: .footnote)
            if let message = cloudPhotos.message { Text(message).brandFont(size: 13, relativeTo: .footnote).accessibilityAddTraits(.updatesFrequently) }
            if cloudPhotos.waitingPhotoCount > 0 || cloudPhotos.hasPendingUpload {
                Text("\(cloudPhotos.waitingPhotoCount) photos waiting to sync").brandFont(size: 13, relativeTo: .footnote)
                Button("Retry gallery sync") { Task { if let account = auth.accountID { await cloudPhotos.syncLocalPhotos(store.photos, accountID: account) } } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(cloudPhotos.busy)
            }
        }
        if store.photos.isEmpty { ContentUnavailableView("Your tray is ready", systemImage: "photo", description: Text("Take or import a photo from Capture.")) }
        LazyVGrid(columns: adaptivePhotoColumns(accessibility: textSize.isAccessibilitySize), spacing: 16) {
            ForEach(store.photos) { photo in VStack {
                LocalPhotoImage(photo: photo).frame(height: 155).frame(maxWidth: .infinity).background(.white).clipShape(RoundedRectangle(cornerRadius: 14))
                Button { store.toggleSelection(photo) } label: { Label(store.order.items.contains(where: { $0.id == photo.id }) ? "Selected" : "Select", systemImage: store.order.items.contains(where: { $0.id == photo.id }) ? "checkmark.circle.fill" : "circle") }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(commerce.busy)
                if auth.accountID != nil {
                    Label(cloudPhotos.syncStatus(for: photo), systemImage: "icloud").brandFont(size: 13, relativeTo: .footnote)
                }
                Button("Remove", role: .destructive) { deleting = photo }.buttonStyle(CustomerSecondaryButtonStyle()).brandFont(size: 13, relativeTo: .footnote).disabled(commerce.busy || commerce.pendingCheckout != nil || event.hasQueuedUploads || event.busy)
            } }
        }
    }.readableContent(maxWidth: 1200).padding(24) }.background(ivory).foregroundStyle(olive).navigationTitle("My photos").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove this saved photo?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let photo = deleting { store.remove(photo) }; deleting = nil }
        } message: { Text("The original in your phone’s Photos library is unaffected.") }
    } }
}

// Production preparation build: photo access is active; checkout and physical printing remain closed.
enum AzureAuthMode: String, CaseIterable { case signIn = "Sign in", signUp = "Create account", reset = "Reset password" }
enum AzureAuthStep { case credentials, code, password }
@MainActor
final class AzureSignInModel: NSObject, ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var email: String?
    @Published private(set) var accountID: UUID? { didSet { if oldValue != accountID { requestGeneration = UUID(); accountDidChange?(accountID) } } }
    var accountDidChange: ((UUID?) -> Void)?
    private var requestGeneration = UUID()
    @Published private(set) var boothEnabled = false
    @Published private(set) var ownerVerified = false
    private var ownerProof: String?
    private var ownerProofExpires = Date.distantPast
    @Published private(set) var message: String?
    @Published var loginEmail = ""
    @Published var password = ""
    @Published var confirmation = ""
    @Published var code = ""
    @Published private(set) var mode: AzureAuthMode = .signIn
    @Published private(set) var step: AzureAuthStep = .credentials
    private var application: MSALNativeAuthPublicClientApplication?
    private var user: MSALNativeAuthUserAccountResult?
    private var signInCode: SignInCodeRequiredState?
    private var signInPassword: SignInPasswordRequiredState?
    private var signUpCode: SignUpCodeRequiredState?
    private var signUpPassword: SignUpPasswordRequiredState?
    private var resetCode: ResetPasswordCodeRequiredState?
    private var resetPassword: ResetPasswordRequiredState?
    private let scopes = ["api://d14bd791-fa8b-4688-a303-3d29b4ccddea/Customer.Access"]
    override init() {
        super.init()
        do {
            let config = try MSALNativeAuthPublicClientApplicationConfig(clientId: "ae3f0867-acfd-4b78-8ea0-d20d039cfce8", tenantSubdomain: "elunoraprototype", challengeTypes: [.OOB, .password])
            config.cacheConfig.keychainSharingGroup = "com.atelierelunora.azureproduction"
            application = try MSALNativeAuthPublicClientApplication(nativeAuthConfiguration: config)
            if let cached = application?.getNativeAuthUserAccount() { onSignInCompleted(result: cached) }
        } catch { message = "Sign-in could not be configured. Please reopen the app." }
    }
    func selectMode(_ mode: AzureAuthMode) {
        guard !busy else { return }; clearFlow(); self.mode = mode; message = nil
    }
    private func clearFlow() {
        signInCode = nil; signInPassword = nil; signUpCode = nil; signUpPassword = nil; resetCode = nil; resetPassword = nil
        password = ""; confirmation = ""; code = ""; step = .credentials
    }
    private func fail(_ text: String) { OwnerDiagnostics.shared.record(.signIn); busy = false; password = ""; confirmation = ""; code = ""; message = text }
    func begin(useCode: Bool = false) {
        guard !busy, let application else { return }
        let username = loginEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard username.contains("@"), !username.contains(" ") else { message = "Enter your email address."; return }
        if mode != .reset && !useCode && password.isEmpty { message = "Enter your password."; return }
        if mode == .signUp && (password.count < 8 || password != confirmation) { message = "Choose a password of at least 8 characters and enter it again to confirm."; return }
        loginEmail = username; busy = true; message = nil
        switch mode {
        case .signIn:
            let parameters = MSALNativeAuthSignInParameters(username: username); parameters.password = useCode ? nil : password; parameters.scopes = scopes
            application.signIn(parameters: parameters, delegate: self)
        case .signUp:
            let parameters = MSALNativeAuthSignUpParameters(username: username); parameters.password = password
            application.signUp(parameters: parameters, delegate: self)
        case .reset: application.resetPassword(parameters: MSALNativeAuthResetPasswordParameters(username: username), delegate: self)
        }
        password = ""; confirmation = ""
    }
    func submitCode() {
        guard !busy else { return }; let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { message = "Enter the verification code from your email."; return }
        busy = true; message = nil; code = ""
        if let signInCode { signInCode.submitCode(code: value, delegate: self) }
        else if let signUpCode { signUpCode.submitCode(code: value, delegate: self) }
        else if let resetCode { resetCode.submitCode(code: value, delegate: self) }
        else { fail("This verification expired. Start again.") }
    }
    func resendCode() {
        guard !busy else { return }; busy = true; message = nil
        if let signInCode { signInCode.resendCode(delegate: self) }
        else if let signUpCode { signUpCode.resendCode(delegate: self) }
        else if let resetCode { resetCode.resendCode(delegate: self) }
        else { fail("This verification expired. Start again.") }
    }
    func submitPassword() {
        guard !busy, !password.isEmpty else { return }
        if mode != .signIn && (password.count < 8 || password != confirmation) { message = "Choose a password of at least 8 characters and enter it again to confirm."; return }
        let value = password; password = ""; confirmation = ""; busy = true; message = nil
        if let signInPassword { signInPassword.submitPassword(password: value, delegate: self) }
        else if let signUpPassword { signUpPassword.submitPassword(password: value, delegate: self) }
        else if let resetPassword { resetPassword.submitPassword(password: value, delegate: self) }
        else { fail("This request expired. Start again.") }
    }
    func accessToken() async throws -> String {
        guard let user, let application else { throw AzurePhotoFailure("Please sign in to continue.") }
        // Use the original native client: MSAL 2.16.1's user-result helper creates
        // another client with the default keychain group instead of our private group.
        return try await withCheckedThrowingContinuation { continuation in
            let parameters = MSALSilentTokenParameters(scopes: scopes, account: user.account)
            application.acquireTokenSilent(with: parameters) { result, error in
                if let result { continuation.resume(returning: result.accessToken) }
                else {
                    let code = (error as NSError?)?.code ?? 0
                    let message = code == MSALError.interactionRequired.rawValue
                        ? "Your session expired. Sign out, then sign in again."
                        : "Couldn’t connect your sign-in. Check your connection and tap Refresh account."
                    continuation.resume(throwing: AzurePhotoFailure(message))
                }
            }
        }
    }
    private struct AccountEnvelope: Decodable {
        struct CustomerAccount: Decodable { let id: UUID; let environment: String; let boothEnabled: Bool? }
        let account: CustomerAccount
    }

    private func loadAccount(token: String) async {
        defer { busy = false }
        do {
            var request = URLRequest(url: URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/customer/account")!)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard http.statusCode == 200 else {
                OwnerDiagnostics.shared.record(.account, status: http.statusCode, code: (try? JSONDecoder().decode(AzureAPIError.self, from: data))?.error)
                message = http.statusCode == 401 ? "Your sign-in needs to be renewed. Sign out and continue with email again." : "Your account is temporarily unavailable. Please try again."
                return
            }
            let result = try JSONDecoder().decode(AccountEnvelope.self, from: data)
            guard result.account.environment == "production" else { throw URLError(.badServerResponse) }
            if accountID != result.account.id { clearOwnerVerification() }; accountID = result.account.id; boothEnabled = result.account.boothEnabled ?? false; message = nil
        } catch { OwnerDiagnostics.shared.record(.account, error: error); message = "Couldn’t load your account. Check your connection and try again." }
    }

    func retryAccount() {
        guard !busy, user != nil else { return }; busy = true; message = nil
        Task { do { await loadAccount(token: try await accessToken()) } catch { fail(error.localizedDescription) } }
    }
    func authenticatedRequest(path: String, method: String = "GET", data: Data? = nil, headers: [String: String] = [:]) async throws -> Data {
        guard let expectedAccount = accountID else { throw AzurePhotoFailure("Sign in to your account first.") }
        let expectedGeneration = requestGeneration
        let token: String
        do { token = try await accessToken() } catch { OwnerDiagnostics.shared.record(.signIn, error: error); throw error }
        guard accountID == expectedAccount, requestGeneration == expectedGeneration else { throw CancellationError() }
        var request = URLRequest(url: URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/" + path)!)
        request.httpMethod = method; request.httpBody = data
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if ownerProofExpires > Date(), let ownerProof { request.setValue(ownerProof, forHTTPHeaderField: "X-Owner-Proof") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.cachePolicy = .reloadIgnoringLocalCacheData; request.timeoutInterval = 30
        let body: Data; let response: URLResponse
        do { (body, response) = try await URLSession.shared.data(for: request) } catch { OwnerDiagnostics.shared.record(.route(path), error: error); throw error }
        guard accountID == expectedAccount, requestGeneration == expectedGeneration else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let error = (try? JSONDecoder().decode(AzureAPIError.self, from: body))?.error
            OwnerDiagnostics.shared.record(.route(path), status: http.statusCode, code: error)
            if error == "owner_verification_required" { clearOwnerVerification() }
            throw AzurePhotoFailure.message(for: error, status: http.statusCode)
        }
        return body
    }

    func verifyOwnerCode(_ code: String) async throws {
        struct Proof: Decodable { let proof: String; let expiresInSeconds: Int; let ownerVerified: Bool }
        let data = try await authenticatedRequest(path: "owner/verification/verify", method: "POST", data: JSONSerialization.data(withJSONObject: ["code": code]), headers: ["Content-Type": "application/json"])
        let reply = try JSONDecoder().decode(Proof.self, from: data)
        guard reply.ownerVerified, reply.proof.count == 43, reply.expiresInSeconds > 0, reply.expiresInSeconds <= 900 else { throw URLError(.badServerResponse) }
        ownerProof = reply.proof; ownerProofExpires = Date().addingTimeInterval(TimeInterval(reply.expiresInSeconds)); ownerVerified = true
    }
    func clearOwnerVerification() { ownerProof = nil; ownerProofExpires = .distantPast; ownerVerified = false }
    func signOutOwner() async {
        if boothEnabled, user != nil {
            do { _ = try await authenticatedRequest(path: "owner/verification/revoke", method: "POST") }
            catch { message = "Could not end owner verification. Check your connection and try signing out again."; return }
        }
        signOut()
    }
    func signOut() {
        clearOwnerVerification()
        guard !busy, let application, let user else { return }
        do { try application.remove(user.account); self.user = nil; email = nil; accountID = nil; boothEnabled = false; clearFlow(); mode = .signIn; message = nil }
        catch { message = "Could not clear this sign-in. Please try again." }
    }
}
extension AzureSignInModel: SignInStartDelegate, SignInVerifyCodeDelegate, SignInResendCodeDelegate, SignInPasswordRequiredDelegate, SignUpStartDelegate, SignUpVerifyCodeDelegate, SignUpResendCodeDelegate, SignUpPasswordRequiredDelegate, SignInAfterSignUpDelegate, ResetPasswordStartDelegate, ResetPasswordVerifyCodeDelegate, ResetPasswordResendCodeDelegate, ResetPasswordRequiredDelegate, SignInAfterResetPasswordDelegate {
    func onSignInCompleted(result: MSALNativeAuthUserAccountResult) {
        user = result; email = result.account.username ?? loginEmail; clearFlow(); busy = true
        Task { do { await loadAccount(token: try await accessToken()) } catch { fail(error.localizedDescription) } }
    }
    func onSignInCodeRequired(newState: SignInCodeRequiredState, sentTo: String, channelTargetType: MSALNativeAuthChannelType, codeLength: Int) { signInCode = newState; step = .code; busy = false; message = "Enter the code sent to your email. This account currently uses email-code sign-in." }
    func onSignInPasswordRequired(newState: SignInPasswordRequiredState) { signInPassword = newState; step = .password; busy = false }
    func onSignInStartError(error: SignInStartError) { fail(error.isUserNotFound ? "We couldn’t sign in with those details. Check your email, or choose Create account." : error.isInvalidCredentials ? "We couldn’t sign in with those details. Check your email and password." : "Sign-in could not finish. Check your connection and try again.") }
    func onSignInPasswordRequiredError(error: PasswordRequiredError, newState: SignInPasswordRequiredState?) { signInPassword = newState; fail("We couldn’t sign in with those details. Check your email and password.") }
    func onSignInVerifyCodeError(error: VerifyCodeError, newState: SignInCodeRequiredState?) { signInCode = newState; fail("The code was not accepted. Check it or request a new one.") }
    func onSignInResendCodeError(error: ResendCodeError, newState: SignInCodeRequiredState?) { signInCode = newState; fail("A new code could not be sent. Wait a moment and try again.") }
    func onSignInResendCodeCodeRequired(newState: SignInCodeRequiredState, sentTo: String, channelTargetType: MSALNativeAuthChannelType, codeLength: Int) { onSignInCodeRequired(newState: newState, sentTo: sentTo, channelTargetType: channelTargetType, codeLength: codeLength) }
    func onSignUpCodeRequired(newState: SignUpCodeRequiredState, sentTo: String, channelTargetType: MSALNativeAuthChannelType, codeLength: Int) { signUpCode = newState; step = .code; busy = false; message = "Enter the code sent to your email to verify your new account." }
    func onSignUpStartError(error: SignUpStartError) { fail(error.isUserAlreadyExists ? "That account already exists. Choose Sign in or Reset password." : error.isInvalidPassword ? "Choose a stronger password with upper and lowercase letters, a number, and a symbol." : "Account creation could not finish. Check your connection and try again.") }
    func onSignUpPasswordRequired(newState: SignUpPasswordRequiredState) { signUpPassword = newState; step = .password; busy = false; message = "Choose a password for your account." }
    func onSignUpPasswordRequiredError(error: PasswordRequiredError, newState: SignUpPasswordRequiredState?) { signUpPassword = newState; fail("That password was not accepted. Choose a stronger password and try again.") }
    func onSignUpVerifyCodeError(error: VerifyCodeError, newState: SignUpCodeRequiredState?) { signUpCode = newState; fail("The code was not accepted. Check it or request a new one.") }
    func onSignUpResendCodeError(error: ResendCodeError, newState: SignUpCodeRequiredState?) { signUpCode = newState; fail("A new code could not be sent. Wait a moment and try again.") }
    func onSignUpResendCodeCodeRequired(newState: SignUpCodeRequiredState, sentTo: String, channelTargetType: MSALNativeAuthChannelType, codeLength: Int) { onSignUpCodeRequired(newState: newState, sentTo: sentTo, channelTargetType: channelTargetType, codeLength: codeLength) }
    func onSignUpCompleted(newState: SignInAfterSignUpState) { let parameters = MSALNativeAuthSignInAfterSignUpParameters(); parameters.scopes = scopes; busy = true; newState.signIn(parameters: parameters, delegate: self) }
    func onSignInAfterSignUpError(error: SignInAfterSignUpError) { clearFlow(); mode = .signIn; fail("Your account was created. Please sign in to finish connecting it.") }
    func onResetPasswordCodeRequired(newState: ResetPasswordCodeRequiredState, sentTo: String, channelTargetType: MSALNativeAuthChannelType, codeLength: Int) { resetCode = newState; step = .code; busy = false; message = "Enter the email code to continue setting your password." }
    func onResetPasswordStartError(error: ResetPasswordStartError) { fail(error.isUserDoesNotHavePassword ? "This account still uses email codes. Use email-code sign-in to keep access to your saved photos." : "Password reset could not start. Check your email and try again.") }
    func onResetPasswordVerifyCodeError(error: VerifyCodeError, newState: ResetPasswordCodeRequiredState?) { resetCode = newState; fail("The code was not accepted. Check it or request a new one.") }
    func onResetPasswordResendCodeError(error: ResendCodeError, newState: ResetPasswordCodeRequiredState?) { resetCode = newState; fail("A new code could not be sent. Wait a moment and try again.") }
    func onResetPasswordResendCodeRequired(newState: ResetPasswordCodeRequiredState, sentTo: String, channelTargetType: MSALNativeAuthChannelType, codeLength: Int) { onResetPasswordCodeRequired(newState: newState, sentTo: sentTo, channelTargetType: channelTargetType, codeLength: codeLength) }
    func onPasswordRequired(newState: ResetPasswordRequiredState) { resetPassword = newState; step = .password; busy = false; message = "Choose your new password." }
    func onResetPasswordRequiredError(error: PasswordRequiredError, newState: ResetPasswordRequiredState?) { resetPassword = newState; fail("That password was not accepted. Choose a stronger password and try again.") }
    func onResetPasswordCompleted(newState: SignInAfterResetPasswordState) { let parameters = MSALNativeAuthSignInAfterResetPasswordParameters(); parameters.scopes = scopes; busy = true; newState.signIn(parameters: parameters, delegate: self) }
    func onSignInAfterResetPasswordError(error: SignInAfterResetPasswordError) { clearFlow(); mode = .signIn; fail("Your password was updated. Please sign in with your new password.") }
}

struct AzureSignInView: View {
    @ObservedObject var model: AzureSignInModel
    @ObservedObject var photos: AzurePhotosModel
    var openBooth: () -> Void
    var showsOwnerActions = true
    var showsDone = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView { VStack(alignment: .leading, spacing: 24) {
                BrandHeading(title: "Made to be kept.")
                Text("Your account").brandFont(.emphasis, size: 22, relativeTo: .title2)
                if let email = model.email {
                    Label("Signed in", systemImage: "checkmark.circle.fill")
                    Text(email).textSelection(.enabled)
                    if model.accountID != nil { Label(model.boothEnabled ? "Owner account connected" : "Customer account connected", systemImage: "person.crop.circle.badge.checkmark") }
                    Button(model.busy ? "Loading account…" : "Refresh account") { model.retryAccount() }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy)
                    if model.boothEnabled && showsOwnerActions {
                        Label("Owner booth access", systemImage: "camera.fill")
                        Button("Open owner booth", action: openBooth).buttonStyle(CustomerPrimaryButtonStyle())
                        Text("Take a photo in Capture and wait for it to sync from My photos, then create its invitation in the booth.")
                    }
                    Button("Sign out", role: .destructive) { Task { await model.signOutOwner(); if model.accountID == nil { photos.clearSession() } } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(model.busy || photos.busy)
                } else {
                    if !photos.invitationInput.isEmpty {
                        Label("Booth photo invitation saved", systemImage: "photo.badge.checkmark")
                        Text("Sign in or create an account with the email entered at the booth. Then add your photo in Galleries.").font(.footnote)
                        Button("Clear invitation on this phone") { photos.forgetInvitation() }.buttonStyle(CustomerSecondaryButtonStyle())
                    }
                    AzureNativeAuthForm(model: model)
                }
                if let message = model.message { Text(message) }
                Divider()
                Text("Azure production · Checkout remains paused during preparation.").font(.footnote)
            }.padding(24) }.frame(maxWidth: .infinity, maxHeight: .infinity).background(ivory.ignoresSafeArea()).foregroundStyle(olive).navigationTitle("Account").navigationBarTitleDisplayMode(.inline)
                .toolbar { if showsDone { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(model.busy) } } }
        }
    }
}

struct AzureCustomerHome: View {
    @StateObject private var auth: AzureSignInModel
    @StateObject private var photos: AzurePhotosModel
    @StateObject private var store: PhotoStore
    @StateObject private var fonts = BrandFontStore()
    @StateObject private var journey: CustomerJourney
    @StateObject private var commerce: CommerceModel
    @StateObject private var event: EventUploadModel
    @State private var tab: CustomerTab = .capture
    @Environment(\.scenePhase) private var scenePhase
    @State private var customerPreview = false
    @State private var customerNavigationID = UUID()
    init() {
        let navigation = CustomerJourney()
        _journey = StateObject(wrappedValue: navigation)
        let model = AzureSignInModel()
        _auth = StateObject(wrappedValue: model)
        let privatePhotos = AzurePhotosModel(auth: model)
        _photos = StateObject(wrappedValue: privatePhotos)
        let privateStore = PhotoStore(accountScoped: true)
        _store = StateObject(wrappedValue: privateStore)

        let originalCommerce = CommerceModel(base: URL(string: "https://api-elunora-production-nvo32m3ban2cc.azurewebsites.net/api/")!, restoresSavedSession: true)
        originalCommerce.azureAuth = model
        _commerce = StateObject(wrappedValue: originalCommerce)
        let guestUploads = EventUploadModel(azureAuth: model)
        _event = StateObject(wrappedValue: guestUploads)
        model.accountDidChange = { [weak privateStore, weak privatePhotos, weak guestUploads, weak navigation] identity in
            if let profile = privateStore?.eventProfileID { navigation?.accountWillChange(from: profile, to: identity) }
            privateStore?.useAccount(identity); privatePhotos?.clearSession()
            guestUploads?.useProfile(privateStore?.eventProfileID ?? "guest:" + UUID().uuidString)
        }
    }
    private var rootContent: some View {
        Group {
            if auth.accountID != nil && auth.boothEnabled && !customerPreview && journey.nativeBuilder == nil {
                AzureOwnerDashboard(auth: auth, photos: photos, switchToCustomer: { tab = .capture; customerPreview = true })
            } else {
                AzureCustomerTabsFrame(preview: auth.boothEnabled && customerPreview, busy: photos.busy, returnToBooth: { customerPreview = false }) { customerTabs.id(customerNavigationID) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ivory.ignoresSafeArea())
        .toolbarBackground(ivory, for: .tabBar, .navigationBar)
        .toolbarBackground(.visible, for: .tabBar, .navigationBar)
        .brandFont().environmentObject(fonts).environmentObject(store).environmentObject(commerce).environmentObject(event).environmentObject(journey).environmentObject(auth).environmentObject(photos)
    }
    private var gallerySyncKey: String { store.eventProfileID + ":" + store.photos.map(\.id).joined(separator: ",") }
    var body: some View {
        rootContent
        .onChange(of: auth.accountID) { previous, identity in
            if previous != nil || journey.nativeBuilder == nil { customerNavigationID = UUID() }
            customerPreview = false
            journey.showingBoothPhotos = false
        }
        // This presentation belongs to the stable root, above the account-keyed
        // customer screens. A sign-in can no longer destroy the active designer.
        .fullScreenCover(item: $journey.nativeBuilder) { builder in
            NavigationStack { NativeProductBuilder(model: builder) }
                .environmentObject(store).environmentObject(commerce).environmentObject(auth)
                .environmentObject(photos).environmentObject(journey).environmentObject(fonts)
                .tint(olive).preferredColorScheme(.light)
        }
        .task(id: gallerySyncKey) { await syncGallery() }
        .task {
            while !Task.isCancelled {
                if scenePhase == .active { await syncGallery() }
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await syncGallery() } } }
        .onChange(of: tab) { _, value in journey.tab = value }
        .onChange(of: auth.boothEnabled) { _, owner in if !owner { customerPreview = false }; Task { await commerce.useAzureAccount() } }
        .task(id: auth.accountID) { await commerce.useAzureAccount(); if auth.accountID != nil { await photos.refresh(); await syncGallery(); if !photos.invitationInput.isEmpty { journey.boothToken = photos.invitationInput; journey.showingBoothPhotos = true; customerPreview = auth.boothEnabled; tab = .galleries } } else if !photos.invitationInput.isEmpty { tab = .account } }
        .onOpenURL { url in
            if let link = EventUploadModel.productionEventURL(url) {
                customerPreview = auth.boothEnabled; journey.eventLink = IncomingEventLink(value: link); tab = .galleries
            } else if url.scheme == "elunoraazureproduction", photos.receiveInvitation(url) { journey.boothToken = photos.invitationInput; journey.showingBoothPhotos = auth.accountID != nil; customerPreview = auth.boothEnabled; tab = auth.accountID == nil ? .account : .galleries } }
        .alert("Photo library", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) { Button("OK") { store.errorMessage = nil } } message: { Text(store.errorMessage ?? "") }
    }
    private func syncGallery() async {
        guard let account = auth.accountID, store.eventProfileID == "account:" + account.uuidString else { return }
        await photos.syncLocalPhotos(store.photos, accountID: account)
    }
    private var customerTabs: some View { CustomerHome() }
}

struct AzureCustomerTabsFrame<Content: View>: View {
    let preview: Bool
    let busy: Bool
    let returnToBooth: () -> Void
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            if preview {
                HStack {
                    Text("Owner · Customer view")
                    Spacer()
                    Button("Return to studio", action: returnToBooth).buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy)
                }.font(.subheadline.weight(.semibold)).padding(12).background(ivory).foregroundStyle(olive)
            }
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(ivory.ignoresSafeArea())
    }
}

struct AzureOwnerDashboard: View {
    @ObservedObject var auth: AzureSignInModel
    @ObservedObject var photos: AzurePhotosModel
    let switchToCustomer: () -> Void
    var body: some View {
        OwnerWorkspaceView(auth: auth, photos: photos, switchToCustomer: switchToCustomer)
            .id(auth.accountID)
    }
}

@MainActor struct AzureOriginalOwnerBooth: View {
    @ObservedObject var auth: AzureSignInModel
    @ObservedObject var photos: AzurePhotosModel
    let switchToCustomer: () -> Void
    let activityDidChange: (Bool) -> Void
    @StateObject private var capture: CaptureModel
    @State private var boothActive = false
    @State private var locked = false
    @State private var unlocking = false
    @State private var events: [OwnerEvent] = []
    @State private var selectedEvent = ""
    @State private var working = false
    @State private var error: String?
    @State private var creatingEvent = false
    @State private var eventName = ""
    @State private var eventRequestID = UUID()
    @State private var sharingActive=false
    @State private var sharingUnlocking=false
    @State private var showingEventSetup = false
    @State private var preparedConfig: EventSetupConfiguration?
    init(auth: AzureSignInModel, photos: AzurePhotosModel, switchToCustomer: @escaping () -> Void, activityDidChange: @escaping (Bool) -> Void = { _ in }) {
        self.auth = auth; self.photos = photos; self.switchToCustomer = switchToCustomer; self.activityDidChange = activityDidChange
        _capture = StateObject(wrappedValue: CaptureModel(ownerEmail: "azure-" + (auth.accountID?.uuidString ?? "unverified"), isAzure: true, parseToken: { text in
            guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), parts.scheme == "https", parts.host == "api-elunora-production-nvo32m3ban2cc.azurewebsites.net", parts.path == "/api/photo-station", parts.user == nil, parts.password == nil, parts.port == nil, let fragment = parts.fragment, let items = URLComponents(string: "https://local/?" + fragment)?.queryItems, items.count == 1, items[0].name == "capture", let token = items[0].value, token.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw StationFailure(message: "Paste an Azure event capture link.") }
            return token
        }, request: { token, action, photo in
            var body: [String: Any] = ["token": token, "purpose": "capture", "action": action, "invitationVersion": 1, "sharingVersion": 1, "overlayVersion": 1]
            if let photo { body["requestId"] = photo.requestId.uuidString.lowercased(); if action == "submit" || action == "handoff" { body["jpeg"] = photo.jpeg.base64EncodedString() }; if action == "handoff" {body["frames"] = photo.frames?.map{$0.base64EncodedString()};if let design=photo.design{body["design"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(design))}}; if let gif = photo.gif { body["gif"] = gif.base64EncodedString() }; if let contact = photo.contact { body["contact"] = ["channel": contact.channel, "recipient": contact.recipient, "consent": contact.consent] } }
            let data = try await auth.authenticatedRequest(path: "station", method: "POST", data: JSONSerialization.data(withJSONObject: body), headers: ["Content-Type": "application/json"])
            guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw StationFailure(message: "Receipt unconfirmed. Keep this photo and retry.") }
            return reply
        }))
    }
    var body: some View {
        Group {
        if !auth.ownerVerified { AzureOwnerVerificationView(auth: auth, unlocking: false) {} } else {
        NavigationStack {
            List {
                Section { BrandHeading(title: "Your event studio.") }.listRowBackground(ivory)
                Section("Event") {
                    Picker("Choose event", selection: $selectedEvent) {
                        Text("Select an event").tag("")
                        ForEach(events) { Text($0.name).tag($0.id) }
                    }
                    NavigationLink {EventControlCenterView(auth:auth,eventID:selectedEvent,capture:capture).id(selectedEvent)} label:{Label("Event control center",systemImage:"slider.horizontal.3")}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(selectedEvent.isEmpty)
                    Button("Event setup & presets") { showingEventSetup = true }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(working || capture.busy || capture.pending != nil || capture.sessionActive)
                    Button("Connect selected event") { Task { await connectSelected() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(selectedEvent.isEmpty || working || capture.busy || capture.pending != nil || capture.sessionActive)
                    NavigationLink("Guest sharing and moderation") { AzureEventSharingView(auth: auth, eventID: selectedEvent, eventName: events.first { $0.id == selectedEvent }?.name ?? "Event") }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(selectedEvent.isEmpty)
                    Button("Refresh events") { Task { await loadEvents() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(working)
                    Button("Create event") { creatingEvent = true }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(working || capture.pending != nil)
                    if let config=preparedConfig,config.revision>0 {Label("Prepared · "+config.settings.printProfile.title,systemImage:"slider.horizontal.3")}
                    if !capture.eventName.isEmpty { Label(capture.eventName, systemImage: "checkmark.circle") }
                    Text(capture.notice).font(.footnote)
                    if capture.pending != nil { Text("A photo is waiting to be sent. Open the booth and finish it before switching events or accounts.").font(.footnote) }
                }
                Section("Booth") {
                    Button("Open booth setup") { locked = false; boothActive = true }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!capture.connected || working)
                    Button("Start locked booth") { locked = true; boothActive = true }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(!capture.connected || working)
                    Text("Guests can capture, retake and approve photos. Leaving locked booth mode requires a fresh owner authenticator code. Enable iOS Guided Access to prevent leaving the app itself.").font(.footnote)
                    Text("Approved photos enter this event’s gallery. Review the print queue and printer connection before starting your event.").font(.footnote)
                    Button("Start automatic sharing station"){UserDefaults.standard.set(selectedEvent,forKey:"handoff-event-"+(auth.accountID?.uuidString ?? "unverified"));sharingActive=true}.buttonStyle(CustomerSecondaryButtonStyle()).disabled(selectedEvent.isEmpty)
                    NavigationLink("Private QR sharing station"){BoothSharingStation()}.buttonStyle(CustomerSecondaryButtonStyle())
                    NavigationLink("Photos and customer invitations") {
                        ScrollView { AzurePhotoSection(model: photos, boothEnabled: true, showsInvitationClaim: false).padding(24) }.background(ivory).navigationTitle("Booth photos")
                    }.buttonStyle(CustomerSecondaryButtonStyle())
                }
                if working { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }.font(.body).foregroundStyle(olive).textCase(nil).scrollContentBackground(.hidden).background(ivory).navigationTitle("Booth")
                .task { await loadEvents() }
                .onChange(of: working || capture.busy || capture.pending != nil || capture.sessionActive, initial: true) { _, busy in activityDidChange(busy) }
                .fullScreenCover(isPresented:$sharingActive){NavigationStack{AutomaticReviewStation(auth:auth,eventID:selectedEvent).toolbar{ToolbarItem(placement:.topBarTrailing){Button("Owner controls"){sharingUnlocking=true}}}}.sheet(isPresented:$sharingUnlocking){AzureOwnerVerificationView(auth:auth,unlocking:true){sharingUnlocking=false;sharingActive=false}}.interactiveDismissDisabled()}
                .sheet(isPresented:$showingEventSetup) {
                    OwnerEventSetupView(auth:auth,event:selectedEvent) { event in
                        selectedEvent=event;await connectSelected()
                    }
                }
                .onChange(of:selectedEvent){_,_ in preparedConfig=nil}
                .fullScreenCover(isPresented: $boothActive) {
                    BoothCaptureView(capture: capture, locked: $locked, requestUnlock: { unlocking = true }, closeBooth: { if !locked { boothActive = false } },heartbeat:{if capture.connected,let event=capture.artworkEventID{await BoothStationPresence.ping(auth:auth,eventID:event,role:"camera",eventKey:capture.designEventKey)}},readinessAuth:auth)
                        .sheet(isPresented: $unlocking) { AzureOwnerVerificationView(auth: auth, unlocking: true) { locked = false; unlocking = false } }
                        .font(.body).interactiveDismissDisabled()
                        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
                        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
                }
                .sheet(isPresented: $creatingEvent) {
                    NavigationStack { Form {
                        TextField("Event name", text: $eventName)
                        Text("Create a new event in your production studio.").font(.footnote)
                        Button("Create event") { Task { await createEvent() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(working || eventName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if let error { Text(error).foregroundStyle(.red) }
                    }.navigationTitle("New event").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { creatingEvent = false }.disabled(working) } } }
                }
        }
        }
        }
    }
    private func loadEvents() async {
        guard !working else { return }; working = true; error = nil; defer { working = false }
        do { events = try JSONDecoder().decode(OwnerEventsReply.self, from: await auth.authenticatedRequest(path: "owner")).events.filter { $0.active && $0.deleted_at == nil && $0.purge_started_at == nil };if selectedEvent.isEmpty,let saved=UserDefaults.standard.string(forKey:"handoff-event-"+(auth.accountID?.uuidString ?? "unverified")) ?? capture.artworkEventID,events.contains(where:{$0.id.lowercased()==saved.lowercased()}){selectedEvent=saved} }
        catch { self.error = error.localizedDescription }
    }
    private func connectSelected() async {
        guard !working, capture.pending == nil, !capture.sessionActive, !capture.busy, !selectedEvent.isEmpty else { return }; working = true; error = nil; defer { working = false }
        do {
            let event=selectedEvent;let account=auth.accountID
            let setup=try JSONDecoder().decode(EventSetupReply.self,from:await auth.authenticatedRequest(path:"owner/events/"+event+"/setup"))
            guard auth.ownerVerified,auth.accountID==account,selectedEvent==event,setup.event.id.lowercased()==event.lowercased(),setup.setup.valid else {return}
            let data = try await auth.authenticatedRequest(path: "owner/station/" + event, method: "POST", data: JSONSerialization.data(withJSONObject: ["action": "create", "purpose": "capture"]), headers: ["Content-Type": "application/json"])
            let station = try JSONDecoder().decode(OwnerStationReply.self, from: data)
            guard auth.ownerVerified,auth.accountID==account,selectedEvent==event else{return}
            capture.link = station.url; await capture.connect(eventID:event)
            if capture.connected,auth.ownerVerified,auth.accountID==account,selectedEvent==event {
                try setup.setup.applyToBooth(eventKey:capture.designEventKey);preparedConfig=setup.setup
            }
        } catch { self.error = error.localizedDescription }
    }
    private func createEvent() async {
        guard !working else { return }; working = true; error = nil
        do {
            let body: [String: Any] = ["id": eventRequestID.uuidString.lowercased(), "name": eventName]
            _ = try await auth.authenticatedRequest(path: "owner", method: "POST", data: JSONSerialization.data(withJSONObject: body), headers: ["Content-Type": "application/json"])
            eventName = ""; eventRequestID = UUID(); creatingEvent = false
        } catch { self.error = error.localizedDescription }
        working = false; if !creatingEvent { await loadEvents() }
    }
}

struct AzureNativeAuthForm: View {
    @ObservedObject var model: AzureSignInModel
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if model.step == .credentials {
                Text(model.mode.rawValue).brandFont(.emphasis, size: 22, relativeTo: .title2)
                TextField("Email address", text: $model.loginEmail).keyboardType(.emailAddress).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).focused($focused)
                if model.mode != .reset {
                    SecureField("Password", text: $model.password).textContentType(model.mode == .signUp ? .newPassword : .password).textFieldStyle(.roundedBorder).focused($focused)
                    if model.mode == .signUp { SecureField("Confirm password", text: $model.confirmation).textContentType(.newPassword).textFieldStyle(.roundedBorder).focused($focused) }
                } else { Text("We’ll email a code to verify your account before you choose a new password.").font(.footnote) }
                Button { focused = false; model.begin() } label: { Text(model.busy ? "Please wait…" : model.mode == .reset ? "Send verification code" : model.mode.rawValue).foregroundStyle(ivory).frame(maxWidth: .infinity) }.buttonStyle(CustomerPrimaryButtonStyle())
                HStack { ForEach(AzureAuthMode.allCases.filter { $0 != model.mode }, id: \.self) { mode in Button(mode.rawValue) { model.selectMode(mode) }.buttonStyle(CustomerSecondaryButtonStyle()).font(.callout) } }
                if model.mode == .signIn { Button("Use an email code instead") { focused = false; model.begin(useCode: true) }.buttonStyle(CustomerSecondaryButtonStyle()).font(.callout) }
            } else if model.step == .code {
                Text("Check your email").brandFont(.emphasis, size: 22, relativeTo: .title2)
                Text(model.loginEmail)
                TextField("Verification code", text: $model.code).keyboardType(.numberPad).textContentType(.oneTimeCode).textFieldStyle(.roundedBorder).focused($focused)
                Button { focused = false; model.submitCode() } label: { Text("Verify email").foregroundStyle(ivory).frame(maxWidth: .infinity) }.buttonStyle(CustomerPrimaryButtonStyle())
                Button("Send a new code") { focused = false; model.resendCode() }.buttonStyle(CustomerSecondaryButtonStyle())
                Button("Start again") { focused = false; model.selectMode(model.mode) }.buttonStyle(CustomerSecondaryButtonStyle())
            } else {
                Text(model.mode == .signIn ? "Enter your password" : "Choose your password").brandFont(.emphasis, size: 22, relativeTo: .title2)
                SecureField("Password", text: $model.password).textContentType(model.mode == .signIn ? .password : .newPassword).textFieldStyle(.roundedBorder).focused($focused)
                if model.mode != .signIn { SecureField("Confirm password", text: $model.confirmation).textContentType(.newPassword).textFieldStyle(.roundedBorder).focused($focused) }
                Button { focused = false; model.submitPassword() } label: { Text("Continue").foregroundStyle(ivory).frame(maxWidth: .infinity) }.buttonStyle(CustomerPrimaryButtonStyle())
                Button("Start again") { focused = false; model.selectMode(model.mode) }.buttonStyle(CustomerSecondaryButtonStyle())
            }
            if model.busy { ProgressView("Please wait…") }
        }.disabled(model.busy).onDisappear { focused = false; model.password = ""; model.confirmation = ""; model.code = "" }
    }
}

private struct AzureShareLinks: Decodable { let links: [AzureShareLink] }
private struct AzureShareLink: Decodable, Identifiable { let id: String; let closesAt: String; let revoked: Bool; let guestLimit: Int; let moderation: Bool }
private struct AzureSubmissions: Decodable { let photos: [AzureSubmission] }
private struct AzureSubmission: Decodable, Identifiable { let id: String; let filename: String; let status: String }
@MainActor struct AzureEventSharingView: View {
    @ObservedObject var auth: AzureSignInModel
    let eventID: String
    let eventName: String
    @State private var welcome = "Share your favourite moments with us."
    @State private var moderation = true
    @State private var limit = 12
    @State private var deadline = Date().addingTimeInterval(7 * 86400)
    @State private var requestID = UUID()
    @State private var token = ""
    @State private var url: URL?
    @State private var links: [AzureShareLink] = []
    @State private var photos: [AzureSubmission] = []
    @State private var busy = false
    @State private var error: String?
    @State private var frozen = false
    var body: some View {
        List {
            Section { BrandHeading(title: eventName) }.listRowBackground(ivory)
            Section("Guest sharing") {
                TextField("Welcome message", text: $welcome, axis: .vertical).disabled(frozen || busy)
                Toggle("Review photos before sharing", isOn: $moderation).disabled(frozen || busy)
                Stepper("Up to \(limit) photos per guest", value: $limit, in: 1...50).disabled(frozen || busy)
                DatePicker("Upload deadline", selection: $deadline, in: Date()...Date().addingTimeInterval(30 * 86400)).disabled(frozen || busy)
                if let url {
                    if let qr = qrImage(url.absoluteString) { Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 230).accessibilityLabel("Event sharing QR code") }
                    ShareLink("Share event link", item: url)
                    .buttonStyle(CustomerSecondaryButtonStyle())
                Text(url.absoluteString).font(.caption).textSelection(.enabled)
                    Button("Prepare another link") { self.url = nil; token = ""; requestID = UUID(); frozen = false }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy)
                } else {
                    Button("Create sharing link") { Task { await create() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy)
                }
                Text("Guests use the preview app without signing in. Each phone sees its own submissions. These uploads do not print automatically.").font(.footnote)
            }
            Section("Sharing links") {
                ForEach(links) { link in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(link.revoked ? "Revoked" : "Closes " + (CustomerDates.parse(link.closesAt)?.formatted(date: .abbreviated, time: .shortened) ?? link.closesAt))
                        if !link.revoked { Button("Revoke link and guest access", role: .destructive) { Task { let changed = await change(path: "sharing", body: ["action":"revoke", "id":link.id]); if changed && link.id.lowercased() == requestID.uuidString.lowercased() { url = nil; token = ""; requestID = UUID(); frozen = false } } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy) }
                    }
                }
                Text("Links are shown only when created. Create a new one if you no longer have the original; revoke any you no longer need.").font(.footnote)
            }
            Section("Guest submissions") {
                if photos.isEmpty { Text("No guest submissions yet.") }
                ForEach(photos) { photo in
                    VStack(alignment: .leading, spacing: 10) {
                        AzureSubmissionPreview(auth: auth, id: photo.id).frame(height: 150)
                        Text(photo.status.capitalized)
                        HStack {
                            Button("Approve") { Task { _ = await change(path: "submissions", body: ["id":photo.id,"status":"approved"]) } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy || photo.status == "approved")
                            Button("Reject", role: .destructive) { Task { _ = await change(path: "submissions", body: ["id":photo.id,"status":"rejected"]) } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy || photo.status == "rejected")
                        }.buttonStyle(CustomerSecondaryButtonStyle())
                    }
                }
                Button("Refresh") { Task { await refresh() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy)
            }
            if busy { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
        }.foregroundStyle(olive).scrollContentBackground(.hidden).background(ivory).navigationTitle("Event sharing").task { await refresh() }
    }
    private func create() async {
        guard !busy else { return }; busy = true; error = nil; defer { busy = false }
        do {
            guard welcome.count <= 500, deadline > Date() else { throw CustomerError(message: "Use a welcome message of up to 500 characters and a future deadline.") }
            if token.isEmpty { var bytes = [UInt8](repeating: 0, count: 32); guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CustomerError(message: "Could not create a private link. Retry.") }; token = bytes.map { String(format: "%02x", $0) }.joined() }
            frozen = true
            let data = try await auth.authenticatedRequest(path: "owner/events/" + eventID + "/sharing", method: "POST", data: JSONSerialization.data(withJSONObject: ["action":"create","id":requestID.uuidString.lowercased(),"token":token,"welcome":welcome,"moderation":moderation,"guestLimit":limit,"closesAt":ISO8601DateFormatter().string(from: deadline)]), headers: ["Content-Type":"application/json"])
            guard let value = (try JSONSerialization.jsonObject(with: data) as? [String:Any])?["url"] as? String, let verified = URL(string: value), (try? EventUploadModel.linkToken(value, azure: true)) == token else { throw CustomerError(message: "The sharing link could not be verified. Retry.") }
            url = verified; try await load()
        } catch { self.error = error.localizedDescription }
    }
    private func load() async throws {
        links = try JSONDecoder().decode(AzureShareLinks.self, from: await auth.authenticatedRequest(path: "owner/events/" + eventID + "/sharing")).links
        photos = try JSONDecoder().decode(AzureSubmissions.self, from: await auth.authenticatedRequest(path: "owner/events/" + eventID + "/submissions")).photos
    }
    private func refresh() async { guard !busy else { return }; busy = true; error = nil; defer { busy = false }; do { try await load() } catch { self.error = error.localizedDescription } }
    private func change(path: String, body: [String:Any]) async -> Bool {
        guard !busy else { return false }; busy = true; error = nil; defer { busy = false }
        do { _ = try await auth.authenticatedRequest(path: "owner/events/" + eventID + "/" + path, method: "POST", data: JSONSerialization.data(withJSONObject: body), headers: ["Content-Type":"application/json"]); try await load(); return true } catch { self.error = error.localizedDescription; return false }
    }
    private func qrImage(_ value: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(value.utf8)
        guard let output = filter.outputImage, let cg = CIContext().createCGImage(output.transformed(by: CGAffineTransform(scaleX: 8, y: 8)), from: output.extent.applying(CGAffineTransform(scaleX: 8, y: 8))) else { return nil }
        return UIImage(cgImage: cg)
    }
}
private struct AzureSubmissionPreview: View {
    @ObservedObject var auth: AzureSignInModel
    let id: String
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group { if let image { Image(uiImage: image).resizable().scaledToFit() } else if failed { Text("Preview unavailable. Refresh and retry.").font(.caption) } else { ProgressView() } }
            .task(id: id) { do { let data = try await auth.authenticatedRequest(path: "customer/booth/photos/" + id + "/preview"); try Task.checkCancellation(); image = UIImage(data: data); failed = image == nil } catch { failed = true } }
    }
}
