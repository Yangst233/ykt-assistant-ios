import Foundation

struct SlideStream {
    private var content = ""
    private var reasoning = ""
    private var input: Int?
    private var output: Int?
    private(set) var finished = false
    private(set) var done = false
    var hasContent: Bool { !content.isEmpty || !reasoning.isEmpty }

    mutating func consume(_ line: String) throws {
        let data = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if data == "[DONE]" { done = true; return }
        guard !data.isEmpty else { return }
        guard let packet = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? JSON,
              packet["error"] == nil else { throw RainError.invalid("AI 流式响应异常") }
        if let usage = packet["usage"] as? JSON {
            input = Int(usage.field("prompt_tokens")) ?? Int(usage.field("input_tokens")) ?? input
            output = Int(usage.field("completion_tokens")) ?? Int(usage.field("output_tokens")) ?? output
        }
        guard let choice = (packet["choices"] as? [JSON])?.first else { return }
        let finish = choice.field("finish_reason")
        if !finish.isEmpty {
            guard finish == "stop" else { throw RainError.invalid("AI 未返回完整回答") }
            finished = true
        }
        guard let delta = (choice["delta"] ?? choice["message"]) as? JSON else { return }
        guard delta.field("refusal").isEmpty else { throw RainError.invalid("AI 未返回回答") }
        reasoning += delta.field("reasoning_content").nonempty ?? delta.field("reasoning").nonempty ?? delta.field("reasoning_summary")
        if let parts = delta["content"] as? [JSON] {
            content += parts.filter { $0.field("type") == "text" }.map { $0.field("text") }.joined()
        } else { content += delta.field("content") }
    }

    var snapshot: AICompletion {
        var answer = content.trimmingCharacters(in: .whitespacesAndNewlines)
        var trace = reasoning
        if answer.hasPrefix("<think>") {
            answer.removeFirst(7)
            if let close = answer.range(of: "</think>") {
                if trace.isEmpty { trace = String(answer[..<close.lowerBound]) }
                answer = String(answer[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                if trace.isEmpty {
                    trace = answer
                    if let last = trace.lastIndex(of: "<"), "</think>".hasPrefix(trace[last...]) {
                        trace = String(trace[..<last])
                    }
                }
                answer = ""
            }
        } else if "<think>".hasPrefix(answer) { answer = "" }
        return AICompletion(text: answer, reasoning: trace.trimmingCharacters(in: .whitespacesAndNewlines).nonempty,
                            input: input, output: output)
    }
}

extension QuizAI {
    static func conversation(body: JSON, endpoint: URL, configuration: AIConfiguration,
                             includeUsage: Bool = true, probe: Bool = false, update: @escaping @MainActor (AICompletion) -> Void) async throws -> AICompletion {
        try Task.checkCancellation()
        var stream = SlideStream()
        var payload = body
        payload["stream"] = true
        if includeUsage { payload["stream_options"] = ["include_usage": true] }
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        settings.timeoutIntervalForResource = Double(AIPreferences.current.timeout) * 2.4
        let session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, timeoutInterval: Double(AIPreferences.current.timeout))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if !configuration.key.isEmpty { request.setValue("Bearer " + configuration.key, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw RainError.invalid("AI 响应") }
        let status = http.statusCode
        if [400, 406, 415, 422, 501].contains(status) {
            try Task.checkCancellation()
            if includeUsage && (status == 400 || status == 422) {
                var detail = Data()
                for try await byte in bytes {
                    if detail.count >= 8192 { break }
                    detail.append(byte)
                }
                if String(decoding: detail, as: UTF8.self).contains("stream_options") {
                    return try await conversation(body: body, endpoint: endpoint, configuration: configuration,
                                                  includeUsage: false, probe: probe, update: update)
                }
            }
            try Task.checkCancellation()
            if probe { throw RainError.invalid("未检测到流式响应") }
            return try await completion(body: body, endpoint: endpoint, configuration: configuration)
        }
        guard (200..<300).contains(status) else { throw RainError.invalid("AI 接口 HTTP \(status)") }

        var raw = ""
        var size = 0
        var last = Date.distantPast
        var sawEvent = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            size += line.utf8.count
            guard size <= 4 * 1024 * 1024 else { throw RainError.invalid("AI 响应过大") }
            if line.hasPrefix("data:") {
                sawEvent = true
                try stream.consume(String(line.dropFirst(5)))
                if stream.done { break }
                if stream.hasContent && Date().timeIntervalSince(last) >= 0.06 {
                    last = Date()
                    await update(stream.snapshot)
                }
            } else if !sawEvent && !line.hasPrefix(":") && !line.hasPrefix("event:") {
                raw += line + "\n"
            }
        }
        try Task.checkCancellation()
        if probe && !sawEvent { throw RainError.invalid("未检测到流式响应") }
        if !sawEvent && !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try decodeCompletion(Data(raw.utf8))
        }
        if !stream.hasContent {
            if probe { throw RainError.invalid("未检测到流式响应") }
            return try await completion(body: body, endpoint: endpoint, configuration: configuration)
        }
        let result = stream.snapshot
        guard (stream.done || stream.finished), !result.text.isEmpty else {
            throw RainError.invalid("回答中断，请重试")
        }
        return result
    }
}
