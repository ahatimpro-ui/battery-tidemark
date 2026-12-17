import Foundation

public let tidemarkHelperVersion = 6

/// The app was first called Plateau. The helper's label and folders keep that name on purpose: an
/// installed helper, its settings and the backup of the user's macOS charge settings stay where they are.
public enum Paths {
  /// Overridable only for dry-run testing; launchd never sets this.
  public static let dir = ProcessInfo.processInfo.environment["TIDEMARK_DIR"] ?? "/Library/Application Support/Plateau"
  public static var config: String { dir + "/config.json" }
  public static var status: String { dir + "/status.json" }
  public static var nativeBackup: String { dir + "/native-backup.plist" }
  public static var lock: String { dir + "/helper.lock" }
  public static let helperLabel = "local.plateau.helper"
  public static let helperBinary = "/Library/PrivilegedHelperTools/local.plateau.helper"
  public static let helperPlist = "/Library/LaunchDaemons/local.plateau.helper.plist"
}

/// User settings. Written by the app, read (never trusted blindly) by the helper.
public struct Config: Codable, Equatable {
  public var enabled = true
  public var limit = 80                 // 20...100
  /// Sailing Mode: once the limit is reached, charging only resumes when the charge falls this far below it.
  public var sailingMode = true
  public var sailing = 5                // sailing band below the limit, 1...20
  public var dischargeAboveLimit = true
  public var heatProtection = false
  public var heatThreshold = 38.0       // °C
  public var magsafeLED = false
  public var forceDischarge = false
  public var command: String? = nil     // "topup" | "calibrate" | "cancel"
  public var commandID: String? = nil
  public var commandAt: Date? = nil

  public init() {}

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = Config()
    enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
    limit = (try? c.decodeIfPresent(Int.self, forKey: .limit)) ?? d.limit
    sailing = (try? c.decodeIfPresent(Int.self, forKey: .sailing)) ?? d.sailing
    sailingMode = (try? c.decodeIfPresent(Bool.self, forKey: .sailingMode)) ?? d.sailingMode
    dischargeAboveLimit = (try? c.decodeIfPresent(Bool.self, forKey: .dischargeAboveLimit)) ?? d.dischargeAboveLimit
    heatProtection = (try? c.decodeIfPresent(Bool.self, forKey: .heatProtection)) ?? d.heatProtection
    heatThreshold = (try? c.decodeIfPresent(Double.self, forKey: .heatThreshold)) ?? d.heatThreshold
    magsafeLED = (try? c.decodeIfPresent(Bool.self, forKey: .magsafeLED)) ?? d.magsafeLED
    forceDischarge = (try? c.decodeIfPresent(Bool.self, forKey: .forceDischarge)) ?? d.forceDischarge
    command = try? c.decodeIfPresent(String.self, forKey: .command)
    commandID = try? c.decodeIfPresent(String.self, forKey: .commandID)
    commandAt = try? c.decodeIfPresent(Date.self, forKey: .commandAt)
  }

  public func sanitized() -> Config {
    var c = self
    c.limit = min(max(limit, 20), 100)
    c.sailing = min(max(sailing, 1), 20)
    c.heatThreshold = heatThreshold.isFinite ? min(max(heatThreshold, 30), 50) : 38
    return c
  }
}

public enum LEDMode: String, Codable { case system, off, green, orange }

public struct HelperStatus: Codable, Equatable {
  public var helperVersion: Int
  public var updated: Date
  public var mode: String
  public var summary: String
  public var nativeTarget: String
  public var adapterCut: Bool
  public var heatPaused: Bool
  public var holdUntil: Date?
  public var adapterControl: Bool
  public var ledControl: Bool
  public var errors: [String]
  /// Idle sleep is being held off so the helper can stop charging at the limit (helper 2+).
  public var sleepHeld: Bool?
  /// The limit the firmware is enforcing, from `pmset -g battlimit` (nil: none registered) (helper 4+).
  public var registeredLimit: Int?
  /// macOS is running its own charge-to-full calibration and ignores every limit (helper 4+).
  public var macCalibrating: Bool?
  /// `summary` in structured form, which the app puts into the user's language (helper 6+).
  public var phase: Phase?
  /// Adapter control is locked out until this time; `errors` then holds the English notice (helper 6+).
  public var lockoutUntil: Date?
  public init(helperVersion: Int, updated: Date, mode: String, summary: String, nativeTarget: String, adapterCut: Bool,
              heatPaused: Bool, holdUntil: Date?, adapterControl: Bool, ledControl: Bool, errors: [String],
              sleepHeld: Bool? = nil, registeredLimit: Int? = nil, macCalibrating: Bool? = nil,
              phase: Phase? = nil, lockoutUntil: Date? = nil) {
    self.sleepHeld = sleepHeld; self.registeredLimit = registeredLimit; self.macCalibrating = macCalibrating
    self.phase = phase; self.lockoutUntil = lockoutUntil
    self.helperVersion = helperVersion; self.updated = updated; self.mode = mode; self.summary = summary
    self.nativeTarget = nativeTarget; self.adapterCut = adapterCut; self.heatPaused = heatPaused; self.holdUntil = holdUntil
    self.adapterControl = adapterControl; self.ledControl = ledControl; self.errors = errors
  }
}

public enum JSON {
  public static func encoder() -> JSONEncoder {
    let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
  }
  public static func decoder() -> JSONDecoder {
    let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
  }
}
