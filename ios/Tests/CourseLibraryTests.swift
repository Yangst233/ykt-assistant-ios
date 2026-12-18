import XCTest
@testable import RainAssistant

final class CourseLibraryTests: XCTestCase {
    func testSeparateClassroomsAndExcludeHomework() {
        let courses: [JSON] = [
            ["course_id": 7, "classroom_id": 11, "course_name": "数学", "teacher": ["name": "王老师"]],
            ["course_id": 7, "classroom_id": 12, "course_name": "数学"]
        ]
        let events: [JSON] = [
            ["courseId": "7", "classroomId": "11", "coursewareType": 14, "coursewareId": 51],
            ["courseId": "7", "classroomId": "12", "coursewareType": 5, "coursewareId": 52],
            ["courseId": "7", "coursewareType": 14, "coursewareId": 53]
        ]
        let items = CourseItem.catalog(courses, live: [["courseId": "7", "lessonId": 54]], feed: events)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.teacher, "王老师")
        XCTAssertEqual(items.first?.lessonIDs, Set(["51"]))
        XCTAssertEqual(items.last?.lessonIDs, Set<String>())
        XCTAssertNotEqual(items.first?.id, items.last?.id)
    }

    func testLiveCourseAndExactResourceIdentity() throws {
        let items = CourseItem.catalog([["course_id": 7]], live: [["courseId": "7", "lessonId": "51"]], feed: [])
        let lessons = try XCTUnwrap(items.first).lessonIDs
        for key in ["live:51:81:23", "archive:51:81:23", "history:51:81:23"] {
            XCTAssertTrue(CourseItem.belongs(key, to: lessons))
        }
        XCTAssertFalse(CourseItem.belongs("live:510:81:23", to: lessons))
        XCTAssertFalse(CourseItem.belongs("pages:51", to: lessons))
        XCTAssertFalse(CourseItem.belongs(nil, to: lessons))
    }
}
