import SwiftUI

// These destinations use the live store's designer, product options and cart.
// Prices and availability are deliberately supplied by the store at order time.
enum MagnetShopProduct: String, CaseIterable, Identifiable {
    case christmas = "christmas-photo-magnets"
    case holiday = "holiday-photo-magnets"
    case personalized = "personalized-photo-magnets"
    case saveTheDate = "save-the-date-photo-magnets"
    case business = "business-card-magnets"

    var id: String { rawValue }
    var url: URL { MagnetShopDestination.store.appendingPathComponent("products").appendingPathComponent(rawValue) }
    var title: String {
        switch self {
        case .christmas: "Christmas Photo Magnets"
        case .holiday: "Holiday Photo Magnets"
        case .personalized: "Personalized Photo Magnets"
        case .saveTheDate: "Save-the-Date Photo Magnets"
        case .business: "Business Card Magnets"
        }
    }
    var subtitle: String {
        switch self {
        case .christmas: "Your family photo, Christmas greeting and matching card."
        case .holiday: "Hanukkah, Kwanzaa, New Year's and season's greetings."
        case .personalized: "Birthdays, announcements, thank-yous and your own occasions."
        case .saveTheDate: "Your photo, names and wedding date, with a matching card."
        case .business: "Upload your logo or artwork and choose your exact quantity."
        }
    }
    var symbol: String {
        switch self {
        case .christmas: "gift"
        case .holiday: "sparkles"
        case .personalized: "heart"
        case .saveTheDate: "calendar.badge.clock"
        case .business: "person.text.rectangle"
        }
    }
    var includesMatchingCard: Bool { self != .business }
    var imageURL: URL {
        let file: String
        switch self {
        case .christmas: file = "download_38d629ad-01c9-4c47-9f45-b8427e5807d7.jpg"
        case .holiday: file = "atelier-elunora-magnet-favor-packaging_2449e0e0-46b0-42d6-8f49-947488b45621.png"
        case .personalized: file = "download_e6f8a954-0a5f-4ea3-95d7-faf524d28534.jpg"
        case .saveTheDate: file = "download_7a3d5372-fd6f-42a6-ab09-3ce3e640299b.jpg"
        case .business: file = "atelier-elunora-business-magnet-workflow-sample.jpg"
        }
        return URL(string: "https://cdn.shopify.com/s/files/1/1017/1069/2640/files/\(file)?width=720")!
    }
}

struct MagnetShopDestination: Identifiable {
    static let store = URL(string: "https://www.atelierelunora.com")!
    let id: String
    let title: String
    let url: URL
    init(product: MagnetShopProduct) { id = product.id; title = product.title; url = product.url }
    private init(id: String, title: String, path: String) {
        self.id = id; self.title = title; url = Self.store.appendingPathComponent(path)
    }
    static let cart = Self(id: "cart", title: "Your cart", path: "cart")
    static let collection = Self(id: "collection", title: "Shop magnets", path: "collections/photo-magnets")
}

struct MagnetShopLink: View {
    var body: some View {
        NavigationLink { MagnetShopPage() } label: {
            VStack(alignment: .leading, spacing: 10) {
                Label("Create a keepsake", systemImage: "gift").brandFont(.emphasis, size: 21, relativeTo: .title2)
                Text("Design photo magnets, matching cards and business keepsakes, right here.").brandFont(size: 15, relativeTo: .subheadline)
                Label("Open the studio", systemImage: "arrow.right").brandFont(.emphasis)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
                .background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 20))
        }.buttonStyle(.plain).accessibilityIdentifier("magnet-shop-link")
    }
}

private enum NativeShopSheet: String, Identifiable { case photos, frames, removedDrafts; var id: String { rawValue } }
struct MagnetShopPage: View {
    @EnvironmentObject private var commerce: CommerceModel
    @EnvironmentObject private var store: PhotoStore
    @EnvironmentObject private var journey: CustomerJourney
    @State private var catalog = NativeShopCatalog.bundled
    @State private var sheet: NativeShopSheet?
    @State private var drafts: [NativeProductDraft] = []
    @State private var removedDrafts: [NativeProductDraft] = []
    @State private var lastRemovedDraft: NativeProductDraft?
    @State private var draftError: String?
    @State private var showAllDrafts = false
    @State private var loading = false
    @State private var error: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                BrandHeading(title: "Your little design studio.")
                Text("A matching card and a magnet they’ll keep. Pay now and send your photo later, or make it yours in the designer before ordering.")
                if loading { ProgressView("Checking current options…") }
                if let error { Text(error).font(.footnote); Button("Refresh products") { Task { await load() } }.buttonStyle(CustomerSecondaryButtonStyle()) }
                if !drafts.isEmpty {
                    Text("Pick up where you left off").brandFont(.heading, size: 26, relativeTo: .title2)
                    ForEach(showAllDrafts ? drafts : Array(drafts.prefix(6))) { draft in
                        if let product = catalog.products.first(where: { $0.id == draft.product }) {
                            savedDraftRow(draft, product: product)
                        }
                    }
                    if drafts.count > 6 {
                        Button(showAllDrafts ? "Show fewer drafts" : "Show all \(drafts.count) saved designs") { showAllDrafts.toggle() }
                            .buttonStyle(CustomerSecondaryButtonStyle()).accessibilityIdentifier("show-all-saved-drafts")
                    }
                }
                if !removedDrafts.isEmpty {
                    Button { draftError = nil; sheet = .removedDrafts } label: {
                        Label("Recently removed (\(removedDrafts.count))", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(CustomerSecondaryButtonStyle()).accessibilityIdentifier("recently-removed-drafts")
                }
                if let draftError { Text(draftError).font(.footnote).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently) }
                Text("Cards + photo magnets").brandFont(.heading, size: 28, relativeTo: .title2)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), alignment: .top)], spacing: 20) {
                    ForEach(catalog.products.filter { !$0.business }) { product in productButton(product) }
                }
                if let business = catalog.products.first(where: \.business) {
                    Text("For your business").brandFont(.heading, size: 28, relativeTo: .title2)
                    productButton(business)
                }
                Text("More ways to keep a moment").brandFont(.heading, size: 28, relativeTo: .title2)
                Button { sheet = .photos } label: { Label("Photo magnet packs", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(CustomerSecondaryButtonStyle())
                Button { sheet = .frames } label: { Label("Keepsake frames", systemImage: "photo.artframe").frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(CustomerSecondaryButtonStyle())
                Text("Your studio drafts stay on this device. When you order a card set, we send a digital proof for your approval before printing.").font(.footnote)
            }.readableContent().padding(24)
        }.background(ivory).foregroundStyle(olive).navigationTitle("Create").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { removedDraftNotice }
            .task { refreshDrafts(); await load() }
            .onChange(of: store.eventProfileID) { _, _ in lastRemovedDraft = nil; draftError = nil; showAllDrafts = false; refreshDrafts() }
            .refreshable { refreshDrafts(); await load() }
            .onChange(of: journey.nativeBuilder?.id) { _, current in if current == nil { refreshDrafts() } }
            .sheet(item: $sheet) { selected in
                switch selected { case .photos: OrderPage(presented: true); case .frames: FrameShopView(); case .removedDrafts: recentlyRemovedSheet }
            }
    }
    @ViewBuilder private var removedDraftNotice: some View {
        if let draft = lastRemovedDraft {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Saved draft removed").font(.subheadline.weight(.semibold))
                    Text(draftTitle(draft)).font(.caption)
                }
                Spacer()
                Button("Undo") { restoreDraft(draft) }.accessibilityIdentifier("undo-remove-draft")
            }.padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24).padding(.bottom, 10)
        }
    }
    private func savedDraftRow(_ draft: NativeProductDraft, product: NativeShopProduct) -> some View {
        HStack(spacing: 8) {
            Button { journey.nativeBuilder = NativeBuilderModel(product: product, profile: store.eventProfileID, draft: draft) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "pencil.and.outline")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(product.title).font(.headline)
                        if !draft.names.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Text(draft.names).font(.subheadline) }
                        Text(draft.updatedAt, format: .dateTime.month(.abbreviated).day().hour().minute()).font(.caption)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption)
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Resume " + product.title).accessibilityIdentifier("resume-draft-" + draft.id.uuidString)
            Button(role: .destructive) { removeDraft(draft) } label: {
                Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.red).accessibilityLabel("Remove saved draft for " + product.title)
                .accessibilityHint("Moves this draft to Recently removed. You can restore it.")
                .accessibilityIdentifier("remove-draft-" + draft.id.uuidString)
        }.padding(16).background(.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
    }
    private var recentlyRemovedSheet: some View {
        NavigationStack {
            List {
                Section {
                    Text("Restore a saved design to put it back in “Pick up where you left off.” Your photo library and orders are unaffected.").font(.footnote)
                }
                if let draftError { Section { Text(draftError).font(.footnote).foregroundStyle(.red) } }
                if removedDrafts.isEmpty {
                    Text("No removed drafts").foregroundStyle(.secondary)
                } else {
                    ForEach(removedDrafts) { draft in
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(draftTitle(draft)).font(.headline)
                                Text(draft.updatedAt, format: .dateTime.month(.abbreviated).day().hour().minute()).font(.caption)
                            }
                            Spacer()
                            Button("Restore") { restoreDraft(draft) }.buttonStyle(CustomerSecondaryButtonStyle())
                                .accessibilityLabel("Restore " + draftTitle(draft))
                                .accessibilityIdentifier("restore-draft-" + draft.id.uuidString)
                        }.listRowBackground(Color.white.opacity(0.7))
                    }
                }
            }.scrollContentBackground(.hidden).background(ivory).foregroundStyle(olive)
                .navigationTitle("Recently removed").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { sheet = nil }.buttonStyle(.plain).fixedSize() } }
        }
    }
    private func draftTitle(_ draft: NativeProductDraft) -> String {
        catalog.products.first(where: { $0.id == draft.product })?.title ?? "Saved design"
    }
    private func removeDraft(_ draft: NativeProductDraft) {
        do {
            try NativeDesignStorage.remove(draft, profile: store.eventProfileID)
            lastRemovedDraft = draft; draftError = nil; refreshDrafts()
        } catch { draftError = "This draft couldn’t be removed. Please try again." }
    }
    private func restoreDraft(_ draft: NativeProductDraft) {
        do {
            try NativeDesignStorage.restore(draft, profile: store.eventProfileID)
            if lastRemovedDraft?.id == draft.id { lastRemovedDraft = nil }
            draftError = nil; refreshDrafts()
        } catch { draftError = "This draft couldn’t be restored. Please try again." }
    }
    private func productButton(_ product: NativeShopProduct) -> some View {
        Button { journey.nativeBuilder = NativeBuilderModel(product: product, profile: store.eventProfileID) } label: {
            VStack(alignment: .leading, spacing: 12) {
                AsyncImage(url: product.imageURL.flatMap(URL.init(string:))) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() }
                    else { Image(systemName: product.business ? "person.text.rectangle" : "gift").resizable().scaledToFit().padding(48) }
                }.frame(height: 200).frame(maxWidth: .infinity).background(.white.opacity(0.5)).accessibilityHidden(true)
                Text(product.title).brandFont(.heading, size: 25, relativeTo: .title2)
                Text(product.business ? "Your artwork, logo and contact details. Made to keep." : "A 2.5-inch photo magnet and a matching 5 × 7 card.").font(.subheadline)
                if catalog.verified, let variant = product.firstAvailable {
                    Text(product.packageLabel(variant)).font(.subheadline.weight(.semibold))
                    Text(variant.price).font(.title2.weight(.semibold))
                    if product.freeShippingMinimumCents != nil { Text("Free standard shipping within the contiguous U.S. on $50+ card sets after discounts.").font(.caption) }
                    if product.uploadLater == true { Text("Pay now, upload later · or design it now").font(.subheadline) }
                }
                Label(product.uploadLater == true && !product.business ? "Choose how to order" : "Choose your package", systemImage: "arrow.right").brandFont(.emphasis)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18).background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 22))
        }.buttonStyle(.plain).accessibilityIdentifier("shop-product-" + product.id)
    }
    private func refreshDrafts() {
        drafts = NativeDesignStorage.drafts(profile: store.eventProfileID)
        removedDrafts = NativeDesignStorage.removedDrafts(profile: store.eventProfileID)
    }
    private func load() async {
        guard !loading else { return }; loading = true; defer { loading = false }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--preview-upload-later") {
            do {
                let data = try JSONEncoder().encode(NativeShopCatalog.bundled)
                var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                json["verified"] = true
                json["products"] = (json["products"] as? [[String: Any]] ?? []).map { product in
                    var product = product
                    if product["id"] as? String != "business-card-magnets" { product["uploadLater"] = true; product["freeShippingMinimumCents"] = 5000 }
                    return product
                }
                catalog = try JSONDecoder().decode(NativeShopCatalog.self, from: JSONSerialization.data(withJSONObject: json)); error = nil
            } catch { self.error = error.localizedDescription }
            return
        }
        #endif

        do { let live = try await commerce.nativeProductCatalog(); guard live.verified, !live.products.isEmpty else { throw CustomerError(message: "Product options are being refreshed.") }; catalog = live; error = nil }
        catch is CancellationError { }
        catch { self.error = "You can design and save a draft now. Connect again to check current prices and place your order." }
    }
}
