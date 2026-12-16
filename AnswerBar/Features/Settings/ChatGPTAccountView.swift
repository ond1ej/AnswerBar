import SwiftUI

/// Sign in with ChatGPT: status, sign-in, cancel and sign-out.
struct ChatGPTAccountView: View {
    @Environment(ChatGPTAuthService.self) private var auth

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            statusRow
            if let error = auth.lastError {
                Label(error, systemImage: "xmark.octagon")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                switch auth.status {
                case .signingIn:
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser…").foregroundStyle(.secondary)
                    Button("Cancel") { auth.cancelSignIn() }
                case .signedIn:
                    Button("Sign Out") { Task { await auth.signOut() } }
                default:
                    Button("Sign in with ChatGPT") { auth.signIn() }
                        .buttonStyle(.borderedProminent)
                }
            }
            Text("Your browser opens OpenAI's sign-in page. AnswerBar never sees your password. Requests use your ChatGPT plan allowance (for example, Plus has a 5-hour limit shared across apps) and AnswerBar never switches to paid API billing on its own.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let url = URL(string: "https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites") {
                Link("About using your ChatGPT plan in other apps", destination: url).font(.caption)
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch auth.status {
        case .signedOut:
            Label("Not signed in", systemImage: "person.crop.circle.badge.questionmark")
                .foregroundStyle(.secondary)
        case .signingIn:
            Label("Signing in…", systemImage: "person.crop.circle")
        case .signedIn(let email, let planAccess):
            Label("Signed in\(email.map { " as \($0)" } ?? "")", systemImage: "person.crop.circle.badge.checkmark")
                .foregroundStyle(.green)
            if !planAccess {
                Label("ChatGPT did not grant plan usage to AnswerBar. Check that your plan is eligible (Plus, Pro, Go or an allowed Business workspace) and sign in again.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
        case .reauthenticationRequired(let message):
            Label(message, systemImage: "exclamationmark.arrow.circlepath").foregroundStyle(.orange)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon").foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }
}
