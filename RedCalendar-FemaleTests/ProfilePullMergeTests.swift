//
//  ProfilePullMergeTests.swift
//  RedCalendar-FemaleTests
//

import XCTest
@testable import RedCalendar_Female

/// Field-level hold-back on a dirty profile pull: undirtied device fields still apply, or a
/// settings-only dirty row would miss another device's DOB when the cursor moves past that
/// revision (the v5 upgrade hazard).
final class ProfilePullMergeTests: XCTestCase {

    private func local(
        name: String? = "Анна",
        dateOfBirth: String? = nil,
        dirtySeq: Int? = 7,
        nameDirtySeq: Int? = nil,
        dateOfBirthDirtySeq: Int? = nil,
        settingsJSON: String? = #"{"cycle":{"default_length":30}}"#
    ) -> UserProfileRecord {
        UserProfileRecord(
            id: 1,
            userId: "abc",
            name: name,
            email: "old@example.com",
            phoneNumber: "+70000000000",
            dateOfBirth: dateOfBirth,
            settingsJSON: settingsJSON,
            dirtySeq: dirtySeq,
            nameDirtySeq: nameDirtySeq,
            dateOfBirthDirtySeq: dateOfBirthDirtySeq
        )
    }

    private func pull(
        name: String? = "Анна",
        dateOfBirth: String? = "1990-03-01",
        email: String? = "new@example.com"
    ) -> SyncProfilePull {
        SyncProfilePull(
            name: name,
            email: email,
            phoneNumber: "+71111111111",
            dateOfBirth: dateOfBirth,
            settings: JSONValue(jsonString: #"{"cycle":{"default_length":28}}"#)
        )
    }

    func testSettingsDirtyStillAppliesUndirtiedDateOfBirth() {
        let merged = local(dateOfBirth: nil).mergingPulledWhileDirty(pull(), userId: "abc")

        XCTAssertEqual(merged.dateOfBirth, "1990-03-01")
        XCTAssertEqual(merged.email, "new@example.com")
        XCTAssertEqual(merged.phoneNumber, "+71111111111")
        // Settings stay local while the row is dirty — no settings-only dirty flag yet.
        XCTAssertEqual(merged.settingsJSON, #"{"cycle":{"default_length":30}}"#)
        XCTAssertEqual(merged.dirtySeq, 7)
    }

    func testDateOfBirthDirtySeqHoldsBackPulledDateOfBirth() {
        let merged = local(
            dateOfBirth: "2000-01-01",
            dateOfBirthDirtySeq: 7
        ).mergingPulledWhileDirty(pull(dateOfBirth: "1990-03-01"), userId: "abc")

        XCTAssertEqual(merged.dateOfBirth, "2000-01-01", "local DOB edit must win while dirty")
    }

    func testSettingsDirtyStillAppliesUndirtiedName() {
        let merged = local(name: "Старое").mergingPulledWhileDirty(
            pull(name: "Новое", dateOfBirth: nil),
            userId: "abc"
        )

        XCTAssertEqual(merged.name, "Новое")
    }

    func testNameDirtySeqHoldsBackPulledName() {
        let merged = local(name: "Локальное", nameDirtySeq: 7).mergingPulledWhileDirty(
            pull(name: "С сервера"),
            userId: "abc"
        )

        XCTAssertEqual(merged.name, "Локальное")
        XCTAssertEqual(merged.dateOfBirth, "1990-03-01", "undirtied DOB still applies")
    }

    func testIncomingUserIdWinsWhenPresent() {
        let merged = local().mergingPulledWhileDirty(pull(), userId: "from-response")
        XCTAssertEqual(merged.userId, "from-response")
    }

    func testNilUserIdKeepsLocalOwner() {
        let merged = local().mergingPulledWhileDirty(pull(), userId: nil)
        XCTAssertEqual(merged.userId, "abc")
    }
}
