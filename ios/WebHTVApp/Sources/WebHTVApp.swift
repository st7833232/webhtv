import AVKit
import AudioToolbox
import CoreMedia
import Network
import Combine
import os
import SwiftUI
// IOS-POC-32 D. Weakly linked (OTHER_LDFLAGS): the app still starts on iOS 17.0, which lacks it.
@preconcurrency import Translation
import UIKit
import UniformTypeIdentifiers
import WebHTVCore
import WebKit

// IOS-UI-A: Cinematic Minimal visual system. Playback, source, favourite and download logic stay unchanged.
private let appBackground = Color(uiColor: UIColor { traits in
    traits.userInterfaceStyle == .light ? .systemGroupedBackground : UIColor(red: 0.018, green: 0.026, blue: 0.045, alpha: 1)
})
private let appSurface = Color(uiColor: UIColor { traits in
    traits.userInterfaceStyle == .light ? .secondarySystemGroupedBackground : UIColor(red: 0.040, green: 0.058, blue: 0.086, alpha: 1)
})
private let appRaisedSurface = Color(uiColor: UIColor { traits in
    traits.userInterfaceStyle == .light ? .tertiarySystemGroupedBackground : UIColor(red: 0.060, green: 0.082, blue: 0.116, alpha: 1)
})
private let appAccent = Color(uiColor: UIColor { traits in
    traits.userInterfaceStyle == .light ? UIColor(red: 0, green: 0.36, blue: 0.78, alpha: 1) : UIColor(red: 0.105, green: 0.515, blue: 1, alpha: 1)
})
private let appStroke = Color(uiColor: .separator).opacity(0.45)
private let appAppearanceKey = "appAppearance"

private enum AppAppearance: String, CaseIterable, Identifiable {
    case dark, light
    var id: String { rawValue }
    var title: String { self == .dark ? "深色" : "淺色" }
    var scheme: ColorScheme { self == .dark ? .dark : .light }
}
private let selectedSiteKey = "selectedSiteKey"
/// IOS-POC-19: `[ConfigSource.identity: SiteSelection.token]`, the site each source was left on.
private let siteBySourceKey = "selectedSiteBySource"
private let configSourceURLKey = "configSourceURL"
private let configUpdatedAtKey = "configUpdatedAt"

@main
struct WebHTVApp: App {
    @AppStorage(appAppearanceKey) private var appearance = AppAppearance.dark
    /// IOS-POC-47: the download session's background events.
    @UIApplicationDelegateAdaptor(OfflineAppDelegate.self) private var offlineDelegate

    init() {
        // IOS-POC-10H. Picture in Picture will not start without an active `.playback` session,
        // and it is also what lets audio continue when the app is not in front. Failing here is
        // not fatal — playback still works, PiP simply will not arm — so it is reported rather
        // than trapped.
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("[audio] session unavailable: \(error.localizedDescription)")
        }
        // IOS-POC-10M. IOS-POC-10L stopped this app caching HTTP responses, which leaves whatever
        // the old configuration already wrote sitting in `Cache.db` — read by nothing, deletable
        // by nobody short of reinstalling the app. Clearing it here hands that back rather than
        // making it the viewer's problem. After the first launch it is a no-op, because nothing
        // writes there any more. Only this app's own cache is touched; the sandbox sees to that.
        URLCache.shared.removeAllCachedResponses()
        // IOS-POC-45: online subtitles live for one playback session only. A crash or a force quit
        // skips that session's own cleanup, so what a previous run left is removed here — only this
        // feature's session folders in the app's temporary directory, before any player can open.
        let staleSubtitles = SubtitleSessionCache.removeStaleSessions()
        if staleSubtitles > 0 { print("[subtitle] removed \(staleSubtitles) stale session folder(s)") }
        // W-243: likewise the next episode's fetched seconds a crash or a force quit left behind.
        try? FileManager.default.removeItem(at: NextEpisodePrefetch.root)
        // IOS-POC-47: offline downloads — their records, a delete a crash interrupted, and the
        // transfers the background session kept going — before any screen asks about them.
        Task { @MainActor in
            await offlineLibrary.connect(OfflineDownloads.manager)
            // IOS-POC-52 (F32): a retry that must resolve its episode waits for the configuration.
            await OfflineDownloads.manager.setResolver({ asset in await OfflineAppContext.resolve(asset) },
                                                       ready: { await MainActor.run { OfflineAppContext.shared.loaded } })
            // W-268: a download from the loopback proxy goes to this launch's proxy, to its own site's spider.
            await OfflineDownloads.manager.setLocalProxy { siteID in await OfflineAppContext.localProxy(siteID) }
            // IOS-POC-52 (F13): before the launch finishes an auto-delete a crash interrupted.
            await OfflineDownloads.manager.setAutoDeleteEnabled(OfflineDownloadPreferences().autoDeleteAfterWatching)
            await OfflineDownloads.manager.start()
            // IOS-POC-49: a download queued under an earlier 行動網路 setting follows today's.
            await OfflineDownloads.manager.setAllowsCellular(OfflineDownloadPreferences().allowsCellular)
            // IOS-POC-52 (F10): back in the foreground, what a suspension cost a download is sent again.
            _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                       queue: .main) { _ in
                Task { await OfflineDownloads.manager.resubmitRunning() }
            }
        }
        // Says out loud whether PiP can arm at all. The simulator does not implement it, so an
        // absent PiP button there is the platform rather than a defect — and without this line
        // that is a guess every time somebody looks.
        print("[pip] supported \(AVPictureInPictureController.isPictureInPictureSupported())")

        // IOS-POC-7F: start the interpreter and say what came up. Debug-only for now — the Spider
        // runtime will own initialisation once it exists, and nothing in a Release build needs
        // CPython until it does.
        // IOS-POC-7H: hand core the interpreter it cannot build for itself. Until this runs, a
        // Python site is not offered at all, which is why it happens before any view exists.
        PythonSpiderSupport.makeRuntime = { script, siteKey in
            try PythonSpiderRuntime(script: script, siteKey: siteKey)
        }
        // IOS-POC-32 C: the Simplified → Taiwan Traditional dictionaries, parsed off the main thread.
        // A screen drawn before they arrive shows the source's text and is redrawn once they have.
        Task { await TaiwanDisplay.shared.load() }
        #if DEBUG
        print("[python] boot \(PythonBoot.start())")
        Task {
            print("[python] selfcheck \(await PythonBoot.selfCheck())")
            // IOS-POC-7J: give the configuration a moment to land, then drive a real source.
            try? await Task.sleep(for: .seconds(6))
            print("[python] survey \(await PythonLiveCheck.survey())")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ConfigView()
                .preferredColorScheme(appearance.scheme)
                .tint(appAccent)
        }
    }
}

private struct ConfigView: View {
    @ObservedObject private var favoritesModel = favoriteLibrary
    @ObservedObject private var followsModel = followCenter
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    @State private var sites = [Site]()
    /// IOS-POC-59: the configuration's live lists, adopted with its sites so the two never describe different ones.
    @State private var lives = [LiveSource]()
    @State private var selectedSiteID: Site.ID?
    @State private var selectedTab = 0
    @State private var mountedTabs: Set<Int> = [0]
    @State private var keyboardVisible = false
    @State private var homeTopRequest = 0
    /// W-260: bumped when the scripts in force change, so the listing on screen loads again.
    @State private var scriptRevision = 0
    @State private var libraryNavigation = TabReturnActions()
    @State private var settingsNavigation = TabReturnActions()
    @State private var error: String?
    /// W-311: what adding or refreshing a multi-depot list did, shown once.
    @State private var depotNotice: String?
    @State private var importing = false
    /// The remote-URL prompt, which the empty state needs as much as the settings page does.
    @State private var askingRemote = false
    @State private var remoteText = ""
    @State private var remoteName = ""

    @State private var source = ConfigSource.importedFile
    /// IOS-POC-10D: the named sources the viewer kept. The active one is `source`; this is the
    /// list they can come back to without retyping an address.
    @State private var saved = SavedSourceList()
    /// W-277: sites added on this device by address, per configuration source (W-275 §4.4, user choice 1b).
    @State private var localSites = LocalSiteStore()
    @State private var updatedAt: Date?
    @State private var refreshing = false
    /// What the compatibility pack is doing, shown in settings so a refused pack is visible rather
    /// than silent. Empty means no row: no compatibility pack, the normal state (W-138).
    @State private var packStatus = ""
    /// IOS-POC-61 S3: the official pack that runs (`nil`: none, so no spider since S5), the last check's sentence, and
    /// one busy flag every way in shares — settings, the banner, the all-spider screen — so two never run at once.
    @State private var officialPack: OfficialSpiderPack?
    /// S5: the installed pack has been read at launch. The site list waits for it (nothing is bundled), so until then
    /// a spinner stands in for every screen that depends on it — never a wrong site, a banner or 尚未載入設定.
    @State private var officialLoaded = false
    @State private var spiderToolNote = ""
    @State private var spiderToolReleaseNotes: [RuntimePackReleaseNote] = []
    @State private var spiderToolCheckedAt: Date?
    @State private var spiderToolOutcome: RuntimePackUpdater.Outcome?
    @State private var spiderToolBusy = false
    /// Installed while the player was open; applied when it closes.
    @State private var officialPending = false
    /// Sites of this configuration the 爬蟲工具 would bring (`sitesNeedingSpiderTool`): the banner's count, what
    /// tells "a configuration that only waits for the tool" from "no configuration" when `sites` is empty, and what
    /// a favourite or history row on one of them says (W-143).
    @State private var waitingSites = [Site]()
    private var needSpiderTool: Int { waitingSites.count }

    // iOS 26+ uses a native-tab-free host. Retain each tab after the first visit,
    // preserving its navigation, search results, and scroll offset.
    @ViewBuilder private func retainedTab<Content: View>(
        _ tab: Int, @ViewBuilder content: () -> Content
    ) -> some View {
        if mountedTabs.contains(tab) || selectedTab == tab {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(selectedTab == tab ? 1 : 0)
                .allowsHitTesting(selectedTab == tab)
                .accessibilityHidden(selectedTab != tab)
                // W-331: a retained tab never re-appears, so pages that reload on entry key on this.
                .environment(\.isSelectedTab, selectedTab == tab)
        }
    }

    @ViewBuilder private func appTab(_ tab: Int) -> some View {
        switch tab {
        case 0:
            Group {
                if sites.isEmpty {
                    SpiderToolNeededView(count: needSpiderTool, note: spiderToolNote, busy: spiderToolBusy,
                                         onDownload: checkSpiderTool)
                } else {
                    HomeView(sites: sites, selectedSiteID: pickedSite, source: source,
                             topRequest: homeTopRequest, lives: lives, scriptRevision: scriptRevision)
                }
            }
        case 3:
            AggregateSearchView(sites: sites, source: source)
        case 1:
            NavigationStack {
                LibraryView(sites: sites, source: source, waiting: waitingSites, spiderToolBusy: spiderToolBusy,
                            onDownloadSpiderTool: checkSpiderTool)
            }
            // W-377: another configuration source is another library. The tab starts again from its root
            // — a detail page of the old source is not left open — and favourites, history and follows
            // load for the new source, which no page's own reload covered.
            .id(source.identity)
            .environment(\.tabReturnActions, libraryNavigation)
        case 4:
            NavigationStack {
                OfflineDownloadsView()
            }
        case 2:
            NavigationStack {
                SettingsView(
                    sites: sites,
                    selectedSiteID: pickedSite,
                    source: source,
                    updatedAt: updatedAt,
                    refreshing: refreshing,
                    packStatus: packStatus,
                    spiderToolStatus: SpiderToolText.status(of: officialPack),
                    spiderToolNote: spiderToolNote,
                    spiderToolReleaseNotes: spiderToolReleaseNotes,
                    spiderToolCheckedAt: spiderToolCheckedAt,
                    spiderToolBusy: spiderToolBusy,
                    onCheckSpiderTool: checkSpiderTool,
                    onResetSpiderTool: resetSpiderTool,
                    onImport: { importing = true },
                    onAskRemote: {
                        remoteText = ""
                        remoteName = ""
                        askingRemote = true
                    },
                    onRefresh: { Task { await refreshRemote() } },
                    onPythonUpdated: { scriptRevision += 1 },
                    onOpenHome: { selectedTab = 0 },
                    saved: saved,
                    onUseSaved: { entry in use(entry) },
                    onRename: { entry, name in rename(entry, to: name) },
                    onForget: { entry in forget(entry) },
                    onRefreshDepot: { url in Task { await load(remote: url, showHome: false) } },
                    onRenameDepot: { id, name in
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        saved.renameDepot(id: id, to: trimmed)
                        persistSaved()
                    },
                    localSites: localSites.sites(for: source.identity),
                    onAddLocal: { site in changeLocalSites { $0.upsert(site, for: source.identity) } },
                    onRenameLocal: { key, name in changeLocalSites { $0.rename(key: key, to: name, for: source.identity) } },
                    onRemoveLocal: { key in changeLocalSites { $0.remove(key: key, for: source.identity) } }
                )
            }
            .environment(\.tabReturnActions, settingsNavigation)
        default:
            EmptyView()
        }
    }

    var body: some View {
        Group {
            if !officialLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).appWallpaper()
            } else if sites.isEmpty && needSpiderTool == 0 {
                NavigationStack {
                    CompatContentUnavailableView(
                        "尚未載入設定",
                        systemImage: "play.rectangle.on.rectangle",
                        description: Text("匯入 wang-movie.json，或直接貼上它的 HTTPS 網址。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .appWallpaper()
                    .navigationTitle("WebHTV")
                    // Both ways in, because the settings page that offers the URL lives inside the
                    // tab bar, and the tab bar only exists once a configuration has loaded. A fresh
                    // install could otherwise only ever import a file — found on the first
                    // real-device run, IOS-POC-8A.
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("使用網址") { askingRemote = true }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("匯入設定") { importing = true }
                        }
                    }
                    .appNavigationBar()
                }
            } else {
                VStack(spacing: 0) {
                // iOS 26 may reserve a hidden system tab-bar height. Combined with our
                // custom bar, that clips the poster grid and leaves a blank band.
                Group {
                    if #available(iOS 26.0, *) {
                        ZStack {
                            retainedTab(0) { appTab(0) }
                            retainedTab(3) { appTab(3) }
                            retainedTab(1) { appTab(1) }
                            retainedTab(4) { appTab(4) }
                            retainedTab(2) { appTab(2) }
                        }
                        .onChangeCompat(of: selectedTab, initial: true) { _, tab in
                            mountedTabs.insert(tab)
                        }
                    } else {
                        TabView(selection: $selectedTab) {
                            appTab(0)
                                .modifier(PlatformTabBarVisibility())
                                .tag(0)
                                .tabItem { Label("首頁", systemImage: "play.rectangle.fill") }
                            appTab(3)
                                .modifier(PlatformTabBarVisibility())
                                .tag(3)
                                .tabItem { Label("搜尋", systemImage: "magnifyingglass") }
                            appTab(1)
                                .modifier(PlatformTabBarVisibility())
                                .tag(1)
                                .tabItem { Label("片庫", systemImage: "rectangle.stack.fill") }
                                .badge(followCenter.unseenTitles(sourceID: source.identity))
                            appTab(4)
                                .modifier(PlatformTabBarVisibility())
                                .tag(4)
                                .tabItem { Label("下載", systemImage: "arrow.down.circle") }
                            appTab(2)
                                .modifier(PlatformTabBarVisibility())
                                .tag(2)
                                .tabItem { Label("設定", systemImage: "gearshape.fill") }
                        }
                        .modifier(PlatformTabBarVisibility())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // A sibling reserves actual height even when the native TabView does not pass an
                // outer safeAreaInset through to its navigation/scroll containers (iOS 27).
                    VStack(spacing: 0) {
                        // Reserve real space above the bar so Undo stays reachable at large text sizes.
                        if let offer = favoriteLibrary.undoOffer, !favoriteLibrary.playerOpen {
                            FavoriteUndoBanner(offer: offer).padding(.vertical, 8)
                        }
                        if selectedTab == 0, needSpiderTool > 0, !sites.isEmpty, !keyboardVisible {
                            SpiderToolBanner(count: needSpiderTool, busy: spiderToolBusy, onDownload: checkSpiderTool)
                                .padding(.vertical, 8)
                        }
                        // iOS 16: keep the system TabView bar only; its hide preference is not reliable there.
                        // iOS 17+: use the existing Cinematic bar with the system bar hidden.
                        if #available(iOS 17.0, *), !keyboardVisible {
                            CinematicTabBar(selection: selectedTab, onSelect: selectTab,
                                            badges: [1: followCenter.unseenTitles(sourceID: source.identity)])
                        }
                    }
                }
                .appWallpaper()
            }
        }
        .appWallpaper()
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        // IOS-POC-47: a retried download resolves its episode against the configuration loaded now.
        .onChangeCompat(of: sites.map(\.id), initial: true) { OfflineAppContext.shared.sites = sites }
        .onChangeCompat(of: source, initial: true) { OfflineAppContext.shared.source = source }
        // IOS-POC-48: favourites learn which configuration is loaded, under which name.
        .onChangeCompat(of: sites.map(\.id), initial: true) { adoptFavoriteContext() }
        .onChangeCompat(of: source) { adoptFavoriteContext() }
        .onChangeCompat(of: saved) { adoptFavoriteContext() }
        // C17: what was installed while the player was open is applied the moment it closes.
        .onChangeCompat(of: favoriteLibrary.playerOpen) { _, open in
            guard !open, officialPending else { return }
            Self.spiderToolLog.notice("player closed")
            Task {
                await applyOfficialPack()
                if let outcome = spiderToolOutcome {
                    spiderToolNote = SpiderToolText.result(of: outcome, scripts: officialPack?.scripts.count ?? 0, playing: false)
                }
            }
        }
        .task {
            let launch = Date()
            // S5 (W-141 M-1): nothing is bundled, so the installed pack is read before the site list — listing first
            // (W-131) would open on another site and flash the banner until it arrived. No player can be open yet, so
            // nothing is deferred. Never the network.
            await RuntimePackStore.shared.removeStaging()
            await loadOfficialPack()
            // W-260: the cached compatibility pack is in force before the first listing, which otherwise ran on the
            // official scripts until a pull to refresh. A disk read the launch already did, only earlier.
            if let pack = await SpiderPackStore.shared.installedPack() { packStatus = Self.describe(pack) }
            restore()
            Self.spiderToolLog.notice("site list ready \(Int(Date().timeIntervalSince(launch) * 1000)) ms after launch, \(officialPack.map { "\($0.version) seq \($0.generation.sequence)" } ?? "no pack", privacy: .public)")
            // W-313 review F-1: the follows are on screen right away — the bell, the 片庫 count — not only once
            // the first round has run behind the network work below. A disk read, not waited for.
            Task { await followCenter.reload() }
            await WatchHistoryStore.shared.migrateSiteIdentities(in: sites)
            // IOS-POC-52 (F32): the saved configuration is in; queued retries may resolve now.
            OfflineAppContext.shared.markLoaded(sites: sites, source: source)
            // Every launch re-fetches a remote configuration, so the app opens on the current one
            // rather than on whatever happened to be cached.
            await refreshRemote(quiet: true)
            await refreshSpiderPack()
            // W-313 §4.3: after launch has settled, never in its way.
            try? await Task.sleep(for: .seconds(3))
            await followCenter.check(sites: sites, source: source, waiting: waitingSites, forced: false)
        }
        // W-313: back in the app, a round when the last one is 30 minutes old (`FollowCenter.check`).
        .onChangeCompat(of: scenePhase) { _, phase in
            // The launch round goes first, after launch has settled; only later returns start one here.
            guard phase == .active, !sites.isEmpty else { return }
            if selectedTab == 0, let site = sites.first(where: { $0.id == selectedSiteID }) ?? sites.first,
               site.isPythonSpider {
                let currentSource = source
                Task {
                    let changed = await SpiderSessionStore.shared.refreshPythonIfNeeded(
                        site: site, resolver: CSPSourceResolver(source: currentSource))
                    if changed, source.identity == currentSource.identity, selectedTab == 0,
                       (selectedSiteID ?? sites.first?.id) == site.id {
                        scriptRevision += 1
                    }
                }
            }
            if followCenter.hasChecked {
                Task { await followCenter.check(sites: sites, source: source, waiting: waitingSites, forced: false) }
            }
        }
        .alert("加入設定來源", isPresented: $askingRemote) {
            TextField("名稱", text: $remoteName)
            TextField("https://…/wang-movie.json", text: $remoteText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("載入") { useRemote(remoteText, named: remoteName) }
            Button("取消", role: .cancel) {}
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): Task { await load(url) }
            case .failure(let error): self.error = error.localizedDescription
            }
        }
        .alert("無法載入", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("確定", role: .cancel) {}
        } message: {
            Text(error ?? "未知錯誤")
        }
        // W-311: shown once loading has finished and only when it did not fail — a failure folds the notice into its
        // own alert, because two alerts raised together, or one raised and withdrawn mid-load, show neither.
        .alert("多倉設定", isPresented: Binding(get: { depotNotice != nil && error == nil && !refreshing },
                                              set: { if !$0 { depotNotice = nil } })) {
            Button("確定", role: .cancel) {}
        } message: {
            Text(depotNotice ?? "")
        }
    }

    private func selectTab(_ tab: Int) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        guard selectedTab == tab else { selectedTab = tab; return }
        switch tab {
        case 0:
            homeTopRequest += 1
        case 1: libraryNavigation.popOneLevel()
        case 2: settingsNavigation.popOneLevel()
        default: break
        }
    }

    private func load(_ url: URL) async {
        guard url.startAccessingSecurityScopedResource() else {
            error = "無法取得所選檔案的存取權。"
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try Data(contentsOf: url)
            // W-311: a depot list imported from a file. It has no address, so relative entries cannot be fetched and are
            // left out; the rest join the saved sources and the first opens. The file itself is not kept as a source.
            if let entries = try DepotConfig.entries(data, from: nil) {
                guard let first = entries.sources.first else { throw ConfigLoaderError.importedDepotNeedsAddress }
                let depot = saved.adopt(entries.sources, into: SavedSource.Depot(id: DepotConfig.importedID(data), url: nil,
                                                                                 name: url.deletingPathExtension().lastPathComponent),
                                        replacing: nil)
                persistSaved()
                let notice = "「\(depot.name)」加入 \(entries.sources.count) 個倉，第一個是「\((saved.source(id: first.id) ?? first).displayName)」。"
                    + (entries.skippedRelative > 0
                        ? "\n\(entries.skippedRelative) 個相對網址的倉略過：匯入的檔案沒有網址可以對照，請改用「使用網址」加入多倉網址。" : "")
                // Set in the same turn as `load` raises `refreshing`, so the notice waits for the load to finish.
                Task {
                    depotNotice = notice
                    await load(remote: first.url)
                }
                return
            }
            let config = try ConfigLoader.validate(data)
            // IOS-POC-48: this content's own identity, recorded before it replaces the file imported
            // now — so whatever stops between the two, the file on disk keeps the identity it has.
            let previous = try? Data(contentsOf: configURL(for: .importedFile))
            let identity = ImportedConfigIdentities().register(data, replacing: previous)
            try await adopt(data, config: config, from: .imported(id: identity))
            selectedTab = 0
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// `showHome` is false for a refresh: re-fetching the same source should not yank the user out
    /// of Settings, while pointing the app at a new source should show what it loaded.
    /// `reportFailure` is false only on launch — see `refreshRemote(quiet:)`.
    /// Returns whether the configuration was replaced, so the launch path can decide to retry.
    @discardableResult
    private func load(remote url: URL, showHome: Bool = true, reportFailure: Bool = true) async -> Bool {
        refreshing = true
        defer { refreshing = false }
        do {
            try await open(remote: url, visited: [])
            // W-276: loading may have installed the configuration's own compatibility pack (W-271); Settings shows it now.
            if let pack = await SpiderPackStore.shared.installedPack() { packStatus = Self.describe(pack) }
            if showHome { selectedTab = 0 }
            return true
        } catch {
            // The cached configuration and the live source list are untouched by a failed fetch.
            if reportFailure {
                // W-311: a depot that was added before its first entry failed says so in the same alert — two alerts
                // raised together show neither.
                self.error = "遠端設定載入失敗：\(error.localizedDescription)" + (depotNotice.map { "\n\n\($0)" } ?? "")
            }
            depotNotice = nil
            return false
        }
    }

    /// Fetches `url` and adopts it. W-311: a multi-depot address is unpacked into saved sources under its group — its
    /// own entry dropped before the first one opens, unlike FongMi, which drops it only once the first loads (doc §5.2:
    /// every entry is usable by itself by then) — and its first entry opens, unless the source on screen already belongs
    /// to that depot (a refresh of the list). Depots inside depots open the same way, three deep at most, never in a circle.
    /// Only the outermost call reports and moves to Home (`load(remote:)`), so a nested depot shows one result.
    private func open(remote url: URL, visited: [URL]) async throws {
        switch try await ConfigLoader.fetch(from: url) {
        case .config(let data, let config):
            try await adopt(data, config: config, from: .remote(url))
        case .depot(let entries):
            guard visited.count < 3, !visited.contains(url) else { throw ConfigLoaderError.depotLoop }
            // The name typed with this address, or the group's own name on a refresh, is settled in `adopt`; the host is the fallback.
            let depot = saved.adopt(entries.sources, into: SavedSource.Depot(id: url.absoluteString, url: url,
                                                                             name: url.host ?? url.absoluteString),
                                    replacing: url)
            persistSaved()
            if case .remote(let current) = source, saved.source(id: current.absoluteString)?.depot?.id == depot.id {
                depotNotice = "「\(depot.name)」倉清單已更新：\(entries.sources.count) 個倉。"
                return
            }
            guard let first = entries.sources.first else { throw ConfigLoaderError.emptyDepot }
            depotNotice = "「\(depot.name)」加入 \(entries.sources.count) 個倉，第一個是「\((saved.source(id: first.id) ?? first).displayName)」。"
            try await open(remote: first.url, visited: visited + [url])
        }
    }

    /// Re-fetches the current remote source. `quiet` is used on launch: `restore()` has already put
    /// the last known good configuration on screen and the 上次更新 row shows how old it is, so an
    /// alert on every offline launch would add nothing. A manual refresh still reports failures.
    ///
    /// The launch attempt also retries. A launch can land before the network is ready, and the host
    /// itself can blip — during this stage's testing the Raw host refused connections for about a
    /// minute and then recovered on its own. A manual refresh does not retry, because the user is
    /// watching and can simply tap again rather than wait through the gaps.
    /// Parsing lives here rather than in the dialog because this is where the error surface is;
    /// silently doing nothing was the previous behaviour and gave the user no idea why.
    private func useRemote(_ text: String, named name: String = "") {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "http" || url.scheme == "https", url.host?.isEmpty == false else {
            error = "請輸入 http:// 或 https:// 開頭的完整設定網址。"
            return
        }
        // Remember it before fetching, so a source that is briefly unreachable is still saved and
        // can be retried from the list instead of retyped.
        saved.upsert(SavedSource(name: name, url: url))
        persistSaved()
        Task { await load(remote: url) }
    }

    /// Switching to an already-saved source. No re-typing, and its own cache means a provider that
    /// is down right now still shows what it last served rather than nothing.
    private func use(_ entry: SavedSource) {
        Task { await load(remote: entry.url) }
    }

    private func rename(_ entry: SavedSource, to name: String) {
        var renamed = entry
        renamed.name = name
        saved.upsert(renamed)
        persistSaved()
    }

    private func forget(_ entry: SavedSource) {
        saved.remove(id: entry.id)
        persistSaved()
        // And the site it was left on: added back, it starts from its first site again.
        var memory = siteMemory()
        memory[ConfigSource.remote(entry.url).identity] = nil
        UserDefaults.standard.set(memory, forKey: siteBySourceKey)
        // The cached copy goes with it; leaving it behind would be an orphan nobody can reach.
        if let url = try? configURL(for: .remote(entry.url)) { try? FileManager.default.removeItem(at: url) }
        // W-277: and the sites added under it (W-275 §4.4, 1b).
        localSites.forget(source: ConfigSource.remote(entry.url).identity)
        persistLocalSites()
    }

    /// W-277: store the change, then list it through the same path a pack rebuild takes.
    private func changeLocalSites(_ change: (inout LocalSiteStore) -> Void) {
        change(&localSites)
        persistLocalSites()
        rebuildSites()
    }

    private func persistLocalSites() {
        guard let url = try? localSitesURL() else { return }
        try? localSites.save(to: url)
    }

    private func localSitesURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("local-sites.json")
    }

    private func persistSaved() {
        guard let url = try? savedSourcesURL(), let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func savedSourcesURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("saved-sources.json")
    }

    private func refreshRemote(quiet: Bool = false) async {
        guard case .remote(let url) = source else { return }
        let gaps: [Duration] = quiet ? [.seconds(2), .seconds(5), .seconds(15)] : []
        for gap in gaps {
            if await load(remote: url, showHome: false, reportFailure: false) { return }
            // Cancelled when the view goes away, which ends the retry with it.
            guard (try? await Task.sleep(for: gap)) != nil else { return }
        }
        await load(remote: url, showHome: false, reportFailure: !quiet)
    }

    /// Fetches a pack in the background. A failure is deliberately quiet in the UI beyond the
    /// status line: the app keeps running on whatever pack it already had.
    private func refreshSpiderPack() async {
        guard let url = SpiderPackStore.url(for: source) else { return }
        do {
            let before = await SpiderPackStore.shared.installedPack()
            let pack = try await SpiderPackStore.shared.refresh(from: url)
            packStatus = Self.describe(pack)
            await SpiderSessionStore.shared.reset()
            rebuildSites()
            // W-260: other scripts now; the listing on screen came from the old ones.
            if pack != before { scriptRevision += 1 }
        } catch {
            let current = await SpiderPackStore.shared.installedPack()
            packStatus = SpiderToolText.compatibilityRow(failure: error, installed: current.map(Self.describe))
        }
    }

    private static let spiderToolLog = Logger(subsystem: "com.webhtv.ios.poc", category: "spider-tool")

    #if DEBUG
    /// W-121 Simulator evidence only: a local HTTPS server stands in for the published address. Compiled out of
    /// Release, and never read from settings (plan §3.1).
    private static let spiderToolUpdater = ProcessInfo.processInfo.environment["WEBHTV_RUNTIME_PACK_URL"]
        .flatMap(URL.init(string:)).map { RuntimePackUpdater(manifestURL: $0) } ?? .shared
    #else
    private static let spiderToolUpdater = RuntimePackUpdater.shared
    #endif

    /// 檢查更新／下載: only ever from a button (plan §10: no launch, background or retry check). The task is not
    /// tied to the settings page, so leaving it neither cancels the download nor loses the result.
    private func checkSpiderTool() {
        guard !spiderToolBusy else { return }
        spiderToolBusy = true
        Self.spiderToolLog.notice("check started")
        Task {
            let outcome = await Self.spiderToolUpdater.check()
            Self.spiderToolLog.notice("outcome \(String(describing: outcome), privacy: .public)")
            spiderToolOutcome = outcome
            if case .installed = outcome {
                Self.spiderToolLog.notice("installed")
                await applyOfficialPack()
            }
            spiderToolNote = SpiderToolText.result(of: outcome, scripts: officialPack?.scripts.count ?? 0,
                                                   playing: officialPending)
            spiderToolCheckedAt = Date()
            spiderToolBusy = false
        }
    }

    /// 重設: forgets the downloaded pack (floor included, so the same version installs again), so no spider runs until
    /// the next download — through the same apply as an install. Settings, history and the compatibility pack stay.
    private func resetSpiderTool() {
        guard !spiderToolBusy else { return }
        spiderToolBusy = true
        Task {
            do {
                try await RuntimePackStore.shared.reset()
                spiderToolOutcome = nil
                await applyOfficialPack()
                spiderToolNote = officialPending ? "已重設，關閉播放器後套用" : "已重設，爬蟲工具已移除"
            } catch {
                spiderToolNote = "重設失敗：\(error.localizedDescription)"
            }
            Self.spiderToolLog.notice("reset: \(spiderToolNote, privacy: .public)")
            spiderToolCheckedAt = Date()
            spiderToolBusy = false
        }
    }

    private func loadOfficialPack() async {
        officialPack = await RuntimePackStore.shared.load(host: .installed())
        spiderToolReleaseNotes = await RuntimePackStore.shared.releaseNotes()
        ActiveOfficialPack.shared.set(officialPack)
        officialLoaded = true
    }

    /// The registry, a fresh session cache and the site list, as `refreshSpiderPack` does for the compatibility
    /// pack. Held back while the player is open: sessions are keyed by site, not script, so the next episode
    /// would otherwise resolve an id the old script gave with the new one. Nothing running is destroyed.
    private func applyOfficialPack() async {
        guard !favoriteLibrary.playerOpen else {
            officialPending = true
            Self.spiderToolLog.notice("deferred: player open")
            return
        }
        officialPending = false
        await loadOfficialPack()
        await SpiderSessionStore.shared.reset()
        rebuildSites()
        scriptRevision += 1
        Self.spiderToolLog.notice("applied \(officialPack.map { "\($0.version) seq \($0.generation.sequence)" } ?? "none", privacy: .public)")
    }

    private static func describe(_ pack: SpiderPack) -> String {
        let skipped = pack.rejected.isEmpty ? "" : "，略過 \(pack.rejected.count)："
            + pack.rejected.map { "\($0.className)（\($0.reason)）" }.joined(separator: "、")
        return "相容性套件 \(pack.version)，\(pack.scripts.count) 支腳本\(skipped)"
    }

    /// A pack can add or replace a driveable class, so the listed sites are recomputed from the
    /// configuration already on disk rather than re-fetched.
    private func rebuildSites() {
        guard let url = try? configURL(for: source), let data = try? Data(contentsOf: url),
              let config = try? ConfigLoader.validate(data) else { return }
        show(config, from: source)
        adoptAdBlocking(from: config)
        selectedSiteID = SiteSelection.choose(remembered: siteMemory()[source.identity], current: selectedSiteID,
                                              in: sites, pinned: SiteOrderStore().pinned(in: source.identity))
    }

    /// The listed sites and, with them, how many wait for the 爬蟲工具 — always together, so the banner and the
    /// all-spider screen never describe another configuration than the one listed.
    private func show(_ config: WebHTVConfig, from source: ConfigSource) {
        let resolver = CSPSourceResolver(source: source)
        // W-277: this source's local sites after its own, unless it already carries the same api (W-275 §4.4).
        // W-278: by the rule the configuration's own sites were listed by, so a local XBPQ site waits for the
        // spider tool as a remote one does (W-275 §9.3, Reviewer N-1).
        sites = LocalSites.merged(config.drivableSites(resolvedBy: resolver), with: localSites.sites(for: source.identity),
                                  runnable: { $0.isNativeCMS || ($0.isSpiderShape && resolver.canResolve($0)) })
        waitingSites = config.sitesNeedingSpiderTool(resolvedBy: resolver)
        lives = config.lives
    }

    /// Point the sniffer at **this** configuration's ad rules and sniffer rules, and at nothing else
    /// (IOS-POC-5S-1, IOS-POC-5S-3).
    ///
    /// Called from every path that adopts a configuration — the launch restore, a fetched refresh
    /// and a pack rebuild — because both belong to whichever configuration is active, and a source
    /// switch that left the previous one's behind would block the wrong hosts or sniff by the wrong
    /// rules. A configuration with no `ads` and no `rules` sets nil for both, which is the same as
    /// having neither.
    ///
    /// **One seam, deliberately.** `rules` could have had its own adopt function, but then a fourth
    /// adopt path added later would have to remember two calls instead of one — and the failure that
    /// causes is silent, because stale rules still sniff, just by the wrong configuration's rules.
    private func adoptAdBlocking(from config: WebHTVConfig) {
        MediaSniffer.shared.adBlockList = AdBlockList.make(ads: config.ads)
        let ruleset = SnifferRules.make(rules: config.rules)
        MediaSniffer.shared.snifferRules = ruleset
        // Once per adopted configuration, never per candidate: a malformed pattern would otherwise
        // print on every URL of every sniff.
        if let bad = ruleset?.uncompilablePatterns, !bad.isEmpty {
            print("[sniffer] \(bad.count) rule pattern(s) will not compile and are treated as "
                  + "non-matching: \(bad.prefix(5).joined(separator: ", "))")
        }
    }

    /// Write, then publish. Callers validate first and hand the result in, so nothing that failed
    /// validation reaches the cached file — that is what makes a failed refresh safe.
    private func adopt(_ data: Data, config: WebHTVConfig, from source: ConfigSource) async throws {
        try data.write(to: configURL(for: source), options: .atomic)
        // Complete invalidation before publishing the new configuration to SwiftUI.
        await SpiderSessionStore.shared.reset()
        let now = Date()
        UserDefaults.standard.set(source.baseURL?.absoluteString, forKey: configSourceURLKey)
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: configUpdatedAtKey)
        self.source = source
        updatedAt = now
        show(config, from: source)
        adoptAdBlocking(from: config)
        // Even an unchanged JSON can point to a newly published script at the same URL.
        scriptRevision &+= 1
        selectedSiteID = SiteSelection.choose(remembered: siteMemory()[source.identity], current: selectedSiteID,
                                              in: sites, pinned: SiteOrderStore().pinned(in: source.identity))
    }

    /// IOS-POC-19 — the pickers' binding. Only a site the viewer picks is remembered, for the source
    /// it was picked in. The automatic choices (`adopt`, `restore`, `rebuildSites`) never write, so
    /// a remembered site that is missing for now — a spider pack that has not arrived yet — is not
    /// overwritten by the first site shown in its place.
    private var pickedSite: Binding<Site.ID?> {
        Binding(get: { selectedSiteID }, set: { id in
            selectedSiteID = id
            // IOS-POC-10C: never the raw id. `Site.id` embeds a NUL and CFPreferences truncates
            // there, which is what made every launch reopen on the first source.
            let token = id.map(SiteSelection.token(for:))
            var memory = siteMemory()
            memory[source.identity] = token
            UserDefaults.standard.set(memory, forKey: siteBySourceKey)
            // Still written so that a build from before IOS-POC-19 reopens on the last pick.
            UserDefaults.standard.set(token, forKey: selectedSiteKey)
        })
    }

    private func siteMemory() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: siteBySourceKey) as? [String: String] ?? [:]
    }

    /// IOS-POC-48: the configuration favourites are made under now, its name for the snapshot (the
    /// saved name the settings page shows), and its sites for the conservative site migration.
    private func adoptFavoriteContext() {
        let name: String
        switch source {
        case .imported: name = "本機匯入檔案"
        case .remote(let url): name = saved.source(id: url.absoluteString)?.displayName ?? url.host ?? url.absoluteString
        }
        favoriteLibrary.adopt(source: source, sourceName: name, sites: sites)
    }

    private func restore() {
        if let url = try? localSitesURL() { localSites = LocalSiteStore.load(from: url) }
        if let url = try? savedSourcesURL(), let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode(SavedSourceList.self, from: data) {
            saved = list
        }
        var restored = ConfigSource.importedFile
        if let stored = UserDefaults.standard.string(forKey: configSourceURLKey), let url = URL(string: stored) {
            restored = .remote(url)
            source = restored
            // An install from before IOS-POC-10D has a remembered URL and no saved entry, so the
            // list would come up empty for someone who is plainly using a remote source. Adopt it
            // under its host name; they can rename it.
            if saved.source(id: url.absoluteString) == nil {
                saved.upsert(SavedSource(name: url.host ?? "", url: url))
                persistSaved()
            }
        }
        // IOS-POC-19: an install from before it kept one site for whichever source was active, and
        // that source keeps it. Once: the memory's existence is the marker.
        if UserDefaults.standard.object(forKey: siteBySourceKey) == nil,
           let legacy = UserDefaults.standard.string(forKey: selectedSiteKey) {
            UserDefaults.standard.set([restored.identity: legacy], forKey: siteBySourceKey)
        }
        let stamp = UserDefaults.standard.double(forKey: configUpdatedAtKey)
        if stamp > 0 { updatedAt = Date(timeIntervalSince1970: stamp) }
        do {
            migrateLegacyCache(to: restored)
            let url = try configURL(for: restored)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let data = try Data(contentsOf: url)
            // IOS-POC-48: an imported file is the configuration its bytes were given when imported;
            // the one imported before IOS-POC-48 stays `imported`.
            if case .imported = restored {
                restored = .imported(id: ImportedConfigIdentities().identity(of: data))
                source = restored
            }
            // Read the local value, not the `@State` just written: a spider's relative `ext` is
            // resolved against it, and resolving against the wrong base silently breaks those sites.
            let restoredConfig = try ConfigLoader.validate(data)
            show(restoredConfig, from: restored)
            adoptAdBlocking(from: restoredConfig)
            selectedSiteID = SiteSelection.choose(remembered: siteMemory()[restored.identity], current: nil, in: sites,
                                                  pinned: SiteOrderStore().pinned(in: restored.identity))
        } catch {
            self.error = "已保存的設定無法載入：\(error.localizedDescription)。請重新匯入。"
        }
    }

    /// Where a given source's configuration is cached.
    ///
    /// IOS-POC-10D gave each remote source its own file. With one shared cache, switching to B
    /// overwrote A's copy, so the next time A was unreachable the app would have shown B's sites
    /// under A's name. An imported file keeps the original filename, which is also what makes the
    /// upgrade path below work.
    private func configURL(for source: ConfigSource) throws -> URL {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        switch source {
        case .imported:
            return directory.appendingPathComponent("wang-movie.json")
        case .remote(let url):
            return directory.appendingPathComponent(SavedSource(name: "", url: url).cacheFileName)
        }
    }

    /// Carries an existing install's single cache over to its per-source home, once.
    ///
    /// Without this, upgrading looks like losing the configuration: the remembered URL is still
    /// there but its cache is under the old name, so the app would start empty and re-fetch — and
    /// show nothing at all if the provider happened to be down that minute.
    private func migrateLegacyCache(to source: ConfigSource) {
        guard case .remote = source,
              let destination = try? configURL(for: source),
              !FileManager.default.fileExists(atPath: destination.path),
              let legacy = try? configURL(for: .importedFile),
              FileManager.default.fileExists(atPath: legacy.path) else { return }
        try? FileManager.default.copyItem(at: legacy, to: destination)
    }
}

// MARK: - Cinematic Minimal presentation (no domain/data ownership)

private struct CinematicWallpaper: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            appBackground
            if scheme == .dark {
                LinearGradient(colors: [Color(red: 0.022, green: 0.038, blue: 0.070), appBackground, .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [appAccent.opacity(0.13), .clear], center: .topTrailing,
                               startRadius: 0, endRadius: 430)
                RadialGradient(colors: [Color.indigo.opacity(0.08), .clear], center: .bottomLeading,
                               startRadius: 0, endRadius: 360)
            } else {
                LinearGradient(colors: [appAccent.opacity(0.035), .clear],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
            }
        }
        .ignoresSafeArea()
    }
}

/// The top visible page supplies its own public SwiftUI dismiss; no path, model or UIKit
/// navigation delegate is owned here. Underlying pages cannot clear a newer page's action.
@MainActor
private final class TabReturnActions {
    private var targets: [(id: UUID, dismiss: () -> Void)] = []
    func register(_ id: UUID, dismiss: @escaping () -> Void) {
        unregister(id)
        targets.append((id, dismiss))
    }
    func unregister(_ id: UUID) { targets.removeAll { $0.id == id } }
    func popOneLevel() { targets.last?.dismiss() }
}

private struct TabReturnActionsKey: EnvironmentKey {
    static let defaultValue: TabReturnActions? = nil
}

private extension EnvironmentValues {
    var tabReturnActions: TabReturnActions? {
        get { self[TabReturnActionsKey.self] }
        set { self[TabReturnActionsKey.self] = newValue }
    }
    /// W-331: whether this page's tab is the one on screen. Only the iOS 26 retained-tab host sets it;
    /// the native TabView re-appears its tabs on entry, so there it stays true.
    var isSelectedTab: Bool {
        get { self[SelectedTabKey.self] }
        set { self[SelectedTabKey.self] = newValue }
    }
}

private struct SelectedTabKey: EnvironmentKey {
    static let defaultValue = true
}

private struct TabReturnTarget: ViewModifier {
    @Environment(\.tabReturnActions) private var actions
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID()
    func body(content: Content) -> some View {
        content
            .onAppear { actions?.register(id, dismiss: { dismiss() }) }
            .onDisappear { actions?.unregister(id) }
    }
}

private struct CinematicTabBar: View {
    let selection: Int
    let onSelect: (Int) -> Void
    /// W-313: a count on a tab (片庫's titles with new episodes); zero shows nothing.
    var badges: [Int: Int] = [:]
    @Environment(\.dynamicTypeSize) private var textSize
    private let tabs: [(tag: Int, title: String, icon: String)] = [
        (0, "首頁", "house.fill"), (3, "搜尋", "magnifyingglass"),
        (1, "片庫", "rectangle.stack.fill"), (4, "下載", "arrow.down.circle"),
        (2, "設定", "gearshape")
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.tag) { tab in
                Button { onSelect(tab.tag) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon).font(.system(size: 19, weight: .medium))
                            .overlay(alignment: .topTrailing) {
                                if let count = badges[tab.tag], count > 0 {
                                    Text(verbatim: "\(count)").font(.caption2.weight(.bold)).monospacedDigit()
                                        .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Capsule().fill(appAccent)).offset(x: 12, y: -6)
                                }
                            }
                        Text(tab.title).font(.caption2.weight(selection == tab.tag ? .semibold : .regular))
                    }
                    .foregroundStyle(selection == tab.tag ? appAccent : .primary.opacity(0.60))
                    .frame(maxWidth: .infinity, minHeight: textSize.isAccessibilitySize ? 64 : 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityValue(badges[tab.tag].map { $0 > 0 ? "\($0) 部有新集數" : "" } ?? "")
                .accessibilityAddTraits(selection == tab.tag ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 5)
        .background(appBackground.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(appStroke).frame(height: 0.5) }
        .accessibilityElement(children: .contain)
    }
}

private struct CinematicSearchField: View {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void
    var onClear: (() -> Void)?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit { focused = false; onSubmit() }
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = false
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("清除搜尋")
            }
            if focused {
                Button { focused = false } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                .accessibilityLabel("收起鍵盤")
            }
            Button { focused = false; onSubmit() } label: {
                Image(systemName: "arrow.right").font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("搜尋")
        }
        .buttonStyle(.plain)
        .padding(.leading, 14)
        .background(appSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(appStroke, lineWidth: 0.5) }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focused = false }
            }
        }
        .onDisappear { focused = false }
    }
}

/// Only a visible library row with a missing or broken KKYS poster needs a detail lookup.
/// The spider knows the current image host. Never guess it from the previous URL.
@MainActor private struct LibraryPosterRepair {
    let site: Site
    let source: ConfigSource
    let vodID: String
    let save: @MainActor (String) async -> Void

    init?(site: Site?, source: ConfigSource, vodID: String, save: @escaping @MainActor (String) async -> Void) {
        guard let site, Self.supports(site),
              !vodID.isEmpty else { return nil }
        self.site = site
        self.source = source
        self.vodID = vodID
        self.save = save
    }

    static func supports(_ site: Site) -> Bool {
        site.isPythonSpider && (site.key == "kkys20" || site.api.lowercased().hasSuffix("/kkys.py"))
    }

    func replacement(for old: String) async -> String? {
        do {
            try await Task.sleep(for: .milliseconds(250)) // skip rows scrolled past
            let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
            try Task.checkCancellation()
            let detail = try await client.detail(id: vodID)
            let fresh = (detail?.picture ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Task.isCancelled, !fresh.isEmpty, fresh != old else { return nil }
            return fresh
        } catch { return nil }
    }
}

/// QIST-POSTER (W-39): `AsyncImage` for a poster address that may carry TVBox image headers
/// (`@Headers=`, `@Referer=`, `@User-Agent=`). A plain address is still an `AsyncImage`; one with headers
/// is fetched with only Referer and User-Agent and no cookies (`ImageRequest`), through the same cache.
private struct RemoteImage<Content: View>: View {
    let picture: String
    let repair: LibraryPosterRepair?
    let content: (AsyncImagePhase) -> Content
    // The result with the address it belongs to: a reused view never draws the previous address's image.
    @State private var loaded: (picture: String, phase: AsyncImagePhase) = ("", .empty)

    init(_ picture: String, repair: LibraryPosterRepair? = nil, @ViewBuilder content: @escaping (AsyncImagePhase) -> Content) {
        self.picture = picture
        self.repair = repair
        self.content = content
    }

    var body: some View {
        if let repair {
            content(loaded.picture == picture ? loaded.phase : .empty)
                .task(id: [repair.source.identity, repair.site.id, repair.vodID, picture]) {
                    if await loadPoster(picture) { return }
                    guard !Task.isCancelled, let fresh = await repair.replacement(for: picture),
                          await loadPoster(fresh), !Task.isCancelled else { return }
                    await repair.save(fresh)
                }
        } else if let request = ImageRequest.parse(picture) {
            content(loaded.picture == picture ? loaded.phase : .empty)
                .task(id: picture) { _ = await load(request.url, request.headers) }
        } else {
            AsyncImage(url: URL(string: picture), content: content)
        }
    }

    private func loadPoster(_ address: String) async -> Bool {
        let parsed = ImageRequest.parse(address)
        guard let url = parsed?.url ?? URL(string: address), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return false }
        return await load(url, parsed?.headers ?? [:])
    }

    @discardableResult
    private func load(_ url: URL, _ headers: [String: String]) async -> Bool {
        var request = URLRequest(url: url)
        if repair != nil { request.timeoutInterval = 8 }
        request.httpShouldHandleCookies = false
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            // POSTER-04: a task cancelled because `picture` changed never overwrites the new one's result.
            guard !Task.isCancelled else { return false }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status), let image = UIImage(data: data) {
                loaded = (picture, .success(Image(uiImage: image)))
                return true
            } else {
                loaded = (picture, .failure(URLError(.badServerResponse)))
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return false }
            loaded = (picture, .failure(error))
        }
        return false
    }
}

/// Ratio belongs to the container, not the downloaded image's intrinsic size.
private struct CinematicPosterArt: View {
    let picture: String
    var repair: LibraryPosterRepair? = nil
    var body: some View {
        Color.clear.aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                RemoteImage(picture, repair: repair) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill() }
                    else { appSurface.overlay { Image(systemName: "film").foregroundStyle(.secondary) } }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

private struct CinematicHeroArt: View {
    let picture: String
    var body: some View {
        Rectangle().fill(appSurface)
            .overlay {
                RemoteImage(picture) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill() }
                    else { Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary) }
                }
            }
            .clipped()
            .overlay {
                LinearGradient(colors: [.black.opacity(0.06), .clear, appBackground],
                               startPoint: .top, endPoint: .bottom)
            }
            .accessibilityHidden(true)
    }
}

private struct CinematicSectionHeading: View {
    let title: String
    var subtitle = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title3.weight(.bold))
            if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CinematicChoice: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.65))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(selected ? appAccent.opacity(0.20) : appSurface,
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(selected ? appAccent : .clear, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct HomeView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let sites: [Site]
    @Binding var selectedSiteID: Site.ID?
    /// Needed only so a rule-engine spider can resolve a relative `ext` such as
    /// `./json/农民影视.json` against the configuration's own directory.
    let source: ConfigSource

    var topRequest = 0
    var lives: [LiveSource] = []
    var scriptRevision = 0

    @State private var picking = false
    @AppStorage(siteHealthSortKey) private var healthSort = true
    @State private var health: [Site.ID: SiteHealth] = [:]

    private var selectedSite: Site {
        sites.first { $0.id == selectedSiteID } ?? sites[0]
    }

    /// The source list, opened on the source in use. `scrollTo` runs from `onAppear` on the list
    /// itself, which is after the rows exist — doing it on the sheet would scroll nothing.
    private var sourcePicker: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                // W-317: the viewer's own order first, then health or the configuration's.
                List(SiteOrder.apply(sites, pinned: SiteOrderStore().pinned(in: source.identity), health: healthSort ? health : nil)) { site in
                    Button {
                        selectedSiteID = site.id
                        picking = false
                    } label: {
                        HStack {
                            Text(zhTW: site.name.displayName).foregroundStyle(.primary)
                            LocalSiteMark(site: site)
                            Spacer()
                            SiteHealthDot(status: health[site.id]?.status)
                            if site.id == selectedSite.id {
                                Image(systemName: "checkmark").foregroundStyle(appAccent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .id(site.id)
                }
                // IOS-POC-41B: the health first, since it may reorder the rows the scroll aims at.
                .task {
                    health = await SiteHealthStore.shared.health(in: source.identity)
                    proxy.scrollTo(selectedSite.id, anchor: .center)
                }
            }
            .navigationTitle("內容來源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("關閉") { picking = false }
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            CMSView(site: selectedSite, source: source, onPickSource: { picking = true }, topRequest: topRequest, lives: lives,
                    scriptRevision: scriptRevision)
                .sheet(isPresented: $picking) { sourcePicker }
        }
        // Keep the established source-switch identity: detail navigation and listing state belong
        // to the selected source. The new in-content search has no system drawer collapse state.
        .id(selectedSite.id)
    }
}

/// IOS-POC-60 (W-40): a `vod_tag` "folder" item opened as a listing of its own, with the extend it was listed under.
struct FolderTarget: Hashable {
    let id: String
    let name: String
    let extend: [String: String]
}

/// Where tapping a list item goes: a folder lists its own items, anything else opens its detail (FongMi's TypeFragment).
@MainActor @ViewBuilder private func vodDestination(_ vod: Vod, site: Site, source: ConfigSource,
                                                    extend: [String: String]) -> some View {
    if vod.isFolder {
        CMSView(site: site, source: source, folder: FolderTarget(id: vod.id, name: vod.name, extend: extend))
    } else if vod.isMultiSearch {
        // IOS-POC-57B-20: a title with no lines (豆瓣 rankings) is searched for on the other sites, and the viewer
        // picks a result, instead of FongMi's automatic pick (task document §5). The sites are the configuration's,
        // which ConfigView keeps in OfflineAppContext.
        AggregateSearchView(sites: OfflineAppContext.shared.sites, source: source, initialQuery: vod.name, embedded: true)
    } else {
        VodView(site: site, summary: vod, source: source)
    }
}

private struct CMSView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let site: Site
    let source: ConfigSource
    var initialQuery: String?
    var onPickSource: (() -> Void)?
    var topRequest = 0
    /// Set, this view lists one folder: no header, search or category rows, a navigation bar to go back.
    var folder: FolderTarget?
    /// IOS-POC-59: the configuration's live lists; the header offers 直播 when there is one.
    var lives: [LiveSource] = []
    /// W-260: a change means other scripts are in force; the listing loads again, as a pull to refresh does.
    var scriptRevision = 0
    @State private var items = [Vod]()
    @State private var groups = [CategoryGroup]()
    @State private var selectedCategory: String?
    /// Filter rows for the listed category, and the value chosen in each, keyed by the row's own
    /// `key` so it can be handed straight to the source as `extend`.
    @State private var filterRows = [String: [CMSFilter]]()
    @State private var chosenFilters = [String: String]()
    /// Child categories and filter rows start folded, independently of category selection.
    @State private var subcategoriesExpanded = false
    /// Whether the grid is scrolled to the very top, so the Top button can stay out of the way
    /// until it is useful.
    @State private var atTop = true

    private static let topAnchor = "grid-top"
    /// How far the top may scroll away before the Top button shows: about one featured card.
    nonisolated private static let topSlack: CGFloat = 300
    @State private var searching = false
    @State private var query = ""
    @State private var pager = ListingPager()
    @State private var canLoadMore = true
    /// IOS-POC-33: where a search's 載入更多 is, per keyword form. Nil for a category or the home list.
    @State private var searchCursor: DualScriptSearch.Cursor?
    /// Clearing a submitted search must not be overwritten by that search's late answer.
    @State private var listingGeneration = 0
    @State private var loadingMore = false
    @State private var loading = false
    /// W-87: a new first page may repeat the ids already on screen (the same category tapped again, a
    /// refresh). ForEach would keep those cells, the last card would never appear again and the next
    /// page would never load; a new listing gets new cells.
    @State private var listingID = 0
    @State private var error: String?

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12)]

    init(site: Site, source: ConfigSource, initialQuery: String? = nil, onPickSource: (() -> Void)? = nil,
         topRequest: Int = 0, folder: FolderTarget? = nil, lives: [LiveSource] = [], scriptRevision: Int = 0) {
        self.site = site
        self.lives = lives
        self.scriptRevision = scriptRevision
        self.source = source
        self.initialQuery = initialQuery
        self.onPickSource = onPickSource
        self.topRequest = topRequest
        self.folder = folder
        // A folder is listed as a category: every page, refresh and load-more goes through `selectedCategory`.
        _selectedCategory = State(initialValue: folder?.id)
        _chosenFilters = State(initialValue: folder?.extend ?? [:])
    }

    /// The extend a folder opened from this listing inherits: the filters of a category being listed, else none.
    private var linkExtend: [String: String] { !searching && selectedCategory != nil ? chosenFilters : [:] }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // W-107: the Top button follows how far the top has scrolled, not which card last
                    // appeared or disappeared; that missed short and empty results and a hidden featured card.
                    Color.clear.frame(height: 0).id(Self.topAnchor)
                        .onGeometryChange(for: Bool.self) { $0.frame(in: .named("webhtv.home.scroll")).minY > -Self.topSlack } action: {
                            atTop = $0
                        }
                    if folder == nil {
                        homeHeader
                        CinematicSearchField(text: $query, prompt: "搜尋此來源的影片", onSubmit: {
                            submitSearch()
                        }, onClear: {
                            searching = false
                            Task { await load(category: selectedCategory) }
                        })
                        .padding(.horizontal, 20)
                    }
                    if folder == nil, !groups.isEmpty {
                        VStack(spacing: 4) {
                            categoryRow(parentChips)
                            if !searching, !(activeGroup?.children.isEmpty ?? true) || !activeFilterRows.isEmpty {
                                subcategoryDisclosure
                                if subcategoriesExpanded {
                                    if let children = activeGroup?.children, !children.isEmpty {
                                        categoryRow(ForEach(children) { chip(zhTW($0.name), id: $0.id) })
                                    }
                                    ForEach(activeFilterRows) { row in filterRow(row) }
                                }
                            }
                        }
                    }
                    if let error, !items.isEmpty {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !searching, let featured = items.first {
                        featuredCard(featured)
                    }
                    if !items.isEmpty {
                        CinematicSectionHeading(title: searching ? "搜尋結果" : "來源片單",
                                                subtitle: "\(zhTW(site.name.displayName)) · 已載入 \(items.count) 部")
                            .padding(.horizontal, 20)
                        posterGrid
                    } else {
                        emptyState.frame(maxWidth: .infinity).padding(.vertical, 48)
                    }
                    if loadingMore { ProgressView().frame(maxWidth: .infinity).padding(.bottom, 16) }
                }
                .padding(.bottom, 24)
                .dismissKeyboardOnBackgroundTap()
            }
            .coordinateSpace(name: "webhtv.home.scroll")
            .scrollDismissesKeyboard(.immediately)
            .onChangeCompat(of: topRequest) {
                withAnimation { proxy.scrollTo(Self.topAnchor, anchor: .top) }
            }
            .overlay(alignment: .bottomTrailing) { topButton(proxy) }
            .refreshable { await reloadListing(refreshScript: true) }
        }
        .onChangeCompat(of: scriptRevision) { Task { await reloadListing(reloadMetadata: true) } }
        .appWallpaper()
        .toolbar(folder == nil ? .hidden : .visible, for: .navigationBar)
        .navigationTitle(folder.map { zhTW($0.name) } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .onChangeCompat(of: query) { _, text in
            if searching && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searching = false
                Task { await load(category: selectedCategory) }
            }
        }
        .task {
            guard items.isEmpty else { return }
            guard let initialQuery, !initialQuery.isEmpty else { return await load(category: folder?.id) }
            query = initialQuery
            searching = true
            await load(search: initialQuery)
        }
    }

    private func reloadListing(refreshScript: Bool = false, reloadMetadata: Bool = false) async {
        let isRemoteScript = site.isPythonSpider || site.isDrpySpider
        let invalidate = refreshScript && isRemoteScript
        // Search refresh must not depend on a successful home/category metadata request.
        let refreshHome = folder == nil && isRemoteScript && (reloadMetadata || refreshScript)
            && !(searching && !query.isEmpty)
        // Keep visible navigation until a fresh home response and the desired listing succeed.
        // A search/category response alone cannot replace the home taxonomy.
        if searching, !query.isEmpty {
            await load(search: query, refreshScript: invalidate, refreshMetadata: refreshHome)
        } else {
            await load(category: selectedCategory ?? folder?.id,
                       refreshScript: invalidate, refreshMetadata: refreshHome)
        }
    }

    private func submitSearch() {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        query = keyword
        searching = !keyword.isEmpty
        Task {
            if keyword.isEmpty { await load(category: selectedCategory) }
            else { await load(search: keyword) }
        }
    }

    private var homeHeader: some View {
        HStack(spacing: 16) {
            Text("WebHTV").font(.title2.weight(.bold)).tracking(-0.6).layoutPriority(1)
            if !lives.isEmpty {
                NavigationLink {
                    LiveTVView(lives: lives, base: source.baseURL, config: source.identity).appNavigationBar().appWallpaper()
                } label: {
                    Label("直播", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.caption.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("直播電視")
            }
            Spacer(minLength: 12)
            Button { onPickSource?() } label: {
                HStack(spacing: 5) {
                    Text(zhTW: site.name.displayName).font(.caption.weight(.medium)).lineLimit(1)
                    if onPickSource != nil { Image(systemName: "chevron.down").font(.caption2) }
                }
                .foregroundStyle(.primary.opacity(0.72))
                .frame(maxWidth: 170, alignment: .trailing)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onPickSource == nil)
            .accessibilityLabel("切換內容來源，目前為 \(zhTW(site.name))")
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private func featuredCard(_ vod: Vod) -> some View {
        NavigationLink {
            vodDestination(vod, site: site, source: source, extend: linkExtend)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                CinematicHeroArt(picture: vod.picture).frame(height: 260)
                    .overlay(alignment: .bottomLeading) {
                        Text("FEATURED").font(.caption2.weight(.bold)).tracking(2)
                            .foregroundStyle(.primary.opacity(0.75)).padding(.horizontal, 20).padding(.bottom, 8)
                    }
                VStack(alignment: .leading, spacing: 9) {
                    Text(zhTW: vod.name).font(.title.weight(.bold)).lineLimit(2)
                    let facts = [vod.year, vod.remarks].filter { !$0.isEmpty }.map { zhTW($0) }
                    if !facts.isEmpty {
                        Text(verbatim: facts.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Label("查看作品", systemImage: "play.rectangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(appAccent, in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(.horizontal, 20)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { if items.count == 1 { Task { await loadMore() } } }
    }

    private var posterGrid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
            // W-258: by position, not `vod_id`: a type-4 list (番號／女優) leaves every id empty, and identical ids drew one
            // poster for 75 titles. `items` only grows within a listing and is replaced for a new one.
            ForEach(Array(items.enumerated()), id: \.offset) { index, vod in
                NavigationLink { vodDestination(vod, site: site, source: source, extend: linkExtend) } label: { VodCard(vod: vod) }
                    .buttonStyle(.plain)
                    .onAppear { if index == items.count - 1 { Task { await loadMore() } } }
            }
        }
        .id(listingID)
        .padding(.horizontal, 20)
    }

    @ViewBuilder private var emptyState: some View {
        if loading {
            ProgressView("載入中")
        } else if let error {
            CompatContentUnavailableView("載入失敗", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            // A source can answer normally with nothing; say so instead of showing a blank screen.
            CompatContentUnavailableView("沒有內容", systemImage: "tray", description: Text("這個來源或分類沒有回傳任何項目。"))
        }
    }

    /// The group whose parent or child is currently listed, so the parent row can highlight it.
    private var activeGroup: CategoryGroup? {
        groups.first { $0.id == selectedCategory || $0.children.contains { $0.id == selectedCategory } }
    }

    @ViewBuilder private var parentChips: some View {
        // IOS-POC-8I: no synthetic 全部. The row is the source's own category list and nothing else.
        // csp_JPianAmns offers exactly five, and the app's extra chip re-listed the first of them
        // anyway, because an empty home falls back to the first browsable category.
        ForEach(groups) { group in
            parentChip(group)
        }
    }

    /// The rows for whatever category is listed. A child category inherits its parent's rows,
    /// because the API keys them by the parent's `type_id`.
    private var activeFilterRows: [CMSFilter] {
        guard !searching else { return [] }
        if let selectedCategory, let rows = filterRows[selectedCategory] { return rows }
        if let parent = activeGroup?.parent.id, let rows = filterRows[parent] { return rows }
        return []
    }

    private func filterRow(_ row: CMSFilter) -> some View {
        categoryRow(
            HStack(spacing: 8) {
                Text(zhTW: row.displayName)
                    .font(.caption).bold()
                    .foregroundStyle(.primary.opacity(0.75))
                    .frame(minWidth: 34, alignment: .leading)
                ForEach(row.options) { option in
                    filterChip(row: row.key, option: option)
                }
            }
        )
    }

    private func filterChip(row: String, option: CMSFilter.Option) -> some View {
        // An unset row means the empty value, which is what "全部" carries.
        let isActive = (chosenFilters[row] ?? "") == option.value
        return Button {
            // Tapping the chosen value again clears the row, as Android does (`Value.setSelected`).
            // A source whose rows carry no empty "全部" option — the 金牌 family — otherwise leaves
            // no way back to no constraint once one is picked. IOS-POC-38.
            if option.value.isEmpty || isActive { chosenFilters.removeValue(forKey: row) }
            else { chosenFilters[row] = option.value }
            Task { await load(category: selectedCategory) }
        } label: {
            Text(zhTW: option.name)
                .font(.footnote)
                .foregroundStyle(isActive ? appAccent : .primary.opacity(0.60))
                .padding(.horizontal, 11)
                .frame(minHeight: 44)
                .background(isActive ? appAccent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    /// Folding is presentation-only: the selected category and filter values remain in use.
    private var subcategoryDisclosure: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { subcategoriesExpanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                Label("子分類與篩選", systemImage: "slider.horizontal.3")
                Spacer(minLength: 8)
                if !chosenFilters.isEmpty {
                    Text("已選 \(chosenFilters.count) 項").foregroundStyle(appAccent)
                }
                Text(subcategoriesExpanded ? "收合" : "展開")
                Image(systemName: subcategoriesExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .accessibilityValue(subcategoriesExpanded ? "已展開" : "已收合")
    }

    @ViewBuilder private func topButton(_ proxy: ScrollViewProxy) -> some View {
        if !atTop {
            Button {
                withAnimation { proxy.scrollTo(Self.topAnchor, anchor: .top) }
            } label: {
                Image(systemName: "chevron.up")
                    .font(.headline.bold())
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(appSurface.opacity(0.9), in: Circle())
                    .overlay(Circle().stroke(appStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.bottom, 24)
            .accessibilityLabel("回到頂部")
        }
    }

    /// Category selection and disclosure are separate controls, including sources with filters
    /// but no child categories.
    private func parentChip(_ group: CategoryGroup) -> some View {
        let isActive = activeGroup?.id == group.id
        let isHighlighted = !searching && isActive
        return Button {
            searching = false
            let target = group.children.first?.id ?? group.parent.id
            selectCategory(target)
            Task { await load(category: target) }
        } label: {
            Text(zhTW: group.parent.name)
            .font(.subheadline.weight(isHighlighted ? .bold : .regular))
            .foregroundStyle(isHighlighted ? Color.primary : Color.primary.opacity(0.55))
            .padding(.horizontal, 5)
            .frame(minHeight: 44)
            .overlay(alignment: .bottom) {
                if isHighlighted { Rectangle().fill(appAccent).frame(height: 2) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    private func categoryRow<Content: View>(_ content: Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) { content }
                .padding(.horizontal, 20)
        }
    }

    /// `active` overrides the default match so a parent chip can stay lit while a child is listed.
    /// Choosing a different category drops the filters chosen for the previous one: their rows
    /// belong to that category, and sending 剧情 to a category that has no such class empties the
    /// listing for no visible reason.
    private func selectCategory(_ id: String?) {
        guard selectedCategory != id else { return }
        chosenFilters.removeAll()
        selectedCategory = id
        subcategoriesExpanded = false
    }

    /// Plain chip for the child row. Expansion is controlled by `subcategoryDisclosure`.
    private func chip(_ title: String, id: String?) -> some View {
        let isActive = !searching && selectedCategory == id
        return Button(title) {
            searching = false
            selectCategory(id)
            Task { await load(category: id) }
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(isActive ? .bold : .regular))
        .foregroundStyle(isActive ? appAccent : .primary.opacity(0.60))
        .padding(.horizontal, 8)
        .frame(minHeight: 44)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func loadMore() async {
        guard canLoadMore, !loadingMore, !loading else { return }
        let generation = listingGeneration
        loadingMore = true
        defer { if generation == listingGeneration { loadingMore = false } }
        // IOS-POC-33: search results page each keyword form of the keyword they were found with, not
        // the text now in the field.
        if searching, let cursor = searchCursor {
            do {
                let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
                let shown = items
                let next = await DualScriptSearch.nextPage(after: shown, cursor: cursor) { keyword, page in
                    #if DEBUG
                    if page == ListingFault.searchPending { ListingFault.searchPending = 0; throw URLError(.timedOut) }
                    #endif
                    return try await client.search(keyword, page: page).list
                }
                // Another keyword, or a listing, came on screen meanwhile: this page belongs to the old one.
                guard generation == listingGeneration, searchCursor == cursor else { return }
                Logger(subsystem: "com.webhtv.ios.poc", category: "listing").notice(
                    "[listing] search +\(next.vods.count - shown.count, privacy: .public) next=\(next.cursor.pending.map { "\($0.page)/\($0.failures)" }.joined(separator: ","), privacy: .public)")
                // Onto what is on screen now, which a refresh of the same keyword may have replaced.
                items = items.merging(newTitlesFrom: Array(next.vods.dropFirst(shown.count)))
                searchCursor = next.cursor
                canLoadMore = !next.cursor.isFinished
            } catch {
                guard generation == listingGeneration else { return }
                canLoadMore = false
            }
            return
        }
        do {
            let response = try await listing(page: pager.next)
            guard generation == listingGeneration else { return }
            let merged = items.merging(newTitlesFrom: response.list)
            pager.loaded(listing: response.list.count, adding: merged.count - items.count)
            Logger(subsystem: "com.webhtv.ios.poc", category: "listing")
                .notice("[listing] page \(pager.page, privacy: .public) +\(merged.count - items.count, privacy: .public) ended=\(pager.ended, privacy: .public)")
            items = merged
        } catch {
            guard generation == listingGeneration else { return }
            // W-214: keep what is on screen and ask the same page again on the next scroll to the bottom.
            pager.failed()
            Logger(subsystem: "com.webhtv.ios.poc", category: "listing")
                .notice("[listing] page \(pager.next, privacy: .public) failed \(pager.failures, privacy: .public)/\(ListingPager.retries, privacy: .public)")
        }
        canLoadMore = pager.canLoadMore
    }

    private func listing(page: Int) async throws -> CMSResponse {
        #if DEBUG
        // W-214 Simulator check: launched with `-failListingPageOnce N`, page N fails the first time.
        if page == ListingFault.pending { ListingFault.pending = 0; throw URLError(.timedOut) }
        #endif
        let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
        // Simplified as Android does, since IOS-POC-20: the sources index simplified titles.
        if searching, !query.isEmpty { return try await client.search(TraditionalSimplified.toSimplified(query), page: page) }
        if let selectedCategory {
            return try await client.category(id: selectedCategory, page: page, extend: chosenFilters)
        }
        return try await client.home(page: page)
    }

    private func load(search: String? = nil, category: String? = nil,
                      refreshScript: Bool = false, refreshMetadata: Bool = false) async {
        listingGeneration += 1
        let generation = listingGeneration
        let started = ContinuousClock.now
        let searched = !(search ?? "").isEmpty
        let previousPager = pager
        let previousCanLoadMore = canLoadMore
        let previousSearchCursor = searchCursor
        loading = true
        error = nil
        pager = ListingPager()
        canLoadMore = true
        searchCursor = nil
        loadingMore = false
        defer { if generation == listingGeneration { loading = false } }
        do {
            let resolver = CSPSourceResolver(source: source)
            if refreshScript && !site.isPythonSpider {
                await SpiderSessionStore.shared.invalidate(site: site, resolver: resolver)
                guard generation == listingGeneration else { return }
            }
            let client = try await SourceClient.make(site: site, resolver: resolver,
                                                     forceScriptRefresh: refreshScript && site.isPythonSpider)
            guard generation == listingGeneration else { return }
            var refreshedHome: CMSResponse?
            var targetCategory = refreshMetadata ? selectedCategory : category
            var targetFilters = chosenFilters
            if refreshMetadata {
                let home = try await client.home()
                guard generation == listingGeneration else { return }
                if let failure = home.failure { throw failure }
                // A transient empty home must not erase a taxonomy already on screen.
                if home.classes.isEmpty && !groups.isEmpty {
                    error = "重新載入未回傳分類資料，已保留原有分類，請再試一次。"
                    canLoadMore = false
                    return
                }
                let navigation = home.reconciledNavigation(category: targetCategory, filters: targetFilters)
                targetCategory = navigation.category
                targetFilters = navigation.filters
                refreshedHome = home
            }
            let response: CMSResponse
            var titles: [Vod]?
            var cursor: DualScriptSearch.Cursor?
            if let search, !search.isEmpty {
                // IOS-POC-33: the Simplified form (IOS-POC-20), then the keyword as typed when it
                // differs, merged. The first answer's response supplies everything but the titles.
                let answer = try await DualScriptSearch.firstPage(
                    forms: DualScriptSearch.forms(of: search), titles: { $0.list },
                    search: { keyword in try await client.search(keyword) })
                response = answer.page
                titles = answer.vods
                cursor = answer.cursor
            } else if let category = targetCategory {
                if let home = refreshedHome, home.listedCategoryID == category, targetFilters.isEmpty {
                    response = home
                } else {
                    response = try await client.category(id: category, extend: targetFilters)
                }
            } else if let home = refreshedHome {
                response = home
            } else {
                response = try await client.home()
            }
            guard generation == listingGeneration else { return }
            try Task.checkCancellation()
            if let home = refreshedHome {
                if let failure = response.failure { throw failure }
                groups = home.categoryGroups
                filterRows = home.filters
                selectedCategory = targetCategory
                chosenFilters = targetFilters
            }
            searchCursor = cursor
            items = titles ?? response.list
            listingID &+= 1
            // IOS-POC-41A: a spider home whose first category could not be fetched keeps its
            // categories and says why under them, instead of 「沒有內容」.
            if items.isEmpty, let failure = response.failure { error = failure.localizedDescription }
            // IOS-POC-41B. A listing that came back empty with no failure behind it is not recorded:
            // it may be an outdated rule or simply an empty category, and neither is the site's health.
            if searched {
                recordHealth(.search(count: items.count, milliseconds: elapsedMilliseconds(since: started)),
                             succeeded: true, site: site, source: source)
            } else if !items.isEmpty || response.failure != nil {
                recordHealth(.browse, succeeded: !items.isEmpty, site: site, source: source)
            }
            // A category listing usually omits `class`, so keep the set the home call established.
            if refreshedHome == nil {
                if !response.classes.isEmpty { groups = response.categoryGroups }
                // Same for the filter rows: only the home call carries them.
                if !response.filters.isEmpty { filterRows = response.filters }
            }
            // A type-4 home already lists its first category, and a spider home with no list of its
            // own falls back to the same — highlight that chip. W-156: a spider home that has its own
            // list (Wwys 今日更新) highlights no category (Android lights its 推荐 tab, not 电影), so
            // the first tap on 电影 loads it.
            if selectedCategory == nil, let listed = response.listedCategoryID {
                selectedCategory = listed
            }
        } catch {
            guard generation == listingGeneration else { return }
            if Task.isCancelled || isCancellation(error) {
                // A disappearing view or superseded request is not a source failure.
                pager = previousPager
                canLoadMore = previousCanLoadMore
                searchCursor = previousSearchCursor
                return
            }
            self.error = error.localizedDescription
            if refreshMetadata || refreshScript { canLoadMore = false }
            recordHealth(searched ? .search(count: 0, milliseconds: elapsedMilliseconds(since: started)) : .browse,
                         succeeded: false, site: site, source: source)
        }
    }
}

private struct VodCard: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let vod: Vod
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            CinematicPosterArt(picture: vod.picture)
            Text(zhTW: vod.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            let facts = [vod.year, vod.remarks].filter { !$0.isEmpty }.map { zhTW($0) }
            if !facts.isEmpty {
                Text(verbatim: facts.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Searches every searchable site of the configuration in use at once (IOS-POC-20).
///
/// Its own tab, so the results stay while the user looks elsewhere, and a sheet over WebHome for
/// `app.search`. Only a submitted keyword is searched, never each keystroke: every search can leave
/// spider calls running that nothing can stop (`AggregateSearch`).
/// IOS-POC-57B-20 (review D-2): cancels an embedded search page's search when the page is popped, and only then.
/// A detail pushed on top fires the page's `onDisappear` and clears `isPresented` too (W-175 GUI), so neither can
/// tell the two apart; a popped page's views and their state go away, a covered one's stay. The holder lives in this
/// child, not in the page, because the search task captures the page — and with it the page's own state.
private struct SearchCanceller: View {
    let task: Task<Void, Never>?
    @State private var holder = Holder()

    final class Holder {
        var task: Task<Void, Never>?
        deinit {
            guard let task, !task.isCancelled else { return }
            Logger(subsystem: "com.webhtv.ios.poc", category: "search").notice("[search] msearch page left, search stopped")
            task.cancel()
        }
    }

    var body: some View {
        Color.clear.onChangeCompat(of: task, initial: true) { holder.task = task }
    }
}

private struct AggregateSearchView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    @AppStorage(siteHealthSortKey) private var healthSort = true
    @AppStorage(skipFailingSitesKey) private var skipFailing = true
    let sites: [Site]
    let source: ConfigSource
    var initialQuery: String?
    /// Presented as a sheet: closing it stops the search. A tab keeps searching while another is shown.
    var isSheet = false
    /// IOS-POC-57B-20: pushed onto the caller's stack for a `msearch:` title — no stack of its own, a back button,
    /// the title as heading, and the search stops only when popped, not when a result's detail is pushed on top.
    var embedded = false

    @State private var query = ""
    /// The keyword of the results on screen, which is what 載入更多 pages through.
    @State private var keyword = ""
    /// Bumped by every search, so an answer from an earlier one is never applied.
    @State private var generation = 0
    @State private var task: Task<Void, Never>?
    @State private var searching = false
    @State private var total = 0
    @State private var answered = 0
    @State private var failed = 0
    @State private var timedOut = 0
    @State private var busy = 0
    /// W-316 A10: sites left out of this search because their searches keep failing.
    @State private var skipped = [Site]()
    /// Sites that found something, in the order they answered, as on Android; the chips put the pinned ones first.
    @State private var groups = [SiteHits]()
    /// W-330: the sites the viewer ordered by hand (W-317) when this search started; their chips come first.
    @State private var pinnedSites = [Site.ID]()
    /// W-330: the chips on screen when the viewer first touched the results; they keep their places from then on.
    @State private var frozenChips: Set<Int>?
    /// The chip in use: a site's position in the searched list, or nil for 全部.
    @State private var selected: Int?
    /// W-312 A1 (§4.3 point 5): 全部 is ranked again as each site answers until the viewer scrolls, taps a card or a
    /// chip; from then on it keeps this order, so nothing moves under a finger, and later answers wait for 重新排序.
    @State private var frozenOrder: [String]?
    /// W-318: each card's lead result when 全部 was frozen, so a later source never swaps a card's poster.
    @State private var frozenLeads = [String: String]()
    /// W-315 A3: the merged card whose sources are on offer, the one picked there, and the one it opens once
    /// the menu is gone (a push while the sheet is still closing can be dropped).
    @State private var sourcesOf: Card?
    @State private var picked: Hit?
    @State private var chosen: Hit?
    /// W-315 A4: the keywords the viewer searched lately, shown while the field is empty.
    @State private var history = SearchHistory().entries

    nonisolated private static let resultsSpace = "webhtv.search.results"
    private static let resultsTop = "webhtv.search.top"
    nonisolated private static let chipsSpace = "webhtv.search.chips"
    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12)]

    private struct SiteHits {
        let index: Int
        let site: Site
        var vods: [Vod] {
            // 載入更多 only appends (`DualScriptSearch.nextPage` merges onto what is shown), so only new titles are worked out.
            didSet {
                if vods.count > scores.count { pageStarts.append(scores.count) }
                annotate(vods.dropFirst(scores.count))
            }
        }
        /// W-326: where each 載入更多 page began, so the chip groups a page's seasons without moving what is shown.
        private(set) var pageStarts: [Int] = []
        /// W-312 A1: each title's `SearchRelevance.score`, worked out once when it arrives.
        private(set) var scores: [Int] = []
        /// W-312 A2: each title split into series and season, parsed once when it arrives.
        private(set) var series: [SeriesTitle] = []
        /// W-315 A3: each title's `SearchMerge.key`, worked out once when it arrives.
        private(set) var keys: [String?] = []
        let keyword: String
        /// IOS-POC-33: the next page of each keyword form still adding titles.
        var cursor: DualScriptSearch.Cursor
        var canLoadMore = true
        var loadingMore = false

        init(index: Int, site: Site, vods: [Vod], keyword: String, cursor: DualScriptSearch.Cursor) {
            self.index = index
            self.site = site
            self.vods = vods
            self.keyword = keyword
            self.cursor = cursor
            annotate(vods[...])
        }

        private mutating func annotate(_ new: ArraySlice<Vod>) {
            scores += new.map { SearchRelevance.score(title: $0.name, keyword: keyword) }
            series += new.map { SeriesTitle($0.name) }
            keys += new.map(SearchMerge.key(for:))
        }
    }

    private struct Hit: Identifiable {
        let site: Site
        let vod: Vod
        let id: String
        let score: Int
        let series: SeriesTitle
        let merge: String?
        /// Its place in `allHits`: a merged card is led by its earliest result with the work's own remarks
        /// (W-318), and once frozen keeps that lead, so a later site never swaps the poster under a finger.
        let arrival: Int
    }

    /// W-315 A3: what one card stands for — on 全部, every site's result with the same `SearchMerge.key`; on a
    /// site's chip, one result.
    private struct Card: Identifiable {
        let id: String
        let hits: [Hit]
        var hit: Hit { hits[0] }
    }

    var body: some View {
        Group {
            if embedded {
                page
                    .navigationTitle(Text(zhTW: initialQuery ?? ""))
                    .navigationBarTitleDisplayMode(.inline)
                    .appNavigationBar()
            } else {
                NavigationStack { page.toolbar(.hidden, for: .navigationBar) }
            }
        }
        .background { if embedded { SearchCanceller(task: task) } }
        .task {
            guard keyword.isEmpty, let initialQuery, !initialQuery.isEmpty else { return }
            query = initialQuery
            // A title handed over by another screen is not one the viewer typed.
            submit(remember: false)
        }
        // A search in another search page (the 搜尋 tab and a sheet) shows here too.
        .onAppear { history = SearchHistory().entries }
        .onDisappear { if isSheet { stop() } }
        .onChangeCompat(of: source) {
            stop()
            clear()
            keyword = ""
            generation += 1
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                if embedded {
                    Text(zhTW: initialQuery ?? "").font(.largeTitle.weight(.bold))
                    Text("從其他來源找可播放的版本").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("搜尋").font(.largeTitle.weight(.bold))
                    Text("在所有內容來源尋找作品").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20).padding(.top, 12)
            CinematicSearchField(text: $query, prompt: "搜尋所有站台", onSubmit: { submit() })
                .padding(.horizontal, 20)
            ScrollViewReader { proxy in
                // Outside the scroll view, so it stays in sight however far the viewer has scrolled.
                let unseen = unseenCount
                if unseen > 0 {
                    Button("有 \(unseen) 筆新結果，點這裡重新排序") {
                        frozenLeads = [:]
                        let now = merged(ranked(allHits))
                        frozenOrder = now.map(\.id)
                        frozenLeads = Dictionary(now.map { ($0.id, $0.hit.id) }, uniquingKeysWith: { first, _ in first })
                        frozenChips = Set(groups.map(\.index))
                        proxy.scrollTo(Self.resultsTop, anchor: .top)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 20)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Color.clear.frame(height: 0).id(Self.resultsTop)
                            .onGeometryChange(for: Bool.self) { $0.frame(in: .named(Self.resultsSpace)).minY < -8 } action: {
                                if $0 { freeze() }
                            }
                        if query.isEmpty, !history.isEmpty { historyRow }
                        if !groups.isEmpty { chipRow }
                        if searching || answered > 0 || !skipped.isEmpty { progressRow }
                        let shown = cards
                        if shown.isEmpty { emptyState.padding(.top, 48) }
                        // 全部 puts the titles that do not contain the keyword at all after a heading of their own;
                        // a season pulled up next to its series stays above it.
                        let split = selected == nil ? (shown.lastIndex { $0.hit.score > 0 }).map { $0 + 1 } ?? shown.startIndex
                                                    : shown.endIndex
                        grid(shown[..<split], last: shown.last?.id)
                        if split > shown.startIndex, split < shown.endIndex {
                            Text("其他結果").font(.headline).padding(.horizontal, 20)
                        }
                        grid(shown[split...], last: shown.last?.id)
                        if selectedGroup?.loadingMore == true { ProgressView().frame(maxWidth: .infinity) }
                    }
                    .padding(.bottom, 24)
                }
                .coordinateSpace(name: Self.resultsSpace)
                .scrollDismissesKeyboard(.immediately)
            }
        }
        .dismissKeyboardOnBackgroundTap()
        .appWallpaper()
        .sheet(item: $sourcesOf, onDismiss: {
            chosen = picked
            picked = nil
        }) { sourcesMenu($0) }
        .navigationDestination(isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } })) {
            if let chosen { vodDestination(chosen.vod, site: chosen.site, source: source, extend: [:]) }
        }
    }

    private var engine: AggregateSearch { AggregateSearch(search: Self.search(in: source)) }

    /// One page of one site, through the same client the home screen uses.
    private static func search(in source: ConfigSource) -> AggregateSearch.Search {
        { site, keyword, page in
            #if DEBUG
            if page == ListingFault.searchPending { ListingFault.searchPending = 0; throw URLError(.timedOut) }
            #endif
            let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
            return try await client.search(keyword, page: page).list
        }
    }

    private func grid(_ cards: ArraySlice<Card>, last: String?) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
            ForEach(cards) { card in
                Group {
                    if card.hits.count > 1 {
                        Button { openSources(card) } label: { cardLabel(card) }
                    } else {
                        NavigationLink {
                            vodDestination(card.hit.vod, site: card.hit.site, source: source, extend: [:])
                        } label: { cardLabel(card) }
                        .simultaneousGesture(TapGesture().onEnded { freeze() })
                    }
                }
                .buttonStyle(.plain)
                .onAppear {
                    if let selected, card.id == last { Task { await loadMore(selected) } }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func cardLabel(_ card: Card) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            VodCard(vod: card.hit.vod)
            Group {
                if card.hits.count > 1 {
                    Text("\(card.hits.count) 個來源")
                } else {
                    Text(zhTW: card.hit.site.name.displayName)
                }
            }
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    /// W-315 A3: a merged card's sites, healthiest first as the search asks them (W-312 A5, same switch), each
    /// with its own year and remarks, so a different title that only shares the name can be told apart.
    private func openSources(_ card: Card) {
        freeze()
        let byHealth = healthSort, identity = source.identity
        let pinned = SiteOrderStore().pinned(in: identity)
        Task {
            guard byHealth else { sourcesOf = card; return }
            let health = await SiteHealthStore.shared.health(in: identity)
            // W-322: the hand-ordered sites (W-317) stay first here too, as the search asks them.
            let ordered = SiteOrder.apply(card.hits.map(\.site), pinned: pinned, health: health)
            let rank = Dictionary(ordered.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
            let hits = card.hits.enumerated().sorted {
                (rank[$0.element.site.id] ?? 0, $0.offset) < (rank[$1.element.site.id] ?? 0, $1.offset)
            }
            sourcesOf = Card(id: card.id, hits: hits.map(\.element))
        }
    }

    private func sourcesMenu(_ card: Card) -> some View {
        NavigationStack {
            List(card.hits) { hit in
                Button {
                    picked = hit
                    sourcesOf = nil
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(zhTW: hit.site.name.displayName).font(.body.weight(.semibold))
                        let facts = [hit.vod.year, hit.vod.remarks].filter { !$0.isEmpty }.map { zhTW($0) }
                        if !facts.isEmpty {
                            Text(verbatim: facts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .navigationTitle(Text(zhTW: card.hit.vod.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { sourcesOf = nil } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Every site's titles in the order the sites answered.
    private var allHits: [Hit] {
        groups.flatMap { group in
            group.vods.indices.map { at in (group, at) }
        }.enumerated().map { arrival, item in
            let (group, at) = item
            return Hit(site: group.site, vod: group.vods[at], id: "\(group.index)\u{0}\(group.vods[at].id)",
                       score: group.scores[at], series: group.series[at], merge: group.keys[at], arrival: arrival)
        }
    }

    /// A site's chip: its titles as the site sent them, each series' seasons together (W-326), one card each.
    /// 全部: by `SearchRelevance.score`, equal scores in the order the sites answered, then each series' seasons
    /// together where its best-placed one was, then the same title from many sites as one card where its best-placed
    /// one was (W-315 A3) — or, once frozen, the order it had then; a later site's copy of a title on screen joins
    /// that card where it is.
    private var cards: [Card] {
        if let selected {
            // W-326: a site's own order, with each series' seasons together (W-312 A2), page by page.
            let hits = allHits.filter { $0.id.hasPrefix("\(selected)\u{0}") }
            return SeriesGrouping.paged(hits, pageStarts: selectedGroup?.pageStarts ?? [], series: \.series)
                .map { Card(id: $0.id, hits: [$0]) }
        }
        guard let frozenOrder else { return merged(ranked(allHits)) }
        let byID = Dictionary(merged(allHits).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return frozenOrder.compactMap { byID[$0] }
    }

    private func merged(_ hits: [Hit]) -> [Card] {
        SearchMerge.merged(hits, key: \.merge).map { hits in
            var hits = hits.sorted { $0.arrival < $1.arrival }
            let id = hits[0].merge.map { "=\($0)" } ?? hits[0].id
            // W-318: the lead is the earliest result with the work's own remarks — or, once frozen, the one it was.
            let lead = frozenLeads[id].flatMap { lead in hits.firstIndex { $0.id == lead } }
                ?? SearchMerge.lead(hits, remarks: \.vod.remarks)
            hits.insert(hits.remove(at: lead), at: 0)
            return Card(id: id, hits: hits)
        }
    }

    private func ranked(_ hits: [Hit]) -> [Hit] {
        let byScore = hits.enumerated().sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score
                                                                                      : $0.offset < $1.offset }
        return SeriesGrouping.groups(byScore.map(\.element), series: \.series).flatMap { $0 }
    }

    /// Titles that arrived after 全部 was frozen.
    private var unseenCount: Int {
        guard let frozenOrder, selected == nil else { return 0 }
        return Set(merged(allHits).map(\.id)).subtracting(frozenOrder).count
    }

    private func freeze() {
        guard frozenOrder == nil, selected == nil, !groups.isEmpty else { return }
        let now = cards
        frozenOrder = now.map(\.id)
        frozenLeads = Dictionary(now.map { ($0.id, $0.hit.id) }, uniquingKeysWith: { first, _ in first })
        frozenChips = Set(groups.map(\.index))
    }

    private var selectedGroup: SiteHits? {
        selected.flatMap { index in groups.first { $0.index == index } }
    }

    /// W-315 A4: tap a keyword to search it again; × forgets that one, 全部清除 all of them.
    private var historyRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("搜尋紀錄").font(.headline)
                Spacer()
                Button("全部清除") {
                    SearchHistory().clear()
                    history = []
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(history, id: \.self) { word in
                        HStack(spacing: 0) {
                            Button {
                                query = word
                                submit()
                            } label: {
                                Text(verbatim: word).lineLimit(1).padding(.leading, 14).frame(minHeight: 40)
                            }
                            .accessibilityLabel("搜尋 \(word)")
                            Button { history = SearchHistory().remove(word) } label: {
                                Image(systemName: "xmark").font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary).frame(width: 36, height: 40)
                            }
                            .accessibilityLabel("刪除 \(word)")
                        }
                        .font(.subheadline)
                        .background(appSurface, in: Capsule())
                        .overlay { Capsule().stroke(appStroke, lineWidth: 0.5) }
                    }
                }
                .padding(.horizontal, 20)
            }
            .buttonStyle(.plain)
        }
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部 \(groups.reduce(0) { $0 + $1.vods.count })", index: nil)
                // W-330: the pinned sites first in the viewer's order, the rest in the order they answered.
                let chips = SiteOrder.chips(groups, site: \.site.id, key: \.index, pinned: pinnedSites, kept: frozenChips)
                ForEach(chips, id: \.index) { group in
                    chip("\(zhTW(group.site.name.displayName)) \(group.vods.count)", index: group.index)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            // W-330: scrolling the chips is touching the results too, so they stop moving from here on.
            .onGeometryChange(for: Bool.self) { $0.frame(in: .named(Self.chipsSpace)).minX < -8 } action: {
                if $0 { freeze() }
            }
        }
        .coordinateSpace(name: Self.chipsSpace)
    }

    private func chip(_ title: String, index: Int?) -> some View {
        let isActive = selected == index
        return CinematicChoice(title: title, selected: isActive) {
            freeze()
            selected = index
        }
    }

    private var progressRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if searching { ProgressView().controlSize(.small) }
                Text("已完成 \(answered)/\(total)")
                if !problems.isEmpty { Text(problems).foregroundStyle(.secondary) }
                Spacer()
                if searching { Button("停止") { stop() }.fontWeight(.semibold) }
            }
            // W-316 A10
            if !skipped.isEmpty {
                Menu {
                    Section("近期連續搜尋失敗 3 次以上，一週後會再試") {
                        ForEach(skipped) { Text(zhTW: $0.name.displayName) }
                    }
                    Button("現在重試這些站") { retrySkipped() }.disabled(searching)
                } label: {
                    Label("略過 \(skipped.count) 個近期一直失敗的站", systemImage: "forward")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.primary)
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    /// The failed, timed-out and still-busy counts, leaving out the ones that are zero.
    private var problems: String {
        [("失敗", failed), ("逾時", timedOut), ("上一輪仍在執行", busy)]
            .filter { $0.1 > 0 }
            .map { "\($0.0) \($0.1)" }
            .joined(separator: "、")
    }

    /// W-316 A6: less the sites switched off in 參與搜尋的站台.
    private var searchSites: [Site] {
        AggregateSearch.sites(from: sites, excluding: SearchExclusions().sites(in: source.identity))
    }

    @ViewBuilder private var emptyState: some View {
        if keyword.isEmpty {
            CompatContentUnavailableView(
                "全站台搜尋", systemImage: "magnifyingglass",
                description: Text("輸入關鍵字後按搜尋，會同時搜尋這個資訊源的 \(searchSites.count) 個站台。")
            )
        } else if !groups.isEmpty {
            EmptyView()
        } else if searching {
            ProgressView("搜尋中 \(answered)/\(total)")
        } else if total == 0, !skipped.isEmpty {
            CompatContentUnavailableView("已略過近期一直失敗的站", systemImage: "forward",
                                   description: Text("可搜尋的 \(skipped.count) 個站近期都連續失敗，這次沒有問；點上方「略過」可以現在重試。"))
        } else if total == 0 {
            CompatContentUnavailableView("沒有可搜尋的站台", systemImage: "magnifyingglass",
                                   description: Text("這個資訊源的站台都沒有開放搜尋，或已在設定的「參與搜尋的站台」關掉。"))
        } else if answered < total {
            CompatContentUnavailableView("已停止搜尋", systemImage: "stop.circle",
                                   description: Text("已完成 \(answered)/\(total) 個站台，還沒有結果。"))
        } else if failed + timedOut + busy == total {
            CompatContentUnavailableView {
                Label("搜尋失敗", systemImage: "exclamationmark.triangle")
            } description: {
                Text("\(total) 個站台都失敗、逾時或仍在執行上一輪。")
            } actions: {
                Button("重試") {
                    query = keyword
                    submit()
                }
            }
        } else {
            CompatContentUnavailableView("沒有找到「\(keyword)」", systemImage: "magnifyingglass",
                                   description: Text("\(total) 個站台都沒有結果。"))
        }
    }

    private func submit(remember: Bool = true) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if remember { history = SearchHistory().add(text) }
        stop()
        clear()
        generation += 1
        let current = generation
        keyword = text
        let targets = searchSites
        total = targets.count
        searching = true
        let byHealth = healthSort, skipping = skipFailing, identity = source.identity
        let pinned = SiteOrderStore().pinned(in: identity)
        pinnedSites = pinned
        task = Task {
            // W-317: the sites the viewer ordered by hand are asked first.
            var order = SiteOrder.apply(targets, pinned: pinned, health: nil)
            if byHealth || skipping {
                let health = await SiteHealthStore.shared.health(in: identity)
                guard current == generation else { return }
                // W-312 A5: as Android's `CollectFragment.setSites`, the healthiest sites are asked first, so the ones
                // that keep failing stop holding the first slots; the setting's 站點健康排序 switch turns it off.
                if byHealth { order = SiteOrder.apply(targets, pinned: pinned, health: health) }
                // W-316 A10: a site whose searches keep failing is not asked this time; 略過一直失敗的站 turns it off.
                if skipping {
                    let now = Date.now.timeIntervalSince1970
                    let out = Set(targets.filter { health[$0.id]?.keepsFailingSearch(at: now) == true }.map(\.id))
                    skipped = targets.filter { out.contains($0.id) }
                    order = order.filter { !out.contains($0.id) }
                    total = order.count
                }
            }
            await ask(order, keyword: text, generation: current, offset: 0)
        }
    }

    /// W-316 A10: the sites a search skipped, asked now for the same keyword; their results join the ones shown.
    private func retrySkipped() {
        guard !skipped.isEmpty, !searching else { return }
        let sites = skipped, offset = total
        skipped = []
        total += sites.count
        searching = true
        task = Task { await ask(sites, keyword: keyword, generation: generation, offset: offset) }
    }

    /// Asks `sites` and shows each answer; `offset` keeps a later batch's chips apart from the first one's.
    private func ask(_ sites: [Site], keyword text: String, generation current: Int, offset: Int) async {
        let started = ContinuousClock.now
        guard current == generation, !Task.isCancelled else { return }
        for await report in engine.run(sites, keyword: text) {
            guard current == generation else { return }
            apply(report, offset: offset)
            // IOS-POC-41B: as `SiteViewModel.searchContent` records each site's answer.
            switch report.outcome {
            case .found(let vods):
                recordHealth(.search(count: vods.count, milliseconds: elapsedMilliseconds(since: started)),
                             succeeded: true, site: report.site, source: source)
            case .failed, .timedOut:
                recordHealth(.search(count: 0, milliseconds: elapsedMilliseconds(since: started)),
                             succeeded: false, site: report.site, source: source)
            case .busy:
                break
            }
        }
        if current == generation { searching = false }
    }

    /// Ending the iteration stops the search itself (`AggregateSearch.run`).
    private func stop() {
        task?.cancel()
        task = nil
        searching = false
    }

    private func clear() {
        groups = []
        selected = nil
        frozenOrder = nil
        frozenLeads = [:]
        frozenChips = nil
        total = 0
        answered = 0
        failed = 0
        timedOut = 0
        busy = 0
        skipped = []
    }

    private func apply(_ report: AggregateSearch.Report, offset: Int) {
        answered += 1
        switch report.outcome {
        case .found(let vods) where !vods.isEmpty:
            groups.append(SiteHits(index: offset + report.index, site: report.site, vods: vods, keyword: keyword, cursor: report.cursor))
        case .found:
            break
        case .failed:
            failed += 1
        case .timedOut:
            timedOut += 1
        case .busy:
            busy += 1
        }
    }

    /// The next page of one site, for its own chip: the next page of each keyword form while that
    /// form still adds titles (IOS-POC-33). Pagination stops when no form adds anything, as it does
    /// on the home screen.
    private func loadMore(_ index: Int) async {
        guard let position = groups.firstIndex(where: { $0.index == index }),
              groups[position].canLoadMore, !groups[position].loadingMore else { return }
        groups[position].loadingMore = true
        let current = generation
        let group = groups[position]
        let next = await engine.more(after: group.vods, cursor: group.cursor, of: group.site)
        guard current == generation, let at = groups.firstIndex(where: { $0.index == index }) else { return }
        groups[at].loadingMore = false
        groups[at].vods = next.vods
        groups[at].cursor = next.cursor
        groups[at].canLoadMore = !next.cursor.isFinished
    }
}

/// IOS-POC-45C: the keys the API subtitle providers need, the viewer's own. Stored in the
/// Keychain (`KeychainSubtitleCredentials`) and never shown back: a row says whether one is set.
/// A change reaches the subtitle panel at the next video.
private struct SubtitleSourceSettingsView: View {
    private let store = KeychainSubtitleCredentials()

    var body: some View {
        List {
            Section {
                SubtitleCredentialRow(store: store, key: .openSubtitlesAPIKey, title: "OpenSubtitles API key")
            } header: {
                Text("OpenSubtitles")
            } footer: {
                Text("使用你在 opensubtitles.com 帳號申請的 API key。每天可下載的數量有上限，用完時字幕面板會說明。")
            }
            Section {
                SubtitleCredentialRow(store: store, key: .assrtToken, title: "射手網 API token")
            } header: {
                Text("射手網（Assrt）")
            } footer: {
                // IOS-POC-45C-1: the API document asks applications to credit the service.
                VStack(alignment: .leading, spacing: 4) {
                    Text("使用你在 assrt.net 帳號取得的 API token。每分鐘可查詢的次數有上限，一次搜尋最多使用 5 次。")
                    Text("字幕服務由 [assrt.net](https://assrt.net) 提供。")
                }
            }
            Section {
                Text("Subtitle Cat 與射手網（網頁）不需要設定。沒有 key 的來源在字幕面板會顯示「未設定」，不會送出任何請求。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("線上字幕來源")
        .appNavigationBar()
    }
}

private struct SubtitleCredentialRow: View {
    let store: KeychainSubtitleCredentials
    let key: SubtitleCredentialKey
    let title: String
    @State private var draft = ""
    @State private var isSet: Bool
    @State private var failed = false

    init(store: KeychainSubtitleCredentials, key: SubtitleCredentialKey, title: String) {
        self.store = store
        self.key = key
        self.title = title
        _isSet = State(initialValue: store.value(for: key) != nil)
    }

    var body: some View {
        LabeledContent(title, value: isSet ? "已設定" : "未設定")
        SecureField(isSet ? "輸入新的值以取代" : "貼上你的值", text: $draft)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textContentType(.password)
        Button("儲存") { save(draft) }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if isSet {
            Button("清除", role: .destructive) { save(nil) }
        }
        if failed {
            Text("無法存入鑰匙圈，請再試一次").font(.footnote).foregroundStyle(.red)
        }
    }

    private func save(_ value: String?) {
        failed = !store.setValue(value, for: key)
        draft = ""
        isSet = store.value(for: key) != nil
    }
}

private struct PythonVersionsView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let sites: [Site]
    let source: ConfigSource
    let onUpdated: () -> Void
    @State private var statuses: [Site.ID: SpiderSessionStore.PythonStatus] = [:]
    @State private var updating = false

    private var pythonSites: [Site] { sites.filter { $0.isPythonSpider } }

    var body: some View {
        List {
            Section {
                Button(updating ? "更新中…" : "強制更新所有已載入 PY") {
                    updating = true
                    Task {
                        let changed = await SpiderSessionStore.shared.refreshLoadedPython(
                            sites: pythonSites, resolver: CSPSourceResolver(source: source))
                        await reloadStatuses()
                        updating = false
                        if changed > 0 { onUpdated() }
                    }
                }
                .disabled(updating)
            } footer: {
                Text("使用站台時每 60 秒檢查一次下載內容；未使用過的站台首次開啟才下載。內容未變更不重建 Runtime，更新失敗保留可用版本。SHA-256 是實際下載內容的識別，不代表遠端 CDN 一定已同步。")
            }
            ForEach(pythonSites) { site in
                Section(zhTW(site.name.displayName)) {
                    if let status = statuses[site.id] {
                        if let hash = status.runningSHA256 {
                            Text("執行版本 SHA-256").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: hash).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        } else {
                            Text("尚無可用版本")
                        }
                        if let downloaded = status.downloadedAt {
                            LabeledContent("最後成功下載") { Text(downloaded, style: .relative) }
                        }
                        if let loaded = status.loadedAt {
                            LabeledContent("Runtime 載入時間") { Text(loaded, style: .relative) }
                        }
                        LabeledContent("最後檢查") { Text(status.checkedAt, style: .relative) }
                        if let error = status.error {
                            Text("更新失敗：\(error)").font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("已比對下載版本").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("尚未載入").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("PY 版本與快取")
        .task { await reloadStatuses() }
        .refreshable { await reloadStatuses() }
    }

    private func reloadStatuses() async {
        let resolver = CSPSourceResolver(source: source)
        var snapshot: [Site.ID: SpiderSessionStore.PythonStatus] = [:]
        for site in pythonSites {
            snapshot[site.id] = await SpiderSessionStore.shared.pythonStatus(for: site, resolver: resolver)
        }
        statuses = snapshot
    }
}

private struct SettingsView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let sites: [Site]
    @Binding var selectedSiteID: Site.ID?
    let source: ConfigSource
    let updatedAt: Date?
    let refreshing: Bool
    let packStatus: String
    /// IOS-POC-61 S3
    let spiderToolStatus: String
    let spiderToolNote: String
    /// W-232: newest first; empty shows nothing.
    let spiderToolReleaseNotes: [RuntimePackReleaseNote]
    let spiderToolCheckedAt: Date?
    let spiderToolBusy: Bool
    let onCheckSpiderTool: () -> Void
    let onResetSpiderTool: () -> Void
    let onImport: () -> Void
    /// The 加入設定來源 prompt lives on `ConfigView`, which the empty state needs it on as well.
    let onAskRemote: () -> Void
    let onRefresh: () -> Void
    let onPythonUpdated: () -> Void
    let onOpenHome: () -> Void
    /// IOS-POC-10D
    let saved: SavedSourceList
    let onUseSaved: (SavedSource) -> Void
    let onRename: (SavedSource, String) -> Void
    let onForget: (SavedSource) -> Void
    /// W-311: fetches a depot's list again; renames a depot's group.
    let onRefreshDepot: (URL) -> Void
    let onRenameDepot: (String, String) -> Void
    /// W-277: the current source's local sites.
    let localSites: [LocalSite]
    let onAddLocal: (LocalSite) -> Void
    let onRenameLocal: (String, String) -> Void
    let onRemoveLocal: (String) -> Void

    @State private var renaming: SavedSource?
    @State private var renameText = ""
    /// W-311: the depot whose group is being renamed.
    @State private var renamingDepot: SavedSource.Depot?
    @State private var confirmingSpiderToolReset = false
    @AppStorage(siteHealthSortKey) private var healthSort = true
    @AppStorage(skipFailingSitesKey) private var skipFailing = true
    @State private var healthCleared = false
    @AppStorage(appAppearanceKey) private var appearance = AppAppearance.dark
    /// IOS-POC-17: `globalDefaultEngine`. Mirrored here only so the checkmark redraws.
    @State private var defaultEngine = PlaybackSession.shared.globalDefaultEngine
    /// IOS-POC-25: Android's 智慧去廣. Mirrored here only so the switch redraws.
    @State private var adSkip = PlaybackSession.shared.adSkipEnabled
    @AppStorage(YouTubeExtractor.enabledKey) private var youtubeDirect = true
    /// IOS-POC-29: the speed a new title starts at. Mirrored here only so the checkmark redraws.
    @State private var defaultSpeed = PlaybackSpeedPreference().defaultSpeed
    /// IOS-POC-32 D. Mirrored here only so the checkmark redraws.
    @State private var japaneseTranslation = JapaneseTranslationPreference().mode
    /// IOS-POC-47. Mirrored here only so the controls redraw.
    @State private var offlineMode = OfflineDownloadPreferences().mode
    @State private var offlineAutoDelete = OfflineDownloadPreferences().autoDeleteAfterWatching
    @State private var offlineCellular = OfflineDownloadPreferences().allowsCellular
    @State private var offlineHighFrameRate = OfflineDownloadPreferences().prefersHighFrameRate
    /// W-352: the viewer's order of the sections; 調整順序 writes it back.
    @State private var sectionOrder = SettingsSectionOrder().sections

    var body: some View {
        List {
            Group {
            ForEach(sectionOrder, id: \.self) { settingsSection($0) }
            }
            .listRowBackground(appSurface)
        }
        .alert("重新命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名稱", text: $renameText)
            Button("儲存") {
                if let entry = renaming { onRename(entry, renameText) }
                renaming = nil
            }
            Button("取消", role: .cancel) { renaming = nil }
        }
        .alert("重新命名多倉", isPresented: Binding(get: { renamingDepot != nil }, set: { if !$0 { renamingDepot = nil } })) {
            TextField("名稱", text: $renameText)
            Button("儲存") {
                if let depot = renamingDepot { onRenameDepot(depot.id, renameText) }
                renamingDepot = nil
            }
            Button("取消", role: .cancel) { renamingDepot = nil }
        }
        .scrollContentBackground(.hidden)
        .appWallpaper()
        .listStyle(.insetGrouped)
        .modifier(CompatListSectionSpacing())
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.large)
        .appNavigationBar()
        // W-352: in the bar, not a section, so a viewer who never reorders sees the page unchanged.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink("調整順序") { SettingsOrderView(order: $sectionOrder) }
            }
        }
    }

    /// W-352: one section of the page, in the order the viewer chose (`SettingsSectionOrder`).
    @ViewBuilder private func settingsSection(_ section: SettingsSection) -> some View {
        switch section {
        case .appearance:
            Section("外觀") {
                Picker("主題", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        case .player:
            // IOS-POC-17. Where a new playback starts; the player's own bar can switch one session
            // without touching this.
            //
            // IOS-POC-31: one row with a pop-up menu, not a row per engine — the page was too long.
            Section {
                Picker("播放器", selection: Binding(
                    get: { defaultEngine },
                    set: { kind in
                        PlaybackSession.shared.setGlobalDefaultEngine(kind)
                        defaultEngine = kind
                    }
                )) {
                    ForEach(PlaybackEngineKind.allCases, id: \.self) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .pickerStyle(.menu)
            } header: {
                Text("預設播放器")
            }

        case .speed:
            // IOS-POC-29. Read by the next title opened; a playing one keeps its speed.
            // IOS-POC-31: one row with a pop-up menu, as the engine above.
            Section {
                Picker("速度", selection: Binding(
                    get: { defaultSpeed },
                    set: { speed in
                        PlaybackSpeedPreference().setDefaultSpeed(speed)
                        defaultSpeed = speed
                    }
                )) {
                    ForEach(PlaybackSpeedPreference.choices, id: \.self) { speed in
                        Text(speed.formatted(.number.precision(.fractionLength(0...2))) + "×")
                            .accessibilityLabel(speed.formatted(.number.precision(.fractionLength(0...2))) + " 倍")
                            .tag(speed)
                    }
                }
                .pickerStyle(.menu)
                // The collapsed row is what VoiceOver meets first, and nothing guarantees an option's
                // label reaches it; stated here so it reads 「2 倍」, never 「2 乘」.
                .accessibilityValue(defaultSpeed.formatted(.number.precision(.fractionLength(0...2))) + " 倍")
            } header: {
                Text("預設播放速度")
            } footer: {
                Text("開新的影片時使用。同一部片換集沿用播放中調整的速度；播放中調整不會改變這裡的設定。2.5×、3× 在原生播放器不支援的影片上會改用 MPV。")
            }

        case .contentSource:
            // W-347: content sources right below the default speed (user 2026-12-03).
            Section {
                NavigationLink {
                    SiteChoiceList(sites: sites, source: source, selectedSiteID: $selectedSiteID, onOpenHome: onOpenHome)
                } label: {
                    LabeledContent("目前來源", value: currentSiteName)
                }
                // W-277: a site by its address. Local sites belong to a source, so there must be one (W-275 §4.4.3).
                NavigationLink("新增站台（自動偵測）") {
                    // Only the configuration's own: the same api added again renames the local site (W-275 §4.4).
                    AddSiteView(source: source, existingAPIs: LocalSites.remoteAPIs(sites.filter { !LocalSites.isLocal($0) }),
                                onAdd: onAddLocal)
                }
                .disabled(sites.isEmpty)
                if !localSites.isEmpty {
                    NavigationLink {
                        LocalSiteListView(sites: localSites, remoteAPIs: LocalSites.remoteAPIs(sites.filter { !LocalSites.isLocal($0) }),
                                          listedKeys: Set(sites.map(\.key)), onRename: onRenameLocal, onRemove: onRemoveLocal)
                    } label: {
                        LabeledContent("本機加入的站", value: "\(localSites.count) 個")
                    }
                }
                // IOS-POC-41C
                NavigationLink("檢查來源") { SourceCheckView(sites: sites, source: source) }
                // W-316 A6
                NavigationLink("站點順序與搜尋") { SearchSitesView(sites: sites, source: source) }
                // IOS-POC-41B: Android's 站點健康排序 and its 清空.
                Toggle("站點健康排序", isOn: $healthSort)
                // W-316 A10
                Toggle("略過一直失敗的站", isOn: $skipFailing)
                Button(healthCleared ? "站點健康記錄已清空" : "清除站點健康記錄", role: .destructive) {
                    Task { await SiteHealthStore.shared.clear(); healthCleared = true }
                }
                .disabled(healthCleared)
            } header: {
                Text("內容來源")
            } footer: {
                Text((sites.isEmpty ? "新增站台：請先加入設定來源，本機加入的站會跟著目前的設定來源。\n" : "")
                     + "來源清單的圓點依平常瀏覽、搜尋、詳情與播放的結果標示：綠色正常、黃色不確定、紅色常失敗，沒用過的站沒有圓點。開啟排序時較健康的來源排在前面；在「站點順序與搜尋」拖曳過的站固定排在最前，其餘才依健康或設定檔順序。開啟「略過一直失敗的站」時，全站台搜尋會暫時略過最近連續搜尋失敗 3 次以上的站，一週後或手動重試時再問。記錄只存在這支手機，也取決於當時的網路。")
            }

        case .savedSources:
            savedSection
        case .configSource:
            sourceSection

        case .adSkip:
            // IOS-POC-25: Android's 智慧去廣 (`Setting.isAdblock()`), on by default.
            Section {
                Toggle("智慧去廣", isOn: $adSkip)
                    .onChangeCompat(of: adSkip) { _, enabled in PlaybackSession.shared.setAdSkipEnabled(enabled) }
            } footer: {
                Text("HLS 點播影片偵測到插入的廣告片段時自動跳過。判斷不確定時照常播放。")
            }

        case .youtube:
            // W-212: YouTube addresses play from YouTube's own stream, as on FongMi; off goes back to sniffing.
            Section {
                Toggle("YouTube 直接播放", isOn: $youtubeDirect)
            } footer: {
                Text("YouTube 影片網址改用 App 的播放器直接播放。只在點播時向 YouTube 取得串流；遇到驗證、年齡或會員限制會停止並提示。YouTube 影片不提供下載。")
            }

        case .translation:
            // IOS-POC-31: one row that opens the list, not 67 rows on the settings page. Not a menu:
            // a menu cannot open scrolled to the source in use (the home screen's picker found that).
            // IOS-POC-32 D: Apple's on-device Translation, which in-app needs iOS 18.
            if #available(iOS 18.0, *) {
                Section {
                    Picker("日文翻譯", selection: Binding(
                        get: { japaneseTranslation },
                        set: { mode in
                            JapaneseTranslationPreference().setMode(mode)
                            japaneseTranslation = mode
                        }
                    )) {
                        ForEach(JapaneseTranslation.Mode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                } header: {
                    Text("日文翻譯")
                } footer: {
                    Text("詳情頁的日文片名與簡介翻成繁體中文，在手機上翻譯，文字不會送出。「詢問」顯示翻譯按鈕；「自動」在語言已下載時直接翻譯。第一次使用需要下載語言。")
                }
            }

        case .offline:
            // IOS-POC-47
            Section {
                Picker("預設畫質", selection: Binding(
                    get: { offlineMode },
                    set: { mode in
                        OfflineDownloadPreferences().mode = mode
                        offlineMode = mode
                    }
                )) {
                    ForEach(OfflineQualityMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                Toggle("看完後自動刪除", isOn: $offlineAutoDelete)
                    .onChangeCompat(of: offlineAutoDelete) { _, on in
                        OfflineDownloadPreferences().autoDeleteAfterWatching = on
                        // IOS-POC-52 (F13): every download follows it, not only the next ones.
                        Task { await OfflineDownloads.manager.setAutoDeleteEnabled(on) }
                    }
                Toggle("允許使用行動網路下載", isOn: $offlineCellular)
                    .onChangeCompat(of: offlineCellular) { _, on in
                        OfflineDownloadPreferences().allowsCellular = on
                        // IOS-POC-49: downloads already queued or running follow the change too.
                        Task { await OfflineDownloads.manager.setAllowsCellular(OfflineDownloadPreferences().allowsCellular) }
                    }
                Toggle("下載 60fps 高幀率版本", isOn: $offlineHighFrameRate)
                    .onChangeCompat(of: offlineHighFrameRate) { _, on in OfflineDownloadPreferences().prefersHighFrameRate = on }
            } header: {
                Text("離線下載")
            } footer: {
                Text("離線畫質最高 1080p。「智慧 1080p」優先 HEVC、SDR 與合理的低位元率；「最省空間」最高 720p。看完後自動刪除只在真正播放到結尾（或片尾自動跳下一集）後才刪除，拖到片尾不算；關閉後所有下載都不會自動刪除，開啟時依每集下載時的選擇。行動網路設定立即套用到所有未完成的下載；高幀率設定套用到之後開始的下載。")
            }

        case .storage:
            // IOS-POC-45C
            storageSection

        case .subtitles:
            Section {
                NavigationLink("線上字幕來源") { SubtitleSourceSettingsView() }
            } footer: {
                Text("OpenSubtitles 與射手網需要你自己申請的 API key／token，只存在這支手機的鑰匙圈。")
            }

        case .developer:
            if let site = sites.first(where: { $0.id == selectedSiteID }) ?? sites.first {
                Section("開發者") {
                    NavigationLink("WebHome 橋接驗證") { WebHomeView(site: site, sites: sites, source: source) }
                }
            }

        case .spiderTool:
            spiderToolSection
        }
    }
}

private extension SettingsView {
    /// IOS-POC-53: 清除無效檔案 and 初始化, on a page of their own.
    var storageSection: some View {
        Section {
            NavigationLink("儲存空間") { StorageMaintenanceView(saved: saved, source: source) }
        }
    }

    @ViewBuilder var sourceSection: some View {
        Section {
            LabeledContent("來源", value: sourceLabel)
            LabeledContent("上次更新", value: updatedLabel)
            Button("加入設定來源", action: onAskRemote)
            if isRemote {
                Button(refreshing ? "更新中…" : "重新整理", action: onRefresh).disabled(refreshing)
            }
            if sites.contains(where: { $0.isPythonSpider }) {
                NavigationLink("PY 版本與快取") {
                    PythonVersionsView(sites: sites, source: source, onUpdated: onPythonUpdated)
                }
            }
            if let depotURL = activeSource?.depot?.url {
                Button("重新整理倉清單") { onRefreshDepot(depotURL) }.disabled(refreshing)
            }
            Button("匯入本機檔案", action: onImport)
        } header: {
            Text("設定來源")
        } footer: {
            Text("目前支援 \(sites.count) 個來源：type-0／type-1／type-4 CMS，已移植的 csp_* Spider，drpy 與 Python 腳本。腳本只從設定檔自己的來源、且必須是 HTTPS 才會載入。遠端更新失敗時會保留上一份可用設定。")
        }
    }

    /// IOS-POC-61 S3 (plan §2.3). Replaces the 「Spider 腳本」 row.
    @ViewBuilder var spiderToolSection: some View {
        Section {
            LabeledContent("狀態", value: spiderToolStatus)
            ForEach(spiderToolReleaseNotes, id: \.sequence) { note in
                // Untrusted plain text: `verbatim` renders no Markdown or links; collapsed, so 4 KB never buries the buttons.
                DisclosureGroup("版本說明 \(note.version)（序號 \(note.sequence)）") {
                    Text(verbatim: note.notes).font(.footnote).textSelection(.enabled)
                }
            }
            // A configuration's own compatibility pack still wins over the official one (plan §3.4).
            if !packStatus.isEmpty { LabeledContent("設定檔相容包", value: packStatus) }
            if let spiderToolCheckedAt {
                LabeledContent("上次檢查") {
                    Text("\(spiderToolCheckedAt.formatted(date: .abbreviated, time: .shortened))\n\(spiderToolNote)")
                        .multilineTextAlignment(.trailing)
                }
            }
            Button(spiderToolBusy ? "檢查中…" : "檢查更新", action: onCheckSpiderTool).disabled(spiderToolBusy)
            Button("重設", role: .destructive) { confirmingSpiderToolReset = true }.disabled(spiderToolBusy)
        } header: {
            Text("爬蟲工具")
        } footer: {
            Text("只在按下「檢查更新」時連網。下載的更新包驗過 SHA-256 才會採用，失敗時一律保留目前的版本；播放中下載的版本在關閉播放器後套用。設定檔另有相容包時，以相容包優先。")
        }
        .confirmationDialog("重設爬蟲工具？", isPresented: $confirmingSpiderToolReset, titleVisibility: .visible) {
            Button("重設", role: .destructive, action: onResetSpiderTool)
            Button("取消", role: .cancel) {}
        } message: {
            Text("刪除已下載的爬蟲工具，需要爬蟲工具的來源要重新下載後才能使用。已存來源、觀看記錄、收藏與設定都不受影響。")
        }
    }

    /// IOS-POC-10D. Names, not addresses — the address is what the viewer had to read before.
    @ViewBuilder var savedSection: some View {
        // W-311: with no depot the list is one section, exactly as before; with depots, one section per depot and
        // the sources added one by one under 「其他」.
        if saved.groups.contains(where: { $0.depot != nil }) {
            ForEach(saved.groups) { group in
                Section {
                    savedRows(group.sources)
                } header: {
                    if let depot = group.depot {
                        HStack {
                            Text("多倉：\(depot.name)")
                            Spacer()
                            Button("改名") {
                                renameText = depot.name
                                renamingDepot = depot
                            }
                            .font(.caption)
                        }
                    } else {
                        Text("其他")
                    }
                } footer: {
                    if let url = group.depot?.url { Text(url.absoluteString).lineLimit(1).truncationMode(.middle) }
                }
            }
        } else if !saved.sources.isEmpty {
            Section("已存來源") { savedRows(saved.sources) }
        }
    }

    @ViewBuilder private func savedRows(_ sources: [SavedSource]) -> some View {
        ForEach(sources) { entry in
            Button {
                onUseSaved(entry)
                onOpenHome()
            } label: {
                HStack {
                    Text(entry.displayName).foregroundStyle(.primary)
                    Spacer()
                    if entry.id == activeSourceID {
                        Image(systemName: "checkmark").foregroundStyle(appAccent)
                    }
                }
                .contentShape(Rectangle())
            }
            .swipeActions(edge: .trailing) {
                Button("刪除", role: .destructive) { onForget(entry) }
                Button("改名") {
                    renameText = entry.name
                    renaming = entry
                }
                .tint(.blue)
            }
        }
    }

    /// IOS-POC-31: the source the 內容來源 row names — the home screen's fallback when none is chosen.
    var currentSiteName: String {
        zhTW((sites.first { $0.id == selectedSiteID } ?? sites.first)?.name.displayName ?? "—")
    }

    /// Which saved entry the live configuration came from, so the list can tick it.
    var activeSourceID: SavedSource.ID? {
        guard case .remote(let url) = source else { return nil }
        return url.absoluteString
    }

    /// W-311: the saved entry on screen, for its depot.
    var activeSource: SavedSource? { saved.source(id: activeSourceID) }

    var isRemote: Bool {
        if case .remote = source { return true }
        return false
    }

    var sourceLabel: String {
        switch source {
        case .imported: "本機匯入檔案"
        case .remote(let url):
            // W-311: an entry of a depot is named with its depot; any other source shows its address, as before.
            if let entry = activeSource, let depot = entry.depot { "\(entry.displayName)（多倉：\(depot.name)）" } else { url.absoluteString }
        }
    }

    var updatedLabel: String {
        guard let updatedAt else { return "尚未記錄" }
        return updatedAt.formatted(date: .abbreviated, time: .shortened)
    }
}

/// W-352: the settings page's sections, dragged into the viewer's order.
private struct SettingsOrderView: View {
    @Binding var order: [SettingsSection]

    /// Sections this build or iOS never shows are left out; `merge` puts them back at their default place.
    private var shown: [SettingsSection] { order.filter(\.isAvailable) }

    var body: some View {
        List {
            Group {
            Section {
                ForEach(shown, id: \.self) { Text($0.title) }
                    .onMove { from, to in
                        var moved = shown
                        moved.move(fromOffsets: from, toOffset: to)
                        order = SettingsSection.merge(moved.map(\.rawValue))
                        SettingsSectionOrder().set(order)
                    }
            } footer: {
                Text("按住右側的把手上下拖曳，設定頁立即照新的順序顯示。「已存來源」「開發者」只有在有內容時才會出現在設定頁。")
            }
            Section {
                Button("恢復預設順序") {
                    SettingsSectionOrder().reset()
                    order = SettingsSectionOrder().sections
                }
                .disabled(order == SettingsSection.allCases)
            }
            }
            .listRowBackground(appSurface)
        }
        .environment(\.editMode, .constant(.active))
        .scrollContentBackground(.hidden)
        .appWallpaper()
        .listStyle(.insetGrouped)
        .navigationTitle("調整順序")
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationBar()
    }
}

private extension SettingsSection {
    var title: String {
        switch self {
        case .appearance: "外觀"
        case .player: "預設播放器"
        case .speed: "預設播放速度"
        case .contentSource: "內容來源"
        case .savedSources: "已存來源"
        case .configSource: "設定來源"
        case .adSkip: "智慧去廣"
        case .youtube: "YouTube 直接播放"
        case .translation: "日文翻譯"
        case .offline: "離線下載"
        case .storage: "儲存空間"
        case .subtitles: "線上字幕來源"
        case .developer: "開發者"
        case .spiderTool: "爬蟲工具"
        }
    }

    var isAvailable: Bool {
        switch self {
        case .translation:
            if #available(iOS 18.0, *) { true } else { false }
        default: true
        }
    }
}

/// IOS-POC-41B: Android's `site_health_sort`, on by default as there.
private let siteHealthSortKey = "webhtv.siteHealthSort"
/// W-316 A10 (Manager #9050): its own switch, so a viewer who orders sites by hand still skips the dead ones.
private let skipFailingSitesKey = "webhtv.search.skipFailingSites"

/// IOS-POC-41B: one call's outcome for the source list's dot. Never waits on the store.
private func recordHealth(_ event: SiteHealth.Event, succeeded: Bool, site: Site, source: ConfigSource) {
    let siteID = site.id, identity = source.identity
    Task { await SiteHealthStore.shared.record(event, succeeded: succeeded, siteID: siteID, source: identity) }
}

/// A cancelled call says nothing about the site; Android skips `CancellationException` too.
private func isCancellation(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
}

private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
    Int((ContinuousClock.now - start) / .milliseconds(1))
}

/// Android's green, yellow and red; a site with no record has no dot, so an unused list is unchanged.
private struct SiteHealthDot: View {
    let status: SiteHealth.Status?

    var body: some View {
        switch status {
        case .good: dot(Color(red: 0x0B / 255, green: 0x80 / 255, blue: 0x43 / 255), "健康")
        case .warn: dot(Color(red: 1, green: 0xD5 / 255, blue: 0x4F / 255), "不確定")
        case .bad: dot(Color(red: 1, green: 0x52 / 255, blue: 0x52 / 255), "常失敗")
        case .unknown, nil: EmptyView()
        }
    }

    private func dot(_ color: Color, _ label: String) -> some View {
        Circle().fill(color).frame(width: 9, height: 9).accessibilityLabel("站點狀態：\(label)")
    }
}

/// W-277 (W-275 §4.5): address → detection progress → preview → 試播第一集 → 加入.
private struct AddSiteView: View {
    let source: ConfigSource
    /// The configuration's own normalized apis: those are not added as local sites.
    let existingAPIs: Set<String>
    let onAdd: (LocalSite) -> Void
    @State private var address = ""
    @State private var name = ""
    @State private var attempts: [SiteDetector.Attempt] = []
    @State private var found: SiteDetector.Found?
    @State private var message: String?
    @State private var detecting: Task<Void, Never>?
    @State private var added = false

    var body: some View {
        List {
            Section {
                TextField("站台網址，例如 example.com", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("名稱（可不填）", text: $name)
                if detecting == nil {
                    Button("偵測", action: detect).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    HStack {
                        ProgressView()
                        Text("偵測中…")
                        Spacer()
                        Button("取消") { detecting?.cancel() }
                    }
                }
            } footer: {
                Text("依序試苹果CMS 採集介面（v10、v8 的 JSON 與 XML），都不行再試苹果CMS 網頁版型；一次一個，並實際讀取影片清單和一部影片的詳情確認能用。不會搜尋，也不送任何登入資料。加入的站只存在這支手機，跟著目前的設定來源。")
            }
            if !attempts.isEmpty {
                Section("試過的格式") {
                    ForEach(Array(attempts.enumerated()), id: \.offset) { _, attempt in
                        LabeledContent(attempt.candidate.label + (attempt.candidate.url.scheme == "http" ? "（http）" : ""),
                                       value: attempt.failure?.message ?? "可用")
                    }
                }
            }
            if let message {
                Section { Text(message).foregroundStyle(.red) }
            }
            if let found {
                Section("結果") {
                    LabeledContent("格式", value: found.candidate.label)
                    LabeledContent("介面", value: found.candidate.url.absoluteString)
                    if found.isInsecure {
                        Label("未加密（http）：網路上的第三方可能看到或改動內容", systemImage: "lock.open").foregroundStyle(.orange)
                    }
                    LabeledContent("分類", value: "\(found.categoryCount) 個")
                    LabeledContent("第一部", value: found.firstTitle.name)
                    LabeledContent("線路", value: "\(found.lineCount) 條，第一條 \(found.episodeCount) 集")
                    LabeledContent("播放", value: found.isDirect ? "直連可播" : "需嗅探或解析，可能無法播放")
                    if let site = candidate?.site {
                        NavigationLink("試播第一集") { VodView(site: site, summary: found.firstTitle, source: source) }
                    }
                    Button(added ? "已加入" : "加入", action: add).disabled(added)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .appWallpaper()
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("新增站台")
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationBar()
        .onDisappear { detecting?.cancel() }
    }

    private var candidate: LocalSite? { found?.localSite(named: name) }

    private func detect() {
        // The progress and the preview appear below the fields; the keyboard would cover them.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        attempts = []
        found = nil
        message = nil
        added = false
        let input = address
        detecting = Task {
            // W-275 §4.6: the format and the result only, never the address or a title.
            // W-278: a web template runs through the engine a listed XBPQ site gets, but in a session of its own
            // that is never cached and goes when detection ends (Reviewer C-3); without the engine, say so (C-1).
            let resolver = CSPSourceResolver(source: source)
            let detector = SiteDetector(makeSpiderClient: { site in
                guard resolver.canResolve(site) else { throw SiteDetector.Failure.needsSpiderTool }
                return .spider(try await resolver.session(for: site), site)
            })
            let outcome = await detector.detect(input) { attempt in
                print("[site-detect] \(attempt.candidate.format.rawValue) type \(attempt.candidate.type) -> \(attempt.failure?.message ?? "ok")")
                Task { @MainActor in attempts.append(attempt) }
            }
            switch outcome {
            case .found(let result): found = result
            case .failed(let tried):
                attempts = tried
                message = Task.isCancelled ? "已取消" : tried.isEmpty ? "沒有可試的格式" : "找不到可用的苹果CMS 介面，這個站不能自動加入。"
            case .invalidInput: message = "請輸入 http 或 https 網址。"
            }
            detecting = nil
        }
    }

    private func add() {
        guard let site = candidate else { return }
        // A web template has no api to compare (W-275 §9.3); the same address again renames it.
        guard site.ext != nil || LocalSites.normalizedAPI(site.api).map({ !existingAPIs.contains($0) }) == true else {
            message = "目前的設定已有這個站，不用再加。"
            return
        }
        onAdd(site)
        added = true
        message = nil
    }
}

/// W-277: the current source's local sites — rename, delete, and which ones the configuration now carries itself.
private struct LocalSiteListView: View {
    let sites: [LocalSite]
    let remoteAPIs: Set<String>
    /// The keys listed now; a local site missing from them is either shadowed or waiting for the spider tool.
    let listedKeys: Set<String>
    let onRename: (String, String) -> Void
    let onRemove: (String) -> Void
    @State private var renaming: LocalSite?
    @State private var renameText = ""

    var body: some View {
        List {
            Section {
                ForEach(sites) { site in
                    Button {
                        renameText = site.name
                        renaming = site
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(site.name).foregroundStyle(.primary)
                            Text(site.detectedFrom + "・" + (URL(string: site.address)?.host ?? site.address)
                                 + (site.isInsecure ? "・未加密" : "")).font(.caption).foregroundStyle(.secondary)
                            if LocalSites.isShadowed(site, by: remoteAPIs) {
                                Text("遠端設定已有此站，未顯示").font(.caption).foregroundStyle(.orange)
                            } else if !listedKeys.contains(site.key) {
                                Text("等爬蟲工具，暫不顯示").font(.caption).foregroundStyle(.orange)
                            }
                        }
                    }
                }
                .onDelete { offsets in offsets.map { sites[$0].key }.forEach(onRemove) }
            } footer: {
                Text("點一下改名，左滑刪除。這些站只存在這支手機、只屬於目前的設定來源，不會隨備份還原。刪除後收藏與觀看紀錄會保留，加回同一個介面就會接回。")
            }
        }
        .alert("重新命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名稱", text: $renameText)
            Button("儲存") {
                if let site = renaming, !renameText.trimmingCharacters(in: .whitespaces).isEmpty { onRename(site.key, renameText) }
                renaming = nil
            }
            Button("取消", role: .cancel) { renaming = nil }
        }
        .scrollContentBackground(.hidden)
        .appWallpaper()
        .navigationTitle("本機加入的站")
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationBar()
    }
}

/// W-277: the 本機 mark on a site the viewer added by address (W-275 §4.4).
private struct LocalSiteMark: View {
    let site: Site
    var body: some View {
        if LocalSites.isLocal(site) {
            Text("本機").font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().strokeBorder(.secondary))
        }
    }
}

/// IOS-POC-31: the settings page's 內容來源, one screen down. Opens on the source in use, as the home
/// screen's picker does; choosing one goes back to the home screen with it, as the list on the
/// settings page used to.
private struct SiteChoiceList: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let sites: [Site]
    let source: ConfigSource
    @Binding var selectedSiteID: Site.ID?
    let onOpenHome: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(siteHealthSortKey) private var healthSort = true
    @State private var health: [Site.ID: SiteHealth] = [:]

    private var currentID: Site.ID? {
        (sites.first { $0.id == selectedSiteID } ?? sites.first)?.id
    }

    var body: some View {
        ScrollViewReader { proxy in
            // W-317: the viewer's own order first, then health or the configuration's.
            List(SiteOrder.apply(sites, pinned: SiteOrderStore().pinned(in: source.identity), health: healthSort ? health : nil)) { site in
                Button {
                    selectedSiteID = site.id
                    dismiss()
                    onOpenHome()
                } label: {
                    HStack {
                        Text(zhTW: site.name.displayName).foregroundStyle(.primary)
                        LocalSiteMark(site: site)
                        Spacer()
                        SiteHealthDot(status: health[site.id]?.status)
                        if site.id == currentID {
                            Image(systemName: "checkmark").foregroundStyle(appAccent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .id(site.id)
                .listRowBackground(appRaisedSurface.opacity(0.72))
            }
            .scrollContentBackground(.hidden)
            // After the rows exist, as on the home screen's picker; on the stack it would scroll nothing.
            // After the health too (IOS-POC-41B), which may reorder them.
            .task {
                health = await SiteHealthStore.shared.health(in: source.identity)
                if let currentID { proxy.scrollTo(currentID, anchor: .center) }
            }
        }
        .appWallpaper()
        .navigationTitle("內容來源")
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationBar()
    }
}

/// W-316 A6: which of the configuration's searchable sites 全站台搜尋 asks. Saved on every switch.
/// W-317: also the viewer's own site order — every site, as the pickers show them; a dragged site is pinned.
private struct SearchSitesView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    @AppStorage(siteHealthSortKey) private var healthSort = true
    let sites: [Site]
    let source: ConfigSource

    @State private var excluded: Set<Site.ID> = []
    @State private var pinned: [Site.ID] = []
    @State private var health: [Site.ID: SiteHealth] = [:]
    /// The app's own 排序／完成 rather than `EditButton`, whose title the system gives in English here.
    @State private var editMode = EditMode.inactive

    private var shown: [Site] { SiteOrder.apply(sites, pinned: pinned, health: healthSort ? health : nil) }

    var body: some View {
        let shown = shown, searchable = Set(AggregateSearch.sites(from: sites).map(\.id))
        List {
            Section {
                ForEach(shown) { site in
                    row(site, searchable: searchable.contains(site.id))
                        .swipeActions {
                            if pinned.contains(site.id) {
                                Button("取消自訂") { setPinned(pinned.filter { $0 != site.id }) }
                            }
                        }
                }
                .onMove { from, to in
                    guard let index = from.first else { return }
                    setPinned(SiteOrder.moved(shown, from: index, to: to, pinned: pinned))
                }
            } footer: {
                Text("按「排序」拖曳：拖過的站（圖釘）固定排在最前，左滑可取消自訂；其餘依「站點健康排序」或設定檔順序。首頁換站與全站台搜尋都照這個順序。關掉開關的站不會出現在全站台搜尋。只對目前的設定來源有效。")
            }
            .listRowBackground(appSurface)
            Section {
                Button("恢復設定檔順序", role: .destructive) { setPinned([]) }
                    .disabled(pinned.isEmpty)
            }
            .listRowBackground(appSurface)
        }
        .scrollContentBackground(.hidden)
        .appWallpaper()
        .navigationTitle("站點順序與搜尋")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.editMode, $editMode)
        .toolbar {
            Button(editMode.isEditing ? "完成" : "排序") { editMode = editMode.isEditing ? .inactive : .active }
        }
        .appNavigationBar()
        .onAppear {
            excluded = SearchExclusions().sites(in: source.identity)
            pinned = SiteOrderStore().pinned(in: source.identity)
        }
        .task { health = await SiteHealthStore.shared.health(in: source.identity) }
    }

    @ViewBuilder private func row(_ site: Site, searchable: Bool) -> some View {
        let name = HStack(spacing: 6) {
            if pinned.contains(site.id) {
                Image(systemName: "pin.fill").font(.caption).foregroundStyle(appAccent).accessibilityLabel("自訂順序")
            }
            Text(zhTW: site.name.displayName)
        }
        if searchable {
            Toggle(isOn: Binding(get: { !excluded.contains(site.id) }, set: { on in
                if on { excluded.remove(site.id) } else { excluded.insert(site.id) }
                SearchExclusions().set(excluded, in: source.identity)
            })) { name }
        } else {
            name
        }
    }

    private func setPinned(_ ids: [Site.ID]) {
        SiteOrderStore().set(ids, in: source.identity, keeping: sites)
        pinned = SiteOrderStore().pinned(in: source.identity)
    }
}

/// IOS-POC-41C: every source in the configuration, driven the way the app drives one, grouped by
/// where it stopped. The results also go into IOS-POC-41B's records, so the source lists' dots
/// cover sites never opened by hand — unless the device turned out to be offline, when nothing is
/// written. Leaving the screen stops the check; what finished is kept.
private struct SourceCheckView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let sites: [Site]
    let source: ConfigSource

    @State private var results: [SourceCheck.Result] = []
    @State private var task: Task<Void, Never>?
    @State private var checkedAt = Date()
    @State private var offline = false

    private var report: String {
        SourceCheck.report(results, of: sites.count, source: source.identity, at: checkedAt)
    }

    var body: some View {
        List {
            Section {
                Button(task != nil ? "停止檢查" : results.isEmpty ? "開始檢查" : "重新檢查") {
                    if task != nil { task?.cancel() } else { start() }
                }
                if task != nil || !results.isEmpty {
                    LabeledContent("已檢查", value: "\(results.count)／\(sites.count)")
                }
                if offline {
                    Text("裝置沒有網路連線，檢查已停止，這次的結果沒有記錄。").foregroundStyle(.red)
                }
                if task == nil, !results.isEmpty {
                    ShareLink("分享報告", item: report)
                }
            } footer: {
                Text("逐站打開首頁、第一部影片的詳情與第一集的播放網址，確認讀得到影片；同時檢查 8 站，每站最多 90 秒。結果取決於當下的網路，也會更新來源清單的圓點。")
            }
            ForEach(SourceCheck.Category.allCases, id: \.self) { category in
                let rows = results.filter { $0.category == category }
                if !rows.isEmpty {
                    Section("\(category.label)（\(rows.count)）") {
                        ForEach(rows, id: \.index) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(zhTW: row.site.name.displayName)
                                if let detail = row.detail {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .appWallpaper()
        .navigationTitle("檢查來源")
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationBar()
        .onDisappear { task?.cancel() }
    }

    private func start() {
        results = []
        offline = false
        checkedAt = Date()
        let sites = sites, source = source
        task = Task {
            for await result in SourceCheck.run(sites, resolver: CSPSourceResolver(source: source)) {
                if case .unreachable(let failure) = result.verdict, failure.failure == .offline {
                    offline = true
                    break
                }
                results.append(result)
            }
            // A stopped check keeps what finished; an offline one would blame every site.
            if !offline { await SiteHealthStore.shared.record(results, source: source.identity) }
            task = nil
        }
    }
}

/// IOS-POC-32 D: offers, runs and labels the on-device translation of a detail's Japanese title and
/// synopsis. A `TranslationSession` is only ever used inside `translationTask`'s action: one used
/// after its view is gone is a crash.
@available(iOS 18.0, *)
private struct JapaneseTranslationBar: View {
    private static let source = Locale.Language(identifier: "ja")
    /// By source text, for the app's lifetime, so reopening a title does not translate it again.
    @MainActor private static var cache: [String: String] = [:]

    let texts: JapaneseTranslation.Texts
    let mode: JapaneseTranslation.Mode
    @Binding var translation: JapaneseTranslation.Texts?
    @Binding var showsOriginal: Bool
    @State private var status: LanguageAvailability.Status?
    /// Traditional Chinese as the framework itself names it, taken from its own list rather than
    /// written here, so a hand-written `zh-Hant` it spells differently cannot read as unsupported
    /// (IOS-POC-32D-1; whether it ever did is not known).
    @State private var target: Locale.Language?
    @State private var configuration: TranslationSession.Configuration?
    @State private var working = false
    @State private var failed = false

    var body: some View {
        // A stack, never a `Group`, and never empty (IOS-POC-32D-2). A `Group` hands its modifiers
        // to its children, and before the first check there is no child: `.task` never ran, so
        // nothing below ever appeared — not the button, not even the unsupported message.
        VStack(alignment: .leading, spacing: 4) {
            if translation != nil {
                HStack(spacing: 12) {
                    Text("機器翻譯").font(.caption).foregroundStyle(.secondary)
                    Button(showsOriginal ? "顯示譯文" : "顯示原文") { showsOriginal.toggle() }
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 44)
                }
            } else if status == .unsupported {
                // Said, not hidden: an absent button looked exactly like a setting left off.
                Text("這支手機目前不支援把日文翻成繁體中文。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if status != nil {
                // Not downloaded yet is offered too: the first translation shows the system's
                // download prompt.
                VStack(alignment: .leading, spacing: 4) {
                    Button(failed ? "重試翻譯" : "翻譯成中文") { start() }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .disabled(working)
                    if failed {
                        Text("翻譯沒有完成，顯示原文。請確認已下載日文與中文（繁體）翻譯語言；刪除過系統「翻譯」App 時，請重新安裝。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: texts) {
            guard !texts.isEmpty else { return }
            // A fresh `LanguageAvailability` per call: it is not Sendable, and one value carried
            // across two suspensions is what Swift 6 rejects.
            let supported = await LanguageAvailability().supportedLanguages
            guard let chinese = supported.first(where: {
                $0.languageCode == .chinese && $0.maximalIdentifier.contains("Hant")
            }) else { status = .unsupported; return }
            target = chinese
            status = await LanguageAvailability().status(from: Self.source, to: chinese)
            if mode == .auto, status == .installed { start() }
        }
        .translationTask(configuration) { session in
            await translate(with: session)
        }
    }

    private func start() {
        failed = false
        working = true
        if configuration == nil {
            configuration = TranslationSession.Configuration(source: Self.source, target: target)
        } else {
            configuration?.invalidate()
        }
    }

    /// Any failure — cancelled download, a pair the device cannot do, Translation's error 16 after
    /// the system app was deleted — keeps the original on screen and the button to try again.
    private func translate(with session: TranslationSession) async {
        defer { working = false }
        do {
            var result = JapaneseTranslation.Texts()
            if let title = texts.title { result.title = try await Self.translated(title, session) }
            if let synopsis = texts.synopsis { result.synopsis = try await Self.translated(synopsis, session) }
            translation = result
            showsOriginal = false
        } catch {
            failed = true
        }
    }

    @MainActor private static func translated(_ text: String, _ session: TranslationSession) async throws -> String {
        if let hit = cache[text] { return hit }
        let output = try await session.translate(text).targetText
        if cache.count >= 200 { cache.removeAll() }
        cache[text] = output
        return output
    }
}

private struct VodView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    @ObservedObject private var favoritesModel = favoriteLibrary
    @ObservedObject private var followsModel = followCenter
    /// W-313: following stopped at `FollowStore.limit`.
    @State private var followFull = false
    @State private var followScreenID = UUID()
    @ObservedObject private var downloadsModel = offlineLibrary
    let site: Site
    let summary: Vod
    let source: ConfigSource
    @State private var detail: Vod?
    @State private var playing = false
    @State private var error: String?
    @State private var playbackError: String?
    /// W-217: the YouTube video a stopped play can still be watched at.
    @State private var playbackYouTube: URL?
    @Environment(\.openURL) private var openURL
    /// The episode the built-in player is on, so an auto-advance knows where it is in the line
    /// (IOS-POC-14). Held here rather than in `PlaybackSession`, which deliberately knows nothing
    /// about sites, flags or how an episode becomes a URL.
    @State private var playingEpisode: Episode?
    /// W-263: the line `playingEpisode` is on; nil for a downloaded episode, which never switches.
    @State private var playingFlag: String?
    /// W-263: the round of lines the failing episode is being tried on; nil until a failure.
    @State private var lineRound: VodLineSwitcher?
    /// W-263: the viewer stopped the switching for this episode.
    @State private var lineSwitchStopped = false
    /// W-263: where the episode had got to before the round, for every line it tries.
    @State private var lineResume: Double?
    @State private var resolving = false
    /// IOS-POC-47: the download sheet's episode, once its stream has been read.
    @State private var downloadDraft: OfflineDownloadDraft?
    @State private var downloadError: String?
    /// IOS-POC-49: 全部下載's episodes, while its confirmation is up.
    @State private var downloadAll: OfflineDownloadAllPlan?
    /// What was watched last, if anything. Marks the episode in the grid (R4) and supplies the
    /// remembered quality playback starts on (R6).
    @State private var watched: WatchHistory?
    /// Which 100-episode block each flag is showing. Keyed by flag name because the lines
    /// carry different episode counts.
    @State private var episodeChunk: [String: Int] = [:]
    /// IOS-POC-10G: the line on show. Every line used to be stacked down the page with its own
    /// full grid, so a title with four lines and eighty episodes meant scrolling past three
    /// hundred buttons to reach the bottom one.
    @State private var selectedFlag: String?
    @State private var showsPoster = false
    @State private var synopsisExpanded = false
    /// IOS-POC-32 D: the machine translation of a Japanese title and synopsis, and whether the
    /// original is on show instead. Display only, like every other header string.
    @State private var translation: JapaneseTranslation.Texts?
    @State private var showsOriginal = false
    /// Read when the screen opens, not when this value is made: a grid builds every card's
    /// `VodView` as it draws, so a setting changed after that never reached the screen (IOS-POC-32D-1).
    @State private var translationMode = JapaneseTranslation.Mode.off
    /// The synopsis as shown (at most four lines) and in full, so 更多 appears only when the limit
    /// actually hides something, at any text size or screen width.
    @State private var synopsisShownHeight: CGFloat = 0
    @State private var synopsisFullHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The detail call, out of `body`'s `.task` so the type checker can still read `body`.
    /// IOS-POC-41B: Android's `recordDetailHealth` — once per opening, a title that came back.
    private func loadDetail() async {
        let started = ContinuousClock.now
        do {
            let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
            detail = try await client.detail(id: summary.id)
            recordHealth(.detail(milliseconds: elapsedMilliseconds(since: started)), succeeded: detail != nil,
                         site: site, source: source)
            // IOS-POC-48: a favourite's snapshot takes what this detail filled in (A6), and its lines
            // are kept in memory for telling the real final episode (A12).
            if let detail {
                await favoriteLibrary.detailLoaded(favoriteIdentity, snapshot: favoriteSnapshot, lines: detail.flags)
                await followCenter.detailLoaded(favoriteIdentity, detail: detail)
            }
        } catch {
            self.error = error.localizedDescription
            if !isCancellation(error) {
                recordHealth(.detail(milliseconds: elapsedMilliseconds(since: started)), succeeded: false,
                             site: site, source: source)
            }
        }
    }

    var body: some View {
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 24) {
                    detailHeader(detail)
                    VStack(alignment: .leading, spacing: 24) {
                        primaryPlayButton(detail)
                        seasonLinks(detail)
                        metadataRows(detail)
                        if let flag = currentFlag(in: detail.flags) { episodeSection(detail, flag: flag) }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 28)
                }
            } else if let error {
                CompatContentUnavailableView("詳情載入失敗", systemImage: "exclamationmark.triangle", description: Text(error))
                    .padding(.top, 80)
            } else {
                ProgressView("載入詳情").frame(maxWidth: .infinity).padding(.top, 80)
            }
        }
        .appWallpaper()
        .appNavigationBar()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { detailFollow }
            ToolbarItem(placement: .topBarTrailing) { detailFavorite }
        }
        // W-313: no spider check is started while a detail is on screen (§4.3).
        .onAppear { followCenter.screenAppeared(followScreenID) }
        .onDisappear { followCenter.screenDisappeared(followScreenID) }
        .alert("追更已達上限", isPresented: $followFull) {
            Button("好", role: .cancel) {}
        } message: {
            Text("最多追更 \(FollowStore.limit) 部，請先在「記錄」取消一些。")
        }
        .sheet(isPresented: $showsPoster) {
            NavigationStack {
                VodPoster(picture: posterPicture).padding(20).appWallpaper()
                    .navigationTitle("作品海報").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { showsPoster = false } }
                    .appNavigationBar()
            }
        }
        .task {
            translationMode = JapaneseTranslationPreference().mode
            await WatchHistoryStore.shared.migrateSiteIdentities(in: [site])
            watched = await WatchHistoryStore.shared.record(forKey: historyKey)
            await loadDetail()
        }
        // An episode goes straight to the player (2026-09-23, the user's request): the picker page
        // in between held one button, plus a quality menu no source in this configuration fills.
        .fullScreenCover(isPresented: $playing, onDismiss: {
            // The hook belongs to this playback. Closing the player must not leave this screen
            // answering for a player it does not own.
            PlaybackSession.shared.onPlaylistFinished = nil
            PlaybackSession.shared.advance = nil
            PlaybackSession.shared.episodeStepper = nil
            PlaybackSession.shared.episodeSteps = EpisodeSteps()
            // IOS-POC-15C: stop an unfinished resolve; a finished one stays for a hand-picked next
            // episode on this screen and is consumed or dropped by `take` / `onDisappear` (W-372).
            PlaybackSession.shared.prefetchNext = nil
            PlaybackSession.shared.prefetch.cancelInFlight()
            playingEpisode = nil
            Task { watched = await WatchHistoryStore.shared.record(forKey: historyKey) }
        }) { PlayerView() }
        .onDisappear {
            if !playing { PlaybackSession.shared.prefetch.invalidate() }
        }
        .alert("無法播放", isPresented: Binding(get: { playbackError != nil }, set: { if !$0 { playbackError = nil } })) {
            if let playbackYouTube {
                Button("用 YouTube App 開啟") { openURL(playbackYouTube) }
            }
            Button("好", role: .cancel) {}
        } message: {
            Text(playbackError ?? "")
        }
        .alert("無法下載", isPresented: Binding(get: { downloadError != nil }, set: { if !$0 { downloadError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(downloadError ?? "")
        }
        .sheet(item: $downloadDraft) { OfflineDownloadSheet(draft: $0) }
    }

    private var posterPicture: String {
        if !LibraryPosterRepair.supports(site), !summary.picture.isEmpty { return summary.picture }
        let fresh = (detail?.picture ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return fresh.isEmpty ? summary.picture : fresh
    }

    /// W-313 方案 C: the later season following found on this site, and 找其他季 — every site's search for
    /// the series name, on the viewer's tap only (§6.1).
    @ViewBuilder private func seasonLinks(_ detail: Vod) -> some View {
        if EpisodeListing.isFollowable(flags: detail.flags, typeName: detail.typeName) {
            let series = SeriesTitle(detail.name.isEmpty ? summary.name : detail.name)
            HStack(spacing: 16) {
                if let later = followCenter.follow(favoriteIdentity)?.newSeason {
                    NavigationLink {
                        VodView(site: site, summary: Vod(id: later.vodID, name: later.name, picture: ""), source: source)
                    } label: {
                        Label(title: { Text(zhTW: "可能有新季：\(later.name)").lineLimit(1) },
                              icon: { Image(systemName: "sparkles") })
                    }
                }
                if series.special == nil, series.baseKey.count >= 2 {
                    NavigationLink {
                        AggregateSearchView(sites: OfflineAppContext.shared.sites, source: source,
                                            initialQuery: series.baseDisplay, embedded: true)
                    } label: {
                        Label("找其他季", systemImage: "square.stack.3d.up")
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
        }
    }

    /// W-313: a series can be followed once its episodes are on screen; a film or a one-episode line cannot.
    @ViewBuilder private var detailFollow: some View {
        if let detail, favoriteIdentity.isComplete,
           EpisodeListing.isFollowable(flags: detail.flags, typeName: detail.typeName) {
            FollowToggle(isFollowing: followCenter.follow(favoriteIdentity) != nil) {
                let identity = favoriteIdentity, summary = summary, siteName = site.name
                Task {
                    if !(await followCenter.toggle(identity, summary: summary, detail: detail, siteName: siteName)) {
                        followFull = true
                    }
                }
            }
        }
    }

    private var detailFavorite: some View {
        FavoriteToggle(isFavorite: favoriteLibrary.contains(favoriteIdentity)) {
            let identity = favoriteIdentity, snapshot = favoriteSnapshot
            Task { await favoriteLibrary.toggle(identity, snapshot: snapshot) }
        }
        .disabled(!favoriteIdentity.isComplete)
    }

    private func detailHeader(_ detail: Vod) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { showsPoster = true } label: {
                CinematicHeroArt(picture: posterPicture).frame(height: 310)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("檢視完整作品海報")
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: translated(\.title) ?? zhTW(displayName))
                    .font(.largeTitle.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                if translationMode != .off {
                    if #available(iOS 18.0, *) {
                        JapaneseTranslationBar(texts: JapaneseTranslation.texts(title: displayName,
                                                   synopsis: metadata(\.content, in: detail)),
                                               mode: translationMode, translation: $translation,
                                               showsOriginal: $showsOriginal)
                    }
                }
                let facts = factsLine(detail)
                if !facts.isEmpty { Text(zhTW: facts).font(.subheadline).foregroundStyle(.secondary) }
                let remarks = summary.remarks.isEmpty ? detail.remarks : summary.remarks
                if !remarks.isEmpty { Text(zhTW: remarks).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
                Text(zhTW: site.name.displayName).font(.caption.weight(.semibold))
                    .foregroundStyle(appAccent)
            }
            .padding(.horizontal, 20)
        }
    }

    private func primaryPlayButton(_ detail: Vod) -> some View {
        Button { Task { await playNow(detail.flags) } } label: {
            HStack(spacing: 9) {
                if resolving { ProgressView().tint(.white) }
                else { Image(systemName: "play.fill") }
                Text(resolving ? "準備播放…" : "立即播放").font(.headline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(appAccent, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(resolving || Flag.playNow(in: detail.flags, watchedFlag: nil, watchedURL: nil,
                                          watchedName: nil, spider: site.isSpiderShape) == nil)
    }

    private func episodeSection(_ detail: Vod, flag: Flag) -> some View {
        let blocks = episodeBlocks(of: flag)
        let chunk = min(episodeChunk[flag.name] ?? defaultChunk(for: flag), blocks.count - 1)
        return VStack(alignment: .leading, spacing: 16) {
            Divider().overlay(appStroke)
            CinematicSectionHeading(title: "線路與集數", subtitle: "\(zhTW(flag.name)) · \(flag.episodes.count) 集")
            if detail.flags.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(detail.flags, id: \.name) { line in
                            CinematicChoice(title: zhTW(line.name), selected: line.name == flag.name) {
                                selectedFlag = line.name
                            }
                        }
                    }
                }
            }
            if blocks.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(blocks.indices), id: \.self) { index in
                            CinematicChoice(title: blockLabel(flag, blocks[index]), selected: index == chunk) {
                                episodeChunk[flag.name] = index
                            }
                        }
                    }
                }
            }
            downloadAllButton(flag)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 10)], spacing: 10) {
                ForEach(Array(flag.episodes.enumerated())[blocks[max(0, chunk)]], id: \.offset) { index, episode in
                    episodeCell(episode, index: index, flag: flag.name)
                }
            }
            OfflineTitleLink(historyKey: historyKey, title: displayName)
        }
    }

    private func episodeCell(_ episode: Episode, index: Int, flag: String) -> some View {
        let lastWatched = watched?.vodFlag == flag && watched?.episodeUrl == episode.url
        let download = offlineIdentity(episode, flag: flag)
        return HStack(spacing: 0) {
            Button { Task { await play(episode, flag: flag) } } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(zhTW(episode.name)).font(.subheadline.weight(lastWatched ? .bold : .medium)).lineLimit(2)
                    OfflineEpisodeStatus(identity: download)
                }
                .foregroundStyle(lastWatched ? appAccent : .primary)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .padding(.leading, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            OfflineEpisodeMenu(identity: download,
                               onDownload: { Task { await prepareDownload(episode, flag: flag, index: index) } },
                               onPlay: { Task { await play(episode, flag: flag) } })
        }
        .background(lastWatched ? appAccent.opacity(0.13) : appSurface, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(lastWatched ? appAccent.opacity(0.6) : .clear, lineWidth: 1) }
        .disabled(!episode.isPlayable(spider: site.isSpiderShape) || resolving)
    }

    private var historyKey: String { WatchHistory.key(siteID: site.id, vodId: summary.id) }

    // MARK: IOS-POC-48 — favourite

    /// This screen's title as a favourite: the configuration loaded, the whole `Site.id` (keys
    /// repeat in this configuration), the list item's vod id — never an episode or an address.
    private var favoriteIdentity: FavoriteIdentity { FavoriteIdentity(source: source, site: site, vodID: summary.id) }

    /// What this screen knows about the title now: the detail once it has loaded, the list item before.
    private var favoriteSnapshot: FavoriteSnapshot {
        FavoriteSnapshot(summary: summary, detail: detail, siteName: site.name,
                         configSourceName: favoriteLibrary.configSourceName)
    }

    // MARK: IOS-POC-47 — downloads

    /// One episode's download identity: the title, the line and the episode as the listing names
    /// it — never the resolved, signed address, so a refreshed signature is still the same download.
    private func offlineIdentity(_ episode: Episode, flag: String) -> OfflineIdentity {
        OfflineIdentity(siteID: site.id, vodId: summary.id, flag: flag, episodeURL: episode.url)
    }

    /// A finished download of this episode, ready to play; nil means "resolve it online".
    private func offlineSource(for episode: Episode, flag: String) async -> OfflinePlaybackSource? {
        guard let asset = await OfflineDownloads.manager.completedAsset(for: offlineIdentity(episode, flag: flag))
        else { return nil }
        return await OfflineDownloads.playbackSource(for: asset)
    }

    /// IOS-POC-49 全部下載 and its confirmation. A function of its own: written inline, it pushed the
    /// detail body past what the type checker finishes in time (IOS-POC-49-1).
    private func downloadAllButton(_ flag: Flag) -> some View {
        let remaining = downloadAllEpisodes(flag)
        return Button("全部下載", systemImage: "arrow.down.circle") {
            downloadAll = OfflineDownloadAllPlan(flag: flag.name, episodes: remaining)
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)
        .disabled(remaining.isEmpty || resolving)
        .confirmationDialog(downloadAll.map { "下載 \($0.episodes.count) 集？" } ?? "",
                            isPresented: Binding(get: { downloadAll != nil }, set: { if !$0 { downloadAll = nil } }),
                            titleVisibility: .visible, presenting: downloadAll) { plan in
            Button("全部下載") { Task { await queueDownloadAll(plan) } }
            Button("取消", role: .cancel) {}
        } message: { plan in
            Text("從「\(zhTW(plan.episodes.first?.episode.name ?? ""))」起尚未下載的 \(plan.episodes.count) 集，畫質「\(OfflineDownloadPreferences().mode.label)」，最多同時下載 \(OfflineDownloadManager.concurrentDownloads) 集。")
        }
    }

    /// IOS-POC-49 全部下載: from where the viewer left off to the end of `flag`, without the episodes
    /// that already have a download in any state.
    private func downloadAllEpisodes(_ flag: Flag) -> [(index: Int, episode: Episode)] {
        OfflineBulkSelection.downloadAll(flag, watchedFlag: watched?.vodFlag, watchedURL: watched?.episodeUrl,
                                         watchedName: watched?.vodRemarks, spider: site.isSpiderShape) {
            offlineLibrary.asset(for: offlineIdentity($0, flag: flag.name)) != nil
        }
    }

    /// Queues each episode with the settings' quality; each is resolved and its options picked when
    /// its turn comes, as the sheet would have preselected them.
    private func queueDownloadAll(_ plan: OfflineDownloadAllPlan) async {
        let preferences = OfflineDownloadPreferences()
        var queued = 0
        for (index, episode) in plan.episodes {
            let result = await OfflineDownloads.manager.enqueueAutomatic(
                identity: offlineIdentity(episode, flag: plan.flag),
                title: OfflineTitleInfo(siteKey: site.key, siteName: site.name, sourceID: source.identity,
                                        vodId: summary.id, vodName: summary.name, vodPic: summary.picture,
                                        episodeName: episode.name, episodeIndex: index),
                mode: preferences.mode, allowHighFrameRate: preferences.prefersHighFrameRate,
                preferredSubtitleLanguage: Locale.preferredLanguages.first,
                autoDeleteAfterWatching: preferences.autoDeleteAfterWatching, allowsCellular: preferences.allowsCellular)
            switch result {
            case .created: queued += 1
            case .existing: break
            case .refused(let failure):
                downloadError = queued == 0 ? failure.message : "已加入 \(queued) 集，其餘未加入：\(failure.message)"
                return
            }
        }
    }

    /// 下載: resolves the episode the way a play does, reads what its stream offers, then opens the
    /// sheet. Nothing is stored until the sheet's 下載.
    private func prepareDownload(_ episode: Episode, flag: String, index: Int) async {
        resolving = true
        defer { resolving = false }
        do {
            let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
            guard let resolved = try await client.playbackURL(for: episode, flag: flag) else {
                downloadError = "這一集沒有可下載的網址。"
                return
            }
            // W-270: the sheet reads the stream as the download will, with the download limit on the loopback proxy.
            let target = OfflineLocalProxy.downloadTarget(resolved, siteID: site.id)
            let options = try await OfflineDownloads.manager.options(
                for: target, preferredSubtitleLanguage: Locale.preferredLanguages.first,
                allowHighFrameRate: OfflineDownloadPreferences().prefersHighFrameRate)
            downloadDraft = OfflineDownloadDraft(
                identity: offlineIdentity(episode, flag: flag),
                title: OfflineTitleInfo(siteKey: site.key, siteName: site.name, sourceID: source.identity,
                                        vodId: summary.id, vodName: summary.name, vodPic: summary.picture,
                                        episodeName: episode.name, episodeIndex: index),
                target: target, options: options)
        } catch {
            downloadError = OfflineDownloadManager.failure(for: error).message
        }
    }

    /// IOS-POC-32 D: the translated part, unless the original is asked for. Shown verbatim: it is
    /// already Traditional Chinese, and IOS-POC-32 C converts a source string once, never output.
    private func translated(_ part: KeyPath<JapaneseTranslation.Texts, String?>) -> String? {
        showsOriginal ? nil : translation?[keyPath: part]
    }

    /// IOS-POC-32 B: the title as shown in the header and the navigation bar. Display only:
    /// history, the player and every identity value keep the raw `summary.name`. Cleaning can
    /// empty a name made of markup, so it falls back to the detail's name, then to the raw text.
    private var displayName: String {
        for raw in [summary.name, detail?.name ?? ""] {
            let clean = VodText.plain(raw)
            if !clean.isEmpty { return clean }
        }
        return summary.name.isEmpty ? (detail?.name ?? "") : summary.name
    }

    /// IOS-POC-32 B: the detail is the full record, but a list item may carry a field the detail
    /// left out, so either can supply it. Display only — `VodText` output never goes back into
    /// search, playback or history.
    private func metadata(_ field: KeyPath<Vod, String>, in detail: Vod) -> String {
        let value = VodText.plain(detail[keyPath: field])
        return value.isEmpty ? VodText.plain(summary[keyPath: field]) : value
    }

    /// 年份 · 地區 · 類型, leaving out whichever the source did not send.
    private func factsLine(_ detail: Vod) -> String {
        let year = VodText.year(detail.year) ?? VodText.year(summary.year) ?? ""
        return [year, metadata(\.area, in: detail), metadata(\.typeName, in: detail)]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Director, cast and synopsis, each row only when a source has it (Android hides empty rows
    /// the same way, mobile `VideoActivity.setText(TextView, int, String)`).
    @ViewBuilder
    private func metadataRows(_ detail: Vod) -> some View {
        // IOS-POC-32 C: names keep the surnames a plain conversion misreads (于 → 於, 范 → 範).
        let director = zhTW(metadata(\.director, in: detail), .names)
        let actor = zhTW(metadata(\.actor, in: detail), .names)
        let content = translated(\.synopsis) ?? zhTW(metadata(\.content, in: detail))
        if !director.isEmpty || !actor.isEmpty || !content.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !director.isEmpty { metadataRow("導演", director) }
                if !actor.isEmpty { metadataRow("演員", actor) }
                if !content.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("簡介").foregroundStyle(.secondary)
                        Text(content)
                            .lineLimit(synopsisExpanded ? nil : 4)
                            .textSelection(.enabled)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                synopsisShownHeight = $0
                            }
                            // The same text without the limit, at the same width but not shown:
                            // what it is taller by is what the four-line limit hides.
                            .background(alignment: .topLeading) {
                                Text(content)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .hidden()
                                    .accessibilityHidden(true)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                        synopsisFullHeight = $0
                                    }
                            }
                        if synopsisExpanded || synopsisFullHeight > synopsisShownHeight + 1 {
                            Button {
                                synopsisExpanded.toggle()
                            } label: {
                                // 44 pt, like every other control on this screen.
                                Text(synopsisExpanded ? "收起" : "更多")
                                    .fontWeight(.semibold)
                                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(Text(synopsisExpanded ? "收起簡介" : "展開簡介"))
                        }
                    }
                }
            }
            .font(.subheadline)
        }
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        // At accessibility text sizes a label beside the value leaves a few characters a line.
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(label).foregroundStyle(.secondary)
            Text(value).lineLimit(stacked ? 4 : 2)
        }
        .accessibilityElement(children: .combine)
    }

    /// Episodes per block in the picker. Sources number long dramas in the hundreds, and 100 is
    /// the step their own numbering follows.
    private let episodeChunkSize = 100

    /// The number a source printed in an episode's name. Entries merge episodes (`第1-8集`) and
    /// carry stray punctuation (`-第98集`), so this takes the first run of digits and nothing else.
    private static func leadingNumber(_ name: String) -> Int? {
        var digits = ""
        for character in name {
            if character.isNumber { digits.append(character) }
            else if !digits.isEmpty { break }
        }
        return Int(digits)
    }

    /// The blocks as index ranges, split on the **printed episode number** rather than on position.
    /// A merged entry counts as the episode it starts at, so the block labelled 1-100 ends at 第100集
    /// instead of running to the 100th entry — which on a line holding `第1-8集` would be 第109集.
    /// An entry with no number joins the block before it, and a line that prints no numbers at all
    /// falls back to fixed blocks of `episodeChunkSize` entries.
    /// The line to show: the viewer's pick, else the one they last watched, else the first.
    ///
    /// Resolved against the flags actually present rather than trusted, so a reload that drops a
    /// line cannot leave the screen pointing at nothing.
    private func currentFlag(in flags: [Flag]) -> Flag? {
        if let selectedFlag, let match = flags.first(where: { $0.name == selectedFlag }) { return match }
        if let watchedFlag = watched?.vodFlag, let match = flags.first(where: { $0.name == watchedFlag }) {
            return match
        }
        return flags.first
    }

    private func episodeBlocks(of flag: Flag) -> [Range<Int>] {
        var bounds = [0]
        var current = 0
        var sawNumber = false
        for (index, episode) in flag.episodes.enumerated() {
            guard let number = Self.leadingNumber(episode.name) else { continue }
            sawNumber = true
            let block = max(0, (number - 1) / episodeChunkSize)
            if block > current { bounds.append(index); current = block }
        }
        if !sawNumber {
            bounds = Array(stride(from: 0, to: max(flag.episodes.count, 1), by: episodeChunkSize))
        }
        return zip(bounds, Array(bounds.dropFirst()) + [flag.episodes.count]).map { $0..<$1 }
    }

    /// Names a block by the episode numbers actually inside it, so the chip cannot disagree with
    /// the grid under it. Falls back to the entry positions when the line prints no numbers.
    private func blockLabel(_ flag: Flag, _ range: Range<Int>) -> String {
        let numbers = flag.episodes[range].compactMap { Self.leadingNumber($0.name) }
        guard let first = numbers.first, let last = numbers.max() else {
            return "\(range.lowerBound + 1)-\(range.upperBound)"
        }
        return first == last ? "\(first)" : "\(first)-\(last)"
    }

    /// Opens on the block holding the remembered episode, so resuming episode 380 of a 600-episode
    /// drama does not start at the first block.
    private func defaultChunk(for flag: Flag) -> Int {
        guard watched?.vodFlag == flag.name,
              let index = flag.episodes.firstIndex(where: { $0.url == watched?.episodeUrl })
        else { return 0 }
        return episodeBlocks(of: flag).firstIndex { $0.contains(index) } ?? 0
    }

    /// The watch-history record for one episode of this title.
    ///
    /// One builder, because both the first play and an auto-advance need the identical nine fields
    /// and a copy that drifted in one of them would be invisible until a record went to the wrong
    /// title. `Site.id` rather than `site.key`: this configuration has four duplicate keys
    /// (IOS-POC-5L) and two providers must not share one record. `sourceID` stamps the configuration
    /// so the history list can show only what was watched on the one that is loaded (IOS-POC-10E).
    private func record(for episode: Episode, flag: String) -> WatchHistory {
        WatchHistory(key: historyKey, siteKey: site.key, siteName: site.name,
                     sourceID: source.identity, vodId: summary.id,
                     vodName: summary.name, vodPic: posterPicture,
                     vodFlag: flag, vodRemarks: episode.name, episodeUrl: episode.url)
    }

    /// What has to still be true for a pre-resolved next episode to be the right one (IOS-POC-15C).
    ///
    /// Every field is an identity this project already has: the configuration, `Site.id` rather than
    /// the site key because four keys in this configuration are duplicated, the title, the line, the
    /// episode's **address** (IOS-POC-14's rule, because a line here may print one name twice), and
    /// the quality playing now — the session's, which the control bar's quality menu updates, rather
    /// than the one this screen last read from the store (IOS-POC-15D).
    private func identity(for episode: Episode, flag: String) -> PlaybackTargetIdentity {
        PlaybackTargetIdentity(configID: source.identity, siteID: site.id, vodId: summary.id,
                               flag: flag, episodeURL: episode.url,
                               quality: PlaybackSession.shared.record?.quality ?? watched?.quality ?? "")
    }

    /// `switching`: W-263 is trying the failed episode on another line — the position held for it
    /// stays, the round goes on, and nothing fetched or warmed for the old line is used.
    private func play(_ episode: Episode, flag: String, switching: Bool = false) async {
        resolving = true
        defer { resolving = false }
        if switching {
            PlaybackSession.shared.prefetch.invalidate()
            // W-259 review condition 3: the new line is resolved and warmed afresh; the old line's
            // fetched copy and its known failure go.
            PlaybackSession.shared.nextContent.dropAll()
        } else {
            PlaybackSession.shared.forgetRetryPosition()
            lineRound = nil
            lineResume = nil
            lineSwitchStopped = false
        }
        let began = Date()
        do {
            // IOS-POC-47: a downloaded episode plays from this device; the source is not asked.
            let offline = await offlineSource(for: episode, flag: flag)
            let wanted = identity(for: episode, flag: flag)
            var prefetched: PlaybackTarget?
            var target: PlaybackTarget?
            if offline != nil {
                PlaybackSession.shared.prefetch.invalidate()
            } else {
                if !switching {
                    prefetched = PlaybackSession.shared.prefetch.take(matching: wanted, now: began)?.target
                }
                if let prefetched {
                    target = prefetched
                } else {
                    let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
                    guard let resolved = try await client.playbackURL(for: episode, flag: flag) else {
                        if await switchLine(failed: episode, on: flag, playerFailed: false) { return }
                        if switching { return showSwitchFailure("「\(flag)」沒有可播放的網址。") }
                        playbackYouTube = nil
                        playbackError = "這一集沒有可播放的網址。"
                        return
                    }
                    target = resolved
                }
            }
            PlaybackSession.shared.noteResolution(seconds: Date().timeIntervalSince(began),
                                                  how: offline != nil ? "offline" : prefetched != nil ? "prefetched" : "live",
                                                  episode: episode.name)
            var record = record(for: episode, flag: flag)
            // Closing the player is this screen's to do, so the session asks rather than reaching
            // for a dismiss it has no handle on (IOS-POC-14).
            PlaybackSession.shared.onPlaylistFinished = { playing = false }
            if let offline {
                // The quality remembered for the online stream stays the online stream's.
                record.quality = watched?.quality ?? ""
                PlaybackSession.shared.open(offline: offline, title: "\(summary.name) \(episode.name)",
                                            artwork: summary.picture, history: record)
            } else if let target {
                // The quality the viewer last watched at outranks the source's default (D8, R6).
                let preferred = WatchHistory.preferredQuality(
                    forKey: historyKey, playing: PlaybackSession.shared.record,
                    stored: await WatchHistoryStore.shared.record(forKey: historyKey))
                PlaybackSession.shared.open(
                    target, preferredQuality: preferred,
                    title: "\(summary.name) \(episode.name)",
                    artwork: summary.picture, history: record,
                    resuming: prefetched == nil,
                    retry: prefetched == nil ? nil : { await start(episode, flag: flag, usingPrefetch: false) },
                    resolveAgain: {
                        try? await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
                            .playbackURL(for: episode, flag: flag)
                    }
                )
            }
            playing = true
            // What the player asks when this episode ends. This screen owns the episode list and
            // the resolving, so it is the only place that can answer (IOS-POC-14).
            playingEpisode = episode
            observeLine(offline == nil ? flag : nil)
            PlaybackSession.shared.advance = { await step(forward: true, flag: flag) }
            // IOS-POC-35: the bar's 上一集／下一集, answered here for the same reason.
            PlaybackSession.shared.episodeStepper = { forward in await step(forward: forward, flag: flag) }
            publishEpisodeSteps(flag: flag)
            // IOS-POC-15C. The session decides *when* — it holds the position, the runtime and the
            // network state; this screen decides *what*, because it holds the episode list.
            PlaybackSession.shared.prefetchNext = (
                resolve: { await prefetchNextEpisode(flag: flag) },
                directNextURL: { site.isNativeCMS ? nextEpisode(on: flag)?.mediaURL : nil }
            )
        } catch {
            if !(error is YouTubeStopped), await switchLine(failed: episode, on: flag, playerFailed: false) { return }
            if switching { return showSwitchFailure("「\(flag)」無法播放：\(error.localizedDescription)") }
            playbackYouTube = (error as? YouTubeStopped)?.watchURL
            playbackError = error.localizedDescription
        }
    }

    /// W-263: the last line of a round failed before it reached the player, which is still up with
    /// the first line's failure: say why there instead of under it on this screen.
    private func showSwitchFailure(_ message: String) {
        // No player yet when every line failed to resolve: this screen shows it, as before.
        guard playing else { return playbackError = message }
        PlaybackSession.shared.onFailure?(.source(message))
    }

    /// W-263: listens for this episode starting or finally failing on `flag` (nil: never switch).
    private func observeLine(_ flag: String?) {
        playingFlag = flag
        PlaybackSession.shared.vodLineObserver = { event in
            switch event {
            // A later failure of the episode that played is a new round, from the line it is on.
            case .started:
                lineRound = nil
                lineResume = nil
            case .failed:
                guard let episode = playingEpisode, let flag = playingFlag else { return }
                Task { @MainActor in await switchLine(failed: episode, on: flag, playerFailed: true) }
            }
        }
    }

    /// W-263 (W-259 plan C): plays `episode` — which just failed on `flag` after every recovery the
    /// player has — on the next line of the round that holds it. False when no line is left, the
    /// round ran out of time, or the viewer stopped it: the failure then shows as it always did.
    private func switchLine(failed episode: Episode, on flag: String, playerFailed: Bool) async -> Bool {
        guard !lineSwitchStopped, let flags = detail?.flags,
              let failed = flags.firstIndex(where: { $0.name == flag }) else { return false }
        if lineRound == nil {
            lineRound = VodLineSwitcher(flags: flags, failed: failed, episode: episode, spider: site.isSpiderShape)
        }
        guard let step = lineRound?.next() else {
            lineRound = nil
            return false
        }
        let line = flags[step.flag]
        let session = PlaybackSession.shared
        // Started and then failed: the other line continues from there. A failure before the start
        // keeps whatever position the round already holds (none on a hand-picked play).
        if playerFailed, let position = session.lineSwitchPosition() { lineResume = position }
        session.resumeNextOpen(at: lineResume)
        // The failed line's message would otherwise sit over the next line's start.
        session.onFailure?(nil)
        PlaybackSession.log.notice("[playback] line \(flag, privacy: .public) failed — switching to \(line.name, privacy: .public)")
        session.onLineSwitch?("「\(flag)」無法播放，正在切換線路至「\(line.name)」") {
            lineSwitchStopped = true
            lineRound = nil
        }
        selectedFlag = line.name
        await play(line.episodes[step.episode], flag: line.name, switching: true)
        return true
    }

    private func nextEpisode(on flag: String) -> Episode? {
        guard let current = playingEpisode else { return nil }
        return detail?.flags.first(where: { $0.name == flag })?.episode(after: current)
    }

    /// Resolves the episode after the one playing, in the background, and keeps the result.
    ///
    /// **The same pipeline as a real play, not a copy of it.** `SourceClient.playbackURL` is the one
    /// place an episode becomes an address, so this gets `playerContent`, the CSP/Python/drpy
    /// routing, the probe, the sniff, the quality menu and the request headers by using it rather
    /// than by reimplementing any of them.
    ///
    /// Nothing is played, nothing is downloaded, and a failure is silent: `step(forward:)` resolves
    /// normally when the episode actually ends.
    private func prefetchNextEpisode(flag: String) async {
        guard let next = nextEpisode(on: flag) else { return }
        // IOS-POC-47: a downloaded next episode needs no address.
        if await OfflineDownloads.manager.completedAsset(for: offlineIdentity(next, flag: flag)) != nil { return }
        let wanted = identity(for: next, flag: flag)
        guard PlaybackSession.shared.prefetch.beginResolving(for: wanted) else { return }
        let began = Date()
        do {
            let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
            // W-212: a YouTube episode is not resolved ahead; it resolves when it actually plays.
            let resolved = try await YouTubeExtractor.$prefetching.withValue(true, operation: {
                try await client.playbackURL(for: next, flag: flag)
            })
            // W-374: cut off by 下一集, which has already resolved live; the state is no longer ours.
            guard !Task.isCancelled else { return }
            guard let target = resolved else {
                PlaybackSession.shared.prefetch.failed()
                PlaybackSession.log.notice("[playback] prefetch \(next.name, privacy: .public) found no address after \(Self.milliseconds(since: began))ms — an optimization miss")
                return
            }
            PlaybackSession.shared.prefetch.store(NextPlaybackTarget(identity: wanted, target: target,
                                                                     episodeName: next.name))
            PlaybackSession.log.notice("[playback] prefetched \(next.name, privacy: .public) in \(Self.milliseconds(since: began))ms")
            // W-243: then its first seconds, from where `start` will open it — the same quality
            // choice and the same start position (the title's opening; a new episode never resumes).
            let stored = await WatchHistoryStore.shared.record(forKey: historyKey)
            let template = record(for: next, flag: flag)
            let from = (stored.map { template.carryingOver(from: $0) } ?? template).startPosition(resuming: false)
            guard PlaybackSession.shared.prefetch.miss(for: wanted) == nil else { return }
            PlaybackSession.shared.nextContent.begin(
                wanted, source: PlaybackQualityChoice(target: target, preferred: stored?.quality ?? "").url,
                headers: target.headers, startSeconds: from / 1000,
                currentURL: PlaybackSession.shared.currentAddress, episode: next.name)
        } catch {
            // W-374: a cut-off prefetch must not mark the one the next episode starts as failed.
            guard !Task.isCancelled else { return }
            PlaybackSession.shared.prefetch.failed()
            PlaybackSession.log.notice("[playback] prefetch \(next.name, privacy: .public) failed after \(Self.milliseconds(since: began))ms: \(error.localizedDescription, privacy: .public) — an optimization miss")
        }
    }

    private static func milliseconds(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }

    /// IOS-POC-35: the control bar's 上一集／下一集, and forward is also the auto-advance — so the new
    /// episode begins at its start (after the title's opening). Forward may use a pre-resolved
    /// address; back never has one. Answers false when the line has no episode that way, or it
    /// cannot be resolved: **for the auto-advance, false is what closes the player**, since stopping
    /// on a dead episode with the player still up would look like a freeze.
    private func step(forward: Bool, flag: String) async -> Bool {
        guard let current = playingEpisode,
              let line = detail?.flags.first(where: { $0.name == flag }),
              let target = forward ? line.episode(after: current) : line.episode(before: current)
        else { return false }
        return await start(target, flag: flag, usingPrefetch: forward, liveReason: "live, previous episode")
    }

    /// Tells the bar whether the line has an episode on either side of the one playing.
    private func publishEpisodeSteps(flag: String) {
        let line = detail?.flags.first { $0.name == flag }
        PlaybackSession.shared.episodeSteps = EpisodeSteps(
            previous: playingEpisode.flatMap { line?.episode(before: $0) } != nil,
            next: playingEpisode.flatMap { line?.episode(after: $0) } != nil)
    }

    /// IOS-POC-35: 立即播放 — the watched line's episode, resumed where it stopped (the session's
    /// usual resume, by episode name), else the first line's first episode (`Flag.playNow`).
    private func playNow(_ flags: [Flag]) async {
        guard let pick = Flag.playNow(in: flags, watchedFlag: watched?.vodFlag,
                                      watchedURL: watched?.episodeUrl, watchedName: watched?.vodRemarks,
                                      spider: site.isSpiderShape)
        else { return }
        selectedFlag = pick.flag.name
        await play(pick.episode, flag: pick.flag.name)
    }

    /// Starts `next`, from the pre-resolved target when one is held for exactly it (IOS-POC-15C).
    ///
    /// **A prefetch can only ever save time, never cost the episode** (IOS-POC-15D). A miss of any
    /// kind resolves normally, and a pre-resolved target that then fails to load — an address that
    /// expired between the prefetch and the handoff — is resolved again, live, once.
    private func start(_ next: Episode, flag: String, usingPrefetch: Bool,
                       liveReason: String = "live, retrying an unplayable prefetch") async -> Bool {
        let began = Date()
        do {
            // IOS-POC-47: the next (or previous) episode from this device when it was downloaded.
            if let offline = await offlineSource(for: next, flag: flag) {
                let session = PlaybackSession.shared
                session.noteResolution(seconds: 0, how: "offline", episode: next.name)
                var record = record(for: next, flag: flag)
                record.quality = await WatchHistoryStore.shared.record(forKey: historyKey)?.quality ?? ""
                playingEpisode = next
                lineRound = nil
                lineResume = nil
                lineSwitchStopped = false
                observeLine(nil)
                publishEpisodeSteps(flag: flag)
                session.open(offline: offline, title: "\(summary.name) \(next.name)", artwork: summary.picture,
                             history: record, resuming: false)
                watched = await WatchHistoryStore.shared.record(forKey: historyKey)
                return true
            }
            // `take` hands the address back only when every part of the identity still matches and
            // it is still fresh, and consumes it either way — a target for an episode we are no
            // longer about to play is simply wrong.
            let wanted = identity(for: next, flag: flag)
            let session = PlaybackSession.shared
            let miss = usingPrefetch ? session.prefetch.miss(for: wanted, now: began) : nil
            // W-243: the fetched folder before the address, which consumes it; `load` then opens it.
            // Without the prefetch — going back, or the retry after a fetched copy would not play —
            // nothing fetched may be opened, including the copy that just failed.
            if usingPrefetch {
                session.nextContent.take(wanted, addressMiss: miss?.rawValue)
            } else {
                session.nextContent.dropAll()
            }
            let prefetched = usingPrefetch ? session.prefetch.take(matching: wanted, now: began)?.target : nil
            let target: PlaybackTarget
            if let prefetched {
                target = prefetched
            } else {
                let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
                guard let resolved = try await client.playbackURL(for: next, flag: flag) else { return false }
                target = resolved
            }
            session.noteResolution(seconds: Date().timeIntervalSince(began),
                                   how: prefetched != nil ? "prefetched"
                                       : miss.map { "live, prefetch miss: \($0.rawValue)" }
                                       ?? liveReason,
                                   episode: next.name)
            let record = record(for: next, flag: flag)
            playingEpisode = next
            lineRound = nil
            lineResume = nil
            lineSwitchStopped = false
            observeLine(flag)
            publishEpisodeSteps(flag: flag)
            // The quality the viewer last chose in the bar, which `finished()` has just persisted.
            let remembered = await WatchHistoryStore.shared.record(forKey: historyKey)?.quality ?? ""
            // `resuming: false` — this is a new episode, not a reopened title, and the two share one
            // history record.
            session.open(target, preferredQuality: remembered,
                         title: "\(summary.name) \(next.name)",
                         artwork: summary.picture, history: record, resuming: false,
                         retry: prefetched == nil ? nil : { await start(next, flag: flag, usingPrefetch: false) },
                         resolveAgain: {
                             // W-335: the same live resolve as above, for a return from a suspension.
                             try? await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
                                 .playbackURL(for: next, flag: flag)
                         })
            watched = await WatchHistoryStore.shared.record(forKey: historyKey)
            return true
        } catch {
            return false
        }
    }
}

/// What has been watched, newest first. Android's equivalent is the History screen behind the same
/// 60-day window.
///
/// A row reopens the title's own detail screen rather than resuming straight into the player: the
/// detail screen is where the remembered episode is marked, and it is the screen a viewer needs
/// anyway to pick a different one.
private struct HistoryView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let sites: [Site]
    let source: ConfigSource
    let waiting: [Site]
    let spiderToolBusy: Bool
    let onDownloadSpiderTool: () -> Void
    @ObservedObject private var followsModel = followCenter
    @State private var followScreenID = UUID()
    @State private var records = [WatchHistory]()
    @State private var needsTool: WatchHistory?
    @State private var loaded = false
    @Environment(\.isSelectedTab) private var isSelectedTab

    /// W-331: what the list is read for; a change reloads it.
    private struct HistoryLoad: Equatable {
        let source: String
        let selected: Bool
    }

    /// W-313: this configuration's follows, those with new episodes first, otherwise as followed.
    private var follows: [Follow] {
        let mine = followCenter.follows.filter { $0.identity.configSourceID == source.identity }
        return mine.filter(\.hasNews) + mine.filter { !$0.hasNews }
    }

    var body: some View {
        Group {
            if records.isEmpty && follows.isEmpty {
                CompatContentUnavailableView(
                    "還沒有觀看記錄",
                    systemImage: "clock.arrow.circlepath",
                    description: Text(loaded ? "播放任何一集之後，這裡會記住看到哪裡。" : "載入中…")
                )
            } else {
                List {
                    if !follows.isEmpty {
                        Section {
                            ForEach(follows) { follow in followRow(follow) }
                                .onDelete { offsets in
                                    let removing = offsets.map { follows[$0].identity }
                                    Task { for identity in removing { await followCenter.remove(identity) } }
                                }
                                .listRowBackground(appRaisedSurface.opacity(0.82))
                        } header: {
                            Text("追更")
                        }
                    }
                    Section {
                    ForEach(records) { record in
                        row(for: record)
                    }
                    // IOS-POC-48 A11: the watch history only. A title's downloads are the downloads
                    // tab's to delete and its favourite the favourites'; IOS-POC-47 deleted the
                    // downloads here too, which the user has since ruled out.
                    .onDelete { offsets in
                        let removing = offsets.map { records[$0] }
                        records.remove(atOffsets: offsets)
                        // IOS-POC-30: off this source's list only, like 清除.
                        let sourceID = source.identity
                        Task {
                            for record in removing {
                                await WatchHistoryStore.shared.remove(key: record.key, for: sourceID)
                            }
                        }
                    }
                    .listRowBackground(appRaisedSurface.opacity(0.82))
                    } header: {
                        if !follows.isEmpty && !records.isEmpty { Text("觀看記錄") }
                    }
                }
                .scrollContentBackground(.hidden)
                // W-313: pulling checks every follow now, the viewer's own request.
                .refreshable {
                    await followCenter.check(sites: sites, source: source, waiting: waiting, forced: true)
                }
            }
        }
        .appWallpaper()
        // W-313: no spider check is started while this list is on screen (§4.3).
        .onAppear { followCenter.screenAppeared(followScreenID) }
        .onDisappear { followCenter.screenDisappeared(followScreenID) }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !records.isEmpty {
                HStack {
                    Text("最近觀看").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("清除記錄") {
                        records = []
                        Task { await WatchHistoryStore.shared.clear(for: source.identity) }
                    }
                    .font(.caption).frame(minHeight: 44)
                }
                .padding(.horizontal, 20).background(appBackground)
            }
        }
        .alert(FavoriteAvailability.Reason.needsSpiderTool.title, isPresented: Binding(
            get: { needsTool != nil }, set: { if !$0 { needsTool = nil } })) {
            Button(spiderToolBusy ? "下載中…" : "下載爬蟲工具", action: onDownloadSpiderTool).disabled(spiderToolBusy)
            Button("取消", role: .cancel) {}
        } message: {
            Text(FavoriteAvailability.Reason.needsSpiderTool.message)
        }
        // .task runs again whenever the tab is re-entered, which is what keeps the list current
        // after a viewing without any notification plumbing. W-331: the iOS 26 host retains its
        // tabs, so entry and a switched configuration source are keyed explicitly.
        .task(id: HistoryLoad(source: source.identity, selected: isSelectedTab)) {
            guard isSelectedTab else { return }
            await WatchHistoryStore.shared.migrateSiteIdentities(in: sites)
            records = await WatchHistoryStore.shared.records(for: source.identity)
            await followCenter.reload()
            loaded = true
        }
    }

    /// W-313: a followed title. It opens like a history row; a site that is gone or waiting for the
    /// spider tool greys it out but keeps it, as favourites do.
    @ViewBuilder
    private func followRow(_ follow: Follow) -> some View {
        if let site = sites.first(where: { $0.id == follow.identity.siteID }) {
            NavigationLink {
                VodView(site: site, summary: Vod(id: follow.identity.vodID, name: follow.vodName, picture: follow.vodPic),
                        source: source)
            } label: {
                followLabel(follow, site: site, note: follow.notFound ? "站台找不到這部作品" : follow.isFailing ? "最近檢查失敗" : nil)
            }
            .badge(newEpisodes(follow))
        } else {
            let waits = waiting.contains { $0.id == follow.identity.siteID }
            followLabel(follow, note: waits ? FavoriteAvailability.Reason.needsSpiderTool.title : "站台不在目前設定")
                .foregroundStyle(.secondary)
        }
    }

    private func followLabel(_ follow: Follow, site: Site? = nil, note: String?) -> some View {
        let repair = LibraryPosterRepair(site: isSelectedTab ? site : nil, source: source,
                                         vodID: follow.identity.vodID) { fresh in
            await FollowStore.shared.update(follow.identity) { current in
                guard current.createdAt == follow.createdAt, current.vodPic == follow.vodPic else { return nil }
                var updated = current
                updated.vodPic = fresh
                return updated
            }
            await followCenter.reload()
        }
        return HStack(spacing: 12) {
            RemoteImage(follow.vodPic, repair: repair) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFill()
                default: appSurface.overlay { Image(systemName: "bell").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 40, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(zhTW: follow.vodName).font(.headline).lineLimit(2)
                Text(zhTW: [follow.siteName.displayName, follow.latestEpisodeName.isEmpty ? "" : "最新 \(follow.latestEpisodeName)",
                            follow.remarks].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
                if let later = follow.newSeason {
                    // 方案 C: a hint, never a promise (§6.3); the detail screen links to it.
                    Text(zhTW: "可能有新季：\(later.name)").font(.caption2.weight(.semibold)).foregroundStyle(appAccent)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// 「+N 集」 until the new episodes are played (user decision 2b).
    private func newEpisodes(_ follow: Follow?) -> Text? {
        guard let follow, !follow.unseen.isEmpty else { return nil }
        return accentBadge("+\(follow.unseen.count) 集")
    }

    @ViewBuilder
    private func row(for record: WatchHistory) -> some View {
        // Matched on the whole key rather than by splitting it: `Site.id` embeds the site's ext,
        // which may contain anything, and two sites here really do share a key.
        if let site = sites.first(where: { WatchHistory.key(siteID: $0.id, vodId: record.vodId) == record.key }) {
            NavigationLink {
                VodView(site: site,
                        summary: Vod(id: record.vodId, name: record.vodName, picture: record.vodPic),
                        source: source)
            } label: {
                label(for: record, site: site)
            }
            .badge(newEpisodes(followCenter.follows.first {
                $0.identity.configSourceID == source.identity && $0.identity.historyKey == record.key
            }))
        } else if waiting.contains(where: { WatchHistory.key(siteID: $0.id, vodId: record.vodId) == record.key }) {
            // W-143: the site is there, its spider is not installed yet — say so and offer the download.
            Button { needsTool = record } label: { label(for: record).foregroundStyle(.secondary) }
                .buttonStyle(.plain)
                .accessibilityValue(FavoriteAvailability.Reason.needsSpiderTool.title)
                // A row badge sits at the trailing edge beside the content; an overlay covered long titles.
                .badge(accentBadge(FavoriteAvailability.Reason.needsSpiderTool.title))
        } else {
            // The configuration changed under the record. Show it, greyed, rather than dropping it:
            // deleting someone's history because a site was renamed is worse than a dead row.
            label(for: record).foregroundStyle(.secondary)
        }
    }

    private func label(for record: WatchHistory, site: Site? = nil) -> some View {
        let repair = LibraryPosterRepair(site: isSelectedTab ? site : nil, source: source, vodID: record.vodId) { fresh in
            guard await WatchHistoryStore.shared.repairPoster(for: record, with: fresh),
                  let index = records.firstIndex(where: { $0.key == record.key && $0.sourceID == record.sourceID
                      && $0.vodPic == record.vodPic }) else { return }
            records[index].vodPic = fresh
        }
        return HStack(spacing: 12) {
            RemoteImage(record.vodPic, repair: repair) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFill()
                default: appSurface.overlay { Image(systemName: "film").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 56, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                Text(zhTW: record.vodName).font(.headline).lineLimit(2)
                Text(zhTW: [record.siteName.displayName, record.vodFlag, record.vodRemarks]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(progress(of: record)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                if record.duration > 0 {
                    ProgressView(value: min(max(record.position / record.duration, 0), 1)).tint(appAccent)
                        .accessibilityLabel("觀看進度")
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func progress(of record: WatchHistory) -> String {
        // W-86: a live stream has no duration and its position means nothing to reopen.
        guard record.duration > 0 else { return "看過" }
        if record.isNearEnding { return "已看完" }
        return "看到 \(clock(record.position)) / \(clock(record.duration))"
    }

    private func clock(_ milliseconds: Double) -> String {
        let total = Int(milliseconds / 1000)
        let minutes = total / 60, seconds = total % 60
        if minutes < 60 { return String(format: "%d:%02d", minutes, seconds) }
        return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds)
    }
}

// MARK: - W-313: following new episodes (追更)

/// The screens' snapshot of `FollowStore`, and the rounds of checks. Owns no data: every change goes
/// through the store and is read back.
@MainActor let followCenter = FollowCenter()

@MainActor final class FollowCenter: ObservableObject {
    /// Every follow, the most recently followed first.
    @Published private(set) var follows = [Follow]()
    /// 記錄 and detail screens on show: no spider check is made while one is (§4.3). A set of ids, not a
    /// count, so an `onAppear` SwiftUI repeats without an `onDisappear` cannot leave it stuck (review N-2).
    private var followScreens = Set<UUID>()
    var onFollowScreen: Bool { !followScreens.isEmpty }
    /// The round in flight, if any.
    private var round: Task<Void, Never>?
    private var lastRound: Date?
    private static let log = Logger(subsystem: "com.webhtv.ios.poc", category: "follow")

    func reload() async { follows = await FollowStore.shared.all() }

    /// Whether a round has run since launch.
    var hasChecked: Bool { lastRound != nil }

    func follow(_ identity: FavoriteIdentity) -> Follow? { follows.first { $0.identity == identity } }

    /// Titles with new episodes or a later season waiting in the configuration in use, for the 片庫 tab.
    func unseenTitles(sourceID: String) -> Int {
        follows.filter { $0.identity.configSourceID == sourceID && $0.hasNews }.count
    }

    func screenAppeared(_ id: UUID) { followScreens.insert(id) }
    func screenDisappeared(_ id: UUID) { followScreens.remove(id) }

    /// The detail screen's bell. Following starts from the listing on screen, so nothing is new yet.
    /// Answers false when the limit stopped it.
    func toggle(_ identity: FavoriteIdentity, summary: Vod, detail: Vod, siteName: String) async -> Bool {
        if follow(identity) != nil {
            await remove(identity)
            return true
        }
        let item = Follow(identity: identity, vodName: detail.name.isEmpty ? summary.name : detail.name,
                          vodPic: detail.picture.isEmpty ? summary.picture : detail.picture, siteName: siteName,
                          remarks: detail.remarks, year: detail.year, listing: EpisodeListing(flags: detail.flags))
        let result = await FollowStore.shared.add(item)
        await reload()
        return result != .full
    }

    func remove(_ identity: FavoriteIdentity) async {
        await FollowStore.shared.remove(identity)
        await reload()
    }

    /// A detail the viewer opened is a check too. New episodes it shows stay waiting until played (2b).
    /// Opening a hinted later season (方案 C) settles that hint.
    func detailLoaded(_ identity: FavoriteIdentity, detail: Vod) async {
        for hinted in follows where hinted.identity.configSourceID == identity.configSourceID
            && hinted.identity.siteID == identity.siteID && hinted.newSeason?.vodID == identity.vodID {
            await FollowStore.shared.update(hinted.identity) { $0.seasonOpened(vodID: identity.vodID) }
            await reload()
        }
        guard follow(identity) != nil else { return }
        let listing = EpisodeListing(flags: detail.flags)
        if await FollowStore.shared.update(identity, { $0.updated(with: listing, remarks: detail.remarks, year: detail.year) }) != nil {
            await reload()
        }
    }

    /// The player saved where it got to: an episode of a followed title settles its new episodes.
    func played(_ record: WatchHistory) async {
        if await FollowStore.shared.played(record) != nil { await reload() }
    }

    /// One round (§4.3): on launch, on returning to the app 30 minutes after the last round, and on a
    /// pull to refresh (`forced`), which skips the per-title interval and the viewer-in-use rules.
    func check(sites: [Site], source: ConfigSource, waiting: [Site], forced: Bool) async {
        // A pull while a round runs waits for it and then runs its own: the viewer asked for a check now,
        // and a spinner that ends having done nothing reads as "checked" (review N-1). Others just skip.
        while let current = round {
            await current.value
            guard forced else { return }
        }
        if !forced, let lastRound, Date().timeIntervalSince(lastRound) < FollowSchedule.interval { return }
        lastRound = Date()
        // Main-actor work: `round` is cleared before anyone waiting on it resumes.
        let task = Task { await self.runRound(sites: sites, source: source, waiting: waiting, forced: forced); self.round = nil }
        round = task
        await task.value
    }

    private func runRound(sites: [Site], source: ConfigSource, waiting: [Site], forced: Bool) async {
        await reload()
        let resolver = CSPSourceResolver(source: source)
        let spiders = Set(sites.filter { resolver.canResolve($0) }.map(\.id))
        let health = await SiteHealthStore.shared.health(in: source.identity)
        let due = FollowSchedule.due(follows, sourceID: source.identity, sites: sites,
                                     waiting: Set(waiting.map(\.id)), spiders: spiders, health: health, forced: forced)
        guard !due.isEmpty else { return }
        Self.log.notice("[follow] checking \(due.count) of \(self.follows.count), forced \(forced)")
        let checker = FollowChecker(conditions: {
            await MainActor.run { .init(playerOpen: favoriteLibrary.playerOpen, onFollowScreen: followCenter.onFollowScreen) }
        }, search: { site, keyword in
            // 方案 C: the followed title's own site, first page only (§6.1).
            let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
            return try await client.search(keyword).list
        }) { site, vodID in
            let started = Date()
            let client = try await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
            let vod = try await client.detail(id: vodID)
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            recordHealth(.detail(milliseconds: milliseconds), succeeded: vod != nil, site: site, source: source)
            return vod
        }
        let found = await checker.run(due, forced: forced)
        for (identity, outcome) in found.outcomes {
            await FollowStore.shared.update(identity) { follow in
                switch outcome {
                case .listed(let listing, let remarks, let year): follow.updated(with: listing, remarks: remarks, year: year)
                case .missing: follow.missing()
                case .failed: follow.failed()
                }
            }
        }
        for (identity, results) in found.seasons {
            await FollowStore.shared.update(identity) { $0.searched(results) }
        }
        await reload()
        Self.log.notice("[follow] round done: \(found.outcomes.count) answered, \(found.seasons.count) searched, \(self.unseenTitles(sourceID: source.identity)) with new episodes")
    }
}

/// W-313: the detail screen's bell, beside the heart.
private struct FollowToggle: View {
    let isFollowing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isFollowing ? "bell.fill" : "bell")
                .foregroundStyle(isFollowing ? appAccent : .primary)
                .font(.title3.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(isFollowing ? "已追更" : "追更"))
        .accessibilityAddTraits(isFollowing ? .isSelected : [])
    }
}

// MARK: - IOS-POC-48: favourites and the 片庫 tab

/// The favourites screens' snapshot of `FavoriteStore`, and the configuration favourites are made
/// under now. Owns no data of its own: every change goes through the store and is read back.
@MainActor let favoriteLibrary = FavoriteLibrary()

@MainActor final class FavoriteLibrary: ObservableObject {
    /// Every favourite, the most recently favourited first.
    @Published private(set) var favorites = [Favorite]()
    /// The loaded configuration's name, as a new snapshot records it.
    @Published private(set) var configSourceName = ""
    /// A13: the 復原 after an automatic removal, while it is open.
    @Published private(set) var undoOffer: FavoriteUndoOffer?
    /// Whether the player screen is up. The 復原 banner waits until it has gone, so the offer's
    /// window is time the viewer can actually see it.
    @Published private(set) var playerOpen = false
    /// Each title's lines as its detail screen last loaded them, for telling the real final episode
    /// (A12). Memory only: they are the source's listing, not the favourite's metadata — and only the
    /// most recent titles', since a long session opens hundreds of details.
    private var lines = [FavoriteIdentity: [Flag]]()
    private var linesOrder = [FavoriteIdentity]()
    private static let linesKept = 32

    /// A configuration was loaded: its favourites follow a site whose identity provably did not
    /// change (A7), and new snapshots carry its name.
    func adopt(source: ConfigSource, sourceName: String, sites: [Site]) {
        configSourceName = sourceName
        let configSourceID = source.identity
        Task {
            if !sites.isEmpty {
                await FavoriteStore.shared.migrateSiteIdentities(in: sites, configSourceID: configSourceID)
            }
            await reload()
        }
    }

    func reload() async {
        favorites = await FavoriteStore.shared.all()
    }

    func contains(_ identity: FavoriteIdentity) -> Bool {
        favorites.contains { $0.identity == identity }
    }

    /// A8: the detail screen's heart. One call into the store, so two quick taps are two toggles.
    func toggle(_ identity: FavoriteIdentity, snapshot: FavoriteSnapshot) async {
        await FavoriteStore.shared.toggle(identity, snapshot: snapshot)
        await reload()
    }

    /// The unavailable sheet's 取消收藏: the viewer's own choice, the favourite only.
    func remove(_ identity: FavoriteIdentity) async {
        await FavoriteStore.shared.remove(identity)
        await reload()
    }

    /// A detail loaded: a favourite takes what it filled in (A6), and its lines are remembered.
    func detailLoaded(_ identity: FavoriteIdentity, snapshot: FavoriteSnapshot, lines: [Flag]) async {
        self.lines[identity] = lines
        linesOrder.removeAll { $0 == identity }
        linesOrder.append(identity)
        if linesOrder.count > Self.linesKept { self.lines[linesOrder.removeFirst()] = nil }
        guard contains(identity) else { return }
        await FavoriteStore.shared.refresh(identity, with: snapshot)
        await reload()
    }

    /// A12: the session finished an episode. A finished series' final episode removes its favourite —
    /// and only the favourite — and offers 復原.
    func episodeCompleted(_ record: WatchHistory, ended: Bool) async {
        let known = record.favoriteIdentity.flatMap { lines[$0] }
        guard let offer = await FavoriteAutoRemoval.apply(record: record, ended: ended, lines: known,
                                                          store: .shared) else { return }
        PlaybackSession.log.notice("[favorite] \(record.vodName, privacy: .public) finished at \(record.vodRemarks, privacy: .public) — removed, undo offered")
        undoOffer = offer
        await reload()
    }

    /// A13: puts back exactly the favourite that went. Nothing else is touched.
    func undo() async {
        guard let offer = undoOffer else { return }
        undoOffer = nil
        _ = await offer.undo(in: .shared)
        await reload()
    }

    func dismiss(_ offer: FavoriteUndoOffer) {
        if undoOffer?.id == offer.id { undoOffer = nil }
    }

    /// The banner is on screen: the offer is open for `lasting` from now (`FavoriteUndoOffer.shown`).
    func offerShown(_ offer: FavoriteUndoOffer, lasting: TimeInterval) {
        guard let current = undoOffer, current.id == offer.id else { return }
        undoOffer = current.shown(at: .now, lasting: lasting)
    }

    func playerOpened() { playerOpen = true }
    func playerClosed() { playerOpen = false }
}

/// 片庫 — opens on 記錄. Display order only; neither store is copied or merged.
private struct LibraryView: View {
    let sites: [Site]
    let source: ConfigSource
    /// W-143: sites waiting for the 爬蟲工具, and the download every 「下載爬蟲工具」 shares.
    let waiting: [Site]
    let spiderToolBusy: Bool
    let onDownloadSpiderTool: () -> Void
    @State private var section = LibrarySection.history

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("片庫").font(.largeTitle.weight(.bold))
                .padding(.horizontal, 20).padding(.top, 12)
            HStack(spacing: 8) {
                ForEach([LibrarySection.history, .favorites]) { item in
                    CinematicChoice(title: item.title, selected: section == item) { section = item }
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            Group {
                switch section {
                case .favorites: FavoritesView(sites: sites, source: source, waiting: waiting, spiderToolBusy: spiderToolBusy,
                                               onDownloadSpiderTool: onDownloadSpiderTool)
                case .history: HistoryView(sites: sites, source: source, waiting: waiting, spiderToolBusy: spiderToolBusy,
                                           onDownloadSpiderTool: onDownloadSpiderTool)
                }
            }
        }
        .appWallpaper()
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// A10: the favourites, most recently favourited first, as 2:3 posters — two columns on an iPhone,
/// What the watch history and the downloads know is shown beside each one and
/// never written into it.
private struct FavoritesView: View {
    @ObservedObject private var favoritesModel = favoriteLibrary
    @ObservedObject private var downloadsModel = offlineLibrary
    let sites: [Site]
    let source: ConfigSource
    let waiting: [Site]
    let spiderToolBusy: Bool
    let onDownloadSpiderTool: () -> Void
    @State private var query = ""
    /// The watch history by title, read whenever the page appears.
    @State private var watched = [String: WatchHistory]()
    @State private var unavailable: Favorite?
    @Environment(\.isSelectedTab) private var isSelectedTab

    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 12)]

    var body: some View {
        let shown = FavoriteSearch.filter(favoriteLibrary.favorites, query: query)
        VStack(alignment: .leading, spacing: 16) {
            CinematicSearchField(text: $query, prompt: "搜尋收藏的作品", onSubmit: {})
                .padding(.horizontal, 20)
            Text("\(shown.count) 部收藏").font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 20)
            if favoriteLibrary.favorites.isEmpty {
                CompatContentUnavailableView("還沒有收藏", systemImage: "heart",
                                       description: Text("在作品詳情頁右上角點「收藏」，作品就會出現在這裡。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                CompatContentUnavailableView.search(text: query).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                        ForEach(shown) { favorite in cell(for: favorite) }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.immediately)
            }
        }
        .dismissKeyboardOnBackgroundTap()
        .appWallpaper()
        // W-331: on entry to a retained iOS 26 tab too, not only its first appearance.
        .task(id: isSelectedTab) {
            guard isSelectedTab else { return }
            await favoriteLibrary.reload()
            let records = await WatchHistoryStore.shared.records()
            watched = Dictionary(records.map { ($0.key, $0) }, uniquingKeysWith: { newest, _ in newest })
        }
        .sheet(item: $unavailable) { favorite in
            FavoriteUnavailableView(favorite: favorite, reason: reason(for: favorite), busy: spiderToolBusy,
                                    onDownload: onDownloadSpiderTool)
        }
    }

    @ViewBuilder
    private func cell(for favorite: Favorite) -> some View {
        let availability = FavoriteAvailability(favorite.identity, configSourceID: source.identity, sites: sites,
                                                waiting: waiting)
        let repair = LibraryPosterRepair(site: isSelectedTab && availability.isAvailable
            ? sites.first(where: { $0.id == favorite.identity.siteID }) : nil,
            source: source, vodID: favorite.identity.vodID) { fresh in
            await FavoriteStore.shared.repairPoster(for: favorite, with: fresh)
            await favoriteLibrary.reload()
        }
        let card = FavoriteCard(favorite: favorite, watched: watched[favorite.identity.historyKey],
                                downloaded: downloadedEpisodes(of: favorite), unavailable: availability.reason,
                                repair: repair)
        if case .available(let siteID) = availability, let site = sites.first(where: { $0.id == siteID }) {
            NavigationLink {
                // The id, name and poster only, as the history list opens a title: the detail
                // fills in the rest, fresh from the source.
                VodView(site: site, summary: Vod(id: favorite.identity.vodID, name: favorite.name,
                                                 picture: favorite.picture),
                        source: source)
            } label: {
                card
            }
            .buttonStyle(.plain)
        } else {
            // A14: never remapped to a same-named title or a site sharing the key.
            Button { unavailable = favorite } label: { card }
                .buttonStyle(.plain)
        }
    }

    private func downloadedEpisodes(of favorite: Favorite) -> Int {
        offlineLibrary.assets(forHistoryKey: favorite.identity.historyKey).filter { $0.state == .completed }.count
    }

    private func reason(for favorite: Favorite) -> FavoriteAvailability.Reason? {
        FavoriteAvailability(favorite.identity, configSourceID: source.identity, sites: sites, waiting: waiting).reason
    }
}

/// One favourite: poster and title always; year and source when known; then what the watch history
/// and the downloads say about it — read here, stored nowhere.
private struct FavoriteCard: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let favorite: Favorite
    let watched: WatchHistory?
    let downloaded: Int
    /// Why it cannot open now; `nil` opens.
    let unavailable: FavoriteAvailability.Reason?
    let repair: LibraryPosterRepair?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CinematicPosterArt(picture: favorite.picture, repair: repair)
                .overlay(alignment: .topLeading) {
                    if let unavailable {
                        Text(unavailable.title).font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(6).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
                .opacity(unavailable == nil ? 1 : 0.65)
                .padding(.bottom, 3)
            Text(zhTW: favorite.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            let facts = [favorite.year, zhTW(favorite.siteName.displayName)].filter { !$0.isEmpty }
            if !facts.isEmpty {
                Text(verbatim: facts.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let watched {
                progress(watched)
            }
            if downloaded > 0 {
                Text("已下載 \(downloaded) 集")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        // IOS-POC-28: the tappable area is the card's own shape.
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func progress(_ record: WatchHistory) -> some View {
        let episode = zhTW(record.vodRemarks)
        if record.isNearEnding {
            Text(verbatim: episode.isEmpty ? "已看完" : "\(episode) 已看完")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else {
            Text(verbatim: episode.isEmpty ? "看過" : "看到 \(episode)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if record.duration > 0 {
                ProgressView(value: min(max(record.position / record.duration, 0), 1))
                    .tint(appAccent)
                    .accessibilityLabel(Text("觀看進度"))
            }
        }
    }
}

/// A14: a favourite whose site is not in the loaded configuration. Shown from its snapshot, kept,
/// and never matched to anything else; removing it is the viewer's own choice.
private struct FavoriteUnavailableView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let favorite: Favorite
    let reason: FavoriteAvailability.Reason?
    let busy: Bool
    let onDownload: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VodPoster(picture: favorite.picture)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(zhTW: favorite.name).font(.title3.weight(.bold))
                        let facts = [favorite.year, zhTW(favorite.siteName.displayName)].filter { !$0.isEmpty }
                        if !facts.isEmpty {
                            Text(verbatim: facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    let reason = reason ?? .siteMissing
                    Label(reason.title, systemImage: reason == .needsSpiderTool ? "puzzlepiece.extension" : "exclamationmark.triangle")
                        .font(.headline)
                    Text(reason.message)
                    if reason == .needsSpiderTool {
                        Button(busy ? "下載中…" : "下載爬蟲工具", action: onDownload)
                            .buttonStyle(.borderedProminent).disabled(busy).frame(minHeight: 44)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        if !favorite.configSourceName.isEmpty {
                            LabeledContent("原始設定", value: favorite.configSourceName)
                        }
                        if !favorite.siteName.isEmpty {
                            LabeledContent("原始來源", value: zhTW(favorite.siteName.displayName))
                        }
                    }
                    .font(.subheadline)
                    Button("取消收藏", role: .destructive) {
                        let identity = favorite.identity
                        Task {
                            await favoriteLibrary.remove(identity)
                            dismiss()
                        }
                    }
                    .frame(minHeight: 44)
                }
                .padding(16)
            }
            .appWallpaper()
            .navigationTitle((reason ?? .siteMissing).title)
            .navigationBarTitleDisplayMode(.inline)
            // W-143: a download made from here lists the site again; the favourite opens from the grid now.
            .onChangeCompat(of: reason) { _, now in if now == nil { dismiss() } }
            .appNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { dismiss() }
                }
            }
        }
    }
}

/// A8: ♡ 收藏 / ♥ 已收藏. No alert and no confirmation; the outline or the fill is the answer. The
/// symbol swaps in place and bounces once on favouriting, and does neither with Reduce Motion on.
private struct FavoriteToggle: View {
    let isFavorite: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounces = 0

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(isFavorite ? Color.pink : .primary)
                    .modifier(CompatHeartEffect(bounces: bounces))
            }
            .font(.title3.weight(.medium))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : favoriteToggleAnimation, value: isFavorite)
        }
        .buttonStyle(.plain)
        .onChangeCompat(of: isFavorite) { _, now in
            if now && !reduceMotion { bounces += 1 }
        }
        .accessibilityLabel(Text(isFavorite ? "已收藏" : "收藏"))
        .accessibilityAddTraits(isFavorite ? .isSelected : [])
    }
}

/// IOS-POC-61 S3 (plan §2.2): some of this configuration's sites wait for the 爬蟲工具. Shown on 首頁 only while
/// the count is above zero; a finished download rebuilds the list and the count with it.
private struct SpiderToolBanner: View {
    let count: Int
    let busy: Bool
    let onDownload: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "puzzlepiece.extension")
                .accessibilityHidden(true)
            Text("這個設定有 \(count) 個來源需要爬蟲工具")
                .font(.subheadline)
                // Wraps instead of truncating at accessibility text sizes (W-121 C25).
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(busy ? "下載中…" : "下載", action: onDownload)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .disabled(busy)
                .accessibilityLabel(busy ? "爬蟲工具下載中" : "下載爬蟲工具")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
    }
}

/// IOS-POC-61 S3: a configuration whose every site waits for the 爬蟲工具. Inside the tab bar, so 設定 stays
/// reachable — the old empty state had none (plan §2.2).
private struct SpiderToolNeededView: View {
    let count: Int
    let note: String
    let busy: Bool
    let onDownload: () -> Void

    var body: some View {
        NavigationStack {
            CompatContentUnavailableView {
                Label("設定已載入", systemImage: "puzzlepiece.extension")
            } description: {
                Text(note.isEmpty ? "有 \(count) 個來源需要爬蟲工具。" : "有 \(count) 個來源需要爬蟲工具。\n\(note)")
            } actions: {
                Button(busy ? "下載中…" : "下載爬蟲工具", action: onDownload)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appWallpaper()
            .navigationTitle("WebHTV")
            .appNavigationBar()
        }
    }
}

/// A13: 已看完，已從收藏移除 · 復原 — for as long as the offer is open, then gone by itself.
private struct FavoriteUndoBanner: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let offer: FavoriteUndoOffer
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "heart.slash")
            VStack(alignment: .leading, spacing: 2) {
                Text("已看完，已從收藏移除")
                    .font(.subheadline)
                // Which favourite went (HIG: describe what an undo will bring back).
                if !offer.favorite.name.isEmpty {
                    Text(zhTW: offer.favorite.name)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button("復原") { Task { await favoriteLibrary.undo() } }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .background(.black.opacity(0.82), in: Capsule())
        .padding(.horizontal, 16)
        .task(id: offer.id) {
            // From the moment it is visible; VoiceOver needs longer to reach 復原 than a glance does.
            let lasting = voiceOver ? 30 : FavoriteUndoOffer.window
            favoriteLibrary.offerShown(offer, lasting: lasting)
            let message = "已看完，已從收藏移除：" + zhTW(offer.favorite.name)
            if #available(iOS 17.0, *) {
                AccessibilityNotification.Announcement(message).post()
            } else {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
            // Cancelled means hidden again, not answered: the offer stays and starts over when it is back.
            guard (try? await Task.sleep(for: .seconds(lasting))) != nil else { return }
            favoriteLibrary.dismiss(offer)
        }
    }
}

// MARK: - IOS-POC-47: offline downloads

/// IOS-POC-49 全部下載: the line and the episodes its confirmation lists.
private struct OfflineDownloadAllPlan {
    let flag: String
    let episodes: [(index: Int, episode: Episode)]
}

// MARK: - IOS-POC-53: 儲存空間

/// 設定 › 儲存空間. 清除無效檔案 lists what older builds and interrupted runs left — never the saved
/// sources, the watch history, favourites, settings, downloads, spider caches or web logins — and
/// removes it once confirmed. 初始化 returns the app to how it was installed.
private struct StorageMaintenanceView: View {
    let saved: SavedSourceList
    let source: ConfigSource
    @State private var scanning = false
    @State private var items: [StorageCleanupItem]?
    @State private var freed: Int64?
    @State private var confirmingCleanup = false
    @State private var confirmingReset = false
    @State private var confirmingResetAgain = false
    @State private var resetting = false

    private var total: Int64 { (items ?? []).reduce(0) { $0 + $1.bytes } }

    var body: some View {
        List {
            cleanupSection
            Section {
                Button("初始化 WebHTV", role: .destructive) { confirmingReset = true }
                    .disabled(resetting || scanning)
            } header: {
                Text("初始化")
            } footer: {
                Text("刪除已存來源、觀看記錄、收藏、追更清單、本機加入的站、所有離線下載、設定、網頁登入資料、線上字幕的帳號金鑰與快取，回到剛安裝的狀態；爬蟲工具也會刪除，需要重新下載。完成後 App 會關閉，重新打開即可。")
            }
            .listRowBackground(appSurface)
        }
        .scrollContentBackground(.hidden)
        .appWallpaper()
        .overlay { if resetting { ProgressView("初始化中…") } }
        .confirmationDialog("刪除 \(items?.count ?? 0) 項無效檔案？", isPresented: $confirmingCleanup, titleVisibility: .visible) {
            Button("刪除（\(OfflineByteFormat.string(total))）", role: .destructive) { Task { await cleanUp() } }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("初始化 WebHTV？", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("繼續", role: .destructive) { confirmingResetAgain = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已存來源、觀看記錄、收藏、追更清單、本機加入的站、所有離線下載與設定都會刪除；爬蟲工具也會刪除，需要重新下載。")
        }
        .alert("確定要初始化？", isPresented: $confirmingResetAgain) {
            Button("初始化", role: .destructive) { Task { await reset() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此動作無法復原。完成後 App 會關閉。")
        }
        .navigationTitle("儲存空間")
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationBar()
    }

    private var cleanupSection: some View {
        Section {
            Button(scanning ? "掃描中…" : "掃描無效檔案") { Task { await scan() } }
                .disabled(scanning || resetting)
            if let items {
                if items.isEmpty {
                    Text("沒有找到無效檔案。").foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.url.lastPathComponent).font(.subheadline).lineLimit(1).truncationMode(.middle)
                            Text("\(Self.label(item.reason)) · \(OfflineByteFormat.string(item.bytes))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("刪除這 \(items.count) 項（\(OfflineByteFormat.string(total))）", role: .destructive) {
                        confirmingCleanup = true
                    }
                }
            }
            if let freed {
                Text("已釋放 \(OfflineByteFormat.string(freed))。").foregroundStyle(.secondary)
            }
        } header: {
            Text("清除無效檔案")
        } footer: {
            Text("只清舊版本或中斷的寫入留下的檔案。已存來源、觀看記錄、收藏、追更清單、本機加入的站、設定、所有離線下載、來源快取與網頁登入資料都會保留，不認得的檔案也一律保留；刪除前會列出每一項。")
        }
        .listRowBackground(appSurface)
    }

    static func label(_ reason: StorageCleanupItem.Reason) -> String {
        switch reason {
        case .removedSourceCache: return "已移除來源的設定快取"
        case .interruptedWrite: return "中斷的寫入"
        case .staleTemporary: return "過期的暫存檔"
        case .downloadLeftover: return "下載殘留"
        case .unknown: return "舊版本留下的檔案"
        }
    }

    private func scan() async {
        scanning = true
        defer { scanning = false }
        freed = nil
        let urls = saved.sources.map(\.url) + [source.baseURL].compactMap { $0 }
        let keep = Set(urls.map { SavedSource(name: "", url: $0).cacheFileName })
        let offline = await OfflineDownloads.manager.invalidFiles()
        let unfinished = await OfflineDownloads.manager.hasUnfinishedDownloads()
        let bundle = Bundle.main.bundleIdentifier ?? ""
        let others = await Task.detached {
            StorageMaintenance.invalidItems(in: .standard(), keepConfigFiles: keep, bundleIdentifier: bundle,
                                            downloadsIdle: !unfinished)
        }.value
        items = offline + others
    }

    private func cleanUp() async {
        guard let chosen = items else { return }
        let freedBytes = await Task.detached { StorageMaintenance.remove(chosen) }.value
        items = nil
        freed = freedBytes
    }

    /// Downloads first, through their own delete, so no transfer writes again; then the web data,
    /// the subtitle keys, every file and the settings. Nothing kept in memory may write the old
    /// records back, so the app ends here and the next launch starts as a fresh install does.
    private func reset() async {
        resetting = true
        await OfflineDownloads.manager.deleteEverything()
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                      modifiedSince: .distantPast)
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
        URLCache.shared.removeAllCachedResponses()
        for key in SubtitleCredentialKey.allCases { KeychainSubtitleCredentials().setValue(nil, for: key) }
        _ = await Task.detached { StorageMaintenance.clearAll(.standard()) }.value
        if let bundle = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: bundle) }
        UserDefaults.standard.synchronize()
        exit(0)
    }
}

/// The downloads screens' snapshot, kept current by `OfflineDownloadManager` from launch on.
@MainActor let offlineLibrary = OfflineLibrary()

/// The configuration a retry resolves an expired download's episode against: the one `ConfigView`
/// has loaded now.
@MainActor final class OfflineAppContext {
    static let shared = OfflineAppContext()
    var sites = [Site]()
    var source = ConfigSource.importedFile
    /// IOS-POC-52 (F32): `ConfigView` has loaded the saved configuration and the cached spider
    /// pack. Until then a download that must resolve its episode stays queued; a launch iOS makes
    /// in the background for a finished transfer may never render `ConfigView` at all. This
    /// replaces IOS-POC-49's 30 s wait, which then failed the download as unresolvable.
    private(set) var loaded = false

    func markLoaded(sites: [Site], source: ConfigSource) {
        self.sites = sites
        self.source = source
        guard !loaded else { return }
        loaded = true
        Task { await OfflineDownloads.manager.resolverBecameReady() }
    }

    nonisolated static func resolve(_ asset: OfflineAsset) async -> PlaybackTarget? {
        let (sites, source) = await MainActor.run { (shared.sites, shared.source) }
        return await OfflineEpisodeResolver.target(for: asset, sites: sites, source: source)
    }

    /// W-268: this launch's loopback-proxy base for a download's site; its spider is made here when
    /// the site has not played since the launch.
    nonisolated static func localProxy(_ siteID: String) async -> URL? {
        let (sites, source) = await MainActor.run { (shared.sites, shared.source) }
        return await SpiderProxyServer.shared.downloadBase(siteID: siteID) {
            guard let site = sites.first(where: { $0.id == siteID }),
                  case .spider(let session, _)? = try? await SourceClient.make(site: site, resolver: CSPSourceResolver(source: source))
            else { return nil }
            return session
        }
    }
}

/// IOS-POC-49: whether the only route right now is cellular, so a Wi-Fi-only download reads
/// 等待 Wi-Fi rather than a 0% that looks stuck.
@MainActor final class OfflineNetwork: ObservableObject {
    static let shared = OfflineNetwork()
    @Published private(set) var cellularOnly = false
    private let monitor = OfflineNetwork.startMonitor()

    /// Built off the main actor, so the handler iOS calls on the monitor's queue is not main-actor code.
    private nonisolated static func startMonitor() -> NWPathMonitor {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let cellularOnly = path.status == .satisfied && path.usesInterfaceType(.cellular)
                && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in OfflineNetwork.shared.cellularOnly = cellularOnly }
        }
        monitor.start(queue: DispatchQueue(label: "com.webhtv.ios.poc.offline-network"))
        return monitor
    }
}

/// iOS relaunches the app for the download session's events: creating the transport reconnects the
/// session, and the handler tells iOS when everything it held has been delivered and handled.
final class OfflineAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == URLSessionOfflineTransport.backgroundIdentifier else {
            completionHandler()
            return
        }
        // IOS-POC-52 (F11): what the wake's events start — the next download's preparing — settles
        // under a background task, begun as early as the wake allows and ended exactly once.
        let wake = OfflineWakeTask.begin { onExpiry in
            let id = application.beginBackgroundTask(withName: "offline-wake") { onExpiry() }
            guard id != .invalid else { return nil }
            return {
                // The expiry handler runs on the main thread and must end the task before it returns.
                if Thread.isMainThread {
                    MainActor.assumeIsolated { application.endBackgroundTask(id) }
                } else {
                    DispatchQueue.main.async { application.endBackgroundTask(id) }
                }
            }
        }
        OfflineDownloads.transport.setBackgroundCompletion(completionHandler, afterSettle: { wake.finish() })
    }
}

/// The words the downloads screens use for sizes and states.
@MainActor enum OfflineText {
    static func bytes(_ value: Int64?) -> String { value.map(OfflineByteFormat.string) ?? "—" }

    /// 「約 820 MB」, 「最多約 1.2 GB」 (BANDWIDTH is a peak), or the exact size a server gave.
    static func estimate(_ estimate: OfflineSizeEstimate) -> String {
        guard let bytes = estimate.bytes else { return "無法預估" }
        switch estimate.basis {
        case .exact: return OfflineByteFormat.string(bytes)
        case .averageBandwidth: return "約 " + OfflineByteFormat.string(bytes)
        case .peakBandwidth: return "最多約 " + OfflineByteFormat.string(bytes)
        case .sampled: return "約 " + OfflineByteFormat.string(bytes)
        case .unknown: return "無法預估"
        }
    }

    /// What a running download will come to: projected from the segments already here once enough
    /// have arrived (IOS-POC-51), else the estimate made before it started.
    static func expected(_ asset: OfflineAsset) -> String {
        if let projected = asset.progress.projectedBytes { return "約 " + OfflineByteFormat.string(projected) }
        return estimate(asset.estimate)
    }

    /// One line under an episode: 「742 MB」「68%」「已暫停」「下載失敗」.
    static func status(_ asset: OfflineAsset) -> String {
        switch asset.state {
        case .queued: return "等待下載"
        case .preparing: return "準備中"
        case .downloading:
            // IOS-POC-49: on a cellular-only route a Wi-Fi-only download is waiting, not stuck.
            if !asset.allowsCellular && OfflineNetwork.shared.cellularOnly { return "等待 Wi-Fi" }
            return "\(Int((asset.progress.fraction * 100).rounded(.down)))%"
        case .paused: return "已暫停"
        case .failed: return "下載失敗"
        case .completed: return bytes(asset.actualBytes)
        case .deleting: return "刪除中"
        }
    }

    /// 「1080p · HEVC」 for a package, 「單一檔案」 for a progressive file.
    static func quality(_ asset: OfflineAsset) -> String {
        guard let video = asset.video else { return asset.package?.isHLS == true ? "HLS" : "單一檔案" }
        return "\(video.resolutionLabel) · \(video.codec.label)"
    }

    static var available: Int64? {
        OfflineStorage.availableCapacity(at: OfflineDownloads.layout.root.deletingLastPathComponent())
    }
}

/// The record online playback writes for this episode, so offline playback resumes and records the
/// same title in the same place (`VodView.record(for:flag:)`).
@MainActor enum OfflinePlayer {
    static func record(_ asset: OfflineAsset, quality: String) -> WatchHistory {
        asset.historyRecord(quality: quality)
    }

    /// Opens a completed download in the shared session; false when it cannot be played now.
    static func open(_ asset: OfflineAsset, resuming: Bool) async -> Bool {
        guard let source = await OfflineDownloads.playbackSource(for: asset) else { return false }
        // The quality remembered for the online stream stays the online stream's.
        let remembered = await WatchHistoryStore.shared.record(forKey: asset.identity.historyKey)?.quality ?? ""
        PlaybackSession.shared.noteResolution(seconds: 0, how: "offline", episode: asset.title.episodeName)
        PlaybackSession.shared.open(offline: source, title: "\(asset.title.vodName) \(asset.title.episodeName)",
                                    artwork: asset.title.vodPic, history: record(asset, quality: remembered),
                                    resuming: resuming)
        return true
    }

    /// The downloaded episode before or after this one on the same line: what offline 上一集／下一集
    /// and auto-next walk.
    static func neighbour(of asset: OfflineAsset, forward: Bool, in assets: [OfflineAsset]) -> OfflineAsset? {
        let line = assets.filter {
            $0.state == .completed && $0.identity.historyKey == asset.identity.historyKey
                && $0.identity.flag == asset.identity.flag && $0.id != asset.id
        }
        let index = asset.title.episodeIndex
        return forward
            ? line.filter { $0.title.episodeIndex > index }.min { $0.title.episodeIndex < $1.title.episodeIndex }
            : line.filter { $0.title.episodeIndex < index }.max { $0.title.episodeIndex < $1.title.episodeIndex }
    }
}

/// Plays a download from a downloads screen, with 上一集／下一集 and auto-next over the line's other
/// downloads. The detail screen does not need this: its own play path checks for a download first.
private struct OfflinePlaybackPresenter: ViewModifier {
    @ObservedObject private var downloadsModel = offlineLibrary
    @Binding var asset: OfflineAsset?
    @State private var playing = false
    @State private var current: OfflineAsset?
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .onChangeCompat(of: asset?.id) { _, id in
                guard id != nil, let asset else { return }
                self.asset = nil
                Task { await start(asset) }
            }
            .fullScreenCover(isPresented: $playing, onDismiss: {
                let session = PlaybackSession.shared
                session.onPlaylistFinished = nil
                session.advance = nil
                session.episodeStepper = nil
                session.episodeSteps = EpisodeSteps()
                current = nil
            }) { PlayerView() }
            .alert("無法離線播放", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }

    private func start(_ asset: OfflineAsset) async {
        let session = PlaybackSession.shared
        session.prefetch.invalidate()
        guard await OfflinePlayer.open(asset, resuming: true) else {
            failure = "找不到這一集的離線檔案。"
            return
        }
        current = asset
        session.onPlaylistFinished = { playing = false }
        session.advance = { await step(forward: true) }
        session.episodeStepper = { forward in await step(forward: forward) }
        publishSteps()
        playing = true
    }

    private func step(forward: Bool) async -> Bool {
        guard let current,
              let next = OfflinePlayer.neighbour(of: current, forward: forward, in: offlineLibrary.snapshot.assets),
              await OfflinePlayer.open(next, resuming: false) else { return false }
        self.current = next
        publishSteps()
        return true
    }

    private func publishSteps() {
        let assets = offlineLibrary.snapshot.assets
        PlaybackSession.shared.episodeSteps = EpisodeSteps(
            previous: current.flatMap { OfflinePlayer.neighbour(of: $0, forward: false, in: assets) } != nil,
            next: current.flatMap { OfflinePlayer.neighbour(of: $0, forward: true, in: assets) } != nil)
    }
}

/// What a delete confirmation is about.
struct OfflineDeletion: Identifiable {
    let id = UUID()
    let ids: [String]
    let title: String

    init(_ assets: [OfflineAsset], title: String) {
        ids = assets.map(\.id)
        let bytes = OfflineBulkSelection.bytes(assets)
        self.title = bytes > 0 ? "\(title)（\(OfflineByteFormat.string(bytes))）" : title
    }

    init(unreadable folder: String) {
        ids = [folder]
        title = "刪除無法讀取的下載"
    }
}

private extension View {
    /// The one confirmation every delete goes through, then the one delete (`OfflineDownloadManager.delete`).
    /// A real dialog rather than an undo window: the files are gone the moment it is confirmed.
    func offlineDeleteConfirmation(_ pending: Binding<OfflineDeletion?>) -> some View {
        confirmationDialog(pending.wrappedValue?.title ?? "", isPresented: Binding(
            get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }
        ), titleVisibility: .visible, presenting: pending.wrappedValue) { deletion in
            Button("刪除", role: .destructive) {
                Task { await OfflineDownloads.manager.delete(deletion.ids) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("檔案會立即從這支手機刪除，無法復原。")
        }
    }
}

/// The state as an icon: ↓ not downloaded, a ring while downloading, ⏸ paused, ⚠ failed, ✓ done.
private struct OfflineStateIcon: View {
    let asset: OfflineAsset?

    var body: some View {
        switch asset?.state {
        case nil:
            Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
        case .queued?, .preparing?:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .downloading?:
            ZStack {
                Circle().stroke(.secondary.opacity(0.35), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: max(asset?.progress.fraction ?? 0, 0.02))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 15, height: 15)
        case .paused?:
            Image(systemName: "pause.circle.fill").foregroundStyle(.yellow)
        case .failed?:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .completed?:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .deleting?:
            Image(systemName: "trash.circle").foregroundStyle(.secondary)
        }
    }
}

/// The actions that make sense in the asset's state — never a fixed list of dead buttons.
private struct OfflineActions: View {
    let asset: OfflineAsset?
    let onDownload: () -> Void
    let onPlay: () -> Void
    let onInfo: () -> Void
    let onDelete: () -> Void

    var body: some View {
        if let asset {
            let manager = OfflineDownloads.manager
            switch asset.state {
            case .queued, .preparing, .downloading:
                Button("暫停", systemImage: "pause.fill") { Task { await manager.pause(asset.id) } }
                Button("取消並刪除", systemImage: "trash", role: .destructive, action: onDelete)
            case .paused:
                Button("繼續", systemImage: "play.fill") { Task { await manager.resume(asset.id) } }
                Button("刪除", systemImage: "trash", role: .destructive, action: onDelete)
            case .failed:
                Section(asset.failure?.message ?? "下載失敗") {
                    Button("重新下載／繼續", systemImage: "arrow.clockwise") { Task { await manager.resume(asset.id) } }
                    Button("刪除下載", systemImage: "trash", role: .destructive, action: onDelete)
                }
            case .completed:
                Button("離線播放", systemImage: "play.fill", action: onPlay)
                Button("下載資訊", systemImage: "info.circle", action: onInfo)
                Toggle(isOn: Binding(get: { asset.autoDeleteAfterWatching },
                                     set: { enabled in Task { await manager.setAutoDelete(enabled, for: asset.id) } })) {
                    Label("看完自動刪除", systemImage: "trash.slash")
                }
                Button("刪除下載", systemImage: "trash", role: .destructive, action: onDelete)
            case .deleting:
                Text("刪除中…")
            }
        } else {
            Button("下載", systemImage: "arrow.down.circle", action: onDownload)
        }
    }
}

/// The corner of an episode button on the detail screen: its download state, and a menu of what
/// can be done about it.
private struct OfflineEpisodeMenu: View {
    @ObservedObject private var downloadsModel = offlineLibrary
    let identity: OfflineIdentity
    let onDownload: () -> Void
    let onPlay: () -> Void
    @State private var deletion: OfflineDeletion?
    @State private var info: OfflineAsset?

    var body: some View {
        let asset = offlineLibrary.asset(for: identity)
        Menu {
            OfflineActions(asset: asset, onDownload: onDownload, onPlay: onPlay, onInfo: { info = asset },
                           onDelete: { deletion = asset.map { OfflineDeletion([$0], title: "刪除這一集的下載") } })
        } label: {
            OfflineStateIcon(asset: asset)
                .font(.subheadline)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(asset.map { "下載：\(OfflineText.status($0))" } ?? "下載"))
        .offlineDeleteConfirmation($deletion)
        .sheet(item: $info) { OfflineAssetInfoView(asset: $0) }
    }
}

/// The line under an episode's name: 「742 MB」「68%」「下載失敗」. Nothing when not downloaded.
private struct OfflineEpisodeStatus: View {
    @ObservedObject private var downloadsModel = offlineLibrary
    @ObservedObject private var networkModel = OfflineNetwork.shared
    let identity: OfflineIdentity

    var body: some View {
        if let asset = offlineLibrary.asset(for: identity) {
            Text(OfflineText.status(asset))
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(asset.state == .failed ? .orange : .secondary)
        }
    }
}

/// 下載資訊.
private struct OfflineAssetInfoView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let asset: OfflineAsset
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("作品", value: zhTW(asset.title.vodName))
                LabeledContent("集數", value: zhTW(asset.title.episodeName))
                LabeledContent("線路", value: zhTW(asset.identity.flag))
                LabeledContent("狀態", value: asset.failure?.message ?? OfflineText.status(asset))
                LabeledContent("影片", value: asset.video?.summary ?? (asset.package == nil ? "—" : "單一檔案"))
                if let audio = asset.audio { LabeledContent("音軌", value: audio.summary) }
                LabeledContent("字幕", value: asset.subtitles.isEmpty ? "無" : asset.subtitles.map { zhTW($0.name) }.joined(separator: "、"))
                LabeledContent("實際大小", value: OfflineText.bytes(asset.actualBytes))
                LabeledContent("下載前預估", value: OfflineText.estimate(asset.estimate))
                LabeledContent("播放器", value: asset.compatibility == .avPlayerOnly ? "此下載僅支援 AVPlayer" : "原生播放器與 MPV 共用同一份")
                LabeledContent("看完自動刪除", value: asset.autoDeleteAfterWatching ? "開" : "關")
            }
            .navigationTitle("下載資訊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}

/// What the download sheet is for: one resolved episode and what its stream offers.
struct OfflineDownloadDraft: Identifiable {
    let id = UUID()
    let identity: OfflineIdentity
    let title: OfflineTitleInfo
    let target: PlaybackTarget
    let options: OfflineDownloadOptions
}

/// The sheet before a download: quality mode, the video it means, audio, subtitles, the estimated
/// size against the free space, and 看完後自動刪除.
private struct OfflineDownloadSheet: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let draft: OfflineDownloadDraft
    @Environment(\.dismiss) private var dismiss
    @State private var mode = OfflineDownloadPreferences().mode
    @State private var audioID: String?
    @State private var subtitleIDs = Set<String>()
    @State private var autoDelete = OfflineDownloadPreferences().autoDeleteAfterWatching
    @State private var available = OfflineText.available
    @State private var submitting = false
    @State private var message: String?
    @State private var prepared = false
    /// IOS-POC-51: the size measured from real segments, for the mode and audio named by `key`.
    @State private var measured: (key: String, estimate: OfflineSizeEstimate?)?

    /// IOS-POC-52 (F21): the mode that supplies the version — the picked one, or 智慧 1080p when
    /// 最省空間 has nothing (every version above 720p). The fallback is said on the sheet and the
    /// download is recorded under it, never under the picked mode's label.
    private var suppliedMode: OfflineQualityMode? {
        let order: [OfflineQualityMode] = [mode, .smart] + OfflineQualityMode.allCases
        return order.first { draft.options.option(for: $0) != nil }
    }

    private var option: OfflineModeOption? { suppliedMode.flatMap { draft.options.option(for: $0) } }

    /// What a measurement depends on: the mode picks the video, the audio its own playlist.
    private var measureKey: String { "\(mode.rawValue)|\(audioID ?? "")" }

    private var measuring: Bool {
        draft.options.kind == .hls && draft.options.refusal == nil && measured?.key != measureKey
    }

    /// The measured size once it is in, else the one the playlist declares.
    private func estimate(for option: OfflineModeOption) -> OfflineSizeEstimate {
        if let measured, measured.key == measureKey, let estimate = measured.estimate { return estimate }
        return option.estimate
    }

    var body: some View {
        NavigationStack {
            Form {
                if let refusal = draft.options.refusal {
                    Section {
                        Text(refusal.message)
                        if draft.options.compatibility == .avPlayerOnly {
                            Text("受 DRM 保護的影片只能用 Apple 的正式離線授權下載，且僅支援 AVPlayer；目前的來源沒有提供這種授權。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } else if let option {
                    qualitySection(option)
                    if !option.audio.isEmpty { audioSection(option) }
                    if !option.subtitles.isEmpty { subtitleSection(option) }
                    Section {
                        sizeRow(option)
                        LabeledContent("可用空間", value: OfflineText.bytes(available))
                        Toggle("看完後自動刪除", isOn: $autoDelete)
                    } footer: {
                        Text(sizeNote(option) + (OfflineDownloadPreferences().allowsCellular
                             ? "會使用行動網路下載。" : "只在 Wi-Fi 下載（可在「設定」開啟行動網路）。")
                             + OfflineLocalProxy.backgroundNote(for: draft.target.url))
                    }
                    if let message {
                        Section { Text(message).foregroundStyle(.orange) }
                    }
                } else {
                    Section { Text("這部影片沒有可下載的版本。") }
                }
            }
            .navigationTitle(zhTW("\(draft.title.vodName) \(draft.title.episodeName)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("下載") { Task { await submit() } }
                        .disabled(submitting || draft.options.refusal != nil || option == nil)
                }
            }
            .onAppear {
                guard !prepared else { return }
                prepared = true
                applyDefaults()
            }
            .onChangeCompat(of: mode) { applyDefaults() }
            .task(id: measureKey) { await measure() }
        }
        .presentationDetents([.medium, .large])
    }

    /// 預估容量, with a spinner while the real segments are being measured (IOS-POC-51).
    private func sizeRow(_ option: OfflineModeOption) -> some View {
        LabeledContent("預估容量") {
            HStack(spacing: 6) {
                if measuring { ProgressView().controlSize(.small) }
                Text(OfflineText.estimate(estimate(for: option)))
            }
        }
    }

    /// Where the number comes from, so a declared one is not mistaken for a measured one.
    private func sizeNote(_ option: OfflineModeOption) -> String {
        if measuring { return "正在讀取實際片段大小。" }
        switch estimate(for: option).basis {
        case .sampled: return "預估容量依實際片段大小推算。"
        case .averageBandwidth, .peakBandwidth: return "預估容量依來源宣告的位元率，可能與實際不同。"
        case .exact, .unknown: return ""
        }
    }

    /// IOS-POC-51: reads a few real segments of what this mode and audio would download — the same
    /// reading preparing does — so the size shown is the one the space check then uses.
    private func measure() async {
        guard draft.options.kind == .hls, draft.options.refusal == nil, let option else { return }
        let key = measureKey
        let choice = OfflineDownloadChoice(mode: suppliedMode ?? mode,
                                           allowHighFrameRate: OfflineDownloadPreferences().prefersHighFrameRate,
                                           variant: option.variant, audioID: audioID)
        let estimate = await OfflineDownloads.manager.sizeEstimate(for: draft.target, choice: choice)
        guard !Task.isCancelled else { return }
        measured = (key, estimate)
    }

    @ViewBuilder private func qualitySection(_ option: OfflineModeOption) -> some View {
        // IOS-POC-52 (F35): a lone version is downloaded as it is; its real size is shown when the
        // probe could read it, and is never a reason to refuse it.
        let single = draft.options.singleUndeclaredVersion
        let probed = single ? option.video.flatMap { $0.width > 0 ? $0 : nil } : nil
        let above1080p = probed.map { max($0.width, $0.height) > 1920 || min($0.width, $0.height) > 1080 } ?? false
        Section {
            if draft.options.kind == .hls {
                Picker("畫質", selection: $mode) {
                    ForEach(OfflineQualityMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            if let suppliedMode, suppliedMode != mode {
                Text("此影片沒有 \(mode.maximumShortSide)p 以下的版本，將以「\(suppliedMode.label)」下載。")
                    .font(.footnote).foregroundStyle(.orange)
            }
            LabeledContent("影片", value: option.video.map(\.summary) ?? "單一檔案（來源只有一種畫質）")
            if option.hdrOnly {
                Text("這部影片只提供 HDR 版本。").font(.footnote).foregroundStyle(.secondary)
            }
            if option.resolutionUnknown, draft.options.kind == .hls {
                Text(single ? (probed == nil ? "來源只有一種版本，也沒有標示解析度。" : "來源只有一種版本。")
                            : "來源沒有標示解析度，依位元率挑選不超過 1080p 的版本。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("畫質")
        } footer: {
            if !single {
                Text("離線畫質最高 1080p，不會下載 1440p 或 4K。")
            } else if probed == nil {
                Text("來源只有一種版本，會照原樣下載；無法確認解析度，可能超過 1080p。")
            } else {
                Text(above1080p ? "來源只有這一種版本，會照原樣下載，超過 1080p。" : "來源只有這一種版本，會照原樣下載。")
            }
        }
    }

    @ViewBuilder private func audioSection(_ option: OfflineModeOption) -> some View {
        Section("音軌") {
            if option.audio.count > 1 {
                Picker("音軌", selection: $audioID) {
                    ForEach(option.audio) { Text(audioLabel($0)).tag(Optional($0.id)) }
                }
            } else if let only = option.audio.first {
                Text(audioLabel(only))
            }
        }
    }

    @ViewBuilder private func subtitleSection(_ option: OfflineModeOption) -> some View {
        Section("字幕") {
            ForEach(option.subtitles) { subtitle in
                Toggle(zhTW(subtitle.name.isEmpty ? (subtitle.language ?? "字幕") : subtitle.name), isOn: Binding(
                    get: { subtitleIDs.contains(subtitle.id) },
                    set: { if $0 { subtitleIDs.insert(subtitle.id) } else { subtitleIDs.remove(subtitle.id) } }))
            }
        }
    }

    private func audioLabel(_ audio: OfflineAudioOption) -> String {
        var info = audio.info
        if info.name.isEmpty { info.name = audio.muxed ? "影片內建音軌" : (audio.language ?? "音軌") }
        return zhTW(info.summary)
    }

    /// The mode's own defaults: the audio rendition it chose, the subtitle in the viewer's language.
    private func applyDefaults() {
        audioID = option?.defaultAudioID ?? option?.audio.first?.id
        subtitleIDs = Set(option?.defaultSubtitleIDs ?? [])
        message = nil
    }

    private func submit() async {
        guard let option else { return }
        submitting = true
        defer { submitting = false }
        let preferences = OfflineDownloadPreferences()
        let choice = OfflineDownloadChoice(mode: suppliedMode ?? mode, allowHighFrameRate: preferences.prefersHighFrameRate,
                                           variant: option.variant, audioID: audioID, subtitleIDs: Array(subtitleIDs))
        let result = await OfflineDownloads.manager.enqueue(
            identity: draft.identity, title: draft.title, target: draft.target, choice: choice,
            estimate: estimate(for: option), autoDeleteAfterWatching: autoDelete, allowsCellular: preferences.allowsCellular)
        switch result {
        case .created, .existing:
            dismiss()
        case .refused(let failure):
            available = OfflineText.available
            message = failure.kind == .insufficientStorage
                ? "可用空間不足：開始下載前需要至少 \(OfflineByteFormat.string(OfflineStorage.requiredBytes(estimate: estimate(for: option).bytes))) 可用空間。"
                : failure.message
        }
    }
}

/// One download in a list: what it is, where it got to, and its actions behind 「…」.
private struct OfflineAssetRow: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let asset: OfflineAsset
    /// The title is already the screen's on 管理下載.
    var showsTitle = true
    /// 管理下載's checkmark; nil elsewhere.
    var selected: Binding<Bool>?
    let onPlay: () -> Void
    /// IOS-POC-52 (F31): the list owns the confirmation. A row is rebuilt when its download moves
    /// to another section, and a dialog the row owned would go with it, unconfirmed.
    let onDelete: (OfflineDeletion) -> Void
    @State private var info: OfflineAsset?

    var body: some View {
        HStack(spacing: 12) {
            if let selected {
                Button {
                    selected.wrappedValue.toggle()
                } label: {
                    Image(systemName: selected.wrappedValue ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(selected.wrappedValue ? "取消選取" : "選取"))
            }
            OfflineStateIcon(asset: asset).font(.title3).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(zhTW(showsTitle ? "\(asset.title.vodName) \(asset.title.episodeName)" : asset.title.episodeName))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                detail
            }
            Spacer(minLength: 4)
            Menu {
                OfflineActions(asset: asset, onDownload: {}, onPlay: onPlay, onInfo: { info = asset },
                               onDelete: { onDelete(OfflineDeletion([asset], title: "刪除這一集的下載")) })
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(Text("更多動作"))
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { if asset.state == .completed { onPlay() } }
        // 左滑 → 刪除, confirmed first: deleting gigabytes is not something an undo can take back.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("刪除", systemImage: "trash") {
                onDelete(OfflineDeletion([asset], title: "刪除這一集的下載"))
            }
            .tint(.red)
        }
        .sheet(item: $info) { OfflineAssetInfoView(asset: $0) }
    }

    @ViewBuilder private var detail: some View {
        switch asset.state {
        case .downloading:
            ProgressView(value: asset.progress.fraction)
            Text("\(OfflineText.status(asset)) · 已下載 \(OfflineText.bytes(asset.progress.receivedBytes)) / \(OfflineText.expected(asset))")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        case .failed:
            Text("\(asset.failure?.message ?? "下載失敗") · 已下載 \(OfflineText.bytes(asset.displayBytes ?? 0))")
                .font(.caption).foregroundStyle(.orange)
        case .completed:
            Text("\(OfflineText.quality(asset)) · \(OfflineText.bytes(asset.actualBytes))\(asset.watched ? " · 已看完" : "")")
                .font(.caption).foregroundStyle(.secondary)
        default:
            Text(OfflineText.status(asset)).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The 下載 tab: how much space offline content takes against what is free, then one group per
/// title (IOS-POC-57) — opened to show its episodes, and paused, resumed or deleted all at once.
private struct OfflineDownloadsView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    @ObservedObject private var downloadsModel = offlineLibrary
    @ObservedObject private var networkModel = OfflineNetwork.shared
    @State private var playing: OfflineAsset?
    @State private var available = OfflineText.available
    @State private var deletion: OfflineDeletion?
    /// The titles opened to show their episodes.
    @State private var expanded = Set<String>()

    var body: some View {
        let snapshot = offlineLibrary.snapshot
        let groups = OfflineTitleGroup.groups(snapshot.assets)
        List {
            Group {
                Section {
                    LabeledContent("離線內容", value: OfflineByteFormat.string(snapshot.usageBytes))
                    LabeledContent("裝置可用", value: OfflineText.bytes(available))
                } header: {
                    Text("儲存空間")
                } footer: {
                    Text("最多同時下載 \(OfflineDownloadManager.concurrentDownloads) 集，其餘依序排隊。")
                }
                if groups.isEmpty && snapshot.unreadable.isEmpty {
                    Section {
                        CompatContentUnavailableView("沒有下載內容", systemImage: "arrow.down.circle",
                                               description: Text("在作品詳情頁下載單集，或使用「全部下載」。"))
                    }
                }
                ForEach(groups) { group in
                    Section { titleRows(group) }
                }
                if !snapshot.unreadable.isEmpty {
                    Section("無法讀取的下載（\(snapshot.unreadable.count)）") {
                        ForEach(snapshot.unreadable, id: \.self) { folder in
                            HStack {
                                Image(systemName: "questionmark.folder").foregroundStyle(.orange)
                                Text("無法讀取的下載").font(.subheadline)
                                Spacer()
                                Button("刪除", role: .destructive) { deletion = OfflineDeletion(unreadable: folder) }
                                    .frame(minHeight: 44)
                            }
                        }
                    }
                }
            }
            .listRowBackground(appSurface)
        }
        .scrollContentBackground(.hidden)
        .listStyle(.insetGrouped)
        .modifier(CompatListSectionSpacing())
        .appWallpaper()
        .navigationTitle("下載")
        .navigationBarTitleDisplayMode(.large)
        .appNavigationBar()
        .offlineDeleteConfirmation($deletion)
        .modifier(OfflinePlaybackPresenter(asset: $playing))
        // The free space moves with everything else on the phone; read it whenever the list changes.
        .onChangeCompat(of: snapshot.sequence) { available = OfflineText.available }
        .onAppear { available = OfflineText.available }
    }

    /// A title's row, then its episodes when it is open.
    @ViewBuilder private func titleRows(_ group: OfflineTitleGroup) -> some View {
        let open = expanded.contains(group.id)
        OfflineTitleGroupRow(group: group, expanded: open,
                             onToggle: { if open { expanded.remove(group.id) } else { expanded.insert(group.id) } },
                             onDelete: {
                                 deletion = OfflineDeletion(group.assets, title: "刪除「\(zhTW(group.title))」全部 \(group.assets.count) 集的下載")
                             })
        if open {
            ForEach(group.assets) { asset in
                OfflineAssetRow(asset: asset, showsTitle: false, onPlay: { playing = asset }, onDelete: { deletion = $0 })
            }
        }
    }
}

/// IOS-POC-57: one title in the 下載 tab — what it holds, and what can be done to all of it.
private struct OfflineTitleGroupRow: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let group: OfflineTitleGroup
    let expanded: Bool
    let onToggle: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(zhTW(group.title)).font(.headline).lineLimit(2)
                        Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        if let progress { ProgressView(value: progress) }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(zhTW(group.title))，\(summary)"))
            .accessibilityHint(Text(expanded ? "收合各集" : "展開各集"))
            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(Text("整部動作"))
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("刪除", systemImage: "trash", action: onDelete).tint(.red)
        }
    }

    /// 全部暫停 and 全部繼續 go through the same pause and resume as one episode's; 刪除全部 through
    /// the one confirmation every delete has.
    @ViewBuilder private var actions: some View {
        let manager = OfflineDownloads.manager
        let pausable = group.pausable.map(\.id)
        let resumable = group.resumable.map(\.id)
        if !pausable.isEmpty {
            Button("全部暫停（\(pausable.count) 集）", systemImage: "pause.fill") {
                Task { for id in pausable { await manager.pause(id) } }
            }
        }
        if !resumable.isEmpty {
            Button("全部繼續（\(resumable.count) 集）", systemImage: "play.fill") {
                Task { for id in resumable { await manager.resume(id) } }
            }
        }
        Button("刪除全部", systemImage: "trash", role: .destructive, action: onDelete)
    }

    /// 「共 5 集 · 已下載 3 · 進行中 1 · 需要處理 1 · 1.2 GB」.
    private var summary: String {
        var parts = ["共 \(group.assets.count) 集"]
        if !group.completed.isEmpty { parts.append("已下載 \(group.completed.count)") }
        if !group.pausable.isEmpty { parts.append("進行中 \(group.pausable.count)") }
        if !group.resumable.isEmpty { parts.append("需要處理 \(group.resumable.count)") }
        if group.bytes > 0 { parts.append(OfflineByteFormat.string(group.bytes)) }
        return parts.joined(separator: " · ")
    }

    /// The episodes downloading now, on average; nil when none is.
    private var progress: Double? {
        let downloading = group.assets.filter { $0.state == .downloading }
        guard !downloading.isEmpty else { return nil }
        return downloading.reduce(0) { $0 + $1.progress.fraction } / Double(downloading.count)
    }
}

/// 管理下載 for one title: pick episodes, see what they free, delete them — or the watched ones, the
/// failed ones, or all of them.
private struct OfflineTitleDownloadsView: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    @ObservedObject private var downloadsModel = offlineLibrary
    let historyKey: String
    let title: String
    @State private var selected = Set<String>()
    @State private var deletion: OfflineDeletion?
    @State private var playing: OfflineAsset?

    var body: some View {
        let assets = offlineLibrary.assets(forHistoryKey: historyKey)
        let chosen = assets.filter { selected.contains($0.id) }
        List {
            ForEach(assets) { asset in
                OfflineAssetRow(asset: asset, showsTitle: false,
                                selected: Binding(get: { selected.contains(asset.id) },
                                                  set: { if $0 { selected.insert(asset.id) } else { selected.remove(asset.id) } }),
                                onPlay: { playing = asset }, onDelete: { deletion = $0 })
            }
            .listRowBackground(appSurface)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .appWallpaper()
        .navigationTitle(zhTW(title))
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationBar()
        .toolbar {
            Menu {
                let watched = OfflineBulkSelection.watched(assets, historyKey: historyKey)
                let failed = OfflineBulkSelection.failed(assets, historyKey: historyKey)
                Button("刪除已看完（\(watched.count)）", systemImage: "checkmark.circle") {
                    deletion = OfflineDeletion(watched, title: "刪除已看完的 \(watched.count) 集")
                }
                .disabled(watched.isEmpty)
                Button("刪除失敗下載（\(failed.count)）", systemImage: "exclamationmark.triangle") {
                    deletion = OfflineDeletion(failed, title: "刪除失敗的 \(failed.count) 個下載")
                }
                .disabled(failed.isEmpty)
                Button("刪除本作品全部下載", systemImage: "trash", role: .destructive) {
                    deletion = OfflineDeletion(assets, title: "刪除本作品全部 \(assets.count) 個下載")
                }
                .disabled(assets.isEmpty)
            } label: {
                Label("批次刪除", systemImage: "trash")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !chosen.isEmpty {
                HStack {
                    Text("已選 \(chosen.count) 項 · \(OfflineByteFormat.string(OfflineBulkSelection.bytes(chosen)))")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("刪除", role: .destructive) {
                        deletion = OfflineDeletion(chosen, title: "刪除已選的 \(chosen.count) 項")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(appSurface)
            }
        }
        .offlineDeleteConfirmation($deletion)
        .modifier(OfflinePlaybackPresenter(asset: $playing))
        // Deleted rows leave the selection too.
        .onChangeCompat(of: assets.map(\.id)) { _, ids in selected.formIntersection(ids) }
    }
}

/// 管理下載 on the detail screen, only when the title has downloads.
private struct OfflineTitleLink: View {
    @ObservedObject private var downloadsModel = offlineLibrary
    let historyKey: String
    let title: String

    var body: some View {
        let assets = offlineLibrary.assets(forHistoryKey: historyKey)
        if !assets.isEmpty {
            NavigationLink {
                OfflineTitleDownloadsView(historyKey: historyKey, title: title)
            } label: {
                Label("管理下載（\(assets.count)）· \(OfflineByteFormat.string(OfflineBulkSelection.bytes(assets)))",
                      systemImage: "arrow.down.circle")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
    }
}

private struct VodPoster: View {
    let picture: String

    var body: some View {
        // The box has a fixed height and the artwork fits inside it, so any ratio is shown whole:
        // an image wider than the box spans its width, and any other is centred at full height.
        // The corners are cut on the fitted image itself. Filling and then clipping, as before,
        // clipped to the overflowing image rather than the box, so nothing was cut.
        RemoteImage(picture) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 18))
            default:
                appRaisedSurface.overlay { Image(systemName: "film").foregroundStyle(.secondary) }
                    .clipShape(RoundedRectangle(cornerRadius: 18))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 300)
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(appStroke, lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.38), radius: 18, y: 10)
    }
}

/// IOS-POC-35: whether the line playing has an episode on either side of the current one.
struct EpisodeSteps: Equatable {
    var previous = false
    var next = false
}

/// The persistent half of playback. Android reaches its player through a process-wide
/// `PlaybackService` (`HomeWebBridge.control`, `Server.get().getService()`); this is the same idea at
/// the smallest size that can answer `player.status` and obey `player.control` after the player
/// screen has been dismissed — which is the only time a WebHome page is on screen to ask.
///
/// One `AVPlayer` for the app's lifetime with items swapped into it, so no view has to observe a
/// changing player object. Everything else Android tracks — the playlist, the page-supplied title
/// and artwork, the repeat flag — is what `AVPlayer` has no concept of.
/// W-243 — the next episode's first seconds, fetched ahead (`NextEpisodeContent`) into a folder of
/// their own and served on loopback to either engine. At most one episode ahead, plus the one now
/// playing from its folder; every miss plays the pre-resolved address exactly as before.
@MainActor final class NextEpisodePrefetch {
    nonisolated static let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("next-episode-prefetch", isDirectory: true)
    nonisolated static let server = OfflineMediaServer(root: root)

    /// Whether an engine is opening a copy fetched ahead.
    nonisolated static func serves(_ url: URL) -> Bool {
        url.host == "127.0.0.1" && url.path.hasPrefix("/\(server.token)/")
    }
    /// Low Data Mode (`isConstrained`) is the one network that is not fetched ahead on (Manager #6199).
    private static let path = NWPathMonitor()
    #if DEBUG
    /// Simulator runs only: the Mac they run on may share a phone's hotspot, which it marks Low Data.
    private static let ignoresLowData = ProcessInfo.processInfo.environment["WEBHTV_PREFETCH_IGNORE_LOW_DATA"] != nil
    #else
    private static let ignoresLowData = false
    #endif

    private struct Ahead {
        let identity: PlaybackTargetIdentity
        let source: URL
        let folder: URL
        var local: URL?
        var seconds = 0.0
        let task: Task<Void, Never>
    }
    private var ahead: Ahead?
    private var playing: (source: URL, local: URL, folder: URL, seconds: Double)?
    /// Why the last handoff found nothing to play from, for its `started` line.
    private var miss = "notRequested"
    private var lastSkip: String?

    init() {
        Self.path.start(queue: .global(qos: .utility))
    }

    var aheadIdentity: PlaybackTargetIdentity? { ahead?.identity ?? warming?.identity }

    /// W-245 (§13): a spider proxy that answers whole episodes is warmed, not copied — asked for two
    /// bytes ahead, the script fetches the next episode into its own cache. `outcome` is nil while that
    /// runs, empty once it answered 200 or 206, else why it did not. `failed` is the status of a source
    /// that answered a 5xx twice (`NextEpisodeContent.warmVerdict`, W-253).
    private var warming: (identity: PlaybackTargetIdentity, source: URL, task: Task<Void, Never>, outcome: String?,
                          failed: Int?)?
    /// W-253: the address handed over that the warm-up already found failing, with that status.
    private var knownFailing: (source: URL, status: Int)?

    /// `currentURL` is the address the episode playing now was opened with.
    func begin(_ identity: PlaybackTargetIdentity, source: URL, headers: [String: String], startSeconds: Double,
               currentURL: URL?, episode: String) {
        drop()
        lastSkip = nil
        guard Self.ignoresLowData || !Self.path.currentPath.isConstrained else { return skipped("lowData", episode: episode) }
        if let skip = NextEpisodeContent.eligible(source) {
            // Only the next episode of an address this one was served as an MP4 through, so no other
            // spider proxy (DASH, YouTube) is asked for anything. A whole-MP4 script fetches all of it;
            // a ranged 206 MP4 script warms only the first 512 KB into `SpiderProxyServer`'s RAM (W-376).
            guard skip == .localProxy, SpiderProxyServer.serves(source), let currentURL
            else { return skipped(skip.reason, episode: episode) }
            if let bytes = SpiderProxyServer.shared.wholeMP4Bytes(of: currentURL) {
                guard bytes <= NextEpisodeContent.byteLimit else { return skipped("warm: over 20 MB", episode: episode) }
                return warm(identity, source: source, episode: episode)
            }
            guard SpiderProxyServer.shared.servesRangedMP4(currentURL) else {
                return skipped(skip.reason, episode: episode)
            }
            return warm(identity, source: source, episode: episode)
        }
        let folder = Self.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let began = ContinuousClock.now
        let task = Task { @MainActor [weak self] in
            do {
                let result = try await NextEpisodeContent.fetch(
                    source, headers: headers, startSeconds: startSeconds, into: folder,
                    using: OfflineHTTP.fetcher(origin: source, originalHeaders: headers))
                guard let base = await Self.server.start() else { throw NextEpisodeContent.Skip.failed("local server") }
                guard let self, self.ahead?.folder == folder else { return Self.remove(folder) }
                self.ahead?.local = base.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
                    .appendingPathComponent(result.entry)
                self.ahead?.seconds = result.seconds
                let milliseconds = Int((ContinuousClock.now - began) / .milliseconds(1))
                PlaybackSession.log.notice("[playback] content-prefetch \(episode, privacy: .public) \(result.segments) segments \(Int(result.seconds))s \(String(format: "%.1f", Double(result.bytes) / 1_048_576), privacy: .public)MB in \(milliseconds)ms")
            } catch {
                Self.remove(folder)
                guard !(error is CancellationError), let self, self.ahead?.folder == folder else { return }
                self.ahead = nil
                self.skipped((error as? NextEpisodeContent.Skip)?.reason ?? "failed: \(error.localizedDescription)",
                             episode: episode)
            }
        }
        ahead = Ahead(identity: identity, source: source, folder: folder, local: nil, task: task)
    }

    private func warm(_ identity: PlaybackTargetIdentity, source: URL, episode: String) {
        let began = ContinuousClock.now
        let task = Task { @MainActor [weak self] in
            var statuses = [Int?]()
            var verdict = NextEpisodeContent.WarmVerdict.unsure
            repeat {
                // W-253: the second ask, a few seconds after a 5xx, tells a cold cache from a source that is broken.
                if !statuses.isEmpty { try? await Task.sleep(for: .seconds(5)) }
                if Task.isCancelled { return }
                var request = URLRequest(url: source, timeoutInterval: 60)
                request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
                let outcome: String
                do {
                    let (_, response) = try await URLSession.shared.data(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode
                    statuses.append(status)
                    outcome = status.map { [200, 206].contains($0) ? "" : "HTTP \($0)" } ?? "no HTTP answer"
                } catch {
                    if Task.isCancelled { return }
                    statuses.append(nil)
                    outcome = error.localizedDescription
                }
                verdict = NextEpisodeContent.warmVerdict(statuses)
                guard let self, self.warming?.identity == identity else { return }
                self.warming?.outcome = outcome
                if case .failed(let status) = verdict { self.warming?.failed = status }
                let milliseconds = Int((ContinuousClock.now - began) / .milliseconds(1))
                PlaybackSession.log.notice("[playback] content-warm \(episode, privacy: .public) \(outcome.isEmpty ? "ok" : "failed: \(outcome)", privacy: .public) in \(milliseconds)ms (ask \(statuses.count), \(String(describing: verdict), privacy: .public))")
            } while verdict == .askAgain
        }
        warming = (identity, source, task, nil, nil)
    }

    /// Hands the fetched folder to the episode about to play when it was fetched for exactly it.
    /// Anything still downloading is a miss and stops: the handoff does not wait.
    /// `addressMiss` is why the pre-resolved address itself missed: its copy is not opened either.
    func take(_ identity: PlaybackTargetIdentity, addressMiss: String?) {
        defer { drop() }
        // The episode before is being replaced either way; left standing, its copy would make the
        // next `engineURL` report `otherAddress` instead of why this one missed (W-243 review C1).
        release()
        knownFailing = nil
        if let addressMiss { miss = "address \(addressMiss)"; return }
        if let warmed = warming, warmed.identity == identity {
            // Never waited for: the handoff goes on, and the script answers the player when it can.
            miss = warmed.outcome.map { $0.isEmpty ? "warm" : "warm failed: \($0)" } ?? "warm: stillRunning"
            if let status = warmed.failed {
                knownFailing = (warmed.source, status)
                miss = "warm failed twice: HTTP \(status)"
            }
            return
        }
        guard let held = ahead else { miss = lastSkip ?? "notRequested"; return }
        guard held.identity == identity else { miss = "identityChanged"; return }
        guard let local = held.local else { miss = "stillFetching"; return }
        playing = (held.source, local, held.folder, held.seconds)
        ahead = nil
        miss = "notRequested"
    }

    /// The address an engine should open for `url`: the local copy for the item it was fetched for,
    /// or nil to open `url` itself, and how many seconds the copy holds. Another item lets the
    /// previous folder go.
    func engineURL(for url: URL, external: Bool) -> (url: URL?, note: String, seconds: Double) {
        knownFailing = nil
        guard let playing, playing.source == url else {
            // A copy handed over for another address: the quality chosen at the switch differed.
            let why = self.playing == nil ? miss : "otherAddress"
            release()
            miss = "notRequested"
            return (nil, why.hasPrefix("warm") ? why : "miss: \(why)", 0)
        }
        // A TV handed 127.0.0.1 would look for the stream on itself (W-242 §11.3).
        return external ? (nil, "miss: airplay", 0) : (playing.local, "hit", playing.seconds)
    }

    /// W-253: the status `url` failed with twice while warming, when it is the address just handed
    /// over — asked before `engineURL`, which forgets it.
    func knownFailure(for url: URL) -> Int? {
        knownFailing.flatMap { $0.source == url ? $0.status : nil }
    }

    /// Stops and deletes what was fetched ahead. The folder an item is playing from stays.
    func drop() {
        warming?.task.cancel()
        warming = nil
        guard let held = ahead else { return }
        held.task.cancel()
        Self.remove(held.folder)
        ahead = nil
    }

    /// The player closed: nothing is playing from a folder any more.
    func dropAll() {
        drop()
        release()
    }

    private func release() {
        if let folder = playing?.folder { Self.remove(folder) }
        playing = nil
    }

    private func skipped(_ reason: String, episode: String) {
        lastSkip = reason
        PlaybackSession.log.notice("[playback] content-prefetch \(episode, privacy: .public) skipped: \(reason, privacy: .public)")
    }

    private static func remove(_ folder: URL) { try? FileManager.default.removeItem(at: folder) }
}

@MainActor final class PlaybackSession {
    static let shared = PlaybackSession()

    let player = AVPlayer()
    private var items = [WebHomeBridge.PlaybackItem]()
    private var index = 0
    private var title = ""
    private var artwork = ""
    private var url = ""
    private var looping = false
    /// Request headers for whatever is loaded now. Cleared by every `open`, because they belong to
    /// the source that resolved the URL and mean nothing for the next one.
    private var headers = [String: String]()
    /// IOS-POC-45H: the subtitles the source listed with this item, set and cleared with `headers`.
    private var sourceSubtitles = [SourceSubtitle]()
    private var started = false
    /// Resolves an episode the page kept for itself. Set while a WebHome page owns the web view.
    var resolveEpisode: ((String) async -> URL?)?

    /// What to play when this item ends and the session has no playlist of its own (IOS-POC-14).
    ///
    /// The app's own path opens **one** resolved address — a site's episode needs a `playerContent`
    /// call and possibly a sniff to become a URL, so a whole season cannot be handed over up front.
    /// The detail screen owns the episode list and the resolving, and answers here: `true` when it
    /// started the next one, `false` when there was none. Nil means the caller never had a list,
    /// which is the WebHome bridge's inline playlist and the bare-URL paths.
    var advance: (() async -> Bool)?

    /// How the presenting view closes the player once nothing is left to play.
    var onPlaylistFinished: (() -> Void)?
    /// IOS-POC-59 U3: the live screen's own "this line started / failed" slot; `onFailure` belongs to PlayerView.
    var lineObserver: ((LiveLineEvent) -> Void)?
    /// W-263: the VOD detail screen's slot, told when the episode started or finally failed — after
    /// the engine fallback, the live re-resolve and W-253's give-up — so it can try the next line.
    /// Kept apart from `lineObserver`, whose presence turns on the live startup budget.
    var vodLineObserver: ((LiveLineEvent) -> Void)?
    /// W-263: shows a line-switch notice with a way to stop switching; set by `PlayerView`.
    var onLineSwitch: ((String, @escaping () -> Void) -> Void)?
    /// IOS-POC-59 U3 (Manager #2158 B3-1): the next `load` opens on the global default engine — once, then cleared,
    /// so a later item (the next of an inline playlist) keeps the session's engine as before.
    private var freshEngineOnce = false

    /// IOS-POC-35: the control bar's 上一集／下一集. The detail screen owns it for the reason it owns
    /// `advance` — it holds the episode list and the resolving — and answers `true` once it started
    /// the episode. Nil for a playback with no list (the WebHome bridge's, a bare URL): no buttons.
    var episodeStepper: ((_ forward: Bool) async -> Bool)?
    /// Whether the line has an episode before and after the one playing, as the detail screen last
    /// said. Read by the player's quarter-second tick; a plain class publishes nothing.
    var episodeSteps = EpisodeSteps()
    /// A step in flight: both buttons wait for it, so two taps cannot start two episodes.
    private(set) var steppingEpisode = false

    /// The control bar's 上一集／下一集. What was watched is written first, as Android's
    /// `updatePlaybackHistoryPosition()` is, then the detail screen starts the neighbour from its
    /// beginning. A neighbour that cannot be resolved leaves this episode playing and says so.
    func stepEpisode(forward: Bool) {
        guard let episodeStepper, !steppingEpisode else { return }
        steppingEpisode = true
        Task { @MainActor in
            await persist()
            reportCompletion(ended: false)
            // W-374: a prefetch still running gets a short while, then is cancelled and the episode
            // resolves live — `take` then finds nothing, and a late answer is not stored.
            if forward { _ = await PlaybackPrefetchGate.awaitPrefetch(prefetchTask) }
            let started = await episodeStepper(forward)
            steppingEpisode = false
            if !started { onNotice?(forward ? "下一集無法播放" : "上一集無法播放") }
        }
    }

    /// What this playback writes into the watch history, with the position kept up to date. Nil for
    /// a path that names no title: `player.playUrl` and an inline vod both hand over bare media.
    ///
    /// Readable since IOS-POC-5S-2 so the player's opening/ending controls can show what this title
    /// is already set to. The setter stays private: `setOpening`/`setEnding` below are the only ways
    /// in, because they clamp and persist.
    private(set) var record: WatchHistory?
    /// W-350: when the titled playback `record` belongs to was opened. Saves carry it, so a row the
    /// viewer deletes afterwards is not written back by this playback (the sampler, a background
    /// save of the closed-but-loaded item, PiP); opening the title again starts a new one.
    private var recordOpenedAt = Date.distantPast
    /// Where to resume to, consumed by the next `load`. Resolved before playback starts so the item
    /// is never created twice or seeked after it is already running.
    private var resumeTo: Double?
    /// Whether the last sample was already past the viewer's ending, so the handoff fires once per
    /// crossing rather than once every five seconds while the advance resolves.
    private var endingReached = false
    /// IOS-POC-36: the viewer's ending and the real end of one item hand over once between them.
    private var endGate = PlaybackEndGate()
    /// IOS-POC-48: this item was measured near its end by this playback's own `persist()` — not a
    /// position carried over from an earlier viewing of the same episode — and its completion has
    /// been reported. Both reset with every `open`.
    private var measuredNearEnd = false
    private var completionReported = false
    private var sampler: Task<Void, Never>?
    /// The playback speed the viewer chose, carried across an episode change **of the same title**
    /// (IOS-POC-14A, narrowed at the user's request in IOS-POC-14B).
    ///
    /// **Why the last non-zero `rate` and not `defaultRate`.** Measured on 2026-09-22:
    /// `defaultRate` survives `replaceCurrentItem` and `play()` honours it, so if AVKit's speed menu
    /// set that property the speed would already carry over — and the viewer reported that it does
    /// not. So the chosen speed is only ever visible as `rate` while something is playing, and the
    /// end of an episode has already put that back to zero by the time the next one is asked for.
    /// Observing it is the only place the value can be caught.
    private var chosenRate: Float = 1
    private var rateObserver: NSKeyValueObservation?

    // MARK: IOS-POC-15 — what the network is doing, and what was done about it

    /// The state model. Reset with every item, because none of one stream's evidence applies to
    /// the next one.
    private var network = PlaybackNetworkMonitor()
    /// The last policy written to the item, so an unchanged one is not written again every tick.
    private var appliedPolicy: PlaybackBufferPolicy?
    /// How many variants the current asset really offers. Zero until `AVURLAsset` answers, which is
    /// the conservative reading: no resolution ceiling may be applied.
    private var variantCount = 0
    /// Stalls on the current item, from `AVPlayerItem.playbackStalledNotification` — the platform's
    /// own signal rather than anything inferred from the buffer.
    private var stalls = 0
    /// IOS-POC-27B: sampler ticks on this item, so the buffer line is written every thirtieth second.
    private var bufferReportTicks = 0
    /// Whether the next episode has already been asked for on this item. One per item is the whole
    /// of IOS-POC-15C's "pre-resolve **one**".
    private var prefetchRequested = false

    /// How long the last episode-to-address resolution took. Kept so the diagnostics can say the
    /// viewer was waiting on `playerContent`/probe/sniff rather than on the network.
    ///
    /// **Consumed by the first reading that uses it**, rather than held: it describes how this
    /// episode started, so once the first state transition has reported it the number has said
    /// everything it can. Left standing it would still be claiming, twenty minutes in, that a slow
    /// `playerContent` is what the buffer is short of — and it would leak into the bridge's bare-URL
    /// playback, which never sets one.
    private var lastResolutionSeconds: Double?

    /// Resolves the next episode in the background and keeps the result. Set by the screen that owns
    /// the episode list, alongside `advance`, and nil for every path that has no list.
    ///
    /// It answers nothing: a prefetch that fails is an optimization miss, and `advance` still
    /// resolves normally when the episode actually ends.
    var prefetchNext: (resolve: () async -> Void, directNextURL: () -> URL?)?

    /// The pre-resolved next episode itself (IOS-POC-15C), held **here** since IOS-POC-15D.
    ///
    /// It used to live in the detail screen's view state, out of reach of the things that must be
    /// able to drop it — the control bar's quality menu above all. The session still knows nothing
    /// about sites, lines or how an episode becomes a URL: the identity is opaque to it, and the
    /// detail screen is still the only thing that builds one, resolves one or takes one.
    var prefetch = PlaybackTargetPrefetch() {
        // W-243: what was fetched ahead goes with the address it was fetched for — a hand-picked
        // episode, another line or quality, a closed player, a stale address.
        didSet { if let held = nextContent.aheadIdentity, prefetch.miss(for: held) != nil { nextContent.drop() } }
    }
    /// W-243: the next episode's first seconds, fetched once `prefetch` holds its address.
    let nextContent = NextEpisodePrefetch()
    /// `hit` or `miss: <why>` for the item loading now, for its `started` line.
    private var contentNote = ""
    /// Resolves the episode just opened again, live, if its pre-resolved address turns out not to
    /// play (IOS-POC-15D). Set only by an open that used a prefetched target; spent on the first
    /// unrecoverable failure, and dropped once playback actually starts — after that a failure is
    /// the stream's, and re-opening the episode from the start would be wrong.
    private var retryWithoutPrefetch: (() async -> Bool)?
    /// W-335: resolves the open episode's address again, as reopening it from the detail page would.
    /// Used on the return from a suspension with the player paused, when the old address may be gone:
    /// a loopback server iOS closed (the spider proxy's, a script's own), or a signed link that expired.
    private var resolveAgain: (() async -> PlaybackTarget?)?
    /// W-243 C3: the position up to which an item playing from a fetched copy keeps that retry, and
    /// when that window closes on the clock — mpv reports no position for a stream it ended.
    private var copyRetryUntil: Double?
    private var copyRetryDeadline: ContinuousClock.Instant?
    /// The address the item playing now was opened with (the source's own, never a fetched copy).
    var currentAddress: URL? { URL(string: url) }
    /// W-243 C3: where the item the retry replaces had got to.
    private var retryResumeSeconds: Double?
    /// A hand-picked episode is not the retried one and must not start where that one failed.
    func forgetRetryPosition() { retryResumeSeconds = nil }
    /// W-263: where the failed item got to, for the same episode on another line; nil when it never
    /// started — W-253 gives up before the engine opens, so the router still holds the item before.
    /// An engine that failed to open after a fallback reads 0, so the position it was handed counts.
    func lineSwitchPosition() -> Double? {
        guard startupMilliseconds != nil else { return nil }
        let position = max(lastPlayhead, router.request?.startSeconds ?? 0)
        return position > 0 ? position : nil
    }
    /// W-263: the next open starts at `seconds` (nil: the usual resume).
    func resumeNextOpen(at seconds: Double?) { retryResumeSeconds = seconds }

    /// The `[playback]` diagnostics (IOS-POC-15D). `Logger`, not `print`: a SideStore Release build
    /// has no debugger attached, and stdout goes nowhere there, while the unified log reaches
    /// Console.app on a Mac the phone is connected to. `.public` because every value in these lines
    /// is a timing, a count, a bitrate, an episode label, an engine or AVFoundation status, a waiting
    /// reason or an error domain and code — or, since IOS-POC-27A, something passed through
    /// `PlaybackLogRedaction`: a media address only as host and extension, and an error-log comment
    /// flattened to one line and cut to 80 characters, not otherwise redacted. Redacted numbers
    /// would measure nothing.
    static let log = Logger(subsystem: "com.webhtv.ios.poc", category: "playback")

    // IOS-POC-15D: what one item did, reported once when it is replaced or closed.
    /// W-204: also the player's top-row title — every path, the next episode included, loads through here.
    private(set) var itemTitle = ""
    private var loadedAt: ContinuousClock.Instant?
    private var startupMilliseconds: Int?
    /// W-243: when the engine stopped preparing — the native item ready to play, mpv's file loaded —
    /// so a slow start can be split into opening the stream and buffering it. 100 ms resolution.
    private var readyMilliseconds: Int?
    private var startupWatch: Task<Void, Never>?
    private var handoffWatch: Task<Void, Never>?
    /// When the engine now under the item was handed it (IOS-POC-17F): the open, or the last engine
    /// change — so an engine the viewer just picked gets its own timeout. Since IOS-POC-27A it counts
    /// only the time the viewer means it to play (`PlaybackStartupWatch`).
    private var startupClock = PlaybackStartupWatch()
    /// The zero the startup watch's seconds are counted from.
    private let clockOrigin = ContinuousClock.now
    private var monotonicSeconds: Double { (ContinuousClock.now - clockOrigin) / .seconds(1) }
    /// The prefetch in flight, so the handoff can wait for it instead of racing it.
    private var prefetchTask: Task<Void, Never>?
    /// How this item became an address. The detail screen reports it just *before* opening the
    /// item, so it waits in `nextResolution` until `load` has reported the item it replaces.
    private var resolution = ""
    private var nextResolution = ""
    private var worstState = PlaybackNetworkState.normal
    private var droppedFrames = 0
    private var limitSamples = [PlaybackLimit: Int]()

    private init() {
        // IOS-POC-15A. Stated rather than inherited: the player may wait for enough media to play
        // through, which is the behaviour every source here wants. `preferredForwardBufferDuration`
        // is deliberately **not** set at this point — see `load`.
        player.automaticallyWaitsToMinimizeStalling = true
        NotificationCenter.default.addObserver(
            forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main
        ) { note in
            // Only the item playing now (IOS-POC-15D). A stall the outgoing item posts can land after
            // the next one has reset the count, and would drop a fresh item straight to `poor`.
            // Its identity crosses to the main actor, not the item, which is not `Sendable`.
            let stalled = (note.object as AnyObject?).map(ObjectIdentifier.init)
            Task { @MainActor in
                let session = PlaybackSession.shared
                guard stalled == session.player.currentItem.map(ObjectIdentifier.init) else { return }
                session.stalls += 1
            }
        }
        rateObserver = player.observe(\.rate, options: [.new]) { player, _ in
            let rate = player.rate
            Task { @MainActor in
                if rate > 0 { PlaybackSession.shared.chosenRate = rate }
                // IOS-POC-36.2: AVKit's window and the lock screen play and pause AVPlayer without
                // the session.
                PlaybackSession.shared.noteBackgroundEligibilityChanged()
            }
        }
        // The 5-second sampler cannot be relied on for the last few seconds before the app is
        // suspended, and those are the ones a viewer notices losing.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                PlaybackSession.shared.noteEnteredBackground()
                await PlaybackSession.shared.persist()
            }
        }
        // IOS-POC-23: the return from the background.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in PlaybackSession.shared.noteBecameActive() }
        }
        // IOS-POC-24: a call, Siri or another app's audio interrupting the session silences mpv's
        // audio unit without pausing mpv, which would go on reading as playing with its picture
        // frozen. AVPlayer pauses itself. Pausing here too makes the next play activate the session
        // and restart the audio unit.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let resume = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            Task { @MainActor in
                let session = PlaybackSession.shared
                // IOS-POC-36: a pause like the viewer's, so a fallback after it stays paused too.
                // Ending an interruption resumes nothing (IOS-POC-24-3, as AVPlayer does).
                Self.log.notice("[audio] interruption \(type == .began ? "began" : "ended", privacy: .public) on \(session.engineKind.shortName, privacy: .public) shouldResume=\(resume)")
                if type == .began { session.control("pause") }
            }
        }
        // IOS-POC-17. The engines sit under this session, not beside it: everything above — the
        // record, resume, the ending, auto-next, the prefetch — stays here and asks `engine`.
        // The end-of-item observer that used to be registered here lives in `AVPlayerEngine` now,
        // so an ended item reaches `finished()` the same way whichever engine played it.
        // Both engines in every build, at the user's decision on 2026-09-23 (IOS-POC-17E). What
        // guards a viewer from a black screen is `MPVEngine`'s first-frame watchdog: a file that
        // loads without a frame is a capability failure, and the router hands it back to AVPlayer.
        router = PlayerRouter(globalDefault: PlaybackEnginePreference().globalDefaultEngine) { [unowned self] kind in
            kind == .native ? AVPlayerEngine(session: self) as PlaybackEngine : MPVEngine()
        }
        router.onEnded = { [weak self] in self?.finished(reason: "end") }
        router.onEngineChange = { [weak self] kind in
            guard let self else { return }
            // IOS-POC-26: where the engine taking over was asked to start, and how precisely.
            if let request = self.router.request {
                Self.log.notice("[playback] \(self.itemTitle, privacy: .public) on \(kind.shortName, privacy: .public) from \(request.startSeconds)s exact=\(request.exactStart ? "yes" : "no", privacy: .public) autoplay=\(request.autoplay ? "yes" : "no", privacy: .public) reason=\(self.router.switchReason, privacy: .public)")
            }
            self.startupClock.restart(at: self.monotonicSeconds)
            // Only once the item has started: before that, `watchStartup` reports the start.
            if self.router.switchReason != "open", self.startupMilliseconds != nil {
                self.watchHandoff(to: kind)
            }
            // IOS-POC-25: which ads were skipped belongs to the engine that skipped them.
            self.adSkip.engineReloaded()
            // Track ids belong to one engine adapter; the other engine's would match nothing.
            self.tracksToRestore = nil
            // W-154: the audio language does cross over, on a switch of this item (the viewer's, a
            // fallback, a startup timeout); a new item ("open") starts on its own default.
            self.audioLanguageToCarry = self.router.switchReason == "open" ? nil
                : self.mediaSelection.audio?.selectedOption?.language ?? self.audioLanguageToCarry
            // W-159: so does the embedded subtitle, or 「關閉」, for 20 s once the new engine plays (`carrySubtitle`). A
            // switch made while one is still being carried keeps it: the engine in between only showed its own default.
            if self.router.switchReason == "open" {
                self.subtitleToCarry = nil
            } else if let carry = self.subtitleToCarry.flatMap({ pending in
                          pending.until.map { ContinuousClock.now < $0 } ?? true ? pending.carry : nil })
                        ?? PlaybackSubtitleCarry(self.mediaSelection.subtitle) {
                // Only a carry still being held survives; an expired one, never cleared while no list came, does not.
                self.subtitleToCarry = (carry, nil)
            }
            self.mediaSelection = PlaybackMediaSelection()
            self.onMediaSelectionChange?(self.mediaSelection)
            self.onEngineChange?(kind)
        }
        router.onMediaSelectionChange = { [weak self] selection in
            guard let self else { return }
            self.mediaSelection = selection
            self.onMediaSelectionChange?(selection)
            self.restoreTracksAfterReload(selection)
            self.carryAudioLanguage(selection)
            self.carrySubtitle(selection)
        }
        // IOS-POC-45: a downloaded subtitle goes to the router, which hands it to whichever engine
        // plays now and to every engine that takes over; an ended subtitle session empties it.
        onlineSubtitles.onAttachmentsChange = { [weak self] subtitles, selected in
            guard let self else { return }
            self.router.setExternalSubtitles(subtitles, selectedID: selected)
            guard let selected, let subtitle = subtitles.first(where: { $0.id == selected }) else { return }
            Self.log.notice("[subtitle] applied \(subtitle.title, privacy: .public) on \(self.engineKind.shortName, privacy: .public)")
            self.onNotice?("已套用線上字幕：\(subtitle.title)")
            self.onOnlineSubtitleApplied?()
        }
        // IOS-POC-45H: one of the source's own subtitles arrived. Shown only when it is the
        // source's default and the viewer has not picked one; otherwise whatever shows now stays.
        onlineSubtitles.onSourceAttachmentsChange = { [weak self] subtitles, shown in
            guard let self else { return }
            self.router.setExternalSubtitles(subtitles, selectedID: shown ?? self.router.selectedExternalSubtitleID)
            if shown != nil {
                Self.log.notice("[subtitle] source default shown on \(self.engineKind.shortName, privacy: .public)")
            }
        }
        // W-243 review C3: a copy's source address that expired before the switch fails only once
        // the player reaches past the copy, after the start; the retry the start used to get runs
        // then instead of an engine fallback that would fail the same way.
        router.recoversFailure = { [weak self] failure in
            guard let self, let until = self.copyRetryUntil else { return false }
            switch NextEpisodeContent.copyFailure(failure, position: self.engine?.currentTime ?? 0, until: until,
                                                  started: self.startupMilliseconds != nil) {
            case .recover: return self.recoverCopy(failure)
            case .dropRetry: self.dropCopyRetry(); return false
            case .keep: return false
            }
        }
        router.onUnrecoverable = { [weak self] failure in
            guard let self else { return }
            // A pre-resolved address that does not play is an optimization miss, not the episode's
            // failure (IOS-POC-15D): resolve it again, live, once — and show the failure only if that
            // does not produce a playback either.
            guard let retry = self.retryWithoutPrefetch else {
                self.notePlayHealth(succeeded: false)
                self.onFailure?(failure)
                self.lineObserver?(.failed)
                self.vodLineObserver?(.failed)
                return
            }
            self.retryWithoutPrefetch = nil
            Self.log.notice("[playback] prefetched address failed (\(failure.message, privacy: .public)) — resolving live")
            Task { @MainActor in
                if await retry() == false {
                    self.notePlayHealth(succeeded: false)
                    self.onFailure?(failure)
                    self.lineObserver?(.failed)
                    self.vodLineObserver?(.failed)
                }
            }
        }
    }

    // MARK: - IOS-POC-17: the engine under the session

    private(set) var router: PlayerRouter!

    // MARK: IOS-POC-23 — paused, suspended, reloaded

    private var pausedBackground = PausedBackgroundReload()
    /// Beats while a paused player is in the background, so a suspension shows up as a gap.
    private var heartbeat: Task<Void, Never>?
    /// The embedded tracks from before a reload, selected again once the reloaded item lists its own.
    private var tracksToRestore: PlaybackMediaSelection?
    /// W-154: the audio language selected before an engine switch, chosen again once the engine
    /// taking over lists its own tracks.
    private var audioLanguageToCarry: String?
    /// W-159: the embedded subtitle (or 「關閉」) from before an engine switch, and until when it is held — counted from
    /// the new engine's first moment of playing, so a switch made while paused still carries when play is pressed.
    private var subtitleToCarry: (carry: PlaybackSubtitleCarry, until: ContinuousClock.Instant?)?
    /// Kept by the player screen: AVKit or MPV has the video in a Picture in Picture window.
    /// IOS-POC-36.2: set by each window's own start and stop too, because a window closed with the
    /// app in the background is judged right then, and SwiftUI's `onChange` promises no moment.
    var pictureInPictureActive = false {
        didSet { if pictureInPictureActive != oldValue { noteBackgroundEligibilityChanged() } }
    }

    /// The player screen's hooks: which engine is drawing, and a failure to show — nil once a new
    /// item has replaced the one that failed (IOS-POC-36.3).
    var onEngineChange: ((PlaybackEngineKind) -> Void)?
    var onFailure: ((PlaybackFailure?) -> Void)?

    /// IOS-POC-41B: the site the opened item belongs to, until its start or failure is recorded —
    /// Android's `beginPlayHealth`/`recordPlayHealth`. A bridge URL has no watch record, so no site.
    private var playHealth: (siteID: Site.ID, source: String)?

    private func notePlayHealth(succeeded: Bool) {
        guard let playHealth else { return }
        self.playHealth = nil
        Task { await SiteHealthStore.shared.record(.play, succeeded: succeeded, siteID: playHealth.siteID,
                                                   source: playHealth.source) }
    }
    /// IOS-POC-27A: a short message the player screen shows for a few seconds — why a start was
    /// handed to the other engine.
    var onNotice: ((String) -> Void)?
    var onMediaSelectionChange: ((PlaybackMediaSelection) -> Void)?
    private(set) var mediaSelection = PlaybackMediaSelection()

    var engine: PlaybackEngine? { router.engine }
    /// The engine actually playing — what the control bar shows, never the configured default.
    var engineKind: PlaybackEngineKind { router.selection.currentSessionEngine }
    var globalDefaultEngine: PlaybackEngineKind { router.selection.globalDefaultEngine }
    /// IOS-POC-27A: whether the viewer means it to play — also while it waits for data, which
    /// `isPlaying` does not count. A switch or a quality change mid-stall used to arrive paused.
    private var intendsToPlay: Bool { (engine?.rate ?? 0) != 0 }
    /// IOS-POC-27A: what the bar's play/pause button and the spinner show.
    var activity: PlaybackActivity {
        PlaybackActivity(state: engine?.state ?? .idle, rate: engine?.rate ?? 0,
                         failed: router.failure != nil)
    }
    /// The control bar's switch: this session only, playing or paused as the viewer left it.
    func selectEngine(_ kind: PlaybackEngineKind) { router.select(kind, playing: intendsToPlay) }

    /// IOS-POC-22 — AVPlayer cannot play this item at the viewer's speed (2.5× or 3× on an item
    /// that cannot fast-forward): MPV takes it over for the rest of this session through the same
    /// hand-off as the control bar's switch — same target, episode, line and quality, where the
    /// viewer is, at that speed, playing or paused as they left it. No buffer can make AVPlayer do
    /// it (`PlaybackRateSupport`).
    func nativeCannotPlayRate(playing: Bool) {
        guard engineKind == .native, router.select(.mpv, playing: playing) else { return }
        Self.log.notice("[playback] \(self.itemTitle, privacy: .public) at \(self.chosenRate)× — AVPlayer cannot play above 2× on this item; moved to MPV")
    }
    func refreshMediaSelection() async -> PlaybackMediaSelection {
        let selection = await engine?.mediaSelection() ?? PlaybackMediaSelection()
        mediaSelection = selection
        return selection
    }

    /// Through the router, so an online subtitle chosen here is also the next engine's (IOS-POC-45).
    func selectMedia(_ kind: PlaybackMediaKind, id: String) async {
        // W-159: a subtitle the viewer picks is theirs; a carried one must not replace it.
        if kind == .subtitle { subtitleToCarry = nil }
        await router.selectMedia(kind, id: id)
    }

    // MARK: - IOS-POC-45: online subtitles

    /// One subtitle session per video: begun or kept by `load`, ended by the player screen closing
    /// (`endOnlineSubtitles`) or the bridge's stop. Search, download and the session folder are
    /// all `WebHTVCore`'s; this only reports the boundaries and hands files to the router.
    /// IOS-POC-45C: the API providers read the viewer's keys from the Keychain at each new video.
    let onlineSubtitles = OnlineSubtitleCoordinator(providers: { OnlineSubtitleProviders.make() })
    /// The player screen's hooks: the panel's session changed (a new video), and a chosen file
    /// was handed to the engine.
    var onOnlineSubtitlesChange: ((OnlineSubtitleSession?) -> Void)?
    var onOnlineSubtitleApplied: (() -> Void)?
    /// W-204: a new item loaded under this title.
    var onTitleChange: ((String) -> Void)?

    /// The cues the AVPlayer overlay draws now; nil under MPV, which draws its own.
    var nativeOnlineSubtitleCues: SubtitleCues? { (engine as? AVPlayerEngine)?.activeExternalCues }

    /// IOS-POC-45B: 時間軸校正 for this video's subtitles, seconds; positive shows them later.
    var subtitleDelay: Double { router.subtitleDelay }

    func setSubtitleDelay(_ seconds: Double) {
        router.setSubtitleDelay(seconds)
        logSubtitleTiming("delay")
    }

    /// IOS-POC-45E: the clock a downloaded subtitle is looked up on (`.none` when it is not
    /// mapped), every ad the plan found for this item, and the viewer's switch.
    var subtitleClock: SubtitleAdClock { router.activeSubtitleClock }
    var subtitleAds: SubtitleAdClock { router.subtitleClock }
    var subtitleAdMapping: Bool { router.subtitleAdMapping }

    func setSubtitleAdMapping(_ enabled: Bool) {
        router.setSubtitleAdMapping(enabled)
        logSubtitleTiming(enabled ? "ads-on" : "ads-off")
    }

    /// The downloaded file on screen, for 對齊上一句／下一句; nil for an embedded track.
    private var selectedOnlineCues: SubtitleCues? {
        router.externalSubtitles.first { $0.id == router.selectedExternalSubtitleID }?.cues
    }
    var canAlignSubtitle: Bool { selectedOnlineCues != nil }

    /// Makes the previous or the next line start now. False inside an ad (no programme time) or
    /// with no line that way.
    @discardableResult
    func alignSubtitle(next: Bool) -> Bool {
        guard let cues = selectedOnlineCues, let content = subtitleClock.contentTime(at: position),
              let aligned = SubtitleDelay.aligned(cues, contentTime: content, delay: subtitleDelay, next: next)
        else { return false }
        router.setSubtitleDelay(aligned)
        logSubtitleTiming(next ? "align-next" : "align-previous")
        return true
    }

    /// Numbers only, never a line's text.
    private func logSubtitleTiming(_ what: String) {
        let position = self.position
        let clock = subtitleClock
        let content = clock.contentTime(at: position).map { String(format: "%.1f", $0) } ?? "in-ad"
        Self.log.notice("[subtitle] \(what, privacy: .public) \(SubtitleDelay.label(self.router.subtitleDelay), privacy: .public) on \(self.engineKind.shortName, privacy: .public) at \(String(format: "%.1f", position), privacy: .public)s content \(content, privacy: .public)s adBefore \(String(format: "%.1f", clock.adSeconds(before: position)), privacy: .public)s engineDelay \(String(format: "%.1f", self.router.effectiveSubtitleTiming(at: position).delay), privacy: .public)s")
    }

    /// The item's ads as a subtitle clock, when the engine's time is the plan's. Left as it is while
    /// the engine has not opened the item yet (an engine switch): its zero duration would clear
    /// and then restore the clock, rebasing the viewer's value twice for nothing.
    private func syncSubtitleClock(_ engine: PlaybackEngine) {
        guard engine.duration > 0 else { return }
        let clock = adSkip.subtitleTimeline(engine: engine.kind, duration: engine.duration)
            .map(SubtitleAdClock.init) ?? .none
        guard clock != router.subtitleClock else { return }
        router.setSubtitleClock(clock)
        Self.log.notice("[subtitle] clock \(clock.isEmpty ? "off" : "on", privacy: .public) \(engine.kind.shortName, privacy: .public) ads=\(clock.count) adTotal=\(String(format: "%.1f", clock.totalSeconds), privacy: .public)s reason=\(clock.isEmpty ? (self.adSkip.suspensionReason ?? "no-plan-or-duration-mismatch") : "plan", privacy: .public)")
    }

    /// The player screen closed, or the bridge stopped playback: this video's downloads are deleted.
    /// Called the moment the screen goes, not after `persist()`, so a video opened right after can
    /// never have its own new session ended by the old screen's close.
    func endOnlineSubtitles() {
        onlineSubtitles.playbackClosed()
        onOnlineSubtitlesChange?(nil)
    }

    // MARK: - IOS-POC-47: a downloaded episode

    /// The downloaded episode being opened or played, if any: its address is on this device, the
    /// same for both engines (`OfflinePlaybackResolver`).
    private(set) var offlineSource: OfflinePlaybackSource?
    /// When it counts as watched and when it may be auto-deleted: a real end, then the release.
    private var offlineCompletion = OfflineCompletionPolicy()
    /// The manager calls, one after another: "watched" lands before "released".
    private var offlineEvents: Task<Void, Never>?

    /// A downloaded episode: one local address, no headers, the device's own subtitle files, and a
    /// quality menu of one entry. `history` is the same record online playback writes.
    func open(offline source: OfflinePlaybackSource, title: String, artwork: String = "", history: WatchHistory?,
              resuming: Bool = true) {
        let target = OfflinePlaybackResolver.target(for: source, engine: engineKind) ?? PlaybackTarget(url: source.url)
        open(url: source.url, title: title, artwork: artwork, history: history, resuming: resuming,
             quality: PlaybackQualityChoice(target: target, preferred: ""), offline: source)
    }

    /// Hands the policy's decisions to the manager, in order.
    private func applyOffline(_ decisions: [OfflineCompletionPolicy.Decision]) {
        guard !decisions.isEmpty else { return }
        let previous = offlineEvents
        let engine = engineKind.shortName
        offlineEvents = Task { @MainActor in
            await previous?.value
            for decision in decisions {
                switch decision {
                case .markWatched(let id):
                    Self.log.notice("[offline] \(String(id.prefix(8)), privacy: .public) ended on \(engine, privacy: .public)")
                    await OfflineDownloads.manager.playbackEnded(id)
                case .released(let id):
                    // mpv closes its file on its own queue after the load or teardown that let it go.
                    try? await Task.sleep(for: .seconds(1))
                    await OfflineDownloads.manager.playbackReleased(id)
                }
            }
        }
    }

    /// The settings page's choice, stored for the next session.
    func setGlobalDefaultEngine(_ kind: PlaybackEngineKind) {
        PlaybackEnginePreference().setGlobalDefaultEngine(kind)
        router.setGlobalDefault(kind)
    }
    /// The player screen closed: the session override ends.
    func closePlayer() {
        // A closed live player hears nothing more, whatever closed it.
        lineObserver = nil
        vodLineObserver = nil
        // IOS-POC-48: closed in the final credits is finished too; the view persisted the position first.
        reportCompletion(ended: false)
        favoriteLibrary.playerClosed()
        // A retry belongs to a player that is open; a late failure after closing must not reopen it.
        retryWithoutPrefetch = nil
        resolveAgain = nil
        nextContent.dropAll()
        reportItem()
        // IOS-POC-47: a downloaded episode that really ended is unloaded, so the player lets go of it
        // and an armed auto-delete can run. Any other item stays loaded and paused, as it always did.
        let offline = offlineCompletion.closed()
        if offline.unload {
            sampler?.cancel()
            adWatch?.cancel()
            router.stop()
            started = false
            offlineSource = nil
        }
        applyOffline(offline.decisions)
        router.endSession()
    }

    /// Seconds, from whichever engine is playing. Zero when nothing is loaded.
    ///
    /// IOS-POC-36 (IOS-POC-26 RC4): while the engine just handed the item has reported nothing yet
    /// — no position and no runtime — where it was asked to start. The bar read 0:00 there, and a
    /// ±10 s pressed then seeked from 0. A viewer's own seek to 0:00 has a runtime, and reads 0.
    var position: Double {
        guard let engine else { return 0 }
        let reported = engine.currentTime
        return reported > 0 || engine.duration > 0 ? reported : router.request?.startSeconds ?? 0
    }
    var duration: Double { engine?.duration ?? 0 }
    var isPlaying: Bool { engine?.isPlaying ?? false }
    var bufferedUntil: Double? { engine?.bufferedUntil }
    var volume: Float {
        get { engine?.volume ?? 1 }
        set { engine?.volume = newValue }
    }

    /// One media URL: the CMS path, `player.playUrl`, and an episode picked in `VodView`.
    /// The item carries no name: the caller's title already names the episode, and `status()`
    /// appends the item name, which would otherwise report it twice.
    /// `resuming` is false when the caller is starting the **next** episode rather than reopening a
    /// title (IOS-POC-14). One record covers a whole title — `WatchHistory.key` is site plus vod,
    /// not the episode — so resuming there would seek the new episode to where the previous one
    /// stopped. The near-ending rule usually hides that; a source with no duration would not.
    func open(url: URL, headers: [String: String] = [:], sourceSubtitles: [SourceSubtitle] = [], title: String,
              artwork: String = "", history: WatchHistory? = nil, resuming: Bool = true,
              quality: PlaybackQualityChoice? = nil, retry: (() async -> Bool)? = nil,
              offline: OfflinePlaybackSource? = nil, rate: Float? = nil, freshEngine: Bool = false,
              resolveAgain: (() async -> PlaybackTarget?)? = nil) {
        self.quality = quality
        freshEngineOnce = freshEngine
        offlineSource = offline
        retryWithoutPrefetch = retry
        self.resolveAgain = resolveAgain
        measuredNearEnd = false
        completionReported = false
        favoriteLibrary.playerOpened()
        // The chosen speed belongs to the **title**, not to the app session (IOS-POC-14B). The
        // history key is site plus vod, so it is exactly the identity "the same film or series" —
        // which means a hand-picked episode carries the speed the same way an auto-advance does,
        // while opening something else starts over. No key at all (a bare URL from the bridge)
        // carries nothing, because there is no title to carry it within. Starting over used to mean
        // 1×; since IOS-POC-29 it is the settings page's default speed, which is 1× until changed.
        if let rate {
            // IOS-POC-59 (Manager #2158 B2-1): live always opens at 1×, as Android's does; at a default speed above
            // 2× AVPlayer would refuse it and hand it to MPV before it started.
            chosenRate = rate
        } else if history?.key == nil || history?.key != record?.key {
            chosenRate = PlaybackSpeedPreference().defaultSpeed
        }
        items = [.init(name: "", url: url)]
        self.headers = headers
        self.sourceSubtitles = sourceSubtitles
        self.title = title
        self.artwork = artwork
        record = history
        recordOpenedAt = Date()
        guard let history else {
            resumeTo = nil
            start(at: 0)
            return
        }
        // The store has to be read before playback begins, and it is an actor. Resolve first and
        // start afterwards: the read is from an in-memory cache, and starting first would mean
        // seeking a stream that has already begun.
        //
        // **The read happens whether or not this is a resume** (IOS-POC-5S-2). The caller builds its
        // record template fresh from the detail screen, so the opening and ending the viewer set for
        // this title exist only in the stored copy. Carrying them over here is what stops `persist()`
        // writing the empty template back over them, and it is the one place that covers both the
        // reopen and the auto-advance — which is also why the next episode inherits the same title's
        // settings and cannot inherit the previous title's.
        Task { @MainActor in
            // IOS-POC-21: the stored position only when it is this episode's — picking another
            // episode by hand used to seek it to where the previous one stopped.
            let merged = await WatchHistoryStore.shared.record(forKey: history.key)
                .map { history.carryingOver(from: $0) } ?? history
            record = merged
            // W-243 C3: a copy that failed is resolved again where it was, not from the start.
            let from = self.retryResumeSeconds.map { $0 * 1000 } ?? merged.startPosition(resuming: resuming)
            self.retryResumeSeconds = nil
            resumeTo = from > 0 ? from : nil
            start(at: 0)
        }
    }

    /// A resolved episode: its quality menu goes to the control bar (IOS-POC-17E), starting on the
    /// remembered quality or the source's default.
    func open(_ target: PlaybackTarget, preferredQuality: String, title: String, artwork: String = "",
              history: WatchHistory?, resuming: Bool = true, retry: (() async -> Bool)? = nil,
              resolveAgain: (() async -> PlaybackTarget?)? = nil) {
        let choice = PlaybackQualityChoice(target: target, preferred: preferredQuality)
        var record = history
        record?.quality = choice.name
        open(url: choice.url, headers: target.headers, sourceSubtitles: target.subtitles, title: title,
             artwork: artwork, history: record, resuming: resuming, quality: choice, retry: retry,
             resolveAgain: resolveAgain)
    }

    /// What the control bar's quality menu shows. Nil for a bare URL, which has no menu.
    private(set) var quality: PlaybackQualityChoice?

    /// The control bar's quality menu: the same episode, another entry, from where it is now and
    /// in the same play/pause state. The choice is written into the record, so the history
    /// remembers it the way the old 播放 page's menu did (5R R6).
    func selectQuality(_ entry: Int) {
        guard started, var quality, quality.select(entry) else { return }
        self.quality = quality
        record?.quality = quality.name
        // IOS-POC-15D: anything resolved ahead was resolved while the old quality played, so it goes
        // now, and the gate may resolve the next episode again if the handoff is still close. A
        // quality the viewer just chose is also not a pre-resolved address that could need a retry.
        prefetch.invalidate()
        prefetchRequested = false
        retryWithoutPrefetch = nil
        // W-86: where a reload starts — a live stream at its live edge, an item still preparing at
        // the start it was asked for (a bare `duration > 0` would lose a resume chosen while loading).
        let from = reloadPosition
        resumeTo = from > 0 ? from * 1000 : nil
        let playing = intendsToPlay
        items = [.init(name: "", url: quality.url)]
        index = 0
        load(quality.url, autoplay: playing)
    }

    /// Marks how much of this title's start to skip — Android's OP button, in the same milliseconds
    /// (IOS-POC-5S-2). The value is clamped against the runtime by `WatchHistory`.
    ///
    /// Written through `persist()` rather than saved directly, because the store drops a record with
    /// no position (`History.canSave()`) and this copy only learns the position from the player.
    func setOpening(_ value: Double) {
        guard var record else { return }
        record.setOpening(value, duration: status().duration)
        self.record = record
        Task { @MainActor in await persist() }
    }

    /// The playback speed the viewer picked, for the control bar's menu (IOS-POC-16).
    var rate: Float { chosenRate }

    /// Sets the speed and remembers it, which is the whole of 14A/14B's contract in one place.
    ///
    /// `defaultRate` is what `play()` reads, so it has to be set whether or not anything is playing
    /// — otherwise choosing a speed while paused would be forgotten the moment playback resumed.
    /// `chosenRate` is assigned directly rather than left to the `rate` observer, because that
    /// observer only ever sees a **non-zero** rate and a paused player never produces one.
    func setRate(_ value: Float) {
        chosenRate = value
        router.setRate(value)
        reapplyBufferPolicy()
    }

    /// IOS-POC-27B: a new speed moves the read-ahead target now, not at the next five-second tick.
    ///
    /// Computed from the state the monitor is already in rather than by taking a sample: `ingest`
    /// would count one more reading into the hysteresis and shorten the documented recovery. Only
    /// once the first tick has applied a policy, so the start-up path stays as IOS-POC-15 left it.
    private func reapplyBufferPolicy() {
        guard started, engineKind == .native, appliedPolicy != nil, let item = player.currentItem
        else { return }
        // IOS-POC-22: a speed this item cannot play is about to move it to MPV; its target is moot.
        if item.status == .readyToPlay,
           PlaybackRateSupport.needsOtherEngine(rate: chosenRate,
                                                canPlayFastForward: item.canPlayFastForward) { return }
        let runtime = item.duration.seconds
        let kind: PlaybackItemKind = runtime.isFinite && runtime > 0 ? .onDemand : .liveOrUnknown
        let viewerQuality = quality?.offersChoice ?? false
        let policy = PlaybackBufferPolicy.policy(
            for: network.state, kind: kind, variantCount: variantCount,
            viewerChoseQuality: viewerQuality, rate: Double(chosenRate))
        guard apply(policy, to: item) else { return }
        // Everything the transition line carries: this write can also carry a change of kind or of
        // ceiling that the next tick, finding the policy already applied, would not report.
        let line = "[playback] speed \(Self.oneDecimal(Double(chosenRate)))x → forward="
            + "\(Self.oneDecimal(policy.forwardBufferSeconds))s state=\(network.state) \(kind)"
            + " variants=\(variantCount)\(viewerQuality ? " viewer-quality" : "")"
            + " cap=\(policy.maximumResolutionHeight.map { "\($0)p" } ?? "none")"
        Self.log.notice("\(line, privacy: .public)")
    }

    /// Seeks, in seconds, clamped to the item. The control bar's scrubber and its ±10 s.
    ///
    /// Exact tolerances: a scrubber that lands somewhere other than where it was dropped reads as
    /// broken, and the ±10 s buttons are the one place a viewer counts.
    func seek(toSeconds seconds: Double) {
        guard let engine, engine.isLoaded else { return }
        let limit = engine.duration > 0 ? engine.duration : .greatestFiniteMagnitude
        let target = adSeekTarget(min(max(seconds, 0), limit))
        // IOS-POC-52 (F1): a seek to the end is a skip; the end of file it brings is not a watch.
        offlineCompletion.viewerSeeked(to: target, duration: engine.duration > 0 ? engine.duration : nil)
        // IOS-POC-36: where a seek was asked from and to; the engine logs where it landed.
        let from = Self.oneDecimal(engine.currentTime)
        Self.log.notice("[playback] seek requested \(Self.oneDecimal(target), privacy: .public)s from \(from, privacy: .public)s on \(engine.kind.shortName, privacy: .public)")
        // IOS-POC-45E: mpv's subtitle delay for where the seek lands, ahead of it on the same queue.
        router.refreshSubtitleTiming(at: target)
        engine.seek(toSeconds: target)
    }

    /// The control bar's ±10 s, from where the engine is now rather than from the bar's last
    /// quarter-second reading, so a second tap before that reading moves on counts too (IOS-POC-36).
    func skip(by seconds: Double) {
        seek(toSeconds: position + seconds)
    }

    /// The same for the end — Android's ED button. Milliseconds counted back from the runtime.
    func setEnding(_ value: Double) {
        guard var record else { return }
        record.setEnding(value, duration: status().duration)
        self.record = record
        Task { @MainActor in await persist() }
    }

    /// `VideoActivity.onOpening()`: mark the opening at wherever playback is **now**.
    ///
    /// The live read belongs here rather than in the view. A SwiftUI body is evaluated when the
    /// layout needs it, not when the viewer taps, so a position captured there is however old the
    /// last render is. `PlayerManager.canSetOpening` then refuses a position too deep into the
    /// runtime to be an opening, and the caller sees the refusal as a value that did not move.
    func markOpening() {
        let status = status()
        guard WatchHistory.canSetOpening(position: status.position, duration: status.duration)
        else { return }
        setOpening(status.position)
    }

    /// `VideoActivity.onEnding()`: `duration - position`, measured now and guarded the same way.
    func markEnding() {
        let status = status()
        guard WatchHistory.canSetEnding(position: status.position, duration: status.duration)
        else { return }
        setEnding(status.duration - status.position)
    }

    /// A whole inline vod, so `control("next")` and `("prev")` have somewhere to go.
    ///
    /// Not recorded: an inline vod is a page's own playlist addressed under the pseudo-site
    /// `webhome_inline`, so it has no site or vod identity the history could be keyed on.
    func open(_ vod: WebHomeBridge.InlineVod) {
        favoriteLibrary.playerOpened()
        // A page's own playlist has no title identity the speed could belong to (IOS-POC-14B), so it
        // starts at the settings page's default (IOS-POC-29).
        chosenRate = PlaybackSpeedPreference().defaultSpeed
        quality = nil
        retryWithoutPrefetch = nil
        resolveAgain = nil
        offlineSource = nil
        items = vod.items
        sourceSubtitles = []
        title = vod.title
        artwork = vod.picture
        record = nil
        resumeTo = nil
        start(at: vod.startIndex)
    }

    /// Writes where the viewer got to.
    ///
    /// `onlyWhilePlaying` is what the sampler passes: the history file is rewritten whole, so a
    /// paused player must not keep rewriting it every five seconds.
    ///
    /// ponytail: whole-file writes at 5 s are fine for a few hundred records. Coalesce them, or
    /// flush only on pause and background, if the file ever grows enough to matter.
    func persist(onlyWhilePlaying: Bool = false) async {
        guard let current = record, started, let engine, engine.isLoaded else { return }
        if onlyWhilePlaying, engine.rate == 0 { return }
        guard let record = current.measured(position: Self.milliseconds(engine.currentTime),
                                            duration: Self.milliseconds(engine.duration),
                                            started: startupMilliseconds != nil) else { return }
        self.record = record
        if record.isNearEnding { measuredNearEnd = true }
        await WatchHistoryStore.shared.save(record, openedAt: recordOpenedAt)
        // W-313 (2b): playing a followed title's new episode settles it and the older new ones.
        await followCenter.played(record)
    }

    /// IOS-POC-48 A12: an episode of a titled playback was completed — the real end (`finished`:
    /// the engine's end of file or the viewer's ending), or left near its end, which is what the
    /// watch history calls 已看完. Once per opened item. The session only says that it happened;
    /// favourites decide what it means (`FavoriteAutoRemoval`).
    private func reportCompletion(ended: Bool) {
        guard let record, !completionReported, ended || (measuredNearEnd && record.isNearEnding) else { return }
        completionReported = true
        Task { @MainActor in await favoriteLibrary.episodeCompleted(record, ended: ended) }
    }

    /// The one timer this playback has. IOS-POC-15 rides it rather than adding a second.
    ///
    /// **The `record != nil` guard is gone (IOS-POC-15).** It stood here while the loop's only job
    /// was writing history, and a bare URL has no title to write. The loop now also carries the
    /// buffering policy, which the WebHome bridge's inline playlist and `player.playUrl` need every
    /// bit as much as a titled episode does. Nothing extra is written: `persist()` and
    /// `reachedEnding()` each already refuse without a record, and `prefetchNextIfDue()` does
    /// nothing without a `prefetchNext` closure, which only the detail screen sets.
    private func startSampling() {
        sampler?.cancel()
        sampler = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { return }
                await PlaybackSession.shared.persist(onlyWhilePlaying: true)
                // IOS-POC-15A/15B: one reading of the player, into the policy, onto the item.
                PlaybackSession.shared.observeNetwork()
                // IOS-POC-15C, before the ending check so the tick that hands over is never also
                // the tick that starts resolving.
                await PlaybackSession.shared.prefetchNextIfDue()
                // The viewer's ending is reached on the same tick that records the position, which
                // is exactly where Android checks it (IOS-POC-5S-2). `finished()` is the existing
                // end-of-episode path, so the ending gets the auto-advance, the history write and
                // the player close that a real end already got — there is no second ended pipeline.
                if PlaybackSession.shared.reachedEnding() { PlaybackSession.shared.finished(reason: "ending") }
            }
        }
    }

    // MARK: - IOS-POC-15A/15B: measure, decide, apply

    /// Takes one reading of the player, feeds it to the state model, and writes back whatever the
    /// model asks for.
    private func observeNetwork() {
        // IOS-POC-15's policy is AVPlayer's own: it writes AVPlayerItem properties. mpv keeps its
        // own demuxer cache and is left to it.
        guard started, engineKind == .native, let item = player.currentItem else { return }
        let runtime = item.duration.seconds
        // The last access-log event is the platform's own throughput evidence: what was actually
        // observed off the wire, and what the variant currently selected costs.
        let events = item.accessLog()?.events ?? []
        let event = events.last
        // Dropped frames are counted per access-log event; the new ones since the last tick are what
        // this reading says about the decoder (IOS-POC-15D).
        let dropped = events.reduce(0) { $0 + max($1.numberOfDroppedVideoFrames, 0) }
        let newlyDropped = max(dropped - droppedFrames, 0)
        droppedFrames = dropped
        let sample = PlaybackNetworkSample(
            kind: runtime.isFinite && runtime > 0 ? .onDemand : .liveOrUnknown,
            bufferAhead: bufferAhead(of: item),
            likelyToKeepUp: item.isPlaybackLikelyToKeepUp,
            bufferEmpty: item.isPlaybackBufferEmpty,
            playing: player.timeControlStatus == .playing,
            waitingToPlay: player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
            // A paused player reports zero, but the speed the viewer chose is what the cushion will
            // be spent at the moment they press play again.
            rate: Double(player.rate > 0 ? player.rate : chosenRate),
            observedBitrate: event?.observedBitrate ?? 0,
            indicatedBitrate: event?.indicatedBitrate ?? 0,
            stalls: stalls,
            variantCount: variantCount,
            // IOS-POC-15D: a quality from the control bar's menu is the viewer's, and is never capped.
            viewerChoseQuality: quality?.offersChoice ?? false,
            droppedFrames: newlyDropped
        )

        let was = network.state
        let spiderProxy = (item.asset as? AVURLAsset).map { SpiderProxyServer.serves($0.url) } ?? false
        let changed = apply(network.ingest(sample, spiderProxy: spiderProxy), to: item)
        worstState = min(worstState, network.state)
        let reading = PlaybackNetworkMonitor.limit(of: sample)
        if reading != .healthy { limitSamples[reading, default: 0] += 1 }

        // IOS-POC-27A: every tick the player is waiting for data, one line — why, and what it holds —
        // so a stall's cause and, to five seconds, its length reach the log. Only while waiting, so a
        // stream that plays still writes nothing here.
        if sample.waitingToPlay {
            let waiting = "[playback] waiting reason=\(player.reasonForWaitingToPlay?.rawValue ?? "none")"
                + " buffer=\(Self.oneDecimal(sample.bufferAhead))s@\(Self.oneDecimal(sample.rate))x"
                + " keepUp=\(sample.likelyToKeepUp) stalls=\(sample.stalls)"
                + " observed=\(Self.kbps(sample.observedBitrate))"
                + " indicated=\(Self.kbps(sample.indicatedBitrate)) state=\(network.state)"
            Self.log.notice("\(waiting, privacy: .public)")
        }

        // IOS-POC-27B: every thirtieth second of playback, what is actually held against the target.
        // The one measurement 27B's ceiling rests on — whether AVPlayer really reads ahead as far as
        // it is asked at 2× — and whether stalls come before or after the first one.
        bufferReportTicks += 1
        if bufferReportTicks % 6 == 0, sample.playing, let policy = appliedPolicy {
            let holding = "[playback] holding buffer=\(Self.oneDecimal(sample.bufferAhead))s"
                + "/\(Self.oneDecimal(sample.bufferAheadPlaybackSeconds))s@\(Self.oneDecimal(sample.rate))x"
                + " target=\(Self.oneDecimal(policy.forwardBufferSeconds))s state=\(network.state)"
                + " stalls=\(sample.stalls) observed=\(Self.kbps(sample.observedBitrate))"
                + " indicated=\(Self.kbps(sample.indicatedBitrate))"
            Self.log.notice("\(holding, privacy: .public)")
        }

        // **A change of policy or of state, and nothing else** — apart from the waiting line above,
        // which is the stall itself rather than a reading of it, and the half-minute buffer line
        // (IOS-POC-27B), which is the measurement a ceiling needs. A line every tick would be a
        // permanent verbose network logger in release; a transition has to get through the
        // hysteresis first, so even a genuinely flapping source cannot produce one more often than
        // every two samples. The first application counts as a change, which is the only record
        // that the VOD policy was applied at all — and, since IOS-POC-15D, so does the switch from
        // "duration unknown" to on-demand once the item becomes ready, which used to go unlogged.
        guard changed || network.state != was, let policy = appliedPolicy else { return }
        // Consumed: it describes how this episode started, and the next transition is not about that.
        let resolution = lastResolutionSeconds
        lastResolutionSeconds = nil
        let limit = PlaybackNetworkMonitor.limit(of: sample, resolutionSeconds: resolution)
        let line = "[playback] \(was) → \(network.state) \(sample.kind) limit=\(limit)"
            + " buffer=\(Self.oneDecimal(sample.bufferAhead))s"
            + "/\(Self.oneDecimal(sample.bufferAheadPlaybackSeconds))s@\(Self.oneDecimal(sample.rate))x"
            + " keepUp=\(sample.likelyToKeepUp) stalls=\(sample.stalls) dropped=\(dropped)"
            + " observed=\(Self.kbps(sample.observedBitrate))"
            + " indicated=\(Self.kbps(sample.indicatedBitrate))"
            + " variants=\(sample.variantCount)\(sample.viewerChoseQuality ? " viewer-quality" : "")"
            + " → forward=\(Self.oneDecimal(policy.forwardBufferSeconds))s"
            + " cap=\(policy.maximumResolutionHeight.map { "\($0)p" } ?? "none")"
        Self.log.notice("\(line, privacy: .public)")
    }

    /// Seconds of media held in front of the playhead.
    ///
    /// The loaded range **containing the playhead**, not `loadedTimeRanges.first`. After a seek the
    /// player keeps more than one range, and the first is often the part already watched — which
    /// would report a comfortable cushion at the exact moment there is none.
    private func bufferAhead(of item: AVPlayerItem) -> Double {
        let now = player.currentTime()
        guard let range = item.loadedTimeRanges
            .map(\.timeRangeValue)
            .first(where: { $0.containsTime(now) }) else { return 0 }
        let ahead = (range.end - now).seconds
        return ahead.isFinite && ahead > 0 ? ahead : 0
    }

    /// Writes a changed policy onto the item, and answers whether it changed. An unchanged one is not
    /// rewritten every five seconds.
    private func apply(_ policy: PlaybackBufferPolicy, to item: AVPlayerItem) -> Bool {
        guard policy != appliedPolicy else { return false }
        appliedPolicy = policy
        item.preferredForwardBufferDuration = policy.forwardBufferSeconds
        item.preferredPeakBitRate = policy.peakBitRate
        // `preferredMaximumResolution` is a pixel box, so a height ceiling is written as the width
        // 16:9 implies. AVPlayer picks the largest variant that **fits inside** the box, so a 4:3
        // variant of the same height (960×720 inside 1280×720) is still allowed — the ceiling stays
        // a ceiling on height, which is what the policy means.
        item.preferredMaximumResolution = policy.maximumResolutionHeight
            .map { CGSize(width: CGFloat($0) * 16 / 9, height: CGFloat($0)) } ?? .zero
        return true
    }

    /// How many variants this asset genuinely offers — the only thing that may unlock a resolution
    /// ceiling, and the platform's own answer rather than a guess from the URL or a parse of the
    /// playlist.
    ///
    /// Asked once per item, and **only the count crosses back**: `AVAssetVariant` is not `Sendable`
    /// and the policy needs nothing else from it. Until it answers the count stays zero, which is
    /// the conservative reading — a direct MP4 and a single-variant HLS are never capped.
    private func loadVariantCount(of asset: AVURLAsset) {
        Task { @MainActor in
            let count = (try? await asset.load(.variants))?.count ?? 0
            // The viewer may have moved on while the playlist loaded.
            guard player.currentItem?.asset === asset else { return }
            variantCount = count
            let kind = count > 1 ? "adaptive, a ceiling may apply" : "single stream, never capped"
            Self.log.notice("[playback] item variants=\(count) \(kind, privacy: .public)")
        }
    }

    /// Records how long an episode took to become an address, for the diagnostics (IOS-POC-15B).
    ///
    /// `how` is `live`, `prefetched`, or — since IOS-POC-15D — `live` with the reason the prefetch
    /// missed, so a slow handoff can be told apart as "never asked", "asked too late", "the source
    /// failed" or "no longer the right episode".
    func noteResolution(seconds: Double, how: String, episode: String) {
        lastResolutionSeconds = seconds
        nextResolution = "\(Int(seconds * 1000))ms (\(how))"
        Self.log.notice("[playback] resolve \(episode, privacy: .public) \(how, privacy: .public) \(Int(seconds * 1000))ms")
    }

    // MARK: - IOS-POC-15C: ask for the next episode, once

    /// Asks the screen that owns the episode list to resolve the next one — once per item, only
    /// when this one is stable and only when the handoff is close.
    private func prefetchNextIfDue() async {
        guard started, let prefetchNext, let engine, engine.isLoaded else { return }
        let position = engine.currentTime
        let playing = engine.isPlaying
        let speed = PlaybackBufferPolicy.speedFactor(Double(engine.rate > 0 ? engine.rate : chosenRate))
        let bufferAhead = max((engine.bufferedUntil ?? position) - position, 0) / speed
        let directTransition = position < PlaybackPrefetchGate.stablePlaybackSeconds && playing
            && PlaybackPrefetchGate.isDirectTransition(from: currentAddress, to: prefetchNext.directNextURL(),
                                                       headers: headers)
        guard PlaybackPrefetchGate.shouldPrefetch(
            position: position,
            duration: engine.duration,
            // The viewer's own ending is where this episode actually hands over (IOS-POC-5S-2), so
            // it is what the lead window is measured back from.
            endingSeconds: (record?.endingOffset ?? 0) / 1000,
            // The network model is fed by AVPlayer alone; under MPV it would still hold the last
            // native item's verdict and could keep MPV from ever prefetching (IOS-POC-15D).
            state: engineKind == .native ? network.state : .normal,
            alreadyHolding: prefetchRequested,
            directTransition: directTransition,
            playing: playing,
            bufferAhead: bufferAhead
        ) else { return }
        // Set before starting: this loop ticks again in five seconds, and a slow source would
        // otherwise be asked twice.
        prefetchRequested = true
        // Not awaited (IOS-POC-15D): a resolve that sniffs can take seconds, and the sampler must
        // keep checking the viewer's ending while it runs.
        prefetchTask = Task { await prefetchNext.resolve() }
    }

    private static func kbps(_ bits: Double) -> String {
        bits.isFinite && bits > 0 ? "\(Int(bits / 1000))k" : "?"
    }

    private static func oneDecimal(_ value: Double) -> String {
        value.isFinite ? String(format: "%.1f", value) : "?"
    }

    /// Whether the viewer's ending has *just* been reached — `VideoActivity.onTimeChanged()`'s
    /// `ending > 0 && duration > 0 && ending + position >= duration`, on this project's five-second
    /// sampler instead of Android's one-second clock.
    ///
    /// True on the rising edge only. Handing off is asynchronous — resolving the next episode costs
    /// a `playerContent` call and sometimes a sniff — so without the edge a second sample five
    /// seconds later would ask for the episode after that one. Replaying or advancing puts the
    /// position back below the threshold, which clears the flag by itself, so looping still works.
    ///
    /// ponytail: up to five seconds of the ending can play before the skip, because this rides the
    /// sampler that was already measuring both numbers. A one-second `addPeriodicTimeObserver`, or
    /// `AVPlayerItem.forwardPlaybackEndTime` set once the duration is known, buys exact timing if
    /// that lag is ever worth its own machinery.
    private func reachedEnding() -> Bool {
        guard let record, started, let engine, engine.rate > 0, engine.isLoaded else {
            endingReached = false
            return false
        }
        let reached = record.hasReachedEnding(position: Self.milliseconds(engine.currentTime),
                                              duration: Self.milliseconds(engine.duration))
        defer { endingReached = reached }
        return reached && !endingReached
    }

    // MARK: - IOS-POC-23: paused in the background, suspended, loaded again on return

    /// A paused player the viewer is looking at: open, loaded or still loading, paused, not in
    /// Picture in Picture, and not showing a failure — the one state a reload on return puts back
    /// exactly as it was. MPV reports a load in progress as not loaded yet, hence `.preparing`.
    ///
    /// IOS-POC-36.2: one rule for both engines (`PausedBackgroundReload.eligible`). Paused is the
    /// engine at rest or the viewer's pause through the session: mpv answers a pause only on its
    /// next property event, and a judgement made right after the pause must already count it.
    private var isPausedOnScreen: Bool {
        guard let engine else { return false }
        return PausedBackgroundReload.eligible(
            sessionOpen: router.sessionActive && started, failed: router.failure != nil,
            loaded: engine.isLoaded || engine.state == .preparing,
            paused: engine.rate == 0 || router.request?.autoplay == false,
            pictureInPicture: pictureInPictureActive)
    }

    /// Where a reload starts. An item still preparing has not reached its own start yet, so it keeps
    /// the one it was asked for; a live stream (no duration) goes back to its live edge.
    private var reloadPosition: Double {
        guard let engine else { return 0 }
        if engine.state == .preparing { return router.request?.startSeconds ?? 0 }
        return engine.duration > 0 ? engine.currentTime : 0
    }

    private func noteEnteredBackground() {
        let eligible = isPausedOnScreen
        pausedBackground.enteredBackground(eligible: eligible, position: reloadPosition, at: .now)
        heartbeat?.cancel()
        heartbeat = nil
        if eligible { beatInBackground() }
    }

    /// IOS-POC-36.2 (PL-14): something `isPausedOnScreen` reads changed — the Picture in Picture
    /// window closed, or a pause or play — and the app may still be in the background. Judged only
    /// as the app left, a player paused in the window and closed there was never armed, and came
    /// back suspended with a play button that did nothing. Nothing is reloaded here: this only
    /// starts the same suspension watch `noteEnteredBackground` starts.
    func noteBackgroundEligibilityChanged() {
        guard pausedBackground.eligibilityChanged(eligible: isPausedOnScreen, position: reloadPosition,
                                                  at: .now) else { return }
        Self.log.notice("[lifecycle] \(self.itemTitle, privacy: .public) paused in the background at \(Int(self.reloadPosition))s on \(self.engineKind.shortName, privacy: .public) (pip=\(self.pictureInPictureActive)): reloads on return if suspended")
        beatInBackground()
    }

    private func beatInBackground() {
        heartbeat?.cancel()
        heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: PausedBackgroundReload.heartbeat)
                if Task.isCancelled { return }
                self.pausedBackground.stillRunning(at: .now)
            }
        }
    }

    private func noteBecameActive() {
        heartbeat?.cancel()
        heartbeat = nil
        guard let seconds = pausedBackground.becameActive(at: .now) else { return }
        reloadPaused(at: seconds)
    }

    /// Loads the paused item again where the viewer left it — what closing and reopening the player
    /// did for them: the same engine, address and headers, still paused. The startup watch is not
    /// re-armed. It was left out because its timeout hands over with autoplay and a paused reload
    /// must never start playing by itself; since IOS-POC-27A a paused player no longer times out at
    /// all, but this path was accepted on the device without the watch (IOS-POC-23) and re-arming
    /// it is listed under IOS-POC-27C. A pre-resolved address's live retry would start it too, so it
    /// goes.
    private func reloadPaused(at seconds: Double) {
        guard isPausedOnScreen, let engine else { return }
        var line = "[lifecycle] \(itemTitle) suspended while paused: reloading on \(engineKind.shortName)"
            + " at \(Int(seconds))s state=\(engine.state)"
        if engineKind == .native {
            line += " control=\(player.timeControlStatus.rawValue)"
                + " waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "none")"
        }
        Self.log.notice("\(line, privacy: .public)")
        startupWatch?.cancel()
        retryWithoutPrefetch = nil
        tracksToRestore = mediaSelection
        adSkip.engineReloaded()
        // IOS-POC-52 (F12): iOS closes a suspended app's listening socket; the loopback server a
        // downloaded HLS episode plays from is started again before the reload asks it for anything.
        guard servesOfflineHLS else { reloadResolvedAgain(at: seconds); return }
        Task { @MainActor in
            let moved = await self.restartOfflineServer()
            self.router.reload(at: seconds, autoplay: false, url: moved)
        }
    }

    /// W-335: an online episode opened from its detail page is resolved again before the paused reload,
    /// as closing and reopening it would: the same address is often gone after a suspension — iOS closed
    /// the loopback server it played from, or its signed link expired — and reloading it hung until the
    /// app was restarted. Anything else, or a resolve that gives nothing, reloads the old address as before.
    private func reloadResolvedAgain(at seconds: Double) {
        guard offlineSource == nil, let resolveAgain else {
            router.reload(at: seconds, autoplay: false)
            return
        }
        let asked = router.request?.target.url
        Task { @MainActor in
            let target = await resolveAgain()
            // The viewer may have moved on while the source answered.
            guard self.router.request?.target.url == asked else { return }
            guard let target else {
                Self.log.notice("[lifecycle] \(self.itemTitle, privacy: .public) not resolved again — reloading the old address")
                self.router.reload(at: seconds, autoplay: false)
                return
            }
            let choice = PlaybackQualityChoice(target: target, preferred: self.quality?.name ?? "")
            self.quality = choice
            Self.log.notice("[lifecycle] \(self.itemTitle, privacy: .public) resolved again after the suspension")
            self.router.reload(at: seconds, autoplay: false, url: choice.url)
        }
    }

    /// A downloaded HLS episode plays from the loopback server; a single file plays from disk.
    private var servesOfflineHLS: Bool { offlineSource?.url.host == "127.0.0.1" }

    /// IOS-POC-52 (F12): starts the loopback server again. When it came back on another port, the
    /// loaded item still asks the old one: the episode's address moves first — `offlineSource` is
    /// what marks the item as this download — and the new address is answered for a reload.
    private func restartOfflineServer() async -> URL? {
        guard let base = await OfflineDownloads.server.start(), let moved = offlineSource?.rebased(to: base)
        else { return nil }
        offlineSource = moved
        Self.log.notice("[offline] loopback server moved to port \(base.port ?? 0, privacy: .public): reloading there")
        return moved.url
    }

    /// A reloaded item picks its own default tracks. The viewer's choice goes back once the item has
    /// listed what it offers — the first listing with any tracks settles it.
    private func restoreTracksAfterReload(_ selection: PlaybackMediaSelection) {
        guard let saved = tracksToRestore, selection.audio != nil || selection.subtitle != nil
        else { return }
        tracksToRestore = nil
        let choices = saved.reselections(after: selection)
        guard !choices.isEmpty else { return }
        Task { @MainActor in
            for (kind, id) in choices { await self.selectMedia(kind, id: id) }
        }
    }

    /// W-154: the first audio list the new engine reports decides it, once: the same language if
    /// the engine has it, otherwise the engine's default stays.
    private func carryAudioLanguage(_ selection: PlaybackMediaSelection) {
        guard let language = audioLanguageToCarry, let audio = selection.audio else { return }
        audioLanguageToCarry = nil
        guard let id = audio.reselection(carryingLanguage: language) else {
            Self.log.notice("[audio] switch to \(self.engineKind.shortName, privacy: .public): kept default for language=\(language, privacy: .public)")
            return
        }
        Self.log.notice("[audio] switch to \(self.engineKind.shortName, privacy: .public): carried language=\(language, privacy: .public) id=\(id, privacy: .public)")
        Task { @MainActor in await self.selectMedia(.audio, id: id) }
    }

    /// W-159: held until the deadline, not applied once — an engine picks its own default after its first list
    /// (MPV) or when the item is ready (AVPlayer), so a list that drifts from the carried subtitle is put back.
    /// The viewer's own choice ends it (`selectMedia`); so does an engine without that subtitle. Only once the engine
    /// plays: AVPlayer keeps a legible choice made before it starts but draws nothing for it (W-159 Simulator run 2);
    /// the start itself asks again (`watchStartup`, `watchHandoff`).
    private func carrySubtitle(_ selection: PlaybackMediaSelection) {
        guard let pending = subtitleToCarry, let subtitles = selection.subtitle, engine?.isPlaying == true else { return }
        let engine = engineKind.shortName, carried = pending.carry.description
        let until = pending.until ?? ContinuousClock.now + .seconds(20)
        if pending.until == nil { subtitleToCarry = (pending.carry, until) }
        guard ContinuousClock.now < until else {
            subtitleToCarry = nil
            Self.log.notice("[subtitle] switch to \(engine, privacy: .public): stopped holding \(carried, privacy: .public)")
            return
        }
        switch subtitles.reselection(carrying: pending.carry) {
        case .matched, .wait:
            return
        case .online:
            subtitleToCarry = nil
            Self.log.notice("[subtitle] switch to \(engine, privacy: .public): an online subtitle is showing, stopped holding \(carried, privacy: .public)")
        case .unavailable:
            subtitleToCarry = nil
            Self.log.notice("[subtitle] switch to \(engine, privacy: .public): kept the default, no \(carried, privacy: .public)")
        case .select(let id):
            Self.log.notice("[subtitle] switch to \(engine, privacy: .public): carried \(carried, privacy: .public) id=\(id, privacy: .public)")
            // The router directly: `selectMedia` is the viewer's, and ends the carry.
            Task { @MainActor in await self.router.selectMedia(.subtitle, id: id) }
        }
    }

    /// IOS-POC-24: the app is the one owner of the audio session both engines share; mpv is told to
    /// leave it alone (`MPVPlayerCore`). The system deactivates it when it suspends the app or a call
    /// or Siri interrupts it, and mpv's audio unit, unlike AVPlayer, does not activate it again, so every
    /// start of playback does. Deferred to the play itself, as Apple advises, so returning to a
    /// paused player does not interrupt another app's audio (IOS-POC-23). Activating an active
    /// session is harmless, and a failure is tried again on the next play.
    /// mpv used to set the category on every audio output it made; now only launch does, so a reset
    /// of the media services (which falls back to the default category) is repaired here too.
    static func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            if session.category != .playback || session.mode != .moviePlayback
                || !session.categoryOptions.isEmpty {
                try session.setCategory(.playback, mode: .moviePlayback)
            }
            try session.setActive(true)
        } catch {
            log.notice("[audio] session not activated: \(error.localizedDescription, privacy: .public)")
        }
    }

    func control(_ action: String) {
        switch action {
        case "play":
            // IOS-POC-23: playing again leaves nothing to reload.
            pausedBackground.cancel()
            Self.activateAudioSession()
            router.setIntendsToPlay(true)
            // IOS-POC-52 (F12): the lock screen's play while the app was suspended — the loopback
            // server comes back first, or every segment request is refused.
            if servesOfflineHLS {
                Task { @MainActor in
                    guard let moved = await self.restartOfflineServer() else { self.engine?.play(); return }
                    // On another port: the item is loaded again there, where it stood, playing.
                    self.tracksToRestore = self.mediaSelection
                    self.adSkip.engineReloaded()
                    self.router.reload(at: self.position, autoplay: true, url: moved)
                }
            } else {
                engine?.play()
            }
        case "pause":
            router.setIntendsToPlay(false)
            engine?.pause()
            noteBackgroundEligibilityChanged()
        case "stop":
            // No foreground service to stop, so the equivalent is to drop what is loaded.
            retryWithoutPrefetch = nil
            endOnlineSubtitles()
            reportItem()
            Task { @MainActor in await persist() }
            sampler?.cancel()
            adWatch?.cancel()
            router.stop()
            started = false
            // IOS-POC-47: nothing is loaded now; a stop is never an end.
            applyOffline(offlineCompletion.stopped())
        case "prev": start(at: index - 1)
        case "next": start(at: index + 1)
        case "loop": looping.toggle()
        case "replay":
            Self.activateAudioSession()
            router.setIntendsToPlay(true)
            // Android's repeat seeks to 0 as a viewer's seek: a pre-roll is skipped again. Played
            // again from the start, it may end again — once it is back there (IOS-POC-36.1): until
            // then an end still arriving is the playthrough's that just ended.
            let target = adSeekTarget(0)
            // IOS-POC-45E: mpv's subtitle timing for where it lands, ahead of the seek.
            router.refreshSubtitleTiming(at: target)
            engine?.seek(toSeconds: target) { [weak self] in self?.endGate.itemLoaded() }
            engine?.play()
        default: break
        }
    }

    /// `server/process/Media.java`. Durations and positions are milliseconds, as Media3 reports them.
    func status() -> WebHomeBridge.PlaybackStatus {
        guard started, let engine, engine.isLoaded else { return .idleStatus }
        return .init(
            state: Self.androidState(engine.state),
            speed: Double(engine.rate),
            duration: Self.milliseconds(engine.duration),
            position: Self.milliseconds(engine.currentTime),
            url: url,
            title: [title, items.indices.contains(index) ? items[index].name : ""]
                .filter { !$0.isEmpty }.joined(separator: " "),
            artwork: artwork
        )
    }

    /// Media3's state numbers, which is what `player.status` reports.
    private static func androidState(_ state: PlaybackEngineState) -> Int {
        switch state {
        case .playing: return 3
        case .buffering: return 6
        case .ready: return 2
        case .idle, .preparing: return 1
        }
    }

    private static func milliseconds(_ seconds: Double) -> Double {
        seconds.isFinite ? (seconds * 1000).rounded() : 0
    }

    /// W-243 review C3: resolves an item playing from a fetched copy again, once, where it got to.
    /// False when it has no retry left, and the failure takes its usual course.
    private func recoverCopy(_ failure: PlaybackFailure) -> Bool {
        guard copyRetryUntil != nil, let retry = retryWithoutPrefetch else { return false }
        let position = lastPlayhead
        dropCopyRetry()
        retryResumeSeconds = position > 0 ? position : nil
        Self.log.notice("[playback] fetched copy's source failed (\(failure.message, privacy: .public)) at \(Int(position))s — resolving live")
        Task { @MainActor in
            if await retry() == false {
                self.retryResumeSeconds = nil
                self.notePlayHealth(succeeded: false)
                self.onFailure?(failure)
                self.lineObserver?(.failed)
                self.vodLineObserver?(.failed)
            }
        }
        return true
    }

    /// W-261: where playback had got to. mpv drops its playhead once it ends a stream — the copy's
    /// early end, a seek to the end — and the last one it reported stands in.
    private var lastPlayhead: Double {
        let reported = engine?.currentTime ?? 0
        return reported > 0 ? reported : (engine as? MPVEngine)?.reachedSeconds ?? 0
    }

    private func dropCopyRetry() {
        copyRetryUntil = nil
        copyRetryDeadline = nil
        retryWithoutPrefetch = nil
    }

    private func finished(reason: String) {
        // W-243 review C3 (seen with an expired address past the copy); W-261: not a seek to the end.
        if reason == "end", let deadline = copyRetryDeadline,
           NextEpisodeContent.endIsCopyFailure(windowOpen: deadline > .now, until: copyRetryUntil ?? 0,
                                               duration: duration, playhead: lastPlayhead),
           recoverCopy(.network("ended inside the fetched copy's window")) { return }
        // IOS-POC-36: once per item — the viewer's ending, then the real end while the next episode
        // resolves, used to advance twice and skip an episode. A 上一集／下一集 already in flight is
        // what moves on, not a second start beside it. IOS-POC-36.1: looping too — it replays once
        // per playthrough instead of handing over.
        let outcome: PlaybackEndGate.Outcome = steppingEpisode ? .ignore : endGate.end(looping: looping)
        guard outcome != .ignore else {
            Self.log.notice("[playback] \(self.itemTitle, privacy: .public) \(reason, privacy: .public) ignored: already moving on")
            return
        }
        reportCompletion(ended: true)
        if outcome == .replay { control("replay"); return }
        // IOS-POC-47: the real end of a downloaded episode — the engine's end of file, or the formal
        // auto-next at the viewer's ending. IOS-POC-52 (F1, F12, F23): the rule is Core's — not after
        // a seek to the end, not short of the duration, no other reason.
        // W-337: the playhead the engine last reported, not `position` — mpv drops its playhead at the
        // end of the file while the duration stays (W-261), so `position` read 0 and the episode looked
        // "short of the end": an MPV download was never marked watched nor auto-deleted.
        if let end = OfflineCompletionPolicy.endReason(finishedBy: reason) {
            applyOffline(offlineCompletion.ended(end, position: lastPlayhead, duration: duration > 0 ? duration : nil))
        }
        Self.log.notice("[playback] \(self.itemTitle, privacy: .public) finished (\(reason, privacy: .public)) on \(self.engineKind.shortName, privacy: .public) at \(Int(self.position))s/\(Int(self.duration))s")
        Task { @MainActor in
            // Record the end **before** moving on, and await it. The comment here always claimed
            // this ordering; the code did not, and an un-awaited write races whatever reads the
            // store next — which since IOS-POC-14 includes the resume lookup for the episode about
            // to start.
            await persist()
            // No prefetch may start from here on (IOS-POC-15D). The sampler keeps ticking while the
            // next episode resolves, and a prefetch it started now would be for the same episode:
            // the sniffer runs one page at a time and cancels the older one, which is the handoff's.
            prefetchRequested = true
            // And one already running is waited for: a second resolve of the same episode would
            // have its sniff cancelled by, or cancel, the first one's. W-374: for a short while only —
            // past it the prefetch is cancelled, and the live resolve's sniff replaces its page.
            _ = await PlaybackPrefetchGate.awaitPrefetch(prefetchTask)
            // An inline playlist knows its own next item. This is the WebHome bridge's path and is
            // unchanged.
            if items.indices.contains(index + 1) { start(at: index + 1); return }
            // Otherwise ask whoever opened the player. No answer, or no next episode, ends it.
            if await advance?() == true { return }
            Self.log.notice("[playback] no next episode after \(self.itemTitle, privacy: .public) — closing")
            onPlaylistFinished?()
        }
    }

    private func start(at index: Int) {
        guard items.indices.contains(index) else { return }
        self.index = index
        let item = items[index]
        if let url = item.url {
            load(url)
            return
        }
        // The page kept this episode's URL to itself; ask it, the way Android's inline store does.
        guard let payload = item.resolvePayload, let resolveEpisode else { return }
        Task { @MainActor in
            guard let url = await resolveEpisode(payload), self.index == index else { return }
            self.load(url)
        }
    }

    /// IOS-POC-17: what every path opens, engine-agnostic. The engine the router picks does the
    /// media part; the position to resume at and the speed travel in the request.
    private func load(_ url: URL, autoplay: Bool = true) {
        // IOS-POC-23: a position or tracks kept for the previous item mean nothing for this one, and
        // an item that starts playing needs the audio session active.
        pausedBackground.cancel()
        tracksToRestore = nil
        audioLanguageToCarry = nil
        subtitleToCarry = nil
        // IOS-POC-36.3 (D10): nor does its failure. The router clears its own; the screen's message
        // waited for an engine change, which an item opened on the session's engine — the next
        // episode, a WebHome page's playUrl — never brings.
        onFailure?(nil)
        // IOS-POC-47: a downloaded episode is this item only when its address is the one loading.
        // Another item releases the one before (and runs its armed auto-delete).
        let offline = offlineSource?.url == url ? offlineSource : nil
        applyOffline(offlineCompletion.opened(offline?.assetID))
        // The record's key is `Site.id` + separator + vod id (`WatchHistory.key(siteID:vodId:)`).
        // A downloaded episode says nothing about how the site plays today.
        playHealth = offline != nil ? nil : record.flatMap { record in
            let suffix = WatchHistory.separator + record.vodId
            guard let source = record.sourceID, record.key.hasSuffix(suffix) else { return nil }
            return (String(record.key.dropLast(suffix.count)), source)
        }
        if autoplay { Self.activateAudioSession() }
        reportItem()
        // IOS-POC-45: before the engine opens it, so a different video's engine never gets the
        // previous one's subtitles. The same episode again — a quality switch, the prefetch retry,
        // a WebHome page reopening its address — keeps them.
        let online = onlineSubtitles.playbackOpened(
            OnlineSubtitleIdentity(titleKey: record?.key, line: record?.vodFlag, episode: record?.episodeUrl,
                                   address: url.absoluteString),
            title: title, alternatives: [record?.vodName].compactMap { $0 })
        onOnlineSubtitlesChange?(online)
        if let offline {
            // IOS-POC-47: the files kept with the download; nothing is fetched.
            online.attachOffline(OfflinePlaybackResolver.externalSubtitles(offline))
        } else {
            // IOS-POC-45H: the source's own subtitles, fetched with the stream's headers. The session
            // takes only the first list for this video, so a quality switch or a reload asks nothing.
            online.loadSourceSubtitles(sourceSubtitles, provider: SourceSubtitleProvider(headers: headers, mediaURL: url),
                                       preferredLanguage: Locale.preferredLanguages.first)
        }
        itemTitle = title
        onTitleChange?(title)
        resolution = nextResolution
        nextResolution = ""
        worstState = .normal
        droppedFrames = 0
        limitSamples = [:]
        watchStartup()
        self.url = url.absoluteString
        started = true
        endGate.itemLoaded()
        prefetchRequested = false
        prefetchTask = nil
        let start = resumeTo.map { $0 / 1000 } ?? 0
        resumeTo = nil
        // W-243: only the engine reads the copy fetched ahead; the ad plan, subtitles, history and a
        // quality switch all keep the source's own address.
        let knownFailure = nextContent.knownFailure(for: url)
        let content = nextContent.engineURL(for: url, external: player.isExternalPlaybackActive)
        contentNote = content.note
        // W-243 review C3: a copy hides an address that expired between the prefetch and the switch
        // until the player asks the source for what follows it, after the start. Near the copy, such
        // a failure is resolved live once, as a pre-resolved address that fails to start always was.
        copyRetryUntil = content.url == nil ? nil : start + content.seconds + 30
        copyRetryDeadline = content.url == nil ? nil : .now + .seconds(content.seconds + 30)
        // W-253: an episode the warm-up found failing twice is shown failed at once, not tried on
        // either engine nor resolved again live — each of those only failed the same way, slowly.
        if let knownFailure {
            startupWatch?.cancel()
            retryWithoutPrefetch = nil
            Self.log.notice("[playback] \(self.title, privacy: .public) not opened: its source answered HTTP \(knownFailure) twice while warming")
            router.giveUp(.source("無法播放：這一集的來源連續兩次回應 HTTP \(knownFailure)"))
            return
        }
        let targetURL = content.url ?? url
        SpiderProxyServer.shared.beginPlaybackItem(keeping: targetURL)
        router.open(PlaybackLoadRequest(target: PlaybackTarget(url: targetURL, headers: headers),
                                        startSeconds: start, rate: chosenRate, autoplay: autoplay,
                                        title: title, history: record), freshEngine: freshEngineOnce)
        freshEngineOnce = false
        // W-269: a script's own loopback service is read from its first bytes beside the native open, which
        // goes on unchanged. VVC moves to MPV even once native has "started": with Range, AVPlayer plays such
        // a file as sound over a blank picture and never fails, so neither the timeout nor a failure would.
        if engineKind == .native, let target = router.request?.target, LoopbackMP4Probe.applies(to: target.url),
           !LoopbackMP4Probe.isVVC(target.url) {
            Task { @MainActor [weak self] in
                let started = ContinuousClock.now
                let finding = await LoopbackMP4Probe.probe(target.url, headers: target.headers)
                guard let self else { return }
                let said = switch finding {
                case .vvc(let vvc)?: vvc ? "yes" : "no"
                case .refused(let status)?: "refused HTTP \(status)"
                case nil: "unknown"
                }
                Self.log.notice("[playback] \(self.itemTitle, privacy: .public) loopback probe vvc=\(said, privacy: .public) in \(Int((ContinuousClock.now - started) / .milliseconds(1)))ms")
                guard self.router.request?.target.url == target.url else { return }
                switch finding {
                case .vvc(true)?:
                    guard self.engineKind == .native, self.router.select(.mpv, playing: true) else { return }
                    Self.log.notice("[playback] \(self.itemTitle, privacy: .public) is VVC — moved to MPV (loopback probe)")
                case .refused(let status)?:
                    // W-292: the script said it cannot make this episode. Each engine, a live re-resolve and every other
                    // line ask the same script the same thing: about 90 s of spinner for the same answer.
                    guard self.startupMilliseconds == nil else { return }
                    self.startupWatch?.cancel()
                    self.retryWithoutPrefetch = nil
                    self.vodLineObserver = nil
                    Self.log.notice("[playback] \(self.itemTitle, privacy: .public) not started: its script's local service answered HTTP \(status) — shown failed")
                    self.router.giveUp(.source("無法播放：來源腳本回報失敗（HTTP \(status)）"))
                default: return
                }
            }
        }
        startSampling()
        watchAds(url)
    }

    // MARK: - IOS-POC-25: HLS mid-stream ads

    /// The item's ad plan and every skip decision over it, one for both engines (`HLSAdSkipper`).
    private var adSkip = HLSAdSkipper()
    private var adWatch: Task<Void, Never>?
    /// Android's 智慧去廣 switch, on by default; the settings page changes it.
    private(set) var adSkipEnabled = HLSAdSkipPreference().enabled

    func setAdSkipEnabled(_ enabled: Bool) {
        HLSAdSkipPreference().setEnabled(enabled)
        adSkipEnabled = enabled
    }

    /// Where the viewer's own ending hands over, in seconds, when they set one (IOS-POC-5S-2).
    private var adEndingThreshold: Double? {
        guard let ending = record?.endingOffset, ending > 0, let engine, engine.duration > 0 else { return nil }
        return max(engine.duration - ending / 1000, 0)
    }

    /// A new item: its playlist is read once the engine has opened it, then the playhead is
    /// followed and each range the plan trusts is seeked past. An address that is not HLS, or a
    /// plan with nothing to skip, ends the watch at once — that item plays exactly as before.
    private func watchAds(_ url: URL) {
        adWatch?.cancel()
        adWatch = nil
        let generation = adSkip.begin(url: url)
        // IOS-POC-45E: until this item's plan arrives, its subtitles are not mapped.
        router.setSubtitleClock(.none)
        guard !adSkip.isSettled else { return }
        let headers = self.headers
        adWatch = Task { @MainActor in
            while !Task.isCancelled, let pause = self.adTick(generation: generation, url: url, headers: headers) {
                try? await Task.sleep(for: pause)
            }
        }
    }

    /// One reading of whichever engine is playing. Answers when to read again, or nil to stop.
    private func adTick(generation: Int, url: URL, headers: [String: String]) -> Duration? {
        guard adSkip.generation == generation, !adSkip.isSettled else { return nil }
        guard started, let engine else { return .milliseconds(250) }
        let duration = engine.duration
        if let planned = adSkip.planRequest(enabled: adSkipEnabled, duration: duration) {
            // Off the main actor: two readings of a playlist, and a detector pass over each.
            Task.detached(priority: .utility) {
                let plan = await HLSAdPlanner.plan(for: url, fetch: HLSAdPlanner.fetcher(headers: headers))
                await MainActor.run { PlaybackSession.shared.adoptAdPlan(plan, for: planned) }
            }
        }
        guard adSkip.plan != nil else { return .milliseconds(250) }
        // IOS-POC-45E: the ads in this engine's clock, for a downloaded subtitle.
        syncSubtitleClock(engine)
        let position = engine.currentTime
        let rate = engine.rate
        let wasSuspended = adSkip.suspensionReason != nil
        let target = adSkip.automaticTarget(position: position, duration: duration, rate: rate,
                                            playing: engine.isPlaying, engine: engine.kind,
                                            enabled: adSkipEnabled, endingThreshold: adEndingThreshold,
                                            now: .now)
        if !wasSuspended, let reason = adSkip.suspensionReason {
            Self.log.notice("[adskip] \(self.itemTitle, privacy: .public) stopped on \(engine.kind.shortName, privacy: .public): \(reason, privacy: .public)")
        }
        if let target {
            Self.log.notice("[adskip] \(self.itemTitle, privacy: .public) skip from=\(Int(position * 1000))ms to=\(Int(target * 1000))ms on \(engine.kind.shortName, privacy: .public)")
            router.refreshSubtitleTiming(at: target)
            engine.seek(toSeconds: target)
            return .milliseconds(100)
        }
        // An ad entered or left by playing on. At the router's position, which is the start asked
        // for while the engine still reads 0 from a load (it would undo what the load was given).
        router.refreshSubtitleTiming()
        // Paused or stalled: read often enough that playing again is seen at once.
        guard engine.isPlaying else { return .milliseconds(100) }
        // Wake at the next range's start rather than a tick after it.
        guard let until = adSkip.secondsUntilNextRange(position: position, rate: rate, engine: engine.kind,
                                                       duration: duration, enabled: adSkipEnabled)
        else { return .milliseconds(250) }
        return .milliseconds(Int((until > 0 ? min(max(until, 0.01), 0.1) : 0.1) * 1000))
    }

    private func adoptAdPlan(_ plan: HLSAdPlan, for generation: Int) {
        guard adSkip.adopt(plan, for: generation) else { return }
        let ranges = plan.timeline.ranges.map { "\($0.startMs)-\($0.endMs)" }.joined(separator: ",")
        Self.log.notice("[adskip] \(self.itemTitle, privacy: .public) plan \(plan.timeline.reason, privacy: .public) ranges=\(ranges.isEmpty ? "none" : ranges, privacy: .public) discontinuity=\(plan.hasDiscontinuity ? "yes" : "no", privacy: .public)")
    }

    /// A seek the viewer makes into a detected ad lands at its end; any other is left alone.
    private func adSeekTarget(_ seconds: Double) -> Double {
        guard let engine else { return seconds }
        let target = adSkip.manualTarget(seconds, duration: engine.duration, engine: engine.kind,
                                         enabled: adSkipEnabled, endingThreshold: adEndingThreshold, now: .now)
        if target != seconds {
            Self.log.notice("[adskip] \(self.itemTitle, privacy: .public) seek into an ad at \(Int(seconds * 1000))ms lands at \(Int(target * 1000))ms")
        }
        return target
    }

    /// How long this item took from being opened to actually playing (IOS-POC-15D) — the number to
    /// compare before and after a prefetch, beside the resolve time. Engine-agnostic: it asks the
    /// engine whether it is playing, so MPV is measured the same way. Reaching playback is also what
    /// retires the retry of a pre-resolved address.
    ///
    /// ponytail: a tenth-of-a-second poll that ends when playback starts or the item is replaced,
    /// stopped or closed (`reportItem` cancels it); an engine callback for "started" would be exact
    /// if this is ever too coarse. Under MPV "playing" is read from mpv's pause state, so it can come
    /// slightly before the first frame.
    ///
    /// IOS-POC-17F: the same watch is what notices a start that never comes. An engine still
    /// preparing or buffering `PlayerRouter.startupTimeout(for:)` after it was handed the item is
    /// replaced by the other engine — once per attempt, never as an error. `ready` (loaded but
    /// paused) is not a stuck start and is left alone.
    ///
    /// IOS-POC-27A: only the time the viewer means it to play counts, so a viewer who pauses a slow
    /// start is not switched and played anyway; and a native start that is given up on says why.
    private func watchStartup() {
        startupWatch?.cancel()
        loadedAt = .now
        startupClock.restart(at: monotonicSeconds)
        startupMilliseconds = nil
        readyMilliseconds = nil
        startupWatch = Task { @MainActor in
            while !Task.isCancelled {
                // W-262: the spider proxy found the episode being opened is VVC (ByteVC2), which AVPlayer
                // cannot decode: hand it to MPV now instead of after the native start timeout. A warmed
                // next episode is known before it opens and starts on MPV in `PlayerRouter.open`.
                if engineKind == .native, startupMilliseconds == nil, let url = router.request?.target.url,
                   SpiderProxyServer.prefersMPV(url), router.select(.mpv, playing: true) {
                    Self.log.notice("[playback] \(self.itemTitle, privacy: .public) is VVC — moved to MPV before it started")
                }
                if readyMilliseconds == nil, let engine, ![.idle, .preparing].contains(engine.state), let loadedAt {
                    readyMilliseconds = Int((ContinuousClock.now - loadedAt) / .milliseconds(1))
                }
                if let engine, !engine.isPlaying {
                    let stuck = engineKind
                    // On AirPlay or in AVKit's PiP window, MPV would take the video off the TV or
                    // out of the window, so a native start keeps the pre-27A 20 s there.
                    let presentedElsewhere = stuck == .native
                        && (player.isExternalPlaybackActive || pictureInPictureActive)
                    // W-203: re-read each tick — the live budget counts only in the foreground.
                    let timeout = PlayerRouter.startupTimeout(
                        for: stuck, presentedElsewhere: presentedElsewhere,
                        liveBudgetCounting: lineObserver != nil && UIApplication.shared.applicationState != .background)
                    // The switch restarts the clock for the engine taking over, through `onEngineChange`.
                    if startupClock.timedOut(now: monotonicSeconds, intends: engine.rate != 0,
                                             stuck: [.preparing, .buffering].contains(engine.state),
                                             timeout: timeout) {
                        // Read before the switch: handing over tears the native item down, and its
                        // error log with it.
                        let diagnosis = stuck == .native ? nativeStartupDiagnosis() : nil
                        if router.startupTimedOut() {
                            Self.log.notice("[playback] \(self.itemTitle, privacy: .public) not started on \(stuck.shortName, privacy: .public) after \(Int(timeout))s — trying \(self.engineKind.shortName, privacy: .public)")
                            if let diagnosis {
                                Self.log.notice("\(diagnosis.line, privacy: .public)")
                                onNotice?(diagnosis.reason.notice(from: stuck, to: engineKind))
                            }
                        } else if let failure = (diagnosis?.reason
                                                 ?? (engine.state == .preparing ? .neverReady : .unknown)).givenUp {
                            // W-253: both engines had their turn; a start that is not coming is shown failed
                            // rather than spinning on (W-252: native sat on -1008 with nothing to play).
                            Self.log.notice("[playback] \(self.itemTitle, privacy: .public) not started on \(stuck.shortName, privacy: .public) after \(Int(timeout))s and no engine left — shown failed")
                            if let diagnosis { Self.log.notice("\(diagnosis.line, privacy: .public)") }
                            router.giveUp(failure)
                            return
                        }
                    }
                }
                if let engine, engine.isPlaying, let loadedAt {
                    let milliseconds = Int((ContinuousClock.now - loadedAt) / .milliseconds(1))
                    startupMilliseconds = milliseconds
                    // A copy keeps its retry past the start (W-243 C3); `recoversFailure` bounds it.
                    if copyRetryUntil == nil { retryWithoutPrefetch = nil }
                    notePlayHealth(succeeded: true)
                    lineObserver?(.started)
                    carrySubtitle(mediaSelection)
                    // W-247: the moment the old `started` line used, kept to show how far it ran ahead.
                    Self.log.notice("[playback] playing \(self.itemTitle, privacy: .public) on \(self.engineKind.shortName, privacy: .public) in \(milliseconds)ms after open")
                    // The started line waits for the picture to move.
                    guard let moved = await firstAdvance(on: engine.kind, since: loadedAt) else { return }
                    startupMilliseconds = moved // the summary's startup=; every other reader only asks whether it is set
                    // W-263 review C1: only a picture that moved ends the line round. AVPlayer can
                    // report playing with no data (W-246: 72 ms, then -1008 14 s later), and a round
                    // reset by that would bounce between two dead lines past its time limit.
                    vodLineObserver?(.started)
                    Self.log.notice("[playback] started \(self.itemTitle, privacy: .public) on \(self.engineKind.shortName, privacy: .public) in \(moved)ms after open (ready \(self.readyMilliseconds.map { "\($0)ms" } ?? "?", privacy: .public)); resolve \(self.resolution, privacy: .public); content=\(self.contentNote, privacy: .public)")
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// IOS-POC-36: when the engine a switch handed the item actually plays — the `[playback]` line a
    /// handoff was missing once the item had already started on the engine before it, which ends
    /// `watchStartup`. Only a log line: no timeout, no switch, nothing a viewer sees. Paused, it
    /// waits for play; it gives up after a minute, and the next switch or item replaces it.
    private func watchHandoff(to kind: PlaybackEngineKind) {
        handoffWatch?.cancel()
        let since = ContinuousClock.now
        let reason = router.switchReason
        handoffWatch = Task { @MainActor in
            while !Task.isCancelled, ContinuousClock.now - since < .seconds(60) {
                if let engine, engine.kind == kind, engine.isPlaying {
                    self.carrySubtitle(self.mediaSelection)
                    guard let milliseconds = await firstAdvance(on: kind, since: since) else { return }
                    // W-263 review: an engine that took over also ends the line round once it moves.
                    self.vodLineObserver?(.started)
                    Self.log.notice("[playback] started \(self.itemTitle, privacy: .public) on \(kind.shortName, privacy: .public) in \(milliseconds)ms after the switch (\(reason, privacy: .public))")
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// W-247: milliseconds from `since` until `kind` plays with its playhead moving forward. AVPlayer
    /// said `.playing` 72 ms into an item it had no byte of yet (W-246), so `isPlaying` alone is not a
    /// start. A forward step under 2 s between two 50 ms ticks is playback; a seek landing is not.
    /// Nil once `kind` is no longer the engine, or after a minute — the caller then logs no start.
    private func firstAdvance(on kind: PlaybackEngineKind, since: ContinuousClock.Instant) async -> Int? {
        var last: Double?
        while !Task.isCancelled, ContinuousClock.now - since < .seconds(60) {
            guard let engine, engine.kind == kind else { return nil }
            let now = engine.currentTime
            if engine.isPlaying, let last, now > last, now - last < 2 {
                return Int((ContinuousClock.now - since) / .milliseconds(1))
            }
            last = engine.isPlaying ? now : nil
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// IOS-POC-27A: what the native item holds when its start is given up on — its status, why the
    /// player waits, and the last error-log entry — as one log line and the reason the screen shows.
    /// The line is public, and a media address carries tokens, so addresses and free text go through
    /// `PlaybackLogRedaction`; the entry's `uri` and `serverAddress` never go in whole.
    private func nativeStartupDiagnosis() -> (line: String, reason: PlaybackStartupReason)? {
        guard let item = player.currentItem else { return nil }
        let events = item.errorLog()?.events ?? []
        let status = events.reversed().lazy
            .compactMap { PlaybackFailure.httpStatus(statusCode: $0.errorStatusCode, comment: $0.errorComment) }
            .first
        let last = events.last
        let waiting = player.reasonForWaitingToPlay
        let reason = PlaybackStartupReason(httpStatus: status, ready: item.status == .readyToPlay,
                                           tooSlow: waiting == .toMinimizeStalls,
                                           evaluating: waiting == .evaluatingBufferingRate)
        let itemError = item.error as NSError?
        let line = "[playback] native start given up: reason=\(reason) item=\(item.status.rawValue)"
            + " control=\(player.timeControlStatus.rawValue)"
            + " waiting=\(waiting?.rawValue ?? "none")"
            + " error-log=\(events.count)"
            + " last=\(last.map { "\($0.errorDomain) \($0.errorStatusCode)" } ?? "none")"
            + " comment=\(PlaybackLogRedaction.comment(last?.errorComment))"
            + " uri=\(PlaybackLogRedaction.urlSummary(last?.uri))"
            + " item-error=\(itemError.map { "\($0.domain) \($0.code)" } ?? "none")"
            + " buffer=\(Self.oneDecimal(bufferAhead(of: item)))s"
        return (line, reason)
    }

    /// One line per item when it is replaced, stopped or closed (IOS-POC-15D): how it started, and
    /// what held it back — enough to tell a slow provider or resolver, a thin buffer, a weak CDN, too
    /// large a variant and a struggling decoder apart without reading every transition.
    private func reportItem() {
        handoffWatch?.cancel()
        guard loadedAt != nil else { return }
        startupWatch?.cancel()
        loadedAt = nil
        let startup = startupMilliseconds.map { "\($0)ms" } ?? "never"
        var line = "[playback] summary \(itemTitle) engine=\(engineKind.shortName)"
            + " resolve=\(resolution.isEmpty ? "n/a" : resolution) startup=\(startup)"
        // The network reading is AVPlayer's; MPV's cache is measured in its own parity stage.
        if engineKind == .native {
            let limits = limitSamples.isEmpty ? "none"
                : limitSamples.map { "\($0.key):\($0.value)" }.sorted().joined(separator: ",")
            line += " stalls=\(stalls) worst=\(worstState) final=\(network.state)"
                + " dropped=\(droppedFrames) limits=\(limits) variants=\(variantCount)"
        }
        Self.log.notice("\(line, privacy: .public)")
    }

    /// W-334: AVFoundation's own reading of the video track, whatever the address. AVPlayer plays a VVC or
    /// ByteVC2 MP4 as sound over no picture and never fails, and the address checks miss some: the proxy's
    /// mark can come after the start (W-262), a script's moov can lie past the probe's 512 KB (W-269), and
    /// any other address is never probed. Such a track moves to MPV, even once native has "started".
    private func moveVVCToMPV(_ asset: AVURLAsset, item: AVPlayerItem, url: URL) {
        Task { @MainActor [weak self, weak item] in
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let format = try? await track.load(.formatDescriptions).first else { return }
            let subtype = CMFormatDescriptionGetMediaSubType(format)
            let fourCC = String(decoding: [24, 16, 8, 0].map { UInt8((subtype >> $0) & 0xFF) }, as: UTF8.self)
            guard MP4SampleEntry.needsMPV.contains(fourCC), let self, let item, self.player.currentItem === item,
                  self.engineKind == .native, self.router.request?.target.url == url,
                  self.router.select(.mpv, playing: true) else { return }
            Self.log.notice("[playback] \(self.itemTitle, privacy: .public) is \(fourCC, privacy: .public) — moved to MPV (AVFoundation track)")
        }
    }

    /// The AVPlayer half of what `load` used to do, unchanged apart from reading the request.
    /// `AVPlayerEngine.load` is its only caller.
    fileprivate func loadNative(_ request: PlaybackLoadRequest) {
        let asset = Self.asset(for: request.target.url, headers: request.target.headers)
        let item = AVPlayerItem(asset: asset)
        moveVVCToMPV(asset, item: item, url: request.target.url)

        // **The viewer's silent 2.5× and 3×, reported 2026-09-23.**
        //
        // `AVAudioTimePitchAlgorithmLowQualityZeroLatency` supports exactly 0.5, 0.666, 0.8, 1,
        // 1.25, 1.5 and 2 — and **drops the audio entirely at any other rate**. That list is the
        // viewer's report: the speeds that go silent are precisely the two IOS-POC-16 added which
        // are not on it. `.timeDomain` covers 1/32× to 32×, keeps pitch, and is the cheaper of the
        // two algorithms that do, which matters for speech at 3× on a phone.
        //
        // Set on the item because that is where the property lives; a player-level default would
        // not survive `replaceCurrentItem`.
        item.audioTimePitchAlgorithm = .timeDomain

        // IOS-POC-15A. `preferredPeakBitRate` is **0 and stays 0**: it is a ceiling on what AVPlayer
        // may download, not a way to make it download faster, so a fixed low value would pin a good
        // connection to a bad picture for the whole episode. Nothing `PlaybackBufferPolicy` returns
        // can raise it off zero — `noStateEverCapsPeakBitRate` is that assertion.
        item.preferredPeakBitRate = 0
        // W-376: a spider's loopback proxy caps AVPlayer's read-ahead like MPV's `cache-secs=10` so the
        // site's serial Python queue goes idle once buffered instead of competing with the next episode.
        if SpiderProxyServer.serves(request.target.url) {
            let capped = PlaybackBufferPolicy.policy(for: .normal, kind: .onDemand, variantCount: 0,
                                                     rate: Double(request.rate), spiderProxy: true)
            item.preferredForwardBufferDuration = capped.forwardBufferSeconds
        }
        // `preferredForwardBufferDuration` is deliberately **not** set here. Until the item is ready
        // its duration is unknown, and live playback must not inherit a minute of VOD buffering; the
        // first sampler tick applies the policy once the runtime can actually be read. That also
        // keeps the start-up path exactly as it was, so nothing that opened before can open slower.

        // A new item is a new network. None of the previous stream's evidence applies to it.
        network = PlaybackNetworkMonitor()
        appliedPolicy = nil
        variantCount = 0
        stalls = 0
        bufferReportTicks = 0

        player.replaceCurrentItem(with: item)
        loadVariantCount(of: asset)
        // Carry the viewer's speed into the next episode. `defaultRate` is what `play()` reads, and
        // setting it before the call is what makes the new item start at that speed rather than
        // starting at 1× and being corrected a moment later.
        player.defaultRate = request.rate
        if request.startSeconds > 0 {
            // A seek issued now is honoured once the item is ready, which is why it goes before
            // play() rather than behind a readiness observer.
            let start = CMTime(seconds: request.startSeconds, preferredTimescale: 1000)
            if request.exactStart {
                // IOS-POC-26: a switch, fallback or reload lands where the viewer was, as mpv's
                // `start` and Android's ExoPlayer do. The default tolerance lands on the keyframe
                // before it; exact costs the decode from that keyframe, which mpv already pays.
                player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
            } else {
                player.seek(to: start)
            }
        }
        // A manual engine switch from a paused player loads paused (IOS-POC-17).
        guard request.autoplay else { return }
        player.play()
        // `play()` uses `defaultRate`, but AVKit is free to set `rate` directly, so state it once
        // more against the player that is now running.
        if request.rate != 1 { player.rate = request.rate }
    }

    /// `AVPlayer` sends request headers only through `AVURLAsset` options, and the key for them —
    /// `AVURLAssetHTTPHeaderFieldsKey` — is not in Apple's public headers, which is why it is spelled
    /// out here rather than referenced. It is what every player on the platform uses for this, and
    /// the failure mode if it ever stops working is the one we already had: the stream 403s. With no
    /// headers the asset is built exactly as before, so nothing that worked can regress.
    private static func asset(for url: URL, headers: [String: String]) -> AVURLAsset {
        guard !headers.isEmpty else { return AVURLAsset(url: url) }
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }
}

/// IOS-POC-17 — AVPlayer as an engine: the one `AVPlayer` `PlaybackSession` has always owned.
///
/// **A thin adapter on purpose.** Item creation, the 2.5×/3× audio fix and IOS-POC-15's buffer
/// policy stay in `PlaybackSession.loadNative` and its sampler exactly where they were; this answers
/// the engine contract with the same `AVPlayer` calls the session used to make directly.
@MainActor
final class AVPlayerEngine: PlaybackEngine {
    let kind = PlaybackEngineKind.native
    var onFailure: ((Error, Int?) -> Void)?
    var onEnded: (() -> Void)?
    var onMediaSelectionChange: ((PlaybackMediaSelection) -> Void)?

    private unowned let session: PlaybackSession
    private var player: AVPlayer { session.player }
    private var observers = [NSObjectProtocol]()
    private var itemStatus: NSKeyValueObservation?
    private var controlStatus: NSKeyValueObservation?
    /// `.failed` is terminal and the failure notification can follow it: one report per item.
    private weak var reportedItem: AVPlayerItem?
    private var lastAudioDiagnostic = ""
    /// IOS-POC-45: the session's downloaded subtitles, and the one the overlay draws. AVPlayer
    /// cannot side-load a subtitle into a streamed item, so a chosen one is drawn by the player
    /// screen (`OnlineSubtitleOverlay`) and the item's own legible track is switched off for it.
    private var externalSubtitles = [PlaybackExternalSubtitle]()
    private var selectedExternalID: String?

    /// What the overlay draws now; nil when no online subtitle is chosen.
    var activeExternalCues: SubtitleCues? {
        externalSubtitles.first { $0.id == selectedExternalID }?.cues
    }

    init(session: PlaybackSession) {
        self.session = session
        let center = NotificationCenter.default
        // Moved here from `PlaybackSession.init`. IOS-POC-36: only the item loaded **now** — an end
        // that reaches the main actor after the next episode replaced its item belongs to the item
        // before it, and taken as this one's it advanced once more and skipped the new episode.
        // Its identity crosses to the main actor, not the item, which is not `Sendable`.
        observers.append(center.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let ended = (note.object as AnyObject?).map(ObjectIdentifier.init)
            Task { @MainActor in
                guard let self, self.isCurrent(ended) else { return }
                self.onEnded?()
            }
        })
        // Until IOS-POC-17 a failed item was a silent black screen. Now it is classified: shown,
        // or — when it is the media AVFoundation cannot handle — handed to the other engine.
        observers.append(center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let failed = (note.object as AnyObject?).map(ObjectIdentifier.init)
            // IOS-POC-36: a replaced item's failure is not the new item's; handing it to the router
            // would fall back to the other engine for an item that is playing fine.
            Task { @MainActor in
                guard let self, self.isCurrent(failed) else { return }
                self.report(error)
            }
        })
        // W-83: a wait that starts a fraction of a second short of a known duration and is still there
        // two seconds later is the end AVPlayer never announces (an m4a resumed near its end). A second
        // end, should the real one follow, is dropped by `PlaybackEndGate`.
        controlStatus = session.player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, let item = self.player.currentItem, self.isStalledAtEnd(item) else { return }
                try? await Task.sleep(for: .seconds(2))
                guard self.player.currentItem === item, self.isStalledAtEnd(item) else { return }
                PlaybackSession.log.notice("[playback] stalled at \(self.player.currentTime().seconds)s of \(item.duration.seconds)s, taken as the end")
                self.onEnded?()
            }
        }
        itemStatus = session.player.observe(\.currentItem?.status, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                switch self.player.currentItem?.status {
                case .failed:
                    self.report(self.player.currentItem?.error)
                case .readyToPlay:
                    self.checkRate()
                    // W-375: over a spider's loopback proxy every pre-roll chunk is a serial call; once
                    // AVPlayer has `moov` and is ready, start as MPV does while keeping mid-stream stall waits.
                    if let item = self.player.currentItem,
                       let asset = item.asset as? AVURLAsset,
                       SpiderProxyServer.serves(asset.url)
                           || (LoopbackMP4Probe.applies(to: asset.url) && !NextEpisodePrefetch.serves(asset.url)),
                       !SpiderProxyServer.prefersMPV(asset.url),
                       !LoopbackMP4Probe.isVVC(asset.url),
                       self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                       !PlaybackRateSupport.needsOtherEngine(rate: self.player.defaultRate,
                                                             canPlayFastForward: item.canPlayFastForward) {
                        self.player.playImmediately(atRate: self.player.defaultRate)
                    }
                    // IOS-POC-45: a reloaded item picks its own legible default; an online
                    // subtitle chosen before the reload stays the one shown.
                    if self.selectedExternalID != nil { await self.selectEmbeddedSubtitle(nil) }
                    await self.refreshMediaSelection()
                default:
                    break
                }
            }
        }
    }

    func load(_ request: PlaybackLoadRequest) {
        lastAudioDiagnostic = ""
        onMediaSelectionChange?(PlaybackMediaSelection())
        session.loadNative(request)
    }

    private func isStalledAtEnd(_ item: AVPlayerItem) -> Bool {
        PlaybackEndStall.isAtEnd(
            waitingToMinimizeStalls: player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                && player.reasonForWaitingToPlay == .toMinimizeStalls,
            position: player.currentTime().seconds, duration: item.duration.seconds)
    }

    /// Whether a notification's item is the one loaded now.
    private func isCurrent(_ item: ObjectIdentifier?) -> Bool {
        item != nil && item == player.currentItem.map(ObjectIdentifier.init)
    }
    func play() { player.play() }
    func pause() { player.pause() }

    /// Exact tolerances, as the control bar's scrubber and ±10 s always had.
    func seek(toSeconds seconds: Double, landed done: @escaping @MainActor () -> Void) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            // IOS-POC-36: where it landed; `finished=false` is a seek a later one or a new item
            // replaced, which moved the playhead all the same.
            Task { @MainActor in
                done()
                guard let self else { return }
                let landed = String(format: "%.1f", self.currentTime)
                PlaybackSession.log.notice("[playback] seek landed \(landed, privacy: .public)s asked \(String(format: "%.1f", seconds), privacy: .public)s finished=\(finished) on 原生")
            }
        }
    }

    var currentTime: Double {
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }

    var duration: Double {
        guard let seconds = player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0
        else { return 0 }
        return seconds
    }

    var rate: Float { player.rate }

    /// `defaultRate` is what `play()` reads, so it is set whether or not anything is playing.
    func setRate(_ rate: Float) {
        player.defaultRate = rate
        if player.rate > 0 { player.rate = rate }
        checkRate()
    }

    /// IOS-POC-22 — above 2× AVPlayer needs the item's `canPlayFastForward` (`PlaybackRateSupport`).
    /// Checked once the item is ready, since the property means nothing before, and on every speed
    /// change after that. `player.rate` is the viewer's intent: non-zero while playing or waiting
    /// for data, zero when paused.
    private func checkRate() {
        guard let item = player.currentItem, item.status == .readyToPlay,
              PlaybackRateSupport.needsOtherEngine(rate: player.defaultRate,
                                                   canPlayFastForward: item.canPlayFastForward)
        else { return }
        let playing = player.rate != 0
        // Not from inside this engine's own call: moving the playback tears this engine down.
        Task { @MainActor [weak self] in
            guard let self, self.session.engine === self else { return }
            self.session.nativeCannotPlayRate(playing: playing)
        }
    }

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    var isLoaded: Bool { player.currentItem != nil }
    var isPlaying: Bool { player.timeControlStatus == .playing }

    var state: PlaybackEngineState {
        guard let item = player.currentItem else { return .idle }
        if player.timeControlStatus == .playing { return .playing }
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate { return .buffering }
        return item.status == .readyToPlay ? .ready : .preparing
    }

    /// The loaded range **containing the playhead**, as IOS-POC-15 established.
    var bufferedUntil: Double? {
        let now = player.currentTime()
        return player.currentItem?.loadedTimeRanges
            .map(\.timeRangeValue)
            .first { $0.containsTime(now) }
            .map { ($0.start + $0.duration).seconds }
    }

    func mediaSelection() async -> PlaybackMediaSelection {
        guard let item = player.currentItem else { return PlaybackMediaSelection() }
        let audioFacts = await Self.audioFacts(for: item.asset)
        let embedded = await mediaTrack(item: item, characteristic: .legible, kind: .subtitle, audioFacts: [])
        return PlaybackMediaSelection(
            subtitle: .subtitles(embedded: embedded, external: externalSubtitles,
                                 selectedExternalID: selectedExternalID),
            audio: await mediaTrack(item: item, characteristic: .audible, kind: .audio,
                                    audioFacts: audioFacts)
        )
    }

    /// IOS-POC-45. A chosen subtitle turns the item's own legible track off, so AVKit does not draw
    /// one under the overlay; the list goes back to the panel either way.
    func setExternalSubtitles(_ subtitles: [PlaybackExternalSubtitle], selectedID: String?) {
        externalSubtitles = subtitles
        if let selectedID {
            selectedExternalID = selectedID
        } else if !subtitles.contains(where: { $0.id == selectedExternalID }) {
            selectedExternalID = nil
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.selectedExternalID != nil { await self.selectEmbeddedSubtitle(nil) }
            await self.refreshMediaSelection()
        }
    }

    /// The item's legible track: `nil` turns it off where the group allows that.
    private func selectEmbeddedSubtitle(_ option: AVMediaSelectionOption?) async {
        guard let item = player.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
              option != nil || group.allowsEmptySelection else { return }
        item.select(option, in: group)
    }

    func selectMedia(_ kind: PlaybackMediaKind, id: String) async {
        // IOS-POC-45: an online subtitle is the overlay's, and choosing anything else ends it.
        if kind == .subtitle {
            if externalSubtitles.contains(where: { $0.id == id }) {
                selectedExternalID = id
                await selectEmbeddedSubtitle(nil)
                await refreshMediaSelection()
                return
            }
            selectedExternalID = nil
        }
        guard let item = player.currentItem else { return }
        let characteristic: AVMediaCharacteristic = kind == .audio ? .audible : .legible
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: characteristic) else {
            // An item with no legible group lists 「關閉」 only beside online subtitles.
            if kind == .subtitle { await refreshMediaSelection() }
            return
        }

        if kind == .subtitle, id == PlaybackMediaOption.subtitleOffID {
            item.select(nil, in: group)
            await refreshMediaSelection()
            return
        }

        let prefix = "native-\(kind.rawValue)-"
        guard id.hasPrefix(prefix), let index = Int(id.dropFirst(prefix.count)),
              group.options.indices.contains(index) else { return }
        // Preserve the existing AVFoundation selection path exactly; only the UI model changed.
        item.select(group.options[index], in: group)
        await refreshMediaSelection()
    }

    private func refreshMediaSelection() async {
        let selection = await mediaSelection()
        onMediaSelectionChange?(selection)
        await reportAudioDiagnostics(selection)
    }

    /// IOS-POC-45F: the item's subtitle list as one line, each time it changes.
    private var lastSubtitleList: String?

    private func logSubtitleList(_ status: String, _ options: [PlaybackMediaOption]) {
        let line = SubtitleTrackSummary.line(engine: "AVPlayer", status: status, options: options)
        guard line != lastSubtitleList else { return }
        lastSubtitleList = line
        PlaybackSession.log.notice("\(line, privacy: .public)")
    }

    private func mediaTrack(item: AVPlayerItem, characteristic: AVMediaCharacteristic,
                            kind: PlaybackMediaKind,
                            audioFacts: [NativeAudioTrackFacts]) async -> PlaybackMediaTrack? {
        // IOS-POC-45F: why a list is empty is logged (counts and error codes only), not swallowed.
        let loaded: AVMediaSelectionGroup?
        do {
            loaded = try await item.asset.loadMediaSelectionGroup(for: characteristic)
        } catch {
            let error = error as NSError
            if kind == .subtitle { logSubtitleList("error:\(error.domain)#\(error.code)", []) }
            return nil
        }
        guard let group = loaded, !group.options.isEmpty else {
            if kind == .subtitle { logSubtitleList(loaded == nil ? "nil" : "empty", []) }
            return nil
        }

        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        var options = [PlaybackMediaOption]()
        if kind == .subtitle, group.allowsEmptySelection {
            options.append(.init(id: PlaybackMediaOption.subtitleOffID, title: "關閉",
                                 isOff: true, fallbackName: "關閉"))
        }

        for (index, option) in group.options.enumerated() {
            let id = "native-\(kind.rawValue)-\(index)"
            var codecs = [String]()
            for subtype in option.mediaSubTypes {
                guard let raw = Self.fourCC(subtype.uint32Value) else { continue }
                let normalized = PlaybackMediaOption.normalizedCodec(raw) ?? raw
                if !codecs.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                    codecs.append(normalized)
                }
            }
            let matching = kind == .audio
                ? Self.matchingAudioFacts(for: option, index: index, optionCount: group.options.count,
                                          all: audioFacts)
                : []
            let channels = Self.common(matching.compactMap(\.channelCount))
            let layout = Self.common(matching.compactMap(\.channelLayout))
            let preciseCodec = Self.common(matching.compactMap(\.codec))
            // IOS-POC-45F: a caption, SDH or forced track says so in the panel.
            let role: PlaybackSubtitleRole
            if kind != .subtitle {
                role = .normal
            } else if option.mediaType == .closedCaption {
                role = .closedCaptions
            } else if option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) {
                role = .forced
            } else if option.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility),
                      option.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility) {
                role = .sdh
            } else {
                role = .normal
            }
            options.append(.init(
                id: id,
                title: option.displayName,
                language: option.extendedLanguageTag ?? option.locale?.identifier,
                codec: preciseCodec ?? (codecs.isEmpty ? nil : codecs.joined(separator: "/")),
                channelCount: channels,
                channelLayout: layout,
                fallbackName: kind == .audio ? "音軌 \(index + 1)" : "字幕 \(index + 1)",
                subtitleRole: role
            ))
        }
        if kind == .subtitle { logSubtitleList("ok", options) }

        let selectedID: String?
        if let selected, let index = group.options.firstIndex(of: selected) {
            selectedID = "native-\(kind.rawValue)-\(index)"
        } else if kind == .subtitle, group.allowsEmptySelection {
            selectedID = PlaybackMediaOption.subtitleOffID
        } else {
            selectedID = nil
        }
        return PlaybackMediaTrack(options: options, selectedID: selectedID)
    }

    private func reportAudioDiagnostics(_ selection: PlaybackMediaSelection) async {
        guard let selected = selection.audio?.selectedOption else { return }
        let active = await Self.activeAudioFacts(in: player.currentItem)
        let actual = active.count == 1 ? active[0] : nil
        let codec = actual?.codec ?? selected.codecDisplayName ?? "unknown"
        let count = actual?.channelCount ?? selected.channelCount
        let layout = actual?.channelLayout ?? selected.channelLayout ?? selected.channelDescription ?? "unknown"
        let line = "[audio] engine=AVPlayer selected=\(selected.displayName)"
            + " id=\(selected.id) language=\(selected.language ?? "n/a")"
            + " codec=\(codec) channels=\(count.map(String.init) ?? "unknown") layout=\(layout)"
        guard line != lastAudioDiagnostic else { return }
        lastAudioDiagnostic = line
        PlaybackSession.log.notice("\(line, privacy: .public)")
    }

    private struct NativeAudioTrackFacts {
        let language: String?
        let subtype: UInt32?
        let codec: String?
        let channelCount: Int?
        let channelLayout: String?
    }

    private static func audioFacts(for asset: AVAsset) async -> [NativeAudioTrackFacts] {
        let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        var facts = [NativeAudioTrackFacts]()
        for track in tracks {
            if let fact = await audioFact(for: track) { facts.append(fact) }
        }
        return facts
    }

    private static func activeAudioFacts(in item: AVPlayerItem?) async -> [NativeAudioTrackFacts] {
        guard let item else { return [] }
        var facts = [NativeAudioTrackFacts]()
        for itemTrack in item.tracks where itemTrack.isEnabled {
            guard let track = itemTrack.assetTrack, track.mediaType == .audio,
                  let fact = await audioFact(for: track) else { continue }
            facts.append(fact)
        }
        return facts
    }

    private static func audioFact(for track: AVAssetTrack) async -> NativeAudioTrackFacts? {
        let extendedLanguage = try? await track.load(.extendedLanguageTag)
        let languageCode = try? await track.load(.languageCode)
        let language = extendedLanguage ?? languageCode
        let descriptions = (try? await track.load(.formatDescriptions)) ?? []
        guard let description = descriptions.first else {
            return NativeAudioTrackFacts(language: language, subtype: nil, codec: nil,
                                         channelCount: nil, channelLayout: nil)
        }
        let subtype = CMFormatDescriptionGetMediaSubType(description)
        let codec = PlaybackMediaOption.normalizedCodec(fourCC(subtype))
        let channelCount = CMAudioFormatDescriptionGetStreamBasicDescription(description)
            .map { Int($0.pointee.mChannelsPerFrame) }
        var layoutSize = 0
        let layout = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &layoutSize)
            .map { String(format: "tag:0x%08X", $0.pointee.mChannelLayoutTag) }
        return NativeAudioTrackFacts(language: language, subtype: subtype, codec: codec,
                                     channelCount: channelCount, channelLayout: layout)
    }

    private static func matchingAudioFacts(for option: AVMediaSelectionOption, index: Int,
                                           optionCount: Int,
                                           all: [NativeAudioTrackFacts]) -> [NativeAudioTrackFacts] {
        let wantedLanguage = PlaybackMediaOption.canonicalLanguageCode(
            option.extendedLanguageTag ?? option.locale?.identifier
        )
        let wantedSubtypes = Set(option.mediaSubTypes.map(\.uint32Value))
        let exact = all.filter { fact in
            let languageMatches = wantedLanguage == nil
                || PlaybackMediaOption.canonicalLanguageCode(fact.language) == wantedLanguage
            let subtypeMatches = wantedSubtypes.isEmpty
                || fact.subtype.map(wantedSubtypes.contains) == true
            return languageMatches && subtypeMatches
        }
        if !exact.isEmpty { return exact }

        // Some containers omit language metadata. Fall back to positional pairing only when the
        // option and physical audio-track counts agree; otherwise leaving channels unknown is safer
        // than labelling one language with another track's layout.
        if optionCount == all.count, all.indices.contains(index) { return [all[index]] }
        return []
    }

    private static func common<T: Hashable>(_ values: [T]) -> T? {
        let unique = Set(values)
        return unique.count == 1 ? unique.first : nil
    }

    private static func fourCC(_ code: UInt32) -> String? {
        let bytes = [
            UInt8((code >> 24) & 0xff), UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff), UInt8(code & 0xff)
        ]
        return String(bytes: bytes, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func teardown() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        itemStatus?.invalidate()
        itemStatus = nil
        controlStatus?.invalidate()
        controlStatus = nil
        onFailure = nil
        onEnded = nil
        onMediaSelectionChange = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    /// The failure and the HTTP status the item's error log holds, if any — the evidence that
    /// keeps a 403 served as an HTML page from reading as "format not recognized".
    private func report(_ error: Error?) {
        guard let item = player.currentItem, item !== reportedItem else { return }
        reportedItem = item
        let status = item.errorLog()?.events.reversed().lazy
            .compactMap { PlaybackFailure.httpStatus(statusCode: $0.errorStatusCode, comment: $0.errorComment) }
            .first
        onFailure?(error ?? item.error ?? NSError(domain: "AVFoundationErrorDomain", code: -11800), status)
    }
}

/// The playback bar, drawn by this app rather than by AVKit (IOS-POC-16).
///
/// It exists because AVKit's own transport bar cannot be extended on iOS and its visibility cannot
/// be observed there either — both sets of API are tvOS-only. Owning the bar is what lets the
/// opening and ending controls live **in** it and disappear **with** it, instead of sitting on the
/// video permanently the way IOS-POC-5S-2's first attempt did.
///
/// **Its second-level choices are panels it draws itself (IOS-POC-16B), not SwiftUI `Menu`s.** A
/// `Menu` reports neither opening nor closing, so the five-second auto-hide faded the bar — and the
/// menu's anchor with it — out from under a viewer mid-choice, and the quarter-second redraws made
/// it flicker (reported on the device). `PlayerChrome` says which panel is open: one at most, and
/// while one is, the bar does not hide.
///
/// Everything here drives `PlaybackSession`. No second playback state, no second player, and the
/// same bar and panels whichever engine is playing.
private struct PlayerControlBar: View {
    @ObservedObject private var displayModel = TaiwanDisplay.shared
    let session: PlaybackSession
    /// Seconds. Owned by `PlayerView`, which runs the periodic observer.
    let position: Double
    let duration: Double
    /// Seconds already buffered ahead, or nil when nothing has been reported yet.
    let buffered: Double?
    /// IOS-POC-27A: whether the viewer means it to play — also while it waits for data. The toggle
    /// follows this, not `isPlaying`, so a stall offers pause instead of a ▶ that does nothing.
    let intendsToPlay: Bool
    /// The chosen speed, observed rather than read from the session on each render: a plain class
    /// publishes nothing, so a label reading it directly would only refresh when something else
    /// happened to redraw the body.
    let rate: Float
    /// IOS-POC-35: 上一集／下一集 — nil draws neither, a false side is greyed out.
    let episodeSteps: EpisodeSteps?
    /// The title's opening/ending, mirrored by `PlayerView`.
    let watching: WatchHistory?
    let media: PlaybackMediaSelection
    /// IOS-POC-45: the online subtitle search for this video, shown under the subtitle panel's
    /// tracks. Nil only when nothing is loaded.
    let online: OnlineSubtitleSession?
    /// IOS-POC-17: the engine **actually** playing — not the settings page's default.
    let engine: PlaybackEngineKind
    let selectEngine: (PlaybackEngineKind) -> Void
    /// W-204: 片名 and 集數 beside the close button; empty draws nothing.
    var title = ""
    /// IOS-POC-59 U3: live plays at 1× only, so it offers no speed menu.
    var live = false
    /// The open panel, if any. `PlayerView`'s `PlayerChrome` owns it.
    let panel: PlayerPanel?
    /// A bar button: opens its panel, or closes it when it is the one already open.
    let toggle: (PlayerPanel) -> Void
    let dismissPanel: () -> Void
    /// Any control being touched restarts the auto-hide countdown, so the bar cannot vanish under
    /// a finger that is using it.
    let interacted: () -> Void
    /// An opening/ending edit landed — refresh the mirror, so the panel shows what was actually
    /// kept (the clamp and Android's markable window can both keep a different number).
    let skipEdited: () -> Void
    /// A subtitle or audio track was selected; the loaded selection has to be read again for the
    /// checkmark to move.
    let mediaChanged: () -> Void
    let close: () -> Void

    /// Seconds, while a drag owns the scrubber. Nil means the observer's value is authoritative.
    @State private var scrubbing: Double?
    /// VoiceOver lands on a panel's title when it opens, instead of staying on the bar…
    @AccessibilityFocusState private var panelFocused: Bool
    /// …and back on the button that opened it when it closes, however it closed, instead of falling
    /// to the first element on the screen.
    @AccessibilityFocusState private var barFocus: PlayerPanel?
    /// The open panel's rows, measured, so a short list gets a short sheet.
    @State private var rowsHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The speeds the viewer picked (2026-09-23). `AVPlaybackSpeed.systemDefaultSpeeds` is AVKit's
    /// and is not reachable once its bar is gone, so this list is ours to choose. It lives in
    /// `PlaybackSpeedPreference.choices` since IOS-POC-29, so the settings page's default speed can
    /// only ever name a speed this menu shows.
    private static let speeds = PlaybackSpeedPreference.choices

    /// Every control answers a 48 pt square (Apple's minimum is 44) while drawing exactly what it
    /// drew before: the square is the touch area, not the glyph.
    static let hitTarget: CGFloat = 48
    /// Where the top row ends. A landscape drawer starts below it, so the buttons that open, switch
    /// and close panels stay reachable while one is open.
    private static let topRowHeight: CGFloat = 8 + hitTarget

    /// `2` rather than `2.0`, `1.25` rather than `1.2500001`.
    ///
    /// Interpolating a `Float` prints its own idea of the value — `2.0×` for a whole number, and
    /// binary-rounding artefacts for anything that is not exact. Two fraction digits at most, and
    /// no trailing zeros.
    private static func label(_ speed: Float) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    /// The same speed for VoiceOver, which reads 「×」 as 「乘」.
    private static func spoken(_ speed: Float) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2))) + " 倍"
    }

    private static func selectedName(_ track: PlaybackMediaTrack) -> String {
        track.selectedOption?.displayName ?? ""
    }

    private var shown: Double { scrubbing ?? position }
    /// W-86: a live stream (the engine reports no duration) has no total; `00:00` read as a length.
    private var total: String { duration > 0 ? PlayerView.clock(duration) : "--:--" }

    var body: some View {
        VStack(spacing: 0) {
            topRow
            Spacer(minLength: 0)
            transport
            scrubber
        }
        // Stated, not inferred. An overlay proposes the parent's size, but a `Spacer` only pushes
        // within a container that actually took it — and one child with no intrinsic size is enough
        // to leave the stack sized to its content instead, which puts the transport and the
        // scrubber wherever the stack happens to end rather than at the bottom of the screen.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .foregroundStyle(.white)
        .background {
            // Legibility over bright video, without hiding it: dark at the edges, clear in the
            // middle where the picture matters.
            LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.65)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        // After the padding, so a panel spans the whole safe area rather than the bar's margins.
        .overlay { panelHost }
        .onChangeCompat(of: panel) { old, new in
            if new == nil, let old { barFocus = old }
        }
    }

    // MARK: Top row — the way out, and the routes

    private var topRow: some View {
        // 6 pt between 48 pt targets is the 54 pt pitch the 36 pt glyphs always had.
        HStack(spacing: 6) {
            // **The only way out of the player.** IOS-POC-10I deleted the swipe-to-dismiss after
            // measuring that AVKit's own X did the job; with AVKit's bar gone that X is gone too,
            // so this button is what stops the viewer being trapped on this screen.
            Button(action: { interacted(); close() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.4), in: Circle())
                    .playerHitTarget()
            }
            .accessibilityLabel("關閉播放器")

            // Takes only what the buttons leave (priority -1), so a long title truncates instead —
            // in the middle, so the 集數 at its end stays readable.
            Text(zhTW: title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(-1)

            // What the running engine cannot do is not drawn, rather than drawn and dead. A choice
            // of one decides nothing, so a track button needs more than one option (IOS-POC-5Q).
            // IOS-POC-45: with online search the subtitle panel is a choice even for a video with
            // no embedded subtitles.
            if (media.subtitle?.options.count ?? 0) > 1 || online != nil {
                panelButton(.subtitle, value: zhTW(media.subtitle.map(Self.selectedName) ?? "")) {
                    Image(systemName: "captions.bubble").font(.system(size: 17))
                }
            }
            if let audio = media.audio, audio.options.count > 1 {
                panelButton(.audio, value: zhTW(Self.selectedName(audio))) {
                    Image(systemName: "waveform").font(.system(size: 17))
                }
            }
            // IOS-POC-17E: only when the source offers more than one entry.
            if let quality = session.quality, quality.offersChoice {
                panelButton(.quality, value: zhTW(quality.name)) {
                    Text(zhTW: quality.name.isEmpty ? "畫質" : quality.name)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: 80)
                }
            }
            if !live {
                panelButton(.speed, value: Self.spoken(rate)) {
                    Text(Self.label(rate)).font(.footnote.weight(.semibold))
                }
            }
            // IOS-POC-17: the label is the engine playing now.
            panelButton(.engine, value: engine.displayName) {
                Text(engine.shortName).font(.footnote.weight(.semibold))
            }

            // AirPlay. `AVRoutePickerView` is public and is the whole control, so there is nothing
            // to reimplement — AVKit's bar was only ever hosting the same view.
            if engine.supportsAirPlay {
                RoutePickerButton()
                    .frame(width: Self.hitTarget, height: Self.hitTarget)
                    .accessibilityLabel("AirPlay")
            }
        }
        // `topRowHeight` is where a landscape drawer starts; past this size the row would outgrow it.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func panelButton<Glyph: View>(_ target: PlayerPanel, value: String = "",
                                          @ViewBuilder glyph: () -> Glyph) -> some View {
        Button { toggle(target) } label: { glyph().playerHitTarget() }
            .accessibilityLabel(target.title)
            .accessibilityValue(value)
            .accessibilityAddTraits(panel == target ? .isSelected : [])
            // VoiceOver comes back here when the panel this button opened closes.
            .accessibilityFocused($barFocus, equals: target)
    }

    // MARK: Transport

    private var transport: some View {
        // 36 pt between 48 pt targets keeps the glyph centres where 44 pt between bare glyphs had them.
        // IOS-POC-35: five targets need 20 pt (48 × 4 + 52 + 4 × 20 = 324 pt of a 370 pt portrait row).
        HStack(spacing: episodeSteps == nil ? 36 : 20) {
            if let episodeSteps {
                episodeButton(forward: false, enabled: episodeSteps.previous)
            }
            Button(action: { interacted(); session.skip(by: -10) }) {
                Image(systemName: "gobackward.10").font(.system(size: 28)).playerHitTarget()
            }
            .accessibilityLabel("倒退 10 秒")

            Button(action: { interacted(); session.control(intendsToPlay ? "pause" : "play") }) {
                Image(systemName: intendsToPlay ? "pause.fill" : "play.fill")
                    .font(.system(size: 40))
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(intendsToPlay ? "暫停" : "播放")

            Button(action: { interacted(); session.skip(by: 10) }) {
                Image(systemName: "goforward.10").font(.system(size: 28)).playerHitTarget()
            }
            .accessibilityLabel("前進 10 秒")
            if let episodeSteps {
                episodeButton(forward: true, enabled: episodeSteps.next)
            }
        }
        .padding(.bottom, 14)
    }

    /// Greyed rather than hidden at the first or last episode (the user's choice, 2026-09-29), so
    /// the row does not shift; VoiceOver reads it as unavailable.
    private func episodeButton(forward: Bool, enabled: Bool) -> some View {
        Button(action: { interacted(); session.stepEpisode(forward: forward) }) {
            Image(systemName: forward ? "forward.end.fill" : "backward.end.fill")
                .font(.system(size: 24))
                .playerHitTarget()
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(forward ? "下一集" : "上一集")
    }

    // MARK: Scrubber, and the opening/ending beside it

    private var scrubber: some View {
        // 10 pt, so the opening/ending buttons' enlarged touch area (10 pt above the capsule) ends
        // where the slider's begins instead of overlapping it.
        VStack(spacing: 10) {
            PlaybackSlider(value: shown, bounds: duration, buffered: buffered,
                           onChange: { scrubbing = $0; interacted() },
                           onCommit: { seconds in
                               scrubbing = nil
                               session.seek(toSeconds: seconds)
                               interacted()
                           })
                .frame(height: 44)
                .accessibilityLabel("播放進度")
                .accessibilityValue("\(PlayerView.clock(shown)) / \(total)")

            HStack(spacing: 10) {
                Text(PlayerView.clock(shown))
                    .monospacedDigit()
                Spacer(minLength: 8)
                // IOS-POC-5S-2's four operations, unchanged. This is what the whole stage was for:
                // they are in the bar, so they leave with it.
                if watching != nil {
                    skipButton(.opening, offset: \.openingOffset)
                    skipButton(.ending, offset: \.endingOffset)
                }
                Spacer(minLength: 8)
                Text(total)
                    .monospacedDigit()
            }
            .font(.caption)
        }
    }

    /// The opening or ending capsule, which opens its panel. The capsule stays its drawn size; the
    /// touch area reaches 10 pt above and below it, 44 pt in all, without moving the scrubber.
    private func skipButton(_ target: PlayerPanel, offset: KeyPath<WatchHistory, Double>) -> some View {
        let current = watching?[keyPath: offset] ?? 0
        return Button { toggle(target) } label: {
            Text(current > 0 ? "\(target.title) \(PlayerView.clock(current / 1000))" : target.title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(panel == target ? 0.32 : 0.18), in: Capsule())
                // Taller only: widening it too would hand the gap between the two capsules to
                // whichever is drawn last.
                .padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        // The 10 pt above and below are touch area, not layout: the row keeps the capsule's height.
        .padding(.vertical, -10)
        .accessibilityLabel(target.title)
        .accessibilityValue(PlayerView.skipLabel(current))
        .accessibilityAddTraits(panel == target ? .isSelected : [])
        .accessibilityFocused($barFocus, equals: target)
    }

    // MARK: Panels (IOS-POC-16B)

    /// Where the open panel goes: a sheet from the bottom in portrait, a drawer on the trailing side
    /// in landscape — `PlayerPanelPlacement` decides, from the safe area this bar is laid out in.
    ///
    /// One view whose frame and alignment change with the placement, not one view per placement, so
    /// rotating with a panel open moves it instead of tearing it down and rebuilding it.
    private var panelHost: some View {
        GeometryReader { proxy in
            let placement = PlayerPanelPlacement.placement(in: proxy.size)
            let trailing: Double? = if case .trailing(let width) = placement { width } else { nil }
            let limit: Double = switch placement {
            case .bottom(let maxHeight, _): maxHeight
            case .trailing: max(Double(proxy.size.height - Self.topRowHeight) - 10, 0)
            }
            let clearance: Double = if case .bottom(_, let clearance) = placement { clearance } else { 0 }
            ZStack {
                if let panel {
                    // The header is one 48 pt row plus its divider; the rows get the rest.
                    panelCard(panel, trailing: trailing != nil,
                              rowsLimit: max(CGFloat(limit) - Self.hitTarget - 1, Self.hitTarget * 2))
                        .frame(width: trailing.map { CGFloat($0) })
                        .transition(reduceMotion
                                    ? .opacity
                                    : .move(edge: trailing != nil ? .trailing : .bottom)
                                        .combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: trailing != nil ? .topTrailing : .bottom)
            .padding(.top, trailing != nil ? Self.topRowHeight : 0)
            .padding(.bottom, CGFloat(clearance))
            // Scoped to the panel, not to the quarter-second values redrawing around it.
            .animation(.easeOut(duration: 0.2), value: panel)
        }
    }

    /// The card: a header, then the rows. Short lists size to their content; long ones — seven
    /// speeds, a source's qualities, a large text size — scroll inside `rowsLimit`.
    ///
    /// The rows are measured and the scroll view is given a definite height — the rows' own, or
    /// the room there is, whichever is less. Both `ViewThatFits` and a `fixedSize` card were tried
    /// first and each left the scroll view sized to all of its content, drawn past the bottom of
    /// the sheet (seen on the simulator), so the height is stated rather than negotiated.
    private func panelCard(_ panel: PlayerPanel, trailing: Bool, rowsLimit: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(panel.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($panelFocused)
                Spacer()
                Button(action: dismissPanel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .playerHitTarget()
                }
                .accessibilityLabel("關閉\(panel.title)")
            }
            .padding(.leading, 20)
            .padding(.trailing, 6)
            // The header's height is what `rowsLimit` subtracts; past this size it would outgrow it.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            Divider().overlay(.white.opacity(0.2))
            ScrollView {
                panelRows(panel)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
            }
            .modifier(CompatScrollBounceBasedOnSize())
            .frame(height: rowsHeight > 0 ? min(rowsHeight, rowsLimit) : rowsLimit)
            // A different panel starts at its own top, not at the last one's scroll offset.
            .id(panel)
        }
        .foregroundStyle(.white)
        .background {
            // A drawer is attached to the trailing edge and a sheet to the bottom one, so each
            // rounds only the corners that face the picture and runs out under the edge it sits on.
            // Opaque: the bar's own controls are underneath and must not read through.
            let corner: CGFloat = 16
            (trailing
             ? UnevenRoundedRectangle(topLeadingRadius: corner, bottomLeadingRadius: corner)
             : UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner))
                .fill(Color(white: 0.08))
                .ignoresSafeArea(edges: trailing ? .trailing : .bottom)
        }
        // The gaps between rows belong to the panel: a tap there must not fall through to the tap
        // surface underneath and close it.
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismissPanel() }
        .onAppear { panelFocused = true }
    }

    private func panelRows(_ panel: PlayerPanel) -> some View {
        VStack(spacing: 0) {
            switch panel {
            case .speed:
                ForEach(Self.speeds, id: \.self) { speed in
                    choiceRow(speed == 1 ? "正常" : Self.label(speed), selected: rate == speed,
                              spoken: speed == 1 ? nil : Self.spoken(speed)) {
                        session.setRate(speed)
                    }
                }
            case .quality:
                if let quality = session.quality {
                    ForEach(Array(quality.qualities.enumerated()), id: \.offset) { entry, option in
                        choiceRow(option.name.isEmpty ? "畫質 \(entry + 1)" : zhTW(option.name),
                                  selected: entry == quality.selected) {
                            session.selectQuality(entry)
                        }
                    }
                }
            case .engine:
                ForEach(PlaybackEngineKind.allCases, id: \.self) { kind in
                    choiceRow(kind.displayName, selected: kind == engine) { selectEngine(kind) }
                }
            case .subtitle:
                trackRows(media.subtitle, kind: .subtitle)
                subtitleEmptyState
                if SubtitleDelay.applies(to: engine, selectedSubtitleID: media.subtitle?.selectedID) {
                    SubtitleDelayRow(session: session)
                }
                if let online {
                    OnlineSubtitleSection(online: online, selectedSubtitleID: media.subtitle?.selectedID)
                }
            case .audio:
                trackRows(media.audio, kind: .audio)
            case .opening:
                skipControls(offset: \.openingOffset, mark: session.markOpening,
                             apply: session.setOpening)
            case .ending:
                skipControls(offset: \.endingOffset, mark: session.markEnding,
                             apply: session.setEnding)
            }
        }
    }

    /// IOS-POC-45F: what the panel says when the engine lists no embedded subtitle. Never "none":
    /// AVPlayer does not list captions a stream carries without declaring them, and MPV adds a
    /// caption track only once captions arrive.
    @ViewBuilder private var subtitleEmptyState: some View {
        switch SubtitleEmptyState.state(engine: engine, subtitles: media.subtitle) {
        case .none:
            EmptyView()
        case .provisional:
            Text("目前未偵測到內嵌字幕；隱藏式字幕（CC）可能在播放後才出現。")
                .font(.caption).foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 20).padding(.vertical, 8)
        case .tryMPV:
            VStack(alignment: .leading, spacing: 8) {
                Text("目前未偵測到內嵌字幕。有些串流的隱藏式字幕（CC）只有 MPV 讀得到。")
                    .font(.caption).foregroundStyle(.white.opacity(0.75))
                Button("改用 MPV 讀取內嵌字幕") { selectEngine(.mpv) }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
        }
    }

    /// One full-width single-choice row. Choosing applies and closes the panel.
    private func choiceRow(_ title: String, selected: Bool, spoken: String? = nil,
                           action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismissPanel()
        } label: {
            HStack(spacing: 12) {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                // Always laid out, only shown when selected, so the titles do not shift.
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20)
            // A minimum, not a height: a larger text size makes the row taller.
            .frame(maxWidth: .infinity, minHeight: Self.hitTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(spoken ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Subtitles and audio share one engine-neutral row model. Selection goes back through the
    /// active engine adapter, which turns the opaque id into AVMediaSelectionOption or mpv aid/sid.
    @ViewBuilder
    private func trackRows(_ track: PlaybackMediaTrack?, kind: PlaybackMediaKind) -> some View {
        if let track {
            ForEach(track.options) { option in
                choiceRow(zhTW(option.displayName), selected: option.id == track.selectedID) {
                    Task { @MainActor in
                        // IOS-POC-45H: the viewer's pick; a source's default no longer replaces it.
                        if kind == .subtitle { session.onlineSubtitles.session?.noteSubtitleChoice() }
                        await session.selectMedia(kind, id: option.id)
                        mediaChanged()
                    }
                }
            }
        }
    }

    /// The opening or ending: what it is set to now, then Android's four operations. It stays open
    /// — ±1 s is meant to be pressed more than once.
    ///
    /// `mark` reads the live position from the session, because a SwiftUI body is evaluated when the
    /// layout needs it rather than when the viewer taps, and ±1 s reads the session's record for the
    /// same reason.
    private func skipControls(offset: KeyPath<WatchHistory, Double>,
                              mark: @escaping () -> Void,
                              apply: @escaping (Double) -> Void) -> some View {
        let current = watching?[keyPath: offset] ?? 0
        // The value the session kept — the clamp and Android's markable window can both keep a
        // different one — refreshed on screen and spoken, since the focused button is not the label.
        let edited = {
            skipEdited()
            let message = "目前：\(PlayerView.skipLabel(session.record?[keyPath: offset] ?? 0))"
            if #available(iOS 17.0, *) {
                AccessibilityNotification.Announcement(message).post()
            } else {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
        let nudge = { (delta: Double) in
            apply((session.record?[keyPath: offset] ?? 0) + delta)
            edited()
        }
        return VStack(spacing: 10) {
            Text("目前：\(PlayerView.skipLabel(current))")
                .font(.subheadline.monospacedDigit())
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                skipAction("−1 秒") { nudge(-1000) }
                skipAction("設為目前位置") { mark(); edited() }
                skipAction("＋1 秒") { nudge(1000) }
            }
            // Disabled rather than hidden, so the panel does not reflow when it is set.
            skipAction("清除") { apply(0); edited() }
                .disabled(current <= 0)
                .opacity(current > 0 ? 1 : 0.45)
        }
        .padding(16)
    }

    private func skipAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: Self.hitTarget)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
    }
}

private extension View {
    /// IOS-POC-16B: a control's touch area, not its drawing — at least 48 × 48 around whatever the
    /// label draws.
    func playerHitTarget() -> some View {
        frame(minWidth: PlayerControlBar.hitTarget, minHeight: PlayerControlBar.hitTarget)
            .contentShape(Rectangle())
    }
}

/// The scrubber. A `Slider` cannot draw the buffered range, and the buffered range is the one thing
/// a viewer on a flaky source actually wants to see — so this is a bar, a drag, and nothing else.
///
/// ponytail: no tick marks, no chapter marks, no haptics. They are additions, not omissions.
/// IOS-POC-45 — the subtitle panel's 線上字幕: the provider, an editable query, the recognized
/// candidates, and the files found. Everything here is `OnlineSubtitleSession`'s state; this only
/// binds to it. Recognition prefills the field and offers chips — the field itself is the
/// viewer's, and can be emptied and filled with anything.
/// IOS-POC-45B: 時間軸校正. Moves the subtitle on screen later (+) or earlier (-) by tenths or
/// whole seconds; the value in the middle puts it back. Only shown where it moves something
/// (`SubtitleDelay.applies`).
private struct SubtitleDelayRow: View {
    let session: PlaybackSession
    /// The session is not observable: the row's own taps redraw it now through this, and the
    /// timeline catches what changes under it (a plan arriving).
    @State private var revision = 0

    var body: some View {
        let _ = revision
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            VStack(alignment: .leading, spacing: 8) {
                Divider().overlay(.white.opacity(0.2))
                Text("時間軸校正")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    step(-1, "-1", spoken: "提前 1 秒")
                    step(-0.1, "-0.1", spoken: "提前 0.1 秒")
                    Button { session.setSubtitleDelay(0); revision &+= 1 } label: {
                        Text(SubtitleDelay.label(session.subtitleDelay))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("目前 \(SubtitleDelay.label(session.subtitleDelay))")
                    .accessibilityHint("歸零")
                    step(0.1, "+0.1", spoken: "延後 0.1 秒")
                    step(1, "+1", spoken: "延後 1 秒")
                }
                if session.canAlignSubtitle {
                    HStack(spacing: 8) {
                        align("對齊上一句", next: false)
                        align("對齊下一句", next: true)
                    }
                    caption("聽到那句台詞開口時按，字幕會立刻對上。")
                }
                caption("字幕比聲音早出現按 +，晚出現按 -；點中間的數值歸零。")
                // IOS-POC-45E: the ads 智慧去廣 found stay in the player's time; a downloaded file
                // is timed without them.
                if session.canAlignSubtitle, !session.subtitleAds.isEmpty {
                    Toggle("扣除廣告時間", isOn: Binding(get: { session.subtitleAdMapping },
                                                     set: { session.setSubtitleAdMapping($0); revision &+= 1 }))
                        .font(.subheadline)
                    caption(session.subtitleAdMapping
                        ? "已扣除 \(session.subtitleAds.count) 段廣告（共 \(String(format: "%.1f", session.subtitleAds.totalSeconds)) 秒）：快轉跨過廣告不必重調。字幕若本來就含廣告時段，請關閉。"
                        : "未扣除廣告時間：每經過一段廣告，字幕都要重新對齊。")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func step(_ seconds: Double, _ title: String, spoken: String) -> some View {
        Button { session.setSubtitleDelay(session.subtitleDelay + seconds); revision &+= 1 } label: {
            Text(title)
                .font(.subheadline.monospacedDigit())
                .frame(minWidth: 44, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(spoken)
    }

    private func align(_ title: String, next: Bool) -> some View {
        Button { session.alignSubtitle(next: next); revision &+= 1 } label: {
            Text(title)
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

private struct OnlineSubtitleSection: View {
    @ObservedObject var online: OnlineSubtitleSession
    /// The subtitle the player shows now, to mark the row of a file that is in use.
    let selectedSubtitleID: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().overlay(.white.opacity(0.2))
            Text("線上字幕")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            providerRow
            HStack(spacing: 8) {
                field
                searchButton
            }
            if !online.keywords.candidates.isEmpty { candidates }
            status
            ForEach(online.results) { track in row(track) }
            if [AssrtProvider.providerID, AssrtWebProvider.providerID].contains(online.selectedProviderID) {
                note("字幕服務由 assrt.net 提供")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Subtitle Cat, 射手網's website (IOS-POC-45G), OpenSubtitles and 射手網's API (IOS-POC-45C); a provider that needs a key the
    /// viewer has not entered is listed as not set up rather than offered.
    @ViewBuilder private var providerRow: some View {
        if online.providerEntries.count > 1 {
            Picker("搜尋來源", selection: $online.selectedProviderID) {
                ForEach(online.providerEntries) { entry in
                    Text(entry.availability == .available ? entry.name : "\(entry.name)（未設定）").tag(entry.id)
                }
            }
        } else {
            note("搜尋來源：\(online.selectedProvider?.name ?? "—")")
        }
    }

    private var field: some View {
        HStack(spacing: 6) {
            TextField("番號、片名或任何文字", text: $online.queryText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($fieldFocused)
                .onSubmit { online.search() }
                .accessibilityLabel("線上字幕搜尋文字")
            if !online.queryText.isEmpty {
                Button {
                    online.queryText = ""
                    fieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.6))
                }
                .accessibilityLabel("清除搜尋文字")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: PlayerControlBar.hitTarget)
        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Always 搜尋: a second tap of the same text is the same request (`OnlineSubtitleSession`),
    /// new text replaces the search in flight, and cancelling is the status row's own button —
    /// never this one turning into it under a double tap.
    private var searchButton: some View {
        let blocked = SubtitleSearchQuery(text: online.queryText).isEmpty
            || online.selectedProvider?.availability != .available
        return Button {
            fieldFocused = false
            online.search()
        } label: {
            Text("搜尋")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: PlayerControlBar.hitTarget)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .disabled(blocked)
        .opacity(blocked ? 0.45 : 1)
    }

    private var candidates: some View {
        VStack(alignment: .leading, spacing: 6) {
            note("自動辨識候選")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(online.keywords.candidates, id: \.self) { candidate in
                        Button {
                            fieldFocused = false
                            online.search(candidate: candidate)
                        } label: {
                            Text(verbatim: candidate)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(.white.opacity(candidate == online.queryText ? 0.28 : 0.12), in: Capsule())
                        }
                        .accessibilityLabel("以「\(candidate)」搜尋")
                    }
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        let provider = online.selectedProvider?.name ?? "字幕來源"
        switch online.phase {
        case .idle:
            if case .unconfigured(let reason)? = online.selectedProvider?.availability {
                note("\(provider) 尚未設定：\(reason)")
            }
        case .searching:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(.white)
                note("搜尋中…")
                Spacer()
                Button("取消") { online.cancelSearch() }
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: PlayerControlBar.hitTarget)
                    .accessibilityLabel("取消搜尋")
            }
        case .results:
            note(online.openedCount < online.listedCount
                 ? "找到 \(online.results.count) 個字幕（已開啟前 \(online.openedCount) 筆，共 \(online.listedCount) 筆結果）"
                 : "找到 \(online.results.count) 個字幕")
        case .noResults:
            note(online.listedCount > 0 ? "找不到可直接下載的字幕" : "找不到字幕")
        case .failed(_, let error):
            note(error == .cancelled ? "已取消搜尋" : error.message(provider: provider))
        }
    }

    /// Language, provider and file name; the result's own title when it says more than the file
    /// name does. No match score: nothing a page gives would make one honest.
    private func row(_ track: RemoteSubtitleTrack) -> some View {
        let state = online.downloads[track.id]
        let inUse: Bool = if case .ready(let id)? = state { id == selectedSubtitleID } else { false }
        let language = track.language.displayName
        return Button {
            fieldFocused = false
            online.choose(track)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(language)｜\(track.providerName)")
                        .font(.subheadline.weight(.semibold))
                    Text(verbatim: track.fileName)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)
                    if let title = track.title, !track.fileName.hasPrefix(title) {
                        Text(verbatim: title)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    if case .failed(let error)? = state {
                        Text(error.message(provider: track.providerName))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                switch state {
                case .downloading?: ProgressView().controlSize(.small).tint(.white)
                case .ready?: Text(inUse ? "使用中" : "已下載").font(.caption.weight(.semibold))
                case .failed?: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                case nil: Image(systemName: "arrow.down.circle").font(.body)
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: PlayerControlBar.hitTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(language)，\(track.fileName)")
        .accessibilityValue(inUse ? "使用中" : state == .downloading ? "下載中" : "")
        .accessibilityHint("下載並套用這個字幕")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.white.opacity(0.75))
    }
}

/// IOS-POC-45 — an online subtitle under AVPlayer: the active cue over the video, read ten times a
/// second from the player's own clock. mpv draws its own (`sub-add`), and AVKit's Picture in
/// Picture window shows only the video, so this belongs to the inline player alone. The text is
/// the file's, untouched — no conversion. Never takes a touch.
private struct OnlineSubtitleOverlay: View {
    let cues: SubtitleCues
    let session: PlaybackSession
    /// The control bar is up: the line moves above the scrubber instead of under it.
    let raised: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            if let text = cues.text(at: session.position, delay: session.subtitleDelay, clock: session.subtitleClock) {
                Text(verbatim: text)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.9), radius: 2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, raised ? 112 : 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.25), value: raised)
    }
}

private struct PlaybackSlider: View {
    let value: Double
    let bounds: Double
    let buffered: Double?
    let onChange: (Double) -> Void
    let onCommit: (Double) -> Void

    private static let track: CGFloat = 5
    /// The bar is thin; the gesture must not be. The control bar gives it 44 pt of height (IOS-POC-16B);
    /// the paint is 5.
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let usable = bounds.isFinite && bounds > 0 ? bounds : 0
            let progress = usable > 0 ? min(max(value / usable, 0), 1) : 0
            let ahead = usable > 0 ? min(max((buffered ?? 0) / usable, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28)).frame(height: Self.track)
                Capsule().fill(.white.opacity(0.45))
                    .frame(width: width * ahead, height: Self.track)
                Capsule().fill(.white).frame(width: width * progress, height: Self.track)
                Circle().fill(.white).frame(width: 13, height: 13)
                    .offset(x: width * progress - 6.5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { move in
                        guard usable > 0 else { return }
                        onChange(seconds(at: move.location.x, width: width, of: usable))
                    }
                    .onEnded { move in
                        guard usable > 0 else { return }
                        onCommit(seconds(at: move.location.x, width: width, of: usable))
                    }
            )
        }
    }

    private func seconds(at x: CGFloat, width: CGFloat, of usable: Double) -> Double {
        guard width > 0 else { return 0 }
        return min(max(Double(x / width), 0), 1) * usable
    }
}

/// `AVRoutePickerView` is the AirPlay control; there is nothing to reimplement around it.
///
/// It draws at 36 pt and answers a 48 pt square (IOS-POC-16B). A SwiftUI `contentShape` cannot
/// enlarge a UIKit view's touch area, and whether the picker scales its glyph with its bounds was
/// not measured — so the picker keeps its 36 pt bounds and a 48 pt host hands it every touch that
/// lands inside the host. The picker's own button still decides what a tap is; a touch a few points
/// outside it is well within the slop UIKit already allows a button.
///
/// `sizeThatFits` fixes the host at `PlayerControlBar.hitTarget` square whatever SwiftUI proposes:
/// the host has no intrinsic content size, and one greedy child is enough to change how the whole
/// row — and the stack around it — lays out.
private struct RoutePickerButton: UIViewRepresentable {
    final class Host: UIView {
        private let picker = AVRoutePickerView()
        private static let glyph: CGFloat = 36

        override init(frame: CGRect) {
            super.init(frame: frame)
            picker.tintColor = .white
            picker.activeTintColor = .white
            addSubview(picker)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            picker.frame = CGRect(x: (bounds.width - Self.glyph) / 2, y: (bounds.height - Self.glyph) / 2,
                                  width: Self.glyph, height: Self.glyph)
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            // UIKit's own answer first, so a hidden, transparent or disabled host takes nothing.
            guard super.hitTest(point, with: event) != nil else { return nil }
            return picker.hitTest(CGPoint(x: picker.bounds.midX, y: picker.bounds.midY), with: event)
        }
    }

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ view: Host, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Host, context: Context) -> CGSize? {
        CGSize(width: PlayerControlBar.hitTarget, height: PlayerControlBar.hitTarget)
    }
}

/// `AVPlayerViewController` directly, rather than SwiftUI's `VideoPlayer`, for one reason: the
/// delegate. `VideoPlayer` wraps the same controller but hands out no delegate, and the control
/// visibility this screen needs has no other public source.
private struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    /// IOS-POC-36.5 (D12): this surface goes with its window still open when the screen closes in
    /// Picture in Picture — the last episode ended there — or when MPV takes over in PiP. AVKit
    /// keeps an open window, and this controller, alive past the view: left alone it held the last
    /// frame, and then played whatever the shared player loaded next. Starting PiP itself leaves
    /// the screen up (measured on the iPad simulator).
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.endPictureInPicture(controller)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = context.coordinator
        context.coordinator.attach(controller)
        // IOS-POC-16. AVKit draws no controls; `PlayerControlBar` does.
        //
        // **This is the only way to put anything in the playback bar on iOS.** Every hook AVKit
        // offers for extending its own transport bar — `transportBarCustomMenuItems`,
        // `customOverlayViewController`, `contextualActions`, `infoViewActions` — is
        // `API_UNAVAILABLE(ios)`, and so is the delegate method that would report when its bar is
        // showing. An overlay that cannot know when the bar is up can only sit on the video
        // forever, which is exactly what the close button did until 2026-09-23.
        //
        // The video, the playback pipeline and Picture in Picture stay AVKit's: this hides controls,
        // it does not replace the player. Automatic PiP on leaving the app is a property of the
        // controller, not of its bar, so it survives. There is **no manual PiP button** by decision
        // — `AVPlayerViewController` exposes no public `startPictureInPicture()`, and the viewer
        // asked not to have one drawn.
        controller.showsPlaybackControls = false
        // IOS-POC-10H. Both flags are needed and they do different jobs: the first puts the PiP
        // button in AVKit's control bar, the second hands the video to a PiP window when the
        // viewer leaves the app instead of freezing it.
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        // One `AVPlayer` lives for the whole app, so this normally does nothing; it matters only
        // if the session ever swaps the player object rather than its item.
        if controller.player !== player { controller.player = player }
        // Re-asserted every update, not just at creation. Setting it once in `makeUIViewController`
        // was measured on the simulator on 2026-09-23 **not to stick**: AVKit's own transport bar,
        // AirPlay and mute buttons all came back on a tap. Assigning it here is idempotent and
        // survives whatever puts them back.
        if controller.showsPlaybackControls { controller.showsPlaybackControls = false }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
        /// True while AVKit has the video in a Picture in Picture window.
        private var active = false
        private weak var playerViewController: AVPlayerViewController?
        private var foregroundRestore = PictureInPictureForegroundRestoreState()

        override init() {
            super.init()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(appDidBecomeActive),
                name: UIApplication.didBecomeActiveNotification,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(
                self,
                name: UIApplication.didBecomeActiveNotification,
                object: nil
            )
        }

        func attach(_ controller: AVPlayerViewController) {
            playerViewController = controller
        }

        @objc private func appDidBecomeActive() {
            guard let controller = playerViewController,
                  foregroundRestore.consumeForegroundRequest(
                    isPictureInPictureActive: active
                  ) else { return }

            // AVPlayerViewController has no public stopPictureInPicture(). Toggling its public
            // entitlement off asks AVKit to end the active session; restore it on the next main
            // runloop so later PiP sessions remain available. The controller keeps the same player.
            controller.allowsPictureInPicturePlayback = false
            DispatchQueue.main.async { [weak controller] in
                controller?.allowsPictureInPicturePlayback = true
            }
        }

        func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
            PlaybackSession.log.notice("[pip] native will start")
            foregroundRestore.pictureInPictureWillStart()
            active = true
            PlaybackSession.shared.pictureInPictureActive = true
        }

        /// W-381: as MPV does (IOS-POC-17H-4). The window's "back to the app" is already stopping
        /// the session, so `appDidBecomeActive()` must not toggle PiP off a second time mid-restore.
        func playerViewControllerWillStopPictureInPicture(_ controller: AVPlayerViewController) {
            PlaybackSession.log.notice("[pip] native will stop")
            foregroundRestore.pictureInPictureWillStop()
        }

        func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
            PlaybackSession.log.notice("[pip] native did stop")
            foregroundRestore.pictureInPictureDidStop()
            active = false
            // IOS-POC-36.2: the session hears it now, not when SwiftUI next updates the screen.
            PlaybackSession.shared.pictureInPictureActive = false
        }

        /// The surface is going away with the window open (`dismantleUIViewController`). The same
        /// switch as coming back to the app, left off: this controller is not used again. Its
        /// did-stop may come once this delegate is gone, so the session hears it here.
        func endPictureInPicture(_ controller: AVPlayerViewController) {
            guard active else { return }
            PlaybackSession.log.notice("[pip] native surface going away with the window open — ending it")
            controller.allowsPictureInPicturePlayback = false
            active = false
            PlaybackSession.shared.pictureInPictureActive = false
        }

        /// IOS-POC-36.5: closing the screen now closes the session, so PiP starting must not close
        /// it. It did not on the iPad simulator; an embedded controller's own dismissal would reach
        /// the cover's presenter, so AVKit is told no, and the log says whether it ever asks.
        func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_ controller: AVPlayerViewController) -> Bool {
            PlaybackSession.log.notice("[pip] native asked to dismiss the player as PiP starts — declined")
            return false
        }

        /// AVKit calls this while an already-stopping PiP asks where to restore its UI. The player
        /// screen remains presented underneath, so no controller needs rebuilding. W-381: it also
        /// marks the stop, since its order against `didBecomeActive` is not fixed (IOS-POC-36).
        func playerViewController(
            _ controller: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void
        ) {
            foregroundRestore.pictureInPictureWillStop()
            completion(true)
        }
    }
}

/// IOS-POC-59 U3: what a live line did, for `LiveTVController`.
enum LiveLineEvent { case started, failed }

/// IOS-POC-59: the player as the live screen (`LiveTVView.swift`) shows it; `PlayerView` itself stays private.
struct LivePlayerScreen: View {
    @ObservedObject var controller: LiveTVController
    var body: some View { PlayerView(live: controller) }
}

private struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    /// The item is already loaded by the caller, because playback has to outlive this screen for
    /// `player.status` and `player.control` to mean anything.
    private let session = PlaybackSession.shared
    /// IOS-POC-59 U3: set when the player shows a live channel — its overlay, the 換台 swipe, no speed menu.
    var live: LiveTVController?

    /// IOS-POC-10J: what the current drag is doing. Decided once, on the first few points of
    /// movement, and held until the finger lifts — an axis that can change mid-drag makes the
    /// gesture feel like it is fighting back.
    @State private var drag: DragKind?
    /// The value the drag started from, so the whole gesture is measured against one origin
    /// rather than accumulating rounding from frame to frame.
    @State private var dragOrigin: Double = 0
    @State private var hud: String?
    /// The title's opening and ending, mirrored for the labels (IOS-POC-5S-2). `PlaybackSession` is
    /// a plain class every other screen drives imperatively; making it observable so two capsules
    /// could redraw would put a dependency on every one of those callers.
    @State private var watching: WatchHistory?
    /// W-204: what is playing — 片名 and 集數 — mirrored the same way.
    @State private var itemTitle = ""
    /// IOS-POC-16: **our** control-bar visibility, not a guess at AVKit's — and since IOS-POC-16B,
    /// which of its panels is open.
    ///
    /// IOS-POC-10A tried to track AVKit's bar and could not — the delegate method it used is not a
    /// member of `AVPlayerViewControllerDelegate` on any platform, so it was never called and the
    /// button it faded sat on the video forever. Now AVKit draws no bar, this is the only truth
    /// there is, and nothing can fall out of phase with it.
    @State private var chrome = PlayerChrome()
    @State private var hideTimer: Task<Void, Never>?
    /// A VoiceOver user moves through the bar one element at a time; it must not fade under them.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// Seconds, from the periodic observer.
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var buffered: Double?
    /// IOS-POC-27A: the bar's toggle, from `PlaybackActivity`.
    @State private var intendsToPlay = false
    /// IOS-POC-27A: consecutive quarter-second ticks with something on its way. The spinner shows
    /// from the second, so a seek that lands at once does not flash it.
    @State private var spinnerTicks = 0
    /// IOS-POC-27A: why a start was handed to the other engine, shown for a few seconds.
    @State private var notice: String?
    @State private var noticeTimer: Task<Void, Never>?
    /// W-263: while a line-switch notice is up, how the viewer stops the switching.
    @State private var stopLineSwitch: (() -> Void)?
    /// The chosen speed. Observed alongside position, because `PlaybackSession` is a plain class
    /// and the speed can also change without the menu — `load` re-applies it on the next episode.
    @State private var rate: Float = 1
    /// IOS-POC-35: the bar's 上一集／下一集, nil when this playback has no episode list.
    @State private var episodeSteps: EpisodeSteps?
    @State private var media = PlaybackMediaSelection()
    /// IOS-POC-45: this video's online subtitle session, for the subtitle panel.
    @State private var online: OnlineSubtitleSession?
    @State private var timeObserver: Any?
    /// IOS-POC-17: which engine is drawing, and what failed if nothing can.
    @State private var engineKind = PlaybackEngineKind.native
    @State private var failure: String?
    /// The quarter-second tick the bar's state is read on — MPV's snapshot, and since IOS-POC-27A
    /// AVPlayer's state too, whose periodic observer stops with the item's clock in a stall.
    @State private var engineTicker: Task<Void, Never>?

    /// `zap` is live only: a vertical drag that starts in the middle half changes channel (IOS-POC-59 U3).
    private enum DragKind { case seek, volume, brightness, zap }
    /// Android's 換台 swipe (`CustomKeyDown.java:104-108`): far enough, and steep enough to be meant.
    private static let zapDistance: CGFloat = 80
    private static let zapAngle = 70.0

    /// A full screen-width drag moves two minutes. Chosen so a thumb-width nudge is a few seconds
    /// — fine enough to skip an advert, coarse enough to cross an episode.
    private static let seekSpan: Double = 120
    /// A full screen-height drag covers the whole 0…1 range, halved so the usable part of the
    /// screen is enough.
    private static let levelSpan: Double = 400

    var body: some View {
        ZStack {
            // The player owns the whole screen, so letterbox bars are black instead of showing
            // whatever is behind the presentation.
            Color.black.ignoresSafeArea()
            if engineKind == .mpv, let mpv = session.engine as? MPVEngine {
                MPVVideoSurface(engine: mpv)
                    .id(ObjectIdentifier(mpv))
                    .ignoresSafeArea()
            } else {
                PlayerSurface(player: session.player)
                    .ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .overlay {
            // IOS-POC-45: an online subtitle under AVPlayer, drawn here because AVPlayer cannot
            // side-load one into a streamed item; mpv draws its own. Never takes a touch.
            if engineKind == .native, let cues = session.nativeOnlineSubtitleCues {
                OnlineSubtitleOverlay(cues: cues, session: session, raised: chrome.controlsVisible)
            }
        }
        .overlay {
            // The real reason, classified — IOS-POC-17. A failed item used to be a silent black
            // screen with the bar still offering play.
            // Live shows its own "已試 N 條線路" instead of the engine's message (IOS-POC-59 U3).
            if let failure, live == nil { bubble(failure).padding(32) }
        }
        .overlay {
            // IOS-POC-27A: a start or a stall is on its way. Never takes a touch, so the bar and the
            // tap layer stay usable under it.
            if spinnerTicks >= 2 {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            // IOS-POC-27A: below the bar's top row, so it covers neither the close button nor the
            // spinner of the engine that just took over.
            if let notice {
                VStack(spacing: 8) {
                    bubble(notice)
                    if let stop = stopLineSwitch {
                        Button("停止換線") {
                            stop()
                            stopLineSwitch = nil
                            self.notice = nil
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.black.opacity(0.7))
                    }
                }
                .padding(.horizontal, 32).padding(.top, 72)
            }
        }
        .overlay {
            if let hud {
                Text(hud)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.black.opacity(0.65), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            // Our own tap surface, above AVKit's view rather than beside it.
            //
            // A `simultaneousGesture` on the composed view was **measured not to work** on
            // 2026-09-23: with `showsPlaybackControls = false` AVKit draws nothing, but its view
            // still swallows the touch, so the bar could never be summoned back and the player had
            // no way out at all. A transparent SwiftUI layer in the overlay sits above that view
            // and gets the tap first, which is a placement rather than a gesture-priority fight.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { chrome.tapBackground() }
        }
        .overlay {
            PlayerControlBar(
                session: session, position: position, duration: duration, buffered: buffered,
                intendsToPlay: intendsToPlay, rate: rate, episodeSteps: episodeSteps,
                watching: watching, media: media, online: online,
                engine: engineKind,
                selectEngine: { session.selectEngine($0) },
                // Live already names the channel in its own overlay.
                title: live == nil ? itemTitle : "",
                live: live != nil,
                panel: chrome.panel,
                toggle: { panel in
                    chrome.toggle(panel)
                    // Read when the panel opens rather than trusted from when the player opened:
                    // the next episode is a new item with its own groups, and selecting an option
                    // of the previous item's group would change nothing.
                    if chrome.panel == .subtitle || chrome.panel == .audio { reloadMedia() }
                },
                dismissPanel: { chrome.dismissPanel() },
                interacted: { scheduleHide() },
                // The panel shows the value the session actually kept, so no readout is flashed.
                skipEdited: { watching = session.record },
                mediaChanged: { reloadMedia() },
                // A live line's timer stops with the tap, not after the cover's dismissal animation.
                close: { live?.stop(); dismiss() }
            )
            .opacity(chrome.controlsVisible ? 1 : 0)
            // Gone means gone: a hidden bar must not eat the tap that brings it back.
            .allowsHitTesting(chrome.controlsVisible)
            .animation(.easeInOut(duration: 0.25), value: chrome.controlsVisible)
        }
        // IOS-POC-59 U3: on top of the bar, below its top row: the channel, its line, 上一台／下一台, and the
        // "all lines tried" card, which stays whether or not the bar is showing.
        .overlay(alignment: .top) {
            if let live { LivePlayerOverlay(controller: live, controlsVisible: chrome.controlsVisible) }
        }
        .accessibilityActions {
            if let live {
                Button("上一台") { live.zap(-1) }
                Button("下一台") { live.zap(1) }
            }
        }
        // IOS-POC-10J. `simultaneousGesture` again, for the reason IOS-POC-10A2 found: AVKit's
        // recognisers live in the UIKit view underneath and a plain SwiftUI gesture loses to
        // them. Observing alongside means the scrubber still works if the viewer grabs it.
        //
        // No swipe-to-dismiss here — AVKit's own X does that, as IOS-POC-10I measured.
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { move in dragChanged(move) }
                .onEnded { move in dragEnded(move) }
        )
        .statusBarHidden()
        // IOS-POC-16B. Every change to the bar or its panels restarts the countdown — or stops it,
        // when a panel has just opened. One place, so no path can open or close a panel and forget.
        .onChangeCompat(of: chrome) { scheduleHide() }
        // The tap that brings a hidden bar back is not something VoiceOver can reach, so turning it
        // on brings the bar back instead.
        .onChangeCompat(of: voiceOver) { if voiceOver { chrome.show() } }
        // Closing the screen pauses rather than tears down, so a page can read the position it
        // reached and resume it with player.control.
        .onDisappear {
            // The screen is gone, so its bar's ticker and observer go with it (IOS-POC-27A: the
            // ticker runs for AVPlayer too). One `AVPlayer` outlives this screen, so an observer
            // left on it would outlive it too.
            stopObserving()
            // IOS-POC-45: leaving the player ends this video's subtitle session and deletes its
            // downloads — now, not after the write below, so a video opened at once keeps its own.
            session.endOnlineSubtitles()
            session.onOnlineSubtitlesChange = nil
            session.onOnlineSubtitleApplied = nil
            session.onTitleChange = nil
            // IOS-POC-36.5 (D12): with a Picture in Picture window open too. IOS-POC-10H returned
            // here in PiP, assuming that starting PiP closes this screen; it does not (measured on
            // the iPad simulator), so a close in PiP is the last episode ending there, and leaving
            // the session open left the window behind. Each surface ends its window as it goes.
            session.control("pause")
            // The sampler skips a paused player, so the moment of leaving is the last chance to
            // record where the viewer actually got to. The session ends only after that write:
            // ending it can release an MPV engine, and its position with it.
            Task {
                await session.persist()
                session.closePlayer()
            }
            hideTimer?.cancel()
            session.onEngineChange = nil
            session.onFailure = nil
            session.onNotice = nil
            session.onLineSwitch = nil
            noticeTimer?.cancel()
            session.onMediaSelectionChange = nil
        }
        .task {
            engineKind = session.engineKind
            failure = session.router.failure?.message
            session.onMediaSelectionChange = { selection in
                media = selection
                reconcileTrackPanel()
            }
            session.onEngineChange = { kind in
                engineKind = kind
                failure = nil
                // Track ids belong to one engine adapter, so an open panel closes across a handoff.
                chrome.dismissPanel()
                startObserving()
                reloadMedia()
            }
            session.onFailure = { failure = $0?.message }
            session.onNotice = {
                stopLineSwitch = nil
                showNotice($0)
            }
            session.onLineSwitch = { text, stop in
                showNotice(text)
                stopLineSwitch = stop
            }
            online = session.onlineSubtitles.session
            session.onOnlineSubtitlesChange = { online = $0 }
            itemTitle = session.itemTitle
            session.onTitleChange = { itemTitle = $0 }
            // A chosen file is on screen: the panel closes, as choosing any track does.
            session.onOnlineSubtitleApplied = { chrome.dismissPanel() }
            startObserving()
            scheduleHide()
            media = await session.refreshMediaSelection()
            reconcileTrackPanel()
            // The session merges the stored opening and ending in a task of its own, so ask the
            // store rather than racing it. The session's record is already keyed by then, because
            // `open` sets that part synchronously.
            guard let key = session.record?.key else { return }
            watching = await WatchHistoryStore.shared.record(forKey: key) ?? session.record
        }
    }

    // MARK: - IOS-POC-16: the bar's own state

    /// A quarter-second tick. Fine enough that the scrubber does not visibly step, coarse enough
    /// that it costs nothing — AVKit's own bar reads about the same.
    ///
    /// IOS-POC-27A: **one tick for both engines.** AVPlayer's periodic observer runs on the item's
    /// timeline, which stops in a stall (`AVPlayer.h`), so the bar froze exactly when it mattered:
    /// the toggle kept ▶ and the total never arrived for an item that became ready while waiting.
    /// The observer now only moves AVPlayer's playhead, the one value it reports better than a poll.
    private func startObserving() {
        stopObserving()
        let native = engineKind != .mpv
        engineTicker = Task { @MainActor in
            while !Task.isCancelled {
                if !native { position = session.position }
                duration = session.duration
                // The session's remembered speed, not the engine's rate: a paused player reports zero
                // and the menu must still show what the viewer picked.
                rate = session.rate
                // A step in flight greys both buttons until the next episode is on its way.
                episodeSteps = session.episodeStepper == nil ? nil
                    : session.steppingEpisode ? EpisodeSteps() : session.episodeSteps
                // What is already on the device, from the range **containing the playhead** — the
                // same reading IOS-POC-15's policy takes, so the bar and the policy never disagree.
                buffered = session.bufferedUntil
                let activity = session.activity
                intendsToPlay = activity.showsPause
                // Held at two: past the half second nothing changes, so nothing redraws.
                spinnerTicks = activity.showsSpinner ? min(spinnerTicks + 1, 2) : 0
                try? await Task.sleep(for: .seconds(0.25))
            }
        }
        guard native else { return }
        timeObserver = session.player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { time in
            Task { @MainActor in
                // No guard against an in-flight drag is needed: `PlayerControlBar` holds the
                // dragged value itself and prefers it over this one until the finger lifts.
                // The session's reading rather than `time`: the same clock, plus where a handed-over
                // item was asked to start until it reports (IOS-POC-36, RC4).
                position = time.seconds.isFinite && time.seconds > 0 ? time.seconds : session.position
            }
        }
    }

    private func stopObserving() {
        if let timeObserver { session.player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        engineTicker?.cancel()
        engineTicker = nil
    }

    private func reloadMedia() {
        Task {
            media = await session.refreshMediaSelection()
            reconcileTrackPanel()
        }
    }

    private func reconcileTrackPanel() {
        // The item or engine may have changed under an open panel. A panel with no actual choice
        // closes instead of showing stale ids from the previous engine/item.
        let track = chrome.panel == .subtitle ? media.subtitle : chrome.panel == .audio ? media.audio : nil
        // IOS-POC-45: the subtitle panel also holds the online search, which is always a choice.
        if chrome.panel == .subtitle, online != nil { return }
        if chrome.panel == .subtitle || chrome.panel == .audio, (track?.options.count ?? 0) < 2 {
            chrome.dismissPanel()
        }
    }

    /// Five seconds, restarted by every interaction — close to AVKit's own, and now ours to state
    /// rather than to guess at. The longer end of the usual 3–5 s because the close button lives in
    /// this bar and is the only way out of the player.
    ///
    /// **It only counts while no panel is open** (IOS-POC-16B): a panel stops it, and closing one
    /// starts a fresh five seconds. **A paused player keeps its bar**, and so does a VoiceOver user.
    private func scheduleHide() {
        hideTimer?.cancel()
        guard chrome.autoHideArmed else { return }
        hideTimer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(PlayerChrome.autoHideSeconds))
            // Read when the timer fires, not when it was set: VoiceOver can have been switched on in
            // the five seconds between.
            guard !Task.isCancelled, !UIAccessibility.isVoiceOverRunning else { return }
            chrome.autoHideFired(isPlaying: session.isPlaying)
        }
    }

    // MARK: - IOS-POC-10J gestures

    private func dragChanged(_ move: DragGesture.Value) {
        // A scroll inside an open panel is not a seek, volume or brightness drag (IOS-POC-16B).
        // Refused here rather than by switching the gesture off: changing a gesture's mask mid-drag
        // cancels it without `onEnded`, which would strand `drag` and the readout.
        if drag == nil, chrome.panel != nil { return }
        let kind = drag ?? classify(move)
        if drag == nil {
            drag = kind
            switch kind {
            case .seek: dragOrigin = session.position
            case .volume: dragOrigin = Double(session.volume)
            case .brightness: dragOrigin = Double(UIScreen.main.brightness)
            case .zap: dragOrigin = 0
            }
        }
        switch kind {
        case .zap:
            hud = Self.isZap(move) ? (move.translation.height < 0 ? "上一台" : "下一台") : nil
        case .seek:
            // Shown, not applied: seeking on every frame of the drag makes a network stream
            // stutter for the whole gesture. The seek happens once, when the finger lifts.
            hud = seekLabel(for: seekTarget(move))
        case .volume:
            let value = level(from: move)
            session.volume = Float(value)
            hud = "🔊 \(Int(value * 100))%"
        case .brightness:
            // Floored rather than allowed to reach zero. A downward drag that blacks the screen
            // leaves the viewer unable to see the gesture that would undo it — Control Center can
            // go that dark because it is deliberate and reversible; a swipe is neither.
            let value = max(level(from: move), 0.05)
            UIScreen.main.brightness = CGFloat(value)
            hud = "☀️ \(Int(value * 100))%"
        }
    }

    private func dragEnded(_ move: DragGesture.Value) {
        if drag == .seek {
            session.seek(toSeconds: seekTarget(move))
        }
        // Up is the previous channel, down the next, as Android's default.
        if drag == .zap, Self.isZap(move) { live?.zap(move.translation.height < 0 ? -1 : 1) }
        drag = nil
        flashHUD()
    }

    /// IOS-POC-27A: a message long enough to read — four seconds — on its own state, so a gesture's
    /// readout neither replaces it nor is replaced by it.
    private func showNotice(_ text: String) {
        notice = text
        noticeTimer?.cancel()
        noticeTimer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            notice = nil
            stopLineSwitch = nil
        }
    }

    /// Shows a readout, or leaves the one already up, and takes it away a moment later. Vanishing
    /// the instant the finger lifts reads as a glitch rather than a confirmation.
    private func flashHUD() {
        let shown = hud
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            if hud == shown { hud = nil }
        }
    }

    /// Horizontal or vertical, and if vertical, which half of the screen the finger started in.
    ///
    /// The half is decided by where the drag **began**, not where it is now, so a gesture that
    /// wanders across the middle does not switch from brightness to volume underneath the viewer.
    private func classify(_ move: DragGesture.Value) -> DragKind {
        if abs(move.translation.width) > abs(move.translation.height) { return .seek }
        let width = UIScreen.main.bounds.width, x = move.startLocation.x
        // Live: brightness and volume keep the outer quarters, the middle half changes channel (Android's split).
        if live != nil, x >= width / 4, x <= width * 3 / 4 { return .zap }
        return x < width / 2 ? .brightness : .volume
    }

    private static func isZap(_ move: DragGesture.Value) -> Bool {
        let dy = abs(move.translation.height), dx = abs(move.translation.width)
        return dy > zapDistance && atan2(dy, dx) * 180 / .pi > zapAngle
    }

    private func seekTarget(_ move: DragGesture.Value) -> Double {
        let duration = session.duration
        let span = duration > 0 ? duration : .greatestFiniteMagnitude
        let moved = move.translation.width / UIScreen.main.bounds.width * Self.seekSpan
        return min(max(dragOrigin + moved, 0), span)
    }

    /// Up is more, which means subtracting: a drag upward has a negative height.
    private func level(from move: DragGesture.Value) -> Double {
        min(max(dragOrigin - move.translation.height / Self.levelSpan, 0), 1)
    }

    private func seekLabel(for target: Double) -> String {
        let delta = target - dragOrigin
        let sign = delta < 0 ? "−" : "+"
        return "\(Self.clock(target))  \(sign)\(Int(abs(delta).rounded()))s"
    }

    /// An opening or ending for the panel and VoiceOver: a clock, or plainly unset. Zero is not
    /// `0:00` here — `0:00` reads like a value somebody chose.
    static func skipLabel(_ milliseconds: Double) -> String {
        milliseconds > 0 ? clock(milliseconds / 1000) : "未設定"
    }

    /// The failure and the notice: one message style, placed differently. Never takes a touch.
    private func bubble(_ text: String) -> some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            .allowsHitTesting(false)
    }

    /// Shared with `PlayerControlBar`, which is why it is not private.
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let formatted = String(format: "%02d:%02d", (total % 3600) / 60, total % 60)
        return hours > 0 ? "\(hours):\(formatted)" : formatted
    }
}

private extension View {
    /// The wallpaper behind one screen's content.
    ///
    /// Deliberately a `.background` and **not** a `ZStack`. IOS-POC-8B briefly made it a ZStack to
    /// cure a black band under the tab bar, and that put every screen inside a container whose
    /// other child ignores the safe area: content then laid out against the full window instead of
    /// the safe area, so row labels were clipped at the left edge and the grid ran under the
    /// navigation bar. A background decorates without relayouting, which is what every content view
    /// needs.
    ///
    /// The black band behind the tab bar that this comment used to call permanent is **fixed**, and
    /// it never needed a `ZStack` at all — see the body. The diagnosis it rested on was wrong: the
    /// bar is not outside the content view's frame, and a background modifier does reach there.
    ///
    /// Four other things were built and measured first, and all four failed (IOS-POC-8G): colouring
    /// `UIWindow.appearance()`, colouring `UITabBar.appearance()`, inserting a wallpaper image view
    /// under the tab bar controller's own container, and clearing the opaque `systemBackground` that
    /// every hosting view above it paints. The first two never appeared at all, and the last two
    /// lost to backgrounds SwiftUI re-applies on its next layout pass. **Do not reach into UIKit for
    /// this.**
    func appWallpaper() -> some View {
        background { CinematicWallpaper() }
    }

    /// Only the background participates: TextField/links/buttons retain their own hit targets.
    func dismissKeyboardOnBackgroundTap() -> some View {
        background {
            Color.clear.contentShape(Rectangle()).onTapGesture {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
    }

    func appNavigationBar() -> some View {
        toolbar(.visible, for: .navigationBar)
            .toolbarBackground(appBackground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .modifier(TabReturnTarget())
    }
}

private func bundledImage(_ name: String) -> Image {
    guard let path = Bundle.main.path(forResource: name, ofType: "png"),
          let image = UIImage(contentsOfFile: path) else {
        fatalError("Missing bundled image: \(name).png")
    }
    return Image(uiImage: image)
}

private struct WebHomeView: View {
    let site: Site
    /// `player.playVod` names a site by key, so the whole configured list has to be reachable.
    let sites: [Site]
    let source: ConfigSource
    @Environment(\.dismiss) private var dismiss
    @State private var playing = false
    @State private var pendingVod: VodRequest?
    @State private var pendingSearch: SearchRequest?
    @State private var playingInline = false
    @State private var toast: String?
    @State private var toolbarVisible = true

    var body: some View {
        Group {
            if let page = Bundle.main.url(forResource: "app-capabilities-showcase", withExtension: "html") {
                WebHomeWebView(
                    pageURL: page,
                    site: site,
                    sites: sites,
                    source: source,
                    onPlay: { url, title in
                        PlaybackSession.shared.onPlaylistFinished = { playing = false }
                        PlaybackSession.shared.open(PlaybackTarget(url: url), preferredQuality: "",
                                                    title: title, history: nil)
                        playing = true
                    },
                    onPlayVod: { site, vod in pendingVod = VodRequest(site: site, vod: vod) },
                    onPlayInline: { vod in
                        // Straight to the player, like every other path: an inline vod carries its
                        // own playlist and player.control semantics.
                        PlaybackSession.shared.open(vod)
                        playingInline = true
                    },
                    onSearch: { pendingSearch = SearchRequest(keyword: $0) },
                    onToast: { message in
                        toast = message
                        Task { try? await Task.sleep(for: .seconds(2)); toast = nil }
                    },
                    onSetToolbar: { toolbarVisible = $0 },
                    onBack: { dismiss() }
                )
            } else {
                CompatContentUnavailableView("找不到頁面", systemImage: "doc.questionmark", description: Text("WebHome 展示頁沒有打包進 App。"))
                    .appWallpaper()
            }
        }
        .navigationTitle("WebHome 橋接")
        .navigationBarTitleDisplayMode(.inline)
        .appNavigationBar()
        .toolbar(toolbarVisible ? .visible : .hidden, for: .navigationBar)
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, 28)
            }
        }
        .fullScreenCover(isPresented: $playing, onDismiss: {
            PlaybackSession.shared.onPlaylistFinished = nil
        }) { PlayerView() }
        .sheet(item: $pendingVod) { request in
            NavigationStack { VodView(site: request.site, summary: request.vod, source: source) }
        }
        // Every site at once since IOS-POC-20, as Android's `app.search` does.
        .sheet(item: $pendingSearch) { request in
            AggregateSearchView(sites: sites, source: source, initialQuery: request.keyword, isSheet: true)
        }
        .fullScreenCover(isPresented: $playingInline) { PlayerView() }
    }
}

/// IOS-POC-32 C: a source's Simplified Chinese on screen in Taiwan Traditional (`TaiwanTraditional`).
/// The converter loads once, off the main thread. Until it has, text shows as the source sent it, and
/// every view that asked is redrawn when it arrives: each view that calls `zhTW` holds this object as
/// `@ObservedObject` (Observation needs iOS 17; W-251 keeps iOS 16). **Display only**: a converted
/// string never goes back into search, watch history, identity values or the WebHome bridge.
@MainActor final class TaiwanDisplay: ObservableObject {
    static let shared = TaiwanDisplay()

    @Published private var converter: TaiwanTraditional? = nil
    private var loading = false
    /// What each string became, so a redrawn grid does not convert its titles again. Cleared when full.
    private var cache: [Key: String] = [:]

    private struct Key: Hashable {
        let text: String
        let mode: TaiwanTraditional.Mode
    }

    private static let cacheLimit = 4096
    private static let log = Logger(subsystem: "com.webhtv.ios.poc", category: "zhtw")

    func text(_ raw: String, _ mode: TaiwanTraditional.Mode) -> String {
        guard let converter else { return raw }
        let key = Key(text: raw, mode: mode)
        if let converted = cache[key] { return converted }
        if cache.count >= Self.cacheLimit { cache.removeAll(keepingCapacity: true) }
        let converted = converter.convert(raw, mode: mode)
        cache[key] = converted
        return converted
    }

    func load() async {
        guard converter == nil, !loading else { return }
        loading = true
        let loaded = await Task.detached(priority: .userInitiated) {
            Result { try TaiwanTraditional.bundled() }
        }.value
        switch loaded {
        case .success(let value):
            converter = value
        case .failure(let error):
            // Text stays as the sources send it; nothing else depends on the conversion.
            Self.log.error("[zhtw] dictionaries unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// IOS-POC-32 C: `text` as it should read on screen. Call it only where a string is drawn.
@MainActor func zhTW(_ text: String, _ mode: TaiwanTraditional.Mode = .text) -> String {
    TaiwanDisplay.shared.text(text, mode)
}

extension Text {
    /// IOS-POC-32 C: a source's string, shown verbatim after `zhTW(_:_:)`.
    @MainActor init(zhTW text: String, _ mode: TaiwanTraditional.Mode = .text) {
        self.init(verbatim: zhTW(text, mode))
    }
}

extension String {
    /// Site names in this configuration start with an emoji (🏆, 🎡, 🎖︎ …), and the simulator draws
    /// every one of them as a `.notdef` box.
    ///
    /// **It is not this app.** The iOS 26.3 simulator runtime ships a reduced font set: no PingFang
    /// at all, and although `AppleColorEmoji-160px.ttc` is on disk it is never picked up. Safari on
    /// the same simulator renders 🎡, 蓮花樓 and even the fullwidth ｜ as boxes, which is how we know
    /// the gap is the runtime's. The app's own CJK survives only because SwiftUI falls back to the
    /// Hiragino faces that *are* installed. A real device has the full set and renders these names
    /// exactly as the configuration writes them.
    ///
    /// So this is a **screenshot-legibility fix and nothing more**: Debug builds on the simulator
    /// drop the characters that cannot be drawn, every other build shows the name verbatim. It is
    /// the same shape as the Debug-only CJK fallback IOS-POC-2C added to the web view for the same
    /// underlying reason.
    ///
    /// ponytail: delete this the day the simulator ships a complete font set. Nothing depends on it
    /// — the stored, bridged and searched name is always the real one.
    var displayName: String {
        #if DEBUG && targetEnvironment(simulator)
        let cleaned = unicodeScalars.filter { scalar in
            // Variation selectors, and the ranges the emoji font owns.
            if scalar.properties.isVariationSelector { return false }
            return !(0x1F000...0x1FAFF).contains(scalar.value)
                && !(0x2600...0x27BF).contains(scalar.value)
        }
        return String(String.UnicodeScalarView(cleaned))
            .trimmingCharacters(in: CharacterSet(charactersIn: " \u{FF5C}|\u{00B7}-"))
        #else
        return self
        #endif
    }
}

#if DEBUG
private let cjkFallbackScript = #"""
(function(){
  var style=document.createElement('style');
  style.textContent='*{font-family:"PingFang SC","PingFang TC","Hiragino Sans","Hiragino Kaku Gothic ProN",sans-serif!important}'
    +'pre,code,.log{font-family:ui-monospace,Menlo,"PingFang SC","Hiragino Sans",monospace!important}';
  (document.head||document.documentElement).appendChild(style);
})();
"""#
#endif

/// Built once per bridge because `UIDevice` cannot cross into `WebHTVCore`, which also builds for macOS.
/// `UIDevice` is main-actor state; the one caller, the bridge's `makeCoordinator`, already runs there.
@MainActor private func deviceInfo() -> [String: String] {
    let bundle = Bundle.main.infoDictionary ?? [:]
    return [
        "model": UIDevice.current.model,
        "systemName": UIDevice.current.systemName,
        "systemVersion": UIDevice.current.systemVersion,
        "appVersion": bundle["CFBundleShortVersionString"] as? String ?? "",
        "appBuild": bundle["CFBundleVersion"] as? String ?? "",
    ]
}

private struct SearchRequest: Identifiable {
    let keyword: String
    var id: String { keyword }
}

private struct VodRequest: Identifiable {
    let site: Site
    let vod: Vod
    var id: String { site.key + "/" + vod.id }
}

/// Hosts the WebHome page and carries the string-RPC contract between it and `WebHomeBridge`.
private struct WebHomeWebView: UIViewRepresentable {
    let pageURL: URL
    let site: Site
    let sites: [Site]
    let source: ConfigSource
    let onPlay: @MainActor @Sendable (URL, String) -> Void
    let onPlayVod: @MainActor @Sendable (Site, Vod) -> Void
    let onPlayInline: @MainActor @Sendable (WebHomeBridge.InlineVod) -> Void
    let onSearch: @MainActor @Sendable (String) -> Void
    let onToast: @MainActor @Sendable (String) -> Void
    let onSetToolbar: @MainActor @Sendable (Bool) -> Void
    let onBack: @MainActor @Sendable () -> Void

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        // The page owns the resolver for its own inline episodes, so the session can only reach it
        // while this web view is alive.
        PlaybackSession.shared.resolveEpisode = { [weak coordinator] payload in
            await coordinator?.resolveInlineEpisode(payload)
        }
        coordinator.bridge = WebHomeBridge(
            actions: .init(
                play: onPlay,
                playVod: onPlayVod,
                playInline: onPlayInline,
                control: { PlaybackSession.shared.control($0) },
                status: { PlaybackSession.shared.status() },
                search: onSearch,
                toast: onToast,
                setToolbar: onSetToolbar,
                back: onBack,
                reload: { [weak coordinator] in coordinator?.webView?.reload() },
                viewport: { [weak coordinator] in coordinator?.viewport() ?? .init(width: 0, height: 0, safeTop: 0, safeRight: 0, safeBottom: 0, safeLeft: 0) }
            ),
            site: site,
            sites: sites,
            source: source,
            device: deviceInfo()
        )
        return coordinator
    }

    func makeUIView(context: Context) -> WKWebView {
        let content = WKUserContentController()
        // At document start, so a page that calls the bridge during parsing still finds window.fm.
        content.addUserScript(WKUserScript(source: WebHomeBridge.sdkScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.add(context.coordinator, name: WebHomeBridge.messageHandlerName)
        #if DEBUG
        // Simulator readability only. The simulator keeps PingFang as a private system-UI font that
        // the web content process cannot reach, so every CJK glyph in a page renders as tofu and the
        // controls become impossible to identify while verifying. Naming a stack restores them.
        // Debug-only on purpose: a release build must render WebHome pages exactly as Android does.
        content.addUserScript(WKUserScript(source: cjkFallbackScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        #endif
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = content
        configuration.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.webView = webView
        webView.loadFileURL(pageURL, allowingReadAccessTo: pageURL.deletingLastPathComponent())
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    /// The content controller retains the handler, which would otherwise keep the whole web view alive.
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: WebHomeBridge.messageHandlerName)
        PlaybackSession.shared.resolveEpisode = nil
    }

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler {
        var bridge: WebHomeBridge?
        weak var webView: WKWebView?

        /// Points are CSS pixels on iOS, so the page receives the same units Android reports.
        func viewport() -> WebHomeBridge.Viewport {
            let insets = webView?.safeAreaInsets ?? .zero
            let size = webView?.bounds.size ?? .zero
            return .init(
                width: size.width, height: size.height,
                safeTop: insets.top, safeRight: insets.right,
                safeBottom: insets.bottom, safeLeft: insets.left
            )
        }

        /// `HomeWebBridge.resolveInlineEpisode`. iOS awaits the page's promise directly, so the
        /// Android side's `inlineResult` callback, UUID-keyed map and `CompletableFuture` have no
        /// equivalent here and are not ported.
        func resolveInlineEpisode(_ payload: String) async -> URL? {
            guard let webView,
                  let episode = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) else { return nil }
            let script = """
            const resolver = window.__fmWebHomeInlineResolver || window.__fmYmvidResolveEpisode;
            if (typeof resolver !== 'function') return '';
            const result = await resolver(episode);
            return (result && result.url) || '';
            """
            let value = try? await webView.callAsyncJavaScript(
                script, arguments: ["episode": episode], contentWorld: .page
            )
            guard let text = value as? String else { return nil }
            return URL(string: text)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let call = WebHomeBridge.decodeMessage(message.body), let bridge else { return }
            // Swift 6 region isolation: `[String: Any]` is not Sendable, and `handle` is
            // nonisolated, so the decoded payload cannot be sent out of this @MainActor method.
            // The page sends the payload as JSON text to begin with, so the text crosses and the
            // dictionary is rebuilt inside the task, where it has no other alias.
            let payloadJSON = (message.body as? [String: Any])?["payload"] as? String ?? "{}"
            let id = call.id
            let method = call.method
            Task {
                let script = await Self.respond(bridge: bridge, id: id, method: method, payloadJSON: payloadJSON)
                // The content-world form answers `Any?`: the plain async form fails on a script that returns nothing.
                _ = try? await webView?.evaluateJavaScript(script, in: nil, contentWorld: .page)
            }
        }

        /// Runs the bridge call off the main actor so the `[String: Any]` payload is created and
        /// consumed inside one nonisolated region and never crosses an isolation boundary — only
        /// the JSON text in and the script text out, both `Sendable`.
        private nonisolated static func respond(
            bridge: WebHomeBridge, id: String, method: String, payloadJSON: String
        ) async -> String {
            let payload = (try? JSONSerialization.jsonObject(with: Data(payloadJSON.utf8))) as? [String: Any] ?? [:]
            do {
                return WebHomeBridge.resolveScript(id: id, json: try await bridge.handle(method: method, payload: payload))
            } catch {
                return WebHomeBridge.rejectScript(id: id, message: error.localizedDescription)
            }
        }
    }
}

#if DEBUG
@MainActor enum ListingFault {
    static var pending = UserDefaults.standard.integer(forKey: "failListingPageOnce")
    /// W-216: `-failSearchPageOnce N` makes a search's page N fail the first time.
    nonisolated(unsafe) static var searchPending = UserDefaults.standard.integer(forKey: "failSearchPageOnce")
}
#endif


// iOS 16 backports. iOS 17-only SwiftUI symbols never execute on an older system.
/// iOS 17+ draws the system `ContentUnavailableView` exactly as before; only iOS 16 gets the VStack.
struct CompatContentUnavailableView: View {
    private let label: AnyView
    private let description: AnyView?
    private let actions: AnyView
    private var searchText: String?

    init(_ title: String, systemImage: String, description: Text? = nil) {
        label = AnyView(Label(title, systemImage: systemImage))
        self.description = description.map { AnyView($0) }
        actions = AnyView(EmptyView())
    }

    init<L: View, D: View, A: View>(
        @ViewBuilder label: () -> L,
        @ViewBuilder description: () -> D,
        @ViewBuilder actions: () -> A
    ) {
        self.label = AnyView(label())
        self.description = AnyView(description())
        self.actions = AnyView(actions())
    }

    static func search(text: String) -> Self {
        var view = Self("沒有找到「\(text)」", systemImage: "magnifyingglass", description: Text("請試試其他關鍵字。"))
        view.searchText = text
        return view
    }

    var body: some View {
        if #available(iOS 17.0, *) {
            if let searchText {
                ContentUnavailableView.search(text: searchText)
            } else {
                ContentUnavailableView { label } description: { description } actions: { actions }
            }
        } else {
            VStack(spacing: 12) {
                label.font(.title3.weight(.semibold))
                description.font(.subheadline).foregroundStyle(.secondary)
                actions.padding(.top, 6)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 36)
        }
    }
}

private struct CompatChangeModifier<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var previous: Value?

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.onChange(of: value, initial: initial) { action($0, $1) }
        } else {
            content
                .onAppear {
                    guard previous == nil else { return }
                    previous = value
                    if initial { action(value, value) }
                }
                .onChange(of: value) { newValue in
                    let oldValue = previous ?? value
                    previous = newValue
                    action(oldValue, newValue)
                }
        }
    }
}

extension View {
    func onChangeCompat<Value: Equatable>(
        of value: Value, initial: Bool = false, _ action: @escaping (Value, Value) -> Void
    ) -> some View {
        modifier(CompatChangeModifier(value: value, initial: initial, action: action))
    }

    func onChangeCompat<Value: Equatable>(
        of value: Value, initial: Bool = false, _ action: @escaping () -> Void
    ) -> some View {
        onChangeCompat(of: value, initial: initial) { _, _ in action() }
    }
}

private struct CompatHeartEffect: ViewModifier {
    let bounces: Int

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: bounces)
        } else {
            content
        }
    }
}

/// A row badge in the accent colour; `foregroundStyle` returns `Text` only from iOS 17.
@MainActor private func accentBadge(_ title: String) -> Text {
    if #available(iOS 17.0, *) {
        return Text(title).foregroundStyle(appAccent)
    } else {
        return Text(title).foregroundColor(appAccent)
    }
}

/// `.snappy` is iOS 17; iOS 16 gets the nearest spring.
private var favoriteToggleAnimation: Animation {
    if #available(iOS 17.0, *) { return .snappy }
    return .spring(response: 0.3, dampingFraction: 0.8)
}

private struct CompatScrollBounceBasedOnSize: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.scrollBounceBehavior(.basedOnSize)
        } else {
            content
        }
    }
}

private struct CompatListSectionSpacing: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.listSectionSpacing(20)
        } else {
            content
        }
    }
}


/// Keeps exactly one bottom navigation surface on every supported iOS version.
/// iOS 16 uses the native tab bar because SwiftUI's hide preference does not
/// consistently hide the bar in this nested NavigationStack/TabView hierarchy.
/// iOS 17+ preserves the existing custom CinematicTabBar.
private struct PlatformTabBarVisibility: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.toolbar(.hidden, for: .tabBar)
        } else {
            content.toolbar(.visible, for: .tabBar)
        }
    }
}
