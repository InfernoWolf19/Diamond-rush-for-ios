# Diamond Rush for iOS

A native SwiftUI port of the J2ME *Diamond Rush* puzzle game (ViMAP v2.0.0, 2013 build).

Tap a group of two or more connected diamonds of the same colour to destroy it (50 points per
diamond). Diamonds fall, new ones drop in, and you must reach the level's target score before
the clock runs out. 27 levels; higher levels add more colours.

## Build

You need a Mac with Xcode 15+ (iOS 16+ deployment target).

```sh
brew install xcodegen
xcodegen generate          # creates DiamondRush.xcodeproj from project.yml
open DiamondRush.xcodeproj
```

In Xcode: select the *DiamondRush* target → *Signing & Capabilities* → pick your team (and change
the bundle identifier `com.example.diamondrush` to one of your own), then run on a device or
simulator.

Engine tests (no Xcode project needed, runs on macOS or Linux):

```sh
swift test
```

## Layout

| Path | What |
| --- | --- |
| `Sources/DiamondRushCore` | Game rules: board, flood-fill clearing, gravity/refill, scoring, level table, timer, and a bit-exact `java.util.Random` |
| `Tests/DiamondRushCoreTests` | Unit tests for the rules |
| `App/` | SwiftUI app: menus, level select, board, HUD, high scores, help |
| `App/Art`, `App/Sounds` | Images and the clear sound taken from the original game package |
| `project.yml` | XcodeGen project definition |

## What was ported, and how

The rules were recovered by reading the original bytecode:

- 9×9 board, boards generated from `java.util.Random(100)` (one generator kept for the whole
  session, so layouts match the phone version).
- Tapping a group of ≥2 clears it for `size × 50` points; columns collapse, then new gems are drawn
  column by column, bottom to top.
- 60 time units per level, 1.6 s each (96 s).
- Level difficulty: levels 1–2 use 3 colours (target +7000+600·level), 3–7 use 4 colours
  (+6000+175·level), 8–12 use 5 (+5000+30·level), 13–27 use 6 (+4000+20·level). The target is
  added on top of the score carried in.
- Finishing with time left grants `2 × leftover + 50 × level` bonus points at the start of the next
  level (only once the carried score is above 100).
- Losing and retrying costs 7000 points (never below 0).
- High-score prompt above 8000 points.

## Deliberately not ported

- ViMAP's ad banners, "Remove Ads", "More Apps", and the online score submission/leaderboards
  (they talk to the vimapservices.com servers).
- The five extra UI languages (the original ships `locale/*.properties`); the port is English-only.
- Phone keypad cursor controls; the port uses touch.

## Differences from the original you may notice

- Smooth SwiftUI animations instead of the sprite-based shard effect when diamonds break.
- The next level unlocks when you win it, not when you start it.
- No dead-board detection (same as the original): if no groups remain you can only wait out the
  clock.

## Assets

`App/Art` and `App/Sounds` come from the original game package. They belong to their respective
rights holders; keep this repository private, or replace them with your own art before publishing.
