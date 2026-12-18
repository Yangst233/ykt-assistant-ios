import SwiftUI
import Charts

struct AIUsage: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    let scene: AIScene
    let host: String
    let model: String
    let input: Int
    let output: Int
    let estimated: Bool
    let cost: Double?
    var total: Int { input + output }

    static func read(_ account: String) -> [Self] {
        guard let url = try? OfflineStorage.directory(account).appendingPathComponent("ai-usage.json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    @MainActor static func log(_ answer: AICompletion, config: AIConfiguration, scene: AIScene,
                               account: String, characters: Int) {
        guard let url = try? OfflineStorage.directory(account).appendingPathComponent("ai-usage.json") else { return }
        let profile = try? AIProfiles.load().resolve(scene)
        let input = max(0, answer.input ?? characters / 2)
        let output = max(0, answer.output ?? (answer.text.count + (answer.reasoning?.count ?? 0)) / 2)
        var price: Double?
        if let profile, profile.connection.address == config.address, profile.connection.model == config.model,
           profile.inputPrice > 0, profile.outputPrice > 0 {
            price = (Double(input) * profile.inputPrice + Double(output) * profile.outputPrice) / 1_000_000
        }
        let entry = Self(scene: scene, host: (try? config.endpoint().host) ?? "", model: config.model,
                         input: input, output: output, estimated: answer.input == nil || answer.output == nil, cost: price)
        var records = read(account)
        records.append(entry)
        do { try JSONEncoder().encode(records).write(to: url, options: [.atomic, .completeFileProtection]) }
        catch { return }
        let limit = AIPreferences.current.budget
        if limit > 0, let price {
            let spent = records.filter { Calendar.current.isDate($0.date, equalTo: Date(), toGranularity: .month) }
                .compactMap(\.cost).reduce(0, +)
            if spent >= limit && spent - price < limit {
                NotificationCenter.default.post(name: .aiBudgetReached, object: account)
            }
        }
    }
}

extension Notification.Name {
    static let aiBudgetReached = Notification.Name("ai.budget.reached")
}

struct AIUsageView: View {
    let account: String
    @State private var range = "本月"
    @State private var group = "场景"
    @State private var records: [AIUsage] = []
    private var filtered: [AIUsage] {
        let periods: [String: Calendar.Component] = ["今日": .day, "本周": .weekOfYear, "本月": .month]
        guard let unit = periods[range], let interval = Calendar.current.dateInterval(of: unit, for: .now) else { return records }
        return records.filter { interval.contains($0.date) }
    }
    private func category(_ item: AIUsage) -> String {
        group == "场景" ? item.scene.rawValue : group == "模型" ? item.model : item.host
    }
    var body: some View {
        let items = filtered
        let groups = Dictionary(grouping: items, by: category)
        let unit: Calendar.Component = range == "今日" ? .hour : range == "全部" ? .month : .day
        let periods = Dictionary(grouping: items) { Calendar.current.dateInterval(of: unit, for: $0.date)?.start ?? $0.date }
        MaterialList {
            AppSection("本机用量") {
                Picker("时间", selection: $range) {
                    ForEach(["今日","本周","本月","全部"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 14) {
                    Text(TokenDisplay.compact(items.map(\.total).reduce(0,+)) + " tokens").font(.largeTitle.bold())
                    Chart(periods.keys.sorted(), id: \.self) { date in
                        BarMark(x: .value("时间", date, unit: unit),
                                y: .value("Tokens", periods[date]?.map(\.total).reduce(0,+) ?? 0))
                            .foregroundStyle(Color.indigo.gradient).cornerRadius(4)
                    }.frame(height: 144)
                }
                LabeledContent("输入", value: TokenDisplay.compact(items.map(\.input).reduce(0,+)))
                LabeledContent("输出", value: TokenDisplay.compact(items.map(\.output).reduce(0,+)))
                LabeledContent("成功请求", value: "\(items.count) 次，其中 \(items.filter(\.estimated).count) 次含估算")
                LabeledContent("估算费用", value: String(format: "¥%.4f", items.compactMap(\.cost).reduce(0,+)))
                Text("只统计本机成功的问答和分析。缺少用量时按文字粗估，不含图片。未配置双向单价的 \(items.filter { $0.cost == nil }.count) 次请求未计费。以服务商账单为准。").font(.footnote).foregroundStyle(.secondary)
            }
            AppSection("用量分布") {
                Picker("分类", selection: $group) {
                    ForEach(["场景","模型","服务商"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented)
                ForEach(groups.keys.sorted(), id: \.self) { name in
                    LabeledContent(name, value: TokenDisplay.compact(groups[name]?.map(\.total).reduce(0,+) ?? 0))
                }
            }
        }.wallpaperSurface().appNavigationTitle("Token 用量").task { records = AIUsage.read(account) }
    }
}

struct AIPrivacyView: View {
    let account: String
    let profiles: AIProfiles
    @State private var action = ""
    @State private var notice = ""
    @State private var bytes = 0
    @State private var markdown = ""
    @State private var confirm = false
    private func refresh() {
        do {
            let folder = try SlideThread.directory(account)
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            markdown = try SlideThread.list(account).map { chat in
                let text = chat.turns.map { "## " + $0.question + "\n\n" + ($0.reply ?? "未完成") }.joined(separator: "\n\n")
                return "# \(chat.title) · 第 \(chat.page) 页\n\n" + text
            }.joined(separator: "\n\n---\n\n")
        } catch { notice = error.localizedDescription }
    }
    private func clear() {
        do {
            if action == "清除答案库" { try StoredAIAnswer.write([], account: account) }
            else {
                let folder = try SlideThread.directory(account)
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                for file in files where action == "清除全部对话" || UUID(uuidString: file.pathExtension) != nil {
                    try FileManager.default.removeItem(at: file)
                }
            }
            notice = "已完成"
        } catch { notice = error.localizedDescription }
        refresh()
    }
    var body: some View {
        MaterialList {
            AppSection("发送目标 · 保存后生效") {
                ForEach(AIScene.allCases, id: \.self) { scene in
                    LabeledContent(scene.rawValue, value: (try? profiles.resolve(scene).connection.endpoint().host) ?? "未配置")
                }
                Text("问答会发送问题、选中图片、文件内容和近期对话。分析会发送题目、选项和勾选的题图。密钥仅保存在本机钥匙串。").font(.footnote)
            }
            AppSection("当前账号") {
                LabeledContent("对话及附件", value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                if !markdown.isEmpty { ShareLink(item: markdown) { Label("分享 Markdown 文本", systemImage: "square.and.arrow.up") } }
                ForEach(["清除附件缓存","清除全部对话","清除答案库"], id: \.self) { name in
                    Button(name, role: .destructive) { action = name; confirm = true }
                }
                if !notice.isEmpty { Text(notice).font(.footnote) }
            }
        }.wallpaperSurface().appNavigationTitle("数据与隐私").onAppear { refresh() }
        .confirmationDialog(action, isPresented: $confirm, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) { clear() }
        } message: { Text("立即生效，无法撤销。删除附件后需要重新添加才能重试未完成的问题。") }
    }
}
