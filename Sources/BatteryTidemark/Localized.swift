import Foundation
import TidemarkCore

/// The app's text, in the language macOS picked for it among those it ships (English, French).
enum Loc {
  static let lang: Lang = Lang(rawValue: Bundle.main.preferredLocalizations.first ?? "en") ?? .en
  static let strings = Strings(lang: lang) { key in
    let missing = "\u{1}"
    let v = Bundle.main.localizedString(forKey: key, value: missing, table: nil)
    return v == missing ? nil : v
  }
  static var fmt: Fmt { strings.fmt }
}

/// Translates an English key, with `%@` for each value (see `Strings`). Every key must be in
/// Support/en.lproj and Support/fr.lproj: `swift run policy-check` checks it.
func L(_ key: String, _ args: String...) -> String { Loc.strings.format(key, args) }
