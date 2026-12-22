# Saved stops, saved routes and journeys

Status: design, 19 Dec 2026. Picked from three competing designs (app-only, server-only, UX-first);
this takes the UX design's screens, the server design's data rules and margins, and the app
design's pairing in the app. Checked against production on Sat 19 Dec 21:35 and the 18 Dec GTFS zip.

## Why

Many trips take two vehicles, often with a choice of ways: a bus to one Luas stop, or a different
bus to another. The examples below use the 14 to Dundrum Luas or the 116 to Balally, then the Green
Line. The question before leaving is "which way, when do I leave, will the bus make the tram?" Today
that takes three screens and mental arithmetic.

## Goals, non-goals, anti-goals

- Save a stop, a route at a stop, and a **journey**: 2-3 legs the user picks, with one or more
  **ways** to the same place (A via Dundrum, B via Balally).
- Show, per way, the next connections that work: leave time, each leg's times, minutes to change,
  arrival, and an honest verdict on the change.
- Non-goal: any planner. No "from A to B", no suggested transfers (the user steered search away from
  that). Only legs the user chose.
- Non-goal for v1: widgets, Live Activities, notifications, iCloud sync, return-journey generator,
  "any of 14 or 74" legs, "arrive by 09:00", more than 3 legs.
- Anti-goal: a confident "you'll make it" that is wrong. Bus predictions are only ~50-60% within a
  minute at 5-12 min out and ~6-7% of predicted buses never appear. Text never promises.

## What the data allows (findings that shape the design)

1. **A bus or train leg can be timed exactly as well as anyone can:** the same `trip_id` appears in
   `/arrivals` at the boarding and the get-off stop (`6088_3824` 21:49:09 at Ballinteer Pk, 21:54:24 at
   Dundrum Luas, both live, same 489 s delay). TFI propagates the origin delay, so the transfer time
   is "boarding time + timetabled run". At a terminus the arrival time is the one that matters.
2. **Luas trams cannot be matched across stops** (RPA trip ids are per stop) and the **RPA forecast
   lists only ~5 trams (~35 min)**. A bus reaching Dundrum in 40 min has no forecast tram.
3. **TFI's Luas GTFS-RT trip updates are incoherent** (delays like -2,288 s; one trip at Balally
   21:44:51 and Stephen's Green 21:45:10). Never use them; past the forecast use the static Luas
   timetable with no trip updates. (Also worth its own server fix: they reach `/arrivals?route=Green`.)
4. Luas ride times come from the timetable per trip: Dundrum→SSG 15 min off-peak, 16-17 at 08:00-09:00;
   Balally→SSG 17-19.
5. **The 116 runs once a weekday towards town** (07:46 Ballinteer Ave, 07:56 Balally Drive; none at
   weekends) in the 18 Dec zip. A way must be able to say "no more today · next Mon 07:46".
6. Measured Dublin Bus p90 absolute error (`/api/v1/accuracy`, 16-19 Dec): 0-3 min out 111 s, 3-5
   160 s, 5-7 196 s, 7-12 250 s, 12-20 340 s; the median is the bus running later than shown, the side
   that loses a connection.

## Approaches considered

- **App only** (join `/arrivals` at both stops; `/luas/arrivals` for trams). No server change, but no
  tram times past ~35 min, two calls per bus leg, and Luas ride times from one trip's `t` offsets.
- **Server `/journey`** (the server pairs everything and returns verdicts). One call per way, but the
  verdict cannot be re-run on the app's 5 s tick or when the user changes a walk, and the margin
  rules need a deploy to tune.
- **Chosen: server per-leg `/rides` + app pairing.** The server does what only it can (trip-level
  arrival at the get-off stop, Luas timetable tail, per-trip Luas ride times, next departure days
  ahead); the app pairs legs in a pure, unit-tested `ConnectionPlanner` re-run every tick. One call
  per leg per 30 s (journey A+B = 4).

## Server: `GET /api/v1/rides` (new, additive)

```
GET /api/v1/rides?route=14&agency=1&direction=0&from=8250DB002859&to=8250DB002825
```

```json
{
  "from": {"id": "8250DB002859", "name": "Ballinteer Pk"},
  "to": {"id": "8250DB002825", "name": "Dundrum Luas"},
  "mode": "bus", "served": true,
  "rides": [
    {"trip_id": "6088_3824", "headsign": "Dundrum Luas", "cancelled": false, "untracked": false,
     "depart": {"at": "2026-12-19T21:49:09Z", "delay": 489, "source": "live"},
     "arrive": {"at": "2026-12-19T21:54:24Z", "source": "live", "basis": "trip"}}
  ],
  "next_departure": null
}
```

- **Window:** departures from `from` between now - 30 s and now + 150 min (a later leg needs trams
  after leg 1 lands), at most 40 rides, by departure time.
- **Bus and train:** the board's own trips at `from` (`board.tripsLocked`, Departure event: the same
  source, cancellations, ADDED trips and two-copy hiding as `/arrivals` and the stop view). Each is
  placed at its next call at `to` after the boarding call with the **Arrival** event, same service day
  (a 23:50 trip arriving 00:10 stays one trip); an ADDED trip from its own stop_time_update at `to`.
  A trip that does not reach `to` (short working, loop) is not a ride. `basis: "trip"`.
- **Luas:** RPA forecast at `from` filtered by direction and to destinations whose pattern reaches
  `to` after `from` (log, once at load, any forecast destination that maps to no pattern). Arrival =
  departure + the ride time of the scheduled trip of that direction and destination whose departure
  at `from` is nearest (`basis: "run_time"`, `source: "timetable"`). After the last forecast tram,
  timetable trams from a board with **no trip updates**, starting 2 min after the last forecast one,
  `source: "timetable"`. A forecast failure falls back to the timetable for the whole window; never 502.
- `untracked`: a bus or train ride whose trip has passed its scheduled start without a vehicle.
- `served: false` when the route has no trip calling at `from` then `to` in that direction (feed
  change): the app shows "Edit this way". `rides` is then empty.
- `next_departure: {"at"}` when `rides` is empty and the route is served: the next timetabled
  departure from `from` within 7 days.
- Errors: 400 for a malformed or missing parameter or `from == to`; 404 `unknown stop`; 503 loading.
  Cached 15 s, keyed by the normalised query, dropped on reload like the other caches.
- Contract fixture `testdata/contract/rides.json`, `TestContractFixtures`; tests with `gtfstest`
  (terminus, short working, loop, cancelled, ADDED, past midnight, Luas forecast then timetable,
  forecast failure, destination not reaching `to`, `served: false`, `next_departure`, 400, 404).
  Bench it beside `/arrivals`. Implementation notes from the server designer: `Prediction` gains the
  call index and service-day start; `PredictCallLocked(...)`; `timedTrip` carries `call`/`dayStart`;
  new `alightLocked`; Luas forecasts fetched outside the lock, as `DeparturesFrom` does.

## App

### What is saved (on device, `FavouritesStore`, UserDefaults key `turas.saved.v1`)

- `SavedStop { target: StopTarget (id, memberIds, mode), name }`: ☆ in the stop view header, 1 tap.
- `SavedRouteStop { route: RouteRef, mode, direction, stop {id, name}, destinations }` (a
  `RouteFocusTarget` without `rowTrips`): ☆ in the route focus header, 1 tap. From a timeline row it
  keeps the row's destinations, so "14 to Dundrum Luas" stays that run.
- `Journey { id, name, ways: [Way] }`, `Way { id, legs: [Leg], walks: [seconds], walkToStart: seconds? }`,
  `Leg { route: RouteRef, mode, direction, destinations, from {id, name, lat, lon}, to {...} }`.
- A star fills in place with "Saved · Undo". The unused `starred` list goes; `recents` stays.
  `PrivacyInfo.xcprivacy` already declares UserDefaults (CA92.1); nothing new leaves the device but
  each leg's query.

### Building a journey ("Then…"), 5 taps from route focus

```
Route focus  [14] → Dundrum Luas · Ballinteer Pk          ☆  ⇄
[ Then… ]                                                     ← 1
  Where do you get off?   this line's stops after yours (RouteFocusModel has them);
  stops with a Luas or rail station within 400 m carry its icon; map dots tappable too
     Dundrum Village    Dundrum Luas [Luas]                   ← 2
  Then take…   what leaves within 400 m of that stop, all modes (/nearby at its point,
  rows as the timeline), saved routes first
     [Green] towards Broombridge · Dundrum · 1 min walk       ← 3
  Where do you get off?   that leg's stops after the boarding one
     St. Stephen's Green                                      ← 4
  Save as [To St. Stephen's Green]    (Then… for a third leg)  [Save]   ← 5
```

- A Luas or train leg keeps every destination that reaches the get-off stop (Parnell and Broombridge
  both pass SSG inbound), not just the row tapped.
- Walk between legs defaults to straight line × 1.3 at 1.2 m/s + 60 s, rounded up to a minute
  (Dundrum 2 min, Balally 4); editable 0-15 min.
- When a saved journey already ends within 400 m of the new way's last stop, the save step reads
  "Add as another way to *To St. Stephen's Green*" (on by default). Ways are labelled "via <first
  transfer stop>".
- Edit (Saved tab Edit button, swipe, or a journey's ⋯ menu): rename, reorder journeys and ways, change
  a walk or the walk to the start, delete a way or journey. Changing a leg means rebuilding the way.

### Saved tab

First in the mode row: `[★ Saved] [Bus] [Luas] [Train]`. The app reopens on the last tab used. On
Saved the map keeps its place, saved stops' pins carry a star, and the centre marker and circle hide.

```
[★ Saved] [Bus] [Luas] [Train]                                     Edit
TO ST. STEPHEN'S GREEN                                  best: via Dundrum
 via Dundrum  leave in 6 min · [14] 21:49● → [Green] 22:02●  arrive ~22:17
 ·walk·▬▬14▬▬·░░wait 7░░▬▬▬▬Green▬▬▬▬|          misses the 21:54 · 7 min to change
 via Balally  [116] no more today · next Mon 07:46
ROUTES
 [14] Dundrum Luas · Ballinteer Pk                         3 min  21 · 38
STOPS
 Ballinteer Pk · Stop 2859 · 120 m                   14 3 min · 74 5 min  ›
```

- A journey card has one line per way, its best connection, and a bar per way on a **shared time axis**
  (now to the latest arrival shown): walks dotted, rides in the line colour, waits pale. Right-hand
  ends compare at a glance. At accessibility sizes the bars go and each leg is a line of text.
- Routes are `DepartureCard`s (live/late/cancelled styling as the timeline), tap → route focus. Stops
  show the next two routes' first times, tap → stop view. Empty tab: "Star a stop or route to keep it
  here. In a route, tap Then… to join it to another."
- Polls while the tab shows, 30 s: `/departures` per saved stop, `/arrivals` per saved route, `/rides`
  per leg per way. Pauses off the tab and in the background.

### Journey view (`HomeModel.screen = .journey(JourneyTarget)`)

Bottom half: every way's next connections (3 per way, its best always among them), merged and sorted by
arrival:

```
‹ To St. Stephen's Green                                      Mon 07:24
 ✓ 07:58  via Dundrum  leave 07:27  [14] 07:30● → [Green] 07:43    3 min to change
   08:20  via Balally  leave 07:43  [116] 07:46◦ → [Green] 08:01   1 min · tight · else 08:24
   08:27  via Dundrum  leave 07:54  [14] 07:57◦ → [Green] 08:10    tight · else 08:30
```

Map: each leg's bundled shape in its line colour, the transfer stops, leg 1's vehicle for the planned
trip (by `trip_id` on `/vehicles`). Tapping a leg opens route focus for it; back returns to the
journey, back again to Saved (the stop view's pause/restore pattern).

### Pairing (`ConnectionPlanner`, pure, re-run on every 5 s tick against `now()`)

```
for each ride r1 of leg 1 (not cancelled, leaveBy = r1.depart − walkToStart ≥ now − 30 s):
    ready  = r1.arrive + walk(1→2)
    r2     = first ride of leg 2 with depart ≥ ready, not cancelled
    missed = last ride of leg 2 departing in [ready − 3 min, ready)
    after  = the ride of leg 2 after r2 (the fallback)
    slack  = r2.depart − ready; repeat for leg 3 from r2.arrive
drop a connection when a later r1 reaches the same last ride, no less certain (bus and train legs:
    live, then estimated, then timetable-only; any tram is as good as another) and with no worse a verdict (leave later, same
    result); of two tight ones keep the one with more slack
```

- **Need (spare time a change wants)** from leg 1's arrival source and how far ahead it is, rounded up
  from the measured p90: live under 3 min out 2 min, 3-7 → 3, 7-12 → 4, 12-20 → 6, beyond 20 → 6;
  realtime without a vehicle +1 min; timetable or untracked 6. One table, unit tested, tunable from
  `/accuracy` later. Hysteresis: a change marked tight stays tight until slack clears need by 30 s.
- **Verdicts:** `✓ N min to change` when slack ≥ need; `Tight · N min · else the HH:MM tram` (amber,
  `Theme.late`) when 0 ≤ slack < need, always with the fallback's departure; `misses the 21:54` when
  `missed` exists. Cancelled rides never pair; an untracked bus or train
  leg says "No bus reporting", a timetable-only one "bus not tracked yet", and neither is ever
  ticked. A tight change says why when its minutes do not show it.
- **Best:** of the non-tight connections, one with an untracked bus (due out, not reporting) only when
  there is no other; a timetable-only or estimated one competes normally, and a surer one is preferred
  only when it arrives within 10 min of the earliest. Then the earliest arrival; ties within 2 min go to
  fewer timetable-only legs, then the later leave. Only a sure best (every bus and train tracked) gets
  the ✓; another says "best" without it. A tight connection that arrives earlier stays above it,
  marked, with its fallback's arrival, so the cost of the gamble shows.
- **Leave:** `leaveBy` uses the walk from the user's location to leg 1's stop when authorised and
  within 2 km (as route focus does), else the way's `walkToStart`, else the card says "21:49 from
  Ballinteer Pk".
- Times from a Luas run time are written "~22:17" and read "about 22:17". A timetable tram is muted as
  timetable times are everywhere. Times keep `TimeStack`'s live/realtime/timetable styling.
- A way with nothing pairs stays on the card greyed with the reason ("No 116 in the next 2 h", "no more
  today · next Mon 07:46", "This stop is no longer in the timetable · Edit").
- Errors keep the last answer with "Updated N min ago" and Retry; a connection from data over 2 min old
  loses its verdict and shows times only. An older server's 404 on `/rides` shows saved stops and
  routes and says journeys need a server update.

VoiceOver reads a connection as one element: "Best way to St Stephen's Green: leave in 6 minutes. 14
bus at 21:49, live, 8 minutes late, reaches Dundrum Luas 21:54. Misses the 21:54 tram. Green Line at
22:02, 7 minutes to change. Arrive about 22:17."

## Build order

1. **Server `/rides`** (one PR, deployed before any app release that calls it).
2. **App: saved stops and routes, Saved tab** (no server change; can run beside 1).
3. **App: journeys** (models, `/rides` client and fixture, `ConnectionPlanner`, Saved cards with
   bars, Then… builder, journey view), after 1 is deployed and 2 merged. UI stub answers rides for
   journeys A and B including one tight change and one untracked bus; screenshots light and dark.
