import Foundation
import SwiftUI
import UIKit
import AuthenticationServices
import CryptoKit
import Security

/// WeatherPower accounts: the same Firebase project as weatherpower.app, used over REST with no web pages for email
/// sign-in. Google uses Apple's system sign-in sheet; Microsoft uses Microsoft's own login inside the app.
@MainActor
final class Account: ObservableObject {
    static let shared = Account()
    static let apiKey = "" // left out of the public copy
    static let authHandler = "https://weatherpower-54c84.firebaseapp.com/__/auth/handler"
    static let devEmail = "josh@weatherpower.app"
    private let idt = "https://identitytoolkit.googleapis.com/v1/accounts"

    struct Session: Codable, Equatable {
        var uid, email, name, photo, provider, idToken, refreshToken: String
        var expires: Date
    }
    struct AuthError: LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }

    @Published private(set) var session: Session?
    /// An email account that hasn't opened the link in its verification email yet (same rule as the website).
    @Published private(set) var pending: Session?
    /// The signed-in user's profile picture: "emoji:…", a small data:image photo, or a link.
    @Published private(set) var avatar = ""

    var isDev: Bool { session?.email.trimmingCharacters(in: .whitespaces).lowercased() == Account.devEmail }

    private init() {
        if let d = Keychain.read("session"), let s = try? JSONDecoder().decode(Session.self, from: d) { session = s }
        Task { await loadAvatar() }
    }

    private func save(_ s: Session?) {
        let was = session?.uid
        session = s
        if let s, let d = try? JSONEncoder().encode(s) { Keychain.write("session", d) } else { Keychain.delete("session") }
        Task { await loadAvatar() }
        // a new sign-in pulls settings and saved places from weatherpower.app/account
        if let s, s.uid != was { Task { @MainActor in await AccountSync.sync() } }
    }

    // MARK: requests

    private func post(_ url: String, _ body: JSON? = nil, form: String? = nil) async throws -> JSON {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        if let form { r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type"); r.httpBody = Data(form.utf8) }
        else { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try JSONSerialization.data(withJSONObject: body ?? [:]) }
        let (d, resp) = try await Net.session.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: d) as? JSON) ?? [:]
        guard ((resp as? HTTPURLResponse)?.statusCode ?? 0) < 300 else { throw AuthError(Account.friendly(j.o("error")?.s("message") ?? j.s("error"))) }
        return j
    }

    static func friendly(_ code: String) -> String {
        switch String(code.split(separator: " ").first ?? "").split(separator: ":").first.map(String.init) ?? "" {
        case "EMAIL_NOT_FOUND", "INVALID_PASSWORD", "INVALID_LOGIN_CREDENTIALS": return "That email and password don't match a WeatherPower account."
        case "EMAIL_EXISTS": return "There's already a WeatherPower account with that email. Sign in instead."
        case "WEAK_PASSWORD": return "Pick a password with at least 6 characters."
        case "INVALID_EMAIL": return "That email address doesn't look right."
        case "USER_DISABLED": return "This account has been turned off. Contact WeatherPower support."
        case "TOO_MANY_ATTEMPTS_TRY_LATER": return "Too many tries. Wait a few minutes and try again."
        case "MISSING_PASSWORD": return "Enter your password."
        case "FEDERATED_USER_ID_ALREADY_LINKED", "NEED_CONFIRMATION": return "That email already signs in another way. Use the button you used before."
        default: return "Sign-in didn't work (\(code)). Try again."
        }
    }

    private func session(from j: JSON, provider: String) -> Session {
        let email = j.s("email")
        let name = [j.s("displayName"), j.s("fullName"), String(email.split(separator: "@").first ?? "")].first { !$0.isEmpty } ?? ""
        return Session(uid: j.s("localId"), email: email, name: name, photo: j.s("photoUrl"), provider: provider, idToken: j.s("idToken"), refreshToken: j.s("refreshToken"),
                       expires: Date().addingTimeInterval((Double(j.s("expiresIn")) ?? 3600) - 60))
    }

    // MARK: email, with verification like weatherpower.app

    private func needsCheck(_ s: Session) -> Bool { s.provider == "password" && s.email.lowercased() != Account.devEmail }
    private func isVerified(_ s: Session) async throws -> Bool {
        (try await post("\(idt):lookup?key=\(Account.apiKey)", ["idToken": s.idToken])).objs("users").first?.b("emailVerified") == true
    }
    private func sendVerification(_ s: Session) async throws {
        _ = try await post("\(idt):sendOobCode?key=\(Account.apiKey)", ["requestType": "VERIFY_EMAIL", "idToken": s.idToken, "continueUrl": "https://weatherpower.app/"])
    }
    private func admit(_ s: Session) async throws {
        if needsCheck(s), try await !isVerified(s) { pending = s } else { pending = nil; save(s) }
    }

    func signIn(_ email: String, _ password: String) async throws {
        try await admit(session(from: try await post("\(idt):signInWithPassword?key=\(Account.apiKey)",
                                                      ["email": email.trimmingCharacters(in: .whitespaces), "password": password, "returnSecureToken": true]), provider: "password"))
    }

    func signUp(_ name: String, _ email: String, _ password: String) async throws {
        var s = session(from: try await post("\(idt):signUp?key=\(Account.apiKey)", ["email": email.trimmingCharacters(in: .whitespaces), "password": password, "returnSecureToken": true]), provider: "password")
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { _ = try? await post("\(idt):update?key=\(Account.apiKey)", ["idToken": s.idToken, "displayName": n, "returnSecureToken": false]); s.name = n }
        if !needsCheck(s) { save(s); return }
        try? await sendVerification(s)
        pending = s
    }

    func resetPassword(_ email: String) async throws {
        _ = try await post("\(idt):sendOobCode?key=\(Account.apiKey)", ["requestType": "PASSWORD_RESET", "email": email.trimmingCharacters(in: .whitespaces)])
    }

    /// Polled every few seconds from the "Check your email" step.
    @discardableResult func checkVerification() async throws -> Bool {
        guard var s = pending else { return false }
        if Date() >= s.expires { s = try await refreshed(s); pending = s }
        guard try await isVerified(s) else { return false }
        pending = nil; save(s)
        return true
    }
    func resendVerification() async throws { if let s = pending { try await sendVerification(s) } }
    func cancelVerification() { pending = nil }

    // MARK: Google: Apple's sign-in sheet, straight to Google (needs an iOS OAuth client, see README)

    private var webSession: ASWebAuthenticationSession?
    private let presenter = Presenter()

    func signInWithGoogle() async throws {
        guard let client = Bundle.main.object(forInfoDictionaryKey: "WPGoogleClientID") as? String, !client.isEmpty, !client.hasPrefix("$(") else {
            throw AuthError("Google sign-in isn't set up in this build yet. Use email or Microsoft for now.")
        }
        let scheme = client.split(separator: ".").reversed().joined(separator: ".")
        let redirect = "\(scheme):/oauth2redirect"
        let verifier = Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [.init(name: "client_id", value: client), .init(name: "redirect_uri", value: redirect), .init(name: "response_type", value: "code"),
                        .init(name: "scope", value: "openid email profile"), .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
                        .init(name: "prompt", value: "select_account")]
        let back: URL = try await withCheckedThrowingContinuation { cont in
            let w = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: scheme) { url, err in
                if let url { cont.resume(returning: url) } else { cont.resume(throwing: AuthError((err as? ASWebAuthenticationSessionError)?.code == .canceledLogin ? "Cancelled." : "Google sign-in didn't finish.")) }
            }
            w.presentationContextProvider = presenter
            webSession = w
            w.start()
        }
        guard let code = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else { throw AuthError("Google sign-in didn't finish.") }
        let tok = try await post("https://oauth2.googleapis.com/token", form: "code=\(code.formEncoded)&client_id=\(client.formEncoded)&redirect_uri=\(redirect.formEncoded)&code_verifier=\(verifier)&grant_type=authorization_code")
        let idToken = tok.s("id_token")
        save(session(from: try await post("\(idt):signInWithIdp?key=\(Account.apiKey)", ["postBody": "id_token=\(idToken.formEncoded)&providerId=google.com", "requestUri": "http://localhost",
                                                                                          "returnSecureToken": true, "returnIdpCredential": true]), provider: "google.com"))
    }

    // MARK: Microsoft: Microsoft's own login page, then back here

    func microsoftStart() async throws -> (URL, String) {
        let j = try await post("\(idt):createAuthUri?key=\(Account.apiKey)", ["providerId": "microsoft.com", "continueUri": Account.authHandler, "customParameter": ["prompt": "select_account"]])
        guard let u = URL(string: j.s("authUri")) else { throw AuthError("Microsoft sign-in isn't available right now.") }
        return (u, j.s("sessionId"))
    }
    func microsoftFinish(_ redirect: URL, _ sessionId: String) async throws {
        save(session(from: try await post("\(idt):signInWithIdp?key=\(Account.apiKey)", ["requestUri": redirect.absoluteString, "sessionId": sessionId,
                                                                                          "returnSecureToken": true, "returnIdpCredential": true]), provider: "microsoft.com"))
    }

    func signOut() { pending = nil; save(nil) }

    // MARK: tokens

    private func refreshed(_ s: Session) async throws -> Session {
        let j = try await post("https://securetoken.googleapis.com/v1/token?key=\(Account.apiKey)", form: "grant_type=refresh_token&refresh_token=\(s.refreshToken.formEncoded)")
        var n = s
        n.uid = j.s("user_id").isEmpty ? s.uid : j.s("user_id"); n.idToken = j.s("id_token")
        n.refreshToken = j.s("refresh_token").isEmpty ? s.refreshToken : j.s("refresh_token")
        n.expires = Date().addingTimeInterval((Double(j.s("expires_in")) ?? 3600) - 60)
        return n
    }

    /// A fresh ID token for database writes.
    func token() async -> String? {
        guard let s = session else { return nil }
        if !s.idToken.isEmpty, Date() < s.expires { return s.idToken }
        do { let n = try await refreshed(s); save(n); return n.idToken }
        catch { if error is AuthError { save(nil) }; return nil }
    }

    // MARK: profile picture (communityProfiles/{uid}/avatar, same as the website)

    static let icons = ["🌪️", "⛈️", "⚡", "🌧️", "❄️", "🌊", "📡", "🌀", "☀️"]

    func loadAvatar() async {
        guard let s = session else { avatar = ""; return }
        avatar = Avatar.clean((try? await Rtdb.get("communityProfiles/\(s.uid)/avatar")) as? String)
    }

    func saveAvatar(_ value: String) async throws {
        guard let s = session else { throw AuthError("Sign in first.") }
        let v = Avatar.clean(value)
        var patch: JSON = ["avatar": v, "updatedAt": [".sv": "timestamp"]]
        if (try? await Rtdb.get("communityProfiles/\(s.uid)")) as? JSON == nil {
            patch["username"] = String((s.name.isEmpty ? String(s.email.split(separator: "@").first ?? "") : s.name).prefix(24))
            patch["createdAt"] = [".sv": "timestamp"]; patch["owner"] = false; patch["verified"] = false; patch["role"] = ""; patch["bio"] = ""
        }
        try await Rtdb.patch("communityProfiles/\(s.uid)", patch)
        avatar = v
    }
}

private final class Presenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }
}

extension Data { var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") } }
extension String { var formEncoded: String { addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? self } }

/// The refresh token lives in the Keychain, not in plain settings.
enum Keychain {
    static let service = "app.weatherpower.account"
    static func write(_ key: String, _ data: Data) {
        delete(key)
        SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key, kSecValueData: data,
                    kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock] as CFDictionary, nil)
    }
    static func read(_ key: String) -> Data? {
        var out: AnyObject?
        let ok = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key, kSecReturnData: true] as CFDictionary, &out)
        return ok == errSecSuccess ? out as? Data : nil
    }
    static func delete(_ key: String) { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key] as CFDictionary) }
}

// MARK: - Realtime Database over REST

enum Rtdb {
    static let base = "https://weatherpower-54c84-default-rtdb.firebaseio.com"

    private static func call(_ method: String, _ path: String, _ body: Any? = nil, query: String = "", headers: [String: String] = [:]) async throws -> (Int, Data, String?) {
        var q = query
        if let t = await Account.shared.token() { q += (q.isEmpty ? "" : "&") + "auth=\(t)" }
        var r = URLRequest(url: URL(string: "\(base)/\(path).json" + (q.isEmpty ? "" : "?\(q)"))!)
        r.httpMethod = method
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed]); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (d, resp) = try await Net.session.data(for: r)
        let h = resp as? HTTPURLResponse
        return (h?.statusCode ?? 0, d, h?.value(forHTTPHeaderField: "ETag"))
    }
    private static func check(_ r: (Int, Data, String?)) throws -> Data {
        if r.0 == 401 || r.0 == 403 { throw Account.AuthError("You don't have permission for that. Try signing in again.") }
        guard r.0 < 300 else { throw Net.HTTPError(code: r.0, url: "database") }
        return r.1
    }
    private static func parse(_ d: Data) -> Any? { (try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])).flatMap { $0 is NSNull ? nil : $0 } }

    static func get(_ path: String, query: String = "") async throws -> Any? { parse(try check(try await call("GET", path, query: query))) }
    static func put(_ path: String, _ value: Any) async throws { _ = try check(try await call("PUT", path, value)) }
    static func patch(_ path: String, _ value: JSON) async throws { _ = try check(try await call("PATCH", path, value)) }
    static func delete(_ path: String) async throws { _ = try check(try await call("DELETE", path)) }
    static func push(_ path: String, _ value: JSON) async throws -> String { (parse(try check(try await call("POST", path, value))) as? JSON)?.s("name") ?? "" }

    /// Read-change-write with the database's ETag so two devices can't both spend the same points. `change` returns an error message to stop.
    static func transaction(_ path: String, _ change: (inout JSON) -> String?) async throws -> String? {
        for _ in 0..<5 {
            let r = try await call("GET", path, headers: ["X-Firebase-ETag": "true"])
            var v = (parse(try check(r)) as? JSON) ?? [:]
            if let e = change(&v) { return e }
            let w = try await call("PUT", path, v, headers: ["if-match": r.2 ?? ""])
            if w.0 == 412 { continue }
            _ = try check(w)
            return nil
        }
        return "Someone else changed this at the same time. Try again."
    }
}

// MARK: - profile pictures

enum Avatar {
    static func clean(_ v: String?) -> String {
        let s = (v ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if s.hasPrefix("emoji:") { let e = s.dropFirst(6).trimmingCharacters(in: .whitespaces); return !e.isEmpty && e.count <= 24 ? "emoji:\(e)" : "" }
        if s.count <= 120_000, s.range(of: #"^data:image/(png|jpe?g|webp);base64,[A-Za-z0-9+/=]+$"#, options: .regularExpression) != nil { return s }
        return s.hasPrefix("https://") || s.hasPrefix("http://") ? s : ""
    }

    /// Square-crop and shrink a photo like the website does (128 px, then 96 px if still too big).
    static func fromPhoto(_ image: UIImage) throws -> String {
        func encode(_ size: CGFloat, _ q: CGFloat) -> String {
            let n = min(image.size.width, image.size.height)
            let r = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true; return f }())
            let img = r.image { ctx in
                UIColor(red: 0x10 / 255, green: 0x18 / 255, blue: 0x27 / 255, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
                let k = size / n
                image.draw(in: CGRect(x: -(image.size.width - n) / 2 * k, y: -(image.size.height - n) / 2 * k, width: image.size.width * k, height: image.size.height * k))
            }
            return "data:image/jpeg;base64," + (img.jpegData(compressionQuality: q)?.base64EncodedString() ?? "")
        }
        var d = encode(128, 0.8)
        if d.count > 110_000 { d = encode(96, 0.68) }
        guard d.count <= 120_000 else { throw Account.AuthError("That photo couldn't be made small enough. Try another one.") }
        return d
    }

    private static let cache = NSCache<NSString, UIImage>()
    static func image(_ value: String) async -> UIImage? {
        let v = clean(value)
        guard !v.isEmpty, !v.hasPrefix("emoji:") else { return nil }
        if let c = cache.object(forKey: v as NSString) { return c }
        var img: UIImage?
        if v.hasPrefix("data:"), let d = Data(base64Encoded: String(v.split(separator: ",", maxSplits: 1).last ?? "")) { img = UIImage(data: d) }
        else if let d = try? await Net.data(v, accept: "image/*") { img = UIImage(data: d) }
        if let img { cache.setObject(img, forKey: v as NSString) }
        return img
    }
}

/// A profile picture: photo, weather icon, or first letter. Same rounded square as weatherpower.app.
struct AvatarView: View {
    let value: String
    let name: String
    var size: CGFloat = 40
    @State private var image: UIImage?

    var body: some View {
        let v = Avatar.clean(value)
        ZStack {
            LinearGradient(colors: [Color(hex: 0x173452), Color(hex: 0x0E1620)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else if v.hasPrefix("emoji:") { Text(String(v.dropFirst(6))).font(.system(size: size * 0.5)) }
            else { Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased().ifEmpty("W")).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(Color(hex: 0xE8F7FF)) }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Color(hex: 0x64B4FF, alpha: 0.2), lineWidth: 1))
        .task(id: v) { image = await Avatar.image(v) }
    }
}

extension String { func ifEmpty(_ s: String) -> String { isEmpty ? s : self } }
