import SwiftUI

struct CourseItem: Identifiable {
    let code: String
    let roomID: String
    let name: String
    let room: String
    let teacher: String
    let history: [JSON]
    let live: [String]
    var id: String { "\(code.nonempty ?? name):\(roomID.nonempty ?? room)" }
    var lessonIDs: Set<String> { Set(history.map { $0.field("coursewareId") }).union(live) }
    var latest: Double { Double(history.first?.field("createTime") ?? "") ?? 0 }

    static func belongs(_ source: String?, to lessons: Set<String>) -> Bool {
        guard let source else { return false }
        let parts = source.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, !parts[1].isEmpty, ["archive", "history", "live"].contains(String(parts[0])) else { return false }
        return lessons.contains(String(parts[1]))
    }

    static func catalog(_ courses: [JSON], live: [JSON], feed: [JSON]) -> [CourseItem] {
        let groups = Dictionary(grouping: courses) { $0.field("course_id") }
        let activeByCourse = Dictionary(grouping: live) { $0.field("courseId") }
        let events = Dictionary(grouping: feed.filter { $0.field("coursewareType") == "14" }) { $0.field("courseId") }
        var seen = Set<String>()
        return courses.compactMap { row -> CourseItem? in
            let code = row.field("course_id")
            let room = row.field("classroom_id")
            let unique = groups[code]?.count == 1
            func matches(_ event: JSON) -> Bool {
                guard !code.isEmpty, event.field("courseId") == code else { return false }
                let classroom = event.field("classroomId")
                return classroom.isEmpty || room.isEmpty ? unique : classroom == room
            }
            var lessons = Set<String>()
            let history = (events[code] ?? []).filter {
                let key = $0.field("coursewareId")
                return matches($0) && !key.isEmpty && lessons.insert(key).inserted
            }.sorted { (Double($0.field("createTime")) ?? 0) > (Double($1.field("createTime")) ?? 0) }
            let active = (activeByCourse[code] ?? []).filter(matches).compactMap { $0.field("lessonId").nonempty }
            let teacher = (row["teacher"] as? JSON)?.field("name").nonempty ?? history.first?.field("teacher") ?? ""
            let item = CourseItem(code: code, roomID: room, name: row.field("course_name").nonempty ?? code.nonempty ?? "未命名课程",
                room: row.field("classroom_name"), teacher: teacher, history: history, live: active)
            return seen.insert(item.id).inserted ? item : nil
        }
    }

    var defaultStyle: Int {
        let subjects = ["数学|代数|微积分|概率", "计算机|编程|程序|Python|Java|软件", "英语|外语|英文", "思政|思想|政治|马克思|毛泽东", "体育|运动|篮球|足球"]
        return subjects.firstIndex { name.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil } ?? 5
    }
}

struct CoursePreferences: Codable, Equatable {
    var favorite = false
    var pinned = false
    var hidden = false
    var symbol: String?
    var color: Int?
}

struct CourseCover: View {
    static let symbols = ["function", "chevron.left.forwardslash.chevron.right", "globe", "book.closed.fill",
                          "figure.run", "graduationcap.fill", "music.note", "paintpalette.fill", "atom", "leaf.fill"]
    static let colors: [Color] = [.blue, .indigo, .teal, .red, .green, .purple, .orange, .pink, .cyan, .mint]
    static let names = ["蓝", "靛蓝", "青", "红", "绿", "紫", "橙", "粉", "天蓝", "薄荷"]
    let item: CourseItem
    let style: CoursePreferences
    var large = false
    var body: some View {
        let index = item.defaultStyle
        let color = Self.colors[style.color.flatMap { Self.colors.indices.contains($0) ? $0 : nil } ?? index]
        Image(systemName: style.symbol ?? Self.symbols[index])
            .font(.system(size: large ? 36 : 23, weight: .medium))
            .foregroundStyle(color)
            .frame(minWidth: 52, maxWidth: large ? .infinity : 52, minHeight: large ? 90 : 52)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: large ? 18 : 14))
            .accessibilityHidden(true)
    }
}

struct CourseLibrary: View {
    @ObservedObject var model: AppModel
    @AppStorage("courseLibraryGrid") private var grid = false
    @AppStorage("courseLibrarySort") private var sort = "默认顺序"
    @State private var preferences: [String: CoursePreferences] = [:]
    @State private var query = ""
    @State private var scope = "全部"
    @State private var hidden = false
    @State private var editing: CourseItem?
    @State private var opened: String?
    @Environment(\.dynamicTypeSize) private var textSize

    private var key: String { "courseStyles." + OfflineStorage.key(model.selected ?? "") }
    private func preference(_ item: CourseItem) -> CoursePreferences {
        preferences[item.id] ?? CoursePreferences()
    }

    private func style(_ item: CourseItem) -> Binding<CoursePreferences> {
        let storageKey = key
        return Binding(get: { preference(item) }, set: { value in
            guard model.selected != nil, key == storageKey else { return }
            preferences[item.id] = value
            if let data = try? JSONEncoder().encode(preferences) {
                UserDefaults.standard.set(data, forKey: storageKey)
            }
        })
    }

    private var filtered: [CourseItem] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = CourseItem.catalog(model.courses, live: model.live, feed: model.feed)
        return items.filter { item in
            let prefs = preference(item)
            guard prefs.hidden == hidden else { return false }
            if scope == "已收藏" && !prefs.favorite { return false }
            if scope == "正在上课" && item.live.isEmpty { return false }
            return search.isEmpty || [item.name, item.code, item.room, item.teacher].contains { $0.localizedStandardContains(search) }
        }.sorted { a, b in
            let x = preference(a), y = preference(b)
            if x.pinned != y.pinned { return x.pinned }
            switch sort {
            case "课程名称": return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case "最近上课":
                if a.live.isEmpty != b.live.isEmpty { return !a.live.isEmpty }
                return a.latest > b.latest
            case "收藏优先": return x.favorite && !y.favorite
            default: return false
            }
        }
    }

    var body: some View {
        MaterialList {
            if model.selected == nil {
                ContentUnavailableView("请先登录", systemImage: "person.crop.circle.badge.exclamationmark")
            } else {
                libraryContent
            }
        }
        .wallpaperSurface()
        .searchable(text: $query, prompt: "搜索课程、班级、教师或课程编号")
        .refreshable { model.run { try await model.loadCourses() } }
        .onAppear {
            if let data = UserDefaults.standard.data(forKey: key),
               let saved = try? JSONDecoder().decode([String: CoursePreferences].self, from: data) {
                preferences = saved
            }
        }
        .navigationDestination(item: $opened) { id in
            if let item = CourseItem.catalog(model.courses, live: model.live, feed: model.feed).first(where: { $0.id == id }) {
                CourseDetail(model: model, item: item, style: style(item))
            } else {
                ContentUnavailableView("课程已不可用", systemImage: "books.vertical")
            }
        }
        .sheet(item: $editing) { item in
            CourseEditor(item: item, style: style(item))
        }
        .toolbar {
            if model.selected != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !model.busy {
                            Button("刷新课程", systemImage: "arrow.clockwise") {
                                model.run { try await model.loadCourses() }
                            }
                        }
                        Button(grid ? "列表布局" : "网格布局", systemImage: grid ? "list.bullet" : "square.grid.2x2") { grid.toggle() }
                        Picker("排序", selection: $sort) {
                            ForEach(["默认顺序", "最近上课", "课程名称", "收藏优先"], id: \.self) { Text($0).tag($0) }
                        }
                        Button(hidden ? "返回全部课程" : "查看已隐藏课程", systemImage: hidden ? "eye" : "eye.slash") {
                            hidden.toggle(); query = ""; scope = "全部"
                        }
                    } label: { Label("布局与排序", systemImage: grid ? "square.grid.2x2" : "list.bullet") }
                }
            }
        }
    }

    @ViewBuilder private var libraryContent: some View {
        let items = filtered
        let favorites = items.filter { preference($0).favorite }
        if hidden {
            Button("返回全部课程") { hidden = false; query = "" }
        } else {
            Section {
                Picker("课程范围", selection: $scope) {
                    ForEach(["全部", "已收藏", "正在上课"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).standaloneContainerRow()
            }
        }
        if items.isEmpty {
            if model.busy { ProgressView("正在加载课程") }
            else if !query.isEmpty { ContentUnavailableView.search(text: query) }
            else if hidden { ContentUnavailableView("没有隐藏的课程", systemImage: "eye.slash") }
            else if scope == "已收藏" {
                ContentUnavailableView("暂无收藏", systemImage: "star", description: Text("长按课程即可收藏。"))
            } else { ContentUnavailableView(scope == "全部" ? "暂无课程" : "当前没有正在上的课", systemImage: "books.vertical") }
        } else {
            if !hidden && query.isEmpty && scope == "全部" && !favorites.isEmpty {
                AppSection("已收藏") {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 12) {
                            ForEach(favorites) { item in link(item, card: true).frame(width: textSize.isAccessibilitySize ? 240 : 166) }
                        }
                    }.scrollIndicators(.hidden)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).standaloneContainerRow()
                }
            }
            let title = hidden ? "已隐藏" : scope == "全部" ? "全部课程" : scope
            AppSection("\(title) · \(items.count) 门") {
                if grid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 230 : 132), spacing: 12)], spacing: 12) {
                        ForEach(items) { item in link(item, card: true) }
                    }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear).standaloneContainerRow()
                } else {
                    ForEach(items) { item in link(item, card: false) }
                }
            }
        }
    }

    @ViewBuilder private func link(_ item: CourseItem, card: Bool) -> some View {
        let prefs = preference(item)
        if card {
            Button { opened = item.id } label: {
                VStack(alignment: .leading, spacing: 10) {
                    CourseCover(item: item, style: prefs, large: true)
                    caption(item, prefs)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(LocalInk(header: false)).standaloneContainer(cornerRadius: 22)
            }.buttonStyle(.plain).contextMenu { actions(item) }
        } else {
            Button { opened = item.id } label: {
                NavigationRowLabel(showsArrowInNativeList: true) {
                    HStack(spacing: 12) {
                        CourseCover(item: item, style: prefs)
                        caption(item, prefs)
                    }
                }
            }.glassNavigationInteraction().contextMenu { actions(item) }
        }
    }

    private func caption(_ item: CourseItem, _ prefs: CoursePreferences) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.name).font(.body.weight(.semibold)).appTextStyle(.contentTitle).fixedSize(horizontal: false, vertical: true)
            if !item.room.isEmpty || !item.teacher.isEmpty {
                Text([item.room, item.teacher].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).appTextStyle(.secondary, fallback: .secondary)
            }
            if !item.live.isEmpty || prefs.pinned || prefs.favorite {
                HStack {
                    if !item.live.isEmpty { CourseLiveBadge() }
                    if prefs.pinned { Image(systemName: "pin.fill").accessibilityLabel("已置顶") }
                    if prefs.favorite { Image(systemName: "star.fill").foregroundStyle(.orange).accessibilityLabel("已收藏") }
                }.font(.caption)
            }
        }
    }

    @ViewBuilder private func actions(_ item: CourseItem) -> some View {
        let binding = style(item)
        let value = binding.wrappedValue
        Button(value.favorite ? "取消收藏" : "收藏", systemImage: value.favorite ? "star.slash" : "star") { binding.wrappedValue.favorite.toggle() }
        Button(value.pinned ? "取消置顶" : "置顶", systemImage: value.pinned ? "pin.slash" : "pin") { binding.wrappedValue.pinned.toggle() }
        Button("自定义外观", systemImage: "paintpalette") { editing = item }
        if !item.code.isEmpty {
            Button("复制课程编号", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.code }
        }
        Button(value.hidden ? "取消隐藏" : "隐藏课程", systemImage: value.hidden ? "eye" : "eye.slash") { binding.wrappedValue.hidden.toggle() }
    }
}

struct CourseLiveBadge: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text("上课中").font(.caption.bold())
            .foregroundStyle(scheme == .dark ? Color.green : Color(red: 0, green: 0.36, blue: 0.17))
            .padding(.horizontal, 8).padding(.vertical, 4).background(Color.green.opacity(0.16), in: Capsule())
    }
}

private struct CourseEditor: View {
    let item: CourseItem
    @Binding var style: CoursePreferences
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            MaterialList {
                CourseCover(item: item, style: style, large: true)
                AppSection("图标") {
                    LazyVGrid(columns: [.init(.adaptive(minimum: 48))]) {
                        ForEach(CourseCover.symbols, id: \.self) { symbol in
                            Button { style.symbol = symbol } label: {
                                Image(systemName: symbol).font(.title2).frame(width: 44, height: 44)
                                    .background(style.symbol == symbol ? Color.accentColor.opacity(0.16) : .clear, in: Circle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                AppSection("颜色") {
                    LazyVGrid(columns: [.init(.adaptive(minimum: 48))]) {
                        ForEach(CourseCover.colors.indices, id: \.self) { index in
                            Button { style.color = index } label: {
                                Circle().fill(CourseCover.colors[index]).frame(width: 36, height: 36)
                                    .overlay { if style.color == index { Image(systemName: "checkmark").bold().foregroundStyle(.white) } }
                                    .frame(width: 44, height: 44)
                            }.buttonStyle(.plain).accessibilityLabel(CourseCover.names[index])
                        }
                    }
                }
                Button("恢复默认外观") { style.symbol = nil; style.color = nil }
            }.wallpaperSurface().appNavigationTitle("课程外观")
                .toolbar { Button("完成") { dismiss() } }
        }
    }
}
