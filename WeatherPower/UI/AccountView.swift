import SwiftUI
import PhotosUI
import WebKit

/// WeatherPower account: email sign-in and sign-up with email verification, Google, Microsoft, and the profile picture.
struct AccountView: View {
    @EnvironmentObject var account: Account
    var body: some View {
        Group {
            if let s = account.session { ProfileView(session: s) }
            else if let p = account.pending { VerifyView(email: p.email) }
            else { SignInView() }
        }
        .background(Wp.ground)
        .navigationTitle("Account").navigationBarTitleDisplayMode(.inline)
    }
}

private struct SignInView: View {
    @EnvironmentObject var account: Account
    @State private var signUp = false
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var info: String?
    @State private var microsoft: (URL, String)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(signUp ? "Create your WeatherPower account" : "Sign in to WeatherPower").font(.title2.weight(.semibold)).foregroundStyle(Wp.text)
                Text("The same account as weatherpower.app: your points, Shop unlocks and profile.").font(.subheadline).foregroundStyle(Wp.text2)
                VStack(spacing: 10) {
                    if signUp { field("Name", $name).textContentType(.name) }
                    field("Email", $email).textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                    SecureField("Password", text: $password).textContentType(signUp ? .newPassword : .password).padding(14).glass(14)
                }
                if let e = error { Text(e).font(.subheadline).foregroundStyle(Wp.danger) }
                if let i = info { Text(i).font(.subheadline).foregroundStyle(Wp.accentText) }
                Button(busy ? "Please wait…" : signUp ? "Create account" : "Sign in") {
                    run { if signUp { try await account.signUp(name, email, password) } else { try await account.signIn(email, password) } }
                }.buttonStyle(PrimaryButtonStyle()).disabled(busy || email.isEmpty || password.isEmpty)
                if !signUp { Button("Forgot password?") { run { try await account.resetPassword(email); info = "Check \(email) for a reset link." } }.font(.subheadline).foregroundStyle(Wp.accentText) }
                HStack { Rectangle().fill(Wp.line).frame(height: 1); Text("or").font(.caption).foregroundStyle(Wp.text3); Rectangle().fill(Wp.line).frame(height: 1) }
                Button { run { try await account.signInWithGoogle() } } label: { Label("Continue with Google", systemImage: "g.circle") }.buttonStyle(SecondaryButtonStyle()).disabled(busy)
                Button { run { microsoft = try await account.microsoftStart() } } label: { Label("Continue with Microsoft", systemImage: "square.grid.2x2") }.buttonStyle(SecondaryButtonStyle()).disabled(busy)
                Button(signUp ? "Have an account? Sign in" : "New here? Create an account") { signUp.toggle(); error = nil }.font(.subheadline).foregroundStyle(Wp.accentText).frame(maxWidth: .infinity)
            }.padding(20)
        }
        .sheet(isPresented: Binding(get: { microsoft != nil }, set: { if !$0 { microsoft = nil } })) {
            if let ms = microsoft {
                MicrosoftSheet(start: ms.0) { back in microsoft = nil; run { try await account.microsoftFinish(back, ms.1) } }
            }
        }
    }
    private func field(_ t: String, _ b: Binding<String>) -> some View { TextField(t, text: b).padding(14).glass(14) }
    private func run(_ work: @escaping () async throws -> Void) {
        busy = true; error = nil
        Task { do { try await work() } catch { self.error = error.localizedDescription }; busy = false }
    }
}

/// Microsoft's own sign-in page; when it hands back to WeatherPower's Firebase handler, we take the result and close.
private struct MicrosoftSheet: UIViewRepresentable {
    let start: URL
    let done: (URL) -> Void
    func makeCoordinator() -> C { C(done) }
    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: { let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent(); return c }())
        w.navigationDelegate = context.coordinator
        w.load(URLRequest(url: start))
        return w
    }
    func updateUIView(_ v: WKWebView, context: Context) {}
    final class C: NSObject, WKNavigationDelegate {
        let done: (URL) -> Void
        init(_ d: @escaping (URL) -> Void) { done = d }
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let u = a.request.url, u.absoluteString.hasPrefix(Account.authHandler) { await MainActor.run { done(u) }; return .cancel }
            return .allow
        }
    }
}

private struct VerifyView: View {
    @EnvironmentObject var account: Account
    let email: String
    @State private var note: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "envelope.badge").font(.system(size: 40)).foregroundStyle(Wp.accent)
            Text("Check your email").font(.title2.weight(.semibold))
            Text("We sent a link to \(email). Open it to verify your account, then come back here.").foregroundStyle(Wp.text2)
            if let n = note { Text(n).font(.subheadline).foregroundStyle(Wp.accentText) }
            Button("I've verified it") { Task { do { if !(try await account.checkVerification()) { note = "Not verified yet. Open the link in the email first." } } catch { note = error.localizedDescription } } }.buttonStyle(PrimaryButtonStyle())
            Button("Send the email again") { Task { do { try await account.resendVerification(); note = "Sent again." } catch { note = error.localizedDescription } } }.buttonStyle(SecondaryButtonStyle())
            Button("Use a different account") { account.cancelVerification() }.font(.subheadline).foregroundStyle(Wp.text2).frame(maxWidth: .infinity)
            Spacer()
        }
        .padding(20)
        .task { while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000_000); _ = try? await account.checkVerification() } }
    }
}

private struct ProfileView: View {
    @EnvironmentObject var account: Account
    let session: Account.Session
    @State private var photo: PhotosPickerItem?
    @State private var note: String?
    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    AvatarView(value: account.avatar, name: session.name, size: 64)
                    VStack(alignment: .leading) { Text(session.name).font(.title3.weight(.semibold)); Text(session.email).font(.subheadline).foregroundStyle(Wp.text2) }
                }.padding(.vertical, 6)
            }
            Section("Profile picture") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Account.icons, id: \.self) { e in
                            Button { save("emoji:\(e)") } label: { Text(e).font(.system(size: 26)).frame(width: 46, height: 46).background(account.avatar == "emoji:\(e)" ? Wp.accentContainer : Wp.surface2, in: Circle()) }.buttonStyle(.plain)
                        }
                    }.padding(.vertical, 4)
                }
                PhotosPicker(selection: $photo, matching: .images) { Label("Choose a photo", systemImage: "photo") }
                if !account.avatar.isEmpty { Button("Remove picture", role: .destructive) { save("") } }
                if let n = note { Text(n).font(.caption).foregroundStyle(Wp.text2) }
            }
            Section { Button("Sign out", role: .destructive) { account.signOut() } }
        }
        .scrollContentBackground(.hidden)
        .onChange(of: photo) { _, p in
            guard let p else { return }
            Task {
                guard let d = try? await p.loadTransferable(type: Data.self), let img = UIImage(data: d) else { note = "Couldn't open that photo."; return }
                do { save(try Avatar.fromPhoto(img)) } catch { note = error.localizedDescription }
            }
        }
    }
    private func save(_ v: String) { Task { do { try await account.saveAvatar(v); note = "Saved. It shows on your posts and profile." } catch { note = error.localizedDescription } } }
}
