import SwiftUI
import WebKit

struct SharedFile: Identifiable { let id = UUID(); let url: URL }
struct BrowserPopup: Identifiable { let id = UUID(); let webView: WKWebView }

@MainActor final class WebBrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let webView: WKWebView
    @Published var loading = true
    @Published var error: String?
    @Published var file: SharedFile?
    @Published var popup: BrowserPopup?
    private let shopping: Bool
    private let seed: CustomerSession?
    private var seedChecked = false
    private var downloads: [ObjectIdentifier: URL] = [:]
    init(url: URL, session: CustomerSession?, shopping: Bool = false) {
        seed = session
        self.shopping = shopping
        let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = .default()
        if ["www.atelierelunora.com", "atelierelunora.com"].contains(url.host ?? ""), url.path == "/pages/app-security" {
            let styling = WKUserScript(source: """
            if (['https://www.atelierelunora.com','https://atelierelunora.com'].includes(location.origin) && location.pathname === '/pages/app-security') {
                const style = document.createElement('style');
                style.textContent = 'html,body,#ae-app-security{background:#E8E5D9!important}#ae-app-security{padding:8px!important;color:#4A4B36!important}';
                document.head.append(style);
                const status = document.getElementById('ae-app-status');
                const update = () => { if (status && status.textContent.includes('Tap Continue sign-in')) status.textContent = 'Verification complete.'; };
                if (status) { update(); new MutationObserver(update).observe(status,{childList:true,subtree:true}); }
            }
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            configuration.userContentController.addUserScript(styling)
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(); webView.navigationDelegate = self; webView.uiDelegate = self; webView.allowsBackForwardNavigationGestures = true
        if url.path == "/pages/app-security" {
            webView.isOpaque = false; webView.backgroundColor = .clear; webView.scrollView.backgroundColor = .clear; webView.scrollView.isScrollEnabled = false
        }
        webView.load(URLRequest(url: url))
    }
    private func isStore(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" && url.user == nil && url.password == nil && ["www.atelierelunora.com", "atelierelunora.com"].contains(url.host ?? "")
    }
    func readCaptcha() async throws -> String {
        guard isStore(webView.url), webView.url?.path == "/pages/app-security" else { throw CustomerError(message: "Reload the security check.") }
        let result = try await webView.callAsyncJavaScript("""
        if (!['https://www.atelierelunora.com','https://atelierelunora.com'].includes(location.origin) || location.pathname !== '/pages/app-security') return null;
        return window.aeAppCaptchaToken || null;
        """, arguments: [:], in: nil, contentWorld: .page)
        guard let token = result as? String, !token.isEmpty, token.count <= 2048 else { throw CustomerError(message: "Complete the security check, then tap Sign in or Send sign-in code.") }
        return token
    }
    func readSession() async throws -> CustomerSession {
        guard isStore(webView.url), webView.url?.path == "/pages/client-gallery" else { throw CustomerError(message: "Return to the Atelier Elunora gallery page and finish the security check or sign-in.") }
        let result = try await webView.callAsyncJavaScript("""
        if (!['https://www.atelierelunora.com','https://atelierelunora.com'].includes(location.origin) || location.pathname !== '/pages/client-gallery') return null;
        return sessionStorage.getItem('elunora-shopify-gallery-session');
        """, arguments: [:], in: nil, contentWorld: .page)
        guard let json = result as? String, let data = json.data(using: .utf8), let session = try? JSONDecoder().decode(CustomerSession.self, from: data) else { throw CustomerError(message: "Complete Continue without signing in, or sign in to your gallery, then tap Connect to app.") }
        return session
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        loading = true; error = nil
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        loading = false
        guard !seedChecked, isStore(webView.url) else { return }; seedChecked = true
        guard let seed, let data = try? JSONEncoder().encode(seed), let json = String(data: data, encoding: .utf8) else { return }
        Task { do {
            let changed = try await webView.callAsyncJavaScript("""
            if (!['https://www.atelierelunora.com','https://atelierelunora.com'].includes(location.origin)) return false;
            if (sessionStorage.getItem('elunora-shopify-gallery-session')) return false;
            sessionStorage.setItem('elunora-shopify-gallery-session', session); return true;
            """, arguments: ["session": json], in: nil, contentWorld: .page)
            if changed as? Bool == true { webView.reload() }
        } catch { self.error = "Could not reconnect this page. You can sign in on the page instead." } }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView, (error as NSError).code != NSURLErrorCancelled else { return }
        loading = false; self.error = "Could not load this page. Check your connection and tap Reload."
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView, (error as NSError).code != NSURLErrorCancelled else { return }
        loading = false; self.error = "Page loading was interrupted. Tap Reload to retry."
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if action.shouldPerformDownload { decisionHandler(.download); return }
        if ["https", "http", "about", "blob"].contains(url.scheme ?? "") {
            if url.scheme == "http" { decisionHandler(.cancel); error = "This page requires a secure HTTPS connection."; return }
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated { UIApplication.shared.open(url) }
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if shopping, action.targetFrame == nil,
           action.request.url?.scheme == "https" || action.request.url?.absoluteString == "about:blank" {
            // Shop Pay needs the supplied WebKit configuration so window.opener
            // and the persistent cart cookie store survive the checkout popup.
            let child = WKWebView(frame: .zero, configuration: configuration)
            child.navigationDelegate = self; child.uiDelegate = self
            child.allowsBackForwardNavigationGestures = true
            popup = BrowserPopup(webView: child)
            return child
        }
        if action.targetFrame == nil, let url = action.request.url, url.scheme == "https" { webView.load(action.request) }; return nil
    }
    func webViewDidClose(_ webView: WKWebView) {
        if popup?.webView === webView { popup = nil }
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = (suggestedFilename as NSString).lastPathComponent
            let target = folder.appendingPathComponent(name.isEmpty ? "Atelier-photos.zip" : name)
            downloads[ObjectIdentifier(download)] = target; completionHandler(target)
        } catch { self.error = "Could not save the download. Please retry."; completionHandler(nil) }
    }
    func downloadDidFinish(_ download: WKDownload) { if let url = downloads.removeValue(forKey: ObjectIdentifier(download)) { file = SharedFile(url: url) } }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { downloads.removeValue(forKey: ObjectIdentifier(download)); self.error = "Download interrupted. Please retry from your gallery." }
}

struct BrowserView: UIViewRepresentable {
    @ObservedObject var model: WebBrowserModel
    func makeUIView(context: Context) -> WKWebView { model.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
private struct PopupBrowserView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
struct FileShareView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
struct WebPortal: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser: WebBrowserModel
    @EnvironmentObject private var commerce: CommerceModel
    @State private var connecting = false
    let title: String
    let connection: Bool
    let shopping: Bool
    init(url: URL, title: String, session: CustomerSession? = nil, connection: Bool = false, shopping: Bool = false) {
        self.title = title; self.connection = connection; self.shopping = shopping
        _browser = StateObject(wrappedValue: WebBrowserModel(url: url, session: session, shopping: shopping))
    }
    var body: some View {
        NavigationStack { VStack(spacing: 0) {
            if connection { Text("Finish the website security check or sign in below, then tap Connect to app.").brandFont(size: 13, relativeTo: .footnote).padding() }
            if browser.loading { ProgressView().padding(8) }
            if let error = browser.error { Text(error).brandFont(size: 13, relativeTo: .footnote).foregroundStyle(.red).padding() }
            BrowserView(model: browser)
            HStack {
                Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left").padding() }.buttonStyle(CustomerSecondaryButtonStyle()).accessibilityLabel("Back")
                Button { browser.webView.reload() } label: { Image(systemName: "arrow.clockwise").padding() }.buttonStyle(CustomerSecondaryButtonStyle()).accessibilityLabel("Reload")
                if shopping {
                    Button { browser.webView.load(URLRequest(url: MagnetShopDestination.cart.url)) } label: {
                        Label("Cart", systemImage: "bag").padding()
                    }.buttonStyle(CustomerSecondaryButtonStyle())
                }
                Spacer()
                if connection { Button(connecting ? "Connecting…" : "Connect to app") { Task {
                    connecting = true; defer { connecting = false }
                    do { let session = try await browser.readSession(); try await commerce.accept(session); dismiss() }
                    catch { browser.error = error.localizedDescription }
                } }.buttonStyle(CustomerPrimaryButtonStyle()).disabled(connecting || browser.loading) }
            }.padding(.horizontal)
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .sheet(item: $browser.file) { FileShareView(url: $0.url) }
            .sheet(item: $browser.popup) { popup in
                NavigationStack {
                    PopupBrowserView(webView: popup.webView)
                        .navigationTitle("Secure checkout").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) { Button("Reload") { popup.webView.reload() } }
                            ToolbarItem(placement: .topBarTrailing) { Button("Close") { browser.popup = nil } }
                        }
                }
            }
        }
    }
}


// The existing booking service remains authoritative for availability, totals and payment verification.
enum WeddingBookingDestination {
    static let url = URL(string: "https://app-elunora-bookings-nvo32m3ban2cc.azurewebsites.net/book/v0j63n-ms.myshopify.com")!
}

struct WeddingBookingCard: View {
    @State private var booking: WeddingBookingPresentation?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("YOUR CELEBRATION", systemImage: "calendar.badge.plus")
                .brandFont(.emphasis, size: 12, relativeTo: .caption)
            Text("A date for your memories.").brandFont(.heading, size: 27, relativeTo: .title2)
            Text("Explore wedding collections, choose an available date, and book your photo magnet experience.")
                .brandFont(size: 15, relativeTo: .subheadline)
            Button { booking = WeddingBookingPresentation() } label: {
                Label("Book your wedding", systemImage: "arrow.right")
                    .brandFont(.emphasis).foregroundStyle(ivory).frame(maxWidth: .infinity)
            }
            .buttonStyle(CustomerPrimaryButtonStyle())
            .accessibilityIdentifier("weddingBooking.open")
            Text("Choose a prepayment or pay in full at secure checkout. Your date is confirmed after payment is verified.")
                .brandFont(size: 13, relativeTo: .footnote)
        }
        .foregroundStyle(olive).padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(olive.opacity(0.18)))
        .fullScreenCover(item: $booking) { _ in
            WebPortal(url: WeddingBookingDestination.url, title: "Wedding booking")
        }
    }
}
private struct WeddingBookingPresentation: Identifiable { let id = UUID() }


struct CustomerBookedEvent: Decodable, Identifiable {
    let id: String
    let name: String
    let event_date: String?
    let booking_available: Bool?
}
private struct CustomerBookingEvents: Decodable { let events: [CustomerBookedEvent] }
struct CustomerBookingPortal: Decodable { let available: Bool; let url: String? }
struct CustomerBookingLink: Identifiable {
    let id = UUID()
    let url: URL
    static func verified(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme == "https",
              url.host == "app-elunora-bookings-nvo32m3ban2cc.azurewebsites.net",
              url.port == nil, url.user == nil, url.password == nil,
              url.fragment == nil,
              url.path.hasPrefix("/portal/"), url.path.split(separator: "/").count == 2,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = parts.queryItems, query.count == 1,
              query[0].name == "token", let token = query[0].value,
              token.count == 64, token.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        return url
    }
}

struct WeddingBookingPage: View {
    @EnvironmentObject private var auth: AzureSignInModel
    @State private var events: [CustomerBookedEvent] = []
    @State private var loading = false
    @State private var opening: String?
    @State private var error: String?
    @State private var login = false
    @State private var portal: CustomerBookingLink?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    BrandHeading(title: "Made for your celebration.")
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Your booking").brandFont(.heading, size: 27, relativeTo: .title2)
                        if auth.accountID == nil {
                            Text("Sign in with the email you used to book to see your celebration details.")
                            Button("Sign in to see my booking") { login = true }
                                .buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory)
                        } else {
                            if loading { ProgressView("Finding your bookings…") }
                            if let error { Text(error).foregroundStyle(.red) }
                            ForEach(events) { event in
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(event.name).brandFont(.emphasis)
                                    if let date = event.event_date { Label(date, systemImage: "calendar") }
                                    Text("Review your payments, agreement and available booking changes.")
                                        .brandFont(size: 14, relativeTo: .subheadline)
                                    Button(opening == event.id ? "Opening…" : "View booking details") {
                                        Task { await open(event) }
                                    }.buttonStyle(CustomerPrimaryButtonStyle()).foregroundStyle(ivory)
                                        .disabled(opening != nil)
                                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                            }
                            if !loading && events.isEmpty && error == nil {
                                Text("No booking is linked to this account yet. Confirmed bookings appear once your event access is ready. If you booked with a different email, sign in with that address.")
                                    .brandFont(size: 14, relativeTo: .subheadline)
                            }
                            Button("Refresh bookings") { Task { await load() } }.buttonStyle(CustomerSecondaryButtonStyle()).disabled(loading || opening != nil)
                        }
                    }
                    WeddingBookingCard()
                }.readableContent().padding(24)
            }
            .background(ivory).foregroundStyle(olive)
            .navigationTitle("Weddings").navigationBarTitleDisplayMode(.inline)
            .refreshable { await load() }
            .task(id: auth.accountID) { portal = nil; events = []; await load() }
            .sheet(isPresented: $login) { AppLoginView() }
            .fullScreenCover(item: $portal) { link in
                WebPortal(url: link.url, title: "Your booking")
            }
        }
    }
    @MainActor private func load() async {
        guard let identity = auth.accountID else { events = []; error = nil; return }
        loading = true; error = nil
        defer { if auth.accountID == identity { loading = false } }
        do {
            let data = try await auth.authenticatedRequest(path: "events")
            let result = try JSONDecoder().decode(CustomerBookingEvents.self, from: data)
            try Task.checkCancellation()
            guard auth.accountID == identity else { return }
            events = result.events.filter { $0.booking_available == true && UUID(uuidString: $0.id) != nil }
                .sorted { ($0.event_date ?? "", $0.id) < ($1.event_date ?? "", $1.id) }
        } catch is CancellationError { }
        catch { if auth.accountID == identity { self.error = "Couldn’t load your bookings. Please refresh or sign in again." } }
    }
    @MainActor private func open(_ event: CustomerBookedEvent) async {
        guard opening == nil, let identity = auth.accountID, UUID(uuidString: event.id) != nil else { return }
        opening = event.id; error = nil
        defer { opening = nil }
        do {
            let data = try await auth.authenticatedRequest(path: "events/\(event.id)/booking", method: "POST", data: Data("{}".utf8), headers: ["Content-Type": "application/json", "X-Elunora-Request": "1"])
            let reply = try JSONDecoder().decode(CustomerBookingPortal.self, from: data)
            try Task.checkCancellation()
            guard auth.accountID == identity else { return }
            guard reply.available, let raw = reply.url, let url = CustomerBookingLink.verified(raw) else {
                throw CustomerError(message: "Booking access is unavailable.")
            }
            portal = CustomerBookingLink(url: url)
        } catch is CancellationError { }
        catch { if auth.accountID == identity { self.error = "Couldn’t open your booking. Refresh and try again, or contact support@atelierelunora.com." } }
    }
}
