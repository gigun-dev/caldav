import Foundation
import SQLite3

public struct DatabaseError: Error, CustomStringConvertible {
	public let code: Int32
	public let description: String
}

/// SQLite の薄い包み。要るのは「複数の書き込みを 1 つのトランザクションにする」ことだけなので、
/// 外部のライブラリは入れない。SwiftData は、保存の境目を呼び出し側で決めにくいので使わない。
final class Database {
	enum Value {
		case text(String?)
		case int(Int)
	}

	struct Row {
		fileprivate let statement: OpaquePointer
		func text(_ column: Int32) -> String? {
			guard let bytes = sqlite3_column_blob(statement, column) else {
				// 空文字列でも blob は NULL になるので、型で見分ける。
				return sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : ""
			}
			let count = Int(sqlite3_column_bytes(statement, column))
			return String(decoding: UnsafeRawBufferPointer(start: bytes, count: count), as: UTF8.self)
		}
		func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
	}

	private let handle: OpaquePointer

	init(path: String) throws {
		var handle: OpaquePointer?
		let code = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
		guard code == SQLITE_OK, let handle else {
			let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
			sqlite3_close_v2(handle)
			throw DatabaseError(code: code, description: message)
		}
		self.handle = handle
		sqlite3_busy_timeout(handle, 5000)
	}

	deinit { sqlite3_close_v2(handle) }

	func execute(_ sql: String) throws {
		try check(sqlite3_exec(handle, sql, nil, nil, nil))
	}

	func run(_ sql: String, _ values: [Value] = []) throws {
		_ = try query(sql, values) { _ in }
	}

	func query<T>(_ sql: String, _ values: [Value] = [], _ read: (Row) throws -> T) throws -> [T] {
		var statement: OpaquePointer?
		try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
		guard let statement else { throw DatabaseError(code: SQLITE_ERROR, description: "empty statement") }
		defer { sqlite3_finalize(statement) }
		// SQLITE_TRANSIENT: 束ねた値を SQLite 側に複製させる。Swift の文字列の寿命に頼らない。
		let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
		for (i, value) in values.enumerated() {
			let index = Int32(i + 1)
			switch value {
			case .text(nil): try check(sqlite3_bind_null(statement, index))
			case .text(let text?):
				let count = Int32(text.utf8.count)
				try check(sqlite3_bind_text(statement, index, text, count, transient))
			case .int(let n): try check(sqlite3_bind_int64(statement, index, Int64(n)))
			}
		}
		var rows: [T] = []
		while true {
			let code = sqlite3_step(statement)
			if code == SQLITE_DONE { return rows }
			guard code == SQLITE_ROW else { throw error(code) }
			rows.append(try read(Row(statement: statement)))
		}
	}

	func transaction<T>(_ body: () throws -> T) throws -> T {
		try execute("BEGIN IMMEDIATE")
		do {
			let result = try body()
			try execute("COMMIT")
			return result
		} catch {
			try? execute("ROLLBACK")
			throw error
		}
	}

	private func check(_ code: Int32) throws {
		guard code == SQLITE_OK else { throw error(code) }
	}

	private func error(_ code: Int32) -> DatabaseError {
		DatabaseError(code: code, description: String(cString: sqlite3_errmsg(handle)))
	}
}
