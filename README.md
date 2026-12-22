# WhereWolf

WhereWolf is a location tracker for iPhone and Apple Watch. It records where you go, keeps the history on your phone,
lets you replay it on a map, and sends it to a server you choose. There is no WhereWolf server, no account and no
analytics.

[Support](https://sopat712.github.io/WhereWolf/) · [Privacy policy](https://sopat712.github.io/WhereWolf/privacy/) ·
[User guide](docs/user-guide.md) · [Server API](docs/api.md) · [Changelog](CHANGELOG.md)

<table>
<tr>
<td align="center" width="33%"><img src="https://raw.githubusercontent.com/SoPat712/WhereWolf/main/docs/screenshots/tokyo-day-replay.jpg" width="250" alt="A day in Tokyo, replayed"><br>A day in Tokyo, replayed</td>
<td align="center" width="33%"><img src="https://raw.githubusercontent.com/SoPat712/WhereWolf/main/docs/screenshots/bike-trip-asakusa.jpg" width="250" alt="A bike trip from Akihabara to Asakusa"><br>A bike trip from Akihabara to Asakusa</td>
<td align="center" width="33%"><img src="https://raw.githubusercontent.com/SoPat712/WhereWolf/main/docs/screenshots/trips.jpg" width="250" alt="Starting a trip"><br>Starting a trip</td>
</tr>
<tr>
<td align="center" width="33%"><img src="https://raw.githubusercontent.com/SoPat712/WhereWolf/main/docs/screenshots/asakusa-dark.jpg" width="250" alt="Dark mode in Asakusa"><br>Dark mode in Asakusa</td>
<td align="center" width="33%"><img src="https://raw.githubusercontent.com/SoPat712/WhereWolf/main/docs/screenshots/asakusa-satellite.jpg" width="250" alt="Satellite, by the Sumida River"><br>Satellite, by the Sumida River</td>
<td align="center" width="33%"><img src="https://raw.githubusercontent.com/SoPat712/WhereWolf/main/docs/screenshots/settings.jpg" width="250" alt="Settings"><br>Settings</td>
</tr>
</table>

The screenshots show an invented weekend in Tokyo.

## What it does

- **Records in the background**, with presets from Driving (most detail) to Low Power, and filters for distance, time
  and accuracy. Points wait on the phone while you're offline and upload in batches later.
- **Replays your days** on a map, with a ruler you can drag, pinch and scrub from single points up to whole years.
- **Records trips** by walk, bike, car, train and more, with distance, speed and climb. Start one from the app, Siri,
  Shortcuts, a widget, Control Center or your watch.
- **Sends to your own server** in Overland's GeoJSON format or as OwnTracks messages, or saves files to iCloud Drive.
- **Works closely with [Dawarich](https://dawarich.app/)**: scan its QR code to connect, browse years of server
  history on the same ruler, and see your yearly insights.
- **Optional extras**, all off until you turn them on: Live Activities for trips, Apple Health workouts and routes,
  settings sync through iCloud, and Wi-Fi Places that keep indoor GPS from wandering.

WhereWolf needs iOS 17 or later. The watch app needs watchOS 10 or later and controls the iPhone app.

## Servers that work with it

WhereWolf keeps [Overland](https://github.com/aaronpk/Overland-iOS)'s API, so services built for Overland work too:

- [Dawarich](https://dawarich.app/), a self-hosted alternative to Google Location History
- [Reitti](https://www.dedicatedcode.com/projects/reitti/), self-hosted location tracking and analysis
- [Compass](https://github.com/aaronpk/Compass), a self-hosted PHP app for storing and reviewing Overland data
- [Wayfinder](https://github.com/dontic/wayfinder), a self-hosted app for Overland
- [Home Assistant](https://www.home-assistant.io/integrations/owntracks/), through its OwnTracks integration
- [PureTrack](https://puretrack.io/add-overland), tracking for light aircraft and gliders
- [Open Humans](https://overland.openhumans.org/), location recording and data sharing for research
- [Icecondor](https://icecondor.com/), location sharing and geofence alerts
- [Geomanic](https://geomanic.com/), a hosted trip tracking service

Or [write your own receiver](docs/api.md): it is one HTTP endpoint that answers `{"result": "ok"}`. On Android, see
[Colota](https://github.com/dietrichmax/colota) and its
[Overland integration](https://colota.app/docs/integrations/overland).

## Documentation

- [User guide](docs/user-guide.md): setup, the map, trips, settings and backup
- [Tracking guide](docs/tracking-guide.md): presets, filters, background behavior and battery tradeoffs
- [Server API](docs/api.md): request format, responses, remote settings and setup links
- [Development](docs/development.md): building, testing and signing with your own team
- [All documents](docs/README.md)

## Build it yourself

You need Xcode 27 and CocoaPods. The simulator needs no signing setup.

```bash
git clone https://github.com/SoPat712/WhereWolf.git && cd WhereWolf
brew install cocoapods
pod install
open WhereWolf.xcworkspace
```

[Development](docs/development.md) covers running on your own iPhone with a free or paid team.
[CONTRIBUTING.md](CONTRIBUTING.md) covers bug reports and pull requests, and [SECURITY.md](SECURITY.md) covers
security problems.

## Credits

WhereWolf is made by [SoPat712](https://github.com/SoPat712). It started from
[Overland](https://github.com/aaronpk/Overland-iOS) by Aaron Parecki and its contributors, and includes these pull
requests from Overland's repository:

- [yniverz, #180](https://github.com/aaronpk/Overland-iOS/pull/180): precision, filtering and stationary stopping
- [Rubeanie, #190](https://github.com/aaronpk/Overland-iOS/pull/190): custom HTTP headers
- [dietrichmax, #193](https://github.com/aaronpk/Overland-iOS/pull/193): the Colota link
- [calebgab, #187](https://github.com/aaronpk/Overland-iOS/pull/187): the Reitti link
- [weltspion, #195](https://github.com/aaronpk/Overland-iOS/pull/195): the Geomanic listing

Other people's code and data in the app are listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## License

Apache License 2.0; see [LICENSE](LICENSE).

WhereWolf's changes from 2026 onward are copyright SoPat712 and contributors. Contributions from 2017 onward are
copyright Aaron Parecki and contributors. Contributions from 2013–2016 are copyright Esri, Inc.
