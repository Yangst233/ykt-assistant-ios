import SwiftUI
import ImageIO

struct PageThumbnail: View {
    let deck: Deck
    let api: RainAPI
    let index: Int
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.1)
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Image(systemName: "photo") }
            else { ProgressView() }
        }
        .aspectRatio(1.55, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: "\(deck.id):\(index)") {
            if image != nil { return }
            do {
                try await Task.sleep(for: .milliseconds(100))
                let data = try await deck.pageData(index, api: api)
                try Task.checkCancellation()
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 360
                      ] as CFDictionary) else { throw RainError.invalid("缩略图") }
                image = UIImage(cgImage: thumb)
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct PageBrowser: View {
    let deck: Deck
    let api: RainAPI
    let current: Int
    let jump: (Int) -> Void
    @State private var page = 1
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 128))], spacing: 18) {
                        ForEach(deck.slides.indices, id: \.self) { index in
                            Button { jump(index) } label: {
                                VStack {
                                    PageThumbnail(deck: deck, api: api, index: index)
                                    Text("第 \(index + 1) 页").font(.caption)
                                        .foregroundStyle(page == index + 1 ? Color.accentColor : .primary)
                                }
                            }.buttonStyle(.plain).id(index)
                        }
                    }.padding()
                }
                .onAppear { page = current + 1; proxy.scrollTo(current, anchor: .center) }
                .safeAreaInset(edge: .bottom) {
                    VStack {
                        if deck.slides.count > 1 {
                            Slider(value: Binding(get: { Double(page) }, set: { page = Int($0) }),
                                   in: 1...Double(deck.slides.count), step: 1) { editing in
                                if !editing { proxy.scrollTo(page - 1, anchor: .center) }
                            }.accessibilityLabel("页码")
                        }
                        Button("跳到第 \(page) 页并自由浏览") { jump(page - 1) }.buttonStyle(.borderedProminent)
                    }.padding().background(.regularMaterial)
                }
            }
            .navigationTitle("课件缩略图").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
