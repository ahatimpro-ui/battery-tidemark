import Foundation
import IOKit

public struct BatteryInfo: Equatable {
  public var percent: Int
  public var pluggedIn: Bool
  public var charging: Bool
  public var fullyCharged: Bool
  public var voltageMV: Int = 0
  public var amperageMA: Int = 0            // + charging, − discharging
  public var cycleCount: Int = 0
  public var designCapacity: Int = 0        // mAh
  public var fullChargeCapacity: Int = 0    // mAh (AppleRawMaxCapacity)
  public var adapterWatts: Int = 0
  public var systemInMW: Int = 0            // power drawn from the adapter
  public var systemLoadMW: Int = 0          // what the Mac itself uses
  public var minutesRemaining: Int? = nil
  public var temperature: Double? = nil     // °C
  /// A charger is physically attached, even while Battery Tidemark has switched its power off
  /// (macOS then reports `ExternalConnected = No`).
  public var adapterAttached: Bool = false
  /// The raw readings behind `adapterAttached`, for the helper log.
  public var adapterSignals: String = ""
  /// macOS is charging to 100% to recalibrate the battery gauge and ignores every charge limit until done
  /// (powerd's `com.apple.system.powersources.chargingtofulloverride` state).
  public var macCalibrating: Bool = false

  public init(percent: Int, pluggedIn: Bool, charging: Bool, fullyCharged: Bool) {
    self.percent = percent; self.pluggedIn = pluggedIn; self.charging = charging; self.fullyCharged = fullyCharged
  }

  /// Battery power in watts; positive = charging, negative = discharging.
  public var batteryWatts: Double { Double(voltageMV) * Double(amperageMA) / 1_000_000 }
}

public enum BatteryReader {
  public static func read() -> BatteryInfo? {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("AppleSmartBattery"))
    guard svc != 0 else { return nil }
    defer { IOObjectRelease(svc) }
    var props: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let d = props?.takeRetainedValue() as? [String: Any] else { return nil }

    func int(_ k: String, in dict: [String: Any] = d) -> Int? {
      (dict[k] as? NSNumber).map { Int(Int32(truncatingIfNeeded: $0.int64Value)) }
    }
    func bool(_ k: String) -> Bool { (d[k] as? NSNumber)?.boolValue ?? false }

    guard let pct = int("CurrentCapacity") else { return nil }
    var b = BatteryInfo(percent: min(max(pct, 0), 100), pluggedIn: bool("ExternalConnected"),
                        charging: bool("IsCharging"), fullyCharged: bool("FullyCharged"))
    b.adapterAttached = b.pluggedIn
    b.voltageMV = int("Voltage") ?? 0
    b.amperageMA = int("Amperage") ?? 0
    b.cycleCount = int("CycleCount") ?? 0
    let bd = d["BatteryData"] as? [String: Any] ?? [:]
    b.designCapacity = int("DesignCapacity") ?? int("DesignCapacity", in: bd) ?? 0
    b.fullChargeCapacity = int("AppleRawMaxCapacity") ?? int("AppleRawMaxCapacity", in: bd) ?? int("FullChargeCapacity", in: bd) ?? 0
    var family = 0
    if let a = d["AdapterDetails"] as? [String: Any] { b.adapterWatts = int("Watts", in: a) ?? 0; family = int("FamilyCode", in: a) ?? 0 }
    // Physical adapter presence, independent of whether power is flowing in.
    let rawExt = bool("AppleRawExternalConnected")
    let acw = SMC.read("AC-W").flatMap { $0.count == 1 ? Int(Int8(bitPattern: $0[0])) : nil }
    b.adapterAttached = b.pluggedIn || rawExt || b.adapterWatts > 0 || family != 0 || (acw ?? 0) > 0
    b.adapterSignals = "ext=\(b.pluggedIn) raw=\(rawExt) watts=\(b.adapterWatts) family=\(family) AC-W=\(acw.map(String.init) ?? "nil")"
    if let t = d["PowerTelemetryData"] as? [String: Any] {
      b.systemInMW = int("SystemPowerIn", in: t) ?? 0
      b.systemLoadMW = int("SystemLoad", in: t) ?? 0
    }
    if let m = int("TimeRemaining"), m > 0, m < 65535 { b.minutesRemaining = m }
    b.temperature = SMC.float("TB0T") ?? SMC.float("TB1T")
    b.macCalibrating = (DarwinNotify.state("com.apple.system.powersources.chargingtofulloverride") ?? 0) != 0
    return b
  }
}

/// Parses `pmset -g battlimit`, whose entries look like `chargeSocLimitSoc = 80;`.
/// "No battery level limits set" (or anything unparseable) gives an empty list.
public enum BattLimit {
  public static func registered(_ output: String) -> [Int] {
    output.split(separator: "\n").compactMap { line -> Int? in
      let t = line.trimmingCharacters(in: .whitespaces)
      guard t.hasPrefix("chargeSocLimitSoc") else { return nil }
      return Int(t.drop { !$0.isNumber }.prefix { $0.isNumber })
    }
  }

  /// macOS registers a new target at its next evaluation, within a minute or two, but only while the
  /// charger is connected. A mismatch is only worth reporting after this long on the charger with the same target.
  public static let applyGrace: TimeInterval = 180

  /// Whether the firmware should already be enforcing the target.
  /// - targetSetAt: when the target was last changed;
  /// - onACSince: since when macOS has reported the charger as connected, or nil while on battery.
  public static func overdue(targetSetAt: Date, onACSince: Date?, now: Date) -> Bool {
    guard let ac = onACSince else { return false }
    return now.timeIntervalSince(max(targetSetAt, ac)) > applyGrace
  }
}
