import CalDAVSync
import SwiftUI

/// サーバーがパスワードを拒んだときの入れ直し。
struct PasswordView: View {
	let account: Account
	@Environment(\.dismiss) private var dismiss
	@State private var password = ""
	@State private var isChecking = false
	@State private var failure: AccountSetupError?

	var body: some View {
		NavigationStack {
			Form {
				Section {
					SecureField("パスワード", text: $password).textContentType(.password).onSubmit(save)
				} header: {
					Text(account.settings.address.userName)
				} footer: {
					if let failure { Text(failure.message).foregroundStyle(.red) } else { Text("まだ送っていない変更は、端末に残っています。") }
				}
			}
			.navigationTitle("パスワードを入れ直す")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) { Button("キャンセル", role: .cancel) { dismiss() } }
				ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(password.isEmpty || isChecking) }
			}
		}
		.presentationDetents([.medium])
	}

	private func save() {
		guard !isChecking, !password.isEmpty else { return }
		isChecking = true
		Task {
			do throws(AccountSetupError) {
				try await account.changePassword(password)
				dismiss()
			} catch { failure = error }
			isChecking = false
		}
	}
}
