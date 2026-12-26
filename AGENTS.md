# AGENTS.md

If `docs/notes/AGENTS.md` exists on your machine, read it before anything else: it holds the maintainer's local
working notes and takes precedence over this file.

WhereWolf is an iOS location tracker with a watchOS companion and a Live Activity extension. It records where the
phone goes, sends it to a server you choose (Overland-compatible, OwnTracks or Dawarich) and replays it on a map.
It began as a fork of [aaronpk/Overland-iOS](https://github.com/aaronpk/Overland-iOS).

## Layout

| Folder | What it holds |
| --- | --- |
| `WhereWolf/App` | Launch, scenes, the root view and the tab shell |
| `WhereWolf/Core` | Objective-C core: `GLManager`, the upload queue, and `GLManagerBridge` for SwiftUI |
| `WhereWolf/Tracking` | Location engine, tracking policies, location health and background helpers |
| `WhereWolf/Sending` | Destination, upload scheduling, connection test and QR setup |
| `WhereWolf/Map` | The shared map surface, the drawer and camera motion |
| `WhereWolf/History` | Local history, the ruler, replay and the Tracker page |
| `WhereWolf/Dawarich`, `WhereWolf/Insights` | Server history and the Insights tab |
| `WhereWolf/Trips`, `WifiPlaces`, `Health`, `LiveActivity`, `Integrations` | One folder per feature |
| `WhereWolf/Onboarding`, `Settings`, `Tips`, `Diagnostics`, `DesignSystem` | Screens and shared styles |
| `WhereWolf/Resources` | Info.plist, entitlements, privacy manifest and assets |
| `Shared` | Code compiled into more than one of the app, widgets and watch app |
| `WhereWolfTrackingActivity` | Widgets, controls and Live Activities |
| `WhereWolfWatch` | The watch app |
| `Tests` | Unit tests, run inside the app |
| `ci_scripts` | Build, check and simulator scripts |
| `docs` | Guides for users and developers, and the support and privacy site |

Add a file to its feature's folder and to `WhereWolf.xcodeproj`; `python3 ci_scripts/check_project.py` finds sources the
project misses, broken property lists and broken links between documents. CI runs it on every push.

Machine-specific settings (signing team, device and simulator identifiers, server addresses, keys) never enter the
repository. Keep them in untracked local config such as `.local-device/` or environment variables like
`WHEREWOLF_SIMULATOR_UDID`.

Commits follow [Conventional Commits](https://www.conventionalcommits.org): `type(scope): summary`, with an optional
scope and one of the types `feat`, `fix`, `perf`, `refactor`, `docs`, `test`, `build`, `ci`, `chore` or `revert`. Put `!`
after the type or scope for a breaking change. The body says why, in plain words. No personal names, quotes, private identifiers, real
location data or assistant attribution in code, comments, docs or commit messages.

The app is named WhereWolf throughout: bundle identifiers (default `me.joshpatra.WhereWolf`),
`WHEREWOLF_*` build settings, defaults keys, Swift types and source files, the Xcode project,
workspace, scheme, targets (`WhereWolf`, `WhereWolfTests`, `WhereWolfTrackingActivity`, `WhereWolfWatch`)
and Swift module (`WhereWolf-Swift.h`). Overland appears only where it means the original app:
credits to Aaron Parecki's Overland, the `upstream` remote, the upload format that Overland
servers accept, and the `overland://` URL scheme, registered beside `wherewolf://` so setup
links from those servers keep working.
README screenshots live in `docs/screenshots` and are linked through
raw.githubusercontent.com on `main`.
GitHub Pages serves support at `https://sopat712.github.io/WhereWolf/` and privacy
at `/WhereWolf/privacy/` from `docs`. Every other document is read on GitHub and stays excluded in
`docs/_config.yml`; preserve screenshots at their existing paths. `.gitignore` lists each public document.

## Build

Requires Xcode 27+, CocoaPods, minimum deployment target iOS 17.0.

```bash
pod install
nice -n 10 xcodebuild -jobs 1 -workspace WhereWolf.xcworkspace -scheme WhereWolf \
  -destination 'platform=iOS Simulator,name=WhereWolf Regression' build
```

- Networking uses native URLSession; FMDB 2.7.12 is the only pod. `Podfile`
  post_install bumps pod deployment targets to 17.0 and retains the conditional
  legacy AFNetworking header patch. Keep both hooks if changing pods.
  post_integrate declares the resource manifest and exact FMDB privacy-bundle
  outputs, and makes the copier write in place. Archives link the bundle from
  `UninstalledProducts`, so it also declares that location as an input through
  `DEPLOYMENT_LOCATION`. Keep script sandboxing enabled.
- Simulator names: `iPhone 17 Pro` / `iPhone 17 Pro Max` (no plain "iPhone 17").
- Run only one build at a time, using `nice -n 10` and `-jobs 1` to preserve
  desktop responsiveness. Two jobs is the maximum. These are scheduling controls,
  not a hard CPU-percentage cap. The smoke script defaults to `BUILD_JOBS=1`.
- Wrap long builds and simulator checks in `ci_scripts/resource_guard.py --work-root UNIQUE_DERIVED_DATA -- COMMAND...`
  to keep the Mac responsive. For simulator checks, also pass `--process-path EXACT_INSTALLED_APP_EXECUTABLE` to
  include the app launched by the simulator service, and `--simulator-pid PID` from
  `simctl spawn UDID launchctl managerpid` to include that device's system processes in pause/resume feedback.
  These processes are never terminated by the guard. Stop a guard only with SIGTERM or SIGINT so it resumes what
  it paused; SIGKILL leaves the simulator's system processes stopped. `--target 70 --resume 55` leaves headroom.
  The guard samples total Mac CPU every 100 ms; unrelated apps and subsecond spikes remain outside its control.
  Use one booted iPhone simulator for serial checks (named WhereWolf Regression here) and do not use `/tmp` for
  results that must survive.
- Physical-device builds can override `WHEREWOLF_BUNDLE_IDENTIFIER` and
  `DEVELOPMENT_TEAM`; the Live Activity extension derives its identifier from
  the app's base identifier. Match an installed fork's identity for an in-place update.
  `WHEREWOLF_APP_ENTITLEMENTS` overrides only the main app's entitlement file;
  prefer it to a global `CODE_SIGN_ENTITLEMENTS` override so app capabilities
  are not also requested by the Live Activity extension.
  `WHEREWOLF_WIDGET_ENTITLEMENTS` independently overrides the extension's file.
  A limited profile can use `WhereWolf/Resources/Limited.entitlements` for both, with
  `WHEREWOLF_HEALTHKIT_ENABLED=NO` and `WHEREWOLF_ICLOUD_ENABLED=NO`. This disables
  unsupported APIs; it does not grant WiFi or App Group access. See
  `docs/upstream-integration.md` for the capability-dependent features.

## Regression tests

```bash
nice -n 10 xcodebuild -jobs 1 -workspace WhereWolf.xcworkspace -scheme WhereWolf \
  -destination 'platform=iOS Simulator,name=WhereWolf Regression' \
  -parallel-testing-enabled NO test
```

On Xcode 27 this command can fail before any test starts with "test runner hung
before establishing connection". That result says nothing about the tests. Run
the suite in-process with a standalone XCTest runner instead, and keep the
XCTestSuite hierarchy intact: flattening it skips class setup, including the
mocked URLSession configuration.
Test the smallest thing first: run only the classes or methods a change touches, with class setup intact, and
rerun only what failed. Two full runs are for landing, not progress checks. Triage a flaky test by running it alone several times; fix
the timing assumption rather than raising timeouts. Run one heavy test run at a time.

Motion is measured, not judged by eye. Builds other than App Store ones play a motion tour once after launch
with `-WhereWolfMotionTour map|replay|guide|all`, or `routes` with `-WhereWolfHistoryPreview dawarich`.
Each animation runs inside a Points of Interest interval and
writes its main thread's busy time per second, longest stretch and stretches over 8.3 ms to
`tmp/motion-tour.txt` in the app container. On the phone, an Animation Hitches trace over the same intervals
gives the share of 120 Hz frames; Instruments cannot launch Release simulator builds, so simulator profiling
uses a Debug build compiled with `-O`. The tour changes no settings, tracking or trips.
The routes tour pans, zooms and rotates Month and Year frames over four invented years (~232,000 track vertices),
using native route rendering over local tiles.
IDB input mapped portrait 402-by-874 AX frames onto a landscape 874-by-402 HID display on 2026-11-13, and
`idb ui rotate PORTRAIT` timed out in CoreDevice. After a simulator restart on 2026-11-17 taps and swipes
landed where aimed, with `idb_companion --udid UDID` started by hand and `idb connect localhost 10882`
(`idb ui tap --udid` alone starts no companion). Check one known tap before trusting a run; if it lands
elsewhere, report a blocked screen audit rather than an app touch-routing defect, and never multiply
coordinates by screen scale. Stop the companion when done: one left running holds the simulator's video
recorder ("Host recording is already in progress") until the simulator restarts.

Non-App Store builds open the QR review sheet with `-WhereWolfQRReviewPreview dawarich`,
`-WhereWolfQRReviewPreview setup` or `-WhereWolfQRReviewPreview url`.
`-WhereWolfQRScanPreview dawarich|setup|url|other` plays the scan with a dark camera stand-in;
`-WhereWolfQRScanPreviewHold check|badge` holds the artwork.
These render fixtures use a sample host/account and fake key, with no camera, network probe or settings writes.
`-WhereWolfHistoryPreview phone|dawarich|busy` uses memory-only invented history (`busy` has short unnamed stops back to back, a trip per drive and a night away) and an offline map; `-WhereWolfHistoryPreviewOpen goto|ruler|month|year|all` opens its calendar or frame, and `photo` pins an invented photo to show the map's photo card; `-WhereWolfHistoryPreviewShelf day|week|month|year|all` holds the shelf at that frame, `-WhereWolfHistoryPreviewFit day|week|month|year|all` taps that crumb and `-WhereWolfHistoryPreviewDetails` opens Details, `-WhereWolfHistoryPreviewTracker` shows the Tracker page itself with its tracking buttons in place of the preview's playback row; `-WhereWolfHistoryPreview phone -WhereWolfHistoryPreviewOpen rollup` opens yesterday evening's drive home on the native offline map and taps Live three seconds later, writing the roll up to Live's phases to `tmp/motion-tour.txt`, with no services, requests or persistent writes, outside App Store builds.

Tests use an in-memory queue and mocked `wherewolf.test` requests. Objective-C tests
reach app Swift types through protocols and `NSClassFromString`; never import the
app's generated Swift header into the test target.
Background-runtime integration tests require location access on the disposable
simulator. The system-reminder integration test also requires notification
permission and `WHEREWOLF_NOTIFICATION_INTEGRATION=1` in the test scheme
environment; otherwise it is skipped. Do not run
these on a simulator containing important trial data; tests replace app preferences temporarily.

## Simulator resource limit

Use one booted iPhone simulator and run checks on it one at a time.
Keep it booted between adjacent checks when idle CPU is healthy. A paired Watch may run only for an essential Watch
check. Never run tests against important trial data; preserve each app's preferences.

## Run / test on simulator

```bash
./ci_scripts/smoke_test.sh            # build, install, launch
./ci_scripts/idb_ui_test.sh           # drive tabs via Facebook IDB (needs idb_companion)
xcrun simctl location booted set 45.5152,-122.6784   # set location
xcrun simctl openurl booted "wherewolf://setup?url=https%3A%2F%2Fhost%2Fpath"  # configure endpoint
```

IDB notes: start the companion detached (`setsid idb_companion --udid $UDID &`),
connect with `idb connect localhost 10882`. Screenshot capture is off by default.
Capture only on request; `CAPTURE_SCREENSHOTS=1` writes to `Screenshots/`.

## Architecture

[docs/architecture.md](docs/architecture.md) describes every part and the behavior it must keep. Read the section you
are changing before you change it, and update it in the same commit. The rules that matter everywhere:

- The core stays Objective-C, screens are SwiftUI, and `GLManagerBridge` is the only bridge between them.
- Location processing, storage, uploads, reminders and Live Activity updates work without an active scene. Gate only
  presentation on scene visibility.
- A record leaves the queue only after the destination acknowledges it, and state advances only after the queue
  commits. Replay is not an acknowledgment.
- Keep every recorded point, and never change recorded coordinates, times or speeds for display.
- Presets, saved settings and defaults keep their meaning; new behavior defaults off for existing installs.
- Animations run off layout and off SwiftUI updates, reach 120 fps and respect Reduce Motion.

## Distribution builds

`WHEREWOLF_APP_STORE` (default `NO`) picks what a build ships. Development, TestFlight and any other
distribution keep the defaults: Release compiles the TestFlight diagnostics collector
(`WHEREWOLF_TESTFLIGHT_DIAGNOSTICS`), and every configuration compiles silent audio
(`WHEREWOLF_SILENT_AUDIO`) with the `audio` background mode. Archive App Store builds with
`WHEREWOLF_APP_STORE=YES`: it swaps both compilation conditions for `WHEREWOLF_APP_STORE`, and the
preprocessed `WhereWolf/Resources/Info.plist` drops `audio` from `UIBackgroundModes`. Silent audio's Background
Reliability section, setup row and help disappear and its saved choice reads as off;
`WhereWolfBackgroundRuntime.silentAudioAvailable` gates them. The source Info.plist holds `#if` lines,
so read the built Info.plist rather than the source with plist tools. TestFlight reports stay in the
app container, excluded from backups, until the user explicitly shares one.

The same builds keep a field log (`FieldLog`) for testers: one JSON object a line in Application Support/FieldLog,
a file per UTC day, 14 days and 20 MB at most, shared from Settings → Diagnostics. A run loop observer times each
main-thread pass while the app is active; passes over 33 ms are logged as stalls with the tab, any presented screen
and the flags set at the time (`FieldLog.setFlag`: ruler drag, coast, hold and pinch, shelf scrub, drawer drag,
playback), and every pass over 8.3 ms counts in a histogram written with each 15-minute heartbeat (memory footprint,
CPU seconds, app state, engine, queue size) and when the app leaves the foreground. It also logs memory over 256 MB
in 64 MB steps, memory warnings, thermal and Low Power changes, lifecycle, launch options, every upload's result
(HTTP status, error domain and code, duration), location health events, unusual location engine states, stream
errors and fallback, Live Activity request failures, Dawarich history failures, and trip start, end and summary
saves. Fields are numbers, short names and states only: never coordinates, addresses, credentials, network names or
response text. It sees main-thread work only; frames the render server drops need an Animation Hitches trace.
Debug builds leave it out; build one with it by setting
`WHEREWOLF_DISTRIBUTION_CONDITIONS_NO="WHEREWOLF_TESTFLIGHT_DIAGNOSTICS WHEREWOLF_SILENT_AUDIO"`.

```bash
nice -n 10 xcodebuild -jobs 2 -workspace WhereWolf.xcworkspace -scheme WhereWolf \
  -configuration Release -destination 'generic/platform=iOS' WHEREWOLF_APP_STORE=YES archive
```

Run `python3 ci_scripts/check_archive.py WhereWolf.xcarchive` on the result. It checks versions, background modes, usage
descriptions, privacy manifests and notices, and that no test diagnostics, silent audio or preview fixtures shipped.
Raise `CURRENT_PROJECT_VERSION` for each upload; it is a UTC timestamp, `YYYYMMDDHHMM`.

## Code style

Match the existing Obj-C: `#pragma mark -` sections, terse names, flat logic
with early returns, `static NSString *const` defaults keys, direct
NSUserDefaults access. No comments restating what code does. Swift: one file
per screen, flat `Form`/`Section`, and `@Observable` for the bridge and shared
replay presentation state. Keep Liquid Glass APIs behind `if #available(iOS 26, *)`
with `.borderedProminent` /
`.ultraThinMaterial` fallbacks.

## Writing

The maintainer words the text people read: the site, README, store listing, app screens, errors and guides. When a
change adds or rewords such text, list it in the pull request so it can be reviewed, and leave existing wording alone
unless the behavior it describes changed.

For documentation, comments, UI copy and prose reviews, keep API names,
attribution, code examples, and technical caveats. Describe current behavior; remove stale progress notes and unsupported claims.
Comments should explain constraints or decisions that the code does not show.

## Remotes

- `origin` → this fork (push here)
- `upstream` → aaronpk/Overland-iOS (fetch only; never push)
