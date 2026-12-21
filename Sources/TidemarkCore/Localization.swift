import Foundation

public enum Lang: String, CaseIterable { case en, fr }

/// A translation table. Each key is the English text, with `%@` where a value goes; values are
/// formatted with `Fmt` first. A translation may reorder them with `%1$@`, `%2$@`. A literal percent
/// sign is written `%%`. A key missing from the table falls back to the English text.
public struct Strings {
  public let lang: Lang
  private let lookup: (String) -> String?

  public init(lang: Lang, lookup: @escaping (String) -> String?) { self.lang = lang; self.lookup = lookup }
  public init(lang: Lang, table: [String: String]) { self.init(lang: lang) { table[$0] } }

  /// English needs no table: the keys are the English text.
  public static let english = Strings(lang: .en) { _ in nil }

  public var fmt: Fmt { Fmt(lang: lang) }

  public func callAsFunction(_ key: String, _ args: String...) -> String { format(key, args) }

  public func format(_ key: String, _ args: [String]) -> String {
    String(format: lookup(key) ?? key, arguments: args.map { $0 as NSString })
  }
}

/// Numbers and units, written the way each language writes them. French uses a decimal comma and a
/// no-break space before units and `%` ("80 %", "38 °C", "9,5 W"). English output is the one
/// Battery Tidemark has always shown ("80%", "38 °C", "9.5 W").
public struct Fmt {
  public let lang: Lang
  public init(lang: Lang) { self.lang = lang }

  /// The space before a unit: a no-break space in French, so "80 %" never splits across lines.
  public var unitSpace: String { lang == .fr ? "\u{a0}" : " " }

  public func percent(_ n: Int) -> String { lang == .fr ? "\(n)\u{a0}%" : "\(n)%" }
  public func number(_ x: Double, decimals: Int) -> String {
    let s = String(format: "%.\(decimals)f", x)
    return lang == .fr ? s.replacingOccurrences(of: ".", with: ",") : s
  }
  public func celsius(_ t: Double, decimals: Int = 0) -> String { number(t, decimals: decimals) + unitSpace + "°C" }
  /// "52.0 W"; `compact` drops the decimal from 10 W up ("52 W"), for a line that is short of room.
  public func watts(_ w: Double, signed: Bool = false, compact: Bool = false) -> String {
    (signed && w >= 0 ? "+" : "") + number(w, decimals: compact && abs(w) >= 10 ? 0 : 1) + unitSpace + "W"
  }
  public func milliampHours(_ n: Int) -> String { "\(n)" + unitSpace + "mAh" }
  public func seconds(_ s: Int) -> String { "\(s)" + unitSpace + "s" }
  /// "60 min".
  public func minutes(_ m: Int) -> String { "\(m)" + unitSpace + "min" }
  /// "45 min", "1 h 5 min".
  public func duration(minutes m: Int) -> String {
    m >= 60 ? "\(m / 60)" + unitSpace + "h " + minutes(m % 60) : minutes(m)
  }
  /// 24-hour clock in both languages ("14:05").
  public func time(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
}
