import SwiftUI
import WebKit

/// Google's own sign-in page. Once it lands on music.youtube.com with a SAPISID cookie,
/// the youtube.com cookies are handed over. The web view keeps nothing afterwards.
struct LoginWebView: UIViewRepresentable {
    let onCookie: (String) -> Void

    private static let start = "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F"
    /// Safari's, so Google doesn't treat this as an embedded browser it won't sign in on.
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    func makeCoordinator() -> Coordinator { Coordinator(onCookie: onCookie) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = Self.userAgent
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: URL(string: Self.start)!))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookie: (String) -> Void
        private var done = false

        init(onCookie: @escaping (String) -> Void) { self.onCookie = onCookie }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            check(webView, attempt: 0)
        }

        /// The cookie can land a moment after the page does: look a few times.
        private func check(_ web: WKWebView, attempt: Int) {
            guard !done, let host = web.url?.host, host.hasSuffix("music.youtube.com") else { return }
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self, weak web] cookies in
                guard let self, !self.done else { return }
                let sent = cookies.filter { Self.matches(host: "music.youtube.com", domain: $0.domain) }
                if sent.contains(where: { $0.name == "SAPISID" }) {
                    self.done = true
                    let header = sent.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                    DispatchQueue.main.async { self.onCookie(header) }
                } else if attempt < 6, let web {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak web] in
                        if let self, let web { self.check(web, attempt: attempt + 1) }
                    }
                }
            }
        }

        /// Whether a cookie for `domain` (".youtube.com", "music.youtube.com") goes to `host`.
        private static func matches(host: String, domain: String) -> Bool {
            let d = (domain.hasPrefix(".") ? String(domain.dropFirst()) : domain).lowercased()
            return !d.isEmpty && (host == d || host.hasSuffix("." + d))
        }
    }
}

struct SignInView: View {
    @EnvironmentObject var auth: AuthService
    @State private var working = false
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            ZStack {
                LoginWebView { cookie in
                    working = true
                    Task {
                        do { try await auth.signIn(cookie: cookie) }
                        catch { self.error = error.localizedDescription; working = false; attempt += 1 }
                    }
                }
                .id(attempt)

                if working {
                    ProgressView("Signing in…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .safeAreaInset(edge: .top) {
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.white).padding(10).frame(maxWidth: .infinity).background(Color.red)
                }
            }
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { auth.showSignIn = false } }
            }
        }
    }
}
