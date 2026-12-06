import XCTest
@testable import TrackpadCore

final class CryptoTests: XCTestCase {
    func testPairingSASSealsAndRejectsReplay() throws {
        let phone = SecureChannel(role: .phone, identity: "phone-1")
        let mac = SecureChannel(role: .mac, identity: "mac-1")
        let offer = phone.makeOffer()
        let accept = try XCTUnwrap(mac.acceptOffer(offer, key: { _ in nil }))
        XCTAssertEqual(phone.takeAccept(accept, key: { _ in nil }), .needCode)
        let sas = try XCTUnwrap(phone.sas)
        XCTAssertEqual(sas.count, 6)
        XCTAssertNil(phone.confirmSAS(sas == "000000" ? "000001" : "000000"))
        XCTAssertFalse(phone.isLive)

        let confirm = try XCTUnwrap(phone.confirmSAS(sas))
        XCTAssertEqual(confirm.bytes.count, 16)
        XCTAssertNil(offer.bytes.range(of: Data(sas.utf8)))
        XCTAssertNil(accept.bytes.range(of: Data(sas.utf8)))
        XCTAssertNotEqual(confirm.bytes, Data(sas.utf8))
        XCTAssertTrue(mac.takeConfirm(confirm))
        XCTAssertEqual(phone.longTermToStore, mac.longTermToStore)

        let move = InputFrame.move(dx: 4, dy: -2)
        let sealed = try XCTUnwrap(phone.seal(move))
        XCTAssertEqual(sealed.kind, .sealed)
        XCTAssertEqual(mac.open(sealed), move)
        XCTAssertNil(mac.open(sealed))

        var tampered = sealed
        let last = tampered.bytes.count - 1
        tampered.bytes[last] ^= 0xFF
        XCTAssertNil(mac.open(tampered))

        let back = try XCTUnwrap(mac.seal(.paired("Studio Mac")))
        XCTAssertEqual(phone.open(back)?.text, "Studio Mac")
    }

    func testSavedKeyReconnectsWithoutTheCode() throws {
        let firstPhone = SecureChannel(role: .phone, identity: "phone-1")
        let firstMac = SecureChannel(role: .mac, identity: "mac-1")
        let accept = try XCTUnwrap(firstMac.acceptOffer(firstPhone.makeOffer(), key: { _ in nil }))
        _ = firstPhone.takeAccept(accept, key: { _ in nil })
        let sas = try XCTUnwrap(firstPhone.sas)
        XCTAssertTrue(firstMac.takeConfirm(try XCTUnwrap(firstPhone.confirmSAS(sas))))
        let stored = try XCTUnwrap(firstPhone.longTermToStore)

        let phone = SecureChannel(role: .phone, identity: "phone-1")
        let mac = SecureChannel(role: .mac, identity: "mac-1")
        let offer = phone.makeOffer()
        let reply = try XCTUnwrap(mac.acceptOffer(offer, key: { id in
            id == "phone-1" ? stored : nil
        }))
        guard case .send(let confirm) = phone.takeAccept(reply, key: { id in
            id == "mac-1" ? stored : nil
        }) else {
            return XCTFail("expected a rekey confirm")
        }
        XCTAssertNil(phone.sas)
        XCTAssertTrue(phone.isLive)
        XCTAssertTrue(mac.takeConfirm(confirm))
        let frame = InputFrame.key(code: 0, down: true, flags: [])
        XCTAssertEqual(mac.open(try XCTUnwrap(phone.seal(frame))), frame)
    }

    func testReplayWindowAllowsAGapAndDropsDuplicates() {
        var window = ReplayWindow()
        XCTAssertTrue(window.accept(1))
        XCTAssertTrue(window.accept(3))
        XCTAssertTrue(window.accept(2))
        XCTAssertFalse(window.accept(2))
        XCTAssertFalse(window.accept(0))
        XCTAssertTrue(window.accept(80))
        XCTAssertFalse(window.accept(1))
    }

    func testHybridRoundTripAgreesOnSessionKeys() throws {
        try XCTSkipUnless(SecureChannel.platformOffersHybrid)
        let phone = SecureChannel(role: .phone, identity: "phone-1")
        let mac = SecureChannel(role: .mac, identity: "mac-1")
        XCTAssertTrue(phone.hybridAvailable)
        XCTAssertTrue(mac.hybridAvailable)

        let offer = phone.makeOffer()
        XCTAssertEqual(offer.bytes.first, PairingWire.version)
        XCTAssertEqual(offer.bytes[1] & PairingWire.flagSupportsHybrid, PairingWire.flagSupportsHybrid)
        XCTAssertEqual(offer.bytes[1] & PairingWire.flagUsesHybrid, PairingWire.flagUsesHybrid)
        let accept = try XCTUnwrap(mac.acceptOffer(offer, key: { _ in nil }))
        XCTAssertEqual(accept.bytes[1] & PairingWire.flagUsesHybrid, PairingWire.flagUsesHybrid)
        XCTAssertEqual(phone.takeAccept(accept, key: { _ in nil }), .needCode)
        let sas = try XCTUnwrap(phone.sas)
        XCTAssertTrue(mac.takeConfirm(try XCTUnwrap(phone.confirmSAS(sas))))

        XCTAssertEqual(phone.negotiated, .hybrid)
        XCTAssertEqual(mac.negotiated, .hybrid)
        XCTAssertEqual(phone.negotiationNote, PairingWire.hybridNote)
        XCTAssertEqual(mac.negotiationNote, PairingWire.hybridNote)
        XCTAssertEqual(phone.longTermToStore, mac.longTermToStore)
        XCTAssertTrue(phone.hasSameSessionKeys(as: mac))

        let move = InputFrame.move(dx: 1, dy: 2)
        XCTAssertEqual(mac.open(try XCTUnwrap(phone.seal(move))), move)
        let back = InputFrame.move(dx: -3, dy: 4)
        XCTAssertEqual(phone.open(try XCTUnwrap(mac.seal(back))), back)

        let chunks = BLEFramer.split(offer.bytes, chunkSize: 20)
        XCTAssertGreaterThan(chunks.count, 1)
        var framer = BLEFramer()
        var joined: Data?
        for chunk in chunks {
            joined = framer.append(chunk)
        }
        XCTAssertEqual(joined, offer.bytes)
    }

    func testClassicalFallbackWhenOneSideCannotDoHybrid() throws {
        let phone = SecureChannel(role: .phone, identity: "phone-1")
        let mac = SecureChannel(role: .mac, identity: "mac-1", hybridAvailable: false)
        let accept = try XCTUnwrap(mac.acceptOffer(phone.makeOffer(), key: { _ in nil }))
        XCTAssertEqual(accept.bytes[1] & PairingWire.flagUsesHybrid, 0)
        XCTAssertEqual(phone.takeAccept(accept, key: { _ in nil }), .needCode)
        let sas = try XCTUnwrap(phone.sas)
        XCTAssertTrue(mac.takeConfirm(try XCTUnwrap(phone.confirmSAS(sas))))
        XCTAssertEqual(phone.negotiated, .classical)
        XCTAssertEqual(mac.negotiated, .classical)
        XCTAssertEqual(phone.negotiationNote, PairingWire.fallbackNote)
        XCTAssertEqual(mac.negotiationNote, PairingWire.fallbackNote)
        XCTAssertEqual(phone.longTermToStore, mac.longTermToStore)
        XCTAssertTrue(phone.hasSameSessionKeys(as: mac))
        let move = InputFrame.move(dx: 8, dy: 0)
        XCTAssertEqual(mac.open(try XCTUnwrap(phone.seal(move))), move)

        let oldPhone = SecureChannel(role: .phone, identity: "phone-1", hybridAvailable: false)
        let newMac = SecureChannel(role: .mac, identity: "mac-1")
        let oldOffer = oldPhone.makeOffer()
        XCTAssertEqual(oldOffer.bytes[1] & PairingWire.flagSupportsHybrid, 0)
        let oldAccept = try XCTUnwrap(newMac.acceptOffer(oldOffer, key: { _ in nil }))
        XCTAssertEqual(oldPhone.takeAccept(oldAccept, key: { _ in nil }), .needCode)
        let oldSAS = try XCTUnwrap(oldPhone.sas)
        XCTAssertTrue(newMac.takeConfirm(try XCTUnwrap(oldPhone.confirmSAS(oldSAS))))
        XCTAssertEqual(oldPhone.negotiated, .classical)
        XCTAssertEqual(newMac.negotiated, .classical)
        XCTAssertEqual(oldPhone.negotiationNote, PairingWire.fallbackNote)
        XCTAssertEqual(newMac.negotiationNote, PairingWire.fallbackNote)
        XCTAssertTrue(oldPhone.hasSameSessionKeys(as: newMac))
    }

    func testDowngradeRefusedWhenBothSupportHybrid() throws {
        try XCTSkipUnless(SecureChannel.platformOffersHybrid)
        let phone = SecureChannel(role: .phone, identity: "phone-1")
        let classicalMac = SecureChannel(role: .mac, identity: "mac-1", hybridAvailable: false)
        let accept = try XCTUnwrap(classicalMac.acceptOffer(phone.makeOffer(), key: { _ in nil }))
        var forged = accept
        forged.bytes[1] |= PairingWire.flagSupportsHybrid
        XCTAssertEqual(forged.bytes[1] & PairingWire.flagUsesHybrid, 0)
        XCTAssertEqual(phone.takeAccept(forged, key: { _ in nil }), .failed)
        XCTAssertFalse(phone.isLive)
        XCTAssertNil(phone.sas)
        XCTAssertEqual(phone.negotiationNote, PairingWire.downgradeNote)

        let hybridMac = SecureChannel(role: .mac, identity: "mac-1")
        var classicalOffer = SecureChannel(role: .phone, identity: "phone-1", hybridAvailable: false).makeOffer()
        classicalOffer.bytes[1] |= PairingWire.flagSupportsHybrid
        XCTAssertEqual(classicalOffer.bytes[1] & PairingWire.flagUsesHybrid, 0)
        XCTAssertNil(hybridMac.acceptOffer(classicalOffer, key: { _ in nil }))
        XCTAssertNil(hybridMac.negotiated)
        XCTAssertEqual(hybridMac.negotiationNote, PairingWire.downgradeNote)
    }

    func testBLEFramerRoundTrip() {
        let payload = Data((0..<50).map { UInt8($0) })
        let chunks = BLEFramer.split(payload, chunkSize: 8)
        XCTAssertGreaterThan(chunks.count, 1)
        var framer = BLEFramer()
        var done: Data?
        for chunk in chunks {
            done = framer.append(chunk)
        }
        XCTAssertEqual(done, payload)
    }
}
