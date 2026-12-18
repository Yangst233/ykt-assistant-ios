import Foundation
import Network

enum AIScene: String, Codable, CaseIterable {
    case chat = "PPT 问答", quiz = "习题分析", batch = "批量分析"
}

struct AIProfile: Codable, Identifiable {
    var id = UUID()
    var name = ""
    var connection = AIConfiguration()
    var inputPrice = 0.0
    var outputPrice = 0.0
    var report: AIReport?
    var title: String { name.nonempty ?? connection.model.nonempty ?? "新配置" }
}

struct AIReport: Codable {
    var date = Date()
    var latency: Int?
    var failure: String?
    var checks: [String: String] = [:]
}

struct AIProfiles: Codable {
    var profiles = [AIProfile()]
    var selected = 0
    var routes: [String: UUID] = [:]
    var active: AIProfile {
        get { profiles[selected] }
        set { profiles[selected] = newValue }
    }

    func resolve(_ scene: AIScene) -> AIProfile {
        profiles.first { $0.id == routes[scene.rawValue] } ?? active
    }

    mutating func removeActive() {
        let id = active.id
        routes = routes.filter { $0.value != id }
        profiles.remove(at: selected)
        if profiles.isEmpty { profiles.append(AIProfile()) }
        selected = 0
    }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        if let value = try? decoder.decode(Self.self, from: data), value.profiles.indices.contains(value.selected) { return value }
        return Self(profiles: [AIProfile(connection: try decoder.decode(AIConfiguration.self, from: data))])
    }

    static func load() throws -> Self {
        guard let data = try Vault.readData(account: "ai-configuration") else { return Self() }
        return try decode(data)
    }

    func save() throws {
        for item in profiles {
            let c = item.connection
            if profiles.count == 1 && c.address.isEmpty && c.key.isEmpty && c.model.isEmpty { continue }
            _ = try c.endpoint()
            guard item.inputPrice >= 0, item.outputPrice >= 0 else { throw RainError.invalid("单价不能小于零") }
        }
        try Vault.writeData(JSONEncoder().encode(self), account: "ai-configuration")
    }
}

struct AIPreferences: Codable {
    var style = "标准"
    var language = "简体中文"
    var custom = ""
    var effort = ChatEffort.automatic
    var rounds = 6
    var streaming = true
    var markdown = true
    var expand = false
    var scroll = true
    var haptics = false
    var attach = true
    var pixels = 2048
    var history = true
    var shortcuts = "总结本页内容\n详细解释本页知识点\n提炼考试重点\n生成复习提纲\n用通俗语言解释\n根据本页出几道练习题"
    var preferSaved = true
    var saveAnswer = true
    var expandAnswer = false
    var detail = "简短"
    var skip = true
    var parallel = 1
    var interval = 0
    var retries = 0
    var wifi = false
    var timeout = 100
    var sampling = false
    var temperature = 0.7
    var topP = 1.0
    var limit = 0
    var budget = 0.0
    var system = ""

    static var current: Self {
        guard let bytes = UserDefaults.standard.data(forKey: "ai.preferences.v1"),
              let value = try? JSONDecoder().decode(Self.self, from: bytes) else { return Self() }
        return value
    }
    func save() throws {
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: "ai.preferences.v1")
    }
    var instruction: String {
        let hint = ["标准": "先说结论，再简明解释", "简洁": "直接给出结论", "详细": "系统讲解知识点",
                    "教师模式": "举例并分步骤引导学习", "考试复习": "提炼考点、易错点与记忆方法", "自定义": custom]
        return "使用\(language)回答。\(hint[style] ?? "")。\n\(system)"
    }
    func tune(_ original: JSON) -> JSON {
        var body = original
        if sampling && body["reasoning_effort"] == nil {
            body["temperature"] = temperature
            body["top_p"] = topP
        }
        if limit > 0 { body["max_tokens"] = limit }
        return body
    }
}

enum AIProbe {
    static func message(_ status: Int) -> String {
        switch status {
        case 401: return "密钥无效或已过期"
        case 402: return "余额不足，请检查账户额度"
        case 403: return "无访问权限"
        case 404: return "接口或模型不存在"
        case 429: return "请求频率或额度受限"
        case 400, 422: return "请检查模型名称、参数和输入格式"
        default: return "请检查服务可用性"
        }
    }

    static func models(_ config: AIConfiguration) async throws -> [String] {
        var copy = config
        copy.model = "list"
        let url = try copy.endpoint().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("models")
        var request = URLRequest(url: url, timeoutInterval: 20)
        if !config.key.isEmpty { request.setValue("Bearer " + config.key, forHTTPHeaderField: "Authorization") }
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.urlCache = nil
        let session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw RainError.invalid("模型列表") }
        guard (200..<300).contains(http.statusCode) else { throw RainError.invalid(message(http.statusCode)) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 4_000_000 else { throw RainError.invalid("模型列表过大") }
            data.append(byte)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? JSON
        let ids = (json?["data"] as? [JSON] ?? []).compactMap { $0.field("id").nonempty }.sorted()
        guard !ids.isEmpty else { throw RainError.invalid("未返回模型，请手动填写") }
        return ids
    }

    static func test(_ config: AIConfiguration, full: Bool, image: Data) async -> AIReport {
        var result = AIReport()
        do {
            let url = try config.endpoint()
            let start = Date()
            let prompt: JSON = ["role": "user", "content": "Reply OK"]
            let body: JSON = ["model": config.model, "messages": [prompt], "stream": false]
            _ = try await QuizAI.completion(body: body, endpoint: url, configuration: config)
            result.latency = Int(Date().timeIntervalSince(start) * 1000)
            guard full else { return result }
            for name in ["流式输出", "JSON 模式", "图片输入", "思考输出"] {
                if Task.isCancelled { break }
                var sample = body
                do {
                    if name == "流式输出" {
                        _ = try await QuizAI.conversation(body: body, endpoint: url, configuration: config, probe: true) { _ in }
                    } else {
                        if name == "JSON 模式" {
                            sample["response_format"] = ["type": "json_object"]
                            sample["messages"] = [["role":"user", "content":"Return a JSON object with ok=true."]]
                        } else if name == "图片输入" {
                            let parts: [JSON] = [["type":"text","text":"Reply only with the color of this square in English."],
                                                ChatFile(name:"sample", bytes:image).part]
                            sample["messages"] = [["role":"user", "content":parts] as JSON]
                        } else {
                            if url.host == "api.deepseek.com" { sample["thinking"] = ["type":"enabled"] }
                            sample["messages"] = [["role":"user","content":"Calculate 39*17."]]
                        }
                        let answer = try await QuizAI.completion(body: sample, endpoint: url, configuration: config)
                        if name == "JSON 模式" && (try? JSONSerialization.jsonObject(with: Data(answer.text.utf8)) as? JSON) == nil ||
                            name == "思考输出" && answer.reasoning == nil ||
                            name == "图片输入" && !answer.text.lowercased().contains("blue") {
                            result.checks[name] = "未确认"
                            continue
                        }
                    }
                    result.checks[name] = "已验证"
                } catch { result.checks[name] = "未确认" }
            }
        } catch { result.failure = error.localizedDescription }
        return result
    }
}

enum AIWiFi {
    static func available() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied && path.usesInterfaceType(.wifi))
            }
            monitor.start(queue: DispatchQueue(label: "ai.wifi.check"))
        }
    }
}
