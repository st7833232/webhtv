import Foundation

/// W-338 (stage 0 of W-337): a `csp_*` site run by its original JAR inside the embedded JVM.
///
/// Core never links the JVM — it is an iOS-only static library, and this package builds and tests
/// on macOS. The app installs `JarSpiderSupport.transport` at launch when the build carries the
/// JVM; until then, and while the user's switch is off, no site is routed here.
public enum JarSpiderSupport {
    /// `webhtv.jarhost.Host.request(json) -> json`, run on the app's JVM worker thread.
    public typealias Transport = @Sendable (String) async -> String

    nonisolated(unsafe) public static var transport: Transport?

    /// The settings switch. Off by default: nothing changes until the user turns it on.
    public static let enabledKey = "webhtv.jarRuntime.enabled"

    /// SHA-256 of the JAR bytes allowed to run (W-337 §7.1, kept by the Manager's decision #9642).
    /// Stage 0: only our own sample (`ios/JarRuntime/sample`).
    public static let allowedJarSHA256: Set<String> = [
        "d04061c649ec911f79aac892e1d7002fb4d7b64a5fac2eb5b7e1bfe3dd43ee12", // ios/JarRuntime/sample/w338-sample.jar
    ]

    /// 16 MiB: the largest JAR in the user's configuration is 6.2 MB (`xiaosa-0807.jar`).
    public static let maximumJarBytes = 16 * 1024 * 1024

    public static func isAvailable(defaults: UserDefaults = .standard) -> Bool {
        transport != nil && defaults.bool(forKey: enabledKey)
    }

    /// Last verdict per JAR URL, so a JAR found not to be allowed stops being listed. A JAR never
    /// checked is listed once and checked when opened; listing is not the gate, `fetchJar` is.
    static let verdictKey = "webhtv.jarRuntime.verdicts"

    static func mayList(_ site: Site, source: ConfigSource, defaults: UserDefaults) -> Bool {
        guard source.baseURL != nil, !site.jar.isEmpty, let url = source.resourceURL(for: site.jar) else { return false }
        guard let sha = (defaults.dictionary(forKey: verdictKey) as? [String: String])?[url.absoluteString] else { return true }
        return allowedJarSHA256.contains(sha)
    }

    private static func remember(_ sha: String, for url: URL, defaults: UserDefaults) {
        var table = defaults.dictionary(forKey: verdictKey) ?? [:]
        table[url.absoluteString] = sha
        defaults.set(table, forKey: verdictKey)
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case noRemoteConfiguration
        case rejected(reference: String, reason: String)
        case notAllowed(sha256: String)
        case host(String)

        public var errorDescription: String? {
            switch self {
            case .noRemoteConfiguration: "A JAR source needs a remote configuration"
            case .rejected(let reference, let reason): "Refused to load \(reference): \(reason)"
            case .notAllowed(let sha): "JAR \(sha.prefix(12))… is not on the allow list"
            case .host(let message): "JAR spider error: \(message)"
            }
        }
    }

    /// Fetches the site's JAR (same origin, HTTPS, size cap), checks the bytes against the allow
    /// list, and stores them by digest for the JVM to open. Hashes this download — never a
    /// remembered value — because this is the gate that lets code run.
    static func fetchJar(for site: Site, source: ConfigSource, cache: URL, session: URLSession,
                         defaults: UserDefaults) async throws -> (URL, String) {
        guard let origin = source.baseURL else { throw Failure.noRemoteConfiguration }
        guard !site.jar.isEmpty, let resolved = source.resourceURL(for: site.jar) else {
            throw Failure.rejected(reference: site.jar, reason: "the path does not resolve against the configuration")
        }
        let data: Data
        do {
            let url = try DrpyEngine.checked(resolved, origin: origin)
            data = try await DrpyEngine.download(url, limit: maximumJarBytes, session: session)
        } catch {
            throw Failure.rejected(reference: site.jar, reason: String(describing: error))
        }
        let sha = DrpyEngine.digest(data)
        remember(sha, for: resolved, defaults: defaults)
        guard allowedJarSHA256.contains(sha) else { throw Failure.notAllowed(sha256: sha) }
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        // Stored under its digest and read-only, and re-hashed if already there: the converter
        // caches classes by this SHA, so the file behind a name must never change (W-339 review ①).
        let file = cache.appendingPathComponent(sha + ".jar")
        let stored = try? Data(contentsOf: file)
        if stored.map(DrpyEngine.digest) != sha {
            try? FileManager.default.removeItem(at: file)
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        }
        return (file, sha)
    }

    /// One HTTP exchange asked for by Java's OkHttp shell, answered by the same `HTTPHost` the
    /// JavaScript spiders use, with this site's own cookie jar.
    public static func http(_ json: String, session: URLSession = .webHTV) -> String {
        guard let data = json.data(using: .utf8),
              let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let url = request["url"] as? String else {
            return #"{"status":0,"error":"bad request"}"#
        }
        var options = request
        options["responseType"] = "base64"
        let key = request["key"] as? String ?? ""
        let result = HTTPHost.perform(url: url, options: options, cookies: jars.jar(for: key),
                                      trail: NetworkTrail(), session: session)
        let out = (try? JSONSerialization.data(withJSONObject: result)) ?? Data(#"{"status":0}"#.utf8)
        return String(decoding: out, as: UTF8.self)
    }

    private static let jars = CookieJars()

    private final class CookieJars: @unchecked Sendable {
        private let lock = NSLock()
        private var bySite: [String: CookieJar] = [:]

        func jar(for key: String) -> CookieJar {
            lock.withLock {
                if let jar = bySite[key] { return jar }
                let jar = CookieJar()
                bySite[key] = jar
                return jar
            }
        }
    }
}

/// `SpiderRuntime` over the JVM host: every method becomes one `{"op":"call"}` request.
public final class JarSpiderRuntime: SpiderRuntime, @unchecked Sendable {
    private let transport: JarSpiderSupport.Transport
    private let siteKey: String
    private let jar: URL
    private let sha256: String
    private let className: String
    private let root: URL

    public init(transport: @escaping JarSpiderSupport.Transport, siteKey: String, jar: URL, sha256: String,
                className: String, root: URL) {
        self.transport = transport
        self.siteKey = siteKey
        self.jar = jar
        self.sha256 = sha256
        self.className = className
        self.root = root
    }

    private func send(_ request: [String: Any]) async throws -> Any {
        var request = request
        request["key"] = siteKey
        let body = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let reply = await transport(body)
        guard let object = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] else {
            throw JarSpiderSupport.Failure.host("unreadable reply")
        }
        if let error = object["error"] as? String { throw JarSpiderSupport.Failure.host(error) }
        return object["result"] ?? ""
    }

    private func call(_ method: String, _ args: [Any]) async throws -> Any {
        try await send(["op": "call", "method": method, "args": args])
    }

    public func initialize(extend: String) async throws {
        _ = try await send(["op": "load", "jar": jar.path, "sha256": sha256, "class": className,
                            "ext": extend, "root": root.appendingPathComponent(sha256).path])
    }

    public func homeContent(filter: Bool) async throws -> String { try await call("homeContent", [filter]) as? String ?? "" }

    public func homeVideoContent() async throws -> String { try await call("homeVideoContent", []) as? String ?? "" }

    public func categoryContent(tid: String, page: String, filter: Bool, extend: [String: String]) async throws -> String {
        try await call("categoryContent", [tid, page, filter, extend]) as? String ?? ""
    }

    public func detailContent(ids: [String]) async throws -> String { try await call("detailContent", [ids]) as? String ?? "" }

    public func searchContent(key: String, quick: Bool, page: String) async throws -> String {
        try await call("searchContent", [key, quick, page]) as? String ?? ""
    }

    public func playerContent(flag: String, id: String, vipFlags: [String]) async throws -> String {
        try await call("playerContent", [flag, id, vipFlags]) as? String ?? ""
    }

    public func liveContent(url: String) async throws -> String { try await call("liveContent", [url]) as? String ?? "" }

    public func isVideoFormat(url: String) async throws -> Bool { try await call("isVideoFormat", [url]) as? Bool ?? false }

    public func manualVideoCheck() async throws -> Bool { try await call("manualVideoCheck", []) as? Bool ?? false }

    // shortcut: proxy() is not bridged in stage 0 (the sample has none); stage 1 adds it with XBPQ.
    public func proxy(params: [String: String]) async throws -> SpiderProxyResponse? { nil }

    public func action(_ action: String) async throws -> String { try await call("action", [action]) as? String ?? "" }

    public func destroy() async { _ = try? await send(["op": "destroy"]) }
}
