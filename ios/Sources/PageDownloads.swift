import SwiftUI
import Network

struct DownloadOptions: View {
    @AppStorage("ppt.parallel") private var parallel = true
    @AppStorage("ppt.workers") private var workers = 5
    @AppStorage("ppt.retries") private var retries = 3
    @AppStorage("ppt.wifiFast") private var wifiFast = true

    var body: some View {
        AppSection("下载设置") {
            Toggle("多线程下载", isOn: $parallel)
            if parallel {
                SettingsPickerRow("并发下载数", value: "\(workers)", selection: $workers) {
                    ForEach([2, 3, 5, 8, 10], id: \.self) { Text("\($0)").tag($0) }
                }.ownsGlassRowLayout()
                Toggle("仅 Wi-Fi 高速下载", isOn: $wifiFast)
            }
            Stepper("失败重试 \(retries) 次", value: $retries, in: 0...5)
            Text("自动保存、手动保存和导出共用并发上限。仅 Wi-Fi 高速下载开启时，其他网络一次下载一页。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct TransferProgress {
    var count = 0
    var limit = 1
    var rate = 0.0
    var eta: Int?
    var detail: String {
        var parts = ["\(limit) 并发"]
        if rate > 0 { parts.append(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s") }
        if let eta { parts.append("约剩 \(eta) 秒") }
        return parts.joined(separator: " · ")
    }
}

// A single budget covers both the background library queue and foreground exports.
private actor PageBudget {
    static let shared = PageBudget()
    private let monitor = NWPathMonitor()
    private var active = 0
    private var paused: Set<UUID> = []
    private var ceiling = 10
    private var retryAfter = Date.distantPast

    init() {
        monitor.pathUpdateHandler = { _ in }
        monitor.start(queue: DispatchQueue(label: "ppt.connection"))
    }

    func waitIfPaused(_ id: UUID) async throws {
        while paused.contains(id) { try await Task.sleep(for: .milliseconds(100)) }
    }

    func pause(_ id: UUID, _ value: Bool) {
        if value { paused.insert(id) } else { paused.remove(id) }
    }

    var limit: Int {
        let defaults = UserDefaults.standard
        let wifi = monitor.currentPath.usesInterfaceType(.wifi)
        let maximum = PageDownloads.capacity(defaults, wifi: wifi)
        return Date() < retryAfter ? min(ceiling, maximum) : maximum
    }

    func acquire(_ id: UUID) async throws {
        while paused.contains(id) || active >= limit {
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        active += 1
    }

    func release(throttled: Bool) {
        active -= 1
        if throttled {
            ceiling = max(1, limit / 2)
            retryAfter = Date().addingTimeInterval(30)
        }
    }
}

// The staging directory belongs to one request and survives retries in this session.
final class PageDownloads: Sendable {
    let id = UUID()
    let folder: URL
    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pages-" + id.uuidString)
    }
    deinit {
        try? FileManager.default.removeItem(at: folder)
        let token = id
        Task { await PageBudget.shared.pause(token, false) }
    }

    static func capacity(_ defaults: UserDefaults, wifi: Bool) -> Int {
        guard defaults.object(forKey: "ppt.parallel") as? Bool ?? true,
              wifi || !(defaults.object(forKey: "ppt.wifiFast") as? Bool ?? true) else { return 1 }
        let value = defaults.integer(forKey: "ppt.workers")
        return [2,3,5,8,10].contains(value) ? value : 5
    }

    func pause(_ value: Bool) async { await PageBudget.shared.pause(id, value) }
    func file(_ index: Int) -> URL { folder.appendingPathComponent("\(index).image") }

    private func fetch(_ index: Int, deck: Deck, api: RainAPI) async throws -> (Int, Int) {
        let destination = file(index)
        if let size = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            return (size, 0)
        }
        let retries = min(5, max(0, UserDefaults.standard.object(forKey: "ppt.retries") as? Int ?? 3))
        let key = await api.pageKey(deck.slides[index])
        if let cached = PageCache.shared.data(key), UIImage(data: cached) != nil {
            try cached.write(to: destination, options: [.atomic, .completeFileProtection])
            return (cached.count, 0)
        }
        var attempt = 0
        while true {
            try await PageBudget.shared.acquire(id)
            let data: Data
            do {
                data = try await deck.pageData(index, api: api)
                guard UIImage(data: data) != nil else { throw RainError.invalid("课件图片") }
            } catch {
                let throttle: Bool
                switch error {
                case RainError.http(429), RainError.http(503): throttle = true
                default: throttle = false
                }
                await PageBudget.shared.release(throttled: throttle)
                try Task.checkCancellation()
                if case RainError.http(let code) = error, (400..<500).contains(code), ![408,429].contains(code) { throw error }
                guard attempt < retries else { throw error }
                try await Task.sleep(for: .seconds((throttle ? 2 : 1) << attempt))
                attempt += 1
                continue
            }
            await PageBudget.shared.release(throttled: false)
            try Task.checkCancellation()
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
            return (data.count, data.count)
        }
    }

    func download(_ deck: Deck, api: RainAPI,
                  report: @escaping @MainActor (TransferProgress) -> Void) async throws -> Int {
        guard !deck.slides.isEmpty else { throw RainError.invalid("课件没有页面") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let total = deck.slides.count
        let started = Date()
        var bytes = 0, network = 0, fetched = 0
        var progress = TransferProgress()
        try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            var next = 0
            while progress.count < total {
                try Task.checkCancellation()
                try await PageBudget.shared.waitIfPaused(id)
                progress.limit = await PageBudget.shared.limit
                while next < total && next - progress.count < progress.limit {
                    let index = next
                    group.addTask { try await self.fetch(index, deck: deck, api: api) }
                    next += 1
                }
                guard let (size, received) = try await group.next() else { throw RainError.invalid("下载未完成") }
                bytes += size
                network += received
                if received > 0 { fetched += 1 }
                progress.count += 1
                let elapsed = max(0.1, Date().timeIntervalSince(started))
                progress.rate = Double(network) / elapsed
                if fetched > 0 && progress.count < total {
                    progress.eta = Int(ceil(elapsed * Double(total - progress.count) / Double(fetched)))
                } else { progress.eta = nil }
                await report(progress)
            }
        }
        try await PageBudget.shared.waitIfPaused(id)
        try Task.checkCancellation()
        return bytes
    }
}

final class PageCache: @unchecked Sendable {
    static let shared = PageCache()
    private let images = NSCache<NSString, NSData>()
    private let files = NSCache<NSString, NSURL>()
    private init() {
        images.totalCostLimit = 32 * 1024 * 1024
        files.countLimit = 2000
    }
    private var enabled: Bool { UserDefaults.standard.object(forKey: "cachePPT") as? Bool ?? true }
    func data(_ key: String) -> Data? {
        guard enabled else { return nil }
        if let data = images.object(forKey: key as NSString) { return data as Data }
        guard let url = files.object(forKey: key as NSString) else { return nil }
        return try? Data(contentsOf: url as URL)
    }
    func store(_ data: Data, key: String) {
        if enabled { images.setObject(data as NSData, forKey: key as NSString, cost: data.count) }
    }
    func register(_ url: URL, key: String) { files.setObject(url as NSURL, forKey: key as NSString) }
    func clear() { images.removeAllObjects(); files.removeAllObjects() }
}
