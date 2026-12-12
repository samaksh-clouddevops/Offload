import Foundation
import Security
import Testing
@testable import OffloadCore

@Test func keychainFailureReportsOperationAndStatusWithoutReadingAnItem() throws {
    try Vault.check(errSecSuccess, .read)
    for (operation, status, hint) in [(Vault.Operation.read, errSecInteractionNotAllowed, "Unlock"),
                                      (.add, errSecAuthFailed, "signing identity"),
                                      (.update, errSecUserCanceled, "cancelled"),
                                      (.remove, errSecNotAvailable, "Unlock")] {
        do {
            try Vault.check(status, operation)
            Issue.record("Keychain failure was ignored")
        } catch let failure as Vault.Failure {
            #expect(failure.status == status && failure.operation == operation)
            #expect(failure.localizedDescription.contains(operation.rawValue))
            #expect(failure.localizedDescription.contains(String(status)))
            #expect(failure.localizedDescription.contains(hint))
        }
    }
}