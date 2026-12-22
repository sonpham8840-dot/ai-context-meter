import AppKit
import Darwin
import Foundation
import SwiftUI

final class DirectoryWatcher {
    private let watchQueue = DispatchQueue(label: "local.ai.context-meter.watcher", qos: .userInitiated)
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pendingWork: DispatchWorkItem?
    private let onChange: () -> Void

    init(urls: [URL], onChange: @escaping () -> Void) {
        self.onChange = onChange
        for url in urls {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .extend, .attrib],
                queue: watchQueue
            )
            src.setEventHandler { [weak self] in
                self?.scheduleTrigger()
            }
            src.setCancelHandler {
                close(fd)
            }
            src.resume()
            sources.append(src)
        }
    }

    private func scheduleTrigger() {
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            DispatchQueue.main.async(execute: self.onChange)
        }
        pendingWork = work
        watchQueue.asyncAfter(deadline: .now() + 0.035, execute: work)
    }

    deinit {
        pendingWork?.cancel()
        for src in sources {
            src.cancel()
        }
    }
}

@MainActor
final class MeterStore: ObservableObject {
    @Published var snapshot: ContextSnapshot?
    @Published var activeTip: HoverTip? = nil
    @Published var settings: MeterSettings = DataReader.shared.loadSettings()
    @Published var activeTab: HUDTab = .context
    @Published var frontmostMode: FrontmostMode = .antigravity
    @Published var themeMode: ThemeMode = ThemeMode(rawValue: UserDefaults.standard.string(forKey: "AIContextMeter.themeMode") ?? "auto") ?? .auto
    @Published var hudStyle: HUDStyle = HUDStyle(rawValue: UserDefaults.standard.string(forKey: "AIContextMeter.hudStyle") ?? HUDStyle.liquidGlass.rawValue) ?? .liquidGlass
    @Published var systemIsDark: Bool = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    @Published var quotaStatus: QuotaStatus = .idle
    @Published var copiedAgyCmd: Bool = false
    @Published var pinnedConversationId: String? = nil
    @Published var previewModelId: String? = nil
    @Published var isCollapsed: Bool = false
    @Published var isPositionLocked: Bool = UserDefaults.standard.bool(forKey: "AIContextMeter.isPositionLocked")
    @Published var isAlwaysOnTop: Bool = true
    @Published var showCompare: Bool = false
    @Published var showSessions: Bool = false
    @Published var showSettings: Bool = false
    @Published var vndInputText: String = "26200"
    @Published var isFetchingRate: Bool = false
    @Published var isSyncingPricing: Bool = false
    @Published var pricingSyncStatus: String = ""
    @Published var savedToast: Bool = false
    @Published var clockMinute: Int = Int(Date().timeIntervalSince1970 / 60)

    var onMenuBarUpdate: ((ContextSnapshot?) -> Void)?
    var onAlwaysOnTopChanged: ((Bool) -> Void)?
    var onThemeModeChanged: ((ThemeMode) -> Void)?
    var onHUDStyleChanged: ((HUDStyle) -> Void)?
    var onHideRequested: (() -> Void)?
    var onResizeNeeded: (() -> Void)?
    var onRequestKeyFocus: (() -> Void)?
    private var lastNonSelfWindowTitle: String = ""

    private var timer: Timer?
    private var quotaTimer: Timer?
    private var rateTimer: Timer?
    private var pricingTimer: Timer?
    private let bgQueue = DispatchQueue(label: "local.ai.context-meter.reader", qos: .userInitiated)
    private let quotaQueue = DispatchQueue(label: "local.ai.context-meter.quota", qos: .utility)
    private var isFetching = false
    private var isFetchingQuota = false
    private var pendingRefresh = false
    private var didWarmUp = false
    private var snapshotByMode: [FrontmostMode: ContextSnapshot] = [:]
    private var snapshotBySession: [FrontmostMode: [String: ContextSnapshot]] = [:]
    private var directoryWatcher: DirectoryWatcher?

    init() {
        vndInputText = String(Int(settings.usdToVnd))
        refresh()
        refreshQuota()
        if settings.autoVndRate {
            refreshExchangeRate(force: false)
        }
        if let meta = DataReader.shared.loadRemotePricingMeta() {
            pricingSyncStatus = "\(meta.source) · \(meta.count) model"
        }
        if settings.autoPricingSync {
            refreshRemotePricing(force: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.warmUpOtherModes()
        }
        directoryWatcher = DirectoryWatcher(urls: DataReader.shared.sessionWatchDirectories()) { [weak self] in
            self?.refresh(force: true)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                let m = Int(Date().timeIntervalSince1970 / 60)
                if m != self.clockMinute {
                    self.clockMinute = m
                    if self.isCollapsed {
                        self.onResizeNeeded?()
                    }
                }
                self.refresh()
            }
        }
        quotaTimer = Timer.scheduledTimer(withTimeInterval: 180.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshQuota()
            }
        }
        rateTimer = Timer.scheduledTimer(withTimeInterval: 21600.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshExchangeRate(force: false)
            }
        }
        pricingTimer = Timer.scheduledTimer(withTimeInterval: 21600.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRemotePricing(force: false)
            }
        }
    }

    func refreshExchangeRate(force: Bool) {
        if isFetchingRate { return }
        if !force && !settings.autoVndRate { return }
        isFetchingRate = true
        DataReader.shared.fetchLiveUsdToVnd { [weak self] rate in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isFetchingRate = false
                guard let rate = rate else { return }
                self.settings.usdToVnd = rate
                self.settings.autoVndRate = true
                self.vndInputText = String(Int(rate))
                DataReader.shared.saveSettings(self.settings)
                self.refresh()
            }
        }
    }

    func refreshRemotePricing(force: Bool) {
        if isSyncingPricing { return }
        if !force {
            if !settings.autoPricingSync { return }
            if let meta = DataReader.shared.loadRemotePricingMeta(),
               Date().timeIntervalSince(meta.updatedAt) < 86_400 {
                return
            }
        }
        isSyncingPricing = true
        DataReader.shared.fetchRemotePricing { [weak self] meta in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isSyncingPricing = false
                if let meta = meta {
                    self.pricingSyncStatus = "\(meta.source) · \(meta.count) model"
                    if force {
                        self.settings.autoPricingSync = true
                        DataReader.shared.saveSettings(self.settings)
                    }
                    self.refresh(force: true)
                } else if force && self.pricingSyncStatus.isEmpty {
                    self.pricingSyncStatus = "Offline"
                }
            }
        }
    }

    func refreshQuota() {
        if isFetchingQuota { return }
        isFetchingQuota = true
        if case .idle = quotaStatus { quotaStatus = .loading }
        quotaQueue.async { [weak self] in
            let status = DataReader.shared.fetchAccountQuota()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isFetchingQuota = false
                if self.quotaStatus != status {
                    self.quotaStatus = status
                    self.onResizeNeeded?()
                }
            }
        }
    }

    func copyAgyInstallCommand() {
        let cmd = "brew install --cask antigravity-cli"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        copiedAgyCmd = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.copiedAgyCmd = false
        }
    }

    func switchMode(to newMode: FrontmostMode) {
        if frontmostMode == newMode { return }
        frontmostMode = newMode
        pinnedConversationId = nil
        activeTip = nil
        if let cached = snapshotByMode[newMode] {
            let countChanged = snapshot?.sessionByModel.count != cached.sessionByModel.count || snapshot?.mode != cached.mode
            snapshot = cached
            onMenuBarUpdate?(cached)
            if countChanged {
                onResizeNeeded?()
            }
        }
        refresh(force: true)
        if newMode == .antigravity {
            refreshQuota()
        } else if newMode == .terminalOrEditor, case .idle = quotaStatus {
            refreshQuota()
        }
    }

    func selectSession(_ conversationId: String?) {
        pinnedConversationId = conversationId
        activeTip = nil
        if let cid = conversationId,
           let cached = snapshotBySession[frontmostMode]?[cid] {
            let countChanged = snapshot?.sessionByModel.count != cached.sessionByModel.count
                || snapshot?.mode != cached.mode
            snapshot = cached
            onMenuBarUpdate?(cached)
            if countChanged {
                onResizeNeeded?()
            }
        }
        refresh(force: true)
    }

    private func warmUpOtherModes() {
        if didWarmUp { return }
        didWarmUp = true
        let currentSettings = settings
        let allModes: [FrontmostMode] = [.antigravity, .claudeDesktop, .codexDesktop, .terminalOrEditor]
        quotaQueue.async { [weak self] in
            var warmed: [(FrontmostMode, ContextSnapshot)] = []
            for m in allModes {
                let snap: ContextSnapshot?
                switch m {
                case .antigravity:
                    snap = DataReader.shared.buildAntigravitySnapshot(pinnedConversationId: nil, previewModelId: nil, settings: currentSettings)
                case .claudeDesktop:
                    snap = DataReader.shared.buildClaudeDesktopSnapshot(pinnedConversationId: nil, previewModelId: nil, settings: currentSettings)
                case .codexDesktop:
                    snap = DataReader.shared.buildCodexDesktopSnapshot(pinnedConversationId: nil, previewModelId: nil, settings: currentSettings)
                case .terminalOrEditor:
                    snap = DataReader.shared.buildTerminalAgentSnapshot(pinnedConversationId: nil, previewModelId: nil, settings: currentSettings)
                }
                if let snap = snap {
                    warmed.append((m, snap))
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                for (m, snap) in warmed where self.snapshotByMode[m] == nil {
                    self.snapshotByMode[m] = snap
                }
            }
        }
    }

    func refresh(force: Bool = false) {
        if isFetching {
            if force { pendingRefresh = true }
            return
        }
        isFetching = true

        let pinned = pinnedConversationId
        let preview = previewModelId
        let keepEditingSettings = showSettings
        let currentSettings = settings
        let mode = frontmostMode
        let frontApp = NSWorkspace.shared.frontmostApplication
        let titleHint: String
        if let app = frontApp, app.bundleIdentifier != "local.ai.context-meter" {
            let fetched = DataReader.frontmostWindowTitle(for: app.processIdentifier)
            titleHint = fetched
            lastNonSelfWindowTitle = fetched
        } else {
            titleHint = lastNonSelfWindowTitle
        }

        bgQueue.async { [weak self] in
            let freshSettings = keepEditingSettings ? currentSettings : DataReader.shared.loadSettings()
            let snap: ContextSnapshot?
            switch mode {
            case .antigravity:
                snap = DataReader.shared.buildAntigravitySnapshot(
                    pinnedConversationId: pinned,
                    previewModelId: preview,
                    settings: freshSettings
                )
            case .claudeDesktop:
                snap = DataReader.shared.buildClaudeDesktopSnapshot(
                    pinnedConversationId: pinned,
                    previewModelId: preview,
                    settings: freshSettings,
                    windowTitleHint: titleHint
                )
            case .codexDesktop:
                snap = DataReader.shared.buildCodexDesktopSnapshot(
                    pinnedConversationId: pinned,
                    previewModelId: preview,
                    settings: freshSettings,
                    windowTitleHint: titleHint
                )
            case .terminalOrEditor:
                snap = DataReader.shared.buildTerminalAgentSnapshot(
                    pinnedConversationId: pinned,
                    previewModelId: preview,
                    settings: freshSettings,
                    windowTitleHint: titleHint
                )
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isFetching = false
                if !keepEditingSettings && self.settings != freshSettings {
                    self.settings = freshSettings
                    self.vndInputText = String(Int(freshSettings.usdToVnd))
                }
                if let snap = snap {
                    self.snapshotByMode[mode] = snap
                    self.snapshotBySession[mode, default: [:]][snap.conversationId] = snap
                }
                if self.frontmostMode == mode && self.snapshot != snap {
                    let countChanged = self.snapshot?.sessionByModel.count != snap?.sessionByModel.count
                        || self.snapshot?.mode != snap?.mode
                    self.snapshot = snap
                    self.onMenuBarUpdate?(snap)
                    if countChanged || self.isCollapsed {
                        self.onResizeNeeded?()
                    }
                }
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refresh(force: false)
                }
            }
        }
    }

    func saveVndRate() {
        let cleaned = vndInputText.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        if let val = Double(cleaned), val > 0 {
            settings.usdToVnd = val
            settings.autoVndRate = false
            DataReader.shared.saveSettings(settings)
            savedToast = true
            refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.savedToast = false
            }
        }
    }

    func setClaudeContextWindow(_ win: Int) {
        settings.claudeContextWindow = win
        DataReader.shared.saveSettings(settings)
        refresh()
    }

    func toggleCompareModel(_ id: String) {
        previewModelId = (previewModelId == id) ? nil : id
        refresh()
    }

    func resetSimulation() {
        previewModelId = nil
        refresh()
    }

    func toggleCollapse() {
        isCollapsed.toggle()
        onResizeNeeded?()
    }

    func setThemeMode(_ mode: ThemeMode) {
        themeMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "AIContextMeter.themeMode")
        onThemeModeChanged?(mode)
    }

    func setHUDStyle(_ style: HUDStyle) {
        hudStyle = style
        UserDefaults.standard.set(style.rawValue, forKey: "AIContextMeter.hudStyle")
        onHUDStyleChanged?(style)
        onResizeNeeded?()
    }

    func syncSystemAppearance() {
        systemIsDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    func togglePositionLock() {
        isPositionLocked.toggle()
        UserDefaults.standard.set(isPositionLocked, forKey: "AIContextMeter.isPositionLocked")
    }

    func toggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        onAlwaysOnTopChanged?(isAlwaysOnTop)
    }
}
