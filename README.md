# Diamond Rush for iOS

Two native iOS apps in one repo:

| App | What it is |
| --- | --- |
| **DiamondRush** | The original **Gameloft *Diamond Rush*** (the `GloftDIRU` J2ME game, v1.2.0, 128×128 build), run natively on iOS by a purpose-built CLDC/MIDP runtime written in Swift (`J2MEKit`). All stages, bosses, secrets and the mine cart are the original game code, not a reimplementation. |
| **DiamondRushPuzzle** | A SwiftUI port of the unrelated ViMAP tap-to-match diamond puzzle (rules in `DiamondRushCore`). |

## Get an installable IPA (no Mac needed)

Pushes build **unsigned** IPAs on GitHub Actions (`.github/workflows/ipa.yml`):

1. Open the latest run under **Actions → Build IPA** and download the `ipa` artifact (a zip containing
   `DiamondRush.ipa` and `DiamondRushPuzzle.ipa`). If you set **Settings → Actions → General → Workflow
   permissions** to *Read and write*, each run also refreshes a **Latest IPA build** pre-release on the
   Releases page, which gives you the `.ipa` files directly.
2. Install it with a sideloading tool, which signs it with your own Apple ID:
   [AltStore](https://altstore.io), [Sideloadly](https://sideloadly.io) or TrollStore.
   (Free Apple IDs re-sign every 7 days.)

You can also start a build by hand under **Actions → Build IPA → Run workflow**.

## Build from source

Mac with Xcode 15+:

```sh
brew install xcodegen
xcodegen generate
open DiamondRush.xcodeproj      # schemes: DiamondRush, DiamondRushPuzzle
```

Pick your team under *Signing & Capabilities* and change the bundle identifiers
(`com.example.diamondrush`, `com.example.diamondrushpuzzle`).

Tests and a headless run of the real game work on macOS or Linux, no Xcode project needed:

```sh
swift test
swift run -c release j2me-run GameApp/Resources/Game GloftDIRU --seconds 30 --out shots \
  --script "5:press:-20 11:press:-20 17:press:-20 25:shot:level1"
```

`--script` takes `time:command:arg` items (`press`, `down`, `up` with a J2ME key code, `shot` writes a
PPM); `--monkey` mashes random keys to shake out crashes.

## How the Gameloft port works

`Sources/J2MEKit` is a small Java VM plus the slice of Java ME the game needs:

- a class-file parser and bytecode interpreter (integer and long opcodes, which is all CLDC 1.0 has),
  exceptions, threads with a global lock, monitors;
- `java.lang` / `java.util` / `java.io` subsets, an exact `java.util.Random`;
- MIDP: `Canvas`, `Display`, `Graphics`/`Image` with a software rasteriser (alpha, clipping, all eight
  `drawRegion` transforms), PNG decoder, RMS record stores for saves, `Player` for MIDI music (via the host),
  vibration.

`GameApp/` hosts it on iOS: the 128×128 frame is shown with exact integer scaling, an on-screen
D-pad/A/soft-key/`*`/`#` pad (hand-written multi-touch UIKit, strict 4-way D-pad you can slide across)
sends Motorola key codes (`-1/-6/-2/-5` arrows, `-20` fire, `-21/-22` soft keys) through an ordered queue
with a minimum press length, music is rendered by a built-in MIDI synthesizer (`MidiSynth`) through
`AVAudioEngine` (so it needs no SoundFont and ignores the silent switch; every track is loudness-normalised, and the **♪** button at the top of the pad plays a test arpeggio to check your device's audio), saves go to Application Support, and the game
is paused/resumed with the app. Choosing **Exit** in the game restarts it, like relaunching the MIDlet.

The JAR is stored unpacked in `GameApp/Resources/Game` (class files, `.f` sprite packs, levels). To use a
different build of the game, unpack its JAR there (`unzip game.jar -d GameApp/Resources/Game`).
`tools/gloft_sprites.py` decodes the Gameloft `.f` sprite packs to PNG for inspection.

## Known limitations

- Music comes from a small chip-style synthesizer, not the original phone's instruments, so timbres differ
  (the notes and timing are the game's own MIDI data).
- The game itself is quiet in play: only short jingles (title, level start) and event sounds (pickups, hits) — there is no looping background music, as in the original.
- The 128×128 build is small on a modern screen; it is scaled by a whole-number factor to stay crisp.
- The "MORE GAMES!" menu entry does nothing (the runtime refuses to open URLs).
- Unsigned IPAs cannot be installed directly; they need a sideloading tool.

## Legal

`GameApp/Resources/Game` contains Gameloft's game code and art, and `Puzzle/Art` the ViMAP puzzle's art.
They belong to their rights holders and are included only because you supplied them. **Keep this
repository private** (or remove those folders) — do not publish builds containing them.
