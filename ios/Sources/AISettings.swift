import SwiftUI

private let providers = [
    ("DeepSeek", "https://api.deepseek.com/v1"),
    ("OpenAI", "https://api.openai.com/v1"),
    ("Google Gemini", "https://generativelanguage.googleapis.com/v1beta/openai"),
    ("通义千问（北京）", "https://dashscope.aliyuncs.com/compatible-mode/v1"),
    ("硅基流动", "https://api.siliconflow.cn/v1"),
    ("OpenRouter", "https://openrouter.ai/api/v1"),
    ("自定义", "")
]

struct AISettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @State private var store = AIProfiles()
    @State private var prefs = AIPreferences.current
    @State private var error: String?
    @State private var loaded = false
    @State private var models: [String] = []
    @State private var job: Task<Void, Never>?
    @State private var confirm = ""
    @State private var showing = false
    private var config: AIConfiguration { store.active.connection }
    private var provider: String {
        guard let host = URL(string: config.address)?.host else { return "自定义" }
        return providers.first { URL(string: $0.1)?.host == host }?.0 ?? "自定义"
    }
    private func ask(_ name: String) { confirm = name; showing = true }
    private func save() {
        do {
            guard prefs.budget >= 0 else { throw RainError.invalid("预算不能小于零") }
            try store.save()
            try prefs.save()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
    private func run(_ operation: String) {
        guard job == nil else { return }
        let connection = config
        job = Task {
            defer { job = nil }
            if operation == "获取模型" {
                do {
                    let list = try await AIProbe.models(connection)
                    if !Task.isCancelled { models = list }
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            } else {
                let rect = CGRect(x: 0, y: 0, width: 64, height: 64)
                let jpeg = UIGraphicsImageRenderer(size: rect.size).jpegData(withCompressionQuality: 0.9) {
                    UIColor.blue.setFill()
                    $0.fill(rect)
                }
                let report = await AIProbe.test(connection, full: operation == "完整检测", image: jpeg)
                if !Task.isCancelled { store.active.report = report }
            }
        }
    }
    private var profileMenu: some View {
        Menu {
            Section("切换默认配置") {
                ForEach(store.profiles.indices, id: \.self) { i in
                    Button { store.selected = i; models = [] } label: {
                        Label(store.profiles[i].title, systemImage: store.selected == i ? "checkmark" : "cpu")
                    }
                }
            }
            Button("新增配置", systemImage: "plus") {
                store.profiles.append(AIProfile())
                store.selected = store.profiles.count - 1
                models = []
            }
            Button("删除当前配置", systemImage: "trash", role: .destructive) { ask("删除当前配置") }
        } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44) }
        .accessibilityLabel("管理模型配置")
    }
    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "sparkles").font(.title).foregroundStyle(.white)
                    .frame(width: 54, height: 54).background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.active.name.nonempty ?? provider).font(.title3.bold())
                    Text(config.model.nonempty ?? "请选择或填写模型").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                profileMenu
            }
            if let report = store.active.report {
                if let latency = report.latency {
                    Label("上次连接成功 · \(latency) ms", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else { Label(report.failure ?? "连接失败", systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                Text(report.date.formatted(date: .numeric, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            } else {
                Label(config.model.isEmpty ? "未配置" : "尚未测试", systemImage: "circle.dotted").foregroundStyle(.secondary)
            }
        }.font(.subheadline).padding(.vertical, 6)
    }

    private var address: Binding<String> {
        Binding(get: { config.address }, set: { value in
            if URL(string: config.address)?.host != URL(string: value)?.host { store.active.connection.key = "" }
            store.active.connection.address = value
            store.active.report = nil
            models = []
        })
    }

    private var connection: some View {
        AppSection("服务配置") {
            TextField("配置别名（选填）", text: $store.active.name)
            Menu {
                ForEach(providers.indices, id: \.self) { i in
                    Button(providers[i].0) {
                        guard providers[i].1 != config.address else { return }
                        store.active.connection = AIConfiguration(address: providers[i].1)
                        store.active.report = nil
                        models = []
                    }
                }
            } label: { LabeledContent("服务提供商", value: provider + "  ⌄").contentShape(Rectangle()) }
            TextField("HTTPS 接口地址", text: address).keyboardType(.URL)
            HStack {
                SecureField("API Key", text: $store.active.connection.key)
                if !config.key.isEmpty { Button("清除") { store.active.connection.key = "" }.buttonStyle(.borderless) }
            }
            HStack {
                TextField("模型名称", text: $store.active.connection.model)
                if models.isEmpty {
                    Button("获取模型") { run("获取模型") }.buttonStyle(.borderless)
                } else {
                    Menu("选择") {
                        ForEach(models, id: \.self) { name in Button(name) { store.active.connection.model = name } }
                    }
                }
            }
            Text("使用兼容 Chat Completions 的 HTTPS 接口。切换预设会清空当前密钥与模型。测试及获取模型会向上方地址发送密钥。").font(.footnote).foregroundStyle(.secondary)
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .onChange(of: config.model) { store.active.report = nil }
        .onChange(of: config.key) { store.active.report = nil; models = [] }
        .id(store.active.id)
    }

    private var capabilities: some View {
        AppSection("模型能力") {
            if let report = store.active.report, !report.checks.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138))], alignment: .leading, spacing: 14) {
                    ForEach(report.checks.keys.sorted(), id: \.self) { name in
                        let verified = report.checks[name] == "已验证"
                        Label(name, systemImage: verified ? "checkmark.circle.fill" : "questionmark.circle")
                            .foregroundStyle(verified ? Color.green : .secondary)
                            .accessibilityValue(verified ? "已验证" : "未确认")
                    }
                }.font(.subheadline)
                Text("问号表示本次未确认。文件由本机解析后以图片或文字发送。").font(.footnote).foregroundStyle(.secondary)
            }
            if job == nil {
                Button("测试连接") { ask("测试连接") }
                Button("完整检测") { ask("完整检测") }
            } else {
                HStack { ProgressView(); Spacer(); Button("停止检测") { job?.cancel() } }
            }
        }
    }
    @ViewBuilder private var preferences: some View {
        AppSection("生成偏好") {
            SettingsPickerRow("回答风格", value: prefs.style, selection: $prefs.style) {
                ForEach(["标准","简洁","详细","教师模式","考试复习","自定义"], id: \.self) { Text($0) }
            }
            if prefs.style == "自定义" { TextField("回答要求", text: $prefs.custom, axis: .vertical) }
            SettingsPickerRow("回答语言", value: prefs.language, selection: $prefs.language) {
                ForEach(["简体中文","繁體中文","英语","日语","与问题相同的语言"], id: \.self) { Text($0) }
            }
            Toggle("流式输出", isOn: $prefs.streaming)
            SettingsLink("对话与阅读", "text.bubble.fill", .blue) { AIReadingSettings(prefs: $prefs) }
        }
        AppSection("使用场景") {
            ForEach(AIScene.allCases, id: \.self) { scene in
                SettingsLink(scene.rawValue, scene == .chat ? "rectangle.on.rectangle" : scene == .quiz ? "checklist" : "square.stack.3d.up.fill", scene == .chat ? .blue : .orange) {
                    AISceneSettings(scene: scene, store: $store, prefs: $prefs)
                }
            }
        }
        AppSection("用量与隐私") {
            if let account = app.selected {
                SettingsLink("Token 用量", "chart.bar.fill", .teal) { AIUsageView(account: account) }
                SettingsLink("数据与隐私", "hand.raised.fill", .indigo) { AIPrivacyView(account: account, profiles: store) }
            }
            SettingsLink("高级设置与计费", "slider.horizontal.3", .gray) { AIAdvancedSettings(profile: $store.active, prefs: $prefs) }
            Button("恢复默认偏好", role: .destructive) { ask("恢复默认偏好") }
        }
    }

    var body: some View {
        MaterialForm {
            Section { card }.disabled(job != nil)
            connection.disabled(job != nil)
            capabilities
            preferences
        }
        .wallpaperSurface().appNavigationTitle("AI 设置")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(!loaded || job != nil) } }
        .onAppear {
            guard !loaded else { return }
            do { store = try AIProfiles.load(); loaded = true } catch { self.error = error.localizedDescription }
        }
        .onDisappear { job?.cancel() }
        .alert("AI 设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
        .confirmationDialog(confirm, isPresented: $showing, titleVisibility: .visible) {
            Button("确认") {
                switch confirm {
                case "删除当前配置": store.removeActive(); models = []
                case "恢复默认偏好": prefs = AIPreferences(); store.routes = [:]
                default: run(confirm)
                }
            }
        } message: {
            Text(confirm.contains("测试") || confirm.contains("检测") ? "向 \(URL(string: config.address)?.host ?? "当前接口") 发送测试数据，可能产生少量费用。完整检测使用示例图片，不发送课件。" : "点击右上角保存后生效。")
        }
    }
}

private struct AIReadingSettings: View {
    @Binding var prefs: AIPreferences
    var body: some View {
        MaterialForm {
            AppSection("DeepSeek 默认思考 · \(prefs.effort.rawValue)") {
                HStack(spacing: 0) {
                    ForEach(ChatEffort.allCases, id: \.self) { choice in
                        Button { prefs.effort = choice } label: {
                            VStack {
                                Image(systemName: prefs.effort == choice ? "largecircle.fill.circle" : "circle.fill")
                                    .font(prefs.effort == choice ? .title2 : .caption2)
                                    .foregroundStyle(prefs.effort == choice ? Color.accentColor : Color.secondary)
                                    .frame(height: 32)
                                Text(choice.rawValue).font(.caption)
                            }.frame(maxWidth: .infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(prefs.effort == choice ? .isSelected : [])
                    }
                }
                Text("可在输入框临时更改。若服务不支持指定档位，请选择默认。").font(.footnote).foregroundStyle(.secondary)
            }
            AppSection("阅读偏好") {
                Toggle("Markdown 排版", isOn: $prefs.markdown)
                Toggle("展开思考过程", isOn: $prefs.expand)
                Toggle("跟随最新回答", isOn: $prefs.scroll)
                Toggle("完成时触感反馈", isOn: $prefs.haptics)
                Stepper("上下文 · \(prefs.rounds) 轮", value: $prefs.rounds, in: 0...20)
            }
        }.wallpaperSurface().appNavigationTitle("对话与阅读")
    }
}

private struct AISceneSettings: View {
    let scene: AIScene
    @Binding var store: AIProfiles
    @Binding var prefs: AIPreferences
    var body: some View {
        MaterialForm {
            AppSection("模型配置") {
                Button { store.routes[scene.rawValue] = nil } label: {
                    LabeledContent("跟随默认配置", value: store.routes[scene.rawValue] == nil ? "✓" : "")
                }
                ForEach(store.profiles) { item in
                    Button { store.routes[scene.rawValue] = item.id } label: {
                        LabeledContent(item.title, value: store.routes[scene.rawValue] == item.id ? "✓" : "")
                    }
                }
            }
            if scene == .chat {
                AppSection("课件") {
                    Toggle("默认附带当前页", isOn: $prefs.attach)
                    SettingsPickerRow("新对话图片长边", value: "\(prefs.pixels) px", selection: $prefs.pixels) {
                        ForEach([1024,1536,2048], id: \.self) { Text("\($0) px") }
                    }
                    Toggle("保存新对话", isOn: $prefs.history)
                }
                AppSection("快捷提问 · 每行一条") {
                    TextField("输入快捷提问", text: $prefs.shortcuts, axis: .vertical).lineLimit(4...12)
                }
            } else {
                AppSection("习题与批量分析共用") {
                    Toggle("优先显示课堂题目的已有答案", isOn: $prefs.preferSaved)
                    Toggle("自动保存到答案库", isOn: $prefs.saveAnswer)
                    Toggle("课堂建议展开解析", isOn: $prefs.expandAnswer)
                    SettingsPickerRow("解析详略", value: prefs.detail, selection: $prefs.detail) {
                        ForEach(["简短","适中","详细"], id: \.self) { Text($0) }
                    }
                }
                if scene == .batch {
                    AppSection("批量请求") {
                        Toggle("跳过已解答题目", isOn: $prefs.skip)
                        Toggle("仅 Wi-Fi", isOn: $prefs.wifi)
                        Stepper("最大并发 · \(prefs.parallel)", value: $prefs.parallel, in: 1...4)
                        Stepper("发送间隔 · \(prefs.interval) 秒", value: $prefs.interval, in: 0...10)
                        Stepper("网络重试 · \(prefs.retries) 次", value: $prefs.retries, in: 0...3)
                    }
                }
            }
        }.wallpaperSurface().appNavigationTitle(scene.rawValue)
    }
}

private struct AIAdvancedSettings: View {
    @Binding var profile: AIProfile
    @Binding var prefs: AIPreferences
    var body: some View {
        MaterialForm {
            AppSection("请求参数") {
                Stepper("超时 · \(prefs.timeout) 秒", value: $prefs.timeout, in: 20...300, step: 10)
                Stepper(prefs.limit == 0 ? "输出上限 · 服务默认" : "输出上限 · \(prefs.limit)", value: $prefs.limit, in: 0...32768, step: 512)
                Toggle("自定义采样参数", isOn: $prefs.sampling)
                if prefs.sampling {
                    Text("Temperature · \(prefs.temperature, specifier: "%.1f")")
                    Slider(value: $prefs.temperature, in: 0...2, step: 0.1)
                    Text("Top P · \(prefs.topP, specifier: "%.2f")")
                    Slider(value: $prefs.topP, in: 0.05...1, step: 0.05)
                }
                Text("仅在模型支持时开启自定义参数。指定思考强度时不发送采样参数。").font(.footnote).foregroundStyle(.secondary)
            }
            AppSection("PPT 问答 · 补充系统提示词") {
                TextField("例如，给出便于记忆的例子", text: $prefs.system, axis: .vertical).lineLimit(2...8)
            }
            AppSection("当前配置 · 每百万 tokens 人民币单价") {
                price("输入", $profile.inputPrice)
                price("输出", $profile.outputPrice)
                price("每账号月预算", $prefs.budget)
                Text("单价均大于零时估算新请求费用。预算为零时关闭提醒。").font(.footnote).foregroundStyle(.secondary)
            }
        }.wallpaperSurface().appNavigationTitle("高级设置")
    }
    private func price(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField("¥", value: value, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        }
    }
}
