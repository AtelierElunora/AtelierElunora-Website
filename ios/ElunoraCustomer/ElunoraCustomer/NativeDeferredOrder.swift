import SwiftUI

@MainActor final class NativeDeferredCheckoutModel: ObservableObject {
    @Published var checkout: NativeShopCheckout?
    @Published private(set) var receipt: NativeShopCheckout?
    @Published private(set) var busy = false
    @Published var error: String?
    private(set) var reference = UUID()

    func resetPackage() { reference = UUID(); receipt = nil; checkout = nil; error = nil }
    func prepare(request: (UUID) async throws -> NativeShopCheckout) async {
        guard !busy else { return }
        let attempt = reference
        busy = true; error = nil; defer { busy = false }
        do {
            let result = try await request(attempt)
            guard attempt == reference else { return }
            guard result.url != nil, result.subtotalCents > 0, result.currency == "USD" else {
                throw CustomerError(message: "This price could not be verified. Please try again.")
            }
            receipt = result
            checkout = result
        } catch { if attempt == reference { self.error = error.localizedDescription } }
    }
    func cancelPayment() {
        checkout = nil
        error = "Payment was not completed. Your package is ready to try again."
    }
}

struct NativeDeferredOrderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var commerce: CommerceModel
    @EnvironmentObject private var auth: AzureSignInModel
    let product: NativeShopProduct
    @Binding var variant: String
    let canPrepare: Bool
    let beginSignIn: () -> Void
    let finished: (NativeShopCheckout) -> Void
    @StateObject private var model = NativeDeferredCheckoutModel()
    @State private var consent = false
    @State private var signingIn = false
    private var selected: NativeShopVariant? { product.variants.first { $0.id == variant } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Label("Your photo comes after payment", systemImage: "photo.badge.arrow.down").font(.subheadline.weight(.semibold))
                    Text(product.title).brandFont(.heading, size: 30, relativeTo: .title)
                    Picker("Your package", selection: $variant) {
                        ForEach(product.variants) { Text(product.packageLabel($0)).tag($0.id) }
                    }.pickerStyle(.menu).accessibilityIdentifier("native-deferred-package-picker")
                    if let selected {
                        Text(product.packageLabel(selected)).font(.headline)
                        Text(model.receipt?.price ?? selected.price).font(.largeTitle.weight(.semibold))
                    }
                    Text(product.shippingNote).font(.footnote)
                    Label("Order and pay now", systemImage: "1.circle")
                    Label("Receive your private upload link by email after payment", systemImage: "2.circle")
                    Label("Send one photo and your card details when you’re ready", systemImage: "3.circle")
                    Label("Approve your digital proof before we print", systemImage: "4.circle")
                    Text("No photo or finished design is needed today. Your package includes matching 5 × 7 cards, a digital proof and one revision. Envelopes and postage to your recipients are not included. Dispatch is 5–7 business days after payment, complete photo and details, and final proof approval; shipping time is additional.").font(.footnote)
                    Toggle("I understand that I’ll receive an order-related email with my private upload link after payment.", isOn: $consent).font(.footnote)
                    if let error = model.error { Text(error).font(.footnote).foregroundStyle(.red) }
                    if auth.accountID == nil {
                        Button("Sign in to order") { beginSignIn(); signingIn = true }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory)
                    } else if let receipt = model.receipt {
                        Button("Continue to payment") { model.checkout = receipt }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory).disabled(!consent || !canPrepare)
                    } else {
                        Button { Task { await prepare() } } label: {
                            if model.busy { ProgressView() } else { Text("Check price & continue to payment") }
                        }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory).disabled(model.busy || !consent || !canPrepare || selected?.available != true)
                    }
                    if !canPrepare { Text("Return to your design and finish saving it to your account before continuing.").font(.footnote) }
                    Text("Your email and final shipping options are confirmed at checkout. There is no second payment when you upload your photo.").font(.footnote)
                }.readableContent().padding(24).disabled(model.busy)
            }.background(ivory).foregroundStyle(olive)
                .navigationTitle("Pay now, upload later").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Back") { dismiss() }.buttonStyle(.plain).fixedSize().frame(minWidth: 44, minHeight: 44).disabled(model.busy).accessibilityLabel("Back to ordering options").accessibilityIdentifier("native-deferred-back") } }
                .sheet(isPresented: $signingIn) { AppLoginView() }
                .sheet(item: $model.checkout) { receipt in
                    if let url = receipt.url { NativePaymentSheet(url: url) { success in
                        model.checkout = nil
                        if success { finished(receipt) }
                        else { model.cancelPayment() }
                    } }
                }
                .onChange(of: variant) { _, _ in model.resetPackage() }
        }.interactiveDismissDisabled(model.busy)
    }
    private func prepare() async {
        guard consent, canPrepare, selected?.available == true else { return }
        let selectedVariant = variant
        await model.prepare { reference in
            try await commerce.prepareDeferredProduct(product: product.id, variant: selectedVariant, reference: reference)
        }
    }
}
