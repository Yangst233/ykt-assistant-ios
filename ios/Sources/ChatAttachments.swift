import SwiftUI
import PhotosUI
import PDFKit
import UniformTypeIdentifiers

enum ChatEffort: String, Codable, CaseIterable {
    case automatic = "默认", instant = "即时", low = "轻量", high = "深入", max = "最高"

    func apply(to body: inout JSON) {
        guard self != .automatic else { return }
        body["thinking"] = ["type": self == .instant ? "disabled" : "enabled"]
        if self != .instant { body["reasoning_effort"] = self == .low ? "low" : self == .high ? "high" : "max" }
    }
}

struct ChatFile: Codable, Identifiable {
    var id = UUID()
    let name: String
    let bytes: Data
    var text = false
    var part: JSON {
        if text { return ["type": "text", "text": "附件「\(name)」\n" + String(decoding: bytes, as: UTF8.self)] }
        return ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + bytes.base64EncodedString()]]
    }

    static func image(_ data: Data, name: String) throws -> Self {
        Self(name: name, bytes: try QuizAI.prepareImage(data))
    }

    static func read(_ url: URL, slots: Int) throws -> [Self] {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        guard (info.fileSize ?? 0) <= 32_000_000 else { throw RainError.invalid("文件超过 32 MB") }
        let name = url.lastPathComponent
        let data = try Data(contentsOf: url)
        if info.contentType?.conforms(to: .pdf) == true {
            guard let doc = PDFDocument(data: data), !doc.isLocked, doc.pageCount > 0 else { throw RainError.invalid("无法读取 PDF") }
            guard doc.pageCount <= slots else { throw RainError.invalid("PDF 页数超限，还可添加 \(slots) 页") }
            return try (0..<doc.pageCount).map { i in
                guard let page = doc.page(at: i),
                      let jpg = page.thumbnail(of: CGSize(width: 1600, height: 1600), for: .cropBox).jpegData(compressionQuality: 0.85)
                else { throw RainError.invalid("PDF 页面") }
                return Self(name: "\(name) · \(i+1)", bytes: jpg)
            }
        }
        if info.contentType?.conforms(to: .image) == true { return [try image(data, name: name)] }
        guard data.count <= 60000, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw RainError.invalid("请选择不超过 60 KB 的 UTF-8 文本")
        }
        return [Self(name: name, bytes: data, text: true)]
    }
}

struct ChatTools: View {
    @ObservedObject var chat: SlideChatModel
    @State private var choosing = false
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if chat.deepSeek {
                    Button { choosing.toggle() } label: {
                        Label(chat.effort.rawValue, systemImage: "brain").font(.subheadline)
                    }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
                Button {
                    chat.includePage.toggle()
                } label: {
                    Label("第 \(chat.thread.page) 页", systemImage: chat.includePage ? "checkmark.circle.fill" : "circle")
                }.disabled(!chat.includePage && chat.remaining == 0)
                ForEach(chat.files) { file in
                    Button { chat.files.removeAll { $0.id == file.id } } label: {
                        HStack {
                            if !file.text, let image = UIImage(data: file.bytes) {
                                Image(uiImage: image).resizable().scaledToFit().frame(width: 38, height: 30)
                            }
                            Text(file.name).lineLimit(1).frame(maxWidth: 128)
                            Image(systemName: "xmark.circle.fill")
                        }
                    }.accessibilityHint("移除附件")
                }
                if chat.importing { ProgressView() }
            }.font(.footnote).disabled(chat.importing)
        }
        .sheet(isPresented: $choosing) {
            VStack(spacing: 18) {
                Text("DeepSeek · \(chat.effort.rawValue)").font(.title3.bold())
                HStack(spacing: 0) {
                    ForEach(ChatEffort.allCases, id: \.self) { level in
                        Button {
                            withAnimation { chat.effort = level }
                        } label: {
                            VStack {
                                ZStack {
                                    Circle().fill(Color.secondary.opacity(0.4)).frame(width: 11, height: 11)
                                    if chat.effort == level {
                                        Circle().fill(Color(uiColor: .systemBackground))
                                            .overlay(Circle().strokeBorder(Color.blue, lineWidth: 3)).frame(width: 40, height: 40)
                                    }
                                }.frame(height: 44)
                                Text(level.rawValue).font(.caption)
                            }.frame(maxWidth: .infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(chat.effort == level ? .isSelected : [])
                    }
                }.padding(10).modifier(ChatInputSurface())
                Button("完成") { choosing = false }
            }.padding().presentationDetents([.height(250), .medium])
        }
    }
}

struct AttachmentButton: View {
    @ObservedObject var chat: SlideChatModel
    @EnvironmentObject private var app: AppModel
    @State private var photos = false
    @State private var files = false
    @State private var library = false
    @State private var selection: [PhotosPickerItem] = []
    @State private var deck: Deck?

    private func add(_ work: @escaping () async throws -> [ChatFile]) {
        chat.importing = true
        Task { @MainActor in
            defer { chat.importing = false }
            do {
                let items = try await work()
                guard items.count <= chat.remaining else { throw RainError.invalid("附件总数不能超过 9") }
                chat.files += items
            } catch { chat.error = error.localizedDescription }
        }
    }

    var body: some View {
        Menu {
            Button("照片", systemImage: "photo") { photos = true }
            Button("文件（图片、PDF、文本）", systemImage: "folder") { files = true }
            Button("离线课件库", systemImage: "books.vertical") { library = true }
            Button("当前课堂", systemImage: "rectangle.on.rectangle") {
                guard let api = app.api, let lesson = app.lesson, !app.presentation.isEmpty else {
                    chat.error = "当前课堂暂无放映中的课件"; return
                }
                Task {
                    do { deck = try await api.liveDeck(presentation: app.presentation, lesson: lesson, page: nil) }
                    catch { chat.error = error.localizedDescription }
                }
            }
        } label: {
            Image(systemName: "plus").font(.title3).frame(width: 44, height: 44).contentShape(Circle())
        }.accessibilityLabel("添加附件").disabled(chat.importing || chat.remaining == 0)
        .photosPicker(isPresented: $photos, selection: $selection, maxSelectionCount: max(1, chat.remaining), matching: .images)
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            selection = []
            add {
                var result: [ChatFile] = []
                for item in items {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw RainError.invalid("无法读取照片") }
                    result.append(try ChatFile.image(data, name: "照片 \(result.count + 1)"))
                }
                return result
            }
        }
        .fileImporter(isPresented: $files, allowedContentTypes: [.image, .pdf, .text, .json], allowsMultipleSelection: true) { result in
            add {
                var values: [ChatFile] = []
                for url in try result.get() {
                    guard values.count < chat.remaining else { throw RainError.invalid("最多 9 个附件") }
                    values += try ChatFile.read(url, slots: chat.remaining - values.count)
                }
                return values
            }
        }
        .sheet(item: $deck) { current in
            NavigationStack {
                if let api = app.api { AttachmentPages(chat: chat, deck: current, api: api) { deck = nil } }
            }
        }
        .sheet(isPresented: $library) {
            NavigationStack {
                if let api = app.api, let folder = try? OfflineStorage.directory(chat.account) {
                    let decks = OfflineStorage.decks(folder)
                    List(decks) { item in
                        NavigationLink(item.title) {
                            AttachmentPages(chat: chat, deck: item.deck(in: folder), api: api) { library = false }
                        }
                    }.overlay { if decks.isEmpty { ContentUnavailableView("暂无离线课件", systemImage: "books.vertical") } }
                        .navigationTitle("离线课件库")
                }
            }
        }
    }
}

private struct AttachmentPages: View {
    @ObservedObject var chat: SlideChatModel
    let deck: Deck
    let api: RainAPI
    let close: () -> Void
    @State private var pages: Set<Int> = []
    @State private var error: String?
    @State private var loading = false
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [.init(.adaptive(minimum: 142))]) {
                ForEach(deck.slides.indices, id: \.self) { index in
                    Button {
                        if pages.contains(index) { pages.remove(index) }
                        else if pages.count < chat.remaining { pages.insert(index) }
                    } label: {
                        VStack {
                            PageThumbnail(deck: deck, api: api, index: index)
                            Label("第 \(index+1) 页", systemImage: pages.contains(index) ? "checkmark.circle.fill" : "circle")
                        }
                    }.disabled(!pages.contains(index) && pages.count >= chat.remaining)
                }
            }.padding()
        }.disabled(loading).navigationTitle("选页 \(pages.count)/\(chat.remaining)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if loading { ProgressView() }
                else { Button("添加") { load() }.disabled(pages.isEmpty) }
            }
        }
        .interactiveDismissDisabled(loading)
        .navigationBarBackButtonHidden(loading)
        .alert("无法添加", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") {}
        } message: { Text(error ?? "") }
    }

    private func load() {
        loading = true
        Task {
            defer { loading = false }
            do {
                var result: [ChatFile] = []
                for index in pages.sorted() {
                    let data = try await deck.pageData(index, api: api)
                    result.append(try ChatFile.image(data, name: "\(deck.title) · 第 \(index+1) 页"))
                }
                chat.files += result
                close()
            } catch { self.error = error.localizedDescription }
        }
    }
}
