import CoreGraphics
import Darwin
import Foundation
import SQLite3

struct CodexThreadMeta {
    let id: String
    let title: String
    let rolloutPath: String
    let cwd: String
    let updatedAt: Int64
    let originator: String

    var fromDesktop: Bool {
        originator.lowercased().contains("desktop")
    }
}

private protocol IncrementalTranscriptParser: AnyObject {
    func feed(line: Data)
    func buildSnapshot(mtimeNs: Int64, fileSize: Int64) -> CachedTranscript
}

private struct IncrementalCacheEntry {
    let parser: IncrementalTranscriptParser
    let offset: UInt64
    let mtimeNs: Int64
    let fileSize: Int64
    var result: CachedTranscript
}

// MARK: - Cached Background Reader (Antigravity, Claude Desktop, Claude Code, Codex CLI)

final class DataReader {
    static let shared = DataReader()

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private lazy var appSupportRoot = home.appendingPathComponent("Library/Application Support/AIContextMeter")
    private lazy var settingsFile = appSupportRoot.appendingPathComponent("settings.json")
    private lazy var pricingFile = appSupportRoot.appendingPathComponent("pricing.json")
    private lazy var remotePricingFile = appSupportRoot.appendingPathComponent("pricing-remote.json")
    private lazy var activeTerminalFile = appSupportRoot.appendingPathComponent("active-terminal.json")

    private lazy var annotationRoots: [URL] = [
        home.appendingPathComponent(".gemini/antigravity/annotations"),
        home.appendingPathComponent(".gemini/antigravity-ide/annotations"),
        home.appendingPathComponent(".gemini/antigravity-cli/annotations"),
    ]

    private lazy var brainRoots: [URL] = [
        home.appendingPathComponent(".gemini/antigravity/brain"),
        home.appendingPathComponent(".gemini/antigravity-ide/brain"),
        home.appendingPathComponent(".gemini/antigravity-cli/brain"),
    ]

    private lazy var agyCliBrainRoot = home.appendingPathComponent(".gemini/antigravity-cli/brain")
    private lazy var claudeProjectsRoot = home.appendingPathComponent(".claude/projects")
    private lazy var claudeCliSessionsRoot = home.appendingPathComponent(".claude/sessions")
    private lazy var claudeSettingsFile = home.appendingPathComponent(".claude/settings.json")
    private lazy var desktopSessionsRoot = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    private lazy var codexSessionsRoot = home.appendingPathComponent(".codex/sessions")
    private lazy var codexSessionIndexFile = home.appendingPathComponent(".codex/session_index.jsonl")
    private lazy var codexStateDbFile = home.appendingPathComponent(".codex/state_5.sqlite")
    private lazy var codexStateWalFile = home.appendingPathComponent(".codex/state_5.sqlite-wal")
    private lazy var codexGlobalStateFile = home.appendingPathComponent(".codex/.codex-global-state.sqlite")
    private lazy var codexGlobalStateWalFile = home.appendingPathComponent(".codex/.codex-global-state.sqlite-wal")

    private struct CachedAnnotation {
        let mtimeNs: Int64
        let size: Int64
        let title: String?
        let viewNs: Int64
    }

    private let cacheLock = NSLock()
    private var incrementalCache: [String: IncrementalCacheEntry] = [:]
    private var desktopMetaCache: [String: CachedDesktopSessionMeta] = [:]
    private var annotationCache: [String: CachedAnnotation] = [:]
    private var usageSummaryCache: [String: (key: String, summary: LocalUsageSummary)] = [:]
    private var processTreeCache: (fetchedAt: Date, rootPid: Int, descendants: [(pid: Int, cmd: String)])?
    private var codexThreadsCacheKey: (Int64, Int64, Int64, Int64) = (0, 0, 0, 0)
    private var codexThreadsCache: [CodexThreadMeta] = []
    private var claudeSettingsWindowsCache: (stat: (Int64, Int64)?, map: [String: Int]) = (nil, [:])
    private var codexRouteCache: (stat: (Int64, Int64, Int64, Int64)?, threadId: String?) = (nil, nil)
    private var pricingFileStatKey: (TimeInterval, Int64) = (-2, -1)
    private var remotePricingStatKey: (TimeInterval, Int64) = (-2, -1)

    private static let secRegex = try! NSRegularExpression(pattern: #"seconds:(\d+)"#)
    private static let nanoRegex = try! NSRegularExpression(pattern: #"nanos:(\d+)"#)

    private static func parseIsoDate(_ str: String?) -> Date? {
        guard let str = str, !str.isEmpty else { return nil }
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: str) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: str)
    }

    private struct PricingFileEnvelope: Codable {
        let models: [ModelPricing]
    }

    private struct RemotePricingCache: Codable {
        let source: String
        let updatedAt: Date
        let models: [ModelPricing]
    }

    func ensurePricingFile() -> URL {
        if !FileManager.default.fileExists(atPath: pricingFile.path) {
            try? FileManager.default.createDirectory(at: appSupportRoot, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(PricingFileEnvelope(models: PricingCatalog.all)) {
                try? data.write(to: pricingFile, options: .atomic)
            }
        }
        return pricingFile
    }

    private func fileStatKey(for url: URL) -> (TimeInterval, Int64) {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let mdate = attrs[.modificationDate] as? Date,
           let size = attrs[.size] as? NSNumber {
            return (mdate.timeIntervalSince1970, size.int64Value)
        }
        return (-1, -1)
    }

    func loadRemotePricingMeta() -> (source: String, updatedAt: Date, count: Int)? {
        guard let data = try? Data(contentsOf: remotePricingFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let cache = try? decoder.decode(RemotePricingCache.self, from: data) else { return nil }
        return (cache.source, cache.updatedAt, cache.models.count)
    }

    func reloadCustomPricingIfNeeded() {
        let rKey = fileStatKey(for: remotePricingFile)
        let lKey = fileStatKey(for: pricingFile)

        cacheLock.lock()
        let remoteChanged = (rKey != remotePricingStatKey)
        if remoteChanged { remotePricingStatKey = rKey }
        let localChanged = (lKey != pricingFileStatKey)
        if localChanged { pricingFileStatKey = lKey }
        cacheLock.unlock()

        if remoteChanged {
            if rKey.0 < 0 {
                PricingCatalog.applyRemoteOverrides([])
            } else if let data = try? Data(contentsOf: remotePricingFile) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                if let cache = try? decoder.decode(RemotePricingCache.self, from: data) {
                    PricingCatalog.applyRemoteOverrides(cache.models)
                }
            }
        }

        if localChanged {
            if lKey.0 < 0 {
                PricingCatalog.applyLocalOverrides([])
            } else if let data = try? Data(contentsOf: pricingFile) {
                let decoder = JSONDecoder()
                if let envelope = try? decoder.decode(PricingFileEnvelope.self, from: data) {
                    PricingCatalog.applyLocalOverrides(envelope.models)
                } else if let list = try? decoder.decode([ModelPricing].self, from: data) {
                    PricingCatalog.applyLocalOverrides(list)
                }
            }
        }
    }

    func loadSettings() -> MeterSettings {
        reloadCustomPricingIfNeeded()
        if let data = try? Data(contentsOf: settingsFile),
           let decoded = try? JSONDecoder().decode(MeterSettings.self, from: data) {
            return decoded
        }
        // Optional migration from legacy plugin settings if present
        let legacyFile = home.appendingPathComponent(".gemini/antigravity/plugin_data/context-meter/settings.json")
        if let data = try? Data(contentsOf: legacyFile),
           let decoded = try? JSONDecoder().decode(MeterSettings.self, from: data) {
            saveSettings(decoded)
            return decoded
        }
        return MeterSettings()
    }

    func saveSettings(_ s: MeterSettings) {
        try? FileManager.default.createDirectory(at: appSupportRoot, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(s) {
            try? data.write(to: settingsFile)
        }
    }

    private func fileStat(_ path: String) -> (mtimeNs: Int64, size: Int64)? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        return (mtimeNs, Int64(st.st_size))
    }

    static func extractTitle(from raw: String) -> String {
        var text = raw
        if let r1 = text.range(of: "<USER_REQUEST>"), let r2 = text.range(of: "</USER_REQUEST>"), r1.upperBound < r2.lowerBound {
            text = String(text[r1.upperBound..<r2.lowerBound])
        }
        let cleaned = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        if cleaned.count > 44 { return String(cleaned.prefix(42)) + "…" }
        return cleaned
    }

    /// Normalize window titles like "<session> — Claude" or "✳ <session>" for exact matching.
    static func normalizeTitle(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" — Claude", " – Claude", " - Claude", " — Codex", " - Codex", " — ChatGPT", " - ChatGPT"] {
            if t.hasSuffix(suffix) {
                t = String(t.dropLast(suffix.count))
                break
            }
        }
        while let first = t.unicodeScalars.first {
            let isAllowed = CharacterSet.alphanumerics.contains(first)
                || first == "[" || first == "(" || first == "\"" || first == "'"
            if isAllowed { break }
            t.unicodeScalars.removeFirst()
        }
        return t
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    /// Returns the frontmost on-screen layer-0 window title for `pid` (no Accessibility permission needed).
    static func frontmostWindowTitle(for pid: pid_t) -> String {
        guard pid > 0,
              let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return ""
        }
        for info in infoList {
            guard let ownerPid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPid == pid else { continue }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer != 0 { continue }
            if let name = info[kCGWindowName as String] as? String {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return ""
    }

    // MARK: - Incremental Tail-Read Engine

    private func parseIncremental(at url: URL, makeParser: () -> IncrementalTranscriptParser) -> CachedTranscript? {
        guard let stat = fileStat(url.path), stat.size > 0 else { return nil }
        let fileSizeU64 = UInt64(stat.size)

        let parser: IncrementalTranscriptParser
        let startOffset: UInt64

        cacheLock.lock()
        if let existing = incrementalCache[url.path] {
            if existing.mtimeNs == stat.mtimeNs && existing.fileSize == stat.size {
                let cached = existing.result
                cacheLock.unlock()
                return cached
            }
            if fileSizeU64 >= existing.offset && stat.size >= existing.fileSize {
                incrementalCache.removeValue(forKey: url.path)
                parser = existing.parser
                startOffset = existing.offset
            } else {
                incrementalCache.removeValue(forKey: url.path)
                parser = makeParser()
                startOffset = 0
            }
        } else {
            parser = makeParser()
            startOffset = 0
        }
        cacheLock.unlock()

        var data = Data()
        if fileSizeU64 > startOffset {
            guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? fh.close() }
            do {
                try fh.seek(toOffset: startOffset)
                data = try fh.readToEnd() ?? Data()
            } catch {
                return nil
            }
        }

        let newlineByte: UInt8 = 0x0A
        let crByte: UInt8 = 0x0D
        var consumed = 0
        var cursor = data.startIndex
        let end = data.endIndex

        while cursor < end {
            if let nlIdx = data[cursor..<end].firstIndex(of: newlineByte) {
                var lineEnd = nlIdx
                if lineEnd > cursor && data[data.index(before: lineEnd)] == crByte {
                    lineEnd = data.index(before: lineEnd)
                }
                if lineEnd > cursor {
                    parser.feed(line: Data(data[cursor..<lineEnd]))
                }
                cursor = data.index(after: nlIdx)
                consumed = data.distance(from: data.startIndex, to: cursor)
            } else {
                var tailEnd = end
                if tailEnd > cursor && data[data.index(before: tailEnd)] == crByte {
                    tailEnd = data.index(before: tailEnd)
                }
                if tailEnd > cursor {
                    let tail = Data(data[cursor..<tailEnd])
                    if (try? JSONSerialization.jsonObject(with: tail)) == nil {
                        break
                    }
                    parser.feed(line: tail)
                }
                consumed = data.count
                break
            }
        }

        let result = parser.buildSnapshot(mtimeNs: stat.mtimeNs, fileSize: stat.size)
        let entry = IncrementalCacheEntry(
            parser: parser,
            offset: startOffset + UInt64(consumed),
            mtimeNs: stat.mtimeNs,
            fileSize: stat.size,
            result: result
        )
        cacheLock.lock()
        incrementalCache[url.path] = entry
        cacheLock.unlock()
        return result
    }

    // MARK: - Antigravity Parsers

    private func parseAnnotationFile(_ url: URL) -> (title: String?, viewNs: Int64, mtimeNs: Int64) {
        guard let stat = fileStat(url.path) else { return (nil, 0, 0) }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return (nil, 0, stat.mtimeNs)
        }

        var title: String? = nil
        if let titleRange = text.range(of: "title:\"") {
            var idx = titleRange.upperBound
            var chars: [Character] = []
            var escaped = false
            while idx < text.endIndex {
                let ch = text[idx]
                if escaped {
                    chars.append(ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    break
                } else {
                    chars.append(ch)
                }
                idx = text.index(after: idx)
            }
            let rawTitle = String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawTitle.isEmpty { title = rawTitle }
        }

        var sec: Int64 = 0
        var nano: Int64 = 0
        let nsRange = NSRange(text.startIndex..., in: text)
        if let m = Self.secRegex.firstMatch(in: text, range: nsRange), let r = Range(m.range(at: 1), in: text) {
            sec = Int64(text[r]) ?? 0
        }
        if let m = Self.nanoRegex.firstMatch(in: text, range: nsRange), let r = Range(m.range(at: 1), in: text) {
            nano = Int64(text[r]) ?? 0
        }
        return (title, sec * 1_000_000_000 + nano, stat.mtimeNs)
    }

    private func loadAnnotations() -> [String: (title: String?, viewNs: Int64, mtimeNs: Int64)] {
        let fm = FileManager.default
        var map: [String: (title: String?, viewNs: Int64, mtimeNs: Int64)] = [:]
        for root in annotationRoots {
            guard let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension == "pbtxt" {
                guard let st = fileStat(file.path) else { continue }
                let id = file.deletingPathExtension().lastPathComponent
                let info: (title: String?, viewNs: Int64, mtimeNs: Int64)
                cacheLock.lock()
                let hit = annotationCache[file.path]
                cacheLock.unlock()
                if let hit = hit, hit.mtimeNs == st.mtimeNs, hit.size == st.size {
                    info = (hit.title, hit.viewNs, hit.mtimeNs)
                } else {
                    let parsed = parseAnnotationFile(file)
                    info = parsed
                    cacheLock.lock()
                    annotationCache[file.path] = CachedAnnotation(
                        mtimeNs: parsed.mtimeNs,
                        size: st.size,
                        title: parsed.title,
                        viewNs: parsed.viewNs
                    )
                    cacheLock.unlock()
                }
                if let existing = map[id] {
                    if info.mtimeNs > existing.mtimeNs {
                        map[id] = (info.title ?? existing.title, max(info.viewNs, existing.viewNs), info.mtimeNs)
                    }
                } else {
                    map[id] = info
                }
            }
        }
        return map
    }

    private final class AgyIncrementalParser: IncrementalTranscriptParser {
        private static let plannerNeedle = Data("\"PLANNER_RESPONSE\"".utf8)
        private static let userNeedle = Data("\"USER_INPUT\"".utf8)
        private static let explicitNeedle = Data("\"USER_EXPLICIT\"".utf8)

        private var steps: [TranscriptStep] = []
        private var firstTitle = ""
        private var latestModel = ""

        func feed(line: Data) {
            let isPlanner = line.range(of: Self.plannerNeedle) != nil
            let isUser = firstTitle.isEmpty
                && line.range(of: Self.userNeedle) != nil
                && line.range(of: Self.explicitNeedle) != nil
            if !isPlanner && !isUser { return }

            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            let type = obj["type"] as? String ?? ""
            if type == "USER_INPUT", (obj["source"] as? String) == "USER_EXPLICIT", firstTitle.isEmpty {
                if let c = obj["content"] as? String {
                    firstTitle = DataReader.extractTitle(from: c)
                }
            }
            if type == "PLANNER_RESPONSE" {
                let inTok = obj["input_tokens"] as? Int ?? 0
                let cacheTok = obj["cache_read_tokens"] as? Int ?? 0
                let outTok = obj["output_tokens"] as? Int ?? 0
                if let m = obj["model"] as? String, !m.isEmpty { latestModel = m }
                if inTok > 0 || cacheTok > 0 || outTok > 0 {
                    steps.append(TranscriptStep(
                        stepIndex: obj["step_index"] as? Int ?? steps.count,
                        createdAt: DataReader.parseIsoDate(obj["created_at"] as? String),
                        model: latestModel,
                        inputTokens: inTok,
                        cacheWrite5mTokens: 0,
                        cacheWrite1hTokens: 0,
                        cacheReadTokens: cacheTok,
                        outputTokens: outTok
                    ))
                }
            }
        }

        func buildSnapshot(mtimeNs: Int64, fileSize: Int64) -> CachedTranscript {
            CachedTranscript(
                mtimeNs: mtimeNs,
                fileSize: fileSize,
                firstUserTitle: firstTitle,
                latestModel: latestModel,
                steps: steps,
                contextWindowOverride: nil,
                windowSource: "mặc định model",
                lastContextOverride: nil,
                codexQuota: []
            )
        }
    }

    private func parseAntigravityTranscriptCached(at url: URL) -> CachedTranscript? {
        parseIncremental(at: url, makeParser: { AgyIncrementalParser() })
    }

    // MARK: - Claude Desktop & Claude Code Parsers

    private func loadDesktopSessionMetadata() -> [String: CachedDesktopSessionMeta] {
        let fm = FileManager.default
        var byCliId: [String: CachedDesktopSessionMeta] = [:]

        if let enumerator = fm.enumerator(
            at: desktopSessionsRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                guard name.hasPrefix("local_"), name.hasSuffix(".json") else { continue }
                guard let st = fileStat(url.path), st.size > 0 else { continue }

                var meta: CachedDesktopSessionMeta?
                cacheLock.lock()
                if let cached = desktopMetaCache[url.path], cached.mtimeNs == st.mtimeNs {
                    meta = cached
                }
                cacheLock.unlock()

                if meta == nil {
                    if let data = try? Data(contentsOf: url),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let cliId = obj["cliSessionId"] as? String, !cliId.isEmpty {
                        let title = (obj["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let model = obj["model"] as? String ?? ""
                        let lastFocused = (obj["lastFocusedAt"] as? NSNumber)?.int64Value ?? 0
                        let lastAct = (obj["lastActivityAt"] as? NSNumber)?.int64Value ?? 0
                        let parsed = CachedDesktopSessionMeta(
                            mtimeNs: st.mtimeNs,
                            cliSessionId: cliId,
                            title: title,
                            model: model,
                            lastFocusedAtMs: lastFocused,
                            lastActivityAtMs: lastAct
                        )
                        cacheLock.lock()
                        desktopMetaCache[url.path] = parsed
                        cacheLock.unlock()
                        meta = parsed
                    }
                }

                if let m = meta {
                    if let existing = byCliId[m.cliSessionId] {
                        if m.lastFocusedAtMs > existing.lastFocusedAtMs || (m.lastFocusedAtMs == existing.lastFocusedAtMs && m.mtimeNs > existing.mtimeNs) {
                            byCliId[m.cliSessionId] = m
                        }
                    } else {
                        byCliId[m.cliSessionId] = m
                    }
                }
            }
        }

        if let cliFiles = try? fm.contentsOfDirectory(at: claudeCliSessionsRoot, includingPropertiesForKeys: nil) {
            for f in cliFiles where f.pathExtension == "json" {
                guard let st = fileStat(f.path),
                      let data = try? Data(contentsOf: f),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let sid = obj["sessionId"] as? String, !sid.isEmpty
                else { continue }
                let name = (obj["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let updatedAt = (obj["updatedAt"] as? NSNumber)?.int64Value ?? 0
                if let existing = byCliId[sid] {
                    if existing.title.isEmpty && !name.isEmpty {
                        byCliId[sid] = CachedDesktopSessionMeta(
                            mtimeNs: max(existing.mtimeNs, st.mtimeNs),
                            cliSessionId: sid,
                            title: name,
                            model: existing.model,
                            lastFocusedAtMs: max(existing.lastFocusedAtMs, updatedAt),
                            lastActivityAtMs: max(existing.lastActivityAtMs, updatedAt)
                        )
                    }
                } else {
                    byCliId[sid] = CachedDesktopSessionMeta(
                        mtimeNs: st.mtimeNs,
                        cliSessionId: sid,
                        title: name,
                        model: "",
                        lastFocusedAtMs: updatedAt,
                        lastActivityAtMs: updatedAt
                    )
                }
            }
        }

        return byCliId
    }

    /// Per-model `autoCompactWindow` / `contextWindow` from ~/.claude/settings.json.
    private func loadClaudeSettingsWindows() -> [String: Int] {
        let st = fileStat(claudeSettingsFile.path)
        cacheLock.lock()
        let cachedStat = claudeSettingsWindowsCache.stat
        let cachedMap = claudeSettingsWindowsCache.map
        cacheLock.unlock()

        if let s0 = cachedStat, let s1 = st, s0.0 == s1.0 && s0.1 == s1.1 {
            return cachedMap
        }
        if cachedStat == nil && st == nil && cachedMap.isEmpty {
            return cachedMap
        }

        var map: [String: Int] = [:]
        if let data = try? Data(contentsOf: claudeSettingsFile),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let modelSettings = obj["modelSettings"] as? [String: Any] {
            for (model, rawCfg) in modelSettings {
                guard let cfg = rawCfg as? [String: Any] else { continue }
                let ac = (cfg["autoCompactWindow"] as? NSNumber)?.intValue ?? 0
                let cw = (cfg["contextWindow"] as? NSNumber)?.intValue ?? 0
                let w = max(ac, cw)
                if w > 0 {
                    map[model.lowercased()] = w
                }
            }
        }

        cacheLock.lock()
        claudeSettingsWindowsCache = (st, map)
        cacheLock.unlock()
        return map
    }

    /// Auto-detect context window of a Claude session:
    /// settings.json -> "[1m]" model suffix -> model default -> live current-context overflow bump.
    private func detectClaudeWindow(for transcript: CachedTranscript) -> (window: Int, source: String) {
        let model = transcript.latestModel.lowercased()
        let base = model.hasSuffix("[1m]")
            ? String(model.dropLast(4)).trimmingCharacters(in: .whitespaces)
            : model.trimmingCharacters(in: .whitespaces)

        let settingsMap = loadClaudeSettingsWindows()
        let fromSettings: Int? = settingsMap[base] ?? settingsMap
            .filter { base.hasPrefix($0.key) }
            .max(by: { $0.key.count < $1.key.count })?.value

        var win: Int
        var src: String
        if let w = fromSettings {
            win = w
            src = "settings.json"
        } else if model.hasSuffix("[1m]") || model.contains("-1m") {
            win = 1_000_000
            src = "model [1m]"
        } else {
            win = PricingCatalog.resolve(
                rawModel: model,
                mode: "auto",
                custom: MeterSettings.CustomRates(),
                fallbackId: "claude-opus-5.5"
            ).contextWindow
            src = "mặc định model"
        }

        // Only the context currently in use can raise the detected window (never stale peaks).
        let observed = (transcript.lastContextOverride ?? transcript.steps.last)?.totalContext ?? 0
        if observed > win {
            win = [200_000, 400_000, 1_000_000, 2_000_000].first(where: { $0 >= observed }) ?? observed
            src = "theo context thực tế"
        }
        return (win, src)
    }

    private func stampClaudeWindow(on transcript: CachedTranscript, cacheKey: String) -> CachedTranscript {
        let detected = detectClaudeWindow(for: transcript)
        if transcript.contextWindowOverride == detected.window && transcript.windowSource == detected.source {
            return transcript
        }
        let stamped = CachedTranscript(
            mtimeNs: transcript.mtimeNs,
            fileSize: transcript.fileSize,
            firstUserTitle: transcript.firstUserTitle,
            latestModel: transcript.latestModel,
            steps: transcript.steps,
            contextWindowOverride: detected.window,
            windowSource: detected.source,
            lastContextOverride: transcript.lastContextOverride,
            codexQuota: transcript.codexQuota
        )
        cacheLock.lock()
        if var existing = incrementalCache[cacheKey],
           existing.mtimeNs == stamped.mtimeNs,
           existing.fileSize == stamped.fileSize {
            existing.result = stamped
            incrementalCache[cacheKey] = existing
        }
        cacheLock.unlock()
        return stamped
    }

    private final class ClaudeIncrementalParser: IncrementalTranscriptParser {
        private static let usageNeedle = Data("\"usage\"".utf8)
        private static let summaryNeedle = Data("\"summary\"".utf8)
        private static let customTitleNeedle = Data("\"custom-title\"".utf8)
        private static let userNeedle = Data("\"user\"".utf8)

        private var title = ""
        private var latestModel = ""
        private var orderedIds: [String] = []
        private var stepById: [String: TranscriptStep] = [:]
        private var fallbackCounter = 0

        func feed(line: Data) {
            let hasUsage = line.range(of: Self.usageNeedle) != nil
            let hasTitleHint = !hasUsage && (
                line.range(of: Self.customTitleNeedle) != nil ||
                (title.isEmpty && (line.range(of: Self.summaryNeedle) != nil || line.range(of: Self.userNeedle) != nil))
            )
            if !hasUsage && !hasTitleHint { return }

            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            let type = obj["type"] as? String ?? ""

            if type == "custom-title", let ct = obj["customTitle"] as? String, !ct.isEmpty {
                title = ct.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if type == "summary", title.isEmpty, let sm = obj["summary"] as? String, !sm.isEmpty {
                title = sm.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if type == "user", title.isEmpty, let msg = obj["message"] as? [String: Any], let c = msg["content"] as? String, !c.isEmpty {
                title = DataReader.extractTitle(from: c)
            }

            if hasUsage, let msg = obj["message"] as? [String: Any], let usage = msg["usage"] as? [String: Any] {
                let model = msg["model"] as? String ?? ""
                if model == "<synthetic>" { return }
                if !model.isEmpty { latestModel = model }

                let inTok = (usage["input_tokens"] as? NSNumber)?.intValue ?? 0
                let crTok = (usage["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0
                let outTok = (usage["output_tokens"] as? NSNumber)?.intValue ?? 0
                let cwTotal = (usage["cache_creation_input_tokens"] as? NSNumber)?.intValue ?? 0

                var cw5m = 0
                var cw1h = 0
                if let cc = usage["cache_creation"] as? [String: Any] {
                    cw5m = (cc["ephemeral_5m_input_tokens"] as? NSNumber)?.intValue ?? 0
                    cw1h = (cc["ephemeral_1h_input_tokens"] as? NSNumber)?.intValue ?? 0
                }
                if cw5m == 0 && cw1h == 0 && cwTotal > 0 {
                    cw5m = cwTotal
                }

                if inTok == 0 && cw5m == 0 && cw1h == 0 && crTok == 0 && outTok == 0 { return }

                fallbackCounter += 1
                let mid = (msg["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "cc_\(fallbackCounter)"
                let ts = DataReader.parseIsoDate(obj["timestamp"] as? String)

                if stepById[mid] == nil {
                    orderedIds.append(mid)
                }
                if let prev = stepById[mid] {
                    stepById[mid] = TranscriptStep(
                        stepIndex: prev.stepIndex,
                        createdAt: ts ?? prev.createdAt,
                        model: model.isEmpty ? prev.model : model,
                        inputTokens: max(prev.inputTokens, inTok),
                        cacheWrite5mTokens: max(prev.cacheWrite5mTokens, cw5m),
                        cacheWrite1hTokens: max(prev.cacheWrite1hTokens, cw1h),
                        cacheReadTokens: max(prev.cacheReadTokens, crTok),
                        outputTokens: max(prev.outputTokens, outTok)
                    )
                } else {
                    stepById[mid] = TranscriptStep(
                        stepIndex: orderedIds.count - 1,
                        createdAt: ts,
                        model: model.isEmpty ? latestModel : model,
                        inputTokens: inTok,
                        cacheWrite5mTokens: cw5m,
                        cacheWrite1hTokens: cw1h,
                        cacheReadTokens: crTok,
                        outputTokens: outTok
                    )
                }
            }
        }

        func buildSnapshot(mtimeNs: Int64, fileSize: Int64) -> CachedTranscript {
            CachedTranscript(
                mtimeNs: mtimeNs,
                fileSize: fileSize,
                firstUserTitle: title,
                latestModel: latestModel,
                steps: orderedIds.compactMap { stepById[$0] },
                contextWindowOverride: nil,
                windowSource: "mặc định model",
                lastContextOverride: nil,
                codexQuota: []
            )
        }
    }

    private func parseClaudeJsonlCached(at url: URL) -> CachedTranscript? {
        guard let raw = parseIncremental(at: url, makeParser: { ClaudeIncrementalParser() }) else {
            return nil
        }
        return stampClaudeWindow(on: raw, cacheKey: url.path)
    }

    // MARK: - Codex Desktop & CLI Parser

    private func loadCodexThreadsFromSqlite() -> [CodexThreadMeta] {
        guard let dbStat = fileStat(codexStateDbFile.path) else { return [] }
        let walStat = fileStat(codexStateWalFile.path)
        let key = (dbStat.mtimeNs, dbStat.size, walStat?.mtimeNs ?? 0, walStat?.size ?? 0)

        cacheLock.lock()
        if key == codexThreadsCacheKey && !codexThreadsCache.isEmpty {
            let cached = codexThreadsCache
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        var db: OpaquePointer?
        guard sqlite3_open_v2(codexStateDbFile.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = db else {
            return []
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT id, COALESCE(NULLIF(name, ''), NULLIF(title, ''), ''), COALESCE(rollout_path, ''), COALESCE(cwd, ''), COALESCE(updated_at, 0), COALESCE(originator, '')
        FROM threads
        WHERE archived = 0
        ORDER BY updated_at DESC
        LIMIT 80
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [CodexThreadMeta] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idPtr = sqlite3_column_text(stmt, 0) else { continue }
            let id = String(cString: idPtr)
            let title = sqlite3_column_text(stmt, 1).map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let rolloutPath = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let cwd = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
            let updatedAt = sqlite3_column_int64(stmt, 4)
            let originator = sqlite3_column_text(stmt, 5).map { String(cString: $0) } ?? ""
            if !id.isEmpty {
                rows.append(CodexThreadMeta(id: id, title: title, rolloutPath: rolloutPath, cwd: cwd, updatedAt: updatedAt, originator: originator))
            }
        }

        cacheLock.lock()
        codexThreadsCacheKey = key
        codexThreadsCache = rows
        cacheLock.unlock()
        return rows
    }

    private func loadCodexSessionIndex() -> [String: (title: String, updatedNs: Int64)] {
        guard let content = try? String(contentsOf: codexSessionIndexFile, encoding: .utf8) else { return [:] }
        var map: [String: (title: String, updatedNs: Int64)] = [:]
        for rawLine in content.split(separator: "\n") {
            guard let data = String(rawLine).data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["id"] as? String, !id.isEmpty,
                  let name = obj["thread_name"] as? String
            else { continue }
            let cleanTitle = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanTitle.isEmpty { continue }
            let dt = Self.parseIsoDate(obj["updated_at"] as? String)
            let updatedNs = dt.map { Int64($0.timeIntervalSince1970 * 1_000_000_000) } ?? 0
            if let existing = map[id] {
                if updatedNs >= existing.updatedNs {
                    map[id] = (cleanTitle, updatedNs)
                }
            } else {
                map[id] = (cleanTitle, updatedNs)
            }
        }
        return map
    }

    private func codexThreadId(from url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        if stem.hasPrefix("rollout-"), stem.count > 36 {
            let candidate = String(stem.suffix(36))
            if candidate.filter({ $0 == "-" }).count == 4 {
                return candidate
            }
        }
        return stem
    }

    private func formatEpochResetDate(_ date: Date) -> String {
        let diff = date.timeIntervalSinceNow
        if diff <= 0 { return "sắp reset" }
        let hours = Int(diff) / 3600
        let mins = (Int(diff) % 3600) / 60
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "vi_VN")
        if hours < 24 {
            tf.dateFormat = "HH:mm"
            if hours > 0 { return "còn \(hours)g\(mins)p (\(tf.string(from: date)))" }
            return "còn \(max(1, mins))p (\(tf.string(from: date)))"
        }
        tf.dateFormat = "EEE HH:mm"
        return tf.string(from: date)
    }

    private func formatEpochResetTime(_ epochSec: Double?) -> String {
        guard let epochSec = epochSec, epochSec > 0 else { return "" }
        return formatEpochResetDate(Date(timeIntervalSince1970: epochSec))
    }

    private static func parseCodexRateLimits(_ rl: [String: Any]) -> [QuotaBucket] {
        var buckets: [QuotaBucket] = []
        for slot in ["primary", "secondary"] {
            guard let dict = rl[slot] as? [String: Any] else { continue }
            guard let usedPct = (dict["used_percent"] as? NSNumber)?.doubleValue else { continue }
            let winMin = (dict["window_minutes"] as? NSNumber)?.intValue ?? (slot == "primary" ? 300 : 10080)
            let winLabel: String
            if winMin <= 360 { winLabel = "5 giờ" }
            else if winMin >= 10_000 { winLabel = "Tuần" }
            else { winLabel = "\(max(1, winMin / 60)) giờ" }

            var resetDate: Date? = nil
            var resetStr = ""
            if let epoch = (dict["resets_at"] as? NSNumber)?.doubleValue, epoch > 0 {
                let d = Date(timeIntervalSince1970: epoch)
                resetDate = d
                resetStr = Fmt.countdown(to: d, includeClock: true)
            } else if let iso = dict["resets_at"] as? String {
                let d = Self.parseIsoDate(iso)
                resetDate = d
                resetStr = d.map { Fmt.countdown(to: $0, includeClock: true) } ?? ""
            }

            let remaining = max(0.0, min(100.0, 100.0 - usedPct))
            buckets.append(QuotaBucket(
                id: "Codex-\(slot)",
                groupName: "Codex",
                windowLabel: winLabel,
                remainingPercent: remaining,
                resetText: resetStr,
                resetDate: resetDate
            ))
        }
        return buckets
    }

    private final class CodexIncrementalParser: IncrementalTranscriptParser {
        private static let tokNeedle = Data("\"token_count\"".utf8)
        private static let ctxNeedle = Data("\"turn_context\"".utf8)
        private static let metaNeedle = Data("\"session_meta\"".utf8)
        private static let userNeedle = Data("\"user_message\"".utf8)

        private var cwdTitle = ""
        private var userTitle = ""
        private var latestModel = "gpt-6.2-sol"
        private var contextWindow: Int? = nil
        private var steps: [TranscriptStep] = []
        private var lastContextStep: TranscriptStep? = nil
        private var latestQuota: [QuotaBucket] = []

        private var prevTotalIn = 0
        private var prevTotalCached = 0
        private var prevTotalOut = 0
        private var prevTotalAll = 0

        func feed(line: Data) {
            let hasTok = line.range(of: Self.tokNeedle) != nil
            let hasCtx = !hasTok && line.range(of: Self.ctxNeedle) != nil
            let hasMeta = !hasTok && !hasCtx && cwdTitle.isEmpty && line.range(of: Self.metaNeedle) != nil
            let hasUser = !hasTok && !hasCtx && !hasMeta && userTitle.isEmpty && line.range(of: Self.userNeedle) != nil
            if !hasTok && !hasCtx && !hasMeta && !hasUser { return }

            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            let type = obj["type"] as? String ?? ""
            let payload = obj["payload"] as? [String: Any] ?? [:]

            if type == "session_meta", cwdTitle.isEmpty {
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                    cwdTitle = URL(fileURLWithPath: cwd).lastPathComponent
                }
            } else if type == "turn_context" {
                if let m = payload["model"] as? String, !m.isEmpty {
                    latestModel = m
                }
            } else if type == "event_msg" {
                let pt = payload["type"] as? String ?? ""
                if pt == "user_message", userTitle.isEmpty, let msg = payload["message"] as? String, !msg.isEmpty {
                    userTitle = DataReader.extractTitle(from: msg)
                } else if pt == "token_count" {
                    if let rl = payload["rate_limits"] as? [String: Any] {
                        let parsedQuota = DataReader.parseCodexRateLimits(rl)
                        if !parsedQuota.isEmpty {
                            latestQuota = parsedQuota
                        }
                    }

                    if let info = payload["info"] as? [String: Any] {
                        if let cw = (info["model_context_window"] as? NSNumber)?.intValue, cw > 0 {
                            contextWindow = cw
                        }
                        let ts = DataReader.parseIsoDate(obj["timestamp"] as? String)

                        if let last = info["last_token_usage"] as? [String: Any] {
                            let rawIn = (last["input_tokens"] as? NSNumber)?.intValue ?? 0
                            let cached = (last["cached_input_tokens"] as? NSNumber)?.intValue ?? 0
                            let out = (last["output_tokens"] as? NSNumber)?.intValue ?? 0
                            let tot = (last["total_tokens"] as? NSNumber)?.intValue ?? 0
                            let fresh = max(0, rawIn - cached)
                            if fresh > 0 || cached > 0 || out > 0 {
                                lastContextStep = TranscriptStep(
                                    stepIndex: steps.count,
                                    createdAt: ts,
                                    model: latestModel,
                                    inputTokens: fresh,
                                    cacheWrite5mTokens: 0,
                                    cacheWrite1hTokens: 0,
                                    cacheReadTokens: cached,
                                    outputTokens: out
                                )
                            } else if tot > 0 {
                                lastContextStep = TranscriptStep(
                                    stepIndex: steps.count,
                                    createdAt: ts,
                                    model: latestModel,
                                    inputTokens: tot,
                                    cacheWrite5mTokens: 0,
                                    cacheWrite1hTokens: 0,
                                    cacheReadTokens: 0,
                                    outputTokens: 0
                                )
                            }
                        }

                        if let total = info["total_token_usage"] as? [String: Any] {
                            let curIn = (total["input_tokens"] as? NSNumber)?.intValue ?? 0
                            let curCached = (total["cached_input_tokens"] as? NSNumber)?.intValue ?? 0
                            let curOut = (total["output_tokens"] as? NSNumber)?.intValue ?? 0
                            let curAll = (total["total_tokens"] as? NSNumber)?.intValue ?? 0

                            if curIn > 0 || curCached > 0 || curOut > 0 {
                                let curFresh = max(0, curIn - curCached)
                                let prevFresh = max(0, prevTotalIn - prevTotalCached)
                                let dFresh = curIn >= prevTotalIn ? max(0, curFresh - prevFresh) : curFresh
                                let dCached = curCached >= prevTotalCached ? (curCached - prevTotalCached) : curCached
                                let dOut = curOut >= prevTotalOut ? (curOut - prevTotalOut) : curOut
                                if dFresh > 0 || dCached > 0 || dOut > 0 {
                                    steps.append(TranscriptStep(
                                        stepIndex: steps.count,
                                        createdAt: ts,
                                        model: latestModel,
                                        inputTokens: dFresh,
                                        cacheWrite5mTokens: 0,
                                        cacheWrite1hTokens: 0,
                                        cacheReadTokens: dCached,
                                        outputTokens: dOut
                                    ))
                                }
                                prevTotalIn = curIn
                                prevTotalCached = curCached
                                prevTotalOut = curOut
                                prevTotalAll = curAll
                            } else if curAll > 0 {
                                let dAll = curAll >= prevTotalAll ? (curAll - prevTotalAll) : curAll
                                if dAll > 0 {
                                    steps.append(TranscriptStep(
                                        stepIndex: steps.count,
                                        createdAt: ts,
                                        model: latestModel,
                                        inputTokens: dAll,
                                        cacheWrite5mTokens: 0,
                                        cacheWrite1hTokens: 0,
                                        cacheReadTokens: 0,
                                        outputTokens: 0
                                    ))
                                }
                                prevTotalAll = curAll
                            }
                        }
                    }
                }
            }
        }

        func buildSnapshot(mtimeNs: Int64, fileSize: Int64) -> CachedTranscript {
            let finalTitle = !userTitle.isEmpty ? userTitle : cwdTitle
            return CachedTranscript(
                mtimeNs: mtimeNs,
                fileSize: fileSize,
                firstUserTitle: finalTitle,
                latestModel: latestModel,
                steps: steps,
                contextWindowOverride: contextWindow,
                windowSource: contextWindow != nil ? "log phiên" : "mặc định model",
                lastContextOverride: lastContextStep,
                codexQuota: latestQuota
            )
        }
    }

    private func parseCodexJsonlCached(at url: URL) -> CachedTranscript? {
        parseIncremental(at: url, makeParser: { CodexIncrementalParser() })
    }

    // MARK: - Aggregation & Snapshot Builders

    private func computeUsageSummaryCached(cacheId: String, transcripts: [CachedTranscript], settings: MeterSettings, fallbackModelId: String) -> LocalUsageSummary {
        var xorSig: Int64 = 0
        var sumSig: Int64 = 0
        for t in transcripts {
            let sig = t.mtimeNs ^ (t.fileSize &* 1_000_003)
            xorSig ^= sig
            sumSig = sumSig &+ sig
        }
        let bucket30s = Int(Date().timeIntervalSince1970 / 30.0)
        let key = "\(cacheId)|\(transcripts.count)|\(xorSig)|\(sumSig)|\(bucket30s)|\(settings.claudeContextWindow)|\(PricingCatalog.revision)|\(fallbackModelId)"

        cacheLock.lock()
        let hit = usageSummaryCache[cacheId]
        cacheLock.unlock()
        if let hit = hit, hit.key == key {
            return hit.summary
        }

        let computed = computeUsageSummary(from: transcripts, settings: settings, fallbackModelId: fallbackModelId)
        cacheLock.lock()
        usageSummaryCache[cacheId] = (key, computed)
        cacheLock.unlock()
        return computed
    }

    /// End of the active fixed 5-hour usage block (built from the last 48h of message timestamps).
    private static func fixedBlockEnd(stamps: [Date], now: Date) -> Date? {
        guard !stamps.isEmpty else { return nil }
        let sorted = stamps.sorted()
        var blockEnd: Date? = nil
        for t in sorted {
            if let cur = blockEnd {
                if t >= cur {
                    blockEnd = t.addingTimeInterval(5 * 3600)
                }
            } else {
                blockEnd = t.addingTimeInterval(5 * 3600)
            }
        }
        if let end = blockEnd, end > now {
            return end
        }
        return nil
    }

    private func computeUsageSummary(from transcripts: [CachedTranscript], settings: MeterSettings, fallbackModelId: String) -> LocalUsageSummary {
        let now = Date()
        let cutoff5h = now.addingTimeInterval(-5 * 3600)
        let cutoff48h = now.addingTimeInterval(-48 * 3600)
        let startOfToday = Calendar.current.startOfDay(for: now)
        let cutoff7d = now.addingTimeInterval(-7 * 86400)
        let cutoff30d = now.addingTimeInterval(-30 * 86400)

        var c5 = (0, 0, 0.0)
        var stamps48h: [Date] = []
        var cToday = (0, 0, 0.0)
        var c7 = (0, 0, 0.0)
        var c30 = (0, 0, 0.0)
        var cAll = (0, 0, 0.0)
        var modelMap7d: [String: (label: String, tokens: Int, usd: Double)] = [:]

        for cached in transcripts {
            for s in cached.steps {
                let p = PricingCatalog.resolve(rawModel: s.model, mode: "auto", custom: settings.customRates, fallbackId: fallbackModelId)
                let c = PricingCatalog.stepCost(s, pricing: p)
                let usd = c.inUsd + c.cwUsd + c.crUsd + c.outUsd
                let tok = s.totalContext

                cAll = (cAll.0 + 1, cAll.1 + tok, cAll.2 + usd)
                if let dt = s.createdAt {
                    if dt >= cutoff30d { c30 = (c30.0 + 1, c30.1 + tok, c30.2 + usd) }
                    if dt >= cutoff7d {
                        c7 = (c7.0 + 1, c7.1 + tok, c7.2 + usd)
                        let prev = modelMap7d[p.id] ?? (p.label, 0, 0.0)
                        modelMap7d[p.id] = (p.label, prev.tokens + tok, prev.usd + usd)
                    }
                    if dt >= startOfToday { cToday = (cToday.0 + 1, cToday.1 + tok, cToday.2 + usd) }
                    if dt >= cutoff5h { c5 = (c5.0 + 1, c5.1 + tok, c5.2 + usd) }
                    if dt >= cutoff48h { stamps48h.append(dt) }
                }
            }
        }

        let byModel7d = modelMap7d
            .map { ModelUsageRow(id: $0.key, label: $0.value.label, tokens: $0.value.tokens, usd: $0.value.usd) }
            .sorted { $0.usd > $1.usd }

        return LocalUsageSummary(
            last5h: UsageBucketStats(calls: c5.0, tokens: c5.1, usd: c5.2),
            today: UsageBucketStats(calls: cToday.0, tokens: cToday.1, usd: cToday.2),
            last7d: UsageBucketStats(calls: c7.0, tokens: c7.1, usd: c7.2),
            last30d: UsageBucketStats(calls: c30.0, tokens: c30.1, usd: c30.2),
            allTime: UsageBucketStats(calls: cAll.0, tokens: cAll.1, usd: cAll.2),
            sessionCount: transcripts.count,
            byModel7d: byModel7d,
            window5hResetAt: Self.fixedBlockEnd(stamps: stamps48h, now: now)
        )
    }

    private func finalizeSnapshot(
        convId: String,
        mode: FrontmostMode,
        sourceLabel: String,
        title: String,
        rawModel: String,
        cached: CachedTranscript,
        summaries: [ConversationSummary],
        usageSummary: LocalUsageSummary,
        previewModelId: String?,
        settings: MeterSettings,
        fallbackModelId: String,
        codexQuota: [QuotaBucket]? = nil
    ) -> ContextSnapshot {
        let effectiveRaw = !rawModel.isEmpty ? rawModel : cached.latestModel
        let autoPricing = PricingCatalog.resolve(rawModel: effectiveRaw, mode: "auto", custom: settings.customRates, fallbackId: fallbackModelId)
        let isSimulating = (previewModelId != nil)
        let activeMode = previewModelId ?? settings.pricingMode
        let pricing = PricingCatalog.resolve(rawModel: effectiveRaw, mode: activeMode, custom: settings.customRates, fallbackId: fallbackModelId)
        let usePerStepAuto = (activeMode == "auto")

        let totals = PricingCatalog.computeTotals(
            steps: cached.steps,
            overridePricing: pricing,
            perStepAuto: usePerStepAuto,
            customRates: settings.customRates,
            fallbackId: fallbackModelId
        )
        let totalUsd = totals.inUsd + totals.cwUsd + totals.crUsd + totals.outUsd

        var sessionModelMap: [String: (label: String, calls: Int, tokens: Int, usd: Double)] = [:]
        for s in cached.steps {
            let p = PricingCatalog.resolve(rawModel: s.model, mode: "auto", custom: settings.customRates, fallbackId: fallbackModelId)
            let c = PricingCatalog.stepCost(s, pricing: p)
            let stepUsd = c.inUsd + c.cwUsd + c.crUsd + c.outUsd
            let prev = sessionModelMap[p.id] ?? (p.label, 0, 0, 0.0)
            sessionModelMap[p.id] = (p.label, prev.calls + 1, prev.tokens + s.totalContext, prev.usd + stepUsd)
        }
        let sumUsd = sessionModelMap.values.reduce(0.0) { $0 + $1.usd }
        let sumCalls = max(1, cached.steps.count)
        let sessionByModel: [SessionModelRow] = sessionModelMap.map { key, v in
            let share = sumUsd > 0 ? (v.usd / sumUsd) * 100.0 : (Double(v.calls) / Double(sumCalls)) * 100.0
            return SessionModelRow(
                id: key,
                label: v.label,
                calls: v.calls,
                tokens: v.tokens,
                usd: v.usd,
                sharePercent: share
            )
        }.sorted {
            if $0.usd != $1.usd { return $0.usd > $1.usd }
            return $0.calls > $1.calls
        }

        let lastStep = cached.lastContextOverride ?? cached.steps.last
        let currentCtx = lastStep?.totalContext ?? 0
        let effectiveContextWindow = (isSimulating || activeMode != "auto")
            ? pricing.contextWindow
            : (cached.contextWindowOverride ?? pricing.contextWindow)
        let pct = min(100.0, (Double(currentCtx) / Double(max(1, effectiveContextWindow))) * 100.0)

        let r = PricingCatalog.stepRates(pricing, promptTokens: currentCtx)
        let oneTurnUncached = (Double(currentCtx) / 1_000_000.0) * r.inRate + (1_000.0 / 1_000_000.0) * r.outRate
        let hasCacheWrite = (lastStep?.cacheWriteTotal ?? 0) > 0 || pricing.cacheWrite1h > pricing.input
        let missRate = hasCacheWrite ? r.cw1h : r.inRate
        let oneTurnCached = (Double(currentCtx) * 0.9 / 1_000_000.0) * r.cacheRead
            + (Double(currentCtx) * 0.1 / 1_000_000.0) * missRate
            + (1_000.0 / 1_000_000.0) * r.outRate

        var compIds: [String]
        switch mode {
        case .claudeDesktop: compIds = PricingCatalog.claudeCompareIds
        case .codexDesktop: compIds = PricingCatalog.codexCompareIds
        case .antigravity, .terminalOrEditor: compIds = PricingCatalog.agyCompareIds
        }
        if !compIds.contains(autoPricing.id) { compIds.insert(autoPricing.id, at: 0) }
        let comparisons: [ModelComparison] = compIds.compactMap { cid in
            guard let m = PricingCatalog.all.first(where: { $0.id == cid }) else { return nil }
            let t = PricingCatalog.computeTotals(
                steps: cached.steps,
                overridePricing: m,
                perStepAuto: false,
                customRates: settings.customRates,
                fallbackId: fallbackModelId
            )
            let sum = t.inUsd + t.cwUsd + t.crUsd + t.outUsd
            return ModelComparison(
                id: m.id,
                label: m.label,
                provider: m.provider,
                totalUsd: sum,
                totalVnd: sum * settings.usdToVnd,
                isAuto: m.id == autoPricing.id,
                isSelected: m.id == pricing.id
            )
        }

        let now = Date()
        let rawCodexQuota = codexQuota ?? cached.codexQuota
        let effectiveCodexQuota: [QuotaBucket] = rawCodexQuota.map { b in
            if b.windowLabel == "5 giờ", let rd = b.resetDate, rd <= now {
                if let w5 = usageSummary.window5hResetAt, w5 > now {
                    return QuotaBucket(
                        id: b.id,
                        groupName: b.groupName,
                        windowLabel: b.windowLabel,
                        remainingPercent: usageSummary.last5h.calls == 0 ? 100.0 : b.remainingPercent,
                        resetText: Fmt.countdown(to: w5, includeClock: true),
                        resetDate: w5
                    )
                }
                return QuotaBucket(
                    id: b.id,
                    groupName: b.groupName,
                    windowLabel: b.windowLabel,
                    remainingPercent: 100.0,
                    resetText: "chưa kích hoạt",
                    resetDate: nil
                )
            }
            if let rd = b.resetDate, rd <= now, now.timeIntervalSince(rd) > 3600 {
                return QuotaBucket(
                    id: b.id,
                    groupName: b.groupName,
                    windowLabel: b.windowLabel,
                    remainingPercent: 100.0,
                    resetText: "chưa kích hoạt",
                    resetDate: nil
                )
            }
            return b
        }

        return ContextSnapshot(
            conversationId: convId,
            mode: mode,
            sourceLabel: sourceLabel,
            title: title,
            rawModel: effectiveRaw,
            pricing: pricing,
            autoModelId: autoPricing.id,
            isPerStepAuto: usePerStepAuto,
            isSimulating: isSimulating,
            usdToVnd: settings.usdToVnd,
            currentContextTokens: currentCtx,
            contextWindow: effectiveContextWindow,
            windowSource: cached.contextWindowOverride != nil ? cached.windowSource : "mặc định model",
            contextPercent: pct,
            lastInputTokens: lastStep?.inputTokens ?? 0,
            lastCacheWriteTokens: lastStep?.cacheWriteTotal ?? 0,
            lastCacheTokens: lastStep?.cacheReadTokens ?? 0,
            lastOutputTokens: lastStep?.outputTokens ?? 0,
            totalInputTokens: cached.steps.reduce(0) { $0 + $1.inputTokens },
            totalCacheWriteTokens: cached.steps.reduce(0) { $0 + $1.cacheWriteTotal },
            totalCacheTokens: cached.steps.reduce(0) { $0 + $1.cacheReadTokens },
            totalOutputTokens: cached.steps.reduce(0) { $0 + $1.outputTokens },
            calls: cached.steps.count,
            inputUsd: totals.inUsd,
            cacheWriteUsd: totals.cwUsd,
            cacheUsd: totals.crUsd,
            outputUsd: totals.outUsd,
            totalUsd: totalUsd,
            cacheSavingsUsd: totals.savedUsd,
            oneTurnCachedUsd: oneTurnCached,
            oneTurnUncachedUsd: oneTurnUncached,
            comparisons: comparisons,
            sessionByModel: sessionByModel,
            codexQuota: effectiveCodexQuota,
            recent: summaries,
            usage: usageSummary
        )
    }

    func sessionWatchDirectories() -> [URL] {
        let fm = FileManager.default
        var dirs: [URL] = []
        var seen = Set<String>()
        func addIfDir(_ url: URL) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue, !seen.contains(url.path) {
                seen.insert(url.path)
                dirs.append(url)
            }
        }

        for r in annotationRoots { addIfDir(r) }
        addIfDir(home.appendingPathComponent(".claude"))
        try? fm.createDirectory(at: appSupportRoot, withIntermediateDirectories: true)
        addIfDir(appSupportRoot)
        addIfDir(home.appendingPathComponent(".codex"))
        addIfDir(home.appendingPathComponent(".codex/thread-writer-locks"))

        addIfDir(desktopSessionsRoot)
        if let topSubs = try? fm.contentsOfDirectory(at: desktopSessionsRoot, includingPropertiesForKeys: nil) {
            for sub in topSubs {
                addIfDir(sub)
                if let nested = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil) {
                    for leaf in nested { addIfDir(leaf) }
                }
            }
        }
        return Array(dirs.prefix(32))
    }

    func buildAntigravitySnapshot(pinnedConversationId: String?, previewModelId: String?, settings: MeterSettings) -> ContextSnapshot? {
        let fm = FileManager.default
        let annotations = loadAnnotations()
        var candidates: [(id: String, url: URL, transcriptNs: Int64, sortNs: Int64)] = []

        for root in brainRoots {
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for dir in items {
                let tUrl = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                if let st = fileStat(tUrl.path), st.size > 0 {
                    let id = dir.lastPathComponent
                    let ann = annotations[id]
                    let sortNs = max(ann?.mtimeNs ?? 0, st.mtimeNs)
                    candidates.append((id, tUrl, st.mtimeNs, sortNs))
                }
            }
        }

        candidates.sort { $0.sortNs > $1.sortNs }
        let top = Array(candidates.prefix(12))

        let candidateIds = Set(candidates.map(\.id))
        let latestViewedId: String? = annotations
            .filter { candidateIds.contains($0.key) }
            .max(by: { a, b in
                if a.value.viewNs != b.value.viewNs { return a.value.viewNs < b.value.viewNs }
                return a.value.mtimeNs < b.value.mtimeNs
            })?.key

        var summaries: [ConversationSummary] = []
        var parsedMap: [String: (title: String, cached: CachedTranscript)] = [:]

        for item in top {
            if let cached = parseAntigravityTranscriptCached(at: item.url) {
                let officialTitle = annotations[item.id]?.title
                let displayTitle = (officialTitle?.isEmpty == false ? officialTitle! : (cached.firstUserTitle.isEmpty ? "Phiên \(item.id.prefix(8))" : cached.firstUserTitle))
                parsedMap[item.id] = (displayTitle, cached)
                let lastCtx = cached.steps.last?.totalContext ?? 0
                summaries.append(ConversationSummary(
                    id: item.id,
                    sourceLabel: "Antigravity",
                    title: displayTitle,
                    transcriptPath: item.url.path,
                    latestModel: cached.latestModel,
                    currentContextTokens: lastCtx,
                    calls: cached.steps.count
                ))
            }
        }

        let allCached = candidates.compactMap { parsedMap[$0.id]?.cached ?? parseAntigravityTranscriptCached(at: $0.url) }
        let usageSummary = computeUsageSummaryCached(cacheId: "agy", transcripts: allCached, settings: settings, fallbackModelId: "gemini-3.1-pro")

        var targetId = pinnedConversationId
        if let tid = targetId, parsedMap[tid] == nil { targetId = nil }
        if targetId == nil, let viewed = latestViewedId, parsedMap[viewed] != nil {
            targetId = viewed
        }
        if targetId == nil { targetId = summaries.first?.id }
        guard let convId = targetId, let entry = parsedMap[convId] else { return nil }

        return finalizeSnapshot(
            convId: convId,
            mode: .antigravity,
            sourceLabel: "Antigravity",
            title: entry.title,
            rawModel: entry.cached.latestModel,
            cached: entry.cached,
            summaries: summaries,
            usageSummary: usageSummary,
            previewModelId: previewModelId,
            settings: settings,
            fallbackModelId: "gemini-3.1-pro"
        )
    }

    func buildClaudeDesktopSnapshot(pinnedConversationId: String?, previewModelId: String?, settings: MeterSettings, windowTitleHint: String = "") -> ContextSnapshot? {
        let fm = FileManager.default
        let desktopMeta = loadDesktopSessionMetadata()
        var jsonlFiles: [(id: String, url: URL, mtimeNs: Int64, focusMs: Int64)] = []

        if let projDirs = try? fm.contentsOfDirectory(at: claudeProjectsRoot, includingPropertiesForKeys: nil) {
            for projDir in projDirs {
                guard let files = try? fm.contentsOfDirectory(at: projDir, includingPropertiesForKeys: nil) else { continue }
                for file in files where file.pathExtension == "jsonl" {
                    let sid = file.deletingPathExtension().lastPathComponent
                    guard let st = fileStat(file.path), st.size > 0 else { continue }
                    let meta = desktopMeta[sid]
                    let focusMs = meta?.lastFocusedAtMs ?? (st.mtimeNs / 1_000_000)
                    jsonlFiles.append((sid, file, st.mtimeNs, focusMs))
                }
            }
        }

        jsonlFiles.sort { a, b in
            if a.focusMs != b.focusMs { return a.focusMs > b.focusMs }
            return a.mtimeNs > b.mtimeNs
        }

        let topForPicker = Array(jsonlFiles.prefix(15))
        let topForUsage = Array(jsonlFiles.prefix(40))

        var summaries: [ConversationSummary] = []
        var parsedMap: [String: (title: String, cached: CachedTranscript)] = [:]

        for item in topForPicker {
            if let cached = parseClaudeJsonlCached(at: item.url), !cached.steps.isEmpty {
                let metaTitle = desktopMeta[item.id]?.title ?? ""
                let displayTitle = !metaTitle.isEmpty ? metaTitle : (!cached.firstUserTitle.isEmpty ? cached.firstUserTitle : "Phiên \(item.id.prefix(8))")
                parsedMap[item.id] = (displayTitle, cached)
                let lastCtx = cached.steps.last?.totalContext ?? 0
                summaries.append(ConversationSummary(
                    id: item.id,
                    sourceLabel: "Claude",
                    title: displayTitle,
                    transcriptPath: item.url.path,
                    latestModel: cached.latestModel,
                    currentContextTokens: lastCtx,
                    calls: cached.steps.count
                ))
            }
        }

        let usageTranscripts = topForUsage.compactMap { parsedMap[$0.id]?.cached ?? parseClaudeJsonlCached(at: $0.url) }
        let usageSummary = computeUsageSummaryCached(cacheId: "claude", transcripts: usageTranscripts, settings: settings, fallbackModelId: "claude-opus-5.5")

        var targetId = pinnedConversationId
        if let tid = targetId, parsedMap[tid] == nil { targetId = nil }
        if targetId == nil {
            let want = Self.normalizeTitle(windowTitleHint)
            if !want.isEmpty {
                targetId = summaries.first(where: { Self.normalizeTitle($0.title) == want })?.id
            }
        }
        if targetId == nil { targetId = summaries.first?.id }
        guard let sid = targetId, let entry = parsedMap[sid] else { return nil }

        let rawModel = !entry.cached.latestModel.isEmpty ? entry.cached.latestModel : (desktopMeta[sid]?.model ?? "claude-opus-5-5")

        return finalizeSnapshot(
            convId: sid,
            mode: .claudeDesktop,
            sourceLabel: "Claude",
            title: entry.title,
            rawModel: rawModel,
            cached: entry.cached,
            summaries: summaries,
            usageSummary: usageSummary,
            previewModelId: previewModelId,
            settings: settings,
            fallbackModelId: "claude-opus-5.5"
        )
    }

    /// Extract thread id from a Codex desktop route like "/local/<id>".
    private static func routeThreadId(from route: String) -> String? {
        guard route.hasPrefix("/local/") else { return nil }
        let rest = route.dropFirst("/local/".count)
        let id = rest.prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" })
        return id.isEmpty ? nil : String(id)
    }

    /// Reads the thread currently open on screen in Codex Desktop (`desktop-last-route-v1`).
    private func loadCodexActiveRouteThreadId() -> String? {
        guard let dbStat = fileStat(codexGlobalStateFile.path) else { return nil }
        let walStat = fileStat(codexGlobalStateWalFile.path)
        let key: (Int64, Int64, Int64, Int64) = (dbStat.mtimeNs, dbStat.size, walStat?.mtimeNs ?? 0, walStat?.size ?? 0)

        cacheLock.lock()
        if let cachedKey = codexRouteCache.stat, cachedKey == key {
            let cachedId = codexRouteCache.threadId
            cacheLock.unlock()
            return cachedId
        }
        cacheLock.unlock()

        var db: OpaquePointer?
        guard sqlite3_open_v2(codexGlobalStateFile.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = db else {
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = "SELECT key, value FROM settings WHERE key IN ('desktop-last-route-v1', 'client-thread-bindings-v1')"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        var rawValues: [String: [String: Any]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let kPtr = sqlite3_column_text(stmt, 0),
                  let vPtr = sqlite3_column_text(stmt, 1) else { continue }
            let k = String(cString: kPtr)
            let vStr = String(cString: vPtr)
            if let data = vStr.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                rawValues[k] = obj
            }
        }

        var resolved: String? = nil
        if let routeStr = rawValues["desktop-last-route-v1"]?["route"] as? String,
           let rawId = Self.routeThreadId(from: routeStr) {
            if let bindings = rawValues["client-thread-bindings-v1"],
               let mapped = bindings[rawId] as? String, !mapped.isEmpty {
                resolved = mapped
            } else {
                resolved = rawId
            }
        }

        cacheLock.lock()
        codexRouteCache = (key, resolved)
        cacheLock.unlock()
        return resolved
    }

    /// Thread ids Codex Desktop currently holds open (`~/.codex/thread-writer-locks/<id>.lock`), newest first.
    private func loadCodexOpenThreadLocks() -> [String] {
        let dir = home.appendingPathComponent(".codex/thread-writer-locks")
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        var locks: [(mtimeNs: Int64, id: String)] = []
        for file in files where file.pathExtension == "lock" {
            let id = file.deletingPathExtension().lastPathComponent
            if id.isEmpty || id.hasPrefix(".") { continue }
            let mtime = fileStat(file.path)?.mtimeNs ?? 0
            locks.append((mtime, id))
        }
        locks.sort { $0.mtimeNs > $1.mtimeNs }
        return locks.map(\.id)
    }

    func buildCodexDesktopSnapshot(pinnedConversationId: String?, previewModelId: String?, settings: MeterSettings, windowTitleHint: String = "") -> ContextSnapshot? {
        let fm = FileManager.default
        let sessionIndex = loadCodexSessionIndex()
        let sqliteThreads = loadCodexThreadsFromSqlite()
        let sqliteTitlesById = Dictionary(uniqueKeysWithValues: sqliteThreads.map { ($0.id, $0.title) })
        var codexFiles: [(id: String, titleHint: String, url: URL, sortKey: Int64)] = []
        var seenIds = Set<String>()

        for t in sqliteThreads where !t.rolloutPath.isEmpty {
            let url = URL(fileURLWithPath: t.rolloutPath)
            if let st = fileStat(url.path), st.size > 0 {
                let sortKey = max(t.updatedAt * 1_000_000_000, st.mtimeNs)
                codexFiles.append((t.id, t.title, url, sortKey))
                seenIds.insert(t.id)
            }
        }

        if codexFiles.isEmpty {
            if let enumCodex = fm.enumerator(at: codexSessionsRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for case let url as URL in enumCodex where url.pathExtension == "jsonl" {
                    if let st = fileStat(url.path), st.size > 0 {
                        let sid = codexThreadId(from: url)
                        if !seenIds.contains(sid) {
                            codexFiles.append((sid, "", url, st.mtimeNs))
                            seenIds.insert(sid)
                        }
                    }
                }
            }
            codexFiles.sort { $0.sortKey > $1.sortKey }
        }

        let routeId = loadCodexActiveRouteThreadId()
        let openLocks = loadCodexOpenThreadLocks()
        let openLockSet = Set(openLocks)
        let metaById = Dictionary(uniqueKeysWithValues: sqliteThreads.map { ($0.id, $0) })
        let selectedCodex = codexFiles.enumerated().compactMap { idx, item in
            (idx < 40 || item.id == routeId || openLockSet.contains(item.id)) ? item : nil
        }
        var summaries: [ConversationSummary] = []
        var parsedMap: [String: (title: String, cached: CachedTranscript)] = [:]
        var usageTranscripts: [CachedTranscript] = []
        var latestFallbackQuota: [QuotaBucket] = []

        for item in selectedCodex {
            guard let cached = parseCodexJsonlCached(at: item.url) else { continue }
            if !cached.codexQuota.isEmpty && latestFallbackQuota.isEmpty {
                latestFallbackQuota = cached.codexQuota
            }
            guard !cached.steps.isEmpty else { continue }
            usageTranscripts.append(cached)

            if summaries.count < 15 || item.id == routeId || openLockSet.contains(item.id) {
                let sqlTitle = !item.titleHint.isEmpty ? item.titleHint : (sqliteTitlesById[item.id] ?? "")
                let indexedTitle = sessionIndex[item.id]?.title ?? ""
                let displayTitle = !sqlTitle.isEmpty
                    ? sqlTitle
                    : (!indexedTitle.isEmpty ? indexedTitle : (!cached.firstUserTitle.isEmpty ? cached.firstUserTitle : "Codex \(item.id.prefix(8))"))
                parsedMap[item.id] = (displayTitle, cached)
                if summaries.count < 15 {
                    let lastCtx = (cached.lastContextOverride ?? cached.steps.last)?.totalContext ?? 0
                    summaries.append(ConversationSummary(
                        id: item.id,
                        sourceLabel: "Codex",
                        title: displayTitle,
                        transcriptPath: item.url.path,
                        latestModel: cached.latestModel,
                        currentContextTokens: lastCtx,
                        calls: cached.steps.count
                    ))
                }
            }
        }

        let usageSummary = computeUsageSummaryCached(cacheId: "codex", transcripts: usageTranscripts, settings: settings, fallbackModelId: "gpt-6.2-sol")

        var targetId = pinnedConversationId
        if let tid = targetId, parsedMap[tid] == nil { targetId = nil }
        if targetId == nil {
            let want = Self.normalizeTitle(windowTitleHint)
            if !want.isEmpty {
                targetId = summaries.first(where: { Self.normalizeTitle($0.title) == want })?.id
            }
        }
        if targetId == nil, let rid = routeId, parsedMap[rid] != nil { targetId = rid }
        if targetId == nil {
            targetId = openLocks.first(where: { parsedMap[$0] != nil })
        }
        if targetId == nil {
            targetId = summaries.first(where: { metaById[$0.id]?.fromDesktop == true })?.id
        }
        if targetId == nil { targetId = summaries.first?.id }
        guard let sid = targetId, let entry = parsedMap[sid] else { return nil }

        let activeQuota = entry.cached.codexQuota.isEmpty ? latestFallbackQuota : entry.cached.codexQuota

        return finalizeSnapshot(
            convId: sid,
            mode: .codexDesktop,
            sourceLabel: "Codex",
            title: entry.title,
            rawModel: entry.cached.latestModel,
            cached: entry.cached,
            summaries: summaries,
            usageSummary: usageSummary,
            previewModelId: previewModelId,
            settings: settings,
            fallbackModelId: "gpt-6.2-sol",
            codexQuota: activeQuota
        )
    }

    func buildTerminalAgentSnapshot(pinnedConversationId: String?, previewModelId: String?, settings: MeterSettings, windowTitleHint: String = "") -> ContextSnapshot? {
        let fm = FileManager.default
        enum AgentKind { case agyCli, claudeCode, codex }
        struct Candidate {
            let id: String
            let kind: AgentKind
            let sourceLabel: String
            let tag: String
            let url: URL
            let mtimeNs: Int64
        }

        var agyItems: [Candidate] = []
        if let dirs = try? fm.contentsOfDirectory(at: agyCliBrainRoot, includingPropertiesForKeys: nil) {
            for dir in dirs {
                let tUrl = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                if let st = fileStat(tUrl.path), st.size > 0 {
                    agyItems.append(Candidate(
                        id: "agy:\(dir.lastPathComponent)",
                        kind: .agyCli,
                        sourceLabel: "AGY CLI",
                        tag: "[AGY CLI]",
                        url: tUrl,
                        mtimeNs: st.mtimeNs
                    ))
                }
            }
        }
        agyItems.sort { $0.mtimeNs > $1.mtimeNs }

        var claudeItems: [Candidate] = []
        if let projDirs = try? fm.contentsOfDirectory(at: claudeProjectsRoot, includingPropertiesForKeys: nil) {
            for projDir in projDirs {
                guard let files = try? fm.contentsOfDirectory(at: projDir, includingPropertiesForKeys: nil) else { continue }
                for file in files where file.pathExtension == "jsonl" {
                    if let st = fileStat(file.path), st.size > 0 {
                        let sid = file.deletingPathExtension().lastPathComponent
                        claudeItems.append(Candidate(
                            id: "cc:\(sid)",
                            kind: .claudeCode,
                            sourceLabel: "Claude Code",
                            tag: "[Claude]",
                            url: file,
                            mtimeNs: st.mtimeNs
                        ))
                    }
                }
            }
        }
        claudeItems.sort { $0.mtimeNs > $1.mtimeNs }

        var codexItems: [Candidate] = []
        if let enumCodex = fm.enumerator(at: codexSessionsRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let url as URL in enumCodex where url.pathExtension == "jsonl" {
                if let st = fileStat(url.path), st.size > 0 {
                    let sid = codexThreadId(from: url)
                    codexItems.append(Candidate(
                        id: "codex:\(sid)",
                        kind: .codex,
                        sourceLabel: "Codex",
                        tag: "[Codex]",
                        url: url,
                        mtimeNs: st.mtimeNs
                    ))
                }
            }
        }
        codexItems.sort { $0.mtimeNs > $1.mtimeNs }

        let combined = (Array(agyItems.prefix(12)) + Array(claudeItems.prefix(12)) + Array(codexItems.prefix(12)))
            .sorted { $0.mtimeNs > $1.mtimeNs }

        let desktopMeta = loadDesktopSessionMetadata()
        let codexIndex = loadCodexSessionIndex()
        let sqliteCodexTitles = Dictionary(uniqueKeysWithValues: loadCodexThreadsFromSqlite().map { ($0.id, $0.title) })
        var summaries: [ConversationSummary] = []
        var parsedMap: [String: (sourceLabel: String, title: String, fallbackId: String, cached: CachedTranscript)] = [:]
        var usageTranscripts: [CachedTranscript] = []
        var latestCodexFallbackQuota: [QuotaBucket] = []

        for item in combined {
            let parsed: CachedTranscript?
            let fallbackId: String
            switch item.kind {
            case .agyCli:
                parsed = parseAntigravityTranscriptCached(at: item.url)
                fallbackId = "gemini-3.1-pro"
            case .claudeCode:
                parsed = parseClaudeJsonlCached(at: item.url)
                fallbackId = "claude-opus-5.5"
            case .codex:
                parsed = parseCodexJsonlCached(at: item.url)
                fallbackId = "gpt-6.2-sol"
            }
            if item.kind == .codex, let c = parsed, !c.codexQuota.isEmpty, latestCodexFallbackQuota.isEmpty {
                latestCodexFallbackQuota = c.codexQuota
            }
            guard let cached = parsed, !cached.steps.isEmpty else { continue }
            usageTranscripts.append(cached)

            let rawId = item.id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? item.id
            let fallbackName = "Phiên \(rawId.prefix(8))"
            let baseTitle: String
            if item.kind == .claudeCode, let t = desktopMeta[rawId]?.title, !t.isEmpty {
                baseTitle = t
            } else if item.kind == .codex, let t = sqliteCodexTitles[rawId], !t.isEmpty {
                baseTitle = t
            } else if item.kind == .codex, let t = codexIndex[rawId]?.title, !t.isEmpty {
                baseTitle = t
            } else if !cached.firstUserTitle.isEmpty {
                baseTitle = cached.firstUserTitle
            } else {
                baseTitle = fallbackName
            }

            parsedMap[item.id] = (item.sourceLabel, baseTitle, fallbackId, cached)
            let lastCtx = (cached.lastContextOverride ?? cached.steps.last)?.totalContext ?? 0
            summaries.append(ConversationSummary(
                id: item.id,
                sourceLabel: item.sourceLabel,
                title: "\(item.tag) \(baseTitle)",
                transcriptPath: item.url.path,
                latestModel: cached.latestModel,
                currentContextTokens: lastCtx,
                calls: cached.steps.count
            ))
        }

        let usageSummary = computeUsageSummaryCached(cacheId: "terminal", transcripts: usageTranscripts, settings: settings, fallbackModelId: "gemini-3.1-pro")

        var targetId = pinnedConversationId
        if let tid = targetId, parsedMap[tid] == nil { targetId = nil }
        if targetId == nil {
            targetId = resolveActiveTerminalTargetId(
                parsedMap: parsedMap,
                summaries: summaries,
                codexThreads: loadCodexThreadsFromSqlite()
            )
        }
        if targetId == nil {
            let want = Self.normalizeTitle(windowTitleHint)
            if !want.isEmpty {
                targetId = summaries.first(where: { conv in
                    guard let entry = parsedMap[conv.id] else { return false }
                    return Self.normalizeTitle(entry.title) == want
                })?.id
            }
        }
        if targetId == nil { targetId = summaries.first?.id }
        guard let convId = targetId, let entry = parsedMap[convId] else { return nil }

        return finalizeSnapshot(
            convId: convId,
            mode: .terminalOrEditor,
            sourceLabel: entry.sourceLabel,
            title: entry.title,
            rawModel: entry.cached.latestModel,
            cached: entry.cached,
            summaries: summaries,
            usageSummary: usageSummary,
            previewModelId: previewModelId,
            settings: settings,
            fallbackModelId: entry.fallbackId,
            codexQuota: (entry.sourceLabel == "Codex") ? (entry.cached.codexQuota.isEmpty ? latestCodexFallbackQuota : entry.cached.codexQuota) : []
        )
    }

    // MARK: - Active VS Code Terminal Tab Matching

    private struct ActiveTerminalState: Decodable {
        let pid: Int?
        let name: String?
        let cwd: String?
        let workspace: String?
        let updatedAt: Double?
    }

    private func loadActiveTerminalState() -> ActiveTerminalState? {
        guard let data = try? Data(contentsOf: activeTerminalFile),
              let state = try? JSONDecoder().decode(ActiveTerminalState.self, from: data) else {
            return nil
        }
        return state
    }

    private func loadClaudeCliSessionPidMap() -> [Int: String] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: claudeCliSessionsRoot, includingPropertiesForKeys: nil) else {
            return [:]
        }
        var map: [Int: String] = [:]
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (obj["pid"] as? NSNumber)?.intValue,
                  let sid = obj["sessionId"] as? String, !sid.isEmpty else { continue }
            map[pid] = sid
        }
        return map
    }

    private func descendantProcesses(of rootPid: Int) -> [(pid: Int, cmd: String)] {
        cacheLock.lock()
        if let cached = processTreeCache,
           cached.rootPid == rootPid,
           Date().timeIntervalSince(cached.fetchedAt) < 1.2 {
            cacheLock.unlock()
            return cached.descendants
        }
        cacheLock.unlock()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-eo", "pid=,ppid=,args="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return []
        }

        // Đọc hết ống TRƯỚC khi đợi ps thoát: đầu ra > 64KB sẽ làm ps kẹt nếu không ai đọc.
        var killed = false
        let killer = DispatchWorkItem { if proc.isRunning { killed = true; proc.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3.0, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        killer.cancel()
        if killed { return [] }
        guard let text = String(data: data, encoding: .utf8) else { return [] }

        var childrenByParent: [Int: [(pid: Int, cmd: String)]] = [:]
        var selfCmd: String?
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 3,
                  let pid = Int(parts[0]),
                  let ppid = Int(parts[1]) else { continue }
            let cmd = String(parts[2])
            if pid == rootPid { selfCmd = cmd }
            childrenByParent[ppid, default: []].append((pid, cmd))
        }

        var result: [(pid: Int, cmd: String)] = []
        if let sc = selfCmd {
            result.append((rootPid, sc))
        }
        var queue = [rootPid]
        var visited: Set<Int> = [rootPid]
        while !queue.isEmpty {
            let cur = queue.removeFirst()
            for child in childrenByParent[cur] ?? [] where !visited.contains(child.pid) {
                visited.insert(child.pid)
                result.append(child)
                queue.append(child.pid)
            }
        }

        cacheLock.lock()
        processTreeCache = (Date(), rootPid, result)
        cacheLock.unlock()
        return result
    }

    private func claudeProjectSlug(for path: String) -> String {
        path.replacingOccurrences(of: "/", with: "-")
    }

    private func resolveActiveTerminalTargetId(
        parsedMap: [String: (sourceLabel: String, title: String, fallbackId: String, cached: CachedTranscript)],
        summaries: [ConversationSummary],
        codexThreads: [CodexThreadMeta]
    ) -> String? {
        guard let term = loadActiveTerminalState() else { return nil }

        let descendants: [(pid: Int, cmd: String)]
        if let pid = term.pid, pid > 0 {
            descendants = descendantProcesses(of: pid)
        } else {
            descendants = []
        }

        // 1. Exact PID match against ~/.claude/sessions/<pid>.json
        if !descendants.isEmpty {
            let pidToSessionId = loadClaudeCliSessionPidMap()
            for proc in descendants.reversed() {
                if let sid = pidToSessionId[proc.pid] {
                    let key = "cc:\(sid)"
                    if parsedMap[key] != nil {
                        return key
                    }
                }
            }
        }

        // 2. Detect CLI tool running in the active terminal tab (or by tab title)
        let cmdTexts = descendants.map { $0.cmd.lowercased() }
        let termName = (term.name ?? "").lowercased()
        let detectedPrefix: String?
        if cmdTexts.contains(where: { $0.contains("claude") }) || termName.contains("claude") {
            detectedPrefix = "cc:"
        } else if cmdTexts.contains(where: { $0.contains("codex") }) || termName.contains("codex") {
            detectedPrefix = "codex:"
        } else if cmdTexts.contains(where: { $0.contains("antigravity") || $0.contains("agy") })
            || termName.contains("agy") || termName.contains("antigravity") {
            detectedPrefix = "agy:"
        } else {
            detectedPrefix = nil
        }

        let dirHint = (term.cwd?.isEmpty == false ? term.cwd : term.workspace) ?? ""
        let pool: [ConversationSummary]
        if let prefix = detectedPrefix {
            let filtered = summaries.filter { $0.id.hasPrefix(prefix) }
            pool = filtered.isEmpty ? summaries : filtered
        } else {
            pool = summaries
        }

        if !dirHint.isEmpty {
            let slug = claudeProjectSlug(for: dirHint)
            if let hit = pool.first(where: { $0.id.hasPrefix("cc:") && $0.transcriptPath.contains(slug) }) {
                return hit.id
            }
            let codexIdByCwdMatch = Set(codexThreads.filter { $0.cwd == dirHint }.map { "codex:\($0.id)" })
            if !codexIdByCwdMatch.isEmpty, let hit = pool.first(where: { codexIdByCwdMatch.contains($0.id) }) {
                return hit.id
            }
        }

        if detectedPrefix != nil {
            return pool.first?.id
        }
        return nil
    }

    // MARK: - Official Antigravity CLI Quota Sync (`agy usage --json`)

    func findAgyBinary() -> String? {
        let candidates = [
            home.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            home.appendingPathComponent(".gemini/antigravity/bin/agy").path,
            "/Applications/Antigravity.app/Contents/Resources/app/bin/agy",
        ]
        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    private func formatResetTime(_ iso: String?) -> String {
        guard let iso = iso, !iso.isEmpty, !iso.hasPrefix("1970-01-01") else { return "chưa kích hoạt" }
        guard let date = Self.parseIsoDate(iso) else { return "" }
        let diff = date.timeIntervalSinceNow
        if diff <= 0 { return "sắp reset" }
        let hours = Int(diff) / 3600
        let mins = (Int(diff) % 3600) / 60
        let tf = DateFormatter()
        tf.locale = Locale(identifier: "vi_VN")
        if hours < 24 {
            tf.dateFormat = "HH:mm"
            if hours > 0 { return "còn \(hours)g\(mins)p (\(tf.string(from: date)))" }
            return "còn \(max(1, mins))p (\(tf.string(from: date)))"
        }
        tf.dateFormat = "EEE HH:mm"
        return tf.string(from: date)
    }

    func fetchAccountQuota() -> QuotaStatus {
        guard let agyPath = findAgyBinary() else {
            return .cliNotInstalled
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: agyPath)
        proc.arguments = ["usage", "--json"]
        var env = ProcessInfo.processInfo.environment
        let basePath = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "\(home.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(basePath)"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return .error("Không chạy được agy CLI")
        }

        let deadline = Date().addingTimeInterval(8.0)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
            return .error("agy usage timeout")
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .error("Cần đăng nhập agy (chạy `agy` trong Terminal)")
        }

        var buckets: [QuotaBucket] = []
        let commandDict = obj["command"] as? [String: Any]
        let dataDict = (commandDict?["data"] as? [String: Any]) ?? (obj["data"] as? [String: Any]) ?? obj
        if let groups = dataDict["groups"] as? [[String: Any]] {
            for g in groups {
                let rawGroup = g["name"] as? String ?? "Models"
                let shortGroup: String
                if rawGroup.lowercased().contains("gemini") { shortGroup = "Gemini" }
                else if rawGroup.lowercased().contains("claude") { shortGroup = "Claude / GPT" }
                else { shortGroup = rawGroup }

                let gBuckets = g["buckets"] as? [[String: Any]] ?? []
                var groupItems: [QuotaBucket] = []
                for b in gBuckets {
                    let bid = b["id"] as? String ?? UUID().uuidString
                    let rawWin = (b["window"] as? String ?? bid).uppercased()
                    let winLabel: String
                    if rawWin.contains("5H") { winLabel = "5 giờ" }
                    else if rawWin.contains("WEEK") { winLabel = "Tuần" }
                    else if rawWin.contains("DAY") { winLabel = "Ngày" }
                    else { winLabel = b["window"] as? String ?? bid }
                    let fracNum = (b["remaining_fraction"] as? NSNumber) ?? (b["remainingFraction"] as? NSNumber)
                    let frac = fracNum?.doubleValue ?? 0.0
                    let pct = max(0, min(100, frac * 100.0))
                    let resetIso = b["reset_time"] as? String ?? b["resetTime"] as? String
                    let resetDate: Date? = {
                        guard let iso = resetIso, !iso.isEmpty, !iso.hasPrefix("1970-01-01") else { return nil }
                        return Self.parseIsoDate(iso)
                    }()
                    let reset = formatResetTime(resetIso)
                    groupItems.append(QuotaBucket(
                        id: "\(shortGroup)-\(bid)",
                        groupName: shortGroup,
                        windowLabel: winLabel,
                        remainingPercent: pct,
                        resetText: reset,
                        resetDate: resetDate
                    ))
                }
                groupItems.sort { a, b in
                    let rankA = a.windowLabel == "5 giờ" ? 0 : (a.windowLabel == "Tuần" ? 1 : 2)
                    let rankB = b.windowLabel == "5 giờ" ? 0 : (b.windowLabel == "Tuần" ? 1 : 2)
                    return rankA < rankB
                }
                buckets.append(contentsOf: groupItems)
            }
        }

        if buckets.isEmpty {
            return .error("Chưa có dữ liệu quota từ agy")
        }
        return .loaded(buckets, Date())
    }

    // MARK: - Live USD -> VND Exchange Rate

    func fetchLiveUsdToVnd(completion: @escaping (Double?) -> Void) {
        let endpoints = [
            "https://open.er-api.com/v6/latest/USD",
            "https://api.exchangerate-api.com/v4/latest/USD",
        ]
        tryFetchRate(endpoints: endpoints, index: 0, completion: completion)
    }

    private func tryFetchRate(endpoints: [String], index: Int, completion: @escaping (Double?) -> Void) {
        guard index < endpoints.count, let url = URL(string: endpoints[index]) else {
            completion(nil)
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 6.0)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            if let data = data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rates = obj["rates"] as? [String: Any],
               let vndNum = rates["VND"] as? NSNumber {
                let rate = vndNum.doubleValue
                if rate >= 15_000 && rate <= 40_000 {
                    completion(rate.rounded())
                    return
                }
            }
            self?.tryFetchRate(endpoints: endpoints, index: index + 1, completion: completion)
        }.resume()
    }

    // MARK: - Live Remote Model Pricing Sync (OpenRouter + LiteLLM fallback)

    private struct RemoteRateSample {
        let input: Double
        let cacheWrite: Double?
        let cacheRead: Double?
        let output: Double
        let contextWindow: Int?
        let longInput: Double?
        let longCacheRead: Double?
        let longOutput: Double?
    }

    private static let remotePricingAliases: [String: [String]] = [
        "gemini-4-neon": ["google/gemini-4-neon", "gemini-4-neon"],
        "gemini-4-carbon": ["google/gemini-4-carbon", "gemini-4-carbon"],
        "gemini-4-hydrogen": ["google/gemini-4-hydrogen", "gemini-4-hydrogen"],
        "gemini-3.1-pro": [
            "google/gemini-3.1-pro-preview", "google/gemini-3.1-pro", "google/gemini-2.5-pro",
            "gemini-3.1-pro-preview", "gemini-3.1-pro", "gemini-2.5-pro",
        ],
        "gemini-3.8-flash": [
            "google/gemini-3.8-flash", "google/gemini-3-flash-preview", "google/gemini-2.5-flash",
            "gemini-3.8-flash", "gemini-3-flash-preview", "gemini-2.5-flash",
        ],
        "gemini-3.5-flash-lite": ["google/gemini-2.5-flash-lite", "gemini-2.5-flash-lite"],
        "claude-opus-5.5": ["anthropic/claude-opus-5.5", "claude-opus-5-5", "claude-opus-5.5"],
        "claude-sonnet-5.5": ["anthropic/claude-sonnet-5.5", "claude-sonnet-5-5", "claude-sonnet-5.5"],
        "claude-haiku-5.5": ["anthropic/claude-haiku-5.5", "claude-haiku-5-5", "claude-haiku-5.5"],
        "claude-opus-4.6": [
            "anthropic/claude-opus-4.6", "anthropic/claude-opus-4.5",
            "claude-opus-4-6", "claude-opus-4-5",
        ],
        "claude-sonnet-4.6": [
            "anthropic/claude-sonnet-4.6", "anthropic/claude-sonnet-4.5",
            "claude-sonnet-4-6", "claude-sonnet-4-5",
        ],
        "claude-haiku-4.5": ["anthropic/claude-haiku-4.5", "claude-haiku-4-5"],
        "gpt-6.2-astra": ["openai/gpt-6.2-astra", "gpt-6.2-astra"],
        "gpt-6.2-sol": ["openai/gpt-6.2-sol", "gpt-6.2-sol"],
        "gpt-5-codex": [
            "openai/gpt-5-codex", "openai/gpt-5.3-codex", "openai/gpt-5",
            "gpt-5-codex", "gpt-5.3-codex", "gpt-5",
        ],
        "gpt-mini": ["openai/gpt-5-mini", "openai/o4-mini", "gpt-5-mini", "o4-mini"],
        "gpt-codex": ["openai/o3", "o3"],
    ]

    private static func perMillion(_ raw: Any?) -> Double? {
        let tokenPrice: Double?
        if let num = raw as? NSNumber {
            tokenPrice = num.doubleValue
        } else if let str = raw as? String {
            tokenPrice = Double(str.trimmingCharacters(in: .whitespaces))
        } else {
            tokenPrice = nil
        }
        guard let p = tokenPrice, p.isFinite, p >= 0 else { return nil }
        let perM = p * 1_000_000.0
        return (perM * 10_000.0).rounded() / 10_000.0
    }

    private func buildRemoteOverrides(from samples: [String: RemoteRateSample]) -> [ModelPricing] {
        var result: [ModelPricing] = []
        for base in PricingCatalog.builtIn {
            guard let aliases = Self.remotePricingAliases[base.id] else { continue }
            guard let hit = aliases.compactMap({ samples[$0] }).first else { continue }
            guard hit.input > 0, hit.input <= 200.0, hit.output > 0, hit.output <= 1000.0 else { continue }

            let crRatio = base.input > 0 ? (base.cacheRead / base.input) : 0.1
            let cacheRead: Double
            if let r = hit.cacheRead, r >= 0, r <= hit.input {
                cacheRead = r
            } else {
                cacheRead = ((hit.input * crRatio) * 10_000.0).rounded() / 10_000.0
            }

            let cacheWrite5m: Double
            let cacheWrite1h: Double
            if let cw = hit.cacheWrite, cw > hit.input, cw <= hit.input * 3.0 {
                cacheWrite5m = cw
                cacheWrite1h = base.provider == "Anthropic" ? max(cw * 1.6, hit.input * 2.0) : cw
            } else if base.provider == "Anthropic" {
                cacheWrite5m = ((hit.input * 1.25) * 10_000.0).rounded() / 10_000.0
                cacheWrite1h = ((hit.input * 2.0) * 10_000.0).rounded() / 10_000.0
            } else {
                cacheWrite5m = hit.input
                cacheWrite1h = hit.input
            }

            let ctx: Int
            if let rc = hit.contextWindow, rc >= 32_000, rc <= 2_000_000 {
                ctx = max(base.contextWindow, rc)
            } else {
                ctx = base.contextWindow
            }

            let longTh = base.longContextThreshold ?? (hit.longInput != nil ? 200_000 : nil)
            let longIn = hit.longInput ?? base.longInput
            let longCr = hit.longCacheRead ?? base.longCacheRead
            let longOut = hit.longOutput ?? base.longOutput

            result.append(ModelPricing(
                id: base.id,
                label: base.label,
                provider: base.provider,
                matchers: base.matchers,
                contextWindow: ctx,
                input: hit.input,
                cacheWrite5m: cacheWrite5m,
                cacheWrite1h: cacheWrite1h,
                cacheRead: cacheRead,
                output: hit.output,
                longContextThreshold: longTh,
                longInput: longIn,
                longCacheRead: longCr,
                longOutput: longOut
            ))
        }
        return result
    }

    private func saveRemotePricingCache(source: String, models: [ModelPricing]) -> Date {
        let now = Date()
        let cache = RemotePricingCache(source: source, updatedAt: now, models: models)
        try? FileManager.default.createDirectory(at: appSupportRoot, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(cache) {
            try? data.write(to: remotePricingFile, options: .atomic)
        }
        let rKey = fileStatKey(for: remotePricingFile)
        cacheLock.lock()
        remotePricingStatKey = rKey
        cacheLock.unlock()
        PricingCatalog.applyRemoteOverrides(models)
        return now
    }

    func fetchRemotePricing(completion: @escaping ((source: String, updatedAt: Date, count: Int)?) -> Void) {
        guard let orUrl = URL(string: "https://openrouter.ai/api/v1/models") else {
            fetchLiteLLMPricing(completion: completion)
            return
        }
        var req = URLRequest(url: orUrl, timeoutInterval: 10.0)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self = self else { return }
            if let data = data,
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let items = root["data"] as? [[String: Any]] {
                var samples: [String: RemoteRateSample] = [:]
                for item in items {
                    guard let id = item["id"] as? String,
                          let pricing = item["pricing"] as? [String: Any],
                          let inRate = Self.perMillion(pricing["prompt"]),
                          let outRate = Self.perMillion(pricing["completion"]) else { continue }
                    let ctx = (item["context_length"] as? NSNumber)?.intValue
                    let cacheRead = Self.perMillion(pricing["input_cache_read"])
                    let cacheWrite = Self.perMillion(pricing["input_cache_write"])
                    samples[id.lowercased()] = RemoteRateSample(
                        input: inRate,
                        cacheWrite: cacheWrite,
                        cacheRead: cacheRead,
                        output: outRate,
                        contextWindow: ctx,
                        longInput: nil,
                        longCacheRead: nil,
                        longOutput: nil
                    )
                }
                let matched = self.buildRemoteOverrides(from: samples)
                if !matched.isEmpty {
                    let now = self.saveRemotePricingCache(source: "OpenRouter", models: matched)
                    completion(("OpenRouter", now, matched.count))
                    return
                }
            }
            self.fetchLiteLLMPricing(completion: completion)
        }.resume()
    }

    private func fetchLiteLLMPricing(completion: @escaping ((source: String, updatedAt: Date, count: Int)?) -> Void) {
        guard let url = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json") else {
            completion(nil)
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 12.0)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self = self else { return }
            guard let data = data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(nil)
                return
            }
            var samples: [String: RemoteRateSample] = [:]
            for (rawKey, rawVal) in root {
                guard let info = rawVal as? [String: Any],
                      let inRate = Self.perMillion(info["input_cost_per_token"]),
                      let outRate = Self.perMillion(info["output_cost_per_token"]) else { continue }
                let ctx = (info["max_input_tokens"] as? NSNumber)?.intValue
                    ?? (info["max_tokens"] as? NSNumber)?.intValue
                let cacheRead = Self.perMillion(info["cache_read_input_token_cost"])
                let cacheWrite = Self.perMillion(info["cache_creation_input_token_cost"])
                let longIn = Self.perMillion(info["input_cost_per_token_above_200k_tokens"])
                let longCr = Self.perMillion(info["cache_read_input_token_cost_above_200k_tokens"])
                let longOut = Self.perMillion(info["output_cost_per_token_above_200k_tokens"])
                samples[rawKey.lowercased()] = RemoteRateSample(
                    input: inRate,
                    cacheWrite: cacheWrite,
                    cacheRead: cacheRead,
                    output: outRate,
                    contextWindow: ctx,
                    longInput: longIn,
                    longCacheRead: longCr,
                    longOutput: longOut
                )
            }
            let matched = self.buildRemoteOverrides(from: samples)
            guard !matched.isEmpty else {
                completion(nil)
                return
            }
            let now = self.saveRemotePricingCache(source: "LiteLLM", models: matched)
            completion(("LiteLLM", now, matched.count))
        }.resume()
    }
}
