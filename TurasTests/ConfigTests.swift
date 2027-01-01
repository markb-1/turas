import XCTest
@testable import Turas

final class ConfigTests: XCTestCase {
    func testValidConfig() {
        let config = Config.serverConfig(from: [
            "TURAS_SERVER_URL": "https://turas.example.com/",
            "TURAS_SERVER_API_KEY": " secret ",
        ])
        XCTAssertEqual(config, ServerConfig(baseURL: "https://turas.example.com", apiKey: "secret"))
    }

    func testHostWithPort() {
        let config = Config.serverConfig(from: [
            "TURAS_SERVER_URL": "http://192.168.1.5:8080",
            "TURAS_SERVER_API_KEY": "k",
        ])
        XCTAssertEqual(config?.baseURL, "http://192.168.1.5:8080")
    }

    func testMissingOrUnsubstitutedValues() {
        XCTAssertNil(Config.serverConfig(from: nil))
        XCTAssertNil(Config.serverConfig(from: [:]))
        XCTAssertNil(Config.serverConfig(from: ["TURAS_SERVER_URL": "https://a.example"]))
        XCTAssertNil(Config.serverConfig(from: ["TURAS_SERVER_URL": "", "TURAS_SERVER_API_KEY": "k"]))
        XCTAssertNil(Config.serverConfig(from: ["TURAS_SERVER_URL": "$(TURAS_SERVER_URL)", "TURAS_SERVER_API_KEY": "k"]))
        XCTAssertNil(Config.serverConfig(from: ["TURAS_SERVER_URL": "https://a.example", "TURAS_SERVER_API_KEY": "$(TURAS_SERVER_API_KEY)"]))
        XCTAssertNil(Config.serverConfig(from: ["TURAS_SERVER_URL": "not a url", "TURAS_SERVER_API_KEY": "k"]))
    }

    func testStubRunsKeepStaticDataOutOfTheDiskCache() {
        // Canned /stops answers on disk would outlive the run by 7 days and
        // show in later live runs.
        XCTAssertNil(AppDependencies.staticDataCacheDirectory(environment: ["TURAS_UITEST_STUB": "1"]))
        XCTAssertNotNil(AppDependencies.staticDataCacheDirectory(environment: [:]))
        XCTAssertEqual(AppDependencies.staticDataCacheDirectory(environment: [:]), StaticDataStore.defaultCacheDirectory())
    }

    func testOnlyStubRunsSetTheirAppearance() {
        XCTAssertEqual(AppDependencies.uiTestColorScheme(["TURAS_UITEST_STUB": "1", "TURAS_UITEST_APPEARANCE": "dark"]), .dark)
        XCTAssertEqual(AppDependencies.uiTestColorScheme(["TURAS_UITEST_STUB": "1", "TURAS_UITEST_APPEARANCE": "light"]), .light)
        XCTAssertNil(AppDependencies.uiTestColorScheme(["TURAS_UITEST_STUB": "1"]), "follows the device")
        XCTAssertNil(AppDependencies.uiTestColorScheme(["TURAS_UITEST_APPEARANCE": "dark"]), "a normal run ignores it")
    }

    func testOnlyAStubRunHoldsTheSaveNote() {
        XCTAssertEqual(AppDependencies.saveNoteDuration(environment: ["TURAS_UITEST_STUB": "1", "TURAS_UITEST_HOLD_NOTE": "1"]), .seconds(60))
        XCTAssertEqual(AppDependencies.saveNoteDuration(environment: ["TURAS_UITEST_STUB": "1"]), .seconds(4))
        XCTAssertEqual(AppDependencies.saveNoteDuration(environment: ["TURAS_UITEST_HOLD_NOTE": "1"]), .seconds(4), "a normal run ignores it")
    }
}

/// The manifest Apple reads must ship in the app and say what the code does.
final class PrivacyManifestTests: XCTestCase {
    func testManifestShipsAndDeclaresUserDefaultsOnly() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"), "in the app bundle's root")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        let manifest = try XCTUnwrap(plist)
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0)
        let apis = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        XCTAssertEqual(apis.compactMap { $0["NSPrivacyAccessedAPIType"] as? String }, ["NSPrivacyAccessedAPICategoryUserDefaults"])
    }
}
