import Foundation
import WebHTVCore

#if WEBHTV_JVM
import Darwin

// W-338: the embedded JVM (OpenJDK Zero, interpreter only) and its C bridge live in
// libwebhtvjvm.a, linked only when third_party/jvm-ios is present (JarRuntime.xcconfig).
@_silgen_name("webhtv_jvm_start")
private func jvmStart(_ home: UnsafePointer<CChar>, _ classPath: UnsafePointer<CChar>, _ tmp: UnsafePointer<CChar>,
                      _ heapMegabytes: Int, _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
@_silgen_name("webhtv_jvm_request")
private func jvmRequest(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("webhtv_jvm_set_http")
private func jvmSetHTTP(_ fn: @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?)

/// Installs the JAR route into core. The JVM itself starts on first use, never at launch.
enum JarBoot {
    static func install() {
        jvmSetHTTP { request in
            strdup(JarSpiderSupport.http(request.map { String(cString: $0) } ?? ""))
        }
        JarSpiderSupport.transport = { json in await JVMWorker.shared.run(json) }
    }

    /// W-338 device check, no network needed: start the JVM, convert and load the bundled sample
    /// DEX JAR (the same allow-listed bytes the Simulator run used), call one method that does
    /// not fetch, and report timings and memory. This is what the user runs on the iPhone.
    static func selfCheck() async -> String {
        guard let sample = Bundle.main.url(forResource: "w338-sample", withExtension: "jar", subdirectory: "jarhost"),
              let data = try? Data(contentsOf: sample) else { return "找不到內附樣本 JAR" }
        let sha = DrpyEngine.digest(data)
        guard JarSpiderSupport.allowedJarSHA256.contains(sha) else { return "樣本 JAR 雜湊不在白名單：\(sha.prefix(12))" }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("jar-runtime")
        let jar = caches.appendingPathComponent("jars/\(sha).jar")
        try? FileManager.default.createDirectory(at: jar.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: jar.path) { try? data.write(to: jar) }
        let runtime = JarSpiderRuntime(transport: { await JVMWorker.shared.run($0) }, siteKey: "w338-selfcheck", jar: jar,
                                       sha256: sha, className: "csp_W338Sample", root: caches.appendingPathComponent("data"))
        let before = footprintMB()
        let started = DispatchTime.now()
        do {
            try await runtime.initialize(extend: "https://127.0.0.1:9")
            let loaded = DispatchTime.now()
            let play = try await runtime.playerContent(flag: "測試線路", id: "https://example.invalid/w338.m3u8", vipFlags: [])
            let ok = play.contains("w338.m3u8") && play.contains("\"parse\":0")
            return "\(ok ? "通過" : "結果不符：\(play)")｜JVM 啟動＋轉換＋載入 \(JVMWorker.ms(started, loaded)) ms，呼叫 \(JVMWorker.ms(loaded, .now())) ms｜記憶體 \(Int(before)) → \(Int(footprintMB())) MB｜\(JVMWorker.shared.startReport)"
        } catch {
            return "失敗：\(error.localizedDescription)｜\(JVMWorker.shared.startReport)"
        }
    }

    /// The process's physical footprint, what jetsam counts.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}

/// One long-lived thread with a large stack owns every JVM call: Zero interprets on the native
/// stack, and a dispatch thread's 512 KB is not enough for a deep spider.
// 192 MB heap: W-340 measured DEX conversion of a real JAR needing ≥160 MB.
// shortcut: one worker serialises all JAR sites; a second worker per JAR is stage 1+ if searches queue.
final class JVMWorker: Thread, @unchecked Sendable {
    static let shared: JVMWorker = {
        let worker = JVMWorker()
        worker.stackSize = 16 << 20
        worker.name = "webhtv.jvm"
        worker.start()
        return worker
    }()

    private let condition = NSCondition()
    private var jobs: [(String, CheckedContinuation<String, Never>)] = []
    private var started = false
    private var startFailure: String?
    /// "JVM 啟動 N ms" once the JVM has started, for the self-check line.
    private(set) var startReport = "JVM 尚未啟動"

    // shortcut: no per-call timeout — a spider stuck in Java holds the worker and every later JAR
    // call waits; stage 1 adds a deadline that fails the call and discards that JAR's loader.
    func run(_ json: String) async -> String {
        await withCheckedContinuation { continuation in
            condition.lock()
            jobs.append((json, continuation))
            condition.signal()
            condition.unlock()
        }
    }

    override func main() {
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let (json, continuation) = jobs.removeFirst()
            condition.unlock()
            continuation.resume(returning: handle(json))
        }
    }

    private func handle(_ json: String) -> String {
        if !started { boot() }
        if let startFailure { return Self.error(startFailure) }
        let began = DispatchTime.now()
        let reply = json.withCString { jvmRequest($0) }.map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? Self.error("no reply")
        let op = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]).flatMap { $0["method"] ?? $0["op"] } ?? "?"
        print("[jar] \(op) \(Self.ms(since: began)) ms footprint \(Int(JarBoot.footprintMB())) MB")
        return reply
    }

    private func boot() {
        started = true
        guard let resources = Bundle.main.resourceURL else { startFailure = "no bundle"; return }
        // A static iOS JVM fixes java.home at <bundle>/lib whatever this says (os_bsd.cpp); kept consistent.
        let home = resources.appendingPathComponent("lib").path
        let host = resources.appendingPathComponent("jarhost")
        let jars = ((try? FileManager.default.contentsOfDirectory(atPath: host.path)) ?? [])
            // The sample JAR is data for the self-check, not host code.
            .filter { $0.hasSuffix(".jar") && $0 != "w338-sample.jar" }.sorted().map { host.appendingPathComponent($0).path }
        var error: UnsafeMutablePointer<CChar>?
        let before = JarBoot.footprintMB()
        let began = DispatchTime.now()
        let status = jvmStart(home, jars.joined(separator: ":"), NSTemporaryDirectory(), 192, &error)
        if status != 0 {
            startFailure = error.map { String(cString: $0) } ?? "JVM did not start"
            free(error)
        }
        startReport = status == 0 ? "其中 JVM 啟動 \(Self.ms(since: began)) ms" : "JVM 啟動失敗：\(startFailure ?? "")"
        print("[jar] jvm start \(status == 0 ? "ok" : "failed: \(startFailure ?? "")") \(Self.ms(since: began)) ms footprint \(Int(before)) -> \(Int(JarBoot.footprintMB())) MB")
    }

    private static func ms(since start: DispatchTime) -> Int { ms(start, .now()) }

    static func ms(_ start: DispatchTime, _ end: DispatchTime) -> Int {
        Int((end.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
    }

    private static func error(_ message: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
#else
/// This build has no JVM (third_party/jvm-ios absent): the JAR route stays uninstalled.
enum JarBoot {
    static func install() {}
}
#endif
