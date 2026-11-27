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
  /// macOS was seen charging past its own limit. Plateau then steps in at the limit without waiting again.
  public var nativeUnreliable = false
  /// Since when macOS has been holding the charge at the limit by itself (used to trust it again).
  public var nativeHoldSince: Date? = nil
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
  public var summary: String
  /// Keep the Mac from idle-sleeping, so the helper is awake to stop charging at the limit.
  public var preventSleep = false
}

public enum Policy {
  /// The adapter is never cut at or below this level.
  public static let safetyFloor = 10
  public static let calibrationLow = 15
  public static let calibrationHold: TimeInterval = 3600
  /// Commands older than this are ignored (stops a stale command re-running after a reboot).
  public static let commandTTL: TimeInterval = 120
  /// How long macOS may keep charging past the limit before Plateau takes over with the adapter.
  public static let fallbackGrace: TimeInterval = 60
  /// How long macOS must hold the limit by itself before Plateau trusts it again.
  public static let nativeTrustAfter: TimeInterval = 600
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
    // While Plateau has the adapter switched off, macOS reports the charger as disconnected.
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
      var denied: String? = nil
      if let until = s.lockoutUntil {
        denied = lockoutSummary(until)
      } else if let r = s.lastRelease, now.timeIntervalSince(r) < cutCooldown {
        denied = "Waiting \(Int((cutCooldown - now.timeIntervalSince(r)).rounded(.up))) s before switching the adapter"
      } else if s.cutStarts.count + 1 >= flapMaxCuts {
        s.lockoutUntil = now.addingTimeInterval(lockoutDuration)
        denied = lockoutSummary(s.lockoutUntil!)
      } else {
        s.cutStarts.append(now)
      }
      if let msg = denied {
        s.cut = nil
        d.adapterCut = false
        d.preventSleep = false
        d.led = c.magsafeLED && b.pluggedIn ? (b.charging ? .orange : .green) : .system
        d.summary = msg
      }
    }
    if wasCut && !d.adapterCut { s.lastRelease = now }
  }

  public static func lockoutSummary(_ until: Date) -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm"
    return "Adapter control paused until \(f.string(from: until)): the charger state kept changing"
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
    // Ask macOS for a little less, so that it stops by itself at the limit the user sees.
    let native = heatAdjusted(L >= 100 ? .off : .limit(max(L - c.nativeOffset, 20)))

    if c.forceDischarge {
      let cut = canCut
      s.cut = cut ? .manual : nil
      return Decision(native: native, adapterCut: cut, led: led(cut: cut),
                      summary: cut ? "Running on battery (manual)" : (b.pluggedIn ? "Run on battery: stopped at \(safetyFloor)%" : "On battery"))
    }

    // Is macOS honouring its own limit? Track how long it has been charging past it…
    if b.pluggedIn && b.charging && L < 100 && b.percent > L { s.overLimitSince = s.overLimitSince ?? now }
    else { s.overLimitSince = nil }
    if let since = s.overLimitSince, now.timeIntervalSince(since) >= fallbackGrace { s.nativeUnreliable = true }
    // …and trust it again once it has held the charge at the limit by itself for a while.
    if b.pluggedIn && !b.charging && s.cut == nil && L < 100 && b.percent >= L - 1 {
      s.nativeHoldSince = s.nativeHoldSince ?? now
      if now.timeIntervalSince(s.nativeHoldSince!) >= nativeTrustAfter { s.nativeUnreliable = false }
    } else { s.nativeHoldSince = nil }

    // Hold the adapter cut with hysteresis; otherwise decide whether to start.
    if !canCut || L >= 100 { s.cut = nil }
    switch s.cut {
    case .aboveLimit?: if b.percent <= L { s.cut = nil }
    case .fallback?: if b.percent <= L - c.sailing { s.cut = nil }
    case .manual?, .calibration?: s.cut = nil
    case nil:
      if canCut && L < 100 && b.charging {
        // macOS charging past the limit: it isn't honouring it, so stop the charge with the adapter.
        // Once that has been seen, act as soon as the limit is passed instead of waiting again.
        // At the limit itself macOS gets the chance to stop by itself (AC only, battery idle).
        if b.percent > L && (s.nativeUnreliable || (s.overLimitSince.map { now.timeIntervalSince($0) >= fallbackGrace } ?? false)) {
          s.cut = .fallback
        }
      } else if canCut && L < 100 && !b.charging && c.dischargeAboveLimit && b.percent > L {
        s.cut = .aboveLimit
      }
    }
    let cut = s.cut != nil

    // Keep the Mac awake (display may still sleep) while the charge is at or near the limit and charging,
    // or while running on battery down to it: asleep, nothing would stop macOS from charging past the limit.
    let nearLimit = b.pluggedIn && b.charging && L < 100 && b.percent >= L - 2
    let preventSleep = cut || nearLimit

    let summary: String
    if !b.pluggedIn { summary = "On battery" }
    else if cut { summary = "Discharging to \(s.cut == .fallback ? L - c.sailing : L)%" }
    else if s.heatPaused { summary = "Charging paused" + hot }
    else if b.charging { summary = b.percent < L ? "Charging to \(L)%" : "Charging past \(L)%: waiting for macOS to apply the limit" }
    else if L >= 100 { summary = b.fullyCharged ? "Fully charged" : "Not charging" }
    else if b.percent >= L - 1 { summary = "Holding at \(L)%" }
    else { summary = "Not charging" }
    return Decision(native: native, adapterCut: cut, led: led(cut: cut), summary: summary, preventSleep: preventSleep)
  }
}
