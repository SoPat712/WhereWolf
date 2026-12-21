# AGENTS.md

If `docs/notes/AGENTS.md` exists on your machine, read it before anything else: it holds the maintainer's local
working notes and takes precedence over this file.

WhereWolf is an iOS location tracker with a watchOS companion and a Live Activity extension. It records where the
phone goes, sends it to a server you choose (Overland-compatible, OwnTracks or Dawarich) and replays it on a map.
It began as a fork of [aaronpk/Overland-iOS](https://github.com/aaronpk/Overland-iOS).

Layout: `GPSLogger/` is the app (Objective-C core, SwiftUI and UIKit screens), `WhereWolfTrackingActivity/` the
Live Activity and widgets, `WhereWolfWatch/` the watch app, `Tests/` the unit tests, `ci_scripts/` build and check
scripts, `docs/` the support and privacy site plus design notes.

Machine-specific settings (signing team, device and simulator identifiers, server addresses, keys) never enter the
repository. Keep them in untracked local config such as `.local-device/` or environment variables like
`WHEREWOLF_SIMULATOR_UDID`.

Commits: describe the change and its reason in plain words. No personal names, quotes, private identifiers, real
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
at `/WhereWolf/privacy/` from `docs`. Keep internal Markdown docs excluded in
`docs/_config.yml`; preserve screenshots at their existing paths.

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
  A limited profile can use `GPSLogger/GPSLogger.entitlements` for both, with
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

- **Onboarding**: nine native glass panels float over the existing, non-interactive
  map: Welcome, Permissions, Destination, Tracking, Fine-Tune, Sending, Live Activity,
  Staying Active and Done. The panel is clear glass under a 65% system-background wash, its row groups
  tertiary-fill cards, over the unblurred map: regular glass this large frosted to near white. Its Tracking,
  Requested Accuracy and server sheets are the glass Settings sheets described under Trip Settings.
  Tracking is a six-row native inset preset list; Fine-Tune
  owns accuracy, distance/time menus and pause/visit toggles. Default text never
  scrolls on 390/402-point phones; use `ViewThatFits` for larger text only.
  Continue and Skip slide each page's title and content in from the trailing edge, Back from the leading
  one. The step changes without animation, so the panel takes the new page's height at once and the buttons
  stay put; the leaving page sits one page over, bottom-aligned and taking no space (`PageStrip`), so each
  frame only offsets the pair. Pages keep their identity by step, so the leaving page is the one already shown
  rather than a second build of it. Animating the height, or attaching an animation to a page transition, moved the buttons and the
  incoming page against the panel's fixed bottom. The buttons are an overlay outside the panel's
  `GlassEffectContainer`, over a hidden copy that keeps their space: the container morphs glass that moves
  within it, so Continue glided away and back whenever the panel's top edge moved. Reduce Motion swaps pages
  at once.
  Summary preset edits return to Tracking; accuracy/filter edits to Fine-Tune.
  `OnboardingModel` owns order, live status and injected actions; permissions
  run only from buttons. Settings' first row reopens it. Done and Skip All set
  `WhereWolfOnboardingCompleted`; only Done's Start Tracking starts recording.
  Skip advances a step; its menu and accessibility action offer Skip All.
  Presets and edits apply through `GLManagerBridge` immediately; finishing must
  not reapply a preset over Custom edits. Scene and pasted setup links share its
  validated parser. Health uses the export/import request types with
  `getRequestStatusForAuthorization`: Allow before review, Reviewed afterward,
  never read approval or Open Settings. Manage in Health uses a checked
  `x-apple-health://` URL; hide its button if unavailable and the row without HealthKit.
  Other permission Settings actions use the injected main-actor URL opener.
  The map enables its location dot only with existing authorization.
- **Core stays Objective-C**: `GLManager` owns location, queueing
  (LOLDatabase/SQLite), batching, and HTTP. Don't rewrite it.
- **Upstream integrations**: `TripModeStore` owns stable mode IDs, editable
  metadata and defaults migration. Custom symbols use `wherewolf.*`; lookup accepts
  the old `where.*` names for saved modes and remote configuration.
  `GLTripActions` shares the existing trip
  lifecycle across UI, Shortcuts, widgets and controls; ending a trip restores
  tracking only after its summary commits. App Group identifiers derive from
  `WHEREWOLF_BUNDLE_IDENTIFIER`. Without a shared container, app preferences
  remain local and widget snapshot work stays idle. `GLCloudFileWriter` is an
  optional queue destination; acknowledge only successful atomic file writes,
  with stable record IDs for retries. `HealthTripRecorder` receives committed
  locations into a separate protected route store and recovers unfinished
  workout/route exports. It never acknowledges upload records. New trip Live
  Activities, filters, Health and cloud export default off. Keep the original
  tracking activity and app-only Blank Island behavior. `GLTripActions` also sets the
  Home Screen quick actions on every trip start or end, including background ones, and
  when the scene resigns active. Siri phrases name trip modes with or without "trip";
  `AppShortcutParameters` gives Siri the modes at launch and when they change.
  `IntentDonations` donates trip and tracking changes made with WhereWolf's own controls;
  intents run by the system are not donated again.
  Shortcuts actions succeed without a dialog: Shortcuts shows a result dialog as a banner and finishes the
  action only once it's dismissed, so a CarPlay automation on a locked phone timed out after four minutes.
  Failures throw. Get Tracking Status keeps its dialog. Start Trip, End Trip and Send Now are also
  LiveActivityIntents for the widgets' buttons. Send Now awaits its first committed batch or failure for at most
  20 seconds; a timeout leaves the request and queue intact. Start Trip and Toggle Trip await the enabled trip
  Live Activity for at most two seconds inside `perform()`. End Trip and Toggle Trip likewise await
  tracking-activity restoration after the summary commits, bounded to seven seconds including its
  five-second pedometer wait. These allowances preserve audio hiding; other background starts require
  foreground or an audio restore.
  `INAlternativeAppNames` in the phone's Info.plist supplies "Werewolf" and
  "Where Wolf" for the App Shortcuts' application-name token. Keep the display
  name WhereWolf and the token in every phrase.
  The Today widget shares coordinate-free daily totals from `RecentLocationHistory`,
  computed incrementally on its queue with replay distance rules and the existing minor-reload budget; its timeline resets at local midnight.
- **Workout import**: `WorkoutRouteImporter` reads other apps' saved Health routes
  after explicit read-access setup. Manual imports and optional foreground checks
  use a separate protected SQLite collection; keep every valid point, source and
  original timestamp. Route sample revisions replace local geometry; missing routes
  remain retryable. Exclude WhereWolf's own exports and remember local removals until a
  manual restore. Never feed imported points through live acquisition, trip or
  replay state. Destination queueing is explicit, GeoJSON-only, and uses stable
  point IDs with `LOLDatabase` receipts committed atomically with each queue chunk.
  Preserve pending imports when Only Latest prunes ordinary locations. Never
  automatically upload imported Health routes or write them back to Health.
  See `docs/workout-import.md` for ordering and signing constraints.
- **Screens are SwiftUI** (`GPSLogger/*.swift`). SceneDelegate creates the root
  hosting controller; `WhereWolfShell` uses `UITabBarController` with a regular
  Settings child and, for authenticated Dawarich, an Insights child before Settings,
  one persistent map host moved between the map-tab placeholders,
  and the drawer above all tab pages. `MapControlPanel` is a Find My style drawer:
  one glass sheet with Tracker/Trip controls above `DrawerTabStrip`. The system
  bar is hidden on those tabs. Settings and Insights hide the map and use the native bar
  and safe area. Both bars call the root's `selectTab`. The drawer's existing
  display-link spring tweens its current frame and corner radius into the native
  bar's measured glass platter. Its controls and grabber fade as the sheet starts shrinking: held to the
  tail they sat on the finished platter. The strip's selection matches the system bar's, darker than the
  platter in dark appearance and a faint tint in light, so the exchange frame does not change it. The tab items keep
  their size: only the strip's side insets and margins shrink to the system bar's, so
  at the handoff each icon sits on its native counterpart. UIKit lays out
  the transparent native bar from the start so Settings' safe area stays fixed;
  the landing frame exchanges the bars without a native animation. A native bar tap updates the
  drawer strip's selection before the handoff, since SwiftUI publishes it a few frames later. The
  shell lays both native pages out behind the map for one pass a second after it first appears, since SwiftUI
  builds hosted views only in a window, so the first switch is as quick as later ones. Returning
  tweens from the platter to the closed drawer. Retarget from the current geometry
  on interruption; Reduce Motion swaps instantly. A completed handoff clears its
  spring and geometry; leaving either native page starts from a fresh platter measure.
  Tab IDs stay Tracker 0, Trip 1, Settings 2 and Insights 3; native order is 0/1/3/2 when available.
  Availability changes finish any handoff without animation, remeasure the three/four-item platter and
  move a removed Insights selection to Settings. Native indices never stand in for tab IDs.
  A wider four-item platter eases strip insets from its remaining size difference, preserving retargets and item size.
  Ignore old SwiftUI selection renders until an eager native selection is acknowledged
  or a later tab activation replaces it. Replaced springs cannot finish a newer handoff.
  Measure layout bounds of visible native item controls or button-trait views,
  ignoring item press transforms, expanded by the measured 4-point
  platter padding; fall back to the container frame. Keep the native bar transparent
  after UIKit's unhide/layout and through every tween frame until handoff.
  Before iOS 26, tween to the full-width native bar with square
  corners. Keep per-frame drawer geometry and map-credit updates in UIKit. The
  spring requests the screen's maximum refresh rate, with the iPhone
  ProMotion plist opt-in enabled. Only opening and closing the drawer bounce; a resize of the open drawer for its
  own content settles critically damped and a little faster (`contentFrequency`), since a content resize that
  overshot made the whole sheet seem to jump. Width and corners blend only between the closed and open heights:
  a drawer held taller than its open height by a touch on the ruler came out wider than the open sheet. Freeze drawer sizing while the history ruler
  drags or coasts on the active Tracker tab; update hosted controls only when
  their tab changes. The controls host keeps both Tracker and Trip built (`DrawerPages`), the hidden one
  invisible, untouchable and taking no room, since building a page took 30–70 ms at the start of every switch;
  each page refreshes when shown instead of on appear, and the one not shown at launch is built 1.5 seconds
  later. Switching between Tracker and Trip fades a snapshot of the previous
  controls out over the new ones inside the clipping content view while the drawer resizes; a closed
  drawer and Settings' bar handoff swap without it. Outside a bar tween, tab replacement releases the previous
  interaction and spring. New content measurements retarget an unfinished drawer
  settle immediately, keeping the capsule-to-sheet blend of a drawer still opening: resizing in place
  there jumped the width, corners and strip to the open layout on a closed-drawer tab switch; compare its target before restarting it. Ignore measurements from replaced
  hosting roots. Fitting content has no vertical scrolling or bounce; enable
  scrolling only for content exceeding the screen's available height.
  Trip has no title: while idle a scrolling row of mode buttons, ending in Edit (Trip Modes), sits above a
  blue Start Trip button beside the Trip Settings button. Recording replaces the row with a card whose
  breathing red dot (a Core Animation opacity animation, which costs the app nothing per frame) names the
  mode above elapsed time, redrawn on each whole second since the start,
  and a grid of distance, average speed (pace on foot),
  top speed and climb, and the button turns
  into a red End Trip with a symbol replace and start/stop haptics; Reduce Motion crossfades and keeps
  the dot still. Scrub a trip with the Tracker ruler; Trip has no point timeline.
  The trip database stores each fix's speed and altitude with their accuracies; `TripStatsAccumulator`
  keeps the top speed with speed accuracy within 5 m/s and counts climbs of at least 5 m with vertical
  accuracy within 10 m, replaying the stored fixes after a restore or a late batch.
  While idle, Trip lists the three newest of up to 20 finished trips from `TripLog`: mode, distance, start
  and duration, without coordinates, on this device only and outside Backup & Sync. GLManager records each
  after its summary commits. Retained history tags every fix with its trip, so trips whose summaries never
  saved are rebuilt from those fixes on a utility read when Trip appears or a trip ends; a saved summary
  starting within a second wins, and the trip in progress is left out. Rebuilt trips whose first retained fix
  is within two minutes of their start are saved to `TripLog`, so they outlive history expiry. Ending a trip
  holds a background task until the summary is written, since automations end trips in the background and a
  suspended app can lose queued preference writes; trip start and end call `synchronize`. Steps are asked of
  the pedometer only with Motion & Fitness access, for at most five seconds. See All, shown when more trips exist,
  opens a sheet of every trip grouped by day in Go To's style. A row opens the trip on the Tracker, after
  history loads if needed: the ruler starts at the trip, the replay overview fits only the trip's fixes, and
  the model's `highlightedTrip` span draws red until returning to Live, as a faint band on the ruler under
  the stop bands and capsules and on the map 4 points wide above the blue, below the marker. Opening one
  slides the drawer's controls over to Tracker (the tab highlight slides with them) instead of the usual
  fade, flies the map out and in along `MapFlight` to fit the trip, and only then draws the red from the
  trip's start to its end over 1.2 seconds. A foreground layer draws it in; the red then moves to MapKit
  overlays, sectioned like the blue, so it moves with the map, and once MapKit has drawn them the layer goes
  and the blue and dots layers leave the trip's segments to them. The flight keeps the trip's fit instead of aiming at the marker,
  and the marker travels in with it from where it was, covering the same share of the way as the camera's
  center: from the last trip's marker, or from the live location, growing out of the dot's size over 0.45
  seconds. The trail still splits at the replay position. Reduce Motion fades the controls and jumps. A row is
  disabled once the trip has left local history.
  `TripTabPolicy` selects Trip when the scene becomes active during a trip it hasn't shown yet,
  once per trip start, never while active or with setup presented.
  Tracker starts with a glass history ruler and one compact control row. Live
  location details and replay point details default collapsed, with explicit
  show/hide controls. Animate content resizing without fading the timeline.
  Pin the hosting content to its measured height during resizing so controls
  do not shift after the drawer. The hosting root must accept a zero minimum
  height and align its intrinsic controls to the top while measurement is pending;
  otherwise SwiftUI centers the changed content inside the previous host height.
  Measure the controls' natural height independently of the pinned host proposal; closing Details must
  retarget the existing spring, including after deferred ruler or server publication.
  Details uses one labeled capsule in both modes.
  Cards inside the open drawer (the ruler's panel, Details, Recent Trips) sit 16 points in on a 30-point radius
  (`DrawerMetrics`), concentric with the drawer's 46-point corners like the tab strip at 15 in on 31. Every
  button in the drawer is 44 points tall (`DrawerMetrics.controlContent` inside small glass buttons), and both
  pages' main buttons read in semibold subheadline: they were 41 and 49 points, so the main button changed size
  as the tabs swapped.
  The history ruler is 62 points high with a 22-point top label lane. A fixed 44-point breadcrumb row
  above it names the needle's year › month › week › day, plus All: only levels the history spans (year
  from 365 days, month from 30, week from 7; the day crumb always, reading Today under a day of history)
  and only those finer than the cells on screen, rebuilt only when a crumb, level or view frame changes.
  Week crumbs read “Week 5”: the Monday–Sunday calendar week within the selected month,
  counting its partial first week as Week 1. Their accessibility labels retain the full date range. Day crumbs stay on one line;
  the breadcrumb row scrolls horizontally only when its natural width exceeds the available space.
  Crumbs are a plain trail with chevrons between them; only the view frame, the one the ruler is in, sits
  on a 28-point pill, and each crumb's target is 44 points tall.
  While the shelf is visible, the map masks routes outside the view frame's calendar interval, including
  raw points, downloaded day tracks, arrival ink and trip highlights. All or a hidden shelf clears
  the mask. Masks preserve source indices and combine with arrival masks; no recorded fixes are removed.
  Cell, capsule, day-label, trip-band and No-data-band taps fit their clipped stretch toward 92% of
  the ruler within its scale limits and fit the same route on the map, recapturing its camera.
  A crumb instead zooms to its frame around the needle (`zoomRuler`): the frame's length takes 92% of the
  ruler, or the share of it history reaches beside the needle, and the map fits the frame's route. The
  needle stays where it is, at Live too, so the crumbs keep naming the same week and day and the pill lands
  on the crumb tapped. Centering the frame moved the needle to its middle: the month's crumb turned Week 4
  into Week 2, and the part of a week recorded so far fitted as a single day. All takes twice the needle's
  longer side of history, within the coarsest scale, and the shelf then shows what the ruler cannot.
  The ruler draws one of five levels from how wide a day draws (pixels per day = 86,400 × bar spacing /
  seconds per bar): points, stop capsules, day cells, month cells, year cells. `HistoryRulerLevels`
  derives the boundaries from the frame fits at the ruler's width (D = 0.92 × width): 4.5 D, √(D·D/7),
  √(D/30·D/365) and D/365/2.2 pixels per day, so a day fit lands mid-stops, week and month fits inside
  days, a year fit inside months and All in years. A change needs 4% of a band past the boundary and
  crossfades over 0.25 seconds of time, the leaving level at half alpha without labels or capsules, so a
  fit never sits half-and-half; Reduce Motion swaps. A history under two days never shows day cells, under
  60 days no month cells, under two years no year cells; the ladder still stops at whole history.
  The shelf (`HistoryShelfView`, 44 points plus an 8-point gap) sits between the crumbs and the ruler at
  every level. Two frames (`HistoryShelfFraming`) follow the stretch in the ruler's middle nine tenths; a fit
  leaves 4% of the width beside its frame, which on the blended axis can hold hours of a neighboring silence.
  The view frame is the finest of day, week, month and year the history spans at least 0.95× that stretch,
  else All: the crumb's pill and the map's route mask. The shelf frame is the finest at least 2.2× it, so a
  day in view sits in its week and a week in its month, and a crumb tap only changes the ruler's scale. When a tap
  also set the shelf's frame, the window covered it and the shelf folded away after every tap. Each frame
  gives way to a finer one at once but to a coarser one only at 0.8× and 1.9×, and a scrub keeps
  the shelf frame it began in. At Live the shelf's frame ends now instead of at the calendar's edge
  (`rollingInterval`: the last 24 hours to the next half hour, 7 days to the next six hours, 30 days to
  midnight, a year to the month's end), so it holds what was just lived; a calendar day is an empty strip
  at 12:20 AM and a calendar week on a Monday. It stays while the needle remains inside it, so scrolling
  back from Live moves the window along one strip, and gives way to calendar frames once the needle leaves
  it or the frame changes. Marks fall on the calendar's boundaries inside any interval. It draws in plain time inside a rounded track, the step chevrons outside it:
  an 8-point lane, thick in the place's color where you stayed (stops in a day or week, nights beyond), a
  thin line where you moved and dashed red where nothing was recorded; recorded trips as a red underline;
  hour, weekday, week-start, month or year stubs above the lane with 10-point labels; and a blue window over
  the visible stretch, never under 12 points wide or off the strip. `HistoryShelfLane.placed` lays the bands
  out in time order so none overlap: a short stay keeps 2 points, neighbors of one place under a point apart
  join, a hairline separates places and a band squeezed under a point is left out. As separate capsules they
  overlapped and read as beads at a week's scale. The trip row draws only while it holds at most eight
  underlines, so a trip per drive from an automation shows in a day and not as dots under a whole week. The marks are drawn once per frame, interval, history and appearance
  (`HistoryShelfPlate`: the strip in one view, ticks and labels in another); the window and needle are views
  that only move, so a scrub or flight repaints nothing. A change of frame or interval moves the old marks to
  where they lie on the new time axis while the new ones arrive from the matching place, over 0.3 seconds:
  a step slides by one frame, a change of frame zooms about the shared time with the labels crossfading in
  place, and frames over 12× apart crossfade. A new change retargets from what is on screen; Reduce Motion
  swaps. The window rides that transition except during a flight, which already carries it.
  It is the one time-linear surface: a drag that starts on the window (within a 44-point reach) carries it
  from where it is, a drag elsewhere brings the needle to the finger, both 1:1 in time with the bubble, no
  snapping and no momentum: a glide after release carried the needle past where the finger left it. A finger reaches no
  further than the frame's last second, and a vertical drag is left to the drawer. A scrub ticks a selection
  haptic at the shelf's own marks, never per bar. A fling over 500 points a second off either end of the
  strip steps a frame that way. A tap flies the needle there over 0.45 seconds at the scale shown. The chevrons are buttons with
  44-point targets in 36-point columns beside the track; they fly one frame with a selection haptic and
  disable where the frame already holds the first or newest fix, and in All. VoiceOver treats the shelf as
  adjustable (an hour in a day, a day in a week or month, 30 days in a year) with Previous/Next frame actions.
  Shelf navigation publishes one destination and explicitly flies the map to its marker,
  recapturing a freed camera and leaving overview. Fit the destination's ruler zoom before the camera flight.
  Precompute the blue window's destination edges on the blended axis, then interpolate its displayed edges
  with the ruler flight. Switch the shelf's calendar interval once to the destination; never animate route masks
  through intermediate dates. Repeated arrows advance from the requested destination and retarget from the
  displayed window; a drag takes back the ruler's displayed position. Reduce Motion lands immediately.
  At Live the Tracker shows the plain ruler alone: the crumbs and shelf are folded away (`rulerChromeShown`), and the
  row beneath shows only the blue dot and Live. The moment the needle leaves Live, under the finger and through
  its momentum, both rows appear at their places above the ruler while the drawer grows up behind them on its
  bottom edge (`foldChrome`), the time, scale and Live chips fade in and the tracking buttons give way to the
  playback ones: waiting for the scroll to coast to rest showed them late. The drawer lets that one resize run
  while the ruler is in use because it holds the ruler still (`anchorsResizeToBottom`); when it cannot (Reduce
  Motion, scrolling content) the rows wait for the gesture to end. The ruler keeps its scroll offset through the
  change of layout, so momentum carries on. A drag held against the Live edge has not left Live. Returning folds
  them away: with the flight when Live is tapped, or once the ruler rests at Live after a drag. The chips and the
  buttons fade in transactions of their own (`historyChips`, `historyControls`), since an animation in the update
  that changes the ruler's height would slide them across a layout the drawer places at once. The tracking and
  playback rows share one place, the leaving row fading out before the arriving one fades in: a slide made the
  buttons seem to shift, and a crossfade showed both rows' buttons at once; with Details open
  the buttons wait for the finger, as their pages differ in height. A tap on Details stops a coasting ruler where it is, as a touch on any scrolling view
  does, so the card opens at once (`stopRuler`; its own `rulerStopRevision`, since the ruler's scroll frames hand the
  interaction revision straight back). Dragging teaches the rest, so no hint text is
  shown.
  While browsing, the shelf hides only when the history is under three hours, so the drawer keeps one height:
  folding it once the ruler showed all history moved every control beneath it by 52 points, away from the
  finger that had just tapped All. It folds or unfolds only after gestures, settles, flights and momentum end: the container asks through `onShelf`, `rulerShelfShown` changes the
  SwiftUI height from 106 to 158 points and the drawer's content measurement springs. Never under a finger.
  The layout changes at once; the picture follows the drawer. For that one resize the drawer rides its content
  on its bottom edge (`anchorResizeToBottom`: the host is offset by the height still to travel, per frame in
  UIKit), so the ruler and every row below it hold still on screen. The crumbs give the reported offset back
  and stay with the drawer's top, the panel's top edge follows on a 0.2-second curve fitted to the drawer's spring, and the shelf fades in or out of the gap. Reduce Motion, a closed drawer and scrolling
  content place everything at once.
  The ruler sits on a flat card like Details and Recent Trips, not glass on glass: the drawer is the one glass
  layer. Never make it interactive glass, which follows touches across the whole window and took presses from
  menus open above it. Cached
  `HistoryLandmarks` point-index metadata builds on a utility queue, coalescing new
  points to at most once per 30 seconds and promptly rebuilding for snapshots, expiry,
  retention, Wi-Fi Places, calendar or locale changes. A reload that both expires and appends
  rebuilds once, after appending; opening Go To starts any pending build at once. Generation checks discard stale
  builds; pending builds retain the previous landmarks with indices clamped to current points.
  Minute marks use time-zone arithmetic and visible labels format through a bounded cache.
  Stop navigation and Go To share the existing `ReplayTimeline` stays.
  UIKit draws only visible landmarks alongside the bars, including during scale easing.
  Local-midnight dividers and weekday labels outrank stop labels, which outrank no-data labels, then time
  labels; time marks coarsen through 1/5/15 minutes, 1 hour and 6 hours to keep at least
  60 points between labels. No top-lane label draws cut by an edge: a day, month or year label whose mark has
  just passed the left edge holds there until it scrolls out, and any other label that does not fit is left out.
  A day cell or stop capsule cut by an edge keeps its name inside its visible part, or shows none.
  Stop capsules use the nearest Wi-Fi Place within
  `GLWifiPlaceMatchDistance` of the stay center, then a confirmed Dawarich visit overlapping in time
  and within that distance, otherwise gray `mappin` and a duration. Suggested/declined visits and masked
  coordinates never supply names. Place IDs join the refreshed catalog; symbols use the Wi-Fi name rules.
  Blend spaces fixes evenly through five minutes per bar and at Every point. Coarser scales use cumulative
  interval^w widths, normalized to the point count: w = smoothstep(clamp(log(seconds per bar / 300) / log(288))).
  Eleven prefix sums (w = 0, 0.1, …, 1) build with landmarks off the main thread; gestures interpolate
  cached neighbours, with inverse lookup for scrolling, holds, labels and camera windows. Publish completed
  caches after ruler interaction ends so they cannot reset momentum. For sparse history
  averaging over five minutes per point, a smoothstep over the first 1–2 points/bar opens w from zero so
  Every point stays literal. Silences get the same time share as other intervals; retain every point.
  Stops are capsules at every level. At the points level the capsule (symbol, Wi-Fi Place or Dawarich visit
  name, else "Stop · duration") sits in the label lane, centered on the stop even when its fixes are narrower
  than the text and keeping only its symbol in a capsule where capsules collide; a 3-point band under the
  plain ticks marks the span, widened from 6 points at 5 minutes to 22 from an hour but only halfway toward a
  neighbor. At the stops level 28-point capsules at least 24 wide sit on a blue line without overlapping; a name stays
  on screen while the capsule's visible part has room, so a stay that began before the ruler's left edge is still
  named; with less room the symbol alone sits inside the visible part, never cut by the edge.
  Back-to-back stops at the same Wi-Fi Place, or touching unnamed ones, less than Coverage's gap apart show as
  one. A silence of at least Coverage's 10-minute gap between stored fixes outside a stop gets a red band and a
  red "No data" label with its length, including at fine scales; a stop explains its own silences, since a
  phone that logs only when it moves goes quiet while parked. A green dot and "Started <time, or date>" mark
  the first stored fix while it is on screen. Day cells show the weekday letter and date, a distance bar
  scaled by square root to the visible maximum (floor 20 km), up to four visited place colors, the night
  place's color along the bottom (the stop holding 3 AM), red for a No data day and a dashed outline when not
  downloaded; month cells the name, distance (floor 80 km), a trip chip and the nights band; year cells the
  year, distance and trip count with the nights band and a "moved" mark where the night place changes and the
  new one holds most of two weeks. Trips are the Trip tab's `TripLog` summaries. Cells, distances and night
  places build with the landmarks off the main thread from a corrected-distance prefix; nothing is computed
  per frame from points. With no points the ruler draws faint ticks and "No history yet" without a needle,
  and the crumb reads Today. Keep every stored point.
  The buttons beside Play jump to the previous/next arrival or departure through the
  existing selection path; disable at the ends and name the target for VoiceOver.
  The time beneath the ruler opens the native Go To sheet while browsing; Live keeps
  its plain label. Go To is a glass Settings sheet with medium/large detents and a month calendar,
  bounded by the first history day and today. Distance dots mark days; today and the viewed day are distinct.
  `HistoryDaySummaryProvider` supplies cached totals; phone totals build with landmarks from the shared
  journey distances. Not downloaded days stay selectable, with dashed rings and Go disabled until loaded.
  Picking a day shows its existing stops/movements newest first, with the Viewing badge; a row jumps to
  its start and dismisses. Exact Date and Time expands native pickers; Go selects the nearest stored point.
  Cancel and Go stay native. Day targets are at least 44 points; accessibility text sizes use a date list.
  Pinching the history ruler changes a scale retained across tabs, playback and pinches at
  Live, without defaults; returning to Live from history resets it to every point. Spread for fewer points per bar;
  pinch together for more. Use every 1–2–5 step from one point per bar through the
  step that rounds up to cover loaded history in one ruler width, or 48 time ticks
  before points load. Clamp when the ladder shrinks. Pinches continuously divide the
  displayed points per bar by finger scale, with light log-space rubber banding at
  the ends. Keep the needle and selection anchored, including at Live. Crossfade
  neighboring ladder bars at the continuous density, drawing shared ticks once.
  Release projects velocity by 0.12 seconds, at most one extra step, then settles in
  log space over 0.22 seconds before committing once. Pinches and settles have no
  haptics; a new pinch takes over the displayed scale, while other interactions
  finish the settle first. The pinch bubble names the nearest step without animation.
  Bar spacing (12–18), heights, width and bottom grow with log(points per bar) / log(coarsest),
  with zero coarseness for a one-step ladder. Evaluate geometry continuously in UIKit;
  menu and VoiceOver changes commit immediately and ease density over 0.22 seconds.
  Reduce Motion jumps to the settled scale. One-finger scrolling and momentum use
  the committed scale; ticks move with the finger 1:1. A 0.35-second hold scrubs at
  that scale; vertical travel does nothing. Hold and pinch are exclusive; the scroll pan takes one touch.
  Stop held motion on release and cancel interactions when the tab, scene or ruler
  interaction revision changes. Hold and pinch show a Liquid Glass time/scale bubble
  with primary text (blur material before iOS 26), centered eight points above the
  drawer's `wherewolf.panel.sheet` view and below the top safe area; fall back to
  above the ruler if absent. The capsule, bubble and menu derive a bar's time from the history's average
  time per point, oldest to newest fix, so they change only with the scale (≈, since a bar on a drive is
  shorter and one across a stop longer), or from retention time before points load. Remove the window
  bubble on release or cancellation without changing drawer height. The normalized Blend axis keeps that
  average estimate; at pure time it is exact between stored fixes. Reaching Live clamps at zero
  without ending a drag or hold; return to Live when the finger lifts there, or as soon as
  momentum aimed at the Live edge arrives, stopping there without its bounce. Momentum and
  bounces settle on whole pixels, so an end within a pixel of the Live edge counts as Live.
  The Live button flies the ruler back over 0.45 seconds, easing out at the scale it shows, then eases the
  scale to every point. A drag, pinch or hold during the flight keeps the ruler where it is and gives the
  model back the scale it shows. Reduce Motion jumps.
  The Live chip (not a drag or fling to the Live edge) first rolls up to Live when the stretch reads well
  (`ReplayRollUp`): Reduce Motion and VoiceOver off, at least two fixes and 50 m of corrected distance from the
  needle to the newest fix, all of them the phone's own (at or after a Dawarich ruler's `phoneStart`), no route
  break or flight among them, no silence of Coverage's ten minutes that ends over a kilometer away, and the
  stretch with the live location fitting the clear map area within 40 km. Otherwise Live returns as above.
  The replay overview flies along `MapFlight` to fit the stretch and the live location, the marker waiting at the
  needle; once landed the map needs `mapViewDidFinishRenderingMap` fully rendered, for a render begun since or
  under way at landing, within 0.6 seconds, or Live returns as above. The marker then runs the fixes over 1–2
  seconds (with the square root of distance, eased in and out), progress counting fixes and corrected distance
  equally, so it never stalls through a stop and the ruler never jumps. Frames take playback's path
  (`ReplayPoseChannel`, the ruler following them) with the camera held; reloads and publications that keep the
  points wait for the roll. The marker then shrinks into the live dot over 0.3 seconds, the reverse of an opened
  trip's growth, and the normal Live return follows. A ruler touch, scale change or map gesture stops the roll
  where the marker is, still browsing; Live again lands at once; leaving the tab or scene, or a publication that
  changes the points, gives way to the normal Live return. No haptics.
  Only held scrubbing coarser than one point per bar snaps within six screen points
  of a stop boundary. Hold the exact index until the finger moves over ten points,
  then rebase at the current finger without a jump. Give each snap a selection haptic;
  its bubble adds the colored stop symbol and arrival/departure event above the scale.
  Ordinary drags, inertia and pinches never snap. The 28-point row under the ruler
  keeps a blue dot and Live at Live, and while browsing the time, a scale chip that drops "per bar" before a
  chip is squeezed, and a blue Live chip. The time chip
  leaves out the year while it is the current one. The chips share `DrawerChip` in `GlassStyle.swift`:
  24-point capsules whose targets reach 44 points, at most 4 into the ruler and the rest into the padding below.
  The scale chip opens a native Menu headed One bar covers: Every point,
  1 minute, 5 minutes, 15 minutes, 1 hour, 6 hours, 1 day, 1 week and 1 month where the ladder reaches them,
  and Whole history. Frame fits and menu choices may use a continuous scale between detents. A duration sets
  the scale at which one bar covers it by the chip's estimate, a duration finer than a point joining Every
  point, so the chip then reads what the menu named; snapping to the nearest step read 1 hour as 44 minutes or
  1.4 hours. Drop later entries that share a detent with an earlier one and check the nearest entry. Menu changes
  anchor the needle; the chip stays usable while the ruler moves, and a choice made during a drag or coast stops the ruler where it is first. VoiceOver's
  value names a containing stop and its arrival and the level shown; keep its
  one-point increment/decrement, add Finer Scale, Coarser Scale and the crumbs' fit actions, and
  announce scale changes. Crumbs are buttons; capsules and cells are fit elements like day labels. Hold and pinch use cached payloads; release loads the
  final selection once. Retain every stored route point.
  A Tracker replay hold or pinch recaptures a manually moved camera, preserving
  overview mode. Tracker point following uses the persistent ruler scale at Live and during
  browsing, scrubbing, momentum and playback, with heading mode on or off. One point per
  bar uses that mode's saved follow distance D0; coarser detents fit the route within ±(2 + (half the visible bars − 2) × coarseness²)
  bars of the blended axis around the needle into the overview's clear map area, never closer than D0, so mid
  detents stay close and only the coarsest fit the whole visible ruler. Compute the
  box when scale zoom starts, the scale changes or the needle moves greater than
  half a window, never per frame. At Live the window ends at the newest loaded point and
  includes the displayed live coordinate, anchored in the same clear area. Cache loaded
  coordinates only when history reloads; draw no route at Live. Refit when new points
  move the newest end more than half a window, not on live fixes. With no points keep D0.
  Live motion and heading still own centering and rotation; scale changes only distance.
  Pinches and settles send continuous scale through
  a non-observed UIKit channel; interpolate neighboring step distances in log space,
  fitting each step once per anchored gesture. Menu and VoiceOver changes ease map
  zoom in log space over 0.3 seconds. Release and gesture cancellation retain it.
  Keep `rulerZoom` separate from gesture-only `rulerHold`, payload gating and interaction
  deferrals. Do not write the saved follow distance or outer SwiftUI camera while
  scale zoom applies; sync once when it ends. Every point returns to D0 with the
  pinch settle or the existing discrete camera transition. Leaving Tracker or the
  active scene restores D0 immediately; returning reapplies scale zoom without
  animation. A freed camera and overview ignore the scale; resuming point following
  uses its own D0 for the fit. Live captures D0 before scale zoom starts and preserves it
  through camera release and history; following again flies to the current Live fit.
  Leaving history at a coarse scale lands at the live zoom from before history, also after a
  freed replay camera; with every point it keeps the replay zoom. Re-entering history uses
  replay's own D0. Zoom buttons keep following until the next refit takes back the zoom.
  The Trip map ignores the ruler. Respect Reduce Motion.
  The Trip tab's Trip Settings sheet uses `ExpandingSheetBackgroundView`: glass beneath a grouped
  Settings background that eases with the sheet's visible height. Row cards use
  `settingsRowBackground()`: in the glass sheet they ease from a translucent fill to the
  secondary grouped color on the background's own UIKit frames, without SwiftUI updates. `SettingsFormStyle` clears Form and navigation
  backgrounds only inside the glass sheet; regular Settings navigation retains
  its native grouped Form. Screens the sheet pushes (Trip Modes, Live Activities), and Tracking & Accuracy
  with its Advanced page for the setup guide, use both modifiers. Stop frame updates when settled, detached or
  backgrounded. Respect Reduce Transparency and dark appearance.
  The speed readout slides only changed digits between readings, including during replay;
  unchanged places stay still. A carry or digit-count change remains one coherent reading.
  Higher speeds enter from above; lower speeds enter from below. Finish each 100 ms
  slide and hold for 30 ms, keeping only the latest pending value.
  Respect Reduce Motion and do not interpolate intermediate speed values.
  Ruler scrubbing keeps selection, payload and the needle exact; a separate display-link-driven
  route position smooths only the map with a short critically damped response. Map-only pose frames
  do not move the ruler. The coordinate and trail split travel together along the recorded segments,
  never across missing server geometry. Navigation, inactive consumers and Reduce Motion cancel the
  smoothing; normal release settles exactly within 350 ms. Playback keeps its existing frame channel.
  `-WhereWolfHistoryPreview phone -WhereWolfMotionTour scrub` measures uneven scrub input on the
  offline native map fixture without accessing services or changing stored history.
  The `shelf` tour measures forward/backward shelf arrows across the fixture's sparse evening route, then a
  shelf scrub, a fold and an unfold.
  Shared glass helpers, drawer header/card styles, and
  settings icons live in `GlassStyle.swift`. `TipJarView` presents SoPat712's five existing
  one-time in-app tips through StoreKit 2 (the monthly and yearly ones are retired; their renewals still
  finish), with a bottom recipient selector. The app is iPhone-only. Aaronpk's
  one-time donation links appear only for the US App Store storefront; other
  storefronts show his credit and GitHub link. `TipDonation` validates amounts
  and builds the three payment URLs. The app has no main storyboard; the launch
  storyboard remains.
- **Settings** is a native Form root: Setup Guide; Tracking (on/off, Usage Preset, Restore Recommended
  Settings); Destination (`EndpointView`: Save Locations To, iCloud file organization, server fields, Dawarich recognition,
  Scan QR Code and Test Connection,
  with a root value of Server, iCloud Drive or Not Set) and Permissions (location, Precise Location,
  Motion & Fitness, notification and Health request status, Open iOS Settings); Recording (Tracking
  & Accuracy, whose Advanced page holds the engine, motion assist and adaptive tracking; Trips, the
  Trip tab sheet's `TripSettingsView`; Wi-Fi Places); Sending (What to Send, When to Send, Queue);
  Background (Live Activities; Background Reliability); Your Data (History & Replay, Apple Health
  while HealthKit is available or export is on, Backup & Sync); Notifications; Troubleshooting
  (Coverage, Location Log, Diagnostics) and Support. Each setting has one editable row: Trips shows
  the shared Max Saved-Point Error and Resume After Moving read-only, and Tracking & Accuracy shows
  Resume After Moving while normal or trip pausing is on; Trips links to Live Activities for its
  activity switch. `SettingsDestination` routes `.stationary` to Tracking & Accuracy and `.server`
  to Destination. Section ⓘ topics live in `SettingsHelpView`; footers stay about one line and
  longer explanations belong in the topic. Each `SettingExplanation` is a title, a one-sentence
  summary, then short bullets: pros (green `plus.circle.fill`), cons (orange `minus.circle.fill`)
  and notes (gray dot), with an optional source link. Option lists get one entry per option in
  picker order. Keep bullets to a few words and caveats compressed, not dropped. Keep the
  `wherewolf.settings.setup`, `.backup` and `.coverage` rows on the root for the UI audits.
  Option lists follow an axis, never tag order. Presets (`UsagePreset.values`, mirrored by
  `WatchStatus.presets`) run Driving, High Resolution, Walking / Running, Everyday Detailed,
  Balanced, Low Power, most accurate and power-hungry first, after Custom in Settings. Accuracy
  reads Navigation, Best, Custom; Update Mode Standard, Both, Significant, Off; Activity Type Other,
  then Fitness, Automotive, Navigation, Boat, Airborne; Logging Mode All Data, OwnTracks, Only
  Latest; Island appearance Status, Minimal, Blank (then Off in onboarding); Wi-Fi Place colors
  follow the spectrum, gray last. Durations, counts and rates ascend.
- **`GLManagerBridge`** (`@Observable`) is the only bridge: views read live
  status from it and write settings through it so GLManager side effects run.
- **Settings portability**: Backup & Sync uses native Forms. `SettingsSchema` is the
  allowlist for JSON and optional, default-off iCloud sync. Export includes schema/app
  versions and optionally the URL, token and custom headers; warn about credentials.
  Import validates the whole file, previews changes and requires confirmation. Never
  restore tracking on/off, permissions, active trips or device state. Import waits for
  a trip to end; sync defers incoming changes during trips. Apply through the bridge
  and GLManager's batch so acquisition and HTTP reconfigure once, without permission
  prompts. Merge per key by modification time, breaking ties by writer ID. The URL,
  token and headers never enter ubiquitous key-value storage; sync them through a
  synchronizable Keychain item. URL/token stay in a local Keychain item when sync is
  off; migrate old defaults only after a successful save. Device ID is backup-only.
- **Dawarich and QR setup**: a saved upload URL ending in `/api/v1/overland/batches` or `/api/v1/owntracks/points`
  (any path prefix; key from `api_key`, else the access token) gets one replaceable 15-second
  `GET /api/v1/health` with `Authorization: Bearer` and the custom headers, after saves and when Destination or the
  guide's server sheet appears. Dawarich answers with `X-Dawarich-Response` ("authenticated" for a valid key) and
  `X-Dawarich-Version`; only the server WhereWolf sends to counts, so iCloud Drive as the destination turns history
  and Insights off even with an address saved. After authenticated health, `/api/v1/users/me` supplies the account email in memory only.
  `DawarichStatusRow` shows the server and known account, and other servers get no row. The probe sends no location.
  Changed endpoints, keys or custom headers invalidate recognition, including Backup & Sync changes. The root probes
  on launch and after those invalidations; Insights uses the same authenticated status.
  It touches no queue, history or send statistics. Scan QR Code (VisionKit, shown only where supported) reads Dawarich's
  account JSON `{"server_url", "api_key"}`, setup links through `ServerSetup.parse` and plain endpoints. A framed camera
  tightens, pulses and draws a check on recognition (Dawarich adds an original SF Symbol/text badge), then turns off
  before a glass review card shows the host/prefix, format and key presence. Dawarich checks use the scanned values;
  Use This Server saves through the form's existing path, while Scan Again remounts the camera. Reduce Motion uses a quick fade. Camera access is asked only on tap;
  frames are never stored; changing servers confirms queued counts/dates (imports separately) before saving.
- **Dawarich reads**: `DawarichServer.request`, `DawarichVersion` and `DawarichTransport` share
  authenticated GET construction, session policy and sanitized errors. History keeps its 1.20–1.x
  stable-release gate, two-request limit, coalescing, cancellation and Retry-After; Insights keeps
  per-endpoint capability probes and saved-data fallback. Insights refuses redirects;
  history permits only the configured origin/path prefix. No request logs contain private data.
- **Dawarich history**: `ServerHistoryStore` ranks requests by visible resolution, then needle distance.
  Fine views fetch a central hour, then alternating 2-hour/6-hour/day windows, biased toward travel.
  Resolution follows the ruler's Mix level: raw points at the points and stops levels, summaries and
  tracks at day cells, only the day index at month and year cells; a pinch's displayed scale guides demand
  before it commits. Day views fetch exact
  `/maps/statistics` summaries and masked `/tracks`; month/year views and calendar months only summaries.
  Visible ruler/calendar scopes precede today's backward index fill. Requests wait while the app is in the
  background (it stays awake there to record), and resume in the foreground; cached days still hydrate. Settled day views prefetch only the
  needle's central hour; month/year views never prefetch raw points. `/tracks` has full, untimed geometry,
  so it is not used as a cheap year-scale substitute. Raw points keep the full payload (replay reads accuracy,
  altitude and battery, which `slim=true` omits) in fixed 1,000-point
  pages (the server permits 10,000); integral half-open windows map to inclusive end-minus-one-second bounds.
  Dawarich's `velocity` is already meters per second; never divide it by 3.6. Existing cached payloads
  recover speed from their retained raw velocity so older misconverted metadata corrects without a purge.
  Details uses the speedometer's mph/km/h preference and shows the selected timestamp without a loaded-point
  ordinal or a misleading "Last logged point" heading.
  Each page commits and publishes partial coverage; scale/needle changes cancel obsolete work and retain
  useful page checkpoints. Protected, backup-excluded `ServerHistoryCache` merges IDs and windows across
  90 most recently viewed partial/complete days; only whole-local-day coverage marks a day complete.
  Summaries and first date persist; identity includes credentials, headers and timezone.
  Phone/queued timestamps win; imported Health routes never enter replay queue reads.
  Queue replay reads cache committed revisions and release the database lock between bounded chunks.
  Sparse ruler positions never index route geometry: `ServerHistoryRuler.sourcePositions` maps
  real fixes for camera windows and playback. Window publications coalesce before utility projection and
  publish after interaction/playback, preserving needle time and seconds per bar; year/month labels outrank days.
  Missing windows keep time anchors and break route geometry; missing days show
  Loading/Not downloaded, never phone No data. A day's server visits stay on the ruler as its stops until its
  downloaded windows cover them, and only then give way to the stays found in its points: the first pages hold a
  few hours, and replacing every visit with them emptied the day's stops until the last page. A day reads Loading from the moment a points-level demand wants it,
  not from its first page, and Not downloaded again while a failed request waits out its retry. Day-scale playback drops to Every point.
  When playback or a scrub at point detail outruns the download, the model keeps the last fix shown by its time
  (`holdPose`, `awaitingHistory`): the marker stays there breathing, a Core Animation opacity pulse (dimmed under
  Reduce Motion), the camera keeps its center and the needle stays in the stretch still loading. Arriving points
  resume the marker and any pending play. Dropping the pose removed the marker and moved the map.
  History that arrives under a needle with no marker, or a waiting one, also moves the camera to the marker: it used
  to stay put until the ruler was nudged. A publication under a placed marker still leaves the camera alone.
  At rest and moving forward, equal-distance windows and days after the needle load before those behind it;
  only a backward scrub prefers the past.
  Each arriving page changes the snapshot, and a long history takes longer to project than a page takes to arrive:
  a projection in flight finishes and publishes, and one more runs for the newest snapshot (`queuedServerRebuild`).
  Restarting it per page showed nothing until the download stopped. Results that arrive during playback are held
  back from it; when playback reaches the edge of the history it has, it publishes the held result and resumes.
  `-WhereWolfHistoryPreview dawarich -WhereWolfHistoryPreviewLatency SECONDS` delivers the last 120 invented days
  window by window at that pace, with `-WhereWolfHistoryPreviewOpen loading|loadplay` opening a day still to
  arrive; `live` stays at Live and `leave` goes to history three seconds later.
  At most two arriving days nearest the needle draw from their start over 0.8 seconds, then hand off after MapKit
  confirms a render begun after installation; other days appear natively. Camera motion finishes arrivals immediately.
  Loading bars fade in over 0.22 seconds; Reduce Motion appears immediately. Publication preserves the needle and camera:
  only explicit navigation fits newly arrived geometry.
  `CombinedHistoryDaySummaryProvider` gives Go To phone totals inside its window and server totals
  outside, including unknown days. Calendar month/day and navigation requests have separate scopes;
  `HistoryNavigationRequest` waits for needle coverage or the requested summaries/tracks, and cancels on manual navigation.
  At day scale, complete server points share `ReplayDayRouteCache`; partial/unloaded days keep masked `/tracks`
  with separate spans, simplified off-main after settling. Transient track geometry is bounded to
  250,000 vertices and cleared with server history. Cross-midnight tracks lack vertex times and wait
  for complete day points. Camera frame bounds include these tracks without creating route points.
  Every point through five minutes keeps literal spacing; no frame starts requests or rebuilds.
  `ServerHistoryNames` reads masked visits for requested point/stop detail and places once per refresh,
  through the same two-request client. The masked timeline supplies overnight arrival times for `/visits`' start-only
  filter; lookback is capped at 31 days, with longer visits using visible timeline metadata. Names share the protected
  history cache (90 visit days), source invalidation and Clear. Landmark-only publication preserves axis, needle and
  geometry after interaction/playback; no visit/place writes reach the server.
  Flights (Dawarich 1.25+, `GET /api/v1/flights`, masked) are read whole once per refresh after places, through the
  same client; 404/405/410 means no flights. `ServerHistoryCache` keeps the decoded list (no seats) under `flights`,
  exempt from eviction like places, and `DawarichStopNames.flights` publishes only flights with both times; date-only
  flights wait. A silence of Coverage's gap is a flight's when the flight covers more than half of it or the gap lies
  within the flight padded by an hour each side (`HistoryFlightMatcher`): the ruler draws it blue with an airplane and
  "AAA → BBB · 19h" (IATA codes from a bundled table of OurAirports' scheduled airports, since Dawarich
  passes AirTrail's ICAO ones; unknown codes stay ICAO), the shelf dashes it blue under an airplane and the route where it fits, VoiceOver names the flight and a day whose only silences are flights is
  not red. Before the phone's history only such flight silences between two downloaded fixes show. The map draws each
  flight whose window meets the replay route's span and the shelf's interval as its own overlay beneath the route:
  `MKGeodesicPolyline` between two airports, `MKPolyline` through a recorded track, dashed 6/5 blue at 2.5 points.
  A flight's silence joins the route's breaks beside windows still to load, kept apart as `flightEdges` (a window
  still to load wins): the line stays broken across both, since a straight line through the air crossed the arc.
  Windows still to load have no geometry, so a scrub stops at the fix before them and playback and scrub smoothing
  jump them. Across a flight the marker flies the great circle between its two fixes at the edge's time fraction
  (`ReplayCoordinate.slerped`), its arrow on the arc's tangent: a scrub shows exact arc positions, smoothing glides
  along the arc, and playback gives the edge 3 seconds at 1× (`ReplayPacing.flightDuration`), scaled by rate.
  While the camera follows the marker, taking off flies along `MapFlight` to fit the arc in the replay clear area
  and holds that framing in the air (`ReplayFlightFraming`); landing, or leaving the edge either way, flies back to
  the follow distance at the marker. One transition in and one out, each retargeting from the camera's current
  geometry, so a fast scrub through never stacks them. A freed camera or the overview stays as left, a finger on
  the map pauses the move, a zoom button keeps the rest of that flight on the marker, the compass turns the framing
  north, and Reduce Motion jumps. Fixes inside a flight stay on the route; other camera fits ignore the arc.
  MapKit has no tile prefetch, so `ReplayTileWarmer` renders small `MKMapSnapshotter` snapshots (the map's own type
  and appearance, on a utility queue) of the arc at its fit's scale and of both fixes at the follow distance: once
  per flight per launch, at most two at a time, when a flight's fixes come within the ruler's visible stretch or it
  departs within three hours ahead of playback. Hiding the Tracker cancels them; the offline preview skips them.
  Non-App Store builds log (`FlightTiles`, no coordinates) each snapshot's time and the time from a framing
  transition landing to MapKit's next fully rendered map, with the tiles' state; `-WhereWolfFlightTileWarmupOff YES`
  turns warming off to compare. `-WhereWolfHistoryPreviewFlight` adds an invented day trip by air to the `dawarich`
  preview.
- **Insights**: Dawarich's Insights page built from this app's parts. The surfaces and data colors are
  Dawarich's own theme tokens (`InsightsPalette`: its `dawarich` and `dawarich-dark` page, card and line
  neutrals, blue primary, teal for a gain, its twelve month colors and fourteen country colors, the deeper
  ones lifted toward white in dark appearance); type, controls and navigation stay the system's. Cards are
  flat, 12-point continuous corners, each section's heading inside its card as Dawarich sets it, with inner
  tiles in the page color held by a hairline. From the top: a row of glass capsule year buttons (Dawarich's
  period buttons); the year's distance in SF Rounded with its change from the year before (tap opens the
  digest) over three stat tiles (active days with the longest streak, countries, cities, each with its
  change); the activity calendar; Months; Countries; Places; Highlights; Photos (newest six); Digest; Every
  year (`/stats` yearly totals; a bar switches the year). See All pushes native lists.
  The activity calendar is Dawarich's: a cell a day from `dailyData`, in the color of that day's residency
  country (blue without one), at 0.32, 0.5, 0.72 or full strength by quartile of the year's active days,
  drawn in one `Canvas` per half-year block so a phone's cells are about 10 points and can be tapped. A tap
  names the day and its distance with Show in Tracker; otherwise the footer reads active days, longest and
  current streak. When text outgrows the card, month names thin to every second, then every third month,
  so they never run together; the Less/More legend moves under the heading, the footer stacks one figure a
  row, and at accessibility sizes the distance card's comparison wraps in full. Months are Dawarich's month cards: a season symbol in the month's color, the distance and
  a 4-point bar for its share of the longest month; a card opens that month in the Tracker and a month
  without data is a dashed tile. Countries are its residency ribbon, a lane a country with each stay as a
  segment of the year over a month axis, falling back to a day meter without periods. Places are ranked rows
  with a filled rank, time and visits; Highlights (biggest month, new this year, new home, most time at,
  longest streak; each hides without its data) are rows that open their moment. `Snapshot.prepare()` builds
  the calendar and ribbons with the rest, off the main thread.
  New this year and New home come from the digest's
  `firstTimeVisits`; New home is a new country with at least 90 residency days whose first period starts after
  January; the streak day comes from `dailyData` only when its run matches the reported length. Date-only
  targets keep their local calendar day. Cities remain reachable without country/residency responses; yearly
  totals contribute selectable years but never block missing-current-year fallback. Year bars scroll at 60-point
  minimum width. Months, days,
  countries, cities, places and visits open the Tracker through `HistoryNavigationRequest`. A photo opens
  `InsightsPhotoViewerController`, full screen over the list it was tapped in (the six shown, or the year in See
  All's order): `UIPageViewController` pages, each a zooming `UIScrollView` (pinch, double tap, pan), a tap hiding
  the bars, Close, the place, time and "n of N", and Show on Map. From iOS 18 it grows out of the thumbnail with
  UIKit's zoom transition, which owns the swipe-down dismissal unless the photo is zoomed or the drag is sideways;
  iOS 17 and Reduce Motion cross-dissolve, with a downward drag that moves the page and fades the backdrop.
  Dawarich serves one preview per photo, so pages decode the cached thumbnail bytes off the main thread through
  `InsightsPhotoLibrary`, which keeps five decoded images; the viewer adds no request. Videos show their still.
  Show on Map dismisses, then sends a request carrying the `HistoryPinnedPhoto`. Every Insights jump opens the
  drawer, after the bar handoff when it starts on a native page, so the ruler names the moment; while the
  model's `navigationPending` waits on that moment's history the map shows a "Loading this moment…" capsule,
  a quarter second late so phone history never flashes it. `HistoryPlaybackModel.pinnedPhoto`
  lasts through scrubbing and playback until Live, an opened trip, another navigation, the card's close button
  or Clear. While it is set, the Tracker map shows `MapPhotoCard` under the credit and Legal row: 92 points on its
  longer side, shaped 3:4 to 4:3 like the photo, ending 6 points short of the replay panel. The card reopens the
  viewer and is left out of camera fits. Photos never enter history, replay points or the queue. Each read
  publishes independently with a 15-second deadline, redacted placeholders and inline Retry; HTTP capability
  probes replace version floors. Unsupported/empty sections hide; an empty page explains the version and
  missing features. Cancellation settles every section; year/source changes reject late results. Prepared
  presentation snapshots reach SwiftUI: visits, photo grouping, place totals, country rows and highlights
  prepare on one coalescing utility worker. Merge endpoint responses into the latest raw source before
  suspending; source revisions and load generations reject intermediate and old-year preparations. View
  getters reuse prepared values. Keep network/cache work off the main actor and never rebuild streaks or
  sort entire response collections during body evaluation. Only existing
  digests are read. `DawarichInsightsCache` protects and excludes responses/thumbnails from backups and sync,
  with six-hour freshness and 32 MB/64 MB bounds. History & Replay has one Storage section with separate
  sizes and Clear rows for server history and Insights, each confirmed in an alert and on a row of its own (a
  Clear button beside the size made the whole row a button); neither affects the server or upload queue.
  Non-App Store `-WhereWolfInsightsPreview [loading|partial|nophotos|first|empty]` uses invented fixtures
  without requests or settings writes; `-WhereWolfInsightsPreviewPhoto N` opens the viewer on fixture photo N,
  drawn as the thumbnails' invented artwork, and `-WhereWolfInsightsPreviewDense` fills the calendar's
  remaining days. No per-frame effects: flat fills, one `Canvas` per calendar block, one Swift Charts
  BarMark in See All.
- **Connection test**: Settings → Destination and the guide's glass server sheet share one
  native section. Save edits through the bridge, then use a valid fix at most 30 seconds old
  or a separate one-shot location manager with a 15-second deadline. GLManager reuses
  the upload payload builders, URL templates, headers and authentication; GeoJSON
  marks `test: true`, OwnTracks stays plain. Send directly with a 15-second timeout,
  including on cellular. Never queue, acknowledge, archive, apply response settings,
  update trips or count send statistics. Show HTTP status, acknowledgement and a fix
  hint; disclose that the server receives a real current-location point.
- **Coverage**: native Form and Swift Charts use archive timestamps, current queue count
  and local send outcomes. A gap exceeds ten minutes between accepted fixes while
  recording is expected; paused spans (pauses, event-only modes, lost access), off spans (tracking
  stopped) and time before the state log began are separate. Gaps can also reflect reception or
  filters, not only system suspension. VoiceOver reads each timeline bar as one element whose value
  totals the window's states, then each gap at least a point wide as a button with its length and
  times; the other spans are hidden, since one element per span repeated "Recorded" and "Paused"
  dozens of times, mostly too narrow to see. The legend stacks when it outgrows one row.
  `TrackingTransitionLog` writes coordinate-free start/stop/pause/resume transitions
  and send categories on a serial queue with protected atomic writes and backup
  exclusion. Retain the history window, at most 2,000 transitions and 20,000 sends;
  preserve one state at the cutoff. Keep all location acquisition and storage active
  without a scene. Status reads use an already-created location manager and never
  initialize acquisition. Read timestamps without loading route geometry. Nothing uploads.
  Coverage links to no settings; a gap's detail names Background Reliability, Permissions and
  the Saved Points filters in plain text.
- **Route replay**: `RecentLocationHistory` archives each accepted upload record
  in a separate SQLite store, with a validated 24–168 hour retention window that
  defaults to 24 hours; a new install's first launch writes 168. `GLManager` calls it only after a successful queue commit;
  the archive never participates in queue deletion or HTTP. `HistoryPlaybackModel`
  owns only presentation state and stops its display link off the Tracker tab.
  Pacing, stays, status values and route directions live in `ReplayTimeline.swift`;
  camera transition, zoom, live-motion and heading math lives in `MapMotion.swift`.
  Replay speeds are relative to `ReplayTimeline`'s movement pacing, not recorded-time
  multipliers. Default to 1× and offer 0.25×, 0.5×, 1×, 2×, 5×, 10×, 25× and 50×.
  At 1×, a moving segment lasts `sqrt(distance × interval) / 18`, never slower than
  20 m/s on the map, bounded to 16 seconds. Time keeps a share of 1/300 of the interval,
  at most 2 seconds, because a phone that logs only when it moves leaves long silent gaps.
  Invalid intervals use 0.2 seconds. Map speed grows with the square root of real speed.
  A stay is at least 5 minutes of fixes that all fit in one box 60 m across. It holds for
  1.25–3 seconds at 1×, longer for a longer stay, and at least 1 second at any rate, so
  time in one place stays visible. Playback does not follow the route inside a stay: the pose glides between
  its end points and its route directions hold, so wandering fixes do not shake the pin or
  camera. Do not widen this until it can hide real movement. The box must not drift, and
  any fix outside it ends the stay, since nothing distinguishes a stray fix from a trip
  that turned around. Trim a stay to end before movement begins, stopping at a silence of
  over 60 seconds. A silence of at least 5 minutes followed by a fix 60–100 m away ends the stay at that fix,
  because a phone that logs only when it moves goes quiet while parked and wakes wherever its owner
  got moving again, such as the car across the lot. Outside stays the marker visits every fix; segments of at most 25 m with
  a net speed under 0.5 m/s over ±30 seconds pace as stationary. Scrubbing still shows
  exact points. Retain every point, and retain fractional progress across speed changes
  and pause/resume. Keep the chosen zoom. Original timestamps and recorded speed values remain unchanged.
  `ReplayStatusOverlay` shares the speedometer's row during replay, with the same top,
  height and corner radius, stops short of the Legal link and never takes touches. It shows the activity, time,
  altitude and distance since the last stop, updating per point rather than per frame. That distance leaves out
  wandering that paces as stationary, and a fix over 100 m out and straight back at over three times the
  speed on either side, which counts as the direct distance across it.
  Keep its width steady, and stack readings that do not fit instead of truncating them. Recorded motion outranks speed inference,
  except that flying speeds win. Cached Go To movement rows use inferred activity
  because recorded motion lives in payloads; snapshot loads read only point metadata. A row is named
  after the activity that covered the most corrected distance, and is a flight only once flying covers
  a quarter, so a stray fix far off a drive cannot name it a flight.
  `ReplayTimeline` shares corrected cumulative distance with those rows.
  Hide altitude when vertical accuracy is negative. Nearby
  payloads use a bounded prefetch cache and coalesced reads; a ruler hold or pinch
  shows only cached payloads and starts no reads, including from in-flight completions.
  On release, load around the final selection once. Normal drags and playback keep
  prefetching. Format JSON only for inspection. Cache the complete route through
  every stored point, without sampling. Publish replay position and coordinate together in one `ReplayPose`.
  Playback frames reach the map and the ruler through `ReplayPoseChannel`, each taking its usual update path
  with the new pose; SwiftUI hears of a frame only when its point or the ruler's minute changes, or playback
  stops. Re-rendering the root on every frame took most of each frame's main-thread time.
  `ReplayRoutePresentation` retains every vertex; below one day per ruler bar it draws every point as before.
  At a day per bar and above, `ReplayDayRouteCache` simplifies local days on a utility queue to about one screen
  point, cached by day and zoom bucket; loaded days override optional `ReplayDayTracks`. A padded, quantized viewport
  culls paths outside it; connected spans merge before native polylines are built off-main. Raise tolerance under
  pressure, but every path crossing the viewport keeps at least its endpoints: the 3,584-vertex coarse budget bounds
  simplification, never what is shown, so thousands of disconnected jumps overshoot it rather than vanish. Within it,
  both installed coarse variants and the active foreground section stay below 16,384 vertices; the exact opened-trip
  red is separate. Reuse identical polylines across buckets. Coalesce utility work and install only
  after the ruler and camera settle; invalidate changed/expired days on reload. A new needle outside retained paths refocuses
  the budget within the same day; real gaps do not rebuild. Stored points and camera fits stay complete.
  `ReplayRouteDisplay` retains outgoing overlays until a render begun after the replacement's installation,
  then exchanges the layers and overlays in one transaction. Shared overlays carry their confirmed/in-flight render state
  between variants. Camera fits still use the complete route.
  Draw every route line with a
  plain `MKPolylineRenderer`, the only renderer MapKit draws as vector geometry at
  a constant screen width. Path renderer subclasses become bitmap tiles that stretch
  between zoom levels, so do not use them for routes.
  Dots show only the route ahead, and none may exist at or behind the marker: logged points
  can be over 100 m apart, and the blue tail floats above the map, so anything beneath it
  shows when the two briefly disagree. Each section has its own dotted line, drawn backward
  so the dash pattern stays put. Foreground `ReplayTrailLayer`s draw the whole active
  section, split at the marker's exact pose, with dots beneath blue in the marker's
  transaction. The other sections use MapKit overlays, which are
  bounded to 1,024 segments and, at fine detail, 100,000 map points of length; isolate long jumps.
  The coarse length cap is the larger of 100,000 map points and 4,096 tolerance units, with round caps at shared endpoints.
  A short shared tail preserves joins. Marker movement changes overlays only when
  crossing a section boundary. At fine detail with the camera still, layers cover newly installed overlays until a fully rendered
  map callback from a render begun after their addition, or a two-second deadline. During any gesture or camera animation,
  only the active section is projected; arrival, coverage and opened-trip foreground layers leave their lines to native overlays.
  Defer coarse swaps and history publications through gesture deceleration, mapping the installed split and trip bounds by
  timestamp until the new indices install, then use the existing render-confirmed handoff.
  Explicit replay navigation installs its target route before following or fitting it once map contact ends,
  including an overview requested while the previous pan is settling.
  Add and remove section overlays instead of changing `strokeColor`, which can take
  over a second to appear. End the foreground tail at the marker's exact pose
  coordinate. Never use `strokeEnd` percentages for replay progress.
  Blue, including trip and imported workout routes,
  is 2.5 points wide; an opened trip's red is 4; future dots are 1.25, with
  round caps. Layers cull offscreen sections and share a validated Mercator-to-screen
  homography, including pitch, with per-point MapKit conversion when the fit fails.
  Keep their projection within half a point of MapKit, cache unchanged projections
  and hide the layers offscreen. Retain the complete cached route beneath them.
  Replay uses
  Apple's `MKMarkerAnnotationView`, without an entrance animation. Rotate only
  its arrow glyph along the active route segment, using the current map projection
  so it follows camera rotation and pitch. Ease the geographic heading through
  corners over the shortest arc, preserving angular velocity when retargeted.
  Apply the current camera projection after smoothing so rotating the map does
  not make the arrow lag. Stop the heading display link when settled or hidden,
  and respect Reduce Motion. Cache segment directions, retain the
  previous direction at stationary fixes, and show a neutral dot if no direction
  exists. A native `CAShapeLayer` projects its pale blue accuracy area beneath the marker, centered on
  the same interpolated coordinate. The radius uses recorded horizontal accuracy in meters, blending
  neighboring values during playback; omit it when accuracy is unavailable.
  Hide the live-location dot in replay.
  Project the native pin after camera updates and MapKit layout, preserving its
  `centerOffset`, so deferred annotation positioning does not trail playback.
  Native camera follow uses that same pose, without waiting for the outer camera
  binding to catch up.
  Reload the route presentation in place using stored record IDs. Appends extend only
  the tail sections; expiry removes leading sections and rebuilds the first partial
  section without shifting retained boundaries. Reuse unchanged overlays by identity;
  rebuild all sections only when the retained points differ from an append or trim.
  Defer presentation reloads during ruler interaction and playback, then coalesce
  them on release or pause. Never defer raw collection or uploads. Retention changes
  force a deduplicated snapshot load, apply the current cutoff to in-flight results,
  and preserve the selected coordinate, route index and ruler position together.
  Keep pruning and storage-summary work on the archive's serial queue;
  only the history settings page requests aggregate storage statistics.
  During replay the location button toggles between following the selected
  coordinate and fitting the projected trail below the credit and replay status,
  left of the map controls and above the current drawer, preserving heading and requesting
  the current pitch within MapKit's zoom limits. Fit and return the camera MapKit applies.
  Only the ruler's Live action exits replay. Play at the newest fix starts that local day over (the day before when it
  holds only that fix); restarting at the oldest stored fix jumped up to a week back. Overview persists during scrubbing and playback;
  preserve the point-following zoom when toggling back.
  After manual map gestures, the location button first chooses the closer point
  or trail zoom; once anchored it toggles between them. Send explicit camera
  animation requests across the separate map host, keep playback from cancelling
  that transition, and honor Reduce Motion. `MapCameraTransition` drives the full
  move with a one-second display link, logarithmic zoom and coordinated panning.
  Complete the curve instead of cutting off MapKit's animation with a timeout.
- **Visible map center**: `NativeMapSurface` keeps the live or selected replay
  coordinate centered between the top safe area and the closed drawer's top. As in
  Find My, opening, closing or dragging the drawer must not move the map. The target
  shifts only when an open drawer would otherwise cover the coordinate, stopping 48
  points above the drawer, preserving zoom and heading. Replay overview fits the trail
  when requested or the map viewport resizes, and does not refit as the drawer moves.
  Manual map gestures release the camera anchor while replay
  continues, including after gesture deceleration and at the final frame.
  A map gesture stops live following as it begins, so the location button empties at once.
  MapKit can report the last region while the finger is still down and nothing afterward,
  so a gesture that stops without decelerating commits its camera when the finger lifts.
  Selecting another point or Show My Location resumes anchoring.
  While a finger is on the map, pause automatic camera corrections and camera
  transition time so MapKit can take the pan; the contact recognizer must never
  recognize or prevent gestures. Explicit recenter requests must reach the map
  even when its cached request is already follow.
  Offset programmatic cameras before animating, and ignore subpixel follow
  jitter. Do not animate to the full-map center and correct it afterward. The offset
  turns with any change of heading, so the dot holds still while the map rotates.
  Every switch to following the live location flies there along `MapFlight`, van Wijk and
  Nuij's zoom-and-pan path: long moves zoom out on the way, short ones are nearly a pan,
  0.6–2 seconds. It keeps heading and aims at the moving fix, landing at the Tracker ruler's
  Live fit while scale zoom applies and otherwise keeping zoom. The first camera at
  launch and Reduce Motion jump instead. Once following, the location button switches a
  Find My style heading mode on and off where the device has a compass. `DeviceHeadingSource`
  reads the compass from its own `CLLocationManager` with a 2° filter while tracking is on,
  the scene is active and the live Tracker/Trip map is visible. Stop, Settings, replay and inactive
  or background scenes stop it. `LiveHeadingController` shares those readings with a soft
  blue 46-point beam under the native dot, independently of heading mode; invalid accuracy
  hides it, and worse accuracy widens and fades it. Prefer true heading, then magnetic;
  Core Location adjusts for interface orientation. Smooth geographic heading with
  `HeadingMotion`, then apply the camera projection, respecting Reduce Motion. The beam
  shares the dot's layer movement and adds no touch view. Keep `userTrackingMode` at `.none`;
  MapKit exposes no independent native beam switch. A separate `HeadingMotion` spring turns
  the map about the dot in heading mode. Turning heading
  mode off while still following turns the map north; map gestures and replay leave the
  rotation as it is.
  Live presentation uses a critically damped `LiveMapMotion`, preserving velocity
  as fixes arrive and settling at the last fix without extrapolating. Move the
  native Apple location view and camera from that same displayed coordinate.
  `PresentedUserLocationView` retains Apple's drawing while constraining native
  position assignments to the current presentation. Keep the chosen zoom
  and heading. Stop presentation links when settled, hidden or offscreen. An inactive
  scene is still on screen, as when sliding up to the app switcher, so the map keeps its
  location dot, route and markers until the scene enters the background. Raw
  locations, recorded history and tracking settings do not use these display values.
  Keep MapKit's native credit and working Legal link at the top left, just under
  the clock on phones with a tall status area. Keep the
  speedometer above Map Style, Location, Zoom In and Zoom Out glass controls
  in one column at the top right. The speedometer is a speed limit sign: a 52-by-68-point rounded rectangle with 18-point corners, the column's width, holding SPEED, the number and its unit inside a thin inset border (a capsule crowded its label into the round ends, and a disc read as a dial); replay tints the number blue, and the replay status beside it shares the 18-point corners. Place tab controls just above the home indicator;
  their geometry is measured from Find My screenshots on a 402-point phone. Closed, the
  capsule is 346 wide and about 76 tall with its bottom 28 points up, clear of the home
  indicator. Open, the sheet is 382 wide with its bottom 8 points up, and the 352-wide tab
  strip sits 20.5 points up. Blend between them as the drawer moves. Tab items match the
  system tab bar measured on iOS 27 (54-point cells; UIKit draws 16-point semibold symbols about
  1.4 times larger, so a 22.6-point semibold symbol centered 20 points down; a 10-point medium
  label centered 41 down) and are never scaled; the drawer
  changes only the strip's layout width, so open and closed change the spacing. Like the
  system's, the selection reaches 4 points past its cell; the strip's 8-point side insets keep
  a 4-point gap around it on every side, and the strip fills the platter at handoff. The closed
  capsule keeps 10.6 points above the strip for the grabber mark and 3.2 below. Zoom buttons
  preserve replay following and rotation; manual map gestures remain free.
  A compass below Zoom Out appears while the heading is more than 1° from north, reported
  only when that changes. MapKit's compass draws the live needle; a tap turns north through
  the zoom buttons' camera transition, keeping center, distance, pitch and replay state.
  In heading mode the tap ends heading mode instead, which turns the map north.
  The map host sends every touch to the map except chrome it lists by identifier, so a new
  control over the map must be added to `FullScreenMapTouchView`'s list: the controls, the compass and the
  pinned photo's card, which takes touches only inside its rounded shape.
  Move the native attribution views in UIKit without changing map margins or
  the camera projection. Give Legal a 44-point touch target, try its native
  accessibility action, and fall back to Apple's Maps legal page if unavailable. The map's accessibility
  elements keep one element per label and place, preferring the copy MapKit's map element lists, and drop
  MapKit's own Legal link while that target shows: MapKit lists the user location beside its map element,
  which lists it again, so VoiceOver met "My Location" three times and Legal twice.
- **`WhereWolfLocationEngine`** uses iOS 17 `CLLocationUpdate.liveUpdates` for
  Best accuracy with automatic pausing. An active or stale trip or widget-backed tracking activity
  (Status, Minimal, or Blank with Lock Screen Card on) supports background updates
  with the indicator off. With Always access and no active
  supporting Live Activity, indicator-off tracking falls back to `CLLocationManager`.
  Hide While Audio Plays uses the same reconciliation when ending or restoring
  an activity; it requires Always access even when an indicator session exists.
  Blank with the card off uses this fallback; its app-only activity did not
  maintain live-update delivery in the iOS 27 background route check.
  `CLBackgroundActivitySession` is used only for live updates that request or
  require the indicator. Reconcile sessions when normal/trip indicator settings,
  authorization or Live Activity state changes; radius stopping invalidates them.
  The opt-in `GLUseNewLocationEngine` toggle selects live updates for any
  continuous mode without changing preset values. It defaults off. With it off,
  custom/navigation accuracy or disabled pausing use CLLocationManager as before.
  Live updates cannot enforce numeric accuracy or a pause-off policy. Engine
  state includes iOS 18 diagnostics; stream errors get at most three retries.
  Delegate paths also handle significant-change, region, and visit events.
  Live updates feed `-[GLManager processEngineLocation:]`. Its dedicated info
  explains benefits, accuracy/pause tradeoffs, trip behavior and background fallback.
- **Watch app**: `WhereWolfWatch` is a small companion for managing tracking from the
  wrist: tracking on/off, retry updates, start/end trip, send now and Usage Preset. It
  holds no location or queue data. `WhereWolfWatchLink` activates `WCSession` at launch
  and sends each command through the same calls as the phone's controls, with the same
  limits and Stop confirmation. `GPSLogger/Shared/WatchLink.swift` defines the messages
  and the pure `WatchHomePresentation` mapping, and belongs to both targets. Home uses a
  black native List with a scaled 84-point tracking hero: green ring while tracking,
  solid green while off, orange ring for stale fixes and gray when unreachable. Recovery
  comes first, then Start Trip (or the mode/timer/distance card and a separate End Trip row),
  Send Now and Preset, on native gray row platters. Keep text untinted, Dynamic Type and
  44-point targets. Glass reads poorly at watch size: keep the hero a flat filled or
  ringed circle and add no glass styles or tinted backgrounds. Mode icons come from the
  phone's `TripModeStore`; include `TripModes.xcassets` in watch resources and fall back to
  `location.fill` for missing or unknown symbols. Preset has checkmarks and stays locked
  during trips. Starting a trip while off restores off after its summary commits.
  Commands use live `sendMessage` only and are never queued,
  because a Stop or End Trip delivered later would do the wrong thing. Status reaches the
  watch through `updateApplicationContext`, at most once a minute for location updates
  and only with the watch app installed. While the watch app is active and cannot reach the iPhone, it asks
  for status again after 2, 4 and 8 seconds and then every 15, and at once when WatchConnectivity reports the
  iPhone reachable, without the progress indicator; Try Again asks at once. Tracking must never depend on the
  link. `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` live only at the project level; every target and
  Info.plist reads them, so the watch, widget and phone always match.
  A signing profile without the watch bundle identifier can build the phone app alone with
  `WHEREWOLF_WATCH_SIGNING=NO EXCLUDED_SOURCE_FILE_NAMES=WhereWolfWatch.app`.
- **Reminder action**: the missed-update reminder offers a background Resume Tracking
  action, which also appears when iOS mirrors the notification to a watch and runs on
  the iPhone without a watch app. A background launch restores tracking through
  `restoreTrackingState`; the action then calls `refreshLocation`. It must not override
  Stop or a pause. iOS generally does not relaunch force-quit apps.
- **Trip end prompt**: `TripEndPrompt` (Ask to End Trip When Stopped, default off, remote
  `trip.ask_to_end_when_stopped`) sends one notification per stop: 75 m for 5 minutes with
  motion reporting stationary at least once and no driving or cycling, or 10 minutes without
  authorized motion data. It never requests Motion & Fitness and runs from location callbacks
  without a scene. Only the in-app switch requests notification permission; it does not need
  the Notifications setting. Moving on or the trip ending another way withdraws the prompt.
  Its End Trip action ends a matching trip at the stop through `endTripAtDate:location:`, so
  the summary's end, duration, distance and location stop there; other End Trip prompts end it
  now. `GLLastTripEndDefaults` is written before the trip start is cleared, so the Health
  workout and route end then too. The visit prompt is skipped while this is on.
- **Optional tracking policies** live in `GLTrackingPolicy` and are configured
  through the validated `GLAdvancedTrackingOptions` dictionary in `GLManager`.
  They default off and are independent of all six Usage Presets; a new install's first launch writes
  Retry Stalled Updates, Relaunch Monitoring, Keep Always Access Active, Reject Jumps, Background Uploads
  and Retry When Back Online on, with Discard Points Without GPS and trips at Best accuracy without
  non-GPS points, so existing installs keep theirs. Restore Recommended Settings (`applyRecommendedSettings`,
  confirmed in an alert, not during a trip) gives an existing install that recording setup with Everyday
  Detailed, leaving data, places, server, retention, trip modes, Live Activities and audio alone; the row
  reads Using Recommended Settings once they match.
  Keep acquisition, point selection and upload scheduling separate. Adaptive tracking confirms a
  stop from fresh raw fixes before WiFi replacement, then requests coarse accuracy
  through the original engine; movement restores saved engine settings. Retain
  coarse updates and an Always-authorized exit region. Motion confirmation defaults
  required, with a separate GPS-only choice and separate trip opt-in. Motion
  classification permission is requested only by its explicit UI action (legacy
  trip step queries also use Motion & Fitness); query timestamped history
  on start/foreground and bound it to 512 entries. Motion cannot wake suspension.
  Guard asynchronous results by generation and respect Stop and radius pause.
  Optional OR selection includes enabled distance/time/turn triggers; default AND
  remains unchanged. Jump filtering accounts for reported uncertainty and permits
  corroborated relocation; a fix's own GPS speed (with speed accuracy within 10 m/s) raises the
  limit to twice that speed, so flights pass at the 100 m/s default. Raw quality state is separate from the committed-fix
  baseline. Identical acquisition configurations must not restart hardware;
  reconcile remote settings in one batch. Preserve persisted radius pause on
  relaunch and ignore pre-pause callbacks for resumption.
  Terminal live-stream errors latch after three retries and fall back to
  `CLLocationManager` once; cancellation and replaced tasks must not trigger fallback.
  Independent `background_recovery` (Relaunch Monitoring; on for new installs) retains significant-change
  monitoring alongside Standard tracking and trips with Always access and device
  support. Both already monitors significant changes. Never override Stop,
  radius pause or event-only choices; do not treat coarse events as a fixed wake
  schedule. Keep Background Reliability's system refresh status and info current.
- **Location update health**: `GLLocationHealthPolicy` separates callback silence,
  outdated readings and saved-point rejection using monotonic elapsed time.
  `automatic_location_retry` (Retry Stalled Updates, in Background Reliability) and
  `location_health_log` (Location Log) are independent, off by default and the retry on for new installs;
  `location_retry_after` is validated to 60–1,800 seconds, default 120. Allow at most
  three restarts per app session without a fresh raw reading, with increasing
  delays. Keep the terminal live-stream failure latch; do not restart on filter
  rejection. Respect Stop, lost access, event-only modes, automatic/radius pauses
  and adaptive idle mode. The health timer is independent of scene visibility
  and cannot wake suspension. Its deadline must not replace the reminder deadline.
  `GLLocationSaveAllowance` protects each received batch, ends once on expiration
  or completion, and waits behind queued archive/Health writes only after a queue
  commit. Health logs use a serial queue, protected atomic writes, backup exclusion
  and a strict metadata allowlist; retain at most 200 events for seven days.
  Never store coordinates, endpoints or credentials, or upload logs automatically.
- **`WhereWolfUploadScheduler`** registers one network-required `BGProcessingTask`
  at launch. Background scheduling and connection-return retries are independent choices, off by
  default and on for new installs. Both call the existing uploader; retain its one-request
  limit, 20-request yield, backoff, Retry-After and authentication block. Coalesce
  equivalent schedules, complete expired tasks once, and preserve pending intent.
  `NWPathMonitor` runs only when enabled, and only a false-to-true transition can
  clear eligible transport backoff. iOS schedules processing opportunistically.
  Send Only on Wi-Fi (`WifiOnlySending`, default off, remote `send_wifi_only`) holds every
  send the app starts itself while the path is expensive and the destination is HTTP:
  interval sends, pause and trip flushes, retries and background tasks, which count as
  blocked. It keeps the flush intent and resumes on the first Wi-Fi path. An unknown path
  waits. Send Now, intents, widgets, controls, the Live Activity and the watch always send,
  clearing retry timers/deadlines (including Retry-After) without resetting failures; a user's drain continues
  through every batch. Queue shows Retry Now, the deadline/reason and drain progress. The Tracker's send button
  reads Retry Now with an orange symbol (`icloud.slash`, or `wifi.slash` while waiting for Wi-Fi) and Details' Upload
  row gives the reason: a sentence above the ruler took a row to say what the symbol does.
  Its monitor runs only while it is on.
  Optional iOS 18 `CLServiceSession` (Keep Always Access Active) retains already-Always authorization intent;
  invalidate it on Stop, option-off or lost authorization.
- **Background helpers**: `WhereWolfBackgroundRuntime` controls the ActivityKit
  extension and opt-in `SilentAudioSession`. Live Activity staleness mirrors the
  pending `reminder` notification deadline. Keep its scheduling rules in
  `GLManager`; do not drive activity staleness from another timeout. The shared ActivityAttributes
  source belongs to both the app and `WhereWolfTrackingActivity` targets. Blank is
  the default appearance for new installs; saved choices remain. `LiveActivityLockScreenCard` defaults off. Blank with the card off uses
  `IslandOnlyTrackingAttributes` in the app target only; never register that type
  in the extension. Blank with the card on uses the widget-backed activity with
  empty Island views. Minimal and Status always include the card; Live Activities shows
  its toggle on and disabled, and hides it when tracking activities are off.
  The shared `TrackingLockScreenCard` shows status, last fix/send, queue count and
  Send Now. Both activity buttons show waiting counts and brief sending/sent/failed feedback;
  user-send feedback updates immediately, otherwise keep the existing activity cadence.
  Without a separate trip activity, a trip adds mode, distance, live duration and End Trip.
  Fix, distance and queue growth changes coalesce to 60 seconds; sends, queue drains, trip/status changes and
  reminder deadlines update immediately. Observe queue, send, trip and engine
  events without requiring a scene. End and recover both types; replace the type
  when appearance or card selection requires it.
  Tracking steps aside only after a trip activity is active or stale; this is not dismissal.
  While an enabled trip activity is missing during a trip, do not start a replacement tracking activity;
  an existing tracking activity stays until the trip activity starts. An unexpected trip activity end gets
  one automatic recovery attempt, still subject to foreground, intent or audio-restore permission.
  Dismissal does not trigger recovery. Foreground and Retry can request the trip activity again.
  The widget-backed trip supports background location updates. Restore eligible tracking before
  ending it in foreground or within End Trip/Toggle Trip's bounded intent allowance; other background
  ends use the engine fallback until foreground. Audio-hidden trips reserve restoration for the trip.
  Trip relevance is 100; tracking remains zero. Background intent starts expand the trip once with a
  bundled silent alert sound; a trip started in the app expands the same way when the app enters the
  background within two minutes of the start, since the Island never expands over its own app. Later updates never alert. Relevance ranks WhereWolf's own activities, not other apps;
  iOS controls which activity occupies the main Island or a detached bubble.
  The trip activity's Trail look pairs distance, average/pace and top speed with a north-up blue route sketch.
  Its 15-second updates carry at most 48 quantized points per shape, without coordinates, from the ordered trip-stats stream.
  The expanded Island and, by default, Lock Screen align each sketch in its actual Mercator image frame.
  `TripActivityMapAtlas` builds five dark, flat, muted north-up maps (8/24/72/216/648 km, 1024 pt at 2x) only while
  the app is active, tracking and trip activities are enabled, and shared storage is available. Anchor at the trip's
  newest point or GLManager's existing last location; never start acquisition. Before the first trip fix, use that
  last location to frame both map panels and keep the marker centered, including when a Wi-Fi Place delays points.
  Publish the cached crop or foreground snapshot as soon as it is ready; do not wait for a recorded trip point.
  Keep this presentation anchor out of the route, distance, queue and trip statistics. Actual trip points take over
  framing when they arrive. Without a valid known location, keep the plain sketch. Outside trips, scene activation and fixes
  while open (at most once a minute) re-anchor it. Rebuild missing, 30-day-old or
  quarter-side-distant levels, finest first, at most once per level per ten minutes unless missing. Keep the protected,
  backup-excluded atlas in app-only Application Support; turning off Trip Live Activity deletes it.
  Crop on a utility queue while locked, keeping one decoded level, dropped on memory warning or trip end.
  Refresh together on leaving the inner margin: crops at most every 15 seconds; exact foreground MapKit snapshots
  at most every two minutes. Prefer crops at least 300 px wide for every needed presentation, then foreground
  snapshots, then background crops at least 120 px wide, otherwise a plain sketch. Cancel MapKit on resign/background
  and try a crop immediately. Round crops outward and quantize in their actual frames. Keep current/previous
  backup-excluded App Group image pairs until trip/activity end. Turning off Map on Lock Screen deletes its images.
  Decode the shared JPEGs explicitly at 2x and validate each presentation's point size before rendering;
  ActivityKit checks intrinsic image size before SwiftUI applies its frame. Both map panels use a 30% black wash.
  Non-App Store `-WhereWolfTripActivityPreview car|walk|short|map|map-atlas` renders the shared views with invented data;
  `map-atlas` builds a separate preview atlas, then crops both panels without exact snapshots.
  The phone's expanded Island (380 x 158 pt on a 402-pt phone) cuts content off about 13 points above its bottom edge;
  content starts 17 points down and the regions sit 11 apart. The preview mock clips the same way, so keep it in step.
  Hide While Audio Plays defaults off. Two other-audio readings
  at least 15 seconds apart hide Status, Minimal and Blank activities, only with Always location
  access. The trip activity stays through audio unless Also Hide Trips (default off, shown under Hide While
  Audio Plays while Trip Live Activity is on) is set: a drive with CarPlay audio otherwise lost its trip card. Sample on existing lifecycle/activity/audio
  events and location callbacks (at most once per 15 seconds). A pending audio
  change schedules one cancellable refresh just after 15 seconds, for both hiding
  and restoring; use no repeating timer or audio-session activation. Cancel it when
  resolved, disabled, tracking stops or Always access is lost. It reacts within
  about 15 seconds while WhereWolf runs in the background (moving or with Silent
  Audio on); while suspended, it reacts at the next location update or app open.
  Own silent audio does not count or stop. Confirmed audio ending permits one
  background restore attempt per activity family, then waits for
  foreground or explicit Retry after a refusal. Hiding is not a failure. Preserve
  Stop, pauses, trip state and the reminder deadline.
  Live Activities and the guide show Hide While Audio Plays only while the tracking or trip Live
  Activity is enabled. Ask to Reopen When Audio Stops defaults off and appears under
  Hide While Audio Plays. After confirmed audio ending, a refused or deferred
  restore schedules one authorized passive (silent) local prompt five minutes later,
  so short pauses never send it, with the fixed
  `WhereWolfLiveActivityAudioReopen` identifier. Withdraw pending and delivered
  prompts on renewed audio, foreground, restore, Retry, either switch off, lost
  Always access, Stop or no remaining activity to restore. Only the inline Allow
  button requests notification permission; never request it in the background.
  Silent audio, left out of App Store builds (see Distribution builds), checks playback only while
  opted in. Unexpected stops get three bounded retries; calls and media-service loss block automatic
  recovery.
- Settings sliders use common-value detents with exact numeric entry. Commit
  slider drafts on release, preserving saved defaults and all Usage Presets.
  Requested accuracy controls collection; Max Saved-Point Error filters returned
  fixes and is shared with trips. Do not couple those settings implicitly.
  App preferences live in the app; no Settings.bundle is shipped. Sending owns
  tracking stats and confirmed queue deletion. Delete only the pending queue,
  refuse in-flight batches, and reset retry state only after a successful commit.
  Preserve import receipts, local history, saved workouts and active trips.
- Notifications remain opt-in. Problems Only suppresses routine status and trip
  messages while retaining upload errors and the existing missed-update reminder.
  The trip-end and audio-reopen prompts use their own switches and existing
  notification permission, independently of Notifications and Problems Only.
- Current Wi-Fi identity uses only the connected SSID. Try `CNCopyCurrentNetworkInfo`,
  then a cached `NEHotspotNetwork.fetchCurrent` result under two minutes old; a miss
  refreshes the cache. Add Networks refreshes on appear and scene activation.
- **Wi-Fi Places**: `WifiPlaces` is a flat plist-safe array of `{id, name, latitude,
  longitude, networks, symbol, color, record}` dictionaries, with optional
  `symbolChosen` to preserve manual icons on rename. Validate each whole place;
  SSIDs are ordered, unique and 1–32 UTF-8 bytes.
  Migrate `WifiZones` and single-zone keys by equal coordinates, keeping the first
  network’s name, dropping BSSIDs and removing old keys only after a successful save.
  Match SSID plus raw-fix distance within `GLWifiPlaceMatchDistance` (300 m) +
  min(accuracy, 200); invalid accuracy never matches and the nearest point wins.
  Point replaces only a <=20-second current fix, reporting min(300, fix accuracy), and drops the
  batch's other fixes inside the place. Max Saved-Point Error (including Reject Jumps' accuracy check) and
  Discard Points Without GPS never drop a place's point, since being on its network places it better than
  the fix does; indoors iOS often locates by Wi-Fi alone. The point saves on arrival whatever the point filters allow,
  then at most once per `GLWifiPlaceHeartbeatInterval` (5 minutes) while matched, so stays and
  Coverage still see the visit. Nothing rejects matching fixes through `wifi_place` before
  accepted-fix, trip, Health or replay updates; keep acquisition and uploads active.
  iOS often cannot name the network in the background: an empty name keeps the last match
  while fresh fixes stay inside that place and never starts one. Another network or a
  fresh fix outside ends it; delayed batches leave it unchanged.
  Native Forms, navigation and sheets own the list, editor, network and icon pickers.
  The map has a fixed center pin and a 400 m region; dragging moves the point, with
  rotation and pitch off. Never imply scanning or access to iOS’s saved networks.
  `WifiKnownNetworks` is device-only state,
  bounded to 64 SSIDs by recency: lastSeen, last <=100 m fix coordinate and seven UTC
  day buckets of connected seconds. Count only consecutive same-SSID gaps <=10 minutes,
  split at midnight and persist only changes. Frequent suggestions exclude assigned
  names, require an hour and show the top three. Identification needs location access
  and a capable signing profile. Backup & Sync uses `wifiPlaces`; imports accept old
  `wifiZones` by conversion and discard legacy distance fields on import and save.
  Never export or sync the observed catalog.

## Tracking constraints

- Gate only presentation timers, replay loads and trip-map queries on scene
  visibility. Location processing, storage, uploads, reminders and Live Activity
  updates must work without an active scene. Silent audio remains opt-in.
- Preserve the five original preset dictionaries and saved settings. Everyday
  Detailed (ID 6) defaults only an empty new-install preference domain: Standard,
  Best, Other, pausing/resume/stationary stopping/visits off, indicator off,
  minimum distance 10 m and time 5 s, Max Saved-Point Error 50 m. The engine toggle is
  independent of all six presets. Automatic pauses end trips.
- LOLDatabase returns transaction success; accepted-fix and trip-finalization
  state may advance only after the queue commit. Replay is not an acknowledgment.
- Uploads keep one request in flight, yield after 20 drain requests, persist
  retry/flush intent and failure reasons, and retain records on failure. Manual sends skip waits once;
  subsequent failures back off again and automatic sends retain Wi-Fi/retry rules. GeoJSON and OwnTracks keep
  their existing request shapes. Every location queues as GeoJSON, which the local replay archive and trip
  recovery read in full; each batch takes the destination's format as it is sent, converting OwnTracks records
  left from an older queue, and an OwnTracks destination drops trip summaries and events it cannot carry (trips
  stay in `TripLog`). The normal logging mode alone picks the format, since an endpoint takes one: a trip chooses
  only All Data or Only Latest, and a saved trip OwnTracks choice reads as All Data. Trips once queued GeoJSON
  for an OwnTracks endpoint, which stalled the queue or lost the points. See `docs/tracking-improvements.md` for sources.

## Distribution builds

`WHEREWOLF_APP_STORE` (default `NO`) picks what a build ships. Development, TestFlight and any other
distribution keep the defaults: Release compiles the TestFlight diagnostics collector
(`WHEREWOLF_TESTFLIGHT_DIAGNOSTICS`), and every configuration compiles silent audio
(`WHEREWOLF_SILENT_AUDIO`) with the `audio` background mode. Archive App Store builds with
`WHEREWOLF_APP_STORE=YES`: it swaps both compilation conditions for `WHEREWOLF_APP_STORE`, and the
preprocessed `GPSLogger/Info.plist` drops `audio` from `UIBackgroundModes`. Silent audio's Background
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

- [ ] Before submitting, check the archive's Info.plist has no `audio` background mode and the binary
  has no `TestFlightDiagnostics` or `SilentAudioSession` settings strings.

## Code style

Match the existing Obj-C: `#pragma mark -` sections, terse names, flat logic
with early returns, `static NSString *const` defaults keys, direct
NSUserDefaults access. No comments restating what code does. Swift: one file
per screen, flat `Form`/`Section`, and `@Observable` for the bridge and shared
replay presentation state. Keep Liquid Glass APIs behind `if #available(iOS 26, *)`
with `.borderedProminent` /
`.ultraThinMaterial` fallbacks.

## Writing

For documentation, comments, UI copy and prose reviews, keep API names,
attribution, code examples, and technical caveats. Describe current behavior; remove stale progress notes and unsupported claims.
Comments should explain constraints or decisions that the code does not show.

## Remotes

- `origin` → this fork (push here)
- `upstream` → aaronpk/Overland-iOS (fetch only; never push)
