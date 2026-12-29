//
//  DemoMarketplace.swift
//  powertoys
//
//  Marketplace in the demo build shows the apps of a JSON file: `-MPTDemoMarketplace <file>`. The file stays out of this
//  repo, so a picture can show apps that are not public. `-MPTDemoRemove <tool id>` opens the Remove sheet of one app, and
//  `-MPTDemoIncluded YES` opens the list of tools inside MacPowerToys. Nothing is ever removed: `AppRemover` is blocked.
//

#if MPT_DEMO
import Foundation

@MainActor
enum DemoMarketplace {
    struct Seed: Decodable {
        let hostVersion: String
        let hostBytes: Int64
        let hostPrice: String
        let toolPrices: [String: String]
        let running: [String]
        let apps: [InstalledApp]
        let lists: [PrivateListing]
    }

    static let seed: Seed? = UserDefaults.standard.string(forKey: "MPTDemoMarketplace").flatMap { path in
        do { return try JSONDecoder().decode(Seed.self, from: Data(contentsOf: URL(fileURLWithPath: path))) } catch {
            NSLog("MacPowerToys Demo: cannot read %@: %@", path, "\(error)")
            return nil
        }
    }
    static var removing: String? { UserDefaults.standard.string(forKey: "MPTDemoRemove") }
    static var showsIncluded: Bool { UserDefaults.standard.bool(forKey: "MPTDemoIncluded") }

    static var scene: DemoScene {
        DemoScene(open: { ToolActionRouter.shared.open(toolID: "main", page: "settings-marketplace", activateApp: false) },
                  steps: [DemoStep(at: 4) {}], tail: 3)
    }
}
#endif
