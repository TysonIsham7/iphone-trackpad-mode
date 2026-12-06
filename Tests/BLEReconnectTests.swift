import XCTest
@testable import TrackpadCore

final class BLEReconnectTests: XCTestCase {
    func testPowerOnStartsAScan() {
        var machine = BLECentralMachine()
        XCTAssertEqual(machine.handle(.poweredOn), [.restartScan, .note(.scanning)])
    }

    func testMenuNotesUseTheThreeStates() {
        XCTAssertEqual(BLELinkNote.scanning.menuText, "Scanning")
        XCTAssertEqual(BLELinkNote.connected.menuText, "Connected")
        XCTAssertEqual(BLELinkNote.reconnecting.menuText, "Reconnecting")
    }

    func testDiscoveryConnectsUntilTheLinkIsReady() {
        var machine = BLECentralMachine()
        _ = machine.handle(.poweredOn)
        XCTAssertEqual(machine.handle(.discovered("phone")), [.connect("phone")])
        XCTAssertEqual(machine.handle(.connected("phone")), [.cancelBackoff("phone"), .rediscover("phone")])
        XCTAssertEqual(machine.handle(.linkReady("phone")), [.cancelBackoff("phone"), .note(.connected)])
        XCTAssertEqual(machine.handle(.discovered("phone")), [])
    }

    func testInvalidatedServiceClearsThePipeAndRediscovers() {
        var machine = readyPeer()
        XCTAssertEqual(
            machine.handle(.serviceInvalidated("phone")),
            [.clearPipe("phone"), .cancelBackoff("phone"), .rediscover("phone"), .note(.reconnecting)]
        )
    }

    func testInvalidationThenDisconnectReconnectsImmediately() {
        var machine = readyPeer()
        _ = machine.handle(.serviceInvalidated("phone"))
        let dropped = machine.handle(.disconnected("phone"))
        XCTAssertEqual(
            dropped,
            [
                .clearPipe("phone"),
                .dropPeer("phone"),
                .cancelBackoff("phone"),
                .connect("phone"),
                .scan,
                .note(.reconnecting),
            ]
        )
        XCTAssertFalse(dropped.contains { if case .scheduleBackoff = $0 { return true } else { return false } })
    }

    func testConnectFailureBacksOffThenRetries() {
        var machine = BLECentralMachine()
        _ = machine.handle(.poweredOn)
        _ = machine.handle(.discovered("phone"))
        XCTAssertEqual(
            machine.handle(.connectFailed("phone")),
            [
                .scheduleBackoff(peer: "phone", delayMs: 500),
                .scan,
                .note(.reconnecting),
            ]
        )
        XCTAssertEqual(
            machine.handle(.backoffFired("phone")),
            [.connect("phone"), .scan, .note(.reconnecting)]
        )
        XCTAssertEqual(
            machine.handle(.connectFailed("phone")),
            [
                .scheduleBackoff(peer: "phone", delayMs: 1_000),
                .scan,
                .note(.reconnecting),
            ]
        )
    }

    func testBackoffCapsAndDoesNotDisturbAReadyLink() {
        XCTAssertEqual(BLECentralMachine.retryDelayMs(failures: 1), 500)
        XCTAssertEqual(BLECentralMachine.retryDelayMs(failures: 2), 1_000)
        XCTAssertEqual(BLECentralMachine.retryDelayMs(failures: 5), 8_000)
        XCTAssertEqual(BLECentralMachine.retryDelayMs(failures: 30), BLECentralMachine.maxDelayMs)

        var machine = readyPeer()
        _ = machine.handle(.connectFailed("phone"))
        XCTAssertEqual(machine.handle(.linkReady("phone")), [.cancelBackoff("phone"), .note(.connected)])
        XCTAssertEqual(machine.handle(.backoffFired("phone")), [])
    }

    func testMissingServiceRediscoversInsteadOfReconnecting() {
        var machine = BLECentralMachine()
        _ = machine.handle(.poweredOn)
        _ = machine.handle(.discovered("phone"))
        _ = machine.handle(.connected("phone"))
        XCTAssertEqual(
            machine.handle(.servicesMissing("phone")),
            [
                .clearPipe("phone"),
                .scheduleBackoff(peer: "phone", delayMs: 500),
                .note(.reconnecting),
            ]
        )
        XCTAssertEqual(
            machine.handle(.backoffFired("phone")),
            [.rediscover("phone"), .note(.reconnecting)]
        )
    }

    func testPowerCycleDropsThePeerAndRestartsTheScan() {
        var machine = readyPeer()
        XCTAssertEqual(
            machine.handle(.radioOff),
            [.clearPipe("phone"), .dropPeer("phone"), .cancelBackoff("phone")]
        )
        XCTAssertEqual(
            machine.handle(.poweredOn),
            [.restartScan, .connect("phone"), .note(.reconnecting)]
        )
    }

    func testFreshOfferReplacesTheMenuCode() throws {
        let phone = SecureChannel(role: .phone, identity: "phone-1")
        let first = SecureChannel(role: .mac, identity: "mac-1")
        let accept = try XCTUnwrap(first.acceptOffer(phone.makeOffer(), key: { _ in nil }))
        _ = phone.takeAccept(accept, key: { _ in nil })
        let firstCode = try XCTUnwrap(phone.sas)
        XCTAssertEqual(MacOfferCode.menuCode(expectsCode: first.expectsCode, sas: first.sas), firstCode)

        let stored = Data(repeating: 7, count: 32)
        let phoneAgain = SecureChannel(role: .phone, identity: "phone-1")
        let replaced = SecureChannel(role: .mac, identity: "mac-1")
        _ = try XCTUnwrap(replaced.acceptOffer(phoneAgain.makeOffer(), key: { _ in stored }))
        XCTAssertFalse(replaced.expectsCode)
        XCTAssertEqual(MacOfferCode.menuCode(expectsCode: replaced.expectsCode, sas: replaced.sas), "saved")
        XCTAssertNotEqual(replaced.sas, firstCode)

        XCTAssertEqual(MacOfferCode.menuCode(expectsCode: true, sas: nil), "------")
        XCTAssertEqual(MacOfferCode.menuCode(expectsCode: true, sas: "12345"), "------")
    }

    private func readyPeer() -> BLECentralMachine {
        var machine = BLECentralMachine()
        _ = machine.handle(.poweredOn)
        _ = machine.handle(.discovered("phone"))
        _ = machine.handle(.connected("phone"))
        _ = machine.handle(.linkReady("phone"))
        return machine
    }
}
