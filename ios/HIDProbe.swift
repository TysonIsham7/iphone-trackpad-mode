import CoreBluetooth
import Foundation

/// Tries to publish the Bluetooth HID service and records the exact system result.
final class HIDProbe: NSObject, CBPeripheralManagerDelegate {
    var onLog: ((String) -> Void)?
    private var manager: CBPeripheralManager?

    func start() {
        log("HID probe started. Service \(LinkConstants.hidService).")
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func stop() {
        manager?.stopAdvertising()
        manager?.removeAllServices()
        manager = nil
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        log("state=\(peripheral.state.rawValue) \(Self.describe(peripheral.state))")
        guard peripheral.state == .poweredOn else { return }
        let service = CBMutableService(type: CBUUID(string: LinkConstants.hidService), primary: true)
        log("add service \(LinkConstants.hidService)")
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error = error as NSError? {
            log("didAdd error domain=\(error.domain) code=\(error.code) \(error.localizedDescription)")
        } else {
            log("didAdd succeeded uuid=\(service.uuid.uuidString)")
        }
        log("startAdvertising \(LinkConstants.hidService)")
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: LinkConstants.hidService)],
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error = error as NSError? {
            log("advertising error domain=\(error.domain) code=\(error.code) \(error.localizedDescription)")
        } else {
            log("advertising started")
        }
    }

    private func log(_ line: String) {
        onLog?(line)
    }

    private static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .resetting: return "resetting"
        case .unsupported: return "unsupported"
        case .unauthorized: return "unauthorized"
        case .poweredOff: return "poweredOff"
        case .poweredOn: return "poweredOn"
        @unknown default: return "other"
        }
    }
}
