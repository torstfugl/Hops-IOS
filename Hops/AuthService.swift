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

    init() {
        let saved = Keychain.load().flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
        signedIn = saved != nil
        Task { [weak self] in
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
            self?.epoch += 1
        }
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
        epoch += 1
        Task { await YTMClient.shared.setSession(nil) }
    }
}
