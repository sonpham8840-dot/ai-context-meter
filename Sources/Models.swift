import Foundation
import SwiftUI

// MARK: - Pricing & Settings Models

struct ModelPricing: Identifiable, Hashable, Codable {
    let id: String
    let label: String
    let provider: String
    let matchers: [String]
    let contextWindow: Int
    let input: Double
    let cacheWrite5m: Double
    let cacheWrite1h: Double
    let cacheRead: Double
    let output: Double
    let longContextThreshold: Int?
    let longInput: Double?
    let longCacheRead: Double?
    let longOutput: Double?

    enum CodingKeys: String, CodingKey {
        case id, label, provider, matchers, contextWindow
        case input, cacheWrite5m, cacheWrite1h, cacheRead, output
        case longContextThreshold, longInput, longCacheRead, longOutput
    }

    init(
        id: String,
        label: String,
        provider: String,
        matchers: [String],
        contextWindow: Int,
        input: Double,
        cacheWrite5m: Double,
        cacheWrite1h: Double,
        cacheRead: Double,
        output: Double,
        longContextThreshold: Int? = nil,
        longInput: Double? = nil,
        longCacheRead: Double? = nil,
        longOutput: Double? = nil
    ) {
        self.id = id
        self.label = label
        self.provider = provider
        self.matchers = matchers
        self.contextWindow = contextWindow
        self.input = input
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
        self.output = output
        self.longContextThreshold = longContextThreshold
        self.longInput = longInput
        self.longCacheRead = longCacheRead
        self.longOutput = longOutput
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        provider = try c.decode(String.self, forKey: .provider)
        matchers = try c.decode([String].self, forKey: .matchers)
        contextWindow = try c.decode(Int.self, forKey: .contextWindow)
        let inputVal = try c.decode(Double.self, forKey: .input)
        input = inputVal
        cacheWrite5m = try c.decodeIfPresent(Double.self, forKey: .cacheWrite5m) ?? inputVal
        cacheWrite1h = try c.decodeIfPresent(Double.self, forKey: .cacheWrite1h) ?? inputVal
        cacheRead = try c.decode(Double.self, forKey: .cacheRead)
        output = try c.decode(Double.self, forKey: .output)
        longContextThreshold = try c.decodeIfPresent(Int.self, forKey: .longContextThreshold)
        longInput = try c.decodeIfPresent(Double.self, forKey: .longInput)
        longCacheRead = try c.decodeIfPresent(Double.self, forKey: .longCacheRead)
        longOutput = try c.decodeIfPresent(Double.self, forKey: .longOutput)
    }
}

struct MeterSettings: Codable, Equatable {
    var usdToVnd: Double = 26200
    var autoVndRate: Bool = true
    var autoPricingSync: Bool = true
    var pricingMode: String = "auto"
    var claudeContextWindow: Int = 400_000
    var customRates: CustomRates = CustomRates()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        usdToVnd = try c.decodeIfPresent(Double.self, forKey: .usdToVnd) ?? 26200
        autoVndRate = try c.decodeIfPresent(Bool.self, forKey: .autoVndRate) ?? true
        autoPricingSync = try c.decodeIfPresent(Bool.self, forKey: .autoPricingSync) ?? true
        pricingMode = try c.decodeIfPresent(String.self, forKey: .pricingMode) ?? "auto"
        claudeContextWindow = try c.decodeIfPresent(Int.self, forKey: .claudeContextWindow) ?? 400_000
        customRates = try c.decodeIfPresent(CustomRates.self, forKey: .customRates) ?? CustomRates()
    }

    struct CustomRates: Codable, Equatable {
        var input: Double = 3.0
        var cacheRead: Double = 0.15
        var output: Double = 15.0
        var contextWindow: Int = 1_000_000
    }
}

struct TranscriptStep {
    let stepIndex: Int
    let createdAt: Date?
    let model: String
    let inputTokens: Int
    let cacheWrite5mTokens: Int
    let cacheWrite1hTokens: Int
    let cacheReadTokens: Int
    let outputTokens: Int

    var cacheWriteTotal: Int { cacheWrite5mTokens + cacheWrite1hTokens }
    var totalContext: Int { inputTokens + cacheWriteTotal + cacheReadTokens + outputTokens }
}

struct UsageBucketStats: Equatable {
    let calls: Int
    let tokens: Int
    let usd: Double
}

struct ModelUsageRow: Identifiable, Equatable {
    let id: String
    let label: String
    let tokens: Int
    let usd: Double
}

struct SessionModelRow: Identifiable, Equatable {
    let id: String
    let label: String
    let calls: Int
    let tokens: Int
    let usd: Double
    let sharePercent: Double
}

struct LocalUsageSummary: Equatable {
    let last5h: UsageBucketStats
    let today: UsageBucketStats
    let last7d: UsageBucketStats
    let last30d: UsageBucketStats
    let allTime: UsageBucketStats
    let sessionCount: Int
    let byModel7d: [ModelUsageRow]
    let window5hResetAt: Date?
}

struct QuotaBucket: Identifiable, Equatable {
    let id: String
    let groupName: String
    let windowLabel: String
    let remainingPercent: Double
    let resetText: String
    let resetDate: Date?

    init(id: String, groupName: String, windowLabel: String, remainingPercent: Double, resetText: String, resetDate: Date? = nil) {
        self.id = id
        self.groupName = groupName
        self.windowLabel = windowLabel
        self.remainingPercent = remainingPercent
        self.resetText = resetText
        self.resetDate = resetDate
    }
}

enum QuotaStatus: Equatable {
    case idle
    case loading
    case cliNotInstalled
    case loaded([QuotaBucket], Date)
    case error(String)
}

struct CachedTranscript {
    let mtimeNs: Int64
    let fileSize: Int64
    let firstUserTitle: String
    let latestModel: String
    let steps: [TranscriptStep]
    let contextWindowOverride: Int?
    let windowSource: String
    let lastContextOverride: TranscriptStep?
    let codexQuota: [QuotaBucket]

    init(
        mtimeNs: Int64,
        fileSize: Int64,
        firstUserTitle: String,
        latestModel: String,
        steps: [TranscriptStep],
        contextWindowOverride: Int?,
        windowSource: String = "mặc định model",
        lastContextOverride: TranscriptStep?,
        codexQuota: [QuotaBucket]
    ) {
        self.mtimeNs = mtimeNs
        self.fileSize = fileSize
        self.firstUserTitle = firstUserTitle
        self.latestModel = latestModel
        self.steps = steps
        self.contextWindowOverride = contextWindowOverride
        self.windowSource = windowSource
        self.lastContextOverride = lastContextOverride
        self.codexQuota = codexQuota
    }
}

struct CachedDesktopSessionMeta {
    let mtimeNs: Int64
    let cliSessionId: String
    let title: String
    let model: String
    let lastFocusedAtMs: Int64
    let lastActivityAtMs: Int64
}

struct ConversationSummary: Identifiable, Hashable {
    let id: String
    let sourceLabel: String
    let title: String
    let transcriptPath: String
    let latestModel: String
    let currentContextTokens: Int
    let calls: Int
}

struct ModelComparison: Identifiable, Equatable {
    let id: String
    let label: String
    let provider: String
    let totalUsd: Double
    let totalVnd: Double
    let isAuto: Bool
    let isSelected: Bool
}

enum FrontmostMode: Equatable {
    case antigravity
    case claudeDesktop
    case codexDesktop
    case terminalOrEditor
}

enum HUDTab: String, CaseIterable {
    case context = "Context"
    case usage = "Usage"
}

enum ThemeMode: String, CaseIterable {
    case auto = "auto"
    case light = "light"
    case dark = "dark"

    var label: String {
        switch self {
        case .auto: return "Tự động"
        case .light: return "Sáng"
        case .dark: return "Tối"
        }
    }

    var swiftUIScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum HUDStyle: String, CaseIterable {
    case classic = "classic"
    case liquidGlass = "liquidGlass"
    case controlCenter = "controlCenter"
    case studioHUD = "studioHUD"

    var label: String {
        switch self {
        case .classic: return "Classic"
        case .liquidGlass: return "Glass"
        case .controlCenter: return "Bento"
        case .studioHUD: return "Studio"
        }
    }

    var menuTitle: String {
        switch self {
        case .classic: return "Classic Pro (Linear / Matte)"
        case .liquidGlass: return "Liquid Glass (Apple HIG)"
        case .controlCenter: return "Control Center (Bento & Ring)"
        case .studioHUD: return "Pro Studio HUD (Tối gọn)"
        }
    }
}

struct ContextSnapshot: Equatable {
    let conversationId: String
    let mode: FrontmostMode
    let sourceLabel: String
    let title: String
    let rawModel: String
    let pricing: ModelPricing
    let autoModelId: String
    let isPerStepAuto: Bool
    let isSimulating: Bool
    let usdToVnd: Double
    let currentContextTokens: Int
    let contextWindow: Int
    let windowSource: String
    let contextPercent: Double
    let lastInputTokens: Int
    let lastCacheWriteTokens: Int
    let lastCacheTokens: Int
    let lastOutputTokens: Int
    let totalInputTokens: Int
    let totalCacheWriteTokens: Int
    let totalCacheTokens: Int
    let totalOutputTokens: Int
    let calls: Int
    let inputUsd: Double
    let cacheWriteUsd: Double
    let cacheUsd: Double
    let outputUsd: Double
    let totalUsd: Double
    let cacheSavingsUsd: Double
    let oneTurnCachedUsd: Double
    let oneTurnUncachedUsd: Double
    let comparisons: [ModelComparison]
    let sessionByModel: [SessionModelRow]
    let codexQuota: [QuotaBucket]
    let recent: [ConversationSummary]
    let usage: LocalUsageSummary
}

// MARK: - Unified Pricing Catalog

enum PricingCatalog {
    static let builtIn: [ModelPricing] = [
        ModelPricing(
            id: "gemini-4-neon", label: "Gemini 4 Neon", provider: "Google",
            matchers: ["gemini-4-neon", "neon"], contextWindow: 1_000_000,
            input: 3.0, cacheWrite5m: 3.0, cacheWrite1h: 3.0, cacheRead: 0.15, output: 15.0,
            longContextThreshold: 200_000, longInput: 6.0, longCacheRead: 0.30, longOutput: 22.5
        ),
        ModelPricing(
            id: "gemini-4-carbon", label: "Gemini 4 Carbon", provider: "Google",
            matchers: ["gemini-4-carbon", "gemini-4-argon", "carbon", "argon"], contextWindow: 1_000_000,
            input: 4.0, cacheWrite5m: 4.0, cacheWrite1h: 4.0, cacheRead: 0.20, output: 20.0,
            longContextThreshold: 200_000, longInput: 8.0, longCacheRead: 0.40, longOutput: 30.0
        ),
        ModelPricing(
            id: "gemini-4-hydrogen", label: "Gemini 4 Hydrogen", provider: "Google",
            matchers: ["gemini-4-hydrogen", "hydrogen"], contextWindow: 1_000_000,
            input: 1.5, cacheWrite5m: 1.5, cacheWrite1h: 1.5, cacheRead: 0.075, output: 7.5,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "gemini-3.1-pro", label: "Gemini 3.1 Pro", provider: "Google",
            matchers: ["gemini-3.1-pro", "gemini-3-pro", "gemini-2.5-pro", "pro"], contextWindow: 1_000_000,
            input: 2.0, cacheWrite5m: 2.0, cacheWrite1h: 2.0, cacheRead: 0.20, output: 12.0,
            longContextThreshold: 200_000, longInput: 4.0, longCacheRead: 0.40, longOutput: 18.0
        ),
        ModelPricing(
            id: "gemini-3.8-flash", label: "Gemini 3.8 Flash", provider: "Google",
            matchers: ["gemini-3.8-flash", "gemini-3-flash", "gemini-2.5-flash", "flash"], contextWindow: 1_000_000,
            input: 0.75, cacheWrite5m: 0.75, cacheWrite1h: 0.75, cacheRead: 0.075, output: 3.75,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "gemini-3.5-flash-lite", label: "Gemini Flash-Lite", provider: "Google",
            matchers: ["flash-lite", "flash_lite"], contextWindow: 1_000_000,
            input: 0.25, cacheWrite5m: 0.25, cacheWrite1h: 0.25, cacheRead: 0.025, output: 1.5,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "claude-opus-5.5", label: "Claude Opus 5.5", provider: "Anthropic",
            matchers: ["opus-5-5", "opus-5.5", "claude-opus-5", "opus-5"], contextWindow: 400_000,
            input: 4.0, cacheWrite5m: 5.0, cacheWrite1h: 8.0, cacheRead: 0.40, output: 20.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "claude-sonnet-5.5", label: "Claude Sonnet 5.5", provider: "Anthropic",
            matchers: ["sonnet-5-5", "sonnet-5.5", "claude-sonnet-5", "sonnet-5"], contextWindow: 400_000,
            input: 2.0, cacheWrite5m: 2.5, cacheWrite1h: 4.0, cacheRead: 0.20, output: 10.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "claude-haiku-5.5", label: "Claude Haiku 5.5", provider: "Anthropic",
            matchers: ["haiku-5-5", "haiku-5.5", "claude-haiku-5", "haiku-5"], contextWindow: 200_000,
            input: 0.10, cacheWrite5m: 0.125, cacheWrite1h: 0.20, cacheRead: 0.01, output: 0.50,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "claude-opus-4.6", label: "Claude Opus 4.6", provider: "Anthropic",
            matchers: ["opus-4-6", "opus-4-5", "claude-opus-4", "opus-4", "opus"], contextWindow: 200_000,
            input: 5.0, cacheWrite5m: 6.25, cacheWrite1h: 10.0, cacheRead: 0.50, output: 25.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "claude-sonnet-4.6", label: "Claude Sonnet 4.6", provider: "Anthropic",
            matchers: ["sonnet-4-6", "sonnet-4-5", "claude-sonnet-4", "sonnet-4", "sonnet"], contextWindow: 200_000,
            input: 3.0, cacheWrite5m: 3.75, cacheWrite1h: 6.0, cacheRead: 0.30, output: 15.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "claude-haiku-4.5", label: "Claude Haiku 4.5", provider: "Anthropic",
            matchers: ["haiku-4-5", "haiku-4", "haiku"], contextWindow: 200_000,
            input: 1.0, cacheWrite5m: 1.25, cacheWrite1h: 2.0, cacheRead: 0.10, output: 5.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "gpt-6.2-astra", label: "GPT-6.2 Astra", provider: "OpenAI",
            matchers: ["gpt-6.2-astra", "astra"], contextWindow: 475_000,
            input: 3.0, cacheWrite5m: 3.0, cacheWrite1h: 3.0, cacheRead: 0.30, output: 15.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "gpt-6.2-sol", label: "GPT-6.2 Sol", provider: "OpenAI",
            matchers: ["gpt-6.2-sol", "sol"], contextWindow: 475_000,
            input: 2.5, cacheWrite5m: 2.5, cacheWrite1h: 2.5, cacheRead: 0.25, output: 12.5,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "gpt-5-codex", label: "GPT-5 Codex", provider: "OpenAI",
            matchers: ["gpt-5-codex", "gpt-5.3-codex", "gpt-5.4", "gpt-5"], contextWindow: 400_000,
            input: 2.0, cacheWrite5m: 2.0, cacheWrite1h: 2.0, cacheRead: 0.20, output: 10.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "gpt-mini", label: "GPT Mini", provider: "OpenAI",
            matchers: ["mini", "o4-mini"], contextWindow: 400_000,
            input: 0.50, cacheWrite5m: 0.50, cacheWrite1h: 0.50, cacheRead: 0.05, output: 2.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
        ModelPricing(
            id: "gpt-codex", label: "Codex / GPT", provider: "OpenAI",
            matchers: ["gpt-6", "codex", "o3"], contextWindow: 400_000,
            input: 2.50, cacheWrite5m: 2.50, cacheWrite1h: 2.50, cacheRead: 0.25, output: 15.0,
            longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
        ),
    ]

    private static let lock = NSLock()
    private static var remoteOverrides: [ModelPricing] = []
    private static var localOverrides: [ModelPricing] = []
    private static var catalogRevision: Int = 0
    private static var activeCatalog: [ModelPricing] = builtIn

    static var all: [ModelPricing] {
        lock.lock()
        defer { lock.unlock() }
        return activeCatalog
    }

    static var revision: Int {
        lock.lock()
        defer { lock.unlock() }
        return catalogRevision
    }

    private static func rebuildLocked() {
        var merged = builtIn
        for entry in remoteOverrides {
            if let idx = merged.firstIndex(where: { $0.id == entry.id }) {
                merged[idx] = entry
            } else {
                merged.append(entry)
            }
        }
        for entry in localOverrides {
            if let idx = merged.firstIndex(where: { $0.id == entry.id }) {
                merged[idx] = entry
            } else {
                merged.append(entry)
            }
        }
        activeCatalog = merged
        catalogRevision &+= 1
    }

    static func applyRemoteOverrides(_ overrides: [ModelPricing]) {
        lock.lock()
        remoteOverrides = overrides
        rebuildLocked()
        lock.unlock()
    }

    static func applyLocalOverrides(_ overrides: [ModelPricing]) {
        lock.lock()
        localOverrides = overrides
        rebuildLocked()
        lock.unlock()
    }

    static func applyOverrides(_ overrides: [ModelPricing]) {
        applyLocalOverrides(overrides)
    }

    static let agyCompareIds = [
        "gemini-4-neon", "gemini-3.1-pro", "gemini-3.8-flash",
        "claude-opus-5.5", "claude-sonnet-5.5", "claude-haiku-5.5",
    ]

    static let claudeCompareIds = [
        "claude-opus-5.5", "claude-sonnet-5.5", "claude-haiku-5.5",
        "claude-opus-4.6", "claude-sonnet-4.6", "gemini-4-neon",
    ]

    static let codexCompareIds = [
        "gpt-6.2-astra", "gpt-6.2-sol", "gpt-5-codex",
        "gpt-mini", "claude-opus-5.5", "gemini-4-neon",
    ]

    static func resolve(rawModel: String, mode: String, custom: MeterSettings.CustomRates, fallbackId: String = "gemini-3.1-pro") -> ModelPricing {
        if mode == "custom" {
            return ModelPricing(
                id: "custom", label: "Custom", provider: "Custom", matchers: [],
                contextWindow: max(1000, custom.contextWindow),
                input: max(0, custom.input), cacheWrite5m: max(0, custom.input), cacheWrite1h: max(0, custom.input),
                cacheRead: max(0, custom.cacheRead), output: max(0, custom.output),
                longContextThreshold: nil, longInput: nil, longCacheRead: nil, longOutput: nil
            )
        }
        if mode != "auto", let found = all.first(where: { $0.id == mode }) {
            return found
        }
        let lower = rawModel.lowercased()
        if lower.contains("flash-lite") || lower.contains("flash_lite") {
            return all.first(where: { $0.id == "gemini-3.5-flash-lite" })!
        }
        for m in all {
            if m.matchers.contains(where: { lower.contains($0) }) {
                return m
            }
        }
        return all.first(where: { $0.id == fallbackId }) ?? all[0]
    }

    static func stepRates(_ pricing: ModelPricing, promptTokens: Int) -> (inRate: Double, cw5m: Double, cw1h: Double, cacheRead: Double, outRate: Double) {
        if let th = pricing.longContextThreshold, promptTokens > th, let li = pricing.longInput {
            return (li, li, li, pricing.longCacheRead ?? pricing.cacheRead, pricing.longOutput ?? pricing.output)
        }
        return (pricing.input, pricing.cacheWrite5m, pricing.cacheWrite1h, pricing.cacheRead, pricing.output)
    }

    static func stepCost(_ s: TranscriptStep, pricing: ModelPricing) -> (inUsd: Double, cwUsd: Double, crUsd: Double, outUsd: Double, savedUsd: Double) {
        let promptTok = s.inputTokens + s.cacheWriteTotal + s.cacheReadTokens
        let r = stepRates(pricing, promptTokens: promptTok)
        let inUsd = (Double(s.inputTokens) / 1_000_000.0) * r.inRate
        let cwUsd = (Double(s.cacheWrite5mTokens) / 1_000_000.0) * r.cw5m
            + (Double(s.cacheWrite1hTokens) / 1_000_000.0) * r.cw1h
        let crUsd = (Double(s.cacheReadTokens) / 1_000_000.0) * r.cacheRead
        let outUsd = (Double(s.outputTokens) / 1_000_000.0) * r.outRate
        let savedUsd = (Double(s.cacheReadTokens) / 1_000_000.0) * max(0, r.inRate - r.cacheRead)
        return (inUsd, cwUsd, crUsd, outUsd, savedUsd)
    }

    static func computeTotals(
        steps: [TranscriptStep],
        overridePricing: ModelPricing,
        perStepAuto: Bool,
        customRates: MeterSettings.CustomRates,
        fallbackId: String = "gemini-3.1-pro"
    ) -> (inUsd: Double, cwUsd: Double, crUsd: Double, outUsd: Double, savedUsd: Double) {
        var inU = 0.0, cwU = 0.0, crU = 0.0, outU = 0.0, savU = 0.0
        for s in steps {
            let p = perStepAuto
                ? resolve(rawModel: s.model, mode: "auto", custom: customRates, fallbackId: fallbackId)
                : overridePricing
            let c = stepCost(s, pricing: p)
            inU += c.inUsd
            cwU += c.cwUsd
            crU += c.crUsd
            outU += c.outUsd
            savU += c.savedUsd
        }
        return (inU, cwU, crU, outU, savU)
    }
}

// MARK: - Formatting

enum Fmt {
    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000.0) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000.0) }
        return "\(n)"
    }

    static func usd(_ v: Double) -> String {
        if v <= 0 { return "$0.00" }
        if v < 0.001 { return String(format: "$%.5f", v) }
        if v < 0.01 { return String(format: "$%.4f", v) }
        if v < 1.0 { return String(format: "$%.3f", v) }
        return String(format: "$%.2f", v)
    }

    static func vnd(_ v: Double, compact: Bool = false) -> String {
        let rounded = Int(v.rounded())
        if compact {
            if rounded >= 1_000_000 { return String(format: "%.2fM₫", Double(rounded) / 1_000_000.0) }
            if rounded >= 1_000 { return String(format: "%.1fK₫", Double(rounded) / 1_000.0) }
            return "\(rounded)₫"
        }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = "."
        return (f.string(from: NSNumber(value: rounded)) ?? "\(rounded)") + "₫"
    }

    static func countdown(to date: Date?, fallback: String = "", includeClock: Bool = true) -> String {
        guard let date = date else { return fallback }
        let diff = date.timeIntervalSinceNow
        if diff <= 0 { return "sắp reset" }
        let totalMins = Int(diff) / 60
        let hours = totalMins / 60
        let mins = totalMins % 60
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "vi_VN")
        if hours < 24 {
            let base = hours > 0 ? "còn \(hours)g\(mins)p" : "còn \(max(1, mins))p"
            guard includeClock else { return base }
            tf.dateFormat = "HH:mm"
            return "\(base) (\(tf.string(from: date)))"
        }
        let days = hours / 24
        let remHours = hours % 24
        let base = remHours > 0 ? "còn \(days)n\(remHours)g" : "còn \(days)n"
        guard includeClock else { return base }
        tf.dateFormat = "EEE HH:mm"
        return "\(base) (\(tf.string(from: date)))"
    }
}
