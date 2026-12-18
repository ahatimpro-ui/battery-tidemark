import Foundation

/// What the helper should ask macOS's built-in charge limit to do.
/// On macOS 27 this is the charge-inhibit path: PowerUIAgent hands the target to the firmware (SMC `CHLT`),
/// which stops charging at it while the charger keeps powering the Mac, asleep or awake.
public enum NativeTarget: Equatable, CustomStringConvertible {
  case system          // hand back the user's own System Settings values
  case off             // no limit (charge to 100%)
  case limit(Int)      // stop charging at N%
  public var description: String {
    switch self { case .system: return "system"; case .off: return "off"; case .limit(let n): return "limit \(n)" }
  }
}

public enum Mode: String, Codable { case normal, topUp, calibrateDischarge, calibrateCharge, calibrateHold }

/// Why the adapter is switched off. Holding the limit never uses it: only discharging does.
public enum CutReason: Equatable { case aboveLimit, manual, calibration }

public struct PolicyState: Equatable {
  public var mode: Mode = .normal
  public var holdUntil: Date? = nil
  public var cut: CutReason? = nil
  public var heatPaused = false
  public var heatPauseLevel: Int? = nil
  public var lastCommandID: String? = nil
  /// The last Sailing Mode target. While sailing, the target only follows the charge down; a target
  /// from outside sailing (another limit, above the limit) is not kept, as it could sit below the charge.
  public var sailingTarget: Int? = nil
  /// Sailing: the limit has been reached and the charge is drifting down; charging resumes below the band.
  public var sailingDown = false
  /// Adapter-switch protection: recent cut starts, last release, and a lockout if the switch keeps flipping.
  public var cutStarts: [Date] = []
  public var lastRelease: Date? = nil
  public var lockoutUntil: Date? = nil
  public init() {}
}

public struct Decision: Equatable {
  public var native: NativeTarget
  public var adapterCut: Bool
  public var led: LEDMode
  /// What is happening, for the app to put into words in the user's language.
  public var phase: Phase
  /// Keep the Mac from idle-sleeping until a discharge has reached the limit.
  public var preventSleep = false
  /// The phase in English, for the helper's log and for older versions of the app.
  public var summary: String { PhaseText.english(phase) }
}

public enum Policy {
  /// The adapter is never cut at or below this level.
  public static let safetyFloor = 10
  public static let calibrationLow = 15
  public static let calibrationHold: TimeInterval = 3600
  /// Commands older than this are ignored (stops a stale command re-running after a reboot).
  public static let commandTTL: TimeInterval = 120
  /// Minimum time between reconnecting the adapter and cutting it again.
  public static let cutCooldown: TimeInterval = 30
  /// More than `flapMaxCuts` cuts within `flapWindow` means the plug state can't be trusted:
  /// adapter control is then paused for `lockoutDuration` and the Mac stays on the charger.
  public static let flapWindow: TimeInterval = 600
  public static let flapMaxCuts = 6
  public static let lockoutDuration: TimeInterval = 1800

  public static func step(config raw: Config, battery: BatteryInfo, state s: inout PolicyState, now: Date = Date()) -> Decision {
    let c = raw.sanitized()
    var b = battery
    // While Battery Tidemark has the adapter switched off, macOS reports the charger as disconnected.
    // Use the physical adapter signals instead, or the helper would reconnect it straight away.
    if s.cut != nil, !b.pluggedIn, b.adapterAttached { b.pluggedIn = true }

    let wasCut = s.cut != nil
    var d = decide(c, b, &s, now)
    guardAdapterSwitch(&d, c, b, &s, now, wasCut: wasCut)
    return d
  }

  /// Rate-limits the adapter switch so a wrong reading can never make it flip on and off.
  private static func guardAdapterSwitch(_ d: inout Decision, _ c: Config, _ b: BatteryInfo, _ s: inout PolicyState,
                                         _ now: Date, wasCut: Bool) {
    if let until = s.lockoutUntil, now >= until { s.lockoutUntil = nil }
    s.cutStarts.removeAll { now.timeIntervalSince($0) >= flapWindow }

    if d.adapterCut && !wasCut {
      var denied: Phase? = nil
      if let until = s.lockoutUntil {
        denied = .adapterPaused(until: until)
      } else if let r = s.lastRelease, now.timeIntervalSince(r) < cutCooldown {
        denied = .waitingToSwitch(seconds: Int((cutCooldown - now.timeIntervalSince(r)).rounded(.up)))
      } else if s.cutStarts.count + 1 >= flapMaxCuts {
        s.lockoutUntil = now.addingTimeInterval(lockoutDuration)
        denied = .adapterPaused(until: s.lockoutUntil!)
      } else {
        s.cutStarts.append(now)
      }
      if let phase = denied {
        s.cut = nil
        d.adapterCut = false
        d.preventSleep = false
        d.led = c.magsafeLED && b.pluggedIn ? (b.charging ? .orange : .green) : .system
        d.phase = phase
      }
    }
    if wasCut && !d.adapterCut { s.lastRelease = now }
  }

  public static func lockoutSummary(_ until: Date) -> String { PhaseText.english(.adapterPaused(until: until)) }

  /// The charge target for normal limiting:
  /// - below the limit: charge to the limit;
  /// - above it: pause at the current level (or go down to the limit when Automatic Discharge is on);
  /// - Sailing Mode: once the limit is reached, the target follows the charge down so macOS doesn't
  ///   top it up, and charging only resumes when the charge falls to the bottom of the band.
  ///   The target is never set below the current charge in sailing, so the firmware never drains it.
  static func chargeTarget(_ c: Config, _ b: BatteryInfo, _ s: inout PolicyState) -> Int {
    let L = c.limit
    let floor = max(L - c.sailing, 1)
    if b.percent >= L { s.sailingDown = c.sailingMode }
    if !c.sailingMode || b.percent <= floor { s.sailingDown = false }

    let target: Int
    if b.percent > L {
      // Pause right where it is: a target at the current charge neither charges nor drains it.
      target = c.dischargeAboveLimit ? L : b.percent
    } else if s.sailingDown {
      target = max(floor, min(s.sailingTarget ?? L, b.percent, L))
    } else {
      target = L
    }
    s.sailingTarget = s.sailingDown && b.percent <= L ? target : nil
    return target
  }

  private static func decide(_ c: Config, _ b: BatteryInfo, _ s: inout PolicyState, _ now: Date) -> Decision {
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

    // 2. Switched off: give charging back to macOS (the adapter-switch protection is kept).
    guard c.enabled else {
      let keep = s
      s = PolicyState()
      s.lastCommandID = keep.lastCommandID
      s.cutStarts = keep.cutStarts; s.lastRelease = keep.lastRelease; s.lockoutUntil = keep.lockoutUntil
      return Decision(native: .system, adapterCut: false, led: .system, phase: .disabled)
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
    // The battery temperature while heat protection pauses charging, for the status text.
    let hot: Int? = s.heatPaused ? Int((b.temperature ?? 0).rounded()) : nil

    // 4. Special modes.
    switch s.mode {
    case .topUp:
      if b.fullyCharged || b.percent >= 100 { s.mode = .normal; break }
      s.cut = nil
      return Decision(native: heatAdjusted(.off), adapterCut: false, led: led(cut: false),
                      phase: .topUp(pluggedIn: b.pluggedIn, heatPaused: hot))
    case .calibrateDischarge:
      if b.percent <= calibrationLow { s.mode = .calibrateCharge; fallthrough }
      let cut = canCut
      s.cut = cut ? .calibration : nil
      return Decision(native: .off, adapterCut: cut, led: led(cut: cut),
                      phase: .calibrationDrain(target: calibrationLow))
    case .calibrateCharge:
      if b.fullyCharged || b.percent >= 100 { s.mode = .calibrateHold; s.holdUntil = now.addingTimeInterval(calibrationHold) }
      else {
        s.cut = nil
        return Decision(native: .off, adapterCut: false, led: led(cut: false),
                        phase: .calibrationCharge(pluggedIn: b.pluggedIn))
      }
      fallthrough
    case .calibrateHold:
      let until = s.holdUntil ?? now
      if now >= until { s.mode = .normal; s.holdUntil = nil; break }
      s.cut = nil
      let mins = Int((until.timeIntervalSince(now) / 60).rounded(.up))
      return Decision(native: .off, adapterCut: false, led: led(cut: false),
                      phase: .calibrationHold(minutesLeft: mins))
    case .normal: break
    }

    // 5. Normal limiting.
    let L = c.limit

    if c.forceDischarge {
      let cut = canCut
      s.cut = cut ? .manual : nil
      let native = heatAdjusted(L >= 100 ? .off : .limit(chargeTarget(c, b, &s)))
      return Decision(native: native, adapterCut: cut, led: led(cut: cut),
                      phase: cut ? .runOnBattery : (b.pluggedIn ? .runOnBatteryStopped(floor: safetyFloor) : .onBattery))
    }

    guard L < 100 else {
      s.cut = nil; s.sailingTarget = nil; s.sailingDown = false
      let phase: Phase = !b.pluggedIn ? .onBattery : b.charging ? .charging(target: 100) : (b.fullyCharged ? .fullyCharged : .notCharging)
      return Decision(native: heatAdjusted(.off), adapterCut: false, led: led(cut: false), phase: phase)
    }

    let target = chargeTarget(c, b, &s)
    let native = heatAdjusted(.limit(target))

    // macOS's own calibration (a charge to 100% every few weeks): it ignores every limit until it is
    // done, and Battery Tidemark doesn't fight it. Automatic Discharge brings the battery back down afterwards.
    if b.macCalibrating {
      s.cut = nil
      return Decision(native: native, adapterCut: false, led: led(cut: false),
                      phase: b.pluggedIn ? .macCalibrating : .onBattery)
    }

    // Automatic Discharge: the only time the adapter is switched off. Above the limit, the Mac runs on
    // battery until it is back down to the limit, then the charge is paused there.
    if !canCut { s.cut = nil }
    switch s.cut {
    case .aboveLimit?: if b.percent <= L || !c.dischargeAboveLimit { s.cut = nil }
    case .manual?, .calibration?: s.cut = nil
    case nil: if canCut && c.dischargeAboveLimit && b.percent > L { s.cut = .aboveLimit }
    }
    let cut = s.cut != nil

    let phase: Phase
    if !b.pluggedIn { phase = .onBattery }
    else if cut { phase = .discharging(target: L) }
    else if let t = hot { phase = .heatPaused(temperature: t) }
    else if b.charging { phase = .charging(target: target) }
    else if b.percent >= L { phase = .holding(percent: b.percent) }
    else if s.sailingDown { phase = .sailing(percent: b.percent, resumeAt: max(L - c.sailing, 1)) }
    else { phase = .notCharging }
    return Decision(native: native, adapterCut: cut, led: led(cut: cut), phase: phase, preventSleep: cut)
  }
}
