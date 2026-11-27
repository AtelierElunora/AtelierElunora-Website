import SwiftUI

@MainActor struct OwnerOrderDetailView: View {
    @ObservedObject var auth: AzureSignInModel
    let initialOrder: StudioOrder
    @State private var order: StudioOrder
    @State private var status: String
    @State private var note: String
    @State private var revision: Int
    @State private var saving = false
    @State private var loading = false
    @State private var error: String?
    @State private var notice: String?
    @State private var confirmCancellation = false
    init(auth: AzureSignInModel, order: StudioOrder) {
        self.auth = auth; self.initialOrder = order
        _order = State(initialValue: order)
        _status = State(initialValue: order.preparation ?? "submitted")
        _note = State(initialValue: order.note ?? "")
        _revision = State(initialValue: order.preparationRevision ?? 0)
    }
    private var changed: Bool { status != (order.preparation ?? "submitted") || note != (order.note ?? "") }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if auth.ownerVerified {
                    OwnerPanel {
                        Text(order.title).font(.system(.title, design: .serif))
                        HStack { OwnerStatusBadge(text: label(order.payment)); OwnerStatusBadge(text: label(order.preparation ?? "submitted")) }
                        Text("\(order.count) magnets · \(Double(order.cents) / 100, format: .currency(code: "USD"))").font(.headline)
                        if let date = CustomerDates.parse(order.createdAt) { Text(date.formatted(date: .abbreviated, time: .shortened)).font(.subheadline) }
                        LabeledContent("Fulfillment", value: label(order.fulfillment ?? "unfulfilled"))
                        Text("Payment and fulfillment come from verified Shopify updates.").font(.footnote)
                    }
                    OwnerPanel {
                        Text("Preparation").font(.title3.weight(.semibold))
                        Picker("Status", selection: $status) {
                            ForEach(["submitted", "preparing", "ready", "completed", "cancelled"], id: \.self) { Text(label($0)).tag($0) }
                        }.disabled(saving || loading || order.photosDeleted == true)
                        Text("Internal note").font(.subheadline.weight(.semibold))
                        TextEditor(text: $note).frame(minHeight: 90).scrollContentBackground(.hidden)
                            .padding(8).background(ivory.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                            .disabled(saving || loading || order.photosDeleted == true)
                            .accessibilityLabel("Internal preparation note")
                        Text("\(note.count) / 1,000 characters").font(.caption)
                        Button { if status == "cancelled" && order.preparation != "cancelled" { confirmCancellation = true } else { Task { await save() } } } label: {
                            Text(saving ? "Saving…" : "Save preparation").font(.body.weight(.semibold)).foregroundStyle(ivory).frame(maxWidth: .infinity)
                        }.buttonStyle(CustomerPrimaryButtonStyle()).disabled(!changed || saving || loading || note.count > 1000 || order.photosDeleted == true)
                        Text("This tracks studio preparation. Cancelling an internal request does not cancel or refund its Shopify order.").font(.footnote)
                        if order.photosDeleted == true { Text("Gallery files were permanently deleted. The order record is retained.").font(.footnote) }
                        if let notice { Label(notice, systemImage: "checkmark.circle").font(.subheadline) }
                    }
                    if order.singleDesign == true {
                        OwnerCardSetPrinting(auth: auth, order: order)
                    }
                    Text("Saved photo selection").font(.title3.weight(.semibold))
                    Text("Customer crops and copy counts are saved with the order.").font(.subheadline)
                    ForEach(Array(order.items.enumerated()), id: \.offset) { index, item in
                        OwnerPanel {
                            OwnerOrderPhotoPreview(auth: auth, orderID: order.id, photoID: item.photoId)
                            Text("Photo \(index + 1) · \(item.quantity) \(item.quantity == 1 ? "copy" : "copies")").font(.headline)
                            Text("Crop \(Int(item.x))%, \(Int(item.y))% · Zoom \(item.zoom, specifier: "%.2f")×").font(.footnote)
                        }
                    }
                    Text("Reference: \(order.id)").font(.caption).textSelection(.enabled)
                }
                if loading { ProgressView("Refreshing order…").frame(maxWidth: .infinity) }
                if let error { OwnerRetryPanel(message: error) { Task { await refresh() } } }
            }.padding(20)
        }.foregroundStyle(olive).background(ivory).navigationTitle("Order details").navigationBarTitleDisplayMode(.inline)
            .task { await refresh() }.refreshable { await refresh() }
            .interactiveDismissDisabled(saving)
            .confirmationDialog("Cancel this internal request?", isPresented: $confirmCancellation, titleVisibility: .visible) {
                Button("Cancel internal preparation", role: .destructive) { Task { await save() } }
                Button("Keep editing", role: .cancel) {}
            } message: { Text("Review the Shopify order separately for payment, refund or fulfillment changes.") }
            .onChange(of: auth.accountID) { _, _ in clear() }
            .onChange(of: auth.ownerVerified) { _, verified in if !verified { clear() } }
    }
    private func label(_ value: String) -> String { value.replacingOccurrences(of: "_", with: " ").capitalized }
    private func clear() { note = ""; notice = nil; error = nil }
    private func refresh() async {
        guard !loading, !saving, auth.ownerVerified else { return }
        let account = auth.accountID
        loading = true; error = nil; defer { loading = false }
        do {
            let reply = try JSONDecoder().decode(OwnerStudioReply.self, from: await auth.authenticatedRequest(path: "owner/studio"))
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { return }
            guard let current = reply.orders.first(where: { $0.id == initialOrder.id }) else { throw AzurePhotoFailure("This order is no longer in the loaded studio records. Refresh Orders and try again.") }
            order = current; status = current.preparation ?? "submitted"; note = current.note ?? ""; revision = current.preparationRevision ?? 0
        } catch {
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
    private func save() async {
        guard !saving, !loading, auth.ownerVerified, note.count <= 1000 else { return }
        let account = auth.accountID
        saving = true; error = nil; notice = nil
        do {
            let body = try JSONSerialization.data(withJSONObject: ["status": status, "note": note, "revision": revision])
            _ = try await auth.authenticatedRequest(path: "owner/orders/" + order.id + "/preparation", method: "POST", data: body, headers: ["Content-Type": "application/json"])
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { saving = false; return }
            saving = false; await refresh()
            if error == nil { notice = "Preparation saved." }
        } catch {
            if auth.accountID == account, auth.ownerVerified, !Task.isCancelled { self.error = error.localizedDescription }
            saving = false
        }
    }
}

@MainActor struct OwnerOrderPhotoPreview: View {
    @ObservedObject var auth: AzureSignInModel
    let orderID: String
    let photoID: String
    @State private var image: UIImage?
    @State private var error: String?
    var body: some View {
        Group {
            if let image, auth.ownerVerified { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 300).clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel("Saved order photo") }
            else if let error {
                VStack(alignment: .leading, spacing: 8) { Label("Preview unavailable", systemImage: "photo"); Text(error).font(.footnote); Button("Retry photo") { Task { await load() } }.buttonStyle(CustomerSecondaryButtonStyle()) }
            } else { ProgressView("Loading photo…").frame(maxWidth: .infinity, minHeight: 150) }
        }
        .task(id: photoID) { await load() }
        .onChange(of: auth.accountID) { _, _ in image = nil; error = nil }
        .onChange(of: auth.ownerVerified) { _, verified in if !verified { image = nil; error = nil } }
    }
    private func load() async {
        guard auth.ownerVerified else { return }
        let account = auth.accountID; error = nil
        do {
            let data = try await auth.authenticatedRequest(path: "owner/orders/" + orderID + "/photos/" + photoID)
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { return }
            guard let value = UIImage(data: data) else { throw AzurePhotoFailure("The photo preview could not be read.") }
            image = value
        } catch {
            guard auth.accountID == account, auth.ownerVerified, !Task.isCancelled else { return }
            image = nil; self.error = error.localizedDescription
        }
    }
}
