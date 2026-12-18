import SwiftUI
import AVFoundation
import VisionKit
import UniformTypeIdentifiers

@main
@MainActor
struct RainApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var appearance = AppAppearance()
    @StateObject private var exports = CoursewareExport()
    @StateObject private var offlineDownloads = OfflineDownloadQueue()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Home(model: model)
                .environmentObject(appearance)
                .environmentObject(exports)
                .environmentObject(offlineDownloads)
                .preferredColorScheme(appearance.theme.scheme)
                .onChange(of: phase, initial: true) { _, new in model.phase(new) }
        }
    }
}

@MainActor
struct Home: View {
    @ObservedObject var model: AppModel
    @AppStorage("automaticallySaveCourseware") private var automaticallySaveCourseware = false
    @EnvironmentObject private var appearance: AppAppearance
    @EnvironmentObject private var exports: CoursewareExport
    private enum HomeTab: Hashable { case live, all, activities, account }

    @State private var tab: HomeTab = .live
    @State private var classroomPath: [ClassroomRoute] = []
    @State private var activityPath: [ActivityClassroomRoute] = []
    @State private var showingJoin = false
    @State private var pendingJoin: String?
    @State private var classroomSearch = ""
    @EnvironmentObject private var downloads: OfflineDownloadQueue
    @State private var feedSearch = ""
    @State private var removing: Account?
    @State private var copied = false
    @State private var course = ""
    @State private var type = ""

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $classroomPath) {
                liveClassrooms
                    .navigationDestination(for: ClassroomRoute.self) { route in
                        ClassroomDetailView(model: model, route: route)
                    }
                    .appRootNavigationTitle("正在上课")
                    .toolbar {
                        requestToolbar
                        if model.selected != nil {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("加入课堂", systemImage: "plus") { showingJoin = true }
                            }
                        }
                        courseRefreshToolbar
                        accountAvatarToolbar
                    }
            }
            .tabItem { Label("正在上课", systemImage: "play.circle") }
            .tag(HomeTab.live)
            NavigationStack {
                allClassrooms.appRootNavigationTitle("所有课堂").toolbar {
                    requestToolbar
                    courseRefreshToolbar
                    accountAvatarToolbar
                }
            }
            .tabItem { Label("所有课堂", systemImage: "books.vertical") }
            .tag(HomeTab.all)
            NavigationStack(path: $activityPath) {
                activities
                    .appRootNavigationTitle("动态")
                    .toolbar {
                        requestToolbar
                        if model.selected != nil {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("刷新动态", systemImage: "arrow.clockwise") {
                                    Task { await model.refreshFeed(reset: true) }
                                }
                                .disabled(model.loadingFeed)
                            }
                        }
                        accountAvatarToolbar
                    }
                    .navigationDestination(for: ActivityClassroomRoute.self) { route in
                        ActivityClassroomView(model: model, route: route)
                    }
            }
            .tabItem { Label("动态", systemImage: "list.bullet.rectangle") }
            .tag(HomeTab.activities)
            NavigationStack {
                settings.appRootNavigationTitle("我的").toolbar {
                    requestToolbar
                    accountAvatarToolbar
                }
            }
            .tabItem { Label("我的", systemImage: "person.crop.circle") }
            .tag(HomeTab.account)
        }
        .onChange(of: model.classroomEntry) { _, _ in
            guard let lesson = model.lesson else { return }
            let row = model.live.first { $0.field("lessonId") == lesson.id }
            classroomPath = [ClassroomRoute(id: lesson.id, courseName: row.map(courseName) ?? "")]
            tab = .live
        }
        .onChange(of: model.selected) { _, _ in
            classroomPath = []
            activityPath = []
            feedSearch = ""
            course = ""
            type = ""
        }
        .task(id: model.api.map(ObjectIdentifier.init)) {
            await model.refreshFeed(reset: true)
        }
        .task(id: model.api.map(ObjectIdentifier.init)) {
            await model.loadAccountAvatar()
        }
        .overlay {
            if model.deck == nil { FloatingExportView(export: exports).padding(.bottom, 62) }
        }
        .sheet(isPresented: $showingJoin, onDismiss: {
            if let value = pendingJoin {
                pendingJoin = nil
                if model.selected != nil { model.enter(value) }
            }
        }) {
            JoinClassroomSheet { value in
                pendingJoin = value
                showingJoin = false
            }
        }
        .sheet(item: $model.deck) { deck in
            if let api = model.api {
                if deck.live == nil { DeckView(deck: deck, api: api) }
                else { LiveDeckReader(model: model, api: api, initialDeck: deck) }
            }
        }
        .alert("雨课堂", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .confirmationDialog("未找到课堂凭证，是否签到并进入课堂？",
            isPresented: Binding(get: { model.pendingLesson != nil }, set: { if !$0 { model.pendingLesson = nil } }),
            titleVisibility: .visible, presenting: model.pendingLesson) { id in
                Button("签到并进入课堂") { model.confirm(id) }
                Button("取消", role: .cancel) { model.pendingLesson = nil }
            }
    }

    @ToolbarContentBuilder private var courseRefreshToolbar: some ToolbarContent {
        if model.selected != nil && !model.busy {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新课程", systemImage: "arrow.clockwise") {
                    model.run { try await model.loadCourses() }
                }
            }
        }
    }

    @ToolbarContentBuilder private var accountAvatarToolbar: some ToolbarContent {
        let item = ToolbarItem(placement: .topBarTrailing) {
            Button {
                tab = .account
            } label: {
                Group {
                    if let avatar = model.accountAvatar {
                        Image(uiImage: avatar).resizable().scaledToFill()
                    } else {
                        Image(systemName: "person.crop.circle.fill")
                            .resizable().scaledToFit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 34, height: 34)
                .clipShape(Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("我的账号")
        }
        if #available(iOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    @ToolbarContentBuilder private var requestToolbar: some ToolbarContent {
        if model.busy {
            ToolbarItem(placement: .topBarTrailing) {
                Button("取消加载", systemImage: "xmark") {
                    model.cancel()
                    model.qr = nil
                }
                .accessibilityHint("正在加载，点按取消")
            }
        }
    }

    private func courseName(_ row: JSON) -> String {
        let course = model.courses.first { $0.field("course_id") == row.field("courseId") }
        return course?.field("course_name").nonempty ?? row.field("courseName")
    }

    private var liveClassrooms: some View {
        MaterialList {
            if model.selected == nil {
                ContentUnavailableView("请先登录", systemImage: "person.crop.circle.badge.exclamationmark")
            } else if model.live.isEmpty && !model.busy {
                ContentUnavailableView {
                    Label("暂无正在上课的课程", systemImage: "play.circle")
                } actions: {
                    Button("刷新课程") { model.run { try await model.loadCourses() } }
                    Button("加入课堂") { showingJoin = true }
                }
            } else {
                ForEach(model.live.indices, id: \.self) { index in
                    let row = model.live[index]
                    let lessonID = row.field("lessonId")
                    Section {
                        Button {
                            model.enter(lessonID)
                        } label: {
                            NavigationRowLabel(showsArrowInNativeList: true) {
                                LiveCourseCard(model: model, lessonID: lessonID, title: courseName(row).nonempty ?? "课堂 " + lessonID,
                                               room: model.courses.first { $0.field("course_id") == row.field("courseId") }?.field("classroom_name") ?? "")
                            }
                        }
                        .glassNavigationInteraction()
                        .contextMenu {
                            Button("复制课堂 ID") {
                                UIPasteboard.general.string = lessonID
                                copied = true
                            }
                        }
                    }
                }
            }
        }
        .wallpaperSurface()
        .overlay(alignment: .bottom) {
            if copied { Text("已复制课堂 ID").padding().background(.regularMaterial, in: Capsule()).allowsHitTesting(false) }
        }
        .task(id: copied) {
            if copied {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copied = false }
            }
        }
        .refreshable { model.run { try await model.loadCourses() } }
    }

    private var allClassrooms: some View {
        MaterialList {
            if model.selected == nil {
                ContentUnavailableView("请先登录", systemImage: "person.crop.circle.badge.exclamationmark")
            } else {
                let query = classroomSearch.trimmingCharacters(in: .whitespacesAndNewlines)
                let matches = model.courses.indices.filter { index in
                    let row = model.courses[index]
                    return query.isEmpty || ["course_name", "classroom_name", "course_id"]
                        .contains { row.field($0).localizedStandardContains(query) }
                }
                if matches.isEmpty && !model.busy {
                    if query.isEmpty {
                        ContentUnavailableView("暂无课程", systemImage: "books.vertical")
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                ForEach(matches, id: \.self) { index in
                    let row = model.courses[index]
                    VStack(alignment: .leading) {
                        Text(row.field("course_name").nonempty ?? row.field("course_id")).appTextStyle(.contentTitle)
                        if let room = row.field("classroom_name").nonempty { Text(room).appTextStyle(.secondary, fallback: .secondary) }
                    }
                }
            }
        }
        .wallpaperSurface()
        .searchable(text: $classroomSearch, prompt: "搜索课程或班级")
        .onChange(of: model.selected) { _, _ in classroomSearch = "" }
        .refreshable { model.run { try await model.loadCourses() } }
    }

    private var activities: some View {
        MaterialList {
            if model.selected == nil {
                ContentUnavailableView("请先登录", systemImage: "person.crop.circle")
            } else {
                let courses = Set(model.feed.map { $0.field("courseName") }.filter { !$0.isEmpty }).sorted()
                HStack {
                    Menu {
                        Picker("课程", selection: $course) {
                            Text("全部课程").tag("")
                            ForEach(courses, id: \.self) { Text($0).tag($0) }
                        }
                    } label: { Label(course.nonempty ?? "全部课程", systemImage: "books.vertical").lineLimit(1) }
                    Spacer()
                    Menu {
                        Picker("类型", selection: $type) {
                            Text("全部类型").tag("")
                            Text("课堂").tag("14")
                            Text("作业").tag("5")
                        }
                    } label: {
                        Label(type == "14" ? "课堂" : type == "5" ? "作业" : "全部类型", systemImage: "line.3.horizontal.decrease")
                            .fixedSize()
                    }
                }
                .buttonStyle(.borderless)
                if let error = model.feedError {
                    VStack(alignment: .leading) {
                        Text(error)
                        if let updated = model.feedUpdated { Text("显示缓存 · \(updated.formatted())").font(.footnote) }
                    }
                }
                if model.loadingFeed && model.feed.isEmpty { ProgressView("正在刷新动态") }
                let groups = feedGroups
                if groups.isEmpty && !model.loadingFeed { Text("暂无匹配的动态").foregroundStyle(.secondary) }
                ForEach(groups, id: \.day) { group in
                    AppSection(group.title) {
                        ForEach(group.rows.indices, id: \.self) { index in
                            let item = group.rows[index]
                            if item.field("coursewareType") == "14" {
                                NavigationLink(value: ActivityClassroomRoute(id: item.field("coursewareId"),
                                    title: item.field("coursewareTitle").nonempty ?? item.field("courseName"))) {
                                    NavigationRowLabel { activityLabel(item) }
                                }.glassNavigationInteraction()
                            } else { activityLabel(item) }
                        }
                    }
                }
                if model.canPage && !model.feed.isEmpty {
                    Button("加载更多") { Task { await model.refreshFeed(reset: false) } }
                        .disabled(model.loadingFeed)
                }
            }
        }
        .wallpaperSurface()
        .searchable(text: $feedSearch, prompt: "搜索已加载的动态")
        .refreshable { await model.refreshFeed(reset: true) }
    }

    private var feedGroups: [FeedDay] {
        let matches = model.feed.filter { row in
            (type.isEmpty || row.field("coursewareType") == type) &&
            (course.isEmpty || row.field("courseName") == course) &&
            (feedSearch.isEmpty || ["courseName", "coursewareTitle", "teacher"].contains { row.field($0).localizedStandardContains(feedSearch) })
        }
        let groups = Dictionary(grouping: matches) { row in
            guard let ms = Double(row.field("createTime")) else { return Date.distantPast }
            return Calendar.current.startOfDay(for: Date(timeIntervalSince1970: ms / 1000))
        }
        return groups.map { FeedDay(day: $0.key, rows: $0.value) }.sorted { $0.day > $1.day }
    }

    private func activityLabel(_ row: JSON) -> some View {
        HStack {
        Image(systemName: row.field("coursewareType") == "14" ? "person.2.fill" : "doc.text")
            .foregroundStyle(Color.accentColor)
        VStack(alignment: .leading, spacing: 4) {
            Text(row.field("coursewareTitle").nonempty ?? row.field("courseName"))
                .font(.body).appTextStyle(.contentTitle, fallback: .primary)
            Text(row.field("courseName")).font(.subheadline).appTextStyle(.secondary, fallback: .secondary)
            if let ms = Double(row.field("createTime")) {
                Text(Date(timeIntervalSince1970: ms / 1000), format: .dateTime.hour().minute())
                    .font(.footnote).appTextStyle(.detail, fallback: .secondary)
            }
        }
        .lineSpacing(3)
        }
    }

    private var accountManagement: some View {
        MaterialList {
            SettingsPickerRow("服务", value: model.service.title, selection: Binding(get: { model.service }, set: model.switchService)) {
                ForEach(Service.allCases) { Text($0.title).tag($0) }
            }
            .ownsGlassRowLayout()
            AppSection("已保存账号") {
                ForEach(model.accounts) { account in
                    Button {
                        model.select(account)
                    } label: {
                        HStack {
                            Text(account.name.nonempty ?? account.userID).appTextStyle(.contentTitle)
                            Spacer()
                            Text(account.service.title)
                                .font(.caption)
                                .appTextStyle(.detail, fallback: .secondary)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.quaternary, in: Capsule())
                            if model.selected == account.id { Image(systemName: "checkmark") }
                        }
                    }
                    .swipeActions {
                        Button("移除", role: .destructive) { removing = account }
                    }
                    .contextMenu {
                        Button("移除账号", systemImage: "trash", role: .destructive) { removing = account }
                    }
                }
            }
            Section {
                Button("生成登录二维码", systemImage: "qrcode") { model.login() }
                if let qr = model.qr {
                    Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                        .padding(20).background(.white)
                        .accessibilityLabel("雨课堂登录二维码")
                }
                if let status = model.loginStatus { Text(status).foregroundStyle(.secondary) }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("账号管理")
        .confirmationDialog("移除这个账号？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { account in
            Button("移除 \(account.name)", role: .destructive) { model.delete(account) }
        }
    }

    private var settings: some View {
        MaterialList {
            NavigationLink { accountManagement } label: {
                NavigationRowLabel {
                    HStack(spacing: 14) {
                        if let avatar = model.accountAvatar {
                            Image(uiImage: avatar).resizable().scaledToFill().frame(width: 54, height: 54).clipShape(Circle())
                        } else { Image(systemName: "person.crop.circle.fill").font(.system(size: 46)).foregroundStyle(.secondary) }
                        VStack(alignment: .leading, spacing: 4) {
                            let account = model.accounts.first { $0.id == model.selected }
                            Text(account?.name.nonempty ?? account?.userID ?? "登录或添加账号").font(.headline)
                            Text(model.service.title + " · 账号管理").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }.glassNavigationInteraction()
            AppSection("资料库") {
                SettingsLink("离线课件库", "books.vertical.fill", .teal) { OfflineDeckLibrary(model: model) }
                SettingsLink("下载列表", "arrow.down.circle.fill", .blue, count: downloads.entries.filter {
                    $0.account == model.selected && ($0.status == .queued || $0.status == .downloading)
                }.count) { OfflineDownloadList(model: model) }
                SettingsLink("AI 答案库", "tray.full.fill", .indigo) { AIAnswerLibrary(account: model.selected) }
            }
            AppSection("设置") {
                SettingsLink("外观", "paintpalette.fill", .purple) {
                    MaterialForm { AppearanceSettings() }.wallpaperSurface().appNavigationTitle("外观")
                }
                SettingsLink("PPT 播放器", "rectangle.on.rectangle", .orange) { pptSettings }
                SettingsLink("弹幕", "text.bubble.fill", .blue) { DanmuSettingsView() }
                SettingsLink("AI 服务", "sparkles", .indigo) { AISettingsView() }
                SettingsLink("存储与缓存", "internaldrive.fill", .gray) { StoragePanel(model: model) }
            }
            AppSection("应用信息") {
                SettingsLink("关于", "info.circle.fill", .blue) { AppInformationView(licenses: false) }
                SettingsLink("开放源代码许可", "doc.text.fill", .gray) { AppInformationView(licenses: true) }
            }
        }
        .wallpaperSurface()
    }

    private var pptSettings: some View {
        MaterialForm {
            Toggle("自动保存课件至课件库", isOn: $automaticallySaveCourseware)
            Toggle("缓存 PPT", isOn: $appearance.cachePPT)
            if appearance.cachePPT {
                SettingsPickerRow("预加载 PPT", value: appearance.pptPreload.title, selection: $appearance.pptPreload) {
                    ForEach(PPTPreload.allCases) { option in Text(option.title).tag(option) }
                }
                .ownsGlassRowLayout()
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("PPT")
    }

}

extension String {
    var nonempty: String? { isEmpty ? nil : self }
}

@MainActor
private struct JoinClassroomSheet: View {
    let onJoin: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var scanning = false
    @State private var error: String?
    @State private var requestingCamera = false

    var body: some View {
        NavigationStack {
            MaterialForm {
                Section {
                    TextField("输入课堂 ID", text: $input, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("确认进入课堂") { onJoin(input) }
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("使用 ID 进入课堂").appTextStyle(.smallTitle)
                } footer: {
                    Text("输入课堂 ID，也可以粘贴课堂二维码链接。")
                }
                Section {
                    if DataScannerViewController.isSupported {
                        Button("扫描课堂二维码", systemImage: "qrcode.viewfinder") {
                            requestingCamera = true
                            Task {
                                defer { requestingCamera = false }
                                if await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable {
                                    scanning = true
                                } else {
                                    error = "相机不可用，请检查相机权限或手动输入课堂 ID"
                                }
                            }
                        }
                        .disabled(requestingCamera)
                    } else {
                        Text("此设备不支持扫码").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("扫码进入课堂").appTextStyle(.smallTitle)
                } footer: {
                    Text("用相机扫描老师展示的课堂二维码。")
                }
            }
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { FrostedReaderBackground() }
            .appNavigationTitle("加入课堂")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .navigationDestination(isPresented: $scanning) {
                Scanner { result in
                    switch result {
                    case .success(let value): onJoin(value)
                    case .failure(let failure):
                        scanning = false
                        error = failure.localizedDescription
                    }
                }
                .appNavigationTitle("扫描课堂二维码")
                .navigationBarTitleDisplayMode(.inline)
            }
            .alert("加入课堂", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
        }
    }
}

struct Scanner: UIViewControllerRepresentable {
    let complete: (Result<String, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(complete: complete) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() }
        catch {
            let coordinator = context.coordinator
            DispatchQueue.main.async { coordinator.finish(.failure(error)) }
        }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let complete: (Result<String, Error>) -> Void
        var delivered = false

        init(complete: @escaping (Result<String, Error>) -> Void) { self.complete = complete }

        func finish(_ result: Result<String, Error>) {
            guard !delivered else { return }
            delivered = true
            complete(result)
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    scanner.stopScanning()
                    finish(.success(value))
                    return
                }
            }
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(.failure(error))
        }
    }
}
