import CoreBluetooth
import Foundation

/// Mac as the GATT central. Writes are without response, at the largest size the stack reports.
/// When the phone backgrounds or republishes its service, bluetoothd invalidates that GATT
/// database. This central rediscovers it, and reconnects if the ACL link drops.
final class MacCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onFrame: ((String, InputFrame) -> Void)?
    var onNote: ((String) -> Void)?
    /// Peripheral UUID of a phone whose link dropped. The helper clears that peer's channel.
    var onPeerLost: ((String) -> Void)?

    private let serviceUUID = CBUUID(string: LinkConstants.bleService)
    private let phoneToMac = CBUUID(string: LinkConstants.blePhoneToMac)
    private let macToPhone = CBUUID(string: LinkConstants.bleMacToPhone)

    private var manager: CBCentralManager?
    private var peripherals: [String: CBPeripheral] = [:]
    private var writes: [String: CBCharacteristic] = [:]
    private var framers: [String: BLEFramer] = [:]
    private var link = BLECentralMachine()
    private var backoffTimers: [String: DispatchWorkItem] = [:]
    private var backoffGeneration: [String: Int] = [:]

    func start() {
        if manager == nil {
            manager = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func send(_ frame: InputFrame, to peer: String) {
        guard let data = frame.encode(), let peripheral = peripherals[peer], let characteristic = writes[peer] else {
            return
        }
        let limit = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        for chunk in BLEFramer.split(data, chunkSize: limit) {
            peripheral.writeValue(chunk, for: characteristic, type: .withoutResponse)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            restorePeripherals(central)
            apply(link.handle(.poweredOn))
        } else {
            apply(link.handle(.radioOff))
            onNote?(Self.radioNote(central.state))
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier.uuidString
        peripherals[id] = peripheral
        peripheral.delegate = self
        apply(link.handle(.discovered(id)))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripherals[peripheral.identifier.uuidString] = peripheral
        peripheral.delegate = self
        apply(link.handle(.connected(peripheral.identifier.uuidString)))
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        apply(link.handle(.connectFailed(peripheral.identifier.uuidString)))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier.uuidString
        peripherals[id] = peripheral
        peripheral.delegate = self
        apply(link.handle(.disconnected(id)))
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard invalidatedServices.contains(where: { $0.uuid == serviceUUID }) else { return }
        apply(link.handle(.serviceInvalidated(peripheral.identifier.uuidString)))
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let id = peripheral.identifier.uuidString
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            apply(link.handle(.servicesMissing(id)))
            return
        }
        peripheral.discoverCharacteristics([phoneToMac, macToPhone], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let id = peripheral.identifier.uuidString
        guard error == nil, service.uuid == serviceUUID else {
            apply(link.handle(.servicesMissing(id)))
            return
        }
        var found = false
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == macToPhone {
                writes[id] = characteristic
                found = true
            }
            if characteristic.uuid == phoneToMac {
                peripheral.setNotifyValue(true, for: characteristic)
                found = true
            }
        }
        if found {
            apply(link.handle(.linkReady(id)))
        } else {
            apply(link.handle(.servicesMissing(id)))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value else { return }
        let id = peripheral.identifier.uuidString
        var framer = framers[id] ?? BLEFramer()
        if let message = framer.append(value), let frame = InputFrame.decode(message) {
            onFrame?(id, frame)
        }
        framers[id] = framer
    }

    private func restorePeripherals(_ central: CBCentralManager) {
        let ids = peripherals.keys.compactMap(UUID.init)
        guard !ids.isEmpty else { return }
        for peripheral in central.retrievePeripherals(withIdentifiers: ids) {
            let id = peripheral.identifier.uuidString
            peripherals[id] = peripheral
            peripheral.delegate = self
        }
    }

    private func apply(_ actions: [BLECentralAction]) {
        for action in actions {
            switch action {
            case .restartScan:
                startScan(restart: true)
            case .scan:
                startScan(restart: false)
            case .connect(let id):
                guard let manager, manager.state == .poweredOn, let peripheral = peripherals[id] else { continue }
                peripheral.delegate = self
                manager.connect(peripheral, options: nil)
            case .rediscover(let id):
                peripherals[id]?.discoverServices([serviceUUID])
            case .clearPipe(let id):
                writes[id] = nil
                framers[id] = nil
            case .dropPeer(let id):
                onPeerLost?(id)
            case .note(let note):
                onNote?(note.menuText)
            case .scheduleBackoff(let id, let delayMs):
                scheduleBackoff(id, delayMs: delayMs)
            case .cancelBackoff(let id):
                cancelBackoff(id)
            }
        }
    }

    private func startScan(restart: Bool) {
        guard let manager, manager.state == .poweredOn else { return }
        if restart || !manager.isScanning {
            if restart {
                manager.stopScan()
            }
            manager.scanForPeripherals(withServices: [serviceUUID], options: nil)
        }
    }

    private func scheduleBackoff(_ id: String, delayMs: Int) {
        backoffTimers[id]?.cancel()
        backoffTimers[id] = nil
        let generation = (backoffGeneration[id] ?? 0) + 1
        backoffGeneration[id] = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.backoffGeneration[id] == generation else { return }
            self.backoffTimers[id] = nil
            self.apply(self.link.handle(.backoffFired(id)))
        }
        backoffTimers[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
    }

    private func cancelBackoff(_ id: String) {
        backoffGeneration[id, default: 0] += 1
        backoffTimers[id]?.cancel()
        backoffTimers[id] = nil
    }

    private static func radioNote(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOff: return "Bluetooth off"
        case .resetting: return "Bluetooth resetting"
        case .unauthorized: return "Bluetooth not authorized"
        case .unsupported: return "Bluetooth unsupported"
        default: return "Bluetooth unavailable"
        }
    }
}
