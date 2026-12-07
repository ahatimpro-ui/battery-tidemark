<div align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Battery Tidemark icon">
  <h1>Battery Tidemark</h1>
  <p><strong>Keep your MacBook's battery at the charge level you choose, and protect it from premature aging.</strong><br>
  A free, open-source menu bar app for Apple silicon MacBooks.</p>

  <a href="https://github.com/ahatimpro-ui/battery-tidemark/releases/latest"><img src="https://img.shields.io/github/v/release/ahatimpro-ui/battery-tidemark?style=flat-square" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-27-blue?style=flat-square" alt="macOS 27">
  <img src="https://img.shields.io/badge/Apple%20silicon-required-black?style=flat-square" alt="Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/ahatimpro-ui/battery-tidemark?style=flat-square" alt="MIT license"></a>
  <br><br>
  <img src="docs/screenshot.png" width="340" alt="The Battery Tidemark panel, holding the battery at 80% while the Mac runs on the charger">
</div>

<br>

Lithium-ion batteries wear out faster when they sit at a full charge. If your MacBook spends most of its day plugged in, Battery Tidemark stops charging at the limit you set (80% by default) and lets the charger power your Mac directly. The battery is neither charged nor drained, so it ages more slowly.

> **Why "Tidemark"?** A tidemark is the line the sea reaches at high tide and doesn't pass. Battery Tidemark draws that line for your battery.

## Features

- **Charge limit** from 20% to 100%. At the limit, charging pauses and your Mac runs on the charger alone.
- **Sailing Mode.** Once the limit is reached, charging resumes only after the battery drops a few percent (5% by default), instead of constant small top-ups.
- **Automatic Discharge.** If the battery is above the limit, for example at 100%, your Mac runs on battery until it's back at the limit, even while plugged in.
- **Top Up.** Charges to 100% once, for example before a trip, then returns to your limit on its own.
- **Calibrate.** A guided full cycle (down to 15%, up to 100%, an hour at full) that recalibrates the battery gauge.
- **Run on Battery.** Uses the battery while plugged in, and stops at 10%.
- **Heat protection.** Pauses charging when the battery is warmer than a temperature you choose.
- **MagSafe light** (optional). Orange while charging, green while holding at the limit, off while running on battery.
- **Battery health at a glance.** Health, cycle count, temperature, capacity and live power flow.
- **Private by design.** No network access, no analytics, no account.

## Requirements

- A MacBook with Apple silicon.
- macOS 27. Battery Tidemark is developed and tested on an M5 Pro MacBook running macOS 27.2.1. Earlier versions of macOS are untested.
- Apple's free Command Line Tools, to build the app (see below).
- No other charge limiter running at the same time.

## Install

Battery Tidemark is built from source on your own Mac. It takes a couple of minutes, and because the app is built locally, macOS opens it without any security warning.

1. **Install Apple's Command Line Tools**, if you don't have them yet:

   ```sh
   xcode-select --install
   ```

2. **Download and build the app:**

   ```sh
   git clone https://github.com/ahatimpro-ui/battery-tidemark.git
   cd battery-tidemark
   ./build.sh
   ```

   This installs **Battery Tidemark** in the Applications folder inside your home folder (`~/Applications`).

3. **Open Battery Tidemark.** Its icon appears in the menu bar, showing your battery percentage.

   ```sh
   open ~/Applications/"Battery Tidemark.app"
   ```

4. **Install the helper.** Click the menu bar icon, then **Install helper…**, and enter your password. The helper is the small background service that controls charging (see [Safety and privacy](#safety-and-privacy)).

5. **Choose your limit** with the **Charge limit** slider. 80% is a good everyday choice.

To start Battery Tidemark automatically, tick **Open at login** at the bottom of the panel.

> [!IMPORTANT]
> Quit and remove any other charge limiter first. Two apps that control charging at the same time will fight each other.

### Update

```sh
cd battery-tidemark
git pull
./build.sh
```

If the panel then shows **Update helper…**, click it.

## Using Battery Tidemark

The menu bar icon shows what your Mac is doing:

| Icon | Meaning |
|---|---|
| Pause symbol | Plugged in and holding at the limit: the Mac runs on the charger |
| Lightning bolt | Charging up to the limit |
| Down arrow | Running on battery down to the limit (Automatic Discharge or Run on Battery) |
| Plug | Plugged in, but the limit is off or the helper isn't running |
| Battery | Running on battery |

The panel explains the current state in plain words, for example:

- *Charging to 80%*
- *Holding at 80%: running on the charger*
- *Sailing at 77%: charging resumes at 75%*
- *Discharging to 80%*

## How it works

Battery Tidemark has two parts: the menu bar app you use, and a small helper that runs in the background with administrator rights, because changing how a Mac charges requires them.

To pause charging, the helper uses the charge limit built into macOS. It sets the target, and the Mac's firmware stops charging exactly there, whether the Mac is awake or asleep. The charger then powers the Mac directly, and macOS reports *"AC attached; not charging"*.

| Situation | What happens |
|---|---|
| Below the limit | The Mac charges up to the limit, then charging pauses. |
| At the limit | The Mac runs on the charger. The battery is neither charged nor used. |
| Above the limit | Charging pauses at the current level. With **Automatic Discharge** on, the helper switches the charger's input off in software, so the Mac runs on battery down to the limit and holds there. This is the only time the charger is switched off, and the Mac stays awake until the limit is reached. |
| Sleep | The firmware keeps enforcing the limit, so a sleeping Mac stops at the limit too. A discharge pauses while the Mac sleeps. |
| macOS calibration | Every few weeks, macOS charges to 100% once to recalibrate the battery gauge, and ignores every limit until it's done. Battery Tidemark doesn't fight this. With Automatic Discharge on, it brings the battery back to your limit afterwards. |
| Mac shut down | Not tested yet. The Mac may charge past the limit while it's off. If it does, Automatic Discharge brings it back down after startup. |
| Optimized Battery Charging | Turned off while the charge limit is on, since it would conflict with it. Turning the limit off, or removing the helper, puts back your previous setting. |

<details>
<summary><strong>Technical details</strong></summary>

<br>

- **Pausing the charge.** On macOS 27, the SMC keys that charge limiters traditionally wrote to (`CH0B`/`CH0C`, `CHTE`) are reserved for Apple, even for root, and a `ChargeInhibit` power assertion has no effect. What still works is macOS's own charge limit. The helper writes the target into PowerUIAgent's preferences (`MCLFeatureState` and `mclLimitValue` in root's `com.apple.smartcharging.topoffprotection`) and posts `com.apple.smartcharging.defaultschanged`. PowerUIAgent passes the target to the firmware (SMC `CHLT`), which stops charging there. macOS applies a new target within a minute or two, once the charger is connected. `pmset -g battlimit` shows the limit in effect, and the helper logs it.
- **Discharging.** Automatic Discharge and Run on Battery switch the charger's input off with SMC `CHIE`.
- **Calibration.** macOS signals its charge-to-full calibration through `com.apple.system.powersources.chargingtofulloverride`. While it's set, Battery Tidemark shows *"macOS is calibrating the battery"* and doesn't intervene.
- **Detecting the charger.** While the charger's input is switched off, macOS reports it as disconnected. The helper reads the physical adapter signals instead (`AppleRawExternalConnected`, adapter details, SMC `AC-W`).

</details>

## Safety and privacy

- **The helper does three things only:** it sets the macOS charge limit, switches the charger's input on or off for a discharge, and sets the MagSafe light. It never writes arbitrary SMC keys.
- **The charger is always switched back on:** before the Mac sleeps, when the helper stops, at 10% battery, and when the charger is unplugged.
- **No rapid switching.** After switching the charger back on, the helper waits at least 30 seconds before switching it off again. If it switches it off more than 5 times in 10 minutes, it stops controlling the charger for 30 minutes and leaves the Mac on the charger.
- **Easy to undo.** **Remove helper** puts back the charge settings you had in System Settings before installing Battery Tidemark.
- **Nothing leaves your Mac.** The app makes no network connections. Your settings and the helper's log stay in `/Library/Application Support/Plateau`.
- **Open and tested.** All the code is in this repository, and `swift run policy-check` runs the tests for the charging logic.

## FAQ

<details>
<summary><strong>macOS already has a charge limit. Why use Battery Tidemark?</strong></summary>

<br>

Recent versions of macOS include a basic charge limit, from 80% to 100%. Battery Tidemark drives that same built-in limit, so charging stops reliably even while the Mac sleeps, and adds what macOS doesn't offer: limits below 80%, Sailing Mode, Automatic Discharge back to your limit (after a top-up or a macOS calibration, for example), one-click Top Up and Calibrate, heat protection, the MagSafe status light, and live battery details in the menu bar.

</details>

<details>
<summary><strong>Why did my Mac charge to 100%?</strong></summary>

<br>

Most likely macOS was calibrating the battery. Every few weeks it charges to 100% once and ignores every limit until it's done. The panel shows *"macOS is calibrating the battery"* while this happens. With Automatic Discharge on, Battery Tidemark brings the battery back to your limit afterwards.

</details>

<details>
<summary><strong>Can I set a limit below 80%?</strong></summary>

<br>

Yes, the slider goes down to 20%. Battery Tidemark sets lower targets through the same macOS mechanism. Limits below 80% have had less testing than 80% so far.

</details>

<details>
<summary><strong>Does the limit hold while my Mac is shut down?</strong></summary>

<br>

This hasn't been tested yet. If your Mac charges past the limit while it's off, Automatic Discharge brings it back down after startup.

</details>

<details>
<summary><strong>Can I use it with other battery apps?</strong></summary>

<br>

Apps that only display battery information are fine. Don't run another charge limiter at the same time: two apps controlling charging will fight each other.

</details>

## Uninstall

1. Click the menu bar icon, then the **•••** button at the bottom right of the panel, then **Remove helper and restore macOS settings…**. This removes the helper and puts back your original charge settings.
2. Untick **Open at login**, then choose **Quit Battery Tidemark** from the same ••• menu.
3. Move `~/Applications/Battery Tidemark.app` to the Trash. You can also delete the `battery-tidemark` folder you cloned.

## Development

```sh
./build.sh                 # build and install ~/Applications/Battery Tidemark.app
./build.sh --no-install    # build only, into ./build
swift run policy-check     # charging-logic tests
```

| Path | Contents |
|---|---|
| `Sources/BatteryTidemark` | The menu bar app (SwiftUI) |
| `Sources/TidemarkCore` | Battery readings, the charging policy and settings |
| `Sources/tidemark-helper` | The privileged helper (a root LaunchDaemon) |
| `Sources/CSMC` | A small C bridge to the SMC and macOS notifications |
| `Sources/policy-check` | Tests for the charging policy |
| `Support` | Info.plist, the helper installer, the LaunchDaemon plist and the icon generator |

### Files on your Mac

| File | Purpose |
|---|---|
| `/Library/Application Support/Plateau/config.json` | Your settings, written by the app |
| `/Library/Application Support/Plateau/status.json` | What the helper is doing |
| `/Library/Application Support/Plateau/helper.log` | The helper's log |

The app was first called Plateau. The helper's label (`local.plateau.helper`), the app's bundle ID (`local.plateau.app`) and the folder above keep that name on purpose. That way, updates don't require reinstalling the helper, and the backup of your original macOS charge settings stays where **Remove helper** looks for it.

## Disclaimer

Battery Tidemark is an independent project and is not affiliated with Apple. It relies on macOS behaviour that Apple doesn't document, which a future macOS update could change. It's provided as is, under the MIT license.

## License

MIT. See [LICENSE](LICENSE).
