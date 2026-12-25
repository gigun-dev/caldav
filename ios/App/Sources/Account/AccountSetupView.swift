import CalDAVSync
import SwiftUI

struct AccountSetupView: View {
	@Environment(Session.self) private var session
	@State private var server = ""
	@State private var userName = ""
	@State private var password = ""
	@State private var isConnecting = false
	@State private var failure: AccountSetupError?

	var body: some View {
		NavigationStack {
			Form {
				Section {
					LabeledContent("サーバー") {
						TextField("サーバー", text: $server, prompt: Text(verbatim: "caldav.example.com")).textContentType(.URL).keyboardType(.URL)
					}
					LabeledContent("名前") { TextField("名前", text: $userName, prompt: Text("必須")).textContentType(.username) }
					LabeledContent("パスワード") { SecureField("パスワード", text: $password, prompt: Text("必須")).textContentType(.password) }
				} footer: {
					if let failure { Text(failure.message).foregroundStyle(.red) }
				}
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
				Section {
					Button(action: connect) {
						if isConnecting { ProgressView().frame(maxWidth: .infinity) } else { Text("接続").frame(maxWidth: .infinity) }
					}
					.disabled(isConnecting || server.isEmpty || userName.isEmpty || password.isEmpty)
				}
			}
			.navigationTitle("アカウントを追加")
			.onSubmit(connect)
		}
	}

	private func connect() {
		guard !isConnecting else { return }
		isConnecting = true
		failure = nil
		Task {
			do throws(AccountSetupError) { try await session.signIn(server: server, userName: userName, password: password) } catch { failure = error }
			isConnecting = false
		}
	}
}
