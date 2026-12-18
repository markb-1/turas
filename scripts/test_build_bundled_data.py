"""Offline tests for build_bundled_data.py: python3 -m unittest discover -s scripts"""

import io
import json
import unittest
import zipfile

import build_bundled_data as builder

CALENDAR = "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\n"


def make_feed(**members):
    """A zip of `<member>.txt` files; the calendar runs DAILY every day and ONCE on one day."""
    files = {
        "feed_info": "feed_publisher_name,feed_start_date\nTFI,20261214\n",
        "calendar": CALENDAR + "DAILY,1,1,1,1,1,1,1,20261201,20271201\nONCE,0,0,0,0,0,0,0,20261201,20271201\n"
                               "LATER,1,1,1,1,1,1,1,20270601,20271201\n",
        "calendar_dates": "service_id,date,exception_type\nONCE,20261216,1\n",
        "stops": "stop_id,stop_name,stop_lat,stop_lon\n"
                 + "".join(f"S{n},Stop {n},{53 + n / 100:.7f},-6.25\n" for n in range(1, 7)),
    }
    files.update(members)
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as out:
        for name, text in files.items():
            out.writestr(name + ".txt", "\ufeff" + text)  # TFI's files start with a BOM
    return zipfile.ZipFile(data)


def feed_of(trips, routes="39A_id,1,39A,3\n"):
    """trips: (route_id, service, trip, headsign, direction, stop numbers). Each stop
    pattern is its own shape, straight through its stops."""
    trip_rows, calls, shapes = "", "", {}
    for route, service, trip, headsign, direction, stops in trips:
        shape = "shape-" + "-".join(map(str, stops))
        shapes[shape] = stops
        trip_rows += f"{route},{service},{trip},{headsign},{direction},{shape}\n"
        # Written last call first: the order of rows must not matter.
        for i, stop in reversed(list(enumerate(stops))):
            calls += f"{trip},24:{i * 2:02}:00,S{stop},{i + 1}\n"
    return make_feed(
        routes="route_id,agency_id,route_short_name,route_type\n" + routes,
        trips="route_id,service_id,trip_id,trip_headsign,direction_id,shape_id\n" + trip_rows,
        stop_times="trip_id,arrival_time,stop_id,stop_sequence\n" + calls,
        shapes="shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\n" + "".join(
            f"{shape},{53 + stop / 100},-6.25,{i}\n" for shape, stops in shapes.items() for i, stop in enumerate(stops)),
    )


def stop_ids(entry):
    return [stop["id"] for stop in entry["stops"]]


def points(entry):
    return builder.decode_line(entry["line"])


class BuildTests(unittest.TestCase):
    def test_formats(self):
        files = builder.build(feed_of([("39A_id", "DAILY", "t1", "Ongar ", 0, [1, 2, 3])]))
        self.assertEqual(files["route_lookup.json"], {"39A_id": "39A"})
        self.assertEqual(files["headsign_lookup.json"], {"39A_0": "Ongar"})
        self.assertEqual(files["route_stops.json"], {"39A": [{"direction": 0, "stops": [
            {"id": "S1", "name": "Stop 1", "lat": 53.01, "lon": -6.25, "seq": 1, "t": 0},
            {"id": "S2", "name": "Stop 2", "lat": 53.02, "lon": -6.25, "seq": 2, "t": 120},
            {"id": "S3", "name": "Stop 3", "lat": 53.03, "lon": -6.25, "seq": 3, "t": 240},
        ]}]})
        # The middle point is on the line between the others, so it goes.
        self.assertEqual(files["route_shapes.json"], {"39A": [
            {"direction": 0, "to": ["Stop 3", "Ongar"], "line": builder.encode_line([(53.01, -6.25), (53.03, -6.25)])}]})

    def test_full_route_beats_a_commoner_short_working(self):
        short = [("39A_id", "DAILY", f"s{n}", "City", 0, [1, 2]) for n in range(3)]
        files = builder.build(feed_of(short + [("39A_id", "DAILY", "full", "Ongar", 0, [1, 2, 3, 4])]))
        self.assertEqual([stop_ids(e) for e in files["route_stops.json"]["39A"]], [["S1", "S2", "S3", "S4"]])
        self.assertEqual(points(files["route_shapes.json"]["39A"][0])[-1], (53.04, -6.25))
        self.assertEqual(files["headsign_lookup.json"]["39A_0"], "City")

    def test_rare_full_run_is_added_to_a_frequent_shuttle(self):
        """Dublin-Limerick: 337 shuttles from Limerick Junction, a few through trains."""
        shuttle = [("39A_id", "DAILY", f"s{n}", "Limerick", 0, [5, 6]) for n in range(10)]
        through = [("39A_id", "DAILY", "full", "Limerick", 0, [1, 2, 3, 4, 5, 6])]  # a tenth as many
        files = builder.build(feed_of(shuttle + through))
        self.assertEqual([stop_ids(e) for e in files["route_stops.json"]["39A"]],
                         [["S5", "S6"], ["S1", "S2", "S3", "S4", "S5", "S6"]])
        self.assertEqual(len(files["route_shapes.json"]["39A"]), 2)

    def test_both_branches_are_drawn_and_say_where_they_go(self):
        tallaght = [("39A_id", "DAILY", f"t{n}", "LUAS Tallaght", 0, [1, 2, 3]) for n in range(2)]
        files = builder.build(feed_of(tallaght + [("39A_id", "DAILY", "s1", "Stop 5", 0, [1, 2, 4, 5])]))
        self.assertEqual([stop_ids(e) for e in files["route_stops.json"]["39A"]], [["S1", "S2", "S3"], ["S1", "S2", "S4", "S5"]])
        self.assertEqual([e["to"] for e in files["route_shapes.json"]["39A"]], [["Stop 3", "LUAS Tallaght"], ["Stop 5"]])

    def test_one_through_line_beats_two_halves(self):
        """Dublin-Athlone and Athlone-Westport pass every stop, but neither takes you from Dublin to Westport."""
        files = builder.build(feed_of([
            ("39A_id", "DAILY", "east", "Athlone", 0, [1, 2, 3]),
            ("39A_id", "DAILY", "west", "Westport", 0, [3, 4, 5]),
            ("39A_id", "DAILY", "through", "Westport", 0, [1, 2, 3, 4, 5]),
        ]))
        self.assertEqual([stop_ids(e) for e in files["route_stops.json"]["39A"]], [["S1", "S2", "S3", "S4", "S5"]])

    def test_one_off_detour_and_future_timetable_lose(self):
        for service in ("ONCE", "LATER"):
            files = builder.build(feed_of([
                ("39A_id", "DAILY", "usual", "Ongar", 0, [1, 2, 3]),
                ("39A_id", service, "odd", "Ongar", 0, [1, 2, 4, 3]),
            ]))
            self.assertEqual([stop_ids(e) for e in files["route_stops.json"]["39A"]], [["S1", "S2", "S3"]], service)

    def test_route_with_nothing_running_yet_is_kept(self):
        files = builder.build(feed_of([("39A_id", "LATER", "t1", "Ongar", 1, [3, 2])]))
        self.assertEqual(stop_ids(files["route_stops.json"]["39A"][0]), ["S3", "S2"])
        self.assertEqual(files["headsign_lookup.json"], {"39A_1": "Ongar"})

    def test_shared_name_has_an_entry_per_route_busiest_first(self):
        files = builder.build(feed_of(
            [("cork", "DAILY", "c1", "Carrigaline", 0, [1, 2])]
            + [("dublin", "DAILY", f"d{n}", "Mulhuddart", 0, [4, 5]) for n in range(2)],
            routes="cork,2,220,3\ndublin,3,220,3\n"))
        self.assertEqual([stop_ids(e) for e in files["route_stops.json"]["220"]], [["S4", "S5"], ["S1", "S2"]])
        self.assertEqual([points(e)[0][0] for e in files["route_shapes.json"]["220"]], [53.04, 53.01])
        self.assertEqual(files["headsign_lookup.json"], {"220_0": "Mulhuddart"})

    def test_modes_and_missing_headsign(self):
        files = builder.build(feed_of(
            [("RED", "DAILY", "l1", "", 0, [1, 2]), ("DUB-CORK-O", "DAILY", "r1", "", 0, [2, 3])],
            routes="RED,10000,Red,0\nDUB-CORK-O,IR,InterCity,2\n"))
        self.assertEqual(files["route_lookup.json"], {"5242_RED": "Red", "5422_DUB-CORK-O": "InterCity"})
        self.assertEqual(files["headsign_lookup.json"], {"Red_0": "Stop 2", "InterCity_0": "Stop 3"})

    def test_row_order_does_not_change_the_bytes(self):
        trips = [("39A_id", "DAILY", f"t{n}", head, n % 2, [1, 2, 3 + n % 2])
                 for n, head in enumerate(["Ongar", "UCD", "Ongar", "Bray", "UCD", "Ongar"])]
        first, second = (builder.build(feed_of(order)) for order in (trips, trips[::-1]))
        self.assertEqual({n: builder.encode(c) for n, c in first.items()},
                         {n: builder.encode(c) for n, c in second.items()})

    def test_encoding_is_compact_utf8(self):
        self.assertEqual(builder.encode({"b": "Dún Laoghaire", "a": 1}), '{"a":1,"b":"Dún Laoghaire"}'.encode())


class SimplifyTests(unittest.TestCase):
    def test_keeps_corners_and_drops_points_within_tolerance(self):
        metre = 1 / builder.METRES_PER_DEGREE
        # 50 m up to a corner and back down; the second point is 5 m off the way up.
        line = [(53.0, -6.0), (53.0 + 30 * metre, -5.99), (53.0 + 50 * metre, -5.98), (53.0, -5.97)]
        self.assertEqual(builder.simplify(line, tolerance=16), [line[0], line[2], line[3]])

    def test_the_drawn_line_stays_within_two_metres(self):
        """A street corner cut by 3 m puts the line on the pavement; 1.5 m is within the road."""
        metre = 1 / builder.METRES_PER_DEGREE
        for off, kept in ((3, True), (1.5, False)):
            line = [(53.0, -6.0), (53.0 + off * metre, -5.999), (53.0, -5.998)]
            self.assertEqual(len(builder.simplify(line)) == 3, kept, off)

    def test_loop_survives(self):
        loop = [(53.0, -6.0), (53.01, -6.0), (53.01, -5.99), (53.0, -6.0)]
        self.assertEqual(builder.simplify(loop), loop)


class LineEncodingTests(unittest.TestCase):
    def test_googles_example(self):
        line = [(38.5, -120.2), (40.7, -120.95), (43.252, -126.453)]
        self.assertEqual(builder.encode_line(line), "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        self.assertEqual(builder.decode_line("_p~iF~ps|U_ulLnnqC_mqNvxq`@"), line)

    def test_round_trip_to_five_places(self):
        line = [(53.344123, -6.259512), (53.0, 0.0), (-0.00001, 179.99999), (53.344128, -6.259508)]
        self.assertEqual(builder.decode_line(builder.encode_line(line)),
                         [(round(lat, 5), round(lon, 5)) for lat, lon in line])


class BundledFilesTests(unittest.TestCase):
    """The files committed in Turas/Resources agree with each other."""

    def load(self, name):
        with open(f"{builder.RESOURCES}/{name}", encoding="utf-8") as file:
            return json.load(file)

    def test_every_route_has_stops_a_line_and_destinations(self):
        stops, shapes = self.load("route_stops.json"), self.load("route_shapes.json")
        headsigns = self.load("headsign_lookup.json")
        self.assertEqual(set(self.load("route_lookup.json").values()), set(stops))
        self.assertEqual(set(stops), set(shapes))
        for name, entries in stops.items():
            self.assertEqual([e["direction"] for e in entries], [e["direction"] for e in shapes[name]], name)
            for entry in entries:
                self.assertIn(f"{name}_{entry['direction']}", headsigns)
            for entry in shapes[name]:
                line = points(entry)
                self.assertGreaterEqual(len(line), 2, name)
                # Ireland and Northern Ireland.
                self.assertTrue(all(51 < lat < 56 and -11 < lon < -5 for lat, lon in line), name)


if __name__ == "__main__":
    unittest.main()
