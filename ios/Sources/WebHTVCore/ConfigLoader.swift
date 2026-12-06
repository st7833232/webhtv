import Foundation

public extension URLSession {
    /// Shared session for every WebHTV API call. The default 60 s inactivity timeout left an
    /// unreachable source hanging the screen, and a type-4 home issues two sequential requests.
    static let webHTV: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 10
        // IOS-POC-10L: no HTTP cache on this session, and that is measured rather than assumed.
        //
        // The user asked whether pull to refresh actually runs, because it returned instantly and
        // nothing changed. It ran — but `URLSessionConfiguration.default` carries a `URLCache`,
        // and the simulator's cache held **67 listing requests**, `api/crumb/list?…&page=1` among
        // them. The refresh was being answered from disk.
        //
        // Every request on this session is live content or code: CMS listings, a spider's own
        // HTTP, the configuration JSON, drpy's engine and the compatibility pack. Caching any of
        // them buys a little bandwidth and costs correctness — and for the hash-pinned downloads
        // it is worse than that, because a stale cached copy fails the pin and refuses the site
        // outright. AVPlayer does not use this session, so video is unaffected.
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Not storing either. Keeping a cache that is never read is just disk.
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
}

/// Fresh requests for mutable configuration and script resources only. Keep the original
/// source URL as its identity and relative-path base. Never change signed/custom queries.
enum RemoteResourceRefresh {
    static func request(for url: URL, nonce: String = UUID().uuidString) -> URLRequest {
        var target = url
        if url.host?.lowercased() == "raw.githubusercontent.com",
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
           (parts.queryItems ?? []).allSatisfy({ $0.name == "v" || $0.name == "_webhtv_refresh" }) {
            var query = (parts.queryItems ?? []).filter { $0.name != "_webhtv_refresh" }
            query.append(URLQueryItem(name: "_webhtv_refresh", value: nonce))
            parts.queryItems = query
            target = parts.url ?? url
        }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        return request
    }
}

public enum ConfigLoaderError: Error, Equatable, LocalizedError {
    case invalidHTTPStatus(Int)
    case noSupportedSites
    /// W-311: a multi-depot list with no usable address (FongMi: "Depot urls is empty").
    case emptyDepot
    /// W-311: a depot that leads back to itself, or more than three depots deep.
    case depotLoop
    /// W-311: a depot imported from a file whose entries are all relative, so none can be fetched.
    case importedDepotNeedsAddress

    public var errorDescription: String? {
        switch self {
        case .invalidHTTPStatus(let code): "設定來源回應 HTTP \(code)。"
        case .noSupportedSites: "此設定沒有 iOS 可用的來源（CMS 或已支援的爬蟲）。"
        case .emptyDepot: "多倉清單是空的（Depot urls is empty）。"
        case .depotLoop: "多倉設定巢狀過深或互相引用。"
        case .importedDepotNeedsAddress: "匯入的多倉檔案沒有完整網址，請改用「使用網址」加入多倉網址。"
        }
    }
}

public enum ConfigLoader {
    public static func decode(_ data: Data) throws -> WebHTVConfig {
        let decoder = JSONDecoder()
        // QIST-JSONC: shared configs such as qist XYQ.json carry `//` comments. JSON5 is a superset
        // of JSON, so standard configs decode exactly as before and invalid data is still rejected.
        decoder.allowsJSON5 = true
        return try decoder.decode(WebHTVConfig.self, from: unwrapped(data))
    }

    /// W-228: FongMi's `Decoder.verify` — a configuration that is not already a JSON object may be
    /// wrapped as `<8 alphanumerics>**<base64>`, as `2423…` hex AES-CBC, or the first around the
    /// second. Anything else is returned untouched and left for the JSON decoder to judge.
    static func unwrapped(_ data: Data) -> Data {
        if (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) is [String: Any] { return data }
        guard var text = String(data: data, encoding: .utf8) else { return data }
        // `Decoder.extract`: everything after the first marker; a body that will not decode is kept as is.
        if text.contains("**"), let marker = text.range(of: "[A-Za-z0-9]{8}\\*\\*", options: .regularExpression),
           let decoded = Data(base64Encoded: String(text[marker.upperBound...]), options: .ignoreUnknownCharacters),
           let plain = String(data: decoded, encoding: .utf8) {
            text = plain
        }
        if text.hasPrefix("2423"), let plain = cbc(text.filter { !$0.isWhitespace }) { text = plain }
        return Data(text.utf8)
    }

    /// `Decoder.cbc`: the hex spells `$#key#$ … <13-character IV>`; key and IV are padded with `0` to 16,
    /// and the ciphertext runs from after the first `2324` to 26 hex digits (the IV) before the end.
    static func cbc(_ hex: String) -> String? {
        let spelled = String(decoding: Data(hex: hex), as: UTF8.self).lowercased()
        guard let open = spelled.range(of: "$#"), let close = spelled.range(of: "#$"), open.upperBound <= close.lowerBound,
              let body = hex.range(of: "2324"), hex.distance(from: body.upperBound, to: hex.endIndex) >= 26
        else { return nil }
        let pad = { (value: String) in value.count >= 16 ? value : value + String(repeating: "0", count: 16 - value.count) }
        let key = pad(String(spelled[open.upperBound..<close.lowerBound]))
        let iv = pad(String(spelled.suffix(13)))
        let cipher = String(hex[body.upperBound..<hex.index(hex.endIndex, offsetBy: -26)])
        let plain = CryptoHost.run(algorithm: "aes", encrypt: false, input: cipher, key: key, iv: iv,
                                   mode: "CBC", inputEncoding: "hex")
        return plain.isEmpty ? nil : plain
    }

    /// Decodes and requires at least one usable source, so a syntactically valid but useless payload
    /// can never replace a cached copy that still works.
    public static func validate(_ data: Data, resolvedBy resolver: CSPSourceResolver = CSPSourceResolver()) throws -> WebHTVConfig {
        let config = try decode(data)
        // QIST-TYPE3: a spider-only config (qist XYQ.json) is usable when the registry drives one of
        // its classes. Native CMS is checked first so a CMS config never loads the registry.
        // ponytail: source-less resolver, so drpy, Python and JAR-mapped spiders and relative type-4 sites (W-258;
        // they need the config's own address) do not count; a config with only those is still refused, as before.
        // Pass the caller's ConfigSource here if one of those ever has to stand alone.
        // IOS-POC-61 S3 (Manager #2112 ①): a site that only waits for the 爬蟲工具 counts too, so the App can
        // load the configuration and offer the download instead of refusing it.
        guard !config.nativeCMSSites.isEmpty || !config.spiderSites(resolvedBy: resolver).isEmpty
                || !config.sitesNeedingSpiderTool(resolvedBy: resolver).isEmpty else {
            throw ConfigLoaderError.noSupportedSites
        }
        return config
    }

    /// What an address served: a configuration, or (W-311) a multi-depot list of configuration addresses.
    public enum Fetched {
        case config(data: Data, config: WebHTVConfig)
        case depot(DepotConfig.Entries)
    }

    /// Downloads and validates a configuration. The bytes come back so the caller can cache exactly
    /// what it verified rather than re-encoding the decoded model. W-311: a depot list is recognised
    /// before validation, so its address is never probed for a compatibility pack beside it.
    public static func fetch(from url: URL) async throws -> Fetched {
        let (data, response) = try await URLSession.webHTV.data(for: RemoteResourceRefresh.request(for: url))
        if let response = response as? HTTPURLResponse, !(200...299).contains(response.statusCode) {
            throw ConfigLoaderError.invalidHTTPStatus(response.statusCode)
        }
        if let entries = try DepotConfig.entries(data, from: url) { return .depot(entries) }
        return .config(data: data, config: try await validate(data, from: url))
    }

    /// A configuration fetched from `url`. W-271: one whose only sites are `csp_*` classes that just its own
    /// compatibility pack (`./spiders/manifest.json` beside it) brings is refused by `validate` until that pack is
    /// installed — and the App only fetches the pack for a configuration it has adopted, so it never was. Such a
    /// configuration is checked once more against that pack, and the pack is installed only if it passes; a pack
    /// that does not help is never installed, so the current source keeps its own.
    public static func validate(_ data: Data, from url: URL, packs: SpiderPackStore = .shared) async throws -> WebHTVConfig {
        do {
            return try validate(data)
        } catch ConfigLoaderError.noSupportedSites {
            guard let packURL = SpiderPackStore.url(for: .remote(url)),
                  let download = try? await packs.download(from: packURL) else { throw ConfigLoaderError.noSupportedSites }
            let registry = SpiderRegistry.bundled(official: ActiveOfficialPack.shared.current, overlaying: download.pack)
            let config = try validate(data, resolvedBy: CSPSourceResolver(registry: registry, source: .remote(url)))
            try await packs.install(download)
            return config
        }
    }
}
