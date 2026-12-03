import Foundation

/// W-352: the settings page's sections, in today's order. Its cases are the ids the viewer's order is
/// stored by, so a raw value never changes once released; a new section gets a new case placed where it
/// should appear for a viewer who never reordered.
public enum SettingsSection: String, CaseIterable, Sendable {
    // W-362: `jarRuntime` (the JAR runtime's switch, shipped in 0.1.120 to 0.1.124) is gone with the runtime;
    // an order saved with it is merged like any unknown id, so the id is never reused.
    case appearance, player, speed, contentSource, savedSources, configSource, adSkip, youtube,
         translation, offline, storage, subtitles, developer, spiderTool

    /// The stored ids turned into a full order: unknown and repeated ids are dropped (first one wins), and a
    /// section the stored order lacks goes right after the nearest section that precedes it by default.
    public static func merge(_ stored: [String]) -> [SettingsSection] {
        var order: [SettingsSection] = []
        for id in stored {
            if let section = SettingsSection(rawValue: id), !order.contains(section) { order.append(section) }
        }
        for (index, section) in allCases.enumerated() where !order.contains(section) {
            let after = allCases[..<index].reversed().lazy.compactMap { order.firstIndex(of: $0) }.first
            order.insert(section, at: after.map { $0 + 1 } ?? 0)
        }
        return order
    }
}

/// W-352: the viewer's order of the settings page's sections. Nothing stored is today's order.
public struct SettingsSectionOrder: Sendable {
    public static let key = "webhtv.settings.sectionOrder"

    private nonisolated(unsafe) let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var sections: [SettingsSection] {
        SettingsSection.merge(defaults.stringArray(forKey: Self.key) ?? [])
    }

    public func set(_ sections: [SettingsSection]) {
        defaults.set(sections.map(\.rawValue), forKey: Self.key)
    }

    /// 恢復預設順序: forgets the order, so a section added later lands at its default place too.
    public func reset() { defaults.removeObject(forKey: Self.key) }
}
