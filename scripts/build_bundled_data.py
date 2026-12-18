#!/usr/bin/env python3
"""Builds the route data bundled in the app from TFI's static GTFS zip.

    curl -o gtfs.zip https://www.transportforireland.ie/transitData/Data/GTFS_Realtime.zip
    python3 scripts/build_bundled_data.py gtfs.zip            # writes Turas/Resources/*.json
    python3 scripts/build_bundled_data.py gtfs.zip --out DIR  # writes them to DIR

Standard library only. The same zip always gives the same bytes. The big members
(stop_times.txt, shapes.txt: hundreds of MB) are streamed, never held in memory.

Files (read by RouteShapeService, RouteStopService and StaticDataStore):

  route_lookup.json     {route_id: short name}. Trains and the Luas get the prefix
                        TransportMode.from(rawRouteId:) knows their mode by.
  headsign_lookup.json  {"<name>_<direction>": destination}
  route_stops.json      {name: [{direction, stops: [{id, name, lat, lon, seq, t}]}]}
  route_shapes.json     {name: [{direction, to: [destination, ...], line: "<encoded polyline>"}]}
                        `to` is the last stop's name and, when it differs, the headsign.
                        `line` is the shape in Google's encoded polyline format (five decimal
                        places), simplified to TOLERANCE_METRES: about 6 bytes a point where
                        a JSON pair takes 20.

A name and direction can have several lines, in the same order in both files. The name can
be several GTFS routes: two agencies' (Dublin and Cork 220) or Irish Rail's catch-all
"rail"; the one with the most departures comes first. And one route can need several: both
branches of the Red line, or the Dublin-Limerick trains filed with a frequent shuttle.

Each line is a real trip's stops and shape. Lines are chosen by the journeys they serve: a
journey is a stop and the destination of a departure from it, and a line serves it by
passing the stop and later the destination. So a full run beats a short working, and each
branch counts for its own destination. The first line serves the most journeys, of the
shapes with at least COMMON_SHARE of the commonest one's departures (a full run plus one
school-day detour would otherwise always win). More are added while one serves at least
NEW_SHARE of the route's journeys that no line serves yet. Departures are counted over the
WEEKS after the feed starts.
"""

import argparse
import csv
import datetime
import io
import json
import math
import os
import sys
import zipfile
from collections import Counter, defaultdict

COMMON_SHARE = 0.25
NEW_SHARE = 0.05
WEEKS = 4
# Douglas-Peucker tolerance: the drawn line stays this close to the real one, so it keeps
# to the road at street zoom (16 m cut corners through buildings).
TOLERANCE_METRES = 2.0
METRES_PER_DEGREE = 111_320.0

RESOURCES = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Turas", "Resources")
WEEKDAYS = ("monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday")


# --- Reading the feed ---

def rows(feed, member, *columns):
    """Yields the named columns of each row of a zip member, as tuples. A column the
    file lacks reads as empty; a missing file has no rows."""
    if member not in feed.namelist():
        return
    with feed.open(member) as raw:
        reader = csv.reader(io.TextIOWrapper(raw, encoding="utf-8-sig", newline=""))
        header = next(reader, [])
        where = [header.index(c) if c in header else None for c in columns]
        for row in reader:
            if row:
                yield tuple("" if i is None else row[i] for i in where)


def parse_date(text):
    return datetime.datetime.strptime(text, "%Y%m%d").date()


def parse_time(text):
    """Seconds after the service day starts (may pass 24:00:00); None when blank."""
    parts = text.strip().split(":")
    if len(parts) != 3:
        return None
    return int(parts[0]) * 3600 + int(parts[1]) * 60 + int(parts[2])


def service_days(feed):
    """service_id -> how many days it runs in the WEEKS after the feed starts."""
    calendar = list(rows(feed, "calendar.txt", "service_id", "start_date", "end_date", *WEEKDAYS))
    exceptions = list(rows(feed, "calendar_dates.txt", "service_id", "date", "exception_type"))
    starts = [r[0] for r in rows(feed, "feed_info.txt", "feed_start_date") if r[0]]
    starts = starts or [r[1] for r in calendar] or [r[1] for r in exceptions]
    if not starts:
        return Counter()
    first = parse_date(min(starts))
    window = [first + datetime.timedelta(days=n) for n in range(7 * WEEKS)]

    running = defaultdict(set)
    for service, start, end, *weekdays in calendar:
        start, end = parse_date(start), parse_date(end)
        running[service].update(d for d in window if start <= d <= end and weekdays[d.weekday()] == "1")
    for service, date, kind in exceptions:
        date = parse_date(date)
        if date in window:
            (running[service].add if kind == "1" else running[service].discard)(date)
    return Counter({service: len(days) for service, days in running.items()})


# --- Choosing the lines ---

class Variant:
    """The trips of one route and direction that follow one shape."""

    def __init__(self):
        self.departures = 0  # in the window
        self.trips = []
        self.trip = None  # the one with the most stops
        self.headsigns = Counter()


def pick_shapes(variants, calls):
    """The shapes to draw for a route and direction, of {shape_id: Variant}, best first:
    see the module docstring. Ties are broken by ID, so row order does not matter."""
    running = any(v.departures for v in variants.values())
    # Nothing runs in the window: count trips instead.
    weights = {shape: v.departures if running else len(v.trips) for shape, v in variants.items()}
    stops = {shape: [stop for _, stop, _ in calls[v.trip]] for shape, v in variants.items()}
    unserved = Counter()  # (stop, destination) -> departures
    for shape, path in stops.items():
        for stop in set(path[:-1]):
            unserved[stop, path[-1]] += weights[shape]
    least = NEW_SHARE * sum(unserved.values())

    def serves(shape):
        first = {stop: i for i, stop in reversed(list(enumerate(stops[shape])))}
        last = {stop: i for i, stop in enumerate(stops[shape])}
        return {(a, b) for a, b in unserved if first.get(a, math.inf) < last.get(b, -1)}

    served = {shape: serves(shape) for shape, weight in weights.items() if weight}

    def gain(shape):
        return sum(unserved[journey] for journey in served[shape])

    def best(shapes):
        return min(shapes, key=lambda shape: (-gain(shape), -weights[shape], shape))

    enough = COMMON_SHARE * max(weights.values())
    chosen, shape = [], best(shape for shape in served if weights[shape] >= enough)
    while True:
        chosen.append(shape)
        for journey in served[shape]:
            unserved[journey] = 0
        shape = best(served)
        if gain(shape) < max(1, least):
            return chosen


# --- Geometry ---

def simplify(points, tolerance=TOLERANCE_METRES):
    """Douglas-Peucker on (lat, lon) points, with the tolerance in metres."""
    if len(points) < 3:
        return list(points)
    east = METRES_PER_DEGREE * math.cos(math.radians(points[0][0]))
    flat = [(lon * east, lat * METRES_PER_DEGREE) for lat, lon in points]
    keep = {0, len(points) - 1}
    spans = [(0, len(points) - 1)]
    while spans:
        first, last = spans.pop()
        worst, index = tolerance, None
        for i in range(first + 1, last):
            distance = segment_distance(flat[i], flat[first], flat[last])
            if distance > worst:
                worst, index = distance, i
        if index is not None:
            keep.add(index)
            spans += [(first, index), (index, last)]
    return [points[i] for i in sorted(keep)]


def encode_line(points):
    """Google's encoded polyline format: each coordinate to five places, as the
    difference from the last, in printable characters."""
    out, last = [], (0, 0)
    for lat, lon in points:
        here = (round(lat * 1e5), round(lon * 1e5))
        for value in (here[0] - last[0], here[1] - last[1]):
            value = ~(value << 1) if value < 0 else value << 1
            while value >= 0x20:
                out.append(chr((0x20 | (value & 0x1F)) + 63))
                value >>= 5
            out.append(chr(value + 63))
        last = here
    return "".join(out)


def decode_line(text):
    """The (lat, lon) points of an encoded polyline (RouteShape decodes it the same way)."""
    values, value, shift = [], 0, 0
    for char in text:
        chunk = ord(char) - 63
        value |= (chunk & 0x1F) << shift
        shift += 5
        if chunk < 0x20:
            values.append(~(value >> 1) if value & 1 else value >> 1)
            value, shift = 0, 0
    lat = lon = 0
    points = []
    for i in range(0, len(values) - 1, 2):
        lat, lon = lat + values[i], lon + values[i + 1]
        points.append((round(lat / 1e5, 5), round(lon / 1e5, 5)))
    return points


def segment_distance(point, start, end):
    dx, dy = end[0] - start[0], end[1] - start[1]
    length = dx * dx + dy * dy
    along = 0.0
    if length:
        along = ((point[0] - start[0]) * dx + (point[1] - start[1]) * dy) / length
        along = max(0.0, min(1.0, along))
    return math.hypot(point[0] - start[0] - along * dx, point[1] - start[1] - along * dy)


# --- Building ---

def lookup_id(route_id, route_type):
    """The route_lookup key, carrying the mode in the prefix the app reads."""
    kind = int(route_type or 3)
    if kind == 0 or 900 <= kind < 1000:
        return "5242_" + route_id
    if kind in (1, 2) or 100 <= kind < 200 or 400 <= kind < 500:
        return "5422_" + route_id
    return route_id


def commonest(counts):
    return min(counts, key=lambda text: (-counts[text], text))


def build(feed, log=lambda message: None):
    """Returns {file name: contents} for an open GTFS zip."""
    names, lookup = {}, {}
    for route_id, name, kind in rows(feed, "routes.txt", "route_id", "route_short_name", "route_type"):
        if name:
            names[route_id] = name
            lookup[lookup_id(route_id, kind)] = name

    log("Reading trips.txt")
    days = service_days(feed)
    lines = defaultdict(lambda: defaultdict(Variant))  # (route_id, direction) -> shape_id -> Variant
    headsigns = defaultdict(Counter)  # (name, direction) -> headsign -> departures
    for route_id, service, trip, headsign, direction, shape in rows(
        feed, "trips.txt", "route_id", "service_id", "trip_id", "trip_headsign", "direction_id", "shape_id"
    ):
        if route_id not in names:
            continue
        direction = int(direction or 0)
        variant = lines[route_id, direction][shape]
        variant.departures += days[service]
        variant.trips.append(trip)
        headsign = headsign.strip()
        if headsign:
            variant.headsigns[headsign] += days[service] + 1e-6
            # A trip outside the window still counts a little: some routes only have those.
            headsigns[names[route_id], direction][headsign] += days[service] + 1e-6

    log("Counting the stops of each trip")
    stop_counts = Counter(trip for (trip,) in rows(feed, "stop_times.txt", "trip_id"))
    calls = {}  # the longest trip of each shape -> its calls
    for variants in lines.values():
        for shape, variant in list(variants.items()):
            variant.trips = [t for t in variant.trips if stop_counts[t] > 1]
            if variant.trips:
                variant.trip = min(variant.trips, key=lambda trip: (-stop_counts[trip], trip))
                calls[variant.trip] = []
            else:
                del variants[shape]

    log("Reading the stops of each line")
    for trip, stop, sequence, arrival in rows(
        feed, "stop_times.txt", "trip_id", "stop_id", "stop_sequence", "arrival_time"
    ):
        if trip in calls:
            calls[trip].append((int(sequence), stop, parse_time(arrival)))
    chosen = {line: pick_shapes(variants, calls) for line, variants in lines.items() if variants}

    log("Reading the chosen shapes")
    points = {shape: [] for shapes in chosen.values() for shape in shapes if shape}
    for shape, lat, lon, sequence in rows(
        feed, "shapes.txt", "shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence"
    ):
        if shape in points:
            points[shape].append((int(sequence), float(lat), float(lon)))

    places = {
        stop: (name, round(float(lat), 5), round(float(lon), 5))
        for stop, name, lat, lon in rows(feed, "stops.txt", "stop_id", "stop_name", "stop_lat", "stop_lon")
        if lat and lon
    }

    def busiest_first(line):
        route_id, direction = line
        variants = lines[line].values()
        return (names[route_id], direction, -sum(v.departures for v in variants),
                -sum(len(v.trips) for v in variants), route_id)

    route_stops, route_shapes, destinations = defaultdict(list), defaultdict(list), {}
    for line in sorted(chosen, key=busiest_first):
        name, direction = names[line[0]], line[1]
        for shape in chosen[line]:
            variant = lines[line][shape]
            ordered = [c for c in sorted(calls[variant.trip]) if c[1] in places]
            start = next((time for _, _, time in ordered if time is not None), 0)
            stops, offset = [], 0
            for sequence, stop, time in ordered:
                offset = offset if time is None else time - start
                label, lat, lon = places[stop]
                stops.append({"id": stop, "name": label, "lat": lat, "lon": lon, "seq": sequence, "t": offset})
            line_points = [(lat, lon) for _, lat, lon in sorted(points.get(shape, []))]
            if not stops or len(line_points) < 2:
                continue  # the files list the same lines
            destinations.setdefault((name, direction), stops[-1]["name"])
            to = [stops[-1]["name"]]
            if variant.headsigns and commonest(variant.headsigns) not in to:
                to.append(commonest(variant.headsigns))
            route_stops[name].append({"direction": direction, "stops": stops})
            route_shapes[name].append({
                "direction": direction,
                "to": to,
                "line": encode_line(simplify(line_points)),
            })

    for key, counts in headsigns.items():
        destinations[key] = commonest(counts)
    return {
        "route_lookup.json": lookup,
        "headsign_lookup.json": {f"{name}_{direction}": text for (name, direction), text in destinations.items()},
        "route_stops.json": route_stops,
        "route_shapes.json": route_shapes,
    }


def encode(contents):
    """Compact UTF-8 JSON with the top-level keys sorted."""
    ordered = {key: contents[key] for key in sorted(contents)}
    return json.dumps(ordered, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def main(arguments=None):
    parser = argparse.ArgumentParser(description="Build the app's bundled route data from a GTFS zip.")
    parser.add_argument("zip", help="path to GTFS_Realtime.zip")
    parser.add_argument("--out", default=RESOURCES, help="output directory (default: Turas/Resources)")
    options = parser.parse_args(arguments)
    with zipfile.ZipFile(options.zip) as feed:
        files = build(feed, log=lambda message: print(message, file=sys.stderr))
    for name, contents in files.items():
        if not contents:
            sys.exit(f"{name} would be empty: not a complete GTFS feed? Nothing written.")
    for name, contents in files.items():
        data = encode(contents)
        with open(os.path.join(options.out, name), "wb") as out:
            out.write(data)
        print(f"{name}: {len(contents)} entries, {len(data):,} bytes")


if __name__ == "__main__":
    main()
