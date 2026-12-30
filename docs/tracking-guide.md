# Tracking guide

What each tracking, sending and background setting does, and how iOS limits it. For everyday use, start
with the [user guide](user-guide.md).

## Usage Presets

The presets in Settings apply these values, listed in the app's order from most
accurate to most frugal:

| Preset | Mode | Accuracy | Activity | Pausing / resume | Stationary stop |
| --- | --- | --- | --- | --- | --- |
| Driving | Standard | Navigation | Automotive | Off / Off | Off |
| High Resolution | Standard | Best | Other | Off / Off | Off |
| Walking / Running | Standard | Best | Fitness | Off / Off | Off |
| Everyday Detailed (new-install default) | Standard | Best | Other | Off / Off | Off |
| Balanced | Both | 100 m | Other | Off / Off | 50 m for 180 s |
| Low Power | Significant | 100 m stored; ignored by significant-change service | Other | On / 500 m | Off |

Everyday Detailed keeps points at least 10 m and 5 s apart, drops fixes worse than
±50 m (Max Saved-Point Error; Wi-Fi Place points always stay) and turns the background
indicator off. It is the default only for new installs; existing settings and the
five original presets remain unchanged. The other presets disable saved-point
filters. All six disable visits, which can introduce jumps in detailed routes.
The background indicator is on except in Low Power and Everyday Detailed. Each
stores Stop After as 180 seconds; it applies only with a stationary radius.

Presets leave server credentials, logging format, send interval, batch size,
trip-specific settings, and queued records unchanged. They change the resume
distance, which is shared with trips. Applying one does not start tracking.

## Saved Profiles

Settings → Saved Profiles keeps your own sets of settings beside the presets. A tracking profile holds everything in
Tracking & Accuracy; a trip profile holds a trip's accuracy, activity type, filters, indicator, pausing and screen lock.
Choose tracking profiles under Usage Preset and trip profiles in Trips. Tracking profiles wait until a trip has ended.

A profile can be shared as a file and opened on another phone. WhereWolf asks before adding one and never switches to it
by itself. A profile changes only the settings it holds. Up to 50 are kept, and Backup & Sync includes them. The
[file and link format](api.md#profile-files-and-links) is documented for people who want to write their own.
Finish an active trip before selecting a preset. Editing a setting covered by
the preset changes the selector to Custom.

Balanced's 50 m / 180 s
thresholds and the Walking / Running and Driving variants are WhereWolf choices.
They are not Apple-provided presets.

Ordinary automatic sends keep their location-driven interval. Successful sends
drain eligible backlog, and failed sends use a persisted retry deadline. A server acknowledgment removes only the records sent in that
request. Configured means a server URL is saved; it does not verify connectivity.
Recent Sends keeps up to 50 outcomes and resets when the app restarts.

Sources: [Apple desired accuracy](https://developer.apple.com/documentation/corelocation/cllocationmanager/desiredaccuracy),
[activity type](https://developer.apple.com/documentation/corelocation/cllocationmanager/activitytype),
[significant-change monitoring](https://developer.apple.com/documentation/corelocation/cllocationmanager/startmonitoringsignificantlocationchanges()),
[Core Location](https://developer.apple.com/documentation/corelocation), and
[Apple engineer's iOS 16.4 background guidance](https://developer.apple.com/forums/thread/726945).
The forum advice applies to a particular configuration. Queueing, filtering, and
trip overrides described here are behavior implemented by WhereWolf.

## Location updates

These controls, in Tracking & Accuracy, configure [Core Location](https://developer.apple.com/reference/corelocation):

* `Update Mode` lists Standard, Both, Significant and Off, from most to least
  continuous. Standard requests regular updates for detailed routes. Both adds
  significant changes, which can restart a stationary pause. Significant uses only
  [significant-change monitoring](https://developer.apple.com/reference/corelocation/cllocationmanager/1423531-startmonitoringsignificantlocati)
  for coarse movement history. Off disables those sources; visit tracking is
  separate. iOS controls when updates arrive.
* `Visit Tracking` records iOS-detected arrivals and departures. Events can arrive
  after the visit occurred.
* `Requested Accuracy` lists Navigation, Best and Custom, most precise first. Custom exposes
  `Target Accuracy` in meters. A smaller value requests more precision and can
  require more time and power; it does not guarantee the accuracy of a fix.
  See Apple's [desiredAccuracy](https://developer.apple.com/reference/corelocation/cllocationmanager/1423836-desiredaccuracy) reference.
  This request is separate from `Max Saved-Point Error`, which filters returned
  fixes in normal tracking and trips. A 10 m request can produce a valid 20 m fix;
  automatically applying a 10 m filter would discard it. Usage Presets set both, and
  only Everyday Detailed turns the saved-point filter on.
* `Active Engine`, in Tracking & Accuracy → Advanced, shows the backend actually selected,
  including the reason for a Blank Island fallback.
* `Activity Type` describes the expected movement to iOS and helps it decide when
  to pause. It lists Other first, then Fitness, Automotive, Navigation, Boat (iOS 27)
  and Airborne, from on foot to in the air. It does not label the trip or classify
  recorded motion.
  See [activityType](https://developer.apple.com/reference/corelocation/cllocationmanager/1620567-activitytype).
* `Location Indicator`, in Background Reliability, requests the system's visible location indicator.
  It does not grant permission or keep the app running unconditionally. The
  linked [Apple forum guidance](https://developer.apple.com/forums/thread/726945)
  discusses its effect in a particular background-tracking configuration.
* `Pause Updates Automatically` lets iOS pause standard updates. Resume timing
  depends on iOS and the enabled services; it is not immediate or guaranteed.
* `Resume After Moving` creates an exit region around the last fix after an
  automatic pause. Leaving that region can resume an enabled tracker.
  The distance is shared with Trips, which shows it read-only, so this row also
  appears while only trips pause automatically.

## Recording and sending

* `Logging Mode` controls storage and payload format, listed from the most of
  your track to the least. All Data queues GeoJSON records. OwnTracks retains
  unsent fixes and sends one OwnTracks record per request. Only Latest replaces
  queued location data with the latest fix.
* `Locations per Batch` limits records in each GeoJSON request. Smaller batches
  produce smaller requests; larger batches clear a backlog with fewer requests.
  It does not change the send interval.
* `Send Interval` sets how often waiting points are sent. While iOS 27 asks apps to use fewer resources, automatic
  sends wait at least 5 minutes, and Sending says so. Send Now does not wait.
* `Include Air Pressure`, in Sending, adds the barometer's pressure and the altitude iOS works out from it to each new
  point. It is off by default and needs Motion & Fitness access. Points iOS delivers late have none.
* `Min Distance Between Points` discards fixes closer than the selected distance
  to the last accepted point.
* `Min Time Between Points` discards fixes received too soon after the last
  accepted point.
* `Max Saved-Point Error` rejects fixes whose horizontal uncertainty exceeds
  the threshold. A 10 m limit accepts reported uncertainty of 10 m or less.
  Lower values can leave gaps when reception is poor. Trips share it and show it
  read-only.
* `Stop Within Radius` and `Stop After` pause standard updates when accepted
  fixes remain within the radius for the configured time. They apply to normal
  Both mode, not an active trip. Significant-change monitoring continues and can
  restart standard updates after movement. The delay may leave a gap in the route.
* `Notifications` controls local tracking and send notifications. iOS notification
  permission is also required. Problems Only keeps upload errors and the existing
  missed-update reminder while suppressing routine pause, resume and trip messages.
* `Wi-Fi Places` groups network names under a named point. Match requires a
  connected network name and a fix within 300 m of the point, plus reported
  uncertainty capped at 200 m. The nearer place wins when names are shared.
  Record the place’s point or save nothing while connected nearby. The point is
  saved on arrival and then every 5 minutes while you stay, never the GPS fixes
  around it. If iOS cannot read the network name in the background, the match
  holds until a fix lands outside the place or another network connects. Drag the map
  to move the point. Frequent Networks suggests up to
  three unassigned names used for at least an hour in the past seven days.
  The device keeps up to 64 observed network names, without access-point addresses.
  The picker supports manual names; iOS exposes only the connected network and
  does not scan or reveal its saved-network list. Identification requires location
  authorization and Access WiFi Information in the signing profile. Observed networks stay on this device;
  places are included in Backup & Sync.

Distance, time, and accuracy filters act on points after iOS delivers them.
They do not set the GPS sampling rate. Set a filter to Off to disable it.

## Trip settings

Settings → Trips is the same page as the Trip tab's Trip Settings sheet. Its
settings override the normal accuracy, activity, logging, batch, filter,
indicator, and pausing settings while a trip runs. Ending the trip restores
the earlier tracking state. Max Saved-Point Error and the resume distance are
shared with normal tracking; Trips shows them read-only. Its Live Activity row
opens Live Activities.

Automatic pausing can end a trip. Leave it off if you want to end trips manually.
Prevent Screen Lock keeps the display awake during a trip and increases display
power use; it does not guarantee background execution.

## App and system settings

WhereWolf's preferences live in the app. iOS Settings manages system permissions
and Background App Refresh.

* `Sending → Include Tracking Stats` adds tracking configuration to GeoJSON points
  and queues diagnostic events such as pause and resume. OwnTracks
  omits these stats. This applies to new records.
* `Destination → Accept Any Successful HTTP Response` accepts any successful 2xx response
  as an upload acknowledgment, including an empty body. Otherwise the server must
  return `{"result":"ok"}`. An acknowledgment removes the sent records.
* `Destination → Include unique_id` includes the device's vendor identifier. Device ID
  is a separate, user-defined field.
* `Sending → Delete Pending Uploads` confirms before deleting all queued records,
  including pending trip summaries and imported workout points. Local history,
  saved workout routes, and the active trip are kept. The action is disabled
  during an upload. Previously saved choices and any pending legacy purge request
  are retained when updating.

## How tracking behaves

Presentation work pauses when no scene is active. Background location delivery,
recording, uploads, reminders and Live Activity updates remain independent of
scene visibility. Replay catches up when Tracker becomes visible; the trip map
loads when Trip becomes visible.

Wi-Fi Places match a connected network name within 300 m of the saved point, plus
reported uncertainty capped at 200 m. Place’s Point replaces only the fresh current
fix, preserving its timestamp. Its accuracy is 300 m or the fix’s own, whichever is
smaller, so Max Saved-Point Error keeps it whenever it would keep the fix. Nothing
skips matching fixes without stopping location services.
Historical fixes remain unchanged when recording a place’s point. Future-dated fixes and repeated identical fixes
are rejected; delayed history has no blanket age cutoff. Radius pausing uses
validated raw fixes before recording filters and resets on tracking, preset
and trip transitions. Automatic pausing still ends a trip.

Successful uploads drain eligible backlog without waiting for another fix.
Send Now, pause and trip-end flushes include the remaining partial batch.
Transient failures back off from 5 seconds to one hour with jitter; 429/503
Retry-After deadlines take precedence. Authentication and configuration failures
retain the queue and wait for changed server settings or Send Now. Error alerts
are limited to one per five minutes. Failed queue commits do not advance the
accepted-fix baseline, and failed trip-summary commits leave the trip available
to retry. Trip distance updates incrementally from committed trip points.

Settings → Tracking & Accuracy → Advanced includes **Use new location engine**, off by
default. It selects `CLLocationUpdate.liveUpdates` for continuous acquisition,
using the selected activity type. iOS may pause GPS when stationary and resume
it automatically; the stream cannot enforce numeric desired accuracy or a
pause-off policy. Preset values, recording filters, significant changes, visits
and radius pause remain unchanged. The toggle is disabled when continuous
updates are unavailable and is never selected by a preset. Turning it off
preserves the existing engine selection, including Custom Best with automatic
pause. Tracker shows engine health and location authorization. A failed live
stream gets at most three retries per activation, then switches to
`CLLocationManager`. The failure stays latched until an explicit start, Restart Background Features,
engine change, refresh, or restored location authorization. Returning to the
foreground does not start an endless retry cycle.

The Location Engine info button lists its benefits and tradeoffs, trip behavior,
background fallback and defaults. Automatic pausing ends
an active trip; the new engine can pause even when the trip pause setting is off.

The original engine also supports automatic pausing when enabled. With Always
location access and the background indicator off, live updates require an active
Status, Minimal, or Blank with **Lock Screen Card** on. Blank with the card off
uses the original engine: its app-only activity does not keep the live-update
stream delivering in the background.
Without a supporting activity, WhereWolf also uses the original engine to honor
the indicator setting. Activity creation, dismissal and expiry update that selection
without changing saved preferences. Trips retain their separate indicator setting.

## Optional tracking policies

These controls are independent of Usage Presets and keep their values when a preset changes.
A new install starts with Retry Stalled Updates, Relaunch Monitoring, Keep Always Access Active,
Reject Jumps, Background Uploads and Retry When Back Online on; the others default off, and an
existing install keeps its choices. Each section has an info button explaining
its behavior and limits.

- **Tracking & Accuracy → Advanced → Motion Assist** provides motion-assisted
  recovery, a separate choice to resume a radius pause on movement, and
  configurable confidence. Allow Motion & Fitness in Settings → Permissions. Motion describes
  activity; it does not improve GPS accuracy or wake a suspended app by itself.
  Recorded GeoJSON motion labels use the activity at the fix's timestamp.
- **Advanced → Adaptive Tracking** can lower requested accuracy after a confirmed stop.
  Dwell, cluster radius, confirmation accuracy, idle accuracy and exit radius
  are configurable. Motion confirmation is required by default; without it,
  tracking stays detailed. You can choose GPS-only confirmation instead. Coarse
  updates continue and an exit region with Always access helps restore detailed
  tracking, but departure detection can be delayed. Trips require a separate
  opt-in. While moving, the saved accuracy and engine settings apply.
- **Tracking & Accuracy → Save When Any Limit Is Met** changes saved-point selection
  from distance AND time to distance OR time OR a configurable turn. Only
  enabled thresholds participate. A turn requires a usable course while moving.
  These are recording rules, not guaranteed GPS delivery intervals.
- **Reject Implausible Jumps** compares displacement, elapsed time and both
  fixes' reported uncertainty against a configurable speed limit (100 m/s by
  default). A fix whose own GPS speed, measured from the Doppler shift rather than
  its position, covers the move raises the limit to twice that speed, so flights
  pass while jumps, whose GPS speed stays low, do not. A second nearby fix at least
  one second later can confirm a relocation. It preserves original coordinates and
  timestamps.
- **Trips → Ask to End Trip When Stopped** sends one notification per
  stop during a trip: 75 m for 5 minutes, or 10 minutes without Motion & Fitness
  access. Its End Trip action ends the trip, and its Health workout, at the time
  you stopped. Turning it on asks for notification permission; it does not need
  the Notifications setting.
- **Sending → Send Only on Wi-Fi** holds the sends WhereWolf starts itself while
  the phone is on cellular or a personal hotspot, and sends them once it is on
  Wi-Fi. Wi-Fi in Low Data Mode still sends, and iCloud Drive saves are not
  held. Send Now, widgets, Shortcuts, Control Center, the Live Activity and the
  watch always send. Tracker's send button shows a Wi-Fi symbol while points wait, and Details gives the reason.
- **Sending → Background Uploads** asks iOS for network-connected processing
  time when an eligible queue remains. iOS decides when it runs. **Retry
  When Back Online** separately retries a network failure when an observed
  connection returns. Both reuse the existing uploader, acknowledgment rules
  and queue. Server Retry-After and authentication blocks remain in force.
- **Background Reliability → Keep Always Access Active** retains an iOS 18+ authorization
  session while continuous tracking is enabled and Always access is already
  granted. It does not request a permission upgrade or guarantee execution.
- **Background Reliability → Relaunch Monitoring** adds significant-change
  monitoring alongside Standard tracking and trips. It requires
  Always access and device support. This gives iOS another opportunity to relaunch WhereWolf after system termination; it cannot promise a wake interval or bypass
  force-quit. The page also shows the system Background App Refresh status.
- **Background Reliability → Retry Stalled Updates** checks for
  missing updates or old readings while continuous tracking is expected. The default wait
  is two minutes, adjustable from one to thirty minutes. It makes at most three
  attempts per app session without a fresh fix, waiting longer between attempts.
  Fresh locations reset the limit even when point filters reject them. Stop,
  automatic pauses, stationary radius pauses, adaptive power saving and lost
  permission prevent retries. The check cannot wake a suspended app or recover
  points that were never received.
- **Troubleshooting → Location Log** shows the current update status, retry count
  and Retry Location Updates Now. Its **Save Location Log** switch defaults off,
  independently of retries, and keeps up to 200 events for seven
  days in a protected, backup-excluded local file. Entries describe observed gaps,
  retries and reasons points were skipped. They contain no coordinates, server
  addresses or credentials. Share and clear actions are explicit; turning the log
  off stops new entries and preserves saved ones. The log cannot prove why iOS
  stopped running the app.

Received location batches automatically request a short background execution
allowance before saving. It covers the queue commit and waits for local history
and Health route writes already queued by that batch. Completion and expiration
end the allowance once. This protects received data without changing upload
acknowledgments, point filters, presets, reminders or Live Activity appearance.

Tracker's expanded details distinguish the last received fix, last saved point
and last successful upload, and show adaptive state and held-back jump counts.
The compact drawer stays unchanged. Core Location, storage and uploads continue
independently of scene visibility.

## Background helpers

Settings → Live Activities and Settings → Background Reliability hold helpers that follow
Start/Stop Tracking:

- **Tracking Live Activity** defaults to Blank for new installs; saved choices
  remain. Minimal shows a location icon in the Dynamic Island. Status adds the
  last successful send in its expanded view. Blank keeps the Island empty.
  **Lock Screen Card** defaults off. Blank with the card off uses an app-only
  activity with no Lock Screen widget, and the original location engine with
  Always access and the background indicator off. Turning the card on uses the
  widget-backed activity, supporting background live updates like Minimal.
  Minimal and Status always include the card. It shows tracking status, the last
  fix, the last successful send, queued records and **Send Now**. During a trip
  it adds mode, distance, live duration and **End Trip**; the trip line is omitted
  while a separate trip Live Activity is active. Fix and queue growth changes
  update about once a minute; sends, queue drains and trip/status changes update
  promptly. The existing reminder deadline can show **Open WhereWolf** in orange;
  no additional alerts are scheduled. iOS controls Live Activity presentation.
- **Trip Live Activity**, on the same page and linked from Trips, shows a separate
  trip card with elapsed time, distance, speed, **Send Now** and **End Trip**.
- **Hide While Audio Plays** defaults off and needs Always location access.
  It ends the tracking Live Activity, and the trip one if **Also Hide Trips** is on, when two audio checks at least
  15 seconds apart find another app playing audio, freeing the Island for iOS
  to choose another app. Short sounds between checks are ignored. Checks run
  on existing location, lifecycle and activity events and received audio
  notifications, with one follow-up to confirm each change. It reacts within
  about 15 seconds while WhereWolf runs in the background (moving or with
  Silent Audio on). While iOS has it suspended, it reacts at the next location
  update or when you open the app. When audio stops, the same confirmation lets
  WhereWolf try once to restore each activity in the background. If iOS refuses,
  the activities may return only when WhereWolf is next opened. Indicator-off
  tracking falls back to the original location engine while hidden. WhereWolf's own silent audio
  does not count and keeps its existing behavior. This setting is included in optional settings sync.
- **Ask to Reopen When Audio Stops** appears under Hide While Audio Plays and
  defaults off. After audio has stopped for 15 seconds, if restoring an activity
  is refused or must wait for the foreground, it schedules one silent notification
  five minutes later, without sound or vibration: “Music stopped — Open WhereWolf to bring back its Live Activity.”
  iOS can deliver it while WhereWolf is suspended; tapping it opens the app and
  lets the activity return. The prompt is removed when audio resumes, you open
  WhereWolf or tap Restart Background Features, an activity returns, either switch turns off, Always
  access is lost, tracking stops, or no activity remains to restore. It is
  included in optional settings sync and needs existing notification permission. Use its inline Allow
  button to request permission; it never asks from the background. It works
  independently of Notifications and Problems Only and leaves the missed-update
  reminder's deadline unchanged.
- **Silent Audio**, in Background Reliability, is experimental, defaults off and is left out of App Store builds. It loops digital silence through
  the audio playback session and mixes with other audio. Calls can interrupt it.
  While playing, a 30-second health check detects unexpected stops. Recovery is
  limited to three attempts with 2, 4 and 8 second delays; a minute of stable
  playback resets that budget. Calls and audio-service loss suspend recovery.
  If playback remains paused afterward, use Restart Background Features. It uses
  no microphone and may increase battery use.

The Live Activity uses the deadline of WhereWolf's existing ten-minute location
reminder. If that deadline passes, Status and Minimal show the same request to
open WhereWolf in the Dynamic Island; Blank stays empty. Tapping the activity
opens Tracker. Rescheduling or canceling the reminder updates the
activity's deadline. The existing notification remains enabled by its own setting.
This is a missed-update warning, not proof that the app was killed or the server
is offline. The reminder is off when stationary stopping is configured and while
Adaptive Tracking holds a confirmed stop. While updates are quiet for a known reason
and WhereWolf is still running, it moves the deadline on every four minutes: Motion &
Fitness says the phone is still, or the requested accuracy is 100 m or coarser and
Silent Audio is off.

The notification also offers **Resume Tracking**, on the iPhone and when iOS
forwards it to an Apple Watch. The action runs on the iPhone in the background,
restarts location updates and needs no watch app. It respects Stop and pauses.
iOS generally does not relaunch an app that was force-quit.

Activities can be dismissed or disabled, and expire after at most eight active
hours. Open WhereWolf or use Restart Background Features to request another. The
app cannot update an ended activity after it has been killed; iOS controls when
it renders the warning from the previously supplied deadline.

WhereWolf uses a relevance score of zero and sends no Live Activity alerts.
[ActivityKit relevance scores](https://developer.apple.com/documentation/activitykit/activitycontent/relevancescore)
rank activities from the same app. iOS chooses the main Island and detached
bubble across apps, so WhereWolf cannot reserve the main Island for Music or
force its own activity into the smaller presentation.
Hide While Audio Plays instead ends WhereWolf's activities while other audio is
detected using [Apple's other-audio state](https://developer.apple.com/documentation/avfaudio/avaudiosession/isotheraudioplaying).

These helpers require tracking to be enabled with location access and an active
tracking mode, visits, or a trip. An active Live Activity supports live location
updates without an extra indicator session when the indicator is off. The
original engine uses `CLLocationManager`'s indicator control. Stationary pausing,
the upload queue and server payloads stay unchanged. These helpers do not
guarantee continuous execution or bypass force-quit.
Apple documents background audio for audible playback, so a silent keepalive may
not meet App Store review requirements. See the [battery audit](battery-audit.md)
for what it costs and what remains unmeasured.
