import CryptoKit
import Foundation
@testable import ModelStoreKit
import PortavozTestSupport
import Testing

struct ModelStoreSharedTests {
    private static let portavoz = ModelStore.Consumer(identifier: "app.portavoz.fixture", displayName: "Portavoz")
    private static let other = ModelStore.Consumer(identifier: "app.other.fixture", displayName: "Other App")

    @Test func aCompleteLegacyInstallMovesInWithoutADownload() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeLegacy()
        let store = fixture.store(Self.portavoz, legacy: true, offline: true)

        let report = await store.verify(fixture.descriptor)
        let installation = await store.verifiedInstallation(fixture.descriptor)

        #expect(report.isComplete)
        #expect(installation?.directory.path.hasPrefix(fixture.storeRoot.path) == true)
        #expect(fixture.legacyFileExists, "the legacy copy stays for an older build")
    }

    @Test func aDamagedLegacyInstallNeverStartsADownloadFromACheck() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeLegacy(.sameSizeDamage)
        let store = fixture.store(Self.portavoz, legacy: true)

        let report = await store.verify(fixture.descriptor)

        #expect(!report.isComplete)
        #expect(fixture.storeIsEmpty, "the download source was there and the check did not use it")
    }

    @Test func aDamagedLegacyInstallIsHashedOnceUntilItChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let checkedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try fixture.writeLegacy(.sameSizeDamage, modifiedAt: checkedAt)
        let store = fixture.store(Self.portavoz, legacy: true)
        #expect(await !store.verify(fixture.descriptor).isComplete)

        // Good bytes behind an unchanged date: a check that re-hashed the seed would adopt them.
        try fixture.writeLegacy(modifiedAt: checkedAt)
        #expect(await !store.verify(fixture.descriptor).isComplete)
        #expect(await store.verifiedInstallation(fixture.descriptor) == nil)

        try fixture.writeLegacy(modifiedAt: checkedAt.addingTimeInterval(60))
        #expect(await store.verify(fixture.descriptor).isComplete)
    }

    @Test func aPartialLegacyInstallNeverStartsADownloadFromACheck() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeLegacy(.truncated)
        let store = fixture.store(Self.portavoz, legacy: true)

        let report = await store.verify(fixture.descriptor)

        #expect(!report.isComplete)
        #expect(fixture.storeIsEmpty)
    }

    @Test func aFolderOfOldModelsSeedsANewStoreInTheSameFolder() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeLegacy()
        let store = ModelStore(rootDirectory: fixture.legacyRoot, consumer: Self.portavoz, legacyRoot: fixture.legacyRoot)
        try FileManager.default.removeItem(at: fixture.offlineDescriptorBase)

        let installation = await store.verifiedInstallation(fixture.descriptor)

        #expect(installation != nil)
    }

    @Test func aFailedRepairKeepsTheInstalledBytes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = fixture.store(Self.portavoz)
        let directory = try await store.ensureAvailable(fixture.descriptor)
        let file = directory.appendingPathComponent("weights.bin")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let damaged = Data("damaged installed copy".utf8)
        try damaged.write(to: file)
        try FileManager.default.removeItem(at: fixture.offlineDescriptorBase)

        await #expect(throws: ModelStore.ModelStoreError.self) {
            try await store.ensureAvailable(fixture.descriptor)
        }

        #expect(try Data(contentsOf: file) == damaged)
    }

    @Test func aFailedDownloadKeepsTheFilesItAlreadyFinished() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = Data("first".utf8), second = Data("second".utf8)
        let remote = fixture.offlineDescriptorBase
        let artifact = { (path: String, bytes: Data) in
            ModelArtifact(
                path: path, sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
                sizeBytes: bytes.count)
        }
        let descriptor = ModelDescriptor(
            id: "resume-fixture", tasks: [.liveTranscription], displayName: "Resume fixture",
            folderName: "resume-fixture", resolveBase: remote, revision: "fixture",
            artifacts: [artifact("a.bin", first), artifact("b.bin", second)],
            minimumRAMGB: 0, license: "fixture")
        try first.write(to: remote.appendingPathComponent("a.bin"))
        let store = fixture.store(Self.portavoz)
        await #expect(throws: ModelStore.ModelStoreError.self) { try await store.ensureAvailable(descriptor) }

        try FileManager.default.removeItem(at: remote.appendingPathComponent("a.bin"))
        try second.write(to: remote.appendingPathComponent("b.bin"))
        let directory = try await store.ensureAvailable(descriptor)

        #expect(try Data(contentsOf: directory.appendingPathComponent("a.bin")) == first)
        #expect(try Data(contentsOf: directory.appendingPathComponent("b.bin")) == second)
    }

    @Test func aModelFromAnotherAppNeedsNoDownload() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = fixture.store(Self.portavoz)
        #expect(await store.needsDownload(fixture.descriptor))

        _ = try await fixture.store(Self.other).ensureAvailable(fixture.descriptor)

        #expect(await store.needsDownload(fixture.descriptor) == false)
    }

    @Test func aModelFromAnotherAppReadsAsMissingUntilThisAppAsksForIt() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try await fixture.store(Self.other).ensureAvailable(fixture.descriptor)
        let store = fixture.store(Self.portavoz, offline: true)

        let before = await store.verifiedInstallation(fixture.descriptor)
        let directory = try await store.ensureAvailable(fixture.descriptor)
        let after = await store.verifiedInstallation(fixture.descriptor)

        #expect(before == nil, "presence is not consent")
        #expect(after?.directory == directory, "asking claims it with nothing to download")
    }

    @Test func removingAModelAnotherAppClaimsKeepsItForThatApp() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let other = fixture.store(Self.other)
        let store = fixture.store(Self.portavoz)
        _ = try await other.ensureAvailable(fixture.descriptor)
        _ = try await store.ensureAvailable(fixture.descriptor)

        let outcome = try await store.remove(fixture.descriptor)

        #expect(outcome == .keptForOthers([Self.other.displayName]))
        #expect(await store.verifiedInstallation(fixture.descriptor) == nil)
        #expect(await other.verifiedInstallation(fixture.descriptor) != nil)
    }

    @Test func removingAModelAlsoRemovesItsLegacyCopySoItIsNotAdoptedAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeLegacy()
        let store = fixture.store(Self.portavoz, legacy: true, offline: true)
        _ = await store.verify(fixture.descriptor)

        let outcome = try await store.remove(fixture.descriptor)

        #expect(outcome == .removed)
        #expect(!fixture.legacyFileExists)
        #expect(await store.verifiedInstallation(fixture.descriptor) == nil)
    }

    @Test func theListNamesTheOtherAppsThatUseAModel() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let other = fixture.store(Self.other)
        let store = fixture.store(Self.portavoz)
        _ = try await other.ensureAvailable(fixture.descriptor)

        let onlyOther = await store.installedModels()
        _ = try await store.ensureAvailable(fixture.descriptor)
        let shared = await store.installedModels()
        _ = try await other.remove(fixture.descriptor)
        let onlyHere = await store.installedModels()

        #expect(onlyOther.map(\.isUsedHere) == [false])
        #expect(onlyOther.map(\.otherApps) == [[Self.other.displayName]])
        #expect(shared.map(\.isUsedHere) == [true])
        #expect(shared.map(\.otherApps) == [[Self.other.displayName]])
        #expect(shared.map(\.name) == [fixture.descriptor.displayName])
        #expect(shared.map(\.bytes) == [fixture.descriptor.totalSizeBytes])
        #expect(onlyHere.map(\.otherApps) == [[]])
    }

    @Test func evidenceFollowsARemovalFromAnotherProcessOnceInvalidated() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = fixture.store(Self.portavoz)
        let lifecycle = VerifiedModelLifecycle(store: store)
        _ = try await lifecycle.install(fixture.descriptor)
        let sameConsumerElsewhere = fixture.store(Self.portavoz)

        _ = try await sameConsumerElsewhere.remove(fixture.descriptor)
        let cached = await lifecycle.installation(for: fixture.descriptor)
        await lifecycle.invalidate(fixture.descriptor)
        let current = await lifecycle.installation(for: fixture.descriptor)

        #expect(cached != nil, "only a change notice tells this process")
        #expect(current == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeNoticeBringsAnotherAppsClaimIntoTheList() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = fixture.store(Self.portavoz)
        _ = try await store.ensureAvailable(fixture.descriptor)
        var notices = store.changes().makeAsyncIterator()

        _ = try await fixture.store(Self.other).ensureAvailable(fixture.descriptor)

        var seen: [String] = []
        while seen.isEmpty, await notices.next() != nil {
            seen = await store.installedModels().flatMap(\.otherApps)
        }
        #expect(seen == [Self.other.displayName])
    }

    @Test func aForcedCheckFindsDamageThatKeepsItsFingerprint() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = fixture.store(Self.portavoz)
        let directory = try await store.ensureAvailable(fixture.descriptor)
        let file = directory.appendingPathComponent("weights.bin")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try Data(repeating: 0, count: fixture.descriptor.totalSizeBytes).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: attributes[.modificationDate] as Any, .posixPermissions: attributes[.posixPermissions] as Any],
            ofItemAtPath: file.path)

        let forced = await store.verifiedInstallation(fixture.descriptor, forceHash: true)

        #expect(forced == nil)
    }

    @Test func collectingUnusedKeepsTheCurrentPinAndWhatOtherAppsClaim() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = fixture.store(Self.portavoz)
        _ = try await store.ensureAvailable(fixture.descriptor)

        try await store.collectUnused(keeping: [fixture.descriptor])

        #expect(await store.verifiedInstallation(fixture.descriptor) != nil)
    }

    @Test func aStoreThatCannotOpenFailsInsteadOfUsingAnotherFolder() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = ModelStore(
            rootDirectory: fixture.storeRoot, consumer: .init(identifier: "../escape", displayName: "Bad"))

        let report = await store.verify(fixture.descriptor)

        #expect(!report.isComplete)
        await #expect(throws: ModelStore.ModelStoreError.self) {
            try await store.ensureAvailable(fixture.descriptor)
        }
        #expect(fixture.storeIsEmpty)
    }

    @Test func theCatalogListsEveryPinAndEachIsAValidSharedManifest() async throws {
        let sources = try FileManager.default.contentsOfDirectory(atPath: Self.catalogFolder.path)
            .filter { $0.hasSuffix(".swift") }
            .map { try String(contentsOf: Self.catalogFolder.appendingPathComponent($0), encoding: .utf8) }
            .joined()
        let declared = sources.components(separatedBy: "= ModelDescriptor(").count - 1

        #expect(ModelCatalog.all.count == declared, "a pin outside the list would lose its claim after 14 days")
        #expect(Set(ModelCatalog.all.map(\.id)).count == ModelCatalog.all.count)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ModelStore(rootDirectory: scratch, consumer: .tests)
        for descriptor in ModelCatalog.all {
            _ = try await store.directory(for: descriptor)
        }
    }

    private static var catalogFolder: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ModelStoreKit", isDirectory: true)
    }

    private struct Fixture {
        let root: URL
        let descriptor: ModelDescriptor
        let offlineDescriptorBase: URL
        var storeRoot: URL { root.appendingPathComponent("store", isDirectory: true) }
        var legacyRoot: URL { root.appendingPathComponent("legacy", isDirectory: true) }
        private var legacyFile: URL {
            legacyRoot.appendingPathComponent(descriptor.folderName).appendingPathComponent("weights.bin")
        }
        var legacyFileExists: Bool { FileManager.default.fileExists(atPath: legacyFile.path) }
        var storeIsEmpty: Bool {
            let models = storeRoot.appendingPathComponent("v1.noindex/models")
            return ((try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? []).isEmpty
        }

        private static let bytes = Data("the pinned weights".utf8)

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let remote = root.appendingPathComponent("remote", isDirectory: true)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try Self.bytes.write(to: remote.appendingPathComponent("weights.bin"))
            offlineDescriptorBase = remote
            descriptor = ModelDescriptor(
                id: "shared-fixture", tasks: [.liveTranscription], displayName: "Shared fixture",
                folderName: "shared-fixture-folder", resolveBase: remote, revision: "fixture",
                artifacts: [ModelArtifact(
                    path: "weights.bin",
                    sha256: SHA256.hash(data: Self.bytes).map { String(format: "%02x", $0) }.joined(),
                    sizeBytes: Self.bytes.count)],
                minimumRAMGB: 0, license: "fixture")
        }

        /// `offline` removes the download source, so any fetch fails the test.
        func store(_ consumer: ModelStore.Consumer, legacy: Bool = false, offline: Bool = false) -> ModelStore {
            if offline { try? FileManager.default.removeItem(at: offlineDescriptorBase) }
            return ModelStore(rootDirectory: storeRoot, consumer: consumer, legacyRoot: legacy ? legacyRoot : nil)
        }

        enum LegacyState { case complete, sameSizeDamage, truncated }

        func writeLegacy(_ state: LegacyState = .complete, modifiedAt: Date? = nil) throws {
            try FileManager.default.createDirectory(
                at: legacyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes: Data
            switch state {
            case .complete: bytes = Self.bytes
            case .sameSizeDamage: bytes = Data(repeating: 0, count: Self.bytes.count)
            case .truncated: bytes = Self.bytes.prefix(3)
            }
            try bytes.write(to: legacyFile)
            if let modifiedAt {
                try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: legacyFile.path)
            }
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}
