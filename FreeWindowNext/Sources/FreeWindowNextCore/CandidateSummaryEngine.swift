import Foundation

/// Origin of a compact two-part candidate presentation (`displayTitle` + `displaySummary`).
public enum CandidateSummarySource: String, Codable, Equatable, Sendable {
    case deterministic = "deterministic"
    case llmCached = "llm_cached"
}

/// Compact two-part task presentation:
/// - `title`: strict <= 5 visual units (<= 5 CJK chars or equivalent short mixed phrase), object-focused
/// - `summary`: plain telegraphic 12-22 unit description preserving entities, versions, acronyms & explicit times
public struct CandidateCompactSummary: Codable, Equatable, Sendable {
    public let title: String
    public let summary: String
    public let source: CandidateSummarySource

    public init(
        title: String,
        summary: String,
        source: CandidateSummarySource = .deterministic
    ) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = source
    }

    /// Canonical single-line form used when promoting a recommendation into Today's Checklist ("短标题：短介绍").
    public var formattedLine: String {
        if summary.isEmpty {
            return title
        }
        return "\(title)：\(summary)"
    }
}

/// Pure, zero-I/O deterministic Layer-1 task summarizer plus strict validator & JSON parser for Layer-2 LLM output.
/// Design principle: "去废话、留实体、禁泛指改写" — preserve concrete feature/module/experiment names,
/// English acronyms, version numbers, and explicit deadlines/times while stripping bureaucratic filler & pure name notes.
public enum CandidateSummaryEngine {
    public static let maxTitleUnits: Int = 5
    public static let maxSummaryUnits: Int = 22
    /// Incremented whenever summarization rules or LLM prompts materially change so stale caches auto-invalidate.
    public static let currentPromptVersion: Int = 2

    private static let trailingPunctuationSet = CharacterSet(
        charactersIn: "。！？；，、.,!?;:：—-–·•~～/\\|"
    ).union(.whitespacesAndNewlines)

    private static let leadingConnectorWords: [String] = [
        "关于", "针对", "对于", "有关", "相关的", "相关", "以及", "并且", "并", "与", "和", "及",
        "的", "问题", "事项", "事宜", "任务", "工作", "一下", "进行", "开展", "本周安排"
    ]

    /// Bureaucratic / empty filler verbs stripped from opening phrases (non-substantive actions).
    private static let leadingFillerVerbs: [String] = [
        "需要尽快", "需要及时", "尽快协助", "请协助", "协助完成", "协助跟进", "跟进确认", "跟进推进",
        "安排并推进", "安排推进", "安排跟进", "协调推进", "协调确认", "联系确认", "沟通确认",
        "同步确认", "核对确认", "确认并跟进", "本周安排", "本周跟进", "本周推进",
        "需要", "尽快", "务必", "及时", "协助", "帮忙", "请",
        "安排", "跟进", "推进", "进行", "开展", "落实", "推动", "对接", "约一下", "约"
    ]

    /// Mildly informative verbs that may be stripped from the opening only when the remaining phrase is substantive.
    private static let secondaryOpeningVerbs: [String] = [
        "确认", "核对", "参加", "参与", "协调", "同步", "处理", "完成", "整理", "准备", "联系", "沟通", "讨论", "梳理"
    ]

    /// Bureaucratic filler words purged inside summaries ("去官话").
    private static let summaryBureaucraticWords: [String] = [
        "本周安排", "相关事宜", "相关事项", "相关工作", "相关问题", "相关项", "改动项",
        "事宜", "事项", "进行", "开展", "安排", "跟进", "推进", "相关", "一下"
    ]

    /// Generic vague abstractions that LLM must NEVER invent when absent from the raw title.
    private static let forbiddenGenericAbstractions: [String] = [
        "新版本", "新方案", "改动项", "相关项", "本周安排", "相关事宜", "相关事项", "相关工作", "各项事宜"
    ]

    private static let titleTrailingStopSuffixes: [String] = [
        "相关事项", "相关工作", "相关问题", "相关进度", "相关事宜",
        "事项", "事宜", "工作", "问题", "任务", "进度", "相关", "的"
    ]

    private static let genericProjectNames: Set<String> = [
        "default", "general", "misc", "inbox", "other", "todo", "tasks", "work", "personal",
        "默认", "常规", "杂项", "其他", "其它", "工作", "日常", "待办", "收件箱"
    ]

    private static let common2CharHeads: Set<String> = [
        "支付", "网关", "性能", "接口", "权限", "数据", "版本", "发版", "发布", "监控",
        "告警", "安全", "登录", "鉴权", "架构", "缓存", "日志", "检索", "搜索", "推荐",
        "模型", "评测", "实验", "埋点", "报表", "对账", "账单", "订单", "用户", "客户",
        "前端", "后端", "服务", "集群", "部署", "构建", "测试", "压测", "回归", "修复",
        "缺陷", "文档", "周报", "月报", "复盘", "排期", "需求", "方案", "评审", "立项",
        "招聘", "面试", "培训", "同步", "例会", "桌面", "窗口", "看板", "规则", "任务",
        "语音", "会议", "邮件", "日程", "合规", "审计", "成本", "配额", "限流", "降级",
        "回滚", "灰度", "切流", "扩容", "备份", "清理", "重构", "升级", "迁移", "接入"
    ]

    private static let common2CharTails: Set<String> = [
        "优化", "联调", "评审", "发布", "发版", "治理", "排查", "修复", "重构", "升级",
        "迁移", "对账", "告警", "测试", "压测", "验收", "排期", "方案", "文档", "复盘",
        "总结", "规范", "演练", "接入", "清理", "改造", "设计", "开发", "上线", "部署",
        "监控", "鉴权", "网关", "缓存", "权限", "实验", "评测", "报表", "看板", "规则",
        "同步", "例会", "周报", "立项", "调研", "限流", "降级", "回滚", "灰度", "架构", "切流"
    ]

    private static let concreteActionTails: [String] = [
        "切流", "发版", "发布", "上线", "灰度", "回滚", "联调", "评审", "验收", "排查",
        "修复", "优化", "治理", "迁移", "升级", "重构", "压测", "对账", "扩容", "降级",
        "接入", "演练", "复盘", "排期", "测试", "部署", "清理"
    ]

    /// Pure status / role words commonly found inside low-information parenthetical notes.
    private static let lowInfoParenMarkers: Set<String> = [
        "待确认", "确认中", "进行中", "已完成", "待跟进", "跟进中", "待安排", "待定",
        "抄送", "负责人", "对接人", "同学", "老师", "老板", "同步", "知会", "已通知", "暂定"
    ]

    /// Common Chinese surnames used strictly to detect pure-name parenthetical notes like `(张三、李四)`.
    private static let commonChineseSurnames: Set<Character> = Set(
        "赵钱孙李周吴郑王冯陈褚卫蒋沈韩杨朱秦尤许何吕施张孔曹严华金魏陶姜戚谢邹喻柏水窦章云苏潘葛奚范彭郎鲁韦昌马苗凤花方俞任袁柳鲍史唐费廉岑薛雷贺倪汤滕殷罗毕郝邬安常乐于时傅皮卞齐康伍余元卜顾孟平黄和穆萧尹姚邵湛汪祁毛禹狄米贝明臧计伏成戴谈宋茅庞熊纪舒屈项祝董梁杜阮蓝闵席季麻强贾路娄危江童颜郭梅盛林刁钟徐邱骆高夏蔡田樊胡凌霍虞万支柯昝管卢莫经房裘缪干解应宗丁宣贲邓郁单杭洪包诸左石崔吉钮龚程嵇邢滑裴陆荣翁荀羊於惠甄曲家封芮羿储靳汲邴糜松井段富巫乌焦巴弓牧隗山谷车侯宓蓬全郗班仰秋仲伊宫宁仇栾暴甘钭厉戎祖武符刘景詹束龙叶幸司韶郜黎蓟薄印宿白怀蒲邰从鄂索咸籍赖卓蔺屠蒙池乔阴鬱胥能苍双闻莘党翟谭贡劳逄姬申扶堵冉宰郦雍郤璩桑桂濮牛寿通边扈燕冀郏浦尚农温别庄晏柴瞿阎充慕连茹习宦艾鱼容向古易慎戈廖庾终暨居衡步都耿满弘匡国文寇广禄阙东欧殳沃利蔚越夔隆师巩厍聂晁勾敖融冷訾辛阚那简饶空曾毋沙乜养鞠须丰巢关蒯相查后荆红游竺权逯盖益桓公"
    )

    /// Domain/feature keywords that indicate a parenthetical note carries real identifying context and MUST be preserved.
    private static let entityParenSignals: [String] = [
        "实验", "灰度", "版本", "模块", "接口", "方案", "服务", "引擎", "模型", "策略",
        "通道", "网关", "看板", "规则", "任务", "集群", "环境", "压测", "回滚", "切流",
        "发布", "上线", "迁移", "改造", "优化", "联调", "评审", "验收", "报表", "埋点",
        "指标", "测试", "回归", "脚本", "配置", "权限", "鉴权", "缓存", "搜索", "推荐",
        "v1", "v2", "v3", "v4", "v5", "ab", "exp", "sdk", "api", "ios", "mac", "web", "app", "pr", "ci"
    ]

    // Precompiled regexes (zero per-call allocation)
    private static let parensRegex = try! NSRegularExpression(
        pattern: #"[（(]([^（）()]{1,48})[）)]"#,
        options: []
    )
    private static let priorityTagBracketsRegex = try! NSRegularExpression(
        pattern: #"[【\[](?:P[0-3]|紧急|高优|重要|加急|本周|今日|待办|WIP|TODO|FYI|同步|\d{4}|\d{1,2}[-/.]\d{1,2})[】\]]"#,
        options: [.caseInsensitive]
    )
    private static let mentionRegex = try! NSRegularExpression(
        pattern: #"(?:^|\s)@[\p{L}\p{N}_\-]{1,20}"#,
        options: []
    )
    /// Only strips standalone log-date prefixes like `2026-12-28 ` or `12/28 ` at the very beginning;
    /// preserves actionable deadlines/times like `明天 20:00` or `周三前`.
    private static let leadingLogDateRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?)|(?:\d{1,2}[-/.]\d{1,2})(?=\s)|(?:\d{4})(?=\s))\s*[：:、,，\-–—]?\s*"#,
        options: []
    )
    private static let versionTokenRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])[vV]?\d+\.\d+(?:\.\d+)?(?![A-Za-z0-9])"#,
        options: []
    )
    private static let explicitTimeRegex = try! NSRegularExpression(
        pattern: #"(?:\d{1,2}:\d{2}|(?:今天|今日|明天|后天|今晚|明早|本周[一二三四五六日天]?|下周[一二三四五六日天]?|周[一二三四五六日天])(?:\s*\d{1,2}[:点时]\d{0,2}|前|上午|下午|晚上)?|\d{1,2}月\d{1,2}日?前?)"#,
        options: []
    )
    private static let acronymTokenRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])(?:[A-Z]{2,6}|[A-Za-z]{1,6}\d+(?:\.\d+)?|iOS|macOS|gRPC|GraphQL|OAuth|SDK|API|RPC|SQL|LLM|AB|QA|CI/CD|PR)(?![A-Za-z0-9])"#,
        options: []
    )
    private static let asciiPersonHandleRegex = try! NSRegularExpression(
        pattern: #"^[a-z][a-z0-9._-]{1,18}$"#,
        options: []
    )
    private static let multiSpaceRegex = try! NSRegularExpression(
        pattern: #"\s{2,}"#,
        options: []
    )
    private static let markdownFenceRegex = try! NSRegularExpression(
        pattern: #"```(?:json)?\s*([\s\S]*?)```"#,
        options: [.caseInsensitive]
    )

    /// Computes visual display units:
    /// - Each CJK / full-width character counts as `1` unit.
    /// - Each contiguous ASCII word/token counts as `ceil(len / 2.0)` units
    ///   (e.g. `PR` = 1, `API` = 2, `2.4` = 2, `20:00` = 3).
    /// - Whitespace adds `0` units.
    public static func displayUnits(_ text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }

        var units = 0
        var asciiRun = 0

        func flushASCII() {
            if asciiRun > 0 {
                units += (asciiRun + 1) / 2
                asciiRun = 0
            }
        }

        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                flushASCII()
                continue
            }
            if scalar.isASCII {
                asciiRun += 1
            } else {
                flushASCII()
                units += 1
            }
        }
        flushASCII()
        return units
    }

    public static func isValidCompactTitle(_ title: String) -> Bool {
        let cleaned = cleanTitleFragment(title)
        guard !cleaned.isEmpty else { return false }
        return displayUnits(cleaned) <= maxTitleUnits
    }

    /// Deterministic cross-process 64-bit FNV-1a hash key for persistent local summary caching.
    public static func stableHash(title: String, nextStep: String? = nil) -> String {
        let normTitle = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normNext = (nextStep ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let combined = "\(normTitle)|\(normNext)"
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in combined.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }

    /// Layer-1 zero-latency deterministic summarizer ("去废话、留实体、禁泛指改写").
    public static func summarizeDeterministic(
        rawTitle: String,
        nextStep: String? = nil,
        project: String? = nil
    ) -> CandidateCompactSummary {
        let cleanedOriginal = preprocessRawText(rawTitle)
        let cleanedNextStep = nextStep.map { preprocessRawText($0) } ?? ""

        guard !cleanedOriginal.isEmpty else {
            return CandidateCompactSummary(title: "待办事项", summary: "", source: .deterministic)
        }

        // Fast path: already compact (<= 5 units) with no separator
        if splitByExplicitSeparator(cleanedOriginal) == nil && displayUnits(cleanedOriginal) <= maxTitleUnits {
            let shortTitle = cleanTitleFragment(cleanedOriginal)
            let summaryFromNext = buildCleanSummary(
                candidateText: cleanedNextStep,
                titleToAvoidRepeating: shortTitle
            )
            return CandidateCompactSummary(
                title: shortTitle.isEmpty ? cleanedOriginal : shortTitle,
                summary: summaryFromNext,
                source: .deterministic
            )
        }

        // Path A: Existing explicit separator ("短标题：短介绍", "标题 - 介绍", "标题｜介绍")
        if let split = splitByExplicitSeparator(cleanedOriginal) {
            let rawHead = cleanTitleFragment(split.head)
            let rawTail = split.tail.trimmingCharacters(in: .whitespacesAndNewlines)

            if !rawHead.isEmpty && displayUnits(rawHead) <= maxTitleUnits {
                let summary = buildCleanSummary(
                    candidateText: rawTail.isEmpty ? cleanedNextStep : rawTail,
                    titleToAvoidRepeating: rawHead
                )
                return CandidateCompactSummary(title: rawHead, summary: summary, source: .deterministic)
            }

            let strippedHead = cleanTitleFragment(stripTitleTrailingStopwords(stripLeadingFillerVerbs(rawHead).remainder))
            if !strippedHead.isEmpty && displayUnits(strippedHead) <= maxTitleUnits {
                let mergedTail = rawTail.isEmpty ? cleanedNextStep : rawTail
                let summary = buildCleanSummary(
                    candidateText: mergedTail,
                    titleToAvoidRepeating: strippedHead
                )
                return CandidateCompactSummary(title: strippedHead, summary: summary, source: .deterministic)
            }
        }

        // Path B: Natural long sentence -> purge empty bureaucratic openers, keep concrete entities/versions/times
        let stripped = stripLeadingFillerVerbs(cleanedOriginal)
        let working = stripped.remainder.isEmpty ? cleanedOriginal : stripped.remainder

        let extracted = extractHeadAndRemainder(from: working, fallbackProject: project)
        var title = cleanTitleFragment(extracted.head)
        var remainder = extracted.remainder

        // Guarantee strict <= 5 units even on pathological input
        if title.isEmpty || displayUnits(title) > maxTitleUnits {
            title = trimToMaxUnits(title.isEmpty ? working : title, maxUnits: maxTitleUnits, preferWordBoundary: true)
            title = cleanTitleFragment(title)
            if title.isEmpty {
                title = trimToMaxUnits(cleanedOriginal, maxUnits: maxTitleUnits, preferWordBoundary: false)
            }
            remainder = stripLeadingTitleOverlap(from: working, title: title)
        }

        // Re-attach concise substantive action verb (like "核对"/"同步"/"排查") if stripped and helpful
        if let verb = stripped.removedCoreAction,
           !remainder.isEmpty,
           !remainder.hasPrefix(verb),
           !title.contains(verb),
           displayUnits(verb + remainder) <= maxSummaryUnits,
           !startsWithActionVerb(remainder) {
            remainder = "\(verb)\(remainder)"
        }

        var summary = buildCleanSummary(candidateText: remainder, titleToAvoidRepeating: title)
        if summary.isEmpty || displayUnits(summary) < 3 {
            let nextSummary = buildCleanSummary(candidateText: cleanedNextStep, titleToAvoidRepeating: title)
            if !nextSummary.isEmpty {
                summary = nextSummary
            }
        }
        if summary == title {
            summary = ""
        }

        return CandidateCompactSummary(title: title, summary: summary, source: .deterministic)
    }

    /// Strict local validation for Layer-2 LLM output ("去废话、留实体、禁泛指改写"):
    /// 1. Enforces `displayUnits(title) <= 5` (falls back to Layer-1 if invalid or purely bureaucratic).
    /// 2. Rejects LLM hallucinated vague abstractions ("新版本", "改动项", "本周安排", "事宜") not present in raw text.
    /// 3. Ensures critical identifying anchors (version numbers, explicit clock times, key acronyms) present in
    ///    raw text are preserved across `title + summary`; otherwise falls back to entity-preserving Layer-1.
    public static func validateLLMResult(
        rawTitle: String,
        nextStep: String? = nil,
        project: String? = nil,
        llmTitle: String?,
        llmSummary: String?
    ) -> CandidateCompactSummary {
        let fallback = summarizeDeterministic(rawTitle: rawTitle, nextStep: nextStep, project: project)
        let cleanedRaw = preprocessRawText(rawTitle)

        var validatedTitle = cleanTitleFragment(preprocessRawText(llmTitle ?? ""))
        if validatedTitle.isEmpty {
            validatedTitle = fallback.title
        } else if displayUnits(validatedTitle) > maxTitleUnits {
            let reduced = cleanTitleFragment(stripTitleTrailingStopwords(stripLeadingFillerVerbs(validatedTitle).remainder))
            if !reduced.isEmpty && displayUnits(reduced) <= maxTitleUnits {
                validatedTitle = reduced
            } else {
                validatedTitle = fallback.title
            }
        }

        // Guard against bureaucratic/vague title abstractions invented by LLM
        if containsInventedGenericAbstraction(validatedTitle, rawText: cleanedRaw) {
            validatedTitle = fallback.title
        }

        let cleanedLLMSummary = preprocessRawText(llmSummary ?? "")
        var validatedSummary = buildCleanSummary(
            candidateText: cleanedLLMSummary,
            titleToAvoidRepeating: validatedTitle
        )

        // Guard against LLM replacing concrete entities with empty abstractions or dropping key anchors
        let combinedLLM = "\(validatedTitle) \(validatedSummary)"
        let inventedVague = containsInventedGenericAbstraction(validatedSummary, rawText: cleanedRaw)
        let droppedAnchors = droppedCriticalAnchors(rawText: cleanedRaw, combinedCompact: combinedLLM)
        if validatedSummary.isEmpty || inventedVague || droppedAnchors {
            // Fall back to deterministic entity-preserving summary (and title if title also lacked anchor)
            if droppedAnchors {
                let fallbackCombined = "\(fallback.title) \(fallback.summary)"
                if !droppedCriticalAnchors(rawText: cleanedRaw, combinedCompact: fallbackCombined) {
                    return CandidateCompactSummary(
                        title: fallback.title,
                        summary: fallback.summary,
                        source: .llmCached
                    )
                }
            }
            validatedSummary = fallback.summary
        }

        if validatedSummary == validatedTitle {
            validatedSummary = ""
        }

        return CandidateCompactSummary(
            title: validatedTitle,
            summary: validatedSummary,
            source: .llmCached
        )
    }

    /// Applies deterministic display-time relative-date annotation (`明天（12/29）`, `周三（12/30）`, etc.)
    /// anchored to the task's recording date and dynamically recalculated against `now`.
    /// Runs AFTER summary length trimming so appended `（M/d）` is never truncated, and keeps `title <= 5` units intact.
    public static func annotateRelativeDates(
        in compact: CandidateCompactSummary,
        anchorDate: Date?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> CandidateCompactSummary {
        guard !compact.summary.isEmpty else { return compact }
        let annotatedSummary = RelativeDateAnnotator.annotate(
            compact.summary,
            anchorDate: anchorDate ?? now,
            now: now,
            timeZone: timeZone
        )
        guard annotatedSummary != compact.summary else { return compact }
        return CandidateCompactSummary(
            title: compact.title,
            summary: annotatedSummary,
            source: compact.source
        )
    }

    /// Tolerantly parses batch JSON returned by the LLM (`[{"id":"...","title":"...","summary":"..."}]`
    /// or `{"items":[...]}` with optional markdown code fences).
    public static func parseLLMBatchJSON(_ rawContent: String) -> [String: (title: String, summary: String)] {
        var text = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [:] }

        let ns = text as NSString
        if let match = markdownFenceRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
           match.numberOfRanges >= 2 {
            text = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let startIdx = text.firstIndex(where: { $0 == "[" || $0 == "{" }),
           let endIdx = text.lastIndex(where: { $0 == "]" || $0 == "}" }),
           startIdx <= endIdx {
            text = String(text[startIdx...endIdx])
        }

        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return [:]
        }

        let rawItems: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rawItems = arr
        } else if let obj = json as? [String: Any], let arr = obj["items"] as? [[String: Any]] {
            rawItems = arr
        } else {
            return [:]
        }

        var result: [String: (title: String, summary: String)] = [:]
        for item in rawItems {
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { continue }
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let summary = (item["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !title.isEmpty || !summary.isEmpty {
                result[id] = (title: title, summary: summary)
            }
        }
        return result
    }

    // MARK: - Entity Anchor & Anti-Abstraction Guards

    /// Extracts critical identifying anchors (version numbers, explicit clock times, uppercase/mixed acronyms).
    public static func extractCriticalAnchors(from rawText: String) -> [String] {
        var anchors: [String] = []
        var seen: Set<String> = []
        let ns = rawText as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        for regex in [versionTokenRegex, acronymTokenRegex] {
            for m in regex.matches(in: rawText, range: fullRange) {
                let tok = ns.substring(with: m.range)
                let key = tok.lowercased()
                if seen.insert(key).inserted {
                    anchors.append(tok)
                }
            }
        }
        // Extract explicit HH:MM clock times
        for m in explicitTimeRegex.matches(in: rawText, range: fullRange) {
            let tok = ns.substring(with: m.range)
            if tok.contains(":") || tok.contains("点") || tok.contains("时") {
                let key = tok.lowercased()
                if seen.insert(key).inserted {
                    anchors.append(tok)
                }
            }
        }
        return anchors
    }

    private static func containsInventedGenericAbstraction(_ compactText: String, rawText: String) -> Bool {
        guard !compactText.isEmpty else { return false }
        for vague in forbiddenGenericAbstractions {
            if compactText.contains(vague) && !rawText.contains(vague) {
                return true
            }
        }
        return false
    }

    private static func droppedCriticalAnchors(rawText: String, combinedCompact: String) -> Bool {
        let anchors = extractCriticalAnchors(from: rawText)
        guard !anchors.isEmpty else { return false }
        let lowerCompact = combinedCompact.lowercased()
        for anchor in anchors {
            // Check exact case-insensitive presence (e.g. "2.4", "20:00", "API", "v3.1")
            if !lowerCompact.contains(anchor.lowercased()) {
                return true
            }
        }
        return false
    }

    // MARK: - Internal Linguistic Helpers

    private static func preprocessRawText(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        // Only strip priority/date metadata tags like [P0], [紧急], [1228] — keep domain brackets like 【实验A】 unwrapped
        s = replaceMatches(in: s, regex: priorityTagBracketsRegex, with: " ")
        s = unwrapRemainingBrackets(s)
        // Selectively strip pure person-name / low-info parenthetical notes while preserving entities/experiments/versions/times
        s = processParentheticalNotes(in: s)
        s = replaceMatches(in: s, regex: mentionRegex, with: " ")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        s = replaceMatches(in: s, regex: leadingLogDateRegex, with: "")
        s = replaceMatches(in: s, regex: multiSpaceRegex, with: " ")
        s = s.trimmingCharacters(in: trailingPunctuationSet)
        return s
    }

    /// Unwraps informative square brackets like `【实验A】` or `[V2.4]` into plain text so entities are preserved cleanly.
    private static func unwrapRemainingBrackets(_ text: String) -> String {
        text
            .replacingOccurrences(of: "【", with: " ")
            .replacingOccurrences(of: "】", with: " ")
            .replacingOccurrences(of: "[", with: " ")
            .replacingOccurrences(of: "]", with: " ")
    }

    /// Keeps parenthetical content that contains concrete entities (experiment/feature names, versions, acronyms, times),
    /// while stripping pure person-name lists or low-info status notes (e.g. `(alice)`, `（张三、李四）`, `(待确认)`).
    private static func processParentheticalNotes(in text: String) -> String {
        let ns = text as NSString
        let matches = parensRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var result = text
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2,
                  let fullRange = Range(match.range, in: result),
                  let innerRange = Range(match.range(at: 1), in: result) else { continue }
            let inner = String(result[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if shouldStripParentheticalContent(inner) {
                result.replaceSubrange(fullRange, with: " ")
            } else {
                // Keep valuable entity/experiment/time note unwrapped or cleanly spaced
                let cleanedInner = stripPurePersonNamesInsideParen(inner)
                if cleanedInner.isEmpty {
                    result.replaceSubrange(fullRange, with: " ")
                } else {
                    result.replaceSubrange(fullRange, with: " \(cleanedInner) ")
                }
            }
        }
        return result
    }

    private static func shouldStripParentheticalContent(_ inner: String) -> Bool {
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()

        // Never strip if it carries a version number, explicit clock time, or explicit entity/experiment keyword
        let ns = trimmed as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if versionTokenRegex.firstMatch(in: trimmed, range: fullRange) != nil {
            return false
        }
        if explicitTimeRegex.firstMatch(in: trimmed, range: fullRange) != nil {
            // If it's ONLY names + time (e.g. "张三、李四，周三前完成"), stripPurePersonNamesInsideParen will keep the time!
            return false
        }
        for sig in entityParenSignals {
            if lower.contains(sig) {
                return false
            }
        }
        // Check if every comma/slash-separated token is a person name, ASCII handle, or low-info status word
        let tokens = trimmed
            .components(separatedBy: CharacterSet(charactersIn: "、，,/;&｜| "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return true }

        return tokens.allSatisfy { isLikelyPersonNameOrLowInfoToken($0) }
    }

    private static func stripPurePersonNamesInsideParen(_ inner: String) -> String {
        let tokens = inner
            .components(separatedBy: CharacterSet(charactersIn: "、，,/;&｜|"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let kept = tokens.filter { !isLikelyPersonNameOrLowInfoToken($0) }
        return kept.joined(separator: " ")
    }

    private static func isLikelyPersonNameOrLowInfoToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if lowInfoParenMarkers.contains(trimmed) { return true }
        if trimmed.hasPrefix("@") { return true }
        if trimmed.hasSuffix("同学") || trimmed.hasSuffix("老师") { return true }

        // Lowercase English handle like "alice", "bob_li", "danneel"
        // (never treat hyphenated experiment/module IDs like "exp-rank-v3" or strings containing entity signals/versions as person handles)
        let ns = trimmed as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if !trimmed.contains("-"),
           versionTokenRegex.firstMatch(in: trimmed, range: fullRange) == nil,
           asciiPersonHandleRegex.firstMatch(in: trimmed, range: fullRange) != nil {
            let lower = trimmed.lowercased()
            if !entityParenSignals.contains(where: { lower.contains($0) }) {
                return true
            }
        }

        // Common 2-3 char Chinese person name (starts with surname, all non-ASCII letters/CJK, not a known domain term)
        let chars = Array(trimmed)
        if (2...3).contains(chars.count),
           chars.allSatisfy({ ch in
               !ch.isASCII && !ch.isPunctuation && !ch.isWhitespace
                   && !ch.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) })
           }),
           let first = chars.first,
           commonChineseSurnames.contains(first),
           !common2CharHeads.contains(trimmed),
           !common2CharTails.contains(trimmed),
           !entityParenSignals.contains(where: { trimmed.contains($0) }) {
            return true
        }
        return false
    }

    private static func splitByExplicitSeparator(_ text: String) -> (head: String, tail: String)? {
        let separators = ["：", "｜", "——", " — ", " - ", ": ", "|"]
        var bestRange: Range<String.Index>?
        for sep in separators {
            if let range = text.range(of: sep) {
                if let current = bestRange {
                    if range.lowerBound < current.lowerBound {
                        bestRange = range
                    }
                } else {
                    bestRange = range
                }
            }
        }
        if bestRange == nil, let colonIdx = text.firstIndex(of: ":") {
            let before = text[..<colonIdx]
            let afterIdx = text.index(after: colonIdx)
            let after = afterIdx < text.endIndex ? text[afterIdx...] : ""
            let isTime = before.last?.isNumber == true && after.first?.isNumber == true
            let isURL = after.hasPrefix("//")
            if !isTime && !isURL && !before.isEmpty && !after.isEmpty {
                bestRange = colonIdx..<afterIdx
            }
        }
        guard let range = bestRange else { return nil }
        let head = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty else { return nil }
        return (head, tail)
    }

    private static func stripLeadingFillerVerbs(_ text: String) -> (remainder: String, removedCoreAction: String?) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var removedAction: String?

        for _ in 0..<2 {
            var matched = false
            for filler in leadingFillerVerbs {
                if s.hasPrefix(filler) {
                    let rest = String(s.dropFirst(filler.count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: " ：:、,，的").union(.whitespaces))
                    if displayUnits(rest) >= 4 {
                        s = rest
                        matched = true
                        break
                    }
                }
            }
            if matched { continue }
            for verb in secondaryOpeningVerbs {
                if s.hasPrefix(verb) {
                    let rest = String(s.dropFirst(verb.count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: " ：:、,，的").union(.whitespaces))
                    if displayUnits(rest) >= 4 {
                        if removedAction == nil && ["核对", "同步", "评审", "整理", "梳理", "准备"].contains(verb) {
                            removedAction = verb
                        }
                        s = rest
                        matched = true
                        break
                    }
                }
            }
            if !matched { break }
        }
        return (s, removedAction)
    }

    private static func stripTitleTrailingStopwords(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in titleTrailingStopSuffixes {
            if s.hasSuffix(suffix) && s.count > suffix.count + 1 {
                let candidate = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if displayUnits(candidate) >= 2 {
                    s = candidate
                    break
                }
            }
        }
        return s
    }

    private static func extractHeadAndRemainder(
        from text: String,
        fallbackProject: String?
    ) -> (head: String, remainder: String) {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 0. Object + trailing concrete action pattern (e.g. "主服务 2.4 灰度方案明天 20:00 切流" -> head "主服务切流", remainder "2.4 灰度方案明天 20:00 切流")
        let punctBreaks = CharacterSet(charactersIn: "，,、；; ")
        if let firstSpaceRange = s.rangeOfCharacter(from: punctBreaks) {
            let firstToken = cleanTitleFragment(String(s[..<firstSpaceRange.lowerBound]))
            let afterFirst = String(s[firstSpaceRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let firstUnits = displayUnits(firstToken)
            if firstUnits >= 2 && firstUnits <= 3 && !afterFirst.isEmpty {
                // If sentence ends with a concrete 2-char action (切流/发版/上线/评审/回滚...), combine "对象+动作" cleanly!
                if let tailAction = concreteActionTails.first(where: { afterFirst.hasSuffix($0) }),
                   !firstToken.contains(tailAction),
                   displayUnits(firstToken + tailAction) <= maxTitleUnits {
                    return ("\(firstToken)\(tailAction)", afterFirst)
                }
            }
        }

        // 1. Check natural clause boundary before first punctuation/space if it fits <= 5 units
        if let punctRange = s.rangeOfCharacter(from: punctBreaks) {
            let firstToken = cleanTitleFragment(String(s[..<punctRange.lowerBound]))
            let afterPunct = String(s[punctRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)

            // Special mixed English+Chinese prefix: e.g. "API 鉴权接口字段变更" -> "API 鉴权" (4 units)
            if !firstToken.isEmpty && firstToken.unicodeScalars.allSatisfy({ $0.isASCII }) {
                let firstUnits = displayUnits(firstToken)
                if firstUnits >= 1 && firstUnits <= 3 && !afterPunct.isEmpty {
                    let paired = takeLeadingCJKWord(from: afterPunct, maxUnits: maxTitleUnits - firstUnits)
                    if !paired.head.isEmpty {
                        let mixedTitle = "\(firstToken) \(paired.head)"
                        if displayUnits(mixedTitle) <= maxTitleUnits && !paired.remainder.isEmpty {
                            return (mixedTitle, paired.remainder)
                        }
                    }
                }
            }

            if displayUnits(firstToken) >= 2 && displayUnits(firstToken) <= maxTitleUnits && !afterPunct.isEmpty {
                return (firstToken, afterPunct)
            }
        }

        // 2. Leading ASCII token directly attached to Chinese (e.g. "API网关超时排查", "iOS发版回归验证")
        let asciiPrefix = leadingASCIIToken(in: s)
        if !asciiPrefix.token.isEmpty {
            let tokenUnits = displayUnits(asciiPrefix.token)
            if tokenUnits >= 1 && tokenUnits <= 3 && !asciiPrefix.remainder.isEmpty {
                let paired = takeLeadingCJKWord(from: asciiPrefix.remainder, maxUnits: maxTitleUnits - tokenUnits)
                if !paired.head.isEmpty {
                    let mixed = "\(asciiPrefix.token)\(paired.head)"
                    if displayUnits(mixed) <= maxTitleUnits {
                        return (mixed, paired.remainder)
                    }
                }
                if tokenUnits >= 2 {
                    return (asciiPrefix.token, asciiPrefix.remainder)
                }
            }
        }

        // 3. Natural Chinese particle/connector boundary within units 2..5
        let connectorChars: [Character] = ["的", "与", "和", "及", "并", "中", "后", "内", "前"]
        let chars = Array(s)
        for idx in 2..<min(chars.count, 7) {
            if connectorChars.contains(chars[idx]) {
                let headCandidate = cleanTitleFragment(String(chars[0..<idx]))
                let units = displayUnits(headCandidate)
                if units >= 2 && units <= maxTitleUnits {
                    let remStart = chars[idx] == "的" ? idx + 1 : idx
                    let rem = remStart < chars.count ? String(chars[remStart...]) : ""
                    return (headCandidate, rem)
                }
            }
        }

        // 4. Prefer complete 4-char CJK compound (2+2 domain terms) over awkward mid-word cut
        if chars.count >= 5 {
            let first4 = String(chars[0..<4])
            let first2 = String(chars[0..<2])
            let next2 = String(chars[2..<4])
            if displayUnits(first4) <= maxTitleUnits
                && (common2CharHeads.contains(first2) || common2CharTails.contains(next2)) {
                return (first4, String(chars[4...]))
            }
        }

        // 5. Semantic suffix ending at length 3..5
        for targetLen in [4, 3, 5, 2] where targetLen < chars.count {
            let prefix = String(chars[0..<targetLen])
            guard displayUnits(prefix) <= maxTitleUnits else { continue }
            if targetLen >= 2 {
                let tail2 = String(chars[(targetLen - 2)..<targetLen])
                if common2CharTails.contains(tail2) {
                    return (prefix, String(chars[targetLen...]))
                }
            }
        }

        // 6. Specific project name fallback if <= 5 units
        if let rawProject = fallbackProject?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawProject.isEmpty {
            let cleanProj = cleanTitleFragment(preprocessRawText(rawProject))
            if !cleanProj.isEmpty
                && displayUnits(cleanProj) >= 2
                && displayUnits(cleanProj) <= maxTitleUnits
                && !genericProjectNames.contains(cleanProj.lowercased()) {
                return (cleanProj, s)
            }
        }

        // 7. Clean default: prefer 4 units for CJK-only sentences
        let preferredUnits = (chars.count >= 6 && chars.prefix(4).allSatisfy { !($0.isASCII) }) ? 4 : maxTitleUnits
        let head = trimToMaxUnits(s, maxUnits: preferredUnits, preferWordBoundary: true)
        let rem = stripLeadingTitleOverlap(from: s, title: head)
        return (head, rem)
    }

    private static func leadingASCIIToken(in text: String) -> (token: String, remainder: String) {
        var end = text.startIndex
        while end < text.endIndex {
            let ch = text[end]
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "/" || ch == "-" || ch == "+" || ch == ".") {
                end = text.index(after: end)
            } else {
                break
            }
        }
        guard end > text.startIndex else { return ("", text) }
        let token = String(text[..<end])
        let rem = String(text[end...]).trimmingCharacters(in: .whitespaces)
        return (token, rem)
    }

    private static func takeLeadingCJKWord(from text: String, maxUnits: Int) -> (head: String, remainder: String) {
        guard maxUnits >= 2 else { return ("", text) }
        let chars = Array(text)
        let limit = min(chars.count, maxUnits)
        guard limit >= 2 else { return ("", text) }

        let two = String(chars[0..<2])
        if two.allSatisfy({ !$0.isASCII && !$0.isPunctuation && !$0.isWhitespace }) {
            return (two, chars.count > 2 ? String(chars[2...]) : "")
        }
        return ("", text)
    }

    private static func buildCleanSummary(candidateText: String, titleToAvoidRepeating: String) -> String {
        var s = candidateText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        s = stripLeadingTitleOverlap(from: s, title: titleToAvoidRepeating)
        s = purgeBureaucraticWords(from: s)

        // Strip leading dangling connectors ("的", "问题", "相关", "以及"...)
        for _ in 0..<2 {
            var changed = false
            for word in leadingConnectorWords {
                if s.hasPrefix(word) {
                    let rest = String(s.dropFirst(word.count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: " ，,、：:;-–—").union(.whitespaces))
                    if displayUnits(rest) >= 3 {
                        s = rest
                        changed = true
                        break
                    }
                }
            }
            if !changed { break }
        }

        s = replaceMatches(in: s, regex: multiSpaceRegex, with: " ")
        s = s.trimmingCharacters(in: trailingPunctuationSet)
        guard !s.isEmpty else { return "" }

        if displayUnits(s) > maxSummaryUnits {
            s = trimSummaryNaturally(s, maxUnits: maxSummaryUnits)
        }
        return s.trimmingCharacters(in: trailingPunctuationSet)
    }

    private static func purgeBureaucraticWords(from text: String) -> String {
        var s = text
        for word in summaryBureaucraticWords {
            if s.contains(word) {
                let candidate = s.replacingOccurrences(of: word, with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ，,、：:;-–—").union(.whitespaces))
                if displayUnits(candidate) >= 3 {
                    s = candidate
                }
            }
        }
        return s
    }

    private static func stripLeadingTitleOverlap(from text: String, title: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !t.isEmpty else { return s }

        if s.lowercased().hasPrefix(t.lowercased()) {
            s = String(s.dropFirst(t.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " ：:、,，-–—｜|").union(.whitespaces))
        }
        let compactT = t.replacingOccurrences(of: " ", with: "")
        if compactT != t && s.lowercased().hasPrefix(compactT.lowercased()) {
            s = String(s.dropFirst(compactT.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " ：:、,，-–—｜|").union(.whitespaces))
        }
        return s
    }

    private static func startsWithActionVerb(_ text: String) -> Bool {
        let prefixes = ["排查", "修复", "优化", "重构", "升级", "迁移", "核对", "同步", "评审", "整理",
                        "梳理", "准备", "协调", "确认", "设计", "开发", "测试", "验证", "发布", "上线",
                        "部署", "接入", "清理", "补齐", "补充", "完善", "更新", "检查", "撰写", "编写", "切流", "回滚"]
        return prefixes.contains(where: { text.hasPrefix($0) })
    }

    private static func trimSummaryNaturally(_ text: String, maxUnits: Int) -> String {
        // 1. Prefer cutting cleanly at the last clause punctuation within [10, maxUnits]
        let breakPuncts: Set<Character> = ["，", ",", "、", "；", ";", "。", "｜", "|"]
        var bestPunctPrefix: String?
        var prefix = ""
        for ch in text {
            let next = prefix + String(ch)
            let u = displayUnits(next)
            if u > maxUnits { break }
            if breakPuncts.contains(ch) {
                let candidate = prefix.trimmingCharacters(in: trailingPunctuationSet)
                if displayUnits(candidate) >= 10 {
                    bestPunctPrefix = candidate
                }
            }
            prefix = next
        }
        if let best = bestPunctPrefix {
            return best
        }

        // 2. Prefer breaking cleanly before a clause conjunction ("并", "以及", "且", "同时") within [10, maxUnits]
        let conjunctions: [String] = ["以及", "同时", "并且", "并", "且"]
        var bestConjPrefix: String?
        for conj in conjunctions {
            var searchStart = text.startIndex
            while let range = text.range(of: conj, range: searchStart..<text.endIndex) {
                let before = String(text[..<range.lowerBound]).trimmingCharacters(in: trailingPunctuationSet)
                let u = displayUnits(before)
                if u >= 10 && u <= maxUnits {
                    if bestConjPrefix == nil || displayUnits(before) > displayUnits(bestConjPrefix!) {
                        bestConjPrefix = before
                    }
                }
                searchStart = range.upperBound
            }
        }
        if let best = bestConjPrefix {
            return best
        }

        // 3. Clean trim at word boundary without slicing ASCII words/versions/clock times
        var trimmed = trimToMaxUnits(text, maxUnits: maxUnits, preferWordBoundary: true)
        let danglingTails: Set<Character> = ["与", "和", "及", "并", "的", "以", "在", "为", "对", "将", "把", "从"]
        while let last = trimmed.last, danglingTails.contains(last), displayUnits(trimmed) > 8 {
            trimmed.removeLast()
        }
        return trimmed.trimmingCharacters(in: trailingPunctuationSet)
    }

    private static func trimToMaxUnits(_ text: String, maxUnits: Int, preferWordBoundary: Bool) -> String {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard displayUnits(s) > maxUnits else { return s }

        var result = ""
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                // Keep whole ASCII word / version (2.4) / clock time (20:00) intact
                var j = i
                while j < chars.count && chars[j].isASCII
                    && (chars[j].isLetter || chars[j].isNumber || chars[j] == "/" || chars[j] == "-" || chars[j] == "." || chars[j] == ":") {
                    j += 1
                }
                let word = String(chars[i..<j])
                let candidate = result + word
                if displayUnits(candidate) <= maxUnits {
                    result = candidate
                    i = j
                    continue
                } else if result.isEmpty {
                    let maxChars = max(1, maxUnits * 2)
                    return String(word.prefix(maxChars))
                } else {
                    break
                }
            } else {
                let candidate = result + String(ch)
                if displayUnits(candidate) <= maxUnits {
                    result = candidate
                    i += 1
                } else {
                    break
                }
            }
        }

        if preferWordBoundary {
            result = result.trimmingCharacters(in: trailingPunctuationSet)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanTitleFragment(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: trailingPunctuationSet)
        s = replaceMatches(in: s, regex: multiSpaceRegex, with: " ")
        return s.trimmingCharacters(in: trailingPunctuationSet)
    }

    private static func replaceMatches(in text: String, regex: NSRegularExpression, with replacement: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}

// MARK: - Deterministic Relative Date Annotator (Display-Time Dynamic Calendar Resolution)

/// Pure, zero-I/O calendar annotator converting relative Chinese date expressions
/// (`今天`/`明天`/`明晚`/`后天`/`大后天`/`昨天`/`周三`/`本周三`/`星期三`/`下周一`...)
/// into explicit full-width parenthesized `M/d` forms (`明天（12/29）`, `下周一（1/4）`).
///
/// Key correctness guarantee:
/// 1. Anchors the relative word in the task text to the task's recording day (`anchorDate`) to compute the true `targetDate`.
/// 2. Re-expresses `targetDate` dynamically relative to `now` so a "明天" written on 12/28 automatically becomes
///    `今天（12/29）` on 12/29, `昨天（12/29）` on 12/30, and `12/29` thereafter — never mislabeling stale dates as future.
/// 3. Never duplicates dates if the text already mentions that explicit `M/d` (`12/29`, `12-29`, `12月29日`, `（12/29）`).
/// 4. Leaves vague non-specific ranges (`本周`, `下周` without a weekday) untouched.
public enum RelativeDateAnnotator {
    private enum TimeOfDaySuffix {
        case none
        case evening
        case morning
        case earlyMorning
    }

    private enum RelativeTokenKind {
        case dayOffset(offset: Int, suffix: TimeOfDaySuffix, formalDay: Bool)
        case weekday(prefix: String, weekdayISO: Int) // Monday=1 ... Sunday=7
    }

    private static let relativeDateRegex = try! NSRegularExpression(
        pattern: #"(?:大后天|后天|后晚|明天|明晚|明早|明晨|明日|今天|今晚|今早|今日|昨天|昨晚|昨日|(?:本|这|下)?(?:周|星期|礼拜)[一二三四五六日天])"#,
        options: []
    )
    private static let explicitClockAfterRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:\d{1,2}[:：]\d{2}|\d{1,2}\s*[点时])"#,
        options: []
    )
    private static let immediateParenDateRegex = try! NSRegularExpression(
        pattern: #"^\s*[（(]\s*(\d{1,2})\s*[/\-月]\s*(\d{1,2})日?\s*[）)]"#,
        options: []
    )

    /// Annotates relative date expressions in `text` using `anchorDate` as when the text was recorded
    /// and `now` as the current viewing date.
    public static func annotate(
        _ text: String,
        anchorDate: Date,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        guard !text.isEmpty else { return text }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let anchorDay = cal.startOfDay(for: anchorDate)
        let nowDay = cal.startOfDay(for: now)

        let ns = text as NSString
        let matches = relativeDateRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var result = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let word = String(result[range])
            guard let kind = classifyToken(word) else { continue }

            guard let targetDay = resolveTargetDay(kind: kind, anchorDay: anchorDay, calendar: cal) else {
                continue
            }
            let targetComps = cal.dateComponents([.month, .day], from: targetDay)
            guard let month = targetComps.month, let day = targetComps.day else { continue }

            // Check whether immediately followed by a parenthesized date like `明天（12/29）` or `明天(12/29)`.
            let trailingText = String(result[range.upperBound...])
            let trailingNS = trailingText as NSString
            var replaceRange = range
            var effectiveTrailing = trailingText
            var matchedImmediateParen = false
            if let parenMatch = immediateParenDateRegex.firstMatch(in: trailingText, range: NSRange(location: 0, length: trailingNS.length)) {
                matchedImmediateParen = true
                let pMonth = Int(trailingNS.substring(with: parenMatch.range(at: 1)))
                let pDay = Int(trailingNS.substring(with: parenMatch.range(at: 2)))
                // Same-day viewing or mismatched manual date -> keep verbatim (idempotent, anti-duplication).
                guard nowDay != anchorDay, pMonth == month, pDay == day else {
                    continue
                }
                // Cross-day refresh: replace the entire `明天（12/29）` token with the recalculated view (`今天（12/29）`).
                let combinedNSRange = NSRange(location: match.range.location, length: match.range.length + parenMatch.range.length)
                guard let combinedRange = Range(combinedNSRange, in: result) else { continue }
                replaceRange = combinedRange
                effectiveTrailing = String(result[combinedRange.upperBound...])
            }

            // Guard: if the text already contains this exact explicit date (`12/29`, `12-29`, `12月29日`), do not duplicate.
            if !matchedImmediateParen && textAlreadyContainsExplicitDate(result, month: month, day: day) {
                continue
            }

            let daysFromNow = cal.dateComponents([.day], from: nowDay, to: targetDay).day ?? 0
            let effectiveTrailingNS = effectiveTrailing as NSString
            let hasClockRightAfter = explicitClockAfterRegex.firstMatch(
                in: effectiveTrailing,
                range: NSRange(location: 0, length: effectiveTrailingNS.length)
            ) != nil

            let replacement = renderAnnotatedToken(
                originalWord: word,
                kind: kind,
                targetDay: targetDay,
                month: month,
                day: day,
                daysFromNow: daysFromNow,
                nowDay: nowDay,
                anchorDay: anchorDay,
                hasClockRightAfter: hasClockRightAfter,
                calendar: cal
            )
            result.replaceSubrange(replaceRange, with: replacement)
        }
        return result
    }

    private static func classifyToken(_ word: String) -> RelativeTokenKind? {
        switch word {
        case "大后天": return .dayOffset(offset: 3, suffix: .none, formalDay: false)
        case "后天": return .dayOffset(offset: 2, suffix: .none, formalDay: false)
        case "后晚": return .dayOffset(offset: 2, suffix: .evening, formalDay: false)
        case "明天": return .dayOffset(offset: 1, suffix: .none, formalDay: false)
        case "明日": return .dayOffset(offset: 1, suffix: .none, formalDay: true)
        case "明晚": return .dayOffset(offset: 1, suffix: .evening, formalDay: false)
        case "明早": return .dayOffset(offset: 1, suffix: .morning, formalDay: false)
        case "明晨": return .dayOffset(offset: 1, suffix: .earlyMorning, formalDay: false)
        case "今天": return .dayOffset(offset: 0, suffix: .none, formalDay: false)
        case "今日": return .dayOffset(offset: 0, suffix: .none, formalDay: true)
        case "今晚": return .dayOffset(offset: 0, suffix: .evening, formalDay: false)
        case "今早": return .dayOffset(offset: 0, suffix: .morning, formalDay: false)
        case "昨天": return .dayOffset(offset: -1, suffix: .none, formalDay: false)
        case "昨日": return .dayOffset(offset: -1, suffix: .none, formalDay: true)
        case "昨晚": return .dayOffset(offset: -1, suffix: .evening, formalDay: false)
        default:
            guard let lastChar = word.last, let wd = parseISOWeekday(lastChar) else { return nil }
            let prefix: String
            if word.hasPrefix("下") {
                prefix = "下"
            } else if word.hasPrefix("本") || word.hasPrefix("这") {
                prefix = "本"
            } else {
                prefix = ""
            }
            return .weekday(prefix: prefix, weekdayISO: wd)
        }
    }

    private static func parseISOWeekday(_ ch: Character) -> Int? {
        switch ch {
        case "一": return 1
        case "二": return 2
        case "三": return 3
        case "四": return 4
        case "五": return 5
        case "六": return 6
        case "日", "天": return 7
        default: return nil
        }
    }

    private static func isoWeekday(for date: Date, calendar: Calendar) -> Int {
        // Foundation weekday: Sunday=1, Monday=2 ... Saturday=7 -> convert to Monday=1 ... Sunday=7
        let wd = calendar.component(.weekday, from: date)
        return wd == 1 ? 7 : (wd - 1)
    }

    private static func chineseWeekdayChar(for isoWD: Int) -> String {
        switch isoWD {
        case 1: return "一"
        case 2: return "二"
        case 3: return "三"
        case 4: return "四"
        case 5: return "五"
        case 6: return "六"
        default: return "日"
        }
    }

    private static func resolveTargetDay(
        kind: RelativeTokenKind,
        anchorDay: Date,
        calendar: Calendar
    ) -> Date? {
        switch kind {
        case let .dayOffset(offset, _, _):
            return calendar.date(byAdding: .day, value: offset, to: anchorDay)
        case let .weekday(prefix, targetWD):
            let anchorWD = isoWeekday(for: anchorDay, calendar: calendar)
            let delta: Int
            if prefix == "下" {
                let daysToNextMonday = 8 - anchorWD
                delta = daysToNextMonday + (targetWD - 1)
            } else if prefix == "本" {
                delta = targetWD - anchorWD
            } else {
                // Bare "周三" / "星期三": upcoming or same day within 0..6 days
                delta = targetWD >= anchorWD ? (targetWD - anchorWD) : (targetWD - anchorWD + 7)
            }
            return calendar.date(byAdding: .day, value: delta, to: anchorDay)
        }
    }

    private static func renderAnnotatedToken(
        originalWord: String,
        kind: RelativeTokenKind,
        targetDay: Date,
        month: Int,
        day: Int,
        daysFromNow: Int,
        nowDay: Date,
        anchorDay: Date,
        hasClockRightAfter: Bool,
        calendar: Calendar
    ) -> String {
        let md = "\(month)/\(day)"

        switch kind {
        case let .dayOffset(_, suffix, formalDay):
            switch daysFromNow {
            case 0:
                switch suffix {
                case .evening: return "今晚（\(md)）"
                case .morning, .earlyMorning: return "今早（\(md)）"
                case .none: return formalDay ? "今日（\(md)）" : "今天（\(md)）"
                }
            case 1:
                switch suffix {
                case .evening: return "明晚（\(md)）"
                case .morning: return "明早（\(md)）"
                case .earlyMorning: return "明晨（\(md)）"
                case .none: return formalDay ? "明日（\(md)）" : "明天（\(md)）"
                }
            case 2:
                switch suffix {
                case .evening: return "后晚（\(md)）"
                case .morning, .earlyMorning, .none: return "后天（\(md)）"
                }
            case 3:
                return "大后天（\(md)）"
            case -1:
                switch suffix {
                case .evening: return "昨晚（\(md)）"
                case .morning, .earlyMorning, .none: return formalDay ? "昨日（\(md)）" : "昨天（\(md)）"
                }
            default:
                // Stale past date (<= -2 days) or far future: render clean explicit M/d instead of a misleading relative word.
                if !hasClockRightAfter {
                    switch suffix {
                    case .evening: return "\(md)晚"
                    case .morning, .earlyMorning: return "\(md)早"
                    case .none: return md
                    }
                }
                return md
            }

        case let .weekday(prefix, targetWD):
            // If the target date is already more than 1 day in the past, avoid misleading weekday wording like "周三" / "下周一".
            if daysFromNow < -1 {
                return md
            }
            // If originally written as "下周X" on an earlier week, check whether `now` has caught up to that week.
            if prefix == "下" {
                let nowWD = isoWeekday(for: nowDay, calendar: calendar)
                let startOfNowWeek = calendar.date(byAdding: .day, value: -(nowWD - 1), to: nowDay) ?? nowDay
                let startOfNextWeek = calendar.date(byAdding: .day, value: 7, to: startOfNowWeek) ?? nowDay
                if targetDay < startOfNextWeek {
                    switch daysFromNow {
                    case 0: return "今天（\(md)）"
                    case 1: return "明天（\(md)）"
                    case -1: return "昨天（\(md)）"
                    default: return "周\(chineseWeekdayChar(for: targetWD))（\(md)）"
                    }
                }
            }
            return "\(originalWord)（\(md)）"
        }
    }

    /// Checks whether `text` already contains the explicit calendar date `(month, day)` in `M/d`, `M-d`, or `M月d日` format.
    /// Deliberately excludes dot-separated decimals (`2.4`) so version numbers are never confused with dates.
    private static func textAlreadyContainsExplicitDate(_ text: String, month: Int, day: Int) -> Bool {
        let mPad = String(format: "%02d", month)
        let dPad = String(format: "%02d", day)
        let mPattern = month < 10 ? "(?:\(mPad)|\(month))" : "\(month)"
        let dPattern = day < 10 ? "(?:\(dPad)|\(day))" : "\(day)"
        let pattern = "(?<!\\d)\(mPattern)(?:[/\\-]|\u{6708})\(dPattern)(?:日|号)?(?!\\d)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }
}

// MARK: - Persistent Local Cache (~/.freewindow/candidate-summaries.json, 0600)

/// Thread-safe, read-fast persistent local cache for Layer-2 LLM compact task summaries.
/// Strictly stored under `~/.freewindow/candidate-summaries.json` (`0600`); never writes to MemoryHub.
/// Automatically invalidates stale entries whenever `promptVersion` or `schemaVersion` is bumped.
public final class CandidateSummaryCacheStore {
    public struct CachedEntry: Codable, Equatable, Sendable {
        public let title: String
        public let summary: String
        public let updatedAtISO: String
    }

    private struct CacheFilePayload: Codable {
        var schemaVersion: Int = CandidateSummaryCacheStore.currentSchemaVersion
        var promptVersion: Int = CandidateSummaryEngine.currentPromptVersion
        var entries: [String: CachedEntry] = [:]

        enum CodingKeys: String, CodingKey {
            case schemaVersion, promptVersion, entries
        }

        init(
            schemaVersion: Int = CandidateSummaryCacheStore.currentSchemaVersion,
            promptVersion: Int = CandidateSummaryEngine.currentPromptVersion,
            entries: [String: CachedEntry] = [:]
        ) {
            self.schemaVersion = schemaVersion
            self.promptVersion = promptVersion
            self.entries = entries
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
            self.promptVersion = (try? c.decodeIfPresent(Int.self, forKey: .promptVersion)) ?? 1
            self.entries = (try? c.decodeIfPresent([String: CachedEntry].self, forKey: .entries)) ?? [:]
        }
    }

    public static let currentSchemaVersion: Int = 2
    public static let defaultMaxEntries: Int = 300
    public static let defaultTTLSeconds: TimeInterval = 30 * 24 * 3600

    public static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".freewindow", isDirectory: true)
            .appendingPathComponent("candidate-summaries.json")
    }

    public let fileURL: URL
    public let maxEntries: Int
    public let ttlSeconds: TimeInterval
    public let promptVersion: Int

    private let lock = NSLock()
    private var loaded: Bool = false
    private var entries: [String: CachedEntry] = [:]

    public init(
        fileURL: URL = defaultFileURL,
        maxEntries: Int = defaultMaxEntries,
        ttlSeconds: TimeInterval = defaultTTLSeconds,
        promptVersion: Int = CandidateSummaryEngine.currentPromptVersion
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(16, maxEntries)
        self.ttlSeconds = max(60, ttlSeconds)
        self.promptVersion = promptVersion
    }

    /// Loads cache into memory once (fast no-op thereafter). Safe to call off main thread during prewarm.
    public func warmLoad() {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
    }

    /// Zero-disk-I/O in-memory lookup after initial load. Returns `nil` on cache miss or expired entry.
    public func lookup(hash: String, now: Date = Date()) -> CandidateCompactSummary? {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        guard let entry = entries[hash] else { return nil }
        if let updated = MemoryHubFreshness.parseFullDate(entry.updatedAtISO),
           now.timeIntervalSince(updated) > ttlSeconds {
            entries.removeValue(forKey: hash)
            return nil
        }
        guard CandidateSummaryEngine.isValidCompactTitle(entry.title) else { return nil }
        return CandidateCompactSummary(title: entry.title, summary: entry.summary, source: .llmCached)
    }

    /// Pure in-memory lookup that never triggers disk I/O (ideal for instant first-frame open).
    public func lookupInMemoryOnly(hash: String, now: Date = Date()) -> CandidateCompactSummary? {
        lock.lock()
        defer { lock.unlock() }
        guard loaded, let entry = entries[hash] else { return nil }
        if let updated = MemoryHubFreshness.parseFullDate(entry.updatedAtISO),
           now.timeIntervalSince(updated) > ttlSeconds {
            return nil
        }
        guard CandidateSummaryEngine.isValidCompactTitle(entry.title) else { return nil }
        return CandidateCompactSummary(title: entry.title, summary: entry.summary, source: .llmCached)
    }

    /// Upserts validated summaries, prunes expired/overflow entries, and writes atomically with `0600` permissions.
    public func store(
        _ newEntries: [String: CandidateCompactSummary],
        now: Date = Date()
    ) {
        guard !newEntries.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()

        let nowISO = ISO8601DateFormatter().string(from: now)
        for (hash, summary) in newEntries {
            guard !hash.isEmpty, CandidateSummaryEngine.isValidCompactTitle(summary.title) else { continue }
            entries[hash] = CachedEntry(
                title: summary.title,
                summary: summary.summary,
                updatedAtISO: nowISO
            )
        }

        pruneLocked(now: now)
        persistLocked()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        return entries.count
    }

    // MARK: - Internal Locked Helpers

    private func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        guard FileManager.default.isReadableFile(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(CacheFilePayload.self, from: data) else {
            return
        }
        // Automatically invalidate stale cache written by an older schema/prompt version
        guard decoded.schemaVersion >= Self.currentSchemaVersion,
              decoded.promptVersion == promptVersion else {
            entries = [:]
            return
        }
        entries = decoded.entries
    }

    private func pruneLocked(now: Date) {
        entries = entries.filter { _, entry in
            guard let ts = MemoryHubFreshness.parseFullDate(entry.updatedAtISO) else { return true }
            return now.timeIntervalSince(ts) <= ttlSeconds
        }
        if entries.count > maxEntries {
            let sorted = entries.sorted { lhs, rhs in
                lhs.value.updatedAtISO > rhs.value.updatedAtISO
            }
            entries = Dictionary(uniqueKeysWithValues: sorted.prefix(maxEntries).map { ($0.key, $0.value) })
        }
    }

    private func persistLocked() {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let payload = CacheFilePayload(
            schemaVersion: Self.currentSchemaVersion,
            promptVersion: promptVersion,
            entries: entries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        do {
            try data.write(to: fileURL, options: [.atomic])
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            // Silently ignore local cache write failures; Layer-1 deterministic summary remains unaffected.
        }
    }
}
