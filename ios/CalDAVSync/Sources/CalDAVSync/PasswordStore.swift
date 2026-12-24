import Foundation
import Security

public struct KeychainError: Error, Equatable { public let status: OSStatus }

/// パスワードを Keychain に置く。保存先のファイルや UserDefaults には書かない。
public struct PasswordStore: Sendable {
	private let address: ServerAddress

	public init(address: ServerAddress) { self.address = address }

	private var query: [CFString: Any] {
		var query: [CFString: Any] = [
			kSecClass: kSecClassInternetPassword,
			kSecAttrServer: address.origin.host() ?? "",
			kSecAttrProtocol: address.origin.scheme == "http" ? kSecAttrProtocolHTTP : kSecAttrProtocolHTTPS,
			kSecAttrAccount: address.userName,
			// macOS でも iOS と同じ種類の Keychain を使う。
			kSecUseDataProtectionKeychain: true,
		]
		if let port = address.origin.port { query[kSecAttrPort] = port }
		return query
	}

	public func save(_ password: String) throws {
		let values: [CFString: Any] = [
			kSecValueData: Data(password.utf8),
			// 画面ロック中の背景の同期でも読める。端末の外(バックアップの復元先や iCloud)には出さない。
			kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
		]
		// 消してから足すと、間で終了したときにパスワードが失われる。
		let updated = SecItemUpdate(query as CFDictionary, values as CFDictionary)
		if updated == errSecSuccess { return }
		guard updated == errSecItemNotFound else { throw KeychainError(status: updated) }
		let added = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
		guard added == errSecSuccess else { throw KeychainError(status: added) }
	}

	public func password() throws -> String? {
		var result: CFTypeRef?
		let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
		if status == errSecItemNotFound { return nil }
		guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
		return String(decoding: data, as: UTF8.self)
	}

	public func delete() throws {
		let status = SecItemDelete(query as CFDictionary)
		guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
	}
}
