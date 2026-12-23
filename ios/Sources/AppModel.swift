import SwiftUI
import CoreImage.CIFilterBuiltins
import ImageIO

struct Deck: Identifiable {
    let id = UUID()
    let title: String
    let slides: [[String]]
    var live: LiveContext? = nil
    var localPages: [URL]? = nil
    var archiveSourceID: String? = nil
    var savedSource: String?
    var startAtBeginning = false
    var transitionID: String?
    var openExercises = false

    var exercises: [SlideExercise] = []

    @MainActor func progressKey(_ api: RainAPI) -> String {
        "reading." + OfflineStorage.key(api.service.rawValue + ":" + api.userID + ":" + (savedSource ?? offlineSourceKey))
    }

    @MainActor func savedIndex(_ api: RainAPI) -> Int {
        guard live == nil, !startAtBeginning else { return 0 }
        return min(max(0, slides.count - 1), max(0, UserDefaults.standard.integer(forKey: progressKey(api)) - 1))
    }

    var offlineSourceKey: String {
        if let live { return "live:\(live.lessonID):\(live.presentationID):\(slides.count)" }
        if let archiveSourceID { return "archive:\(archiveSourceID):\(slides.count)" }
        let urls = slides.flatMap { $0 }.joined(separator: "\n")
        return "pages:" + OfflineStorage.key(urls)
    }

    func pageData(_ index: Int, api: RainAPI) async throws -> Data {
        if let localPages { return try Data(contentsOf: localPages[index]) }
        return try await api.slideImage(slides[index])
    }

    struct LiveContext {
        let lessonID: String
        let presentationID: String
        let initialPage: Int?
    }

    static func slideImages(_ rows: [JSON]) -> [[String]] {
        rows.map { row in ["cover", "coverAlt", "thumbnail"].map(row.field).filter { !$0.isEmpty } }
    }

    func index(for page: Int?) -> Int? {
        guard let page, page > 0, slides.indices.contains(page - 1) else { return nil }
        return page - 1
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var service = Service.standard
    @Published var accounts: [Account] = []
    @Published var selected: String?
    @Published private(set) var accountAvatar: UIImage?
    @Published var courses: [JSON] = []
    @Published var live: [JSON] = []
    @Published var feed: [JSON] = []
    @Published private(set) var feedUpdated: Date?
    @Published private(set) var loadingFeed = false
    @Published private(set) var feedError: String?
    @Published var qr: UIImage?
    @Published var loginStatus: String?
    @Published var error: String?
    @Published var scanPrompt: String?
    @Published var pendingLesson: RainAPI.LessonEntry?
    @Published var lesson: Lesson?
    @Published private(set) var classroomEntry = UUID()
    @Published var connection = ""
    @Published var presentation = ""
    @Published var livePage = ""
    @Published var deck: Deck?
    @Published var busy = false
    @Published var canPage = true
    let quiz = QuizModel()
    let danmu = ClassroomDanmu()
    private static let activeSelectionKey = "activeRainSelection"
    private static let activeServiceKey = "activeRainService"
    private static let activeAccountKey = "activeRainAccount"

    private var feedRequest: UUID?
    private var cursor: String?
    private var seenCursors = Set<String>()
    private var work: Task<Void, Never>?
    private var stream: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var foreground = true
    @Published private(set) var isLessonFinished = false
    private var loginBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var generation = UUID()
    private(set) var api: RainAPI?

    init() {
        do {
            accounts = try Vault.read()
            let defaults = UserDefaults.standard
            let saved = defaults.dictionary(forKey: Self.activeSelectionKey)
            let serviceName = saved?["service"] as? String ?? defaults.string(forKey: Self.activeServiceKey)
            let savedService = serviceName.flatMap(Service.init(rawValue:))
            let selectedID = saved == nil ? defaults.string(forKey: Self.activeAccountKey) : saved?["account"] as? String
            let account = Account.forLaunch(accounts, service: savedService, selectedID: selectedID)
            service = account?.service ?? savedService ?? .standard
            if let account { select(account) }
        } catch { self.error = error.localizedDescription }
    }

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        cancel()
        let current = generation
        busy = true
        work = Task {
            defer { if generation == current { busy = false } }
            do { try await operation() }
            catch {
                if generation == current && !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() {
        endLoginBackgroundTask()
        qr = nil
        loginStatus = nil
        generation = UUID()
        work?.cancel()
        work = nil
        busy = false
    }

    func switchService(_ service: Service) {
        if let account = accounts.last(where: { $0.service == service }) {
            select(account)
        } else {
            reset()
            self.service = service
            rememberSelection()
        }
    }

    private func reset() {
        danmu.reset()
        cancel()
        disconnect()
        quiz.bind()
        api = nil
        selected = nil
        accountAvatar = nil
        lesson = nil
        pendingLesson = nil
        scanPrompt = nil
        presentation = ""
        livePage = ""
        qr = nil
        deck = nil
        courses = []
        live = []
        feed = []
        feedUpdated = nil
        feedRequest = nil
        loadingFeed = false
        feedError = nil
        cursor = nil
        seenCursors = []
        canPage = true
    }

    func select(_ account: Account) {
        reset()
        service = account.service
        do {
            let api = RainAPI(service: account.service)
            api.cookies = try Vault.decodeCookies(account.cookieProperties)
            api.userID = account.userID
            self.api = api
            selected = account.id
            restoreFeed(account.id)
            rememberSelection()
            run { try await self.loadCourses() }
        } catch { self.error = error.localizedDescription }
    }

    private static func avatarURLs(from profile: JSON) -> [String] {
        let primary = profile.field("avatar").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = profile.field("avatar_96").trimmingCharacters(in: .whitespacesAndNewlines)
        return (primary == fallback ? [primary] : [primary, fallback]).filter { !$0.isEmpty }
    }

    func loadAccountAvatar() async {
        guard let api, let account = accounts.first(where: { $0.id == selected }) else { return }
        let profile = try? await api.profile(expectedUserID: account.userID)
        guard !Task.isCancelled, self.api === api, selected == account.id else { return }
        let fresh = profile.map { Self.avatarURLs(from: $0) } ?? []
        let cached = account.avatarURLs ?? []
        for address in fresh + cached.filter({ !fresh.contains($0) }) {
            guard !Task.isCancelled else { return }
            guard let data = try? await api.image(address, purpose: .avatar),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 160
                  ] as CFDictionary) else { continue }
            guard self.api === api, !Task.isCancelled else { return }
            if fresh.contains(address), fresh != cached,
               let index = accounts.firstIndex(where: { $0.id == account.id }) {
                var updated = accounts
                updated[index].avatarURLs = fresh
                if (try? Vault.write(updated)) != nil { accounts = updated }
            }
            accountAvatar = UIImage(cgImage: thumbnail)
            return
        }
    }

    private func rememberSelection() {
        let defaults = UserDefaults.standard
        var selection = ["service": service.rawValue]
        selection["account"] = selected
        defaults.set(selection, forKey: Self.activeSelectionKey)
    }

    func delete(_ account: Account) {
        do {
            let remaining = accounts.filter { $0.id != account.id }
            try Vault.write(remaining)
            accounts = remaining
            if selected == account.id {
                reset()
                rememberSelection()
            }
        } catch { self.error = error.localizedDescription }
    }

    func login() {
        run {
            defer {
                if !Task.isCancelled {
                    self.qr = nil
                    self.loginStatus = nil
                    self.endLoginBackgroundTask()
                }
            }
            while true {
                self.loginStatus = "正在获取登录二维码…"
                let api = RainAPI(service: self.service)
                let data = try await api.request("/api/v3/user/login/pre-info").0.object("data")
                let token = data.field("token")
                guard !token.isEmpty else { throw RainError.invalid("二维码 token") }
                let image = try await self.loginImage(data, api: api)
                try Task.checkCancellation()
                self.qr = image
                self.loginStatus = "请使用微信扫描并确认。"
                do {
                    _ = try await api.request("/api/v3/user/login", body: ["token": token])
                } catch RainError.business(50001, _) {
                    try Task.checkCancellation()
                    self.qr = nil
                    guard self.foreground else {
                        throw RainError.business(50001, "")
                    }
                    self.loginStatus = "旧二维码已过期，正在获取新码…"
                    try await Task.sleep(for: .seconds(1))
                    continue
                }
                try await self.finishLogin(api)
                return
            }
        }
    }

    private func loginImage(_ data: JSON, api: RainAPI) async throws -> UIImage {
        let address = data.field("qrImage").trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty {
            do {
                let bytes = try await api.image(address, purpose: .qr)
                if let image = UIImage(data: bytes) { return image }
            } catch { try Task.checkCancellation() }
        }
        let content = data.field("qrContent").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw RainError.invalid("登录二维码图片") }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let bitmap = CIContext().createCGImage(output, from: output.extent) else {
            throw RainError.invalid("登录二维码图片")
        }
        return UIImage(cgImage: bitmap)
    }

    private func finishLogin(_ api: RainAPI) async throws {
        qr = nil
        loginStatus = "扫码已授权，正在获取账号信息…"
        let profile = try await api.profile()
        try Task.checkCancellation()
        var account = Account(service: api.service, userID: api.userID, name: profile.field("name"),
                              cookieProperties: try Vault.encodeCookies(api.cookies))
        account.avatarURLs = Self.avatarURLs(from: profile)
        account.lessons = accounts.first { $0.id == account.id }?.lessons ?? [:]
        let updated = accounts.filter { $0.id != account.id } + [account]
        try Vault.write(updated)
        accounts = updated
        select(account)
    }

    func loadCourses() async throws {
        guard let api else { return }
        let courses = try await api.request("/v/course_meta/learning_list/").0.rows("data")
        let live = try await api.request("/api/v3/classroom/on-lesson").0.object("data").rows("onLessonClassrooms")
        try Task.checkCancellation()
        self.courses = courses
        self.live = live
        try saveSession()
    }

    func saveSession(lesson: Lesson? = nil) throws {
        guard let api, let index = accounts.firstIndex(where: { $0.id == selected }) else { return }
        var updated = accounts
        updated[index].cookieProperties = try Vault.encodeCookies(api.cookies)
        updated[index].lessons = updated[index].lessons.filter { Date().timeIntervalSince($0.value.created) < 24 * 3600 }
        if let lesson { updated[index].lessons[lesson.id] = lesson }
        try Vault.write(updated)
        accounts = updated
    }

    private func runEntry(_ operation: @escaping @MainActor () async throws -> Void) {
        run {
            do { try await operation() }
            catch RainError.business(let code, _) where [50001, 50070, 51203].contains(code) {
                guard !Task.isCancelled else { return }
                self.scanPrompt = code == 50070
                    ? "本次签到需要动态二维码，请扫描老师当前展示的二维码。"
                    : "二维码已过期或验证超时，请扫描最新的课堂二维码。"
            }
        }
    }

    func enter(_ input: String) {
        runEntry {
            guard let api = self.api else { return }
            let entry = try await api.lessonEntry(input)
            try Task.checkCancellation()
            let id = entry.id
            if let saved = self.accounts.first(where: { $0.id == self.selected })?.lessons[id],
               entry.canReuse(saved) {
                if self.lesson?.id == id {
                    self.classroomEntry = UUID()
                    self.connect()
                } else {
                    self.open(saved)
                }
            } else {
                self.pendingLesson = entry
            }
        }
    }

    func confirm(_ entry: RainAPI.LessonEntry) {
        pendingLesson = nil
        runEntry {
            guard let api = self.api else { return }
            let lesson = try await api.checkIn(entry.id, qr: entry.qr)
            try Task.checkCancellation()
            self.open(lesson)
            try self.saveSession(lesson: lesson)
        }
    }

    var lessonCourseNames: [String: String] {
        var names: [String: String] = [:]
        for row in feed where row.field("coursewareType") == "14" {
            if let name = row.field("courseName").nonempty { names[row.field("coursewareId")] = name }
        }
        for row in live {
            let course = courses.first { $0.field("course_id") == row.field("courseId") }
            if let name = course?.field("course_name").nonempty ?? row.field("courseName").nonempty {
                names[row.field("lessonId")] = name
            }
        }
        if let lesson, let name = quiz.courseName.nonempty { names[lesson.id] = name }
        return names
    }

    private func open(_ lesson: Lesson) {
        danmu.reset()
        disconnect()
        self.lesson = lesson
        quiz.bind(api: api, lesson: lesson)
        quiz.courseName = lessonCourseNames[lesson.id] ?? ""
        isLessonFinished = false
        presentation = ""
        livePage = ""
        connect()
        classroomEntry = UUID()
    }

    func leave() {
        danmu.reset()
        cancel()
        quiz.bind()
        guard let socket, let lesson else {
            disconnect()
            self.lesson = nil
            return
        }
        self.lesson = nil
        Task {
            if let data = try? JSONSerialization.data(withJSONObject: ["op": "leavelesson", "lessonid": lesson.id]) {
                try? await socket.send(.string(String(decoding: data, as: UTF8.self)))
            }
            if self.socket === socket { disconnect() }
        }
    }

    func phase(_ phase: ScenePhase) {
        foreground = phase != .background
        if foreground {
            endLoginBackgroundTask()
            connect()
        } else {
            danmu.stopSpeech()
            if qr != nil && loginBackgroundTask == .invalid {
                loginBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Rain QR authorization") {
                    Task { @MainActor in self.cancel() }
                }
            }
            disconnect()
        }
    }

    private func endLoginBackgroundTask() {
        guard loginBackgroundTask != .invalid else { return }
        let task = loginBackgroundTask
        loginBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    private func disconnect() {
        stream?.cancel()
        stream = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        connection = ""
    }

    func connect() {
        guard foreground, !isLessonFinished, socket == nil, let api, let lesson,
              let url = URL(string: "wss://\(api.service.host)/wsapp/") else { return }
        let ws = api.session.webSocketTask(with: api.headers(url))
        socket = ws
        connection = "正在连接"
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
        stream = Task {
            defer {
                ws.cancel(with: .goingAway, reason: nil)
                if socket === ws { socket = nil }
            }
            do {
                let hello = ["op": "hello", "userid": api.userID, "role": "student",
                             "auth": lesson.token, "lessonid": lesson.id]
                let encoded = try JSONSerialization.data(withJSONObject: hello)
                try await ws.send(.string(String(decoding: encoded, as: UTF8.self)))
                while !Task.isCancelled {
                    let message = try await ws.receive()
                    guard socket === ws, !Task.isCancelled else { return }
                    let data: Data
                    switch message {
                    case .string(let string): data = Data(string.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    guard let event = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { continue }
                    if ["401", "403"].contains(event.field("code")) {
                        invalidateCredentials(lesson.id)
                        return
                    }
                    if event.field("op") == "hello" { connection = "课堂已连接" }
                    let timeline = event["timeline"] as? [JSON]
                    let recent = timeline?.last { $0.field("type") == "slide" && !$0.field("pres").isEmpty }
                    let id = event.field("presentation")
                    let newPresentation = (id.isEmpty || event.field("op") == "hello")
                        ? (recent?.field("pres") ?? id) : id
                    if !newPresentation.isEmpty && presentation != newPresentation {
                        presentation = newPresentation
                        livePage = ""
                    }
                    if let recent, id.isEmpty || event.field("op") == "hello", !recent.field("si").isEmpty {
                        livePage = recent.field("si")
                    }
                    if !event.field("slideindex").isEmpty { livePage = event.field("slideindex") }
                    if let slide = event["slide"] as? JSON, !slide.field("si").isEmpty { livePage = slide.field("si") }
                    if event.field("op") == "newdanmu", foreground {
                        if let reply = danmu.ingest(event, ownID: api.userID) {
                            Task {
                                guard self.api === api, self.lesson?.token == lesson.token else { return }
                                await sendClassroomDanmu(reply, automatic: true)
                            }
                        }
                        let sender = event.field("userid")
                        if sender != api.userID {
                            Task { await loadDanmuSender(sender, api: api, lesson: lesson) }
                        }
                    }
                    quiz.ingest(event, presentation: presentation)
                    if quiz.finished {
                        isLessonFinished = true
                        connection = "课堂已结束"
                        return
                    }
                }
            } catch {
                if socket === ws && !Task.isCancelled {
                    if ws.closeCode == .policyViolation
                        || [401, 403].contains((ws.response as? HTTPURLResponse)?.statusCode ?? 0) {
                        invalidateCredentials(lesson.id)
                    } else {
                        connection = "连接中断：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func loadDanmuSender(_ sender: String, api: RainAPI, lesson: Lesson) async {
        guard self.api === api, self.lesson?.token == lesson.token, foreground,
              let row = live.first(where: { $0.field("lessonId") == lesson.id }) else { return }
        let directClassroom = row.field("classroomId")
        let classroom = directClassroom.isEmpty
            ? courses.first(where: { $0.field("course_id") == row.field("courseId") })?.field("classroom_id") ?? ""
            : directClassroom
        guard !classroom.isEmpty, danmu.shouldLoadName(sender) else { return }
        guard let data = try? await api.request("/v/course_meta/fetch_user_info_new", query: [
            .init(name: "query_user_id", value: sender), .init(name: "classroom_id", value: classroom)
        ], bearer: lesson.bearer).0.object("data"),
              self.api === api, self.lesson?.token == lesson.token else { return }
        danmu.saveName(data.field("name"), for: sender)
    }

    var canSendDanmu: Bool {
        danmu.enabled && foreground && !isLessonFinished && lesson != nil && connection == "课堂已连接"
    }

    @discardableResult
    func sendClassroomDanmu(_ input: String, automatic: Bool = false) async -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canSendDanmu, !danmu.sending, let api, let lesson,
              !automatic || UserDefaults.standard.bool(forKey: "danmuAutoFollow") else { return false }
        let token = lesson.token
        danmu.sending = true
        danmu.error = nil
        defer { if self.api === api && self.lesson?.token == token { danmu.sending = false } }
        do {
            let response = try await api.request("/api/v3/lesson/danmu/send", body: [
                "extra": "", "fromStart": "50", "lessonId": lesson.id, "message": text,
                "requiredCensor": false, "showStatus": true, "target": "", "userName": "", "wordCloud": true
            ], bearer: lesson.bearer).0
            guard self.api === api && self.lesson?.token == token else { return false }
            guard response.field("code") == "0" else { throw RainError.invalid("弹幕发送结果") }
            danmu.announceSent()
            return true
        } catch {
            if self.api === api && self.lesson?.token == token && !Task.isCancelled {
                danmu.error = error.localizedDescription
            }
            return false
        }
    }

    private func invalidateCredentials(_ id: String) {
        danmu.reset()
        disconnect()
        quiz.bind()
        lesson = nil
        presentation = ""
        livePage = ""
        do {
            if let index = accounts.firstIndex(where: { $0.id == selected }) {
                var updated = accounts
                updated[index].lessons.removeValue(forKey: id)
                try Vault.write(updated)
                accounts = updated
            }
            error = "课堂凭证已失效，请重新进入课堂"
        } catch { self.error = error.localizedDescription }
    }

    func refreshFeed(reset: Bool) async {
        guard let api, let account = selected, feedRequest == nil, reset || canPage else { return }
        let requestID = UUID()
        feedRequest = requestID
        loadingFeed = true
        feedError = nil
        defer {
            if feedRequest == requestID {
                feedRequest = nil
                loadingFeed = false
            }
        }

        do {
            var body: JSON = ["size": 10, "type": [], "beginTime": NSNull(), "endTime": NSNull()]
            if !reset, let cursor { body["searchAfter"] = cursor }
            let page = try await api.request("/api/v3/activities/received/", body: body).0.rows("data")
            try Task.checkCancellation()
            guard feedRequest == requestID else { return }
            if reset {
                let firstKeys = Set(page.map(feedKey))
                let overlap = feed.lastIndex { firstKeys.contains(feedKey($0)) }
                let previous = overlap.map { Array(feed.dropFirst($0 + 1)) } ?? feed
                var keys = Set<String>()
                feed = (page + previous).filter { keys.insert(feedKey($0)).inserted }
                if overlap == nil || previous.isEmpty {
                    cursor = page.last?.field("sort")
                    canPage = cursor.map { !$0.isEmpty } ?? false
                }
                seenCursors = Set(cursor.map { [$0] } ?? [])
            } else {
                var keys = Set(feed.map(feedKey))
                feed += page.filter { keys.insert(feedKey($0)).inserted }
                cursor = page.last?.field("sort")
                canPage = cursor.map { !$0.isEmpty && seenCursors.insert($0).inserted } ?? false
            }
            feedUpdated = Date()
            try OfflineStorage.write(["feed": feed, "cursor": cursor as Any? ?? NSNull(),
                                      "canPage": canPage, "updated": feedUpdated?.timeIntervalSince1970 ?? 0],
                                     name: "feed.json", account: account)
            try saveSession()
        } catch {
            if feedRequest == requestID && !Task.isCancelled { feedError = error.localizedDescription }
        }
    }

    private func restoreFeed(_ account: String) {
        guard let saved = OfflineStorage.read("feed.json", account: account) else { return }
        feed = saved["feed"] as? [JSON] ?? []
        cursor = saved["cursor"] as? String
        canPage = saved["canPage"] as? Bool ?? true
        seenCursors = Set(cursor.map { [$0] } ?? [])
        feedUpdated = (saved["updated"] as? Double).map(Date.init(timeIntervalSince1970:))
    }

    private func feedKey(_ item: JSON) -> String {
        if item.field("coursewareType") == "14" { return "lesson:" + item.field("coursewareId") }
        return [item.field("id"), item.field("sort")].joined(separator: ":")
    }

    func showLiveDeck(_ deck: Deck) {
        guard let context = deck.live, context.lessonID == lesson?.id, context.presentationID == presentation else { return }
        self.deck = deck
    }

    func openClassroomPPT(id: String, title: String, lessonID: String) {
        guard !id.isEmpty else { return }
        guard let lesson, lesson.id == lessonID, !isLessonFinished else {
            openDeck(id: id, title: title, historical: lessonID)
            return
        }
        run {
            guard let api = self.api else { return }
            let page = self.presentation == id ? Int(self.livePage) : nil
            let deck = try await api.liveDeck(presentation: id, lesson: lesson, page: page)
            try Task.checkCancellation()
            guard self.lesson?.id == lessonID else { return }
            self.deck = deck
        }
    }

    func openDeck(id: String, title: String, historical: String) {
        run {
            guard let api = self.api, !id.isEmpty else { throw RainError.invalid("课件 ID") }
            let (data, rows) = try await api.historicalSlides(lessonID: historical, presentationID: id)
            let slides = Deck.slideImages(rows)
            guard !slides.isEmpty, slides.allSatisfy({ !$0.isEmpty }) else { throw RainError.invalid("暂无可查看的课件页面") }
            try Task.checkCancellation()
            let name = data.field("title")
            self.deck = Deck(title: name.isEmpty ? title : name, slides: slides,
                             archiveSourceID: "\(historical):\(id)")
        }
    }
}
