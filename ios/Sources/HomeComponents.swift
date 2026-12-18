import SwiftUI

struct FeedDay {
    let day: Date
    let rows: [JSON]
    var title: String {
        if day == .distantPast { return "其他日期" }
        if Calendar.current.isDateInToday(day) { return "今天" }
        if Calendar.current.isDateInYesterday(day) { return "昨天" }
        return day.formatted(date: .numeric, time: .omitted)
    }
}

struct SettingsLink<Destination: View>: View {
    let title: String
    let symbol: String
    let color: Color
    let count: Int
    let destination: () -> Destination

    init(_ title: String, _ symbol: String, _ color: Color, count: Int = 0, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.count = count
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination) {
            NavigationRowLabel {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white).frame(width: 30, height: 30)
                        .background(color, in: RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
                    Text(title)
                    if count > 0 {
                        Spacer()
                        Text("\(count)").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                            .foregroundStyle(.white).background(Color.accentColor, in: Capsule())
                    }
                }
            }
        }.glassNavigationInteraction()
    }
}

struct LiveCourseCard: View {
    @ObservedObject var model: AppModel
    let lessonID: String
    let title: String
    let room: String
    @State private var info: JSON?
    @State private var report: JSON?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("进行中", systemImage: "play.fill").font(.caption.bold())
                    .padding(.horizontal, 9).padding(.vertical, 5).background(.green.opacity(0.18), in: Capsule())
                Spacer()
                if let report {
                    Text(ClassroomMetadata.status(info: info, report: report)).font(.footnote)
                }
            }
            Text(title).font(.title3.bold())
            let subtitle = [info?.field("teacherName") ?? "", room].filter { !$0.isEmpty }.joined(separator: " · ")
            if !subtitle.isEmpty { Text(subtitle).font(.subheadline).appTextStyle(.secondary, fallback: .secondary) }
            if let start = Double(info?.field("start") ?? ""), start > 0 {
                Text("\(Date(timeIntervalSince1970: start / 1000).formatted(date: .omitted, time: .shortened)) 开始")
                    .font(.footnote).appTextStyle(.detail, fallback: .secondary)
            }
        }
        .padding(.vertical, 6)
        .task(id: "\(model.selected ?? ""):\(lessonID)") {
            info = nil
            report = nil
            guard let api = model.api else { return }
            let value = try? await api.classroomReport(.info, lessonID: lessonID)
            guard !Task.isCancelled else { return }
            info = value
            let detail = try? await api.classroomReport(.detail, lessonID: lessonID)
            if !Task.isCancelled { report = detail }
        }
    }
}

struct StoragePanel: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var appearance: AppAppearance
    @State private var cleared = false
    var body: some View {
        MaterialList {
            if let account = model.selected, let folder = try? OfflineStorage.directory(account) {
                let bytes = OfflineStorage.decks(folder).reduce(0) { $0 + $1.bytes }
                LabeledContent("离线课件", value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                SettingsLink("管理离线课件", "books.vertical.fill", .teal) { OfflineDeckLibrary(model: model) }
            }
            Button("清理 PPT 内存缓存") {
                appearance.clearMemoryCache()
                cleared = true
            }
            if cleared { Text("已清理内存缓存").font(.footnote) }
        }.wallpaperSurface().appNavigationTitle("存储与缓存")
    }
}
