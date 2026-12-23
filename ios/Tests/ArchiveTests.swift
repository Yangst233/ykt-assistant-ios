import XCTest
@testable import RainAssistant

final class ArchiveTests: XCTestCase {
    func testDownloadConcurrency() throws {
        let name = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        XCTAssertEqual(PageDownloads.capacity(prefs, wifi: true), 5)
        XCTAssertEqual(PageDownloads.capacity(prefs, wifi: false), 1)
        prefs.set(8, forKey: "ppt.workers")
        prefs.set(false, forKey: "ppt.wifiFast")
        XCTAssertEqual(PageDownloads.capacity(prefs, wifi: false), 8)
        prefs.set(false, forKey: "ppt.parallel")
        XCTAssertEqual(PageDownloads.capacity(prefs, wifi: true), 1)
    }

    @MainActor func testResumeStagedPages() async throws {
        let task = PageDownloads()
        try FileManager.default.createDirectory(at: task.folder, withIntermediateDirectories: true)
        let deck = Deck(title: "Test", slides: [[], [], []])
        for i in deck.slides.indices.reversed() { try Data([UInt8(i)]).write(to: task.file(i)) }
        var counts = [Int]()
        let size = try await task.download(deck, api: RainAPI(service: .standard)) { counts.append($0.count) }
        XCTAssertEqual(size, 3)
        XCTAssertEqual(counts, [1,2,3])
        for i in deck.slides.indices { XCTAssertEqual(try Data(contentsOf: task.file(i)), Data([UInt8(i)])) }
    }

    @MainActor func testScanArchiveIdentity() throws {
        let live = Deck.LiveContext(lessonID: "L", presentationID: "P", initialPage: nil)
        let deck = Deck(title: "课件", slides: [["cover"]])
        let spec: JSON = ["problemId":"Q", "problemType":1, "body":"题目", "options":[["key":"A","value":"选项"]]]
        let item = try XCTUnwrap(SlideExercise.scan([["problem":spec]]).first)
        let archived = item.archived(deck: deck, live: live, course: "课程")
        XCTAssertEqual(archived.id, "live:L:P:Q")
        XCTAssertEqual(archived.question.keys, ["A"])
        XCTAssertEqual(archived.question.imageURLs, ["cover"])
        XCTAssertEqual(archived.title, "课程 · 课件 · 第 1 页")
        let account = UUID().uuidString
        let folder = try OfflineStorage.directory(account)
        defer { try? FileManager.default.removeItem(at: folder) }
        let q = archived.question
        let suggestion = QuizSuggestion(questionID: q.id, round: q.round, signature: q.signature,
                                        status: "answered", reason: "解析", confidence: 0.9,
                                        draft: QuizDraft(options: ["A"]))
        let entry = StoredAIAnswer.record(archived, suggestion, "test")
        try entry.save(account: account)
        try entry.save(account: account)
        let records = StoredAIAnswer.read(account: account)
        XCTAssertEqual(records.count, 1)
        let saved = try XCTUnwrap(records.first)
        XCTAssertTrue(CourseItem.belongs(saved.id, to: ["L"]))
        XCTAssertEqual(saved.answer, "A  选项")
        XCTAssertEqual(saved.reason, "解析")
    }

    @MainActor func testReadingPosition() {
        let api = RainAPI(service: .standard)
        let source = UUID().uuidString
        var deck = Deck(title: "Slides", slides: [["a"], ["b"], ["c"]], archiveSourceID: source)
        let key = deck.progressKey(api)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertEqual(deck.savedIndex(api), 0)
        UserDefaults.standard.set(2, forKey: key)
        XCTAssertEqual(deck.savedIndex(api), 1)
        let offline = Deck(title: "Copy", slides: deck.slides, savedSource: deck.offlineSourceKey)
        XCTAssertEqual(offline.savedIndex(api), 1)
        UserDefaults.standard.set(99, forKey: key)
        XCTAssertEqual(deck.savedIndex(api), 2)
        deck.startAtBeginning = true
        XCTAssertEqual(deck.savedIndex(api), 0)
        deck.archiveSourceID = source + "-other"
        XCTAssertNotEqual(deck.progressKey(api), key)
    }

    func testOldAnswerDecodesWithoutMetadata() throws {
        let data = Data(#"{"id":"1","title":"课件","question":"题目","answer":"A","reason":"","answered":true,"date":0}"#.utf8)
        let record = try JSONDecoder().decode(StoredAIAnswer.self, from: data)
        XCTAssertEqual(record.answer, "A")
        XCTAssertNil(record.options)
    }

    func testAnswerSummaryUsesQuestionOrderAndText() {
        let question = ClassroomQuestion(id: "q", presentation: "p", eventTime: 1,
            specification: ["problemType": 2, "options": [
                ["key": "B", "value": "乙"], ["key": "A", "value": "甲"]
            ]])
        XCTAssertEqual(question.summary(QuizDraft(options: ["A", "B"])), "B  乙\nA  甲")
    }

    func testPictureOnlySubmissionContainsOriginalAndThumbnailURL() throws {
        let url = "https://qn-scd1.yuketang.cn/sample.jpg"
        var question = ClassroomQuestion(id: "q", presentation: "p", eventTime: 100,
                                         specification: ["problemType": 5])
        question.draft.pictures = [url]
        let request = try question.submission(finished: false, wall: 200, now: ContinuousClock().now)
        let result = try XCTUnwrap(request.body["result"] as? JSON)
        let pictures = try XCTUnwrap(result["pics"] as? [[String: String]])
        XCTAssertEqual(pictures, [["pic": url, "thumb": url + "?imageView2/2/w/568"]])
        XCTAssertEqual(result["content"] as? String, "")
    }

    func testOfflineStorageKeepsAccountsSeparate() throws {
        let first = UUID().uuidString
        let second = UUID().uuidString
        let firstDirectory = try OfflineStorage.directory(first)
        let secondDirectory = try OfflineStorage.directory(second)
        defer {
            try? FileManager.default.removeItem(at: firstDirectory)
            try? FileManager.default.removeItem(at: secondDirectory)
        }
        try OfflineStorage.write(["cursor": "next"], name: "feed.json", account: first)
        XCTAssertEqual(OfflineStorage.read("feed.json", account: first)?["cursor"] as? String, "next")
        XCTAssertNil(OfflineStorage.read("feed.json", account: second))
    }
}
