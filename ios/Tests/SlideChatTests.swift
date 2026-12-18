import XCTest
@testable import RainAssistant

final class SlideChatTests: XCTestCase {
    func testImageAndQuestionShareOneUserMessage() throws {
        var chat = SlideThread(title: "课件", page: 4)
        for i in 0..<8 { chat.turns.append(.init(question: "Q\(i)", reply: "A\(i)")) }
        chat.turns.append(.init(question: "解释公式"))
        let data = Data([1, 2, 3])
        let body = try chat.payload(model: "vision", jpeg: data)
        let messages = try XCTUnwrap(body["messages"] as? [JSON])
        XCTAssertEqual(messages.count, 14)
        XCTAssertEqual(messages[1].field("content"), "Q2")
        let parts = try XCTUnwrap(messages.last?["content"] as? [JSON])
        XCTAssertEqual(parts.first?.field("text"), "解释公式")
        let image = try XCTUnwrap(parts.last?["image_url"] as? JSON)
        XCTAssertEqual(image.field("url"), "data:image/jpeg;base64,AQID")
        XCTAssertThrowsError(try chat.payload(model: "vision", jpeg: Data()))
    }

    func testLocalConversationIsolation() throws {
        let first = UUID().uuidString
        let second = UUID().uuidString
        let folder = try OfflineStorage.directory(first)
        let other = try OfflineStorage.directory(second)
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: other)
        }
        var chat = SlideThread(title: "课件", page: 2)
        chat.turns.append(.init(question: "问题"))
        try chat.save(first)
        XCTAssertTrue(try SlideThread.list(second).isEmpty)
        XCTAssertEqual(try SlideThread.list(first).first?.pending, true)
        chat.turns[0].reply = "回答"
        try chat.save(first)
        let saved = try SlideThread.list(first)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.turns.first?.reply, "回答")
    }
}
