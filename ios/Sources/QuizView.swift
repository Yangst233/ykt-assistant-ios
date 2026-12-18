import SwiftUI
import PhotosUI

struct ClassroomQuestionsView: View {
    @ObservedObject var model: QuizModel
    var body: some View {
        MaterialList {
            if model.questions.isEmpty {
                ContentUnavailableView("尚未收到课堂题目", systemImage: "questionmark.bubble")
            } else {
                NavigationLink {
                    LiveBatchAnalysisView(model: model)
                } label: { NavigationRowLabel { Label("批量 AI 分析", systemImage: "sparkles") } }
                .glassNavigationInteraction()
            }
            ForEach(Array(model.questions.enumerated().reversed()), id: \.element.id) { index, q in
                NavigationLink {
                    QuestionView(model: model, id: q.id)
                } label: {
                    NavigationRowLabel {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("第 \(index + 1) 题 · \(q.kindLabel)").font(.headline)
                                Spacer()
                                if model.analyzingID == q.id { ProgressView() }
                                else if let result = model.suggestions[q.id], result.round == q.round {
                                    Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
                                        .accessibilityLabel("已分析")
                                }
                            }
                            if !q.previewText.isEmpty { Text(q.previewText).lineLimit(2) }
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                let seconds = q.deadline.map { ContinuousClock().now.duration(to: $0).components.seconds }
                                let ended = model.finished || (seconds ?? 1) <= 0
                                let state = q.submitted ? "已提交" : q.sending ? "提交中" : ended ? "已结束" : "待作答"
                                Text(state + (q.submitted || ended ? "" : seconds.map { " · 剩余 \($0) 秒" } ?? ""))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(q.submitted ? Color.green : ended ? Color.secondary : Color.accentColor)
                            }
                        }
                    }
                }
                .glassNavigationInteraction()
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("课堂题目")
    }
}

struct QuestionView: View {
    @ObservedObject var model: QuizModel
    let id: String
    @State private var confirmSubmit = false
    @State private var confirmAI = false
    @State private var confirmApply = false
    @State private var useImage = false
    @State private var settings = false
    @State private var localError: String?
    @State private var configuration: AIConfiguration?
    @State private var confirmRound: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @State private var photos: [PhotosPickerItem] = []
    @State private var showAnalysis = false
    @State private var photoProgress: String?

    var body: some View {
        MaterialList {
            if let q = model.question(id) {
                if let spec = q.specification {
                    Section {
                        let text = QuizAI.plain(spec.field("body"))
                        if !text.isEmpty { Text(text).textSelection(.enabled) }
                        if !q.imageURLs.isEmpty { QuestionImage(model: model, q: q) }
                    }
                    AppSection(q.kindLabel + " · 我的答案") { answer(q) }
                        .disabled(q.sending || q.submitted)
                    if let suggestion = model.suggestions[id], suggestion.round == q.round {
                        suggestionSection(q)
                    }
                } else if model.loading.contains(id) {
                    ProgressView("正在载入题目")
                } else {
                    Button("载入题目") { model.load(id) }
                }
            } else {
                ContentUnavailableView("题目已不可用", systemImage: "questionmark.circle")
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("课堂题目")
        .safeAreaInset(edge: .top) {
            if let q = model.question(id) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let remaining = q.deadline.map { ContinuousClock().now.duration(to: $0).components.seconds }
                    let urgent = !model.finished && !q.submitted && remaining.map { $0 >= 0 && $0 <= 30 } == true
                    Text(status(q)).font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(urgent ? Color.orange : .primary)
                        .frame(maxWidth: .infinity).padding(8).background(.bar)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let q = model.question(id), (1...6).contains(q.type), !q.submitted {
                HStack(spacing: 12) {
                    Button { showAnalysis = true } label: {
                        Label(model.analyzingID == id ? "分析中" : "AI 分析", systemImage: "sparkles")
                    }.buttonStyle(.bordered)
                    Button("确认答案") { confirmRound = q.round; confirmSubmit = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(q.sending || photoProgress != nil || !photos.isEmpty)
                }
                .controlSize(.large).frame(maxWidth: .infinity).padding(8).background(.bar)
            }
        }
        .onChange(of: model.question(id)?.round, initial: true) { _, _ in
            photos = []
            if model.question(id)?.specification == nil { model.load(id) }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { photos = [] } }
        .task(id: photos) {
            guard !photos.isEmpty, let q = model.question(id) else { return }
            let selection = photos
            defer { if photos == selection { photos = []; photoProgress = nil } }
            do {
                for (index, photo) in selection.enumerated() {
                    try Task.checkCancellation()
                    photoProgress = "正在上传图片 \(index + 1) / \(selection.count)"
                    guard let data = try await photo.loadTransferable(type: Data.self) else {
                        throw RainError.invalid("无法读取所选图片")
                    }
                    try Task.checkCancellation()
                    try await model.uploadPicture(data, id: id, round: q.round)
                }
            } catch {
                if !Task.isCancelled { localError = error.localizedDescription }
            }
        }
        .onChange(of: photos) { _, selection in if selection.isEmpty { photoProgress = nil } }
        .sheet(isPresented: $showAnalysis) {
            NavigationStack {
                MaterialList {
                    if let q = model.question(id) {
                        suggestionSection(q)
                        aiSection(q)
                    }
                    Button("AI 服务设置") { settings = true }
                }
                .appNavigationTitle("AI 分析")
                .toolbar { Button("完成") { showAnalysis = false } }
                .sheet(isPresented: $settings) { NavigationStack { AISettingsView() } }
                .alert("发送题目以获取 AI 建议", isPresented: $confirmAI) {
                    Button("取消", role: .cancel) {}
                    Button("发送并分析") {
                        if let configuration, let confirmRound { model.analyze(id, round: confirmRound, config: configuration, image: useImage) }
                    }
                } message: {
                    Text("题干和选项将发送到 \((try? configuration?.endpoint())?.host ?? "所配置的服务")。\(useImage ? "本次还会发送课件截图。" : "")")
                }
                .alert("用建议替换当前草稿？", isPresented: $confirmApply) {
                    Button("取消", role: .cancel) {}
                    Button("填入草稿") { if let suggestion = model.suggestions[id], suggestion.questionID == id { model.apply(suggestion); showAnalysis = false } }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: model.error) { _, value in if value != nil { showAnalysis = false } }
        .alert("提交课堂答案", isPresented: $confirmSubmit) {
            Button("取消", role: .cancel) {}
            Button("提交") { if let confirmRound { model.submit(id, round: confirmRound) } }
        } message: { if let q = model.question(id) {
            Text(q.summary(q.draft) + ((model.finished || q.deadline.map { ContinuousClock().now >= $0 } == true) ? "\n已超时，将尝试补交。" : ""))
        } }
        .alert("用建议替换当前草稿？", isPresented: $confirmApply) {
            Button("取消", role: .cancel) {}
            Button("填入草稿") { if let suggestion = model.suggestions[id], suggestion.questionID == id { model.apply(suggestion); showAnalysis = false } }
        }
        .alert("课堂题目", isPresented: Binding(get: { model.error != nil || localError != nil },
            set: { if !$0 { model.error = nil; localError = nil } })) {
            Button("好") { model.error = nil; localError = nil }
        } message: { Text(localError ?? model.error ?? "") }
    }

    private func status(_ q: ClassroomQuestion) -> String {
        if q.submitted { return "本机已提交成功" }
        if q.sending { return "正在提交…" }
        let now = ContinuousClock().now
        if model.finished || q.deadline.map({ now >= $0 }) == true {
            return q.eventTime > 0 ? "答题时间已结束，可尝试补交" : "答题时间已结束，缺少补交时间"
        }
        guard let deadline = q.deadline else { return "题目已开放，时限未提供" }
        return "剩余 \(max(0, now.duration(to: deadline).components.seconds)) 秒"
    }

    @ViewBuilder private func answer(_ q: ClassroomQuestion) -> some View {
        if q.isChoice {
            ForEach(Array(q.choices.enumerated()), id: \.offset) { _, choice in
                let key = choice.field("key")
                Button {
                    model.update(id, round: q.round) { current in
                        if current.draft.options.remove(key) != nil { return }
                        if current.maximum == 1 { current.draft.options = [key] }
                        else if current.draft.options.count < current.maximum { current.draft.options.insert(key) }
                    }
                } label: {
                    Label("\(key)  \(QuizAI.plain(choice.field("value")))",
                          systemImage: q.maximum > 1 ? (q.draft.options.contains(key) ? "checkmark.square.fill" : "square") : (q.draft.options.contains(key) ? "checkmark.circle.fill" : "circle"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(q.draft.options.contains(key) ? Color.accentColor : Color.primary)
                .accessibilityAddTraits(q.draft.options.contains(key) ? .isSelected : [])
                .disabled(key.isEmpty)
            }
        } else if q.type == 4 {
            ForEach(q.draft.blanks.indices, id: \.self) { index in
                TextField("第 \(index + 1) 空", text: Binding(
                    get: { let value = model.question(id)?.draft.blanks ?? []; return value.indices.contains(index) ? value[index] : "" },
                    set: { text in model.update(id, round: q.round) {
                        if $0.draft.blanks.indices.contains(index) { $0.draft.blanks[index] = text }
                    } }
                ))
            }
        } else if q.type == 5 {
            TextField("输入文字答案", text: Binding(get: { model.question(id)?.draft.text ?? "" },
                set: { text in model.update(id, round: q.round) { $0.draft.text = text } }), axis: .vertical)
                .lineLimit(3...10)
            if let photoProgress { ProgressView(photoProgress) }
            ForEach(q.draft.pictures, id: \.self) { picture in
                HStack {
                    AsyncImage(url: URL(string: picture + "?imageView2/2/w/568")) { image in
                        image.resizable().scaledToFit()
                    } placeholder: { Image(systemName: "photo") }
                    .frame(width: 64, height: 64)
                    Spacer()
                    Button("移除图片", role: .destructive) {
                        model.update(id, round: q.round) { $0.draft.pictures.removeAll { $0 == picture } }
                    }
                }
            }
            if q.draft.pictures.count < 6 {
                PhotosPicker(selection: $photos, maxSelectionCount: 6 - q.draft.pictures.count, matching: .images) {
                    Label("添加答案图片", systemImage: "photo.badge.plus")
                }
                .disabled(photoProgress != nil || !photos.isEmpty)
            }
        } else {
            Text("暂不支持该题型")
        }
    }

    @ViewBuilder private func aiSection(_ q: ClassroomQuestion) -> some View {
        AppSection("AI 分析") {
            if !q.imageURLs.isEmpty { Toggle("附带题目课件截图", isOn: $useImage).disabled(model.aiBusy) }
            if model.aiBusy {
                if model.analyzingID == id {
                    ProgressView("正在分析本题")
                    Button("取消分析") { model.cancelAnalysis() }
                } else { Text("另一道题正在分析，请稍候") }
            } else {
                Button("分析题目") {
                    do {
                        let config = try AIConfiguration.load()
                        if config.address.isEmpty { settings = true; return }
                        _ = try config.endpoint()
                        configuration = config
                        confirmRound = q.round
                        confirmAI = true
                    } catch { showAnalysis = false; localError = error.localizedDescription }
                }.disabled(q.sending)
            }
        }
    }

    @ViewBuilder private func suggestionSection(_ q: ClassroomQuestion) -> some View {
        if let result = model.suggestions[id], result.questionID == id, result.round == q.round, result.signature == q.signature {
            AppSection("AI 建议") {
                if result.status == "answered" {
                    if !result.draft.options.isEmpty { Text("建议选项：\(q.summary(result.draft))").font(.headline) }
                    ForEach(Array(result.draft.blanks.enumerated()), id: \.offset) { index, text in
                        Text("第 \(index + 1) 空：\(text)")
                    }
                    if !result.draft.text.isEmpty { Text(result.draft.text).textSelection(.enabled) }
                    Text("模型自评：\(result.confidence.formatted(.percent.precision(.fractionLength(0))))")
                    if !q.submitted { Button("填入草稿") { confirmApply = true }.disabled(q.sending) }
                } else { Text("模型未给出可填入的答案") }
                DisclosureGroup("查看解析") { Text(result.reason).textSelection(.enabled) }
            }
        }
    }
}

private struct QuestionImage: View {
    @ObservedObject var model: QuizModel
    let q: ClassroomQuestion
    @State private var image: UIImage?
    @State private var enlarged = false
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Button { enlarged = true } label: {
                    Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("放大题目截图")
                }.fullScreenCover(isPresented: $enlarged) {
                    NavigationStack {
                        ScrollView([.horizontal, .vertical]) { Image(uiImage: image) }
                            .toolbar { Button("关闭") { enlarged = false } }
                    }
                }
            }
            else if failed { Text("题目图片加载失败").foregroundStyle(.secondary) }
            else { ProgressView("正在加载题目图片") }
        }
        .task(id: q.round) {
            image = nil
            failed = false
            do {
                image = try await model.image(q)
                if image == nil { failed = true }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct AISettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var configuration = AIConfiguration()
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        MaterialForm {
            AppSection("服务配置") {
                TextField("HTTPS 接口地址", text: $configuration.address).keyboardType(.URL)
                TextField("模型名称", text: $configuration.model)
                SecureField("API Key", text: $configuration.key)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Section {
                Text("使用 OpenAI 兼容 Chat Completions 接口。课堂分析需支持 JSON 模式，PPT 对话需使用支持图片的模型。发送时会附带所选页面和最近的对话。")
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("AI 设置")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    do { try configuration.save(); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            do { configuration = try AIConfiguration.load() }
            catch { self.error = error.localizedDescription }
        }
        .alert("AI 设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }
}
