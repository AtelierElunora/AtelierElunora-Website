import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct NativeShopCheckout: Codable, Identifiable, Equatable {
    let reference: String
    let checkoutUrl: String
    let subtotalCents: Int
    let currency: String
    let quantity: Int
    var id: String { reference }
    var price: String { (Double(subtotalCents) / 100).formatted(.currency(code: currency)) }
    var url: URL? {
        guard let url = URL(string: checkoutUrl), url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              ["www.atelierelunora.com", "atelierelunora.com", "v0j63n-ms.myshopify.com"].contains(url.host?.lowercased() ?? ""),
              url.path.hasPrefix("/checkouts/") || url.path.hasPrefix("/cart/c/") else { return nil }
        return url
    }
}

@MainActor final class NativeBuilderModel: ObservableObject, Identifiable {
    private static let draftSaveFailure = "Your draft could not be saved. Keep this screen open and try again."
    let id = UUID()
    @Published var draft: NativeProductDraft
    @Published private(set) var original: UIImage?
    @Published private(set) var cardArtwork: UIImage?
    @Published private(set) var magnetPreview: UIImage?
    @Published private(set) var cardPreview: UIImage?
    @Published private(set) var setPreview: UIImage?
    @Published private(set) var fits = true
    @Published var error: String?
    @Published var busy = false
    @Published var receipt: NativeShopCheckout?
    @Published var saved = false
    @Published private(set) var handoffError: String?
    private(set) var profile: String
    private var signInProfile: String?
    private var handoffDestination: String?
    private var hasAttemptedSave = false
    var awaitingGuestSignIn: Bool { signInProfile == profile && profile.hasPrefix("guest:") }
    var step: NativeBuildStep { draft.lastStep ?? .photo }
    var completed: Bool { draft.checkoutCompletion != nil }
    private var previewTask: Task<Void, Never>?
    let product: NativeShopProduct
    let resuming: Bool
    var startsInDesigner: Bool { resuming || product.business || product.uploadLater != true }
    var folder: URL { NativeDesignStorage.folder(profile: profile, id: draft.id) }
    let styles = NativeCardStyle.all
    var selectedStyle: NativeCardStyle? { styles.first { $0.id == draft.cardStyle } }
    var issues: [String] {
        var result = draft.issues(product: product, hasImage: original != nil, hasCardArtwork: cardArtwork != nil)
        if !fits { result.append("Shorten your wording or reduce the lettering size to fit the preview.") }
        return result
    }
    init(product: NativeShopProduct, profile: String, draft: NativeProductDraft? = nil) {
        self.product = product
        resuming = draft != nil
        self.profile = profile
        let initial = draft ?? NativeProductDraft(product: product)
        self.draft = initial
        original = UIImage(contentsOfFile: folder.appendingPathComponent("original.png").path) ?? UIImage(contentsOfFile: folder.appendingPathComponent("original.jpg").path)
        cardArtwork = UIImage(contentsOfFile: folder.appendingPathComponent("card-artwork.png").path) ?? UIImage(contentsOfFile: folder.appendingPathComponent("card-artwork.jpg").path)
        rebuild()
        if draft != nil && self.draft.lastStep == nil {
            // Older complete designs resume at review instead of asking for their
            // photo again. Incomplete legacy designs return to the missing input.
            if original == nil && !(product.business && initial.logoLayout && !initial.businessName.isEmpty) { self.draft.lastStep = .photo }
            else if product.dated && initial.bottom.isEmpty { self.draft.lastStep = .magnet }
            else if initial.cardMode == .upload && cardArtwork == nil { self.draft.lastStep = .card }
            else { self.draft.lastStep = .review }
        }
        if product.business && self.draft.lastStep == .card { self.draft.lastStep = .review }
    }
    func setStep(_ value: NativeBuildStep) {
        guard !completed, !product.business || value != .card else { return }
        draft.lastStep = value
        save()
    }
    func beginSignIn() { signInProfile = profile }
    func cancelSignIn() { signInProfile = nil }
    func finishGuestSignIn(to destination: String) {
        guard awaitingGuestSignIn else { return }
        handoffDestination = destination
        retryProfileHandoff()
    }
    func retryProfileHandoff() {
        guard let destination = handoffDestination else { return }
        previewTask?.cancel()
        let hasDesign = hasAttemptedSave || resuming || FileManager.default.fileExists(atPath: folder.path)
        if hasDesign {
            save()
            guard saved else { handoffError = error; return }
        }
        do {
            if hasDesign { try NativeDesignStorage.transferGuestDraft(draft, from: profile, to: destination) }
            profile = destination; signInProfile = nil; handoffDestination = nil; handoffError = nil
            receipt = nil; draft.consent = false
            if saved { save() }
        } catch { handoffError = "Your design is safe on this device, but could not be moved into your account. Retry before continuing to payment." }
    }
    func completeCheckout(_ checkout: NativeShopCheckout) {
        previewTask?.cancel()
        receipt = nil
        draft.checkoutCompletion = CheckoutCompletion(reference: checkout.reference)
        draft.consent = false
        save()
    }
    func startAnotherDesign() {
        if completed { save(); guard saved else { return } }
        previewTask?.cancel()
        draft = NativeProductDraft(product: product)
        original = nil; cardArtwork = nil; receipt = nil; error = nil; saved = false
        rebuild(); save()
    }
    func rebuild() {
        let magnet = NativeProductRenderer.magnet(draft, image: original, business: product.business, side: 550, placeholder: original == nil && !(product.business && draft.logoLayout))
        magnetPreview = magnet.0; fits = magnet.1
        if !product.business {
            let card = NativeProductRenderer.card(draft, style: selectedStyle, artwork: cardArtwork, magnet: magnet.0, includeMagnet: false, width: 500)
            let set = NativeProductRenderer.card(draft, style: selectedStyle, artwork: cardArtwork, magnet: magnet.0, includeMagnet: true, width: 500)
            cardPreview = card.0; setPreview = set.0; fits = fits && card.1 && set.1
        }
    }
    func save() {
        hasAttemptedSave = true
        do {
            var snapshot = draft; snapshot.updatedAt = Date()
            try NativeDesignStorage.save(snapshot, folder: folder)
            saved = true
            if error == Self.draftSaveFailure { error = nil }
        } catch { self.error = Self.draftSaveFailure; saved = false }
    }
    func edited(from previous: NativeProductDraft) {
        guard !completed else { save(); return }
        var previous = previous; previous.consent = draft.consent; previous.lastStep = draft.lastStep
        guard previous != draft else { save(); return }
        receipt = nil; if draft.consent { draft.consent = false }
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self else { return }; self.rebuild(); self.save()
        }
    }
    func importData(_ data: Data, forCard: Bool) throws {
        let image = try NativeDesignImport.image(data, card: forCard)
        let transparent = [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(image.cgImage?.alphaInfo ?? .none)
        let encoded = transparent ? image.pngData() : NativeDesignImport.jpeg(image, quality: 0.94)
        guard let encoded, encoded.count <= 10 * 1024 * 1024 else { throw CustomerError(message: "This artwork is too large. Try a smaller image or PDF.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = forCard ? "card-artwork" : "original", suffix = transparent ? ".png" : ".jpg"
        try encoded.write(to: folder.appendingPathComponent(base + suffix), options: [.atomic, .completeFileProtection])
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(base + (transparent ? ".jpg" : ".png")))
        if forCard { cardArtwork = image; draft.cardMode = .upload }
        else { original = image; draft.crop = PhotoDraft(id: "native-design") }
        draft.consent = false; receipt = nil; rebuild(); save()
    }
    func chooseStyle(_ style: NativeCardStyle) {
        draft.cardStyle = style.id; draft.cardInk = style.ink
        if let heading = style.heading { draft.cardHeading = heading }
        draft.cardMode = .template
    }
    func prepare(commerce: CommerceModel) async {
        guard !busy, !completed, handoffError == nil, issues.isEmpty, draft.consent else { return }
        busy = true; error = nil; defer { busy = false }
        do {
            let rendered = NativeProductRenderer.magnet(draft, image: original, business: product.business)
            guard rendered.1, let magnet = rendered.0.jpegData(compressionQuality: 0.95), magnet.count <= 4 * 1024 * 1024 else { throw CustomerError(message: "Your magnet could not be prepared. Check the artwork and wording.") }
            var files: [String: String] = ["magnet": magnet.base64EncodedString()]
            if let original, let jpeg = NativeDesignImport.jpeg(original, quality: 0.94) { files["original"] = jpeg.base64EncodedString() }
            if !product.business {
                let card = NativeProductRenderer.card(draft, style: selectedStyle, artwork: cardArtwork, magnet: nil, includeMagnet: false)
                guard card.1, let jpeg = card.0.jpegData(compressionQuality: 0.97), jpeg.count <= 4 * 1024 * 1024 else { throw CustomerError(message: "Your card could not be prepared. Shorten the wording or choose different artwork.") }
                files["card"] = jpeg.base64EncodedString()
                if let artwork = cardArtwork, let jpeg = NativeDesignImport.jpeg(artwork, quality: 0.94) { files["cardArtwork"] = jpeg.base64EncodedString() }
            }
            let metadata = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft))
            let result = try await commerce.prepareNativeProduct(["version": 1, "draft": metadata, "files": files, "consent": true])
            guard result.url != nil, result.subtotalCents > 0, result.currency == "USD" else { throw CustomerError(message: "This checkout could not be verified. Your draft remains saved.") }
            receipt = result; save()
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
}

private enum NativePreview: String, CaseIterable, Identifiable { case set = "Your set", magnet = "Magnet", card = "Card"; var id: String { rawValue } }
private enum NativeBuilderSheet: String, Identifiable { case crop, savedPhotos, signIn, cardStyles, uploadLater; var id: String { rawValue } }
private enum NativeProductEntry { case choice, design }

struct NativeProductBuilder: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize
    @EnvironmentObject private var store: PhotoStore
    @EnvironmentObject private var commerce: CommerceModel
    @EnvironmentObject private var auth: AzureSignInModel
    @StateObject private var model: NativeBuilderModel
    private var step: NativeBuildStep { model.step }
    @State private var preview = NativePreview.set
    @State private var sheet: NativeBuilderSheet?
    @State private var photo: PhotosPickerItem?
    @State private var importing = false
    @State private var importForCard = false
    @State private var showFile = false
    @State private var showAllStyles = false
    @State private var payment: NativeShopCheckout?
    @State private var entry: NativeProductEntry
    @State private var paymentMessage: String?
    private var offersUploadLater: Bool { !model.product.business && model.product.uploadLater == true }
    private var showingDesign: Bool { !offersUploadLater || entry == .design }
    private var steps: [NativeBuildStep] { NativeBuildStep.allCases.filter { !model.product.business || $0 != .card } }
    init(product: NativeShopProduct, profile: String, draft: NativeProductDraft? = nil) {
        let builder = NativeBuilderModel(product: product, profile: profile, draft: draft)
        _model = StateObject(wrappedValue: builder)
        _entry = State(initialValue: builder.startsInDesigner ? .design : .choice)
    }
    init(model: NativeBuilderModel) {
        _model = StateObject(wrappedValue: model)
        _entry = State(initialValue: model.startsInDesigner ? .design : .choice)
    }
    var body: some View {
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if model.completed { completionContent }
                else {
                    packageOffer
                    if offersUploadLater {
                        if showingDesign {
                            (textSize >= .xxxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout())) {
                                Label("Design it now", systemImage: "paintbrush.pointed").font(.headline)
                                if textSize < .xxxLarge { Spacer() }
                                Button("Change option") { model.save(); entry = .choice }
                                    .buttonStyle(CustomerSecondaryButtonStyle())
                                    .accessibilityIdentifier("native-change-order-path")
                            }
                        } else { orderingChoices }
                    }
                    if showingDesign { designerContent }
                }
                if let error = model.handoffError {
                    Text(error).foregroundStyle(.red)
                    Button("Retry saving to your account") { model.retryProfileHandoff() }.buttonStyle(CustomerSecondaryButtonStyle())
                }
                if let error = model.error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.footnote).accessibilityAddTraits(.updatesFrequently) }
                if let message = paymentMessage { Text(message).font(.callout).accessibilityAddTraits(.updatesFrequently) }
            }.readableContent().padding(24)
        }.background(ivory).foregroundStyle(olive).scrollDismissesKeyboard(.interactively)
            .navigationTitle(model.completed ? "Checkout complete" : model.product.business ? "Business magnets" : showingDesign ? "Design it now" : "Your card + magnet set").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") {
                if showingDesign || model.saved { model.save(); guard model.saved else { return } }
                dismiss()
            }.buttonStyle(.plain).fixedSize().accessibilityLabel(showingDesign || model.saved ? "Save and close" : "Close product options").disabled(model.busy || importing) } }
            .disabled(model.busy || importing)
            .overlay { if model.busy || importing { ProgressView(model.busy ? "Preparing your artwork and current price…" : "Importing your artwork…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)) } }
            .onChange(of: model.draft) { previous, _ in if showingDesign || model.saved { model.edited(from: previous) } }
            .onChange(of: step) { _, _ in withAnimation { scroll.scrollTo("native-designer-controls", anchor: .top) } }
            .onChange(of: photo) { _, value in
                guard let value else { return }
                let session = store.photoSessionID
                Task { importing = true; defer { importing = false; photo = nil }
                    do { guard let data = try await value.loadTransferable(type: Data.self) else { throw CustomerError(message: "This photo could not be imported.") }; guard session == store.photoSessionID else { return }; try model.importData(data, forCard: importForCard) }
                    catch { model.error = error.localizedDescription }
                }
            }
            .fileImporter(isPresented: $showFile, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: false) { result in
                do {
                    guard let url = try result.get().first else { return }
                    let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= 10 * 1024 * 1024 else { throw CustomerError(message: "Choose artwork up to 10 MB.") }
                    try model.importData(Data(contentsOf: url), forCard: importForCard)
                } catch { model.error = error.localizedDescription }
            }
            .sheet(item: $sheet, onDismiss: { if auth.accountID == nil { model.cancelSignIn() } }) { selected in
                switch selected {
                case .crop: cropSheet
                case .savedPhotos: savedPhotoSheet
                case .signIn: AppLoginView()
                case .cardStyles: cardStyleSheet
                case .uploadLater:
                    NativeDeferredOrderSheet(product: model.product, variant: $model.draft.variant, canPrepare: model.handoffError == nil && model.profile == store.eventProfileID, beginSignIn: model.beginSignIn) { receipt in
                        sheet = nil
                        model.completeCheckout(receipt)
                        paymentMessage = "After payment is confirmed, we’ll email your private upload link for your photo and card details."
                    }.environmentObject(commerce).environmentObject(auth)
                }
            }
            .sheet(item: $payment) { receipt in
                if let url = receipt.url { NativePaymentSheet(url: url) { success in
                    payment = nil
                    if success { model.completeCheckout(receipt) }
                    else { paymentMessage = "Your design is saved. You can return to payment when you’re ready." }
                } }
            }
            .task { if showingDesign { model.save() } }
        }
    }
    private var packageOffer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.product.business {
                HStack(alignment: .center, spacing: 18) {
                    if !showingDesign, let image = model.setPreview {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: 78, height: 110)
                            .accessibilityLabel("Sample card and photo magnet layout")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.product.title).brandFont(.heading, size: 27, relativeTo: .title)
                        if let variant = model.product.variants.first(where: { $0.id == model.draft.variant }) {
                            Text(model.product.packageLabel(variant)).font(.subheadline.weight(.semibold))
                            Text(variant.price).font(.title.weight(.semibold)).accessibilityIdentifier("native-package-price")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Pick your set").font(.headline)
                Picker("Your package", selection: $model.draft.variant) {
                    ForEach(model.product.variants) { variant in Text(model.product.packageLabel(variant)).tag(variant.id) }
                }.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10).background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityIdentifier("native-package-picker")
                if let variant = model.product.variants.first(where: { $0.id == model.draft.variant }) {
                    if let minimum = model.product.freeShippingMinimumCents, variant.cents >= minimum {
                        Label("Free standard shipping*", systemImage: "shippingbox").font(.subheadline.weight(.semibold))
                    }
                }
                Text(model.product.shippingNote).font(.caption)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var orderingChoices: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How would you like to order?").font(.title3.weight(.semibold))
            Button { sheet = .uploadLater } label: {
                orderChoice("Pay now, upload later", subtitle: "No photo needed today. We’ll email your private link after payment for your photo and card details.", icon: "creditcard")
            }.buttonStyle(CustomerPrimaryButtonStyle())
                .disabled(model.product.variants.first(where: { $0.id == model.draft.variant })?.available != true)
                .accessibilityIdentifier("native-order-upload-later")
                .accessibilityHint("Review your package before continuing to payment.")
            Button { entry = .design; model.save() } label: {
                orderChoice("Design it now", subtitle: "Add your photo, choose your card and personalize the wording before paying.", icon: "paintbrush.pointed")
            }.buttonStyle(CustomerSecondaryButtonStyle())
                .accessibilityIdentifier("native-order-design-now")
                .accessibilityHint("Opens the photo, magnet and matching card designer.")
            Text("Both options include a digital proof and one revision. We print only after you approve.").font(.footnote)
            Text("Dispatch is 5–7 business days after payment, complete photo and details, and final proof approval. Shipping time is additional.").font(.caption)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func orderChoice(_ title: String, subtitle: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.headline)
                Spacer(minLength: 0)
                Image(systemName: "arrow.right").accessibilityHidden(true)
            }
            Text(subtitle).font(.subheadline.weight(.regular))
        }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }
    private var designerContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            previewPanel
            if textSize.isAccessibilitySize { stepPicker.pickerStyle(.menu) }
            else { stepPicker.pickerStyle(.segmented) }
            Group {
                switch step {
                case .photo: photoControls
                case .magnet: magnetControls
                case .card: cardControls
                case .review: reviewControls
                }
            }.padding(20).background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 22))
            if let index = steps.firstIndex(of: step), index > 0 {
                Button("Back to " + steps[index - 1].title) { model.setStep(steps[index - 1]) }
                    .buttonStyle(CustomerSecondaryButtonStyle())
            }
            if let index = steps.firstIndex(of: step), steps.indices.contains(index + 1) {
                Button { next() } label: { Label("Continue to " + steps[index + 1].title, systemImage: "arrow.right").frame(maxWidth: .infinity) }
                    .buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory).accessibilityIdentifier("native-next-step")
            }
            Label(model.saved ? "Draft saved on this device" : "Your design stays on this device until you continue to order review.", systemImage: model.saved ? "checkmark.circle" : "lock")
                .font(.footnote).foregroundStyle(olive.opacity(0.8))
        }
    }
    private var stepPicker: some View {
        Picker("Build step", selection: Binding(get: { step }, set: { model.setStep($0) })) {
            ForEach(steps) { Text($0.title).tag($0) }
        }.id("native-designer-controls").accessibilityIdentifier("native-build-step")
    }
    private var completionContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("Thank you for your order", systemImage: "checkmark.circle.fill").font(.title2.weight(.semibold))
            Text("Your checkout is complete. Check your confirmation email for payment and order details. We’ll send your digital proof before printing.")
            NavigationLink("View order status") { CustomerOrdersView() }.buttonStyle(CustomerSecondaryButtonStyle())
            Button("Close") { model.save(); if model.saved { dismiss() } }.buttonStyle(CustomerPrimaryButtonStyle())
            Button("Start a new design") { paymentMessage = nil; model.startAnotherDesign(); entry = .design }
                .buttonStyle(CustomerSecondaryButtonStyle()).accessibilityIdentifier("native-start-another-design")
        }.accessibilityIdentifier("native-checkout-complete")
    }
    private var previewPanel: some View {
        VStack(spacing: 16) {
            HStack { VStack(alignment: .leading, spacing: 6) { Text("MADE BY YOU").font(.caption.weight(.semibold)).tracking(2); Text(model.product.business ? model.product.title : "Your design").brandFont(.heading, size: 30, relativeTo: .title) }; Spacer() }
            if !model.product.business { Picker("Preview", selection: $preview) { ForEach(NativePreview.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented) }
            let image = model.product.business || preview == .magnet ? model.magnetPreview : preview == .card ? model.cardPreview : model.setPreview
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: sizeClass == .regular ? 440 : 300)
                    .shadow(color: .black.opacity(0.12), radius: 12, x: 0, y: 8)
                    .accessibilityLabel(model.product.business ? "Your business magnet preview" : preview == .set ? "Your photo magnet on its matching card" : "Your \(preview.rawValue.lowercased()) preview")
            }
            Text(model.product.business ? "2.5-inch square · one approved design across your batch" : "2.5-inch magnet + 5 × 7 card · digital proof before printing")
                .font(.caption).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity)
    }
    private var photoControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle(model.product.business ? "Your artwork" : "Your favorite photo", subtitle: model.product.business ? "Use your finished design, or arrange a logo and your business details." : "Choose a photo from this app, your library or Files.")
            PhotosPicker(selection: $photo, matching: .images) { Label("Choose from photo library", systemImage: "photo.on.rectangle") }
                .simultaneousGesture(TapGesture().onEnded { importForCard = false }).buttonStyle(CustomerSecondaryButtonStyle())
            if textSize >= .xxxLarge { VStack(alignment: .leading, spacing: 12) { photoSourceButtons } }
            else {
                ViewThatFits(in: .horizontal) {
                    HStack { photoSourceButtons }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 12) { photoSourceButtons }
                }
            }
            Text("JPG, PNG, HEIC or the first page of a PDF · up to 10 MB").font(.caption)
            if model.original != nil && !model.product.business { Button { sheet = .crop } label: { Label("Adjust crop & border", systemImage: "crop.rotate") }.buttonStyle(CustomerSecondaryButtonStyle()) }
            if model.product.business {
                Toggle("Arrange a logo and business details", isOn: $model.draft.logoLayout)
                if model.draft.logoLayout {
                    field("Business name", text: $model.draft.businessName)
                    field("Website", text: $model.draft.website)
                    field("Phone, email or short contact line", text: $model.draft.contact)
                    colorControl("Background", hex: $model.draft.businessBackground)
                } else { Text("Your complete artwork is fitted inside the magnet so its edges stay visible.").font(.footnote) }
            }
        }
    }
    @ViewBuilder private var photoSourceButtons: some View {
        Button { importForCard = false; showFile = true } label: {
            Label("Choose file", systemImage: "folder").frame(maxWidth: .infinity)
        }.buttonStyle(CustomerSecondaryButtonStyle())
        if !store.photos.isEmpty {
            Button { sheet = .savedPhotos } label: {
                Label("My photos", systemImage: "photo.stack").frame(maxWidth: .infinity)
            }.buttonStyle(CustomerSecondaryButtonStyle())
        }
    }
    private var magnetControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("Make it personal", subtitle: model.product.business ? "Choose colors and a border for your business design." : "Keep your photo as it is, or add your own greeting, names or year.")
            if !model.product.business {
                Toggle("Add top wording", isOn: $model.draft.topEnabled)
                if model.draft.topEnabled { field("Top wording", text: $model.draft.top); lettering("Top lettering", font: $model.draft.topFont, size: $model.draft.topPoints) }
                if !model.product.dated { Toggle("Add bottom wording", isOn: $model.draft.bottomEnabled) }
                if model.draft.bottomEnabled || model.product.dated { field(model.product.dated ? "Wedding date" : "Bottom wording", text: $model.draft.bottom); lettering("Bottom lettering", font: $model.draft.bottomFont, size: $model.draft.bottomPoints) }
                if model.product.dated { Text("Your wedding date stays on your save-the-date magnet.").font(.footnote) }
            } else if model.draft.logoLayout {
                Picker("Business name font", selection: $model.draft.topFont) { ForEach(NativeLettering.allCases) { Text($0.label).tag($0) } }
            }
            colorControl("Magnet lettering", hex: $model.draft.ink)
            MagnetBorderControls(border: Binding(get: { model.draft.crop.border ?? .plain }, set: { model.draft.crop.border = $0.enabled ? $0 : nil }))
        }
    }
    private var cardControls: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionTitle("Your matching card", subtitle: "Choose a design and edit its wording. Your card and magnet are previewed together above.")
            Picker("Card design", selection: $model.draft.cardMode) { ForEach(NativeCardMode.allCases) { Text($0.label).tag($0) } }.pickerStyle(.menu)
            if model.draft.cardMode == .template {
                (textSize >= .xxxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(spacing: 16))) {
                    if let style = model.selectedStyle {
                        ZStack {
                            Color(uiColor: NativeProductRenderer.color(style.background, fallback: .white))
                            if let name = style.asset { Image(name.replacingOccurrences(of: "CardArt-", with: "CardThumb-")).resizable().scaledToFit() }
                        }.frame(width: 55, height: 77).clipShape(RoundedRectangle(cornerRadius: 5)).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.selectedStyle?.label ?? "Classic").font(.headline)
                        Button("Choose card design") { sheet = .cardStyles }.buttonStyle(CustomerSecondaryButtonStyle())
                    }
                }
            } else if model.draft.cardMode == .upload {
                Button { importForCard = true; showFile = true } label: { Label(model.cardArtwork == nil ? "Upload card artwork" : "Replace card artwork", systemImage: "square.and.arrow.up") }.buttonStyle(CustomerSecondaryButtonStyle())
                Text("Use a 5 × 7 design. Your artwork is fitted without cropping. PDF imports use the first page.").font(.footnote)
            } else {
                Text("Choose a starting style and describe what you have in mind below. We’ll prepare your custom layout as a digital proof.").font(.callout)
            }
            if model.draft.cardMode != .upload {
                field("Card heading", text: $model.draft.cardHeading)
                field(model.product.dated ? "Your names" : "Family name or names", text: $model.draft.names)
                field("Card message", text: $model.draft.message, lines: 3...6)
                Picker("Card wording font", selection: $model.draft.cardFont) { ForEach(NativeLettering.allCases) { Text($0.label).tag($0) } }
                colorControl("Card lettering", hex: $model.draft.cardInk)
            }
            field(model.draft.cardMode == .atelier ? "Describe your custom card" : "Design notes (optional)", text: $model.draft.notes, lines: 3...5)
        }
    }
    private var reviewControls: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionTitle("Made for your people.", subtitle: "Review your design and quantity. Every set is proofed before printing.")
            if model.product.business {
                TextField("Magnet quantity", value: $model.draft.quantity, format: .number).textFieldStyle(.roundedBorder).keyboardType(.numberPad).accessibilityLabel("Magnet quantity")
                Text("From 25 magnets. Your current volume price is confirmed before payment.").font(.footnote)
            } else {
                Picker("Your package", selection: $model.draft.variant) { ForEach(model.product.variants) { Text($0.title).tag($0.id) } }.pickerStyle(.menu)
                if let variant = model.product.variants.first(where: { $0.id == model.draft.variant }) { Text("Magnets with matching cards · \(variant.title)").font(.callout) }
            }
            if !model.issues.isEmpty {
                ForEach(model.issues, id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red) }
            }
            Toggle("I’ve checked my wording and crop, and agree to upload this design so Atelier Elunora can prepare my order and proof.", isOn: $model.draft.consent).font(.footnote)
            if auth.accountID == nil {
                Button { model.beginSignIn(); sheet = .signIn } label: { Label("Sign in to prepare your order", systemImage: "person.crop.circle") }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory)
                Text("You can keep designing and save your draft before signing in.").font(.footnote)
            } else if let receipt = model.receipt {
                HStack { Text("Magnet order subtotal"); Spacer(); Text(receipt.price).font(.title2.weight(.semibold)) }
                Text("Shipping, tax and eligible discounts are shown before payment. Your digital proof confirms the final layout.").font(.footnote)
                Button { payment = receipt } label: { Label("Continue to payment", systemImage: "lock.fill").frame(maxWidth: .infinity) }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory).disabled(!model.draft.consent || !model.issues.isEmpty || model.handoffError != nil)
            } else {
                Button { Task { await model.prepare(commerce: commerce) } } label: { Label("Check price & prepare order", systemImage: "arrow.right").frame(maxWidth: .infinity) }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory).disabled(!model.issues.isEmpty || !model.draft.consent || model.handoffError != nil)
            }
        }
    }
    private var cardStyleSheet: some View {
        NavigationStack {
            ScrollView { VStack(alignment: .leading, spacing: 18) {
                Toggle("Show all occasions", isOn: $showAllStyles)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .top)], spacing: 14) {
                    ForEach(model.styles.filter { showAllStyles || $0.matches(model.product) }) { style in
                        Button { model.chooseStyle(style); sheet = nil } label: {
                            VStack(spacing: 7) {
                                ZStack {
                                    Color(uiColor: NativeProductRenderer.color(style.background, fallback: .white))
                                    if let name = style.asset { Image(name.replacingOccurrences(of: "CardArt-", with: "CardThumb-")).resizable().scaledToFit() }
                                    Text(style.heading ?? model.product.defaultHeading).font(.custom(NativeLettering.script.font(20).fontName, size: 20)).foregroundStyle(Color(uiColor: NativeProductRenderer.color(style.ink))).multilineTextAlignment(.center).padding(16)
                                }.aspectRatio(5 / 7, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(model.draft.cardStyle == style.id ? olive : .clear, lineWidth: 3) }
                                Text(style.label).font(.caption).lineLimit(2)
                                if model.draft.cardStyle == style.id { Image(systemName: "checkmark.circle.fill").accessibilityLabel("Selected") }
                            }.foregroundStyle(olive)
                        }.buttonStyle(.plain).accessibilityIdentifier("native-card-style-\(style.id)")
                    }
                }
            }.padding(24) }.background(ivory).foregroundStyle(olive)
                .navigationTitle("Card designs").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { sheet = nil }.buttonStyle(.plain).fixedSize() } }
        }
    }
    private var cropSheet: some View {
        NavigationStack { ScrollView { VStack(spacing: 18) {
            if let image = model.original { InteractiveCrop(image: image, draft: $model.draft.crop) }
            CropSliders(draft: $model.draft.crop)
            MagnetBorderControls(border: Binding(get: { model.draft.crop.border ?? .plain }, set: { model.draft.crop.border = $0.enabled ? $0 : nil }))
        }.readableContent().padding(24) }.background(ivory).foregroundStyle(olive).navigationTitle("Crop & border")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil } } } }
    }
    private var savedPhotoSheet: some View {
        NavigationStack { ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: 120))], spacing: 14) {
            ForEach(store.photos) { photo in
                Button {
                    do { try model.importData(Data(contentsOf: photo.url), forCard: false); sheet = nil }
                    catch { model.error = error.localizedDescription }
                } label: { LocalPhotoImage(photo: photo).frame(height: 140).clipped() }.buttonStyle(.plain).accessibilityLabel("Use saved photo")
            }
        }.padding() }.background(ivory).navigationTitle("My photos").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil } } } }
    }
    private func next() { if let index = steps.firstIndex(of: step), steps.indices.contains(index + 1) { model.setStep(steps[index + 1]) }; preview = model.product.business ? .magnet : step == .card || step == .review ? .set : .magnet }
    private func sectionTitle(_ title: String, subtitle: String) -> some View { VStack(alignment: .leading, spacing: 8) { Text(title).brandFont(.heading, size: 28, relativeTo: .title2); Text(subtitle).font(.callout) } }
    private func field(_ title: String, text: Binding<String>, lines: ClosedRange<Int> = 1...1) -> some View { VStack(alignment: .leading, spacing: 7) { Text(title).font(.subheadline.weight(.semibold)); TextField(title, text: text, axis: .vertical).lineLimit(lines).textFieldStyle(.roundedBorder).accessibilityLabel(title) } }
    private func lettering(_ title: String, font: Binding<NativeLettering>, size: Binding<Double>) -> some View {
        VStack(alignment: .leading) { Picker(title, selection: font) { ForEach(NativeLettering.allCases) { Text($0.label).tag($0) } }; Slider(value: size, in: 8...24, step: 0.5) { Text("\(title) size") }; Text("\(size.wrappedValue, specifier: "%.1f") pt").font(.caption) }
    }
    private func colorControl(_ title: String, hex: Binding<String>) -> some View {
        ColorPicker(title, selection: Binding(get: { Color(uiColor: NativeProductRenderer.color(hex.wrappedValue)) }, set: { color in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 1
            guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &alpha) else { return }
            hex.wrappedValue = String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }), supportsOpacity: false)
    }
}
