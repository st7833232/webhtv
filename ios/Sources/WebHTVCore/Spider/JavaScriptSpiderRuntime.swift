import Foundation
import JavaScriptCore

/// Runs a CatVod spider that has been reimplemented in JavaScript.
///
/// Each instance owns its own `JSContext` on its own serial queue, so two sites driving the same
/// spider class share no globals, cookies or tokens — the isolation Android gets by constructing one
/// `Spider` per site. The queue is deliberately a plain `DispatchQueue`, not a Swift-concurrency
/// executor, because the host's HTTP is synchronous and blocking a cooperative thread would starve
/// the pool.
public final class JavaScriptSpiderRuntime: SpiderRuntime, @unchecked Sendable {
    private let queue: DispatchQueue
    private let context: JSContext
    private let spider: JSValue
    private let timeout: TimeInterval
    public let cookies: CookieJar
    private let trail: NetworkTrail
    /// IOS-POC-41A: what `init` could not fetch — a rule-engine site's rule file. Kept for the
    /// session: every later empty listing is explained by it.
    private var initFailure: SiteUnreachable?

    public init(name: String, script: String, prelude: String, storage: SpiderStorage,
                cookies: CookieJar = CookieJar(), session: URLSession = .webHTV,
                timeout: TimeInterval = 30) throws {
        queue = DispatchQueue(label: "webhtv.spider.\(name)")
        self.timeout = timeout
        self.cookies = cookies
        let trail = NetworkTrail()
        self.trail = trail
        guard let context = JSContext() else { throw SpiderError.scriptFailed("no JSContext") }
        self.context = context

        var thrown: String?
        context.exceptionHandler = { _, value in thrown = value?.toString() ?? "unknown" }
        CatVodHost.install(into: context, storage: storage, cookies: cookies, trail: trail, session: session)
        context.evaluateScript(prelude)
        if let thrown { throw SpiderError.scriptFailed("host.js: \(thrown)") }

        context.evaluateScript("var module = { exports: {} };")
        context.evaluateScript(script)
        if let thrown { throw SpiderError.scriptFailed("\(name): \(thrown)") }

        guard let exports = context.objectForKeyedSubscript("module")?.objectForKeyedSubscript("exports"),
              exports.isObject,
              // An empty object is the default `module.exports`, so a script that never assigned one
              // would otherwise load as a spider with no methods and fail only at the first call.
              let keys = context.objectForKeyedSubscript("Object")?
                  .invokeMethod("keys", withArguments: [exports])?.toArray(), !keys.isEmpty else {
            throw SpiderError.scriptFailed("\(name) did not assign module.exports")
        }
        spider = exports
    }

    /// Invokes a spider method and returns its result already serialised to text.
    ///
    /// `JSValue` never leaves `queue`: it is not `Sendable`, and Swift 6 rejects sending one across
    /// the continuation. Serialising inside the queue is also what the ABI wanted anyway — every
    /// `Spider.java` method is text in, text out — so the conversion moved here rather than a
    /// wrapper being invented to carry the value out.
    private func text(_ method: String, _ arguments: [any Sendable]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                trail.reset()
                let outcome = Result { try invoke(method, arguments) }
                if method == "init" { initFailure = trail.first }
                // IOS-POC-41A: a spider turns a failed fetch into an empty page (`XBPQ.js`'s `fetch` is
                // `.body || ''`), so an empty listing with a failed request behind it says why.
                if case .success(let text) = outcome, Self.isEmptyListing(text, method: method),
                   let failure = trail.first ?? initFailure {
                    continuation.resume(throwing: failure)
                } else {
                    continuation.resume(with: outcome)
                }
            }
        }
    }

    /// Runs on `queue`.
    private func invoke(_ method: String, _ arguments: [Any]) throws -> String {
        guard let function = spider.objectForKeyedSubscript(method), !function.isUndefined else {
            throw SpiderError.methodMissing(method)
        }
        var thrown: String?
        context.exceptionHandler = { _, value in thrown = value?.toString() ?? "unknown" }
        // invokeMethod, not function.call: a spider is an object and may keep state on
        // `this` between calls, exactly as the Java original keeps instance fields.
        let result = spider.invokeMethod(method, withArguments: arguments)
        if let thrown { throw SpiderError.scriptFailed("\(method): \(thrown)") }
        // A spider may return a JSON string, like the Java original, or a plain object,
        // which is far more natural to write in JavaScript. Both arrive as the same JSON.
        guard let value = result.map(settled) else { return "" }
        if let failure = value.error { throw SpiderError.scriptFailed("\(method): \(failure)") }
        guard let result = value.value, !result.isUndefined, !result.isNull else { return "" }
        if result.isString { return result.toString() ?? "" }
        return context.objectForKeyedSubscript("JSON")?
            .invokeMethod("stringify", withArguments: [result])?.toString() ?? ""
    }

    /// A home with neither categories nor titles, or a category page with no titles. Only these two
    /// listings explain themselves: an empty search or detail is an ordinary answer.
    private static func isEmptyListing(_ text: String, method: String) -> Bool {
        guard method == "homeContent" || method == "categoryContent" else { return false }
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        let noTitles = (object?["list"] as? [Any])?.isEmpty ?? true
        let noClasses = (object?["class"] as? [Any])?.isEmpty ?? true
        return noTitles && (method == "categoryContent" || noClasses)
    }

    /// Settles a promise a spider handed back, so an `async` method reaches the ABI as its value.
    ///
    /// IOS-POC-10T. drpy2 contains **no `async` at all**, which is why this was never needed and why
    /// its absence went unnoticed: a CatVod JS spider like `麻豆.min.js` writes every method
    /// `async`, `invokeMethod` returned the promise itself, and `JSON.stringify` turned it into
    /// `{}` — thirteen methods answering nothing, with no error anywhere.
    ///
    /// There is no run loop to pump and none is needed. `CatVodHost`'s HTTP is **synchronous**, so a
    /// spider's promise has no real suspension point; JavaScriptCore drains its microtask queue when
    /// a native→JS call unwinds, so by the time the handler below is attached the promise has
    /// normally already settled and the handler runs inside that same `evaluateScript`. Measured:
    /// zero extra passes needed. The bounded loop is insurance for a chain that adds a further hop,
    /// **not** a way to wait on real I/O — a spider that genuinely suspends will return empty rather
    /// than block this queue forever.
    private func settled(_ value: JSValue) -> (value: JSValue?, error: String?) {
        guard value.isObject, value.hasProperty("then") else { return (value, nil) }
        context.setObject(value, forKeyedSubscript: "__pending" as NSString)
        context.evaluateScript("""
        var __settled = 0, __value, __reason;
        __pending.then(function (v) { __settled = 1; __value = v; },
                       function (e) { __settled = 2; __reason = String(e && e.message || e); });
        """)
        var passes = 0
        while context.objectForKeyedSubscript("__settled")?.toInt32() == 0, passes < 8 {
            context.evaluateScript("0;")
            passes += 1
        }
        let state = context.objectForKeyedSubscript("__settled")?.toInt32() ?? 0
        defer { context.evaluateScript("__pending = __value = __reason = undefined;") }
        switch state {
        case 1: return (context.objectForKeyedSubscript("__value"), nil)
        case 2: return (nil, context.objectForKeyedSubscript("__reason")?.toString() ?? "rejected")
        // Never observed, and deliberately not an error: a promise that has not settled after the
        // microtask queue is empty is waiting on something this runtime cannot provide, and an
        // empty answer is what every other unimplemented method here returns.
        default: return (nil, nil)
        }
    }

    public func initialize(extend: String) async throws { _ = try await text("init", [extend]) }
    public func homeContent(filter: Bool) async throws -> String { try await text("homeContent", [filter]) }
    public func homeVideoContent() async throws -> String {
        (try? await text("homeVideoContent", [])) ?? ""
    }
    public func categoryContent(tid: String, page: String, filter: Bool, extend: [String: String]) async throws -> String {
        try await text("categoryContent", [tid, page, filter, extend])
    }
    public func detailContent(ids: [String]) async throws -> String { try await text("detailContent", [ids]) }
    public func searchContent(key: String, quick: Bool, page: String) async throws -> String {
        try await text("searchContent", [key, quick, page])
    }
    public func playerContent(flag: String, id: String, vipFlags: [String]) async throws -> String {
        try await text("playerContent", [flag, id, vipFlags])
    }
    public func liveContent(url: String) async throws -> String { (try? await text("liveContent", [url])) ?? "" }
    // `JSON.stringify(true)` is "true", so the text path already carries a boolean out of the
    // context — no second helper is needed to keep JSValue off the continuation.
    public func isVideoFormat(url: String) async throws -> Bool {
        (try? await text("isVideoFormat", [url])) == "true"
    }
    public func manualVideoCheck() async throws -> Bool {
        (try? await text("manualVideoCheck", [])) == "true"
    }
    public func action(_ action: String) async throws -> String { (try? await text("action", [action])) ?? "" }
    public func destroy() async { _ = try? await text("destroy", []) }
}
