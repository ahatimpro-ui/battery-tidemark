import SwiftUI
import AppKit
import TidemarkCore

@MainActor
final class AppModel: ObservableObject {
  @Published var battery: BatteryInfo?
  @Published var status: HelperStatus?
  @Published var appleHealth: String?       // "97%" as shown in System Information
  @Published var condition: String?
  @Published var helperInstalled = false
  @Published var busy = false
  @Published var launchAtLogin = false
  @Published var config: Config {
    didSet { if config != oldValue { scheduleSave() } }
  }

  private var timer: Timer?
  private var saveWork: DispatchWorkItem?
  private static let defaultsKey = "config"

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
  }

  // MARK: Derived state

  var helperAlive: Bool { status.map { Date().timeIntervalSince($0.updated) < 30 } ?? false }
  var helperOutdated: Bool { helperAlive && (status?.helperVersion ?? 0) < tidemarkHelperVersion }

  var menuText: String { battery.map { "\($0.percent)%" } ?? "–" }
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
    if !helperInstalled { return battery.map { $0.charging ? "Charging" : ($0.pluggedIn ? "Plugged in" : "On battery") } ?? "" }
    if !helperAlive { return "Helper not responding" }
    return status?.summary ?? ""
  }

  // MARK: Refresh

  func refresh() {
    battery = BatteryReader.read()
    helperInstalled = FileManager.default.fileExists(atPath: Paths.helperPlist)
    if let d = FileManager.default.contents(atPath: Paths.status), let s = try? JSON.decoder().decode(HelperStatus.self, from: d) {
      if s != status { status = s }
    } else if status != nil { status = nil }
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
      var health: String?, cond: String?
      for item in items {
        if let h = item["sppower_battery_health_info"] as? [String: Any] {
          health = h["sppower_battery_health_maximum_capacity"] as? String
          cond = h["sppower_battery_health"] as? String
        }
      }
      let (h, c) = (health, cond)
      await MainActor.run { self.appleHealth = h; self.condition = c }
    }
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
    a.messageText = "Remove the Battery Tidemark helper?"
    a.informativeText = "Charging control stops, and your Mac goes back to the charge settings you had in System Settings before Battery Tidemark."
    a.addButton(withTitle: "Remove"); a.addButton(withTitle: "Cancel")
    NSApp.activate(ignoringOtherApps: true)
    guard a.runModal() == .alertFirstButtonReturn else { return }
    runPrivileged(action: "uninstall", arguments: []) { _ in }
  }

  private func runPrivileged(action: String, arguments: [String], done: @escaping (Bool) -> Void) {
    let script = ([resources + "/install.sh", action] + arguments)
      .map { "quoted form of \"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
      .joined(separator: " & \" \" & ")
    let source = "do shell script \"/bin/sh \" & \(script) with prompt \"Battery Tidemark needs your password to \(action) its charging helper.\" with administrator privileges"
    busy = true
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.async {
      var err: NSDictionary?
      NSAppleScript(source: source)?.executeAndReturnError(&err)
      self.busy = false
      let cancelled = (err?[NSAppleScript.errorNumber] as? Int) == -128
      if let err, !cancelled {
        let a = NSAlert(); a.messageText = "Couldn't \(action) the helper"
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
    a.messageText = "Calibrate the battery?"
    a.informativeText = "Battery Tidemark will run your Mac on battery down to 15%, charge it to 100%, hold it there for an hour, then return to your limit. Keep the charger plugged in. It takes several hours; you can cancel at any time."
    a.addButton(withTitle: "Start"); a.addButton(withTitle: "Cancel")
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
