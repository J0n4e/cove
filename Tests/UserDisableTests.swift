import XCTest
@testable import Cove

/// Jellyfin refuses to disable an administrator, going by the rights before the save.
final class UserDisableTests: XCTestCase {
    private func edit(admin: Bool, disabled: Bool) -> UserPolicyEdit {
        var e = UserPolicyEdit()
        e.isAdministrator = admin; e.isDisabled = disabled
        return e
    }
    private func flags(_ steps: [[String: Any]]) -> [[Bool?]] {
        steps.map { [AdminUser.bool($0["IsAdministrator"]), AdminUser.bool($0["IsDisabled"])] }
    }

    func testAdministratorLosesTheRightsFirst() {
        let now: [String: Any] = ["IsAdministrator": true, "IsDisabled": false, "NewServerField": "x"]
        let s = UserAdminRules.policySteps(edit(admin: false, disabled: true), current: now, jellyfin: true)
        XCTAssertEqual(flags(s), [[false, false], [false, true]])
        XCTAssertTrue(s.allSatisfy { $0["NewServerField"] as? String == "x" })
    }

    func testEverythingElseIsOneSave() {
        let admin: [String: Any] = ["IsAdministrator": true], plain: [String: Any] = ["IsAdministrator": false]
        XCTAssertEqual(flags(UserAdminRules.policySteps(edit(admin: false, disabled: true), current: admin, jellyfin: false)), [[false, true]])
        XCTAssertEqual(flags(UserAdminRules.policySteps(edit(admin: false, disabled: true), current: plain, jellyfin: true)), [[false, true]])
        XCTAssertEqual(flags(UserAdminRules.policySteps(edit(admin: false, disabled: false), current: admin, jellyfin: true)), [[false, false]])
    }

    func testBothTickedSaysWhy() {
        XCTAssertEqual(UserAdminRules.disableProblem(edit(admin: true, disabled: true), jellyfin: true), UserAdminRules.adminDisabled)
        XCTAssertNil(UserAdminRules.disableProblem(edit(admin: true, disabled: true), jellyfin: false))
        XCTAssertNil(UserAdminRules.disableProblem(edit(admin: false, disabled: true), jellyfin: true))
        XCTAssertNil(UserAdminRules.disableProblem(edit(admin: true, disabled: false), jellyfin: true))
    }
}
