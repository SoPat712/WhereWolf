# Server API

WhereWolf posts location data to the configured endpoint in Overland's format.

Endpoint URL templates use values from the most recent location update:

* `%TS` - Timestamp (ISO 8601, e.g. `2023-12-05T16:50:25Z`)
* `%LAT` - Latitude
* `%LON` - Longitude
* `%SPD` - Speed in meters per second (negative means invalid)
* `%ACC` - Accuracy (horizontal) of location in meters
* `%ALT` - Altitude in meters
* `%BAT` - Battery percent (e.g. `0.8` for 80%)

For example, you can use the URL below to receive all the data in the query string:

```
https://example.com/input?ts=%TS&lat=%LAT&lon=%LON&acc=%ACC&spd=%SPD&bat=%BAT&alt=%ALT
```

The POST request body will be a JSON object containing a property `locations` which is an array of GeoJSON objects. The default batch size is 200 but can be set in the settings. This request will look something like the following:

```
POST /api HTTP/1.1
Authorization: Bearer xxxxxx
Content-Type: application/json

{
  "locations": [
    {
      "type": "Feature",
      "geometry": {
        "type": "Point",
        "coordinates": [
          -122.030581, 
          37.331800
        ]
      },
      "properties": {
        "timestamp": "2015-10-01T08:00:00-0700",
        "altitude": 0,
        "speed": 4,
        "horizontal_accuracy": 30,
        "vertical_accuracy": -1,
        "motion": ["driving","stationary"],
        "pauses": false,
        "activity": "other_navigation",
        "desired_accuracy": 100,
        "deferred": 1000,
        "significant_change": "disabled",
        "locations_in_payload": 1,
        "battery_state": "charging",
        "battery_level": 0.80,
        "device_id": "",
        "wifi": ""
      }
    }
  ],
  "current": { ... }, (optional)
  "trip": { ... } (optional)
}
```

If you've configured an access token, it will be sent in the HTTP `Authorization` header preceded by the text `Bearer`.

The properties on the `location` objects are as follows:

* `timestamp` - the ISO8601 timestamp of the `CLLocation` object recorded
* `altitude` - the altitude of the location in meters
* `speed` - meters per second
* `course` - direction of travel in degrees
* `horizontal_accuracy` - accuracy of the position in meters
* `vertical_accuracy` - accuracy of the altitude in meters
* `speed_accuracy` - accuracy of the speed in meters per second, or -1 if speed is unknown
* `course_accuracy` - accuracy of the course in degrees, or -1 if speed is unknown
* `motion` - an array of motion states detected by the motion coprocessor. Possible values are: `driving`, `walking`, `running`, `cycling`, `stationary`. A common combination is `driving` and `stationary` when the phone is resting on the dashboard of a moving car.
* `battery_state` - `unknown`, `charging`, `full`, `unplugged`
* `battery_level` - a value from 0 to 1 indicating the percent battery remaining
* `wifi` - If the device is connected to a wifi hotspot, the name of the SSID will be included
* `device_id` - The device ID configured in the settings, or an empty string
* `unique_id` - If "Unique ID" is enabled, the device's Unique ID as set by Apple

The following properties are included only if "Include Air Pressure" is on, Motion & Fitness access is allowed and the
phone has a barometer. They come from the reading nearest to the point's time, at most 30 seconds away:

* `pressure` - air pressure in kilopascals
* `absolute_altitude` - altitude above sea level in meters, worked out by iOS from pressure and other sensors
* `absolute_altitude_accuracy` - accuracy of that altitude in meters

OwnTracks records carry the pressure as `p`.

The following properties are included only if the "Include Tracking Stats" option is selected:

* `pauses` - boolean, whether the "pause updates automatically" preference is checked
* `activity` - a string denoting the type of activity as indicated by the setting. Possible values are `automotive_navigation`, `fitness`, `other_navigation` and `other`. This can be set on the settings screen.
* `desired_accuracy` - the requested accuracy in meters as configured on the settings screen.
* `deferred` - the distance in meters to defer location updates, configured on the settings screen.
* `significant_change` - a string indicating the significant change mode, `disabled`, `enabled` or `exclusive`.
* `locations_in_payload` - the number of locations that were sent in the batch along with this location

## Response

Your server must reply with a JSON response containing:

```json
{
  "result": "ok"
}
```

This indicates to the app that the batch was received, and it will delete those points from the local cache. If the app receives any other response, it will keep the data locally and try to send it again at the next interval.

If your server cannot return this JSON, enable **Accept Any Successful HTTP Response**
under **Settings → Destination** in WhereWolf. Any successful HTTP 2xx response then
acknowledges the batch.

## Configuration by server response

The server can change the settings listed below through its upload response.
The example lists accepted alternatives; choose one value for each property.

```json

{
  "result": "ok",
  "set": {
    "send_interval": "1s|5s|10s|15s|30s|1m|2m|5m|10m|30m|off",
    "send_wifi_only": true|false,
    "trip_mode": "walk|run|hike|bicycle|ebike|cargobike|scooter|skate|ski|snowboard|sleigh|car|taxi|selfdriving|bus|tram|metro|train|monorail|gondola|funicular|boat|plane",
    "main": {
      "tracking_mode": "off|standard|significant|both",
      "visit_tracking": true|false,
      "desired_accuracy": "nav|best|10m|100m|1km|3km",
      "activity_type": "other|car|fitness|nav|boat|air",
      "background_indicator": true|false,
      "pause_automatically": true|false,
      "logging_mode": "all|latest|owntracks",
      "batch_size": 50|100|200|500|1000,
      "discard_no_gps": true|false,
      "discard_stationary": true|false,
      "resume_with_geofence": "off|100m|200m|500m|1km|2km",
      "min_distance": "off|1m|10m|50m|100m|500m",
      "min_time": "1s|5s|10s|30s|1m|5m",
      "max_accuracy": "off|10m|50m|100m|500m|1000m",
      "stop_radius": "off|10m|20m|50m|100m|200m",
      "stop_time": "1min|2min|5min|10min|20min"
    },
    "trip": {
      "ask_to_end_when_stopped": true|false,
      "desired_accuracy": "nav|best|10m|100m|1km|3km",
      "activity_type": "other|car|fitness|nav|boat|air",
      "background_indicator": true|false,
      "prevent_screen_lock": true|false,
      "logging_mode": "all|latest|owntracks",
      "batch_size": 50|100|200|500|1000,
      "discard_no_gps": true|false,
      "discard_stationary": true|false,
      "min_distance": "off|1m|10m|50m|100m|500m",
      "min_time": "1s|5s|10s|30s|1m|5m"
    }
  }
}
```

Most values are strings; batch sizes are numbers and toggles are booleans.
`stop_time` uses `min`, unlike the other durations. `boat` needs iOS 27. A trip treats
`owntracks` as `all`.

The `main` settings control normal tracking; `trip` settings apply during a trip.

Setting `send_interval=off` disables automatic uploads. The server cannot send
another configuration response until the app makes a request, so the user may
need to re-enable sending or tap Send Now. Setting `tracking_mode=off` disables
standard and significant-change updates; visits remain a separate setting.

Include only the properties you intend to change. Repeating settings in every
response can overwrite choices made in the app.

The optional `set.advanced_tracking` dictionary accepts numeric and boolean
policy values independently of `main` and `trip`. For example:

```json
{
  "result": "ok",
  "set": {
    "advanced_tracking": {
      "any_threshold": true,
      "turn_degrees": 25,
      "reject_jumps": true,
      "maximum_speed": 100
    }
  }
}
```

Omitted advanced keys retain their saved values. Unknown keys, nonnumeric values
and nonfinite numbers are ignored; numeric values are clamped to the ranges in
[tracking policies](tracking-improvements.md). A response's settings are reconciled together, avoiding repeated
acquisition restarts for each property.

## Current Location

When the queue contains more records than the batch size and a latest fix is
available, a GeoJSON request also includes `current`. This field describes that
fix even while older records are being uploaded. A backend can use it to display
the current position without waiting for the backlog to clear.

## Current Trip

If a trip is active, an object called `trip` will be included in the request as well, with information about the current trip. This object will contain the following properties:

* `distance` - current trip distance in meters as calculated by the device
* `mode` - the trip mode as a string
* `current_location` - a `location` record that represents the most recent location of the device
* `start_location` - a `location` record that represents the location at the start of the trip
* `start` - an ISO8601 timestamp representing the time the trip was started. this may be slightly different from the timestamp in the start location.

The summary record of a finished trip also has `steps`, `floors_ascended` and `floors_descended` when Motion & Fitness
access is allowed and the phone counted them.

## Setup links

A setup link opens WhereWolf and saves the endpoint, token, device ID, and
unique-ID preference:

```
wherewolf://setup?url=https%3A%2F%2Fexample.com%2Fapi&token=1234&device_id=1&unique_id=yes
```

Setup links that servers generate for Overland, starting with `overland://`, work the
same way.

Query parameters:

* `url` - the receiving HTTP(S) endpoint
* `token` - the access token
* `device_id` - the user-defined device identifier
* `unique_id=yes` - enable the vendor identifier in supported records

## Profile files and links

Settings → Saved Profiles shares a profile as a JSON file with the extension `.wherewolfprofile`:

```json
{
  "wherewolf_profile": 1,
  "kind": "trip",
  "name": "Bike Ride",
  "settings": {
    "desired_accuracy": "best",
    "activity_type": "fitness",
    "min_distance": 10
  }
}
```

`kind` is `tracking` or `trip`. The names and values in `settings` are the ones the server response uses, and a profile
changes only the settings it holds. The same profile can be a link, to put on a web page or in a QR code:

```
wherewolf://profile?kind=trip&name=Bike%20Ride&desired_accuracy=best&activity_type=fitness&min_distance=10
```

Opening a file or a link asks before adding the profile, and never switches to it. Overland's `.overlandprofile` files
and `overland://profile` links work too.

## Home Assistant

Set Logging Mode to OwnTracks to use Home Assistant's
[OwnTracks integration](https://www.home-assistant.io/integrations/owntracks/).

OwnTracks sends one queued point per request, including delivered historical
fixes, and drains remaining records after success. Any `2xx` acknowledges an
OwnTracks message; Recorder normally returns `[]`. GeoJSON records retain their
existing format and acknowledgment rule. Only Latest preserves events and trip
summaries while replacing older location fixes.

In WhereWolf's server setup, set the "Device ID" to the OwnTracks topic you want, for example "username/device". This will be appended to the string "owntracks/" for the topic URL. Use the "Access Token" field for your Home Assistant username.
