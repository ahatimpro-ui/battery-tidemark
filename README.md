# Battery Tidemark

A free menu-bar app that limits how far your MacBook charges, to slow battery ageing. It's built for Apple silicon MacBooks, and was built and tested on an M5 running macOS 27.

## Features

| Feature | What it does |
|---|---|
| Charge limit (20–100%) | Charging stops at the limit and the Mac then runs on adapter power. |
| Automatic Discharge | If the battery is above the limit, the Mac runs on battery until it's back down, then the charge is paused there. |
| Sailing Mode | After reaching the limit, charging only resumes a few percent lower (5% by default), instead of constant small top-ups. |
| Run on battery | Uses the battery while plugged in. It stops at 10%. |
| Top up | Charges to 100% once, for example before a trip, then returns to your limit. |
| Calibrate | Drains to 15%, charges to 100%, holds there for an hour, then returns to your limit. |
| Heat protection | Pauses charging when the battery is hotter than the temperature you choose. |
| MagSafe light | Optional. Orange means charging, green means holding at the limit, and off means running on battery. |
| Battery info | Health, cycles, temperature, capacity and live power flow. |

## How it works on macOS 27

Battery Tidemark follows the same rules as AlDente: it doesn't cut the charger to hold the limit. It pauses the charge, so the charger powers the Mac directly and the battery is neither charged nor used. macOS then shows "AC attached; not charging".

macOS 27 locked the SMC keys that charge limiters used to pause charging (`CH0B`/`CH0C`, `CHTE`) behind a private Apple entitlement, even for root. Writing them, or taking a `ChargeInhibit` power assertion, has no effect. What still pauses the charge is macOS's own charge limit. The helper writes the target into PowerUIAgent's preferences (`MCLFeatureState`, `mclLimitValue` in root's `com.apple.smartcharging.topoffprotection`) and posts `com.apple.smartcharging.defaultschanged`. PowerUIAgent hands the target to the firmware (SMC `CHLT`), which stops charging exactly there, awake or asleep, and across a restart. Values below 80% work this way too. macOS applies a new target within a minute or two. `pmset -g battlimit` shows the limit in effect, and the helper logs it.

| Situation | What happens |
|---|---|
| Below the limit | The Mac charges to the limit, then the charge is paused and the Mac runs on the charger. |
| Above the limit | The charge is paused at the current level. With **Automatic Discharge** on, the helper switches the charger's input off in software (SMC `CHIE`), the Mac runs on battery down to the limit, then the charge is paused there. This is the only time Battery Tidemark switches the charger off, and the Mac stays awake until the limit is reached. |
| **Sailing Mode** (on by default) | Once the limit is reached, the target follows the charge down, so macOS doesn't top it up again and again. Charging only resumes when the charge falls the set gap below the limit. The target is never set below the current charge, so the firmware never drains the battery. |
| Sleep | The firmware keeps enforcing the limit, so a sleeping Mac stops at the limit. A discharge pauses while the Mac sleeps. |
| Mac shut down | Not tested yet. Charge limiters such as AlDente can't control charging while the Mac is off, so it may charge past the limit. If it does, Automatic Discharge brings it back down after startup. |
| macOS calibration | Every few weeks macOS charges to 100% once to recalibrate the battery gauge, and ignores every limit until it is done (`com.apple.system.powersources.chargingtofulloverride`). Battery Tidemark doesn't fight it. With Automatic Discharge on, it brings the battery back down to the limit afterwards. |
| Optimized Battery Charging | Turned off by the helper, as it would fight the limit. |

## Safety

The helper is small and runs as root (`/Library/PrivilegedHelperTools/local.plateau.helper`). It only does three fixed things: set the macOS limit, switch the adapter, and set the LED. It never writes arbitrary SMC keys. It always reconnects the adapter:

- before the Mac sleeps
- when the helper stops
- at 10% battery
- when the charger is unplugged

While the adapter is switched off, macOS reports the charger as disconnected. The helper checks the physical adapter readings (`AppleRawExternalConnected`, adapter details, SMC `AC-W`) instead, so it doesn't reconnect it straight away. The adapter switch is also rate-limited. After reconnecting, the helper waits at least 30 seconds before switching it off again. If it switches it off more than 5 times in 10 minutes, adapter control pauses for 30 minutes and the Mac stays on the charger.

**Remove helper** (in the ••• menu) puts back the charge settings you had in System Settings before Battery Tidemark.

## Build

```sh
./build.sh                 # builds and installs ~/Applications/Battery Tidemark.app
swift run policy-check     # charging-logic tests
```

## Files

| File | Purpose |
|---|---|
| `/Library/Application Support/Plateau/config.json` | Your settings, written by the app |
| `/Library/Application Support/Plateau/status.json` | What the helper is doing |
| `/Library/Application Support/Plateau/helper.log` | Helper log |

The app was first called Plateau. The helper's label (`local.plateau.helper`), the app's bundle ID (`local.plateau.app`) and the folder above keep that name on purpose. That way an update doesn't need the helper to be reinstalled, and the backup of your original macOS charge settings stays where Remove helper looks for it.

## License

MIT. See [LICENSE](LICENSE).
