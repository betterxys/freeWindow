import Foundation

public enum OpenAIChatRequestBuilder {
    /// Hunyuan Hy4/Hy3 chat endpoints default to slow thinking (`reasoning_effort = "high"`),
    /// which exhausts short `max_tokens` budgets or hits the 8s timeout unless `"no_think"` is sent.
    public static func requiresNoThinkReasoningEffort(model: String) -> Bool {
        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return normalized.split(separator: "#").contains { seg in
            seg.hasPrefix("hy4") || seg.hasPrefix("hunyuan")
        }
    }

    public static func buildAdvicePayload(
        model: String,
        systemPrompt: String,
        userContent: String,
        temperature: Double = 0.4,
        maxTokens: Int = 160
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "temperature": temperature,
            "max_tokens": maxTokens,
            "messages": [
                [
                    "role": "system",
                    "content": systemPrompt
                ],
                [
                    "role": "user",
                    "content": userContent
                ]
            ]
        ]
        if requiresNoThinkReasoningEffort(model: model) {
            body["reasoning_effort"] = "no_think"
        }
        return body
    }
}
