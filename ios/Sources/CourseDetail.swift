import SwiftUI

struct CourseDetail: View {
    @ObservedObject var model: AppModel
    let item: CourseItem
    @Binding var style: CoursePreferences

    private var current: CourseItem {
        CourseItem.catalog(model.courses, live: model.live, feed: model.feed).first { $0.id == item.id } ?? item
    }

    var body: some View {
        let course = current
        MaterialList {
            Section {
                VStack(spacing: 10) {
                    CourseCover(item: course, style: style, large: true).frame(width: 96)
                    Text(course.name).font(.title2.bold()).appTextStyle(.contentTitle).multilineTextAlignment(.center)
                    if !course.live.isEmpty { CourseLiveBadge() }
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
                if !course.teacher.isEmpty { LabeledContent("授课教师", value: course.teacher) }
                if !course.room.isEmpty { LabeledContent("教学班级", value: course.room) }
                if !course.code.isEmpty {
                    LabeledContent("课程编号") { Text(course.code).textSelection(.enabled) }
                }
            }
            if !course.live.isEmpty {
                Section {
                    ForEach(course.live.indices, id: \.self) { index in
                        let label = course.live.count == 1 ? "进入当前课堂" : "进入课堂 \(index + 1)"
                        Button { model.enter(course.live[index]) } label: {
                            Label(label, systemImage: "play.fill").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy)
                    }
                }
            }
            AppSection("课程资源") {
                SettingsLink("课程课件", "rectangle.on.rectangle", .blue) {
                    CourseResourceList(model: model, item: course, exercises: false)
                }
                SettingsLink("历史习题", "checklist", .orange) {
                    CourseResourceList(model: model, item: course, exercises: true)
                }
                SettingsLink("AI 答案库", "sparkles", .indigo) {
                    AIAnswerLibrary(account: model.selected, lessonIDs: course.lessonIDs)
                }
                SettingsLink("离线课件", "arrow.down.circle.fill", .teal) {
                    OfflineDeckLibrary(model: model, lessonIDs: course.lessonIDs)
                }
            }
            AppSection("历史课堂") {
                if course.history.isEmpty { Text("已加载的动态中没有对应课堂").foregroundStyle(.secondary) }
                ForEach(course.history.indices, id: \.self) { index in
                    let event = course.history[index]
                    NavigationLink {
                        ActivityClassroomView(model: model, route: .init(id: event.field("coursewareId"),
                            title: event.field("coursewareTitle").nonempty ?? course.name))
                    } label: {
                        NavigationRowLabel { LessonCaption(event: event, fallback: course.name) }
                    }.glassNavigationInteraction()
                }
                HistoryPaging(model: model)
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("课程详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(style.favorite ? "取消收藏" : "收藏", systemImage: style.favorite ? "star.fill" : "star") {
                    style.favorite.toggle()
                }.tint(style.favorite ? Color.orange : Color.accentColor)
            }
        }
    }
}

private struct LessonCaption: View {
    let event: JSON
    let fallback: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(event.field("coursewareTitle").nonempty ?? fallback).appTextStyle(.contentTitle)
            if let time = Double(event.field("createTime")), time > 0 {
                Text(Date(timeIntervalSince1970: time / 1000), format: .dateTime.year().month(.twoDigits).day(.twoDigits).locale(Locale(identifier: "zh_CN")))
                    .font(.footnote).appTextStyle(.detail, fallback: .secondary)
            }
        }
    }
}

private struct HistoryPaging: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let error = model.feedError { Text(error).font(.footnote).foregroundStyle(.secondary) }
        if model.loadingFeed { ProgressView("正在载入动态") }
        else if model.canPage || model.feedError != nil {
            Button(model.feedError == nil ? "加载更早的动态" : "重试加载动态") {
                Task { await model.refreshFeed(reset: model.feed.isEmpty || !model.canPage) }
            }
        }
    }
}

private struct CourseResourceList: View {
    @ObservedObject var model: AppModel
    let item: CourseItem
    let exercises: Bool

    var body: some View {
        let course = CourseItem.catalog(model.courses, live: model.live, feed: model.feed).first { $0.id == item.id } ?? item
        MaterialList {
            AppSection("按课堂查看") {
                if course.history.isEmpty { Text("已加载的动态中没有对应课堂").foregroundStyle(.secondary) }
                ForEach(course.history.indices, id: \.self) { index in
                    let event = course.history[index]
                    NavigationLink {
                        LessonResources(model: model, lesson: event.field("coursewareId"), course: course.name, exercises: exercises)
                    } label: {
                        NavigationRowLabel { LessonCaption(event: event, fallback: course.name) }
                    }.glassNavigationInteraction()
                }
                HistoryPaging(model: model)
            }
        }.wallpaperSurface().appNavigationTitle(exercises ? "历史习题" : "课程课件")
    }
}

private struct LessonResources: View {
    @ObservedObject var model: AppModel
    let lesson: String
    let course: String
    let exercises: Bool
    @State private var report: JSON?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if exercises, let report, let account = model.selected, let api = model.api {
                HistoricalQuestionsView(api: api, account: account, lessonID: lesson,
                    presentations: report["presentation"] as? [JSON] ?? [], courseName: course)
            } else {
                MaterialList {
                    if let report {
                        ClassroomPPTList(report: report) { id, title in
                            model.openClassroomPPT(id: id, title: title, lessonID: lesson)
                        }
                    } else if let error {
                        Text(error)
                        Button("重试") { retry += 1 }
                    } else { ProgressView("正在加载课堂资料") }
                }.wallpaperSurface().appNavigationTitle(exercises ? "历史习题" : "课程课件")
            }
        }
        .task(id: retry) {
            guard let api = model.api, let account = model.selected, report == nil else { return }
            error = nil
            let key = "classroom-" + OfflineStorage.key(lesson) + ".json"
            do {
                let value = try await api.classroomReport(.detail, lessonID: lesson)
                guard !Task.isCancelled, model.selected == account else { return }
                report = value
                var cache = OfflineStorage.read(key, account: account) ?? [:]
                cache["report"] = value
                try? OfflineStorage.write(cache, name: key, account: account)
            } catch {
                guard !Task.isCancelled, model.selected == account else { return }
                report = OfflineStorage.read(key, account: account)?["report"] as? JSON
                self.error = error.localizedDescription
            }
        }
    }
}
