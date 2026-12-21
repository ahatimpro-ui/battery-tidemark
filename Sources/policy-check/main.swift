import Foundation
import TidemarkCore

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
  print(ok ? "  ok  \(name)" : "FAIL  \(name) \(detail())"); if !ok { failures += 1 }
}
func bat(_ p: Int, plugged: Bool = true, charging: Bool = false, full: Bool = false, temp: Double? = 30,
         attached: Bool? = nil, macCal: Bool = false) -> BatteryInfo {
  var b = BatteryInfo(percent: p, pluggedIn: plugged, charging: charging, fullyCharged: full); b.temperature = temp
  b.adapterAttached = attached ?? plugged; b.macCalibrating = macCal; return b
}
/// What macOS reports while Battery Tidemark has the adapter switched off: "not connected", but the charger is there.
func cutBat(_ p: Int) -> BatteryInfo { bat(p, plugged: false, attached: true) }
let t0 = Date(timeIntervalSince1970: 2_000_000_000)
var noDischarge: Config { var c = Config(); c.dischargeAboveLimit = false; return c }

print("Charge limit: the charge is paused, the charger is never cut to hold the limit")
do {
  var s = PolicyState(); let c = Config()
  var d = Policy.step(config: c, battery: bat(60, charging: true), state: &s, now: t0)
  check("below the limit: charge to the limit", d.native == .limit(80) && !d.adapterCut && d.summary == "Charging to 80%", "\(d)")
  d = Policy.step(config: c, battery: bat(80), state: &s, now: t0)
  check("at the limit: paused, on the charger", d.native == .limit(80) && !d.adapterCut
        && d.summary == "Holding at 80%: running on the charger", "\(d)")
  var s2 = PolicyState(); var cut = false
  for p in [78, 79, 80, 81, 82] { cut = cut || Policy.step(config: noDischarge, battery: bat(p, charging: true), state: &s2, now: t0).adapterCut }
  check("never cuts the charger while charging, whatever the level", !cut)
}
print("Above the limit: pause at the current level")
do {
  var s = PolicyState()
  var d = Policy.step(config: noDischarge, battery: bat(92), state: &s, now: t0)
  check("paused at 92% (target = current level, no drain)", d.native == .limit(92) && !d.adapterCut, "\(d)")
  d = Policy.step(config: noDischarge, battery: bat(90), state: &s, now: t0)
  check("follows the charge down, never charges back up", d.native == .limit(90), "\(d)")
  d = Policy.step(config: noDischarge, battery: bat(80), state: &s, now: t0)
  check("back at the limit: held at the limit", d.native == .limit(80) && !d.adapterCut, "\(d)")
}
print("Automatic Discharge: software cut of the charger down to the limit, then pause")
do {
  var s = PolicyState(); let c = Config()
  var d = Policy.step(config: c, battery: bat(92), state: &s, now: t0)
  check("cuts the charger above the limit", d.adapterCut && d.native == .limit(80) && d.summary == "Discharging to 80%", "\(d)")
  check("keeps the Mac awake until the limit (Disable Sleep until Charge Limit)", d.preventSleep)
  d = Policy.step(config: c, battery: cutBat(85), state: &s, now: t0.addingTimeInterval(600))
  check("keeps discharging at 85", d.adapterCut)
  d = Policy.step(config: c, battery: cutBat(80), state: &s, now: t0.addingTimeInterval(1200))
  check("reconnects at the limit", !d.adapterCut && !d.preventSleep && d.native == .limit(80), "\(d)")
  d = Policy.step(config: c, battery: bat(80), state: &s, now: t0.addingTimeInterval(1210))
  check("then holds on the charger", !d.adapterCut && d.summary.hasPrefix("Holding at 80%"), "\(d)")
}
print("Sailing Mode")
do {
  var s = PolicyState(); let c = Config()   // limit 80, sailing 5
  _ = Policy.step(config: c, battery: bat(80), state: &s, now: t0)
  var d = Policy.step(config: c, battery: bat(79), state: &s, now: t0)
  check("below the limit after reaching it: no top-up", d.native == .limit(79) && d.summary == "Sailing at 79%: charging resumes at 75%", "\(d)")
  d = Policy.step(config: c, battery: bat(77), state: &s, now: t0)
  check("target follows the charge down", d.native == .limit(77), "\(d)")
  d = Policy.step(config: c, battery: bat(78), state: &s, now: t0)
  check("a reading that bounces up doesn't restart charging", d.native == .limit(77), "\(d)")
  d = Policy.step(config: c, battery: bat(75), state: &s, now: t0)
  check("charging resumes at the bottom of the band", d.native == .limit(80), "\(d)")
  d = Policy.step(config: c, battery: bat(76, charging: true), state: &s, now: t0)
  check("charges back to the limit", d.native == .limit(80) && d.summary == "Charging to 80%", "\(d)")

  var off = Config(); off.sailingMode = false; var s2 = PolicyState()
  _ = Policy.step(config: off, battery: bat(80), state: &s2, now: t0)
  d = Policy.step(config: off, battery: bat(79), state: &s2, now: t0)
  check("Sailing Mode off: macOS tops up to the limit", d.native == .limit(80), "\(d)")

  var s3 = PolicyState()
  _ = Policy.step(config: c, battery: bat(80, plugged: false), state: &s3, now: t0)
  _ = Policy.step(config: c, battery: bat(78, plugged: false), state: &s3, now: t0)
  d = Policy.step(config: c, battery: bat(78), state: &s3, now: t0)
  check("plugged in inside the band: stays on the charger without charging", d.native == .limit(78) && !d.adapterCut, "\(d)")
}
print("Sailing Mode: a limit moved and moved back")
do {
  // 2026-12-18: at 80%, the slider went to 75% and back to 80% within a second. The target left by 75%
  // (75, raised to the 78% floor) sat below the charge, and macOS drained the battery on the charger.
  var c = Config(); c.sailing = 2
  var c75 = c; c75.limit = 75
  var s = PolicyState()
  _ = Policy.step(config: c, battery: bat(80), state: &s, now: t0)
  let down = Policy.step(config: c75, battery: bat(80), state: &s, now: t0.addingTimeInterval(1))
  let back = Policy.step(config: c, battery: cutBat(80), state: &s, now: t0.addingTimeInterval(2))
  check("80 → 75%: discharges to 75%", down.adapterCut && down.native == .limit(75), "\(down)")
  check("back to 80% at 80%: holds at 80%, no drain", back.native == .limit(80) && !back.adapterCut
        && back.phase == .holding(percent: 80), "\(back)")

  // Moved down to 70% and back while sailing at 79%: holds at 79%, not at the 78% floor.
  var c70 = c; c70.limit = 70
  var s2 = PolicyState()
  _ = Policy.step(config: c, battery: bat(80), state: &s2, now: t0)
  _ = Policy.step(config: c, battery: bat(79), state: &s2, now: t0.addingTimeInterval(60))
  _ = Policy.step(config: c70, battery: bat(79), state: &s2, now: t0.addingTimeInterval(61))
  let back2 = Policy.step(config: c, battery: cutBat(79), state: &s2, now: t0.addingTimeInterval(62))
  check("back to 80% at 79%: sails at 79%, no drain", back2.native == .limit(79) && !back2.adapterCut, "\(back2)")

  // Normal sailing is unchanged: the target follows the charge down, and never up.
  var s3 = PolicyState()
  let seq = [80, 79, 80, 78].map { p in Policy.step(config: c, battery: bat(p), state: &s3, now: t0).native }
  check("sailing still follows the charge down, never up", seq == [.limit(80), .limit(79), .limit(79), .limit(80)], "\(seq)")
}
print("macOS calibration (charge to full)")
do {
  var s = PolicyState(); let c = Config()
  var d = Policy.step(config: c, battery: bat(90, charging: true, macCal: true), state: &s, now: t0)
  check("Battery Tidemark doesn't fight macOS's calibration", !d.adapterCut && d.summary.hasPrefix("macOS is calibrating"), "\(d)")
  d = Policy.step(config: c, battery: bat(100, full: true), state: &s, now: t0.addingTimeInterval(3600))
  check("after it, Automatic Discharge brings the battery back to the limit", d.adapterCut && d.native == .limit(80), "\(d)")
  var s2 = PolicyState()
  _ = Policy.step(config: noDischarge, battery: bat(95, charging: true, macCal: true), state: &s2, now: t0)
  d = Policy.step(config: noDischarge, battery: bat(100, full: true), state: &s2, now: t0)
  check("without Automatic Discharge, the charge is paused where calibration left it", !d.adapterCut && d.native == .limit(100), "\(d)")
}
print("Adapter switch safety")
do { // regression (27 Nov 2026): cutting the adapter made macOS report "unplugged", and the helper reconnected it every second
  var s = PolicyState(); let c = Config()
  var t = t0
  var d = Policy.step(config: c, battery: bat(89), state: &s, now: t)
  check("discharge starts", d.adapterCut)
  var flips = 0; var last = true
  for i in 1...300 {
    t += 1; d = Policy.step(config: c, battery: cutBat(i < 200 ? 89 : 85), state: &s, now: t)
    if d.adapterCut != last { flips += 1; last = d.adapterCut }
  }
  check("adapter stays off although macOS reports unplugged", flips == 0 && d.adapterCut, "flips=\(flips) \(d)")
  d = Policy.step(config: c, battery: bat(84, plugged: false, attached: false), state: &s, now: t + 1)
  check("a real unplug releases the adapter", !d.adapterCut && s.cut == nil && d.summary == "On battery", "\(d)")
}
do { // wrong plug readings: rate-limited, then locked out
  var s = PolicyState(); let c = Config()
  var t = t0; var cuts = 0; var last = false
  for _ in 0..<900 {
    let b = last ? bat(89, plugged: false, attached: false) : bat(89)
    let d = Policy.step(config: c, battery: b, state: &s, now: t)
    if d.adapterCut && !last { cuts += 1 }
    last = d.adapterCut; t += 1
  }
  check("at most \(Policy.flapMaxCuts - 1) cuts, then lockout", cuts == Policy.flapMaxCuts - 1 && s.lockoutUntil != nil, "cuts=\(cuts)")
  let d = Policy.step(config: c, battery: bat(89), state: &s, now: t)
  check("lockout keeps the Mac on the charger", !d.adapterCut && d.summary.hasPrefix("Adapter control paused"), "\(d)")
  let later = Policy.step(config: c, battery: bat(89), state: &s, now: t0.addingTimeInterval(Policy.lockoutDuration + 900))
  check("lockout ends", later.adapterCut && s.lockoutUntil == nil, "\(later)")
}
do { // cooldown between reconnecting and cutting again
  var s = PolicyState(); let c = Config()
  _ = Policy.step(config: c, battery: bat(81), state: &s, now: t0)
  _ = Policy.step(config: c, battery: cutBat(80), state: &s, now: t0.addingTimeInterval(60))
  var d = Policy.step(config: c, battery: bat(81), state: &s, now: t0.addingTimeInterval(70))
  check("no new cut within the cooldown", !d.adapterCut && d.summary.hasPrefix("Waiting"), "\(d)")
  d = Policy.step(config: c, battery: bat(81), state: &s, now: t0.addingTimeInterval(95))
  check("cuts again after the cooldown", d.adapterCut, "\(d)")
}
do {
  var s = PolicyState(); var c = Config(); c.forceDischarge = true
  var d = Policy.step(config: c, battery: bat(50), state: &s, now: t0)
  check("manual run-on-battery cuts adapter", d.adapterCut)
  d = Policy.step(config: c, battery: bat(10), state: &s, now: t0)
  check("never cuts at safety floor", !d.adapterCut, "\(d)")
  d = Policy.step(config: Config(), battery: bat(95, plugged: false), state: &s, now: t0)
  check("never cuts when unplugged", !d.adapterCut && d.summary == "On battery", "\(d)")
  check("no sleep hold while charging", !Policy.step(config: Config(), battery: bat(79, charging: true), state: &s, now: t0).preventSleep)
}
print("Modes")
do { // top up
  var s = PolicyState(); var c = Config(); c.command = "topup"; c.commandID = "a"; c.commandAt = t0
  var d = Policy.step(config: c, battery: bat(80, charging: true), state: &s, now: t0)
  check("top up lifts limit", d.native == .off && !d.adapterCut && s.mode == .topUp, "\(d)")
  d = Policy.step(config: c, battery: bat(100, full: true), state: &s, now: t0)
  check("top up ends when full, then discharges back", s.mode == .normal && d.native == .limit(80) && d.adapterCut, "\(d)")
  var s2 = PolicyState(); var stale = c; stale.commandID = "b"; stale.commandAt = t0.addingTimeInterval(-3600)
  _ = Policy.step(config: stale, battery: bat(80), state: &s2, now: t0)
  check("stale command ignored", s2.mode == .normal)
}
do { // calibration
  var s = PolicyState(); var c = Config(); c.command = "calibrate"; c.commandID = "cal"; c.commandAt = t0
  var d = Policy.step(config: c, battery: bat(70), state: &s, now: t0)
  check("calibration drains", d.adapterCut && d.native == .off && s.mode == .calibrateDischarge, "\(d)")
  d = Policy.step(config: c, battery: bat(15), state: &s, now: t0)
  check("calibration charges at 15%", !d.adapterCut && s.mode == .calibrateCharge, "\(d) \(s.mode)")
  d = Policy.step(config: c, battery: bat(100, full: true), state: &s, now: t0)
  check("calibration holds at 100%", s.mode == .calibrateHold && d.native == .off && d.summary.contains("60 min"), "\(d)")
  d = Policy.step(config: c, battery: bat(100, full: true), state: &s, now: t0.addingTimeInterval(3601))
  check("calibration finishes", s.mode == .normal && d.native == .limit(80), "\(d)")
}
do { // heat protection
  var s = PolicyState(); var c = Config(); c.heatProtection = true; c.heatThreshold = 38
  var d = Policy.step(config: c, battery: bat(50, charging: true, temp: 39), state: &s, now: t0)
  check("heat pauses charging at current level", s.heatPaused && d.native == .limit(50), "\(d)")
  d = Policy.step(config: c, battery: bat(50, temp: 37), state: &s, now: t0)
  check("heat pause keeps hysteresis", s.heatPaused)
  d = Policy.step(config: c, battery: bat(50, temp: 35.9), state: &s, now: t0)
  check("heat pause clears when cool", !s.heatPaused && d.native == .limit(80), "\(d)")
}
do { // LED + disable + limits
  var s = PolicyState(); var c = Config(); c.magsafeLED = true
  check("LED orange while charging", Policy.step(config: c, battery: bat(50, charging: true), state: &s, now: t0).led == .orange)
  check("LED green when held", Policy.step(config: c, battery: bat(80), state: &s, now: t0).led == .green)
  c.enabled = false
  let d = Policy.step(config: c, battery: bat(95), state: &s, now: t0)
  check("disabled hands back to macOS", d.native == .system && !d.adapterCut && d.led == .system, "\(d)")
  var junk = Config(); junk.limit = 5; junk.sailing = 99
  check("sanitizes limits", junk.sanitized().limit == 20 && junk.sanitized().sailing == 20)
  var full = Config(); full.limit = 100; var s2 = PolicyState()
  let d2 = Policy.step(config: full, battery: bat(97, charging: true), state: &s2, now: t0)
  check("100% means no limit", d2.native == .off && !d2.adapterCut, "\(d2)")
}
print("pmset -g battlimit")
check("parses a registered limit", BattLimit.registered("Battery level limits:\n  {\n    chargeSocLimitSoc = 80;\n  }\n") == [80])
check("no limit registered", BattLimit.registered("No battery level limits set\n").isEmpty)
do {
  func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
  check("on battery: a limit is never reported as not applied",
        !BattLimit.overdue(targetSetAt: at(0), onACSince: nil, now: at(3600)))
  check("on the charger: not applied after 3 min is reported",
        BattLimit.overdue(targetSetAt: at(0), onACSince: at(-60), now: at(181)))
  check("on the charger: no report within the first 3 min",
        !BattLimit.overdue(targetSetAt: at(0), onACSince: at(-60), now: at(179)))
  check("plugged in after the change: waits 3 min from the plug-in",
        !BattLimit.overdue(targetSetAt: at(0), onACSince: at(3000), now: at(3100))
        && BattLimit.overdue(targetSetAt: at(0), onACSince: at(3000), now: at(3181)))
  check("target changed while on the charger: waits 3 min from the change",
        !BattLimit.overdue(targetSetAt: at(600), onACSince: at(0), now: at(700)))
}

print("Status text and translations (run from the repository root)")
do {
  let N = "\u{a0}"
  func table(_ lang: String) -> [String: String]? {
    NSDictionary(contentsOfFile: "Support/\(lang).lproj/Localizable.strings") as? [String: String]
  }
  let en = table("en") ?? [:], fr = table("fr") ?? [:]
  check("both translation files are readable", !en.isEmpty && !fr.isEmpty)
  check("English and French have the same keys", Set(en.keys) == Set(fr.keys),
        "only en: \(Set(en.keys).subtracting(fr.keys).sorted()), only fr: \(Set(fr.keys).subtracting(en.keys).sorted())")
  check("each English value repeats its key", en.allSatisfy { $0.key == $0.value }, "\(en.filter { $0.key != $0.value }.keys.sorted())")

  // Placeholders: %@, or %1$@ in a translation that reorders values; %% is a literal percent sign.
  func placeholders(_ s: String) -> Int { s.matches(of: #/%(\d\$)?@/#).count }
  func strayPercent(_ s: String) -> Bool { s.replacing(#/%(\d\$)?@|%%/#, with: "").contains("%") }
  let bad = fr.filter { placeholders($0.key) != placeholders($0.value) || strayPercent($0.key) || strayPercent($0.value) }
  check("every translation keeps its values, and a percent sign is written %%", bad.isEmpty, "\(bad.keys.sorted())")

  // French typography: a no-break space before : ; ? ! and %.
  let tight = fr.values.filter { v in
    let t = Array(v.replacing(#/%(\d\$)?@/#, with: "X").replacing("%%", with: "%"))
    return t.indices.contains { i in ":;?!%".contains(t[i]) && (i == 0 || (t[i - 1] != "\u{a0}" && t[i - 1] != "\u{202f}")) }
  }
  check("French: a no-break space before : ; ? ! and %", tight.isEmpty, "\(tight.sorted())")

  // Every key the app uses through L("…") is in the files.
  var used: [String] = []
  for f in (try? FileManager.default.contentsOfDirectory(atPath: "Sources/BatteryTidemark")) ?? [] where f.hasSuffix(".swift") {
    let src = (try? String(contentsOfFile: "Sources/BatteryTidemark/" + f, encoding: .utf8)) ?? ""
    for m in src.matches(of: #/\bL\("((?:[^"\\]|\\.)*)"/#) {
      used.append(String(m.1).replacing("\\\"", with: "\"").replacing("\\\\", with: "\\"))
    }
  }
  check("the app's code uses keys (\(used.count) found)", used.count > 40)
  let missing = Set(used).subtracting(en.keys)
  check("every key the app uses is translated", missing.isEmpty, "\(missing.sorted())")

  // Every phase, in English (exactly what helper 5 wrote) and in French.
  let at1405 = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 14, minute: 5))!
  let phases: [(Phase, String, String)] = [
    (.disabled, "Paused: macOS manages charging", "En pause\(N): macOS gère la charge"),
    (.onBattery, "On battery", "Sur batterie"),
    (.charging(target: 80), "Charging to 80%", "Charge jusqu’à 80\(N)%"),
    (.holding(percent: 80), "Holding at 80%: running on the charger", "Maintien à 80\(N)%\(N): le Mac fonctionne sur le chargeur"),
    (.sailing(percent: 78, resumeAt: 75), "Sailing at 78%: charging resumes at 75%", "Sailing Mode à 78\(N)%\(N): la charge reprend à 75\(N)%"),
    (.notCharging, "Not charging", "Pas en charge"),
    (.fullyCharged, "Fully charged", "Charge complète"),
    (.discharging(target: 80), "Discharging to 80%", "Décharge jusqu’à 80\(N)%"),
    (.heatPaused(temperature: 41), "Charging paused (paused: battery 41 °C)", "Charge en pause (batterie à 41\(N)°C)"),
    (.topUp(pluggedIn: true, heatPaused: nil), "Topping up to 100%", "Charge à 100\(N)% en cours"),
    (.topUp(pluggedIn: true, heatPaused: 41), "Topping up to 100% (paused: battery 41 °C)", "Charge à 100\(N)% en pause (batterie à 41\(N)°C)"),
    (.topUp(pluggedIn: false, heatPaused: nil), "Top up: plug in the charger", "Charge à 100\(N)%\(N): branchez le chargeur"),
    (.topUp(pluggedIn: false, heatPaused: 41), "Top up: plug in the charger (paused: battery 41 °C)",
     "Charge à 100\(N)%\(N): branchez le chargeur (en pause, batterie à 41\(N)°C)"),
    (.calibrationDrain(target: 15), "Calibrating 1/3: draining to 15%", "Calibration 1/3\(N): décharge jusqu’à 15\(N)%"),
    (.calibrationCharge(pluggedIn: true), "Calibrating 2/3: charging to 100%", "Calibration 2/3\(N): charge jusqu’à 100\(N)%"),
    (.calibrationCharge(pluggedIn: false), "Calibrating 2/3: plug in the charger", "Calibration 2/3\(N): branchez le chargeur"),
    (.calibrationHold(minutesLeft: 60), "Calibrating 3/3: holding at 100% (60 min left)", "Calibration 3/3\(N): maintien à 100\(N)% (encore 60\(N)min)"),
    (.macCalibrating, "macOS is calibrating the battery: it charges to 100% and ignores limits until done",
     "macOS calibre la batterie\(N): il la charge jusqu’à 100\(N)% et ignore les limites jusqu’à la fin"),
    (.runOnBattery, "Running on battery (manual)", "Utilisation de la batterie (manuelle)"),
    (.runOnBatteryStopped(floor: 10), "Run on battery: stopped at 10%", "Utiliser la batterie\(N): arrêt à 10\(N)%"),
    (.waitingToSwitch(seconds: 12), "Waiting 12 s before switching the adapter", "Attente de 12\(N)s avant de basculer le chargeur"),
    (.adapterPaused(until: at1405), "Adapter control paused until 14:05: the charger state kept changing",
     "Contrôle du chargeur suspendu jusqu’à 14:05\(N): son état changeait sans cesse"),
    (.noBattery, "No battery found", "Aucune batterie détectée"),
    (.helperStopped, "Helper stopped", "Assistant de charge arrêté"),
  ]
  // The switch has no default: a new phase doesn't compile until it is named here, and then needs a row above.
  func kind(_ p: Phase) -> String {
    switch p {
    case .disabled: "disabled"; case .onBattery: "onBattery"; case .charging: "charging"; case .holding: "holding"
    case .sailing: "sailing"; case .notCharging: "notCharging"; case .fullyCharged: "fullyCharged"
    case .discharging: "discharging"; case .heatPaused: "heatPaused"; case .topUp: "topUp"
    case .calibrationDrain: "calibrationDrain"; case .calibrationCharge: "calibrationCharge"; case .calibrationHold: "calibrationHold"
    case .macCalibrating: "macCalibrating"; case .runOnBattery: "runOnBattery"; case .runOnBatteryStopped: "runOnBatteryStopped"
    case .waitingToSwitch: "waitingToSwitch"; case .adapterPaused: "adapterPaused"; case .noBattery: "noBattery"
    case .helperStopped: "helperStopped"; case .unknown: "unknown"
    }
  }
  check("every phase has a row", Set(phases.map { kind($0.0) }).count == 20)
  var unknownKeys: [String] = []
  let frStrings = Strings(lang: .fr) { k in if fr[k] == nil { unknownKeys.append(k) }; return fr[k] }
  for (p, e, f) in phases {
    let te = PhaseText.text(p, .english), tf = PhaseText.text(p, frStrings)
    check("\(kind(p)): English and French", te == e && tf == f, "en \(te ?? "nil") | fr \(tf ?? "nil")")
  }
  check("every phase key is translated", unknownKeys.isEmpty, "\(unknownKeys)")
  check("an unknown phase falls back to the helper's summary", PhaseText.text(.unknown, frStrings) == nil)

  // The phase in status.json: round trip, a kind from a newer helper, and a helper 5 file without it.
  let roundTrip = phases.allSatisfy { p in
    (try? JSON.decoder().decode(Phase.self, from: JSON.encoder().encode(p.0))) == p.0
  }
  check("every phase survives status.json", roundTrip)
  check("a phase from a newer helper reads as unknown",
        (try? JSON.decoder().decode(Phase.self, from: Data(#"{"kind":"warpDrive","percent":3}"#.utf8))) == .unknown)
  let v5 = #"{"helperVersion":5,"updated":2000000000,"mode":"normal","summary":"Holding at 80%: running on the charger","nativeTarget":"limit 80","adapterCut":false,"heatPaused":false,"adapterControl":true,"ledControl":true,"errors":[],"registeredLimit":80}"#
  let s5 = try? JSON.decoder().decode(HelperStatus.self, from: Data(v5.utf8))
  check("a helper 5 status file still reads, without a phase", s5 != nil && s5?.phase == nil && s5?.summary.hasPrefix("Holding") == true)
  let v7 = v5.replacing(#""registeredLimit":80"#, with: #""registeredLimit":80,"phase":{"kind":"warpDrive"}"#)
  check("a status file with an unknown phase still reads", (try? JSON.decoder().decode(HelperStatus.self, from: Data(v7.utf8)))?.phase == .unknown)

  // Numbers and units.
  let fe = Fmt(lang: .en), ff = Fmt(lang: .fr)
  check("English numbers are unchanged", fe.percent(80) == "80%" && fe.celsius(30.46, decimals: 1) == "30.5 °C"
        && fe.watts(9) == "9.0 W" && fe.watts(1.24, signed: true) == "+1.2 W" && fe.watts(-3.4, signed: true) == "-3.4 W"
        && fe.duration(minutes: 65) == "1 h 5 min" && fe.milliampHours(4500) == "4500 mAh")
  check("French numbers: decimal comma and no-break spaces", ff.percent(80) == "80\(N)%" && ff.celsius(30.46, decimals: 1) == "30,5\(N)°C"
        && ff.watts(9.5) == "9,5\(N)W" && ff.watts(-3.4, signed: true) == "-3,4\(N)W" && ff.duration(minutes: 65) == "1\(N)h 5\(N)min")
  check("compact watts: whole from 10 W, a decimal below", ff.watts(52.04, compact: true) == "52\(N)W"
        && ff.watts(36.7, signed: true, compact: true) == "+37\(N)W" && ff.watts(-12.4, signed: true, compact: true) == "-12\(N)W"
        && ff.watts(9.5, compact: true) == "9,5\(N)W" && ff.watts(0.4, signed: true, compact: true) == "+0,4\(N)W"
        && fe.watts(52.04, compact: true) == "52 W")
}

print("Notifications")
do {
  /// One reading: percent, charger plugged in, phase; seconds since the start.
  func snap(_ p: Int, _ charger: Bool = true, _ phase: Phase? = nil, mode: Mode = .normal) -> NotificationSnapshot {
    var s = NotificationSnapshot(percent: p, charger: charger); s.phase = phase; s.mode = mode; return s
  }
  /// Feeds readings 3 s apart (or at the given seconds) and returns every alert sent.
  func run(_ readings: [NotificationSnapshot], at times: [TimeInterval]? = nil, settings: NotificationSettings = NotificationSettings(),
           state: inout NotificationState) -> [NotificationAlert] {
    var out: [NotificationAlert] = []
    for (i, r) in readings.enumerated() {
      out += NotificationEvents.detect(r, settings: settings, now: t0.addingTimeInterval(times?[i] ?? Double(i) * 3), state: &state)
    }
    return out
  }
  func run(_ readings: [NotificationSnapshot], at times: [TimeInterval]? = nil, settings: NotificationSettings = NotificationSettings()) -> [NotificationAlert] {
    var s = NotificationState(); return run(readings, at: times, settings: settings, state: &s)
  }
  let hold = Phase.holding(percent: 80), charge = Phase.charging(target: 80)

  check("nothing at launch, whatever is going on", run([snap(80, true, hold)]).isEmpty
        && run([{ var s = snap(80, true, hold); s.macCalibrating = true; s.heatPaused = true; s.limitProblem = true; return s }()]).isEmpty)
  check("limit reached after charging", run([snap(79, true, charge), snap(80, true, hold)]) == [.limitReached(percent: 80)])
  check("limit reached after Automatic Discharge", run([snap(81, true, .discharging(target: 80)), snap(80, true, hold)]) == [.limitReached(percent: 80)])
  check("plugged in at the limit: no notification", run([snap(80, false, .onBattery), snap(80, true, hold)]).isEmpty)
  check("a Sailing Mode cycle sends nothing",
        run([snap(80, true, hold), snap(79, true, .sailing(percent: 79, resumeAt: 75)), snap(75, true, charge), snap(80, true, hold)]).isEmpty)
  check("plugged in inside the Sailing band, then charging: nothing",
        run([snap(80, true, hold), snap(77, false, .onBattery), snap(77, true, .sailing(percent: 77, resumeAt: 75)),
             snap(75, true, charge), snap(80, true, hold)]).isEmpty)
  check("plugged in below the band: limit reached",
        run([snap(80, true, hold), snap(60, false, .onBattery), snap(60, true, charge), snap(80, true, hold)]) == [.limitReached(percent: 80)])
  do {
    var st = NotificationState()
    let cycle = [snap(79, true, charge), snap(80, true, hold), snap(70, false, .onBattery), snap(70, true, charge), snap(80, true, hold)]
    let twice = run(cycle, at: [0, 3, 6, 9, 12], state: &st)
    let later = run([snap(70, false, .onBattery), snap(70, true, charge), snap(80, true, hold)], at: [700, 703, 706], state: &st)
    check("the same notification at most once in 10 minutes", twice == [.limitReached(percent: 80)] && later == [.limitReached(percent: 80)])
  }
  check("Top Up finished", run([snap(99, true, .topUp(pluggedIn: true, heatPaused: nil), mode: .topUp), snap(100, true, hold)]) == [.topUpDone])
  check("Top Up cancelled: nothing", run([snap(90, true, .topUp(pluggedIn: true, heatPaused: nil), mode: .topUp), snap(90, true, .discharging(target: 80))]).isEmpty)
  check("charger unplugged during Top Up", run([snap(90, true, nil, mode: .topUp), snap(90, false, nil, mode: .topUp)]) == [.chargerUnplugged(calibrating: false)])
  check("charger unplugged during a calibration", run([snap(50, true, nil, mode: .calibrateCharge), snap(50, false, nil, mode: .calibrateCharge)])
        == [.chargerUnplugged(calibrating: true)])
  check("charger unplugged otherwise: nothing", run([snap(80, true, hold), snap(80, false, .onBattery)]).isEmpty)
  do {
    var a = snap(80, true, hold), b = a; b.macCalibrating = true
    var c = a; c.heatPaused = true; c.temperature = 41
    check("macOS starts calibrating", run([a, b]) == [.macCalibrating])
    check("heat pause starts", run([a, c]) == [.heatPaused(temperature: 41)])
    a.limitProblem = false; b = a; b.limitProblem = true
    check("a problem is reported once it has lasted a minute", run([a, b, b], at: [0, 3, 50]).isEmpty && run([a, b, b, b], at: [0, 3, 64, 70]) == [.limitProblem])
    check("a problem already there at launch isn't reported", run([b, b, b], at: [0, 70, 200]).isEmpty)
  }
  var low = NotificationSettings(); low.set(.lowBattery, true); low.lowBatteryThreshold = 15
  check("low battery is off by default", run([snap(16, false), snap(15, false)]).isEmpty)
  check("low battery: once when crossing the threshold, on battery only",
        run([snap(16, false), snap(15, false), snap(14, false)], settings: low) == [.lowBattery(percent: 15)]
        && run([snap(16, true), snap(15, true)], settings: low).isEmpty)
  var off = NotificationSettings(); off.set(.limitReached, false)
  check("a notification turned off is never sent", run([snap(79, true, charge), snap(80, true, hold)], settings: off).isEmpty)
  check("settings from an older version read with defaults",
        (try? JSONDecoder().decode(NotificationSettings.self, from: Data("{}".utf8))) == NotificationSettings())

  // Texts, in English and French.
  let N = "\u{a0}"
  let fr = NSDictionary(contentsOfFile: "Support/fr.lproj/Localizable.strings") as? [String: String] ?? [:]
  var missing: [String] = []
  let frS = Strings(lang: .fr) { k in if fr[k] == nil { missing.append(k) }; return fr[k] }
  let texts: [(NotificationAlert, String, String)] = [
    (.limitReached(percent: 80), "Battery at 80%: your Mac is running on the charger.", "Batterie à 80\(N)%\(N): votre Mac fonctionne sur le chargeur."),
    (.topUpDone, "Battery charged to 100%.", "Batterie chargée à 100\(N)%."),
    (.chargerUnplugged(calibrating: false), "Charger unplugged: charging to 100% is paused.", "Chargeur débranché\(N): la charge à 100\(N)% est en pause."),
    (.chargerUnplugged(calibrating: true), "Charger unplugged: plug it back in so the calibration can finish.",
     "Chargeur débranché\(N): rebranchez-le pour que la calibration puisse se terminer."),
    (.macCalibrating, "macOS is calibrating the battery: it will charge to 100%.", "macOS calibre la batterie\(N): elle va charger jusqu’à 100\(N)%."),
    (.heatPaused(temperature: 41), "Charging paused: battery at 41 °C.", "Charge en pause\(N): batterie à 41\(N)°C."),
    (.heatPaused(temperature: nil), "Charging paused: the battery is too warm.", "Charge en pause\(N): la batterie est trop chaude."),
    (.limitProblem, "The charge limit isn't being applied. Open Battery Tidemark for details.",
     "La limite de charge n’est pas appliquée. Ouvrez Battery Tidemark pour le détail."),
    (.lowBattery(percent: 15), "Battery at 15%.", "Batterie à 15\(N)%."),
  ]
  for (a, e, f) in texts {
    let te = NotificationText.body(a, .english), tf = NotificationText.body(a, frS)
    check("notification \(a.event.rawValue): English and French", te == e && tf == f, "en \(te) | fr \(tf)")
  }
  check("every notification text is translated", missing.isEmpty, "\(missing)")
}

print("Other charge limiters")
do {
  func app(_ name: String?, _ id: String? = nil, exe: String? = nil) -> RunningApp { RunningApp(name: name, bundleID: id, executable: exe) }
  func names(_ c: [Conflict]) -> [String] { c.map { "\($0.name)\($0.running ? "" : " (installed)")" } }

  check("a running app named AlDente", names(Conflicts.detect(apps: [app("AlDente")], files: [])) == ["AlDente"])
  check("found by bundle ID or executable too",
        names(Conflicts.detect(apps: [app("Helper", "com.example.aldente-pro"), app(nil, exe: "BatFi")], files: [])) == ["AlDente", "BatFi"])
  check("a helper installed with its app closed",
        names(Conflicts.detect(apps: [], files: ["com.example.AlDente-Pro.helper"])) == ["AlDente (installed)"])
  check("app and helper: one warning, shown as running",
        names(Conflicts.detect(apps: [app("AlDente")], files: ["com.example.aldente.helper.plist"])) == ["AlDente"])
  let all = names(Conflicts.detect(apps: [], files: ["x.batfi.helper", "Energiza.app", "battopt", "me.example.batterytoolkitd",
                                                     "battery-toolkit", "OpenDente", "cc.example.batt.plist"]))
  check("every pattern of the brief", all == ["BatFi (installed)", "batt (installed)", "Battery Toolkit (installed)",
                                              "BattOpt (installed)", "Energiza (installed)", "OpenDente (installed)"], "\(all)")
  check("batt: the app or program itself", names(Conflicts.detect(apps: [app("batt"), app("x", exe: "batt")], files: [])) == ["batt"])
  let notLimiters = Conflicts.detect(
    apps: [app("Battery Tidemark", "local.plateau.app", exe: "BatteryTidemark"), app("Battery Monitor", "com.example.batterymonitor"),
           app("batterySaver"), app("Batteries"), app("Combat Training", exe: "combatt")],
    files: ["local.plateau.helper", "local.plateau.helper.plist", "com.example.batterymonitor.plist", "com.example.batterysaver.helper",
            "com.microsoft.autoupdate.helper", "com.wacom.UpdateHelper.plist", "Wacom_IOManager.app"])
  check("no false positives (Battery Tidemark, Battery Monitor, batterySaver…)", notLimiters.isEmpty, "\(names(notLimiters))")
}

print(failures == 0 ? "\nAll policy checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
