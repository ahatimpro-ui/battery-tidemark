# Plateau

A free menu-bar app that limits how far your MacBook charges, to slow battery ageing. It's built for Apple silicon MacBooks, and was built and tested on an M5 running macOS 27.

## Features

| Feature | What it does |
|---|---|
| Charge limit (20–100%) | Charging stops at the limit and the Mac then runs on adapter power. |
| Discharge to the limit | If the battery is above the limit, the Mac runs on battery until it's back down. |
| Run on battery | Uses the battery while plugged in. It stops at 10%. |
| Top up | Charges to 100% once, for example before a trip, then returns to your limit. |
| Calibrate | Drains to 15%, charges to 100%, holds there for an hour, then returns to your limit. |
| Heat protection | Pauses charging when the battery is hotter than the temperature you choose. |
| MagSafe light | Optional. Orange means charging, green means holding at the limit, and off means running on battery. |
| Battery info | Health, cycles, temperature, capacity and live power flow. |

## How it works on macOS 27

macOS 27 removed the old SMC keys that charge limiters used to switch charging off. Plateau works with what's left:

1. **macOS's own charge limit.** The helper sets the built-in limiter (the one in System Settings → Battery) to a little below your percentage, 3 points by default (`nativeOffset` in the config), because macOS stops charging a few points above its own limit as shown in the menu bar. At the limit, the Mac then runs on the charger alone and the battery neither charges nor discharges. macOS enforces it, including while the Mac is asleep or shut down.
2. **The adapter switch (SMC `CHIE`).** This runs the Mac on battery while it's plugged in, and is used for discharging, *Run on battery* and calibration.
3. **Fallback.** macOS may ignore its limit, especially below 80%. If it keeps charging past your limit for 60 seconds, Plateau keeps the battery in a band instead. It switches the adapter off at the limit and back on a few percent lower, a gap you set in Options. Once macOS has ignored the limit, Plateau steps in as soon as the battery goes past the limit. It trusts macOS again after macOS has held the limit by itself for 10 minutes.
4. **Staying awake at the limit.** While the battery is charging within 2% of the limit, or running on battery down to it, the helper keeps the Mac from idle-sleeping, because asleep nothing could stop macOS from charging past the limit. The display still sleeps, and closing the lid still sleeps the Mac.

Only macOS's own limit gives a true hold, where the Mac runs on the charger and the battery neither charges nor discharges. Macs on macOS 27 no longer have an SMC key that blocks charging, so the fallback has to run on battery for a few percent.

## Safety

The helper is small and runs as root (`/Library/PrivilegedHelperTools/local.plateau.helper`). It only does three fixed things: set the macOS limit, switch the adapter, and set the LED. It never writes arbitrary SMC keys. It always reconnects the adapter:

- before the Mac sleeps
- when the helper stops
- at 10% battery
- when the charger is unplugged

While the adapter is switched off, macOS reports the charger as disconnected. The helper checks the physical adapter readings (`AppleRawExternalConnected`, adapter details, SMC `AC-W`) instead, so it doesn't reconnect it straight away. The adapter switch is also rate-limited. After reconnecting, the helper waits at least 30 seconds before switching it off again. If it switches it off more than 5 times in 10 minutes, adapter control pauses for 30 minutes and the Mac stays on the charger.

**Remove helper** (in the ••• menu) puts back the charge settings you had in System Settings before Plateau.

## Build

```sh
./build.sh                 # builds and installs ~/Applications/Plateau.app
swift run policy-check     # charging-logic tests
```

## Files

| File | Purpose |
|---|---|
| `/Library/Application Support/Plateau/config.json` | Your settings, written by the app |
| `/Library/Application Support/Plateau/status.json` | What the helper is doing |
| `/Library/Application Support/Plateau/helper.log` | Helper log |
