import Foundation
import FanCoolCore

func runSensorMappingChecks() -> Int {
    var checks = 0
    func expect(_ condition: Bool, _ name: String) {
        guard condition else { fputs("FAIL: \(name)\n", stderr); exit(1) }
        checks += 1
    }
    let chip = "Apple M3 Max"
    // Representative measured key/value pairs from the public M3 Max reports;
    // these are temperature readings, not a claim of per-core identity.
    let probes: [(String, Double, String)] = [
        ("Te04", 37, "CPU"), ("Te05", 42, "CPU"), ("Te0K", 37, "CPU"), ("Te0L", 41, "CPU"),
        ("Tp04", 42, "CPU"), ("Tp0C", 42, "CPU"), ("Tp0c", 67, "CPU"), ("Tp1Q", 45, "CPU"),
        ("Tg04", 35, "GPU"), ("Tg0C", 35, "GPU"), ("Tg1s", 35, "GPU"), ("Tg3y", 40, "GPU"),
        ("Tf04", 40, "芯片"), ("Tf14", 36, "芯片")
    ]
    for (key, value, group) in probes {
        let reading = SensorCatalog.reading(key: key, chip: chip, value: value)
        expect(reading?.group == group && reading?.name.contains("测点") == true && reading?.name.contains(key) == true,
               "M3 Max maps measured \(key) into \(group) with its register identity")
        expect(reading?.controlEligible == false, "unverified M3 probe \(key) remains display-only")
    }
    expect(SensorCatalog.controlKeys(chip: chip) == ["TCMb", "TCMz"], "M3 discovery does not expand the control-temperature whitelist")
    for key in ["TCMb", "TCMz"] {
        expect(SensorCatalog.reading(key: key, chip: chip, value: 55)?.isChip == true, "M3 retains trusted firmware aggregate \(key)")
    }
    for unknown in ["TpZZ", "TeZZ", "TgZZ", "TCHP", "TCDX", "Tf00", "Tg1S", "Tp1h"] {
        expect(SensorCatalog.describe(unknown, chip: chip).group == "其他" && !SensorCatalog.controlKeys(chip: chip).contains(unknown),
               "M3 never guesses location or reuses M2 identity for \(unknown)")
    }
    for otherChip in ["Apple M1 Max", "Apple M2 Pro", "Apple M4 Max", "Apple M30 Max"] {
        expect(SensorCatalog.describe("Tf14", chip: otherChip).group == "其他", "M3 map cannot leak into \(otherChip)")
    }
    let candidates = SensorCatalog.candidates(chip: chip, enumerated: ["Tg0C", "TXXX", "Tbad", "PSTR"]) { key in
        if key == "Tg0C" || key == "TXXX" || key == "PSTR" { return ("flt ", 4) }
        if key == "Tbad" { return ("ch8*", 4) }
        return nil
    }
    expect(candidates.contains("Tg0C") && candidates.contains("Tp04"), "mapped probes survive enumeration gaps and transient missing metadata")
    expect(candidates.contains("TXXX") && candidates.contains("PSTR") && !candidates.contains("Tbad"), "numeric discovery retains unknown display probes and rejects text registers")
    for invalid in [0.0, -8.75, Double.nan, Double.infinity, 130] {
        expect(SensorCatalog.reading(key: "Tg0C", chip: chip, value: invalid) == nil, "sleeping or invalid GPU value \(invalid) is hidden")
    }
    let awake = candidates.compactMap { SensorCatalog.reading(key: $0, chip: chip, value: $0 == "Tg0C" ? 54.5 : .nan) }
    expect(awake.count == 1 && awake.first?.group == "GPU" && awake.first?.value == 54.5,
           "the same cached candidate reappears after a sleeping GPU returns a valid reading")
    let m2 = SensorCatalog.candidates(chip: "Apple M2 Pro", enumerated: ["Tg0f"]) { _ in ("flt ", 4) }
    expect(m2.contains("Tg0f") && SensorCatalog.reading(key: "Tg0f", chip: "Apple M2 Pro", value: 60)?.isChip == true,
           "existing M2 GPU control membership is preserved")
    expect(!SensorCatalog.supportsReading(key: "Tg0C", type: "flt", size: 2), "truncated float metadata is rejected")
    expect(SensorCatalog.supportsReading(key: "Tg0C", type: "sp78", size: 2), "fixed-point temperature metadata remains readable")
    return checks
}
