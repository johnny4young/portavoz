import Foundation
import GRDB
import XCTest

@testable import StorageKit

/// A library whose `-wal` or `-shm` was deleted while another process still uses it. The other side
/// is a real process, because POSIX locks do not conflict inside one.
final class MeetingStoreLiveCompanionTests: XCTestCase {
    private var directory: URL!
    private var migrator = DatabaseMigrator()

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveCompanions-\(UUID().uuidString)", isDirectory: true)
        migrator.registerMigration("v1_items") { try $0.execute(sql: "CREATE TABLE item (id TEXT PRIMARY KEY)") }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testFilesDeletedUnderALiveProcessAreNotRecreatedAndNoRowIsLost() throws {
        for (round, missing) in [["-wal"], ["-shm"], ["-wal", "-shm"]].enumerated() {
            let url = try makeLibrary("live-\(round)")
            let live = try OtherProcess(url)
            var committed = [String]()
            func insertFromLive(_ id: String) throws {
                XCTAssertEqual(try live.run("INSERT INTO item VALUES ('\(id)')"), "", "\(missing)")
                committed.append(id)
            }
            func insertHere(_ store: MeetingStore, _ id: String) throws {
                try store.database.write { try $0.execute(sql: "INSERT INTO item VALUES (?)", arguments: [id]) }
                committed.append(id)
            }
            try insertFromLive("live-1")
            try remove(missing, of: url)
            let before = try files(beside: url)

            for mode in [MeetingStore.OpenMode.readOnly, .readWrite()] {
                do {
                    let store = try open(url, mode: mode)
                    XCTFail("opened \(mode) without \(missing) while another process uses the library")
                    if mode != .readOnly { try insertHere(store, "here-1") }
                    try store.database.close()
                } catch {
                    XCTAssertEqual(error as? MeetingStoreOpenError, .needsReopen(isAppLibrary: false), "\(missing)")
                }
                XCTAssertEqual(try files(beside: url), before, "\(missing)")
            }

            try insertFromLive("live-2")
            live.quit()
            let store = try open(url)
            try insertHere(store, "here-2")
            XCTAssertEqual(try items(in: store), committed.sorted(), "\(missing)")
            try store.database.close()
        }
    }

    func testLiveReaderAlsoBlocksRecreatingTheFiles() throws {
        let url = try makeLibrary("reader")
        let reader = try OtherProcess(url, arguments: ["-readonly"])
        XCTAssertEqual(try reader.run("SELECT count(*) FROM item"), "0")
        try remove(["-wal", "-shm"], of: url)

        XCTAssertThrowsError(try open(url)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .needsReopen(isAppLibrary: false))
        }
        reader.quit()
        XCTAssertEqual(try items(in: open(url)), [])
    }

    func testOnlyOneProcessAtATimeCanRecreateTheFiles() throws {
        let url = try makeLibrary("contended")
        try remove(["-wal", "-shm"], of: url)
        let other = try OtherProcess(url)

        var answer: String?
        XCTAssertTrue(MeetingStore.withExclusiveLock(on: url) {
            answer = try? other.run("SELECT count(*) FROM item")
        })
        XCTAssertTrue(try XCTUnwrap(answer).contains("locked"), answer ?? "")
        XCTAssertEqual(try files(beside: url), [url.lastPathComponent])

        // SQLite itself recreating them: it takes the same lock before creating `-wal`.
        XCTAssertEqual(try other.run("PRAGMA locking_mode = EXCLUSIVE; SELECT count(*) FROM item"), "exclusive\n0")
        XCTAssertFalse(MeetingStore.withExclusiveLock(on: url) { XCTFail("two owners") })
        XCTAssertThrowsError(try open(url)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .needsReopen(isAppLibrary: false))
        }
        other.quit()
        XCTAssertEqual(try items(in: open(url)), [])
    }

    func testLibraryOpensAfterACrashHalfwayThroughRecreatingTheFiles() throws {
        for created in [[], ["-shm"], ["-shm", "-wal"], ["-wal"]] {
            let url = try makeLibrary("crash" + created.joined())
            let crashed = try OtherProcess(url)
            XCTAssertEqual(try crashed.run("SELECT count(*) FROM item"), "0")
            try remove(["-wal", "-shm"], of: url)
            crashed.kill()
            for suffix in created {
                XCTAssertTrue(FileManager.default.createFile(atPath: url.path + suffix, contents: nil))
            }

            let store = try open(url)
            try store.database.write { try $0.execute(sql: "INSERT INTO item VALUES ('kept')") }
            XCTAssertEqual(try items(in: store), ["kept"], "\(created)")
            XCTAssertEqual(try items(in: open(url, mode: .readOnly)), ["kept"], "\(created)")
        }
    }

    private func open(_ url: URL, mode: MeetingStore.OpenMode = .readWrite()) throws -> MeetingStore {
        try MeetingStore(databaseURL: url, ownsParentDirectory: false, mode: mode, migrator: migrator, busyTimeout: 1)
    }

    /// Each library gets its own folder, so its listing shows every file an open creates.
    private func makeLibrary(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent(name).appendingPathComponent("library.sqlite")
        try open(url).database.close()
        return url
    }

    private func items(in store: MeetingStore) throws -> [String] {
        try store.database.read { db in
            XCTAssertEqual(try String.fetchAll(db, sql: "PRAGMA integrity_check"), ["ok"])
            return try String.fetchAll(db, sql: "SELECT id FROM item ORDER BY id")
        }
    }

    private func files(beside url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).sorted()
    }

    private func remove(_ suffixes: [String], of url: URL) throws {
        for suffix in suffixes { try FileManager.default.removeItem(atPath: url.path + suffix) }
    }
}

/// `sqlite3` with one connection that stays open between statements.
private final class OtherProcess {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(_ url: URL, arguments: [String] = []) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-init", "/dev/null", "-batch"] + arguments + [url.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
    }

    deinit {
        if process.isRunning { kill() }
    }

    /// Returns what the statements printed, once the process has finished them.
    func run(_ sql: String) throws -> String {
        let end = "\u{1}end\n"
        try input.fileHandleForWriting.write(contentsOf: Data("\(sql);\n.print \(end)".utf8))
        var text = ""
        while !text.hasSuffix(end) {
            let data = output.fileHandleForReading.availableData
            if data.isEmpty { throw CocoaError(.fileReadUnknown) }
            text += String(decoding: data, as: UTF8.self)
        }
        return text.dropLast(end.count).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func quit() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    func kill() {
        Darwin.kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }
}
