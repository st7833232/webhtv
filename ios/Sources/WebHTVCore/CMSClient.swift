import Foundation
import os

public struct CMSResponse: Decodable, Sendable {
    public let classes: [CMSCategory]
    public let list: [Vod]
    /// Per-category filter rows, keyed by `type_id`, exactly as CatVod publishes them. Spiders fill
    /// it (`AppGet`'s `filter_type_list`), and so does a type-1 MacCMS endpoint that publishes its
    /// own (创享, IOS-POC-62); a stock MacCMS endpoint has no filter call and leaves it empty.
    public let filters: [String: [CMSFilter]]
    /// IOS-POC-41A: why `list` is empty when a spider home fell back to a category that could not
    /// be fetched. Never decoded; `SourceClient.home` sets it so the categories stay on screen.
    public var failure: SiteUnreachable?
    /// W-156: the category a home call listed in place of its own list (a type-4 home, or a spider
    /// home with no list), so the caller highlights only what is really on screen. Never decoded.
    public var listedCategoryID: String?

    enum CodingKeys: String, CodingKey {
        case classes = "class"
        case list
        case filters
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        classes = try values.decodeIfPresent([CMSCategory].self, forKey: .classes) ?? []
        list = try values.decodeIfPresent([Vod].self, forKey: .list) ?? []
        filters = try values.decodeIfPresent([String: [CMSFilter]].self, forKey: .filters) ?? [:]
    }

    /// MacCMS `class` is at most a two-level tree. Grouping keeps the parent names a flat leaf list
    /// would throw away. Sites that omit `type_pid` — every type-4 source, and some type-1 ones such
    /// as 天涯 — come back as childless groups, which render as a single row.
    public var categoryGroups: [CategoryGroup] {
        let children = classes.filter { $0.parentID != 0 }
        guard !children.isEmpty else { return classes.map { CategoryGroup(parent: $0, children: []) } }
        let byParent = Dictionary(grouping: children, by: \.parentID)
        return classes.filter { $0.parentID == 0 }.map {
            CategoryGroup(parent: $0, children: byParent[Int($0.id) ?? 0] ?? [])
        }
    }

    /// Reconcile an existing selection against a newly fetched home response, without changing
    /// the persisted site identity or keeping filters the new script no longer advertises.
    public func reconciledNavigation(category: String?, filters selected: [String: String])
        -> (category: String?, filters: [String: String]) {
        let validIDs = Set(classes.map(\.id))
        let kept = category.flatMap { validIDs.contains($0) ? $0 : nil }
        let fallback = listedCategoryID.flatMap { validIDs.contains($0) ? $0 : nil }
        let target = kept ?? fallback
        guard let target, kept == category, category != nil else { return (target, [:]) }
        let group = categoryGroups.first { $0.id == target || $0.children.contains { $0.id == target } }
        let rows = filters[target] ?? group.flatMap { filters[$0.id] } ?? []
        let valid = selected.filter { key, value in
            rows.contains { row in row.key == key && row.options.contains { $0.value == value } }
        }
        return (target, valid)
    }

    /// The category a caller should list first. A parent with no children lists by its own id —
    /// 360zy's 伦理片 and 如意's 电影解说 both return titles that way.
    public var firstListableCategory: CMSCategory? {
        guard let group = categoryGroups.first else { return nil }
        return group.children.first ?? group.parent
    }

    init(classes: [CMSCategory], list: [Vod], filters: [String: [CMSFilter]] = [:]) {
        self.classes = classes
        self.list = list
        self.filters = filters
    }

    /// IOS-POC-63, FongMi's `SiteApi.setTypes` and `fetchPic`: only the categories a site's
    /// `categories` names, matched by exact name and listed flat in that order (it usually names
    /// child categories, whose parents would otherwise drop the whole group). Nothing matching keeps
    /// every category, as Android does. `listing` also keeps only the titles of those categories.
    func restricted(to names: [String], listing: Bool) -> CMSResponse {
        guard !names.isEmpty else { return self }
        let byName = Dictionary(classes.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        // A name listed twice (飘零 lists 电影 twice) would give two categories with one id.
        var seen = Set<String>()
        let kept = names.filter { seen.insert($0).inserted }.compactMap { byName[$0] }
            .map { CMSCategory(id: $0.id, name: $0.name, parentID: 0) }
        let allowed = Set(names)
        var response = CMSResponse(classes: kept.isEmpty ? classes : kept,
                                   list: listing ? list.filter { allowed.contains($0.typeName) } : list,
                                   filters: filters)
        response.failure = failure
        response.listedCategoryID = listedCategoryID
        return response
    }
}

/// One row of filter chips — CatVod's `{key, name, value: [{n, v}]}`.
///
/// `key` is what `categoryContent`'s `extend` is keyed by, so it travels back to the spider
/// unchanged; `name` is only ever shown to the user.
public struct CMSFilter: Decodable, Identifiable, Sendable {
    public let key: String
    public let name: String
    public let options: [Option]

    public struct Option: Decodable, Identifiable, Sendable {
        /// Display name; CatVod calls it `n`.
        public let name: String
        /// The value sent back in `extend`; CatVod calls it `v`. Empty means "no constraint".
        public let value: String

        public var id: String { value }

        enum CodingKeys: String, CodingKey { case name = "n", value = "v" }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // Both halves are strings in practice, but a year filter sometimes ships numbers.
            name = (try? values.decodeString(forKey: .name)) ?? ""
            value = (try? values.decodeString(forKey: .value)) ?? ""
        }

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public var id: String { key }

    /// The row label to put on screen, in Traditional Chinese where the source did not.
    ///
    /// IOS-POC-10B. A filter row's `name` is whatever the provider sends, and several send the bare
    /// API token — `class`, `area`, `year` — so the label read as English while the chips under it
    /// were Chinese. `AppGet.js` and `AppQi.js` already map their own rows, but that cannot help a
    /// CMS source, whose names come straight off the wire. One table at the display layer covers
    /// every source instead.
    ///
    /// **Only a known token is replaced.** Anything else is the provider's own wording and is shown
    /// verbatim, so a source that already labels its rows well is never second-guessed. An empty
    /// name falls back to the key, which is better than a blank label.
    public var displayName: String {
        if let mapped = Self.rowNames[name.lowercased()] { return mapped }
        if !name.isEmpty { return name }
        return Self.rowNames[key.lowercased()] ?? key
    }

    /// The CatVod / MacCMS filter vocabulary, plus the Simplified forms that mean the same row.
    /// Deliberately closed: guessing at an unknown token would mislabel it.
    private static let rowNames: [String: String] = [
        "class": "類型", "type": "類型", "tid": "類型", "cateid": "類型", "类型": "類型",
        "area": "地區", "region": "地區", "地区": "地區",
        "lang": "語言", "language": "語言", "语言": "語言",
        "year": "年代", "date": "年代", "年份": "年份", "年代": "年代",
        "sort": "排序", "by": "排序", "order": "排序", "排序": "排序",
        "letter": "字母", "initial": "字母",
        "state": "狀態", "status": "狀態", "状态": "狀態",
        "version": "版本", "版本": "版本",
        "plot": "劇情", "剧情": "劇情",
        "star": "演員", "actor": "演員", "演员": "演員",
        "director": "導演", "导演": "導演",
    ]

    enum CodingKeys: String, CodingKey { case key, name, value }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        key = try values.decodeIfPresent(String.self, forKey: .key) ?? ""
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        options = try values.decodeIfPresent([Option].self, forKey: .value) ?? []
    }

    public init(key: String, name: String, options: [Option]) {
        self.key = key
        self.name = name
        self.options = options
    }
}

public struct CategoryGroup: Identifiable, Sendable {
    public let parent: CMSCategory
    public let children: [CMSCategory]

    public var id: String { parent.id }
}

public struct CMSCategory: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let parentID: Int

    enum CodingKeys: String, CodingKey {
        case id = "type_id"
        case name = "type_name"
        case parentID = "type_pid"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeString(forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        parentID = Int((try? values.decodeString(forKey: .parentID)) ?? "0") ?? 0
    }

    /// MacCMS XML carries `<ty id="1">名稱</ty>`, which has no parent, so these decode as top level.
    init(id: String, name: String, parentID: Int) {
        self.id = id
        self.name = name
        self.parentID = parentID
    }
}

public struct Vod: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let picture: String
    public let remarks: String
    public let playFrom: String
    public let playURL: String
    /// IOS-POC-32 B: shown on the detail screen and nowhere else. Raw source text, possibly HTML or
    /// CatVod link markup; `VodText` makes it presentable. Empty when a source leaves one out.
    public let year: String
    public let area: String
    public let typeName: String
    public let director: String
    public let actor: String
    public let content: String
    /// IOS-POC-60 (W-40): "folder" marks an item that lists more items rather than playing — its id is a
    /// category id (FongMi's `Vod.isFolder()`). Anything else, or no tag, is an ordinary title.
    public let tag: String

    enum CodingKeys: String, CodingKey {
        case id = "vod_id"
        case name = "vod_name"
        case picture = "vod_pic"
        case remarks = "vod_remarks"
        case playFrom = "vod_play_from"
        case playURL = "vod_play_url"
        case year = "vod_year"
        case area = "vod_area"
        case typeName = "type_name"
        case vodClass = "vod_class"
        case director = "vod_director"
        case actor = "vod_actor"
        case content = "vod_content"
        case blurb = "vod_blurb"
        case tag = "vod_tag"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A detail response may carry only the playback fields, so identity is optional here.
        id = (try? values.decodeString(forKey: .id)) ?? ""
        name = (try? values.decode(String.self, forKey: .name)) ?? ""
        picture = try values.decodeIfPresent(String.self, forKey: .picture) ?? ""
        playFrom = try values.decodeIfPresent(String.self, forKey: .playFrom) ?? ""
        playURL = try values.decodeIfPresent(String.self, forKey: .playURL) ?? ""
        // Sources send these as strings, numbers, null or even arrays, and the same decoder reads
        // every list and search page, so none of them may fail the record: anything that is not a
        // string or a whole number reads as empty.
        // W-249: Uvod (py) sends `vod_remarks` as a number (an episode count); Gson reads it as text.
        remarks = values.decodeText(forKey: .remarks)
        year = values.decodeText(forKey: .year)
        area = values.decodeText(forKey: .area)
        typeName = values.decodeText(forKey: .typeName, orElse: .vodClass)
        director = values.decodeText(forKey: .director)
        actor = values.decodeText(forKey: .actor)
        content = values.decodeText(forKey: .content, orElse: .blurb)
        // Only a string counts; a number must not read as one (decodeText would make 123 "123").
        tag = ((try? values.decodeIfPresent(String.self, forKey: .tag)) ?? nil) ?? ""
    }

    /// Built rather than decoded: `player.playVod` names a vod by id, and the MacCMS XML decoder
    /// assembles one from parsed elements. The playback fields default to empty because `playVod`
    /// has none — `VodView` fetches the real detail by id — while the XML decoder passes all three,
    /// and the metadata it carries too.
    public init(
        id: String, name: String, picture: String,
        remarks: String = "", playFrom: String = "", playURL: String = "",
        year: String = "", area: String = "", typeName: String = "",
        director: String = "", actor: String = "", content: String = "", tag: String = ""
    ) {
        self.id = id
        self.name = name
        self.picture = picture
        self.remarks = remarks
        self.playFrom = playFrom
        self.playURL = playURL
        self.year = year
        self.area = area
        self.typeName = typeName
        self.director = director
        self.actor = actor
        self.content = content
        self.tag = tag
    }

    /// Case-sensitive, as on Android.
    public var isFolder: Bool { tag == "folder" }

    /// A title with no lines of its own (豆瓣 rankings, IOS-POC-57B-20): the App searches the other sites for its name
    /// instead of opening a detail, as FongMi's `VideoActivity.checkId()` does. Case-sensitive, as there. W-258: an
    /// item with no `vod_id` at all is searched for too (`getId().isEmpty()` there), as type-4 番號／女優 list them.
    public var isMultiSearch: Bool { id.isEmpty || id.hasPrefix("msearch:") }

    public var flags: [Flag] {
        zip(playFrom.components(separatedBy: "$$$"), playURL.components(separatedBy: "$$$"))
            .filter { !$0.0.isEmpty && !$0.1.isEmpty }
            .map { Flag(name: $0.0, episodes: Episode.parse($0.1)) }
    }
}

public extension Array where Element == Vod {
    /// Pagination stops when a page adds nothing. That covers both the end of a list and a source
    /// that ignores `pg` and keeps returning the same page — `爱瓜TV` reports pagecount 9999 and
    /// total 999999, so the page metadata cannot be used as the stop signal.
    func merging(newTitlesFrom page: [Vod]) -> [Vod] {
        let known = Set(map(\.id))
        return self + page.filter { !known.contains($0.id) }
    }
}

public struct Flag: Equatable, Sendable {
    public let name: String
    public let episodes: [Episode]

    /// The episode after this one on the same line, or nil when it is the last (IOS-POC-14).
    ///
    /// Matched on the episode's **address**, not its name or its index: a source is free to repeat a
    /// name (a line that merges episodes prints 第01-02集 twice in this configuration) and the
    /// caller's index can be stale by the time an auto-advance asks. The address is what actually
    /// identifies what is playing.
    ///
    /// A repeated address answers on its first occurrence, which is the only reading available when
    /// the same stream appears twice on one line.
    public func episode(after current: Episode) -> Episode? {
        guard let index = episodes.firstIndex(where: { $0.url == current.url }) else { return nil }
        let next = episodes.index(after: index)
        return episodes.indices.contains(next) ? episodes[next] : nil
    }

    /// The episode before this one on the same line, or nil when it is the first (IOS-POC-35).
    /// Matched on the address, as `episode(after:)` is.
    public func episode(before current: Episode) -> Episode? {
        guard let index = episodes.firstIndex(where: { $0.url == current.url }), index > episodes.startIndex
        else { return nil }
        return episodes[episodes.index(before: index)]
    }

    /// What the detail screen's 立即播放 plays (IOS-POC-35): the watched line's watched episode —
    /// by address, else by name, as Android finds a history's episode (`flag.find(vodRemarks)`) —
    /// else that line's first; with no such line, the episode of that name on the first line, else
    /// its first. Only an episode the grid would enable counts (`Episode.isPlayable(spider:)`). Nil
    /// when nothing can play.
    public static func playNow(in flags: [Flag], watchedFlag: String?, watchedURL: String?,
                               watchedName: String?, spider: Bool = false) -> (flag: Flag, episode: Episode)? {
        func playable(_ flag: Flag) -> [Episode] { flag.episodes.filter { $0.isPlayable(spider: spider) } }
        func named(_ episodes: [Episode]) -> Episode? {
            guard let watchedName, !watchedName.isEmpty else { return nil }
            return episodes.first { $0.name.caseInsensitiveCompare(watchedName) == .orderedSame }
        }
        if let watchedFlag, let line = flags.first(where: { $0.name == watchedFlag }),
           case let episodes = playable(line), let first = episodes.first {
            let byURL = watchedURL.flatMap { url in episodes.first { $0.url == url } }
            return (line, byURL ?? named(episodes) ?? first)
        }
        guard let line = flags.first(where: { !playable($0).isEmpty }) else { return nil }
        let episodes = playable(line)
        return (line, (watchedFlag == nil ? nil : named(episodes)) ?? episodes[0])
    }
}

public struct Episode: Equatable, Sendable {
    public let name: String
    public let url: String

    public var mediaURL: URL? {
        guard let value = URL(string: url), value.scheme == "http" || value.scheme == "https" else { return nil }
        return value
    }

    /// Whether the detail screen offers this episode (IOS-POC-40). A CMS episode must already be an
    /// http(s) address; a spider's is whatever its `playerContent` turns into one (`id@@nid`,
    /// `parse_api=…&url=…`), so any target counts — IOS-POC-5D: `mediaURL` must not gate spiders.
    public func isPlayable(spider: Bool) -> Bool { spider ? !url.isEmpty : mediaURL != nil }

    static func parse(_ value: String) -> [Episode] {
        split(value).enumerated().map { index, item in
            let parts = item.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
            return Episode(
                name: parts.count == 2 && !parts[0].isEmpty ? String(parts[0]).trimmingCharacters(in: .whitespaces) : String(format: "%02d", index + 1),
                url: String(parts.last ?? "")
            )
        }
    }

    private static func split(_ value: String) -> [String] {
        var result = [String]()
        var start = value.startIndex
        var depth = 0
        for index in value.indices {
            switch value[index] {
            case "[", "(", "（", "【", "《": depth += 1
            case "]", ")", "）", "】", "》": depth = max(0, depth - 1)
            case "#" where depth == 0:
                result.append(String(value[start..<index]))
                start = value.index(after: index)
            default: break
            }
        }
        if start < value.endIndex { result.append(String(value[start...])) }
        return result
    }
}

/// type-4's `?play=` answer. `url` carries all three CatVod shapes — see `PlayURL`. It was
/// `String`, and an array made the decode fail, which `playbackURL`'s `try?` turned into
/// 「這一集沒有可播放的網址」 for a source that was in fact listing several qualities.
struct PlayResponse: Decodable, Sendable {
    let url: PlayURL
    /// IOS-POC-45H: the source's own subtitles, as a spider's play result lists them.
    let subs: [SourceSubtitle]
    /// IOS-POC-56: what `ParseJob` reads from a type-4 answer, as `SpiderPlayResponse` does.
    var parse = 0, jx = 0, playUrl = "", flag = ""

    enum CodingKeys: String, CodingKey { case url, subs, parse, jx, playUrl, flag }

    init(url: PlayURL) {
        self.url = url
        subs = []
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // W-250: an answer with only `playUrl` is still an answer (`prefixed(by:)`).
        url = try values.decodeIfPresent(PlayURL.self, forKey: .url) ?? PlayURL(values: [])
        subs = SourceSubtitle.list(in: values, forKey: .subs)
        parse = SpiderPlayResponse.flexibleInt(values, .parse)
        jx = SpiderPlayResponse.flexibleInt(values, .jx)
        playUrl = (try? values.decode(String.self, forKey: .playUrl)) ?? ""
        flag = (try? values.decode(String.self, forKey: .flag)) ?? ""
    }
}

/// IOS-POC-10K: same reason as `DrpyError` — without `LocalizedError` these reach the screen as
/// `(WebHTVCore.CMSClientError error 1.)`, which tells the viewer nothing at all.
public enum CMSClientError: Error, Equatable, LocalizedError {
    case unsupportedSiteType(Int)
    case invalidURL
    case invalidHTTPStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSiteType(let type): "這個來源的類型（type \(type)）不是內建 CMS 能驅動的。"
        case .invalidURL: "來源的位址無法解析成有效網址。"
        case .invalidHTTPStatus(let status): "來源回應 HTTP \(status)。"
        }
    }
}

public struct CMSClient: Sendable {
    public let site: Site
    /// W-277: the site detector's tests answer from a URLProtocol; everything else uses the shared session.
    let session: URLSession

    public init(site: Site, session: URLSession = .webHTV) throws {
        guard site.type == 0 || site.type == 1 || site.type == 4 else { throw CMSClientError.unsupportedSiteType(site.type) }
        self.site = site
        self.session = session
    }

    public func home(page: Int = 1) async throws -> CMSResponse {
        guard site.type == 4 else {
            // The ac=detail form is the only one carrying vod_pic, but it drops `class`, so the
            // categories come from a concurrent plain request rather than a second round trip.
            async let categories = request([])
            async let listing = request(listingQuery(categoryID: nil, page: page))
            let home = try await categories
            return CMSResponse(classes: home.classes, list: try await listing.list, filters: home.filters)
        }
        // A type-4 home without titles has the first category fill the poster grid; one with titles keeps
        // them, as Android shows them (W-249: 無水's 电影 lists nothing, its home lists 20).
        let categories = try await request([URLQueryItem(name: "filter", value: "true")])
        // Match what the caller will offer for browsing, so the listed category is the highlighted one.
        guard categories.list.isEmpty, let first = categories.firstListableCategory else { return categories }
        let listing = try await category(id: first.id, page: page)
        var response = CMSResponse(classes: categories.classes, list: listing.list, filters: categories.filters)
        response.listedCategoryID = first.id
        return response
    }

    /// Both type-1 and type-4 list a category with the same `t=` / `pg=` contract. `extend` is the
    /// chosen filter values, keyed as the home response's filter rows name them.
    public func category(id: String, page: Int = 1, extend: [String: String] = [:]) async throws -> CMSResponse {
        let query = listingQuery(categoryID: id, page: page) + filterQuery(extend)
        // Only the parameters this client adds are public: a configured api may carry its own key or token.
        let sent = query.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
        let url = try requestURL(query).absoluteString
        Self.log.info("[cms] category \(sent, privacy: .public) \(url, privacy: .private)")
        return try await request(query)
    }

    static let log = Logger(subsystem: "com.webhtv.ios.poc", category: "cms")
    /// The listing's own parameters: a filter row keyed like one of these would override the category or page.
    static let protocolNames: Set<String> = ["ac", "t", "pg", "f", "ids", "wd", "h", "at"]

    /// IOS-POC-62: a type-1 site's chosen filters, each as its own parameter and again as `f=<JSON>`,
    /// as TVBox sends them (`SourceViewModel` `.params(filterSelect)` + `f`). 创享 reads only the
    /// former; FongMi sends only the latter, so a server built for it still gets what it reads.
    /// IOS-POC-64: a type-4 site's go as one `ext`, FongMi's `Util.base64(JSON, URL_SAFE)`: base64url
    /// with its `=` kept, so no `+` reaches a server that would read it as a space.
    func filterQuery(_ extend: [String: String]) -> [URLQueryItem] {
        guard site.type == 1 || site.type == 4 else { return [] }
        // Inside type 4's `ext` a key cannot override the listing's own parameters.
        let chosen = extend.filter { !$0.value.isEmpty && (site.type == 4 || !Self.protocolNames.contains($0.key)) }
        guard !chosen.isEmpty,
              let json = try? JSONSerialization.data(withJSONObject: chosen, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return [] }
        if site.type == 4 {
            let ext = json.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            return [URLQueryItem(name: "ext", value: ext)]
        }
        return chosen.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "f", value: String(decoding: json, as: UTF8.self))]
    }

    /// `SiteApi.ac(int)`: XML sites want `videolist`, everything else `detail`. Both configured
    /// type-0 endpoints also accept `detail`, but `videolist` is what Android sends.
    var detailAction: String { site.type == 0 ? "videolist" : "detail" }

    /// A MacCMS listing omits the picture unless the detailed form is asked for, which is why type-1
    /// posters were blank. type-0 has the same split — the detailed form carries `<pic>` and drops
    /// `<class>`. A type-4 listing carries the picture either way, but drpyS answers a request without
    /// `ac` with its home (IOS-POC-64: every 枫林影视 category listed the same titles), and Android
    /// sends `ac=detail` to every type-4 site too (`SiteApi.ac`).
    func listingQuery(categoryID: String?, page: Int) -> [URLQueryItem] {
        var query = [URLQueryItem(name: "ac", value: detailAction)]
        if let categoryID { query.append(URLQueryItem(name: "t", value: categoryID)) }
        if categoryID != nil || page > 1 { query.append(URLQueryItem(name: "pg", value: String(page))) }
        return query
    }

    /// A type-4 episode may address a web page instead of media; `?play=` returns the playable URL.
    ///
    /// Answers a `PlayURL` rather than a `URL` because that field is a menu, not a string: a
    /// `vod_play_url` target is single-valued by construction, but a `?play=` response is free to
    /// list qualities and used to be discarded whole when it did.
    public func playbackURL(for episode: Episode, flag: String) async throws -> PlayURL? {
        try await playback(for: episode, flag: flag)?.url
    }

    /// The whole type-4 `?play=` answer: its subtitles (IOS-POC-45H) and its parse fields
    /// (IOS-POC-56). A direct address asks nothing, so it has neither.
    func playback(for episode: Episode, flag: String) async throws -> PlayResponse? {
        guard let direct = episode.mediaURL else { return nil }
        guard site.type == 4, !Self.isDirectMedia(direct) else { return PlayResponse(url: PlayURL(direct.absoluteString)) }
        let data = try await data(for: [URLQueryItem(name: "play", value: episode.url), URLQueryItem(name: "flag", value: flag)])
        return try? JSONDecoder().decode(PlayResponse.self, from: data)
    }

    // ponytail: path-extension heuristic; probe the content type only if a real site needs it.
    static func isDirectMedia(_ url: URL) -> Bool {
        ["m3u8", "mp4", "flv", "mkv", "ts", "mov", "mpd"].contains(url.pathExtension.lowercased())
    }

    public func search(_ keyword: String, page: Int = 1) async throws -> CMSResponse {
        var query = [URLQueryItem(name: "wd", value: keyword), URLQueryItem(name: "quick", value: "false"), URLQueryItem(name: "extend", value: "")]
        if site.type == 0 || site.type == 1 { query.append(URLQueryItem(name: "ac", value: detailAction)) }
        if page > 1 { query.append(URLQueryItem(name: "pg", value: String(page))) }
        return try await request(query)
    }

    public func detail(id: String) async throws -> Vod? {
        try await request([URLQueryItem(name: "ac", value: detailAction), URLQueryItem(name: "ids", value: id)]).list.first
    }

    func requestURL(_ query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(string: site.api) else { throw CMSClientError.invalidURL }
        // W-249: the site's `ext` travels whole as `extend`, replacing search's empty one (`SiteApi.call`).
        // shortcut: Android POSTs an `ext` over 1000 characters; none in use comes near, switch if one does.
        let added = site.rawExtJSON.isEmpty ? query
            : query.filter { $0.name != "extend" } + [URLQueryItem(name: "extend", value: site.rawExtJSON)]
        let names = Set(added.map(\.name))
        components.queryItems = (components.queryItems ?? []).filter { !names.contains($0.name) } + added
        guard let url = components.url else { throw CMSClientError.invalidURL }
        return url
    }

    private func data(for query: [URLQueryItem]) async throws -> Data {
        let url = try requestURL(query)
        let (data, response) = try await session.data(from: url)
        if let response = response as? HTTPURLResponse, !(200...299).contains(response.statusCode) {
            throw CMSClientError.invalidHTTPStatus(response.statusCode)
        }
        return data
    }

    private func request(_ query: [URLQueryItem]) async throws -> CMSResponse {
        let data = try await data(for: query)
        // The only structural difference between type-0 and the rest: the payload is XML.
        guard site.type != 0 else { return MacCMSXMLDecoder.decode(data) }
        return try JSONDecoder().decode(CMSResponse.self, from: data)
    }
}

private extension KeyedDecodingContainer {
    func decodeString(forKey key: Key) throws -> String {
        if let value = try? decode(String.self, forKey: key) { return value }
        return String(try decode(Int.self, forKey: key))
    }

    /// A display-only field: never throws, and an empty value falls through to `fallback`.
    func decodeText(forKey key: Key, orElse fallback: Key? = nil) -> String {
        let value = (try? decodeString(forKey: key)) ?? ""
        guard value.isEmpty, let fallback else { return value }
        return (try? decodeString(forKey: fallback)) ?? ""
    }
}
