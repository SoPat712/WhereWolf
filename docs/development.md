# Development

This assumes you have [Xcode](https://developer.apple.com/xcode/) and [Homebrew](https://brew.sh) installed. A paid Apple Developer account is not needed.
The simulator needs no signing; pick one and run. For your own iPhone:

* `git clone https://github.com/SoPat712/WhereWolf.git && cd WhereWolf`
* `brew install cocoapods`
* `pod install`
* `open WhereWolf.xcworkspace`
* In Project Navigator, select *WhereWolf*, and update Project Settings:
    * Identity → Bundle Identifier: *com.yourname.WhereWolf*
    * Signing → Team: *Personal Team*
* Set the same signing team on *WhereWolfTrackingActivity* and give it a bundle
  identifier beneath the app identifier, such as *com.yourname.WhereWolf.TrackingActivity*.

Personal Team builds need limited entitlements for both the app and widget
extension. Before running, set these build settings to disable unsupported
Health and iCloud code paths:

```text
WHEREWOLF_APP_ENTITLEMENTS=WhereWolf/Resources/Limited.entitlements
WHEREWOLF_WIDGET_ENTITLEMENTS=WhereWolf/Resources/Limited.entitlements
WHEREWOLF_HEALTHKIT_ENABLED=NO
WHEREWOLF_ICLOUD_ENABLED=NO
```

Set `WHEREWOLF_BUNDLE_IDENTIFIER` and `DEVELOPMENT_TEAM` to match your fork and
signing team. These settings do not grant Wi-Fi or App Group access. Filling in the current network
and matching Wi-Fi Places need a capable profile; the editor can still
save places. Without an App Group, widgets cannot read the app’s shared state.
Keep the default entitlement files for a team supporting those capabilities.

Plug in your device, select it under Product → Destination, and choose Product
→ Run (⌘R). If iOS asks you to trust the developer, follow the prompt in Settings
before launching WhereWolf.

## Simulated route test

```bash
python3 ci_scripts/simulated_route_test.py /path/to/WhereWolf.app
```

This test requires the iOS 27 simulator runtime and IDB. Shut down other
simulators first. The script creates a disposable iPhone simulator, installs
the supplied app, grants location and motion access, and records a fake Portland
route against a localhost receiver. The receiver rejects the first upload to
check that retry preserves its records. It also checks replay-store migration,
record preservation, and ID continuity after the last old point expires.

The test also checks panel resizing, map controls, trip recording, tab switching,
timeline selection, panning, stop confirmation, and exact numeric entry in Settings.
It removes its simulator afterward and writes results to
`/tmp/wherewolf-fake-route-results.json`. It takes no screenshots and uses no
production endpoint. Pre-granted permissions and simulated movement do not test
first-use prompts or real-device background delivery.

To inspect replay without sending test locations to a server, first install and
launch the app on a booted iPhone simulator, then run:

```bash
python3 ci_scripts/load_replay_demo.py <simulator-udid>
```

This replaces only tagged demo records in the local replay history store.
It leaves the upload queue and other history records alone. The 46-mile Portland
to Salem fixture follows a route from the [Project OSRM demo service](https://router.project-osrm.org/)
based on [OpenStreetMap data](https://www.openstreetmap.org/copyright).
Its speeds are routing-profile estimates, not measured speeds or posted limits.

Both `ci_scripts/smoke_test.sh` and `ci_scripts/idb_ui_test.sh` skip screenshots
by default. Set `CAPTURE_SCREENSHOTS=1` only when you want a capture. The smoke
script builds with two concurrent operations and lower scheduling priority.

## Checks

`python3 ci_scripts/check_project.py` takes about a second and needs no Xcode. [AGENTS.md](../AGENTS.md) has the build and
test commands, launch options for preview screens and the App Store archive check. CI runs the project check, builds the
app and tests, and checks an unsigned App Store archive for every pull request.
