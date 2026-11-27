import Foundation

/// What the helper should ask macOS's built-in charge limiter to do.
public enum NativeTarget: Equatable, CustomStringConvertible {
  case system          // hand back the user's own System Settings values
  case off             // no limit (charge to 100%)
  case limit(Int)      // stop charging at N%
  public var description: String {
    switch self { case .system: return "system"; case .off: return "off"; case .limit(let n): return "limit \(n)" }
  }
}

public enum Mode: String, Codable { case normal, topUp, calibrateDischarge, calibrateCharge, calibrateHold }

public enum CutReason: Equatable { case aboveLimit, fallback, manual, calibration }

public struct PolicyState: Equatable {
  public var mode: Mode = .normal
  public var holdUntil: Date? = nil
  public var cut: CutReason? = nil
  public var heatPaused = false
  public var heatPauseLevel: Int? = nil
  public var overLimitSince: Date? = nil
  public var lastCommandID: String? = nil
  public init() {}
}

public struct Decision: Equatable {
  public var native: NativeTarget
  public var adapterCut: Bool
  public var led: LEDMode
  public var summary: String
}

public enum Policy {
  /// The adapter is never cut at or below this level.
  public static let safetyFloor = 10
  public static let calibrationLow = 15
  public static let calibrationHold: TimeInterval = 3600
  /// Commands older than this are ignored (stops a stale command re-running after a reboot).
  public static let commandTTL: TimeInterval = 120
  /// How long macOS may keep charging past the limit before Plateau takes over with the adapter.
  public static let fallbackGrace: TimeInterval = 180

  public static func step(config raw: Config, battery b: BatteryInfo, state s: inout PolicyState, now: Date = Date()) -> Decision {
    let c = raw.sanitized()

    // 1. One-shot commands from the app.
    if let id = c.commandID, id != s.lastCommandID {
      s.lastCommandID = id
      if let at = c.commandAt, now.timeIntervalSince(at) < commandTTL, now.timeIntervalSince(at) > -commandTTL {
        switch c.command {
        case "topup": s.mode = .topUp
        case "calibrate": s.mode = .calibrateDischarge
        case "cancel": s.mode = .normal; s.holdUntil = nil
        default: break
        }
      }
    }

    // 2. Switched off: give charging back to macOS.
    guard c.enabled else {
      let keep = s.lastCommandID; s = PolicyState(); s.lastCommandID = keep
      return Decision(native: .system, adapterCut: false, led: .system, summary: "Paused: macOS manages charging")
    }

    // 3. Heat protection, with 2 °C of hysteresis.
    if c.heatProtection, let t = b.temperature {
      if !s.heatPaused && t >= c.heatThreshold { s.heatPaused = true; s.heatPauseLevel = b.percent }
      else if s.heatPaused && t <= c.heatThreshold - 2 { s.heatPaused = false; s.heatPauseLevel = nil }
    } else { s.heatPaused = false; s.heatPauseLevel = nil }

    let canCut = b.pluggedIn && b.percent > safetyFloor
    func led(cut: Bool) -> LEDMode {
      guard c.magsafeLED, b.pluggedIn else { return .system }
      if cut { return .off }
      return b.charging ? .orange : .green
    }
    func heatAdjusted(_ t: NativeTarget) -> NativeTarget {
      guard s.heatPaused else { return t }
      let level = max(s.heatPauseLevel ?? b.percent, 20)
      if case .limit(let n) = t, n <= level { return t }
      return .limit(min(level, 100))
    }
    let hot = s.heatPaused ? " (paused: battery \(Int((b.temperature ?? 0).rounded())) °C)" : ""

    // 4. Special modes.
    switch s.mode {
    case .topUp:
      if b.fullyCharged || b.percent >= 100 { s.mode = .normal; break }
      s.cut = nil
      return Decision(native: heatAdjusted(.off), adapterCut: false, led: led(cut: false),
                      summary: (b.pluggedIn ? "Topping up to 100%" : "Top up: plug in the charger") + hot)
    case .calibrateDischarge:
      if b.percent <= calibrationLow { s.mode = .calibrateCharge; fallthrough }
      let cut = canCut
      s.cut = cut ? .calibration : nil
      return Decision(native: .off, adapterCut: cut, led: led(cut: cut),
                      summary: "Calibrating 1/3: draining to \(calibrationLow)%")
    case .calibrateCharge:
      if b.fullyCharged || b.percent >= 100 { s.mode = .calibrateHold; s.holdUntil = now.addingTimeInterval(calibrationHold) }
      else {
        s.cut = nil
        return Decision(native: .off, adapterCut: false, led: led(cut: false),
                        summary: b.pluggedIn ? "Calibrating 2/3: charging to 100%" : "Calibrating 2/3: plug in the charger")
      }
      fallthrough
    case .calibrateHold:
      let until = s.holdUntil ?? now
      if now >= until { s.mode = .normal; s.holdUntil = nil; break }
      s.cut = nil
      let mins = Int((until.timeIntervalSince(now) / 60).rounded(.up))
      return Decision(native: .off, adapterCut: false, led: led(cut: false),
                      summary: "Calibrating 3/3: holding at 100% (\(mins) min left)")
    case .normal: break
    }

    // 5. Normal limiting.
    let L = c.limit
    let native = heatAdjusted(L >= 100 ? .off : .limit(L))

    if c.forceDischarge {
      let cut = canCut
      s.cut = cut ? .manual : nil
      return Decision(native: native, adapterCut: cut, led: led(cut: cut),
                      summary: cut ? "Running on battery (manual)" : (b.pluggedIn ? "Run on battery: stopped at \(safetyFloor)%" : "On battery"))
    }

    // Track how long macOS has been charging past the limit.
    if b.pluggedIn && b.charging && L < 100 && b.percent > L { s.overLimitSince = s.overLimitSince ?? now }
    else { s.overLimitSince = nil }
    let nativeIgnored = s.overLimitSince.map { now.timeIntervalSince($0) >= fallbackGrace } ?? false

    // Hold the adapter cut with hysteresis; otherwise decide whether to start.
    if !canCut || L >= 100 { s.cut = nil }
    switch s.cut {
    case .aboveLimit?: if b.percent <= L { s.cut = nil }
    case .fallback?: if b.percent <= L - c.sailing { s.cut = nil }
    case .manual?, .calibration?: s.cut = nil
    case nil:
      if canCut && L < 100 && b.percent > L {
        // macOS still charging above the limit means it isn't honouring it: fall back to cycling the adapter.
        if nativeIgnored { s.cut = .fallback }
        else if !b.charging && c.dischargeAboveLimit { s.cut = .aboveLimit }
      }
    }
    let cut = s.cut != nil

    let summary: String
    if !b.pluggedIn { summary = "On battery" }
    else if cut { summary = "Discharging to \(s.cut == .fallback ? L - c.sailing : L)%" }
    else if s.heatPaused { summary = "Charging paused" + hot }
    else if b.charging { summary = b.percent < L ? "Charging to \(L)%" : "Charging past \(L)%: waiting for macOS to apply the limit" }
    else if L >= 100 { summary = b.fullyCharged ? "Fully charged" : "Not charging" }
    else if b.percent >= L - 1 { summary = "Holding at \(L)%" }
    else { summary = "Not charging" }
    return Decision(native: native, adapterCut: cut, led: led(cut: cut), summary: summary)
  }
}
