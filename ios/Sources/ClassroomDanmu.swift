import SwiftUI
import AVFoundation

@MainActor
final class ClassroomDanmu: ObservableObject {
    struct Message: Identifiable {
        let id = UUID()
        let sender: String
        let senderID: String
        let text: String
        let isOwn: Bool
    }

    @Published private(set) var messages: [Message] = []
    @Published var sending = false
    @Published var error: String?

    @Published private var names: [String: String] = [:]
    private var requestedNames: Set<String> = []
    private var recent: [String: [Date]] = [:]
    private var sent: [String: Date] = [:]
    private let speech = AVSpeechSynthesizer()
    private let settings = UserDefaults.standard

    var enabled: Bool { settings.object(forKey: "danmuEnabled") as? Bool ?? true }

    func reset() {
        messages = []
        names = [:]
        requestedNames = []
        recent = [:]
        sent = [:]
        sending = false
        error = nil
        stopSpeech()
    }

    func stopSpeech() { speech.stopSpeaking(at: .immediate) }

    func ingest(_ event: JSON, ownID: String) -> String? {
        guard enabled else { return nil }
        let text = event.field("danmu").trimmingCharacters(in: .whitespacesAndNewlines)
        let sender = event.field("userid")
        guard !text.isEmpty, !sender.isEmpty else { return nil }
        let isOwn = sender == ownID
        messages.append(Message(sender: isOwn ? "我" : "同学", senderID: sender, text: text, isOwn: isOwn))
        if messages.count > 200 { messages.removeFirst(messages.count - 200) }
        if !isOwn && settings.bool(forKey: "danmuSpeakReceived") { speak("收到课堂弹幕：" + text) }
        guard !isOwn, settings.bool(forKey: "danmuAutoFollow") else { return nil }

        let now = Date()
        let cutoff = now.addingTimeInterval(-60)
        recent = recent.filter { ($0.value.last ?? .distantPast) >= cutoff }
        sent = sent.filter { $0.value >= cutoff }
        let key = text.lowercased()
        guard sent[key] == nil else { return nil }
        let threshold = min(100, max(2, settings.object(forKey: "danmuThreshold") as? Int ?? 5))
        var matches = recent[key, default: []].filter { $0 >= cutoff }
        matches.append(now)
        if matches.count < threshold {
            recent[key] = matches
            return nil
        }
        recent[key] = nil
        sent[key] = now
        return text
    }

    func senderName(for message: Message) -> String { names[message.senderID] ?? message.sender }

    func shouldLoadName(_ id: String) -> Bool {
        enabled && !id.isEmpty && requestedNames.insert(id).inserted
    }

    func saveName(_ name: String, for id: String) {
        if !name.isEmpty { names[id] = name }
    }

    func announceSent() {
        if enabled && settings.bool(forKey: "danmuSpeakSent") { speak("弹幕发送成功") }
    }

    private func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: String(text.prefix(160)))
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        speech.speak(utterance)
    }
}

struct DanmuSettingsView: View {
    @AppStorage("danmuEnabled") private var enabled = true
    @AppStorage("danmuAutoFollow") private var autoFollow = false
    @AppStorage("flightDuration") private var duration = 7.0
    @AppStorage("flightSize") private var fontSize = 16.0
    @AppStorage("flightOpacity") private var opacity = 1.0
    @AppStorage("flightRange") private var area = 3
    @AppStorage("flightBorder") private var borderEnabled = true
    @AppStorage("flightColor") private var ink = "白色"
    @AppStorage("flightLanes") private var maximumLanes = 4
    @AppStorage("danmuThreshold") private var threshold = 5
    @AppStorage("danmuSpeakReceived") private var speakReceived = false
    @AppStorage("danmuSpeakSent") private var speakSent = false

    var body: some View {
        MaterialForm {
            Toggle("启用课堂弹幕", isOn: $enabled)
            if enabled {
                AppSection("播放器滚动弹幕") {
                    Stepper("字号 \(Int(fontSize)) pt", value: $fontSize, in: 12...28)
                    Text("不透明度 \(opacity.formatted(.percent))")
                    Slider(value: $opacity, in: 0.2...1, step: 0.01).accessibilityLabel("弹幕不透明度")
                    SettingsPickerRow("速度", value: duration == 7 ? "标准" : duration > 7 ? "慢" : "快", selection: $duration) {
                        Text("慢").tag(10.0)
                        Text("标准").tag(7.0)
                        Text("快").tag(4.0)
                    }.ownsGlassRowLayout()
                    SettingsPickerRow("范围", value: area == 1 ? "全屏" : "上方 1/\(area)", selection: $area) {
                        Text("上方 1/3").tag(3)
                        Text("上半屏").tag(2)
                        Text("全屏").tag(1)
                    }.ownsGlassRowLayout()
                    Stepper("最多同屏 \(maximumLanes) 条", value: $maximumLanes, in: 1...12)
                    Toggle("我的弹幕边框", isOn: $borderEnabled)
                    SettingsPickerRow("文字颜色", value: ink, selection: $ink) {
                        ForEach(["白色", "黄色", "青色", "粉色"], id: \.self) { Text($0).tag($0) }
                    }.ownsGlassRowLayout()
                }
                AppSection("自动跟随") {
                    Toggle("自动跟随发送", isOn: $autoFollow)
                    if autoFollow {
                        Stepper("相同弹幕达到 \(threshold) 条", value: $threshold, in: 2...100)
                        Text("60 秒内达到阈值时跟随发送，同一内容发送后冷却 60 秒。")
                            .font(.footnote).appTextStyle(.detail, fallback: .secondary)
                    }
                }
                AppSection("语音播报") {
                    Toggle("播报收到的弹幕", isOn: $speakReceived)
                    Toggle("播报发送成功", isOn: $speakSent)
                }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("弹幕设置")
    }
}

@MainActor
struct ClassroomDanmuView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var danmu: ClassroomDanmu
    @AppStorage("danmuEnabled") private var enabled = true
    @State private var draft = ""

    @State private var atBottom = true
    @State private var unread = 0

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                let bottomEdge = viewport.frame(in: .global).maxY
                MaterialList {
                    if !enabled {
                        ContentUnavailableView("课堂弹幕已关闭", systemImage: "text.bubble")
                    } else {
                        AppSection("实时弹幕") {
                            if danmu.messages.isEmpty { Text("暂无弹幕").foregroundStyle(.secondary) }
                            ForEach(danmu.messages) { message in
                                LabeledContent {
                                    Text(message.isOwn ? "我" : danmu.senderName(for: message)).font(.caption).foregroundStyle(.secondary)
                                } label: {
                                    Text(message.text).fontWeight(.semibold)
                                        .foregroundStyle(message.isOwn ? Color.accentColor : .primary)
                                        .textSelection(.enabled)
                                }
                                .contextMenu { Button("复制") { UIPasteboard.general.string = message.text } }
                            }
                            Color.clear.frame(height: 1).id("end")
                                .onGeometryChange(for: Bool.self) { box in
                                    box.frame(in: .global).minY < bottomEdge + 30
                                } action: { visible in
                                    atBottom = visible
                                    if visible { unread = 0 }
                                }
                                .onDisappear { atBottom = false }
                        }
                    }
                }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: danmu.messages.last?.id) { _, _ in
                    if atBottom || danmu.messages.last?.isOwn == true { proxy.scrollTo("end", anchor: .bottom) }
                    else { unread += 1 }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if enabled {
                    VStack {
                        if unread > 0 {
                            Button("↓ \(unread) 条新消息") { proxy.scrollTo("end", anchor: .bottom); unread = 0 }
                                .buttonStyle(.borderedProminent)
                        }
                        if let error = danmu.error { Text(error).font(.footnote) }
                        HStack {
                            TextField("输入弹幕", text: $draft, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
                            Button {
                                let text = draft
                                Task { if await model.sendClassroomDanmu(text), draft == text { draft = "" } }
                            } label: { Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44) }
                            .accessibilityLabel("发送弹幕")
                            .disabled(danmu.sending || !model.canSendDanmu || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }.padding(.horizontal).padding(.vertical, 6).background(.bar)
                    }
                }
            }
        }
        .wallpaperSurface()
        .appNavigationTitle("课堂弹幕")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { DanmuSettingsView() } label: { Label("弹幕设置", systemImage: "gearshape") }
            }
        }
    }
}
