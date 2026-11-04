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

## Fonts (SIL Open Font License 1.1)

The app's type is from Google Fonts (github.com/google/fonts), bundled unmodified in Pulse/Resources/Fonts, each with its licence file:

- **Outfit** (`Outfit-VariableFont_wght.ttf`, from `ofl/outfit/Outfit[wght].ttf`). Copyright 2021 The Outfit Project Authors (https://github.com/Outfitio/Outfit-Fonts).
- **Playfair Display Italic** (`PlayfairDisplay-Italic-VariableFont_wght.ttf`, from `ofl/playfairdisplay/PlayfairDisplay-Italic[wght].ttf`). Copyright 2017 The Playfair Display Project Authors (https://github.com/clauseggers/Playfair-Display), with Reserved Font Name "Playfair Display".

Only the file names were changed. Both are licensed under the SIL Open Font License, Version 1.1:

```
This Font Software is licensed under the SIL Open Font License, Version 1.1.
This license is copied below, and is also available with a FAQ at:
https://scripts.sil.org/OFL


-----------------------------------------------------------
SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007
-----------------------------------------------------------

PREAMBLE
The goals of the Open Font License (OFL) are to stimulate worldwide
development of collaborative font projects, to support the font creation
efforts of academic and linguistic communities, and to provide a free and
open framework in which fonts may be shared and improved in partnership
with others.

The OFL allows the licensed fonts to be used, studied, modified and
redistributed freely as long as they are not sold by themselves. The
fonts, including any derivative works, can be bundled, embedded, 
redistributed and/or sold with any software provided that any reserved
names are not used by derivative works. The fonts and derivatives,
however, cannot be released under any other type of license. The
requirement for fonts to remain under this license does not apply
to any document created using the fonts or their derivatives.

DEFINITIONS
"Font Software" refers to the set of files released by the Copyright
Holder(s) under this license and clearly marked as such. This may
include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).

"Original Version" refers to the collection of Font Software components as
distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting,
or substituting -- in part or in whole -- any of the components of the
Original Version, by changing formats or by porting the Font Software to a
new environment.

"Author" refers to any designer, engineer, programmer, technical
writer or other person who contributed to the Font Software.

PERMISSION & CONDITIONS
Permission is hereby granted, free of charge, to any person obtaining
a copy of the Font Software, to use, study, copy, merge, embed, modify,
redistribute, and sell modified and unmodified copies of the Font
Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components,
in Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled,
redistributed and/or sold with any software, provided that each copy
contains the above copyright notice and this license. These can be
included either as stand-alone text files, human-readable headers or
in the appropriate machine-readable metadata fields within text or
binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font
Name(s) unless explicit written permission is granted by the corresponding
Copyright Holder. This restriction only applies to the primary font name as
presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font
Software shall not be used to promote, endorse or advertise any
Modified Version, except to acknowledge the contribution(s) of the
Copyright Holder(s) and the Author(s) or with their explicit written
permission.

5) The Font Software, modified or unmodified, in part or in whole,
must be distributed entirely under this license, and must not be
distributed under any other license. The requirement for fonts to
remain under this license does not apply to any document created
using the Font Software.

TERMINATION
This license becomes null and void if any of the above conditions are
not met.

DISCLAIMER
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL THE
COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM
OTHER DEALINGS IN THE FONT SOFTWARE.
```

## Kapibara Barbara

The capybara drawing (the in-app mascot in Pulse/UI/Kapibara.swift and the app icon in Pulse/Resources/Source/AppIcon.svg) is drawn from the simple capybara illustration on the website of MAGIC, the club this app's user runs. Kapibara Barbara is the club's mascot.

## Protocol facts

UUIDs, frame layouts, command ids and record offsets were taken from the documentation of ryanbr/noop (PolyForm Noncommercial 1.0.0, which states these facts may be reused freely), LeonardSEO/wearable5.0 and OpenStrap (facts only; no OpenStrap code is copied). See docs/WHOOP5_PROTOCOL.md and docs/WHOOP5_DATA_AND_SLEEP.md for per-fact citations.

## Sleep and recovery methods

Pulse/Core/Actigraphy.swift, SleepAnalyzer.swift, NightlyVitals.swift and Readiness.swift reimplement published methods from the papers: van Hees et al. 2015 (PLoS ONE 10:e0142533) for wrist-angle sustained inactivity, and Webster et al. 1982 (Sleep 5:389-399) as listed by Cole et al. 1992 (Sleep 15:461-469) for wake rescoring. Thresholds (illness rule, skin-temperature range, respiration clamp and floor) are facts taken from the ryanbr/noop documentation and reimplemented; no NOOP code is copied. OpenStrap analytics was read as a reference only; no OpenStrap code is copied.
