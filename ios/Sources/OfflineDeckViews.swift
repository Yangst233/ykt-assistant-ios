import SwiftUI

struct OfflineDeckLibrary: View {
    typealias Record = OfflineStorage.SavedDeck
    private static let chineseDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy年MM月dd日"
        return formatter
    }()
    @ObservedObject var model: AppModel
    var lessonIDs: Set<String>? = nil
    @EnvironmentObject private var queue: OfflineDownloadQueue
    @EnvironmentObject private var export: CoursewareExport
    @State private var records: [Record] = []
    @State private var directory: URL?
    @State private var search = ""
    @State private var sort = "下载时间"
    @AppStorage("libraryGrid") private var grid = false
    @State private var editing = false
    @State private var selection = Set<UUID>()
    @State private var rename: Record?
    @State private var name = ""
    @State private var deleting = Set<UUID>()

    private var filtered: [Record] {
        let matches = records.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
        switch sort {
        case "名称": return matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case "文件大小": return matches.sorted { $0.bytes > $1.bytes }
        default: return matches
        }
    }

    var body: some View {
        MaterialList {
            if records.isEmpty {
                ContentUnavailableView("暂无离线课件", systemImage: "books.vertical",
                    description: Text(lessonIDs == nil ? "在播放器中选择「保存至离线课件库」。" : "仅显示已关联课堂的课件。可在课程详情加载更早的动态，或进入完整离线库查看。"))
            } else if filtered.isEmpty { ContentUnavailableView.search(text: search) }
            else if let directory, let api = model.api {
                if grid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], spacing: 16) {
                        ForEach(filtered) { record in tile(record, directory, api) }
                    }
                } else {
                    ForEach(filtered) { record in tile(record, directory, api) }
                }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("离线课件库")
        .searchable(text: $search, prompt: "搜索课件")
        .onAppear(perform: reload)
        .onChange(of: queue.libraryRevision) { _, _ in reload() }
        .onChange(of: model.selected) { _, _ in
            selection = []; deleting = []; rename = nil; editing = false; reload()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(grid ? "列表" : "网格", systemImage: grid ? "list.bullet" : "square.grid.2x2") { grid.toggle() }
                Menu("管理", systemImage: "ellipsis.circle") {
                    Picker("排序", selection: $sort) {
                        ForEach(["下载时间", "名称", "文件大小"], id: \.self) { Text($0).tag($0) }
                    }
                    Button(editing ? "完成" : "多选") { editing.toggle(); selection = [] }
                    if editing { Button("全选搜索结果") { selection = Set(filtered.map(\.id)) } }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if editing {
                Button("删除已选的 \(selection.count) 份课件", role: .destructive) { deleting = selection }
                    .buttonStyle(.borderedProminent).disabled(selection.isEmpty).padding()
            }
        }
        .confirmationDialog("删除 \(deleting.count) 份离线课件？", isPresented: Binding(
            get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }), titleVisibility: .visible, presenting: deleting) { ids in
            Button("删除", role: .destructive) { remove(ids) }
        }
        .alert("重命名课件", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { item in
            TextField("课件名", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { saveName(item) }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func tile(_ record: Record, _ folder: URL, _ api: RainAPI) -> some View {
        let deck = record.deck(in: folder)
        let layout = grid ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 12))
        return Button {
            if editing {
                if selection.remove(record.id) == nil { selection.insert(record.id) }
            } else { model.deck = deck }
        } label: {
            layout {
                if editing { Image(systemName: selection.contains(record.id) ? "checkmark.circle.fill" : "circle") }
                PageThumbnail(deck: deck, api: api, index: 0).frame(width: grid ? nil : 92)
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.title).appTextStyle(.contentTitle)
                    Text("\(record.count) 页 · \(ByteCountFormatter.string(fromByteCount: Int64(record.bytes), countStyle: .file))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(Self.chineseDate.string(from: record.date)).font(.caption).foregroundStyle(.secondary)
                }
                if !grid { Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("重命名", systemImage: "pencil") { name = record.title; rename = record }
            Menu("导出课件", systemImage: "square.and.arrow.up") {
                ForEach(["PPTX", "PDF", "ZIP"], id: \.self) { format in
                    Button(format) { export.start(deck, api: api, pptx: format == "PPTX", name: nil, pdf: format == "PDF") }
                }
            }.disabled(export.running)
            Button("删除下载", systemImage: "trash", role: .destructive) { deleting = [record.id] }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("删除", role: .destructive) { deleting = [record.id] }
            Button("重命名") { name = record.title; rename = record }
        }
    }

    private func reload() {
        records = []
        directory = nil
        guard let account = model.selected else { return }
        do {
            let folder = try OfflineStorage.directory(account)
            directory = folder
            records = OfflineStorage.decks(folder).filter { record in
                guard let lessonIDs else { return true }
                return CourseItem.belongs(record.sourceKey, to: lessonIDs)
            }
        } catch { model.error = error.localizedDescription }
    }

    private func saveName(_ record: Record) {
        guard let directory else { return }
        var copy = record
        copy.title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let url = directory.appendingPathComponent(copy.id.uuidString).appendingPathComponent("deck.json")
            try JSONEncoder().encode(copy).write(to: url, options: [.atomic, .completeFileProtection])
            reload()
        } catch { model.error = error.localizedDescription }
    }

    private func remove(_ ids: Set<UUID>) {
        guard let directory else { return }
        for id in ids {
            do { try FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString)) }
            catch { model.error = error.localizedDescription }
        }
        selection = []
        editing = false
        reload()
    }
}

@MainActor
struct OfflineDownloadList: View {
    @ObservedObject var model: AppModel
    @State private var saved: [OfflineStorage.SavedDeck] = []
    private var account: String? { model.selected }
    private func group(_ entry: OfflineDownloadQueue.Entry) -> String {
        switch entry.status {
        case .paused: return "已暂停"
        case .queued: return "等待下载"
        case .saved: return "已完成"
        case .cancelled: return "已取消"
        case .failed: return "下载失败"
        default: return "正在下载"
        }
    }
    @EnvironmentObject private var queue: OfflineDownloadQueue

    var body: some View {
        MaterialList {
            let entries = queue.entries.filter { $0.account == account }
            if entries.isEmpty {
                ContentUnavailableView("暂无下载任务", systemImage: "arrow.down.circle",
                    description: Text("在课件播放器中选择「保存至离线课件库」即可添加任务。"))
            }
            ForEach(["正在下载", "等待下载", "已暂停", "下载失败", "已取消", "已完成"], id: \.self) { title in
                let tasks = entries.filter { group($0) == title }
                if !tasks.isEmpty {
                    AppSection(title) {
                        ForEach(tasks) { entry in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(entry.title).font(.headline)
                                taskActions(entry)
                            }.buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("下载列表")
        .task(id: "\(account ?? ""):\(queue.libraryRevision)") {
            saved = []
            if let account, let directory = try? OfflineStorage.directory(account) { saved = OfflineStorage.decks(directory) }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("清除已完成") {
                    for entry in queue.entries where entry.account == account && entry.status == .saved { queue.remove(entry.id) }
                }.disabled(!queue.entries.contains { $0.account == account && $0.status == .saved })
            }
        }
    }

    @ViewBuilder private func taskActions(_ entry: OfflineDownloadQueue.Entry) -> some View {
        switch entry.status {
        case .queued:
            Label("等待下载", systemImage: "clock")
            Button("取消下载", role: .destructive) { queue.cancel(entry.id) }
        case .paused:
            Text("已完成 \(entry.progress.count) / \(entry.total) 页")
            HStack {
                Button("继续下载") { queue.retry(entry.id) }
                Spacer()
                Button("取消下载", role: .destructive) { queue.cancel(entry.id) }
            }
        case .pausing: ProgressView("正在暂停…")
        case .cancelling: ProgressView("正在取消…")
        case .downloading:
            let done = entry.progress.count
            ProgressView("\(done) / \(entry.total) 页 · \(done * 100 / entry.total)%",
                         value: Double(done), total: Double(entry.total))
            Text(entry.progress.detail).font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("暂停") { queue.pause(entry.id) }
                Spacer()
                Button("取消下载", role: .destructive) { queue.cancel(entry.id) }
            }
        case .saved:
            if let record = saved.first(where: { $0.id == entry.id }), let account {
                Button("打开课件", systemImage: "play.circle") {
                    do { model.deck = record.deck(in: try OfflineStorage.directory(account)) }
                    catch { model.error = error.localizedDescription }
                }
            } else { Text("本地文件已移除").foregroundStyle(.secondary) }
            removeRecord(entry)
        case .cancelled:
            Label("已取消", systemImage: "xmark.circle")
            Button("继续下载") { queue.retry(entry.id) }
            removeRecord(entry)
        case .failed(let error):
            Label("下载失败", systemImage: "exclamationmark.circle")
            Text(error).font(.footnote).foregroundStyle(.secondary)
            Button("重试") { queue.retry(entry.id) }
            removeRecord(entry)
        }
    }

    private func removeRecord(_ entry: OfflineDownloadQueue.Entry) -> some View {
        Button("移除任务记录", role: .destructive) { queue.remove(entry.id) }
    }
}
