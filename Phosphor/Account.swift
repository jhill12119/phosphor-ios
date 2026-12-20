import AuthenticationServices
import Foundation
import Security
import SwiftUI

// The VHproduct account: the same sign-in as every VHproduct site (auth.vhproduct.com), opened in Apple's
// sign-in window. It comes back to phosphor.vhproduct.com/app-return.html, which hands the key to the app
// as phosphorvh://signed-in?htoken=<key>. The key is kept in the Keychain.

let API = URL(string: "https://phosphor.vhproduct.com")!
private let AUTH = "https://auth.vhproduct.com/?app=phosphor&next=" + "https://phosphor.vhproduct.com/app-return.html".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!

struct Me: Decodable { let id: Int; let username: String; let display_name: String?; let avatar: String? }

@MainActor
final class Account: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var token: String? = Keychain.read()
    @Published private(set) var me: Me?
    @Published var error: String?
    private var session: ASWebAuthenticationSession?

    var signedIn: Bool { token != nil }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    func signIn(register: Bool = false) {
        guard session == nil, let url = URL(string: AUTH + (register ? "&tab=register" : "")) else { return }
        let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "phosphorvh") { [weak self] back, err in
            Task { @MainActor in
                guard let self = self else { return }
                self.session = nil
                guard let back = back,
                      let t = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "htoken" })?.value,
                      !t.isEmpty else {
                    if let e = err as? ASWebAuthenticationSessionError, e.code == .canceledLogin { return }
                    self.error = "Sign-in did not finish. Try again."; return
                }
                self.take(t.removingPercentEncoding ?? t)
            }
        }
        s.presentationContextProvider = self
        s.prefersEphemeralWebBrowserSession = false
        session = s
        if !s.start() { session = nil }
    }

    private func take(_ t: String) {
        token = t; Keychain.write(t); error = nil
        Task { await loadMe() }
    }

    func signOut() { token = nil; me = nil; Keychain.write(nil) }

    func loadMe() async {
        do { me = try await get("/api/auth/me") } catch Api.Failure.signedOut { signOut() } catch {}
    }

    // ---- the API, with the account's key
    func request(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: path, relativeTo: API)!)
        r.httpMethod = method; r.httpBody = body; r.cachePolicy = .reloadIgnoringLocalCacheData
        if let t = token { r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    func data(_ path: String) async throws -> Data {
        let (d, resp) = try await URLSession.shared.data(for: request(path))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw Api.Failure.signedOut }
        guard (200..<300).contains(code) else { throw Api.Failure.http(code, String(data: d.prefix(300), encoding: .utf8) ?? "") }
        return d
    }

    func get<T: Decodable>(_ path: String) async throws -> T { try JSONDecoder().decode(T.self, from: await data(path)) }
}

enum Api {
    enum Failure: LocalizedError {
        case signedOut, http(Int, String)
        var errorDescription: String? {
            switch self {
            case .signedOut: return "You are signed out."
            case .http(let c, let t): return "The server said \(c). \(t)"
            }
        }
    }
}

enum Keychain {
    private static let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                          kSecAttrService as String: "com.vhproduct.phosphor", kSecAttrAccount as String: "token"]
    static func read() -> String? {
        var o: AnyObject?; var a = q; a[kSecReturnData as String] = true
        guard SecItemCopyMatching(a as CFDictionary, &o) == errSecSuccess, let d = o as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func write(_ v: String?) {
        SecItemDelete(q as CFDictionary)
        guard let v = v else { return }
        var a = q; a[kSecValueData as String] = Data(v.utf8); a[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(a as CFDictionary, nil)
    }
}
