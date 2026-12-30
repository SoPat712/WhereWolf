# User guide

- [Set up](#set-up)
- [The map](#the-map)
- [Looking back](#looking-back)
- [Trips](#trips)
- [Where your data goes](#where-your-data-goes)
- [Dawarich](#dawarich)
- [Wi-Fi Places](#wi-fi-places)
- [Siri, widgets and Apple Watch](#siri-widgets-and-apple-watch)
- [When something looks wrong](#when-something-looks-wrong)
- [Backup and sync](#backup-and-sync)

## Set up

The Setup Guide opens on first launch and stays available as the first row in Settings. It walks through permissions,
where to save your locations, how much detail to record, and Live Activities. Skip moves one step on; hold it for Skip
All.

- **Location access.** While Using records while the app is open or a trip is running. **Always** keeps recording when
  the app isn't open, and lets iOS relaunch WhereWolf after it closes it. Turn on Precise Location for usable routes.
- **Preset.** Everyday Detailed suits most people. The [tracking guide](tracking-guide.md#usage-presets) compares all
  six, and Settings → Saved Profiles keeps your own.
- **Destination.** Choose a server, iCloud Drive, or keep everything on the phone. You can change it later in
  Settings → Destination.

**Start Tracking** on the last page begins recording. Finish Without Tracking and Skip All leave it off.

## The map

Tracker and Trip share one map. Drag the drawer up for its controls and down to get the map back.

- **Start Tracking / Stop Tracking** turns recording on and off. Stopping keeps points that haven't been sent.
- **The paper plane** sends waiting points now. It turns into Retry Now, with an orange symbol, while sending is
  held up; Details says why.
- **Details** shows the current fix, the last saved point, the last upload and how many points are waiting.
- **Location button** flies back to you. While the map follows you, tap it again to turn the map with the direction
  you're facing.
- **Map style, + and −** sit in the same column. A compass appears while the map is turned; tap it for north.

## Looking back

The timeline in the Tracker panel is your history. The blue needle marks the moment shown on the map, and the line
under the timeline says where you were.

- **Drag** right to go back in time and left to return. Tap **Live** to come back to now.
- **Day, Week, Month, Year** and **All** show that much time around the needle. Pinch for anything in between.
- **Tap** a place, a day or a month to fill the timeline with it. Tap anywhere else on the timeline to go there.
- **Hold** for a moment, then slide, to scrub precisely. Coarse scrubbing snaps to arrivals and departures.
- **The date** opens **Go To**: a calendar with each day's stops and movements.
- **Play** replays the route from 0.25× to 50×. Long waits are shortened, and the buttons beside Play jump to the next
  or previous arrival or departure.

Blocks are places you stayed and the blue line is you moving. A dashed line is ten minutes or more without a location,
and a red line under the timeline is a trip you recorded. In Week and longer, each bar is a day, a month or a year: the
taller it is, the farther you went. The location button switches between following the marker and showing the whole route.

History stays on your phone for the time set in Settings → History & Replay: 24 hours to 7 days, 7 days on a new
install. A longer window keeps future points longer; it can't bring back expired ones.

## Trips

Open Trip, pick a mode and tap **Start Trip**. The card shows time, distance, average speed or pace, top speed and
climb. **End Trip** saves a summary and sends it with the trip's points. On the Lock Screen it asks first. Edit, at the end of the modes, adds, hides and
reorders them.

Recent Trips lists the last three, and See All the last twenty. Tap one to see it on the map in red, while its points
are still in your history. With a Dawarich server, older trips open too: their points load from the server. See All also
lists the trips Dawarich found in your points, marked with a cloud; scroll down for earlier months. Trips shorter than
30 seconds aren't listed, but their points are kept.

Settings → Trips has the options for recording during trips: accuracy, filters, keeping the screen on, the trip Live
Activity, and **Ask to End Trip When Stopped**, which sends one notification after you've stayed in one place.
Automatic pausing can end a trip, so leave it off if you'd rather end trips yourself.

## Where your data goes

Settings → Destination decides where locations are saved:

- **Server.** Enter its address and token, scan a QR code, or open a setup link from the server. **Test Connection**
  sends one real point and shows the server's answer.
- **iCloud Drive.** Saves files to a WhereWolf folder, one per day or per trip.
- **Not Set.** Everything stays on the phone.

Points wait on the phone until the server confirms them. Settings → Sending sets how often they're sent and how many
at a time. **Send Only on Wi-Fi** holds automatic sends on cellular; Send Now always sends.

Apple Health is separate. Turned on, it saves the trip modes you choose as workouts with routes, and can
[import routes](workout-import.md) recorded by other apps.

## Dawarich

In Settings → Destination, scan the QR code from your Dawarich account page, check the server on the review card and
tap Use This Server. With Dawarich connected:

- the timeline reaches back to your first day on the server, downloading days as you look at them;
- places and confirmed visits from Dawarich name your stops;
- an **Insights** tab shows your years: distance, active days, countries, cities, places, photos and digests,
  in the distance unit you chose in Dawarich. Tap a place to see it on the map.

WhereWolf only reads this from your server. Settings → History & Replay shows what is saved on the phone and clears it.

## Wi-Fi Places

GPS wanders indoors. A Wi-Fi Place ties network names to a point on the map: while you're connected nearby, WhereWolf
records that point, or nothing, instead of the wandering fixes. Add one in Settings → Wi-Fi Places. iOS only reveals
the network you're connected to, so other names have to be typed.

Each place can notify you **When I Arrive** and **When I Leave**. Both start off and work while tracking or a trip is on.
You've arrived once the phone joins one of the place's networks there, and left once you're about 300 m away.

## Siri, widgets and Apple Watch

- **Siri and Shortcuts** can start and end trips, turn tracking on and off, and send now: "Start a walk in WhereWolf".
- **Widgets** show today's distance and points or your tracking status, and start a trip in your current mode or the one
  before it; **controls** start and end trips from Control Center.
- **Live Activities** put the trip, with its route, on the Lock Screen and in the Dynamic Island.
- **Apple Watch** starts and stops tracking and trips, sends points and changes the preset. It controls the iPhone and
  needs it in range; it doesn't record by itself.

## When something looks wrong

- **Gaps in a route.** Settings → Coverage shows when points were recorded, paused or missing. Check Always access,
  Precise Location and Background App Refresh first, then the filters in Tracking & Accuracy. Swiping WhereWolf out of
  the app switcher stops recording until you open it again.
- **Points aren't sending.** Details and Settings → Sending show the reason and the next retry. Test Connection shows
  the server's answer.
- **Settings got tangled.** Restore Recommended Settings brings back a new install's recording setup and keeps your
  history, places and server.
- **Still stuck?** [Open an issue](https://github.com/SoPat712/WhereWolf/issues) with your iOS version and the WhereWolf
  version from the bottom of Settings. Leave out your location history and server details.

## Backup and sync

Settings → Backup & Sync exports your settings as a file and imports one after showing what would change. The file
includes your server address and token unless you turn that off, so keep it private. It never contains locations, trips
or Health data.

iCloud sync is optional and off by default. It keeps settings the same across your iPhones; the server address and token
travel through iCloud Keychain. Tracking on/off and permissions stay separate on each phone.
