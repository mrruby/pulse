# Third-party notices

Pulse is a personal, non-commercial app. Parts of it are derived from the projects below.

## LeonardSEO/wearable5.0 (MIT)

Used for:
- WHOOP 5.0/MG frame CRCs, command framing and the reassembler (Pulse/Core/Whoop5Protocol.swift).
- `Whoop5Experimental.sleepPeriods`, ported as `BandNights.periods` (Pulse/Core/BandNights.swift).
- `Whoop5Experimental.respiratoryRate`, ported as `NightlyVitals.respiratoryRate` (Pulse/Core/NightlyVitals.swift).
- Test expectations from its `ParityTests.swift`, `fixtures/golden.json` and `re/results/experimental_metrics.txt` (PulseTests/BandSleepTests.swift).

```
MIT License

Copyright (c) 2026 LeonardSEO

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Protocol facts

UUIDs, frame layouts, command ids and record offsets were taken from the documentation of ryanbr/noop (PolyForm Noncommercial 1.0.0, which states these facts may be reused freely), LeonardSEO/wearable5.0 and OpenStrap (facts only; no OpenStrap code is copied). See docs/WHOOP5_PROTOCOL.md and docs/WHOOP5_DATA_AND_SLEEP.md for per-fact citations.

## Sleep and recovery methods

Pulse/Core/Actigraphy.swift, SleepAnalyzer.swift, NightlyVitals.swift and Readiness.swift reimplement published methods from the papers: van Hees et al. 2015 (PLoS ONE 10:e0142533) for wrist-angle sustained inactivity, and Webster et al. 1982 (Sleep 5:389-399) as listed by Cole et al. 1992 (Sleep 15:461-469) for wake rescoring. Thresholds (illness rule, skin-temperature range, respiration clamp and floor) are facts taken from the ryanbr/noop documentation and reimplemented; no NOOP code is copied. OpenStrap analytics was read as a reference only; no OpenStrap code is copied.
