import CoreBluetooth
import Foundation

/// Mac as the GATT central. Writes are without response, at the largest size the stack reports.
final class MacCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onFrame: ((String, InputFrame) -> Void)?
    var onNote: ((String) -> Void)?

    private var manager: CBCentralManager?
    private var peripherals: [String: CBPeripheral] = [:]
    private var writes: [String: CBCharacteristic] = [:]
    private var framers: [String: BLEFramer] = [:]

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
        guard central.state == .poweredOn else {
            onNote?("Bluetooth \(central.state.rawValue)")
            return
        }
        onNote?("Bluetooth scanning")
        central.scanForPeripherals(
            withServices: [CBUUID(string: LinkConstants.bleService)],
            options: nil
        )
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
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([CBUUID(string: LinkConstants.bleService)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        onNote?("Bluetooth connect failed")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: LinkConstants.bleService) }) else {
            return
        }
        peripheral.discoverCharacteristics(
            [
                CBUUID(string: LinkConstants.blePhoneToMac),
                CBUUID(string: LinkConstants.bleMacToPhone),
            ],
            for: service
        )
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let id = peripheral.identifier.uuidString
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == CBUUID(string: LinkConstants.bleMacToPhone) {
                writes[id] = characteristic
            }
            if characteristic.uuid == CBUUID(string: LinkConstants.blePhoneToMac) {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        onNote?("Bluetooth connected")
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
}
