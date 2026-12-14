import Foundation

// The Files column's routes (docs/files-v0.md §7.1), on whichever node the client is on: this Mac's own service, or
// another node's through it (`onNode`), where that node's switch and the scope it gives this Mac apply.

extension DaemonClient {
    static func query(_ path: String) -> String {
        path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~/"))) ?? path
    }

    /// `GET /files`: one folder's level; nil `path` for where this viewer starts (home, or its scope's first folder).
    /// Unchanged since `version`: nil (a 304).
    public func fileLevel(path: String?, hidden: Bool, version: String? = nil) async throws -> Versioned<FileLevel>? {
        var route = "/files?hidden=\(hidden ? 1 : 0)"
        if let path { route += "&path=\(Self.query(path))" }
        guard let answer = try await callUnlessUnchanged(route, version: version) else { return nil }
        return Versioned(value: try decode(FileLevel.self, answer.value), version: answer.version)
    }

    /// `GET /files/stat`: one entry's details.
    public func fileDetails(path: String) async throws -> FileDetails {
        try decode(FileDetails.self, try await call("GET", "/files/stat?path=\(Self.query(path))"))
    }

    /// `GET /files/preview`: the start of a text file.
    public func fileTextPreview(path: String) async throws -> FileTextPreview {
        try decode(FileTextPreview.self, try await call("GET", "/files/preview?path=\(Self.query(path))"))
    }

    /// `GET /files/content` for its first `limit` bytes (`Range`), kept in memory: a Markdown file of another node
    /// (user #1764; review #1800: not as large as the folder's list said it was). `size`: the whole file's, as the
    /// service says (`Content-Range`; a service that sends it whole: its length). No more than `limit` is read.
    public func fileStart(path: String, limit: Int) async throws -> (data: Data, size: Int64?) {
        try await start(of: "/files/content?path=\(Self.query(path))", limit: limit)
    }

    /// The first `limit` bytes of what `route` gives, asked with `Range` and read no further; the whole size as said.
    /// An empty file a service answers with 416 and `bytes */0` (before lead d93789af) is an empty file (review #1873).
    func start(of route: String, limit: Int) async throws -> (data: Data, size: Int64?) {
        var request = request("GET", route)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("bytes=0-\(max(limit, 1) - 1)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 60
        let streamer = (transport as? DispatchStreamingTransport) ?? URLSessionChunkTransport.shared
        let (response, body): (HTTPURLResponse, AsyncThrowingStream<Data, Error>)
        do { (response, body) = try await streamer.stream(request) } catch let error as DaemonError { throw error } catch {
            throw DaemonError.unreachable(error.localizedDescription)
        }
        var data = Data()
        if response.statusCode == 416, response.value(forHTTPHeaderField: "Content-Range") == "bytes */0" { return (Data(), 0) }
        guard (200..<300).contains(response.statusCode) else {
            for try await chunk in body where data.count < 64 * 1024 { data.append(chunk) }
            if response.statusCode == 404, DaemonClient.jsonError(data) == nil { throw DaemonError.notSupported("GET \(route)") }
            throw DaemonError.http(status: response.statusCode, message: DaemonClient.errorMessage(data))
        }
        for try await chunk in body {
            data.append(chunk)
            if data.count >= limit { break }
        }
        return (data.prefix(limit), Self.wholeSize(response))
    }

    /// The whole file's size an answer to a `Range` says: `Content-Range: bytes 0-9/1200000`, else its length.
    static func wholeSize(_ response: HTTPURLResponse) -> Int64? {
        if let range = response.value(forHTTPHeaderField: "Content-Range"), let total = range.split(separator: "/").last.flatMap({ Int64($0) }) { return total }
        return response.expectedContentLength >= 0 ? response.expectedContentLength : nil
    }

    /// `GET /files/thumbnail`: a picture's small copy (JPEG on a Mac).
    public func fileThumbnail(path: String) async throws -> Data {
        try await call("GET", "/files/thumbnail?path=\(Self.query(path))", accept: "image/*")
    }

    /// `GET /files/content`: the file's bytes, written to `destination` (for Quick Look of a file that is not on this
    /// Mac, and `Download`). Another node gives a phone 200 MB at most, a paired Mac the whole file.
    @discardableResult
    public func downloadFile(path: String, to destination: URL) async throws -> URL {
        let data = try await call("GET", "/files/content?path=\(Self.query(path))", accept: "*/*", timeout: 120)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    /// `Download` (files-v0 §13, user #1015): the file's bytes into `folder` as `name` — the next free number when that
    /// is taken, the name claimed for this download alone once the service answers (`FilesDownloads.claim`, review
    /// #1066) — written as they come, not held whole (a paired Mac gets the whole file). `progress` is told the file
    /// and the bytes so far, and the length the service says (nil when it does not). What it wrote is removed when it
    /// does not all come; nothing is made when the service refuses.
    @discardableResult
    public func downloadFile(path: String, into folder: URL, name: String, progress: @escaping @Sendable (URL, Int64, Int64?) -> Void) async throws -> URL {
        var request = request("GET", "/files/content?path=\(Self.query(path))")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 120
        let streamer = (transport as? DispatchStreamingTransport) ?? URLSessionChunkTransport.shared
        let (response, body): (HTTPURLResponse, AsyncThrowingStream<Data, Error>)
        do { (response, body) = try await streamer.stream(request) } catch let error as DaemonError { throw error } catch {
            throw DaemonError.unreachable(error.localizedDescription)
        }
        guard (200..<300).contains(response.statusCode) else {
            var said = Data()
            for try await chunk in body where said.count < 64 * 1024 { said.append(chunk) }
            throw DaemonError.http(status: response.statusCode, message: DaemonClient.errorMessage(said))
        }
        let total: Int64? = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
        let file = try FilesDownloads.claim(in: folder, name: name)
        var written: Int64 = 0
        do {
            progress(file.url, 0, total)
            for try await chunk in body {
                try file.handle.write(contentsOf: chunk)
                written += Int64(chunk.count)
                progress(file.url, written, total)
            }
            try file.handle.close()
            if let total, written != total { throw DaemonError.unreachable("连接中断（\(written) / \(total) 字节）") }
            // Another file put where it was writing (review #1082): that one is not the download, and is left alone.
            guard file.stillOurs else { throw FilesDownloads.Replaced(name: file.url.lastPathComponent) }
        } catch {
            file.discard()
            if error is DaemonError || error is CancellationError || error is FilesDownloads.Replaced { throw error }
            throw DaemonError.unreachable(error.localizedDescription)
        }
        return file.url
    }

    /// `PUT /devices/:id/files`: what of this Mac's files a paired device may read. Always this Mac's own service.
    public func setDeviceFiles(id: String, scope: FileScope) async throws -> FileScope {
        struct Answer: Decodable { let files: FileScope }
        let data = try await onNode(nil).call("PUT", "/devices/\(Self.segment(id))/files", body: try JSONEncoder().encode(scope))
        return try decode(Answer.self, data).files
    }

    /// `call` with another `Accept`: a picture or bytes, not JSON.
    func call(_ method: String, _ path: String, accept: String, timeout: TimeInterval? = nil) async throws -> Data {
        var request = request(method, path)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let timeout { request.timeoutInterval = timeout }
        let (data, response): (Data, HTTPURLResponse)
        do { (data, response) = try await transport.send(request) } catch let error as DaemonError { throw error } catch {
            throw DaemonError.unreachable(error.localizedDescription)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw DaemonError.http(status: response.statusCode, message: DaemonClient.errorMessage(data))
        }
        return data
    }
}
