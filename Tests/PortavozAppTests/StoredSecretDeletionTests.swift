import ApplicationKit
import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app

final class StoredSecretDeletionTests: XCTestCase {
    func testFailedKeychainDeleteIsReportedInsteadOfClaimingSuccess() async {
        let secrets = ManageSecrets(storage: RefusingSecretStorage())

        let message = await StoredSecretDeletion.delete(.byokAPIKey, from: secrets)

        XCTAssertNotNil(message)
    }

    func testSuccessfulDeleteReportsNoFailure() async {
        let secrets = ManageSecrets(storage: RefusingSecretStorage(refusesDelete: false))

        let message = await StoredSecretDeletion.delete(.gitHubToken, from: secrets)

        XCTAssertNil(message)
    }
}

private struct RefusingSecretStorage: SecretStoring {
    struct Refused: Error {}
    var refusesDelete = true

    func set(_ secret: String, for identifier: SecretIdentifier) throws {}
    func value(for identifier: SecretIdentifier) throws -> String? { "stored" }
    func delete(_ identifier: SecretIdentifier) throws {
        if refusesDelete { throw Refused() }
    }
}
