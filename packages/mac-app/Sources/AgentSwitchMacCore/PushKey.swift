import Foundation

/// The Apple push key this Mac's service signs its pushes with (the iPhone's Live Activity, user #1416 #1421). The
/// service keeps it in its vault; the app only hands it over: the `.p8` file is read when Import is pressed, sent to
/// `POST /push/key`, and not kept. `GET /push/key` never answers with the key itself.
public struct PushKeyState: Decodable, Equatable, Sendable {
    public var imported: Bool
    public var keyId: String?
    public var teamId: String?
    public var importedAt: Date?

    public init(imported: Bool, keyId: String? = nil, teamId: String? = nil, importedAt: Date? = nil) {
        self.imported = imported
        self.keyId = keyId
        self.teamId = teamId
        self.importedAt = importedAt
    }

    enum CodingKeys: String, CodingKey { case imported, keyId, teamId, importedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        imported = try c.decode(Bool.self, forKey: .imported)
        keyId = try c.decodeIfPresent(String.self, forKey: .keyId)
        teamId = try c.decodeIfPresent(String.self, forKey: .teamId)
        // Milliseconds, as the other routes give times (`openedAt`); one that is not a number is left out rather than
        // failing the rest.
        importedAt = (try? c.decodeIfPresent(Double.self, forKey: .importedAt)).flatMap { $0 }.map { Date(timeIntervalSince1970: $0 / 1000) }
    }
}

/// What `POST /push/key` takes: the IDs as Apple shows them, and the `.p8`'s text.
public struct PushKeyImport: Encodable, Sendable {
    public var keyId: String
    public var teamId: String
    public var key: String

    public init(keyId: String, teamId: String, key: String) {
        self.keyId = keyId
        self.teamId = teamId
        self.key = key
    }
}

/// The form's checks and the file's reading, before anything is sent.
public enum PushKeyForm {
    /// Apple's Key IDs and Team IDs are ten letters and digits.
    public static func normalized(_ id: String) -> String { id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }

    public static func isID(_ id: String) -> Bool {
        let n = normalized(id)
        return n.count == 10 && n.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    /// The Key ID in the name Apple downloads the key as (`AuthKey_ABC123DEFG.p8`); nil for any other name.
    public static func keyID(fromFileName name: String) -> String? {
        let prefix = "AuthKey_", suffix = ".p8"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let id = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        return isID(id) && id == id.uppercased() ? id : nil
    }

    /// Why Import can not be pressed yet; nil when it can.
    public static func problem(keyId: String, teamId: String, file: URL?) -> String? {
        if file == nil { return "请选择 .p8 密钥文件。" }
        if !isID(keyId) { return "Key ID 应是 10 位大写字母或数字（文件名 AuthKey_ 后面那段）。" }
        if !isID(teamId) { return "Team ID 应是 10 位大写字母或数字（开发者网站 Membership 里能看到）。" }
        return nil
    }

    /// A `.p8` is a few hundred bytes; anything far larger is not one.
    static let largest = 16 * 1024

    /// The file's text, read now: a regular file, small, UTF-8, holding a private key in PEM. The service checks the
    /// key itself by signing with it.
    public static func read(_ url: URL) throws -> String {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw PushKeyError("无法读取所选文件。") }
        guard st.st_mode & S_IFMT == S_IFREG else { throw PushKeyError("所选的不是普通文件。") }
        guard st.st_size <= largest else { throw PushKeyError("所选文件过大，不是 .p8 密钥。") }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw PushKeyError("无法读取所选文件。") }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: largest + 1) ?? Data(), data.count <= largest else {
            throw PushKeyError("所选文件过大，不是 .p8 密钥。")
        }
        guard let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN PRIVATE KEY-----"),
              text.contains("-----END PRIVATE KEY-----") else {
            throw PushKeyError("所选文件不是 .p8 密钥。")
        }
        return text
    }
}

public struct PushKeyError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public extension DaemonClient {
    /// `GET /push/key`: whether a key is imported, and its IDs.
    func pushKey() async throws -> PushKeyState {
        try decode(PushKeyState.self, try await call("GET", "/push/key"))
    }

    /// `POST /push/key` (this Mac's own service only): the service signs once with it before keeping it; a 400 says why not.
    func importPushKey(_ key: PushKeyImport) async throws {
        _ = try await call("POST", "/push/key", body: try JSONEncoder().encode(key), timeout: 30)
    }

    /// `DELETE /push/key`.
    func removePushKey() async throws {
        _ = try await call("DELETE", "/push/key")
    }
}
