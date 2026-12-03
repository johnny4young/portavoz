import Foundation
import Synchronization
import Testing
import XCTest

/// A uniquely named `UserDefaults` suite owned by one test. The name is an absolute
/// path in the temporary folder: cfprefsd rewrites cached domains in
/// `~/Library/Preferences` after a test, or its process, ends, so no delete there holds.
/// XCTest uses `makeIsolatedDefaults()`, Swift Testing `forCurrentTest()` under
/// `.isolatedUserDefaults`; both delete the plist afterwards.
/// Unchecked because `UserDefaults` is documented as thread-safe.
struct IsolatedUserDefaults: @unchecked Sendable {
    static let directory = FileManager.default.temporaryDirectory
        .appending(path: "app.portavoz.tests.defaults", directoryHint: .isDirectory)
    static let suitePrefix = "app.portavoz.tests.defaults."
    /// No test runs this long, so an older suite plist outlived its test.
    static let staleAge: TimeInterval = 60 * 60

    // An object that writes after teardown recreates its plist, so each process sweeps once.
    private static let sweptStaleSuites: Void = { sweepStale(in: directory, now: Date()) }()

    let suiteName: String
    let defaults: UserDefaults

    fileprivate init() {
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        } catch {
            preconditionFailure("Cannot create \(Self.directory.path): \(error)")
        }
        _ = Self.sweptStaleSuites
        suiteName = Self.directory.appending(path: Self.suitePrefix + UUID().uuidString).path
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("UserDefaults rejected the test suite \(suiteName)")
        }
        self.defaults = defaults
    }

    /// A second in-process instance over the same suite. It shares the cached
    /// domain rather than re-reading disk the way a relaunched process would.
    func reopen() -> UserDefaults {
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("UserDefaults rejected the test suite \(suiteName)")
        }
        return defaults
    }

    /// Where cfprefsd persists an absolute suite name.
    var plistFile: URL { URL(filePath: suiteName + ".plist") }

    /// Deletes the plist without emptying the domain. For a Preferences-named suite,
    /// cfprefsd wrote an emptied domain back as an empty plist seconds after any delete.
    func remove() throws {
        defaults.synchronize()
        do {
            try FileManager.default.removeItem(at: plistFile)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Nothing was ever persisted for this suite.
        }
    }

    /// Deletes suite plists last modified more than `maxAge` before `now`; best effort,
    /// since a parallel process may sweep the same file first.
    @discardableResult
    static func sweepStale(in directory: URL, now: Date, maxAge: TimeInterval = staleAge) -> [String] {
        let key = URLResourceKey.contentModificationDateKey
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [key])) ?? []
        var removed: [String] = []
        for file in files where file.lastPathComponent.hasPrefix(suitePrefix) {
            guard let modified = try? file.resourceValues(forKeys: [key]).contentModificationDate,
                  now.timeIntervalSince(modified) > maxAge,
                  (try? FileManager.default.removeItem(at: file)) != nil
            else { continue }
            removed.append(file.lastPathComponent)
        }
        return removed.sorted()
    }

    /// The suite for the running Swift Testing test, removed when it ends. Without the
    /// trait it fails the calling test in either framework; the stale sweep removes it later.
    static func forCurrentTest(
        sourceLocation: SourceLocation = #_sourceLocation,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> IsolatedUserDefaults {
        let suite = IsolatedUserDefaults()
        if let registry = IsolatedUserDefaultsScope.current {
            registry.suites.withLock { $0.append(suite) }
            return suite
        }
        let message = "Add .isolatedUserDefaults to the suite so its defaults are removed"
        if Test.current != nil {
            Issue.record(Comment(rawValue: message), sourceLocation: sourceLocation)
        } else {
            // Swift Testing drops an issue recorded outside its own tests.
            XCTFail(message, file: file, line: line)
        }
        return suite
    }
}

extension XCTestCase {
    /// A suite removed, with its plist, when this test tears down.
    func makeIsolatedDefaults() -> IsolatedUserDefaults {
        let suite = IsolatedUserDefaults()
        addTeardownBlock { try suite.remove() }
        return suite
    }
}

/// Removes every suite a Swift Testing test took from `forCurrentTest()`.
struct IsolatedUserDefaultsScope: SuiteTrait, TestTrait, TestScoping {
    @TaskLocal static var current: Registry?

    final class Registry: Sendable {
        let suites = Mutex<[IsolatedUserDefaults]>([])
    }

    var isRecursive: Bool { true }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        guard testCase != nil else { return try await function() }
        let registry = Registry()
        defer {
            for suite in registry.suites.withLock({ $0 }) {
                do { try suite.remove() } catch { Issue.record(error) }
            }
        }
        try await Self.$current.withValue(registry) { try await function() }
    }
}

extension Trait where Self == IsolatedUserDefaultsScope {
    static var isolatedUserDefaults: Self { Self() }
}
