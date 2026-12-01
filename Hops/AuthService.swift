import Foundation

/// Signing in and out, and keeping the session saved.
@MainActor
final class AuthService: ObservableObject {
    @Published private(set) var signedIn = false
    /// Changes when you sign in or out, so pages that depend on it reload.
    @Published private(set) var epoch = 0
    /// YouTube answered as signed out: the session was revoked or has expired.
    @Published var expired = false
    @Published var showSignIn = false
    /// Hands the saved session to the client at launch; requests wait for it (`whenReady`).
    private var restore: Task<Void, Never>?

    init() {
        let saved = Keychain.load().flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
        signedIn = saved != nil
        restore = Task { [weak self] in
            await YTMClient.shared.setHandlers(
                changed: { session in
                    // Google replaced some cookies: keep the new ones.
                    if let data = try? JSONEncoder().encode(session) { Keychain.save(data) }
                },
                signedOut: { [weak self] in
                    Task { @MainActor in self?.expired = true }
                }
            )
            await YTMClient.shared.setSession(saved)
        }
    }

    /// Returns once the saved session (if any) is in place, so the first requests after
    /// launch go out signed in. Launch doesn't change `epoch`: that would restart, and
    /// cancel, the pages already loading.
    func whenReady() async {
        await restore?.value
    }

    /// `cookie`: the youtube.com `Cookie` header the sign-in page ended with.
    func signIn(cookie: String) async throws {
        let session = try await YTMClient.shared.makeSession(fromCookie: cookie)
        guard let data = try? JSONEncoder().encode(session), Keychain.save(data) else {
            throw PlaybackError.network("Signed in, but the phone wouldn't save the session in its Keychain.")
        }
        await YTMClient.shared.setSession(session)
        signedIn = true
        expired = false
        showSignIn = false
        epoch += 1
    }

    func signOut() {
        Keychain.delete()
        signedIn = false
        expired = false
        // Pages reloading for the new epoch wait for this, so they load signed out.
        restore = Task { await YTMClient.shared.setSession(nil) }
        epoch += 1
    }
}
