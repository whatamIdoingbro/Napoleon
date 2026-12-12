import XCTest
import Foundation
@testable import NapoleonCore

/// §7: the controller pipeline is a chain of claims. These tests pin down the
/// mapping (buttons, dead zones, clamping) and the diagnostic contract that
/// refuses to call a stage verified without evidence.
final class ControllerTests: XCTestCase {
    // MARK: Mapping

    func testSticksInsideTheDeadZoneReadAsCentred() {
        let reading = ControllerReading(name: "Xbox", category: "Gamepad", playerIndex: 0,
                                        leftStickX: 0.10, leftStickY: -0.10)
        let snapshot = ControllerMapping.snapshot(reading, deviceID: "pad")
        XCTAssertEqual(snapshot.leftStick, .init(x: 0, y: 0))
    }

    func testSticksOutsideTheDeadZoneKeepTheirValue() {
        let reading = ControllerReading(name: "Xbox", category: "Gamepad", playerIndex: 0,
                                        leftStickX: 0.65, leftStickY: -0.35)
        let snapshot = ControllerMapping.snapshot(reading, deviceID: "pad")
        XCTAssertEqual(snapshot.leftStick.x, 0.65, accuracy: 0.0001)
        XCTAssertEqual(snapshot.leftStick.y, -0.35, accuracy: 0.0001)
    }

    func testTriggersBelowTheirDeadZoneReadAsReleased() {
        XCTAssertEqual(ControllerMapping.trigger(0.05), 0)
        XCTAssertEqual(ControllerMapping.trigger(0.42), 0.42, accuracy: 0.0001)
        XCTAssertEqual(ControllerMapping.trigger(1.4), 1, "values are clamped")
        XCTAssertEqual(ControllerMapping.trigger(.nan), 0, "a non-finite axis is centred, never propagated")
    }

    func testButtonsAndIdentitySurviveTheSnapshot() {
        let reading = ControllerReading(name: "Xbox Wireless Controller",
                                        category: "Gamepad", playerIndex: 2,
                                        buttons: [.a, .menu, .leftBumper])
        let snapshot = ControllerMapping.snapshot(reading, deviceID: "pad-1")
        XCTAssertEqual(snapshot.buttons, [.a, .menu, .leftBumper])
        XCTAssertEqual(snapshot.playerIndex, 2)
        XCTAssertEqual(snapshot.name, "Xbox Wireless Controller")
        XCTAssertFalse(snapshot.isIdle)
    }

    func testAnEmptyReadingIsIdle() {
        let reading = ControllerReading(name: "Xbox", category: "Gamepad", playerIndex: 0)
        XCTAssertTrue(ControllerMapping.snapshot(reading, deviceID: "pad").isIdle)
    }

    func testSnapshotCarriesTheReadingTime() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reading = ControllerReading(name: "Xbox", category: "Gamepad", playerIndex: 0)
        XCTAssertEqual(ControllerMapping.snapshot(reading, deviceID: "pad", now: now).timestamp, now)
    }

    // MARK: Diagnostics

    private func stages(_ evidence: ControllerRuntimeEvidence) -> [ControllerStage] {
        var result: [ControllerStage] = []
        for id in ControllerStageID.allCases {
            result.append(ControllerStage(id: id, status: .unverified, detail: ""))
        }
        return result
    }

    func testSixStagesInPipelineOrder() {
        XCTAssertEqual(ControllerStageID.allCases,
                       [.systemDetection, .napoleonDiscovery, .ownership,
                        .runtimeReception, .windowsInterface, .gameInputConfirmed])
        XCTAssertTrue(ControllerStageID.systemDetection.isObservableLocally)
        XCTAssertTrue(ControllerStageID.ownership.isObservableLocally)
        XCTAssertFalse(ControllerStageID.runtimeReception.isObservableLocally)
        XCTAssertFalse(ControllerStageID.gameInputConfirmed.isObservableLocally)
        XCTAssertEqual(ControllerStageID.gameInputConfirmed.title, "The title reacts to input")
    }

    func testEvidenceIsRequiredForEveryStageToVerify() {
        let withoutEvidence = ControllerDiagnostics(stages: stages(.init()), snapshots: [],
                                                    capturedAt: Date())
        XCTAssertFalse(withoutEvidence.isFullyVerified)
        XCTAssertEqual(withoutEvidence.stage(.runtimeReception)?.status, .unverified)
        XCTAssertEqual(withoutEvidence.stage(.windowsInterface)?.status, .unverified)
        XCTAssertEqual(withoutEvidence.stage(.gameInputConfirmed)?.status, .unverified)

        let withEvidence = ControllerRuntimeEvidence(
            receivesInput: true, runtimeDetail: "VIctory read XInput slot 1",
            windowsInterfacePresent: true, windowsDetail: "GameInput HLE present",
            gameReacted: true, gameDetail: "The account picker advanced on A")
        let verified = ControllerDiagnostics(stages: stages(withEvidence), snapshots: [],
                                             capturedAt: Date())
        XCTAssertFalse(verified.isFullyVerified, "local stages must still be verified")
    }

    func testHeadlineNamesTheFirstUnverifiedStage() {
        let diagnostics = ControllerDiagnostics(stages: [
            ControllerStage(id: .systemDetection, status: .verified, detail: ""),
            ControllerStage(id: .napoleonDiscovery, status: .verified, detail: ""),
            ControllerStage(id: .ownership, status: .verified, detail: ""),
            ControllerStage(id: .runtimeReception, status: .unverified, detail: ""),
            ControllerStage(id: .windowsInterface, status: .unverified, detail: ""),
            ControllerStage(id: .gameInputConfirmed, status: .unverified, detail: ""),
        ], snapshots: [], capturedAt: Date())
        XCTAssertTrue(diagnostics.headline.contains("the runtime receives input"),
                      diagnostics.headline)
        XCTAssertFalse(diagnostics.isFullyVerified)
    }

    func testUnavailableIsDistinguishedFromUnverified() {
        XCTAssertNotEqual(ControllerStageStatus.unavailable, ControllerStageStatus.unverified)
        XCTAssertEqual(ControllerStageStatus.unavailable.label, "Unavailable")
        XCTAssertEqual(ControllerStageStatus.unverified.label, "Unverified")
    }

    // MARK: Service shape

    @MainActor
    func testServiceStartsIdleAndNotObserving() {
        let service = ControllerService()
        XCTAssertFalse(service.isObserving)
        XCTAssertFalse(service.monitorsBackgroundEvents)
        XCTAssertTrue(service.snapshots.isEmpty)
    }
}
