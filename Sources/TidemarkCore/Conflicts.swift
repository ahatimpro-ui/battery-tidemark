import Foundation

/// Another charge limiter found on this Mac. Two limiters work against each other, so the app warns about it.
/// macOS's own charge limit is not one: Battery Tidemark drives it.
public struct Conflict: Equatable, Hashable {
  /// The product, so that "Ignore" covers both its app and its helper.
  public var id: String
  public var name: String
  /// Its app is running. Otherwise only its helper or daemon is installed, which can run with the app closed.
  public var running: Bool
}

/// A running app, as `NSWorkspace` reports it.
public struct RunningApp: Equatable {
  public var name: String?
  public var bundleID: String?
  public var executable: String?
  public init(name: String?, bundleID: String?, executable: String?) {
    self.name = name; self.bundleID = bundleID; self.executable = executable
  }
}

public enum Conflicts {
  struct Product {
    let id: String, name: String, patterns: [String]
    /// Match only a whole word ("batt"), not part of one ("battery").
    var wholeWord = false
  }

  /// Matched case-insensitively against app names, bundle IDs, executables and file names.
  static let products: [Product] = [
    Product(id: "aldente", name: "AlDente", patterns: ["aldente"]),
    Product(id: "opendente", name: "OpenDente", patterns: ["opendente"]),
    Product(id: "batfi", name: "BatFi", patterns: ["batfi"]),
    Product(id: "energiza", name: "Energiza", patterns: ["energiza"]),
    Product(id: "battopt", name: "BattOpt", patterns: ["battopt"]),
    Product(id: "batterytoolkit", name: "Battery Toolkit", patterns: ["batterytoolkit", "battery-toolkit"]),
    Product(id: "batt", name: "batt", patterns: ["batt"], wholeWord: true),
  ]

  /// Folders whose file names reveal an installed helper or daemon; readable without administrator rights.
  public static let folders = ["/Library/LaunchDaemons", "/Library/PrivilegedHelperTools"]

  /// The other charge limiters among the running apps and the files of `folders`.
  public static func detect(apps: [RunningApp], files: [String]) -> [Conflict] {
    var found: [String: Conflict] = [:]
    func add(_ p: Product, running: Bool) {
      var c = found[p.id] ?? Conflict(id: p.id, name: p.name, running: false)
      c.running = c.running || running
      found[p.id] = c
    }
    for app in apps {
      let fields = [app.name, app.bundleID, app.executable].compactMap { $0?.lowercased() }
      if fields.contains(where: isOurs) { continue }
      for p in products where matches(p, app: app, fields: fields) { add(p, running: true) }
    }
    for file in files {
      let f = file.lowercased()
      if isOurs(f) { continue }
      for p in products where matches(p, file: f) { add(p, running: false) }
    }
    return found.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
  }

  static func matches(_ p: Product, app: RunningApp, fields: [String]) -> Bool {
    // "batt": only the app or program with that exact name.
    if p.wholeWord { return [app.name, app.executable].contains { $0?.lowercased() == p.patterns[0] } }
    return fields.contains { f in p.patterns.contains { f.contains($0) } }
  }

  static func matches(_ p: Product, file f: String) -> Bool {
    p.wholeWord ? words(f).contains(p.patterns[0]) : p.patterns.contains { f.contains($0) }
  }

  /// Battery Tidemark itself (its helper and app kept the name Plateau).
  static func isOurs(_ s: String) -> Bool { s.contains("local.plateau") }

  /// "cc.chlc.batt.plist" → ["cc", "chlc", "batt", "plist"].
  static func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
}
