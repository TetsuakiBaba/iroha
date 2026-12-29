// HID として接続中の BLE キーボードに、アプリから Core Bluetooth で触れるかを確かめる（読むだけ。書き込みはしない）。
// 1. retrieveConnectedPeripherals で、システムが接続している機器を取り出せるか（HID 0x1812・電池 0x180F・機器情報 0x180A で引く）
// 2. connect して、どのサービスが見えるか（HID のサービスは隠されるか、ほかのサービスは見えるか）
// 3. 電池の残量・機器情報の文字列を読めるか
import CoreBluetooth
import Foundation

let hid = CBUUID(string: "1812")
let battery = CBUUID(string: "180F")
let deviceInfo = CBUUID(string: "180A")
let readable: Set<CBUUID> = [CBUUID(string: "2A19"), CBUUID(string: "2A29"), CBUUID(string: "2A24"),
                             CBUUID(string: "2A26"), CBUUID(string: "2A50")]

func log(_ s: String) {
    let t = String(format: "%.3f", Date().timeIntervalSince(started))
    print("[\(t)] \(s)")
    fflush(stdout)
}
let started = Date()

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var central: CBCentralManager!
    var peripherals: [CBPeripheral] = []
    var pendingReads = 0

    override init() {
        super.init()
        log("authorization: \(CBManager.authorization.rawValue) (0=未決定 1=制限 2=拒否 3=許可)")
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log("state: \(central.state.rawValue) (5=poweredOn 3=unauthorized)")
        guard central.state == .poweredOn else { return }
        for (name, uuids) in [("HID 1812", [hid]), ("電池 180F", [battery]), ("機器情報 180A", [deviceInfo])] {
            let found = central.retrieveConnectedPeripherals(withServices: uuids)
            log("retrieveConnectedPeripherals(\(name)): \(found.map { "\($0.name ?? "?") \($0.identifier)" })")
            for p in found where !peripherals.contains(where: { $0.identifier == p.identifier }) {
                peripherals.append(p)
            }
        }
        for p in peripherals {
            p.delegate = self
            log("connect \(p.name ?? "?")")
            central.connect(p)
        }
        if peripherals.isEmpty { log("接続中の機器なし"); exit(0) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("didConnect \(peripheral.name ?? "?")")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        log("didFailToConnect \(peripheral.name ?? "?"): \(String(describing: error))")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { log("discoverServices error: \(error)") }
        let services = peripheral.services ?? []
        log("\(peripheral.name ?? "?") のサービス \(services.count) 個: \(services.map { $0.uuid.uuidString })")
        log("  HID 0x1812 が見えるか: \(services.contains { $0.uuid == hid })")
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { log("discoverCharacteristics \(service.uuid) error: \(error)") }
        for c in service.characteristics ?? [] {
            var props: [String] = []
            if c.properties.contains(.read) { props.append("read") }
            if c.properties.contains(.write) { props.append("write") }
            if c.properties.contains(.writeWithoutResponse) { props.append("writeNoResp") }
            if c.properties.contains(.notify) { props.append("notify") }
            if c.properties.contains(.indicate) { props.append("indicate") }
            log("  \(service.uuid.uuidString) / \(c.uuid.uuidString) [\(props.joined(separator: ","))]")
            if readable.contains(c.uuid) && c.properties.contains(.read) {
                pendingReads += 1
                peripheral.readValue(for: c)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        pendingReads -= 1
        if let error { log("  read \(c.uuid) error: \(error)"); return }
        let data = c.value ?? Data()
        let text = String(data: data, encoding: .utf8).map { $0.filter { !$0.isASCII || $0.isLetter || $0.isNumber || $0 == " " || $0 == "." || $0 == "-" } } ?? ""
        log("  read \(c.uuid.uuidString) = \(data.map { String(format: "%02x", $0) }.joined()) \(text)")
    }
}

let probe = Probe()
DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
    log("終了（20 秒）")
    for p in probe.peripherals { probe.central.cancelPeripheralConnection(p) }
    exit(0)
}
RunLoop.main.run()
