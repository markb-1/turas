import XCTest
@testable import Turas

final class FavouritesStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "FavouritesStoreTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func entry(_ name: String, mode: TransportMode = .bus, agency: String? = "5249", direction: Int? = nil) -> SavedRoute {
        SavedRoute(mode: mode, route: RouteRef(name: name, agencyId: agency), direction: direction, agencyName: nil)
    }

    @MainActor
    func testRecentsAreMostRecentFirstAndDeduplicated() {
        let store = FavouritesStore(defaults: defaults)
        store.recordSelection(entry("39A"))
        store.recordSelection(entry("46A"))
        store.recordSelection(entry("39A", direction: 1))

        XCTAssertEqual(store.recents.map(\.route.name), ["39A", "46A"])
        XCTAssertEqual(store.recents.first?.direction, 1, "the later selection replaces the earlier one")
    }

    @MainActor
    func testRecentsAreCapped() {
        let store = FavouritesStore(defaults: defaults)
        for i in 0..<(FavouritesStore.maxRecents + 5) {
            store.recordSelection(entry("R\(i)"))
        }
        XCTAssertEqual(store.recents.count, FavouritesStore.maxRecents)
        XCTAssertEqual(store.recents.first?.route.name, "R\(FavouritesStore.maxRecents + 4)")
    }

    @MainActor
    func testSameNameDifferentAgencyAreDifferentEntries() {
        let store = FavouritesStore(defaults: defaults)
        store.recordSelection(entry("220", agency: "5249"))
        store.recordSelection(entry("220", agency: "5401"))
        XCTAssertEqual(store.recents.count, 2)
    }

    @MainActor
    func testEntryWithoutAgencyIsReplacedByTheAgencyKeyedOne() {
        // Selected from the bundled list (no agency), then again once the
        // server's list arrives with agency IDs: still one entry.
        let store = FavouritesStore(defaults: defaults)
        store.recordSelection(entry("39A", agency: nil))
        store.recordSelection(entry("39A", agency: "1"))
        XCTAssertEqual(store.recents.map(\.route.agencyId), ["1"], "the agency-keyed entry replaces the old one")
    }

    @MainActor
    func testRecentsPersistAcrossInstances() {
        let first = FavouritesStore(defaults: defaults)
        first.recordSelection(entry("39A", direction: 1))
        let second = FavouritesStore(defaults: defaults)
        XCTAssertEqual(second.recents, first.recents)
    }

    // MARK: - Saved

    private let collegeGreen = SavedStop(StopTarget(SampleData.collegeGreen, mode: .bus))
    private let abbeyStreet = SavedStop(StopTarget(SampleData.abbeyStreet, mode: .luas))

    private func route(_ name: String = "39A", direction: Int = 0, destinations: [String] = ["Ongar"]) -> SavedRouteStop {
        SavedRouteStop(route: RouteRef(name: name, agencyId: "1"), mode: .bus, direction: direction, headsign: destinations.first,
                       stop: SavedPlace(id: "8220DB000400", name: "College Green", lat: 53.3441, lon: -6.2595), destinations: destinations)
    }

    @MainActor
    func testStopsSaveOnceInOrderAndPersist() {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        store.save(abbeyStreet)
        store.save(collegeGreen)
        XCTAssertEqual(store.saved.stops.map(\.stop.id), ["8220DB000400", "LUAS-ABB"], "saving twice keeps one")
        XCTAssertTrue(store.isSaved(SavedStop(StopTarget(SampleData.collegeGreen, mode: .bus), name: "Another name")),
                      "a stop is the same by ID and mode, whatever it is called")
        XCTAssertFalse(store.isSaved(SavedStop(StopTarget(SampleData.collegeGreen, mode: .luas))))

        let reopened = FavouritesStore(defaults: defaults)
        XCTAssertEqual(reopened.saved, store.saved)
        XCTAssertEqual(reopened.saved.stops.first?.target, StopTarget(SampleData.collegeGreen, mode: .bus))
    }

    @MainActor
    func testRemoveSaysWhereItWasSoUndoPutsItBack() {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        store.save(abbeyStreet)
        let index = store.remove(collegeGreen)
        XCTAssertEqual(index, 0)
        XCTAssertEqual(store.saved.stops, [abbeyStreet])
        store.save(collegeGreen, at: index)
        XCTAssertEqual(store.saved.stops, [collegeGreen, abbeyStreet])
        XCTAssertNil(store.remove(SavedStop(StopTarget(SampleData.taraStreet, mode: .train))))
    }

    @MainActor
    func testRoutesAreKeyedByDirectionStopAndDestinations() {
        let store = FavouritesStore(defaults: defaults)
        store.save(route())
        XCTAssertTrue(store.isSaved(route()))
        XCTAssertFalse(store.isSaved(route(direction: 1)))
        XCTAssertFalse(store.isSaved(route(destinations: [])), "every trip is another entry than the Ongar run")
        store.save(route(destinations: []))
        XCTAssertEqual(store.saved.routes.count, 2)
    }

    @MainActor
    func testReorderAndDelete() {
        let store = FavouritesStore(defaults: defaults)
        store.save(route("39A"))
        store.save(route("46A"))
        store.save(route("15"))
        store.moveRoutes(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(store.saved.routes.map(\.route.name), ["15", "39A", "46A"])
        store.deleteRoutes(at: IndexSet(integer: 1))
        XCTAssertEqual(store.saved.routes.map(\.route.name), ["15", "46A"])

        store.save(collegeGreen)
        store.save(abbeyStreet)
        store.moveStops(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(store.saved.stops, [abbeyStreet, collegeGreen])
        store.deleteStops(at: IndexSet(integer: 0))
        XCTAssertEqual(FavouritesStore(defaults: defaults).saved.stops, [collegeGreen])
    }

    /// A later build adds journeys under the same key: this one reads the
    /// document without them, skips an entry it cannot read, and keeps the
    /// key it does not know when it writes.
    @MainActor
    func testSavedDocumentKeepsWhatThisBuildDoesNotKnow() throws {
        let document = """
        {"journeys": [{"id": "j1", "name": "To St. Stephen's Green", "ways": []}],
         "stops": [{"stop": {"id": "X", "name": "Ferry pier", "lat": 53.3, "lon": -6.2}, "mode": "ferry", "memberIds": ["X"]},
                   {"stop": {"id": "8220DB000400", "name": "College Green", "lat": 53.3441, "lon": -6.2595}, "mode": "bus", "memberIds": ["8220DB000400"]}]}
        """
        defaults.set(Data(document.utf8), forKey: FavouritesStore.savedKey)

        let store = FavouritesStore(defaults: defaults)
        XCTAssertEqual(store.saved.stops.map(\.stop.id), ["8220DB000400"], "the unknown mode is skipped, the rest read")
        XCTAssertTrue(store.saved.routes.isEmpty, "a missing key reads as empty")

        store.save(route())
        let written = try XCTUnwrap(defaults.data(forKey: FavouritesStore.savedKey))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let journeys = try XCTUnwrap(object["journeys"] as? [[String: Any]])
        XCTAssertEqual(journeys.first?["id"] as? String, "j1", "the journeys survive this build's write")
        XCTAssertEqual((object["routes"] as? [Any])?.count, 1)
    }

    /// An entry this build cannot read (a later build's mode) and fields it
    /// does not know (a label, a field inside the stop) survive its writes;
    /// a delete or a move touches only the entries it shows.
    @MainActor
    func testUnreadableEntriesAndUnknownFieldsSurviveAWrite() throws {
        let document = """
        {"stops": [{"stop": {"id": "X", "name": "Ferry pier", "lat": 53.3, "lon": -6.2}, "mode": "ferry", "memberIds": ["X"]},
                   {"stop": {"id": "8220DB000400", "name": "College Green", "lat": 53.3441, "lon": -6.2595, "platform": "B"},
                    "mode": "bus", "memberIds": ["8220DB000400"], "label": "Work"}]}
        """
        defaults.set(Data(document.utf8), forKey: FavouritesStore.savedKey)
        let store = FavouritesStore(defaults: defaults)
        XCTAssertEqual(store.saved.stops, [collegeGreen])

        store.save(abbeyStreet)
        func storedStops() throws -> [[String: Any]] {
            let data = try XCTUnwrap(defaults.data(forKey: FavouritesStore.savedKey))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(object["stops"] as? [[String: Any]])
        }
        var stops = try storedStops()
        XCTAssertEqual(stops.count, 3, "the ferry stop survives the write")
        XCTAssertEqual(stops[0]["mode"] as? String, "ferry", "in its place")
        XCTAssertEqual(stops[1]["label"] as? String, "Work", "an unknown field survives")
        XCTAssertEqual((stops[1]["stop"] as? [String: Any])?["platform"] as? String, "B", "and one inside the stop")
        XCTAssertEqual((stops[2]["stop"] as? [String: Any])?["id"] as? String, "LUAS-ABB")

        store.moveStops(from: IndexSet(integer: 1), to: 0)
        stops = try storedStops()
        XCTAssertEqual(stops.map { ($0["stop"] as? [String: Any])?["id"] as? String }, ["X", "LUAS-ABB", "8220DB000400"])
        XCTAssertEqual(stops[2]["label"] as? String, "Work", "a moved entry keeps its fields")

        store.remove(collegeGreen)
        stops = try storedStops()
        XCTAssertEqual(stops.map { ($0["stop"] as? [String: Any])?["id"] as? String }, ["X", "LUAS-ABB"], "a delete takes only its entry")
    }

    @MainActor
    func testSameRouteDirectionAndStopMatchesWhateverTheDestinations() {
        let store = FavouritesStore(defaults: defaults)
        store.save(route(destinations: ["Ongar"]))
        XCTAssertEqual(store.savedEntry(matching: route(destinations: [])), route(destinations: ["Ongar"]))
        XCTAssertNil(store.savedEntry(matching: route(direction: 1, destinations: [])))
        XCTAssertNil(store.savedEntry(matching: route("46A")))
    }

    @MainActor
    func testUnreadableDocumentStartsEmpty() {
        defaults.set(Data("not json".utf8), forKey: FavouritesStore.savedKey)
        XCTAssertTrue(FavouritesStore(defaults: defaults).saved.isEmpty)
    }

    @MainActor
    func testLastTabIsRememberedAndStartsOnBus() {
        let store = FavouritesStore(defaults: defaults)
        XCTAssertEqual(store.lastTab, .bus)
        store.lastTab = .saved
        XCTAssertEqual(FavouritesStore(defaults: defaults).lastTab, .saved)
        defaults.set("ferry", forKey: "turas.lastTab.v1")
        XCTAssertEqual(FavouritesStore(defaults: defaults).lastTab, .bus, "an unknown tab opens on Bus")
    }

    @MainActor
    func testOldStarredRoutesAreCleared() {
        defaults.set(Data("[]".utf8), forKey: "turas.starredRoutes.v1")
        _ = FavouritesStore(defaults: defaults)
        XCTAssertNil(defaults.data(forKey: "turas.starredRoutes.v1"))
    }

    // MARK: - Journeys

    @MainActor
    func testJourneysSaveGainWaysEditAndPersist() {
        let store = FavouritesStore(defaults: defaults)
        let journey = Journey(id: "J", name: "To St. Stephen's Green", ways: [JourneySamples.viaDundrum])
        store.save(journey)
        store.save(journey)
        XCTAssertEqual(store.saved.journeys.map(\.id), ["J"], "saved once")
        XCTAssertFalse(store.saved.isEmpty)

        store.add(JourneySamples.viaBalally, to: "J")
        var edited = try! XCTUnwrap(store.journey(id: "J"))
        XCTAssertEqual(edited.ways.map(\.id), ["A", "B"])
        edited.name = "Work"
        edited.ways[0].walks = [300]
        edited.ways.swapAt(0, 1)
        store.update(edited)

        let reloaded = FavouritesStore(defaults: defaults)
        XCTAssertEqual(reloaded.saved.journeys, [edited])
        XCTAssertEqual(reloaded.saved.journeyLegs.count, 4)

        edited.ways = []
        reloaded.update(edited)
        XCTAssertTrue(reloaded.saved.journeys.isEmpty, "a journey with no ways left goes")
    }

    @MainActor
    func testJourneysRemoveForUndoReorderAndDelete() {
        let store = FavouritesStore(defaults: defaults)
        let a = Journey(id: "A", name: "A", ways: [JourneySamples.viaDundrum])
        let b = Journey(id: "B", name: "B", ways: [JourneySamples.viaBalally])
        store.save(a)
        store.save(b)
        let index = store.remove(a)
        XCTAssertEqual(index, 0)
        store.save(a, at: index)
        XCTAssertEqual(store.saved.journeys.map(\.id), ["A", "B"])
        store.moveJourneys(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(store.saved.journeys.map(\.id), ["B", "A"])
        store.deleteJourneys(at: IndexSet(integer: 0))
        XCTAssertEqual(FavouritesStore(defaults: defaults).saved.journeys.map(\.id), ["A"])
    }

    /// A later build's fields on a journey and on its ways survive this
    /// build's edits, and a journey it cannot read keeps its place.
    @MainActor
    func testJourneyFieldsThisBuildDoesNotKnowSurviveAnEdit() throws {
        let store = FavouritesStore(defaults: defaults)
        store.save(Journey(id: "J", name: "To St. Stephen's Green", ways: [JourneySamples.viaDundrum]))
        var data = try XCTUnwrap(defaults.data(forKey: FavouritesStore.savedKey))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var journeys = try XCTUnwrap(object["journeys"] as? [[String: Any]])
        journeys[0]["arriveBy"] = "09:00"
        var ways = try XCTUnwrap(journeys[0]["ways"] as? [[String: Any]])
        ways[0]["colour"] = "blue"
        var legs = try XCTUnwrap(ways[0]["legs"] as? [[String: Any]])
        legs[1]["quietCarriage"] = true
        ways[0]["legs"] = legs
        journeys[0]["ways"] = ways
        journeys.insert(["id": "F", "name": "Ferry", "ways": "not a list"], at: 0)
        object["journeys"] = journeys
        defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: FavouritesStore.savedKey)

        let later = FavouritesStore(defaults: defaults)
        XCTAssertEqual(later.saved.journeys.map(\.id), ["J"])
        var edited = try XCTUnwrap(later.journey(id: "J"))
        edited.name = "Work"
        edited.ways[0].walks = [180]
        later.update(edited)

        data = try XCTUnwrap(defaults.data(forKey: FavouritesStore.savedKey))
        object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        journeys = try XCTUnwrap(object["journeys"] as? [[String: Any]])
        XCTAssertEqual(journeys.map { $0["id"] as? String }, ["F", "J"])
        XCTAssertEqual(journeys[1]["name"] as? String, "Work")
        XCTAssertEqual(journeys[1]["arriveBy"] as? String, "09:00")
        let way = try XCTUnwrap((journeys[1]["ways"] as? [[String: Any]])?.first)
        XCTAssertEqual(way["colour"] as? String, "blue", "a way keeps its unknown field")
        XCTAssertEqual(way["walks"] as? [Int], [180])
        let keptLegs = try XCTUnwrap(way["legs"] as? [[String: Any]])
        XCTAssertNil(keptLegs[0]["quietCarriage"])
        XCTAssertEqual(keptLegs[1]["quietCarriage"] as? Bool, true, "and so does a leg")
        later.save(collegeGreen)
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(defaults.data(forKey: FavouritesStore.savedKey))) as? [String: Any])
        let againWay = try XCTUnwrap(((again["journeys"] as? [[String: Any]])?[1]["ways"] as? [[String: Any]])?.first)
        XCTAssertEqual((againWay["legs"] as? [[String: Any]])?[1]["quietCarriage"] as? Bool, true, "through an unrelated save")
    }

    func testDefaultWalkBetweenStopsAndWayLabels() {
        // Dundrum Luas bus stop to the Luas: 75 m, 1:21 + 1 min: 3 min.
        XCTAssertEqual(Journey.defaultWalk(from: JourneySamples.dundrumBus, to: JourneySamples.dundrum), 180)
        XCTAssertEqual(Journey.defaultWalk(from: JourneySamples.dundrum, to: JourneySamples.dundrum), 60, "a minute to find the stop")
        XCTAssertEqual(JourneySamples.viaDundrum.label, "via Dundrum Luas")
        XCTAssertEqual(JourneySamples.fourteen.key, "bus|1|14|0|8250DB002859|8250DB002825")
        let target = JourneySamples.greenFromDundrum.focusTarget
        XCTAssertEqual(target.narrowedTo, ["Broombridge", "Parnell"])
        XCTAssertEqual(target.stop?.id, "8250GA00286")
    }
}
