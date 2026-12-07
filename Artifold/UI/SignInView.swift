import AuthenticationServices
import SwiftUI

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(.logo)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("Artifold")
                .font(.system(size: 40, weight: .semibold, design: .serif))
                .foregroundStyle(.ink)
            Text("Pages your team publishes from Claude, in your pocket.")
                .font(.callout)
                .foregroundStyle(.muted)
                .multilineTextAlignment(.center)
            if let error = error ?? model.startError {
                Text(error).font(.footnote).foregroundStyle(.clay).multilineTextAlignment(.center)
            }
            Spacer()
            Button(action: signIn) {
                HStack {
                    if busy { ProgressView().tint(.white) }
                    Text("Sign in with Google").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .tint(.clay)
            .disabled(busy)
            Text("Only members your admin has added can sign in.")
                .font(.footnote)
                .foregroundStyle(.muted)
        }
        .padding(28)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paper)
    }

    private func signIn() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            let verifier = PKCE.makeVerifier()
            do {
                let code: String
                if model.isMock {
                    code = "mock-code"
                } else {
                    let start = PKCE.startURL(base: model.api.baseURL, challenge: PKCE.challenge(for: verifier))
                    let callback = try await webAuth.authenticate(using: start, callbackURLScheme: "artifold",
                                                                  preferredBrowserSession: .shared)
                    guard let c = PKCE.code(from: callback) else { throw APIError.server(status: 0, message: "Sign-in was not completed.") }
                    code = c
                }
                try await model.signIn(code: code, verifier: verifier)
            } catch ASWebAuthenticationSessionError.canceledLogin {
                // The user closed the browser: nothing to report.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
