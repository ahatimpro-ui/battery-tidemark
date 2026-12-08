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

print(failures == 0 ? "\nAll policy checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
