import Foundation
import WebKit

/// What a URL turns out to be when asked for its first bytes.
public enum MediaKind: Sendable {
    /// Bytes that are not a web page — a playlist, a container, anything playable.
    case media
    /// An HTML document. A player page, not a stream.
    case page
    /// Unreachable, or an answer too ambiguous to judge.
    case unknown
}

/// One external timed-text track observed while a web player page is being sniffed.
///
/// A <track> element supplies the useful metadata directly. XHR/fetch discovery may only know the
/// URL, so name/language/format can be empty and SourceSubtitles falls back to its normal detection.
public struct SniffedSubtitle: Sendable, Equatable {
    public let url: URL
    public let name: String
    public let language: String
    public let format: String
    public let isDefault: Bool

    public init(url: URL, name: String = "", language: String = "", format: String = "",
                isDefault: Bool = false) {
        self.url = url
        self.name = name
        self.language = language
        self.format = format
        self.isDefault = isDefault
    }
}

/// What a player-page sniff discovered. HLS master-playlist subtitle renditions remain part of the
/// media URL itself and are exposed by AVPlayer/mpv as embedded tracks; this list is only for
/// out-of-band subtitle resources the web page declares or requests separately.
public struct MediaSniffResult: Sendable, Equatable {
    public let mediaURL: URL
    public let subtitles: [SniffedSubtitle]
    /// IOS-POC-56: the frame that asked for the stream — a parse service's page, which is what a
    /// browser would have sent as the `Referer`. Nil when the address was read without a web view.
    public let frameURL: URL?

    public init(mediaURL: URL, subtitles: [SniffedSubtitle] = [], frameURL: URL? = nil) {
        self.mediaURL = mediaURL
        self.subtitles = subtitles
        self.frameURL = frameURL
    }
}

/// Classifies a URL by fetching its first bytes.
///
/// Exists because the extension heuristic cuts both ways: `…/share/<id>` is a player page with no
/// extension, and `…/play/e0R98E7b` is a real stream with no extension either. Guessing from the
/// path alone would either miss the pages or send every extensionless stream through the sniffer
/// and add seconds to playback that already worked.
public enum MediaProbe {
    /// `headers` are the ones the source says the stream needs. Probing without them reports a
    /// referer-checked CDN's 403 as `.unknown`, which reads as "dead media" when the stream is fine.
    public static func classify(_ url: URL, headers: [String: String] = [:],
                                session: URLSession = .webHTV) async -> MediaKind {
        var request = URLRequest(url: url)
        // A range request keeps this cheap on a large file, and is how a player opens one anyway.
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        do {
            // **Read the head and stop** (IOS-POC-15D). A server that ignores `Range` answers 200 with
            // the whole file, and reading the whole body to look at 64 bytes of it would download an
            // entire episode — in the background, during playback, whenever the next episode is
            // pre-resolved. The task is cancelled as soon as the head is in.
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code) else { return .unknown }
            let type = ((response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if type.contains("text/html") { return .page }
            // Enough for the HTML markers below, and nothing more.
            let data = try await bytes.prefix(64).reduce(into: Data()) { $0.append($1) }
            let head = String(decoding: data, as: UTF8.self).lowercased()
            if head.contains("<html") || head.contains("<!doc") || head.contains("<script") { return .page }
            return data.isEmpty ? .unknown : .media
        } catch {
            return .unknown
        }
    }
}

/// Loads a player page off-screen and reports the first media URL it requests.
///
/// **Why a JavaScript hook and not request interception.** Android's sniffer overrides
/// `WebViewClient.shouldInterceptRequest`, which sees every subresource request. `WKWebView` has no
/// equivalent: `WKNavigationDelegate` only sees navigations, and `WKURLSchemeHandler` cannot be
/// registered for http(s). So the only route is to hook the APIs a player uses — `XMLHttpRequest`,
/// `fetch`, and the `src` of media elements — and have the page report them back.
///
/// That makes this **best effort, not a guarantee**: a player that gets its stream inside a Worker,
/// through WASM, or from a source this hook does not cover will not be caught. It recovers the
/// common cases (hls.js and friends go through XHR/fetch; native players set a `src`) and returns
/// nil otherwise so the caller can fall back rather than hang.
@MainActor
public final class MediaSniffer {
    public static let shared = MediaSniffer()

    /// Extensions and fragments that mark a request as the stream itself. `video/tos` is in here
    /// because the rule files list it — some CDNs serve media from a path rather than a file name.
    nonisolated public static let defaultKeywords = [".m3u8", ".mp4", ".flv", ".mkv", ".ts?", "video/tos", "/videoplayback"]
    /// Fragments that look like a hit but never are.
    nonisolated public static let defaultExclusions = [".html", ".css", ".js?", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".ico", ".woff"]

    private var collector: Collector?
    /// W-356: counts the sniffs that replace the one in flight (every sniff not waiting its turn).
    private var newest = 0

    /// Set by a caller that runs sniffs side by side — the source check (IOS-POC-43), eight sites at
    /// once — so its sniffs wait for the one in flight instead of cancelling it. Cancelling made
    /// every sniff but the last come back empty, and the check recorded those sites as unplayable.
    ///
    /// A plain `TaskLocal`, not `@TaskLocal`: the macro's `$` storage is main-actor isolated like the
    /// rest of this type, which Xcode 26.6 rejects — the 0.1.50 (51) release build failed on it.
    nonisolated public static let waitsForTurn = TaskLocal(wrappedValue: false)
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// The **active configuration's** ad rules, or nil for none (IOS-POC-5S-1).
    ///
    /// Set when a configuration is adopted and cleared when it has no `ads`, so switching source
    /// A → B → A can never leave A's rules on B's web view: the property carries one list at a time
    /// and its identity is derived from the rules themselves.
    ///
    /// **This is the only web view these rules ever reach.** They are added to the `Collector`'s own
    /// `WKWebViewConfiguration`, which is built per sniff and thrown away with it — not to the
    /// WebHome bridge's web view, not to any shared configuration, and not to a process-wide default.
    public var adBlockList: AdBlockList? {
        didSet { if adBlockList != oldValue { compiled = nil } }
    }

    /// The **active configuration's** sniffer rules, or nil for none (IOS-POC-5S-3).
    ///
    /// Set from the same seam that sets `adBlockList`, and for the same reason: the rules belong to
    /// whichever configuration is loaded, so switching A → B → A must rebuild them rather than
    /// inherit them. A plain value with no cache behind it, so there is nothing that *could* be
    /// left behind — and nil means no rule lookup happens at all, which is byte-for-byte the
    /// behaviour this sniffer had before this stage.
    ///
    /// **These reach the sniffer's own web view and nothing else.** The `script` entries are
    /// evaluated on the `Collector`'s per-sniff `WKWebView`; they never touch the WebHome bridge's
    /// web view, any shared `WKWebViewConfiguration`, or a process-wide default.
    public var snifferRules: SnifferRules?

    /// The last compiled list, kept so a sniff does not recompile the same rules every time.
    /// Cleared whenever `adBlockList` changes, which is what stops a stale list surviving a switch.
    /// Internal rather than private so a test can assert that clearing actually happens — the whole
    /// point of configuration-scoped rules is that A → B → A never runs B's list on A's web view.
    var compiled: WKContentRuleList?

    public init() {}

    /// Compiles the active list once, and answers nil for every reason that should mean
    /// "no blocking" rather than "no sniffing": no list, or a compile this build cannot do.
    ///
    /// A compile failure is deliberately not an error. The sniffer's job is to find a stream; losing
    /// the ad rules costs some wasted requests, while refusing to sniff would cost the source.
    /// ponytail: a compiled list stays in `WKContentRuleListStore` after the configuration that
    /// needed it is gone, so the store grows by one entry per distinct `ads` set ever seen. That is
    /// a few kilobytes per configuration and it is what makes switching back free, so it is left
    /// alone; sweep `getAvailableIdentifiers` for the `webhtv-ads-` prefix if a user ever
    /// accumulates enough configurations for it to matter.
    private func contentRules() async -> WKContentRuleList? {
        guard let adBlockList else { return nil }
        if let compiled { return compiled }
        let store = WKContentRuleListStore.default()
        let list = try? await store?.compileContentRuleList(forIdentifier: adBlockList.identifier,
                                                            encodedContentRuleList: adBlockList.json)
        // W-357: the configuration may have changed during the compile; its `didSet` already cleared
        // `compiled`, so A's rules are neither kept for B nor used by this sniff.
        guard self.adBlockList == adBlockList else { return nil }
        compiled = list
        return list
    }

    /// The same compile the sniffer performs, reachable from a test. Exists because the caching is
    /// the part that can be wrong, and it is unobservable from `sniff` without a network.
    func compiledRulesForTesting() async -> WKContentRuleList? { await contentRules() }

    /// Whether a URL the page mentioned is the stream itself.
    ///
    /// One predicate, two callers: the JavaScript hook's reports and the query-string check below.
    /// They used to be able to disagree, which is the kind of drift that makes a sniffer behave
    /// differently depending on which way it found the same URL.
    nonisolated static func isCandidate(_ value: String) -> Bool {
        let lower = value.lowercased()
        guard lower.hasPrefix("http") else { return false }
        guard defaultKeywords.contains(where: { lower.contains($0.lowercased()) }) else { return false }
        return !defaultExclusions.contains(where: { lower.contains($0.lowercased()) })
    }

    /// The stream a wrapper page carries in its own query string.
    ///
    /// A player page frequently *is* the address: `…/vip/?url=https://cdn/…/index.m3u8` hands the
    /// stream over in plain sight, and 去看吧 resolves to exactly that shape (IOS-POC-6B). Reading
    /// it needs no web view, no injected hook and no timeout — which also means this path cannot be
    /// missed the way a hook can when a player fetches inside a Worker.
    ///
    /// Only an absolute http(s) value that passes the same candidate test is taken, so a `?poster=`
    /// or a relative `?next=` is left alone.
    nonisolated public static func embeddedMedia(in page: URL) -> URL? {
        guard let items = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems else {
            return nil
        }
        for item in items {
            guard let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  isCandidate(value),
                  let url = URL(string: value) else { continue }
            return url
        }
        return nil
    }

    /// The stream a URL stands for: itself, or the one its query string names.
    ///
    /// Applied wherever a candidate is accepted, because a wrapper matches the keyword test on the
    /// strength of the very address it is wrapping — `…/vip/?url=…/index.m3u8` contains `.m3u8`, so
    /// the hook reports the wrapper and the player is handed a page. One level only: a doubly
    /// wrapped address has never been seen, and unwrapping blindly could walk somewhere unintended.
    nonisolated static func unwrapped(_ url: URL) -> URL {
        embeddedMedia(in: url) ?? url
    }

    /// Returns the first URL the page requests that passes `isCandidate`, or nil on timeout.
    ///
    /// Serialised on the main actor, so two sniffs never share a web view. `referer` is set because
    /// a player page commonly refuses to load its stream without one.
    public func sniff(
        page: URL,
        referer: String? = nil,
        timeout: Duration = .seconds(12)
    ) async -> URL? {
        await sniffResult(page: page, referer: referer, timeout: timeout,
                          captureSubtitles: false, subtitleGrace: .milliseconds(0))?.mediaURL
    }

    /// Resolves the first playable URL and, for a short grace period, keeps the same web view alive
    /// long enough to collect external subtitle tracks the page declares or requests alongside it.
    ///
    /// The grace only exists on this API. Legacy `sniff()` still finishes on the first media match,
    /// so source-health checks and other callers do not pay extra latency.
    ///
    /// `headers` (IOS-POC-56) are what a parse service's page is opened with — Android's
    /// `CustomWebView.checkHeader`: a `User-Agent` becomes the web view's, the rest go on the request.
    public func sniffWithSubtitles(
        page: URL,
        referer: String? = nil,
        headers: [String: String] = [:],
        timeout: Duration = .seconds(12),
        subtitleGrace: Duration = .milliseconds(250)
    ) async -> MediaSniffResult? {
        await sniffResult(page: page, referer: referer, headers: headers, timeout: timeout,
                          captureSubtitles: true, subtitleGrace: subtitleGrace)
    }

    private func sniffResult(
        page: URL,
        referer: String?,
        headers: [String: String] = [:],
        timeout: Duration,
        captureSubtitles: Bool,
        subtitleGrace: Duration
    ) async -> MediaSniffResult? {
        if let embedded = Self.embeddedMedia(in: page) {
            return MediaSniffResult(mediaURL: embedded)
        }

        // W-374: a caller that has already given up — a prefetch that 下一集 or the end-of-episode
        // handoff cut off, still running on — must not take the place of the sniff running now,
        // which is likely the live resolve that replaced it. Checked again after the compile below.
        if Task.isCancelled { return nil }
        let queued = Self.waitsForTurn.get()
        if !queued {
            newest += 1
            collector?.cancel()
        }
        let turn = newest
        let rules = await contentRules()
        if Task.isCancelled { return nil }
        // W-356: a newer sniff that started while this one waited on the compile replaces it, as it
        // would have replaced a running one. Numbered before the wait, so the one called last wins
        // whichever compile is answered first; and what took its place during the wait — a queued
        // sniff — is cancelled now, with nothing awaited between this and taking its place.
        if !queued {
            if turn != newest { return nil }
            collector?.cancel()
        }
        while queued, collector != nil { await withCheckedContinuation { waiting.append($0) } }
        let collector = Collector(rules: rules, ruleset: snifferRules,
                                  captureSubtitles: captureSubtitles, subtitleGrace: subtitleGrace)
        self.collector = collector
        defer {
            if self.collector === collector { self.collector = nil }
            if !waiting.isEmpty { waiting.removeFirst().resume() }
        }
        // IOS-POC-56: a caller that gives up — a parse that another service already answered, a
        // play that was abandoned — ends its sniff now rather than at the timeout.
        return await withTaskCancellationHandler {
            await collector.run(page: page, referer: referer, headers: headers, timeout: timeout)
        } onCancel: {
            Task { @MainActor in collector.cancel() }
        }
    }

    /// Owns one web view and one continuation for the duration of a single sniff.
    @MainActor
    private final class Collector: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private var webView: WKWebView?
        private var continuation: CheckedContinuation<MediaSniffResult?, Never>?
        private var timeoutTask: Task<Void, Never>?
        private var finishTask: Task<Void, Never>?
        private var mediaURL: URL?
        private var frameURL: URL?
        private var subtitles = [SniffedSubtitle]()
        private var subtitleIndexes = [String: Int]()

        /// `rules` is the active configuration's ad blocker, or nil for none.
        private let rules: WKContentRuleList?
        /// The active configuration's sniffer rules (IOS-POC-5S-3), or nil for none.
        private let ruleset: SnifferRules?
        private let captureSubtitles: Bool
        private let subtitleGrace: Duration
        private static let maximumCapturedSubtitles = 16

        init(rules: WKContentRuleList?, ruleset: SnifferRules?,
             captureSubtitles: Bool, subtitleGrace: Duration) {
            self.rules = rules
            self.ruleset = ruleset
            self.captureSubtitles = captureSubtitles
            self.subtitleGrace = subtitleGrace
        }

        func run(page: URL, referer: String?, headers: [String: String],
                 timeout: Duration) async -> MediaSniffResult? {
            // Cancelled before it started: nothing to load.
            if Task.isCancelled { return nil }
            return await withCheckedContinuation { (continuation: CheckedContinuation<MediaSniffResult?, Never>) in
                self.continuation = continuation

                let configuration = WKWebViewConfiguration()
                // The ad rules, on this sniff's own configuration and nowhere else.
                if let rules { configuration.userContentController.add(rules) }
                configuration.userContentController.add(self, name: Self.channel)
                configuration.userContentController.addUserScript(
                    WKUserScript(source: Self.hook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
                )
                #if os(iOS)
                // Sniffing must not start playing anything or take over the audio session; the page
                // only has to *request* the stream for the hook to see it.
                configuration.allowsInlineMediaPlayback = true
                configuration.mediaTypesRequiringUserActionForPlayback = .all
                #endif

                let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 300),
                                        configuration: configuration)
                webView.navigationDelegate = self
                self.webView = webView

                timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    self?.finishCurrent()
                }

                var request = URLRequest(url: page)
                if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
                for (name, value) in headers {
                    if name.caseInsensitiveCompare("User-Agent") == .orderedSame { webView.customUserAgent = value }
                    else { request.setValue(value, forHTTPHeaderField: name) }
                }
                webView.load(request)
            }
        }

        func cancel() { finish(with: nil) }

        private func finishCurrent() {
            guard let mediaURL else { finish(with: nil); return }
            finish(with: MediaSniffResult(mediaURL: mediaURL, subtitles: subtitles, frameURL: frameURL))
        }

        private func finish(with result: MediaSniffResult?) {
            guard let continuation else { return }
            self.continuation = nil
            timeoutTask?.cancel()
            timeoutTask = nil
            finishTask?.cancel()
            finishTask = nil
            webView?.stopLoading()
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.channel)
            webView?.navigationDelegate = nil
            webView = nil
            continuation.resume(returning: result)
        }

        private func acceptMedia(_ raw: String, frame: URL? = nil) {
            let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidate.lowercased().hasPrefix("http") else { return }
            switch ruleset?.verdict(for: candidate) ?? .undecided {
            case .notVideo:
                return
            case .video:
                break
            case .undecided:
                guard MediaSniffer.isCandidate(candidate) else { return }
            }
            guard let url = URL(string: candidate) else { return }
            let resolved = MediaSniffer.unwrapped(url)
            guard mediaURL == nil else { return }
            mediaURL = resolved
            frameURL = frame
            guard captureSubtitles else { finishCurrent(); return }
            finishTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: self?.subtitleGrace ?? .milliseconds(0))
                guard !Task.isCancelled else { return }
                self?.finishCurrent()
            }
        }

        private func acceptSubtitle(_ raw: String, name: String, language: String,
                                    format: String, isDefault: Bool) {
            guard captureSubtitles else { return }
            let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: candidate),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
            let key = url.absoluteString
            let inferred: String
            switch url.pathExtension.lowercased() {
            case "vtt": inferred = "text/vtt"
            case "srt": inferred = "application/x-subrip"
            case "ass", "ssa": inferred = "text/x-ssa"
            default: inferred = ""
            }
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanLanguage = language.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanFormat = format.trimmingCharacters(in: .whitespacesAndNewlines)
            if let index = subtitleIndexes[key] {
                let old = subtitles[index]
                subtitles[index] = SniffedSubtitle(
                    url: url,
                    name: old.name.isEmpty ? cleanName : old.name,
                    language: old.language.isEmpty ? cleanLanguage : old.language,
                    format: old.format.isEmpty ? (cleanFormat.isEmpty ? inferred : cleanFormat) : old.format,
                    isDefault: old.isDefault || isDefault)
                return
            }
            guard subtitles.count < Self.maximumCapturedSubtitles else { return }
            subtitleIndexes[key] = subtitles.count
            subtitles.append(SniffedSubtitle(
                url: url, name: cleanName, language: cleanLanguage,
                format: cleanFormat.isEmpty ? inferred : cleanFormat, isDefault: isDefault))
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let frame = message.frameInfo.request.url
            if let raw = message.body as? String {
                acceptMedia(raw, frame: frame)
                return
            }
            guard let body = message.body as? [String: Any],
                  let raw = body["url"] as? String else { return }
            if (body["kind"] as? String) == "subtitle" {
                acceptSubtitle(raw,
                               name: body["name"] as? String ?? "",
                               language: body["language"] as? String ?? "",
                               format: body["format"] as? String ?? "",
                               isDefault: body["default"] as? Bool ?? false)
            } else {
                acceptMedia(raw, frame: frame)
            }
        }

        /// `CustomWebView.onPageFinished` — evaluate the matched rule's `script` entries
        /// (IOS-POC-5S-3).
        ///
        /// **The rule is selected by the page's own address**, not by any candidate. Android calls
        /// `Sniffer.getScript(Uri.parse(url))` here with the page it just finished, while
        /// `isVideoFormat` selects by each subresource; swapping them would inject the wrong page's
        /// scripts.
        ///
        /// **`evaluateJavaScript`, deliberately not `WKUserScript`.** A user script added to the
        /// content controller persists for the life of the web view and would re-run — and stack up
        /// — on every navigation. Android evaluates once per finished page, and this is the same
        /// shape: one-shot, and the `Collector`'s web view is built per sniff and thrown away with
        /// it, so nothing can accumulate across sniffs either.
        ///
        /// Sequential, because Android chains each `evaluateJavascript` in the previous one's
        /// completion handler — the two measured scripts are both a `.click()` on an element the one
        /// before it may have revealed. Failures are ignored the way Android ignores its result.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let page = webView.url, let ruleset else { return }
            let scripts = ruleset.script(for: page)
            guard !scripts.isEmpty else { return }
            Task { @MainActor [weak self] in
                for script in scripts {
                    guard let live = self?.webView, self?.continuation != nil else { return }
                    _ = try? await live.evaluateJavaScript(script)
                }
            }
        }

        /// A page that fails to load will never report anything, so stop waiting for the timeout.
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finishCurrent()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finishCurrent()
        }

        private static let channel = "webhtvSniff"

        /// Injected at document start into every frame. Reports candidate URLs; Swift does the
        /// matching, so this stays the same for every site and rule set.
        private static let hook = """
        (function () {
          'use strict';
          var seenMedia = Object.create(null);

          function absolute(value) {
            if (!value) return '';
            var url = String(value);
            if (url.indexOf('blob:') === 0 || url.indexOf('data:') === 0) return '';
            try { return new URL(url, location.href).href; } catch (e) { return ''; }
          }

          function post(body) {
            try { window.webkit.messageHandlers.\(channel).postMessage(body); } catch (e) {}
          }

          function subtitleFormat(url) {
            var path = '';
            try { path = new URL(url).pathname.toLowerCase(); } catch (e) { return ''; }
            if (/\\.vtt$/.test(path)) return 'text/vtt';
            if (/\\.srt$/.test(path)) return 'application/x-subrip';
            if (/\\.(ass|ssa)$/.test(path)) return 'text/x-ssa';
            return '';
          }

          function reportSubtitle(value, meta) {
            var url = absolute(value);
            if (!url) return;
            meta = meta || {};
            post({
              kind: 'subtitle',
              url: url,
              name: meta.name || '',
              language: meta.language || '',
              format: meta.format || subtitleFormat(url),
              default: !!meta.default
            });
          }

          function reportMedia(value) {
            var url = absolute(value);
            if (!url || seenMedia[url]) return;
            seenMedia[url] = 1;
            post({ kind: 'media', url: url });
          }

          function reportRequest(value) {
            var url = absolute(value);
            if (!url) return;
            if (subtitleFormat(url)) reportSubtitle(url, {});
            else reportMedia(url);
          }

          function reportTrack(track, override) {
            if (!track) return;
            var kind = String(track.getAttribute('kind') || track.kind || 'subtitles').toLowerCase();
            if (kind !== 'subtitles' && kind !== 'captions' && kind !== '') return;
            var src = override || track.getAttribute('src') || track.src;
            reportSubtitle(src, {
              name: track.getAttribute('label') || track.label || '',
              language: track.getAttribute('srclang') || track.srclang || '',
              format: subtitleFormat(absolute(src)),
              default: track.hasAttribute('default') || !!track.default
            });
          }

          var open = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function (method, url) {
            reportRequest(url);
            return open.apply(this, arguments);
          };

          var fetcher = window.fetch;
          if (fetcher) {
            window.fetch = function (input) {
              reportRequest(typeof input === 'string' ? input : (input && input.url));
              return fetcher.apply(this, arguments);
            };
          }

          // `src` is declared on HTMLMediaElement, not on HTMLVideoElement or HTMLAudioElement
          // (WebIDL puts an attribute on the prototype of the interface that declares it), so
          // that is where a video's or audio's `src` setter is hooked (IOS-POC-5G-1).
          ['HTMLMediaElement', 'HTMLSourceElement'].forEach(function (name) {
            var type = window[name];
            if (!type) return;
            var descriptor = Object.getOwnPropertyDescriptor(type.prototype, 'src');
            if (!descriptor || !descriptor.set) return;
            Object.defineProperty(type.prototype, 'src', {
              get: function () { return descriptor.get ? descriptor.get.call(this) : ''; },
              set: function (value) { reportMedia(value); return descriptor.set.call(this, value); },
              configurable: true
            });
          });

          var trackType = window.HTMLTrackElement;
          if (trackType) {
            var trackDescriptor = Object.getOwnPropertyDescriptor(trackType.prototype, 'src');
            if (trackDescriptor && trackDescriptor.set) {
              Object.defineProperty(trackType.prototype, 'src', {
                get: function () { return trackDescriptor.get ? trackDescriptor.get.call(this) : ''; },
                set: function (value) {
                  var result = trackDescriptor.set.call(this, value);
                  reportTrack(this, value);
                  return result;
                },
                configurable: true
              });
            }
          }

          function scan(root) {
            var nodes = (root.querySelectorAll ? root.querySelectorAll('video,audio,source,track') : []);
            for (var i = 0; i < nodes.length; i++) {
              if (nodes[i].tagName === 'TRACK') reportTrack(nodes[i]);
              else reportMedia(nodes[i].getAttribute('src') || nodes[i].src);
            }
          }

          if (window.MutationObserver) {
            new MutationObserver(function (records) {
              for (var i = 0; i < records.length; i++) {
                var record = records[i];
                if (record.type === 'attributes') {
                  if (record.target.tagName === 'TRACK') reportTrack(record.target);
                  else if (record.attributeName === 'src') reportMedia(record.target.getAttribute('src'));
                  continue;
                }
                for (var j = 0; j < record.addedNodes.length; j++) {
                  var node = record.addedNodes[j];
                  if (node.nodeType !== 1) continue;
                  if (node.tagName === 'TRACK') reportTrack(node);
                  else if (/^(VIDEO|AUDIO|SOURCE)$/.test(node.tagName)) reportMedia(node.getAttribute('src') || node.src);
                  scan(node);
                }
              }
            }).observe(document, { childList: true, subtree: true, attributes: true,
                                   attributeFilter: ['src', 'label', 'srclang', 'kind', 'default'] });
          }

          document.addEventListener('DOMContentLoaded', function () { scan(document); });
          scan(document);
        })();
        """
    }
}
