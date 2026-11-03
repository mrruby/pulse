# WHOOP 5.0 / MG proprietary BLE protocol: implementation spec for Pulse

Compiled 2026-11-03 from community open-source projects, for a minimal and safe CoreBluetooth
client. Nothing here was tested on a band by us. Every fact cites the original source so it can be
checked.

## Summary

- **Roles:** `FD4B0002` = commands (write **with response**); `0003` = command responses; `0004` = events;
  `0005` = data and history; `0007` = Memfault diagnostics. Route frames by the packet-type byte, not by
  characteristic (section 1).
- **Bond first.** The FD4B notify characteristics, all settings writes and the `2A19` battery read need an encrypted
  link. On iOS, writing the fixed `CLIENT_HELLO` frame to `FD4B0002` with response triggers the system pairing
  (just works). The band keeps **one bond**. While it is still bonded to the old phone it refuses with "Encryption is
  insufficient" until it is put in **pairing mode: off the wrist, tap it firmly until the LEDs flash blue**. Forget
  the band in iOS Settings → Bluetooth on the phone you pair from. On the old phone, forget it or switch Bluetooth
  off (section 2).
- **Handshake:** the only one is `CLIENT_HELLO` = `GET_HELLO (145)` rev 1:
  `aa 01 08 00 00 01 e6 71 23 01 91 01 36 3e 5c 8d`. No key exchange. The band answers PENDING, then a 107-byte Hello
  with battery, clock, serial and firmware (sections 3, 5.5).
- **Framing:** `AA 01 len16LE 00 01 crc16LE | 23 seq cmd payload…pad-to-4 | crc32LE`. CRC-16/MODBUS over bytes 0-5;
  CRC-32 (zlib) over the padded inner block. Seven real frames with verified checksums are in 4.4 (section 4).
- **Why `2A37` is silent [INF]:** NOOP's README and a GitHub root-cause analysis say HR on `2A37` streams without a
  bond; NOOP's Android code says it does not. Either way, in NOOP, what makes a bonded 5/MG start streaming is the
  proprietary `TOGGLE_REALTIME_HR (3) [01]`:
  `aa 01 08 00 00 01 e6 71 23 06 03 01 2b c0 64 cb`. Do that after bonding, on every connection (5.2).
- **Broadcast HR:** the persistent setting is `SET_DEVICE_CONFIG_VALUE (119)` with key `whoop_live_hr_in_adv_ind_pkt`
  = `'1'`, read with `GET_DEVICE_CONFIG_VALUE (121)`. It controls whether the band **advertises** `0x180D` to other
  devices such as Garmin watches. NOOP ships this write without the WHOOP app or a membership. **Does it work?**
  - One positive hardware report: a Garmin Edge 840 paired, strap model not stated.
  - One negative: an MG on 50.36.2.0 never advertised `0x180D` after the write.
  - Body length differs between sources (65 vs 34 bytes).
  - So it is plausible but not established, and it may not be needed for Pulse at all (5.1).
- **Clock:** both clients that send it on real bands use the low-id pair, `SET_CLOCK (10)` 8 bytes and
  `GET_CLOCK (11)`. NOOP's reference pages document 146/147 instead. Set only if the Hello clock is more than 2 s off,
  then read back (5.3).
- **History:** `SEND_HISTORICAL_DATA (22) [00]` streams records, closed by `HISTORY_END` markers with an 8-byte token.
  **`HISTORICAL_DATA_RESULT (23)` `01`+token is the ACK that lets the band trim (delete) that data.** Send it only
  after the data is committed locally. If you never ACK, nothing is deleted. The band re-sends the END a few times
  and replays from the last ACK on the next attempt (5.6).
- **Block:** 15 forget bonds; 25 force trim; 29 reboot; 32 power cycle; 33 set read pointer; 36-38, 45, 83, 85,
  142-144 firmware/DFU; 99-101 calibration resets; 155-158 certificate; 159 LOCK_DEVICE. Allowlist only (6, 10.1).
- **45-day certificate:** a single, unanswered report (2026-11-01) of a 45-day "certificate counter" that the
  official app renews about weekly with commands 155-158. What happens at zero is unknown. A non-official client
  cannot renew it, and should not try. Monitor it (7).
- **Licences:** port Leonard's MIT Swift. NOOP's PolyForm-Noncommercial code may be ported into a personal,
  non-commercial app if you keep its notice. OpenStrap is AGPL: reference only (9).
- **Sequence:** connect → hello-with-response (pair) → subscribe FD4B → `GET_HELLO` → read flag (optional write +
  read-back) → `TOGGLE_REALTIME_HR` → clock check → history every 10-15 min with persist-then-ACK (10).

---

## 0. Sources, conventions, confidence

### 0.1 Sources (read-only shallow clones under `/Users/dawidurbas/Main/whoop/vendor-ref/`)

| Short name | Directory | HEAD commit (date) | Licence | Language |
|---|---|---|---|---|
| **NOOP** | `ryanbr_noop` | `2a1de76` (2026-10-25) | PolyForm Noncommercial 1.0.0 | Swift + Kotlin |
| **Leonard** | `LeonardSEO_wearable5.0` | `9637dc1` (2026-11-01) | MIT | Python + Swift + Kotlin |
| **OS-proto** | `OpenStrap_protocol` | `b4fde6a` (2026-10-31) | AGPL-3.0 (MIT up to commit `3ecf17e`) | Dart |
| **OS-edge** | `OpenStrap_edge` | `63cdf38` (2026-11-03) | AGPL-3.0 (MIT up to commit `1140dac`) | Flutter/Dart |
| **Genie** | `satayutata_geniemax-core` | `4765501` (2026-06-22) | MIT | Swift (no BLE transport code) |

Citation format: `NOOP:docs/PROTOCOL_TRANSPORT.md:135-158` means
`/Users/dawidurbas/Main/whoop/vendor-ref/ryanbr_noop/docs/PROTOCOL_TRANSPORT.md`, lines 135 to 158.
Line numbers are for the commits above. GitHub references are written `ryanbr/noop#1635` and were read on
2026-11-03. Note: `#nnn` numbers inside NOOP's code comments are often NOOP-internal tracker numbers that do not
match GitHub issues (for example GitHub #181, #269 and #982 are unrelated); only the `owner/repo#n` references in
this document are GitHub links.

### 0.2 Confidence labels

- **[HW]** a source says it observed this on a real band (capture or device test).
- **[DOC]** a source documents it as a firmware contract (mostly NOOP's 50.42.1.0 reference pages), without
  claiming a device test.
- **[CODE]** a source's client code does it; no explicit hardware claim next to it.
- **[INF]** our own inference. Treat as unverified.
- **[CONFLICT]** sources disagree. Both sides are shown.

All multi-byte integers on the wire are **little-endian**.

---

## 1. Characteristic roles

Service `FD4B0001-CCE1-4033-93CE-002D5875F58A`.

| Characteristic | Properties (as observed by Pulse) | Role | Sources |
|---|---|---|---|
| `FD4B0002` | write, writeWithoutResponse | **Commands** (phone to band). All requests are type-35 frames. **Write with response** (see 2.2). | NOOP:docs/PROTOCOL_WHOOP5.md:50-54; Leonard:FINDINGS.md:54-55; OS-proto:lib/src/band.dart:34,62 (`cmdTo; // write w/response`) |
| `FD4B0003` | notify | **Command responses** (type 36) | Leonard:FINDINGS.md:54-55 [apk]; OS-proto:lib/src/band.dart:35,63 (`cmdFrom; // notify command responses`); NOOP's code gives the FD4B notify characteristics no individual roles (one array, one reassembler: NOOP:Strand/BLE/BLEManager.swift:540-545, 7533-7545) |
| `FD4B0004` | notify | **Events** (type 48) | Leonard:FINDINGS.md:54-55 [apk]; OS-proto:lib/src/band.dart:36,64 |
| `FD4B0005` | notify | **Data**: realtime (40, 43) and history (47, 49 metadata, 50 console, ...) | Leonard:FINDINGS.md:54-55 [apk]; OS-proto:lib/src/band.dart:37,65 (`data; // notify data/history packets`) |
| `FD4B0007` | notify | **Memfault** (firmware diagnostics). OS-edge subscribes optionally and never parses it. | Leonard:FINDINGS.md:54-55 [apk]; OS-proto:lib/src/band.dart:38,66; OS-edge:lib/ble/ble_engine.dart:852-857 |

OS-edge requires 0002/0003/0004/0005 and treats 0007 as optional (OS-edge:lib/ble/adapters/_registry.dart:524-526).

Practical rule: do not trust the characteristic for routing. Route on the **packet type byte at frame offset 8**.
NOOP feeds all notify characteristics into one reassembler (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:255-263);
OS-edge keeps one length-based reassembler per characteristic (`cmd_from`, `events`, `data`) and routes by
packet type, and has seen METADATA arrive off `cmd_from`/`events` as well as `data`
(OS-edge:lib/ble/ble_engine.dart:651-669, 5275-5281; OS-edge:lib/ble/ble_state.dart:930-950). **Use one
reassembler per characteristic** [INF]: a frame never spans two characteristics, and separate buffers stop
interleaved fragments from two characteristics corrupting each other.

Packet types (byte 8), from Leonard:protocol/whoop5_protocol.json:48-55 and NOOP:docs/PROTOCOL_IMPLEMENTATION.md:299-316:

| Type | Name | Direction / note |
|---:|---|---|
| 35 `0x23` | COMMAND | phone to band |
| 36 `0x24` | COMMAND_RESPONSE | band to phone |
| 40 `0x28` | REALTIME_DATA | live HR + R-R (proprietary stream) |
| 43 `0x2B` | REALTIME_RAW_DATA | raw sensors / ECG |
| 47 `0x2F` | HISTORICAL_DATA | history records (layout byte at offset 9: 18, 20, 21, 26, ...) |
| 48 `0x30` | EVENT | band events |
| 49 `0x31` | METADATA | history START / END / COMPLETE |
| 50 `0x32` | CONSOLE_LOGS | firmware log text |
| 51, 52 | REALTIME / HISTORICAL IMU stream | |
| 37, 38, 53, 54, 55, 56 | "puffin" names | 38 is aliased to 36 and 56 to 49 by NOOP; their producers on 50.42.1.0 are not confirmed (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:303-316) |

The separate service `11500001-6215-11ee-8c99-0242ac120002` that can appear next to a 5/MG belongs to the
**battery pack** accessory, not the band (Leonard:FINDINGS.md:50,55; NOOP:docs/PROTOCOL_WHOOP5.md:56-58).

---

## 2. Bonding and encryption

### 2.1 Which characteristics need an encrypted link

| Characteristic | Needs encryption? | Evidence |
|---|---|---|
| `FD4B0003/0004/0005/0007` (subscribe) | **Yes.** Enabling notifications on an unencrypted link is rejected with "Authentication is insufficient". | NOOP:Strand/BLE/BLEManager.swift:6786-6791 [HW, issue #17]; NOOP Android: "They require an encrypted/bonded link" (NOOP:android/app/src/main/java/com/noop/ble/WhoopBleClient.kt:664-669) |
| `FD4B0002` (commands) | **Yes**, in practice: writes that change settings "silently fail" over a non-bonded link (#269). OS-edge: "the strap gates every command behind encryption". | NOOP:Strand/BLE/BLEManager.swift:3515-3519, 3809-3814; OS-edge:lib/ble/ble_engine.dart:3486-3489, 3001-3024 |
| `2A19` battery read | **Yes** on 5/MG: "refused pre-bond". | NOOP:Strand/BLE/BLEManager.swift:5203-5207 [HW, #490] |
| `2A37` heart rate | **[CONFLICT]**, see 2.4. | |
| DIS `180A` reads | Not stated. Pulse reads them unbonded today, so: no. | Pulse observation |

### 2.2 How a client triggers iOS pairing

iOS has no API to start pairing. CoreBluetooth starts it by itself when the peripheral rejects a request with
"Insufficient Authentication/Encryption", shows the system pairing alert, and then retries the request.

- **NOOP (iOS):** writes `CLIENT_HELLO` to `FD4B0002` **with response** "so CoreBluetooth runs just-works bonding
  when the link needs authenticating", and deliberately does **not** subscribe the FD4B notify characteristics
  until that write's `didWriteValueFor` reports success, because subscribing first "also wedges the bond"
  (NOOP:Strand/BLE/BLEManager.swift:6733-6746, 6784-6793). The old write-without-response "never triggered bonding,
  so it hung forever" (same lines). NOOP treats only a successful hello-write callback as the genuine bond
  (`encryptedBond`), and notes "CoreBluetooth exposes no link-encryption state"; hello callbacks were either
  0-7 ms or never arrived, so NOOP treats a completion under 8 ms as implausible
  (NOOP:Strand/BLE/ClientHelloOutcome.swift:75-87,146-152).
- **OS-edge (iOS):** no explicit bond step: "iOS bonds implicitly on the first encrypted operation"
  (OS-edge:lib/ble/ble_engine.dart:876-877). Its order subscribes `0003` first (section 3), so on iOS the CCC write
  is what triggers pairing [INF from its order]. Writes are "WITH-RESPONSE: that's what triggers BLE bonding ...
  Write-WITHOUT-response is silently dropped by the band" (OS-edge:lib/ble/ble_engine.dart:4871-4873). On iOS 18+ it
  pairs through AccessorySetupKit (OS-edge:lib/ble/accessory_setup.dart:1-15; OS-edge:ios/Runner/AccessorySetup.swift:45-61).
- **[CONFLICT] subscribe-then-hello vs hello-then-subscribe.** NOOP's reference page says "Subscribe to the fd4b
  notification channels, then write the fixed client hello" (NOOP:docs/PROTOCOL_WHOOP5.md:87-91), as does OS-edge.
  NOOP's own iOS code does the opposite, citing a 5/MG owner's verified flow, and its changelog says "NOOP waits for
  the strap to bond before subscribing to its data channels" (NOOP:Strand/System/AppChangelog.swift:2403). The goose
  author agrees: "If you subscribe before the hello, you'll get an encrypted-but-mute channel" (b-nnett/goose#60,
  comment of 2026-06-16). **For Pulse on iOS, follow NOOP's iOS code** (hello with response first, subscribe after it succeeds), then send `GET_HELLO` a second time to
  actually receive the Hello reply (section 3).
- Event 23 `BLE_BONDED` per Leonard (Leonard:protocol/whoop5_protocol.json:112); OS-proto says the bonded event is
  **31**, "NOT 23" (OS-proto:lib/src/constants.dart:363-365), while Leonard names 31 `EXIT_VIRGIN_MODE`
  (json:114). [CONFLICT]. Do not depend on either.

### 2.3 Pairing mode, the old bond, "Forget This Device"

- **Pairing mode:** "tap the band repeatedly until the LEDs flash blue (pairing mode)"
  (NOOP:Strand/BLE/BLEManager.swift:6837-6839, 194-196). OS-edge: "Take the band off your wrist and tap the top firmly
  until it flashes blue" (OS-edge:lib/l10n/app_en.arb:71-75) and "wait for the green light to go off. Tap the top of
  the band firmly until it flashes blue (pairing mode)" (OS-edge:docs/faq.html:58-63). Leonard lists an event
  18 `PAIRING_MODE` (Leonard:protocol/whoop5_protocol.json:111).
- **Why it is needed:** "CoreBluetooth won't start a fresh just-works bond against a strap still bonded to the
  official WHOOP app, so the CLIENT_HELLO .withResponse write fails with 'Encryption/Authentication is
  insufficient'" (NOOP:Strand/BLE/BLEManager.swift:6819-6822). An HCI capture in NOOP #1635 showed the band answering
  the phone's SMP Pairing Request with `Pairing Not Supported (0x05)` (NOOP:Strand/BLE/HelloSuppression.swift:11-14).
- **NOOP's user guidance**, shown after the second refusal: "(1) fully close the WHOOP app, (2) on a 5.0/MG, tap the
  band repeatedly until the LEDs flash blue (pairing mode), (3) ... iPhone Settings → Bluetooth, tap it and choose
  Forget This Device" (NOOP:Strand/BLE/BLEManager.swift:6837-6839). OS-edge: "In the phone's Bluetooth settings,
  forget the band ... Only the system can clear the old pairing record" (OS-edge:lib/l10n/app_en.arb:155-159).
- **Only one connection at a time:** "Quit the official WHOOP app before pairing — Bluetooth only lets one app own the
  band at a time" (OS-edge:CONTRIBUTING.md:93); the band "advertises only when it is awake and not already connected
  to another phone" (OS-edge:lib/l10n/app_en.arb:91).
- **Single-bond behaviour:** NOOP's README: "A WHOOP strap holds an encrypted Bluetooth **bond with only one device
  at a time** ... if the strap is still bonded to the WHOOP app, NOOP's pairing is refused", and "Bonding to NOOP may
  take the strap's bond away from the WHOOP app, so the official app might need to re-pair afterwards"
  (NOOP:README.md:275-298). A NOOP maintainer on GitHub: "the MG will refuse NOOP's pairing while the official app has
  it" (ryanbr/noop#802, comment of 2026-07-25). Pairing mode clears the refusal: "the SMP refusal is a strap state,
  not a permanent property, and pairing mode flips it ... the bond is legacy Just Works" (ryanbr/noop#1635, comment
  by Zebsi235, 2026-08-30, firmware 50.39.1.0). [CONFLICT] judes.club's write-up says the 5.0 "wants the authenticated
  pairing… not just-works"; the capture above shows Just Works succeeding.
- **So, on the owner's old iPhone:** once the band is re-bonded to the new phone, the old phone's stored keys no
  longer match; nothing on the band needs it. The sources only require "Forget" on the phone you pair *from*, and that
  the old phone is not connected (WHOOP app closed or Bluetooth off).
- **iOS shares one bond across all apps on the same phone** ("iOS shares the bond across all apps at the OS level",
  Asherlc/dofek `docs/whoop-ble-protocol.md`, 2026-10-31). Reports from OS-edge users on iOS 27.0.1: "Putting the band
  into pairing mode first fixed it" ("Had to do it 4x times"), and "apple-code: 15 | Encryption is insufficient"
  before that (OpenStrap/edge#627, #633, 2026-10-26); on an MG with 50.43.1.0, "after forgetting the previous pairing,
  the first attempt produced ATT encryption error 15; retry after entering pairing mode completed HELLO and synced
  400 records" (OpenStrap/edge PR #654, 2026-10-31).
- **What we recommend [INF]:** (1) on the owner's old iPhone, Settings → Bluetooth → the WHOOP band → **Forget This
  Device**, or at least switch its Bluetooth off, so it stops auto-connecting and holding the band; (2) on the new
  iPhone, also Forget any earlier half-pairing; (3) take the band off the wrist and tap it until it flashes blue;
  (4) connect from Pulse and accept the iOS pairing alert. Forgetting on the old phone is harmless because WHOOP's
  app is gone, and the "Forget" on the phone you pair from is the step sources explicitly require.

### 2.4 Does 2A37 need the bond? [CONFLICT]

- **No:** NOOP README: "Live **heart rate** is the exception — it rides the standard Bluetooth heart-rate profile, so
  it streams without a bond" (NOOP:README.md:278-280). The #1635 root-cause analysis (Android, 50.41.1.0): pairing
  refused with "reason 0x05", yet "live HR, R-R, resting HR and HRV do work, over the standard Heart Rate profile,
  unbonded" (ryanbr/noop#1635, comment of 2026-08-27). NOOP iOS: `heartRateChar = CBUUID(string: "2A37") // HR + R-R (works unbonded)`
  (NOOP:Strand/BLE/BLEManager.swift:547) and docs "HR + R-R; works **unbonded**" (NOOP:docs/PROTOCOL_CONCEPTS.md:9).
  Hardware evidence: in #1635 a band that refused to pair still had "live HR stream[ing] happily over the standard
  profile the whole time" (NOOP:Strand/BLE/HelloSuppression.swift:6-9). NOOP iOS subscribes 2A37 at discovery, before
  any bond, and marks the link "Live HR (not fully paired)" on the first notification
  (NOOP:Strand/BLE/BLEManager.swift:7344-7357).
- **Yes:** NOOP Android: "A 5/MG strap won't stream HR (even over the standard 0x2A37 profile) on an UNauthenticated
  link, so the old unacknowledged write left it bond-less and silent" (NOOP:android/app/src/main/java/com/noop/ble/WhoopBleClient.kt:10240-10243).
- **What actually started HR in NOOP:** "Arm realtime HR with puffin framing — the verified step that makes a bonded
  5/MG strap start streaming (issue #17)" = `TOGGLE_REALTIME_HR (3)` with `[01]` after the bond
  (NOOP:Strand/BLE/BLEManager.swift:6957-6970, 2319-2323). After that NOOP iOS uses 2A37 as "the single authoritative
  live HR/RR source for 5/MG" (NOOP:Strand/BLE/BLEManager.swift:7647-7652).
- **Reading for Pulse [INF, unverified]:** every "works unbonded" report comes from a band that was still in active
  use with the official app or NOOP. The two reports can both be true if 2A37 delivers only while the band's HR
  output is active, which a bonded client switches on with `TOGGLE_REALTIME_HR`, and perhaps the broadcast flag
  does too. No source reports 2A37 *staying silent* on an unbonded, subscribed link, so this is an inference from
  Pulse's own observation. Plan: bond, then `TOGGLE_REALTIME_HR` (per session, 5.2); try the broadcast flag (5.1)
  only if that is not enough or if you also want other devices to see the band.

### 2.5 iOS specifics from NOOP

- iOS cannot remove a bond programmatically; the user must forget the device in Settings
  (OS-edge:lib/ble/ble_engine.dart:8464-8474).
- NOOP's bond watchdog (7 s) and the "#982 never-bonded" detector are Android-only
  (NOOP:android/app/src/main/java/com/noop/ble/WhoopBleClient.kt:1047-1053, 1084-1117). On iOS, NOOP bounces a 5/MG
  link after 600 s with no data (NOOP:Strand/BLE/BLEManager.swift:4842-4847).
- NOOP gives up after repeated refusals: auth refusals pause auto-reconnect after 5; an unanswered hello is
  suppressed after 3 (NOOP:Strand/BLE/BLEManager.swift:150-247; NOOP:Strand/BLE/HelloSuppression.swift:48,59-74).
  Copy the idea: stop retrying pairing after a few refusals and show the pairing-mode instructions.
- NOOP's comment that "macOS CoreBluetooth cannot complete the authenticated SMP bond the command characteristic
  requires" (NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/Whoop5Config.swift:19-21) is contradicted by a later
  NOOP changelog line, "WHOOP 5.0/MG on Mac: the secure pairing now completes" (NOOP:Strand/System/AppChangelog.swift:2403).
  It does not affect iOS.

---

## 3. Session start

There is one mandatory step: the **client hello**, which is a plain `GET_HELLO (145)` revision-1 command (frame V1).
No key exchange or challenge-response is documented by any source. The "session token" NOOP mentions is a field in the Hello reply,
not something the client must echo (NOOP:docs/BLE_REVERSE_ENGINEERING.md:208-213; NOOP:docs/PROTOCOL_TRANSPORT.md:219).

### 3.1 What each client does after connecting

**NOOP iOS** (NOOP:Strand/BLE/BLEManager.swift:5971-6042, 6655-6662, 6698-6794, 6877-7016):
1. `didConnect` → discover services `FD4B0001`, `180D`, `180F`, `180A`.
2. Discover `FD4B0002` and the four notify characteristics. Subscribe `2A37` and `2A19` immediately; only *store*
   the FD4B notify characteristics.
3. Write `CLIENT_HELLO` (V1) to `FD4B0002` **with response**. This is the pairing trigger (2.2).
4. In `didWriteValueFor` (success = bonded): subscribe `FD4B0003/0004/0005/0007`; re-enable 2A37/2A19
   (BLEManager.swift:6953-6956).
5. If live HR is wanted: `TOGGLE_REALTIME_HR (3)` `[01]` (6963-6970).
6. Start a 30 s keep-alive (6971, 712).
7. Once per connection: re-apply the broadcast flag if the user opted in (6985); `SET_CLOCK` then `GET_CLOCK`
   (6992-6993) "before history: an un-clocked WHOOP 5 discards sensor data" (6987-6991).
8. After 1.5 s: start the history offload (7003-7004).
NOOP iOS does **not** send `GET_DATA_RANGE`, `GET_BATTERY_LEVEL` or a second `GET_HELLO` to a 5/MG; they are not in
its 5/MG send allowlist (BLEManager.swift:2336-2430). NOOP's default write type for commands is without response
(BLEManager.swift:2300-2303); history start/ACK/abort are sent with response (2525-2526, 2599-2603, 2711-2718).

**OS-edge** (OS-edge:lib/ble/ble_engine.dart:3423-3609, 3648-3689, 3750-3871, 3105-3256, 7965-8027):
1. connect (20 s timeout) → discover services (15 s) → request MTU 247 → (Android only: bond).
2. Wait 600 ms, then subscribe serially, 15 s timeout each: `0003`, optional `0007`, `0005`, `0004`.
3. Wait 500 ms ("GET_HELLO went out 585 ms after it" on a captured official-app link;
   OS-edge:lib/ble/adapters/_registry.dart:238-246).
4. `GET_HELLO` `[01]`, wait up to 5 s for the reply matched on (seq, 145); PENDING is not terminal; any failure
   ends the connection.
5. If the Hello clock is within 2 s of the phone, write nothing; otherwise one `SET_CLOCK (10)` (5.3).
6. `GET_ADVERTISING_NAME (141)` `[01]` (not gating).
7. Timers: `LINK_VALID (1)` `[00]` every 10 s (60 s in background), keep-alive 30 s, history every 900 s
   (ble_engine.dart:3171-3209).
8. `GET_DATA_RANGE (34)`, 120 ms, `SEND_HISTORICAL_DATA (22)`.

**Official WHOOP app** (iOS HCI capture, 5 h overnight, analysed by Leonard): one `GET_HELLO`, one
`GET_ADVERTISING_NAME`, one `DISABLE_ALARM`, one `REBOOT_STRAP`, key enumerations, 32 `SET_FF_VALUE`, and a history
round about every 600 s (Leonard:re/results/official_sync_ios.txt:1-32; Leonard:FINDINGS.md:208-219).

### 3.2 What the band sends back to the hello

- First a `COMMAND_RESPONSE` for cmd 145 with result **2 (PENDING)** and a zero-filled body except the revision
  (107 bytes for revision 1), then the final **SUCCESS** with the full 107-byte body (NOOP:docs/PROTOCOL_TRANSPORT.md:219,
  263-301). NOOP's older note: "two COMMAND_RESPONSE (GET_HELLO, cmd 145) frames carrying the device serial and a
  session token" (NOOP:docs/BLE_REVERSE_ENGINEERING.md:211-213).
- The final reply can report SUCCESS while "preparation status bits" say some identity fields could not be filled
  (NOOP:docs/PROTOCOL_TRANSPORT.md:292-296). Field layout in 5.5.
- If you follow NOOP's iOS order, the hello reply arrives **before** you subscribed, so you miss it. Send
  `GET_HELLO` again after subscribing (frame in 5.5).

---

## 4. Framing ("format 1"), exact to the byte

All sources with code agree on this envelope byte for byte
(NOOP:docs/PROTOCOL_TRANSPORT.md:135-156; NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/Framing.swift:304-324;
Leonard:FINDINGS.md:58-79; Leonard:python/whoop5/framing.py:8-76;
Leonard:Packages/Whoop5Protocol/Sources/Whoop5Protocol/Framing.swift:5-60; OS-proto:lib/src/crc.dart:60-78;
Genie:Sources/GenieMax/WhoopFrame.swift:3-32).

### 4.1 Layout

```
offset  size  field
0       1     SOF = 0xAA
1       1     format = 0x01            (frame revision; a "format 2" exists, see 4.6)
2       2     declared_length u16 LE   = total_frame_length - 8
                                       = padded_inner_length + 4
4       1     header byte A            requests 0x00, band replies 0x01
5       1     header byte B            requests 0x01, band replies 0x00
6       2     CRC16-MODBUS over bytes [0,6), stored u16 LE
8       1     packet type              (35 = COMMAND, 36 = COMMAND_RESPONSE, ...)
9       1     sequence
10      1     command id               (for COMMAND / COMMAND_RESPONSE)
11      ...   payload (command-specific)
              zero padding so that the inner block [8, end-4) is a multiple of 4 bytes
end-4   4     CRC32 over bytes [8, end-4) INCLUDING the padding, stored u32 LE
```

- Bytes 4-5: Leonard calls them destination/source (Leonard:FINDINGS.md:64-65); NOOP calls them "header fields;
  requests commonly use `00 01`, responses `01 00`" and says not to require a constant value when parsing
  (NOOP:docs/PROTOCOL_TRANSPORT.md:144,154). OS-proto: "byte-verified against 8 real fixtures"
  (OS-proto:test/gen5_test.dart:46-53). **Send `00 01`; accept anything when parsing.**
- Padding: build `[type, seq, cmd] + payload`, then append `0x00` until the length is divisible by 4
  (NOOP:docs/PROTOCOL_TRANSPORT.md:152; NOOP:.../Framing.swift:306-312). Consequence: a request with an empty
  payload and one with a single `00` byte produce **identical frames** (verified: Appendix A, `GET_DATA_RANGE`).
  Several "empty body vs `[00]`" disagreements between sources are therefore moot on the wire.
- Minimum lengths: NOOP accepts frames of 13 bytes or more (NOOP:docs/BLE_REVERSE_ENGINEERING.md:173-179);
  NOOP's reference page asks for more than 15 (NOOP:docs/PROTOCOL_TRANSPORT.md:154); Leonard requires 16
  (Leonard:python/whoop5/framing.py:11,51). Every real frame seen is at least 16 bytes. Use **16**.
- Acceptance checks (NOOP:docs/PROTOCOL_TRANSPORT.md:154; Leonard:python/whoop5/framing.py:49-64):
  `raw[0]==0xAA`, `raw[1]==0x01`, `declared+8 == raw.count`, `(declared-4) % 4 == 0`, CRC16 OK, CRC32 OK.
  A bad CRC is a local drop, never a "result code" (NOOP:docs/PROTOCOL_TRANSPORT.md:156).
- **CRC-gate every inbound frame before acting on it.** A forged or corrupted `HISTORY_END` could otherwise
  make you ACK (and so trim) data you never stored (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:225-243).

### 4.2 Checksums

| | Header check | Body check |
|---|---|---|
| Catalogue name | **CRC-16/MODBUS** | **CRC-32/ISO-HDLC** (zlib / Ethernet CRC32) |
| Width | 16 | 32 |
| Polynomial (normal) | `0x8005` | `0x04C11DB7` |
| Polynomial (reflected, as used in the loop) | `0xA001` | `0xEDB88320` |
| Init | `0xFFFF` | `0xFFFFFFFF` |
| RefIn / RefOut | true / true | true / true |
| XorOut | `0x0000` | `0xFFFFFFFF` |
| Check value over ASCII `123456789` | `0x4B37` | `0xCBF43926` |
| Covers | frame bytes [0, 6) | frame bytes [8, end-4), padding included |
| Stored | u16 LE at offset 6 | u32 LE in the last 4 bytes |

Sources: NOOP:docs/PROTOCOL_TRANSPORT.md:154; NOOP:docs/PROTOCOL_CONCEPTS.md:33-43;
NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/Framing.swift:67-81; Leonard:python/whoop5/framing.py:14-24;
OS-proto:lib/src/crc.dart:36-78. The check values were computed by us with Python's `zlib.crc32` and a
bitwise MODBUS loop identical to the sources. A useful extra vector: CRC16 of header `aa 01 08 00 00 01` is
`0x71E6` (stored `e6 71`) (OS-proto:lib/src/crc.dart:60-64).

Swift reference (equivalent to Leonard's MIT code, Leonard:Packages/Whoop5Protocol/Sources/Whoop5Protocol/Framing.swift:12-31):

```swift
func crc16Modbus<C: Collection>(_ d: C) -> UInt16 where C.Element == UInt8 {
    var c: UInt16 = 0xFFFF
    for b in d { c ^= UInt16(b); for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xA001 : c >> 1 } }
    return c
}
func crc32<C: Collection>(_ d: C) -> UInt32 where C.Element == UInt8 {
    var c: UInt32 = 0xFFFF_FFFF
    for b in d { c ^= UInt32(b); for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 } }
    return c ^ 0xFFFF_FFFF
}
```

### 4.3 Command response (type 36) layout

```
8   type = 36
9   response sequence      (generated by the band; NOT the request echo)
10  command id
11  origin sequence        = the sequence of the request this answers  -> correlate on (cmd, origin)
12  result                 0 failure, 1 success, 2 pending, 3 unsupported, other = unknown
13  body ...               command-specific
```

NOOP:docs/PROTOCOL_TRANSPORT.md:160-177; Leonard:FINDINGS.md:74-75; Leonard:protocol/whoop5_protocol.json:106,126-136.
A command can produce more than one response (for example PENDING then SUCCESS for `GET_HELLO` and
`GET_DATA_RANGE`). The first body byte is command-specific and is **not** a universal success flag
(NOOP:docs/PROTOCOL_TRANSPORT.md:172; NOOP:docs/PROTOCOL_IMPLEMENTATION.md:851-868). On 50.42.1.0, unknown
command ids answer result 3 (NOOP:docs/PROTOCOL_TRANSPORT.md:172).

### 4.4 Test vectors (real frames; every CRC re-verified by us)

All of these pass both CRCs with the algorithms above. "Real" means the source says it came from a band.

**V1. CLIENT_HELLO = GET_HELLO (145) revision 1, seq 1 (phone to band) [HW]**
```
aa 01 08 00 00 01 e6 71 | 23 01 91 01 | 36 3e 5c 8d
```
SOF `aa`, format `01`, declared length `0x0008` (total 16), header `00 01`, CRC16 `0x71E6`; type `0x23`=35,
seq 1, cmd `0x91`=145, payload `01` (revision 1, no padding needed), CRC32 `0x8D5C3E36`.
Sources: NOOP:docs/PROTOCOL_WHOOP5.md:93-95; NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/DeviceFamily.swift:270-274;
Leonard:protocol/whoop5_protocol.json:45; OS-proto:test/gen5_test.dart:56-63; OS-proto:lib/src/commands.dart:610-618
("canonical, hardware-observed 16-byte hello").

**V2. GET_BATTERY_LEVEL (26) response, 47 % (band to phone) [HW]**
```
aa 01 10 00 01 00 20 81 | 24 93 1a 02 01 2f 00 00 00 00 00 00 | f1 c1 32 cb
```
declared 16 (total 24), header `01 00`, CRC16 `0x8120`; type 36, response seq `0x93`, cmd `0x1A`=26, origin seq 2,
result 1 (success), body `2f 00 00 00` = u32 47 (%), then 3 padding bytes; CRC32 `0xCB32C1F1`.
Source: NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5CommandResponseTests.swift:27-28 ("Real ...
firmware 50.38.1.0", lines 4-13).

**V3. METADATA HISTORY_END (band to phone) [HW]**
```
aa 01 1c 00 01 00 23 d1 | 31 6a 02 84 a3 26 6a 0a 37 3d 00 00 00 41 b6 01 00 10 00 00 00 00 00 00 | 44 d2 1e 3d
```
declared 28 (total 36), CRC16 `0xD123`; type `0x31`=49, seq `0x6a`, meta type 2 = HISTORY_END,
unix u32 @11 = `0x6A26A384` = 1780917124 (2026-06-08 11:12:04 UTC), subsec u16 @15 = 14090,
u32 @17 = 61 (NOOP: unresolved; OS-proto: expected record count of the burst), **END token = frame bytes [21, 29) = `41 b6 01 00 10 00 00 00`**
(trim cursor u32 112193, write-wrap u32 16), 3 padding bytes; CRC32 `0x3D1ED244`.
Sources: NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5HistoricalTests.swift:436-449;
Leonard:fixtures/golden.json:322-333; Leonard:protocol/whoop5_protocol.json:248-258.

**V4. HISTORICAL_DATA_RESULT (23) ACK for V3, seq 0 (phone to band) [HW]**
```
aa 01 10 00 00 01 e0 d1 | 23 00 17 01 41 b6 01 00 10 00 00 00 | 66 7d a4 fb
```
type 35, seq 0, cmd `0x17`=23, payload `01` + the 8 token bytes from V3 verbatim; CRC16 `0xD1E0`, CRC32 `0xFBA47D66`.
NOOP calls it "byte-identical to the Python build_history_ack that walked the cursor on real hardware"
(NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5HistoricalTests.swift:456-467); OS-proto calls it
"the real byte-verified ACK frame" (OS-proto:test/gen5_test.dart:150-156).

**V5. REALTIME_DATA, type 40 (band to phone) [HW]**
```
aa 01 18 00 01 00 22 e1 | 28 02 9e a0 26 6a ae 47 62 02 5b 02 4b 02 00 00 00 00 01 00 | 5e d5 15 dc
```
type 40; unix u32 @10 = 1780916382; u16 @14 = 18350 (unresolved); HR u8 @16 = `0x62` = 98 bpm; R-R count @17 = 2;
R-R u16 @18 = 603, @20 = 587. CRC16 `0xE122`, CRC32 `0xDC15D55E`.
Sources: OS-proto:test/gen5_historical_test.dart:592-608; NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5RealtimeTests.swift:23;
layout NOOP:docs/PROTOCOL_SENSORS.md:210-225, Leonard:protocol/whoop5_protocol.json:208-219.

**V6. GET_DATA_RANGE (34) PENDING response [HW, WHOOP MG fw 50.39.1.0]**
```
aa 01 0c 00 01 00 27 11 | 24 e8 22 04 02 00 00 00 | c3 91 bc 3d
```
cmd 34, origin seq 4, result 2 (pending), empty body. "real, captured on a WHOOP MG (WS50_r00, fw 50.39.1.0)"
(NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/DataRangeTests.swift:129-138).

**V7. GET_DATA_RANGE (34) final SUCCESS, 65-byte body [HW]**
```
aa 01 4c 00 01 00 32 d1 24 98 22 07 01 01 80 b9 01 00 5a b7 01 00 48 b9 01 00 5a b7 01 00
10 00 00 00 00 00 02 00 da 1b 00 00 0e e3 1d 00 b0 e1 ff 69 d7 43 00 00 a3 ab 26 6a 3d 4a
00 00 a3 ab 26 6a 3d 4a 00 00 7c c7 26 6a 5c 4f 00 00 00 00 62 39 77 f5
```
origin seq 7, result 1; body: revision 1, A=113024, read B=112474, write C=112968, trim D=112474, wrap 16,
capacity 131072 pages, estimate 7130, derived 1958670, clock pairs (1778377136/17367 = 2026-05-10),
(1780919203/19005), (1780919203/19005), newest (1780926332/20316 = 2026-06-08). Field map in section 5.6.
Backlog = write − trim = 494 pages, which NOOP's test also expects. Sources:
NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5CommandResponseTests.swift:37-41;
NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/DataRangeTests.swift:109-127 ("Real captures ... #815 WHOOP 5.0/MG").

More real frames, if you want them: HISTORY_START
`aa012c0001002cd1312c0184a3266ad7230d0000005200000000000000320000002600000001000000000000000b010034497926`
(NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5HistoricalTests.swift:439-440); BATTERY_LEVEL event
`aa01240001002eb130350300a589266a5118140002f3010000f90e00000000340806003500000000358eb56f` (49.9 %, 3833 mV,
not charging) and DOUBLE_TAP event `aa0110000100208130340e008089266a3d2a000030b8df92`
(NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5EventTests.swift:28-55); a second HISTORY_END
`aa011c00010023d1319102b949596a705d3b000000fdba010010000000000000f269faec` (trim 113405)
(OS-proto:test/gen5_historical_test.dart:610-629).

Constructed (not captured) vectors that sources pin in tests: haptic buzz
`aa0114000001e1e1230113012f980000000000000000000098cb83a5`
(NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/DeviceFamilyFramingTests.swift:295-309) and
`GET_DATA_RANGE` seq 1 `aa0108000001e67123012200dbf3b335` (Genie:Tests/GenieMaxTests/WhoopFrameTests.swift:10-13).

### 4.5 Fragmentation, reassembly, MTU

- Long frames span many notifications; **only the first fragment starts with `AA 01`**. History records are up
  to 2,140 bytes (R20) (Leonard:FINDINGS.md:71-72; NOOP:docs/PROTOCOL_TRANSPORT.md:398-400; the 2,140-byte bound is
  a record-delivery bound, "not the BLE MTU").
- Reassembler (Leonard's MIT version is directly portable:
  Leonard:Packages/Whoop5Protocol/Sources/Whoop5Protocol/Framing.swift:72-112):
  1. append the notification bytes to the buffer for that characteristic (one buffer per characteristic, section 1;
     NOOP and Leonard use a single buffer, which also works if the band never interleaves fragments);
  2. find the first `AA 01`; drop bytes before it;
  3. once 4 bytes are present, `total = u16le(buf[2..3]) + 8`; if `total < 16` or `total > 4096`, drop one
     byte and rescan;
  4. wait until `total` bytes are buffered; validate both CRCs; on success emit and remove `total` bytes, on
     failure drop **one** byte and rescan (a corrupt candidate then costs at most one frame).
  5. Clear the buffer on disconnect (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:142).
  Do not "reset on every 0xAA": payloads contain 0xAA (OS-proto:lib/src/framing.dart:6-7).
  Caps used by sources: 4096 (Leonard:python/whoop5/framing.py:103), 8192 buffer (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:270;
  OS-proto:lib/src/framing.dart:273).
- MTU: OS-edge requests **247** and keeps the default if that fails (OS-edge:lib/ble/ble_engine.dart:3475-3485).
  On iOS you cannot request an MTU; CoreBluetooth negotiates it. Read
  `peripheral.maximumWriteValueLength(for: .withResponse)` for logging only. Outbound frames are never split by
  the app: OS-edge writes with response and `allowLongWrite: true` because a 32-byte frame exceeds a 23-byte MTU
  (OS-edge:lib/ble/ble_engine.dart:4957-4964). On iOS a `.withResponse` write longer than the ATT MTU is sent
  as a long (prepared) write by CoreBluetooth automatically [INF]. Our largest planned frame is 80 bytes
  (the config write in 5.1). NOOP's iOS code has no MTU handling at all; its Android code requests 247 (NOOP:android/app/src/main/java/com/noop/ble/WhoopBleClient.kt:1039-1043).

### 4.6 Format 2

A second outer format (outer type `0x40` at offset 8) is documented but its negotiation is unresolved; "observed
ordinary traffic uses format 1" (NOOP:docs/PROTOCOL_TRANSPORT.md:179-200). Drop anything with `raw[1] != 0x01`.

---

## 5. Commands we need

Frames below were generated by our own builder (Appendix A) using exactly the rules of section 4, and
cross-checked against the source vectors where one exists. Sequence numbers are examples; use an 8-bit
counter that you increment per request and correlate on `(cmd, origin seq)`. Write every command to
`FD4B0002` **with response** (2.2; OS-edge:lib/ble/ble_engine.dart:4871-4873). One command in flight at a time
[INF; OS-edge awaits each reply, OS-edge:lib/ble/ble_engine.dart:5060-5102].

### 5.1 (a) Standard heart-rate broadcast (persistent device config)

**What NOOP actually sends** (iOS and Android, opt-in "Broadcast heart rate", shipped in NOOP 2.6.5, #181):
`SET_DEVICE_CONFIG_VALUE (119 = 0x77)` with key `whoop_live_hr_in_adv_ind_pkt` and value ASCII `'1'` to enable,
`'0'` to disable, sent with response, then a mandatory read-back with `GET_DEVICE_CONFIG_VALUE (121 = 0x79)` after
200 ms, with an 8 s timeout (NOOP:Strand/BLE/BLEManager.swift:3698-3750, 3787; NOOP:CHANGELOG.md:1788-1795).
NOOP re-applies it on every connection while the opt-in is on (NOOP:Strand/BLE/BLEManager.swift:6985). Its
broadcast path only checks `state.connected, state.bonded` (NOOP:Strand/BLE/BLEManager.swift:3701-3703), but NOOP's
other config writes insist on the genuine encrypted bond because over the live-HR-only link "the writes silently
fail (#269)" (NOOP:Strand/BLE/BLEManager.swift:3515-3519, 3809-3814). Pulse should only write after the bond.

Effect, per NOOP: it "makes the strap advertise its heart rate as a standard 0x180D BLE sensor. Validated on real
hardware (paired on a Garmin Edge 840)" (NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/Whoop5Config.swift:34-38).
Turning it off with `'0'` is also hardware-confirmed: "a Garmin Edge 840 stops seeing the broadcast"
(Whoop5Config.swift:123-127). Caveat: "A reporter on FW 50.36.2.0 saw the flag written yet the strap never
advertised 0x180D" (NOOP:Strand/BLE/BLEManager.swift:3731-3733), and "a CONFIRMED read-back means the FLAG is
stored, NOT that the strap advertises 0x180D — some firmware (e.g. 50.36.x) stores it but doesn't advertise"
(NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/DeviceConfigWriteGate.swift:485-488). The GitHub report behind
this (ryanbr/noop#1061, 2026-08-03, MG, 50.36.2.0, iOS): "the strap's BLE advertisement never carries the standard
Heart Rate Service (0x180D)", while once connected "the strap's GATT does include the standard services". The
maintainer closed it after app-side fixes; the firmware question "stays open", and the Garmin validation was on a
strap whose model is not stated (ryanbr/noop PR #1200, #1201). The reporter never posted a read-back.
Firmware semantics (NOOP reference page): tri-state; "Stored 1 selects this advertising preference before the
two-HRM preference; 0/2 do not. Exact advertised contents and timing remain unresolved"
(NOOP:docs/PROTOCOL_CONFIGURATION.md:165-166, 362-365).

**[CONFLICT] body length.** Two encodings exist; both carry revision `01`, the key NUL-padded to 32 bytes, then
ASCII `'1'`:

| Form | Body | Who | Status |
|---|---|---|---|
| 65-byte | `01` + key[32] + value[32] (value `'1'` + 31 × `00`) | NOOP reference page: "The current named SET body is **65 bytes**" (NOOP:docs/PROTOCOL_CONFIGURATION.md:129-134); OS-proto builder (OS-proto:lib/src/commands.dart:699-711); Leonard schema (Leonard:protocol/whoop5_protocol.json:87). The official app's 32 captured `SET_FF_VALUE (120)` writes, the sibling command, all had this 65-byte shape (Leonard:re/analyze_official_sync.py:42-48 filters `len(a) >= 65`; Leonard:re/results/official_sync_ios.txt:7-23). | [DOC] + official-app shape for 120 |
| 34-byte | `01` + key[32] + `'1'` (pad to 4 adds 3 zeros) | NOOP's shipped code (NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/Whoop5Config.swift:87-97; BLEManager.swift:3718-3719; golden test NOOP:android/app/src/test/java/com/noop/protocol/BroadcastHrConfigTest.kt:32-47) | [HW] (Garmin Edge 840) |

NOOP's own reference page warns that "A shorter historical request, with one value character and a few padding
bytes, does not establish the complete request contract" (NOOP:docs/PROTOCOL_CONFIGURATION.md:134). OS-proto notes
the shorter body "used to work by accident: the strap stopped at the first NUL" (OS-proto:lib/src/commands.dart:684-688),
and that a 33-byte body *without* the revision byte was rejected (OS-proto:lib/src/commands.dart:699-702).
**Recommendation: send the 65-byte form; if the read-back does not show `1`, try the NOOP 34-byte form once.**

**[CONFLICT] the "off" value.** NOOP writes `'0'` and says that switching off is hardware-confirmed
(Whoop5Config.swift:118-127). OS-proto's boolean writer uses `'1'` enable / `'2'` disable and never writes `'0'`
(OS-proto:lib/src/commands.dart:713-726); Leonard says "ASCII '1' = on, '2' = off" (Leonard:protocol/whoop5_protocol.json:89).
NOOP's firmware notes say 0 and 2 both mean "not selected" for this key (NOOP:docs/PROTOCOL_CONFIGURATION.md:144,165).
**Recommendation: read the value first and store it; to undo, write back exactly what you read.**

Request, enable (65-byte form), seq 4, 80 bytes:
```
aa 01 48 00 00 01 f3 b1 23 04 77 01
77 68 6f 6f 70 5f 6c 69 76 65 5f 68 72 5f 69 6e 5f 61 64 76 5f 69 6e 64 5f 70 6b 74 00 00 00 00   key[32]
31 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00   value[32] = "1"
2b af c4 b3
```
(inner = 3 + 65 = 68 bytes, already a multiple of 4; declared length `0x48` = 72.)

Same, NOOP 34-byte form, seq 4, 52 bytes:
```
aa 01 2c 00 00 01 ec 81 23 04 77 01 77 68 6f 6f 70 5f 6c 69 76 65 5f 68 72 5f 69 6e 5f 61 64 76 5f 69 6e 64 5f 70 6b 74 00 00 00 00 31 00 00 00 7f f7 d2 5a
```

Disable with `'0'` (65-byte form), seq 0x0f:
```
aa 01 48 00 00 01 f3 b1 23 0f 77 01 77 68 6f 6f 70 5f 6c 69 76 65 5f 68 72 5f 69 6e 5f 61 64 76 5f 69 6e 64 5f 70 6b 74 00 00 00 00
30 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 6e b7 84 bf
```

Response to 119: a type-36 frame for cmd 119; NOOP records its result byte (offset 12) but never treats it as
proof (NOOP:Strand/BLE/BLEManager.swift:3764-3771; DeviceConfigWriteGate.swift:44-50). A body layout for the SET
reply is not documented.

**Reading the current value:** `GET_DEVICE_CONFIG_VALUE (121)`, request `01` + key[32]
(NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/DeviceConfigReadProbe.swift:159-164; NOOP:docs/PROTOCOL_CONFIGURATION.md:306-310).
Seq 3, 48 bytes:
```
aa 01 28 00 00 01 ed b1 23 03 79 01 77 68 6f 6f 70 5f 6c 69 76 65 5f 68 72 5f 69 6e 5f 61 64 76 5f 69 6e 64 5f 70 6b 74 00 00 00 00 bb 60 e5 5e
```
Response body (after cmd/origin/result, i.e. from frame offset 13), 65 bytes (NOOP:docs/PROTOCOL_CONFIGURATION.md:310-330):

| Body offset | Size | Field |
|---:|---:|---|
| 0 | 1 | revision 1 |
| 1 | 32 | key echo (first 31 bytes + NUL) |
| 33 | 32 | value as NUL-terminated ASCII text: `"0"`, `"1"` or `"2"` for this key |

Accept the value only if result = 1 **and** the echoed key matches. Unknown key or read error → result 0, zero
value; a storage-slot read failure can give result 1 with a zero value (same lines). A real read on GitHub
returned `whoop_live_hr_in_adv_ind_pkt = '0'` and `whoop_live_2_hrm_devices = '0'` (ryanbr/noop#103, comment by
vishk23, 2026-07-27), so `'0'` is the value to expect on a band that never had broadcast enabled. The band's own
console confirms it parses the write: "BLE_CMD: Attempt to set whoop_live_hr_in_adv_ind_pkt to 1" (ryanbr/noop#393,
log posted 2026-07-13, firmware 50.39.1.0).

**Second, cheaper indicator:** the Hello body byte 101. OS-proto parses it as `hrBroadcast` ("parsed, not a
readiness gate", OS-proto:lib/src/control.dart:374,480); NOOP calls it "Profile/configuration value, 0-2"
(NOOP:docs/PROTOCOL_TRANSPORT.md:287). [INF] It may mirror this key; log it, do not rely on it.

**The other key, `whoop_live_2_hrm_devices`:** "Stored 1 selects the named preference ... Exact connection capacity
and factory state remain unresolved" (NOOP:docs/PROTOCOL_CONFIGURATION.md:166). NOOP refuses to write it
(NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/DeviceConfigWriteGate.swift:96-106). **Do not write it.** It is
not needed for one phone.

**Alternative, not recommended: `TOGGLE_GENERIC_HR_PROFILE (14)`** `[01]`/`[00]`. NOOP's reference page lists it as
supported on 5/MG: "One byte 0/1 ... Updates a nonvolatile policy; subsequent standard-GATT behavior and observed
restart survival unresolved" (NOOP:docs/PROTOCOL_COMMANDS.md:78,305). NOOP only sends it to WHOOP 4
(NOOP:Strand/BLE/BLEManager.swift:3698-3708); OS-proto blocks it (OS-proto:lib/src/constants.dart:49-51,284). Leonard
lists events 24/25 `BLE_HR_PROFILE_ENABLED/DISABLED` (Leonard:protocol/whoop5_protocol.json:112-113). Format-1 frame,
seq 0x13, for reference only: `aa 01 08 00 00 01 e6 71 23 13 0e 01 fd df 27 64`.

### 5.2 (b) Proprietary realtime HR stream

`TOGGLE_REALTIME_HR (3)`, body `[01]` on / `[00]` off. "hardware-confirmed (issue #17)", "the verified step that makes
a bonded 5/MG strap start streaming" (NOOP:Strand/BLE/BLEManager.swift:2319-2323, 6957-6970; NOOP:docs/PROTOCOL_COMMANDS.md:304).
OS-edge sends the same, re-sends it if no HR arrives for 60 s, and expects confirmation events 33
`BLE_REALTIME_HR_ON` / 34 `BLE_REALTIME_HR_OFF` (OS-edge:lib/ble/ble_engine.dart:9041-9046, 9119-9126;
OS-proto:lib/src/constants.dart:366-369).

```
on,  seq 6:   aa 01 08 00 00 01 e6 71 23 06 03 01 2b c0 64 cb
off, seq 14:  aa 01 08 00 00 01 e6 71 23 0e 03 00 05 a1 70 b2
```

Output: type-40 `REALTIME_DATA` frames on the FD4B notify characteristics (layout in V5: unix @10, HR @16, R-R count
@17, R-R u16 @18+2i), and, in NOOP's experience, 2A37 notifications too; NOOP iOS stores only 2A37 to avoid
duplicates (NOOP:Strand/BLE/BLEManager.swift:7647-7652). NOOP Android says HR "rides these as REALTIME_DATA frames, NOT
the standard 0x2A37 profile" (NOOP:android/app/src/main/java/com/noop/ble/WhoopBleClient.kt:666-668). [CONFLICT]
Pulse should accept both and prefer 2A37.

**R-R unit [CONFLICT]:** NOOP's reference page says type-40 R-R is in 1/1024 s (NOOP:docs/PROTOCOL_SENSORS.md:218-222).
Leonard showed on two HCI captures that R18 and **2A37** R-R values are **milliseconds** (0.9992 of elapsed time as
ms vs 0.976 as 1/1024 s), and type 40 "likely" too; NOOP code later switched to ms (#2046/#2195)
(Leonard:FINDINGS.md:173-188; Leonard:protocol/whoop5_protocol.json:215-217). V5's 603/587 ms at 98 bpm fits ms
(60000/98 = 612). Pulse's existing RR-unit auto-detection stays useful.

The stream is per-connection and is cleared by a sensor restart; re-arm after every reconnect
(NOOP:docs/PROTOCOL_TRANSPORT.md:456-466; NOOP:docs/PROTOCOL_CONFIGURATION.md:434-439).

### 5.3 (c) Clock

**Reading:** the Hello reply carries the band clock at body offsets 6 (u32 Unix seconds) and 10 (u32 fraction,
1/32768 s) (NOOP:docs/PROTOCOL_TRANSPORT.md:276-277; OS-proto:lib/src/control.dart:359-360). OS-edge uses this as its
primary clock source and only sets the clock if it is more than 2 s off (OS-edge:lib/ble/ble_engine.dart:3803-3871).
Values near 1970 mean an unset RTC (OS-proto:lib/src/control.dart:418-424).

**[CONFLICT] which SET/GET command ids.**

| | Low ids 10/11 ("DEPRECATED" in NOOP's matrix) | High ids 146/147 |
|---|---|---|
| Documented as | `SET_CLOCK_DEPRECATED` / `GET_CLOCK_DEPRECATED`, supported, "Current payload/reply unresolved" (NOOP:docs/PROTOCOL_COMMANDS.md:74-75,313) | `SET_CLOCK` / `GET_CLOCK`: revision 1, u32 seconds, u16 ticks (1/32768 s); reply one byte `[1]` for SET, 7 bytes `[rev][u32 s][u16 ticks]` for GET (NOOP:docs/PROTOCOL_TRANSPORT.md:202-217; Leonard:protocol/whoop5_protocol.json:76-77,163-170). OS-proto's constants: "Replaces SET_CLOCK (0x0A) on gen5" (OS-proto:lib/src/constants.dart:193-196). |
| Sent by real clients | **NOOP iOS:** opcode 10, 8 bytes `[u32 s][00 00 00 00]`, then GET 11 `[]`, "Hardware-validated ordering (#78 fork)" (NOOP:Strand/BLE/BLEManager.swift:6986-6993, 7142-7146, 7160-7164). **OS-edge:** opcode 10, 8 bytes `[u32 s][u16 ticks][00 00]`; "a WHOOP 5 answers GET_CLOCK(11) with a usable time and returns SUCCESS for this exact 8-byte SET form" (OS-edge:lib/ble/ble_engine.dart:8156-8186, 3880-3893). | Nobody. OS-proto/OS-edge: "opcode 146 ... is not an established WHOOP opcode, and a set the strap ignores fails silently" (OS-proto:lib/src/commands.dart:146-151). NOOP's code comment, however: "MAVERICK answers SET_CLOCK at 146, not 10" (NOOP:Strand/BLE/Commands.swift:134-135). |
| Real replies | GET 11: Unix seconds at body offset 0, 49 real replies (Leonard:FINDINGS.md:203; Leonard:protocol/whoop5_protocol.json:171-177) | none in the corpora we read |

**Recommendation:** read the clock from Hello. Only if it is more than 2 s off, send `SET_CLOCK (10)` with
`[u32 seconds][u16 ticks][00 00]` (the two hardware-backed clients agree, and with ticks = 0 their bytes are
identical), then `GET_CLOCK (11)` `[]` and check that body bytes 0-3 are within 2 s of the phone.
Only if that fails, try `146`/`147` as NOOP's reference page describes. ticks = `(ms % 1000) * 32768 / 1000`
(OS-edge:lib/ble/ble_engine.dart:3880-3883). An event 16 `SET_RTC` is listed by Leonard (json:110); OS-proto treats
the "RTC latched" event as confirmation (OS-proto:lib/src/constants.dart:353-354).

```
SET_CLOCK (10), 2026-11-03 12:00:00 UTC (1793707200 = 0x6AE9CCC0), ticks 0, seq 7:
aa 01 10 00 00 01 e0 d1 23 07 0a c0 cc e9 6a 00 00 00 00 00 e5 d4 fa 80
GET_CLOCK (11), seq 8:
aa 01 08 00 00 01 e6 71 23 08 0b 00 bf 57 24 7e

fallback, SET_CLOCK (146) rev 1, same time, seq 7:
aa 01 10 00 00 01 e0 d1 23 07 92 01 c0 cc e9 6a 00 00 00 00 1d 01 b6 7c
fallback, GET_CLOCK (147) rev 1, seq 8:
aa 01 08 00 00 01 e6 71 23 08 93 01 3b 67 bb b0
```

Why it matters: "an un-clocked WHOOP 5 discards sensor data ('RTC timestamp … is invalid; not saving data to
flash')" (NOOP:Strand/BLE/BLEManager.swift:6987-6991). Wrong-length SETs can be ACKed but not latched
(OS-proto:lib/src/commands.dart:139-144), so always read back.

### 5.4 (d) Battery level and charging state

| Source | What | Notes |
|---|---|---|
| `2A19` (standard) | 1 byte percent | NOOP iOS uses only this for 5/MG, read after the bond (refused before), throttled to about 60 s; "the 5/MG sends NO unsolicited battery notification" (NOOP:Strand/BLE/BLEManager.swift:5203-5210, 2489-2514). |
| `GET_BATTERY_LEVEL (26)` | body u32 whole percent; error = result 0 + 4 zero bytes | NOOP:docs/PROTOCOL_TRANSPORT.md:253-259; real reply V2 (47 %). Request body empty or `00` (identical after padding). NOOP iOS does not send it to 5/MG; OS-edge does, with an empty body (OS-edge:lib/ble/ble_engine.dart:4267,8780). |
| Hello body 1-4 | u32 battery in tenths of a percent | NOOP:docs/PROTOCOL_TRANSPORT.md:274; OS-proto:lib/src/control.dart:349-357 |
| Event 3 `BATTERY_LEVEL` | payload @20: revision @20, SoC tenths u16 @21, mV u16 @25, charging u8 @30 | Real frame in 4.4 (49.9 %, 3833 mV, charging 0); NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5EventTests.swift:28-42; Leonard:protocol/whoop5_protocol.json:228-234 |
| Events 7 / 8 | `CHARGING_ON` / `CHARGING_OFF` | Leonard:protocol/whoop5_protocol.json:109; NOOP:docs/PROTOCOL_IMPLEMENTATION.md:346-348 |
| Hello body 5 | OS-proto: `charging` = bit 0 (OS-proto:lib/src/control.dart:358,464). NOOP: "Opaque state byte" (NOOP:docs/PROTOCOL_TRANSPORT.md:275). | [CONFLICT]; use events instead. |

`GET_BATTERY_PACK_INFO (151)` is about the **external battery pack accessory**, not the band's own charging
(NOOP:docs/PROTOCOL_TRANSPORT.md:303-322; the real fixture's serial is `WBB5AP0126395`,
NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/BatteryPackInfoTests.swift:17-26); on "WHOOP MG fw 50.39.1.0
opcode 151 answers FAILURE(0)" (NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/BatteryPackInfo.swift:109-110).
Not needed.

```
GET_BATTERY_LEVEL (26), seq 13:  aa 01 08 00 00 01 e6 71 23 0d 1a 00 44 b6 36 2b
```

### 5.5 (e) Hello / version / firmware: `GET_HELLO (145)`

Request revision 1 (`[01]`). Seq 1 is V1; seq 2: `aa 01 08 00 00 01 e6 71 23 02 91 01 6f 80 1a 8f`.
Reply: PENDING first, then SUCCESS with a 107-byte body (revision 3 gives 111) (NOOP:docs/PROTOCOL_TRANSPORT.md:263-301).

| Body offset | Size | NOOP (50.42.1.0) | OS-proto (Gen5HelloInfo) |
|---:|---:|---|---|
| 0 | 1 | revision | revision |
| 1 | 4 | battery, tenths of % | same |
| 5 | 1 | opaque state byte | bit 0 = charging |
| 6 | 4 | Unix seconds | same |
| 10 | 4 | fraction, 1/32768 s | same |
| 14 | 11 | identity text A | serial, NUL-terminated ASCII (e.g. `5AM...`) |
| 25 | 24 | opaque identity block | "commitHex" |
| 49 | 30 | identity text B | "cpuHex (also the signature)" |
| 79 | 4 | version-specific word, value 13 | hardware family |
| 83 | 4 | opaque cached word | PCBA revision |
| 87 | 4 | opaque state word | optical discriminator: 0-37 = MG ("MAVERICK"), 48-85 = WHOOP 5.0 |
| 91 | 3 | version components 50, 42, 1 | fw major, minor, build |
| 94 | 4 | version suffix 0 | fw "unreleased" u32 |
| 98 | 3 | opaque | signal-processor version |
| 101 | 1 | profile/configuration value 0-2 | `hrBroadcast` |
| 102 | 1 | opaque cached state | wrist on (== 1) |
| 103 | 4 | preparation status bits (`0x10` A missing, `0x20` B missing) | error byte (signed, 1 byte) |

Sources: NOOP:docs/PROTOCOL_TRANSPORT.md:271-296; OS-proto:lib/src/control.dart:341-486; Leonard's subset agrees on
battery, clock, firmware and prep status (Leonard:protocol/whoop5_protocol.json:182-195). Firmware string =
`b[91].b[92].b[93].u32(b[94])`, e.g. `50.41.1.0` (OS-proto:lib/src/control.dart:426-427). The identity blocks may
be personal device data; NOOP: "a protocol decoder should extract only the fields needed" (NOOP:docs/PROTOCOL_TRANSPORT.md:219).
DIS also gives model `MG`, serial prefix `5AM` (MG) or `5AG` (5.0), and firmware/hardware revision strings
(NOOP:docs/PROTOCOL_WHOOP5.md:68-83). Command 7 `REPORT_VERSION_INFO` and 35 `GET_HELLO_HARVARD` are WHOOP 4; do not
use them on 5/MG (NOOP:docs/PROTOCOL_COMMANDS.md:71,99; NOOP:docs/PROTOCOL_TRANSPORT.md:300-301; OS-proto:lib/src/constants.dart:47-48).

### 5.6 (f) History download

**Flow** (NOOP:docs/PROTOCOL_TRANSPORT.md:221-233, 362-425; NOOP:docs/PROTOCOL_IMPLEMENTATION.md:680-725;
OS-proto:lib/src/constants.dart:336-341; OS-edge:lib/ble/ble_engine.dart:7209-7763):

```
phone                                           band
GET_DATA_RANGE (34) [] ----------------------->
                       <----------------------- 36 cmd 34 result 2 PENDING (V6)
                       <----------------------- 36 cmd 34 result 1, 65-byte body (V7)
SEND_HISTORICAL_DATA (22) [00] --------------->
                       <----------------------- 36 cmd 22 (acceptance: "state plus two zero bytes")
                       <----------------------- 49 METADATA type 1 HISTORY_START
                       <----------------------- 47 HISTORICAL_DATA records (R18 1 Hz summaries, ...)
                       <----------------------- 49 METADATA type 2 HISTORY_END (token @[21,29))
   persist records + token durably
HISTORICAL_DATA_RESULT (23) [01]+token ------->        (band advances its trim boundary)
                       <----------------------- 47 ... more records ...
                       <----------------------- 49 HISTORY_END ...   (ACK every one, ~every 50 records)
                       <----------------------- 49 METADATA type 3 HISTORY_COMPLETE   (do not ACK)
(official app then often sends ABORT_HISTORICAL_TRANSMITS (20))
```

- `GET_DATA_RANGE` first: NOOP's reference says "WHOOP 5/MG requests the range before history"
  (NOOP:docs/PROTOCOL_TRANSPORT.md:223-224); the official app "queries GET_DATA_RANGE before every history sync"
  (Leonard:FINDINGS.md:83-84). NOOP iOS skips it; NOOP Android sends it with a 2 s fail-open
  (NOOP:android/app/src/main/java/com/noop/ble/WhoopBleClient.kt:1018,10968-10979). Treat it as optional and
  diagnostic.
- `SEND_HISTORICAL_DATA (22)`: NOOP "Payload MUST be [0x00], NOT empty: verified on-device ... (empty → 0
  frames ...)" (NOOP:Strand/BLE/BLEManager.swift:2599-2603); OS-proto "gen5 wants an EMPTY body"
  (OS-proto:lib/src/commands.dart:110-117). The NOOP observation matters for the WHOOP 4 envelope, which has no
  padding; in 5/MG format 1 **both produce the same bytes** after padding: `aa 01 08 00 00 01 e6 71 23 0a 16 00 cd ef cc 82` (seq 10). The command's own response "returns
  state plus two zero bytes; states 6/7/9/10 fail and others succeed" and is not the data
  (NOOP:docs/PROTOCOL_COMMANDS.md:309).
- Records arrive as type 47 (layout byte at 9: 18 = 1 Hz biometric summary with HR, R-R, temperature; 20/21/26 =
  optical/IMU) (NOOP:docs/PROTOCOL_SENSORS.md:205-208; Leonard:FINDINGS.md:76-79). Event (48) and console (50)
  frames are interleaved; NOOP counts 47/48/49/50/56 as offload traffic (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:318-321).
- **HISTORY_END** (V3): meta type at 10, unix at 11, subsec at 15, **u32 at 17 = expected record count of the burst**
  per OS-proto ("Expected packet count = u32 at inner[9]"; NOOP calls it unresolved), **token = frame[21..<29]**
  (NOOP:Strand/Collect/Backfiller.swift:389-396 "`let start = family == .whoop5 ? 21 : 17`"; Leonard:protocol/whoop5_protocol.json:255-257;
  OS-proto:lib/src/control.dart:1191-1240, token = `inner.sublist(13, 21)`). First token word = trim/read page,
  second = write-wrap count, "NOT an identifier" (OS-proto:lib/src/control.dart:1198-1203).
- **ACK** = `HISTORICAL_DATA_RESULT (23)` with `[01] + token` verbatim, **with response**, only after the chunk and
  its cursor are committed locally (NOOP:docs/PROTOCOL_TRANSPORT.md:231; NOOP:Strand/Collect/Backfiller.swift:26-33;
  OS-edge:lib/ble/ble_engine.dart:7507-7512). Never rebuild the token from decoded values
  (NOOP:docs/PROTOCOL_TRANSPORT.md:376-381). Template (seq 11, token from V3):
  `aa 01 10 00 00 01 e0 d1 23 0b 17 01 41 b6 01 00 10 00 00 00 22 fa 85 d8`. V4 is the seq-0 hardware vector.
- An END with no records is still ACKed; one START is followed by repeated ENDs (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:701-705;
  NOOP:Strand/Collect/Backfiller.swift:577-581). COMPLETE is not ACKed (OS-proto:lib/src/constants.dart:340;
  NOOP:Strand/Collect/Backfiller.swift:375-378).
- END tokens with a first word `ffffffff`, or a pair of `fefefefe` / `fdfdfdfd` words, are special controls. Do
  not synthesise them (NOOP:docs/PROTOCOL_TRANSPORT.md:388-396).

**Which ACK deletes data:** only `HISTORICAL_DATA_RESULT (23)` with `01` + a token. NOOP: "A successful chunk
acknowledgement can allow the strap to reclaim history" (NOOP:docs/PROTOCOL_TRANSPORT.md:233); a user running NOOP
next to the official app: "once the data is fetched by one app, the other one cannot fetch it" (ryanbr/noop#1018,
2026-08-01); OS-edge: "an ACK makes
the band TRIM the acknowledged pages from flash. Acknowledging a burst we only partly received deletes the missing
records from the only place they exist" (OS-edge:lib/ble/ble_engine.dart:7352-7355). Neither `ABORT (20)` nor
`GET_DATA_RANGE` trims ("ABORT_HISTORICAL_TRANSMITS is a stop request, not a trim", NOOP:docs/PROTOCOL_TRANSPORT.md:233).
`FORCE_TRIM (25)` and `SET_READ_POINTER (33)` also move the boundary and are blocked (section 6).

**If we never ACK:** the band resends the END "up to four times before the transfer leaves the END wait" and the
fifth non-success ends the attempt (NOOP:docs/PROTOCOL_TRANSPORT.md:402-409); OS-edge saw a re-offer "about every
2.5 s" (OS-edge:lib/ble/ble_engine.dart:6871-6873). Nothing is trimmed; "a fresh history attempt starts again from
the acknowledged boundary", so unacknowledged records recur and must be de-duplicated
(NOOP:docs/PROTOCOL_TRANSPORT.md:443-453). OS-proto README: the band "re-sends the same batch forever"
(OS-proto:README.md:134-137). The ring holds 131,072 pages of 4 KB (all 589 real replies in Leonard's corpus), a page
holds a median 13.6 s of history (Leonard:FINDINGS.md:102-105), so about **20 days** of backlog fits [INF:
131072 × 13.6 s]. What the band does when an un-ACKed ring fills is **not documented**.

**Negative result:** OS-proto sends `23` with body `00 00` on gen5 to refuse a short burst
(OS-proto:lib/src/commands.dart:62-77); OS-edge uses this when the record count does not match, and notes the band
"drops its own burst size from 50 to 10 after five negative results" (OS-edge:lib/ble/ble_engine.dart:7350).
Pulse does not need it: on a local failure, send `ABORT (20)` `[00]` and try later.
`ABORT`, seq 12: `aa 01 08 00 00 01 e6 71 23 0c 14 00 fd f1 77 b4`.

**Data range body** (V7; NOOP:docs/PROTOCOL_TRANSPORT.md:326-360; Leonard:protocol/whoop5_protocol.json:138-162):
revision @0; ring boundary A @1; read page @5; write page @9; trim (acknowledged) page @13; write-wrap @17; capacity
@21; record estimate @25; derived @29; clock pairs (u32 s, widened u16) @33/37 (boundary), @41/45 (trim side),
@49/53 (read side), @57/61 (newest page). Backlog in pages = `write >= trim ? write - trim : capacity - trim + write`
(Leonard:protocol/whoop5_protocol.json:159). Clock sentinels `0` and `0xFFFFFFFF` mean no usable time.

**Cadence and watchdogs:** the official app runs a round about every 600 s (Leonard:FINDINGS.md:212-213); OS-edge
every 900 s (OS-edge:lib/ble/ble_engine.dart:3171-3209); NOOP every 900 s (`backfillIntervalSeconds = 900`,
NOOP:Strand/BLE/BLEManager.swift:621, started on the 5/MG path at 7004), idle watchdog 60 s re-armed by offload
frames only (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:729-734).

### 5.7 (g) Haptics (trivial) and alarms (not trivial)

`RUN_HAPTIC_PATTERN_MAVERICK (19 = 0x13)`, 12-byte body `[01][47,152,0,0,0,0,0,0][00 00][repeats]`, where
`repeats` = buzzes − 1 (NOOP:docs/PROTOCOL_COMMANDS.md:346; NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/DeviceFamilyFramingTests.swift:295-340;
OS-proto:lib/src/commands.dart:620-651). WHOOP 4's id 79 is rejected with result 3 on an MG
(NOOP:Strand/BLE/BLEManager.swift:2433-2438). Stop: `STOP_HAPTICS (122)` `[01]`
(NOOP:docs/PROTOCOL_COMMANDS.md:355).

```
one buzz, seq 16:  aa 01 14 00 00 01 e1 e1 23 10 13 01 2f 98 00 00 00 00 00 00 00 00 00 00 3f 8f 1a 58
STOP_HAPTICS, seq 17: aa 01 08 00 00 01 e6 71 23 11 7a 01 61 b7 f0 2c
```

Alarms (66-69) use a 21-byte revision-4 record with validation rules and slot ids 1-6
(NOOP:docs/PROTOCOL_ALARMS.md:73-111). Not trivial; skip for now.

---

## 6. Dangerous commands: hard-block list

Implement an **allowlist** (section 10.1), not a blocklist: any command id not explicitly allowed is refused before
framing. The lists below say why, and are the minimum set a unit test should prove is refused. Source key:
N = NOOP, L = Leonard, O = OS-proto/OS-edge.

### 6.1 Destructive, irreversible or update-related (never send)

| Id | Name | Hazard | Flagged by |
|---:|---|---|---|
| 15 `0x0F` | FORGET_BONDS | Erases the band's pairing keys; "the link drops and the user must re-pair from scratch; there is no undo". Supported on 5/MG 50.42.1.0. | N: docs/PROTOCOL_COMMANDS.md:79,360-362; O: OS-proto:lib/src/constants.dart:52-54,301-302. **Not in L's table at all** (Leonard:protocol/whoop5_protocol.json:56-80). |
| 25 `0x19` | FORCE_TRIM | Moves the history trim boundary; un-offloaded data may become unavailable. Body is two u32; the pair `FE FE FE FE FE FE FE FE` "erases everything" per O, "selects a special mode ... current write boundary" per N. | N: docs/PROTOCOL_IMPLEMENTATION.md:524,660-667; docs/PROTOCOL_TRANSPORT.md:388-396; O: OS-proto:lib/src/constants.dart:63-71; L: json:80 |
| 33 `0x21` | SET_READ_POINTER | Moves the flash read pointer; can skip unsynced records or replay old ones. | N: docs/PROTOCOL_TRANSPORT.md:233; O: OS-proto:lib/src/constants.dart:272-275; L: json:80 |
| 29 `0x1D` | REBOOT_STRAP | Reboots (hardware-confirmed on a 5.0, empty body). Data kept, but interrupts offload. User-confirmed only, if ever. | N: docs/PROTOCOL_IMPLEMENTATION.md:542-545,668-674; O: OS-proto:lib/src/constants.dart:73; L: json:80 |
| 32 `0x20` | POWER_CYCLE_STRAP | Hard power cycle. | N: docs/PROTOCOL_IMPLEMENTATION.md:525,546-548; O: constants.dart:74-76; L: json:80 |
| 36, 37, 38 | START_FIRMWARE_LOAD / LOAD_FIRMWARE_DATA / PROCESS_FIRMWARE_IMAGE (legacy numbering) | Firmware write (result 3 "unsupported" on 50.42.1.0, block anyway). | N: docs/PROTOCOL_IMPLEMENTATION.md:526-528; O: constants.dart:80-91; L: json:80 |
| 45 `0x2D` | ENTER_BLE_DFU | Enters the DFU bootloader. | N: docs/PROTOCOL_IMPLEMENTATION.md:529; O: constants.dart:258; L: json:80 |
| 83 `0x53` | VERIFY_FIRMWARE_IMAGE | Part of the update flow. | N: docs/PROTOCOL_IMPLEMENTATION.md:535-538; docs/PROTOCOL_UPDATES.md:61; L: json:80 |
| 85 | LOAD_FIRMWARE_DATA_ALIAS (WHOOP 4 numbering) | Firmware write. | N: docs/PROTOCOL_COMMANDS.md:149 |
| 99, 100, 101 | RESET_FUEL_GAUGE, CALIBRATE_CAPSENSE, RESET_CAPSENSE | Battery-gauge / touch-sensor calibration resets (WHOOP 4 numbering; unsupported on 5/MG). | N: docs/PROTOCOL_IMPLEMENTATION.md:530; docs/PROTOCOL_COMMANDS.md:163-165; L: json:80 (99, 100) |
| 142, 143, 144 `0x8E-0x90` | START_FIRMWARE_LOAD_NEW / LOAD_FIRMWARE_DATA_NEW / PROCESS_FIRMWARE_IMAGE_NEW | **The real 5/MG firmware-update trio.** | N: docs/PROTOCOL_IMPLEMENTATION.md:531-538; docs/PROTOCOL_UPDATES.md:57-77; O: constants.dart:309-315; L: json:80 |
| 155, 156, 157, 158 | START_CERTIFICATE_TRANSFER / LOAD_CERTIFICATE / VERIFY_CERTIFICATE / PROCESS_CERTIFICATE | Device-authorization certificate path (section 7). | N: docs/PROTOCOL_COMMANDS.md:219-222,390-397; docs/PROTOCOL_UPDATES.md:111-113; L: json:78-80. Not present in O. |
| 159 `0x9F` | LOCK_DEVICE | Device lock (section 7). | N: docs/PROTOCOL_COMMANDS.md:223; L: json:79-80 |

### 6.2 Persistent or state-changing (refuse unless a specific, user-initiated feature needs it)

| Id | Name | Why | Flagged by |
|---:|---|---|---|
| 14 `0x0E` | TOGGLE_GENERIC_HR_PROFILE | Writes a non-volatile HR-profile policy. Its effect on standard GATT on 5/MG is unresolved (see 5.1). | N: docs/PROTOCOL_COMMANDS.md:305; O: constants.dart:49-51,284 |
| 119 `0x77` | SET_DEVICE_CONFIG_VALUE | Persistent NVM write. **Allow only** key `whoop_live_hr_in_adv_ind_pkt` with value `1`, or the value read before the first write (undo). NOOP admits only this key with `1`/`0`, plus an MG ECG key we do not need. | N: Packages/WhoopProtocol/Sources/WhoopProtocol/DeviceConfigWriteGate.swift:96-106,178-209; O: constants.dart:277-283 |
| 120 `0x78` | SET_FF_VALUE | Persistent feature-flag write (R22 deep data). Not needed. | N: DeviceConfigWriteGate.swift:75-78; O: constants.dart:283 |
| 140, 77 | SET_ADVERTISING_NAME (5/MG), SET_ADVERTISING_NAME_HARVARD (4) | Renames the band. | N: docs/PROTOCOL_COMMANDS.md:374; O: OS-proto:lib/src/constants.dart:242 (in `forbidden`) |
| 148 `0x94` | SET_WEAR_DETECTION_OVERRIDE | Forces "worn"; sensors keep running off-body. | N: docs/PROTOCOL_COMMANDS.md:372; O: constants.dart:285-287 |
| 149 `0x95` | SET_LED_ACCESSIBILITY | Persistent; can reset other options in the same settings record to defaults. | N: docs/PROTOCOL_COMMANDS.md:373,383; O: constants.dart:290-299 |
| 153, 154 `0x99, 0x9A` | TOGGLE_PERSISTENT_R20 / R21 | Persistent optical/IMU collection: "stuck-LED / battery-drain footgun". | N: docs/PROTOCOL_CONFIGURATION.md:219-230; O: constants.dart:184-188,276,289 |
| 138 `0x8A` | SET_SIGNAL_PROCESSING_CONFIGURATION | Changes DSP preset. | N: docs/PROTOCOL_COMMANDS.md:377; O: constants.dart:300 |
| 61 `0x3D` | SET_AFE_PARAMETERS | Retunes the optical front end; can degrade the band's own HR. | N: docs/PROTOCOL_CONFIGURATION.md:243-280; O: constants.dart:95-97 |
| 81, 82, 105-108, 150 | raw data start/stop, IMU/optical session and live toggles, gyro | Battery drain; overlapping session state. Not needed. | N: docs/PROTOCOL_CONFIGURATION.md:208-237,286-302 |
| 123-127, 139 | ECG ("Labrador") controls, wrist select | Not needed. | N: docs/PROTOCOL_IMPLEMENTATION.md:479-503 |
| 48 `0x30` | SEND_EVENT_PACKETS | Turning it off "silences every EventId". | O: OS-proto:lib/src/commands.dart:919-925; N: docs/PROTOCOL_COMMANDS.md:306 |
| 103 | DISABLE_BLE_UART | Effect unknown. | N: docs/PROTOCOL_COMMANDS.md:378 |
| 96, 97 | ENTER / EXIT_HIGH_FREQ_SYNC | Not needed. | N: docs/PROTOCOL_COMMANDS.md:317-342 |
| 66-69, 19, 122 | alarms, haptics | Only from an explicit user action (5.7). | N: docs/PROTOCOL_ALARMS.md:73-111 |
| 10, 146 | SET_CLOCK (both numberings) | OS-proto lists both in `OpcodeSafety.forbidden` (never auto-fire). Pulse sends one only when the band clock is wrong (5.3). | O: OS-proto:lib/src/constants.dart:235-237 |

For comparison, NOOP iOS's 5/MG send path admits only: 3, 19 (as the 5/MG form of 79), 66-69, 29, 98, 84, 22, 23,
10, 11; plus 117/118, 20, 121/128 and 81/82/106 only while a probe or run is in flight; 119/120 only through their
key-aware write gates; ECG ids only with an opt-in on an attested MG. Everything else is dropped before framing
(NOOP:Strand/BLE/BLEManager.swift:2336-2431).

### 6.3 Events that should raise an alarm in the log

From Leonard:protocol/whoop5_protocol.json:107-124: 18 `PAIRING_MODE`, 26 `TRIM_ALL_DATA`, 27 `TRIM_ALL_DATA_ENDED`,
37 `SHIP_MODE_ENABLED`, 13 `RTC_LOST`, 15 `BOOT`. OS-proto names 26/27 "Full-flash trim (data erase) started /
finished" (OS-proto:lib/src/constants.dart:370).

---

## 7. The 45-day certificate counter / lock status

**Bottom line: there is one report, two days old, and nothing is known about what happens at zero.**

### 7.1 What is known

- **The only report:** ryanbr/noop#2890 (opened 2026-11-01, WHOOP MG, firmware 50.42.1.0; no replies as of
  2026-11-03). The band's own console logs "Flash: certificate counter set to 3888000 sec." and "BLE: Lock status
  updated to UNLOCKED." "whenever the official app pushes a certificate (commands 155-158), about weekly". The
  author worries that "the strap may lock itself if no new certificate arrives" and writes: "I have not found anyone
  documenting what happens when this counter reaches zero." 3,888,000 s is exactly **45 days**.
- **The commands:** 155 `START_CERTIFICATE_TRANSFER`, 156 `LOAD_CERTIFICATE`, 157 `VERIFY_CERTIFICATE`,
  158 `PROCESS_CERTIFICATE`, 159 `LOCK_DEVICE` (NOOP:docs/PROTOCOL_COMMANDS.md:219-223; Leonard:protocol/whoop5_protocol.json:78-80,
  names taken "from the official app 5.473.0" per ryanbr/noop PR #2828, 2026-10-21, open). NOOP: "They gate an
  authorization state that requires a validly signed, identity-matching certificate; NOOP implements no update,
  authorization or unlock path, and the signing key and detailed validation rules are outside this reference"
  (NOOP:docs/PROTOCOL_UPDATES.md:111-113). OS-proto/OS-edge do not mention them at all.
- **Renewal:** only the official app is reported to send 155-158. A decompiled copy of the official Android app
  5.473.0 in a third-party GitHub repository contains a `StrapUnlockApi` that requests
  `firmware-service/v4/strap/unlock-token` with an `X-WHOOP-Strap-Id` header and a `strapSignature`, and receives a
  `token` (Sigurius23/REA-Plus-WIP, `com/whoop/strapauth/client/StrapUnlockApi.java`). [INF] The certificate is
  issued by WHOOP's server for that strap, so a non-official client cannot create one. Whether WHOOP issues it to an
  account without a membership is unknown.
- **No lock field is documented** in the Hello reply. Candidate opaque fields: body byte 5, word 87, byte 102, and
  revision-3 word 107; preparation bit `0x40` "full meaning remains unresolved" (NOOP:docs/PROTOCOL_TRANSPORT.md:271-296).
- **The official app's 5 h overnight capture contains no certificate commands** (Leonard:re/results/official_sync_ios.txt:2),
  consistent with "about weekly".

### 7.2 Indirect evidence (no one has reported a locked 5/MG)

- An MG owner who has "never had a WHOOP membership or used the official app" (firmware 50.40.1.0, second-hand band)
  kept recording and offloading from 24 Sep to 25 Oct: "29,787 unique v20 records" (ryanbr/noop#891 comment of
  2026-10-09; ryanbr/noop#1992 comment of 2026-10-25). About 5 weeks: under 45 days, and the previous owner's last
  certificate date is unknown.
- 50.42.1.0, "The official app was never used with this strap", history works for the night shown
  (ryanbr/noop#103, comment of 2026-10-29). 50.39.1.0 without a subscription: "History offload has worked normally on
  this strap ever since" (ryanbr/noop#1635, comment of 2026-08-30).
- Clock loss, not a certificate, is the documented cause of a band that stops saving data ("not saving data to
  flash" until the clock was set; NOOP:Strand/BLE/BLEManager.swift:6987-6991).

### 7.3 What Pulse can and should do

- **Nothing can renew it**, and nothing should try: 155-159 are hard-blocked (6.1). Sending 159 `LOCK_DEVICE` or
  replaying captured certificates could lock the band.
- **Expect the worst case:** if the lock is real, it would start about **45 days after the WHOOP app last pushed a
  certificate** to this band. That date is not visible to us. If the WHOOP app was removed weeks ago, the deadline may
  be soon or may already have passed.
- **Monitor instead:** log, on every connect, the Hello bytes 5, 87-90, 102 and 103-106 and the revision-3 word if any,
  and keep all `CONSOLE_LOGS` (type 50) text; search it for "Lock status" and "certificate". Alert if history stops
  arriving, if 2A37 stops, or if commands begin to return result 0 or 3.
- **Fallback if it locks:** using the official app once (it would need a WHOOP account, possibly a membership) is
  the only renewal path anyone has described. Keep Pulse's core (2A37 heart rate for runs and sleep) dependent on
  as few proprietary commands as possible, ideally only the realtime toggle, so a lock that blocks history or
  settings still leaves live HR working. Whether a lock also stops 2A37 is unknown.

---

## 8. Firmware versions each source was verified on

| Source | Firmware named | What it covers | Citation |
|---|---|---|---|
| NOOP | **50.42.1.0** | Baseline for all its WHOOP 5/MG reference pages; "These baseline contracts do not claim device validation." | NOOP:docs/PROTOCOL.md:14-19 |
| NOOP | 50.39.1.0 / 50.40.1.0 / 50.41.1.0 / 50.38.1.0 | ECG on MG / optical-IMU records and reboot / R-R conversion / older Hello decoding | NOOP:docs/PROTOCOL.md:21-23 |
| NOOP | 50.38.1.0 | The real command-response fixtures (battery V2, data range V7) | NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5CommandResponseTests.swift:4-13 |
| NOOP | 50.36.2.0 | A user report where the broadcast flag was written but the band never advertised `0x180D` | NOOP:Strand/BLE/BLEManager.swift:3731-3733 |
| GitHub reports | 50.36.2.0 to **50.43.1.0** | 50.36.2.0 (ryanbr/noop#1061); 50.39.1.0 (#393, #1635); 50.40.1.0 (#891, #1992); 50.41.1.0 (#1635 root cause, #217 "released today" 2026-08-06); 50.42.1.0 (#2890, #1018, #103); **50.43.1.0** on iOS (ryanbr/noop#2843, 2026-10-24; OpenStrap/edge PR #654, 2026-10-31) | GitHub, read 2026-11-03 |
| NOOP | 50.39.1.0 | Real GET_DATA_RANGE PENDING + SUCCESS pair from a WHOOP MG `WS50_r00` (V6) | NOOP:Packages/WhoopProtocol/Tests/WhoopProtocolTests/DataRangeTests.swift:129-138 |
| NOOP | 50.39.1.0 | Battery-pack command 151 answers FAILURE(0) on an MG | NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/BatteryPackInfo.swift:109-110 |
| Leonard | 50.33.2.0, 50.38.1.0, 50.39.1.0 | Captures in its corpus: an MG HCI capture (50.33.2.0), a WHOOP 5.0 `WG50_r52` (50.38.1.0), R20 donor (50.39.1.0). FINDINGS says the corpus work was done without a strap of its own; its section 16 later uses five days of "one owner's strap" (firmware not stated). | Leonard:re/organize_corpus.py:34-47; Leonard:FINDINGS.md:8-12,113,289-292 |
| Leonard | 50.37 to 50.42 | Skin-temperature field seen across this range | Leonard:README.md:172 |
| Leonard | official Android app 5.473.0 | Static analysis source for names/tables ("apk" tier) | Leonard:FINDINGS.md:5,322 |
| OS-proto | 50.40.1.0, 50.41.1.0 | Hello fixtures (50.40.1.0); MG ECG layout "checked on a WHOOP MG (firmware 50.41.1.0)" | OS-proto:test/gen5_historical_test.dart:720,745,783; OS-proto:lib/src/labrador.dart:4; OS-proto:lib/src/commands.dart:757 |
| OS-edge | none listed | FAQ: "Edge is tested on the firmware your band has now" | OS-edge:docs/faq.html:69-71 |
| Genie | none stated | No transport code at all | Genie:README.md:170-171 |

Read your own band's version from DIS `2A26` (Firmware Revision String), which Pulse can already read, or from
the Hello body bytes 91-97 (section 5.5). The band has had no WHOOP app for a while, so it is probably not on the
newest firmware; nothing here is known to be version-gated except where a row says so.

---

## 9. Licences: what we may port

This is a reading of the licence texts, not legal advice.

| Source | Licence | May we copy/port code into Pulse? | What to do |
|---|---|---|---|
| Leonard | MIT (Leonard:LICENSE:1-21) | **Yes.** | Keep the copyright and permission notice (for example in `THIRD_PARTY_NOTICES.md`). Best candidates: `Packages/Whoop5Protocol/Sources/Whoop5Protocol/Framing.swift` (CRCs, validate, command builder, history ACK, reassembler) and `Decode.swift`. |
| Genie | MIT (Genie:LICENSE:1-3) | **Yes**, but there is little to take: a 44-line frame builder whose header says it was "ported byte-exact from a reference implementation" with no named upstream (Genie:Sources/GenieMax/WhoopFrame.swift:3). | Keep the notice if you copy it. |
| NOOP | PolyForm Noncommercial 1.0.0 (NOOP:LICENSE:1-153) | **Yes for a personal, non-commercial app.** "Any noncommercial purpose is a permitted purpose" and personal use for "personal study, private entertainment, hobby projects" is named explicitly (NOOP:LICENSE:74-84). Changes and new works are licensed "for any permitted purpose" (NOOP:LICENSE:62-66). | If you copy NOOP code, anyone who gets a copy from you must also get the licence terms (or URL) and the line `Required Notice: Copyright 2026 NoopApp` (NOOP:LICENSE:15,52-60). Installing Pulse on your own family's phones is fine. Selling it, putting it on the App Store for money, or other commercial use is not granted, so NOOP-derived code would have to be removed first. NOOP says its protocol facts (UUIDs, frame layouts, CRC parameters, command numbers, offsets) are uncopyrightable and "may be reused freely" (NOOP:LICENSE:7-12). |
| OS-proto | AGPL-3.0 for versions after commit `3ecf17e`; MIT at or before it (OS-proto:NOTICE:1-9) | **Reference only.** Copying AGPL code makes Pulse a derivative work under AGPL-3.0, with source-disclosure duties when it is conveyed. Our shallow clone cannot show which lines predate the MIT cut-off. | Use the facts (bytes, offsets, test vectors), not the code. |
| OS-edge | AGPL-3.0 for versions after commit `1140dac`; MIT at or before it (OS-edge:NOTICE:1-5; OS-edge:LICENSE:1-2) | **Reference only**, same reasoning. | Same. |

Recommendation: port Leonard's MIT Swift for framing and reassembly. Write the session logic yourself, using this
document. NOOP's Swift may be ported for personal use if you keep its notice, but its BLE engine is a 7,677-line
file entangled with the rest of NOOP, so it is easier to reimplement the few behaviours needed.

---

## 10. Recommended minimal safe sequence for Pulse

Items marked **[UNCERTAIN]** are where sources disagree or nothing was verified on hardware. Log every frame in both
directions (hex) during the first tests.

### 10.1 Pulse command allowlist

Refuse every command id not listed here, before framing, with a unit test over 0-255.

| Id | Name | When | Allowed body |
|---:|---|---|---|
| 145 | GET_HELLO | every connect | exactly `01` |
| 3 | TOGGLE_REALTIME_HR | every connect, and on stop | `01` or `00` |
| 121 | GET_DEVICE_CONFIG_VALUE | read-only | `01` + key[32], key must be `whoop_live_hr_in_adv_ind_pkt` |
| 119 | SET_DEVICE_CONFIG_VALUE | user setting "Broadcast HR", only after a 121 read | key `whoop_live_hr_in_adv_ind_pkt`; value `1`, or the exact value previously read (undo) |
| 11, 10 | GET_CLOCK, SET_CLOCK (low ids) | 10 only if the band clock is off by more than 2 s, at most once per connection | 11: empty; 10: 8 bytes `[u32 s][u16 ticks][00 00]` |
| 147, 146 | GET_CLOCK, SET_CLOCK (high ids) | fallback only, if 10/11 failed to latch **[UNCERTAIN]** | 147: `01`; 146: `01` + u32 s + u16 ticks |
| 34 | GET_DATA_RANGE | before each history round (optional) | empty |
| 22 | SEND_HISTORICAL_DATA | history round | `00` |
| 23 | HISTORICAL_DATA_RESULT | after a durable commit | `01` + 8 bytes copied from a CRC-valid `HISTORY_END` received **in this connection** |
| 20 | ABORT_HISTORICAL_TRANSMITS | on local failure or timeout | `00` |
| 26 | GET_BATTERY_LEVEL | optional | empty |
| 19, 122 | haptic buzz, stop | user button only | 5.7 bodies |

### 10.2 One-time preparation (user, manual)

1. On the owner's old iPhone: Settings → Bluetooth → WHOOP band → **Forget This Device** (or turn Bluetooth off)
   (2.3).
2. On the iPhone that runs Pulse, forget any existing "WHOOP ..." entry in Settings → Bluetooth.
3. Take the band off the wrist and tap it until it flashes **blue** (pairing mode), then connect from Pulse right away
   and accept the iOS pairing alert. Put the band back on afterwards: live HR needs skin contact.

### 10.3 Per-connection sequence, with exact frames

The sequence numbers below are the ones used to compute the frames; any 8-bit counter works, but the frames then
differ in byte 9 and in the CRC32.

| Step | Action | Frame (hex) | Expect |
|---:|---|---|---|
| 1 | Scan for service `FD4B0001` or name prefix `WHOOP`; connect; discover services `FD4B0001`, `180D`, `180F`, `180A` and their characteristics. | — | The GATT Pulse already sees. |
| 2 | `setNotifyValue(true)` on `2A37`. Harmless; delivers as soon as the band's HR output is active (2.4). | — | Maybe nothing yet. |
| 3 | **Bond:** write CLIENT_HELLO to `FD4B0002` **`.withResponse`**. Do **not** subscribe the FD4B characteristics before this succeeds (NOOP iOS order, 2.2). **[UNCERTAIN: OS-edge and NOOP's docs subscribe first]** | `aa 01 08 00 00 01 e6 71 23 01 91 01 36 3e 5c 8d` | iOS pairing alert, then `didWriteValueFor` with no error = bonded. Error `insufficientEncryption/Authentication` = band refuses (bonded elsewhere, not in pairing mode): show 10.2 and stop after 2-3 tries. |
| 4 | `setNotifyValue(true)` on `FD4B0003`, `0004`, `0005`, then `0007` (optional). Wait for each `didUpdateNotificationStateFor`. One reassembler per characteristic. | — | No errors. |
| 5 | GET_HELLO again, to receive the reply. | `aa 01 08 00 00 01 e6 71 23 02 91 01 6f 80 1a 8f` | type 36, cmd 145, origin 2: result 2 (pending), then result 1 with 107-byte body. Log firmware (b91-97), battery (b1-4), clock (b6-13), byte 101. Time out after 5 s. |
| 6 | Read the broadcast flag. | `aa 01 28 00 00 01 ed b1 23 03 79 01 77 68 6f 6f 70 5f 6c 69 76 65 5f 68 72 5f 69 6e 5f 61 64 76 5f 69 6e 64 5f 70 6b 74 00 00 00 00 bb 60 e5 5e` | cmd 121, origin 3, result 1, body `01` + key + `"0"`/`"1"`/`"2"`. **Save the original value** (for undo). |
| 7 | Only if the user turned "Broadcast HR" on and step 6 is not `"1"`: write `'1'` (65-byte form). | `aa 01 48 00 00 01 f3 b1 23 04 77 01` + key[32] (as in step 6) + `31` + 31 × `00` + `2b af c4 b3` (full hex in 5.1) | cmd 119, origin 4. Do not trust the result byte. |
| 8 | 200 ms later, read back. | `aa 01 28 00 00 01 ed b1 23 05 79 01 77 68 6f 6f 70 5f 6c 69 76 65 5f 68 72 5f 69 6e 5f 61 64 76 5f 69 6e 64 5f 70 6b 74 00 00 00 00 c8 1a 32 92` | value `"1"`. If not, retry step 7 once with the NOOP 34-byte frame (5.1), then read back again. **[UNCERTAIN: 65 vs 34 bytes; flag stored ≠ band advertises, 5.1]** |
| 9 | Start live HR for this session. | `aa 01 08 00 00 01 e6 71 23 06 03 01 2b c0 64 cb` | cmd 3 result 1; event 33 `BLE_REALTIME_HR_ON` on `0004`; type-40 frames and/or `2A37` notifications about once a second. If neither arrives within 60 s, send it once more (OS-edge behaviour). |
| 10 | Clock, only if Hello time is off by more than 2 s: `SET_CLOCK (10)` with the current time, then `GET_CLOCK (11)`. **[UNCERTAIN: 10 vs 146]** | e.g. `aa 01 10 00 00 01 e0 d1 23 07 0a c0 cc e9 6a 00 00 00 00 00 e5 d4 fa 80` then `aa 01 08 00 00 01 e6 71 23 08 0b 00 bf 57 24 7e` | GET reply body bytes 0-3 within 2 s of now. Otherwise try 146/147 (5.3). |
| 11 | About 1.5 s later, and then every 10-15 min while connected: history round (10.4). | — | — |
| 12 | Battery: read `2A19` (after the bond only), at most once a minute; optionally `GET_BATTERY_LEVEL`. Charging from events 7/8 and the `BATTERY_LEVEL` event byte 30. | `aa 01 08 00 00 01 e6 71 23 0d 1a 00 44 b6 36 2b` | u32 % at body offset 0. |
| 13 | On disconnect: clear the reassemblers, cancel any pending ACK, forget all END tokens. On reconnect, redo steps 3-11 (the realtime toggle does not survive). | — | — |

### 10.4 History round

1. (Optional) `GET_DATA_RANGE`: `aa 01 08 00 00 01 e6 71 23 09 22 00 63 a2 a0 3b`. Ignore result 2, wait for result 1
   (65-byte body) up to 2 s, then continue anyway (NOOP Android's fail-open). Log the backlog in pages.
2. `SEND_HISTORICAL_DATA`: `aa 01 08 00 00 01 e6 71 23 0a 16 00 cd ef cc 82`, with response.
3. Arm a 60 s idle watchdog, re-armed only by types 47, 48, 49, 50, 56.
4. `HISTORY_START` (type 49, meta 1): open a chunk.
5. Type 47: keep the raw frame (store raw first; decode R18 for HR/R-R/temperature later).
6. `HISTORY_END` (type 49, meta 2), CRC-valid only: copy `frame[21..<29]`; in **one** database transaction store the
   chunk's raw frames, the decoded rows and the token; after the commit succeeds, send the ACK
   `[23][seq][17][01] + token` with response, e.g. for V3's token at seq 11:
   `aa 01 10 00 00 01 e0 d1 23 0b 17 01 41 b6 01 00 10 00 00 00 22 fa 85 d8`. Keep the chunk open: more records and
   ENDs follow. ACK an END even if it closed zero records. Optionally compare the record count with u32 at
   `frame[17]` and do not ACK on mismatch **[UNCERTAIN meaning, OS-proto only]**.
7. If the commit fails, or the watchdog fires: do **not** ACK; send `ABORT`
   `aa 01 08 00 00 01 e6 71 23 0c 14 00 fd f1 77 b4` and retry on the next round. Unacknowledged data stays on the band
   and is replayed (5.6).
8. `HISTORY_COMPLETE` (type 49, meta 3): close the round. Do not ACK it.
9. De-duplicate rows by (record index u32 at frame 11, unix at 15) because replays are normal.

### 10.5 Things to verify on the band first (in this order)

1. Step 3 succeeds and iOS shows the pairing alert (proves the bond path).
2. Step 9 alone makes `2A37` stream. This answers whether the broadcast flag is needed at all for Pulse.
3. Step 6's read value, before any write.
4. Only then step 7/8, and a scan from another device (nRF Connect) while Pulse is disconnected, to see whether the
   band advertises `0x180D`.
5. One history round with ACKs disabled in code, to check parsing; then with ACKs.

---

## Appendix A. Frame generator used for every constructed frame in this document

Our own Python (stdlib only). It reproduces V1 and V4 byte for byte, and re-verifies V2, V3, V5-V7.

```python
import zlib, struct

def crc16_modbus(data):
    crc = 0xFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc

def build(cmd, args=b"", seq=0, hdr=(0x00, 0x01)):
    body = bytearray([35, seq & 0xFF, cmd & 0xFF]) + bytes(args)
    while len(body) % 4:
        body.append(0)
    h = bytearray([0xAA, 0x01]) + struct.pack("<H", len(body) + 4) + bytes(hdr)
    h += struct.pack("<H", crc16_modbus(h))
    return bytes(h + body + struct.pack("<I", zlib.crc32(bytes(body)) & 0xFFFFFFFF))

def key32(s):                       # NUL-padded 32-byte ASCII field (max 31 chars)
    b = s.encode("ascii"); assert len(b) <= 31
    return b + bytes(32 - len(b))

assert build(145, b"\x01", 1).hex() == "aa0108000001e67123019101363e5c8d"                    # V1
assert build(23, b"\x01" + bytes.fromhex("41b6010010000000"), 0).hex() == \
       "aa0110000001e0d12300170141b6010010000000667da4fb"                                    # V4
assert build(34, b"", 1) == build(34, b"\x00", 1)                                            # padding makes [] == [00]
```

Swift unit tests for Pulse should assert, at minimum: V1 and V4 build byte-exact; V2, V3, V5, V6, V7 validate;
flipping any byte of V3 makes validation fail; the reassembler recovers V7 when fed in 20-byte chunks with a
junk byte in front; and the allowlist refuses every id in 6.1.

## Appendix B. Disagreements between sources

| # | Topic | Side A | Side B | What this spec does |
|---:|---|---|---|---|
| 1 | Order of subscribe vs hello | NOOP iOS code: hello first, subscribe after (subscribing first "wedges the bond") (NOOP:Strand/BLE/BLEManager.swift:6733-6793); goose author: subscribing first gives "an encrypted-but-mute channel" (b-nnett/goose#60) | NOOP docs (NOOP:docs/PROTOCOL_WHOOP5.md:87-91) and OS-edge (OS-edge:lib/ble/ble_engine.dart:3557-3659): subscribe, then hello | Hello first on iOS, then a second GET_HELLO |
| 2 | 2A37 without a bond | NOOP iOS: "works unbonded" (BLEManager.swift:547; HelloSuppression.swift:6-9) | NOOP Android: "won't stream HR (even over the standard 0x2A37 profile) on an UNauthenticated link" (WhoopBleClient.kt:10240-10243) | Bond, then TOGGLE_REALTIME_HR |
| 3 | Clock command ids | NOOP code and OS-edge send 10/11 (BLEManager.swift:6992-6993; OS-edge:lib/ble/ble_engine.dart:8156-8186); OS-proto: "146 ... not an established WHOOP opcode" (OS-proto:lib/src/commands.dart:146-151) | NOOP docs: 146/147 are the current pair, 10/11 "DEPRECATED" (NOOP:docs/PROTOCOL_TRANSPORT.md:202-217); NOOP comment "MAVERICK answers SET_CLOCK at 146, not 10" (NOOP:Strand/BLE/Commands.swift:134-135); OS-proto constants "Replaces SET_CLOCK (0x0A) on gen5" (OS-proto:lib/src/constants.dart:193-196) | 10/11 first, verify, 146/147 as fallback |
| 4 | SET_DEVICE_CONFIG_VALUE body | NOOP code: 34 bytes, hardware-validated (Whoop5Config.swift:87-97) | NOOP docs, OS-proto, Leonard: 65 bytes (NOOP:docs/PROTOCOL_CONFIGURATION.md:129-134; OS-proto:lib/src/commands.dart:699-711; Leonard:protocol/whoop5_protocol.json:87) | 65 first, 34 as fallback |
| 5 | "Off" value for config | NOOP: `'0'` (hardware: Garmin stops seeing it) (Whoop5Config.swift:118-127) | OS-proto and Leonard: `'2'` (OS-proto:lib/src/commands.dart:713-726; Leonard:protocol/whoop5_protocol.json:89) | Restore the value read before writing |
| 6 | Key-enumeration count width | NOOP docs: one byte (NOOP:docs/PROTOCOL_CONFIGURATION.md:125,332-334) | Leonard: `count u16` (Leonard:protocol/whoop5_protocol.json:88) | Not used by Pulse |
| 7 | Number of device-config keys | 7 enumerated on real bands (NOOP:Packages/WhoopProtocol/Sources/WhoopProtocol/DeviceConfigWriteGate.swift:8-16; Leonard:re/results/official_sync_ios.txt:25-32) | 8 eligible in NOOP docs, adding `dorset_detection_period_min` (NOOP:docs/PROTOCOL_CONFIGURATION.md:157-168) | Not used by Pulse |
| 8 | "Bonded" event id | Leonard: 23 `BLE_BONDED`, 31 `EXIT_VIRGIN_MODE` (Leonard:protocol/whoop5_protocol.json:112-114); NOOP: 23 (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:354) | OS-proto: 31, "NOT 23" (OS-proto:lib/src/constants.dart:363-365) | Do not depend on it |
| 9 | Hello byte 5 / 101 / 103 | OS-proto: charging bit / `hrBroadcast` / signed error byte (OS-proto:lib/src/control.dart:358,374-376) | NOOP: opaque state / profile value 0-2 / u32 prep-status bits (NOOP:docs/PROTOCOL_TRANSPORT.md:275,287,289) | Log only |
| 10 | R-R unit | NOOP docs: 1/1024 s for type 40 (NOOP:docs/PROTOCOL_SENSORS.md:218-222) | Leonard: milliseconds in R18 and 2A37, likely type 40; NOOP code changed to ms (#2046/#2195) (Leonard:FINDINGS.md:173-188) | Treat as ms; keep auto-detect |
| 11 | HISTORY_END u32 at frame 17 | NOOP: unresolved | OS-proto: expected packet count (OS-proto:lib/src/control.dart:1191-1240) | Log; optional gate |
| 12 | Live HR transport | NOOP iOS: 2A37 is authoritative (BLEManager.swift:7647-7652) | NOOP Android: type-40 on FD4B, "NOT the standard 0x2A37 profile" (WhoopBleClient.kt:666-668) | Accept both, prefer 2A37 |
| 13 | FORCE_TRIM `FEFEFEFE` pair | OS-proto: "erases everything" (OS-proto:lib/src/constants.dart:63-71) | NOOP: selects a special mode using the current write boundary; not proven to erase (NOOP:docs/PROTOCOL_IMPLEMENTATION.md:660-667) | Blocked either way |
| 14 | Destructive lists | Leonard includes 29, 83, 100, 155-159 but has no entry for 15 (Leonard:protocol/whoop5_protocol.json:56-80) | OS-proto blocks 15 but does not know 155-159 (OS-proto:lib/src/constants.dart:270-316) | Union of all (section 6) |
| 15 | Empty body vs `00` for 22/34 | NOOP: 22 "MUST be [0x00]" (BLEManager.swift:2599-2603) | OS-proto: empty on gen5 (OS-proto:lib/src/commands.dart:110-117,167-172) | Identical bytes in format 1 (Appendix A) |
| 16 | Characteristic roles | Leonard and OS-proto: 0003 responses, 0004 events, 0005 data, 0007 memfault (Leonard:FINDINGS.md:54-55; OS-proto:lib/src/band.dart:28-38) | NOOP code: no roles, one array (NOOP:Strand/BLE/BLEManager.swift:540-545) | Route by packet type |
| 17 | Minimum frame length | NOOP code: 13 (NOOP:docs/BLE_REVERSE_ENGINEERING.md:173-179) | NOOP docs: > 15; Leonard: 16 (NOOP:docs/PROTOCOL_TRANSPORT.md:154; Leonard:python/whoop5/framing.py:11) | 16 |
| 18 | macOS bonding | "macOS CoreBluetooth cannot complete the authenticated SMP bond" (Whoop5Config.swift:19-21) | "WHOOP 5.0/MG on Mac: the secure pairing now completes" (NOOP:Strand/System/AppChangelog.swift:2403) | Irrelevant for iOS |


