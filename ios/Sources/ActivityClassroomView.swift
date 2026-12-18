import SwiftUI

struct ActivityClassroomRoute: Hashable {
    let id: String
    let title: String
}

@MainActor
struct ActivityClassroomView: View {
    @ObservedObject var model: AppModel
    let route: ActivityClassroomRoute
    @State private var tool: LessonTool?
    @State private var selectedDeck: String?
    @State private var previews: [String: SlideQuestion] = [:]
    @State private var info: JSON?
    @State private var report: JSON?
    @State private var infoError: String?
    @State private var reportError: String?
    @State private var retry = 0

    var body: some View {
        MaterialList {
            LessonShelf(model: model, lessonID: route.id, report: report, selected: $selectedDeck, previews: $previews)
            AppSection("课堂信息") {
                ClassroomMetadata(info: info, report: report, attendance: attendance)
                if let infoError { Text(infoError).font(.footnote).appTextStyle(.detail, fallback: .secondary) }
                if let reportError { Text(reportError).font(.footnote).appTextStyle(.detail, fallback: .secondary) }
                if infoError != nil || reportError != nil {
                    Button("重试") { retry += 1 }
                }
            }
            LessonTools(destination: $tool, model: model, lessonID: route.id, report: report, selected: selectedDeck, previews: previews)
        }
        .navigationDestination(item: $tool) { destination in
            destination.screen(model: model, lesson: route.id, course: info?.field("courseName").nonempty ?? title, report: report)
        }
        .wallpaperSurface()
        .appNavigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(model.selected ?? ""):\(retry)") {
            guard let api = model.api, let account = model.selected else { info = nil; report = nil; return }
            let name = "classroom-" + OfflineStorage.key(route.id) + ".json"
            let cached = OfflineStorage.read(name, account: account)
            info = cached?["info"] as? JSON
            report = cached?["report"] as? JSON
            infoError = nil
            reportError = nil
            do {
                let value = try await api.classroomReport(.info, lessonID: route.id)
                try Task.checkCancellation()
                info = value
            } catch {
                guard !Task.isCancelled else { return }
                infoError = error.localizedDescription
            }
            do {
                let value = try await api.classroomReport(.detail, lessonID: route.id)
                try Task.checkCancellation()
                report = value
            } catch {
                guard !Task.isCancelled else { return }
                reportError = error.localizedDescription
            }
            if model.selected == account {
                var snapshot: JSON = [:]
                if let info { snapshot["info"] = info }
                if let report { snapshot["report"] = report }
                if !snapshot.isEmpty { try? OfflineStorage.write(snapshot, name: name, account: account) }
            }
        }
    }

    private var title: String {
        let name = info?.field("lessonName") ?? ""
        return name.isEmpty ? (route.title.isEmpty ? "课堂详情" : route.title) : name
    }

    private var attendance: String {
        if let report { return ClassroomMetadata.status(info: info, report: report) }
        return reportError == nil ? "正在查询…" : "暂无法查询"
    }
}

struct ClassroomMetadata: View {
    let info: JSON?
    let report: JSON?
    let attendance: String
    var refresh: (() -> Void)? = nil
    var refreshDisabled = false

    var body: some View {
        let teacher = info?.field("teacherName") ?? ""
        HStack(spacing: 12) {
            TeacherPortrait(name: teacher, course: info?.field("courseId") ?? "", room: info?.field("classroomId") ?? "")
            VStack(alignment: .leading, spacing: 3) {
                Text(teacher.nonempty ?? "暂无信息").font(.headline).appTextStyle(.contentTitle)
                Text("授课教师").font(.footnote).appTextStyle(.secondary, fallback: .secondary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                AttendanceBadge(value: attendance)
                if let refresh {
                    Button("刷新", action: refresh).font(.footnote).buttonStyle(.borderless).disabled(refreshDisabled)
                }
            }
        }
        HStack(spacing: 12) {
            Image(systemName: "calendar").font(.title2).foregroundStyle(.blue).frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                if let start = Self.date(info?.field("start")) {
                    Text(start, format: .dateTime.year().month(.twoDigits).day(.twoDigits).locale(Locale(identifier: "zh_CN")))
                        .appTextStyle(.contentTitle)
                    Text(start, format: .dateTime.hour().minute().locale(Locale(identifier: "zh_CN")))
                        .font(.subheadline).appTextStyle(.secondary, fallback: .secondary)
                } else { Text("上课时间暂无信息") }
                if let detail = report?["detail"] as? JSON, Self.isSigned(detail), let method = detail.field("checkInName").nonempty {
                    Label(method + "签到", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    static func status(info: JSON?, report: JSON, finished: Bool = false) -> String {
        guard let detail = report["detail"] as? JSON else { return "暂无法查询" }
        if isSigned(detail) { return "已签到" }
        if finished || date(info?.field("end")).map({ $0 <= Date() }) == true { return "未签到" }
        return "签到待确认"
    }

    private static func isSigned(_ detail: JSON) -> Bool {
        detail.field("valid") == "1" && date(detail.field("checkInTime")) != nil
    }

    private static func date(_ raw: String?) -> Date? {
        guard let raw, let milliseconds = Double(raw), milliseconds.isFinite, milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }
}

struct ClassroomPPTList: View {
    let report: JSON?
    let open: (String, String) -> Void

    var body: some View {
        AppSection("PPT列表") {
            if let report {
                let decks = (report["presentation"] as? [JSON] ?? []).filter { !$0.field("presentationId").isEmpty }
                if decks.isEmpty {
                    Text("暂无课件").foregroundStyle(.secondary)
                }
                ForEach(decks.indices, id: \.self) { index in
                    let deck = decks[index]
                    let title = deck.field("title")
                    Button {
                        open(deck.field("presentationId"), title.isEmpty ? "课件" : title)
                    } label: {
                        NavigationRowLabel(showsArrowInNativeList: true) {
                            Label(title.isEmpty ? "课件" : title, systemImage: "slides")
                        }
                    }
                    .glassNavigationInteraction()
                }
            } else {
                Text("暂无课件信息").foregroundStyle(.secondary)
            }
        }
    }
}
