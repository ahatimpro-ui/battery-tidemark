import Foundation

/// What Battery Tidemark is doing, in a structured form. The helper runs as root, without the user's
/// language, so the app puts the phase into words itself (`PhaseText`). The helper also keeps writing
/// the English `summary`, for its log and for older versions of the app.
public enum Phase: Equatable {
  case disabled                                   // the limit is off: macOS manages charging
  case onBattery
  case charging(target: Int)
  case holding(percent: Int)                      // at the limit, running on the charger
  case sailing(percent: Int, resumeAt: Int)       // Sailing Mode: drifting down, charging resumes at `resumeAt`
  case notCharging
  case fullyCharged
  case discharging(target: Int)                   // Automatic Discharge
  case heatPaused(temperature: Int)
  case topUp(pluggedIn: Bool, heatPaused: Int?)   // heatPaused: the battery temperature while heat protection pauses it
  case calibrationDrain(target: Int)              // step 1 of 3
  case calibrationCharge(pluggedIn: Bool)         // step 2 of 3
  case calibrationHold(minutesLeft: Int)          // step 3 of 3
  case macCalibrating                             // macOS's own charge-to-full calibration
  case runOnBattery                               // the user's Run on Battery
  case runOnBatteryStopped(floor: Int)
  case waitingToSwitch(seconds: Int)              // adapter-switch cooldown
  case adapterPaused(until: Date)                 // adapter-switch lockout
  case noBattery
  case helperStopped
  /// Written by a newer helper: the app shows the English summary instead.
  case unknown
}

// Stored flat (`{"kind": "holding", "percent": 80}`) so that a kind this version doesn't know
// decodes as `.unknown` instead of making the whole status file unreadable.
extension Phase: Codable {
  private struct Wire: Codable {
    var kind: String
    var percent: Int?, target: Int?, resumeAt: Int?, temperature: Int?
    var pluggedIn: Bool?, minutes: Int?, seconds: Int?, until: Date?
    init(_ kind: String) { self.kind = kind }
  }

  public init(from decoder: Decoder) throws {
    guard let w = try? Wire(from: decoder) else { self = .unknown; return }
    switch w.kind {
    case "disabled": self = .disabled
    case "onBattery": self = .onBattery
    case "charging": self = w.target.map { .charging(target: $0) } ?? .unknown
    case "holding": self = w.percent.map { .holding(percent: $0) } ?? .unknown
    case "sailing":
      if let p = w.percent, let r = w.resumeAt { self = .sailing(percent: p, resumeAt: r) } else { self = .unknown }
    case "notCharging": self = .notCharging
    case "fullyCharged": self = .fullyCharged
    case "discharging": self = w.target.map { .discharging(target: $0) } ?? .unknown
    case "heatPaused": self = w.temperature.map { .heatPaused(temperature: $0) } ?? .unknown
    case "topUp": self = w.pluggedIn.map { .topUp(pluggedIn: $0, heatPaused: w.temperature) } ?? .unknown
    case "calibrationDrain": self = w.target.map { .calibrationDrain(target: $0) } ?? .unknown
    case "calibrationCharge": self = w.pluggedIn.map { .calibrationCharge(pluggedIn: $0) } ?? .unknown
    case "calibrationHold": self = w.minutes.map { .calibrationHold(minutesLeft: $0) } ?? .unknown
    case "macCalibrating": self = .macCalibrating
    case "runOnBattery": self = .runOnBattery
    case "runOnBatteryStopped": self = w.percent.map { .runOnBatteryStopped(floor: $0) } ?? .unknown
    case "waitingToSwitch": self = w.seconds.map { .waitingToSwitch(seconds: $0) } ?? .unknown
    case "adapterPaused": self = w.until.map { .adapterPaused(until: $0) } ?? .unknown
    case "noBattery": self = .noBattery
    case "helperStopped": self = .helperStopped
    default: self = .unknown
    }
  }

  public func encode(to encoder: Encoder) throws {
    var w: Wire
    switch self {
    case .disabled: w = Wire("disabled")
    case .onBattery: w = Wire("onBattery")
    case .charging(let t): w = Wire("charging"); w.target = t
    case .holding(let p): w = Wire("holding"); w.percent = p
    case .sailing(let p, let r): w = Wire("sailing"); w.percent = p; w.resumeAt = r
    case .notCharging: w = Wire("notCharging")
    case .fullyCharged: w = Wire("fullyCharged")
    case .discharging(let t): w = Wire("discharging"); w.target = t
    case .heatPaused(let t): w = Wire("heatPaused"); w.temperature = t
    case .topUp(let p, let t): w = Wire("topUp"); w.pluggedIn = p; w.temperature = t
    case .calibrationDrain(let t): w = Wire("calibrationDrain"); w.target = t
    case .calibrationCharge(let p): w = Wire("calibrationCharge"); w.pluggedIn = p
    case .calibrationHold(let m): w = Wire("calibrationHold"); w.minutes = m
    case .macCalibrating: w = Wire("macCalibrating")
    case .runOnBattery: w = Wire("runOnBattery")
    case .runOnBatteryStopped(let f): w = Wire("runOnBatteryStopped"); w.percent = f
    case .waitingToSwitch(let s): w = Wire("waitingToSwitch"); w.seconds = s
    case .adapterPaused(let u): w = Wire("adapterPaused"); w.until = u
    case .noBattery: w = Wire("noBattery")
    case .helperStopped: w = Wire("helperStopped")
    case .unknown: w = Wire("unknown")
    }
    try w.encode(to: encoder)
  }
}

/// Puts a phase into words. The keys are the English sentences, so English needs no table and
/// matches exactly what the helper has always written in `summary`.
public enum PhaseText {
  public static func english(_ p: Phase) -> String { text(p, .english) ?? "" }

  /// nil for `.unknown`: show the helper's own summary instead.
  public static func text(_ p: Phase, _ s: Strings) -> String? {
    let f = s.fmt
    switch p {
    case .disabled: return s("Paused: macOS manages charging")
    case .onBattery: return s("On battery")
    case .charging(let t): return s("Charging to %@", f.percent(t))
    case .holding(let p): return s("Holding at %@: running on the charger", f.percent(p))
    case .sailing(let p, let r): return s("Sailing at %@: charging resumes at %@", f.percent(p), f.percent(r))
    case .notCharging: return s("Not charging")
    case .fullyCharged: return s("Fully charged")
    case .discharging(let t): return s("Discharging to %@", f.percent(t))
    case .heatPaused(let t): return s("Charging paused (paused: battery %@)", f.celsius(Double(t)))
    case .topUp(true, nil): return s("Topping up to %@", f.percent(100))
    case .topUp(true, let t?): return s("Topping up to %@ (paused: battery %@)", f.percent(100), f.celsius(Double(t)))
    case .topUp(false, nil): return s("Top up: plug in the charger")
    case .topUp(false, let t?): return s("Top up: plug in the charger (paused: battery %@)", f.celsius(Double(t)))
    case .calibrationDrain(let t): return s("Calibrating 1/3: draining to %@", f.percent(t))
    case .calibrationCharge(true): return s("Calibrating 2/3: charging to %@", f.percent(100))
    case .calibrationCharge(false): return s("Calibrating 2/3: plug in the charger")
    case .calibrationHold(let m): return s("Calibrating 3/3: holding at %@ (%@ left)", f.percent(100), f.minutes(m))
    case .macCalibrating: return s("macOS is calibrating the battery: it charges to %@ and ignores limits until done", f.percent(100))
    case .runOnBattery: return s("Running on battery (manual)")
    case .runOnBatteryStopped(let fl): return s("Run on battery: stopped at %@", f.percent(fl))
    case .waitingToSwitch(let sec): return s("Waiting %@ before switching the adapter", f.seconds(sec))
    case .adapterPaused(let u): return s("Adapter control paused until %@: the charger state kept changing", f.time(u))
    case .noBattery: return s("No battery found")
    case .helperStopped: return s("Helper stopped")
    case .unknown: return nil
    }
  }
}
