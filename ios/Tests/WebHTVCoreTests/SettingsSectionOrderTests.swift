import Foundation
import Testing
@testable import WebHTVCore

// W-352: the viewer drags the settings page's sections into their own order. Each test is one way a
// stored order can disagree with the sections this build has.

private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "SettingsSectionOrderTests-\(UUID().uuidString)")!
}

@Test func nothingStoredIsTodaysOrder() {
    // A viewer who never reordered must see exactly the 0.1.122 page.
    #expect(SettingsSectionOrder(defaults: freshDefaults()).sections == [
        .appearance, .player, .speed, .contentSource, .savedSources, .configSource, .adSkip, .youtube, .jarRuntime,
        .translation, .offline, .storage, .subtitles, .developer, .spiderTool,
    ])
}

@Test func aStoredOrderSurvivesTheNextLaunch() {
    let defaults = freshDefaults()
    var order = SettingsSection.allCases
    order.insert(order.remove(at: order.firstIndex(of: .spiderTool)!), at: 0)
    SettingsSectionOrder(defaults: defaults).set(order)
    // Read through a new value, as the next launch would.
    #expect(SettingsSectionOrder(defaults: defaults).sections == order)
}

@Test func aSectionTheStoredOrderLacksGoesToItsDefaultPlace() {
    // Stored by an older build without `youtube`, and reordered: it follows `adSkip`, as by default.
    var stored = SettingsSection.allCases.filter { $0 != .youtube }.map(\.rawValue)
    stored.swapAt(0, stored.count - 1)
    let order = SettingsSection.merge(stored)
    #expect(order.count == SettingsSection.allCases.count)
    #expect(order[order.firstIndex(of: .adSkip)! + 1] == .youtube)
    // With nothing before it by default, a missing first section goes first.
    #expect(SettingsSection.merge(["speed", "player"]).prefix(2) == [.appearance, .speed])
}

@Test func removedAndRepeatedIdsAreIgnored() {
    let order = SettingsSection.merge(["spiderTool", "removedSection", "appearance", "spiderTool", ""])
    #expect(order.first == .spiderTool)
    #expect(order[1] == .appearance)
    #expect(order.count == SettingsSection.allCases.count)
    #expect(Set(order).count == order.count)
}

/// W-365: 0.1.125 had no JAR runtime and stored the order without `jarRuntime`. With the runtime back,
/// that order holds and the section returns to its default place, right after `youtube`.
@Test func anOrderSavedWithoutTheJarRuntimeSectionGetsItBackAfterYouTube() {
    let defaults = freshDefaults()
    let saved = ["spiderTool", "appearance", "player", "speed", "contentSource", "savedSources", "configSource",
                 "adSkip", "youtube", "translation", "offline", "storage", "subtitles", "developer"]
    defaults.set(saved, forKey: SettingsSectionOrder.key)
    let sections = SettingsSectionOrder(defaults: defaults).sections
    var expected = saved
    expected.insert("jarRuntime", at: saved.firstIndex(of: "youtube")! + 1)
    #expect(sections.map(\.rawValue) == expected)
}

@Test func resetGoesBackToTodaysOrder() {
    let defaults = freshDefaults()
    let preference = SettingsSectionOrder(defaults: defaults)
    preference.set(SettingsSection.allCases.reversed())
    preference.reset()
    #expect(preference.sections == SettingsSection.allCases)
    #expect(defaults.object(forKey: SettingsSectionOrder.key) == nil)
}
