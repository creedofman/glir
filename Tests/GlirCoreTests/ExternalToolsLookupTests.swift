import XCTest
@testable import GlirCore

final class ExternalToolsLookupTests: XCTestCase {
    private func makeTool(_ dir: URL, _ name: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent(name)
        try "#!/bin/sh\n".write(to: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
    }

    func testBundleResourcesComeBeforeSystemDirs() {
        let saved = ExternalTools.extraDirs; defer { ExternalTools.extraDirs = saved }
        ExternalTools.extraDirs = []
        let order = ExternalTools.searchOrder(bundleDir: "/App/Contents/Resources")
        XCTAssertEqual(order.first, "/App/Contents/Resources")
        XCTAssertEqual(Array(order.dropFirst()), ExternalTools.searchDirs)
    }

    func testExtraDirsWinOverBundle() {
        let saved = ExternalTools.extraDirs; defer { ExternalTools.extraDirs = saved }
        ExternalTools.extraDirs = ["/x"]
        XCTAssertEqual(ExternalTools.searchOrder(bundleDir: "/b").prefix(2).map { $0 }, ["/x", "/b"])
    }

    func testFindPrefersBundledCopy() throws {
        let saved = ExternalTools.extraDirs; defer { ExternalTools.extraDirs = saved }
        ExternalTools.extraDirs = []
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-tools-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try makeTool(tmp, "glir-fake-tool")
        XCTAssertEqual(ExternalTools.find("glir-fake-tool", bundleDir: tmp.path)?.path, tmp.appendingPathComponent("glir-fake-tool").path)
        XCTAssertNil(ExternalTools.find("glir-fake-tool", bundleDir: "/nonexistent"))
    }
}
