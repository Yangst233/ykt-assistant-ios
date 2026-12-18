import XCTest
@testable import RainAssistant

final class AISettingsTests: XCTestCase {
    func testLegacyMigrationAndRoutes() throws {
        let old = AIConfiguration(address: "https://example.org/v1", model: "chat", key: "test")
        var store = try AIProfiles.decode(JSONEncoder().encode(old))
        XCTAssertEqual(store.active.connection.key, "test")
        let other = AIProfile(connection: AIConfiguration(address: old.address, model: "quiz"))
        store.profiles.append(other)
        store.routes[AIScene.quiz.rawValue] = other.id
        store = try AIProfiles.decode(JSONEncoder().encode(store))
        XCTAssertEqual(store.resolve(.quiz).connection.model, "quiz")
        XCTAssertEqual(store.resolve(.batch).connection.model, "chat")
        store.selected = 1
        store.removeActive()
        XCTAssertEqual(store.resolve(.quiz).connection.model, "chat")
    }

    func testContextAndSampling() throws {
        var prefs = AIPreferences()
        prefs.rounds = 0
        prefs.limit = 1024
        prefs.sampling = true
        var thread = SlideThread(title: "test", page: 1)
        thread.turns = [.init(question: "previous", reply: "ok"), .init(question: "new", includePage: false)]
        let body = try thread.payload(model: "test", jpeg: Data([1]), preferences: prefs)
        XCTAssertEqual((body["messages"] as? [JSON])?.count, 2)
        XCTAssertEqual(body["max_tokens"] as? Int, 1024)
        XCTAssertNotNil(body["temperature"])
        XCTAssertNil(prefs.tune(["reasoning_effort": "high"])["temperature"])
    }
}
