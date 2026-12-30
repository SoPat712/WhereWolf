---
layout: default
title: WhereWolf Privacy Policy
permalink: /privacy/
---

# WhereWolf Privacy Policy

Effective December 23, 2026

WhereWolf is developed by [SoPat712](https://github.com/SoPat712) (“the developer”).
This policy describes the WhereWolf iOS app and its companion watch app.

## What the developer receives

WhereWolf has no developer-operated server. The app does not automatically send
your location, Health data, or usage information to the developer. It has no ads,
analytics service, or tracking across other companies' apps and websites. It
includes no advertising or analytics SDKs. FMDB, its third-party database
library, works locally with SQLite.

You can choose to send information to the developer by opening a support issue
or sharing a diagnostic report. GitHub issues are public, so do not include
location history, credentials, or other private information.

## Location and storage on your device

With your permission, WhereWolf records location, including in the background if
you allow it. Depending on the available readings and settings, records include
coordinates, timestamps, altitude, speed, direction, accuracy, motion activity,
battery state, air pressure if you turn that on, and trip information.

WhereWolf stores its pending upload queue, recent location history, active trip
geometry, and imported workout routes on the device. Trip summaries wait in the
upload queue after a trip ends. A new install keeps recent history
for 168 hours (7 days); you can choose a period from 24 to 168 hours. That limit applies to
recent history, not to the upload queue, trips, or imported workouts. Server
settings, Wi-Fi places, and other preferences are also saved locally. The server
URL and token are saved in a local Keychain item. Arrival and leaving notifications
for a Wi-Fi place are decided and sent on the device.
Successful delivery removes acknowledged records from the upload queue without
deleting recent history. Active trip geometry is cleared when the trip ends;
its queued summary and any Health export have separate lifetimes.

## Your history from Dawarich

With a recognized, authenticated Dawarich server running a supported version,
WhereWolf reads your existing history to extend the replay ruler to your first
saved day. These requests go only to the configured server, using its existing
API key and custom headers. History redirects stay within that server’s origin
and configured path prefix. Requests ask Dawarich to apply its privacy zones;
unsupported versions do not enable server history. Nothing is uploaded back from
this history cache, and it never changes recording, the upload queue, or Health.

WhereWolf keeps points for the 90 most recently viewed days and a small day index
with dates, point counts, distances, first and last visible point times,
and available stops and journeys, including visible stop coordinates for naming.
This copy lives in its own protected SQLite cache, excluded from device backups
and Backup & Sync. Previously authenticated
history for the same configuration can be viewed offline: downloaded days remain
available, and other days say “On Dawarich” or “Not downloaded.” See All in Trip
reads the times, distances and travel modes of the trips your server found; that
list is kept in memory only. Phone history and unsent phone
points take priority over overlapping server timestamps.

WhereWolf also reads your places and visits to name stops in phone and server
history. Your Wi-Fi Place names take priority; otherwise a confirmed visit must
overlap the stop in time and be within 300 metres. Suggested or declined visits
do not supply names. These masked, read-only requests use the same server, key
and headers. Places refresh once per history refresh; visits load for requested
days, using the timeline to include visits that started earlier. The protected
history cache keeps the place catalog and visit reads for up to 90 requested days,
alongside the day index’s available stop metadata.
WhereWolf never creates, confirms, merges or edits server visits or places.

At day scale and above, the map simplifies loaded points and reads masked track
lines for other days. These lines stay in memory, bounded to 250,000 vertices;
they are not recorded as points or saved to disk. Tracks spanning midnight wait
for complete day points because the server’s line vertices have no timestamps.

Settings → History & Replay → Storage shows separate sizes and Clear controls
for Server History and Insights Cache. Clearing Server History removes
this device’s downloaded points, day index, places, visits and in-memory tracks,
without deleting anything on your server or from the upload queue. A later server refresh can download history
again. Changing the server, credentials, custom headers or local time zone
replaces the cache so another account’s history is not mixed in.

## Insights from Dawarich

With a recognized, authenticated Dawarich server, the Insights tab reads yearly
totals, comparisons, countries, cities, time by country, places, visits, photos
and existing yearly digests. These use the same configured server, API key and custom headers as
history. Insights refuses redirects.
Photo thumbnails are requested from Dawarich, not directly from its photo services.
Where supported, requests ask Dawarich to mask its privacy zones. Opening a month
or photo first loads the required server days, then selects that month or moment
in Tracker. Downloaded insights never
enter the upload queue or your recorded trips.

Responses and thumbnails are kept in a separate protected cache on this iPhone,
excluded from device backups and Backup & Sync. Responses can contain location
and visit details and photo metadata. The cache holds at most 32 MB of responses
and 64 MB of thumbnails, removing older files when full. While the server remains
recognized, cached sections stay visible if a refresh fails, with their update time. Opening Insights refreshes
data older than six hours; pulling to refresh requests an update sooner.
Settings → History & Replay → Storage → Insights Cache → Clear deletes these downloads.
It does not delete anything from your server or photo library.

Insights never generates a digest or changes server data. WhereWolf does not log
the requests' server addresses, API keys, account emails, coordinates or photo
data, and does not send the downloaded information to the developer.


## Sending to your chosen destination

WhereWolf sends queued location records to the server address you configure. It
does not come with a developer-run destination. Once configured, sends can
happen automatically according to your settings, including in the background.
Your server can return configuration changes that WhereWolf applies.

The data sent depends on your format and settings. GeoJSON records can include
the connected Wi-Fi network name (SSID), motion activity, battery information,
trip mode, start and end times, distance, step and floor counts, and air pressure
if you turn that on. They can also include a device name you configure and, if you
enable it, Apple's identifier for this app's vendor. Optional tracking statistics
describe acquisition settings and can include tracking actions, their timestamps,
and the latest coordinate. The OwnTracks format sends a smaller set of location
and device information.
Authentication and custom headers you configure accompany server requests.

For recognized Dawarich upload URLs, WhereWolf checks the server's health endpoint
with your API key and custom headers to identify its version and authentication
status. With a valid key, WhereWolf also reads the account's email address to show
which account the key belongs to and keeps it only on the iPhone while the app
runs. These identification checks send no location. Once authenticated, the
separate history requests described above can read saved server history.

WhereWolf also requests account information from the configured server. The
server operator receives these requests and handles the data under its own
practices. Choose a destination you trust and use HTTPS to protect data in
transit; WhereWolf also allows HTTP destinations. Deleting data in WhereWolf does not
delete copies already sent to a server.

## Apple Health and iCloud Drive

If you enable Health export and grant access, WhereWolf saves selected trips as
workouts and routes in Apple Health. It keeps local route data while preparing
and retrying those exports. Export also requests read access to find earlier
WhereWolf workouts and route records, so recovery can avoid duplicate exports.

WhereWolf imports other apps' saved Health workout routes only after you choose to
set up import and grant access. Imports keep the route's original timestamps,
source app, and workout details in a separate local collection. An optional foreground
check can find new routes and import them locally. Importing a route does not
upload it. You must explicitly queue its points for your chosen destination.
Once queued, they follow your normal sending settings, including automatic
sends and retries. Those points include route coordinates, timestamps, workout
identifiers, and source information. WhereWolf does not write imported routes back
to Health. Removing a local import does not remove the original Health workout
or copies already queued or sent.

If you select iCloud Drive as your destination, WhereWolf writes export files to
your own iCloud Drive container instead of sending the queue to an HTTP server.
Apple handles iCloud storage and synchronization. You control these files and
Health records through Apple's apps and settings; the developer cannot access them
through WhereWolf.

## Settings backup and optional iCloud sync

Backup & Sync exports configuration as a JSON file only when you choose Export
Settings. Include Server URL and Token defaults on and includes custom HTTP headers;
that file contains your server credential. Turning the option off omits the URL,
token and custom headers. The file can include Wi-Fi Place names, networks and
configured coordinates, trip modes, notification choices and other preferences.
It does not include recorded history, the upload queue, trip records, imported
workouts or Health records. The app or recipient you choose receives the file;
protect it as you would your server credential. Import requires a validated change
preview and confirmation, including any credential replacement.

Settings sync through iCloud is optional and off by default. When enabled,
configuration, including Wi-Fi places and trip modes, uses Apple's ubiquitous
key-value storage. The server URL, token and custom HTTP headers instead use a
synchronizable Keychain item managed by iCloud Keychain. They are never written to
the key-value store. Local modification metadata excludes credential values.
Permissions, tracking on/off, active trips, device identifiers, activity IDs,
queues, recorded history, imports and Health records are not synchronized by this
feature. Apple handles iCloud synchronization; the developer cannot access those
settings through WhereWolf. Turning sync off stops further settings synchronization
on this iPhone; previously synchronized values remain in iCloud. Keychain items can
persist separately from the app's local files.

Test Connection sends one current location immediately to your configured server,
using your format, token and headers, including over cellular. It uses a recent fix
or requests a fresh one. A GeoJSON point includes a test flag; an OwnTracks point
uses the normal format without that flag. The server can store it as a real point.
WhereWolf does not add the test to its queue, history, trips or send statistics.

## Motion, Wi-Fi, and notifications

Motion & Fitness access is optional. WhereWolf uses it to identify movement and
stops, support optional adaptive tracking, count trip steps and floors, and record
air pressure if you turn that on. Processing happens on the device, but motion
labels, step and floor counts and air pressure can be included in
records sent to your configured destination.

WhereWolf matches connected Wi-Fi names to places you configure, within 300 m of
each point plus reported uncertainty capped at 200 m. It does not store
access-point identifiers (BSSIDs).
Place settings are saved locally and are included in optional settings backups
and sync. A device-only catalog keeps up to 64 network names, their last-seen time,
the coordinate of the last fix with accuracy of 100 m or better, and connected
seconds for the last seven calendar days. This catalog is never exported or synced.
The network name can be included in GeoJSON records as described above. A matching
place can replace the current recorded coordinate with its configured point, or
skip recording matching fixes. Location services continue in either case.
WhereWolf can also check the connection type to support Wi-Fi-only sending and
connection-return retries.

WhereWolf's tracking, upload, reminder, and trip alerts are local notifications. It
does not use a developer-operated push notification service.

## Camera

Scan QR Code asks for camera access only when you tap it. The camera runs only
while scanning a server setup code; WhereWolf does not store camera images or
video. Recognized server settings fill the form for review before you save them.
You can change camera access in iOS Settings.

## Watch, Siri, Shortcuts, and widgets

The watch companion exchanges commands and tracking status with the paired
iPhone using Apple's WatchConnectivity. It has no separate upload destination
and does not keep a location database.

WhereWolf's Siri and Shortcuts actions, widgets, controls, and Live Activities run
through app and system components on your device. They can start or stop
tracking or trips and request a send to your configured destination. The app
shares the state needed for widgets through an on-device App Group and donates
trip and tracking actions to Apple's system to support suggestions. Apple's
handling of Siri requests is governed by Apple's settings and privacy practices.

The trip Live Activity shows small Apple Maps snapshots behind its route sketch
in the expanded Dynamic Island and, by default, on the Lock Screen. Turn off
**Map on Lock Screen** in Settings → Live Activities to keep a plain Lock Screen
route panel. Anyone who sees your Lock Screen map can see where the trip started.
WhereWolf asks Apple Maps for map data only while the app is open, around your
current location or trip. It keeps five map images on this device to crop while
the phone is locked. These images stay in the app; only the current and previous
pair of cropped images go to the App Group for the Live Activity. All are excluded
from backups and are never uploaded or exported. The cropped images are deleted
when the trip or its Live Activity ends. Turning off Map on Lock Screen deletes
its cropped images; turning off Trip Live Activity deletes the saved maps too.

## Maps, tips, and external links

WhereWolf uses Apple Maps to load map data. Apple's handling of map requests is
described in [Maps & Privacy](https://www.apple.com/legal/privacy/data/en/apple-maps/)
and the [Apple Privacy Policy](https://www.apple.com/legal/privacy/).

Tips to support WhereWolf are processed by Apple through in-app purchases. WhereWolf
checks products and purchase results using StoreKit;
the developer does not receive your payment card or bank details through the app.

Opening support, source-code, privacy, or other web links contacts the relevant
website. These support pages are hosted by GitHub Pages, which is covered by
the [GitHub Privacy Statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement).

## Diagnostics and sharing

Optional location-health logs stay on your device. They contain a limited set
of technical events, without coordinates, server addresses, or credentials,
and retain at most 200 events for seven days. Coverage keeps a separate protected
local log of tracking starts, stops, pauses and resumes, plus send outcomes and
error categories. It contains no coordinates, server addresses or credentials,
is excluded from device backups, and is never uploaded. It follows the history
retention window, bounded to 2,000 transitions and 20,000 send attempts. Coverage
reads recorded timestamps and queue counts on the device. Send outcomes for the
current app session also remain available locally.

Builds with diagnostic collection, including TestFlight betas, can keep more
detailed reports on the device, excluded from device backups, until you choose
to share one. WhereWolf keeps the latest 100 reports from Apple's diagnostic
frameworks, covering app performance and supported diagnostic events. You can
review a report before sharing it. WhereWolf has no automatic diagnostic-report
uploader. Apple's own TestFlight feedback and system diagnostic sharing are
separate and follow your Apple settings and Apple's privacy practices.

TestFlight and development builds also keep an activity log on your device for up
to 14 days and 20 MB. It records app launches, slow screens, memory use, temperature and Low
Power Mode state, tracking and upload results, and trip starts and ends. It contains no
coordinates, server addresses, credentials, network names, or server responses.
It leaves your device only if you share it from Settings → Diagnostics. App Store
builds do not include this log.

When you use a share or export action, the recipient or app you choose receives
the selected data.

## Your choices

You can stop tracking, change the destination, disable optional features, and
change location, camera, Motion & Fitness, Health, and notification access in iOS
Settings. WhereWolf has controls to delete pending uploads and remove local workout
imports. Deleting the upload queue does not erase recent history, trips, or
Health records. Recent history expires according to its retention setting.
Ordinary app data may be included in device backups, depending on your settings.
Deleting the app removes its local app data; separately saved server data,
iCloud files, Health records, shared exports, and device backups must be managed
where they are stored.

## Children

WhereWolf is a location-recording tool for general use and is not designed
specifically for children. It does not ask for a child's age or create user
accounts. The same permission and destination choices apply to every user.

## Changes and contact

Changes to this policy will appear on this page with an updated effective date.
For privacy questions, email
[wherewolf@joshpatra.me](mailto:wherewolf@joshpatra.me) or open a
[GitHub issue](https://github.com/SoPat712/WhereWolf/issues). Issues are public.

[WhereWolf support]({{ '/' | relative_url }})
