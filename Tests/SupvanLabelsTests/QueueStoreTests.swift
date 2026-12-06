import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class QueueStoreTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("queue-store-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testPackedBitmapRoundTrips() {
        for (w, h) in [(1, 1), (3, 5), (240, 96), (7, 9)] {
            let b = Bitmap(width: w, height: h) { x, y in (x * 7 + y * 3) % 5 == 0 }
            XCTAssertEqual(PackedBitmap(b).bitmap, b, "\(w)x\(h)")
        }
        XCTAssertNil(PackedBitmap(width: 8, height: 8, bits: "AA==").bitmap)   // wrong length
    }

    func testPackedBitmapRejectsOverflowAndOversizedPayloadBeforeInflating() {
        XCTAssertNil(PackedBitmap(width: Int.max, height: 2, bits: "AA==").bitmap)
        XCTAssertNil(PackedBitmap(width: 2, height: Int.max, bits: "AA==").bitmap)
        let oversized = Data(repeating: 0, count: 4 * 1024 * 1024).base64EncodedString()
        XCTAssertNil(PackedBitmap(width: 32 * 1024 * 1024, height: 1, bits: oversized).bitmap)
        XCTAssertNil(PackedBitmap(width: 1, height: 1, bits: String(repeating: "AAAA", count: 1024)).bitmap)
    }

    func testQueueSurvivesARestart() throws {
        let s = QueueStore(directory: dir)
        XCTAssertEqual(s.loadQueue(), [])
        let q = [SavedLabel(path: "/tmp/a.png", name: "a.png", edits: ImageEdits(crop: true, scale: 2), copies: 3),
                 SavedLabel(path: "/designer/x", name: "x", dots: TestPattern.borderAndGrid(lengthMM: 20), lengthMM: 20, skip: true)]
        try s.saveQueue(q)
        let back = QueueStore(directory: dir).loadQueue()
        XCTAssertEqual(back, q)
        XCTAssertEqual(back[1].dots?.bitmap, TestPattern.borderAndGrid(lengthMM: 20))
    }

    func testTemplateTapeSurvivesQueueAndHistoryAndOldRowsStillDecode() throws {
        let store = QueueStore(directory: dir)
        let label = SavedLabel(path: "/designer/die-cut", name: "Die-cut", lengthMM: 40, requiredTape: .dieCut)
        try store.saveQueue([label])
        XCTAssertEqual(store.loadQueue().first?.requiredTape, .dieCut)
        try store.record(PrintBatch(labels: [label]))
        XCTAssertEqual(store.loadHistory().first?.labels.first?.requiredTape, .dieCut)

        let oldLabel = Data(#"{"path":"/old.png","name":"Old","edits":{"crop":false,"dilate":false,"invert":false,"scale":1},"skip":false,"done":false}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SavedLabel.self, from: oldLabel).requiredTape)
    }

    func testRecordingCompletedCopiesUpdatesTheSameHistoryBatch() throws {
        let store = QueueStore(directory: dir)
        var batch = PrintBatch(date: Date(timeIntervalSince1970: 100),
                               labels: [SavedLabel(path: "/label", name: "label", copies: 1, done: true)])
        try store.record(batch)
        batch.labels[0].copies = 2
        try store.record(batch)
        XCTAssertEqual(store.loadHistory(), [batch])
        XCTAssertEqual(store.loadHistory().first?.count, 2)
    }

    func testConcurrentHistoryWritersKeepBothSourcesAndPreserveDamagedFiles() async throws {
        let store = QueueStore(directory: dir)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<18 {
                group.addTask {
                    try store.record(PrintBatch(labels: [SavedLabel(path: "/label", name: "Label \(index)")]))
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(Set(try store.readHistory().map(\.id)).count, 18)
        let file = dir.appendingPathComponent("history.json")
        let broken = Data("incomplete".utf8)
        try broken.write(to: file)
        XCTAssertThrowsError(try store.record(PrintBatch(labels: [])))
        XCTAssertEqual(try Data(contentsOf: file), broken)
    }

    func testHistoryNewestFirstAndCapped() throws {
        let s = QueueStore(directory: dir)
        for i in 0..<(QueueStore.historyLimit + 5) {
            try s.record(PrintBatch(date: Date(timeIntervalSince1970: Double(i) * 60), labels: [SavedLabel(path: "/p\(i)", name: "p\(i)", copies: 2)]))
        }
        let h = s.loadHistory()
        XCTAssertEqual(h.count, QueueStore.historyLimit)
        XCTAssertEqual(h.first?.labels.first?.name, "p\(QueueStore.historyLimit + 4)")
        XCTAssertEqual(h.first?.count, 2)
        try s.clearHistory()
        XCTAssertEqual(s.loadHistory(), [])
    }

    func testCorruptFileIsEmptyNotACrash() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{nope".utf8).write(to: dir.appendingPathComponent("queue.json"))
        XCTAssertEqual(QueueStore(directory: dir).loadQueue(), [])
    }
}
