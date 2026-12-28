import Foundation
import FreeWindowNextCore

/// Layer-2 background-only batch LLM summarizer reusing the existing TokenLink / OpenAI `hy4` configuration
/// (`~/.freewindow/next-config.json` + `DirectHTTPTransport`).
/// Strictly non-blocking, silently degrades to Layer-1 deterministic summaries when offline or unconfigured,
/// and validates every returned item against the strict <= 5 visual unit hard title constraint.
final class CandidateSummaryLLMClient {
    struct RequestItem {
        let id: String
        let hash: String
        let rawTitle: String
        let nextStep: String?
        let project: String?
    }

    private static let lock = NSLock()
    private static var inFlightHashes: Set<String> = []
    private static var failedCooldownUntil: [String: Date] = [:]
    private static let failureCooldownSeconds: TimeInterval = 180.0
    private static let maxBatchSize: Int = 8

    /// Triggers an asynchronous background batch refinement for cache-missed candidates.
    /// Never blocks the caller, never throws or alerts on error, and stores validated results in `cacheStore` (`0600`).
    static func refineBatchIfNeeded(
        candidates: [IntentionCandidate],
        config: AppConfig,
        cacheStore: CandidateSummaryCacheStore,
        timeoutSeconds: TimeInterval = 6.0,
        now: Date = Date(),
        completion: @escaping ([String: CandidateCompactSummary]) -> Void
    ) {
        guard let apiKey = OpenAIAdvisorClient.resolveAPIKey(config: config), !apiKey.isEmpty else {
            return
        }
        let base = config.openAIBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions") else {
            return
        }
        let model = config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "hy4"
            : config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)

        // Select top cache-missed candidates that actually benefit from summarization
        var pending: [RequestItem] = []
        var seenHashes: Set<String> = []

        lock.lock()
        for cand in candidates.prefix(12) {
            guard pending.count < maxBatchSize else { break }
            let rawTitle = cand.canonicalOriginalTitle
            // Skip already ultra-short items with no long description to save latency & tokens
            if CandidateSummaryEngine.displayUnits(rawTitle) <= CandidateSummaryEngine.maxTitleUnits,
               (cand.nextStep?.isEmpty ?? true) {
                continue
            }
            let hash = CandidateSummaryEngine.stableHash(title: rawTitle, nextStep: cand.nextStep)
            guard seenHashes.insert(hash).inserted else { continue }
            if cacheStore.lookupInMemoryOnly(hash: hash, now: now) != nil { continue }
            if inFlightHashes.contains(hash) { continue }
            if let cooldownUntil = failedCooldownUntil[hash], cooldownUntil > now { continue }
            pending.append(RequestItem(
                id: cand.id,
                hash: hash,
                rawTitle: rawTitle,
                nextStep: cand.nextStep,
                project: cand.project
            ))
        }
        for item in pending {
            inFlightHashes.insert(item.hash)
        }
        lock.unlock()

        guard !pending.isEmpty else { return }

        let inputList: [[String: String]] = pending.map { item in
            var row: [String: String] = [
                "id": item.id,
                "title": item.rawTitle
            ]
            if let next = item.nextStep, !next.isEmpty {
                row["next_step"] = next
            }
            if let proj = item.project, !proj.isEmpty {
                row["project"] = proj
            }
            return row
        }

        guard let inputData = try? JSONSerialization.data(withJSONObject: inputList),
              let inputJSON = String(data: inputData, encoding: .utf8) else {
            markFinished(items: pending, succeededHashes: [], now: now)
            return
        }

        let systemPrompt = """
        你是任务看板极简改写助手，遵循「去废话、留实体、禁泛指改写」原则，把输入待办逐条拆成两段：
        1. title：严格 <= 5 个汉字（英文词按每2字母约1字计，总宽 <= 5 字）。优先写具体对象或「对象+动作」（可带关键模块/版本号前缀），严禁纯泛动词，不截断词中，不带标点。
        2. summary：12-22 字直白电报体短介绍：
           - 强制保留原文里的具体项目/功能/模块/实验名、英文缩写、版本号（如 2.4 / v3.1）和明确时间点（如 明天 20:00 / 周三前）；括号内若是实验名或核心对象必须保留，只删纯人名或无信息量备注。
           - 保留原文中的相对日期词（如 今天/明天/明晚/后天/周三/下周一），无需自行推算具体月日，由本地日历在展示期精确标注。
           - 强制删除「安排、跟进、事宜、相关、推进、进行、本周安排」等官话填充词，去末尾句号，不重复 title 开头。
           - 严禁用「新版本、新方案、相关项、改动项、本周安排」等空泛抽象词替换原文的具体专名和数字。
        示例：输入「安排主服务 2.4 灰度方案明天 20:00 切流 (alice)」-> {"title":"主服务切流","summary":"2.4 灰度方案明天 20:00 切流"}。
        仅返回严格 JSON 数组，不要解释或多余文本：[{"id":"...","title":"...","summary":"..."}]
        """

        let body = OpenAIChatRequestBuilder.buildAdvicePayload(
            model: model,
            systemPrompt: systemPrompt,
            userContent: inputJSON,
            temperature: 0.2,
            maxTokens: 420
        )

        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            markFinished(items: pending, succeededHashes: [], now: now)
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = min(6.0, timeoutSeconds)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = httpBody

        DirectHTTPTransport.perform(
            request: req,
            timeout: min(6.0, timeoutSeconds),
            bypassProxy: DirectHTTPPolicy.shouldBypassProxy(for: url)
        ) { data, http, error in
            let doneAt = Date()
            guard error == nil,
                  let http, (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let msg = first["message"] as? [String: Any],
                  let content = msg["content"] as? String else {
                markFinished(items: pending, succeededHashes: [], now: doneAt)
                return
            }

            let parsed = CandidateSummaryEngine.parseLLMBatchJSON(content)
            guard !parsed.isEmpty else {
                markFinished(items: pending, succeededHashes: [], now: doneAt)
                return
            }

            var validatedByHash: [String: CandidateCompactSummary] = [:]
            var succeededHashes: Set<String> = []
            for item in pending {
                guard let pair = parsed[item.id] else { continue }
                let validated = CandidateSummaryEngine.validateLLMResult(
                    rawTitle: item.rawTitle,
                    nextStep: item.nextStep,
                    project: item.project,
                    llmTitle: pair.title,
                    llmSummary: pair.summary
                )
                validatedByHash[item.hash] = validated
                succeededHashes.insert(item.hash)
            }

            markFinished(items: pending, succeededHashes: succeededHashes, now: doneAt)

            if !validatedByHash.isEmpty {
                cacheStore.store(validatedByHash, now: doneAt)
                completion(validatedByHash)
            }
        }
    }

    private static func markFinished(items: [RequestItem], succeededHashes: Set<String>, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        for item in items {
            inFlightHashes.remove(item.hash)
            if succeededHashes.contains(item.hash) {
                failedCooldownUntil.removeValue(forKey: item.hash)
            } else {
                failedCooldownUntil[item.hash] = now.addingTimeInterval(failureCooldownSeconds)
            }
        }
    }
}
