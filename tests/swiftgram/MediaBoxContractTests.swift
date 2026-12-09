import Foundation
import XCTest
import Postbox
import SwiftSignalKit

// 固定公开实现的行为实验。通过只表示下面的观察可重现，不代表生产清理契约成立。
final class MediaBoxContractTests: XCTestCase {
    private var root: URL!
    private var mediaBox: MediaBox!
    private let bytes = Data((0..<131_072).map { UInt8($0 % 251) })
    private let sentinel = Data("CacheKeeper outside media root".utf8)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CacheKeeper-MediaBox-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try sentinel.write(to: root.appendingPathComponent("sentinel"))
        mediaBox = MediaBox(basePath: root.appendingPathComponent("media").path, isMainProcess: false)
        storageBarrier(mediaBox.storageBox)
        storageBarrier(mediaBox.cacheStorageBox)
    }

    override func tearDownWithError() throws {
        if let mediaBox {
            barrier(mediaBox)
            storageBarrier(mediaBox.storageBox)
            storageBarrier(mediaBox.cacheStorageBox)
        }
        mediaBox = nil
        if let root {
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("sentinel")), sentinel)
            try FileManager.default.removeItem(at: root)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        }
        root = nil
    }

    private func barrier(_ box: MediaBox) {
        let settled = expectation(description: "真实 MediaBox dataQueue 屏障")
        box.dataQueue.async { settled.fulfill() }
        wait(for: [settled], timeout: 8)
    }

    private func storageBarrier(_ storage: StorageBox) {
        // StorageBox initializes on its own shared queue, independently of dataQueue.
        let settled = expectation(description: "真实 StorageBox 初始化与操作完成屏障")
        let disposable = storage.get(ids: []).start(completed: { settled.fulfill() })
        wait(for: [settled], timeout: 8)
        disposable.dispose()
    }

    private func completePath(_ id: MediaResourceId) -> URL {
        URL(fileURLWithPath: mediaBox.storePathsForId(id).complete)
    }

    private func store(_ id: MediaResourceId, data: Data? = nil) throws {
        let expected = data ?? bytes
        mediaBox.storeResourceData(id, data: expected, synchronous: true)
        XCTAssertEqual(try Data(contentsOf: completePath(id)), expected, "真实写入必须有独立读回")
    }

    private func clear(_ ids: [MediaResourceId]) -> [Float] {
        let finished = expectation(description: "真实清理 Signal 完成")
        var progress: [Float] = []
        let disposable = mediaBox.removeCachedResources(ids, force: false, notify: false).start(next: {
            progress.append($0)
        }, completed: { finished.fulfill() })
        wait(for: [finished], timeout: 8)
        disposable.dispose()
        return progress
    }

    private func indexed(_ ids: [MediaResourceId]) -> [StorageBox.Entry] {
        let finished = expectation(description: "真实 StorageBox 查询完成")
        var result: [StorageBox.Entry] = []
        let disposable = mediaBox.storageBox.get(ids: ids.map { Data($0.stringRepresentation.utf8) }).start(next: {
            result = $0
        }, completed: { finished.fulfill() })
        wait(for: [finished], timeout: 8)
        disposable.dispose()
        return result
    }

    func testKeepResourceProtectsBytesUntilDisposedAndWritesResume() throws {
        let kept = MediaResourceId("cachekeeper-kept")
        let removable = MediaResourceId("cachekeeper-removable")
        try store(kept)
        try store(removable)
        let retention = mediaBox.keepResource(id: kept).start()
        barrier(mediaBox)
        XCTAssertEqual(clear([kept, removable]).last, 1.0)
        XCTAssertEqual(try Data(contentsOf: completePath(kept)), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: completePath(removable).path))
        retention.dispose()
        barrier(mediaBox)
        XCTAssertEqual(clear([kept]).last, 1.0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: completePath(kept).path))
        let replacement = Data(repeating: 0x63, count: 65_537)
        try store(removable, data: replacement)
        print("CK_MEDIA_OBSERVATION keepResource=preserved release=removed newWrite=readBack")
    }

    func testLowLevelRemovalLeavesStorageIndexAndReference() throws {
        let id = MediaResourceId("cachekeeper-indexed")
        try store(id)
        let key = Data(id.stringRepresentation.utf8)
        mediaBox.storageBox.add(reference: StorageBox.Reference(peerId: 1, messageNamespace: 0, messageId: 1), to: key, contentType: 0)
        mediaBox.storageBox.update(id: key, size: Int64(bytes.count))
        let before = indexed([id])
        XCTAssertEqual(before.count, 1)
        XCTAssertEqual(before.first?.id, key)
        XCTAssertEqual(before.first?.references.count, 1)
        XCTAssertEqual(clear([id]).last, 1.0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: completePath(id).path))
        let after = indexed([id])
        XCTAssertEqual(after.count, 1, "固定低层 API 不维护 StorageBox；不是生产索引一致性通过")
        XCTAssertEqual(after.first?.id, key)
        XCTAssertEqual(after.first?.references.first?.messageId, 1)
        print("CK_MEDIA_LIMITATION lowLevelIndexTransaction=absent referenceAloneDoesNotRetainFile=true")
    }

    func testDisposingSubscriptionDoesNotCancelQueuedDeletion() throws {
        let id = MediaResourceId("cachekeeper-disposed")
        try store(id)
        let queueBlocked = expectation(description: "真实队列停在自有屏障")
        let releaseQueue = DispatchSemaphore(value: 0)
        mediaBox.dataQueue.async {
            queueBlocked.fulfill()
            XCTAssertEqual(releaseQueue.wait(timeout: .now() + 8), .success)
        }
        wait(for: [queueBlocked], timeout: 8)
        let disposable = mediaBox.removeCachedResources([id], force: false, notify: false).start()
        disposable.dispose()
        XCTAssertEqual(try Data(contentsOf: completePath(id)), bytes, "释放屏障前操作确实尚未执行")
        releaseQueue.signal()
        barrier(mediaBox)
        XCTAssertFalse(FileManager.default.fileExists(atPath: completePath(id).path), "固定实现的取消不撤销已排队删除")
        print("CK_MEDIA_LIMITATION subscriptionDisposeCancelsQueuedDeletion=false")
    }

    func testCompletionDoesNotProveUnlinkSucceeded() throws {
        let id = MediaResourceId("cachekeeper-unlink-error")
        let path = completePath(id)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let child = path.appendingPathComponent("synthetic-content")
        try bytes.write(to: child)
        XCTAssertEqual(clear([id]).last, 1.0)
        XCTAssertEqual(try Data(contentsOf: child), bytes, "unlink 目录失败后仍收到完成，必须独立核后态")
        print("CK_MEDIA_LIMITATION completedSignalProvesDeletion=false failedUnlinkRetainsBytes=true")
    }
}
