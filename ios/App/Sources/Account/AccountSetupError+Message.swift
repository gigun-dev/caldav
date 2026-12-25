import CalDAVSync

extension AccountSetupError {
	var message: String {
		switch self {
		case .invalidServer: "サーバーの名前を確かめてください。https でつながるサーバーだけを使えます。"
		case .invalidUserName: "名前を確かめてください。「:」は使えません。"
		case .wrongCredentials: "名前かパスワードが違います。"
		case .redirectedElsewhere(let host): "サーバーが別の場所(\(host))を案内しました。信頼できる相手なら、サーバーの欄にその名前を入れてください。パスワードは送っていません。"
		case .notCalDAV: "このサーバーでは、リストの置き場所が見つかりませんでした。"
		case .unavailable: "サーバーにつながりません。時間を置いて、もう一度試してください。"
		}
	}
}
