import CoreBluetooth
import Foundation

/// Phone as a GATT peripheral. The Mac is the central. This is not HID.
final class PhonePeripheral: NSObject, InputLink, CBPeripheralManagerDelegate {
    let choice: LinkChoice = .bluetooth
    var onFrame: ((InputFrame) -> Void)?
    var onState: ((LinkState) -> Void)?

    /// The GATT database was replaced. The session should send hello again once a Mac subscribes.
    var onServiceReset: (() -> Void)?

    private var manager: CBPeripheralManager?
    private var notify: CBMutableCharacteristic?
    private var framer = BLEFramer()
    private var queue: [Data] = []
    private var chunkSize = 180
    private var subscribed = false

    func start() {
        if manager == nil {
            manager = CBPeripheralManager(delegate: self, queue: .main)
        }
        onState?(.searching)
    }

    func stop() {
        manager?.stopAdvertising()
        manager?.removeAllServices()
        subscribed = false
        queue.removeAll()
        framer = BLEFramer()
        onState?(.idle)
    }

    /// Put the service back on the air. iOS drops advertising while the app is backgrounded.
    func republish() {
        guard let manager, manager.state == .poweredOn else { return }
        publish(manager)
    }

    func send(_ frame: InputFrame) {
        guard let data = frame.encode() else { return }
        queue.append(data)
        flush()
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else {
            subscribed = false
            onState?(.failed("Bluetooth is \(Self.describe(peripheral.state))."))
            return
        }
        publish(peripheral)
    }

    private func publish(_ peripheral: CBPeripheralManager) {
        subscribed = false
        queue.removeAll()
        framer = BLEFramer()
        chunkSize = 180
        onServiceReset?()
        let inbound = CBMutableCharacteristic(
            type: CBUUID(string: LinkConstants.bleMacToPhone),
            properties: [.writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        let outbound = CBMutableCharacteristic(
            type: CBUUID(string: LinkConstants.blePhoneToMac),
            properties: [.notify],
            value: nil,
            permissions: [.readable]
        )
        notify = outbound
        let service = CBMutableService(type: CBUUID(string: LinkConstants.bleService), primary: true)
        service.characteristics = [inbound, outbound]
        peripheral.stopAdvertising()
        peripheral.removeAllServices()
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            onState?(.failed(error.localizedDescription))
            return
        }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: LinkConstants.bleService)],
            CBAdvertisementDataLocalNameKey: "Trackpad",
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error {
            onState?(.failed(error.localizedDescription))
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didSubscribeTo characteristic: CBCharacteristic
    ) {
        subscribed = true
        framer = BLEFramer()
        onState?(.ready)
        flush()
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        subscribed = false
        queue.removeAll()
        framer = BLEFramer()
        onState?(.failed("The Mac disconnected."))
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            guard let value = request.value else { continue }
            guard let message = framer.append(value), let frame = InputFrame.decode(message) else { continue }
            onFrame?(frame)
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        flush()
    }

    private func flush() {
        guard subscribed, let notify else { return }
        while let data = queue.first {
            let chunks = BLEFramer.split(data, chunkSize: chunkSize)
            var sent = 0
            for chunk in chunks {
                if manager?.updateValue(chunk, for: notify, onSubscribedCentrals: nil) == true {
                    sent += 1
                } else {
                    break
                }
            }
            if sent == chunks.count {
                queue.removeFirst()
                continue
            }
            if sent == 0, chunkSize > 20 {
                chunkSize = 20
                continue
            }
            return
        }
    }

    private static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOff: return "off"
        case .unauthorized: return "not authorized"
        case .unsupported: return "unsupported"
        case .resetting: return "resetting"
        default: return "unavailable (\(state.rawValue))"
        }
    }
}
