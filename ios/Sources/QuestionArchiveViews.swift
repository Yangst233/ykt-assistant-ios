import SwiftUI

struct ArchivedQuestion: Identifiable {
    let id: String
    let title: String
    let question: ClassroomQuestion
}

@MainActor
struct LiveBatchAnalysisView: View {
    @ObservedObject var model: QuizModel
    @State private var source: (RainAPI, String, [ArchivedQuestion])?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let (api, account, questions) = source, !questions.isEmpty {
                BatchAnalysisView(api: api, account: account, questions: questions)
            } else {
                MaterialList {
                    if let error { Text(error); Button("重试") { attempt += 1 } }
                    else if source != nil { Text("雨课堂尚未返回可供分析的题目。") }
                    else { ProgressView("正在加载课堂题目") }
                }
                .wallpaperSurface()
                .appNavigationTitle("批量 AI 分析")
            }
        }
        .task(id: attempt) {
            error = nil
            do { source = try await model.batchSource() }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

@MainActor
struct HistoricalQuestionsView: View {
    let api: RainAPI
    let account: String
    let lessonID: String
    let presentations: [JSON]
    var courseName = ""
    @State private var batch: [ArchivedQuestion] = []
    @State private var problems: [String] = []
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        MaterialList {
            if loading { ProgressView("正在加载历史习题") }
            if !loading, batch.isEmpty, problems.isEmpty {
                ContentUnavailableView("暂无可查看的历史习题", systemImage: "questionmark.bubble",
                    description: Text("仅显示雨课堂对当前账号开放的题目。"))
            }
            if !problems.isEmpty {
                AppSection("部分课件加载失败") {
                    ForEach(problems.indices, id: \.self) { index in Text(problems[index]) }
                    Button("重试") { attempt += 1 }
                }
            }
            if batch.contains(where: { (1...6).contains($0.question.type) }) {
                NavigationLink {
                    BatchAnalysisView(api: api, account: account, questions: batch)
                } label: { NavigationRowLabel { Label("批量 AI 分析", systemImage: "sparkles") } }
                .glassNavigationInteraction()
            }
            ForEach(batch) { item in
                NavigationLink {
                    HistoricalQuestionDetail(api: api, item: item)
                } label: {
                    NavigationRowLabel {
                        VStack(alignment: .leading) {
                            Text(item.title)
                            let text = QuizAI.plain(item.question.specification?.field("body") ?? "")
                            if !text.isEmpty { Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                        }
                    }
                }
                .glassNavigationInteraction()
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("历史习题")
        .task(id: attempt) { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        var results: [ArchivedQuestion] = []
        var failures: [String] = []
        var seen: Set<String> = []
        for presentation in presentations {
            let id = presentation.field("presentationId")
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            let title = presentation.field("title").nonempty ?? "课件"
            do {
                let cache = "questions-" + OfflineStorage.key(lessonID + ":" + id) + ".json"
                let slides: [JSON]
                do {
                    let (_, rows) = try await api.historicalSlides(lessonID: lessonID, presentationID: id)
                    try Task.checkCancellation()
                    slides = rows
                    try? OfflineStorage.write(["slides": rows], name: cache, account: account)
                } catch {
                    try Task.checkCancellation()
                    guard let rows = OfflineStorage.read(cache, account: account)?["slides"] as? [JSON] else { throw error }
                    slides = rows
                    failures.append(title + "（显示缓存）：" + error.localizedDescription)
                }
                for (offset, slide) in slides.enumerated() {
                    let spec = slide["problem"] as? JSON
                    guard spec != nil || ["1", "true"].contains(slide.field("hasProblem").lowercased()) else { continue }
                    let problemID = spec?.field("problemId").nonempty ?? slide.field("id").nonempty ?? String(offset)
                    let key = "history:\(lessonID):\(id):\(problemID)"
                    let page = slide.field("index").nonempty ?? String(offset + 1)
                    let question = ClassroomQuestion(id: problemID, presentation: id, eventTime: 0,
                                                     specification: spec, slide: slide)
                    let prefix = courseName.isEmpty || courseName == title ? "" : courseName + " · "
                    results.append(.init(id: key, title: "\(prefix)\(title) · 第 \(page) 页", question: question))
                }
            } catch {
                guard !Task.isCancelled else { return }
                failures.append(title + "：" + error.localizedDescription)
            }
        }
        guard !Task.isCancelled else { return }
        batch = results
        problems = failures
    }
}

private struct HistoricalQuestionDetail: View {
    let api: RainAPI
    let item: ArchivedQuestion
    @State private var image: UIImage?
    @State private var imageError: String?

    var body: some View {
        MaterialList {
            AppSection("题目") {
                if let spec = item.question.specification {
                    let body = QuizAI.plain(spec.field("body"))
                    if !body.isEmpty { Text(body).textSelection(.enabled) }
                    ForEach(Array(item.question.choices.enumerated()), id: \.offset) { _, option in
                        Text(option.field("key") + "  " + QuizAI.plain(option.field("value")))
                    }
                    if let answers = spec["answers"] as? [String], !answers.isEmpty {
                        LabeledContent("雨课堂公布答案", value: answers.map(QuizAI.plain).joined(separator: "、"))
                    }
                } else { Text("雨课堂仅提供该题的课件页。").foregroundStyle(.secondary) }
                if let image { Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("题目课件页") }
                else if let imageError { Text(imageError).foregroundStyle(.secondary) }
                else if !item.question.imageURLs.isEmpty { ProgressView("正在载入题图") }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle(item.title)
        .task {
            guard !item.question.imageURLs.isEmpty else { return }
            do {
                let data = try await api.slideImage(item.question.imageURLs)
                guard let bitmap = UIImage(data: data) else { throw RainError.invalid("题图") }
                image = bitmap
            } catch { if !Task.isCancelled { imageError = error.localizedDescription } }
        }
    }
}

extension ClassroomQuestion {
    var kindLabel: String {
        switch type {
        case 1: return "单选题"
        case 2: return "多选题"
        case 3: return "投票"
        case 4: return "填空题"
        case 5: return "主观题"
        case 6: return "判断题"
        default: return "课堂题目"
        }
    }

    var previewText: String { QuizAI.plain(specification?.field("body") ?? "") }

    var optionLines: [String] {
        choices.map { $0.field("key") + "  " + QuizAI.plain($0.field("value")) }
    }

    func summary(_ value: QuizDraft) -> String {
        if isChoice {
            return zip(choices, optionLines).compactMap { choice, line in
                value.options.contains(choice.field("key")) ? line : nil
            }.joined(separator: "\n")
        }
        if type == 4 {
            return value.blanks.enumerated().map { "第 \($0.offset + 1) 空：\($0.element)" }.joined(separator: "\n")
        }
        return value.text + (value.pictures.isEmpty ? "" : "\n附图 \(value.pictures.count) 张")
    }
}

struct StoredAIAnswer: Codable, Identifiable {
    let id: String
    var title: String
    let question: String
    let answer: String
    let reason: String
    let answered: Bool
    let date: Date

    var options: [String]?
    var kind: String?
    var model: String?
    var confidence: Double?

    static func record(_ item: ArchivedQuestion, _ result: QuizSuggestion, _ model: String) -> Self {
        let q = item.question
        return Self(id: item.id, title: item.title, question: q.previewText,
                    answer: q.summary(result.draft), reason: result.reason,
                    answered: result.status == "answered", date: Date(),
                    options: q.optionLines, kind: q.kindLabel, model: model, confidence: result.confidence)
    }

    var source: String { title.components(separatedBy: " · ").first ?? title }

    static func read(account: String) -> [Self] {
        guard let data = OfflineStorage.read("answers.json", account: account)?["records"] as? String,
              let bytes = Data(base64Encoded: data) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: bytes)) ?? []
    }

    @MainActor func save(account: String) throws {
        var records = Self.read(account: account)
        let identity = id.split(separator: ":", maxSplits: 1).last
        records.removeAll { $0.id == id || ($0.id.split(separator: ":", maxSplits: 1).last == identity &&
            $0.question == question && $0.options == options) }
        records.insert(self, at: 0)
        try Self.write(records, account: account)
    }

    @MainActor static func write(_ records: [Self], account: String) throws {
        let bytes = try JSONEncoder().encode(records)
        try OfflineStorage.write(["records": bytes.base64EncodedString()], name: "answers.json", account: account)
    }
}

@MainActor
struct BatchAnalysisView: View {
    let api: RainAPI
    let account: String
    let questions: [ArchivedQuestion]
    @State private var selection: Set<String> = []
    @State private var failures: [String: String] = [:]
    @State private var results: [String: StoredAIAnswer] = [:]
    @State private var savedIDs: Set<String> = []
    @State private var active: Set<String> = []
    @State private var estimate = 0
    @State private var settings = false
    @State private var completed = 0
    @State private var total = 0
    @State private var work: [ArchivedQuestion] = []
    @State private var runID: UUID?
    @State private var confirm = false
    @State private var includeImages = false
    @State private var configuration: AIConfiguration?
    @State private var error: String?
    @Environment(\.scenePhase) private var scenePhase

    private var eligible: [ArchivedQuestion] { questions.filter { (1...6).contains($0.question.type) } }

    var body: some View {
        MaterialList {
            AppSection("批量分析") {
                Toggle("附带题目的课件截图", isOn: $includeImages).disabled(runID != nil)
                if let error { Text(error).foregroundStyle(.secondary) }
                if total > 0 { ProgressView("已处理 \(completed) / \(total) 题", value: Double(completed), total: Double(total)) }
                if total > 0 {
                    Text("有建议 \(results.values.filter { $0.answered }.count) · 待核对 \(results.values.filter { !$0.answered }.count) · 失败 \(failures.count)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if runID != nil {
                    Button("取消分析") { runID = nil }
                } else {
                    Button("AI 服务设置") { settings = true }
                    Button("开始分析（\(selection.count) 题）") {
                        prepare(eligible.filter { selection.contains($0.id) })
                    }
                    .disabled(selection.isEmpty)
                    if !failures.isEmpty {
                        Button("重试失败项") { prepare(eligible.filter { failures[$0.id] != nil }) }
                    }
                }
                NavigationLink {
                    AIAnswerLibrary(account: account)
                } label: { NavigationRowLabel { Text("查看 AI 答案库") } }
                .glassNavigationInteraction()
                .disabled(runID != nil)
            }
            AppSection("选择题目") {
                Button(selection.count == eligible.count ? "取消全选" : "全选") {
                    selection = selection.count == eligible.count ? [] : Set(eligible.map(\.id))
                }
                .disabled(runID != nil)
                if eligible.isEmpty { Text("暂无支持分析的题目") }
                ForEach(eligible) { item in
                    HStack {
                        Button {
                            if selection.remove(item.id) == nil { selection.insert(item.id) }
                        } label: {
                            Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("选择" + item.title)
                        .accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
                        .disabled(runID != nil)
                        VStack(alignment: .leading) {
                            Text(item.title).font(.subheadline.weight(.semibold))
                            Text(item.question.previewText).lineLimit(2)
                            if active.contains(item.id) { ProgressView("分析中") }
                            else if let entry = results[item.id] {
                                Text(entry.answered ? "建议 · " + entry.answer : "待核对")
                                    .font(.subheadline).foregroundStyle(Color.accentColor).lineLimit(2)
                            }
                            DisclosureGroup("题目与解析") {
                                Text(item.question.previewText).textSelection(.enabled)
                                Text(item.question.optionLines.joined(separator: "\n"))
                                if let result = results[item.id] {
                                    Text(result.answer).bold()
                                    ChatMarkdown(result.reason)
                                    Button("保存到答案库") {
                                        do { try result.save(account: account); savedIDs.insert(item.id) }
                                        catch { self.error = error.localizedDescription }
                                    }.buttonStyle(.borderless).disabled(savedIDs.contains(item.id))
                                    if savedIDs.contains(item.id) { Text("已保存").foregroundStyle(.secondary) }
                                }
                            }.font(.footnote)
                            if let failure = failures[item.id] { Text(failure).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $settings) { NavigationStack { AISettingsView() } }
        .onDisappear { runID = nil; active.removeAll() }
        .wallpaperSurface()
        .appNavigationTitle("批量 AI 分析")
        .alert("发送选中的题目？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("发送并分析") {
                savedIDs.removeAll()
                results = [:]
                failures = [:]
                runID = UUID()
            }
        } message: {
            Text("将向 \((try? configuration?.endpoint())?.host ?? "所配置的服务") 发送 \(work.count) 道题的题干和选项。文字输入粗估 \(TokenDisplay.compact(estimate)) tokens，不含图片及输出。\(includeImages ? "有题图的题目会附带课件截图。" : "")")
        }
        .onChange(of: runID) { _, value in if value == nil { active.removeAll() } }
        .task(id: runID) {
            guard let id = runID, let configuration else { return }
            await analyze(id, configuration: configuration)
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { runID = nil } }
    }

    private func prepare(_ items: [ArchivedQuestion]) {
        do {
            let config = try AIConfiguration.load(.batch)
            _ = try config.endpoint()
            configuration = config
            let known = AIPreferences.current.skip ? StoredAIAnswer.read(account: account) : []
            work = items.filter { item in
                !known.contains { $0.answered && $0.id == item.id && $0.question == item.question.previewText && $0.options == item.question.optionLines }
            }
            guard !work.isEmpty else { error = "已跳过有答案的题目，可在批量设置中关闭跳过。"; return }
            estimate = work.reduce(0) { $0 + 260 + $1.question.previewText.count + $1.question.optionLines.joined().count }
            error = nil
            confirm = true
        } catch { self.error = error.localizedDescription }
    }

    private func analyze(_ id: UUID, configuration: AIConfiguration) async {
        total = work.count
        completed = 0
        let images = includeImages
        let prefs = AIPreferences.current
        await withTaskGroup(of: Void.self) { group in
            for (index, item) in work.enumerated() {
                if index >= prefs.parallel { _ = await group.next() }
                if index > 0 && prefs.interval > 0 { try? await Task.sleep(for: .seconds(prefs.interval)) }
                guard runID == id, !Task.isCancelled else { group.cancelAll(); break }
                group.addTask { @MainActor in
                    guard runID == id, !Task.isCancelled else { return }
                    active.insert(item.id)
                    defer {
                        if runID == id { active.remove(item.id); completed += 1 }
                    }
                    let q = item.question
                    for attempt in 0...prefs.retries {
                        do {
                            try Task.checkCancellation()
                            if prefs.wifi, !(await AIWiFi.available()) { throw RainError.invalid("批量分析需要 Wi-Fi") }
                            let image = images && !q.imageURLs.isEmpty ? try await api.slideImage(q.imageURLs, wifiOnly: prefs.wifi) : nil
                            let result = try await QuizAI.analyze(q, configuration: configuration, image: image, account: account, batch: true)
                            try Task.checkCancellation()
                            guard runID == id else { return }
                            let entry = StoredAIAnswer.record(item, result, configuration.model)
                            if prefs.saveAnswer { try entry.save(account: account); savedIDs.insert(item.id) }
                            results[item.id] = entry
                            failures[item.id] = nil
                            return
                        } catch {
                            guard runID == id, !Task.isCancelled else { return }
                            if let network = error as? URLError, [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet].contains(network.code), attempt < prefs.retries {
                                try? await Task.sleep(for: .seconds(attempt + 1))
                                continue
                            }
                            failures[item.id] = error.localizedDescription
                            return
                        }
                    }
                }
            }
        }
        if runID == id { runID = nil }
    }
}

struct AIAnswerLibrary: View {
    let account: String?
    var lessonIDs: Set<String>? = nil
    @State private var search = ""
    @State private var filter = 0
    @State private var source = ""
    @State private var answers: [StoredAIAnswer] = []
    @State private var pending: StoredAIAnswer?
    @State private var error: String?

    @EnvironmentObject private var app: AppModel

    private var displayed: [StoredAIAnswer] {
        let names = app.lessonCourseNames
        return answers.filter { record in
            guard let lessonIDs else { return true }
            return CourseItem.belongs(record.id, to: lessonIDs)
        }.map { entry in
            let parts = entry.id.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count >= 4, parts[0] == "live" else { return entry }
            let lesson = String(parts[1])
            guard entry.source == "课堂 " + lesson || entry.source == "课堂习题" else { return entry }
            var copy = entry
            copy.title = (names[lesson] ?? "课堂习题") + String(entry.title.dropFirst(entry.source.count))
            return copy
        }
    }

    private func matches(_ answers: [StoredAIAnswer]) -> [StoredAIAnswer] {
        answers.filter { entry in
            let fields = [entry.title, entry.question, entry.answer, entry.reason] + (entry.options ?? [])
            return (filter == 0 || entry.answered == (filter == 1)) &&
                (source.isEmpty || source == entry.source) &&
                (search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        MaterialList {
            let entries = displayed
            if entries.isEmpty {
                ContentUnavailableView("暂无分析记录", systemImage: "tray",
                    description: Text(lessonIDs == nil ? "单题和批量分析结果会自动保存在本机。" : "仅显示已关联课堂的分析。可在课程详情加载更早的动态。"))
            } else {
                AppSection("筛选") {
                    Picker("分析状态", selection: $filter) {
                        Text("全部").tag(0)
                        Text("有建议").tag(1)
                        Text("待核对").tag(2)
                    }.pickerStyle(.segmented)
                    Menu {
                        Picker("来源", selection: $source) {
                            Text("全部来源").tag("")
                            ForEach(Set(entries.map(\.source)).sorted(), id: \.self) { Text($0).tag($0) }
                        }
                    } label: {
                        HStack {
                            Text("来源").foregroundStyle(.primary)
                            Spacer()
                            Text(source.isEmpty ? "全部来源" : source).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                        }.contentShape(Rectangle())
                    }
                }
                let rows = matches(entries)
                if rows.isEmpty {
                    ContentUnavailableView("没有匹配的记录", systemImage: "magnifyingglass")
                    Button("清除筛选") { search = ""; source = ""; filter = 0 }
                }
                ForEach(rows) { entry in
                    NavigationLink {
                        AnswerDetail(entry: entry)
                    } label: {
                        NavigationRowLabel {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(entry.title).font(.footnote).foregroundStyle(.secondary)
                                Text(entry.question.isEmpty ? entry.kind ?? "查看记录" : entry.question)
                                    .font(.body.weight(.medium)).lineLimit(2)
                                Text(entry.answered ? "建议 · " + entry.answer : "待核对")
                                    .font(.subheadline).lineLimit(2).foregroundStyle(Color.accentColor)
                                Text(entry.date.formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .glassNavigationInteraction()
                    .contextMenu {
                        Button("删除记录", role: .destructive) { pending = entry }
                    }
                }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("AI 答案库")
        .searchable(text: $search, prompt: "搜索题目、选项、答案或解析")
        .onAppear { answers = account.map(StoredAIAnswer.read(account:)) ?? [] }
        .onChange(of: account) { _, value in
            pending = nil; source = ""; search = ""; filter = 0
            answers = value.map(StoredAIAnswer.read(account:)) ?? []
        }
        .alert("删除这条分析记录？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { entry in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                guard let account else { return }
                do {
                    let records = StoredAIAnswer.read(account: account).filter { $0.id != entry.id || $0.date != entry.date }
                    try StoredAIAnswer.write(records, account: account)
                    answers = records
                } catch { self.error = error.localizedDescription }
            }
        }
        .alert("删除失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") {}
        } message: { Text(error ?? "") }
    }
}

private struct AnswerDetail: View {
    let entry: StoredAIAnswer
    var body: some View {
        MaterialList {
            AppSection(entry.kind ?? "题目") {
                Text(entry.title).font(.footnote).foregroundStyle(.secondary)
                if !entry.question.isEmpty { Text(entry.question).textSelection(.enabled) }
                if let options = entry.options, !options.isEmpty {
                    Text(options.joined(separator: "\n\n")).textSelection(.enabled)
                }
            }
            AppSection("AI 建议") {
                Text(entry.answered ? entry.answer : "模型未给出答案，请核对原题").font(.headline).textSelection(.enabled)
                if let score = entry.confidence {
                    Text("模型自评 \(score.formatted(.percent.precision(.fractionLength(0))))").font(.footnote)
                }
            }
            if !entry.reason.isEmpty {
                AppSection("解析") { Text(entry.reason).textSelection(.enabled) }
            }
            AppSection("分析信息") {
                if let model = entry.model { Text(model) }
                Text(entry.date.formatted()).foregroundStyle(.secondary)
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("分析详情")
    }
}
