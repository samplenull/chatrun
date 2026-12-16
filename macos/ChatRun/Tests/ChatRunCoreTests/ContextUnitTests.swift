import Foundation
import XCTest
@testable import ChatRunCore

// These checks need private temporary files, not a Git repository.
final class ContextUnitTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    func testSyntaxCheckDoesNotExecuteAndAcceptsHeredoc() throws {
        let sentinel = root.appendingPathComponent("must-not-exist")
        try Context.validateScript("touch '" + sentinel.path + "'")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel.path))
        try Context.validateScript("cat <<'EOF'\nhello\nEOF")
        XCTAssertThrowsError(try Context.validateScript("if true; then"))
        XCTAssertThrowsError(try Context.validateScript(""))
        XCTAssertThrowsError(try Context.validateScript(String(repeating: "x", count: 60 * 1024 + 1)))
    }

    func testStoreAndAdvisoryFormats() throws {
        let project = Project(name: "Demo", root: root.path, common: nil)
        let store = ProjectStore(directory: root.appendingPathComponent("data"))
        XCTAssertEqual(try store.load(), [:])
        try store.save(["demo": project])
        XCTAssertEqual(try store.load(), ["demo": project])
        XCTAssertNotNil(Context.formatWarning("{\"ok\": true}"))
        XCTAssertNotNil(Context.formatWarning("https://example.invalid"))
        XCTAssertNotNil(Context.formatWarning("<html>test</html>"))
        XCTAssertNotNil(Context.formatWarning("~~~sh\npwd\n~~~"))
        XCTAssertNil(Context.formatWarning("echo hello"))
    }
}
