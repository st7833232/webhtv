import Foundation
import Testing
@testable import WebHTVCore

// W-350: a row the viewer removed must not come back from a playback that was already open when it
// was removed (the closed player stays loaded and backgrounding saves it again; the 5 s sampler;
// PiP), while opening the title again lists it again.

private func scratchStore() throws -> WatchHistoryStore {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("watch-history-w350-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return WatchHistoryStore(directory: directory)
}

private func watched(_ vodId: String, on sourceID: String?, position: Double = 60_000) -> WatchHistory {
    var record = WatchHistory(key: WatchHistory.key(siteID: "site", vodId: vodId),
                              siteKey: "s", siteName: "站", vodId: vodId, vodName: "片",
                              vodPic: "", vodFlag: "線路①", vodRemarks: "01",
                              episodeUrl: "https://a/\(vodId).m3u8", quality: "",
                              position: position, duration: 1_200_000)
    record.sourceID = sourceID
    return record
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Test func aRemovedRowIsNotWrittenBackByThePlaybackThatWasOpen() async throws {
    let store = try scratchStore()
    let opened = t0
    await store.save(watched("a", on: "cfg"), openedAt: opened, now: t0.addingTimeInterval(5))
    await store.remove(key: WatchHistory.key(siteID: "site", vodId: "a"), for: "cfg",
                       now: t0.addingTimeInterval(20))

    // The same playback saves again: closed-but-loaded player going to the background, sampler, PiP.
    await store.save(watched("a", on: "cfg", position: 90_000), openedAt: opened, now: t0.addingTimeInterval(25))
    #expect(await store.records(for: "cfg").isEmpty)
}

@Test func openingTheTitleAgainListsItAgain() async throws {
    let store = try scratchStore()
    await store.save(watched("a", on: "cfg"), openedAt: t0, now: t0.addingTimeInterval(5))
    await store.remove(key: WatchHistory.key(siteID: "site", vodId: "a"), for: "cfg",
                       now: t0.addingTimeInterval(20))

    await store.save(watched("a", on: "cfg"), openedAt: t0.addingTimeInterval(30), now: t0.addingTimeInterval(35))
    #expect(await store.records(for: "cfg").map(\.vodId) == ["a"])
}

@Test func clearingTheListBlocksEveryOpenPlaybackOfIt() async throws {
    let store = try scratchStore()
    await store.save(watched("a", on: "cfg"), openedAt: t0, now: t0.addingTimeInterval(1))
    await store.save(watched("old", on: nil), openedAt: t0, now: t0.addingTimeInterval(2))
    await store.clear(for: "cfg", now: t0.addingTimeInterval(10))

    await store.save(watched("a", on: "cfg"), openedAt: t0, now: t0.addingTimeInterval(15))
    // A record from before sources were separable is hidden, not deleted; saving it again from the
    // open playback must not list it again either.
    await store.save(watched("old", on: "cfg"), openedAt: t0, now: t0.addingTimeInterval(16))
    await store.save(watched("old", on: nil), openedAt: t0, now: t0.addingTimeInterval(17))
    #expect(await store.records(for: "cfg").isEmpty)
}

@Test func removingOnOneConfigurationDoesNotBlockAnother() async throws {
    let store = try scratchStore()
    await store.save(watched("a", on: "cfgA"), openedAt: t0, now: t0.addingTimeInterval(1))
    await store.remove(key: WatchHistory.key(siteID: "site", vodId: "a"), for: "cfgA",
                       now: t0.addingTimeInterval(10))

    // The same title playing under another configuration, opened before the removal.
    await store.save(watched("a", on: "cfgB"), openedAt: t0, now: t0.addingTimeInterval(15))
    #expect(await store.records(for: "cfgB").map(\.vodId) == ["a"])
    #expect(await store.records(for: "cfgA").isEmpty)
}
