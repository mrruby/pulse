# Pulse

A personal iPhone app that turns a WHOOP MG (or any standard Bluetooth heart-rate strap) into a run and sleep tracker. No WHOOP membership, no cloud, no account.

It only uses the band's **standard Bluetooth Heart Rate profile** (service `0x180D`, characteristic `0x2A37`). It never writes to the band, so it can't trigger WHOOP's own commands. Allowlists in `Sensors/BLEHeartRateController.swift` enforce this.

## What it does

- **Runs:** phone GPS plus band heart rate. Shows live time, distance, pace, HR and zone. Saves a summary with a map, splits, time in zones, training load (Banister TRIMP) and elevation. Uploads each run to Strava automatically (see [Strava](#strava)), exports GPX with heart rate, and saves a workout with its route to Apple Health. Recording continues with the screen locked.
- **Sleep:** records heart rate and beat-to-beat (RR) intervals all night. Works out sleep/wake from heart rate, HRV (RMSSD and SDNN), lowest heart rate, and a readiness score once there are 3 nights of baseline. Saves sleep, HR, HRV and resting HR to Apple Health.
- **Band tab:**
  - scan and connect
  - a signal check: raw packets, RR presence, and auto-detection of the RR unit (WHOOP 5.0/MG reportedly sends milliseconds instead of the spec's 1/1024 s)
  - profile and Apple Health settings
  - a demo sensor for trying the app without the band
- All raw data is kept as CSV in **Files → On My iPhone → Pulse → Sessions**.

## Install on her iPhone (free Apple account)

1. Plug her iPhone into this Mac, unlock it and tap **Trust**.
2. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode** and restart when asked.
3. Build and install, from Xcode or from the command line:
   - **Xcode:** `open Pulse.xcodeproj`, pick her iPhone at the top, then **Run** (⌘R). Sign with the Personal Team of a **private** Apple ID (set `DEVELOPMENT_TEAM` in `project.yml`, then `xcodegen generate`). Don't use the work datacave.ch Apple ID.
   - **Command line:** `xcodebuild -project Pulse.xcodeproj -scheme Pulse -destination 'platform=iOS,name=<her iPhone name>' -allowProvisioningUpdates build`, then install `build/dd/Build/Products/Debug-iphoneos/Pulse.app`.
4. On the iPhone, open **Settings → General → VPN & Device Management**, tap the developer certificate and choose **Trust**.

With a free Apple account the app **stops opening after 7 days**. Plug the phone in and run it again to renew; her data is kept. The Apple Developer Program ($99/year) removes this limit.

## First test with the band (about 30 minutes)

1. Make sure the band is charged and on her wrist. Don't factory-reset it or "forget" it in the WHOOP app: a band that was never set up has been reported to send no heart rate.
2. If the WHOOP app still lets you open it, turn on **Broadcast Heart Rate**. Then switch Bluetooth off on your own phone so the band isn't tied up.
3. In Pulse, go to **Band → Scan for bands** and tap the device named WHOOP…
4. Check that **Packets received** climbs about once a second and **Packets with beat-to-beat** is well above 0%.
5. Have her sit still for 5 minutes. The RR unit check should then say **Milliseconds**, with a ratio near 1.000.

If nothing arrives:
- The band may need Broadcast Heart Rate switched on, and that may not be possible without a membership.
- If iOS asks to *pair*, the band wants a bond. Accepting may unpair it from your phone. That's harmless if you no longer use WHOOP, but it's worth knowing.
- In either case, a Polar Loop or a chest strap works with this app unchanged.

## Using it

- **Run:** Run tab → Start run. Lock the phone and go; Pause and Finish are on the same screen.
- **Sleep:** Sleep tab → Start sleep tracking at bedtime and Stop in the morning. Leave the phone on its charger near the bed, and don't swipe the app away (locking is fine).
- Sleep/wake is estimated from heart rate only. It under-counts quiet wakefulness and has no sleep stages. HRV and lowest heart rate are the reliable numbers.

## Strava

Pulse uploads every finished run to Strava. There are no secrets in the code: you register a Strava API app once, and Pulse keeps its ID and secret, plus her Strava tokens, in the iPhone's Keychain.

One-time setup:

1. On a computer, sign in to Strava **with her account** (the one the runs should go to) and open <https://www.strava.com/settings/api>.
   - Strava requires a subscription on the account that creates an API app.
   - New API apps only accept the account that created them ("single-player mode"). If you create it under your own account instead, raise its athlete capacity in Strava's API settings dashboard before she connects.
2. Create an app. Any name (e.g. Pulse), category and website will do.
3. Set **Authorization Callback Domain** to `localhost`. Pulse signs in with the redirect `pulse://localhost/strava`.
4. In Pulse, open **Band → Strava** and paste the **Client ID** and **Client Secret**.
5. Tap **Connect Strava**, sign in to her account and tap **Authorize**. Leave the upload permission ticked.

After that:

- **Upload runs to Strava automatically** is on by default. A run is sent when you tap **Save run**, as GPX with heart rate, and named after the time of day (e.g. "Morning Run"). Demo runs are never sent.
- If there's no signal, the run waits and is uploaded the next time Pulse is opened.
- Each run's page in **History** shows its Strava status and a link to the activity, with **Upload to Strava** or **Retry**. Runs recorded before connecting can be uploaded from there.
- If Strava already has a run, it's marked as already on Strava rather than failed.
- If Strava stops accepting Pulse's access, uploads wait and **Band → Strava** asks you to reconnect.
- **Disconnect** revokes Pulse's access at Strava and removes the tokens from the Keychain. The Client ID and Secret stay until you clear those fields.
- The API base URL is `StravaAPI.baseURL` in `Services/StravaAPI.swift`. Strava's new base, `https://api-v3.strava.com`, is available from 2027-01-04; switch it there.

## Development

```sh
brew install xcodegen          # once
xcodegen generate              # after adding or removing files (project.yml is the source of truth)
xcodebuild -project Pulse.xcodeproj -scheme Pulse \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath build/dd test
```

The simulator has no Bluetooth, so it starts with the demo sensor on. Simulate a run route with `xcrun simctl location <udid> start --speed=3 <lat,lon> <lat,lon> …`.

```
Pulse/Core      pure logic, unit-tested: HR packet parser, RR unit detection, HRV, sleep analyser, readiness, run maths
Pulse/Sensors   CoreBluetooth wrapper, SensorHub (band or demo, behind one interface), demo data
Pulse/Services  run and sleep recorders, GPS, Apple Health, GPX, Strava, Keychain, settings, AppModel
Pulse/Storage   session folders: meta.json + append-only CSVs that survive the app being killed
Pulse/UI        SwiftUI screens
```

Only `Sensors/` knows about the band. To switch to another sensor (for example the Polar BLE SDK), change `SensorHub` and leave the rest as is.
