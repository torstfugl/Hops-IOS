import SwiftUI
import WebKit

/// Google's own sign-in page. Once it lands on music.youtube.com with a SAPISID cookie,
/// the youtube.com cookies are handed over. The web view keeps nothing afterwards.
struct LoginWebView: UIViewRepresentable {
    let onCookie: (String) -> Void
    let onFailure: (String) -> Void

    private static let start = "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F"
    /// Safari's, so Google doesn't treat this as an embedded browser it won't sign in on.
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    func makeCoordinator() -> Coordinator { Coordinator(onCookie: onCookie, onFailure: onFailure) }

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
        let onFailure: (String) -> Void
        private var done = false

        init(onCookie: @escaping (String) -> Void, onFailure: @escaping (String) -> Void) {
            self.onCookie = onCookie
            self.onFailure = onFailure
        }

        /// Keep everything in this web view. Google's flow ends by heading to
        /// music.youtube.com, which iOS would hand to the YouTube Music app (that is where
        /// signing in used to leave this app). By then the sign-in's cookies are set, so
        /// that last step is stopped and the cookies are read instead.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { decisionHandler(.allow); return }
            let scheme = url.scheme?.lowercased() ?? ""
            // youtubemusic://, vnd.youtube://, intent:// and the like open other apps.
            guard ["http", "https", "about", "blob", "data"].contains(scheme) else {
                decisionHandler(.cancel)
                return
            }
            let host = url.host?.lowercased() ?? ""
            let landing = ["music.youtube.com", "www.youtube.com", "m.youtube.com", "youtube.com"].contains(host)
            if landing, navigationAction.targetFrame?.isMainFrame ?? true {
                decisionHandler(.cancel)
                check(webView, attempt: 0)
                return
            }
            // WebKit's "allow without trying app link" (allow + 2): no universal-link handoff.
            decisionHandler(WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow)
        }

        /// The cookie can land a moment after the flow does: look a few times.
        private func check(_ web: WKWebView, attempt: Int) {
            guard !done else { return }
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self, weak web] cookies in
                guard let self, !self.done else { return }
                let sent = cookies.filter { Self.matches(host: "music.youtube.com", domain: $0.domain) }
                if sent.contains(where: { $0.name == "SAPISID" }) {
                    self.done = true
                    let header = sent.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                    DispatchQueue.main.async { self.onCookie(header) }
                } else if attempt < 8, let web {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self, weak web] in
                        if let self, let web { self.check(web, attempt: attempt + 1) }
                    }
                } else {
                    DispatchQueue.main.async { self.onFailure("Google's sign-in finished, but no session came back. Try again.") }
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
                LoginWebView(
                    onCookie: { cookie in
                        working = true
                        Task {
                            do { try await auth.signIn(cookie: cookie) }
                            catch { self.error = error.localizedDescription; working = false; attempt += 1 }
                        }
                    },
                    onFailure: { message in
                        error = message
                        attempt += 1
                    }
                )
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
