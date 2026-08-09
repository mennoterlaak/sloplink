import LocalAuthentication
import XCTest

@testable import SlopLink

@MainActor
final class AppLockTests: XCTestCase {
    func testUITestDemoEnvironmentUnlocksWithoutAuthentication() {
        let lock = AppLockController(environment: ["SLOPLINK_UI_TEST_DEMO": "1"])

        XCTAssertTrue(lock.isUnlocked)
        lock.lock()
        XCTAssertTrue(lock.isUnlocked)
    }

    func testLiveUITestEnvironmentUnlocksWithoutDemoFlag() {
        let lock = AppLockController(environment: ["SLOPLINK_UI_TEST_UNLOCK": "1"])

        XCTAssertTrue(lock.isUnlocked)
        lock.lock()
        XCTAssertTrue(lock.isUnlocked)
    }

    func testDebugBuildUnlocksPasscodeFreeDevelopmentDevice() async {
        let passcodeNotSet = NSError(
            domain: LAError.errorDomain,
            code: LAError.passcodeNotSet.rawValue
        )
        let lock = AppLockController(
            environment: [:],
            authenticationAvailability: { _ in (false, passcodeNotSet) }
        )

        await lock.unlock()

        #if DEBUG
            XCTAssertTrue(lock.isUnlocked)
            XCTAssertNil(lock.message)
        #else
            XCTAssertFalse(lock.isUnlocked)
        #endif
    }
}
