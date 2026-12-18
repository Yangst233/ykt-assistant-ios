import SwiftUI

private struct ZoomKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }
extension EnvironmentValues {
    var lessonZoom: Namespace.ID? {
        get { self[ZoomKey.self] }
        set { self[ZoomKey.self] = newValue }
    }
}

extension View {
    @ViewBuilder func lessonTransition(_ id: String?, namespace: Namespace.ID) -> some View {
        if #available(iOS 18, *), let id { navigationTransition(.zoom(sourceID: id, in: namespace)) }
        else { self }
    }
    @ViewBuilder fileprivate func lessonSource(_ id: String, _ namespace: Namespace.ID?) -> some View {
        if #available(iOS 18, *), let namespace { matchedTransitionSource(id: id, in: namespace) }
        else { self }
    }
    fileprivate func dashboardRow() -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(Color.clear).standaloneContainerRow()
    }
}

struct AttendanceBadge: View {
    let value: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let signed = value == "已签到"
        let color: Color = signed ? .green : value == "未签到" ? .red : value == "签到待确认" ? .orange : .secondary
        Label(value, systemImage: signed ? "checkmark.circle.fill" : "clock")
            .font(.caption.weight(.medium)).foregroundStyle(color)
            .brightness(scheme == .light && color != .secondary ? -0.18 : 0)
            .padding(.horizontal, 9).padding(.vertical, 5).background(color.opacity(0.13), in: Capsule())
            .accessibilityLabel("签到状态，" + value)
    }
}

struct TeacherPortrait: View {
    let name: String
    let course: String
    let room: String
    @EnvironmentObject private var model: AppModel
    @State private var portrait: UIImage?
    var body: some View {
        let row = model.courses.first { !course.isEmpty && $0.field("course_id") == course &&
            (room.isEmpty || $0.field("classroom_id") == room) && ($0["teacher"] as? JSON)?.field("name") == name }
        let url = (row?["teacher"] as? JSON)?.field("avatar") ?? ""
        ZStack {
            Circle().fill(.indigo.opacity(0.14))
            if let portrait { Image(uiImage: portrait).resizable().scaledToFill() }
            else if name.isEmpty { Image(systemName: "person.fill").foregroundStyle(.indigo) }
            else { Text(String(name.prefix(1))).font(.headline).foregroundStyle(.indigo) }
        }.frame(width: 44, height: 44).clipShape(Circle()).accessibilityHidden(true)
        .task(id: url) {
            portrait = nil
            if !url.isEmpty, let api = model.api, let data = try? await api.image(url, purpose: .avatar), !Task.isCancelled {
                portrait = UIImage(data: data)
            }
        }
    }
}

struct ActivitySummary: View {
    let account: String
    let lesson: String
    @State private var status = ""
    @State private var count = 0
    var body: some View {
        HStack {
            if !status.isEmpty { AttendanceBadge(value: status) }
            if count > 0 { Label("\(count) 份课件", systemImage: "rectangle.on.rectangle").font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: account + ":" + lesson) {
            let cache = await Task.detached(priority: .utility) { [account, lesson] in
                OfflineStorage.read("classroom-" + OfflineStorage.key(lesson) + ".json", account: account)
            }.value
            guard !Task.isCancelled else { return }
            if let report = cache?["report"] as? JSON {
                status = ClassroomMetadata.status(info: cache?["info"] as? JSON, report: report)
                count = (report["presentation"] as? [JSON])?.count ?? 0
            } else { status = ""; count = 0 }
        }
    }
}

struct LessonShelf: View {
    @ObservedObject var model: AppModel
    let lessonID: String
    let report: JSON?
    @Binding var selected: String?
    @Binding var previews: [String: SlideQuestion]
    private var live: Bool { model.lesson?.id == lessonID && !model.isLessonFinished }

    var body: some View {
        let rows = (report?["presentation"] as? [JSON] ?? []).filter { !$0.field("presentationId").isEmpty }
        if let api = model.api, let account = model.selected {
            if live {
                AppSection("正在放映的课件") {
                    if model.presentation.isEmpty { Label("等待教师开始放映", systemImage: "play.rectangle").foregroundStyle(.secondary) }
                    else {
                        LessonCard(model: model, api: api, account: account, lesson: lessonID, presentation: model.presentation,
                                   title: "实时课件", live: true, previews: $previews)
                            .id(model.presentation).dashboardRow()
                    }
                }
            } else if !rows.isEmpty {
                AppSection("课堂课件 · \(rows.count) 份") {
                    VStack(spacing: 8) {
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 0) {
                                ForEach(rows.indices, id: \.self) { i in
                                    let id = rows[i].field("presentationId")
                                    LessonCard(model: model, api: api, account: account, lesson: lessonID, presentation: id,
                                               title: rows[i].field("title").nonempty ?? "课件", live: false, previews: $previews)
                                        .containerRelativeFrame(.horizontal).id(id)
                                }
                            }.scrollTargetLayout()
                        }.scrollIndicators(.hidden).scrollTargetBehavior(.paging).scrollPosition(id: $selected)
                        if rows.count > 1 {
                            let current = rows.firstIndex { $0.field("presentationId") == selected } ?? 0
                            if rows.count <= 9 {
                                HStack {
                                    ForEach(rows.indices, id: \.self) { i in
                                        Circle().fill(i == current ? Color.accentColor : Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
                                    }
                                }.accessibilityLabel("第 \(current+1) 份，共 \(rows.count) 份")
                            } else { Text("\(current+1) / \(rows.count)").font(.caption) }
                        }
                    }.dashboardRow()
                }
            }
        }
    }
}

private struct LessonCard: View {
    @ObservedObject var model: AppModel
    let api: RainAPI
    let account: String
    let lesson: String
    let presentation: String
    let title: String
    let live: Bool
    @Binding var previews: [String: SlideQuestion]
    @EnvironmentObject private var queue: OfflineDownloadQueue
    @EnvironmentObject private var export: CoursewareExport
    @EnvironmentObject private var appearance: AppAppearance
    @Environment(\.lessonZoom) private var zoom
    @State private var deck: Deck?
    @State private var error: String?
    @State private var retry = 0
    @State private var cover: UIImage?
    @State private var saved = false
    @State private var notice: String?
    @State private var position = 0
    @State private var transition = UUID().uuidString

    var body: some View {
        VStack(spacing: 0) {
            if let deck {
                Button { open(deck) } label: {
                    VStack(spacing: 0) {
                        if let cover {
                            Image(uiImage: cover).resizable().scaledToFit().frame(maxWidth: .infinity)
                        } else {
                            Rectangle().fill(.quaternary).aspectRatio(16/9, contentMode: .fit)
                                .overlay { if error == nil { ProgressView() } }
                        }
                        HStack {
                            Text(deck.title).font(.headline).appTextStyle(.contentTitle).multilineTextAlignment(.leading)
                            Spacer()
                            Text(position > 0 ? "\(position) / \(deck.slides.count)" : "\(deck.slides.count) 页")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.padding(14)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).lessonSource(transition, zoom)
                if !live && position > 0 {
                    ProgressView(value: Double(position), total: Double(deck.slides.count)).padding(.horizontal, 14)
                }
                HStack(spacing: 10) {
                    Button { open(deck) } label: {
                        Label(live ? "查看实时课件" : position > 0 ? "继续阅读" : "开始阅读", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                        .contextMenu { if !live { Button("从头阅读") { open(deck, first: true) } } }
                    Button { notice = queue.enqueue(deck: deck, api: api) } label: {
                        Image(systemName: saved ? "checkmark.circle.fill" : "arrow.down.circle").font(.title2).frame(width: 44, height: 44)
                    }.disabled(saved).foregroundStyle(saved ? Color.green : Color.accentColor)
                        .accessibilityLabel(saved ? "已下载" : "保存至离线课件库")
                    Menu {
                        if !live { Button("从头阅读") { open(deck, first: true) } }
                        Section("导出课件") {
                            Button("PPTX") { export.start(deck, api: api, pptx: true, name: deck.title) }
                            Button("PDF") { export.start(deck, api: api, pptx: false, name: nil, pdf: true) }
                            Button("ZIP") { export.start(deck, api: api, pptx: false, name: nil) }
                        }.disabled(export.running)
                    } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44) }
                    .accessibilityLabel("更多操作")
                }.padding(12)
                if let notice, !saved { Text(notice).font(.caption).padding(.bottom, 12) }
            } else if error == nil { ProgressView("加载课件").frame(maxWidth: .infinity, minHeight: 160) }
            if let error {
                VStack { Text(error).font(.footnote); Button("重试") { retry += 1 } }.padding()
            }
        }
        .buttonStyle(.borderless).modifier(LocalInk(header: false)).standaloneContainer(cornerRadius: 24)
        .task(id: "\(presentation):\(retry)") { if deck == nil || error != nil { await load() } }
        .onDisappear { previews[presentation] = nil; cover = nil }
        .task(id: "\(deck?.id.uuidString ?? ""):\(live ? model.livePage : ""):\(model.deck?.id.uuidString ?? "")") {
            guard model.deck == nil, let deck else { return }
            await preview(deck)
        }
        .task(id: "\(queue.libraryRevision):\(deck?.id.uuidString ?? "")") {
            if let deck, let folder = try? OfflineStorage.directory(account) {
                saved = OfflineStorage.decks(folder).contains { $0.sourceKey == deck.offlineSourceKey }
            }
        }
    }

    private func open(_ input: Deck, first: Bool = false) {
        var target = input
        target.transitionID = transition
        target.startAtBeginning = first
        if live {
            target.live = .init(lessonID: lesson, presentationID: presentation, initialPage: Int(model.livePage))
            model.showLiveDeck(target)
        } else { model.deck = target }
    }

    private func load() async {
        error = nil
        do {
            let result: Deck
            if live, let current = model.lesson, current.id == lesson {
                result = try await api.liveDeck(presentation: presentation, lesson: current, page: Int(model.livePage))
            } else {
                let (data, rows) = try await api.historicalSlides(lessonID: lesson, presentationID: presentation)
                let slides = Deck.slideImages(rows)
                guard !slides.isEmpty, slides.allSatisfy({ !$0.isEmpty }) else { throw RainError.invalid("暂无可查看的课件页面") }
                result = Deck(title: data.field("title").nonempty ?? title, slides: slides, archiveSourceID: "\(lesson):\(presentation)")
            }
            try Task.checkCancellation()
            deck = result
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func preview(_ deck: Deck) async {
        cover = nil
        previews[presentation] = nil
        error = nil
        let page: Int? = live ? deck.index(for: Int(model.livePage)) : deck.savedIndex(api)
        guard let index = page else {
            position = 0; error = "等待教师放映有效页面"; return
        }
        position = live || UserDefaults.standard.integer(forKey: deck.progressKey(api)) > 0 ? index + 1 : 0
        let key = ([api.service.rawValue, api.userID] + deck.slides[index]).joined(separator: "\n")
        func display(_ image: UIImage) {
            cover = image
            previews[presentation] = SlideQuestion(account: account, thread: SlideThread(title: deck.title, page: index + 1), image: image)
        }
        if appearance.cachePPT, let hit = appearance.cachedPPTImage(key) { display(hit); return }
        do {
            let data = try await deck.pageData(index, api: api)
            try Task.checkCancellation()
            guard let image = UIImage(data: data) else { throw RainError.invalid("课件图片") }
            appearance.cachePPTImage(image, key: key)
            display(image)
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

enum LessonTool: Hashable {
    case quiz, history, offline, answers

    @MainActor @ViewBuilder func screen(model: AppModel, lesson: String, course: String, report: JSON?) -> some View {
        if let api = model.api, let account = model.selected {
            switch self {
            case .quiz: ClassroomQuestionsView(model: model.quiz)
            case .history:
                let rows = (report?["presentation"] as? [JSON] ?? []).filter { !$0.field("presentationId").isEmpty }
                HistoricalQuestionsView(api: api, account: account, lessonID: lesson, presentations: rows, courseName: course)
            case .offline: OfflineDeckLibrary(model: model, lessonIDs: [lesson])
            case .answers: AIAnswerLibrary(account: account, lessonIDs: [lesson])
            }
        }
    }
}

private struct QuizSummary: View {
    @ObservedObject var quiz: QuizModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let pending = quiz.questions.filter { !$0.submitted && ($0.deadline.map { $0 > ContinuousClock().now } ?? true) }.count
            Text(pending > 0 && !quiz.finished ? "\(pending) 待作答" : "共 \(quiz.questions.count) 题")
        }
    }
}

struct LessonTools: View {
    @Binding var destination: LessonTool?
    @ObservedObject var model: AppModel
    let lessonID: String
    let report: JSON?
    let selected: String?
    let previews: [String: SlideQuestion]
    @EnvironmentObject private var queue: OfflineDownloadQueue
    @Environment(\.dynamicTypeSize) private var size
    @State private var question: SlideQuestion?
    @State private var offlineCount = 0
    @State private var answerCount = 0

    private var live: Bool { model.lesson?.id == lessonID && !model.isLessonFinished }
    private var rows: [JSON] { (report?["presentation"] as? [JSON] ?? []).filter { !$0.field("presentationId").isEmpty } }
    private var preview: SlideQuestion? {
        let key = live ? model.presentation : selected ?? rows.first?.field("presentationId") ?? ""
        guard let value = previews[key], value.account == model.selected else { return nil }
        if live && value.thread.page != Int(model.livePage) { return nil }
        return value
    }

    var body: some View {
        if model.api != nil, let account = model.selected {
            AppSection("学习工具") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: size.isAccessibilitySize ? 1 : 2), spacing: 12) {
                    if live {
                        Button { destination = .quiz } label: {
                            tile("课堂题目", "", "checklist", .orange, quiz: model.quiz)
                        }
                    } else {
                        Button { destination = .history } label: {
                            tile("历史习题", rows.isEmpty ? "暂无课件" : "查看课堂练习", "checklist", .orange)
                        }.disabled(rows.isEmpty)
                    }
                    Button {
                        if let preview {
                            question = SlideQuestion(account: account,
                                thread: SlideThread(title: preview.thread.title, page: preview.thread.page), image: preview.image)
                        }
                    } label: {
                        tile("AI 问答", preview.map { "询问第 \($0.thread.page) 页" } ?? "等待课件预览", "sparkles", .purple)
                    }.disabled(preview == nil)
                    Button { destination = .offline } label: { tile("离线课件", "已保存 \(offlineCount) 份", "arrow.down.circle.fill", .teal) }
                    Button { destination = .answers } label: { tile("AI 答案库", "\(answerCount) 条分析记录", "tray.full.fill", .indigo) }
                }
                .buttonStyle(.plain).dashboardRow()
                .task(id: "\(account):\(lessonID):\(queue.libraryRevision)") {
                    let counts = await Task.detached(priority: .utility) { [lessonID] in
                        let folder = try? OfflineStorage.directory(account)
                        let local = folder.map { OfflineStorage.decks($0).filter { CourseItem.belongs($0.sourceKey, to: [lessonID]) }.count } ?? 0
                        let answers = StoredAIAnswer.read(account: account).filter { CourseItem.belongs($0.id, to: [lessonID]) }.count
                        return (local, answers)
                    }.value
                    if !Task.isCancelled { (offlineCount, answerCount) = counts }
                }
            }.fullScreenCover(item: $question) { item in
                SlideChatView(account: item.account, thread: item.thread, original: item.image)
            }
        }
    }

    private func tile(_ name: String, _ detail: String, _ icon: String, _ color: Color, quiz: QuizModel? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: icon).font(.title2).foregroundStyle(color).frame(height: 30).padding(.bottom, 5)
            Text(name).font(.headline).appTextStyle(.contentTitle)
            Group {
                if let quiz { QuizSummary(quiz: quiz) } else { Text(detail) }
            }.font(.footnote).appTextStyle(.secondary, fallback: .secondary)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(LocalInk(header: false)).standaloneContainer(cornerRadius: 24).contentShape(Rectangle())
    }
}
