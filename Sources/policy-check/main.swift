import Foundation
import PlateauCore

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
  print(ok ? "  ok  \(name)" : "FAIL  \(name) \(detail())"); if !ok { failures += 1 }
}
func bat(_ p: Int, plugged: Bool = true, charging: Bool = false, full: Bool = false, temp: Double? = 30,
         attached: Bool? = nil) -> BatteryInfo {
  var b = BatteryInfo(percent: p, pluggedIn: plugged, charging: charging, fullyCharged: full); b.temperature = temp
  b.adapterAttached = attached ?? plugged; return b
}
/// What macOS reports while Plateau has the adapter switched off: "not connected", but the charger is there.
func cutBat(_ p: Int) -> BatteryInfo { bat(p, plugged: false, attached: true) }
let t0 = Date(timeIntervalSince1970: 2_000_000_000)
/// The limit Plateau asks macOS for, with the default 80% limit.
let held = NativeTarget.limit(80 - Config().nativeOffset)

do { // native limit holds: no adapter cut
  var s = PolicyState(); let c = Config()
  let d = Policy.step(config: c, battery: bat(80), state: &s, now: t0)
  check("holds at limit via native limit", d.native == held && !d.adapterCut && d.summary == "Holding at 80%", "\(d)")
  let d2 = Policy.step(config: c, battery: bat(60, charging: true), state: &s, now: t0)
  check("charges below limit", d2.native == held && !d2.adapterCut && d2.summary == "Charging to 80%", "\(d2)")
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
do { // macOS doesn't stop at a 60% limit -> fallback band [55, 60]
  var s = PolicyState(); var c = Config(); c.limit = 60; c.sailing = 5
  var d = Policy.step(config: c, battery: bat(59, charging: true), state: &s, now: t0)
  check("charges up to the limit", !d.adapterCut, "\(d)")
  d = Policy.step(config: c, battery: bat(60, charging: true), state: &s, now: t0)
  check("stops the charge as soon as it reaches the limit", d.adapterCut && d.summary == "Discharging to 55%", "\(d)")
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
  check("top up ends when full, then discharges back", s.mode == .normal && d.native == held && d.adapterCut, "\(d)")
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
  check("calibration finishes", s.mode == .normal && d.native == held, "\(d)")
}
do { // heat protection
  var s = PolicyState(); var c = Config(); c.heatProtection = true; c.heatThreshold = 38
  var d = Policy.step(config: c, battery: bat(50, charging: true, temp: 39), state: &s, now: t0)
  check("heat pauses charging at current level", s.heatPaused && d.native == .limit(50), "\(d)")
  d = Policy.step(config: c, battery: bat(50, temp: 37), state: &s, now: t0)
  check("heat pause keeps hysteresis", s.heatPaused)
  d = Policy.step(config: c, battery: bat(50, temp: 35.9), state: &s, now: t0)
  check("heat pause clears when cool", !s.heatPaused && d.native == held, "\(d)")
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
do { // regression (27 Nov 2026): cutting the adapter made macOS report "unplugged", and the helper
     // reconnected it every second. The charger must stay off until the bottom of the band.
  var s = PolicyState(); let c = Config()
  var t = t0
  var d = Policy.step(config: c, battery: bat(80, charging: true), state: &s, now: t)
  check("fallback cuts at the limit", d.adapterCut, "\(d)")
  var flips = 0; var last = true
  for i in 1...300 {   // five minutes of 1 s ticks while macOS says "not connected"
    t += 1; d = Policy.step(config: c, battery: cutBat(i < 200 ? 83 : 76), state: &s, now: t)
    if d.adapterCut != last { flips += 1; last = d.adapterCut }
  }
  check("adapter stays off while cut although macOS reports unplugged", flips == 0 && d.adapterCut, "flips=\(flips) \(d)")
  t += 1; d = Policy.step(config: c, battery: cutBat(75), state: &s, now: t)
  check("reconnects at the bottom of the band", !d.adapterCut, "\(d)")
}
do { // a real unplug while cut releases the adapter switch
  var s = PolicyState(); let c = Config()
  var d = Policy.step(config: c, battery: bat(95), state: &s, now: t0)
  check("cut above limit", d.adapterCut)
  d = Policy.step(config: c, battery: bat(94, plugged: false, attached: false), state: &s, now: t0.addingTimeInterval(5))
  check("real unplug releases the adapter", !d.adapterCut && s.cut == nil && d.summary == "On battery", "\(d)")
}
do { // if the plug readings are wrong, the switch is rate-limited, then locked out
  var s = PolicyState(); let c = Config()
  var t = t0; var cuts = 0; var last = false
  for _ in 0..<900 {   // 15 minutes of 1 s ticks, readings flipping like on 27 Nov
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
do { // once macOS has ignored its limit, Plateau stops the charge right at the limit
  var s = PolicyState(); let c = Config()
  var t = t0
  var d = Policy.step(config: c, battery: bat(79, charging: true), state: &s, now: t)
  check("charging below the limit is fine", !d.adapterCut && !s.nativeUnreliable, "\(d)")
  t += 60; d = Policy.step(config: c, battery: bat(80, charging: true), state: &s, now: t)
  check("still charging at the limit: cut now, macOS marked unreliable", d.adapterCut && s.nativeUnreliable, "\(d)")
  t += 600; _ = Policy.step(config: c, battery: cutBat(75), state: &s, now: t)
  t += 60; d = Policy.step(config: c, battery: bat(76, charging: true), state: &s, now: t)
  check("charges again from the bottom of the band", !d.adapterCut, "\(d)")
  t += 300; d = Policy.step(config: c, battery: bat(80, charging: true), state: &s, now: t)
  check("never charges past the limit", d.adapterCut, "\(d)")
  var s3 = PolicyState()
  d = Policy.step(config: c, battery: bat(80), state: &s3, now: t0)
  check("macOS stopped at the limit: Mac on the charger alone", !d.adapterCut && d.summary == "Holding at 80%", "\(d)")
  var s2 = PolicyState(); s2.nativeUnreliable = true
  _ = Policy.step(config: c, battery: bat(80), state: &s2, now: t0)
  _ = Policy.step(config: c, battery: bat(80), state: &s2, now: t0.addingTimeInterval(Policy.nativeTrustAfter))
  check("trusts macOS again after it holds the limit", !s2.nativeUnreliable)
}
do { // idle sleep is held only while it matters
  var s = PolicyState(); let c = Config()
  check("no sleep hold far below the limit", !Policy.step(config: c, battery: bat(60, charging: true), state: &s, now: t0).preventSleep)
  check("sleep held when charging near the limit", Policy.step(config: c, battery: bat(79, charging: true), state: &s, now: t0).preventSleep)
  check("no sleep hold when macOS holds the limit", !Policy.step(config: c, battery: bat(80), state: &s, now: t0).preventSleep)
  check("no sleep hold on battery", !Policy.step(config: c, battery: bat(85, plugged: false), state: &s, now: t0).preventSleep)
  var s2 = PolicyState()
  let d = Policy.step(config: c, battery: bat(90), state: &s2, now: t0)
  check("sleep held while discharging to the limit", d.adapterCut && d.preventSleep, "\(d)")
  var full = Config(); full.limit = 100; var s3 = PolicyState()
  check("no sleep hold without a limit", !Policy.step(config: full, battery: bat(99, charging: true), state: &s3, now: t0).preventSleep)
}
do { // macOS is asked for a little less than the limit, so it stops by itself at the limit
  var s = PolicyState(); var c = Config()
  check("default asks macOS for 77% with an 80% limit", Policy.step(config: c, battery: bat(70), state: &s, now: t0).native == .limit(77))
  c.nativeOffset = 0
  check("offset 0 asks for the limit itself", Policy.step(config: c, battery: bat(70), state: &s, now: t0).native == .limit(80))
  c.nativeOffset = 99; c.limit = 20
  check("offset is clamped and never goes below 20%", c.sanitized().nativeOffset == 10 &&
        Policy.step(config: c, battery: bat(70, plugged: false), state: &s, now: t0).native == .limit(20))
}
print(failures == 0 ? "\nAll policy checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
