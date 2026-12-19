import Foundation
import Testing

@testable import ScreencapCore

@Test func databaseOpensWithSchema() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let db = try AppDatabase(path: dir.appendingPathComponent("t.sqlite").path)
  let tables = try db.reader.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name") }
  #expect(tables.contains("capture"))
  #expect(tables.contains("thread"))
}

@Test func chineseAndMixedFullTextSearchWorks() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let db = try AppDatabase(path: dir.appendingPathComponent("cjk.sqlite").path)

  let capture = Capture(
    id: "cjk-1", at: 100, trigger: .timer, displayID: 1, isFocusedDisplay: true,
    context: ForegroundContext(appName: "Safari", windowTitle: "京都旅行攻略 - 行程规划"),
    framePath: nil, thumbPath: nil, pixelWidth: 1280, pixelHeight: 800, dHash: 0, duplicateOf: nil, ocrState: .pending)
  try db.insert(capture)
  try db.saveOCR(
    captureID: capture.id,
    lines: [OCRLine(text: "Swift 2026 中文全文检索支持语音播报与灯笼夜景", x: 0, y: 0, width: 1, height: 0.1)],
    milliseconds: 12)

  #expect(try db.search("全文检索").map(\.captureID) == ["cjk-1"])
  #expect(try db.search("灯笼").map(\.captureID) == ["cjk-1"])
  #expect(try db.search("夜").map(\.captureID) == ["cjk-1"])
  #expect(try db.search("行程规划").map(\.captureID) == ["cjk-1"])
  #expect(try db.search("Swift 全文检索").map(\.captureID) == ["cjk-1"])
  #expect(try db.search("检索全文").isEmpty)
  #expect(SearchText.cleanSnippet("中 文 «全 文» 检 索") == "中文«全文»检索")
}
