import SwiftUI
import Vision

struct SlideExercise: Identifiable {
    let id: Int
    let problemID: String
    let kind: String
    let body: String
    let options: [String]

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
                        body: QuizAI.plain(problem.field("body")), options: options)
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

    var body: some View {
        MaterialList {
            AppSection("课件习题") {
                Text("课件标记了 \(deck.exercises.count) 页习题。图片识别会下载其余页面并在设备上查找可能的题目。")
                    .font(.footnote).foregroundStyle(.secondary)
                if scanning {
                    ProgressView("正在识别第 \(processed + 1) 页，共 \(deck.slides.count) 页")
                    Button("停止识别") { scanning = false }
                } else if deck.exercises.count < deck.slides.count {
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
            ForEach((deck.exercises + recognized).sorted { $0.id < $1.id }) { item in
                AppSection("第 \(item.id + 1) 页 · \(item.kind)") {
                    if !item.body.isEmpty { Text(item.body).textSelection(.enabled) }
                    if !item.options.isEmpty {
                        DisclosureGroup("选项（\(item.options.count)）") {
                            ForEach(item.options.indices, id: \.self) { index in Text(item.options[index]) }
                        }
                    }
                    if let q = quiz.question(item.problemID), q.presentation == live.presentationID {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(status(q)).font(.footnote).foregroundStyle(.secondary)
                        }
                        NavigationLink {
                            QuestionView(model: quiz, id: q.id)
                        } label: { NavigationRowLabel { Text("查看课堂题目") } }
                        .glassNavigationInteraction()
                    } else {
                        Text(item.problemID.isEmpty ? "无法确认发布状态" : "未检测到发布")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("定位到第 \(item.id + 1) 页并自由浏览") { jump(item.id) }
                }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("课件习题扫描")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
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

    private func status(_ question: ClassroomQuestion) -> String {
        if question.submitted { return "已提交" }
        if quiz.finished || question.deadline.map({ ContinuousClock().now >= $0 }) == true { return "已结束" }
        return question.deadline == nil ? "已发布，时限未知" : "正在作答"
    }
}
