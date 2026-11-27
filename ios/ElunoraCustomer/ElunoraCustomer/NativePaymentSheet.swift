import SwiftUI
import ShopifyCheckoutSheetKit

struct NativePaymentSheet: View {
    let url: URL
    let finished: (Bool) -> Void
    @State private var failure: String?
    var body: some View {
        CheckoutSheet(checkout: url)
            .title("Atelier Elunora checkout")
            .colorScheme(.light)
            .tintColor(UIColor(olive))
            .backgroundColor(UIColor(ivory))
            .onCancel { finished(false) }
            .onComplete { _ in finished(true) }
            .onFail { _ in failure = "Payment could not be completed. Your saved design is ready to try again." }
            .onLinkClick { url in
                if ["https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) }
            }
            .ignoresSafeArea()
            .alert("Checkout", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) { Button("Return to design") { finished(false) } } message: { Text(failure ?? "") }
    }
}
