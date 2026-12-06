import Foundation
import OSLog

/// One site's content source, whether it is a native CMS endpoint or a ported `csp_*` spider.
///
/// This exists because the app had `CMSClient(site:)` hard-coded at every content call, so a
/// registered spider could never reach the UI no matter how well it worked. The five methods below
/// are the same five `CMSClient` already exposed, with the same signatures, so the call sites swap
/// one type name and nothing else.
///
/// **No new model types.** `SpiderSession` answers in CatVod JSON and `CMSResponse` / `Vod` /
/// `Flag` / `Episode` already decode exactly that — the spider ports were written to produce the
/// shape the app was already parsing. The spider branch therefore only decodes; it never reshapes.
public enum SourceClient: Sendable {
    case cms(CMSClient)
    /// The `Site` is the one this client was made for. The session is cached by `Site.id` and may
    /// have been built from another configuration's copy of the site, so per-configuration settings
    /// — the global parses (IOS-POC-56) — are read from here, never from `session.site`.
    case spider(SpiderSession, Site)

    /// Builds the right client for a site. A `csp_*` site the registry can drive becomes a spider;
    /// anything else falls back to `CMSClient`, which rejects unsupported types as it always did.
    ///
    /// Spider sessions are cached per site by `SpiderSessionStore`, because a spider is stateful:
    /// a rule-engine site downloads its rule file during `init`, and building a fresh session per
    /// call would re-fetch it on every page, every search and every episode.
    public static func make(site: Site, resolver: CSPSourceResolver,
                            forceScriptRefresh: Bool = false) async throws -> SourceClient {
        guard resolver.canResolve(site) else { return .cms(try CMSClient(site: site)) }
        // W-313 review N-3: building a session (a script download, a Python import) occupies the site too.
        return .spider(try await SiteActivity.shared.tracking(site.id) {
            try await SpiderSessionStore.shared.session(for: site, resolver: resolver,
                                                        forceRefresh: forceScriptRefresh)
        }, site)
    }

    // MARK: - W-313: every content call is recorded in `SiteActivity`

    /// The site this client calls.
    public var siteID: Site.ID {
        switch self {
        case .cms(let client): client.site.id
        case .spider(_, let site): site.id
        }
    }

    public func home(page: Int = 1) async throws -> CMSResponse {
        try await SiteActivity.shared.tracking(siteID) { try await untrackedHome(page: page) }
    }

    /// `extend` carries the chosen filter values, keyed exactly as the source's own filter rows
    /// name them. Only a type-1 MacCMS endpoint that published rows can have any (IOS-POC-62).
    public func category(id: String, page: Int = 1,
                         extend: [String: String] = [:]) async throws -> CMSResponse {
        try await SiteActivity.shared.tracking(siteID) { try await untrackedCategory(id: id, page: page, extend: extend) }
    }

    public func search(_ keyword: String, page: Int = 1) async throws -> CMSResponse {
        try await SiteActivity.shared.tracking(siteID) { try await untrackedSearch(keyword, page: page) }
    }

    public func detail(id: String) async throws -> Vod? {
        try await SiteActivity.shared.tracking(siteID) { try await untrackedDetail(id: id) }
    }

    /// Resolves an episode to something `AVPlayer` can open, or nil when it cannot (`untrackedPlaybackURL`).
    private struct ResolutionKey: Equatable, Sendable {
        let owner: ObjectIdentifier
        let spider: Bool
        let siteID: String
        let api: String
        let type: Int
        let playURL: String
        let parsing: ParseSettings
        let flag: String
        let episode: String
        // The YouTube task-local explicitly excludes requests during prefetch.
        let prefetching: Bool
        let youtubeEnabled: Bool
    }

    private static let resolutions = PlaybackResolutionPool<ResolutionKey, PlaybackTarget?>()
    private static let resolutionLog = Logger(subsystem: "com.webhtv.ios.poc", category: "source-resolution")

    private func resolutionKey(for episode: Episode, flag: String) -> ResolutionKey {
        let owner: ObjectIdentifier
        let site: Site
        let spider: Bool
        switch self {
        case .cms(let client):
            owner = ObjectIdentifier(client.session)
            site = client.site
            spider = false
        case .spider(let session, let configured):
            owner = ObjectIdentifier(session)
            site = configured
            spider = true
        }
        return ResolutionKey(owner: owner, spider: spider, siteID: site.id, api: site.api, type: site.type,
                             playURL: site.playUrl, parsing: site.parsing, flag: flag, episode: episode.url,
                             prefetching: YouTubeExtractor.prefetching, youtubeEnabled: YouTubeExtractor.isEnabled())
    }

    public func playbackURL(for episode: Episode, flag: String) async throws -> PlaybackTarget? {
        try Task.checkCancellation()
        let key = resolutionKey(for: episode, flag: flag)
        return try await Self.resolutions.resolve(key: key) {
            let began = ContinuousClock.now
            do {
                let target = try await SiteActivity.shared.tracking(siteID) {
                    try Task.checkCancellation()
                    return try await untrackedPlaybackURL(for: episode, flag: flag)
                }
                try Task.checkCancellation()
                Self.resolutionLog.notice("[source-resolve] result=\(target == nil ? "empty" : "ok", privacy: .public) ms=\(Int((ContinuousClock.now - began) / .milliseconds(1)))")
                return target
            } catch {
                Self.resolutionLog.notice("[source-resolve] result=\(Task.isCancelled ? "cancelled" : "failed", privacy: .public) ms=\(Int((ContinuousClock.now - began) / .milliseconds(1)))")
                throw error
            }
        }
    }

    private func untrackedHome(page: Int) async throws -> CMSResponse {
        switch self {
        case .cms(let client):
            // IOS-POC-63: a type-0/1 home lists the newest titles of every category, so they are kept
            // to the site's `categories` too (FongMi's `fetchPic`); a type-4 home lists one category.
            let home = try await explained { try await client.home(page: page) }
            return home.restricted(to: client.site.categories, listing: client.site.type != 4)
        case .spider(let session, let site):
            // Restricted before the fallback below picks its first category, so it never lists one the site hides.
            let home = try await decode(CMSResponse.self, from: session.home())
                .restricted(to: site.categories, listing: false)
            // A spider whose home list is still empty (XYQHiker without 首页推荐链接, a rule without a
            // home) would otherwise render an empty grid; XBPQ.js fills its own from its first category.
            // This is the same fallback a type-4 home already uses: list the first browsable category.
            guard home.list.isEmpty, let first = home.firstListableCategory else { return home }
            // Keep the home response's filters: the fallback only borrows the category's titles.
            do {
                let listing = try await category(id: first.id, page: page)
                var response = CMSResponse(classes: home.classes, list: listing.list, filters: home.filters)
                response.listedCategoryID = first.id
                return response
            } catch let failure as SiteUnreachable {
                // IOS-POC-41A: the categories stay, so another one can still be tried.
                var response = CMSResponse(classes: home.classes, list: [], filters: home.filters)
                response.failure = failure
                response.listedCategoryID = first.id
                return response
            }
        }
    }

    private func untrackedCategory(id: String, page: Int,
                                   extend: [String: String]) async throws -> CMSResponse {
        switch self {
        case .cms(let client):
            return try await explained { try await client.category(id: id, page: page, extend: extend) }
        case .spider(let session, _):
            return try await decode(CMSResponse.self,
                                    from: session.category(tid: id, page: String(page), extend: extend))
        }
    }

    /// IOS-POC-41A: a CMS listing's transport failure in the words a spider's empty listing uses.
    private func explained(_ listing: () async throws -> CMSResponse) async throws -> CMSResponse {
        do {
            return try await listing()
        } catch let error as URLError {
            guard let failure = SiteFailure(error: error) else { throw error }
            throw SiteUnreachable(failure, host: error.failingURL?.host ?? "")
        }
    }

    private func untrackedSearch(_ keyword: String, page: Int) async throws -> CMSResponse {
        switch self {
        case .cms(let client):
            return try await client.search(keyword, page: page)
        case .spider(let session, _):
            return try await decode(CMSResponse.self, from: session.search(key: keyword, page: String(page)))
        }
    }

    private func untrackedDetail(id: String) async throws -> Vod? {
        switch self {
        case .cms(let client):
            return try await client.detail(id: id)
        case .spider(let session, _):
            return try await decode(CMSResponse.self, from: session.detail(ids: [id])).list.first
        }
    }

    /// Resolves an episode to something `AVPlayer` can open, or nil when it cannot.
    ///
    /// The spider branch deliberately does **not** pre-check `episode.mediaURL` the way the CMS
    /// branch does: a spider episode target is frequently not a URL at all (`parse_api=…&url=…`),
    /// and `playerContent` is the thing that turns it into one.
    ///
    /// **The headers travel with the URL now.** A spider attaches them to its play result because
    /// the CDN behind that URL often refuses a request without them — bilibili's `upos-*` mirrors
    /// answer 403 to a bare request and 206 to one carrying a Referer, and that difference is the
    /// whole gap between "resolves" and "plays". They are used for the probe, for the sniff and by
    /// the player itself.
    private func untrackedPlaybackURL(for episode: Episode, flag: String) async throws -> PlaybackTarget? {
        switch self {
        case .cms(let client):
            // A MacCMS endpoint has no header protocol, so these are the app's own defaults: none.
            guard let play = try await client.playback(for: episode, flag: flag) else { return nil }
            // `SiteApi.playerContent`: a type-0/1 site's `parse` is 1 when it names a `playUrl` (a page
            // address with none is already probed, then sniffed, below); type 4 answers its own.
            let site = client.site
            let global = site.type == 4
                ? (play.parse, play.jx, play.playUrl, play.flag.isEmpty ? flag : play.flag)
                : (site.playUrl.isEmpty ? 0 : 1, 0, site.playUrl, flag)
            // W-250: a type-4 answer nothing parses plays `playUrl + url`, as Android's `getRealUrl()`.
            let url = site.type == 4 && play.parse == 0 && play.jx == 0 ? play.url.prefixed(by: play.playUrl) : play.url
            return try await Self.target(from: url, headers: [:], parse: 0, subtitles: play.subs,
                                         global: global, settings: site.parsing)
        case .spider(let session, let site):
            let play = try await decode(SpiderPlayResponse.self,
                                        from: session.player(flag: flag, id: episode.url, vipFlags: site.parsing.flags))
            // W-250: a result nothing parses plays `playUrl + url`, as Android's `getRealUrl()`.
            let url = play.parse == 0 && play.jx == 0 ? play.url.prefixed(by: play.playUrl) : play.url
            return try await Self.target(from: await Self.servingAndroidProxy(url, format: play.format, session: session),
                                         headers: play.header ?? [:], parse: play.parse,
                                         subtitles: play.subs,
                                         global: (play.parse, play.jx, play.playUrl, play.flag.isEmpty ? flag : play.flag),
                                         settings: site.parsing)
        }
    }

    /// W-202: a play address on Android's local proxy (`127.0.0.1:9978/proxy`) moved to the app's own.
    private static func servingAndroidProxy(_ url: PlayURL, format: String, session: SpiderSession) async -> PlayURL {
        #if canImport(Network)
        let dash = format.lowercased().contains("dash")
        var values = url.values
        for index in values.indices {
            if let served = await SpiderProxyServer.shared.serve(values[index].v, for: session,
                                                                 dash: dash || values[index].v.contains(".mpd")
                                                                     || values[index].v.contains("type=mpd")) {
                values[index] = PlayURL.Value(n: values[index].n, v: served)
            }
        }
        return PlayURL(values: values, position: url.position)
        #else
        return url
        #endif
    }

    /// The one place a CatVod `url` becomes something the player can open, so the CMS and spider
    /// paths cannot drift apart again — reading that field was already broken in two different ways
    /// precisely because each path decoded it for itself.
    ///
    /// Only the default entry is resolved. A menu of five qualities would otherwise cost five
    /// probes, or five web views for a `parse:1` result, to open one episode.
    ///
    /// ponytail: switching quality in the picker therefore opens that entry's URL exactly as the
    /// source gave it, with no probe or sniff hop. Resolve the others lazily if a real multi-value
    /// source ever needs it — none of the 62 listed sources answers with a `url` array today.
    ///
    /// IOS-POC-56: `global` is the result read the way `ParseJob` reads it — `parse`, `jx`, `playUrl`
    /// and the line — and `settings` the site's configuration's parses. A result that needs one of
    /// them is resolved by the services and keeps everything else of the target: the quality menu,
    /// the source's subtitles. A direct media address never waits for a service.
    private static func target(from play: PlayURL, headers: [String: String], parse: Int,
                               subtitles: [SourceSubtitle],
                               global: (parse: Int, jx: Int, playUrl: String, flag: String),
                               settings: ParseSettings) async throws -> PlaybackTarget? {
        try Task.checkCancellation()
        let qualities = play.values.compactMap { value in
            URL(string: value.v).map { PlaybackQuality(name: value.n ?? "", url: $0) }
        }
        guard !qualities.isEmpty else { return nil }
        let index = PlaybackQuality.defaultIndex(in: qualities, position: play.position)
        let chosen = qualities[index].url
        // W-212: a YouTube video plays from YouTube's own HLS, as FongMi's extractor does, instead of a sniff.
        if YouTubeExtractor.isEnabled(),
           let videoID = YouTubeURL.videoID(in: chosen) ?? (Self.isSpiderProxy(chosen) ? YouTubeURL.proxiedVideoID(in: chosen) : nil) {
            if YouTubeExtractor.prefetching { return nil }
            return PlaybackTarget(url: try await YouTubeExtractor.shared.stream(videoID: videoID),
                                  qualities: qualities, position: play.position, defaultIndex: index, subtitles: subtitles)
        }
        let plan = CMSClient.isDirectMedia(chosen) || Self.isSpiderProxy(chosen) ? .none
            : GlobalParse.plan(parse: global.parse, jx: global.jx, playUrl: global.playUrl, flag: global.flag,
                               header: headers, settings: settings)
        switch plan {
        case .none:
            break
        case .unsupported(let message):
            throw GlobalParseError.unsupported(message)
        case .run(let json, let web, let header):
            // `getUrl().v()`: the address exactly as the source wrote it, appended to each service.
            let resolved = await GlobalParser.resolve(play.values[index].v, json: json, web: web, header: header)
            try Task.checkCancellation()
            guard let parsed = resolved else { throw GlobalParseError.unresolved((json + web).map(\.label)) }
            return PlaybackTarget(url: parsed.url, headers: parsed.headers,
                                  qualities: qualities, position: play.position, defaultIndex: index,
                                  subtitles: SourceSubtitles.merging(subtitles, sniffed: parsed.subtitles))
        }
        let sniffed: MediaSniffResult?
        if parse != 0 {
            // parse:1 is the spider saying outright "this is a page, sniff it" — no need to probe.
            sniffed = await MediaSniffer.shared.sniffWithSubtitles(
                page: chosen, referer: headers["Referer"] ?? headers["referer"])
        } else if Self.isSpiderProxy(chosen) {
            sniffed = MediaSniffResult(mediaURL: chosen)
        } else {
            sniffed = await Self.resolveMedia(chosen, headers: headers)
        }
        try Task.checkCancellation()
        guard let sniffed else { return nil }
        let allSubtitles = SourceSubtitles.merging(subtitles, sniffed: sniffed.subtitles)
        return PlaybackTarget(url: sniffed.mediaURL, headers: headers,
                              qualities: qualities, position: play.position, defaultIndex: index,
                              subtitles: allSubtitles)
    }

    private static func isSpiderProxy(_ url: URL) -> Bool {
        #if canImport(Network)
        SpiderProxyServer.serves(url)
        #else
        false
        #endif
    }

    /// A resolved URL may still be a player page rather than a stream: three type-1 sources hand
    /// back `…/share/<id>`. But the extension heuristic cuts both ways — `…/play/e0R98E7b` has no
    /// extension and *is* media — so probe first and only sniff what comes back as HTML. That keeps
    /// the web view off the playback path for every source that already worked.
    ///
    /// Sniffing is best effort, so a miss hands back the original URL rather than nil: a page that
    /// at least opens is not made worse by us failing to improve it.
    private static func resolveMedia(_ url: URL, headers: [String: String]) async -> MediaSniffResult? {
        if CMSClient.isDirectMedia(url) { return MediaSniffResult(mediaURL: url) }
        // Probing without the spider's headers is what made a referer-checked stream look dead:
        // the probe got the CDN's 403 and reported `.unknown`, never `.media`.
        guard await MediaProbe.classify(url, headers: headers) == .page else {
            return MediaSniffResult(mediaURL: url)
        }
        guard !Task.isCancelled else { return nil }
        return await MediaSniffer.shared.sniffWithSubtitles(
            page: url, referer: headers["Referer"] ?? headers["referer"])
            ?? MediaSniffResult(mediaURL: url)
    }

    private func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(text.utf8))
    }
}

/// A resolved episode: what to open, and what to send when opening it.
///
/// Two fields rather than a bare `URL` because a stream and the headers that make it play are one
/// fact, not two — every path that forgot the second half is a site that resolves and then 403s.
public struct PlaybackTarget: Sendable, Equatable {
    /// The stream to open: `qualities[defaultIndex]` after the probe/sniff hop.
    public let url: URL
    /// Request headers the source requires. Empty for every CMS source; `Referer` and `User-Agent`
    /// for the spiders that need them.
    public let headers: [String: String]
    /// The source's quality menu, in the source's own order — exactly one entry when it answered
    /// with a single URL, which is every source in this configuration today.
    public let qualities: [PlaybackQuality]
    /// The source's own preferred index, carried so a remembered choice can re-run
    /// `PlaybackQuality.defaultIndex` with the same inputs (IOS-POC-5R R6).
    public let position: Int
    /// The entry `url` was resolved from.
    public let defaultIndex: Int
    /// IOS-POC-45H: the subtitles the source listed with the play result (`subs`), as it wrote them.
    public let subtitles: [SourceSubtitle]

    public init(url: URL, headers: [String: String] = [:],
                qualities: [PlaybackQuality] = [], position: Int = 0, defaultIndex: Int = 0,
                subtitles: [SourceSubtitle] = []) {
        self.url = url
        self.headers = headers
        // A single-URL source still has a one-entry menu, so callers never special-case emptiness.
        self.qualities = qualities.isEmpty ? [PlaybackQuality(name: "", url: url)] : qualities
        self.position = position
        self.defaultIndex = defaultIndex
        self.subtitles = subtitles
    }
}

/// CatVod `playerContent`: `{"parse": 0, "url": "…"}`. `parse` is an int in every ported spider, but
/// some CatVod sources send it as a string, so both are accepted rather than failing the decode.
struct SpiderPlayResponse: Decodable, Sendable {
    let parse: Int
    /// IOS-POC-56: `jx:1` asks for the configuration's global parse; `playUrl` names one (`json:…`,
    /// `parse:<name>`, or a web parse address); `flag` is the line, when the result renames it.
    let jx: Int
    let playUrl: String
    let flag: String
    /// All three shapes CatVod allows — see `PlayURL`. This was `String`, and an array made the
    /// decode throw rather than offering the qualities it was listing.
    let url: PlayURL
    /// CatVod calls it `header`, singular, and every ported spider fills it with the headers the
    /// stream needs. It was decoded away until IOS-POC-5P; a source whose CDN checks Referer could
    /// not play without it.
    let header: [String: String]?
    /// IOS-POC-45H: the source's own subtitles, entry by entry (`SourceSubtitle.list`).
    let subs: [SourceSubtitle]
    /// W-202: the stream's type when the address does not say, e.g. `application/dash+xml`.
    let format: String

    enum CodingKeys: String, CodingKey { case parse, url, header, subs, jx, playUrl, flag, format }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        url = try values.decodeIfPresent(PlayURL.self, forKey: .url) ?? PlayURL(values: [])
        jx = Self.flexibleInt(values, .jx)
        playUrl = (try? values.decode(String.self, forKey: .playUrl)) ?? ""
        flag = (try? values.decode(String.self, forKey: .flag)) ?? ""
        // A spider may emit a non-string value here (a number, or `false` for "none"); one odd
        // header must not cost the whole play result, so anything undecodable is simply no headers.
        header = try? values.decodeIfPresent([String: String].self, forKey: .header)
        subs = SourceSubtitle.list(in: values, forKey: .subs)
        format = (try? values.decode(String.self, forKey: .format)) ?? ""
        parse = Self.flexibleInt(values, .parse)
    }

    /// An int, or a string holding one — sources send `"jx": "1"` as often as `1`.
    static func flexibleInt<Key: CodingKey>(_ values: KeyedDecodingContainer<Key>, _ key: Key) -> Int {
        (try? values.decode(Int.self, forKey: key))
            ?? (try? values.decode(String.self, forKey: key)).flatMap { Int($0) } ?? 0
    }
}

/// Keeps one `SpiderSession` per site for the process lifetime.
///
/// A spider is stateful in a way `CMSClient` is not: `SpiderSession` guarantees `init(extend)` runs
/// exactly once, and that call is where a rule-engine site downloads and parses its rule file. The
/// app creates a client on every listing, page, search and episode, so without this store a single
/// XBPQ browse would re-download the rules a dozen times.
public actor SpiderSessionStore {
    public static let shared = SpiderSessionStore()

    // Runtime identity is deliberately separate from Site.id (history, favourites and UI).
    private struct Identity: Hashable {
        let source: String
        let siteID: String
        let api: String
        let jar: String
        let type: Int

        init(site: Site, resolver: CSPSourceResolver) {
            source = resolver.source.identity
            siteID = site.id
            api = site.api
            jar = site.jar
            type = site.type
        }
    }

    public struct PythonStatus: Sendable {
        public let runningSHA256: String?
        public let downloadedAt: Date?
        public let loadedAt: Date?
        public let checkedAt: Date
        public let error: String?
    }

    private var sessions = [Identity: SpiderSession]()
    private var pythonStatuses = [Identity: PythonStatus]()
    private struct Candidate: Sendable {
        let session: SpiderSession
        let download: PythonSpiderSource.Downloaded?
    }
    private struct Pending {
        let id: UUID
        let task: Task<Candidate, Error>
    }
    private var pending = [Identity: Pending]()
    private let pythonRefreshInterval: TimeInterval

    public init(pythonRefreshInterval: TimeInterval = 60) {
        self.pythonRefreshInterval = max(0, pythonRefreshInterval)
    }

    public func pythonStatus(for site: Site, resolver: CSPSourceResolver) -> PythonStatus? {
        pythonStatuses[Identity(site: site, resolver: resolver)]
    }

    /// Recheck the currently visible Python site on foreground return, but only if already loaded.
    public func refreshPythonIfNeeded(site: Site, resolver: CSPSourceResolver) async -> Bool {
        let identity = Identity(site: site, resolver: resolver)
        guard site.isPythonSpider, let old = sessions[identity] else { return false }
        guard let refreshed = try? await session(for: site, resolver: resolver) else { return false }
        return old !== refreshed && sessions[identity] === refreshed
    }

    /// Explicitly update every previously loaded Python site in this configuration.
    /// Unvisited sites have no runtime to replace and fetch on their first use.
    public func refreshLoadedPython(sites: [Site], resolver: CSPSourceResolver) async -> Int {
        var changed = 0
        for site in sites where site.isPythonSpider {
            if Task.isCancelled { break }
            let identity = Identity(site: site, resolver: resolver)
            guard let old = sessions[identity] else { continue }
            if let refreshed = try? await session(for: site, resolver: resolver, forceRefresh: true),
               old !== refreshed, sessions[identity] === refreshed {
                changed += 1
            }
        }
        return changed
    }

    /// Async since IOS-POC-6B: a drpy site fetches and verifies its engine before it has a runtime.
    /// A `csp_*` site still builds without touching the network.
    public func session(for site: Site, resolver: CSPSourceResolver,
                        forceRefresh: Bool = false) async throws -> SpiderSession {
        try Task.checkCancellation()
        let identity = Identity(site: site, resolver: resolver)
        let existing = sessions[identity]
        let prior = pythonStatuses[identity]
        if let existing, !forceRefresh {
            if !site.isPythonSpider { return existing }
            if pending[identity] == nil, let prior,
               Date().timeIntervalSince(prior.checkedAt) < pythonRefreshInterval {
                return existing
            }
        }
        let work: Pending
        if let existing = pending[identity] {
            work = existing
        } else {
            // Independent of any one view's lifetime; concurrent callers share the download.
            work = Pending(id: UUID(), task: Task {
                guard site.isPythonSpider else {
                    return Candidate(session: try await resolver.session(for: site), download: nil)
                }
                let download = try await resolver.downloadPython(for: site)
                if let existing, prior?.runningSHA256 == download.sha256 {
                    return Candidate(session: existing, download: download)
                }
                let replacement = try resolver.pythonSession(for: site, downloaded: download)
                try await replacement.prepare()
                return Candidate(session: replacement, download: download)
            })
            pending[identity] = work
        }
        do {
            let candidate = try await work.task.value
            // A superseded completion cannot replace a newer runtime or its version record.
            if pending[identity]?.id == work.id {
                sessions[identity] = candidate.session
                if let download = candidate.download {
                    pythonStatuses[identity] = PythonStatus(
                        runningSHA256: download.sha256,
                        downloadedAt: download.downloadedAt,
                        loadedAt: existing === candidate.session ? prior?.loadedAt : Date(),
                        checkedAt: Date(), error: nil)
                }
                pending.removeValue(forKey: identity)
            }
            try Task.checkCancellation()
            return candidate.session
        } catch {
            if pending[identity]?.id == work.id {
                if site.isPythonSpider {
                    pythonStatuses[identity] = PythonStatus(
                        runningSHA256: prior?.runningSHA256,
                        downloadedAt: prior?.downloadedAt, loadedAt: prior?.loadedAt,
                        checkedAt: Date(), error: error.localizedDescription)
                }
                pending.removeValue(forKey: identity)
            }
            try Task.checkCancellation()
            // Automatic checks preserve the last working runtime. Explicit refresh reports failure.
            if site.isPythonSpider, !forceRefresh, let fallback = sessions[identity] {
                return fallback
            }
            throw error
        }
    }

    /// Invalidate only the selected site's runtime for an explicit pull-to-refresh.
    /// Existing holders (e.g. a player or proxy) retain their live instance.
    public func invalidate(site: Site, resolver: CSPSourceResolver) {
        let identity = Identity(site: site, resolver: resolver)
        sessions.removeValue(forKey: identity)
        pythonStatuses.removeValue(forKey: identity)
        pending.removeValue(forKey: identity)
    }

    /// Drops all cached sessions after a configuration or runtime-pack refresh.
    ///
    /// **It must not `destroy()` them, and used to (IOS-POC-10Z).** A caller that already holds a
    /// session goes on using it: `SourceClient` takes one, then calls `home()`, `category()` and the
    /// rest on that value. The launch configuration refresh calls this method, so a reset routinely
    /// lands in the middle of somebody's first listing — and `destroy()` is a **spider** call, which
    /// every ported class implements by clearing the state `init` just built.
    ///
    /// Traced on the simulator, 荐片: `init` began, `reset()` ran while it was still fetching, the
    /// serial queue put `destroy` between `init` and `homeContent`, and `homeContent` then answered
    /// from a wiped `cfg` — no filter rows, after a rule-file fetch that had returned HTTP 200. The
    /// screen showed category chips with nothing under them, and switching source and back "fixed"
    /// it only because the second session had no reset racing it. Any spider that keeps state in
    /// `init` could lose it the same way; JianPian was merely the one slow enough to lose the race
    /// nearly every launch.
    ///
    /// Dropping the references is all this ever needed to do. ARC frees the `JSContext` when the
    /// last holder lets go, which is exactly the right moment — later than this method, on purpose.
    public func reset() async {
        sessions.removeAll()
        pythonStatuses.removeAll()
        pending.removeAll()
        #if canImport(Network)
        SpiderProxyServer.shared.forgetSites() // W-270
        #endif
    }
}
