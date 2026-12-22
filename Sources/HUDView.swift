import SwiftUI

// MARK: - Unified Multi-Style HUD (Classic, Liquid Glass, Control Center Bento, Pro Studio)

private struct HUDPanelBackdropModifier: ViewModifier {
    let style: HUDStyle
    let isDark: Bool
    let isCollapsed: Bool
    let panelBg: Color
    let borderOuter: Color
    let topHighlight: Color

    func body(content: Content) -> some View {
        let radius: CGFloat = {
            switch style {
            case .classic: return isCollapsed ? 16 : 12
            case .liquidGlass: return isCollapsed ? 22 : 22
            case .controlCenter: return isCollapsed ? 20 : 20
            case .studioHUD: return isCollapsed ? 16 : 14
            }
        }()

        switch style {
        case .classic:
            content
                .background(panelBg)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(borderOuter, lineWidth: 0.5)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [topHighlight, .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.5
                        )
                )
        case .liquidGlass:
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                // AppKit's NSGlassEffectView provides the backing Liquid Glass layer inside the NSPanel.
                if isCollapsed {
                    content
                        .clipShape(Capsule())
                } else {
                    content
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                }
            } else {
                content
                    .background(.ultraThinMaterial)
                    .background(isDark ? Color.white.opacity(0.04) : Color.white.opacity(0.22))
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(isDark ? 0.28 : 0.72), Color.white.opacity(isDark ? 0.06 : 0.16)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                    )
            }
            #else
            content
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(topHighlight, lineWidth: 0.75)
                )
            #endif
        case .controlCenter:
            content
                .background(.regularMaterial)
                .background(isDark ? Color.black.opacity(0.18) : Color.white.opacity(0.28))
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(isDark ? 0.22 : 0.65), borderOuter],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.7
                        )
                )
        case .studioHUD:
            content
                .background(.ultraThinMaterial)
                .background(Color(red: 0.055, green: 0.060, blue: 0.072).opacity(0.84))
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.24), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.5
                        )
                )
        }
    }
}

struct HUDView: View {
    @ObservedObject var store: MeterStore
    @Environment(\.colorScheme) private var colorScheme

    private var hudStyle: HUDStyle { store.hudStyle }

    private var isDark: Bool {
        if hudStyle == .studioHUD { return true }
        switch store.themeMode {
        case .dark: return true
        case .light: return false
        case .auto: return store.systemIsDark || colorScheme == .dark
        }
    }

    private var panelWidth: CGFloat {
        switch hudStyle {
        case .classic: return 292
        case .liquidGlass: return 296
        case .controlCenter: return 304
        case .studioHUD: return 256
        }
    }

    private var innerCornerRadius: CGFloat {
        switch hudStyle {
        case .classic: return 7
        case .liquidGlass: return 14
        case .controlCenter: return 13
        case .studioHUD: return 8
        }
    }

    private var isClaudeActive: Bool {
        if let s = store.snapshot {
            return s.mode == .claudeDesktop || s.sourceLabel == "Claude" || s.sourceLabel == "Claude Code"
        }
        return store.frontmostMode == .claudeDesktop
    }

    private var isCodexActive: Bool {
        if let s = store.snapshot {
            return s.mode == .codexDesktop || s.sourceLabel == "Codex"
        }
        return store.frontmostMode == .codexDesktop
    }

    private var panelBg: Color {
        isDark ? Color(red: 0.075, green: 0.080, blue: 0.092) : Color(red: 0.985, green: 0.986, blue: 0.992)
    }

    private var surfaceBg: Color {
        switch hudStyle {
        case .classic:
            return isDark ? Color(red: 0.115, green: 0.122, blue: 0.140) : Color(red: 0.942, green: 0.946, blue: 0.958)
        case .liquidGlass:
            return isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.36)
        case .controlCenter:
            return isDark ? Color.white.opacity(0.095) : Color.white.opacity(0.62)
        case .studioHUD:
            return Color.white.opacity(0.075)
        }
    }

    private var footerBg: Color {
        switch hudStyle {
        case .classic:
            return isDark ? Color(red: 0.095, green: 0.100, blue: 0.116) : Color(red: 0.956, green: 0.960, blue: 0.970)
        case .liquidGlass:
            return isDark ? Color.white.opacity(0.035) : Color.white.opacity(0.16)
        case .controlCenter:
            return isDark ? Color.black.opacity(0.14) : Color.black.opacity(0.035)
        case .studioHUD:
            return Color.black.opacity(0.22)
        }
    }

    private var activeTabBg: Color {
        switch hudStyle {
        case .classic:
            return isDark ? Color(red: 0.180, green: 0.190, blue: 0.218) : Color.white
        case .liquidGlass, .controlCenter:
            return isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.88)
        case .studioHUD:
            return Color.white.opacity(0.16)
        }
    }

    private var borderOuter: Color {
        isDark ? Color.white.opacity(0.13) : Color.black.opacity(0.12)
    }

    private var topHighlight: Color {
        isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.90)
    }

    private var hairlineColor: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.075)
    }

    private var vndGreen: Color {
        isDark ? Color(red: 0.20, green: 0.85, blue: 0.58) : Color(red: 0.04, green: 0.56, blue: 0.36)
    }

    private var accentBlue: Color {
        Color(red: 0.23, green: 0.51, blue: 0.96)
    }

    private var claudeAccent: Color {
        isDark ? Color(red: 0.89, green: 0.52, blue: 0.36) : Color(red: 0.82, green: 0.42, blue: 0.26)
    }

    private var codexAccent: Color {
        isDark ? Color(red: 0.14, green: 0.78, blue: 0.58) : Color(red: 0.04, green: 0.56, blue: 0.40)
    }

    private var activeAccent: Color {
        isClaudeActive ? claudeAccent : (isCodexActive ? codexAccent : accentBlue)
    }

    var body: some View {
        Group {
            if store.isCollapsed {
                collapsedPill
            } else {
                expandedCard
            }
        }
        .modifier(HUDPanelBackdropModifier(
            style: hudStyle,
            isDark: isDark,
            isCollapsed: store.isCollapsed,
            panelBg: panelBg,
            borderOuter: borderOuter,
            topHighlight: topHighlight
        ))
        .preferredColorScheme(
            hudStyle == .studioHUD
                ? .dark
                : (store.themeMode == .auto ? (store.systemIsDark ? .dark : .light) : store.themeMode.swiftUIScheme)
        )
    }

    private func levelColor(_ pct: Double) -> Color {
        if pct >= 80 { return Color(red: 0.93, green: 0.29, blue: 0.29) }
        if pct >= 55 { return Color(red: 0.94, green: 0.60, blue: 0.14) }
        return Color(red: 0.12, green: 0.75, blue: 0.49)
    }

    private func quotaColor(_ remainingPct: Double) -> Color {
        if remainingPct <= 20 { return Color(red: 0.93, green: 0.29, blue: 0.29) }
        if remainingPct <= 45 { return Color(red: 0.94, green: 0.60, blue: 0.14) }
        return Color(red: 0.12, green: 0.75, blue: 0.49)
    }

    private func sourceShortBadge(_ label: String) -> String {
        let lower = label.lowercased()
        if lower.contains("claude") { return "CLAUDE" }
        if lower.contains("codex") { return "CODEX" }
        if lower.contains("cli") { return "CLI" }
        return "AGY"
    }

    private func modelAccentColor(_ id: String, index: Int) -> Color {
        let lower = id.lowercased()
        if lower.contains("neon") { return Color(red: 0.39, green: 0.40, blue: 0.95) }
        if lower.contains("hydrogen") { return Color(red: 0.22, green: 0.74, blue: 0.97) }
        if lower.contains("carbon") || lower.contains("argon") { return Color(red: 0.96, green: 0.62, blue: 0.04) }
        if lower.contains("opus") { return claudeAccent }
        if lower.contains("sonnet") { return Color(red: 0.55, green: 0.36, blue: 0.96) }
        if lower.contains("haiku") || lower.contains("flash") { return Color(red: 0.06, green: 0.73, blue: 0.51) }
        if lower.contains("astra") { return codexAccent }
        if lower.contains("sol") { return Color(red: 0.55, green: 0.36, blue: 0.96) }
        if lower.contains("gpt-5") { return accentBlue }
        if lower.contains("gpt") || lower.contains("codex") { return Color(red: 0.66, green: 0.33, blue: 0.97) }
        let palette: [Color] = [
            activeAccent,
            Color(red: 0.22, green: 0.74, blue: 0.97),
            Color(red: 0.06, green: 0.73, blue: 0.51),
            Color(red: 0.96, green: 0.62, blue: 0.04),
            Color(red: 0.55, green: 0.36, blue: 0.96),
        ]
        return palette[index % palette.count]
    }

    private var hairline: some View {
        Rectangle()
            .fill(hairlineColor)
            .frame(height: 0.5)
    }

    // MARK: Matte Mini Pill

    private func compactResetCountdown(_ raw: String) -> String {
        if let parenRange = raw.range(of: " (") {
            return String(raw[..<parenRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }

    private func activeUsageQuota(_ s: ContextSnapshot) -> QuotaBucket? {
        if (s.mode == .antigravity || s.sourceLabel == "AGY CLI"),
           case .loaded(let buckets, _) = store.quotaStatus,
           !buckets.isEmpty {
            let isClaudeModel = s.pricing.provider == "Anthropic"
            let matchGroup = isClaudeModel ? "Claude / GPT" : "Gemini"
            let groupBuckets = buckets.filter { $0.groupName == matchGroup }
            return groupBuckets.first(where: { $0.windowLabel == "5 giờ" }) ?? groupBuckets.first ?? buckets[0]
        }
        if !s.codexQuota.isEmpty {
            return s.codexQuota.first(where: { $0.windowLabel == "5 giờ" }) ?? s.codexQuota[0]
        }
        return nil
    }

    private func compactAgentLabel(_ s: ContextSnapshot) -> String {
        switch s.sourceLabel {
        case "Antigravity": return "AGY"
        default: return s.sourceLabel
        }
    }

    private func compactModelLabel(_ s: ContextSnapshot, agentLabel: String) -> String {
        let label = s.pricing.label
        if agentLabel.hasPrefix("Claude"), label.hasPrefix("Claude ") {
            return String(label.dropFirst("Claude ".count))
        }
        return label
    }

    private var collapsedPill: some View {
        let _ = store.clockMinute
        let activeQuota = store.snapshot.flatMap { activeUsageQuota($0) }
        let dotColor: Color = {
            if let q = activeQuota {
                return quotaColor(q.remainingPercent)
            }
            return activeAccent
        }()
        return HStack(spacing: 5) {
            ZStack {
                HStack(spacing: 4.5) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)

                    if let s = store.snapshot {
                        let agentLabel = compactAgentLabel(s)
                        let modelLabel = compactModelLabel(s, agentLabel: agentLabel)
                        Text(agentLabel)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(activeAccent)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
                            .background(activeAccent.opacity(isDark ? 0.16 : 0.11))
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        Text(modelLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        if let q = activeQuota {
                            Text("5h \(Int(q.remainingPercent.rounded()))%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(quotaColor(q.remainingPercent))
                            let countdown = Fmt.countdown(
                                to: q.resetDate,
                                fallback: compactResetCountdown(q.resetText),
                                includeClock: false
                            )
                            if !countdown.isEmpty {
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(countdown)
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("5h \(Fmt.usd(s.usage.last5h.usd))")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(activeAccent)
                            if let resetAt = s.usage.window5hResetAt {
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(Fmt.countdown(to: resetAt, includeClock: false))
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(Fmt.usd(s.totalUsd))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                    } else {
                        Text("AI Context Meter")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }
                WindowDragArea(isLocked: store.isPositionLocked, onDoubleClick: { store.toggleCollapse() })
            }

            Button(action: { store.toggleCollapse() }) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Mở rộng bảng Context")
        }
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .padding(.vertical, 5.5)
        .fixedSize()
    }

    // MARK: Expanded Linear / Raycast Pro HUD

    private var expandedCard: some View {
        let dotColor = levelColor(store.snapshot?.contextPercent ?? 0)
        return VStack(alignment: .leading, spacing: 0) {
            // Row 1: Clean Title Strip
            HStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    HStack(spacing: 6.5) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 6, height: 6)

                        Text(store.snapshot?.title ?? "AI Context Meter")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 4)
                    }
                    WindowDragArea(isLocked: store.isPositionLocked, onDoubleClick: { store.toggleCollapse() })
                }
                .frame(height: 19)

                HStack(spacing: 2) {
                    if store.snapshot?.isSimulating == true {
                        Button(action: { store.resetSimulation() }) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(activeAccent)
                                .frame(width: 17, height: 17)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hudTooltip(
                            title: "Thoát mô phỏng",
                            detail: "Quay lại tính giá theo model thực tế.",
                            alignTop: false,
                            activeTip: $store.activeTip
                        )
                    }

                    Button(action: { store.togglePositionLock() }) {
                        Image(systemName: store.isPositionLocked ? "pin.fill" : "pin")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(store.isPositionLocked ? activeAccent : .secondary)
                            .frame(width: 17, height: 17)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hudTooltip(
                        title: store.isPositionLocked ? "Đã ghim vị trí" : "Khóa vị trí",
                        detail: store.isPositionLocked ? "Bấm để mở khóa kéo thả." : "Cố định vị trí hộp nổi.",
                        alignTop: false,
                        activeTip: $store.activeTip
                    )

                    Button(action: {
                        store.activeTip = nil
                        store.toggleCollapse()
                    }) {
                        Image(systemName: "minus")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 17, height: 17)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hudTooltip(
                        title: "Thu gọn",
                        detail: "Thu thành thanh capsule 1 dòng.",
                        alignTop: false,
                        activeTip: $store.activeTip
                    )

                    Button(action: {
                        store.activeTip = nil
                        store.onHideRequested?()
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 17, height: 17)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hudTooltip(
                        title: "Ẩn lên Menu Bar",
                        detail: "Bấm icon trên Menu Bar để mở lại.",
                        alignTop: false,
                        activeTip: $store.activeTip
                    )
                }
            }
            .padding(.horizontal, 13)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if let s = store.snapshot {
                // Row 2: Adaptive Tab Bar (Underline for Classic/Studio, Pill Switcher for Glass/Bento)
                if hudStyle == .liquidGlass || hudStyle == .controlCenter {
                    HStack(spacing: 8) {
                        HStack(spacing: 2) {
                            ForEach(HUDTab.allCases, id: \.self) { tab in
                                Button(action: {
                                    store.activeTab = tab
                                    if tab == .usage && s.mode == .antigravity { store.refreshQuota() }
                                }) {
                                    Text(tab.rawValue)
                                        .font(.system(size: 10.5, weight: store.activeTab == tab ? .semibold : .medium))
                                        .foregroundStyle(store.activeTab == tab ? Color.primary : Color.secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 3.5)
                                        .background(store.activeTab == tab ? activeTabBg : Color.clear)
                                        .clipShape(Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2)
                        .background(surfaceBg)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(hairlineColor, lineWidth: 0.5))

                        Spacer()

                        Text(sourceShortBadge(s.sourceLabel))
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .tracking(0.5)
                            .foregroundStyle(isClaudeActive ? claudeAccent : (isCodexActive ? codexAccent : .secondary))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(surfaceBg)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(hairlineColor, lineWidth: 0.5))
                            .hudTooltip(
                                title: "Nguồn: \(s.sourceLabel)",
                                detail: "Tự bắt phiên theo app đang mở (Antigravity / Claude / Codex / Terminal / VS Code).",
                                alignTop: false,
                                activeTip: $store.activeTip
                            )
                    }
                    .padding(.horizontal, 13)
                    .padding(.bottom, 4)
                } else {
                    VStack(spacing: 0) {
                        HStack(alignment: .center, spacing: 14) {
                            ForEach(HUDTab.allCases, id: \.self) { tab in
                                Button(action: {
                                    store.activeTab = tab
                                    if tab == .usage && s.mode == .antigravity { store.refreshQuota() }
                                }) {
                                    VStack(spacing: 5) {
                                        Text(tab.rawValue)
                                            .font(.system(size: 11, weight: store.activeTab == tab ? .semibold : .medium))
                                            .foregroundStyle(store.activeTab == tab ? Color.primary : Color.secondary)
                                        Rectangle()
                                            .fill(store.activeTab == tab ? activeAccent : Color.clear)
                                            .frame(height: 1.5)
                                            .clipShape(Capsule())
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            Spacer()

                            Text(sourceShortBadge(s.sourceLabel))
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .tracking(0.5)
                                .foregroundStyle(isClaudeActive ? claudeAccent : (isCodexActive ? codexAccent : .secondary))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(surfaceBg)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .stroke(hairlineColor, lineWidth: 0.5)
                                )
                                .padding(.bottom, 4)
                                .hudTooltip(
                                    title: "Nguồn: \(s.sourceLabel)",
                                    detail: "Tự bắt phiên theo app đang mở (Antigravity / Claude / Codex / Terminal / VS Code).",
                                    alignTop: false,
                                    activeTip: $store.activeTip
                                )
                        }
                        .padding(.horizontal, 13)

                        hairline
                    }
                }

                VStack(alignment: .leading, spacing: 0) {
                    if store.activeTab == .usage {
                        usageTabContent(s)
                    } else {
                        contextTabContent(s)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.top, 10)
                .padding(.bottom, 10)

                pinnedFooter(s)
            } else {
                Text("Chưa có dữ liệu phiên chat từ app đang mở.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
            }
        }
        .overlay(
            AlwaysActiveHoverOverlay { hovering in
                if !hovering {
                    DispatchQueue.main.async {
                        store.activeTip = nil
                    }
                }
            }
        )
        .overlay(alignment: (store.activeTip?.alignTop == true) ? .top : .bottom) {
            if let tip = store.activeTip {
                tooltipBanner(tip)
                    .padding(.horizontal, 12)
                    .padding(tip.alignTop ? .top : .bottom, tip.alignTop ? 56 : 34)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: store.activeTip)
        .animation(.easeOut(duration: 0.15), value: store.snapshot?.conversationId)
        .frame(width: panelWidth)
        .onChange(of: store.activeTab) {
            store.activeTip = nil
            store.onResizeNeeded?()
        }
        .onChange(of: store.hudStyle) {
            store.activeTip = nil
            store.onResizeNeeded?()
        }
        .onChange(of: store.isCollapsed) { store.activeTip = nil }
        .onChange(of: store.showCompare) { store.onResizeNeeded?() }
        .onChange(of: store.showSessions) { store.onResizeNeeded?() }
        .onChange(of: store.showSettings) { store.onResizeNeeded?() }
    }

    private func tooltipBanner(_ tip: HoverTip) -> some View {
        HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 1)
                .fill(activeAccent)
                .frame(width: 2)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(tip.title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(tip.detail)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .frame(maxWidth: 215, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            Group {
                if hudStyle == .liquidGlass || hudStyle == .controlCenter {
                    RoundedRectangle(cornerRadius: hudStyle == .liquidGlass ? 10 : 8, style: .continuous)
                        .fill(.regularMaterial)
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isDark ? Color(red: 0.135, green: 0.143, blue: 0.168) : Color.white)
                }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: hudStyle == .liquidGlass ? 10 : 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: hudStyle == .liquidGlass ? 10 : 7, style: .continuous)
                .stroke(isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.12), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.32 : 0.12), radius: 6, x: 0, y: 2)
    }

    // MARK: Context Tab Content

    @ViewBuilder
    private func contextTabContent(_ s: ContextSnapshot) -> some View {
        VStack(alignment: .leading, spacing: hudStyle == .studioHUD ? 8 : 10) {
            // Style-Adaptive Hero Telemetry
            switch hudStyle {
            case .classic:
                classicHeroSection(s)
            case .liquidGlass:
                liquidGlassHeroSection(s)
            case .controlCenter:
                controlCenterBentoHero(s)
            case .studioHUD:
                studioHeroSection(s)
            }

            if !s.sessionByModel.isEmpty {
                hairline
                modelBreakdownSection(s)
            }

            telemetryStrip(s)

            hairline

            // Clean Disclosures
            VStack(alignment: .leading, spacing: 6) {
                disclosureRow(
                    title: "So sánh model",
                    badge: store.previewModelId != nil ? "Mô phỏng" : "\(s.comparisons.count)",
                    isOpen: $store.showCompare
                )
                .hudTooltip(
                    title: "So sánh chi phí giữa các model",
                    detail: "Ước tính nếu chạy phiên này bằng model khác. Bấm để mô phỏng thử.",
                    alignTop: true,
                    activeTip: $store.activeTip
                )

                if store.showCompare {
                    VStack(spacing: 2.5) {
                        ForEach(s.comparisons) { c in
                            Button(action: { store.toggleCompareModel(c.id) }) {
                                HStack(spacing: 6) {
                                    Text(c.label)
                                        .font(.system(size: 11, weight: c.isSelected ? .semibold : .regular))
                                        .foregroundStyle(c.isSelected ? activeAccent : Color.primary)
                                        .lineLimit(1)
                                    if c.isAuto {
                                        Text("auto")
                                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(activeAccent)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(activeAccent.opacity(0.14))
                                            .clipShape(RoundedRectangle(cornerRadius: 3.5))
                                    }
                                    Spacer()
                                    Text(Fmt.usd(c.totalUsd))
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    Text(Fmt.vnd(c.totalVnd, compact: true))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 48, alignment: .trailing)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3.5)
                                .background(c.isSelected ? activeAccent.opacity(0.14) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                disclosureRow(
                    title: store.pinnedConversationId == nil ? "Phiên: Tự động" : "Phiên: Đang ghim",
                    badge: "\(s.recent.count)",
                    isOpen: $store.showSessions
                )
                .hudTooltip(
                    title: "Chọn phiên đang theo dõi",
                    detail: "Tự động theo tab đang xem hoặc ghim cứng vào 1 phiên cụ thể.",
                    alignTop: true,
                    activeTip: $store.activeTip
                )

                if store.showSessions {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Button(action: {
                            store.selectSession(nil)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("Tự động theo phiên đang xem")
                                    .font(.system(size: 10.5, weight: store.pinnedConversationId == nil ? .semibold : .regular))
                                Spacer()
                            }
                            .foregroundStyle(store.pinnedConversationId == nil ? activeAccent : .primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        ForEach(s.recent.prefix(6)) { conv in
                            Button(action: {
                                store.selectSession(conv.id)
                            }) {
                                HStack(spacing: 6) {
                                    Text(conv.title)
                                        .font(.system(size: 10.5, weight: conv.id == s.conversationId ? .semibold : .regular))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                    Text(Fmt.tokens(conv.currentContextTokens))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(conv.id == s.conversationId ? surfaceBg : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 4.5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                disclosureRow(
                    title: "Tỷ giá & Cài đặt",
                    badge: store.settings.autoVndRate ? "Auto · \(Int(s.usdToVnd))₫" : "\(Int(s.usdToVnd))₫",
                    isOpen: $store.showSettings
                )
                .hudTooltip(
                    title: "Tỷ giá & Giao diện",
                    detail: "Chỉnh Sáng/Tối/Tự động, làm mới tỷ giá live hoặc nhập tay.",
                    alignTop: true,
                    activeTip: $store.activeTip
                )

                if store.showSettings {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Text("Giao diện")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 2) {
                                ForEach(ThemeMode.allCases, id: \.self) { mode in
                                    Button(action: { store.setThemeMode(mode) }) {
                                        Text(mode.label)
                                            .font(.system(size: 10, weight: store.themeMode == mode ? .semibold : .regular))
                                            .foregroundStyle(store.themeMode == mode ? Color.primary : Color.secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(store.themeMode == mode ? activeTabBg : Color.clear)
                                            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(2)
                            .background(surfaceBg)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }

                        HStack(spacing: 6) {
                            Text("Kiểu")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 2) {
                                ForEach(HUDStyle.allCases, id: \.self) { style in
                                    Button(action: { store.setHUDStyle(style) }) {
                                        Text(style.label)
                                            .font(.system(size: 9.5, weight: store.hudStyle == style ? .semibold : .regular))
                                            .foregroundStyle(store.hudStyle == style ? Color.primary : Color.secondary)
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 3)
                                            .background(store.hudStyle == style ? activeTabBg : Color.clear)
                                            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(2)
                            .background(surfaceBg)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .hudTooltip(
                            title: "Kiểu giao diện HUD",
                            detail: "Classic (Matte) · Glass (Apple Liquid Glass) · Bento (Control Center & Ring) · Studio (Tối gọn).",
                            alignTop: true,
                            activeTip: $store.activeTip
                        )

                        HStack(spacing: 6) {
                            Text("Giới hạn")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 5) {
                                Text("tự nhận · \(s.windowSource)")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                Text(Fmt.tokens(s.contextWindow))
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.primary)
                            }
                        }
                        .hudTooltip(
                            title: "Giới hạn context tự nhận",
                            detail: "Claude: autoCompactWindow trong ~/.claude/settings.json, hậu tố [1m] của model, hoặc mặc định model; tự nâng mức nếu context hiện tại đã vượt. Codex: lấy từ log phiên.",
                            alignTop: true,
                            activeTip: $store.activeTip
                        )

                        HStack(spacing: 5) {
                            Text("Tỷ giá")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(store.settings.autoVndRate ? "Auto" : "Thủ công")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(store.settings.autoVndRate ? vndGreen : .secondary)
                            Spacer()
                            Button(action: { store.refreshExchangeRate(force: true) }) {
                                HStack(spacing: 3) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(store.isFetchingRate ? "..." : "Auto")
                                        .font(.system(size: 10, weight: .medium))
                                }
                                .foregroundStyle(store.settings.autoVndRate ? activeAccent : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(surfaceBg)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("Lấy tỷ giá USD→VND mới nhất")
                        }

                        HStack(spacing: 6) {
                            Text("1 USD =")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("26200", text: $store.vndInputText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(width: 78)
                                .onSubmit { store.saveVndRate() }
                            Text("₫")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(store.savedToast ? "Đã lưu" : "Lưu") {
                                store.saveVndRate()
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .controlSize(.small)
                        }

                        HStack(spacing: 6) {
                            Text("Bảng giá")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            if !store.pricingSyncStatus.isEmpty {
                                Text(store.pricingSyncStatus)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary.opacity(0.8))
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(action: { store.refreshRemotePricing(force: true) }) {
                                HStack(spacing: 3) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(store.isSyncingPricing ? "..." : "Auto")
                                        .font(.system(size: 10, weight: .medium))
                                }
                                .foregroundStyle(store.settings.autoPricingSync ? activeAccent : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(surfaceBg)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("Đồng bộ bảng giá model mới nhất từ OpenRouter / LiteLLM")
                            Button {
                                NSWorkspace.shared.open(DataReader.shared.ensurePricingFile())
                            } label: {
                                Label("pricing.json", systemImage: "doc.text")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 2)
                    .onAppear {
                        store.onRequestKeyFocus?()
                    }
                }
            }
        }
    }

    // MARK: Orchestrator / Multi-Model Breakdown

    @ViewBuilder
    private func modelBreakdownSection(_ s: ContextSnapshot) -> some View {
        let rows = Array(s.sessionByModel.prefix(5))
        let isMultiModel = s.sessionByModel.count > 1

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                if isMultiModel {
                    Image(systemName: "cpu")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(activeAccent)
                    Text("\(s.mode == .antigravity ? "ORCHESTRATOR" : "MULTI-MODEL") · \(s.sessionByModel.count) MODELS")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                } else {
                    Text("MODEL TRONG PHIÊN")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(s.calls) calls")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .hudTooltip(
                title: isMultiModel ? "Phân bổ \(s.sessionByModel.count) models" : "Model trong phiên",
                detail: isMultiModel
                    ? "\(s.calls) calls phân bổ qua \(s.sessionByModel.count) dòng model."
                    : "Tổng \(s.calls) lượt gọi trong phiên.",
                alignTop: false,
                activeTip: $store.activeTip
            )

            if isMultiModel {
                GeometryReader { geo in
                    let totalW = geo.size.width
                    let spacingTotal = CGFloat(max(0, rows.count - 1)) * 1.5
                    let usableW = max(1, totalW - spacingTotal)
                    HStack(spacing: 1.5) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            let frac = max(0.03, row.sharePercent / 100.0)
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(modelAccentColor(row.id, index: idx))
                                .frame(width: max(3, usableW * CGFloat(frac)), height: 4)
                        }
                    }
                }
                .frame(height: 4)
            }

            VStack(spacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(modelAccentColor(row.id, index: idx))
                            .frame(width: 6, height: 6)

                        Text(row.label)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text("\(row.calls)×")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.tertiary)

                        Spacer(minLength: 4)

                        if isMultiModel {
                            Text("\(Int(row.sharePercent.rounded()))%")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        Text(Fmt.usd(row.usd))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()

                        Text(Fmt.vnd(row.usd * s.usdToVnd, compact: true))
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(idx == 0 ? vndGreen : .secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                    .hudTooltip(
                        title: isMultiModel ? "\(row.label) (\(Int(row.sharePercent.rounded()))%)" : row.label,
                        detail: "\(row.calls) calls · \(Fmt.tokens(row.tokens)) tok · \(Fmt.usd(row.usd)) (\(Fmt.vnd(row.usd * s.usdToVnd, compact: true))).",
                        alignTop: false,
                        activeTip: $store.activeTip
                    )
                }
            }
        }
    }

    // MARK: Style-Specific Hero Sections

    private func classicHeroSection(_ s: ContextSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CONTEXT")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.tertiary)
                    Text("\(String(format: s.contextPercent < 10 ? "%.1f" : "%.0f", s.contextPercent))%")
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(levelColor(s.contextPercent))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("\(Fmt.tokens(s.currentContextTokens)) / \(Fmt.tokens(s.contextWindow))")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .hudTooltip(
                    title: "Ngữ cảnh (Context)",
                    detail: "\(Fmt.tokens(s.currentContextTokens)) / \(Fmt.tokens(s.contextWindow)) · Compact khi gần 80–100%.",
                    alignTop: false,
                    activeTip: $store.activeTip
                )

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(s.isSimulating ? "SIMULATED" : "SESSION COST")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(s.isSimulating ? activeAccent : Color.secondary.opacity(0.65))
                    Text(Fmt.usd(s.totalUsd))
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(Fmt.vnd(s.totalUsd * s.usdToVnd))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(vndGreen)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .hudTooltip(
                    title: s.isSimulating ? "Chi phí giả lập" : "Chi phí phiên (API)",
                    detail: s.cacheWriteUsd > 0
                        ? "In \(Fmt.usd(s.inputUsd)) · CW \(Fmt.usd(s.cacheWriteUsd)) · CR \(Fmt.usd(s.cacheUsd)) · Out \(Fmt.usd(s.outputUsd))."
                        : "In \(Fmt.usd(s.inputUsd)) · Cache \(Fmt.usd(s.cacheUsd)) · Out \(Fmt.usd(s.outputUsd)).",
                    alignTop: false,
                    activeTip: $store.activeTip
                )
            }

            precisionTickBar(s)
                .hudTooltip(
                    title: "Phân bổ lượt gần nhất",
                    detail: s.lastCacheWriteTokens > 0
                        ? "Xanh: Input (\(Fmt.tokens(s.lastInputTokens))) · Cam: CW (\(Fmt.tokens(s.lastCacheWriteTokens))) · Lá: CR (\(Fmt.tokens(s.lastCacheTokens))) · Tím: Out (\(Fmt.tokens(s.lastOutputTokens)))."
                        : "Xanh dương: Input (\(Fmt.tokens(s.lastInputTokens))) · Lá: Cache (\(Fmt.tokens(s.lastCacheTokens))) · Tím: Out (\(Fmt.tokens(s.lastOutputTokens))).",
                    alignTop: false,
                    activeTip: $store.activeTip
                )

            HStack(spacing: 4) {
                Text("Next ~\(Fmt.usd(s.oneTurnCachedUsd))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .hudTooltip(
                        title: "Ước tính lượt kế tiếp",
                        detail: "Có Cache: ~\(Fmt.usd(s.oneTurnCachedUsd)) · Không Cache: ~\(Fmt.usd(s.oneTurnUncachedUsd)).",
                        alignTop: false,
                        activeTip: $store.activeTip
                    )
                Spacer(minLength: 4)
                Text("Output \(Fmt.tokens(s.totalOutputTokens))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .hudTooltip(
                        title: "Tổng Output phiên",
                        detail: "\(Fmt.tokens(s.totalOutputTokens)) tokens · \(Fmt.usd(s.outputUsd)) (\(Fmt.vnd(s.outputUsd * s.usdToVnd, compact: true))).",
                        alignTop: false,
                        activeTip: $store.activeTip
                    )
            }
        }
    }

    private func liquidGlassHeroSection(_ s: ContextSnapshot) -> some View {
        let frac = min(1.0, max(0.0, s.contextPercent / 100.0))
        let col = levelColor(s.contextPercent)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CONTEXT")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Text("\(String(format: s.contextPercent < 10 ? "%.1f" : "%.0f", s.contextPercent))%")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(col)
                        .lineLimit(1)
                    Text("\(Fmt.tokens(s.currentContextTokens)) / \(Fmt.tokens(s.contextWindow))")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .hudTooltip(
                    title: "Ngữ cảnh (Context)",
                    detail: "\(Fmt.tokens(s.currentContextTokens)) / \(Fmt.tokens(s.contextWindow)) · Compact khi gần 80–100%.",
                    alignTop: false,
                    activeTip: $store.activeTip
                )

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(s.isSimulating ? "SIMULATED" : "SESSION COST")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(s.isSimulating ? activeAccent : .secondary)
                    Text(Fmt.usd(s.totalUsd))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text(Fmt.vnd(s.totalUsd * s.usdToVnd))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(vndGreen)
                        .lineLimit(1)
                }
                .hudTooltip(
                    title: s.isSimulating ? "Chi phí giả lập" : "Chi phí phiên (API)",
                    detail: s.cacheWriteUsd > 0
                        ? "In \(Fmt.usd(s.inputUsd)) · CW \(Fmt.usd(s.cacheWriteUsd)) · CR \(Fmt.usd(s.cacheUsd)) · Out \(Fmt.usd(s.outputUsd))."
                        : "In \(Fmt.usd(s.inputUsd)) · Cache \(Fmt.usd(s.cacheUsd)) · Out \(Fmt.usd(s.outputUsd)).",
                    alignTop: false,
                    activeTip: $store.activeTip
                )
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(isDark ? 0.14 : 0.10))
                    Capsule()
                        .fill(LinearGradient(colors: [col, activeAccent], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, geo.size.width * CGFloat(frac)))
                }
            }
            .frame(height: 7)

            HStack {
                Text("Next ~\(Fmt.usd(s.oneTurnCachedUsd))")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Out \(Fmt.tokens(s.totalOutputTokens))")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(surfaceBg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(isDark ? 0.16 : 0.55), lineWidth: 0.6)
        )
    }

    private func controlCenterBentoHero(_ s: ContextSnapshot) -> some View {
        let frac = min(1.0, max(0.0, s.contextPercent / 100.0))
        let col = levelColor(s.contextPercent)
        return HStack(spacing: 8) {
            // Left Bento Tile: Apple Battery/Activity Ring Gauge
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(isDark ? 0.13 : 0.10), lineWidth: 7)
                    Circle()
                        .trim(from: 0, to: CGFloat(max(frac > 0 ? 0.02 : 0.0, frac)))
                        .stroke(
                            col,
                            style: StrokeStyle(lineWidth: 7, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text("\(String(format: s.contextPercent < 10 ? "%.1f" : "%.0f", s.contextPercent))%")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(col)
                        Text("CTX")
                            .font(.system(size: 7.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 66, height: 66)

                Text("\(Fmt.tokens(s.currentContextTokens))/\(Fmt.tokens(s.contextWindow))")
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .padding(.horizontal, 6)
            .background(surfaceBg)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(hairlineColor, lineWidth: 0.5))
            .hudTooltip(
                title: "Vòng đo Context",
                detail: "\(Fmt.tokens(s.currentContextTokens)) / \(Fmt.tokens(s.contextWindow)) · Compact khi gần 80–100%.",
                alignTop: false,
                activeTip: $store.activeTip
            )

            // Right Bento Tile: Cost & Next Turn
            VStack(alignment: .leading, spacing: 4) {
                Text(s.isSimulating ? "SIMULATED" : "SESSION COST")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(s.isSimulating ? activeAccent : Color.secondary.opacity(0.65))
                Text(Fmt.usd(s.totalUsd))
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(Fmt.vnd(s.totalUsd * s.usdToVnd))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(vndGreen)
                    .lineLimit(1)
                Spacer(minLength: 2)
                HStack(spacing: 4) {
                    Text("Next ~\(Fmt.usd(s.oneTurnCachedUsd))")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(isDark ? 0.08 : 0.055))
                        .clipShape(Capsule())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(10)
            .background(surfaceBg)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(hairlineColor, lineWidth: 0.5))
            .hudTooltip(
                title: "Chi phí phiên (API)",
                detail: s.cacheWriteUsd > 0
                    ? "In \(Fmt.usd(s.inputUsd)) · CW \(Fmt.usd(s.cacheWriteUsd)) · CR \(Fmt.usd(s.cacheUsd)) · Out \(Fmt.usd(s.outputUsd))."
                    : "In \(Fmt.usd(s.inputUsd)) · Cache \(Fmt.usd(s.cacheUsd)) · Out \(Fmt.usd(s.outputUsd)).",
                alignTop: false,
                activeTip: $store.activeTip
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func studioHeroSection(_ s: ContextSnapshot) -> some View {
        let frac = min(1.0, max(0.0, s.contextPercent / 100.0))
        let col = levelColor(s.contextPercent)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(String(format: s.contextPercent < 10 ? "%.1f" : "%.0f", s.contextPercent))%")
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(col)
                Text("\(Fmt.tokens(s.currentContextTokens))/\(Fmt.tokens(s.contextWindow))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Fmt.usd(s.totalUsd))
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .monospacedDigit()
            }

            // Precision Studio Ruler Meter
            VStack(spacing: 2) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Color.white.opacity(0.11))
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(col)
                            .frame(width: max(2, geo.size.width * CGFloat(frac)))
                    }
                }
                .frame(height: 4)

                HStack {
                    ForEach(["0", "25", "50", "75", "100%"], id: \.self) { mark in
                        Text(mark)
                            .font(.system(size: 7, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        if mark != "100%" { Spacer() }
                    }
                }
            }

            HStack {
                Text(Fmt.vnd(s.totalUsd * s.usdToVnd))
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(vndGreen)
                Spacer()
                Text("Next ~\(Fmt.usd(s.oneTurnCachedUsd))")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .hudTooltip(
            title: "Pro Studio Meter",
            detail: "In \(Fmt.usd(s.inputUsd)) · Cache \(Fmt.usd(s.cacheUsd)) · Out \(Fmt.usd(s.outputUsd)) (\(Fmt.tokens(s.totalOutputTokens)) tok).",
            alignTop: false,
            activeTip: $store.activeTip
        )
    }

    // MARK: Precision 28-Tick Context Bar

    private func precisionTickBar(_ s: ContextSnapshot) -> some View {
        let totalTicks = 28
        let win = Double(max(1, s.contextWindow))
        let pct = min(1.0, Double(s.currentContextTokens) / win)
        let activeTicks = s.currentContextTokens > 0 ? max(1, Int((pct * Double(totalTicks)).rounded())) : 0

        let lastTotal = max(1, s.lastInputTokens + s.lastCacheWriteTokens + s.lastCacheTokens + s.lastOutputTokens)
        var inTicks = Int((Double(activeTicks) * Double(s.lastInputTokens) / Double(lastTotal)).rounded())
        var cwTicks = Int((Double(activeTicks) * Double(s.lastCacheWriteTokens) / Double(lastTotal)).rounded())
        var crTicks = Int((Double(activeTicks) * Double(s.lastCacheTokens) / Double(lastTotal)).rounded())
        var outTicks = max(0, activeTicks - inTicks - cwTicks - crTicks)

        if activeTicks > 0 && inTicks + cwTicks + crTicks + outTicks > activeTicks {
            var excess = inTicks + cwTicks + crTicks + outTicks - activeTicks
            while excess > 0 {
                if crTicks > 0 { crTicks -= 1 }
                else if cwTicks > 0 { cwTicks -= 1 }
                else if inTicks > 0 { inTicks -= 1 }
                else if outTicks > 0 { outTicks -= 1 }
                excess -= 1
            }
        }
        if activeTicks > 0 && s.lastOutputTokens > 0 && outTicks == 0 && crTicks > 1 {
            outTicks = 1
            crTicks -= 1
        }
        let neutralTick = Color.primary.opacity(isDark ? 0.10 : 0.085)

        return HStack(spacing: 2) {
            ForEach(0..<totalTicks, id: \.self) { idx in
                let fill: Color = {
                    if idx < inTicks { return Color(red: 0.23, green: 0.51, blue: 0.96) }
                    if idx < inTicks + cwTicks { return Color(red: 0.94, green: 0.55, blue: 0.18) }
                    if idx < inTicks + cwTicks + crTicks { return Color(red: 0.06, green: 0.73, blue: 0.51) }
                    if idx < activeTicks { return Color(red: 0.55, green: 0.36, blue: 0.96) }
                    return neutralTick
                }()
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(fill)
                    .frame(maxWidth: .infinity)
                    .frame(height: 6)
            }
        }
    }

    // MARK: Actionable 3-Column Telemetry Strip

    @ViewBuilder
    private func telemetryStrip(_ s: ContextSnapshot) -> some View {
        let promptTotal = max(1, s.totalInputTokens + s.totalCacheWriteTokens + s.totalCacheTokens)
        let cacheHitPct = (Double(s.totalCacheTokens) / Double(promptTotal)) * 100.0
        let cacheColor: Color = cacheHitPct >= 70
            ? vndGreen
            : (cacheHitPct >= 40 ? Color(red: 0.94, green: 0.60, blue: 0.14) : .secondary)
        let freeTok = max(0, s.contextWindow - s.currentContextTokens)
        let freePct = max(0, 100.0 - s.contextPercent)

        if hudStyle == .controlCenter || hudStyle == .liquidGlass {
            let tileCorner: CGFloat = hudStyle == .liquidGlass ? 11 : 10
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CACHE HIT")
                        .font(.system(size: 7.5, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Text("\(Int(cacheHitPct.rounded()))%")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(cacheColor)
                        .lineLimit(1)
                    Text(s.cacheSavingsUsd > 0.001 ? "-\(Fmt.usd(s.cacheSavingsUsd))" : Fmt.tokens(s.totalCacheTokens))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6.5)
                .background(surfaceBg)
                .clipShape(RoundedRectangle(cornerRadius: tileCorner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: tileCorner, style: .continuous).stroke(hairlineColor, lineWidth: 0.5))
                .hudTooltip(
                    title: "Tỷ lệ Prompt Cache",
                    detail: "\(Int(cacheHitPct.rounded()))% đọc từ cache · Tiết kiệm \(Fmt.usd(s.cacheSavingsUsd)).",
                    alignTop: true,
                    activeTip: $store.activeTip
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text("TRỐNG")
                        .font(.system(size: 7.5, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Text(Fmt.tokens(freeTok))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text(String(format: "%.0f%% còn", freePct))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6.5)
                .background(surfaceBg)
                .clipShape(RoundedRectangle(cornerRadius: tileCorner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: tileCorner, style: .continuous).stroke(hairlineColor, lineWidth: 0.5))
                .hudTooltip(
                    title: "Context còn trống",
                    detail: "Còn \(Fmt.tokens(freeTok)) tokens (\(String(format: "%.1f", freePct))%) trước giới hạn.",
                    alignTop: true,
                    activeTip: $store.activeTip
                )

                Button(action: {
                    store.activeTab = .usage
                    if s.mode == .antigravity { store.refreshQuota() }
                }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("HÔM NAY")
                            .font(.system(size: 7.5, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                        Text(Fmt.usd(s.usage.today.usd))
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(Fmt.vnd(s.usage.today.usd * s.usdToVnd, compact: true))
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(vndGreen)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6.5)
                    .background(surfaceBg)
                    .clipShape(RoundedRectangle(cornerRadius: tileCorner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: tileCorner, style: .continuous).stroke(hairlineColor, lineWidth: 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hudTooltip(
                    title: "Chi tiêu hôm nay",
                    detail: "\(s.usage.today.calls) calls · \(Fmt.tokens(s.usage.today.tokens)) tok · Bấm mở Usage.",
                    alignTop: true,
                    activeTip: $store.activeTip
                )
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("CACHE HIT")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Text("\(Int(cacheHitPct.rounded()))%")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(cacheColor)
                    .lineLimit(1)
                Text(s.cacheSavingsUsd > 0.001 ? "-\(Fmt.usd(s.cacheSavingsUsd))" : Fmt.tokens(s.totalCacheTokens))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .hudTooltip(
                title: "Tỷ lệ Prompt Cache",
                detail: "\(Int(cacheHitPct.rounded()))% đọc từ cache · Tiết kiệm \(Fmt.usd(s.cacheSavingsUsd)).",
                alignTop: true,
                activeTip: $store.activeTip
            )

            Rectangle()
                .fill(hairlineColor)
                .frame(width: 0.5)

            VStack(alignment: .leading, spacing: 2) {
                Text("TRỐNG")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Text(Fmt.tokens(freeTok))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .lineLimit(1)
                Text(String(format: "%.0f%% còn", freePct))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .hudTooltip(
                title: "Context còn trống",
                detail: "Còn \(Fmt.tokens(freeTok)) tokens (\(String(format: "%.1f", freePct))%) trước giới hạn.",
                alignTop: true,
                activeTip: $store.activeTip
            )

            Rectangle()
                .fill(hairlineColor)
                .frame(width: 0.5)

            Button(action: {
                store.activeTab = .usage
                if s.mode == .antigravity { store.refreshQuota() }
            }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("HÔM NAY")
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Text(Fmt.usd(s.usage.today.usd))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(Fmt.vnd(s.usage.today.usd * s.usdToVnd, compact: true))
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(vndGreen)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hudTooltip(
                title: "Chi tiêu hôm nay",
                detail: "\(s.usage.today.calls) calls · \(Fmt.tokens(s.usage.today.tokens)) tok · Bấm mở Usage.",
                alignTop: true,
                activeTip: $store.activeTip
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(surfaceBg)
        .clipShape(RoundedRectangle(cornerRadius: innerCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: innerCornerRadius, style: .continuous)
                .stroke(hairlineColor, lineWidth: 0.5)
        )
        }
    }

    // MARK: Pinned Footer (Always Visible)

    @ViewBuilder
    private func pinnedFooter(_ s: ContextSnapshot) -> some View {
        VStack(spacing: 0) {
            hairline
            HStack(spacing: 6) {
                Button(action: {
                    store.activeTab = .usage
                    if s.mode == .antigravity { store.refreshQuota() }
                }) {
                    let _ = store.clockMinute
                    HStack(spacing: 5) {
                        if s.mode == .antigravity, case .loaded(let buckets, _) = store.quotaStatus, !buckets.isEmpty {
                            let isClaudeModel = s.pricing.provider == "Anthropic"
                            let matchGroup = isClaudeModel ? "Claude / GPT" : "Gemini"
                            let groupBuckets = buckets.filter { $0.groupName == matchGroup }
                            let target = groupBuckets.first(where: { $0.windowLabel == "5 giờ" }) ?? groupBuckets.first ?? buckets[0]
                            let resetStr = Fmt.countdown(to: target.resetDate, fallback: target.resetText, includeClock: true)
                            Circle()
                                .fill(quotaColor(target.remainingPercent))
                                .frame(width: 6, height: 6)
                            Text("5h \(Int(target.remainingPercent.rounded()))%")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(quotaColor(target.remainingPercent))
                            if !resetStr.isEmpty {
                                Text("· \(resetStr)")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        } else if !s.codexQuota.isEmpty {
                            let target = s.codexQuota.first(where: { $0.windowLabel == "5 giờ" }) ?? s.codexQuota[0]
                            let resetStr = Fmt.countdown(to: target.resetDate, fallback: target.resetText, includeClock: true)
                            Circle()
                                .fill(quotaColor(target.remainingPercent))
                                .frame(width: 6, height: 6)
                            Text("5h \(Int(target.remainingPercent.rounded()))%")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(quotaColor(target.remainingPercent))
                            if !resetStr.isEmpty {
                                Text("· \(resetStr)")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        } else {
                            Circle()
                                .fill(activeAccent)
                                .frame(width: 5.5, height: 5.5)
                            Text("5h \(Fmt.usd(s.usage.last5h.usd))")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let resetAt = s.usage.window5hResetAt {
                                Text("· \(Fmt.countdown(to: resetAt, includeClock: true))")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            } else {
                                Text("· Hôm nay \(Fmt.usd(s.usage.today.usd))")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hudTooltip(
                    title: (s.mode == .antigravity || !s.codexQuota.isEmpty) ? "Hạn mức Quota" : "Chu kỳ 5 giờ gần đây",
                    detail: {
                        if s.mode == .antigravity, case .loaded(let buckets, _) = store.quotaStatus, !buckets.isEmpty {
                            let isClaudeModel = s.pricing.provider == "Anthropic"
                            let matchGroup = isClaudeModel ? "Claude / GPT" : "Gemini"
                            let groupBuckets = buckets.filter { $0.groupName == matchGroup }
                            let target = groupBuckets.first(where: { $0.windowLabel == "5 giờ" }) ?? groupBuckets.first ?? buckets[0]
                            return "\(target.groupName) (\(target.windowLabel)) còn \(Int(target.remainingPercent.rounded()))% · Bấm mở Usage."
                        }
                        if !s.codexQuota.isEmpty {
                            let target = s.codexQuota.first(where: { $0.windowLabel == "5 giờ" }) ?? s.codexQuota[0]
                            return "\(target.groupName) (\(target.windowLabel)) còn \(Int(target.remainingPercent.rounded()))% · Bấm mở Usage."
                        }
                        if let resetAt = s.usage.window5hResetAt {
                            return "5h qua: \(Fmt.usd(s.usage.last5h.usd)) · Reset 5h: \(Fmt.countdown(to: resetAt, includeClock: true)) · Hôm nay: \(Fmt.usd(s.usage.today.usd))."
                        }
                        return "5h qua: \(Fmt.usd(s.usage.last5h.usd)) · Hôm nay: \(Fmt.usd(s.usage.today.usd)). Bấm mở tab Usage."
                    }(),
                    alignTop: true,
                    activeTip: $store.activeTip
                )

                Spacer(minLength: 4)

                HStack(spacing: 3.5) {
                    if store.settings.autoVndRate {
                        Circle()
                            .fill(vndGreen)
                            .frame(width: 5, height: 5)
                    }
                    Text("$1 = \(Int(s.usdToVnd))₫")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .hudTooltip(
                    title: "Tỷ giá USD → VND",
                    detail: "1 USD = \(Fmt.vnd(s.usdToVnd)) (\(store.settings.autoVndRate ? "Tự động" : "Thủ công")).",
                    alignTop: true,
                    activeTip: $store.activeTip
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(footerBg)
        }
    }

    // MARK: Usage Tab

    @ViewBuilder
    private func usageTabContent(_ s: ContextSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if s.mode == .antigravity {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("QUOTA TÀI KHOẢN")
                            .font(.system(size: 8.5, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(action: { store.refreshQuota() }) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Đồng bộ lại Quota")
                    }

                    switch store.quotaStatus {
                    case .idle, .loading:
                        Text("Đang kiểm tra Quota...")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)

                    case .loaded(let buckets, _):
                        VStack(spacing: 7) {
                            ForEach(buckets) { b in
                                VStack(alignment: .leading, spacing: 3.5) {
                                    HStack {
                                        Text("\(b.groupName) · \(b.windowLabel)")
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(Int(b.remainingPercent.rounded()))% còn")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(quotaColor(b.remainingPercent))
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(Color.primary.opacity(0.09))
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(quotaColor(b.remainingPercent))
                                                .frame(width: max(3, geo.size.width * CGFloat(b.remainingPercent / 100.0)))
                                        }
                                    }
                                    .frame(height: 4)
                                    let _ = store.clockMinute
                                    let resetStr = Fmt.countdown(to: b.resetDate, fallback: b.resetText, includeClock: true)
                                    if !resetStr.isEmpty {
                                        HStack(spacing: 3) {
                                            Image(systemName: "clock")
                                                .font(.system(size: 8.5))
                                            Text("Reset: \(resetStr)")
                                                .font(.system(size: 9.5, design: .monospaced))
                                        }
                                        .foregroundStyle(.tertiary)
                                    }
                                }
                                .hudTooltip(
                                    title: "Quota \(b.groupName) · \(b.windowLabel)",
                                    detail: "Còn lại \(Int(b.remainingPercent.rounded()))% · Reset: \(Fmt.countdown(to: b.resetDate, fallback: b.resetText, includeClock: true)).",
                                    alignTop: false,
                                    activeTip: $store.activeTip
                                )
                            }
                        }

                    case .cliNotInstalled:
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Để kéo % Quota 5h & Tuần tự động, cài thêm CLI chính thức `agy`:")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Text("brew install --cask antigravity-cli")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button(store.copiedAgyCmd ? "Đã copy" : "Copy") {
                                    store.copyAgyInstallCommand()
                                }
                                .font(.system(size: 10, weight: .semibold))
                                .controlSize(.mini)
                            }
                        }

                    case .error(let msg):
                        Text(msg)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }

                hairline
            } else if !s.codexQuota.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("QUOTA TÀI KHOẢN (CODEX)")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)

                    VStack(spacing: 7) {
                        ForEach(s.codexQuota) { b in
                            VStack(alignment: .leading, spacing: 3.5) {
                                HStack {
                                    Text("\(b.groupName) · \(b.windowLabel)")
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(Int(b.remainingPercent.rounded()))% còn")
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(quotaColor(b.remainingPercent))
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(Color.primary.opacity(0.09))
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(quotaColor(b.remainingPercent))
                                            .frame(width: max(3, geo.size.width * CGFloat(b.remainingPercent / 100.0)))
                                    }
                                }
                                .frame(height: 4)
                                let _ = store.clockMinute
                                let resetStr = Fmt.countdown(to: b.resetDate, fallback: b.resetText, includeClock: true)
                                if !resetStr.isEmpty {
                                    HStack(spacing: 3) {
                                        Image(systemName: "clock")
                                            .font(.system(size: 8.5))
                                        Text("Reset: \(resetStr)")
                                            .font(.system(size: 9.5, design: .monospaced))
                                    }
                                    .foregroundStyle(.tertiary)
                                }
                            }
                            .hudTooltip(
                                title: "Quota \(b.groupName) · \(b.windowLabel)",
                                detail: "Còn lại \(Int(b.remainingPercent.rounded()))% · Reset: \(Fmt.countdown(to: b.resetDate, fallback: b.resetText, includeClock: true)).",
                                alignTop: false,
                                activeTip: $store.activeTip
                            )
                        }
                    }
                }

                hairline
            } else if let resetAt = s.usage.window5hResetAt {
                let _ = store.clockMinute
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(activeAccent)
                    Text("Reset 5h:")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(Fmt.countdown(to: resetAt, includeClock: true))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(surfaceBg)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                hairline
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("CHI TIÊU THỰC TẾ (\(s.usage.sessionCount) PHIÊN)")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("USD · VND")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                usagePeriodRow("5 giờ qua", stats: s.usage.last5h, vndRate: s.usdToVnd, highlight: false)
                    .hudTooltip(
                        title: "Chi tiêu 5 giờ qua",
                        detail: "\(s.usage.last5h.calls) calls · \(Fmt.tokens(s.usage.last5h.tokens)) tok · \(Fmt.usd(s.usage.last5h.usd)) (\(Fmt.vnd(s.usage.last5h.usd * s.usdToVnd))).",
                        alignTop: true,
                        activeTip: $store.activeTip
                    )
                usagePeriodRow("Hôm nay", stats: s.usage.today, vndRate: s.usdToVnd, highlight: true)
                    .hudTooltip(
                        title: "Chi tiêu hôm nay",
                        detail: "\(s.usage.today.calls) calls · \(Fmt.tokens(s.usage.today.tokens)) tok · \(Fmt.usd(s.usage.today.usd)) (\(Fmt.vnd(s.usage.today.usd * s.usdToVnd))).",
                        alignTop: true,
                        activeTip: $store.activeTip
                    )
                usagePeriodRow("7 ngày qua", stats: s.usage.last7d, vndRate: s.usdToVnd, highlight: false)
                    .hudTooltip(
                        title: "Chi tiêu 7 ngày qua",
                        detail: "\(s.usage.last7d.calls) calls · \(Fmt.tokens(s.usage.last7d.tokens)) tok · \(Fmt.usd(s.usage.last7d.usd)) (\(Fmt.vnd(s.usage.last7d.usd * s.usdToVnd))).",
                        alignTop: true,
                        activeTip: $store.activeTip
                    )
                usagePeriodRow("30 ngày qua", stats: s.usage.last30d, vndRate: s.usdToVnd, highlight: false)
                    .hudTooltip(
                        title: "Chi tiêu 30 ngày qua",
                        detail: "\(s.usage.last30d.calls) calls · \(Fmt.tokens(s.usage.last30d.tokens)) tok · \(Fmt.usd(s.usage.last30d.usd)) (\(Fmt.vnd(s.usage.last30d.usd * s.usdToVnd))).",
                        alignTop: true,
                        activeTip: $store.activeTip
                    )
                usagePeriodRow("Tất cả", stats: s.usage.allTime, vndRate: s.usdToVnd, highlight: false)
                    .hudTooltip(
                        title: "Tổng chi tiêu",
                        detail: "\(s.usage.allTime.calls) calls · \(Fmt.tokens(s.usage.allTime.tokens)) tok qua \(s.usage.sessionCount) phiên · \(Fmt.usd(s.usage.allTime.usd)).",
                        alignTop: true,
                        activeTip: $store.activeTip
                    )
            }

            if !s.usage.byModel7d.isEmpty {
                hairline

                VStack(alignment: .leading, spacing: 5) {
                    Text("THEO MODEL (7 NGÀY)")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)

                    ForEach(Array(s.usage.byModel7d.prefix(4).enumerated()), id: \.element.id) { idx, row in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(modelAccentColor(row.id, index: idx))
                                .frame(width: 6, height: 6)
                            Text(row.label)
                                .font(.system(size: 11))
                                .lineLimit(1)
                            Spacer()
                            Text(Fmt.usd(row.usd))
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            Text(Fmt.vnd(row.usd * s.usdToVnd, compact: true))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .trailing)
                        }
                        .hudTooltip(
                            title: "\(row.label) (7 ngày)",
                            detail: "\(Fmt.tokens(row.tokens)) tok · \(Fmt.usd(row.usd)) (\(Fmt.vnd(row.usd * s.usdToVnd))).",
                            alignTop: true,
                            activeTip: $store.activeTip
                        )
                    }
                }
            }
        }
    }

    private func usagePeriodRow(_ label: String, stats: UsageBucketStats, vndRate: Double, highlight: Bool) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11, weight: highlight ? .semibold : .regular))
                .foregroundStyle(highlight ? .primary : .secondary)
            Spacer()
            Text(Fmt.tokens(stats.tokens))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
            Text(Fmt.usd(stats.usd))
                .font(.system(size: 11, weight: highlight ? .bold : .medium, design: .monospaced))
                .frame(minWidth: 46, alignment: .trailing)
            Text(Fmt.vnd(stats.usd * vndRate, compact: true))
                .font(.system(size: 10.5, weight: highlight ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(highlight ? vndGreen : .secondary)
                .frame(minWidth: 48, alignment: .trailing)
        }
        .padding(.horizontal, highlight ? 7 : 2)
        .padding(.vertical, highlight ? 4.5 : 1.5)
        .background(highlight ? surfaceBg : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(highlight ? hairlineColor : Color.clear, lineWidth: 0.5)
        )
    }

    private func disclosureRow(title: String, badge: String, isOpen: Binding<Bool>) -> some View {
        Button(action: { isOpen.wrappedValue.toggle() }) {
            HStack(spacing: 5) {
                Image(systemName: isOpen.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 10)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(badge)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
