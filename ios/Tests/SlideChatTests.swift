import XCTest
@testable import RainAssistant

final class SlideChatTests: XCTestCase {
    func testEffortSliderSnapsAndClamps() {
        for level in ChatEffort.allCases {
            XCTAssertEqual(ChatEffort.step(at: level.fraction), level)
        }
        XCTAssertEqual(ChatEffort.step(at: -1), .automatic)
        XCTAssertEqual(ChatEffort.step(at: 0.124), .automatic)
        XCTAssertEqual(ChatEffort.step(at: 0.125), .instant)
        XCTAssertEqual(ChatEffort.step(at: 0.51), .low)
        XCTAssertEqual(ChatEffort.step(at: 1.2), .max)
    }

    func testAttachmentsAndThinking() throws {
        var chat = SlideThread(title: "课件", page: 1)
        chat.turns.append(.init(question: "总结", includePage: false, effort: .max))
        let image = Data([1])
        let nine = Array(repeating: ChatFile(name: "页", bytes: image), count: 9)
        let body = try chat.payload(model: "deepseek", jpeg: image, extras: nine)
        XCTAssertEqual(body.field("reasoning_effort"), "max")
        XCTAssertEqual((body["thinking"] as? JSON)?.field("type"), "enabled")
        let messages = try XCTUnwrap(body["messages"] as? [JSON])
        XCTAssertEqual((messages.last?["content"] as? [JSON])?.count, 10)
        chat.turns[0].includePage = true
        XCTAssertThrowsError(try chat.payload(model: "deepseek", jpeg: image, extras: nine))
        chat.turns[0].effort = .instant
        let fast = try chat.payload(model: "deepseek", jpeg: image)
        XCTAssertEqual((fast["thinking"] as? JSON)?.field("type"), "disabled")
        XCTAssertNil(fast["reasoning_effort"])
    }

    @MainActor func testTableLineBreaks() {
        let blocks = ChatMarkdown.parse("| A | B |\n| --- | --- |\n| a\\|b | 一<br/>二 |")
        guard case .table(let rows)? = blocks.first else { return XCTFail("Missing table") }
        XCTAssertEqual(rows.last, ["a|b", "一\n二"])
    }

    func testStreamSeparatesThinkingAndText() throws {
        var stream = SlideStream()
        try stream.consume(#"{"choices":[{"delta":{"reasoning_content":"分析"}}]}"#)
        XCTAssertEqual(stream.snapshot.reasoning, "分析")
        XCTAssertTrue(stream.snapshot.text.isEmpty)
        try stream.consume(#"{"choices":[{"delta":{"content":"前"}}]}"#)
        XCTAssertEqual(stream.snapshot.text, "前")
        try stream.consume(#"{"choices":[{"delta":{"content":"后"},"finish_reason":"stop"}]}"#)
        try stream.consume(#"{"choices":[],"usage":{"prompt_tokens":85,"completion_tokens":14}}"#)
        try stream.consume("[DONE]")
        XCTAssertEqual(stream.snapshot.text, "前后")
        XCTAssertTrue(stream.done && stream.finished)
        XCTAssertEqual(stream.snapshot.output, 14)
    }

    func testSplitThinkTags() throws {
        var stream = SlideStream()
        for value in ["<thi", "nk>测试</th", "ink>"] {
            try stream.consume(#"{"choices":[{"delta":{"content":"\#(value)"}}]}"#)
            XCTAssertTrue(stream.snapshot.text.isEmpty)
        }
        XCTAssertEqual(stream.snapshot.reasoning, "测试")
        try stream.consume(#"{"choices":[{"delta":{"content":"回答"}}]}"#)
        XCTAssertEqual(stream.snapshot.text, "回答")
        XCTAssertThrowsError(try stream.consume(#"{"error":{"message":"failed"}}"#))
    }

    func testCompactTokenUnits() {
        XCTAssertEqual(TokenDisplay.compact(0), "0")
        XCTAssertEqual(TokenDisplay.compact(999), "999")
        XCTAssertEqual(TokenDisplay.compact(1000), "1K")
        XCTAssertEqual(TokenDisplay.compact(1200), "1.2K")
        XCTAssertEqual(TokenDisplay.compact(999_999), "1M")
        XCTAssertEqual(TokenDisplay.compact(1_000_000), "1M")
        XCTAssertEqual(TokenDisplay.compact(2_350_000), "2.35M")
    }

    func testMetadataAndReasoning() throws {
        let raw = #"{"choices":[{"message":{"content":"**要点**","reasoning_content":"说明"}}],"usage":{"prompt_tokens":302,"completion_tokens":41}}"#
        let result = try QuizAI.decodeCompletion(Data(raw.utf8))
        XCTAssertEqual(result.reasoning, "说明")
        XCTAssertEqual(result.text, "**要点**")
        XCTAssertEqual(result.input, 302)
        XCTAssertEqual(result.output, 41)
        let tagged = #"{"choices":[{"message":{"content":"<think>说明</think>回答"}}]}"#
        let other = try QuizAI.decodeCompletion(Data(tagged.utf8))
        XCTAssertEqual(other.text, "回答")
        XCTAssertEqual(other.reasoning, "说明")
        XCTAssertNil(other.input)
    }

    @MainActor func testChatMarkdown() {
        XCTAssertEqual(String(ChatMarkdown.inline("**结论： **").characters), "结论：")
        let blocks = ChatMarkdown.parse("# 标题\n1. 条目\n> 引用\n~~~\nprint(1)\n~~~\n| A | B |\n| --- | --- |\n| 一 | 二 |")
        XCTAssertEqual(blocks.count, 5)
    }

    func testOldChatTurn() throws {
        let raw = #"{"id":"A61B64AD-8557-4385-8743-6AE26D723CCE","question":"Q","reply":"A"}"#
        let turn = try JSONDecoder().decode(SlideThread.Turn.self, from: Data(raw.utf8))
        XCTAssertEqual(turn.reply, "A")
        XCTAssertNil(turn.sentAt)
        XCTAssertNil(turn.outputTokens)
    }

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
