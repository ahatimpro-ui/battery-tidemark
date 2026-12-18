import Foundation

/// The notifications Battery Tidemark can send. Each one comes from a change the app sees between two
/// of its readings (every 3 s), never from a state that was already there when the app started.
public enum NotificationEvent: String, CaseIterable, Codable {
  case limitReached, topUpDone, chargerUnplugged, macCalibrating, heatPaused, limitProblem, lowBattery
  public var onByDefault: Bool { self != .lowBattery }
}

/// Which notifications the user wants. Stored by the app in UserDefaults; the helper never sees it.
public struct NotificationSettings: Codable, Equatable {
  /// By `NotificationEvent.rawValue`. A missing entry means the event's default.
  public var enabled: [String: Bool] = [:]
  public var lowBatteryThreshold = 15
  public static let thresholds = [10, 15, 20, 30]

  public init() {}
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    enabled = (try? c.decodeIfPresent([String: Bool].self, forKey: .enabled)) ?? [:]
    let t = (try? c.decodeIfPresent(Int.self, forKey: .lowBatteryThreshold)) ?? 15
    lowBatteryThreshold = Self.thresholds.contains(t) ? t : 15
  }

  public func isOn(_ e: NotificationEvent) -> Bool { enabled[e.rawValue] ?? e.onByDefault }
  public mutating func set(_ e: NotificationEvent, _ on: Bool) { enabled[e.rawValue] = on }
}

/// What the app sees at one reading.
public struct NotificationSnapshot: Equatable {
  public var percent: Int
  public var fullyCharged = false
  /// A charger is physically connected, even while Battery Tidemark has switched its power off.
  public var charger: Bool
  public var phase: Phase? = nil            // nil with a helper older than 6
  public var mode: Mode? = nil
  public var macCalibrating = false
  public var heatPaused = false
  public var temperature: Int? = nil
  /// The helper is installed and the limit is on, but the helper reports an error or has stopped answering.
  public var limitProblem = false
  public init(percent: Int, charger: Bool) { self.percent = percent; self.charger = charger }
}

public enum NotificationAlert: Equatable {
  case limitReached(percent: Int)
  case topUpDone
  case chargerUnplugged(calibrating: Bool)
  case macCalibrating
  case heatPaused(temperature: Int?)
  case limitProblem
  case lowBattery(percent: Int)

  public var event: NotificationEvent {
    switch self {
    case .limitReached: .limitReached
    case .topUpDone: .topUpDone
    case .chargerUnplugged: .chargerUnplugged
    case .macCalibrating: .macCalibrating
    case .heatPaused: .heatPaused
    case .limitProblem: .limitProblem
    case .lowBattery: .lowBattery
    }
  }
}

public struct NotificationState {
  public var previous: NotificationSnapshot?
  public var lastSent: [NotificationEvent: Date] = [:]
  /// Charging up, or discharging down, towards the limit since the battery last held there.
  var headingToLimit = false
  /// A Sailing Mode excursion since the battery last held at the limit: coming back to the limit ends it silently.
  var sailed = false
  var problemSince: Date?
  var problemReported = false
  public init() {}
}

public enum NotificationEvents {
  /// The same notification is sent at most once in this time.
  public static let repeatInterval: TimeInterval = 600
  /// A problem must last this long before it is reported: a helper restarting, or the Mac waking up, isn't one.
  public static let problemDelay: TimeInterval = 60

  /// The notifications to send now, given the latest reading. Call it at every reading.
  public static func detect(_ cur: NotificationSnapshot, settings: NotificationSettings, now: Date,
                            state s: inout NotificationState) -> [NotificationAlert] {
    defer { s.previous = cur }
    track(cur, now, &s)
    guard let prev = s.previous else {
      // First reading: whatever is going on was already going on.
      s.problemReported = cur.limitProblem
      return []
    }
    var found: [NotificationAlert] = []

    // Limit reached: holding at the limit, on the charger, after charging up or discharging down to it.
    if case .holding(let p) = cur.phase, cur.charger, !isHolding(prev.phase) {
      if s.headingToLimit && !s.sailed { found.append(.limitReached(percent: p)) }
    }
    if isHolding(cur.phase) { s.headingToLimit = false; s.sailed = false }

    // Top Up finished: the helper leaves top-up mode with the battery full (not when it is cancelled).
    if prev.mode == .topUp, cur.mode != .topUp, cur.fullyCharged || cur.percent >= 100 { found.append(.topUpDone) }

    // Charger unplugged during Top Up or a calibration.
    if prev.charger, !cur.charger, let m = prev.mode, m != .normal {
      found.append(.chargerUnplugged(calibrating: m != .topUp))
    }

    if !prev.macCalibrating, cur.macCalibrating { found.append(.macCalibrating) }
    if !prev.heatPaused, cur.heatPaused { found.append(.heatPaused(temperature: cur.temperature)) }

    // Limit not applied, or helper stopped: reported once it has lasted a minute.
    if cur.limitProblem {
      if !s.problemReported, let since = s.problemSince, now.timeIntervalSince(since) >= problemDelay {
        s.problemReported = true
        found.append(.limitProblem)
      }
    } else { s.problemReported = false }

    // Low battery: on battery, the charge falls to the threshold.
    let t = settings.lowBatteryThreshold
    if !cur.charger, prev.percent > t, cur.percent <= t { found.append(.lowBattery(percent: cur.percent)) }

    return found.filter { a in
      guard settings.isOn(a.event) else { return false }
      if let last = s.lastSent[a.event], now.timeIntervalSince(last) < repeatInterval { return false }
      s.lastSent[a.event] = now
      return true
    }
  }

  private static func track(_ cur: NotificationSnapshot, _ now: Date, _ s: inout NotificationState) {
    if !cur.charger { s.headingToLimit = false; s.sailed = false }
    switch cur.phase {
    case .charging?, .discharging?: s.headingToLimit = true
    case .sailing?: s.sailed = true
    default: break
    }
    if cur.limitProblem { if s.problemSince == nil { s.problemSince = now } } else { s.problemSince = nil }
  }

  private static func isHolding(_ p: Phase?) -> Bool { if case .holding? = p { return true } else { return false } }
}

/// The text of each notification.
public enum NotificationText {
  public static func body(_ a: NotificationAlert, _ s: Strings) -> String {
    let f = s.fmt
    switch a {
    case .limitReached(let p): return s("Battery at %@: your Mac is running on the charger.", f.percent(p))
    case .topUpDone: return s("Battery charged to %@.", f.percent(100))
    case .chargerUnplugged(false): return s("Charger unplugged: charging to %@ is paused.", f.percent(100))
    case .chargerUnplugged(true): return s("Charger unplugged: plug it back in so the calibration can finish.")
    case .macCalibrating: return s("macOS is calibrating the battery: it will charge to %@.", f.percent(100))
    case .heatPaused(let t?): return s("Charging paused: battery at %@.", f.celsius(Double(t)))
    case .heatPaused(nil): return s("Charging paused: the battery is too warm.")
    case .limitProblem: return s("The charge limit isn't being applied. Open Battery Tidemark for details.")
    case .lowBattery(let p): return s("Battery at %@.", f.percent(p))
    }
  }
}
