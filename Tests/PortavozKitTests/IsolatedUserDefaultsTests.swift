import Foundation
import Synchronization
import Testing
import XCTest

@testable import PortavozTestSupport

final class IsolatedUserDefaultsTests: XCTestCase {
    func testRemovalDeletesThePlistWithoutEmptyingTheDomain() throws {
        let isolated = makeIsolatedDefaults()
        let file = try persist(isolated)

        try isolated.remove()

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        // Emptying the domain made cfprefsd rewrite Preferences-named plists seconds later.
        XCTAssertTrue(isolated.reopen().bool(forKey: "probe"))
    }

    func testASuitePersistsInItsTemporaryFolderAndNeverInTheUserPreferences() throws {
        let isolated = makeIsolatedDefaults()
        let file = try persist(isolated)
        let name = file.deletingPathExtension().lastPathComponent
        let userPreferences = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appending(path: "Preferences/\(name).plist", directoryHint: .notDirectory)

        XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL,
                       IsolatedUserDefaults.directory.standardizedFileURL)
        XCTAssertTrue(name.hasPrefix(IsolatedUserDefaults.suitePrefix))
        XCTAssertFalse(FileManager.default.fileExists(atPath: userPreferences.path))
        XCTAssertEqual(isolated.defaults.persistentDomain(forName: isolated.suiteName)?["probe"] as? Bool, true)
    }

    func testRemovingASuiteThatNeverPersistedSucceeds() throws {
        let isolated = makeIsolatedDefaults()
        XCTAssertFalse(FileManager.default.fileExists(atPath: isolated.plistFile.path))
        XCTAssertNoThrow(try isolated.remove())
        XCTAssertNoThrow(try isolated.remove())
    }

    func testTeardownRemovesTheSuiteAndItsPlist() throws {
        let created = Created()
        // Teardown blocks run last-in first-out, so this one checks after the helper's.
        addTeardownBlock {
            let file = try XCTUnwrap(created.file.withLock { $0 })
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
        let isolated = makeIsolatedDefaults()
        let file = try persist(isolated)
        created.file.withLock { $0 = file }
    }

    func testSweepDeletesOnlySuitePlistsOlderThanTheStaleAge() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "isolated-defaults-sweep-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func write(_ name: String, age: TimeInterval) throws {
            let file = folder.appending(path: name)
            try Data().write(to: file)
            try FileManager.default.setAttributes([.modificationDate: now - age], ofItemAtPath: file.path)
        }
        let prefix = IsolatedUserDefaults.suitePrefix
        let stale = IsolatedUserDefaults.staleAge + 1
        try write("\(prefix)stale.plist", age: stale)
        try write("\(prefix)fresh.plist", age: IsolatedUserDefaults.staleAge - 1)
        try write("unrelated.plist", age: stale)

        XCTAssertEqual(IsolatedUserDefaults.sweepStale(in: folder, now: now), ["\(prefix)stale.plist"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["\(prefix)fresh.plist", "unrelated.plist"])
    }

    func testTakingASwiftTestingSuiteFromXCTestFailsTheTest() throws {
        var taken: IsolatedUserDefaults?
        XCTExpectFailure("forCurrentTest() needs the .isolatedUserDefaults trait") {
            taken = IsolatedUserDefaults.forCurrentTest()
        }
        try XCTUnwrap(taken).remove()
    }

    private func persist(_ isolated: IsolatedUserDefaults) throws -> URL {
        isolated.defaults.set(true, forKey: "probe")
        isolated.defaults.synchronize()
        let file = isolated.plistFile
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "cfprefsd wrote no plist to remove")
        return file
    }
}

private final class Created: Sendable {
    let file = Mutex<URL?>(nil)
}

@Suite
struct IsolatedUserDefaultsScopeTests {
    @Test func theScopeRemovesEverySuiteItsTestTook() async throws {
        let created = Created()
        let test = try #require(Test.current)
        try await IsolatedUserDefaultsScope().provideScope(for: test, testCase: Test.Case.current) {
            let isolated = IsolatedUserDefaults.forCurrentTest()
            isolated.defaults.set(true, forKey: "probe")
            isolated.defaults.synchronize()
            #expect(FileManager.default.fileExists(atPath: isolated.plistFile.path))
            created.file.withLock { $0 = isolated.plistFile }
        }
        let file = try #require(created.file.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test(.isolatedUserDefaults) func theTraitScopesEverySuiteItsTestTakes() {
        let isolated = IsolatedUserDefaults.forCurrentTest()
        let registered = IsolatedUserDefaultsScope.current?.suites.withLock { $0.map(\.suiteName) }
        #expect(registered == [isolated.suiteName])
    }

    @Test func takingASuiteWithoutTheTraitIsAnIssue() throws {
        var taken: IsolatedUserDefaults?
        withKnownIssue { taken = IsolatedUserDefaults.forCurrentTest() }
        try #require(taken).remove()
    }
}
