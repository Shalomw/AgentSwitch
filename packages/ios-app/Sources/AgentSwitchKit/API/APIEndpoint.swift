import Foundation

/// How an address was learned, in the order endpoint selection prefers them.
public enum EndpointKind: String, Codable, Sendable, CaseIterable {
    case bonjour, lan, tailnet

    public var title: String {
        switch self {
        case .bonjour: return "LAN (Bonjour)"
        case .lan: return "LAN"
        case .tailnet: return "Tailscale"
        }
    }

    /// The line without how it was found: "局域网" or "Tailscale" (the connection state, "已连接（局域网）").
    public var lineTitle: String {
        switch self {
        case .bonjour, .lan: return "LAN"
        case .tailnet: return "Tailscale"
        }
    }
}

/// One way to reach the Mac's remote listener.
public struct APIEndpoint: Codable, Sendable, Hashable {
    public let host: String
    public let port: Int
    public let kind: EndpointKind

    public init(host: String, port: Int, kind: EndpointKind) {
        self.host = host
        self.port = port
        self.kind = kind
    }

    public var authority: String { "\(HostAddress.urlHost(host)):\(port)" }
    public var baseURL: URL { URL(string: "https://\(authority)")! }

    /// `path` is already split into segments; each is percent-encoded so an id can never change the route.
    public func url(_ segments: [String], query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.percentEncodedHost = HostAddress.urlHost(host)
        comps.port = port
        comps.percentEncodedPath = "/" + segments.map(Self.encodeSegment).joined(separator: "/")
        if !query.isEmpty {
            comps.queryItems = query
            // A `+` is left as it is in a query, and read back as a space by the Mac (a path like `c++/notes`).
            comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return comps.url!
    }

    static func encodeSegment(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/;?#%")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

/// Supplies the endpoint to use and hears about failures, so a broken path is re-selected. ConnectionManager in the
/// app; a fixed endpoint in tests.
public protocol EndpointProviding: Sendable {
    func endpoint() async throws -> APIEndpoint
    /// The endpoint with the connection it is handed out for: what comes of the request is told with it (`EndpointLease`).
    func lease() async throws -> EndpointLease
    func reportFailure(_ endpoint: APIEndpoint) async
    /// A request made on `lease` got no answer: counted only while that connection is the one in use.
    func reportFailure(_ lease: EndpointLease) async
    /// An answer from `endpoint` that took `seconds` (a request of the ordinary kind; LinkHealth).
    func reportAnswer(_ endpoint: APIEndpoint, seconds: TimeInterval) async
    func reportAnswer(_ lease: EndpointLease, seconds: TimeInterval) async
    /// How long to wait for a request whose own limit is `base`, on the path as it fares now.
    func timeout(_ base: TimeInterval) async -> TimeInterval
}

/// An address as handed out for one connection to it. A request on its way when the network went and came back to
/// the same address is of the connection before: its answer is not this one's first, nor its failure this one's
/// (review #2558).
public struct EndpointLease: Sendable, Hashable {
    public let endpoint: APIEndpoint
    public let connection: Int

    public init(endpoint: APIEndpoint, connection: Int) {
        self.endpoint = endpoint
        self.connection = connection
    }
}

extension EndpointProviding {
    public func lease() async throws -> EndpointLease { EndpointLease(endpoint: try await endpoint(), connection: 0) }
    public func reportFailure(_ lease: EndpointLease) async { await reportFailure(lease.endpoint) }
    public func reportAnswer(_ endpoint: APIEndpoint, seconds: TimeInterval) async {}
    public func reportAnswer(_ lease: EndpointLease, seconds: TimeInterval) async { await reportAnswer(lease.endpoint, seconds: seconds) }
    public func timeout(_ base: TimeInterval) async -> TimeInterval { base }
}

/// Always the same endpoint (pairing, tests).
public struct FixedEndpoint: EndpointProviding {
    public let value: APIEndpoint

    public init(_ value: APIEndpoint) { self.value = value }

    public func endpoint() async throws -> APIEndpoint { value }
    public func reportFailure(_ endpoint: APIEndpoint) async {}
}
