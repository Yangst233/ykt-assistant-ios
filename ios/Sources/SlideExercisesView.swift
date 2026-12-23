import SwiftUI
import Vision

struct SlideExercise: Identifiable {
    let id: Int
    let problemID: String
    let kind: String
    let body: String
    let options: [String]

    var specification: JSON = [:]

    func archived(deck: Deck, live: Deck.LiveContext, course: String) -> ArchivedQuestion {
        let key = problemID.isEmpty ? "scan-page-\(id + 1)" : problemID
        let urls = deck.slides[id]
        let slide = Dictionary(uniqueKeysWithValues: zip(["cover", "coverAlt", "thumbnail"], urls))
        var q = ClassroomQuestion(id: key, presentation: live.presentationID, eventTime: 0,
                                  deadline: nil, specification: specification, slide: slide)
        if !(1...6).contains(q.type) || (q.isChoice && q.keys.isEmpty) || (q.type == 4 && q.blankCount == 0) {
            q.specification = ["problemType": 5, "body": ([body] + options).joined(separator: "\n")]
        }
        let source = course.isEmpty || course == deck.title ? deck.title : course + " · " + deck.title
        return ArchivedQuestion(id: "live:\(live.lessonID):\(live.presentationID):\(key)",
                                title: source + " · 第 \(id + 1) 页", question: q)
    }

    static func scan(_ rows: [JSON]) -> [Self] {
        rows.enumerated().compactMap { index, row in
            let problem = row["problem"] as? JSON ?? [:]
            guard !problem.field("problemId").isEmpty || !problem.field("body").isEmpty ||
                    !problem.field("problemType").isEmpty || ["1", "true"].contains(row.field("hasProblem").lowercased())
            else { return nil }
            let types = ["1": "单选题", "2": "多选题", "3": "投票", "4": "填空题", "5": "主观题", "6": "判断题"]
            let options = (problem["options"] as? [JSON] ?? []).map {
                $0.field("key") + "  " + QuizAI.plain($0.field("value"))
            }
            return Self(id: index, problemID: problem.field("problemId"),
                        kind: types[problem.field("problemType")] ?? "习题",
                        body: QuizAI.plain(problem.field("body")), options: options, specification: problem)
        }
    }

    static func recognize(_ data: Data, page: Int) async throws -> Self? {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(data: data, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: "\n")
        let choices = lines.filter { $0.range(of: #"^[A-F][.、．:：)）]"#, options: .regularExpression) != nil }
        guard choices.count >= 2 || text.range(of: #"单选题|多选题|判断题|填空题|简答题|选择题|[？?]"#,
                                               options: .regularExpression) != nil else { return nil }
        return Self(id: page, problemID: "", kind: "疑似习题（图片识别）", body: text, options: [])
    }
}

@MainActor
struct SlideExercisesView: View {
    let deck: Deck
    let api: RainAPI
    let live: Deck.LiveContext
    @ObservedObject var quiz: QuizModel
    let jump: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var recognized: [SlideExercise] = []
    @State private var scanning = false
    @State private var processed = 0
    @State private var failed = 0

    @State private var filter = 0
    @State private var saved: [String: StoredAIAnswer] = [:]
    @State private var drafts: [String: StoredAIAnswer] = [:]
    @State private var retained: Set<String> = []
    @State private var pending: ArchivedQuestion?
    @State private var analyzing: String?
    @State private var worker: Task<Void, Never>?
    @State private var failure: String?
    @State private var settings = false
    private var account: String { api.service.rawValue + ":" + api.userID }
    private var items: [SlideExercise] { (deck.exercises + recognized).sorted { $0.id < $1.id } }
    private func archive(_ item: SlideExercise) -> ArchivedQuestion {
        item.archived(deck: deck, live: live, course: quiz.courseName)
    }

    private func answer(_ item: ArchivedQuestion) -> StoredAIAnswer? {
        guard let entry = drafts[item.id] ?? saved[item.id],
              entry.question == item.question.previewText, entry.options == item.question.optionLines else { return nil }
        return entry
    }

    private func refresh() {
        saved = Dictionary(StoredAIAnswer.read(account: account).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        drafts = drafts.filter { key, value in (saved[key]?.date ?? .distantPast) < value.date }
    }

    private func save(_ entry: StoredAIAnswer) {
        do {
            try entry.save(account: account)
            drafts[entry.id] = nil
            saved[entry.id] = entry
        } catch { failure = error.localizedDescription }
    }

    private func analyze(_ item: ArchivedQuestion, image: Bool) {
        analyzing = item.id
        worker = Task {
            defer { analyzing = nil }
            do {
                let config = try AIConfiguration.load(.quiz)
                let data = image ? try await api.slideImage(item.question.imageURLs) : nil
                try Task.checkCancellation()
                let suggestion = try await QuizAI.analyze(item.question, configuration: config, image: data, account: account)
                try Task.checkCancellation()
                let result = StoredAIAnswer.record(item, suggestion, config.model)
                retained.insert(item.id)
                drafts[item.id] = result
                if AIPreferences.current.saveAnswer { save(result) }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    var body: some View {
        let all = items
        let visible = all.filter { item in
            let q = archive(item)
            if retained.contains(q.id) { return true }
            if filter == 1 { return answer(q)?.answered != true }
            if filter == 2 { return answer(q) != nil && drafts[q.id] == nil }
            return true
        }
        MaterialList {
            AppSection(deck.title) {
                HStack {
                    Label("\(all.count) 道习题", systemImage: "doc.text.magnifyingglass").font(.headline)
                    Spacer()
                    NavigationLink { AIAnswerLibrary(account: account, lessonIDs: [live.lessonID]) } label: {
                        Label("答案库", systemImage: "tray.full")
                    }.buttonStyle(.borderless)
                }
                NavigationLink {
                    BatchAnalysisView(api: api, account: account, questions: visible.map(archive))
                } label: { NavigationRowLabel { Label("批量 AI 分析（\(visible.count)）", systemImage: "sparkles") } }
                .glassNavigationInteraction()
                .disabled(visible.isEmpty || analyzing != nil)
                if scanning {
                    ProgressView("正在识别第 \(processed + 1) 页，共 \(deck.slides.count) 页")
                    Button("停止识别") { scanning = false }
                } else if deck.exercises.count < deck.slides.count {
                    Text("下载其余页面并在设备上识别，不会自动发送给 AI。").font(.footnote).foregroundStyle(.secondary)
                    Button(processed == 0 ? "识别其他页面" : "重新识别图片") {
                        processed = 0
                        failed = 0
                        recognized = []
                        scanning = true
                    }
                    if processed > 0 {
                        Text("已检查 \(processed) 页，发现 \(recognized.count) 页疑似习题，\(failed) 页读取失败。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Picker("筛选习题", selection: $filter) {
                Text("全部").tag(0)
                Text("待解答").tag(1)
                Text("已保存").tag(2)
            }.pickerStyle(.segmented)
            if visible.isEmpty {
                ContentUnavailableView("暂无匹配的习题", systemImage: "doc.text.magnifyingglass")
            }
            ForEach(visible) { item in
                Section { card(item, archive(item)) }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("课件习题扫描")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            ToolbarItem(placement: .primaryAction) { Button("AI 设置", systemImage: "slider.horizontal.3") { settings = true } }
        }
        .onChange(of: filter) { _, _ in retained.removeAll() }
        .onAppear { refresh() }
        .onDisappear { worker?.cancel() }
        .sheet(isPresented: $settings) { NavigationStack { AISettingsView() } }
        .alert("分析这道题？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            if !item.question.previewText.isEmpty {
                Button("仅发送文字") { analyze(item, image: false) }
            }
            if !item.question.imageURLs.isEmpty {
                Button("附带本页截图") { analyze(item, image: true) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("将向 \((try? AIConfiguration.load(.quiz).endpoint())?.host ?? "所配置的 AI 服务") 发送题干和选项。分析不会提交课堂答案。")
        }
        .alert("操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") {}
        } message: { Text(failure ?? "") }
        .task(id: scanning) {
            guard scanning else { return }
            let known = Set(deck.exercises.map(\.id))
            for page in deck.slides.indices {
                guard scanning, !Task.isCancelled else { return }
                if !known.contains(page) {
                    do {
                        let data = try await deck.pageData(page, api: api)
                        try Task.checkCancellation()
                        let match = try await SlideExercise.recognize(data, page: page)
                        try Task.checkCancellation()
                        if let match { recognized.append(match) }
                    } catch {
                        guard !Task.isCancelled else { return }
                        failed += 1
                    }
                }
                processed = page + 1
            }
            scanning = false
        }
    }

    private func card(_ item: SlideExercise, _ source: ArchivedQuestion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("第 \(item.id + 1) 页").bold().foregroundStyle(.blue)
                    .padding(.horizontal, 9).padding(.vertical, 5).background(.blue.opacity(0.12), in: Capsule())
                Text(item.kind).foregroundStyle(.secondary)
                Spacer()
                if let q = quiz.question(item.problemID), q.presentation == live.presentationID {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        NavigationLink { QuestionView(model: quiz, id: q.id) } label: {
                            Label(status(q), systemImage: "arrow.up.right")
                        }
                    }
                } else if !item.problemID.isEmpty {
                    Text("未检测到发布").foregroundStyle(.secondary)
                }
            }.font(.caption)
            Text(item.body.isEmpty ? "请查看原页中的图片题" : item.body)
                .font(.body.weight(.medium)).lineSpacing(4).textSelection(.enabled)
            if !item.options.isEmpty {
                DisclosureGroup("选项 · \(item.options.count)") {
                    ForEach(item.options.indices, id: \.self) { index in
                        Text(item.options[index]).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    }
                }.font(.subheadline)
            }
            if let entry = answer(source) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(entry.answered ? "参考答案  " + entry.answer : "待核对").bold().textSelection(.enabled)
                    if !entry.reason.isEmpty {
                        DisclosureGroup("查看解析") { ChatMarkdown(entry.reason) }
                    }
                    if drafts[source.id] != nil {
                        Button("保存到答案库", systemImage: "tray.and.arrow.down") { save(entry) }
                    } else {
                        Label("已保存到答案库", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            }
            HStack {
                Button("查看原页", systemImage: "rectangle.on.rectangle") { jump(item.id) }.buttonStyle(.bordered)
                Spacer()
                if analyzing == source.id {
                    ProgressView()
                    Button("停止") { worker?.cancel() }
                } else {
                    Button { pending = source } label: {
                        Label(answer(source) == nil ? "AI 分析" : "重新分析", systemImage: "sparkles")
                    }.buttonStyle(.borderedProminent).tint(.indigo).disabled(analyzing != nil)
                }
            }.font(.subheadline.weight(.medium))
        }.padding(.vertical, 8).buttonStyle(.borderless)
    }

    private func status(_ question: ClassroomQuestion) -> String {
        if question.submitted { return "已提交" }
        if quiz.finished || question.deadline.map({ ContinuousClock().now >= $0 }) == true { return "已结束" }
        return question.deadline == nil ? "已发布，时限未知" : "正在作答"
    }
}
