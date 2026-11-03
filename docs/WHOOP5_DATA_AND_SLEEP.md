# WHOOP 5.0 / MG: stored data, record layouts, and sleep and recovery algorithms

Written 2026-11-03 for Pulse (a personal, non-commercial iOS app). It is based on read-only shallow clones of six community projects. No repository code was built or run. The hex vectors below were checked with a throw-away stdlib Python CRC and field decoder kept outside the repos.

This document covers record payloads and algorithms only. Framing on the wire, commands and bonding are documented separately.

## 0. Conventions

### Source abbreviations

All paths are under `/Users/dawidurbas/Main/whoop/vendor-ref/`. Line numbers refer to the clones as of 2026-11-03.

| Tag | Repository | Licence |
|---|---|---|
| **LS** | `LeonardSEO_wearable5.0/` | MIT |
| **NP** | `ryanbr_noop/` | PolyForm Noncommercial 1.0.0 |
| **OSP** | `OpenStrap_protocol/` | AGPL-3.0 (MIT up to an older commit) |
| **OSA** | `OpenStrap_analytics/` | AGPL-3.0 (MIT up to an older commit) |
| **OSE** | `OpenStrap_edge/` | AGPL-3.0 (MIT up to an older commit) |
| **GM** | `satayutata_geniemax-core/` | MIT |

`NP-SA/` is shorthand for `ryanbr_noop/Packages/StrandAnalytics/Sources/StrandAnalytics/`.

### Offset bases

The sources count offsets from three different starting points, so always check which one a source uses.

| Base | Starts at | Used by |
|---|---|---|
| **frame** | Byte 0 = `0xAA` of the reassembled format-1 frame | LS (`LS/Packages/Whoop5Protocol/Sources/Whoop5Protocol/Decode.swift:177-219`), NP (`NP/docs/PROTOCOL_SENSORS.md:185-208`) |
| **inner** | inner = frame − 8, after the 8-byte envelope | OSP (`OSP/lib/src/gen5_records.dart:25-31`), GM ("payload", `GM/Sources/GenieMax/WhoopDecode.swift:5-18`) |
| **body** | body = frame − 21, after the 13-byte record header | OSA and OSE in places, e.g. "R18 body 60" = frame 81 (`OSA/lib/src/onehz/sleep/band_offset.dart:3-5`) |

**This document uses frame offsets everywhere.** All integers and floats are little-endian (`LS/protocol/whoop5_protocol.json:30-47`; `OSP/lib/src/gen5_records.dart:60-69`).

### Confidence labels

- **verified**: two or more independent projects agree, and real CRC-valid frames support it.
- **likely**: one project has shown it on real data, or the projects agree but the evidence is thin.
- **unverified**: the semantics are disputed or unknown.

---

## 1. History record types on 5.0/MG

### 1.1 Common envelope and record header

The envelope comes from `LS/FINDINGS.md:60-79` and `LS/protocol/whoop5_protocol.json:30-47, 197-207`. The record header is described in `OSP/lib/src/gen5_records.dart:60-69, 70-121`.

| Frame offset | Type | Field | Notes | Confidence |
|---:|---|---|---|---|
| 0 | u8 | `0xAA` start of frame | | verified |
| 1 | u8 | format = 1 | | verified |
| 2 | u16 | declared length = frame length − 8 | R18: `0x0074` = 116 | verified |
| 4 / 5 | u8 / u8 | destination / source | Strap replies use `01 00` | verified |
| 6 | u16 | CRC16-Modbus (poly 0xA001, init 0xFFFF) over [0, 6) | | verified |
| 8 | u8 | packet type | 47 (`0x2F`) = HISTORICAL_DATA; 43 (`0x2B`) = REALTIME_RAW_DATA, which carries the same record layouts live | verified |
| 9 | u8 | record layout ("hist_version") | 18, 20, 21, 22, 26, 16, 17 | verified |
| 10 | u8 | flags / "marker" | Bit 7 set means the optical front end runs at 25 Hz; clear means 50 Hz (OSP:`gen5_records.dart:73-82, 101`). LS calls this byte "marker" and does not interpret it. | likely |
| 11 | u32 | record index | Monotonic lifetime counter, not a time (`OSP/test/gen5_historical_test.dart:234-268`) | verified |
| 15 | u32 | Unix seconds | Strap RTC, UTC | verified |
| 19 | u16 | sub-second, Q15 (`/32768` s) | `OSP/lib/src/gen5_records.dart:86-89, 104-108`; `OSE/lib/data/models.dart:113-128` | likely |
| end − 4 | u32 | CRC32 (zlib) over [8, end − 4) | | verified |

#### Which layouts are stored by default

- **R18** is the per-second record that is always present (`OSP/lib/src/gen5_records.dart:1-19, 153-154`; `NP/Packages/WhoopProtocol/Sources/WhoopProtocol/Interpreter.swift:444`).
- **R26** compact PPG bursts are also stored (`LS/FINDINGS.md:221-228`).
- **R20** (raw optical) and **R21** (raw IMU) are opt-in. OSP marks them "R22 opt-in only" (`OSP/lib/src/gen5_records.dart:620, 856`), and they have persistence toggle commands: TOGGLE_PERSISTENT_R20 = 153 and TOGGLE_PERSISTENT_R21 = 154 (`LS/protocol/whoop5_protocol.json:77`).

**Do not assume R21 exists in history.** The sleep algorithm below uses R18 only.

### 1.2 R18: the 1 Hz biometric summary (124-byte frame)

Primary sources:

- LS decoder `Decode.swift:32-59, 206-219`, schema `LS/protocol/whoop5_protocol.json:294-336`.
- OSP decoder `OSP/lib/src/gen5_records.dart:184-617`.
- NP spec `NP/docs/PROTOCOL_SENSORS.md:227-315` and decoder `NP/Packages/WhoopProtocol/Sources/WhoopProtocol/Interpreter.swift:433-704`.

R18 is exactly 124 bytes: an 8-byte envelope, 112 inner bytes, and the CRC32 at frame offset 120.

- LS rejects any other length (`Decode.swift:206-211`).
- OSP accepts an inner length of at least 109 but expects 112 (`gen5_records.dart:501-518`).
- NP places the CRC32 over [8, 120) (`NP/docs/PROTOCOL_SENSORS.md:260`).

| Frame | Type | Field | Scaling / units | Sources and disagreements | Confidence |
|---:|---|---|---|---|---|
| 15 | u32 | timestamp | Unix s; add `u16@19 / 32768` for sub-second | All three | verified |
| 21 | u8 | (unnamed) | 0 in every vector | Not decoded by anyone | unknown |
| 22 | u8 | **heart rate** | bpm; **0 = no reading** (off-wrist or warming up). OSP also maps values outside 25–230 to 0 (`gen5_records.dart:185-189, 543-544`). | LS, OSP, NP and GM agree (`GM/.../WhoopDecode.swift:42-45`) | verified |
| 23 | u8 | **R-R count** | 0–4. OSP: this is a detector-confidence count, not "beats this second"; it falls as HR rises, and most awake seconds declare 0 (`OSP/lib/src/control.dart:245-254`). | All | verified (count), likely (meaning) |
| 24 + 2i | u16 ×4 | **R-R intervals** | **milliseconds** (not 1/1024 s); zero words are skipped | LS proves it (`LS/FINDINGS.md:173-188`; `LS/re/results/rr_unit.txt:1-8`). NP code is the identity in `NP/Packages/WhoopProtocol/Sources/WhoopProtocol/Whoop5RR.swift:3-14`, but NP docs still say 1/1024 s (`NP/docs/PROTOCOL_SENSORS.md:240`) — the docs are stale. OSP reads i16 and keeps only 200–2500 ms (`gen5_records.dart:548-556`; `OSP/lib/src/records.dart:237-238`). | verified |
| 33 | u8 | "cardiac flags" | raw | Unresolved in OSP (`gen5_records.dart:197-199`) and NP (`PROTOCOL_SENSORS.md:241`) | unknown |
| 34 | u16 | (unnamed) | raw (`0x0A7B` in vector A) | Not decoded by anyone | unknown |
| 36 | u8 | HR/RR quality flags | Bit 7 is **not** "HR valid" according to OSP, who found it toggles about 50/50 independent of HR (`gen5_records.dart:201-233`; `OSE/lib/ble/ble_engine.dart:268-282`). NP treats bit 7 as an earlier validity convention, "not independently established" (`PROTOCOL_SENSORS.md:242`). | Disputed | unverified |
| 37 | u8 | alternate HR | bpm-like, usually close to byte 22 (227 vs 63 in vector D) | `OSP/lib/src/gen5_records.dart:235-247`; `NP/docs/PROTOCOL_SENSORS.md:243` | unverified; do not use |
| 38 | u16 | "rr_packed" | raw | OSP, NP | unknown |
| 40 | u8 | status byte | raw | OSP `gen5_records.dart:241-246` | unknown |
| 41 | f32 | **dynamic acceleration** | g. OSP: the maximum adjacent change in acceleration magnitude across the 100 raw 100 Hz samples; R26 carries the identical f32 (`gen5_records.dart:248-254`; `OSP/test/gen5_historical_test.dart:310`). NP: "dynamic, gravity-removed acceleration", accepting [0, 8] (`PROTOCOL_SENSORS.md:245`). LS: `dynamic_accel_g`. The statistic itself is unknown (`OSE/lib/data/models.dart:96-110`). | Units agreed, statistic disputed | likely |
| 45 / 49 / 53 | f32 ×3 | **gravity x / y / z** | g. Per-axis means of raw accel (OSP `gen5_records.dart:256-262`); \|g\| ≈ 1 on all 500 records NP checked (`Interpreter.swift:538-541`). OSA calls it a firmware-fused gravity vector, 1.033 ± 0.006 g even in vigorous minutes (`OSA/lib/src/onehz/motion/enmo.dart:96-102`). Accept as absent when non-finite, beyond ±16 g, or exactly (0, 0, 0) (`OSP/.../gen5_records.dart:558-581`; `OSE/lib/compute/derivation_engine.dart:836-848`). | All | verified |
| 57 | u16 | **step counter** | Cumulative, no midnight reset, wraps at 65536. Read the **full u16** (NP issue #132/#276, `NP/Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5HistoricalTests.swift:104-110`). Daily steps = sum of plausible positive deltas modulo 65536 (`OSE/lib/compute/derivation_engine.dart:817-826`). | The name "steps" is the clients' inference (`OSP/.../gen5_records.dart:264-274`) | likely |
| 59 | u8 | "cadence" | raw, no unit (frame 60 is always 0). LS reads it as a u16. | `OSP/.../gen5_records.dart:276-282`; `NP/docs/PROTOCOL_SENSORS.md:248` | unverified |
| 61 | u16 | hardware step counter | Valid only while byte 64 = `0x10` (software override on); otherwise 0 | `NP/docs/PROTOCOL_SENSORS.md:249-251`; LS `hw_step_counter`/`sw_override` (`whoop5_protocol.json:308-310`) | likely |
| 63 | u8 | **activity class** | NP and LS: 0 = still, 1 = walk, 2 = run, `0xFF` = invalid (`NP/docs/PROTOCOL_SENSORS.md:250`; `LS/protocol/whoop5_protocol.json:309`). **OSP: 0 = unknown/unclassified, NOT still** (`gen5_records.dart:284-306`). | **Sources disagree** | unverified |
| 69 | i16 | aux temperature 1 | °C = raw / 10. OSP: fuel-gauge **cell** temperature. | `OSP/.../gen5_records.dart:308-310`; `NP/docs/PROTOCOL_SENSORS.md:252` | likely |
| 71 | i16 | aux temperature 2 | °C = raw / 10. OSP: fuel-gauge **ambient** temperature, running 2–3 °C below skin (`OSE/lib/ble/ble_engine.dart:283-293`). | as above | likely |
| 73 | **i16** (OSP) / u16 (LS, NP) | **skin temperature** | **°C = raw / 100** (AS6221 sensor). Raw **−5000 is the unavailable sentinel** (OSP). LS and NP accept 5–45 °C. Worn ≈ 30.6 °C, off-wrist ≈ 22.5 °C. | `OSP/.../gen5_records.dart:316-331, 604`; `LS/.../Decode.swift:39-40`; `NP/docs/PROTOCOL_SENSORS.md:253`; `NP/.../Whoop5HistoricalTests.swift:355-368`. Agreed across NP, Johga and goose (`LS/FINDINGS.md:167`). | verified (scale), likely (calibration) |
| 75 / 77 / 79 | u16 ×3 | per-channel AGC/state words | Bits 12–15 = saturation-majority flags, giving `opticalSaturated` (OSP). NP: "no sleep-stage meaning". | `OSP/.../gen5_records.dart:333-351`; `NP/docs/PROTOCOL_SENSORS.md:254` | likely |
| 81 | u8 | **state byte** | Bits 4–5 = **band state: 0 WAKE, 1 STILL, 2 SLEEP, 3 UP**. Bits 0–1: NP says "on-wrist/validity"; OSP says it is a primary-flags snapshot and **not** wear. Bits 2–3: NP says "wake quality"; OSP says passive strap-fit state. Bits 6–7 are zero. | Order resolved on 400,000 records (`OSP/test/gen5_historical_test.dart:163-191`); `NP/docs/PROTOCOL_SENSORS.md:294-315`; `OSE/lib/ble/ble_engine.dart:268-282` | verified (band state), unverified (low bits) |
| 82 | u8 | **SpO₂ byte** | 0 outside measurement windows. Inside 30 s windows every 1200 s, during SLEEP only, it holds a **percentage when 70–100**; other values are status codes such as 16, 32, 128 and 160. | LS calls it experimental (`LS/FINDINGS.md:239-258`; `Decode.swift:43-46`). NP: candidate, instrumentation only (`Whoop5HistoricalTests.swift:276-295`). OSP refuses to publish a percentage (`gen5_records.dart:366-380`). | unverified (experimental) |
| 104 | u8 | marker, always `0x01` | | NP (per its table) | unknown |
| 106 / 107 | u8 ×2 | photodiode mean B / A | Quantised, no unit. 0/0 when off-wrist. LS and NP call these `optical_baseline_a/b`. | `OSP/.../gen5_records.dart:382-387` | unverified |
| 108 / 109 | i8 ×2 | pSNR B / A | dB; **−128 (`0x80`) = unavailable**. LS and NP call these `optical_amp_a/b` and treat both = 128 as a sentinel. | `OSP/.../gen5_records.dart:389-402`; `NP/docs/PROTOCOL_SENSORS.md:258` | likely |
| 113 | f32 | signal-quality log-variance | Roughly −5.3 to 0; lower = cleaner. LS and NP label it "unknown". | `OSP/.../gen5_records.dart:404-415`; `NP/docs/PROTOCOL_SENSORS.md:259` | unverified |
| 120 | u32 | CRC32 | | | verified |

#### Fields R18 does not carry

- **Respiratory rate.** There is no field for it (`LS/FINDINGS.md:170`). NP notes that `resp_rate_raw` exists only in the WHOOP 4 schema.
- **Battery.** It is not in R18 (§1.4).
- **Respiration at frame 43.** GM reads a "resp35" byte at payload 35, which is frame 43 (`GM/Sources/GenieMax/WhoopDecode.swift:42-45`). That byte sits inside the dynamic-acceleration f32, and GM itself marks it "candidate-only; do not promote" (`GM/Sources/GenieMax/MetricMethod.swift:55-57`). **Ignore it.**
- **R-R and motion.** GM's backfill also assumes R18 history has no R-R and no motion (`GM/Sources/GenieMax/Backfill.swift:3-6`). That contradicts every other source and the vectors below.

#### Wear and contact

There is no validated per-second wear bit. OSE leaves `onWrist` unset on purpose (`OSE/lib/ble/ble_engine.dart:268-282`). Use these signals instead:

- HR in 25–230 bpm.
- The WRIST_ON (9) and WRIST_OFF (10) events (`LS/protocol/whoop5_protocol.json:107-110`).
- The off-wrist signature:
  - HR = 0;
  - pSNR both −128;
  - photodiode means 0/0;
  - skin temperature ≈ ambient.

  Vector C below shows this signature. Vector E shows that pSNR −128/−128 also occurs **while HR is valid**, so pSNR alone does not mean off-wrist.

#### Sample rate and gaps

- R18 is 1 Hz (`NP/.../Interpreter.swift:444`).
- One captured night had 18,602 consecutive records and no gap longer than 60 s (`LS/re/results/overnight_r18.txt:1`).
- NP warns that on "v26-heavy stretches" the strap records R26 instead of R18, losing HR, motion and HRV for those seconds (`NP/Packages/WhoopProtocol/Sources/WhoopProtocol/PpgHr.swift:5-9`).
- LS instead saw a 40 s R26 burst roughly every 19 minutes **alongside** a continuous R18 stream (`LS/FINDINGS.md:221-228`).

Handle gaps either way.

#### R-R coverage

- 92% of expected beats were present overnight (`LS/FINDINGS.md:230-237`).
- OSA measured 78.5–92.9% (`OSA/lib/src/onehz/sleep/cardio_stager.dart:175-178`).
- Awake, R18 "rarely carries R-R" (`LS/FINDINGS.md:316-318`).
- The series has gaps, so successive-difference statistics must only pair beats that were truly adjacent (`OSP/lib/src/control.dart:250-254`).

### 1.3 How much history the band holds

- **LS (corpus):** `GET_DATA_RANGE` reports a ring of **131,072 pages of 4 KB**, and one page holds a median 13.6 s of history (`LS/FINDINGS.md:102-105`). My arithmetic: 131,072 × 13.6 s ≈ **20.6 days**. This depends on which records are enabled; R20 and R21 would shorten it a lot.
- **NP:** "The strap holds a ~14-day on-device biometric store" (`NP/docs/ARCHITECTURE.md:212-216`), with a fallback estimate of 15 records per page (`NP/docs/PROTOCOL_TRANSPORT.md:339-342, 417-421`).

The two sources disagree. **Plan for 14 days**, and sync at least daily. The official app pulls history about every 600 s (`LS/FINDINGS.md:208-219`), and NP repeats every 900 s while connected (`NP/docs/ARCHITECTURE.md:214-216`).

### 1.4 Other record types and events (brief)

| Layout | Frame length | Content | Rate | Sources |
|---|---:|---|---|---|
| R26 | 88 | One absolute PPG sample (u32 @23) plus 24 i16 deltas, making a 25-sample window. Burst counter u16 @21; `motion_summary` f32 @75 (byte-equal to R18 @41); status u16 @79; `on_wrist_raw` @81; `acceptance_raw` @82. | 25 Hz inside ~40 s bursts about every 19 min overnight | `LS/.../Decode.swift:235-239`; `LS/FINDINGS.md:221-228`; `OSP/lib/src/gen5_records.dart:993-1336` |
| R20 | 2140 | Five optical blocks of 422 bytes, starting at frame 26. Each block has an LED/TIA descriptor and two slots of 50 samples. LS reads i32; OSP reads sign-extended 20-bit values. | 25 or 50 Hz per flag bit 7; opt-in | `LS/.../Decode.swift:220-228`; `OSP/lib/src/gen5_records.dart:722-855` |
| R21 | 1244 | IMU. Accel count u16 @24; x/y/z i16 ×100 @28/228/428. Gyro count u16 @630; x/y/z @640/840/1040. Scale 1/4096 g and 2000/32768 °/s. | 100 Hz (OSP "confirmed"; LS "candidate") | `LS/.../Decode.swift:229-234`; `LS/protocol/whoop5_protocol.json:359-370`; `OSP/lib/src/gen5_records.dart:856-991`; `LS/README.md:157` |
| R22 | 188 | Research/diagnostic channels with six tagged sub-layouts | opt-in | `OSP/lib/src/gen5_records.dart:1338-1823`; `LS/.../Decode.swift:260-270` |
| R16 / R17 | 1584 / 240 | MG ECG. R16 = 500 × 18-bit samples; R17 = 100 × i16. Scale and rate are unknown. | on demand | `LS/FINDINGS.md:190-194`; `LS/.../Decode.swift:240-259` |

#### Events (packet 48)

- The payload starts at frame 20 and its length is a u16 at frame 18.
- **BATTERY_LEVEL (event 3):**
  - state of charge = u16 @ payload 1, in tenths of a percent;
  - cell voltage = u16 @ payload 5, in mV;
  - confirmed on 10 real events, from 49.9% at 3833 mV to 99.9% at 4382 mV (`LS/FINDINGS.md:195-198`; `LS/.../Decode.swift:101-105`).
- **GET_BATTERY_LEVEL** (command 26) also returns a u32 percentage (`LS/protocol/whoop5_protocol.json:178-181`).

### 1.5 Real R18 test vectors

All four of these are real captures that pass both CRCs under my check. They originate in NP, and LS and OSP re-use vector A.

Expected values are those **asserted by the repos**. Where a value comes only from my own decode, it is marked *(own)*.

**Vector A: worn, daytime, two R-R.** Asserted in `NP/Packages/WhoopProtocol/Tests/WhoopProtocolTests/Resources/decoder_oracle.json:155-202`, `OSP/test/gen5_historical_test.dart:54-161` and `LS/fixtures/golden.json:266-284`.
```
aa01740001003fb12f1280733d8401b69f266a66460066025a0265020000000000007b0a8d656463ff0012163cf6a439bf2924fd3ed763fe3e3200aa000000000000000000f7000901f10b0007010c020c00000000000000000000000000000000000000000000000100656f1e1e0000009d61a7c00000003e862817
```
- **Header:** layout 18, flags `0x80`, record index 25443699, unix 1780916150 (2026-06-08T10:55:50Z), subsec 18022 *(own)*.
- **Heart:** HR 102, rr_count 2, R-R [602, 613] ms; @33 = 0, @36 = `0x8D`, alt HR 101, rr_packed 25444, @40 = 255.
- **Motion:** dynamic acceleration 0.00916 g; gravity (−0.7252, 0.4944, 0.4969) g, \|g\| ≈ 1.0 (1.0086 *(own)*); **z-angle 29.51°** *(own, formula in §4.2)*.
- **Steps and activity:** steps 50, cadence 170, activity class 0.
- **Temperatures:** aux1 24.7 °C, aux2 26.5 °C, **skin 30.57 °C** (raw 3057).
- **Status words:** 0x0700, 0x0C01, 0x0C02.
- **State byte:** @81 = 0, so band state WAKE; @82 = 0.
- **Optical:** photodiode means 101/111; pSNR 30/30; f32 @113 = −5.2307.

**Vector B: worn, one R-R, two seconds after A.** Asserted in `NP/.../decoder_oracle.json:204-222` and `NP/.../Whoop5HistoricalTests.swift:389-399`.
```
aa01740001003fb12f1280753d8401b89f266a664600650153020000000000000000f8018d656365ff80702f3c7b7039bf71f5fd3e142a003f3200aa000000000000000000f7000901f30b0007010c020c0000000000000000000000000000000000000000000000010066701f1e0000005e77a8c00000001194fc6a
```
- unix 1780916152, HR 101, rr_count 1, R-R [595], dynamic acceleration 0.010708 g.
- *(own)*: record index 25443701; gravity (−0.7244, 0.4960, 0.5006), z-angle 29.69°; skin 30.59 °C; state 0.

**Vector C: off-wrist.** Asserted in `NP/.../decoder_oracle.json:224-241` and `NP/.../Whoop5HistoricalTests.swift:401-414, 355-368`.
```
aa01740001003fb12f12803a3d84018889266a3d0a00000000000000000000000000000000000000000064c33b52b47d3fe1ba1dbda470ecbd000064000000000000000000e500e200c708000c010c020c0000000000000000000000000000000000000000000000010000008080000000000000000000009ffafe6c
```
- unix 1780910472, **HR 0** (emit no HR row), skin raw 2247 (22.47 °C, ambient), dynamic acceleration 0.005963 g, photodiode means 0/0, pSNR −128/−128 (raw 128/128), quality flags 0, alt HR 0.
- *(own)*: rr_count 0; gravity (0.9910, −0.0385, −0.1155), z-angle −6.64°; aux 22.9/22.6 °C; steps 0; f32 @113 = 0.0.

**Vector D: second device, one R-R.** Asserted in `NP/.../decoder_oracle.json:283-299` and `NP/.../Whoop5HistoricalTests.swift:476-490`.
```
aa01740001003fb12f128034d67c000ece296a0a77003f01fc0300000000000000203a0302e30000ff00f8093c1f8534bcc3a5473f4819243f85a6000000000000000000001b012601e80b5003010c020c00000000000000000000000000000000000000000000050100ced7241c0000006ead8cc00000008775b70c
```
- unix 1781124622, HR 63, photodiode means 206/215, pSNR 36/28, @36 = `0x02` (bit 7 clear), alt HR 227, dynamic acceleration 0.008421 g.
- *(own)*: rr_count 1, R-R [1020]; skin 30.48 °C; steps 42629; gravity (−0.0110, 0.7799, 0.6410), z-angle 39.42°.

**Extra real vectors**, useful for edge cases:

- `whoop5_v18_real_device2_hr57` (`NP/.../decoder_oracle.json:261-281`): HR 57 with pSNR −128/−128 and @81 = `0x01`.
- `whoop5_v18_real_ack_capture` (`:243-259`): HR 66, skin 32.38 °C.

**No real vector in any repo has band state SLEEP.** Test the SpO₂ and band-state paths with LS's synthetic frames, which are CRC-valid; vectors and expectations are in `LS/fixtures/golden.json:1-80`.

- `synthetic_r18`: HR 58, R-R [1024, 980], steps 1234, aux1 33.1, skin 34.12 °C, band state SLEEP, SpO₂ nil.
  ```
  aa01740001003fb12f128007000000803bb16a0000003a020004d403000000000000000000000000000ad7a33c00000000000000000000803fd204000000000000000000004b014901540d0000000000002000000000000000000000000000000000000000000000000000000000000000000000000000007c2b9425
  ```
- `synthetic_r18_b82_value`: the same frame with @82 = 97, so SpO₂ = 97.
  ```
  aa01740001003fb12f128007000000803bb16a0000003a020004d403000000000000000000000000000ad7a33c00000000000000000000803fd204000000000000000000004b014901540d00000000000020610000000000000000000000000000000000000000000000000000000000000000000000000072f150a3
  ```
- `synthetic_r18_b82_code`: @82 = 160, a status code, so SpO₂ = nil.
  ```
  aa01740001003fb12f128007000000803bb16a0000003a020004d403000000000000000000000000000ad7a33c00000000000000000000803fd204000000000000000000004b014901540d00000000000020a00000000000000000000000000000000000000000000000000000000000000000000000000048434038
  ```
- `synthetic_r18_cold`: skin raw 0, so skin = nil (`golden.json:22-40`).

**Do not use** GM's `decode_golden.json` k18 frame. It fails CRC32 (fixtures are "time-shifted, de-identified", `GM/README.md:165-166`).

---

## 2. Realtime streams (brief)

| Packet | Content | Rate | Sources |
|---|---|---|---|
| **40** REALTIME_DATA (32-byte frame) | unix u32 @10, aux time u16 @14, **HR u8 @16**, R-R count u8 @17, **R-R u16 ms @18 + 2i** (up to 4), "wearing" u8 @26 (= 1 when worn, OSP) | 1 Hz | `LS/.../Decode.swift:162-164`; `LS/protocol/whoop5_protocol.json:208-219`; `OSP/lib/src/control.dart:223-282`; `NP/docs/PROTOCOL_SENSORS.md:210-225`. R-R in ms on "moderate" evidence (`LS/FINDINGS.md:186-188`). |
| Standard 0x2A37 Heart Rate Measurement | HR plus R-R. The R-R values are **in ms**, not the BLE-spec 1/1024 s, and identical beat for beat to R18. | ≈ 1 Hz | `LS/FINDINGS.md:179-186`; `NP/.../Whoop5RR.swift:3-9` |
| **43** REALTIME_RAW_DATA carrying the **R21** layout | Live 100 Hz IMU, enabled with TOGGLE_IMU_MODE (106). GM sees about 1.5 frames/s of ~100 samples. | 100 Hz | `NP/docs/PROTOCOL_SENSORS.md:430-450`; `OSP/lib/src/live.dart:177-216`; `GM/Sources/GenieMax/WhoopDecode.swift:46-55, 66-69` |
| 43 carrying **R20** | Live raw optical, arriving paired with R21 about once a second | 25/50 Hz | `NP/docs/BLE_REVERSE_ENGINEERING.md:389-412` |
| **51 / 52** IMU streams | A count/span layout: accel count u16 @24, gyro count u16 @26, planar arrays from @28. **Never observed from a strap.** | unknown | `NP/docs/PROTOCOL_SENSORS.md:603-627`; `LS/README.md:158`; `LS/.../Decode.swift:276-285` |

### Real packet-40 vector

From `NP/Packages/WhoopProtocol/Tests/WhoopProtocolTests/Whoop5RealtimeTests.swift:21-36` (also `FastPathParityTests.swift:26`); it passes both CRCs:
```
aa011800010022e128029ea0266aae4762025b024b020000000001005ed515dc
```
It decodes to unix 1780916382, HR 98, R-R [603, 587], wearing 1.

---

## 3. How each project computes sleep and recovery

### 3.1 LeonardSEO (MIT): experimental helpers only

All in `LS/Packages/Whoop5Protocol/Sources/Whoop5Protocol/Experimental.swift`.

- **Sleep periods** (`:78-115`):
  - A second is asleep when band state = SLEEP.
  - The flag goes through a centred **300 s majority vote**.
  - Asleep seconds less than **600 s** apart form one period, and periods shorter than **1200 s** are dropped.
  - There is no staging. LS says sleep stages, recovery and strain are computed cloud-side by WHOOP (`LS/FINDINGS.md:39, 81-89`).
- **RMSSD** (`:33-40`):
  - Keep R-R in 300–2000 ms.
  - Drop successive steps of 200 ms or more.
  - Return nil below 10 differences.
- **Respiratory rate** (`:124-186`):
  - Per 60 s of cumulative beat time, resample the tachogram at 4 Hz.
  - Linearly detrend, apply a Hann window, then run a direct DFT from **0.1** to min(0.5 Hz, half the beat rate) in 0.005 Hz steps.
  - Weight power by f².
  - The rate is the peak frequency × 60.
  - Return nil when there are fewer than windowS / 3 beats.
- **Skin temperature** (`:195-220`):
  - Per sleep period: mean, min, max and population SD.
  - Deviation = mean − the given baseline, or else the mean of previous nights.
- **SpO₂ windows** (`:13-31`): runs of non-zero byte 82 with gaps of 2 s or less; the window value is the median of its 70–100 values, requiring at least 5 of them.

**Results and claims.** All of these come from one night and one wearer, with no reference (`LS/FINDINGS.md:287`).

- Whole-night RMSSD 73.5 ms; 5-minute values 47–102 (`LS/FINDINGS.md:230-237`).
- Respiratory rate median 14.1 breaths/min (IQR 12.6–15.3). Synthetic sinus arrhythmia (RSA) at 9, 14 and 18 breaths/min is recovered as 9.0, 14.1 and 18.0 (`LS/re/results/experimental_metrics.txt:12-20`).
- Skin temperature: night mean 33.82 °C (31.41–34.99); 34.05 °C after the first quarter of the night, once the sensor has "settled" (`:22-25`).
- **Motion by band state:** SLEEP mean dynamic acceleration 0.0126 g (n = 18,506); UP 0.218 g; WAKE 0.997 g (n = 8). Five-minute sleep bins run 0.0063–0.0375 g, and the wake-up bin is 0.139 g (`LS/re/results/overnight_r18.txt:3-70`).

### 3.2 NOOP (PolyForm NC)

`SS` is `NP-SA/SleepStager.swift`, `V2` is `NP-SA/SleepStagerV2.swift` and `AE` is `NP-SA/AnalyticsEngine.swift`.

#### Session detection

- **Motion signal:** the L2 distance between consecutive per-second gravity vectors. A sample is "still" when this is ≤ **0.01 g** (`SS:88-104, 346-361`).
- **Window rule:** the centre of a centred **15-minute** window is "sleep" when at least **70%** of its samples are still (`SS:365-380, 437-460`).
- **Runs:** a run breaks at a gap of more than 20 min; runs shorter than 15 min are merged into their neighbours; a session must exceed 60 min and span at most 16 h (`SS:98-102, 145, 1500-1512`).
- **HR confirmation:** the run's median HR must be ≤ 1.05 × the window median. This loosens to × 1.30 when the run is "deeply quiescent" (`SS:931-1015`).
- **Off-wrist:** a run is rejected when at least 50% of it is covered by HR gaps of 20 min or more (`SS:208, 217`).
- **HR-only fallback:** with 60 s epochs, an epoch is sleep when its HR is ≤ 1.05 × the 10th percentile (`SS:512-727`).
- **Cole-Kripke cross-check:**
  - Weights [106, 54, 58, 76, 230, 74, 67] × 0.001 on min(Σ\|Δg\| / 100, 300) per 30 s epoch (`SS:293-297, 1819-1895`).
  - The fork's inference: on g-scale counts this is almost always "sleep".

#### Staging: V2, the default

V2 is enabled by default (`NP/Strand/BLE/PuffinExperiment.swift:221-225`). It uses 30 s epochs.

**Features** (`V2:258-395`):
- `hrVar`: SD of per-second HR over a centred 5-min window.
- `hrFlat11`: the same over 11 min.
- Gravity "jerk".
- `moveFrac`: the fraction of jerks above 38 × the night's median.
- `respReg`: peak-to-total power of the R-R tachogram in 0.15–0.40 Hz.

**Emission scores**, using within-night z-scores (`V2:613-643`):
- deep = −1.1·z(hrVar) − 0.5·z(move) − 5·max(0, pct(hrFlat11) − 0.25) + ln 0.15
- rem = 0.6·z(hrVar) − 0.6·z(move) + 0.4·z(hr) + ln 0.22
- light = ln 0.50
- awake = z(move) + 0.8·z(hrVar) + 0.4·z(hr) + ln 0.10

On top of these:
- A cycle prior and a 60-minute REM-latency guard (`V2:478-527`).
- Viterbi smoothing with self-transition probabilities 0.86 (deep), 0.88 (REM), 0.85 (light) and 0.90 (awake) (`V2:548-575`).

**Claims:**
- κ 0.35 on a 44-subject leave-one-subject-out benchmark using Apple Watch datasets (`V2:15-18`).
- 4-class κ 0.356–0.371 on PhysioNet sleep-accel (`NP/Tools/SleepPSG/README.md:109-113, 170-200`).
- **Wake sensitivity ≈ 30%** (`V2:219-225`).

#### Nightly HRV

- The mean of 5-minute RMSSD windows across the whole session. Each window needs at least 20 clean NN intervals, using a 300–2000 ms range plus Malik 20% local-median rejection (`SS:2962-3066`; `NP-SA/HRVAnalyzer.swift:29-40, 168-198`).
- An opt-in "deep-only" mode exists. WholeNight, deepOnly and lastSWS are all logged (`AE:765-776, 841-872`).

#### Resting HR and respiration

- **Resting HR:** the minimum mean over non-overlapping 5-minute bins (`SS:2918-2950`).
- **Respiratory rate** (`SS:2039-2161`):
  - Resample R-R at 4 Hz and detrend with an 8 s moving mean.
  - Find peaks at least 2.5 s apart.
  - Rate = 60 / median peak interval, per 300 s window.
  - Night value = the median, clamped to 8–25.

#### Skin temperature

- **Night value:** the mean of seconds that are in-session, worn (HR 30–220) and 28–42 °C, requiring at least 300 samples (`AE:1331-1337, 1627-1718`).
- **Deviation:** the night value minus an EWMA baseline (`AE:910-913`).

#### Recovery ("Charge")

From `NP-SA/RecoveryScorer.swift:53-96, 277-392`.

- **Inputs:**
  - z = (x − μ) / (1.253·spread), with RHR and respiratory rate inverted.
  - HRV is z-scored in ms, not ln.
- **Weights:**
  - HRV 0.55, RHR 0.20, sleep 0.15, respiratory rate 0.05, skin temperature 0.05.
  - The skin-temperature term is −\|dev\| / 1.0 °C.
  - Optional overnight-HR-slope and previous-day-effort terms carry 0.05 each.
  - Weights are renormalised over the terms that are present.
- **Score:** 100 / (1 + e^(−1.6·(z + 0.2))).

#### Baselines

From `NP-SA/Baselines.swift:94-102, 337-420`.

- Winsorised EWMA: half-life 14 for the centre, 21 for the spread.
- Clamp at ±3·spread; reject beyond 5·spread.
- Seed at 4 nights; trusted at 14.
- Floors: RHR 2 bpm, respiratory rate 0.5, skin temperature 0.3 °C.

#### Illness flag

The flag fires when at least 2 of these 4 hold (`NP/docs/ANALYTICS.md:88-106`):
- RHR at least 5 bpm above baseline;
- HRV at most 0.80 × baseline;
- skin temperature at least 0.6 °C above baseline;
- respiratory rate at least 1.5 above baseline.

#### Band state

The band's own state is only used to confirm a morning re-onset. The band-state wake veto is off (`SS:168-178, 1129`).

### 3.3 OpenStrap analytics (AGPL)

All paths are under `OSA/lib/src/onehz/`.

#### Motion primitives

- **Per-minute indices:** ENMO, MAD, and `dynAmp` (the mean of \|a − 15 s trailing mean\|).
- **Gravity reference (gRef):** the calibrated reference is 1.0014 on MG and 0.9977 on WHOOP 5.
- Use dynAmp for decisions: its Spearman correlation with HR is 0.689, against 0.244 for ENMO.
- Sources: `motion/enmo.dart:3-9, 64-81, 156-241`.
- **Resting noise floor on gen5/MG:** median 0.007–0.012 g, p90 0.018–0.024 g (`wellness/temp_circadian.dart:26-31`).

#### van Hees primitive

From `sleep/van_hees.dart:1-21, 171-190, 244-315, 340-345`:

- z-angle = atan2(z, √(x² + y²))·180/π.
- Apply a 5 s rolling median.
- A second is immobile if \|Δangle\| stays below **5°** for **5 min**.
- The longest block wins, with gaps under 30 min bridged.

This primitive supplies the immobility mask and the z-angle.

#### In-bed window

The window comes from a port of NP's 15-minute / 70% / 0.01 g gravity-delta detector (`sleep/advanced_stager.dart:193-223, 576-715`; `sleep/segment.dart:9-22, 529-549`).

**Floors:**
- At least 3 h in bed.
- At least 50% of the window observed. A second only counts if it has a valid HR within ±15 s (`segment.dart:50-66, 581-645`).

#### Wake rule (cardioStager)

Despite the file header, this is **not** Cole-Kripke (`sleep/cardio_stager.dart:14`). Epochs are 30 s.

- **Motion per epoch:** the mean of max(0, \|a\| − local gRef), where local gRef is the median over a centred 300 s window (`:447-511`).
- **Motion cuts:** `stillCut` = median + 1.5·MAD; `bigMoveCut` = median + 5·MAD, with MAD × 1.4826 (`:683-712`).
- **HR thresholds:** from **still** epochs within ±90 min, `hrMed` = the median and `hrArousal` = median + max(6, SD) (`:764-791`).
- **WAKE** if HR ≥ hrArousal, OR (bigMove AND (HR ≥ hrMed OR the previous epoch was bigMove)) (`:862-869`).

**Smoothing:**
- 3-epoch mode filter.
- An "arousal bridge" that only ever converts wake to sleep: at least 15 min of sleep bridges up to 4 min of wake, 10 min bridges 3, and 4 min bridges 1. It is explicitly not Webster's rescoring (`:1234-1327`).
- Deep bouts shorter than 3 min are cleared.

#### Staging

From `cardio_stager.dart:109-188, 801-959`.

- REM and deep are scored as weighted robust z of four features:
  - R(k), the mean \|ΔIHR\| over ±90 s;
  - SDNN;
  - within-epoch HR SD;
  - Lomb-Scargle LF/HF.
- Weights are Cohen's d on DREAMT (99 PSG nights):
  - REM: Rk 0.43, sdnn 0.32, hrSd 0.27, lfhf 0.12.
  - Deep, negated: Rk 0.53, hrSd 0.43, sdnn 0.41, lfhf 0.33.
- Cutoffs: REM > 0.5, with no bigMove and HR ≥ the local 25th percentile; deep > 0.3.

**Held-out results** (`:161-176`), on 49 unseen subjects:
- κ **0.132**.
- Deep: 56% sensitivity, 10.9% precision. REM: 51.9% / 21.5%.
- **WAKE sensitivity 11%**.
- OSA states that the vendor firmware on this band scores κ 0.37.
- Confidence is capped at 0.6 (`segment.dart:81-91`).

#### HR-only fallback

From `sleep/hr_fallback.dart:59-138, 195`.

- Threshold: 0.90 × the daytime median HR, or else the night's 30th percentile.
- 300 s rolling median.
- Bridges under 30 min; at least 2 h total.

#### Band state

Byte 81, bits 4–5, is used **only to trim the end of the night** after the last SLEEP (`sleep/band_offset.dart:3-21`). OSP adds that SLEEP "lags true onset by roughly ten minutes" (`OSP/lib/src/gen5_records.dart:161-164`).

#### Nightly HRV

- **Headline:** the mean of 5-minute RMSSD values over the sleep session, each window needing at least 20 clean differences. Cleaning is 300–2000 ms plus ±20% against the median of ±2 neighbours, split into contiguous runs (`clinical/hrv_time.dart:938-1009, 1122-1167, 1235-1284`).
- **Secondary:** `nocturnalRmssd`, the median of 5-minute windows (`:780-805`).
- **There is no last-SWS window.**

#### The jitter gate

The jitter gate is critical for our band (`clinical/hrv_time.dart:21-37, 228-235, 436-458`).

- OSA refuses RMSSD when the lag-1 autocorrelation of successive differences (ACF1) is below **−0.35**. White noise gives exactly −0.5.
- Measured values:
  - gen4: −0.057 to −0.324;
  - **MG: −0.426 to −0.456**;
  - **WHOOP 5: −0.428 to −0.517**.
- So **every gen5/MG night is refused**. The exception is windows that sit on a steady breathing line, which are kept at confidence 0.3.

R18 RMSSD therefore includes a large beat-timing noise component (§4.8).

#### R-R correction

Lipponen & Tarvainen 2019 (`foundations/rr_correction.dart:9-84, 263-323`):

- α = 5.2 × the quartile deviation over 91 beats, with a floor of 100 ms.
- Spline only isolated beats.
- Measured Σrr / wall-clock span: **MG 1.0013**, W5 0.9988.

#### Resting HR

- **`nocturnalRhr`:** the lowest **30-minute** rolling mean, requiring at least 90% coverage; cites Avram 2019 (`clinical/nocturnal.dart:3-5, 44-49`).
- **Session value:** the minimum 5-minute mean (`sleep/advanced_stager.dart:823-837`).

#### Skin temperature

- **Settled mean:** samples at or above the night median minus a band, with at least 80% of samples settled (`wellness/temp_circadian.dart:156-240`).
- **For gen5 the band is null**, so the metric **always abstains**: "not one night clears the 60-sample floor" (`:104-117`).
- **Illness flag:** modified z ≥ 2 on 2 nights against a 21-day baseline. The 2.0 is OSA's own number; it notes that Smarr 2020 reports +0.63 °C (`wellness/temp_health.dart:31-33, 71-140`).

#### Respiratory rate

From `respiration/resp_rate.dart:44-170`.

- Lomb-Scargle on beat times, in 300 s sub-windows with 50% overlap.
- Search band: 0.15 Hz to min(0.5/medianNN, 0.5 Hz).
- Take the median across sub-windows.
- Gates:
  - at least 50% of sub-windows within ±2 breaths/min;
  - artefact fraction ≤ 0.30;
  - full confidence at 23 sub-windows.

#### Readiness

From `wellness/readiness_composite.dart:82-409`.

**lnRMSSD readiness** (`clinical/readiness_lnrmssd.dart:53-240`):
- Baseline: the 7-day median of prior nights, requiring at least 4 nights.
- Spread: MAD × 1.4826.
- The smallest worthwhile change (SWC) is 0.5 × spread.

**Composite readiness:**
- Weights: HRV 0.40, RHR 0.30, respiratory rate 0.20, temperature 0.10.
- HRV and RHR are merged into one autonomic input, because their z-scores correlate at 0.82.
- Each input is a robust z against its own baseline, requiring at least 14 baseline points.
- The score is a logistic: 100 / (1 + e^−z) until 14 composites exist, then a recentred version.

### 3.4 GenieMax (MIT)

All in `GM/Sources/GenieMax/`. Its header claims "Target accuracy = WHOOP's own κ ≈ 0.47 (heuristic, not PSG)" (`SleepStaging.swift:6`). There is no PSG validation; the tests are golden-vector regressions only (`GM/README.md:165-166`).

#### Inputs and epochs

- Per minute: HR, HRV, motion, respiratory rate, temperature and SpO₂.
- Motion is the **maximum** per epoch; the other inputs are means (`SleepStaging.swift:7-16, 139-163`).
- **For R18 history GM substitutes pseudo-motion** max(0, minute HR − the 5th-percentile HR) (`Backfill.swift:3-6, 21-41`), because it believes R18 has no motion.

#### Sleep/wake (Cole-Kripke with self-calibration)

- D = 0.0001·Σ W·mot·SC.
- W = [106, 54, 58, 76, 230, 74, 67] for lags −4 to +2.
- SC = 20 / p90(motion).
- Sleep if D < 1 (`SleepStaging.swift:166-178`).
- Inside the window, an epoch is also wake if motion > 0.6 × p90 or HR is missing (`:188-195`).

#### Main block

From `:85-129`:
- Wake runs of 10 epochs or fewer are merged.
- A gap of more than 15 min is a hard break.
- Prefer blocks of at least 60 epochs whose midpoint is at or after 20:00 or before 11:00.

#### Stages

From `:199-256`:

- Inputs are within-night z-scores.
- Deep = −zHR + 0.3·zHRV − 0.4·zRRV − 0.3·zResp + 0.5·Δtemp − mot/p90, plus an early-night bias.
- REM = zHR − 0.3·zHRV + 0.4·zRRV + 0.2·zResp − mot/p90, plus a late-night bias.
- Allocation by rank:
  - the top 26% by REM score become REM;
  - the top 22% of the rest by deep score become deep;
  - the remainder is light.
- REM is barred in the first 70 epochs.
- Smoothing: a 3-epoch mode filter.

#### HR refinement pass

This pass is reported alongside the actigraphy result and does not replace it (`:319-349`).

- floor = the minimum 5-epoch mean.
- thr = floor + max(8, 0.5·(mean − floor)).
- An asleep epoch becomes awake if HR > thr and its HRV is not above the mean.

#### Recovery

From `RecoveryEngine.swift:3-63`.

- Recovery = 100·Φ(0.55·z(lnRMSSD) − 0.20·zRHR − 0.10·zResp + 0.15·zSleep).
- **Sleep HRV is the mean over deep epochs**, falling back to all asleep epochs (`SleepStaging.swift:296-299`).
- **Resting HR** is the minimum 5-epoch moving mean (`:275-295`).

#### Baselines

From `Baseline.swift:5-26, 75-81`.

- HRV: EWMA with α = 0.25 (about 7 days).
- Other inputs: α = 0.0645 (about 30 days).
- Ready once there are at least 7 nights.

#### Skin temperature

Skin temperature is **not** part of recovery. It feeds a CUSUM illness alert with k = 0.5 and h = 5, flagging a sustained +0.5 °C (`DailyMetrics.swift:97-100`; `MetricMethod.swift:61-66`).

### 3.5 Side by side

| | LS | NP | OSA | GM |
|---|---|---|---|---|
| Motion signal used | band state only | \|Δgravity\| between seconds, 0.01 g | z-angle (van Hees), \|Δgravity\|, ENMO/dynAmp | per-epoch max motion; HR proxy for history |
| Sleep window | band SLEEP, 300 s vote | 15 min / 70% still | NP-style detector plus van Hees mask | Cole-Kripke main block |
| Wake inside window | — | V2 HMM (wake sensitivity ≈ 30%) | HR arousal OR big move (wake sensitivity 11%) | Cole-Kripke D ≥ 1 OR motion > 0.6·p90 |
| Stages | none | V2: HR SD / motion / respiration, Viterbi | R(k) / SDNN / hrSd / LF/HF | rank allocation 26% / 22% |
| Nightly HRV | whole-night RMSSD | mean of 5-min windows | mean of 5-min windows, **jitter-gated** | mean over deep epochs |
| Resting HR | — | min 5-min bin | lowest 30-min (nocturnal) or 5-min (session) | min 5-epoch |
| Respiration | DFT on 60 s, f²-weighted | peak intervals on 300 s | Lomb-Scargle on 300 s | GM's "resp35" byte (spurious) |
| Skin temperature deviation | night mean − mean of previous nights | night mean − EWMA | abstains on gen5 | CUSUM, +0.5 °C |
| Recovery weights (HRV / RHR / resp / temp / sleep) | — | .55 / .20 / .05 / .05 / .15 | .40 / .30 / .20 / .10 / — | .55 / .20 / .10 / — / .15 |

---

## 4. Recommendation for Pulse

**Goal.** Keep the existing 1-minute epoch pipeline (`Pulse/Core/SleepAnalyzer.swift`), add motion from R18 gravity, and fix the HRV, respiration and temperature inputs. The motion rule is count-free, from van Hees, because WHOOP exposes no activity counts. Cole-Kripke coefficients assume a specific device's counts; OSA calls raw Cole-Kripke on 1 Hz data "DO NOT SHIP" (`OSA/docs/ALGORITHM_CATALOG_1HZ.md:112`), and on NP's g-scale counts it is almost always "sleep" (§3.2).

**Nothing below has been validated on WHOOP 5/MG against polysomnography (PSG).** Treat stage output as decoration.

### 4.1 Per-second input (decoded from R18)

```swift
struct R18Sample {
    let unix: Double           // u32@15 + u16@19/32768
    let hr: Int?               // u8@22; nil if 0 or outside 25...230
    let rrMs: [Int]            // u16@24+2i for i < u8@23 (max 4), drop zeros; keep raw, filter later
    let dynAccelG: Double?     // f32@41; nil if non-finite or outside 0...16
    let gravity: SIMD3<Double>?// f32@45/49/53; nil if non-finite, |axis| > 16, or all zero
    let skinTempC: Double?     // Int16@73 / 100; nil if raw == -5000 or outside 5...45
    let bandState: UInt8       // (u8@81 >> 4) & 3 : 0 WAKE, 1 STILL, 2 SLEEP, 3 UP
    let steps: UInt16          // u16@57 (cumulative)
    let spo2: Int?             // u8@82 if 70...100 (experimental)
}
```

#### Decoder

- Check both CRCs (§1.1), `frame[8] == 47`, `frame[9] == 18` and `frame.count == 124`.
- Deduplicate by record index; history can be re-sent.
- Sort by `unix`.

Every rule here comes from §1.2.

### 4.2 Motion to activity per epoch (van Hees 2015 sustained inactivity)

1. **Angle per second:** `angle = atan2(z, sqrt(x*x + y*y)) * 180 / .pi`. This is the van Hees z-angle; the same formula is in `OSA/lib/src/onehz/sleep/van_hees.dart:8-11`. For vector A it gives 29.51°.
2. **5 s epochs:** `angle5[k]` = the median of the angles of the seconds in wall-clock 5 s bin k. Use nil if fewer than 3 seconds have gravity.
3. **Steps:** `d[k] = |angle5[k] − angle5[k−1]|`. Use nil if either value is missing; a nil breaks a bout.
4. **Sustained inactivity bout (SIB):** a maximal run of consecutive `d[k] ≤ 5°` lasting **≥ 60 bins (5 min)**. Every 5 s bin inside such a run is *immobile*. These parameters are van Hees et al. 2015 (PLoS ONE 10:e0142533), the GGIR defaults, and OSA's defaults (`van_hees.dart:12-15`).
5. **Per 1-minute epoch e:**
   - `immobile[e]` = at least 6 of its 12 bins are immobile;
   - `motionKnown[e]` = at least 6 bins have an angle.

   Also keep `dyn[e]` = the mean of `dynAccelG` over the epoch, for display and later tuning. The reference noise floor is about 0.007–0.012 g at rest (OSA `temp_circadian.dart:28-31`); LS measured 0.0126 g mean in SLEEP against 0.22 g in UP (`LS/re/results/overnight_r18.txt:67-70`).

**Why angle rather than ENMO.** The per-second gravity vector is a firmware average, so ENMO computed from it barely moves; OSA measured \|g\| at 1.033 ± 0.006 g even in vigorous minutes (`OSA/lib/src/onehz/motion/enmo.dart:96-102`). The angle captures posture changes and arm movement, which is what van Hees designed it for.

### 4.3 Sleep window

- **Default:** the in-bed window that `SleepAnalyzer.analyze(start:end:)` already receives.
- **Automatic fallback** (MIT, portable): LS `sleepPeriods` on band state, using a 300 s majority vote, merging gaps ≤ 600 s and keeping periods ≥ 20 min (`LS/.../Experimental.swift:78-115`). Take the longest period of the night.
  - Widen the start by **20 min**, because the band's SLEEP state lags onset by about 10 min (`OSP/lib/src/gen5_records.dart:161-164`).
  - Widen the end by 10 min.
- The band state is not used at epoch level. NP keeps its band-state wake veto off (`NP-SA/SleepStager.swift:1129`), and its sleep/wake κ against band state is 0.118 (`NP-SA/SleepStagerV2.swift:219-225`).

### 4.4 Sleep/wake rule (1-minute epochs)

Keep the existing HR machinery: per-minute mean HR, a 5-minute rolling median as `hrSmooth`, and at least 10 samples per epoch. Change the baseline and add a motion term.

```
hrBase[e]  = 20th percentile of hr[] over IMMOBILE epochs within ±45 min        // was: all epochs
             (fallback: existing all-epoch percentile if < 15 immobile epochs)
hrMed[e]   = median of hr[] over the same immobile epochs
hrUp[e]    = hrSmooth[e] > hrBase[e] + max(7, 0.12 * hrBase[e])                // existing constants
moving[e]  = motionKnown[e] && !immobile[e]

wake[e] =  hrUp[e]
        || (moving[e] && (hr[e] >= hrMed[e] || moving[e-1]))
unknown[e] = hr[e] == nil && !motionKnown[e]
```

What the rule does:

- **Baseline from immobile epochs only.** HR in still minutes is a cleaner sleeping baseline. This follows OSA, which takes the baseline over still epochs within ±90 min (`OSA/.../cardio_stager.dart:764-791`).
- **Movement with cardiac support, or sustained movement, is wake.** A single moving minute with HR below the local median is a posture shift and stays sleep. This gate follows OSA's `bigMove && (hr >= hrMed || bigPrev)` (`cardio_stager.dart:862-869`); its thresholds are OSA's own, not published.
- **Non-SIB time inside the sleep period counts as wake**, as in van Hees 2015. This is where most of the new wake detection comes from.
- **Data rules:**
  - An epoch with no HR but known motion is wake if `moving[e] && moving[e-1]`, and sleep otherwise.
  - An epoch with no HR and no motion is `unknown`.
  - The existing ≤ 5-minute gap filling between asleep epochs is unchanged.

**Optional extra cardiac gate:** OSA's `hrArousal` = hrMed + max(6, SD of immobile HR) (`cardio_stager.dart:788-790`). Use it instead of `hrUp` if `hrUp` proves too sensitive.

### 4.5 Wake-bout smoothing (Webster 1982 rescoring)

Webster et al. 1982 (Sleep 5:389-399), as listed in Cole et al. 1992 (Sleep 15:461-469). These rules are defined for 1-minute epochs and only convert sleep to wake. They target exactly the quiet wake after or between wake bouts that actigraphy misses.

Apply them in one pass on the runs from §4.4:

- **a)** After at least 4 min of wake, the next 1 min of sleep becomes wake.
- **b)** After at least 10 min of wake, the next 3 min of sleep become wake.
- **c)** After at least 15 min of wake, the next 4 min of sleep become wake.
- **d)** A sleep run of 6 min or less with at least 10 min of wake on **both** sides becomes wake.
- **e)** A sleep run of 10 min or less with at least 20 min of wake on both sides becomes wake.

`unknown` epochs end a run and are not counted as wake.

Then:

- **Remove** the existing `mergeShortAwake` (2-minute blip merging). Its job is now done by the movement gate in §4.4.
- **Keep onset and offset as they are:** onset is the first run of 10 asleep epochs; final wake is the end of the last such run (`SleepAnalyzer.swift:79-89`).
- Report waking after sleep onset (WASO), the number of awakenings (wake runs of 2 minutes or more), latency and efficiency as now.

**Not used:** OSA's arousal bridge, which turns wake into sleep (§3.3). It works against our weakness.

### 4.6 Optional stages (LOW confidence; default off)

**Accuracy reference points:**
- NP V2: κ 0.35, 4-class, on Apple Watch datasets.
- OSA: κ 0.132 held out.
- WHOOP firmware: κ 0.37, as quoted by OSA.
- No source has tested a simplified rule on WHOOP data.

If you show stages, label them "estimate" and use only asleep, immobile epochs.

- **Features** per asleep epoch e:
  - `hrVar[e]` = SD of per-second HR in [e − 2.5 min, e + 2.5 min];
  - `move[e]` = `dyn[e]`;
  - z-score each against the night's asleep epochs.
- **Scores:** use NP V2's weights without its cycle prior or Viterbi (`NP-SA/SleepStagerV2.swift:613-643`):
  - `deep = −1.1·z(hrVar) − 0.5·z(move) + ln 0.15`
  - `rem = 0.6·z(hrVar) − 0.6·z(move) + 0.4·z(hr) + ln 0.22`
  - `light = ln 0.50`
- Take the argmax.
- No REM in the first 60 min after onset (NP's guard, `V2:478-491`).
- A 3-epoch mode filter.

PolyForm NC permits this in a personal, non-commercial app (§5).

### 4.7 Resting HR

**Keep** the lowest 5-minute rolling mean over asleep epochs. NP, GM and Pulse's current history all use it, so the baseline stays comparable.

**Also store** the lowest 30-minute rolling mean, requiring at least 90% coverage (OSA `nocturnal.dart:3-5, 44-49`, citing Avram 2019). Switch the readiness input to it only after 14 or more nights of history exist.

### 4.8 Nightly HRV

#### R-R adjacency

R18 R-R is gapped (§1.2). Pair beat i − 1 and beat i only when one of these holds:

- they are in the same record; or
- `unix_i − unix_{i−1} ≤ ceil(rr_i / 1000)`. This means no unreported beat could fit between them.

Otherwise start a new run.

Then keep the existing filters: 300–2000 ms, and a successive change of at most 20% (`HRV.swift:5-26`). OSA's ±20% against the median of ±2 neighbours (`hrv_time.dart:1235-1284`) is a drop-in upgrade.

#### Window choice

- Use 5-minute windows inside the sleep period.
- A window is used only if at least 4 of its 5 minutes are asleep **and** immobile, and it has at least 100 clean differences (existing).
- **Nightly value = the median of window RMSSDs** (existing Pulse choice; OSA's secondary estimator).
- Also store the mean, which is the NP and OSA headline, so the two can be compared.

The sources disagree on the window:

- NP and OSA use the whole-night mean.
- GM and NP's opt-in mode use deep-only windows.
- NP logs last-SWS but does not use it.
- None of the repos validates a last-SWS window.

Because stages are unreliable (§4.6), a stage-dependent window is not recommended.

#### Jitter caveat (important)

OSA measured an ACF1 of −0.43 to −0.52 on every gen5/MG night (§3.3). That is close to white noise.

- **Log it:** compute `acf1` per night over contiguous runs, needing at least 30 differences (OSA `hrv_time.dart:44-60`).
- **Primary readiness input:** ln(RMSSD) against **this band's own** baseline. Device noise biases the absolute value but is fairly stable, so relative changes still carry information, though compressed.
- **Optional noise-corrected value** (my derivation; *not* from any source, and unvalidated). If white noise is added to each R-R, with lag-1 autocovariance γ₁ of the successive differences d:

  `rmssdCorr = sqrt(max(0, mean(d²) + 2·γ₁))`

  Use 1.5·γ₁ instead if the noise is in beat times rather than in intervals. Store it next to the raw value and do not score on it until it has been compared with a reference such as a chest strap.

### 4.9 Respiratory rate

**Port LS `respiratoryRate`** (MIT, ~60 lines, `LS/.../Experimental.swift:124-186`). Run it **per contiguous R-R run** from §4.8; LS builds beat times by a cumulative sum, which drifts across gaps.

- **Accept** windows that are at least 4 of 5 minutes asleep and immobile and carry at least 20 beats.
- **Nightly value** = the median rate, clamped to **8–25** as NP does (`NP-SA/SleepStager.swift:2039-2161`). Require at least 30 windows.
- **Confidence: moderate.** The method recovers synthetic sinus arrhythmia exactly but has only one real night with no reference (`LS/re/results/experimental_metrics.txt:12-20`).

### 4.10 Skin temperature deviation

- **Nightly value** = the mean of `skinTempC` over asleep epochs from **onset + 30 min** to final wake. This skips the settling phase; LS found the mean went from 33.82 to 34.05 °C once settled (`LS/re/results/experimental_metrics.txt:22-25`).
- **Valid range:** keep only values in **28–42 °C** (NP's worn range, `NP-SA/AnalyticsEngine.swift:1331-1337`), and require at least 120 valid minutes.
- **Baseline** = the median of the previous 30 nights' values, requiring at least 7 nights. Spread = max(SD, 0.3 °C); the floor is NP's (`NP-SA/Baselines.swift:337-420`).
- **Deviation** `dT` = tonight − baseline.
- **Calibration:** the scale is °C, but there is no absolute calibration (LS uncalibrated; OSA abstains on gen5). Use only relative deviations.

### 4.11 Readiness (extends `Readiness.compute`)

```
zHRV  = (ln(rmssd) − mean_ln)  / max(sd_ln, 0.10)        // existing
zRHR  = (mean_rhr − rhr)       / max(sd_rhr, 2.0)        // existing
zResp = (mean_resp − resp)     / max(sd_resp, 0.5)       // higher breathing rate = worse; NP floor 0.5
zTemp = −|dT| / 1.0                                      // symmetric penalty, 1 °C ≈ 1 z (NP skinTempScaleC)
combined = Σ wᵢ·zᵢ / Σ wᵢ over PRESENT terms, w = { HRV 0.55, RHR 0.25, resp 0.10, temp 0.10 }
score = clamp(round(60 + 15·combined), 1, 100)          // existing mapping
```

- **Continuity:** with only HRV and RHR present, the renormalised weights are 0.69 / 0.31, close to today's 0.65 / 0.35.
- **Weights:** these sit between NP's (0.55 / 0.20 / 0.05 / 0.05, plus sleep 0.15) and OSA's (0.40 / 0.30 / 0.20 / 0.10).
- **Baselines:** keep the 30-night window and the 3-night minimum for HRV and RHR. Require at least 7 nights before using respiration or temperature.
- **Illness flag** (NP, `NP/docs/ANALYTICS.md:88-106`). Show it separately and do not fold it into the score. It fires when **at least 2 of 4** hold for the last 2 nights against a 28-day baseline that ends 3 days earlier:
  - RHR at least 5 bpm above baseline;
  - RMSSD at most 0.80 × baseline;
  - dT ≥ +0.6 °C;
  - respiratory rate at least 1.5 above baseline.
- **Optional:** NP and GM add a sleep term (0.15). Leave it out at first.

### 4.12 Implementation plan (~300 lines plus tests)

| File | Lines | Content |
|---|---:|---|
| `R18Decoder.swift` | ~70 | CRC16-Modbus and CRC32 (zlib), field reads per §4.1, deduplication |
| `Actigraphy.swift` | ~50 | `zAngle`, `fiveSecondMedians`, `sustainedInactivity(5°, 60 bins)`, per-minute `immobile` / `motionKnown` |
| `SleepAnalyzer.swift` (edit) | ~70 | Immobile-epoch baseline, §4.4 rule, `websterRescore`, remove `mergeShortAwake` |
| `NightlyVitals.swift` | ~90 | Adjacency runs, ACF1, optional `rmssdCorr`, ported LS `respiratoryRate`, skin-temperature night value |
| `Readiness` (edit) | ~20 | Respiration and temperature terms, renormalisation, illness flag |

**Unit tests:**

1. **Decode:** vectors A–D (§1.5). Check every listed field. Flip one byte and check that the CRC32 rejects it.
2. **SpO₂ and band state:** `synthetic_r18_b82_value` gives 97; `..._code` gives nil; `synthetic_r18` gives band state SLEEP; `synthetic_r18_cold` gives skin nil.
3. **zAngle:** vector A 29.51°, C −6.64°, D 39.42°, all ±0.01.
4. **Sustained inactivity:**
   - 10 min at a constant angle: every bin immobile.
   - The same with a 20° step at minute 5: two bouts, and the minute containing the step is not immobile.
   - 4 min of stillness between two steps: not immobile.
5. **Wake rule:**
   - Immobile with HR at baseline + 10: wake.
   - One moving minute with HR below hrMed: sleep.
   - Two consecutive moving minutes: wake.
6. **Webster:** each of rules a–e on a hand-built sequence, for example `W×4,S×3,W…`, where only the first sleep minute flips under rule a.
7. **R-R adjacency:** records at t and t + 2 with R-R 900 ms form a break; with R-R 1500 ms they form a pair.
8. **ACF1:** white noise of 10,000 samples gives −0.5 ± 0.03; a slow sinusoid gives a value near +1.
9. **Respiration:** synthetic sinus arrhythmia at 14 breaths/min (HR 52, 60 ms swing) gives 14.1 ± 0.3, as in LS's own test (`LS/re/results/experimental_metrics.txt:19`).
10. **Readiness:** with only HRV and RHR present, the score moves in the same direction as the old formula; when respiration and temperature are absent, renormalisation keeps the score bounded.

---

## 5. Licences

Pulse is personal and non-commercial, and it is installed on another person's phone. Under GPL-family licences, giving an app binary to someone else counts as distributing ("conveying") it. This is a practical summary, not legal advice.

| Repo | Licence | What we may do |
|---|---|---|
| **LS** | MIT (`LS/LICENSE`) | **Port freely**; keep the copyright and licence notice in a `THIRD_PARTY` file. Candidates: R18 offsets in `Decode.swift`, `Experimental.swift` (`respiratoryRate`, `rmssdMs`, `sleepPeriods`, `skinTempBaseline`, `spo2Windows`) and the test vectors in `fixtures/golden.json`. |
| **GM** | MIT (`GM/LICENSE:1-3`) | Portable with notice. Do **not** port its R18 decode: the "resp35" byte is spurious and it assumes there is no R-R or motion. Its Cole-Kripke self-calibration and rank-based staging are portable ideas but unvalidated. |
| **NP** | PolyForm Noncommercial 1.0.0 (`NP/LICENSE:1-20, 74-81`) | Personal and non-commercial use, modification and porting are permitted. Keep the line "Required Notice: Copyright 2026 NoopApp" with anything ported. Its protocol facts (layouts, offsets) are declared uncopyrightable and "may be reused freely" (`NP/LICENSE:7-12`). **Commercial use is not allowed.** Recommended: re-implement rather than copy. If you do use NP V2 stage weights (§4.6), keep the notice. |
| **OSP / OSA / OSE** | AGPL-3.0 for current code (`*/LICENSE`). Each `NOTICE` says the code was MIT up to a named commit: OSP `3ecf17e8…`, OSA `e59d63cc…`, OSE `1140dac1…`. | **Reference only.** Copying current code would make Pulse AGPL, which would require offering the full source to anyone who receives the app. Facts (offsets, scales) and published methods may be reimplemented in our own words. The pre-relicence MIT snapshots are not in our shallow clones. |

**Published methods used in §4**, with no licence constraint:

- van Hees et al. 2015, PLoS ONE 10:e0142533 (z-angle, 5° over 5 min sustained inactivity).
- Webster et al. 1982, Sleep 5:389-399, and Cole et al. 1992, Sleep 15:461-469 (rescoring rules).
- Plews et al. 2013, Sports Med 43:773-781 (ln RMSSD against a personal baseline).
- Lipponen & Tarvainen 2019, J Med Eng Technol 43:173-181 (optional R-R correction).
- Avram 2019 (30-minute nocturnal RHR, as cited by OSA).

---

## 6. Field confidence summary

| Field (frame offset) | Use it for | Confidence |
|---|---|---|
| unix @15, record index @11 | Time base and deduplication | verified |
| HR @22 (0 = none) | Everything | verified |
| R-R @23/@24, ms, gapped | HRV and respiratory rate, with adjacency rules and the jitter caveat | verified (unit), likely (count meaning), noisy (jitter) |
| gravity @45/49/53 | z-angle actigraphy | verified (g units); the per-second averaging window is unknown |
| dynamic acceleration @41 | Display and tuning only | likely (g); exact statistic unknown |
| skin temperature @73, /100 °C, −5000 sentinel | Nightly relative deviation | verified (scale), likely (calibration) |
| band state @81 bits 4–5 | Sleep-window fallback only | verified (codes); lags onset ~10 min |
| steps @57 (u16, cumulative) | Daily steps via deltas | likely |
| activity class @63 | Do not use for sleep | unverified (0 = still or unknown?) |
| SpO₂ @82 (70–100) | Experimental display only | unverified |
| aux temperatures @69/@71 | Not skin; battery or ambient | likely |
| @33, @34, @36, @37, @38, @40, @81 bits 0–3, @104–109, @113 | Diagnostics only | unknown or unverified |
| Respiratory rate field | **Does not exist**; derive from R-R | — |
| Battery | Not in R18; event 3 or command 26 | verified (event, 10 real) |
