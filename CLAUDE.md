# Turas iOS app: notes for coding agents

SwiftUI app (iOS 17+, Swift 5.9 language mode, no dependencies) showing live Dublin and
Irish buses, Luas and trains. All transit data comes from the Turas server
(github.com/markb-1/turas-server); the app bundles only fallbacks and route shapes.

## Build and test

```bash
brew install xcodegen
# Create Configuration/Debug.xcconfig and Release.xcconfig (see README); never commit them.
xcodegen generate                      # project.yml is the source of truth
xcodebuild test -project Turas.xcodeproj -scheme Turas \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

- `Turas.xcodeproj` is generated and gitignored. Edit `project.yml`, never the project.
- CI (`.github/workflows/ci.yml`, macos-26-intel) writes placeholder xcconfig files,
  runs `xcodegen generate` and the unit tests on the newest iPhone simulator. It runs once
  per pull request and again on `main` after a merge; changes to Markdown and `docs/` alone
  skip it. It does not run the UI tests: GitHub's Intel Macs vary too much in speed.
- Before merging an app change, run the tap-through UI tests (`HomeSmokeTests`,
  `JourneySmokeTests`, `SavedSmokeTests`) locally, or with `gh workflow run CI --ref <branch>`
  ("home" runs every UI test the other jobs don't name). When a screen changes, run the
  screenshot tests too (`-f tests=pictures`); name any new `*ShotsTests` class in `ci.yml`.
  Local test runs need macOS developer mode (`DevToolsSecurity -status`), or they hang as
  the app launches.
- Never commit `Configuration/*.xcconfig`: they hold the server URL and API key.
- `Supporting/Info.plist` is shared by both configurations and has no ATS settings. When
  `TURAS_SERVER_URL` is `http://`, the `Supporting/add-ats-exception.sh` build phase adds
  an exception for `TURAS_SERVER_HOST` to the built plist (Xcode does not expand build
  settings in plist keys, so `$(TURAS_SERVER_HOST)` as a source key never matches).
  Release builds warn while the server is plain HTTP. The phase lists the built plist as an
  input so that it runs after Xcode writes it; without that, incremental builds could drop
  the exception, and every request then failed with "Can't reach Turas".
- `Resources/PrivacyInfo.xcprivacy` declares no tracking, no collected data and one
  required-reason API (`UserDefaults`, CA92.1, for `FavouritesStore`). Coordinates and
  search text go to the server only to answer the request, and its request log leaves out
  the query string. Update the manifest if any of that changes.
- UI tests (`-only-testing:TurasUITests`) launch the app with `TURAS_UITEST_STUB=1`, so
  Debug builds answer from `UITestStubServer` and a canned place search (no server or
  network). Stub runs keep saved items and the last tab in their own defaults suite,
  emptied at each launch unless `TURAS_UITEST_KEEP_SAVED=1`. `TURAS_UITEST_HOLD_NOTE=1` keeps
  "Saved · Undo" up for a minute, for slow machines. `TEST_RUNNER_TURAS_UITEST_LIVE=1 xcodebuild test ...` runs them against the
  real server and MapKit. Set the simulator's location first
  (`xcrun simctl location <id> set 53.3441,-6.2595`); to see the priming card again,
  `xcrun simctl privacy <id> reset location com.turas.Turas`.
- Stub runs keep routes and stops in memory only. Older Debug builds wrote the stub's
  answers to `Caches/StaticData` for 7 days, so a simulator that ran them needs
  `xcrun simctl uninstall <id> com.turas.Turas` once before a live run.
- Some agent environments have no Swift toolchain. If you cannot compile, say so, keep
  changes small and reviewable, and rely on CI.

## Releasing

- **Server:** a merge to turas-server `main` deploys to production automatically (its
  `.github/workflows/deploy.yml` runs a trial on the VM, swaps the binary in, health-checks
  it and rolls back on failure). Never copy binaries to the VM by hand. The turas-server
  README ("Continuous deployment") and CLAUDE.md ("Deploying") have the details.
- **App:** releases are built from Xcode; there is no app pipeline. Released versions keep
  calling the production server, so a feature that needs a server change ships in this
  order: merge the server change (backward compatible) and see its Deploy run go green,
  copy any changed contract fixtures here, then release the app.

## Architecture

```
Turas/
  TurasApp.swift            entry point; AppDependencies creates the services once
  Config.swift              Info.plist -> ServerConfig (nil -> ServerNotConfiguredView)
  Theme.swift               colour tokens (Assets.xcassets, light/dark), line colours, metrics
  Formatting.swift          departure/arrival text, VoiceOver labels, error text (unit tested)
  JourneyFormatting.swift   journey clocks, leave text, verdicts, VoiceOver labels, bar segments
  Models/                   Vehicle, StopArrival, RouteStop, RouteShape, RouteRef, TransitRoute,
                            TransportMode, Nearby (NearbyResponse...), Search (SearchResponse...),
                            Stop (Station, StopInfo, StopDepartures, StopTarget),
                            RouteLabelling (shared operatorLabel/headsign(for:) for
                            TransitRoute and RouteSearchResult), MapLayout (pin merging,
                            names and route stop thinning by the camera's scale), Saved
                            (SavedStop, SavedRouteStop, SavedPlace, SavedList, HomeTab),
                            Journey (Journey, Way, Leg), Ride (RidesResponse, one journey leg), ConnectionPlanner
                            (pairs a journey's legs and judges each change; pure)
  Services/
    TurasServerService      actor; the only HTTP client (x-api-key header)
    StaticDataStore         actor; routes/stops from server -> disk cache -> bundle
    RouteStopService        actor; bundled route_stops.json
    RouteShapeService       actor; bundled route_shapes.json, each route's lines decoded on first use
    PlaceSearchService      PlaceSearching; MapKitPlaceSearch (MKLocalSearch) limited to Ireland,
                            addresses and points of interest as two requests
    LocationService         @MainActor CLLocationManager wrapper; LocationProviding
    AppClock                now + sleep, injected into the models; ServerClockOffset
                            (server Date header minus device clock) corrects `now`
    FavouritesStore         @MainActor recents, saved stops, routes and journeys (`turas.saved.v1`), last tab
    StationStore            @MainActor Luas and train station lists from /stations, one fetch per mode per session
  ViewModels/               HomeModel, NearbyModel, SearchModel, StopModel, RouteFocusModel, SavedModel,
                            JourneyModel (the journey view's map), JourneyBuilderModel (Then…)
                            (all @MainActor)
  Views/Home/               HomeView, DepartureTimeline, SavedListView, SearchResultsView, StopView,
                            RouteFocusView, JourneyView (and JourneyEditView), JourneyBuilderView
  Views/Components/         RouteBadge, TimeStack, DepartureCard, JourneyCard (and WayBar), StopPin (and RouteStopDot),
                            VehicleMarker, CentreMarker, ModeTabs, SearchField, PrimingCard,
                            StatusBanner, SaveStar (and SaveNoteView)
TurasTests/                 XCTest unit tests; Fixtures/ holds the contract JSON;
                            Support/ has ManualClock, waitUntil and the fake sources
TurasUITests/               XCUITest smoke test (screenshots as attachments); MapShotsTests,
                            live only, shoots every map view for review
```

### Home screen

`HomeModel.screen` is the single source of truth: `.timeline`, `.search`, `.stop(StopTarget)`
or `.focus(RouteFocusTarget)`. Under `.timeline` and `.search`, `HomeModel.tab` (`HomeTab`:
Saved, Bus, Luas, Train) picks the timeline of `mode` or the Saved list.

| State | Map shows | Bottom half | Polling |
|---|---|---|---|
| `.timeline` | a fixed centre marker (drawn in `Theme.ink`), a faint circle of the mode's radius (300 m bus, 800 m Luas/train), and pins from `HomeModel.mapPins`: bus stops from `/nearby`'s `stops`, Luas/train stations from `/stations` | mode tabs + rows sorted by first time | `/nearby` 30 s |
| `.timeline`, tab Saved | the map where it was, no marker or circle; the saved stops as starred pins | Saved tabs + Routes (`DepartureCard`s) and Stops (next two routes) | `/arrivals` per saved route, `/departures` per saved stop, 30 s (`SavedModel`) |
| `.search` | unchanged | Routes to <query> / Routes / Stops / Places (8 each) | none (250 ms debounce) |
| `.stop` | the same pins, centred on the stop with its pin highlighted (added if it is not among them); no marker or circle | stop name, "Stop 7602 · 240 m" (the "Stop <code>" part for bus only; Luas and train show just the distance; several bus stops say "4 stops" instead), one row per route, direction and destination with its next 3 times (`StopModel`) | `/departures` 30 s |
| `.focus` | one direction's bundled shape (line colour, brand for buses, on a casing), its stops on that line, its vehicles, the stop | route, destination, stop, next times, ⇄ | vehicles + arrivals 30 s |
| `.journey(id)` | each leg's part of its line (from its stop to where you get off), those stops, and leg 1's vehicles on the listed trips | name, Edit, 3 connections per way by arrival | the Saved tab's polling (`/rides` per leg), vehicles 30 s |

- Map markers are anchored at their centre, so a stop's dot is on the stop. `MapLayout`
  works in screen points at the camera's scale (`metresPerPoint`, in 20% steps): pins
  within 14 pt are one dot (a second dot behind it; tapping zooms in until they part,
  `HomeModel.spread`), bus pins go beyond 6 m/pt (the open stop never does), names show
  where they fit from 1.2 m/pt for bus stops and 8 m/pt for stations, and route stops keep
  24 pt apart and go beyond 12 m/pt. A vehicle is a small disc in the line's colour with
  the mode's icon and a notch pointing along its bearing; VoiceOver says route and heading.
- The map is half the screen without the keyboard. The keyboard covers the foot of the map
  instead of resizing it (a map resizing as a search result opened route focus lost its
  camera move and stop pins).
- The Luas and Train tabs zoom out to fit their 800 m circle, and Bus back in, unless the
  user's own zoom already shows the circle (`HomeModel.span(for:)`).
- The timeline follows the map: `HomeView` reports `onMapCameraChange(.onEnd)`, and
  `NearbyModel` fetches 0.6 s later if the centre moved more than 50 m. The marker lifts
  while the map moves (`.continuous`) and drops when it settles. Opening the stop view or
  route focus pauses the timeline and saves the camera; closing the last of them restores both.
- Tapping a pin or a stop search result opens the stop view (`HomeModel.openStop`); tapping
  another pin switches stop. A stop view has one mode (the tab's, or the search result's own
  mode when the tab's does not serve it; the tab is not changed). A row opens route focus
  over the stop view (the stop model pauses); back returns to the stop view, back again to the
  timeline. A 404 from `/departures` shows "This stop is no longer in the timetable" and ends
  polling; an empty answer shows "Nothing leaving in the next 90 minutes".
- Luas and train pins come from `StationStore` (`/stations`, fetched on the first selection of
  the mode and kept for the session). While it loads or after it fails, `/nearby`'s stops are
  the pins and the next selection of the mode fetches again. Bus never asks for stations.
- Location: not determined shows the `PrimingCard` ("Allow location" / "Not now"; at
  the largest text sizes its words scroll above the buttons, which stay on screen);
  denied, restricted or "Not now" centres on O'Connell Bridge with "Showing city
  centre"; revoked while running keeps the map ("Location is off"). Returning to the
  foreground with authorisation asks for a fresh fix; the stop view's distance (which
  follows each new fix) and route focus's walking time use it only while authorised.
- Errors keep the last rows with "Updated N min ago" and Retry; 503 shows "Turas is
  starting up…" and retries; 429 retries silently on the next tick.
- Each render drops times more than 30 s past (`Upcoming`) in the timeline, stop view and
  route focus, hides rows with none left and re-sorts by the new first time, so kept rows
  never turn into a column of "Due".
- Search sends the timeline's place (`SearchModel.near`, set when the map settles on the
  timeline or search, and on return to the timeline; never the stop view's or route's camera).
  With it the server adds `routes_there` and merges same-named stops (`stop_ids`); both
  decode as optional, so an older server shows search as before.
- Search groups, in `SearchModel.Results.order`: "Routes to <query>" (badge, "towards
  <headsign>", "from <stop> · 4 min walk", operator only when two agencies share the name),
  Routes, Stops, Places. A query that folds (`SearchText.fold`, the server's normalisation)
  to a route's name puts Routes first. When routes there are listed, routes that matched
  only by a headsign (the two-ended "Glencullen ⇄ Dundrum Luas" rows) are hidden; an empty
  or absent `routes_there` hides nothing. The list hides the keyboard when scrolled.
- A route there opens route focus at its `from` stop in its direction, with
  `RouteFocusTarget.destinations` = its `headsigns`: the times and vehicles are narrowed to
  those (the row rule, with any of several destinations), so a short run is not offered.
- Search stop rows show their modes, "4 stops" for a row of several bus stops (a Luas or
  rail station's platforms are not counted), and distance from the map centre ("Bus · 1.2
  km"), which tells same-name stops apart. A merged row opens one stop view for all its
  stops (`StopTarget.memberIds`, one `/departures` request); a row opens route focus at the
  member it leaves from (`StopModel.focusStop(for:)`), placed at the first member's spot until
  the route's stop list has it.
- A first time is brand with a dot when `live` (a tracked vehicle), ink when `realtime`
  (a trip-update prediction, no vehicle) and muted when `timetable`; VoiceOver says
  "Live", "Estimated" or "Scheduled" (`Theme.timeColor`, `TimeStack`).
- A realtime or live first time 2 or more minutes late shows "3 min late" in `Theme.late`
  ahead of the later times (timeline and stop view), and its VoiceOver label says so. Route
  focus uses the same rule and text under each arrival's destination.
- Route focus colours and speaks an arrival by the same rule, from `StopArrival.source`: the
  server's optional `source` on `/arrivals`, else `is_live` (live or timetable) for a server
  without it or an unknown value.
- Route focus: arrivals alone decide its error and "Updated" text, and show as soon as they
  land; failed vehicles keep the last ones for 2 minutes. "No upcoming times at this stop"
  needs a good answer from the last 60 s (`RouteFocusModel.emptyState`); otherwise the panel
  shows the failure, including a 429 when there are no times to keep. Stops that failed to
  load are a failure too, and each refresh tries them again. ⇄ clears the old direction's times at once. A search result for
  a route that `/routes` lists in one direction opens in that direction without ⇄; a row
  whose direction the list lacks keeps ⇄ both ways. The walk shows up to 60 minutes; beyond that, the distance.
- Panning and then leaving (background, pin, row) within the 0.6 s settle keeps the new
  place as `NearbyModel.pendingCentre`; returning fetches it. At launch the map opens on the
  system's last fix when it is under 10 minutes old. A fix moves the map only if
  the user has not panned, zoomed or picked a place since it was asked for (at launch, on
  "Allow location" or near me); under an open stop or route it changes where back goes instead
  (`HomeModel.moveTimeline`). MapKit clears the camera position's region on the first pan
  only, so later ones are counted from `mapStartedMoving`. "Showing city centre" shows only
  within 300 m of it, and not on the Saved tab.
- Route focus opened from a row lists only the arrivals to the row's destination, plus the
  row's own trips (`RouteFocusTarget.rowTrips`), which an older server's mixed rows can send
  elsewhere. It lists everything after ⇄, from search, or when none matches
  (`RouteFocusModel.upcoming`).
- Route focus frames the stop, the line from 1.2 km before it to 400 m after, and the next
  vehicle coming within 5 km along the line (`RouteFocusModel.focusRegion`), raised clear
  of the search field. It does so as soon as its stops are loaded (or a retry finds them),
  again once if the first vehicles put the next one outside that, and after ⇄
  (`HomeModel.flipFocus`); never after the user has moved the map since opening it or
  since the last ⇄.
- Its map shows the vehicles by the arrivals' rule (`RouteFocusModel.mapVehicles`): from a
  row, those going to the row's destination (spelt either way, `DestinationMatch`), saying
  none, or on a listed trip; all of them when the times are not narrowed. The route's stops
  are those within 60 m of the drawn line (`lineStops`), so another branch's are left off.
- A route called "rail" (InterCity and others) shows and speaks as "Train" (`RouteName`). A
  cancelled first time has "Cancelled" beside it. A missing headsign reads "Destination
  unknown" in rows (the server already fills in the trip's last stop) and the route's last
  stop in route focus.
- Search: when the server gives no answer (`SearchModel.serverFailed`) the list says so with
  Retry; "No matches" means it answered. Queries are cut to 64 characters, the server's limit.
- Saved (spec: `docs/superpowers/specs/2026-12-19-saved-journeys-design.md`): ☆ in the stop view header saves the stop (`SavedStop`: ID, members,
  mode), ☆ in route focus saves the route, direction, stop and the destinations its times are
  narrowed to (`RouteFocusModel.savedRoute`; none after ⇄ or from a route search result,
  which then opens with every trip, `RouteFocusTarget.listsAll`). The route star is filled
  when any entry has the same route, direction and stop (`FavouritesStore.savedEntry(matching:)`),
  and tapping it removes that entry. A tap fills the star with "Saved · Undo"
  (`HomeModel.saveNote`, under the star over the list, read before the rows) and says "Saved"
  to VoiceOver; the note goes after 4 s, or while VoiceOver runs when the screen changes.
  Tapping a filled star removes it with "Removed · Undo", which puts it back where it was.
- The Saved tab is first in `ModeTabs`; the app reopens on the last tab (`FavouritesStore.lastTab`).
  Saved pauses the timeline (a map move is kept as its return place, fetched when a mode tab
  shows) and `SavedModel` polls while it shows; a stop or route opened from it says "Back to
  saved" and back resumes it. Saved stops' pins carry a star on every tab. Edit (or a swipe)
  reorders and deletes. A saved stop's 404 says it left the timetable and is not asked again.
- `SavedModel` sends at most 4 requests at once; showing the tab within 10 s of a refresh
  fetches only new items. Each item keeps its own answer time: one not refreshed for 2 minutes
  shows "Couldn't refresh" instead of its times, and the tab's banner says it failed only when
  every item did.
- `turas.saved.v1` is one JSON document, `{"stops": [...], "routes": [...], "journeys": [...]}`;
  a missing key is empty and an entry that does not decode is skipped. A write keeps what this
  build does not know: other keys, unreadable entries in their places, and unknown fields of
  the entries it shows, down into a journey's ways and legs, matched by `id`
  (`FavouritesStore.merge`). Going back to an older build loses nothing.
- At accessibility type sizes the mode tabs stack icon over label, and times (and the
  stop view's and route focus's titles) move under the text.
- `testTimeStylesInLightAndDark` attaches the timeline, stop view and route focus in light
  and dark, setting the app's own appearance with `TURAS_UITEST_APPEARANCE` (stub runs only;
  simulators can ignore the device's) and checking the pixels; the stub's bus rows cover live,
  realtime, late, timetable and cancelled times.
- Shown times re-format every 5 s (`DepartureFormatting.tick`) against the model's
  clock (`now()`), not the `TimelineView` date, so fresh rows are never formatted late.
- Time is injected (`AppClock`); tests drive it with `ManualClock` and never sleep. The
  app's models use `AppClock.corrected(by:)`: `TurasServerService` records each 200
  response's `Date` header in `ServerClockOffset` (median of the last 5), and an offset
  over 30 s is added to the device clock. Tests default to `.system` and no offset.

### Route identity

A route is `RouteRef(name, agencyId)`. The agency ID is whatever the server's `/routes`
and `/vehicles` report (the GTFS `routes.txt` `agency_id`: `1` Dublin Bus, `2` Bus
Éireann, `3` Go-Ahead, `10000` LUAS, `IR` Irish Rail, ...); never derive it from a
route_id. Bundled routes carry no agency. Short names (220, 120, 73, W4, ...) can exist
under two agencies, so route search results always show the operator name, and
requests send `agency=` when it is known. A nil agency lets the server choose
(most trips; for arrivals, an agency serving the stop).

A timeline or stop view row (`NearbyDeparture.id`) is agency, route, direction and
headsign: the server splits every mode's rows by destination, so several rows can share a
route and direction. `/nearby` leaves out a train that ends at a station nearer than the
row's own; `/departures` still lists it. A row opens route focus with its own headsign.

### Journeys

A saved journey has ways, each 2-3 legs (route, direction, from, to) with walks between
them. `/rides` answers one leg; `ConnectionPlanner` (pure, re-run on each 5 s tick) pairs
them. For each leg-1 ride that can still be caught (leave by = departure − walk to the
start ≥ now − 30 s; that walk comes from the user's location within 2 km, else the saved
one), each later leg takes its first ride leaving at or after the arrival plus the walk.
Cancelled rides never pair. A change's spare time (slack) is judged against `need`: from
the arriving ride's source and how far off its arrival is, live under 3 min 2 min, 3-7 3,
7-12 4, beyond 6; realtime +1; timetable or untracked 6; after a tram (trams keep time)
3 for a forecast one, 4 for a timetable one past the forecast. Under it the change is tight,
and stays tight until slack clears need by 30 s (the tight set goes back in each run; a tram
is known by its time, within 90 s, as forecast trip IDs are ordinals that move up). A
change names the ride it just misses (leaving in the 3 min before ready) and its
fallback (the next ride); a tight connection carries the arrival via that fallback. A
later leave reaching the same last ride replaces an earlier one only if it is no less
certain (`doubt`, which best ranks by too: timetable-only then estimated legs, buses and
trains only; and never a missing bus for one that is not) and its verdict no worse; of two tight ones the one with more
slack stays, and when one is surer and the other roomier both show. A bus or train leg that
is untracked or timetable-only says so ("no bus reporting", "bus not tracked yet") and is
never sure (`isSure`: no tick in its verdict, nor the journey view's big one: an unsure best
says "best"). Best (`best(of:)`), of the judged, non-tight connections: one with an untracked
bus (due out, not reporting) only when there is no other; of those within 10 min of the
earliest, the surest (fewest timetable-only legs, then fewest estimated); of those the
earliest, ties within 2 min to fewer timetable legs, then the later leave. `WayPlan.shown` is
the way's own best, and the journey's best for the way that has it; the card shows it and
`Plan.rows(perWay:)` always lists it. A tight change says why when its minutes do not
(`TightReason`) and names its fallback ("else the 11:53 tram") or that there is none. Data
over 2 min old (a way's oldest leg, `WayPlan.staleSince`) keeps its times, muted and
without countdown or live dot, loses its verdicts and says "Couldn't refresh · updated N
min ago".

- Journeys sit first in the Saved tab (`JourneyCard`): per way its best connection (leave
  time, legs with times, arrival, verdict) and a bar on a time axis shared by the card's
  ways (walks dashed, waits grey, rides in the line's colour; text only at accessibility
  sizes). A way with no connection says why (`EmptyReason`: loading, a stop no longer in the
  timetable, no rides with the next departure, too late to catch the last one, cancelled,
  a server without journeys, or `failed`: a leg that never answered and failed 2 refreshes in a
  row says "Couldn't refresh"), with the route's badge, and Retry where a refresh may help.
- `SavedModel` asks `/rides` once per distinct leg (`Journey.Leg.key`; two ways sharing a
  leg share the request) in the same queue as stops and routes, 4 at once. A 404 with the
  server's `{"error": ...}` means the leg left the timetable and is not asked again; any
  other 404 is a server from before `/rides` (`TurasServerError.needsServerUpdate`):
  "Journeys need a server update", asked again on each refresh. The planner keeps each journey's tight
  set from run to run.
- A card opens the journey view (`HomeModel.screen = .journey(id)`, "Back to saved"): 3
  connections per way, ordered by arrival, the best among them; a tight one says what it misses
  and "If missed, arrive …". A connection opens its first leg in route focus, or the leg
  whose chip is tapped (VoiceOver actions open each leg), and back from route focus returns to the journey. Edit changes
  the name, each walk (0-15 min), the ways' order, and deletes ways or the journey (the
  last way deleted deletes it). The Saved tab keeps polling under the journey view.
- Then… (route focus, when the open stop has stops after it) builds a way
  (`JourneyBuilderModel`, a sheet over the map): where do you get off (the stops after the
  open one), then take (`/nearby` for every mode around that stop: buses within its 300 m, trams
  and trains within 400 m of its 800 m, leaving in the next 90 min; not the route just
  ridden; saved routes first), get off again, then save, or Then… once more for a third leg. A way that ends
  within 400 m of a saved journey's can join it as another way. Walks default to
  distance × 1.3 at 1.2 m/s plus a minute. A bus leg keeps the row's destination; Luas and
  train legs keep none.
- Stub runs answer `/rides` for any leg; `TURAS_UITEST_JOURNEYS=1` starts with
  `UITestStubServer.journey` saved (via Dundrum: one change made, one tight, one untracked
  bus; via Balally: tight). `JourneySmokeTests` checks the flow and `JourneyShotsTests`
  shoots it in light, dark and the largest text size. `TURAS_UITEST_FAIL_RIDES=N` fails the 14's
  first N `/rides`.

## Bundled data

`Turas/Resources/*.json` is built from the TFI static GTFS feed by one script (Python 3
standard library, about a minute; the same zip gives the same bytes). Last built from the
feed published on 2026-12-14. To refresh it:

```bash
curl -o /tmp/gtfs.zip https://www.transportforireland.ie/transitData/Data/GTFS_Realtime.zip
python3 scripts/build_bundled_data.py /tmp/gtfs.zip
python3 -m unittest discover -s scripts -p 'test_*.py'   # the script's tests; CI runs them
```

- `route_lookup.json`: route_id -> short name. Luas and train IDs get the prefix `5242_` /
  `5422_`, which is all `TransportMode.from(rawRouteId:)` reads (the mode). It is not the
  server's agency ID.
- `headsign_lookup.json`: `"<name>_<direction>"` -> the commonest destination.
- `route_stops.json`: short name -> `[{direction, stops: [{id, name, lat, lon, seq, t}]}]`.
- `route_shapes.json`: short name -> `[{direction, to, line}]`, `line` the shape as a Google
  encoded polyline (five decimal places), Douglas-Peucker simplified to 2 m
  (`TOLERANCE_METRES`) so it keeps to the road at street zoom; `to` is the last stop's name
  and, if different, the headsign. 1.32 MB for 352,637 points (16 m as JSON pairs was
  2.28 MB for 112,511, and cut corners through buildings and across the Liffey; 2 m as
  pairs would be 7.0 MB). `RouteShape.decodeLine` and the script's `decode_line` read it.
  The server does not serve shapes; these stay bundled.

A name and direction can have several lines, the same ones in both files: two agencies' (15
shared names), Irish Rail's `rail` (14 lines), the branches of one route (Red to Tallaght and
to Saggart, DART to Howth and to Malahide), or a main line filed with a frequent shuttle. The
script keeps adding lines until none serves 5% more of the route's journeys (a stop and the
destination of a departure from it). `[RouteShape].line(direction:to:passing:)` draws the one
within 300 m of the stop that ends where the header says, else the busiest there, else the
nearest; `RouteStopService` merges the stops.

The data is the NTA's under CC BY 4.0, not MIT; keep the README's credit.

Routes and stops come from the server when possible (`StaticDataStore`, JSON cache in
`Caches/StaticData`, 7-day TTL, refreshed in the background at launch and on return to
the foreground). The bundled
routes and stops are the fallback when the cache is empty and the network fails.

## Server contract

Base URL and key come from `TURAS_SERVER_URL` / `TURAS_SERVER_API_KEY`. Every request
sends `x-api-key`. Dates are RFC 3339; the decoder accepts whole or fractional seconds.

| Call | Endpoint |
|---|---|
| `fetchVehicles(mode:)` | `GET /api/v1/vehicles?mode=bus\|luas\|train` -> `[Vehicle]` |
| `fetchRoutes(mode:)` | `GET /api/v1/routes?mode=` -> `[{name, agency_id, agency_name?, headsign_outbound?, headsign_inbound?, directions}]` |
| `fetchStops(route:agency:direction:)` | `GET /api/v1/stops?route=&direction=[&agency=]` -> `[RouteStop]` |
| `fetchArrivals(stopId:route:direction:)` | `GET /api/v1/arrivals?stop_id=&route=&direction=[&agency=]` -> `[StopArrival]`; each may carry `source` (live\|realtime\|timetable) |
| `fetchLuasArrivals(stopId:direction:routeName:)` | `GET /api/v1/luas/arrivals?stop_id=&direction=&route=` |
| `fetchNearby(lat:lon:mode:)` | `GET /api/v1/nearby?lat=&lon=&mode=` -> `{stops: [{id, name, lat, lon, distance_m}], departures: [{route, agency_id, direction, headsign?, stop_id, distance_m, times: [{trip_id, at, delay, source: live\|realtime\|timetable, cancelled}]}]}`; `stops` is every stop of the mode within the radius (300 m bus, 800 m Luas/train), nearest first, at most 30 |
| `fetchDepartures(stopIds:)` | `GET /api/v1/departures?stop_id=a[,b,...]` (up to 8) -> `{stop: {id, name, code?, lat, lon, modes}, departures: [...]}` (rows as `/nearby`, `distance_m` 0, `stop_id` the member the row leaves from, the soonest where several serve a route, direction and headsign; `stop` the first known ID; unknown IDs skipped; Luas: both platforms, a member whose forecasts fail left out); 404 `unknown stop` when none is known; 502 for a Luas stop when every forecast call failed or it has no forecast code |
| `fetchStations(mode:)` | `GET /api/v1/stations?mode=luas\|train` -> `[{id, name, lat, lon}]` (one per Luas stop, platforms merged into the lower stop ID); 400 for bus |
| `fetchRides(route:direction:from:to:)` | `GET /api/v1/rides?route=&direction=&from=&to=[&agency=]` -> `{from: {id, name}, to: {id, name}, mode, served, rides: [{trip_id, headsign?, cancelled, untracked, depart: {at, delay, source}, arrive: {at, source, basis: trip\|run_time}}], next_departure: {at}\|null}`: departures from `from` in the next 150 min (at most 40) timed at `to`; `served` false (no rides) when the route no longer runs from one to the other; `next_departure` only when `rides` is empty and the leg is served (within 7 days); 404 `unknown stop` (and from a server without it) |
| `search(query:mode:near:)` | `GET /api/v1/search?q=[&mode=][&lat=&lon=]` -> `{stops: [{id, name, lat, lon, modes, stop_ids?}], routes: [{name, agency_id, agency_name?, mode, headsign_outbound?, headsign_inbound?}], routes_there?: [{name, agency_id, agency_name?, mode, direction, headsign?, headsigns, from: {id, name, lat, lon, distance_m}, to: {id, name}}]}`; with lat/lon, same-named stops of a mode within 250 m are one result (`id` the nearest, `stop_ids` nearest first) and `routes_there` (omitted when empty) lists the routes from a stop within 2 km to a stop matching the query |

Errors are `{"error": "..."}`. 401/403 means a bad key, 429 the per-client rate limit
(10 req/s, burst 20), 503 that the server is still loading its schedule after a restart,
502 (`/nearby?mode=luas`, `/departures` for a Luas stop) that the Luas forecasts are
unavailable; `ServerErrorText.message` maps each to a message and the models keep their
last good data and retry.

### Contract fixtures

`TurasTests/Fixtures/{vehicles,arrivals,routes,stops,error,nearby,search,departures,stations,rides}.json` are byte-identical
copies of the server's `testdata/contract/*.json`, which the server's
`TestContractFixtures` checks against its encoder. `ContractFixtureTests`
(`TurasTests/ContractFixtureTests.swift`) decodes them here. When the server contract
changes, copy the files over in the same change and keep the copies identical
(`cmp ../turas-server/testdata/contract/X.json TurasTests/Fixtures/X.json`).
