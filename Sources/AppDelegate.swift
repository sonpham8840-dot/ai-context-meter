import AppKit
import SwiftUI

private final class SizingHostingView<Content: View>: NSHostingView<Content> {
    var onIntrinsicSizeInvalidated: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onIntrinsicSizeInvalidated?()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    enum MenuBarStyle: String {
        case full = "full"
        case compact = "compact"
        case minimal = "minimal"
    }

    private var statusItem: NSStatusItem!
    private var panel: FloatingHUDPanel!
    private var containerView: NSView!
    private var glassView: NSView? = nil
    private var hostingView: SizingHostingView<HUDView>!
    private var pendingFitWork: DispatchWorkItem?
    private let store = MeterStore()

    private var onlyOverAIApps: Bool = UserDefaults.standard.object(forKey: "AIContextMeter.onlyOverAIApps") as? Bool ?? true
    private var includeClaudeDesktop: Bool = UserDefaults.standard.object(forKey: "AIContextMeter.includeClaudeDesktop") as? Bool ?? true
    private var includeCodexDesktop: Bool = UserDefaults.standard.object(forKey: "AIContextMeter.includeCodexDesktop") as? Bool ?? true
    private var includeTerminalAndEditor: Bool = UserDefaults.standard.object(forKey: "AIContextMeter.includeTerminalAndEditor") as? Bool ?? true
    private var menuBarStyle: MenuBarStyle = MenuBarStyle(rawValue: UserDefaults.standard.string(forKey: "AIContextMeter.menuBarStyle") ?? "full") ?? .full
    private var userHidPanel: Bool = false
    private var isAdjustingFrame: Bool = false
    private var anchorTopRight: NSPoint? = nil

    private let posTopRightXKey = "AIContextMeter.topRightX"
    private let posTopRightYKey = "AIContextMeter.topRightY"
    private let menuBarStyleKey = "AIContextMeter.menuBarStyle"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupMenuBar()
        setupFloatingPanel()
        observeActiveAppChanges()
        observeSystemThemeChanges()

        store.onMenuBarUpdate = { [weak self] snap in
            self?.updateMenuBarTitle(snap)
        }
        store.onAlwaysOnTopChanged = { [weak self] onTop in
            self?.panel.level = onTop ? .floating : .normal
        }
        store.onThemeModeChanged = { [weak self] mode in
            self?.applyPanelAppearance(mode)
        }
        store.onHUDStyleChanged = { [weak self] _ in
            guard let self = self else { return }
            self.syncPanelGlassBackdrop()
            self.applyPanelAppearance(self.store.themeMode)
            self.fitPanelToContent(preserveTopRight: true)
        }
        store.onHideRequested = { [weak self] in
            self?.userHidPanel = true
            self?.panel.orderOut(nil)
        }
        store.onResizeNeeded = { [weak self] in
            DispatchQueue.main.async {
                self?.fitPanelToContent(preserveTopRight: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    self?.fitPanelToContent(preserveTopRight: true)
                }
            }
        }
        store.onRequestKeyFocus = { [weak self] in
            guard let self = self else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.panel.makeKeyAndOrderFront(nil)
        }

        applyPanelAppearance(store.themeMode)
        updateMenuBarTitle(store.snapshot)
        syncPanelVisibilityForFrontmostApp()
    }

    private func applyPanelAppearance(_ mode: ThemeMode) {
        if store.hudStyle == .studioHUD {
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.invalidateShadow()
            return
        }
        switch mode {
        case .auto: panel.appearance = nil
        case .light: panel.appearance = NSAppearance(named: .aqua)
        case .dark: panel.appearance = NSAppearance(named: .darkAqua)
        }
        panel.invalidateShadow()
    }

    private func observeSystemThemeChanges() {
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleSystemThemeChanged(_:)),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )
    }

    @objc private func handleSystemThemeChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.store.syncSystemAppearance()
            self.applyPanelAppearance(self.store.themeMode)
            self.updateMenuBarTitle(self.store.snapshot)
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard !isAdjustingFrame, let panel = panel, panel.isVisible else { return }
        let f = panel.frame
        anchorTopRight = NSPoint(x: f.maxX, y: f.maxY)
        UserDefaults.standard.set(Double(f.maxX), forKey: posTopRightXKey)
        UserDefaults.standard.set(Double(f.maxY), forKey: posTopRightYKey)
    }

    // MARK: - Active App Scoping & Auto-Switching

    private func isSelfApp(_ app: NSRunningApplication?) -> Bool {
        guard let app = app else { return false }
        return (app.bundleIdentifier ?? "").lowercased() == "local.ai.context-meter"
    }

    private func isAntigravityApp(_ app: NSRunningApplication?) -> Bool {
        guard let app = app else { return false }
        let bid = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()
        if bid.hasPrefix("com.google.antigravity") { return true }
        if name.contains("antigravity") { return true }
        return false
    }

    private func isClaudeDesktopApp(_ app: NSRunningApplication?) -> Bool {
        guard let app = app else { return false }
        let bid = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()
        if bid.hasPrefix("com.anthropic.claude") { return true }
        if name == "claude" { return true }
        return false
    }

    private func isCodexDesktopApp(_ app: NSRunningApplication?) -> Bool {
        guard let app = app else { return false }
        let bid = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()
        if bid.hasPrefix("com.openai.codex") { return true }
        if name.contains("codex") { return true }
        return false
    }

    private func isTerminalOrEditor(_ app: NSRunningApplication?) -> Bool {
        guard let app = app else { return false }
        let bid = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()
        let bundleIds: Set<String> = [
            "com.microsoft.vscode",
            "com.microsoft.vscodeinsiders",
            "com.vscodium",
            "com.todesktop.230313mzl4w4u92",
            "com.exafunction.windsurf",
            "com.apple.terminal",
            "com.googlecode.iterm2",
            "dev.warp.warp-stable",
            "com.mitchellh.ghostty",
            "net.kovidgoyal.kitty",
            "org.alacritty",
            "com.github.wez.wezterm",
        ]
        if bundleIds.contains(bid) { return true }
        if name.contains("visual studio code") || name == "code" || name == "cursor" || name == "windsurf" || name == "terminal" || name == "iterm2" {
            return true
        }
        return false
    }

    private func observeActiveAppChanges() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(handleWorkspaceChange(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWorkspaceChange(_:)), name: NSWorkspace.didHideApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWorkspaceChange(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    @objc private func handleWorkspaceChange(_ notification: Notification) {
        syncPanelVisibilityForFrontmostApp()
    }

    private func syncPanelVisibilityForFrontmostApp() {
        if userHidPanel {
            panel.orderOut(nil)
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        if isSelfApp(front) {
            showPanel()
            return
        }
        if isAntigravityApp(front) {
            store.switchMode(to: .antigravity)
            showPanel()
            return
        }
        if includeClaudeDesktop && isClaudeDesktopApp(front) {
            store.switchMode(to: .claudeDesktop)
            showPanel()
            return
        }
        if includeCodexDesktop && isCodexDesktopApp(front) {
            store.switchMode(to: .codexDesktop)
            showPanel()
            return
        }
        if includeTerminalAndEditor && isTerminalOrEditor(front) {
            store.switchMode(to: .terminalOrEditor)
            showPanel()
            return
        }
        if !onlyOverAIApps {
            showPanel()
            return
        }
        panel.orderOut(nil)
    }

    // MARK: - Retina Vector Menu Bar

    private func makeMenuBarRingImage(percent: Double?, isClaude: Bool, isCodex: Bool) -> NSImage {
        let size = NSSize(width: 15, height: 15)
        let appearance = statusItem?.button?.effectiveAppearance
        let img = NSImage(size: size, flipped: false) { _ in
            let drawWork = {
                let center = NSPoint(x: 7.5, y: 7.5)
                let radius: CGFloat = 5.4
                let lineWidth: CGFloat = 1.9

                let levelColor: NSColor
                if let pct = percent {
                    if pct >= 80 {
                        levelColor = NSColor(srgbRed: 0.93, green: 0.29, blue: 0.29, alpha: 1.0)
                    } else if pct >= 55 {
                        levelColor = NSColor(srgbRed: 0.94, green: 0.60, blue: 0.14, alpha: 1.0)
                    } else if isClaude {
                        levelColor = NSColor(srgbRed: 0.85, green: 0.45, blue: 0.29, alpha: 1.0)
                    } else if isCodex {
                        levelColor = NSColor(srgbRed: 0.08, green: 0.72, blue: 0.52, alpha: 1.0)
                    } else {
                        levelColor = NSColor(srgbRed: 0.12, green: 0.75, blue: 0.49, alpha: 1.0)
                    }
                } else {
                    levelColor = NSColor.secondaryLabelColor
                }

                let trackPath = NSBezierPath()
                trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360, clockwise: false)
                trackPath.lineWidth = lineWidth
                NSColor.labelColor.withAlphaComponent(0.24).setStroke()
                trackPath.stroke()

                if let pct = percent {
                    let p = max(0.0, min(100.0, pct))
                    if p > 0 {
                        let sweep = max(10.0, CGFloat(p / 100.0) * 360.0)
                        let arcPath = NSBezierPath()
                        arcPath.appendArc(
                            withCenter: center,
                            radius: radius,
                            startAngle: 90,
                            endAngle: 90 - sweep,
                            clockwise: true
                        )
                        arcPath.lineWidth = lineWidth
                        arcPath.lineCapStyle = .round
                        levelColor.setStroke()
                        arcPath.stroke()
                    }
                }

                let dotRadius: CGFloat = 1.3
                let dotRect = NSRect(
                    x: center.x - dotRadius,
                    y: center.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                let dotPath = NSBezierPath(ovalIn: dotRect)
                levelColor.setFill()
                dotPath.fill()
            }

            if let app = appearance {
                app.performAsCurrentDrawingAppearance(drawWork)
            } else {
                drawWork()
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.imagePosition = .imageLeading
            btn.imageHugsTitle = true
            btn.image = makeMenuBarRingImage(percent: nil, isClaude: false, isCodex: false)
            btn.target = self
            btn.action = #selector(handleStatusBarClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
            btn.attributedTitle = NSAttributedString(
                string: " Context",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
            )
        }
    }

    private func updateMenuBarTitle(_ snap: ContextSnapshot?) {
        guard let btn = statusItem?.button else { return }
        let isClaude = (snap?.mode == .claudeDesktop) || (snap?.sourceLabel == "Claude Code")
        let isCodex = (snap?.mode == .codexDesktop) || (snap?.sourceLabel == "Codex")
        btn.image = makeMenuBarRingImage(percent: snap?.contextPercent, isClaude: isClaude, isCodex: isCodex)

        guard let s = snap else {
            btn.attributedTitle = NSAttributedString(
                string: " Context",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
            )
            btn.toolTip = "AI Context Meter"
            return
        }

        let pctStr = s.contextPercent < 10
            ? String(format: "%.1f%%", s.contextPercent)
            : String(format: "%.0f%%", s.contextPercent)

        let attr = NSMutableAttributedString(
            string: " \(pctStr)",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        let sepAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]

        switch menuBarStyle {
        case .minimal:
            break
        case .compact:
            attr.append(NSAttributedString(string: " · ", attributes: sepAttr))
            attr.append(NSAttributedString(
                string: Fmt.usd(s.totalUsd),
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
            ))
        case .full:
            attr.append(NSAttributedString(string: " · ", attributes: sepAttr))
            attr.append(NSAttributedString(
                string: Fmt.usd(s.totalUsd),
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
            ))
            attr.append(NSAttributedString(string: " · ", attributes: sepAttr))
            attr.append(NSAttributedString(
                string: Fmt.vnd(s.totalUsd * s.usdToVnd, compact: true),
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            ))
        }

        btn.attributedTitle = attr
        btn.toolTip = "\(s.sourceLabel) · Context \(pctStr) (\(Fmt.tokens(s.currentContextTokens))/\(Fmt.tokens(s.contextWindow))) · \(Fmt.usd(s.totalUsd)) (\(Fmt.vnd(s.totalUsd * s.usdToVnd)))"
    }

    // MARK: - Panel Sizing & Positioning

    private func setupFloatingPanel() {
        hostingView = SizingHostingView(rootView: HUDView(store: store))
        if #available(macOS 13.0, *) {
            hostingView.sizingOptions = .intrinsicContentSize
        }
        containerView = NSView(frame: NSRect(x: 0, y: 0, width: 292, height: 340))
        containerView.wantsLayer = false
        hostingView.frame = containerView.bounds
        hostingView.autoresizingMask = [.width, .height]
        containerView.addSubview(hostingView)

        hostingView.onIntrinsicSizeInvalidated = { [weak self] in
            self?.scheduleFit(preserveTopRight: true)
        }

        panel = FloatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 292, height: 340),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.delegate = self
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false
        panel.contentView = containerView
        syncPanelGlassBackdrop()

        fitPanelToContent(preserveTopRight: false)
        restoreOrPositionTopRight()
    }

    private func syncPanelGlassBackdrop() {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if store.hudStyle == .liquidGlass {
                let glass: NSGlassEffectView
                if let existing = glassView as? NSGlassEffectView {
                    glass = existing
                } else {
                    let created = NSGlassEffectView(frame: containerView.bounds)
                    created.autoresizingMask = [.width, .height]
                    created.style = .regular
                    created.tintColor = nil
                    glassView = created
                    glass = created
                }

                if glass.superview !== containerView {
                    hostingView.removeFromSuperview()
                    glass.frame = containerView.bounds
                    glass.contentView = hostingView
                    containerView.addSubview(glass)
                } else if glass.contentView !== hostingView {
                    hostingView.removeFromSuperview()
                    glass.contentView = hostingView
                }

                glass.cornerRadius = store.isCollapsed ? max(14, panel.frame.height / 2.0) : 22.0
                panel.invalidateShadow()
            } else if let existing = glassView as? NSGlassEffectView {
                if existing.contentView === hostingView {
                    existing.contentView = nil
                }
                existing.removeFromSuperview()
                hostingView.removeFromSuperview()
                hostingView.translatesAutoresizingMaskIntoConstraints = true
                hostingView.frame = containerView.bounds
                hostingView.autoresizingMask = [.width, .height]
                containerView.addSubview(hostingView)
                panel.invalidateShadow()
            }
        }
        #endif
    }

    private func scheduleFit(preserveTopRight: Bool) {
        guard !isAdjustingFrame else { return }
        pendingFitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isAdjustingFrame else { return }
            self.fitPanelToContent(preserveTopRight: preserveTopRight)
        }
        pendingFitWork = work
        DispatchQueue.main.async(execute: work)
    }

    private func ensurePanelOnVisibleScreen() {
        let f = panel.frame
        let center = NSPoint(x: f.midX, y: f.midY)
        if NSScreen.screens.contains(where: { $0.visibleFrame.contains(center) }) {
            return
        }
        positionTopRight()
    }

    private func restoreOrPositionTopRight() {
        let savedX = UserDefaults.standard.object(forKey: posTopRightXKey) as? Double
        let savedY = UserDefaults.standard.object(forKey: posTopRightYKey) as? Double
        if let rx = savedX, let ry = savedY {
            let size = panel.frame.size
            let targetPoint = NSPoint(x: CGFloat(rx) - size.width / 2, y: CGFloat(ry) - size.height / 2)
            let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(targetPoint) }) ?? NSScreen.main ?? NSScreen.screens.first
            if let screen = targetScreen {
                let vf = screen.visibleFrame
                let x = min(max(vf.minX + 4, CGFloat(rx) - size.width), vf.maxX - size.width - 4)
                let y = min(max(vf.minY + 4, CGFloat(ry) - size.height), vf.maxY - size.height - 4)
                isAdjustingFrame = true
                panel.setFrameOrigin(NSPoint(x: x, y: y))
                isAdjustingFrame = false
                anchorTopRight = NSPoint(x: x + size.width, y: y + size.height)
                return
            }
        }
        positionTopRight()
    }

    private func positionTopRight() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        let size = panel.frame.size
        let x = vf.maxX - size.width - 4
        let y = vf.maxY - size.height - 4
        isAdjustingFrame = true
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        isAdjustingFrame = false
        anchorTopRight = NSPoint(x: x + size.width, y: y + size.height)
    }

    private func fitPanelToContent(preserveTopRight: Bool) {
        hostingView.layoutSubtreeIfNeeded()
        let oldFrame = panel.frame
        let fitting = hostingView.fittingSize
        guard fitting.width > 1.0 && fitting.height > 1.0 else { return }
        let newSize = NSSize(width: max(160, ceil(fitting.width)), height: max(30, ceil(fitting.height)))
        let targetCornerRadius: CGFloat = store.isCollapsed ? max(14, newSize.height / 2.0) : 22.0

        #if compiler(>=6.2)
        if #available(macOS 26.0, *),
           let glass = glassView as? NSGlassEffectView,
           glass.superview === containerView,
           abs(glass.cornerRadius - targetCornerRadius) > 0.25 {
            glass.cornerRadius = targetCornerRadius
            panel.invalidateShadow()
        }
        #endif

        let anchor = preserveTopRight ? (anchorTopRight ?? NSPoint(x: oldFrame.maxX, y: oldFrame.maxY)) : nil
        var newX = anchor.map { $0.x - newSize.width } ?? oldFrame.origin.x
        var newY = anchor.map { $0.y - newSize.height } ?? oldFrame.origin.y

        if let vf = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            newX = min(max(vf.minX + 4, newX), vf.maxX - newSize.width - 4)
            newY = min(max(vf.minY + 4, newY), vf.maxY - newSize.height - 4)
        }

        let targetFrame = NSRect(x: newX, y: newY, width: newSize.width, height: newSize.height)
        if abs(targetFrame.origin.x - oldFrame.origin.x) < 1.0
            && abs(targetFrame.origin.y - oldFrame.origin.y) < 1.0
            && abs(targetFrame.width - oldFrame.width) < 1.0
            && abs(targetFrame.height - oldFrame.height) < 1.0 {
            return
        }

        isAdjustingFrame = true
        defer { isAdjustingFrame = false }
        panel.setFrame(targetFrame, display: true)
        if let gv = glassView, gv.superview === containerView {
            gv.frame = containerView.bounds
            containerView.layoutSubtreeIfNeeded()
        } else {
            hostingView.frame = containerView.bounds
        }
        panel.invalidateShadow()
    }

    private func showPanel() {
        fitPanelToContent(preserveTopRight: true)
        ensurePanelOnVisibleScreen()
        panel.level = store.isAlwaysOnTop ? .floating : .normal
        panel.orderFrontRegardless()
    }

    // MARK: - Right-Click Menu

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: panel.isVisible ? "Ẩn hộp nổi" : "Hiện hộp nổi", action: #selector(togglePanel), keyEquivalent: "")
            menu.addItem(withTitle: store.isCollapsed ? "Mở rộng chi tiết" : "Thu gọn thành 1 dòng", action: #selector(toggleMiniMode), keyEquivalent: "")
            menu.addItem(.separator())

            let aiOnlyItem = NSMenuItem(title: "Chỉ hiện trên AI Apps", action: #selector(toggleOnlyAIApps), keyEquivalent: "")
            aiOnlyItem.state = onlyOverAIApps ? .on : .off
            menu.addItem(aiOnlyItem)

            let claudeItem = NSMenuItem(title: "Theo dõi Claude Desktop", action: #selector(toggleIncludeClaude), keyEquivalent: "")
            claudeItem.state = includeClaudeDesktop ? .on : .off
            menu.addItem(claudeItem)

            let codexItem = NSMenuItem(title: "Theo dõi Codex Desktop", action: #selector(toggleIncludeCodex), keyEquivalent: "")
            codexItem.state = includeCodexDesktop ? .on : .off
            menu.addItem(codexItem)

            let termItem = NSMenuItem(title: "Theo dõi Terminal & VS Code", action: #selector(toggleIncludeTerminalAndEditor), keyEquivalent: "")
            termItem.state = includeTerminalAndEditor ? .on : .off
            menu.addItem(termItem)

            let lockItem = NSMenuItem(title: "Khóa vị trí hộp nổi", action: #selector(toggleLock), keyEquivalent: "")
            lockItem.state = store.isPositionLocked ? .on : .off
            menu.addItem(lockItem)

            let themeMenu = NSMenu()
            let autoItem = NSMenuItem(title: "Tự động theo hệ thống", action: #selector(selectThemeAuto), keyEquivalent: "")
            autoItem.state = store.themeMode == .auto ? .on : .off
            themeMenu.addItem(autoItem)
            let lightItem = NSMenuItem(title: "Sáng (Light)", action: #selector(selectThemeLight), keyEquivalent: "")
            lightItem.state = store.themeMode == .light ? .on : .off
            themeMenu.addItem(lightItem)
            let darkItem = NSMenuItem(title: "Tối (Dark)", action: #selector(selectThemeDark), keyEquivalent: "")
            darkItem.state = store.themeMode == .dark ? .on : .off
            themeMenu.addItem(darkItem)
            let themeParent = NSMenuItem(title: "Giao diện", action: nil, keyEquivalent: "")
            themeParent.submenu = themeMenu
            menu.addItem(themeParent)

            let styleMenu = NSMenu()
            let styleItems: [(HUDStyle, Selector)] = [
                (.classic, #selector(selectStyleClassic)),
                (.liquidGlass, #selector(selectStyleLiquidGlass)),
                (.controlCenter, #selector(selectStyleControlCenter)),
                (.studioHUD, #selector(selectStyleStudioHUD)),
            ]
            for (style, sel) in styleItems {
                let item = NSMenuItem(title: style.menuTitle, action: sel, keyEquivalent: "")
                item.state = store.hudStyle == style ? .on : .off
                styleMenu.addItem(item)
            }
            let styleParent = NSMenuItem(title: "Kiểu giao diện", action: nil, keyEquivalent: "")
            styleParent.submenu = styleMenu
            menu.addItem(styleParent)

            let barMenu = NSMenu()
            let fullBarItem = NSMenuItem(title: "Đầy đủ (% · USD · VND)", action: #selector(selectMenuBarFull), keyEquivalent: "")
            fullBarItem.state = menuBarStyle == .full ? .on : .off
            barMenu.addItem(fullBarItem)
            let compactBarItem = NSMenuItem(title: "Gọn (% · USD)", action: #selector(selectMenuBarCompact), keyEquivalent: "")
            compactBarItem.state = menuBarStyle == .compact ? .on : .off
            barMenu.addItem(compactBarItem)
            let minimalBarItem = NSMenuItem(title: "Tối giản (%)", action: #selector(selectMenuBarMinimal), keyEquivalent: "")
            minimalBarItem.state = menuBarStyle == .minimal ? .on : .off
            barMenu.addItem(minimalBarItem)
            let barParent = NSMenuItem(title: "Hiển thị Menu Bar", action: nil, keyEquivalent: "")
            barParent.submenu = barMenu
            menu.addItem(barParent)

            menu.addItem(.separator())
            menu.addItem(withTitle: "Cập nhật bảng giá model ngay", action: #selector(syncPricingNow), keyEquivalent: "")
            menu.addItem(withTitle: "Sửa bảng giá model (pricing.json)...", action: #selector(openPricingJson), keyEquivalent: "")
            menu.addItem(withTitle: "Đặt lại vị trí góc trên phải", action: #selector(resetPosition), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Thoát AI Context Meter", action: #selector(quitApp), keyEquivalent: "q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            togglePanel()
        }
    }

    @objc private func togglePanel() {
        if panel.isVisible {
            userHidPanel = true
            panel.orderOut(nil)
        } else {
            userHidPanel = false
            store.refresh()
            showPanel()
        }
    }

    @objc private func toggleOnlyAIApps() {
        onlyOverAIApps.toggle()
        UserDefaults.standard.set(onlyOverAIApps, forKey: "AIContextMeter.onlyOverAIApps")
        syncPanelVisibilityForFrontmostApp()
    }

    @objc private func toggleIncludeClaude() {
        includeClaudeDesktop.toggle()
        UserDefaults.standard.set(includeClaudeDesktop, forKey: "AIContextMeter.includeClaudeDesktop")
        syncPanelVisibilityForFrontmostApp()
    }

    @objc private func toggleIncludeCodex() {
        includeCodexDesktop.toggle()
        UserDefaults.standard.set(includeCodexDesktop, forKey: "AIContextMeter.includeCodexDesktop")
        syncPanelVisibilityForFrontmostApp()
    }

    @objc private func toggleIncludeTerminalAndEditor() {
        includeTerminalAndEditor.toggle()
        UserDefaults.standard.set(includeTerminalAndEditor, forKey: "AIContextMeter.includeTerminalAndEditor")
        syncPanelVisibilityForFrontmostApp()
    }

    @objc private func toggleMiniMode() {
        store.toggleCollapse()
        userHidPanel = false
        syncPanelVisibilityForFrontmostApp()
    }

    @objc private func toggleLock() { store.togglePositionLock() }
    @objc private func selectThemeAuto() { store.setThemeMode(.auto) }
    @objc private func selectThemeLight() { store.setThemeMode(.light) }
    @objc private func selectThemeDark() { store.setThemeMode(.dark) }
    @objc private func selectStyleClassic() { store.setHUDStyle(.classic) }
    @objc private func selectStyleLiquidGlass() { store.setHUDStyle(.liquidGlass) }
    @objc private func selectStyleControlCenter() { store.setHUDStyle(.controlCenter) }
    @objc private func selectStyleStudioHUD() { store.setHUDStyle(.studioHUD) }

    @objc private func selectMenuBarFull() {
        menuBarStyle = .full
        UserDefaults.standard.set(menuBarStyle.rawValue, forKey: menuBarStyleKey)
        updateMenuBarTitle(store.snapshot)
    }

    @objc private func selectMenuBarCompact() {
        menuBarStyle = .compact
        UserDefaults.standard.set(menuBarStyle.rawValue, forKey: menuBarStyleKey)
        updateMenuBarTitle(store.snapshot)
    }

    @objc private func selectMenuBarMinimal() {
        menuBarStyle = .minimal
        UserDefaults.standard.set(menuBarStyle.rawValue, forKey: menuBarStyleKey)
        updateMenuBarTitle(store.snapshot)
    }

    @objc private func resetPosition() {
        UserDefaults.standard.removeObject(forKey: posTopRightXKey)
        UserDefaults.standard.removeObject(forKey: posTopRightYKey)
        anchorTopRight = nil
        userHidPanel = false
        fitPanelToContent(preserveTopRight: false)
        positionTopRight()
        syncPanelVisibilityForFrontmostApp()
    }

    @objc private func syncPricingNow() {
        store.refreshRemotePricing(force: true)
    }

    @objc private func openPricingJson() {
        NSWorkspace.shared.open(DataReader.shared.ensurePricingFile())
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
