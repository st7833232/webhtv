import Foundation
import Testing
@testable import WebHTVCore

/// W-338: the platform-neutral half of the embedded-JVM route. The JVM itself only exists in the
/// iOS app, so the transport is a stub here; the Simulator run drives the real one.

private func site(_ json: String) throws -> Site {
    try JSONDecoder().decode(Site.self, from: Data(json.utf8))
}

private let origin = URL(string: "https://config.example/base/wang-movie.json")!

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [[String: Any]] = []
    var reply: (([String: Any]) -> String) = { _ in #"{"result":"{}"}"# }

    func transport() -> JarSpiderSupport.Transport {
        { [self] json in
            let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
            lock.withLock { items.append(object) }
            return reply(object)
        }
    }

    var requests: [[String: Any]] { lock.withLock { items } }
}

private func defaults(enabled: Bool) -> UserDefaults {
    let suite = UserDefaults(suiteName: "W338-\(UUID().uuidString)")!
    suite.set(enabled, forKey: JarSpiderSupport.enabledKey)
    return suite
}

/// Serialized: `JarSpiderSupport.transport` is process-global, the seam the app installs into.
@Suite(.serialized) struct W338JarRuntimeTests {
    let unported = #"{"key":"j","name":"j","type":3,"api":"csp_W338Sample","jar":"./jar/sample.jar"}"#

    @Test func switchOffOrNoJVMKeepsTheSiteHidden() throws {
        let target = try site(unported)
        JarSpiderSupport.transport = nil
        #expect(CSPSourceResolver(source: .remote(origin), defaults: defaults(enabled: true)).canResolve(target) == false)
        JarSpiderSupport.transport = Recorder().transport()
        defer { JarSpiderSupport.transport = nil }
        #expect(CSPSourceResolver(source: .remote(origin), defaults: defaults(enabled: false)).canResolve(target) == false)
    }

    @Test func switchOnListsAnUnportedJarSiteOnlyFromARemoteConfig() throws {
        JarSpiderSupport.transport = Recorder().transport()
        defer { JarSpiderSupport.transport = nil }
        let on = defaults(enabled: true)
        #expect(CSPSourceResolver(source: .remote(origin), defaults: on).canResolve(try site(unported)))
        // An imported file has no origin to fetch a JAR from.
        #expect(CSPSourceResolver(source: .importedFile, defaults: on).canResolve(try site(unported)) == false)
    }

    @Test func aJarFoundNotAllowedStopsBeingListed() throws {
        JarSpiderSupport.transport = Recorder().transport()
        defer { JarSpiderSupport.transport = nil }
        let on = defaults(enabled: true)
        on.set(["https://config.example/base/jar/sample.jar": String(repeating: "0", count: 64)],
               forKey: JarSpiderSupport.verdictKey)
        #expect(CSPSourceResolver(source: .remote(origin), defaults: on).canResolve(try site(unported)) == false)
    }

    @Test func runtimeSendsLoadThenOneCallPerMethod() async throws {
        let recorder = Recorder()
        let runtime = JarSpiderRuntime(transport: recorder.transport(), siteKey: "j", jar: URL(fileURLWithPath: "/tmp/a.jar"),
                                       sha256: "abc", className: "csp_W338Sample", root: URL(fileURLWithPath: "/tmp/root"))
        try await runtime.initialize(extend: "https://fake")
        _ = try await runtime.categoryContent(tid: "1", page: "2", filter: true, extend: ["area": "x"])
        _ = try await runtime.detailContent(ids: ["101"])
        let sent = recorder.requests
        #expect(sent.count == 3)
        #expect(sent[0]["op"] as? String == "load")
        #expect(sent[0]["class"] as? String == "csp_W338Sample")
        #expect(sent[0]["ext"] as? String == "https://fake")
        #expect(sent[0]["root"] as? String == "/tmp/root/abc")
        #expect(sent[1]["method"] as? String == "categoryContent")
        #expect((sent[1]["args"] as? [Any])?.count == 4)
        #expect(sent.allSatisfy { $0["key"] as? String == "j" })
        #expect(((sent[2]["args"] as? [Any])?.first as? [String]) == ["101"])
    }

    @Test func aJavaExceptionSurfacesAsAnError() async throws {
        let recorder = Recorder()
        recorder.reply = { _ in #"{"error":"java.lang.IllegalStateException: HTTP 404 /home.json"}"# }
        let runtime = JarSpiderRuntime(transport: recorder.transport(), siteKey: "j", jar: URL(fileURLWithPath: "/tmp/a.jar"),
                                       sha256: "abc", className: "csp_W338Sample", root: URL(fileURLWithPath: "/tmp/root"))
        await #expect(throws: JarSpiderSupport.Failure.self) { _ = try await runtime.homeContent(filter: false) }
    }
}
