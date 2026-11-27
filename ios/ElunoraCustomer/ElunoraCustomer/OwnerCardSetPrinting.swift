import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct OwnerCardSetProof: Decodable {
    let id: String
    let count: Int
    let payment: String
    let preparation: String
    let productId: String
    let details: [String: String]
    let revision: Int
    let approvedAt: String?
    let hasArtwork: Bool
    let queuedSheets: Int
    let availableSources: [String]
    let sourcePhotoId: String?
    let sourceCrop: OwnerCardSetCrop?
}
struct OwnerCardSetCrop: Decodable { let x: Double; let y: Double; let zoom: Double }

enum OwnerCardPrintStyles {
    static var all: [NativeCardStyle] {
        guard let data = NSDataAsset(name: "OwnerPrintCardStyles")?.data,
              let styles = try? JSONDecoder().decode([NativeCardStyle].self, from: data) else { return NativeCardStyle.all }
        return styles
    }
}

@MainActor struct OwnerCardSetPrinting: View {
    @ObservedObject var auth: AzureSignInModel
    let order: StudioOrder
    @State private var proof: OwnerCardSetProof?
    @State private var details: [String: String] = [:]
    @State private var magnet: UIImage?
    @State private var card: UIImage?
    @State private var importedMagnet: UIImage?
    @State private var importedCard: UIImage?
    @State private var importKind = "card"
    @State private var importing = false
    @State private var busy = false
    @State private var confirmed = false
    @State private var approvalNote = ""
    @State private var profile = "letter-six"
    @State private var error: String?
    @State private var notice: String?

    private var path: String { "owner/orders/" + order.id + "/card-set" }
    private var canPrepare: Bool { proof?.payment == "paid" && proof?.preparation != "cancelled" && proof?.approvedAt == nil }
    private var dirty: Bool { details != (proof?.details ?? [:]) || importedMagnet != nil || importedCard != nil }
    private var styles: [NativeCardStyle] { OwnerCardPrintStyles.all }
    private var selectedStyle: NativeCardStyle? {
        func key(_ value: String) -> String { value.lowercased().filter { $0.isLetter || $0.isNumber } }
        guard let choice = details["style"], !choice.isEmpty else { return styles.first { $0.id == "classic" } }
        return styles.first { key($0.id) == key(choice) || key($0.label) == key(choice) }
    }
    var body: some View {
        OwnerPanel {
            Text("Magnet & backing card").font(.title3.weight(.semibold))
            Text("\(order.count) magnets + \(order.count) backing cards").font(.headline)
            Text("2.5-inch magnets · 5 × 7-inch backing cards").font(.footnote)
            if let proof, auth.ownerVerified {
                if canPrepare { editor }
                if proof.hasArtwork { proofImages }
                if proof.hasArtwork && proof.approvedAt == nil { approval }
                if proof.approvedAt != nil {
                    Label("Approved · \(proof.queuedSheets) magnet sheets in the print workflow", systemImage: "checkmark.circle")
                    Button("Print backing cards · 5 × 7") { Task { await perform { try await printPDF("card") } } }
                        .buttonStyle(CustomerPrimaryButtonStyle()).disabled(busy)
                        .accessibilityIdentifier("owner.print-backing-cards")
                    Button("Print magnet sheets") { Task { await perform { try await printPDF("magnet") } } }
                        .buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy)
                    Text("The backing-card PDF contains \(proof.count) pages. Print all pages, one copy, on 5 × 7-inch card stock at Actual Size. Attach the magnets afterward.").font(.footnote)
                }
            }
            if busy { ProgressView("Preparing your order…") }
            if let notice { Text(notice).font(.footnote).accessibilityAddTraits(.updatesFrequently) }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Button("Refresh print artwork") { Task { await perform { try await load() } } }
                .buttonStyle(CustomerSecondaryButtonStyle()).disabled(busy)
        }
        .task(id: order.id) { await perform { try await load() } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .pdf]) { result in
            Task { await perform { try importArtwork(result.get()) } }
        }
        .onChange(of: auth.accountID) { _, _ in clear() }
        .onChange(of: auth.ownerVerified) { _, verified in if !verified { clear() } }
        .onChange(of: details) { _, _ in confirmed = false }
    }
    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Card style", selection: Binding(get: { selectedStyle?.id ?? "" }, set: { details["style"] = $0 })) {
                if selectedStyle == nil { Text("Choose the card style").tag("") }
                ForEach(styles) { Text($0.label).tag($0.id) }
            }
            ForEach(["heading", "names", "date", "message", "location", "website", "invitation"], id: \.self) { key in
                TextField(key == "message" ? "Card wording" : key.capitalized, text: Binding(get: { details[key] ?? "" }, set: { details[key] = $0 }), axis: .vertical)
                    .textFieldStyle(.roundedBorder).accessibilityLabel(key == "message" ? "Card wording" : key.capitalized)
            }
            HStack {
                Button(importedMagnet == nil ? "Replace magnet artwork" : "Magnet replacement selected") { importKind = "magnet"; importing = true }
                Button(importedCard == nil ? "Use finished card artwork" : "Backing card artwork selected") { importKind = "card"; importing = true }
            }.buttonStyle(CustomerSecondaryButtonStyle())
            Button("Prepare magnet and backing card proof") { Task { await perform { try await prepare() } } }
                .buttonStyle(CustomerPrimaryButtonStyle()).accessibilityIdentifier("owner.prepare-card-set-proof")
            Text("Review both saved files and send the exact proof to the customer before recording approval.").font(.footnote)
        }.disabled(busy)
    }
    private var proofImages: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let magnet { Image(uiImage: magnet).resizable().scaledToFit().frame(maxHeight: 240).accessibilityLabel("Saved 2.5-inch magnet proof") }
            Text("Magnet proof · 2.5 × 2.5 inches").font(.caption)
            if let card { Image(uiImage: card).resizable().scaledToFit().frame(maxHeight: 400).accessibilityLabel("Saved 5 by 7 backing card proof without the magnet") }
            Text("Backing card proof · 5 × 7 inches").font(.caption)
        }
    }
    private var approval: some View {
        VStack(alignment: .leading, spacing: 12) {
            if dirty { Text("Save a new proof to include your latest changes before approving.").font(.footnote) }
            Toggle("The customer approved both saved proof files", isOn: $confirmed)
            TextField("Approval email or message and date", text: $approvalNote).textFieldStyle(.roundedBorder)
            Picker("Magnet paper", selection: $profile) {
                Text("Letter · six per sheet").tag("letter-six")
                Text("Letter · four per sheet").tag("letter-four")
                Text("4 × 6 · one per sheet").tag("photo-4x6-single")
                Text("8 × 12 · six per sheet").tag("ds820-8x12")
            }
            Button("Record approval & queue magnets") { Task { await perform { try await approve() } } }
                .buttonStyle(CustomerPrimaryButtonStyle())
                .disabled(busy || dirty || !confirmed || approvalNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || approvalNote.count > 500 || !canPrepare)
                .accessibilityIdentifier("owner.approve-card-set-and-queue")
        }
    }
    private func check(_ account: UUID?) throws {
        guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { throw CancellationError() }
    }
    private func perform(_ operation: () async throws -> Void) async {
        guard !busy, auth.ownerVerified else { return }
        let account = auth.accountID; busy = true; error = nil; notice = nil
        defer { busy = false }
        do { try await operation() }
        catch is CancellationError { }
        catch { if auth.accountID == account, auth.ownerVerified { self.error = error.localizedDescription } }
    }
    private func clear() {
        proof = nil; magnet = nil; card = nil; importedMagnet = nil; importedCard = nil
        details = [:]; confirmed = false; approvalNote = ""; error = nil; notice = nil
        UIPrintInteractionController.shared.dismiss(animated: false)
        UIPrintInteractionController.shared.printingItem = nil
    }
    private func load() async throws {
        let account = auth.accountID
        let result = try JSONDecoder().decode(OwnerCardSetProof.self, from: await auth.authenticatedRequest(path: path))
        try check(account)
        var nextMagnet: UIImage?, nextCard: UIImage?
        if result.hasArtwork {
            nextMagnet = UIImage(data: try await auth.authenticatedRequest(path: path + "/artwork/magnet?proof=true"))
            nextCard = UIImage(data: try await auth.authenticatedRequest(path: path + "/artwork/card?proof=true"))
            guard nextMagnet != nil, nextCard != nil else { throw AzurePhotoFailure("A proof image could not load. Refresh this order.") }
        }
        try check(account)
        proof = result; details = result.details; magnet = nextMagnet; card = nextCard
        importedMagnet = nil; importedCard = nil; confirmed = false
    }
    private func importArtwork(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let image = try NativeDesignImport.image(data, card: importKind == "card")
        if importKind == "card" { importedCard = image } else { importedMagnet = image }
        confirmed = false
    }
    private func prepare() async throws {
        guard let proof, canPrepare else { throw AzurePhotoFailure("Verified payment is required before preparing a proof.") }
        let account = auth.accountID
        let product = NativeShopProduct(id: proof.productId, title: "Card set", imageURL: nil, variants: [], currency: "USD")
        var draft = NativeProductDraft(product: product)
        draft.cardHeading = details["heading"] ?? product.defaultHeading; draft.names = details["names"] ?? ""
        draft.bottom = details["date"] ?? ""; draft.cardStyle = selectedStyle?.id ?? "classic"
        draft.message = [details["location"], details["message"], details["website"], details["invitation"] == "None" ? nil : details["invitation"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        draft.cardInk = details["ink"] ?? selectedStyle?.ink ?? "#4A4B36"
        var face = importedMagnet
        if face == nil && proof.availableSources.contains("magnet") { face = try NativeDesignImport.image(await auth.authenticatedRequest(path: path + "/source/magnet")) }
        if face == nil, let id = proof.sourcePhotoId {
            let original = try NativeDesignImport.image(await auth.authenticatedRequest(path: "owner/orders/" + order.id + "/photos/" + id + "/original"))
            draft.crop.x = proof.sourceCrop?.x ?? 50; draft.crop.y = proof.sourceCrop?.y ?? 50; draft.crop.zoom = proof.sourceCrop?.zoom ?? 1
            face = NativeProductRenderer.magnet(draft, image: original, business: false).0
        }
        guard let face else { throw AzurePhotoFailure("Choose finished square magnet artwork to prepare this proof.") }
        guard abs(face.size.width - face.size.height) < 1 else { throw AzurePhotoFailure("Prepared magnet artwork must be square.") }
        var customCard = importedCard
        if customCard == nil && proof.availableSources.contains("card") { customCard = try NativeDesignImport.image(await auth.authenticatedRequest(path: path + "/source/card"), card: true) }
        if customCard != nil { draft.cardMode = .upload }
        guard selectedStyle != nil || customCard != nil else { throw AzurePhotoFailure("Select the purchased card style or supply finished backing card artwork.") }
        let backing = OwnerBackingCardRenderer.render(draft, details: details, style: selectedStyle, custom: customCard)
        guard backing.1 else { throw AzurePhotoFailure("The card wording does not fit. Shorten it or supply finished backing card artwork.") }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let square = UIGraphicsImageRenderer(size: CGSize(width: 750, height: 750), format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 750, height: 750))
            face.draw(in: NativeProductRenderer.fitted(face, in: CGRect(x: 0, y: 0, width: 750, height: 750)))
        }
        guard let magnetData = NativeDesignImport.jpeg(square, quality: 0.95), let cardData = NativeDesignImport.jpeg(backing.0, quality: 0.95) else { throw AzurePhotoFailure("The print images could not be prepared.") }
        try check(account)
        var savedDetails = details; savedDetails["style"] = selectedStyle?.id ?? "classic"
        let body = try JSONSerialization.data(withJSONObject: ["action": "prepare", "revision": proof.revision, "magnet": magnetData.base64EncodedString(), "card": cardData.base64EncodedString(), "details": savedDetails])
        _ = try await auth.authenticatedRequest(path: path, method: "POST", data: body, headers: ["Content-Type": "application/json"])
        try check(account); try await load()
        notice = "Both proof files are saved. Send these exact files to the customer before recording approval."
    }
    private func approve() async throws {
        guard let proof, confirmed, !dirty else { throw AzurePhotoFailure("Save and obtain approval for both proof files first.") }
        let account = auth.accountID
        let body = try JSONSerialization.data(withJSONObject: ["action": "approve-and-queue", "revision": proof.revision, "customerApproved": true, "note": approvalNote, "profile": profile])
        _ = try await auth.authenticatedRequest(path: path, method: "POST", data: body, headers: ["Content-Type": "application/json"])
        try check(account); try await load(); notice = "Approved magnet sheets are in the print queue. Print the backing cards separately."
    }
    private func printPDF(_ kind: String) async throws {
        let account = auth.accountID
        let data = try await auth.authenticatedRequest(path: path + "/artwork/" + kind + "?format=pdf")
        try check(account)
        guard UIPrintInteractionController.canPrint(data) else { throw AzurePhotoFailure("The printable PDF could not be opened.") }
        let controller = UIPrintInteractionController.shared, info = UIPrintInfo(dictionary: nil)
        info.jobName = order.title + (kind == "card" ? " backing cards" : " magnet sheets")
        info.outputType = .general; info.duplex = .none
        controller.printInfo = info; controller.printingItem = data; controller.showsNumberOfCopies = true
        let opened = controller.present(animated: true) { _, _, error in
            controller.printingItem = nil
            if let error { Task { @MainActor in if auth.accountID == account, auth.ownerVerified { self.error = error.localizedDescription } } }
        }
        guard opened else { controller.printingItem = nil; throw AzurePhotoFailure("The print dialog could not open. Try again.") }
    }
}

@MainActor enum OwnerBackingCardRenderer {
    static func render(_ draft: NativeProductDraft, details: [String: String], style: NativeCardStyle?, custom: UIImage?) -> (UIImage, Bool) {
        guard custom == nil, ["ae-empress-rose", "ae-french-baroque"].contains(style?.id ?? "") else {
            return NativeProductRenderer.card(draft, style: style, artwork: custom, magnet: nil, includeMagnet: false)
        }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        var fits = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1500, height: 2100), format: format).image { context in
            context.cgContext.scaleBy(x: 3, y: 3)
            let page = CGRect(x: 0, y: 0, width: 500, height: 700)
            UIColor.white.setFill(); context.cgContext.fill(page)
            if let asset = style?.asset, let art = UIImage(named: asset) { art.draw(in: page) }
            let ink = NativeProductRenderer.color(details["ink"] ?? "", fallback: NativeProductRenderer.color(style?.ink ?? "#173149"))
            let formal = draft.cardHeading.range(of: "^save (the|our) date$", options: [.regularExpression, .caseInsensitive]) != nil
            fits = NativeProductRenderer.text(draft.cardHeading, in: CGRect(x: 120, y: formal ? 85.4 : 70, width: 260, height: formal ? 94.5 : 126), font: NativeLettering.script.font(45), ink: ink, minimum: 20) && fits
            let serif: (CGFloat) -> UIFont = { UIFont(name: "Georgia", size: $0) ?? .systemFont(ofSize: $0) }
            if formal {
                _ = NativeProductRenderer.text("PLEASE", in: CGRect(x: 100, y: 53.9, width: 300, height: 20), font: serif(14.5), ink: ink)
                _ = NativeProductRenderer.text("FOR THE WEDDING OF", in: CGRect(x: 100, y: 163.1, width: 300, height: 20), font: serif(14.5), ink: ink)
            }
            let rows: [(String, CGFloat, CGFloat, Bool)] = [
                (details["names"] ?? "", 36, 46, false), ((details["date"] ?? "").uppercased(), 16, 22, false),
                ((details["location"] ?? "").uppercased(), 16, 22, false), (details["message"] ?? "", 16, 24, false),
                (details["website"] ?? "", 16, 22, false), (details["invitation"] == "None" ? "" : details["invitation"] ?? "", 26, 30, true)
            ].filter { !$0.0.isEmpty }
            let total = rows.reduce(CGFloat(0)) { $0 + $1.2 } + CGFloat(max(0, rows.count - 1)) * 9.8
            let scale = min(CGFloat(1), 140 / max(1, total)); var y: CGFloat = 506.8
            for (value, size, height, script) in rows {
                fits = NativeProductRenderer.text(value, in: CGRect(x: 100, y: y, width: 300, height: height * scale), font: script ? NativeLettering.script.font(size * scale) : serif(size * scale), ink: ink, minimum: 9) && fits
                y += (height + 9.8) * scale
            }
        }
        return (image, fits)
    }
}
