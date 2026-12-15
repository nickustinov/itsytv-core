import Security
import XCTest
@testable import ItsytvCore

/// Which keychain read failures stop a connect and which pair again.
/// Tests only the status mapping – they never touch the real keychain.
final class KeychainStorageTests: XCTestCase {

    // A locked iPhone (pre-warming, Lock Screen widget) can't read the item yet:
    // the pairing is fine, so connecting stops instead of asking for a new PIN.
    func testInteractionNotAllowedIsTemporarilyUnavailable() {
        guard case .unavailable(let status) = KeychainStorage.failureResult(for: errSecInteractionNotAllowed) else {
            return XCTFail("errSecInteractionNotAllowed should be temporary")
        }
        XCTAssertEqual(status, errSecInteractionNotAllowed)
    }

    // A pairing saved by a differently signed build (the free download vs the
    // Mac App Store build) is refused or its access prompt denied: it can never
    // be read by this build, so the Apple TV has to be paired again.
    func testAuthFailedIsUnreadable() {
        guard case .unreadable(let status) = KeychainStorage.failureResult(for: errSecAuthFailed) else {
            return XCTFail("errSecAuthFailed should pair again")
        }
        XCTAssertEqual(status, errSecAuthFailed)
    }

    func testUserCanceledIsUnreadable() {
        guard case .unreadable = KeychainStorage.failureResult(for: errSecUserCanceled) else {
            return XCTFail("errSecUserCanceled should pair again")
        }
    }

    func testUnexpectedStatusIsUnreadable() {
        guard case .unreadable = KeychainStorage.failureResult(for: errSecDecode) else {
            return XCTFail("other failures should pair again, not block every connect")
        }
    }
}
