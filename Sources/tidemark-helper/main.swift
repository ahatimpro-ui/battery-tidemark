import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import Darwin
import TidemarkCore

// Battery Tidemark privileged helper. Runs as a root LaunchDaemon.
// It only performs fixed, validated actions: set macOS's own charge limit, connect/disconnect
// the power adapter (SMC CHIE) and set the MagSafe LED (SMC ACLC). It never writes arbitrary keys.

setvbuf(stdout, nil, _IOLBF, 0)
let argv = CommandLine.arguments
let dryRun = argv.contains("--dry-run")
let iso = ISO8601DateFormatter()
func log(_ s: String) { print("\(iso.string(from: Date())) \(s)") }

// MARK: macOS built-in charge limit (PowerUIAgent reads root's preferences)

final class NativeLimit {
  static let domain = "com.apple.smartcharging.topoffprotection" as CFString
  static let keys = ["enabled", "mclLimitValue", "MCLFeatureState"]
  /// Temporary overrides macOS keeps for itself (for example after "Charge to Full Now").
  /// While one is set, macOS charges past the limit, so they are cleared when Battery Tidemark sets a limit.
  static let overrideKeys = ["MCLOverridenUntilDate", "MCLTempDisabledUntilDate"]
  private(set) var applied: NativeTarget?

  private func get(_ k: String) -> CFPropertyList? {
    CFPreferencesCopyValue(k as CFString, Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
  }
  private func set(_ k: String, _ v: CFPropertyList?) {
    CFPreferencesSetValue(k as CFString, v, Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
  }
  private func commit() -> Bool {
    let ok = CFPreferencesSynchronize(Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    DarwinNotify.post("com.apple.smartcharging.defaultschanged")
    return ok
  }
  /// Save the user's own System Settings values once, so they can be put back.
  private func backupIfNeeded() {
    guard !FileManager.default.fileExists(atPath: Paths.nativeBackup) else { return }
    let d = NSMutableDictionary()
    for k in Self.keys { if let v = get(k) { d[k] = v } }
    d.write(toFile: Paths.nativeBackup, atomically: true)
  }

  func current() -> String {
    (Self.keys + Self.overrideKeys).map { "\($0)=\(get($0).map { "\($0)" } ?? "nil")" }.joined(separator: " ")
  }

  /// Returns an error message, or nil on success.
  func apply(_ t: NativeTarget, force: Bool = false) -> String? {
    if !force, t == applied { return nil }
    if dryRun { log("[dry-run] native \(t)"); applied = t; return nil }
    switch t {
    case .limit(let n):
      backupIfNeeded()
      set("enabled", kCFBooleanFalse)                  // Optimized Battery Charging would fight the limit
      set("mclLimitValue", NSNumber(value: n))
      set("MCLFeatureState", NSNumber(value: 1))
      for k in Self.overrideKeys where get(k) != nil { log("clearing macOS override \(k)=\(get(k)!)"); set(k, nil) }
    case .off:
      backupIfNeeded()
      set("MCLFeatureState", NSNumber(value: 0))
    case .system:
      guard let saved = NSDictionary(contentsOfFile: Paths.nativeBackup) else { applied = t; return nil }
      for k in Self.keys { set(k, saved[k] as CFPropertyList?) }
      try? FileManager.default.removeItem(atPath: Paths.nativeBackup)
    }
    guard commit() else { return "could not save the macOS charge limit" }
    log("native \(t) -> \(current())")
    applied = t
    return nil
  }
}

// MARK: SMC actuators

final class Hardware {
  let hasAdapterKey = SMC.read("CHIE")?.count == 1
  let hasLEDKey = SMC.read("ACLC")?.count == 1
  private var ledApplied: LEDMode?

  var adapterIsCut: Bool { (SMC.read("CHIE")?.first ?? 0) & 0x08 != 0 }

  func setAdapterCut(_ cut: Bool) -> String? {
    guard hasAdapterKey else { return cut ? "this Mac has no adapter control key" : nil }
    if adapterIsCut == cut { return nil }
    if dryRun { log("[dry-run] CHIE \(cut ? "08" : "00")"); return nil }
    let r = SMC.write("CHIE", [cut ? 0x08 : 0x00])
    guard r == 0, adapterIsCut == cut else { return "adapter control failed (\(r))" }
    log("adapter \(cut ? "disconnected (running on battery)" : "connected")")
    return nil
  }

  func setLED(_ m: LEDMode, force: Bool = false) -> String? {
    guard hasLEDKey else { return nil }
    if !force, m == ledApplied { return nil }
    let v: UInt8 = switch m { case .system: 0x00; case .off: 0x01; case .green: 0x03; case .orange: 0x04 }
    if dryRun { log("[dry-run] ACLC \(v)"); ledApplied = m; return nil }
    let r = SMC.write("ACLC", [v])
    guard r == 0 else { return "MagSafe LED control failed (\(r))" }
    ledApplied = m
    return nil
  }
}

// MARK: Idle-sleep guard

/// Holds a PreventUserIdleSystemSleep assertion while the charge is at the limit and still charging,
/// or while running on battery down to it. Asleep, the helper can't stop macOS from charging past the
/// limit. The display can still sleep, and closing the lid still sleeps the Mac.
final class SleepGuard {
  private var id: IOPMAssertionID = 0
  private(set) var held = false

  func set(_ on: Bool) {
    guard on != held else { return }
    if dryRun { log("[dry-run] sleep guard \(on ? "on" : "off")"); held = on; return }
    if on {
      let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                          IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                          "Battery Tidemark: keeping the battery at its charge limit" as CFString, &id)
      guard r == kIOReturnSuccess else { log("error: could not hold idle sleep (\(r))"); return }
      held = true
      log("sleep guard on (idle sleep held while at the charge limit)")
    } else {
      IOPMAssertionRelease(id)
      held = false
      log("sleep guard off")
    }
  }
}

// MARK: Daemon

final class Daemon {
  var state = PolicyState()
  var config = Config()
  var configStamp: Date?
  let native = NativeLimit()
  let hw = Hardware()
  let sleepGuard = SleepGuard()
  var macCalibrating = false
  /// What the firmware enforces (`pmset -g battlimit`), checked once a minute and after each change.
  var registeredLimit: Int?
  var lastLimitCheck = Date.distantPast
  var targetSetAt = Date()
  /// Since when macOS has reported the charger as connected (nil on battery, or while the adapter is cut).
  var onACSince: Date?
  var warnedUnapplied = false
  var errors: [String] = []
  var lastLogged = ""

  func loadConfig() {
    let attrs = try? FileManager.default.attributesOfItem(atPath: Paths.config)
    let stamp = attrs?[.modificationDate] as? Date
    guard stamp != configStamp else { return }
    if let data = FileManager.default.contents(atPath: Paths.config),
       let c = try? JSON.decoder().decode(Config.self, from: data) {
      config = c.sanitized(); configStamp = stamp
      log("config: limit \(config.limit)% enabled=\(config.enabled) sailing=\(config.sailingMode ? "\(config.sailing)%" : "off") discharge=\(config.dischargeAboveLimit) heat=\(config.heatProtection)@\(config.heatThreshold) led=\(config.magsafeLED) manual=\(config.forceDischarge) cmd=\(config.command ?? "-")")
    }
    // An unreadable or half-written file keeps the last good config.
  }

  func tick(_ why: String) {
    loadConfig()
    guard let b = BatteryReader.read() else { writeStatus(phase: .noBattery, decision: nil); return }
    let d = Policy.step(config: config, battery: b, state: &state)
    var errs: [String] = []
    if b.macCalibrating != macCalibrating {
      macCalibrating = b.macCalibrating
      log(macCalibrating ? "macOS started its charge-to-full calibration: every limit is suspended until it ends"
                         : "macOS calibration finished: the limit applies again")
    }
    let before = native.applied
    if let e = native.apply(d.native) { errs.append(e) }
    if native.applied != before { targetSetAt = Date(); warnedUnapplied = false; lastLimitCheck = .distantPast }
    if b.pluggedIn != (onACSince != nil) {
      onACSince = b.pluggedIn ? Date() : nil
      if b.pluggedIn { warnedUnapplied = false; lastLimitCheck = .distantPast }
    }
    checkRegisteredLimit(wanted: d.native, calibrating: b.macCalibrating)
    if d.adapterCut != hw.adapterIsCut { log("adapter signals before switching: \(b.adapterSignals)") }
    if let e = hw.setAdapterCut(d.adapterCut) { errs.append(e) }
    if let e = hw.setLED(d.led) { errs.append(e) }
    sleepGuard.set(d.preventSleep)
    if let until = state.lockoutUntil { errs.append(Policy.lockoutSummary(until)) }
    errors = errs
    let line = "\(b.percent)% \(b.pluggedIn ? "AC" : "batt")\(b.charging ? " charging" : "") -> \(d.summary) [\(d.native), cut=\(d.adapterCut)]"
    if line != lastLogged { log("(\(why)) \(line)"); lastLogged = line }
    errs.forEach { log("error: \($0)") }
    writeStatus(phase: d.phase, decision: d)
  }

  func writeStatus(phase: Phase, decision: Decision?) {
    let st = HelperStatus(helperVersion: tidemarkHelperVersion, updated: Date(), mode: state.mode.rawValue,
                          summary: PhaseText.english(phase),
                          nativeTarget: decision?.native.description ?? "-", adapterCut: decision?.adapterCut ?? false,
                          heatPaused: state.heatPaused, holdUntil: state.holdUntil,
                          adapterControl: hw.hasAdapterKey, ledControl: hw.hasLEDKey, errors: errors,
                          sleepHeld: sleepGuard.held, registeredLimit: registeredLimit, macCalibrating: macCalibrating,
                          phase: phase, lockoutUntil: state.lockoutUntil)
    if let data = try? JSON.encoder().encode(st) {
      FileManager.default.createFile(atPath: Paths.status + ".tmp", contents: data, attributes: [.posixPermissions: 0o644])
      _ = rename(Paths.status + ".tmp", Paths.status)
    }
  }

  /// Reads the limit the firmware enforces. macOS applies a new target within a minute or two
  /// (at its next evaluation, a percent change or a plug event) and only while the charger is connected,
  /// so a mismatch is only reported after 3 minutes on the charger.
  func checkRegisteredLimit(wanted: NativeTarget, calibrating: Bool) {
    let now = Date()
    // Right after a change or a plug-in, check every 20 s; otherwise once a minute.
    let since = max(targetSetAt, onACSince ?? targetSetAt)
    let interval: TimeInterval = now.timeIntervalSince(since) < 240 ? 20 : 60
    guard now.timeIntervalSince(lastLimitCheck) >= interval else { return }
    lastLimitCheck = now
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    p.arguments = ["-g", "battlimit"]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return }
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    p.waitUntilExit()
    let reg = BattLimit.registered(out).max()
    if reg != registeredLimit { log("firmware limit: \(reg.map { "\($0)%" } ?? "none")"); registeredLimit = reg }
    if case .limit(let n) = wanted, reg != n, !calibrating, !warnedUnapplied,
       BattLimit.overdue(targetSetAt: targetSetAt, onACSince: onACSince, now: now) {
      warnedUnapplied = true
      log("macOS has not applied the \(n)% limit after 3 min on the charger (firmware: \(reg.map { "\($0)%" } ?? "none")): \(native.current())")
    }
  }

  /// Never leave the Mac running on battery while asleep or after the helper stops.
  func releaseAdapter(_ why: String) {
    if let e = hw.setAdapterCut(false) { log("error releasing adapter (\(why)): \(e)") }
    state.cut = nil
  }

  func shutdown(_ why: String) {
    log("stopping (\(why))")
    releaseAdapter(why)
    sleepGuard.set(false)
    _ = hw.setLED(.system, force: true)
    // The macOS limit is deliberately kept: macOS enforces it even while the helper is not running.
    writeStatus(phase: .helperStopped, decision: nil)
  }

  /// Full hand-back used by uninstall.
  func restoreEverything() {
    releaseAdapter("restore")
    _ = hw.setLED(.system, force: true)
    if let e = native.apply(.system, force: true) { log("error: \(e)") }
    log("restored macOS defaults")
  }
}

let daemon = Daemon()

if argv.contains("--restore") { daemon.restoreEverything(); exit(0) }
if argv.contains("--once") {
  daemon.tick("once")
  if let s = try? String(contentsOfFile: Paths.status, encoding: .utf8) { print(s) }
  exit(0)
}
guard argv.contains("--daemon") else {
  print("usage: tidemark-helper --daemon | --once | --restore   [--dry-run]")
  exit(2)
}
if !dryRun && geteuid() != 0 { print("tidemark-helper must run as root (it is started by launchd)."); exit(1) }

// Single instance only: two helpers writing the same SMC keys would fight.
try? FileManager.default.createDirectory(atPath: Paths.dir, withIntermediateDirectories: true)
let lockFD = open(Paths.lock, O_CREAT | O_RDWR, 0o644)
if lockFD < 0 || flock(lockFD, LOCK_EX | LOCK_NB) != 0 { log("another helper is already running"); sleep(30); exit(1) }

log("Battery Tidemark helper \(tidemarkHelperVersion) starting (adapter key: \(daemon.hw.hasAdapterKey), LED key: \(daemon.hw.hasLEDKey))")
daemon.releaseAdapter("startup")   // start from a known-safe state

// Signals
signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
  let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
  src.setEventHandler { daemon.shutdown(sig == SIGTERM ? "SIGTERM" : "SIGINT"); exit(0) }
  src.resume(); signalSources.append(src)
}

// Power source changes (plug / unplug / percent change)
if let src = IOPSNotificationCreateRunLoopSource({ _ in daemon.tick("power") }, nil)?.takeRetainedValue() {
  CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
}

// Sleep / wake
var rootPort: io_connect_t = 0
var powerNotifier: io_object_t = 0
var powerPort: IONotificationPortRef?
rootPort = IORegisterForSystemPower(nil, &powerPort, { _, _, messageType, messageArgument in
  switch messageType {
  case 0xE000_0270: // kIOMessageCanSystemSleep
    IOAllowPowerChange(rootPort, Int(bitPattern: messageArgument))
  case 0xE000_0280: // kIOMessageSystemWillSleep
    daemon.releaseAdapter("sleep")
    IOAllowPowerChange(rootPort, Int(bitPattern: messageArgument))
  case 0xE000_0300: // kIOMessageSystemHasPoweredOn
    daemon.tick("wake")
  default: break
  }
}, &powerNotifier)
if let p = powerPort { CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(p).takeUnretainedValue(), .defaultMode) }

daemon.tick("start")
let timer = Timer(timeInterval: 5, repeats: true) { _ in daemon.tick("timer") }
RunLoop.main.add(timer, forMode: .default)
RunLoop.main.run()
