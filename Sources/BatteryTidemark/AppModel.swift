import SwiftUI
import AppKit
import TidemarkCore

@MainActor
final class AppModel: ObservableObject {
  @Published var battery: BatteryInfo?
  @Published var status: HelperStatus?
  @Published var appleHealth: Int?          // maximum capacity in %, as shown in System Information
  @Published var condition: String?         // "Good", "Service Recommended"…
  @Published var helperInstalled = false
  @Published var busy = false
  @Published var launchAtLogin = false
  @Published var config: Config {
    didSet { if config != oldValue { scheduleSave() } }
  }
  let notifier = Notifier()
  /// Other charge limiters on this Mac, minus the ones the user chose to ignore.
  @Published var conflicts: [Conflict] = []

  private var timer: Timer?
  private var saveWork: DispatchWorkItem?
  private static let defaultsKey = "config"
  private static let ignoredLimitersKey = "ignoredLimiters"
  private var conflictTimer: Timer?
  private var appsObservation: NSKeyValueObservation?

  init() {
    if let d = UserDefaults.standard.data(forKey: Self.defaultsKey), let c = try? JSON.decoder().decode(Config.self, from: d) {
      var c = c; c.command = nil; c.commandID = nil; c.commandAt = nil
      config = c.sanitized()
    } else { config = Config() }
    launchAtLogin = FileManager.default.fileExists(atPath: Self.loginAgentPath)
    repointLoginAgent()
    refresh()
    loadHealth()
    timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
    // Push current settings to the helper on launch.
    if helperInstalled { save() }
    // Other charge limiters: now, whenever an app starts or quits, and every 5 minutes (a helper can be
    // installed while its app is closed).
    checkConflicts()
    conflictTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.checkConflicts() }
    }
    // Observe the list itself: macOS posts no launch or quit notification for menu bar apps, and limiters are menu bar apps.
    appsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
      Task { @MainActor in self?.checkConflicts() }
    }
  }

  // MARK: Derived state

  var helperAlive: Bool { status.map { Date().timeIntervalSince($0.updated) < 30 } ?? false }
  var helperOutdated: Bool { helperAlive && (status?.helperVersion ?? 0) < tidemarkHelperVersion }

  var menuText: String { battery.map { Loc.fmt.percent($0.percent) } ?? "–" }
  var menuSymbol: String {
    guard let b = battery else { return "battery.0percent" }
    if status?.adapterCut == true && helperAlive { return "arrow.down.circle" }
    if b.charging { return "bolt.fill" }
    if b.pluggedIn { return config.enabled && helperAlive ? "pause.circle" : "powerplug" }
    switch b.percent {
    case ..<13: return "battery.0percent"
    case ..<38: return "battery.25percent"
    case ..<63: return "battery.50percent"
    case ..<88: return "battery.75percent"
    default: return "battery.100percent"
    }
  }

  var headline: String {
    if !helperInstalled { return battery.map { $0.charging ? L("Charging") : ($0.pluggedIn ? L("Plugged in") : L("On battery")) } ?? "" }
    if !helperAlive { return L("Helper not responding") }
    // A helper older than 6 only writes the English summary.
    if let p = status?.phase, let text = PhaseText.text(p, Loc.strings) { return text }
    return status?.summary ?? ""
  }

  /// The helper's errors. The lockout notice is put into the user's language; the others are technical
  /// and stay in English.
  var errors: [String] {
    guard let s = status else { return [] }
    return s.errors.map { e in
      if let until = s.lockoutUntil, e == Policy.lockoutSummary(until) {
        return PhaseText.text(.adapterPaused(until: until), Loc.strings) ?? e
      }
      return e
    }
  }

  // MARK: Refresh

  func refresh() {
    battery = BatteryReader.read()
    helperInstalled = FileManager.default.fileExists(atPath: Paths.helperPlist)
    if let d = FileManager.default.contents(atPath: Paths.status), let s = try? JSON.decoder().decode(HelperStatus.self, from: d) {
      if s != status { status = s }
    } else if status != nil { status = nil }
    if let b = battery { notifier.observe(reading(b)) }
  }

  /// What the notifications look at.
  private func reading(_ b: BatteryInfo) -> NotificationSnapshot {
    var r = NotificationSnapshot(percent: b.percent, charger: b.adapterAttached)
    r.fullyCharged = b.fullyCharged
    r.temperature = b.temperature.map { Int($0.rounded()) }
    if let s = status, helperAlive {
      r.phase = s.phase
      r.mode = Mode(rawValue: s.mode)
      r.macCalibrating = s.macCalibrating ?? false
      r.heatPaused = s.heatPaused
    }
    // The lockout notice isn't a failure: the limit still holds, only the adapter switch is paused.
    let failures = status.map { s in s.errors.filter { e in s.lockoutUntil.map { e != Policy.lockoutSummary($0) } ?? true } } ?? []
    r.limitProblem = helperInstalled && config.enabled && (!helperAlive || !failures.isEmpty)
    return r
  }

  func loadHealth() {
    Task.detached {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
      p.arguments = ["SPPowerDataType", "-json"]
      let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
      guard (try? p.run()) != nil else { return }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["SPPowerDataType"] as? [[String: Any]] else { return }
      var health: Int?, cond: String?
      for item in items {
        if let h = item["sppower_battery_health_info"] as? [String: Any] {
          // A string such as "97%" (or "97 %", depending on the region).
          health = (h["sppower_battery_health_maximum_capacity"] as? String).flatMap { Int($0.filter(\.isNumber)) }
          cond = h["sppower_battery_health"] as? String
        }
      }
      let (h, c) = (health, cond)
      await MainActor.run { self.appleHealth = h; self.condition = c }
    }
  }

  // MARK: Other charge limiters

  func checkConflicts() {
    let apps = NSWorkspace.shared.runningApplications.map {
      RunningApp(name: $0.localizedName, bundleID: $0.bundleIdentifier, executable: $0.executableURL?.lastPathComponent)
    }
    let files = Conflicts.folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
    let ignored = Set(UserDefaults.standard.stringArray(forKey: Self.ignoredLimitersKey) ?? [])
    let found = Conflicts.detect(apps: apps, files: files).filter { !ignored.contains($0.id) }
    if found != conflicts { conflicts = found }
  }

  /// Hides the warning for this limiter, also after Battery Tidemark restarts.
  func ignore(_ c: Conflict) {
    var ignored = UserDefaults.standard.stringArray(forKey: Self.ignoredLimitersKey) ?? []
    if !ignored.contains(c.id) { ignored.append(c.id) }
    UserDefaults.standard.set(ignored, forKey: Self.ignoredLimitersKey)
    checkConflicts()
  }

  // MARK: Settings → helper

  private func scheduleSave() {
    saveWork?.cancel()
    let w = DispatchWorkItem { [weak self] in Task { @MainActor in self?.save() } }
    saveWork = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
  }

  func save() {
    let c = config.sanitized()
    if let d = try? JSON.encoder().encode(c) {
      var stored = c; stored.command = nil; stored.commandID = nil; stored.commandAt = nil
      UserDefaults.standard.set(try? JSON.encoder().encode(stored), forKey: Self.defaultsKey)
      // The installer gives this user ownership of config.json inside the root-owned folder.
      if FileManager.default.isWritableFile(atPath: Paths.config) {
        try? d.write(to: URL(fileURLWithPath: Paths.config))
      }
    }
  }

  func send(_ command: String) {
    config.command = command
    config.commandID = UUID().uuidString
    config.commandAt = Date()
    save()
  }

  // MARK: Helper install / uninstall (asks for an administrator password)

  private var resources: String { Bundle.main.resourcePath ?? "" }

  func installHelper() { runPrivileged(action: "install", arguments: [String(getuid()), resources]) { [weak self] ok in
    if ok { self?.save() }
  } }

  func uninstallHelper() {
    let a = NSAlert()
    a.messageText = L("Remove the Battery Tidemark helper?")
    a.informativeText = L("Charging control stops, and your Mac goes back to the charge settings you had in System Settings before Battery Tidemark.")
    a.addButton(withTitle: L("Remove")); a.addButton(withTitle: L("Cancel"))
    NSApp.activate(ignoringOtherApps: true)
    guard a.runModal() == .alertFirstButtonReturn else { return }
    runPrivileged(action: "uninstall", arguments: []) { _ in }
  }

  private func runPrivileged(action: String, arguments: [String], done: @escaping (Bool) -> Void) {
    let script = ([resources + "/install.sh", action] + arguments)
      .map { "quoted form of \"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
      .joined(separator: " & \" \" & ")
    let prompt = (action == "install" ? L("Battery Tidemark needs your password to install its charging helper.")
                                      : L("Battery Tidemark needs your password to uninstall its charging helper."))
      .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let source = "do shell script \"/bin/sh \" & \(script) with prompt \"\(prompt)\" with administrator privileges"
    busy = true
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.async {
      var err: NSDictionary?
      NSAppleScript(source: source)?.executeAndReturnError(&err)
      self.busy = false
      let cancelled = (err?[NSAppleScript.errorNumber] as? Int) == -128
      if let err, !cancelled {
        let a = NSAlert()
        a.messageText = action == "install" ? L("Couldn't install the helper") : L("Couldn't uninstall the helper")
        a.informativeText = (err[NSAppleScript.errorMessage] as? String) ?? "\(err)"
        a.runModal()
      }
      self.refresh()
      done(err == nil)
    }
  }

  // MARK: Confirmations

  func confirmCalibrate() {
    let a = NSAlert()
    a.messageText = L("Calibrate the battery?")
    a.informativeText = L("Battery Tidemark will run your Mac on battery down to %@, charge it to %@, hold it there for an hour, then return to your limit. Keep the charger plugged in. It takes several hours; you can cancel at any time.",
                          Loc.fmt.percent(Policy.calibrationLow), Loc.fmt.percent(100))
    a.addButton(withTitle: L("Start")); a.addButton(withTitle: L("Cancel"))
    NSApp.activate(ignoringOtherApps: true)
    if a.runModal() == .alertFirstButtonReturn { send("calibrate") }
  }

  // MARK: Launch at login (a per-user LaunchAgent; no admin rights needed)

  /// Keeps the "local.plateau" label from when the app was called Plateau, so an existing login item still counts.
  static var loginAgentPath: String { NSHomeDirectory() + "/Library/LaunchAgents/local.plateau.app.plist" }

  /// If the app was moved or renamed (it used to be Plateau.app), points the login item at this copy.
  private func repointLoginAgent() {
    guard launchAtLogin, Bundle.main.bundlePath.hasSuffix(".app"), let exe = Bundle.main.executablePath else { return }
    let current = (NSDictionary(contentsOfFile: Self.loginAgentPath)?["ProgramArguments"] as? [String])?.first
    if current != exe { setLaunchAtLogin(true) }
  }

  func setLaunchAtLogin(_ on: Bool) {
    let path = Self.loginAgentPath
    if on, let exe = Bundle.main.executablePath {
      let plist: [String: Any] = ["Label": "local.plateau.app", "ProgramArguments": [exe], "RunAtLoad": true, "ProcessType": "Interactive"]
      try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      (plist as NSDictionary).write(toFile: path, atomically: true)
    } else {
      try? FileManager.default.removeItem(atPath: path)
    }
    launchAtLogin = FileManager.default.fileExists(atPath: path)
  }
}
