# Search: routes that go there

Date: 2026-12-18. Status: approved by the owner in conversation; this records it. Calls marked "my call" were
settled after a builder check and are open to the owner's correction.

## Why

Someone who types a place into Turas search ("Dundrum") mostly wants to get there. Today the
search finds things named Dundrum but does not connect them to where the user is:

- Stops come first, and same-named stops repeat ("Dundrum Luas" four times, told apart only by
  distance). With the keyboard up, about three rows show, so in practice the user sees three
  near-identical stops.
- Routes show both ends ("Glencullen ⇄ Dundrum Luas") with no hint which way goes there.
- Places (Apple Maps) come last, under the keyboard, and only move the map.

## Goals

1. Typing a place name lists, first, the routes that go there: each with the direction that
   heads there and the stop near the user to catch it from. Tapping one opens that route's
   screen (live times) at that stop, in that direction.
2. Same-named stops of one place are one row; tapping it shows departures from all of them.
3. Places stay, last; tapping one moves the map as now.
4. A route number ("39A") still puts that route first.
5. The first results are visible with the keyboard up, and scrolling hides the keyboard.

## Non-goals and anti-goals

- No journey planning: no changes between routes, no walking directions, no arrival-time
  estimates across routes, no hand-off to Apple Maps. The owner chose "just be the routes".
- No departure times in search rows (the route screen has them). Search must stay fast.
- Anti-goals: a route listed in the direction that goes away from the place; a "from" stop
  after the place on the route; search getting noticeably slower; installed app versions
  breaking (the server change must be backward compatible).

## Constraints

- App: SwiftUI, iOS 17, no dependencies. Server: Go standard library. Live server contract
  copies in `TurasTests/Fixtures` stay byte-identical with the server's `testdata/contract`.
- Server first (merge, deploy green, copy fixtures), then the app, as in CLAUDE.md "Releasing".
- The rate limit (10 req/s per client) and the 30 s polling cadence stay as they are.

## Approaches considered

1. **Routes that go there (chosen).** The server, given the query and where the user is,
   finds the stops matching the query, the routes through them, and for each route the
   direction and the nearest stop before the place. Simple, honest, uses data we have.
2. Direct-trip planner with times ("leaves 4 min, arrives 21:52"). More useful per row, but
   needs per-trip arrival maths in search and invites the journey-planner expectations the
   owner wants to avoid. Rejected for now.
3. Journey planner with changes, or hand-off to Apple Maps. Rejected by the owner.

## Design

### Server

`GET /api/v1/search?q=&[mode=]&[lat=&lon=]` (lat/lon optional, the user's location or the map
centre). The response keeps `stops` and `routes` unchanged and adds:

- `routes_there`: up to 8 `{name, agency_id, agency_name?, mode, direction, headsign?, headsigns,
  from: {id, name, lat, lon, distance_m}, to: {id, name}}`, only when lat/lon are given and the
  query matches stop names.
  - **Trip patterns, not the longest trip** (my call). `RouteStops` holds one trip per direction,
    so branches, short runs and Irish Rail's `rail` lines would be missed. Build at load a
    compact index of each route+direction's distinct stop patterns with their trip counts, and
    work on those.
  - **`from` first, then `to`** (my call). For each pattern calling at a matching stop, `from`
    is the pattern's stop nearest the user that has a matching stop after it; `to` is the first
    matching stop after `from`. Per route and direction keep the pair with the nearest `from`
    (then the busiest pattern). Left out when `from` is over 2 km away, or when the user is
    already within 400 m of a matching stop (they are there).
  - `headsign` is that of the busiest pattern for the pair; `headsigns` lists every headsign of
    the patterns that call at `from` and then `to`. Route focus opened from this result lists
    only arrivals with one of those headsigns, so a trip that short-turns before the place is
    not offered (my call; reuses the row destination filter).
  - Ranked by `from.distance_m`, then by trips per day (busier first); the requested mode first.
- `stops[].stop_ids` (optional), **only when lat/lon are given** (my call: installed versions
  send none and keep today's list exactly). Same-named stops of one mode within 250 m are one
  row, including those today's 30 m merge hides; `id` is the member nearest the user.

`GET /api/v1/departures?stop_id=a,b,c` accepts up to 8 comma-separated IDs and answers one
board for all of them (my calls): where several members serve the same route, direction and
headsign, the row is the member with the soonest departure, and the row's `stop_id` is that
member (route focus opens there). Unknown IDs are skipped; 404 only when none is known.
`stop` describes the first known ID; the app sends the members nearest first. One ID works as
before.

Update `testdata/contract/search.json` and `departures.json` and their tests.

### App

- `SearchModel` sends the map centre (the user's location when the timeline follows it) with
  each query and decodes `routes_there` and `stop_ids` (both optional, so an older server works).
- Results, in this order:
  1. **Routes to <query>** (when there are any): badge, "towards <headsign>", "from <stop> ·
     N min walk" (walk at the app's existing speed), operator when two agencies share the name.
     Tap: route focus with that route, direction, headsign and `from` stop.
  2. **Routes**: route-name matches as now. When `routes_there` is present, routes that matched
     only by a headsign are hidden (they are the two-ended "Glencullen ⇄ Dundrum Luas" rows); the
     server's `routes` is unchanged, and with an older server the section shows as today (my
     call). This section goes first when the query equals a route's name.
  3. **Stops**, merged: "Dundrum Luas · Bus · 4 stops · 6.0 km". Tap: the stop view for all
     its `stop_ids` (one `/departures` request with the list).
  4. **Places**, as now.
- The list scrolls with `.scrollDismissesKeyboard(.immediately)`; the first section starts at
  the top of the panel so at least two results show above the keyboard.
- VoiceOver: "Route 14 to Dundrum Luas, from Dame Street, 4 minutes' walk".

## Left to the builder

Matching rules beyond "stop name contains the normalised query" (e.g. a minimum query length
before `routes_there` is computed), tie-breaks, exact copy, the empty and failure states, and
how the stop view titles a merged stop. Measure search latency before and after on production
data and keep the p95 for `routes_there` under 50 ms.
