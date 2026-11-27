import Foundation
import PlateauCore

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
  print(ok ? "  ok  \(name)" : "FAIL  \(name) \(detail())"); if !ok { failures += 1 }
}
func bat(_ p: Int, plugged: Bool = true, charging: Bool = false, full: Bool = false, temp: Double? = 30) -> BatteryInfo {
  var b = BatteryInfo(percent: p, pluggedIn: plugged, charging: charging, fullyCharged: full); b.temperature = temp; return b
}
let t0 = Date(timeIntervalSince1970: 2_000_000_000)

do { // native limit holds: no adapter cut
  var s = PolicyState(); let c = Config()
  let d = Policy.step(config: c, battery: bat(80), state: &s, now: t0)
  check("holds at limit via native limit", d.native == .limit(80) && !d.adapterCut && d.summary == "Holding at 80%", "\(d)")
  let d2 = Policy.step(config: c, battery: bat(60, charging: true), state: &s, now: t0)
  check("charges below limit", d2.native == .limit(80) && !d2.adapterCut && d2.summary == "Charging to 80%", "\(d2)")
}
do { // above limit, not charging -> discharge to limit, release at limit
  var s = PolicyState(); let c = Config()
  var d = Policy.step(config: c, battery: bat(95), state: &s, now: t0)
  check("discharges when above limit", d.adapterCut && d.summary == "Discharging to 80%", "\(d)")
  d = Policy.step(config: c, battery: bat(81), state: &s, now: t0)
  check("keeps discharging at 81", d.adapterCut)
  d = Policy.step(config: c, battery: bat(80), state: &s, now: t0)
  check("reconnects at limit", !d.adapterCut, "\(d)")
  var c2 = c; c2.dischargeAboveLimit = false; var s2 = PolicyState()
  d = Policy.step(config: c2, battery: bat(95), state: &s2, now: t0)
  check("no discharge when option off", !d.adapterCut)
}
do { // macOS ignores a 60% limit -> fallback band [55, 60]
  var s = PolicyState(); var c = Config(); c.limit = 60; c.sailing = 5
  var d = Policy.step(config: c, battery: bat(61, charging: true), state: &s, now: t0)
  check("gives macOS time to apply the limit", !d.adapterCut, "\(d)")
  d = Policy.step(config: c, battery: bat(61, charging: true), state: &s, now: t0.addingTimeInterval(181))
  check("fallback cuts when macOS keeps charging past limit", d.adapterCut && d.summary == "Discharging to 55%", "\(d)")
  d = Policy.step(config: c, battery: bat(58), state: &s, now: t0)
  check("fallback keeps cut inside band", d.adapterCut)
  d = Policy.step(config: c, battery: bat(55), state: &s, now: t0)
  check("fallback reconnects at bottom of band", !d.adapterCut)
}
do { // safety
  var s = PolicyState(); var c = Config(); c.forceDischarge = true
  var d = Policy.step(config: c, battery: bat(50), state: &s, now: t0)
  check("manual run-on-battery cuts adapter", d.adapterCut)
  d = Policy.step(config: c, battery: bat(10), state: &s, now: t0)
  check("never cuts at safety floor", !d.adapterCut, "\(d)")
  d = Policy.step(config: Config(), battery: bat(95, plugged: false), state: &s, now: t0)
  check("never cuts when unplugged", !d.adapterCut && d.summary == "On battery", "\(d)")
}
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
do { // LED + disable
  var s = PolicyState(); var c = Config(); c.magsafeLED = true
  check("LED orange while charging", Policy.step(config: c, battery: bat(50, charging: true), state: &s, now: t0).led == .orange)
  check("LED green when held", Policy.step(config: c, battery: bat(80), state: &s, now: t0).led == .green)
  c.enabled = false
  let d = Policy.step(config: c, battery: bat(95), state: &s, now: t0)
  check("disabled hands back to macOS", d.native == .system && !d.adapterCut && d.led == .system, "\(d)")
  var junk = Config(); junk.limit = 5; junk.sailing = 99
  check("sanitizes limits", junk.sanitized().limit == 20 && junk.sanitized().sailing == 20)
}
do { // limit 100 = no limit
  var s = PolicyState(); var c = Config(); c.limit = 100
  let d = Policy.step(config: c, battery: bat(97, charging: true), state: &s, now: t0)
  check("100% means native limit off", d.native == .off && !d.adapterCut, "\(d)")
}
print(failures == 0 ? "\nAll policy checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
