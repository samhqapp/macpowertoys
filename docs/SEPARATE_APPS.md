# Tools with their own app

Six tools are not part of MacPowerToys. Each one is its own signed app, built from this source with one flag. MacPowerToys holds none of their code: `make verify-app` runs `scripts/check-sold-app.zsh`, which fails when it finds any of it.

| App | Tool ID | Bundle ID | Source |
| --- | --- | --- | --- |
| Portman | `portman` | `com.surajmandal.macpowertoys.portman` | this repo and the private Pro repo |
| Fans | `fan` | `com.surajmandal.macpowertoys.fan` | this repo |
| Event Viewer | `logs` | `com.surajmandal.macpowertoys.logs` | this repo |
| Mac Tweaks | `mac-tweaks` | `com.surajmandal.macpowertoys.mac-tweaks` | this repo |
| Companion Two | `companion-two` | `com.surajmandal.macpowertoys.companion-two` | the private Pro repo |
| Companion One | `companion-one` | `com.surajmandal.macpowertoys.companion-one` | the private Pro repo |

## Build one

```sh
make companion TOOL=fan
```

The app lands next to `MacPowerToys.app` in the Release products of `DERIVED_DATA`. `scripts/companion.zsh` writes its Info.plist, and `Companion` in `powertoys/Core/Companion.swift` limits it to its one tool.

On its first start, a separate app copies the settings that its tool had inside MacPowerToys. MacPowerToys keeps its own copy.

## Install one from Marketplace

MacPowerToys installs these apps through Marketplace, like any other tool (see [MARKETPLACE_TOOLS.md](MARKETPLACE_TOOLS.md)). Add this source in Settings, Marketplace:

```text
https://raw.githubusercontent.com/samhqapp/macpowertoys-extras/main/catalog.json
```

If you used one of these tools inside an earlier MacPowerToys, the update adds the source once. You can remove it.

## Publish them

Build each app, notarize it with `make notarize-app INSTALL_APP=<app>`, then run `node scripts/separate_apps_catalog.mjs <apps folder> <output folder>`. It writes one zip for each app and `catalog.json`. The zips go to a release of `samhqapp/macpowertoys-extras`, and the catalog goes to its `main` branch.

## Credits

The fan reader in Fans adapts code from [smctl](https://github.com/leaperone/smctl) (MIT, [license](../powertoys/Core/smctl-LICENSE.txt)).
