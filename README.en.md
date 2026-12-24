# Piano Master for macOS

[简体中文](README.md) · **English** · [Website](https://piano-master-app.github.io/piano-master/en/)

The desktop version of [Piano Master](https://github.com/piano-master-app/piano-master/blob/main/README.en.md), a piano learning app. Free and open source, with no accounts and no ads. Score recognition runs on your Mac, offline.

The interface, lessons and most of the documentation are in Chinese for now.

![Hand demo](docs/images/lesson.png)
![Course packs](docs/images/course.png)

**Download**: [latest DMG](https://github.com/piano-master-app/piano-master-mac/releases/latest) (macOS 14 or later, Apple silicon) · [course packs](https://github.com/piano-master-app/piano-master-courses/blob/main/README.en.md)

This is an early version. No piano teacher has reviewed the lessons or the hand motion yet, and recognition has been tested on a limited number of real photos.

**Practising**

- **Courses**: 8 units, 23 lessons, from posture and hand shape to playing with both hands. Finished lessons come back for review at growing intervals.
- **Learning a piece**: it is split into sections, and each one goes through listening, right hand, left hand, hands together slowly, and playing along. Then you join them up. When something goes wrong you get one specific suggestion.
- **Course packs**: a whole method book, one lesson at a time. Import a [ready-made pack](https://github.com/piano-master-app/piano-master-courses/blob/main/README.en.md) or build one from your own scores.
- **Free practice**: listen, wait (moves on when you play the right note) or play along (scored on timing); hands separately, any tempo, loops, metronome, suggested fingering; staff notation and falling notes.
- **Scores**: import MuseScore, MusicXML and MIDI, or use the built-in pieces. PDFs exported from notation software are read directly, a whole file in seconds. Photos and scanned PDFs open the recognition window.
- **Instruments**: USB and Bluetooth MIDI pianos work as soon as they are connected. Without one, use the mouse or the computer keyboard (the A row plays white keys, the row above plays black keys, Z / X change octave, the space bar plays or pauses).
- **Every day**: a plan that fits the time you set, with practice time and streaks.

**Turning photos and PDFs into scores you can practise**

Drop in a PDF exported from software such as MuseScore and it is read straight away, with fingering, slurs, dynamics and pedal marks. There is nothing to select. Photos and scans need recognition:

1. Drop in photos (JPG, PNG, HEIC or a scanned PDF, any number of pages). The page edges are found automatically, and you can also frame a single piece by hand.
2. Notes, rhythm, fingering numbers, title and tempo are recognised, and print showing through from the back of the page is removed.
3. Check the result with the photo on the left and the score on the right. Doubtful spots are listed, you can fix them from the keyboard, and you can play the score back.
4. The score goes into your library. The exported `.mxl` opens in MuseScore.

**Working with a tablet**

- Click 配对新平板 (Pair a new tablet) in the 平板 (Tablet) window, choose this Mac on the tablet, and compare the 6-digit code on both.
- Scores, practice history and course progress then sync automatically, and scores photographed on the tablet are recognised by this Mac.
- You can pair several tablets; their progress and scores are merged through the Mac.
- Devices talk directly to each other on the same local network, fully encrypted, with no server. When you close the window the app stays in the Dock so that tablets can still connect.

## Shortcuts when checking a score

| Key | Action | Key | Action |
|---|---|---|---|
| ← → | Previous / next note | 1–5 / 0 | Set / remove fingering |
| ↑ ↓ | One step up / down (⇧ octave, ⌥ semitone) | [ ] | Halve / double the length |
| Return | Insert a note after this one | . | Dot |
| ⌫ | Delete | T | Tie |
| Tab | Next doubtful spot | Space | Play / stop |

## Building from source

You need macOS 14 or later, Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
scripts/build.sh        # builds into build/DerivedData
open build/DerivedData/Build/Products/Debug/PianoMaster.app
```

This build can practise, import scores and sync with tablets. To recognise photos, also run `scripts/setup-engine.sh`, which installs the recognition engine and downloads about 170 MB of models. See [engine/README.md](engine/README.md) (Chinese).

More scripts, the directory layout and notes for changing the code are in [AGENTS.md](AGENTS.md) (Chinese).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) (Chinese). Issues in English are welcome.

## License

Copyright (C) 2026 xVanTuring. Released under [GPL-3.0](LICENSE) or later, with no warranty.

Uses homr (https://github.com/liebharc/homr), licensed under AGPL-3.0. Distributing it together with the rest of this program means complying with AGPL-3.0 as well. The model weights are CC BY-SA 4.0.

All third-party works are listed in [NOTICE.txt](Resources/licenses/NOTICE.txt) and in the app under 帮助 → 开源许可 (Help → Open-source licenses). Scores and course packs that you make or export with this app are yours and are not covered by this license.
