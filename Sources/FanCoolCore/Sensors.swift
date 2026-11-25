import Foundation
import SMCBridge

public enum SensorKind: String, Codable, CaseIterable, Sendable {
    case temperature = "温度", power = "功率", voltage = "电压", current = "电流"
    public var unit: String {
        switch self { case .temperature: return "°C"; case .power: return "W"; case .voltage: return "V"; case .current: return "A" }
    }
    public func accepts(_ value: Double) -> Bool {
        guard value.isFinite else { return false }
        switch self {
        case .temperature: return value > 0 && value < 130
        case .power: return value >= 0 && value < 2000
        case .voltage: return value >= 0 && value < 100
        case .current: return abs(value) < 1000
        }
    }
}

public struct SensorReading: Identifiable, Codable, Sendable {
    public let key: String
    public let name: String
    public let group: String
    public let kind: SensorKind
    public let value: Double
    public let controlEligible: Bool
    public var id: String { key }
    public var isChip: Bool { kind == .temperature && controlEligible }
    public init(key: String, name: String, group: String, kind: SensorKind, value: Double, controlEligible: Bool = false) {
        self.key = key; self.name = name; self.group = group; self.kind = kind; self.value = value
        self.controlEligible = controlEligible
    }
}

public enum SensorCatalog {
    // Literal, case-sensitive M3 keys. These describe thermal zones, not core
    // numbers. Sources and display-only status: docs/sensor-mapping.md.
    private static let m3Efficiency = ["Te04", "Te05", "Te06", "Te0K", "Te0L", "Te0M", "Te0P", "Te0Q", "Te0S", "Te0T"]
    private static let m3Performance = [
        "Tp04", "Tp05", "Tp06", "Tp0C", "Tp0D", "Tp0E", "Tp0K", "Tp0L", "Tp0M",
        "Tp0R", "Tp0S", "Tp0T", "Tp0U", "Tp0V", "Tp0W", "Tp0a", "Tp0b", "Tp0c",
        "Tp0g", "Tp0h", "Tp0i", "Tp0m", "Tp0n", "Tp0o", "Tp0u", "Tp0v", "Tp0w",
        "Tp0y", "Tp0z", "Tp10", "Tp16", "Tp17", "Tp18", "Tp1E", "Tp1F", "Tp1G",
        "Tp1I", "Tp1J", "Tp1K", "Tp1Q", "Tp1R", "Tp1S"
    ]
    private static let m3GPU = [
        "Tg00", "Tg01", "Tg04", "Tg05", "Tg0C", "Tg0D", "Tg0K", "Tg0L", "Tg0y", "Tg0z",
        "Tg16", "Tg17", "Tg1E", "Tg1F", "Tg1s", "Tg1t", "Tg1x", "Tg1y", "Tg21", "Tg22",
        "Tg29", "Tg2A", "Tg2H", "Tg2I", "Tg33", "Tg34", "Tg3B", "Tg3C", "Tg3J", "Tg3K", "Tg3x", "Tg3y"
    ]
    // Public sources disagree about the physical location of Tf probes.
    // Keep their identity visible without assigning them to CPU or GPU.
    private static let m3SoC = [
        "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E", "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E",
        "Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A", "Tf9F", "TfA0"
    ]
    public static func probeKeys(chip: String) -> Set<String> {
        var keys = controlKeys(chip: chip)
        if ControlAvailability.appleSiliconGeneration(chip: chip) == 3 {
            keys.formUnion(m3Efficiency + m3Performance + m3GPU + m3SoC)
        }
        return keys
    }
    /// Cache candidates by format, never by an initial value (a sleeping GPU
    /// may report zero/negative/NaN and later return a valid temperature).
    public static func supportsReading(key: String, type: String, size: Int) -> Bool {
        guard kind(for: key) != nil else { return false }
        let type = type.trimmingCharacters(in: .whitespaces)
        guard type == "flt" || type.hasPrefix("sp") || type.hasPrefix("fp"), size > 0, size <= 32 else { return false }
        return SMCCodec.decode(type: type, bytes: [UInt8](repeating: 0, count: size)) != nil
    }
    public static func candidates(chip: String, enumerated: Set<String>,
                                  metadata: (String) -> (type: String, size: Int)?) -> [String] {
        let mapped = probeKeys(chip: chip)
        return mapped.union(enumerated).filter { key in
            guard let format = metadata(key) else { return mapped.contains(key) }
            return supportsReading(key: key, type: format.type, size: format.size)
        }.sorted()
    }
    public static func reading(key: String, chip: String, value: Double) -> SensorReading? {
        guard let kind = kind(for: key), kind.accepts(value) else { return nil }
        let description = describe(key, chip: chip)
        return .init(key: key, name: description.name, group: description.group, kind: kind, value: value,
                     controlEligible: controlKeys(chip: chip).contains(key))
    }
    public static func controlKeys(chip: String) -> Set<String> {
        if ControlAvailability.appleSiliconGeneration(chip: chip) == 2 {
            return Set(["TCMb", "TCMz", "Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j", "Tg0f", "Tg0j"])
        }
        if ControlAvailability.appleSiliconGeneration(chip: chip) == 1 {
            return Set(["TCMb", "TCMz", "Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b", "Tg05", "Tg0D", "Tg0L", "Tg0T"])
        }
        if chip.hasPrefix("Apple") { return ["TCMb", "TCMz"] }
        return ["TC0D", "TC0F", "TC0P", "TCAD", "TG0D", "TG0P", "TCGC"]
    }
    public static func kind(for key: String) -> SensorKind? {
        switch key.first { case "T": return .temperature; case "P": return .power; case "V": return .voltage; case "I": return .current; default: return nil }
    }
    public static func describe(_ key: String, chip: String) -> (name: String, group: String) {
        if key == "TCMz" { return ("CPU 固件最高温", "CPU") }
        if key == "TCMb" { return ("CPU 固件汇总温度", "CPU") }
        if ControlAvailability.appleSiliconGeneration(chip: chip) == 3 {
            if m3Efficiency.contains(key) { return ("CPU 能效区温度测点 · \(key)", "CPU") }
            if m3Performance.contains(key) { return ("CPU 性能区温度测点 · \(key)", "CPU") }
            if m3GPU.contains(key) { return ("GPU 温度测点 · \(key)", "GPU") }
            if m3SoC.contains(key) { return ("SoC 温度测点 · \(key)", "芯片") }
        }
        if ControlAvailability.appleSiliconGeneration(chip: chip) == 2 {
            let efficiency = ["Tp1h", "Tp1t", "Tp1p", "Tp1l"]
            let performance = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"]
            if let index = efficiency.firstIndex(of: key) { return ("CPU 能效区温度测点 \(index + 1)", "CPU") }
            if let index = performance.firstIndex(of: key) { return ("CPU 性能区温度测点 \(index + 1)", "CPU") }
            if let index = ["Tg0f", "Tg0j"].firstIndex(of: key) { return ("GPU 温度测点 \(index + 1)", "GPU") }
        }
        if controlKeys(chip: chip).contains(key) {
            return key.hasPrefix("Tg") || key.hasPrefix("TG") || key == "TCGC" ? ("已映射 GPU 温度", "GPU") : ("已映射 CPU 温度", "CPU")
        }
        if key.hasPrefix("TB") || key.hasPrefix("Tb") { return ("电池温度传感器", "电池") }
        if key.hasPrefix("TH") { return ("存储温度传感器", "存储") }
        if key.hasPrefix("Tm") { return ("内存/主板温度", "系统") }
        if key.hasPrefix("TA") { return ("环境温度传感器", "系统") }
        if key == "PSTR" { return ("整机输入功率", "系统") }
        if key == "PCPC" { return ("CPU 功率", "CPU") }
        if key == "PG0C" { return ("GPU 功率", "GPU") }
        return ("\(kind(for: key)?.rawValue ?? "SMC")传感器", "其他")
    }
}

public enum FanSpeed {
    public static func percent(rpm: Double, maximum: Double?) -> Double? {
        guard rpm.isFinite, rpm >= 0, let maximum, maximum.isFinite, maximum > 0 else { return nil }
        return min(100, max(0, rpm / maximum * 100))
    }
    public static func minimumPercent(for fans: [FanReading]) -> Double {
        fans.filter(\.controllable).compactMap { fan in
            fan.minimum.flatMap { percent(rpm: $0, maximum: fan.maximum) }
        }.max().map { ceil($0) } ?? 26
    }
    public static func rpm(percent: Double, fan: FanReading) throws -> Double {
        guard fan.controllable, percent.isFinite, percent >= 0, percent <= 100 else { throw FanCoolError.invalidSpeed }
        let requested = (fan.maximum! * percent / 100).rounded()
        guard requested >= fan.minimum! - 1 else { throw FanCoolError.invalidSpeed }
        return min(fan.maximum!, max(fan.minimum!, requested))
    }
}

public enum ControllerConflict {
    public static func current() -> String? {
        var buffer = [CChar](repeating: 0, count: 128)
        return mf_conflicting_controller(&buffer, buffer.count) != 0 ? String(cString: buffer) : nil
    }
}
