# Tools with their own app

Seven tools are not part of MacPowerToys. Each one is its own signed app, built from this source with one flag. MacPowerToys does not contain these tools: `make verify-app` runs `scripts/check-sold-app.zsh`, which fails when it finds their main types, their texts, or the root helper. A few shared names, such as a shortcut's saved key, stay in the code.

| App | Tool ID | Bundle ID | Source |
| --- | --- | --- | --- |
| Portman | `portman` | `com.surajmandal.macpowertoys.portman` | this repo and the private Pro repo |
| Fans | `fan` | `com.surajmandal.macpowertoys.fan` | this repo and the private Pro repo |
| Event Viewer | `logs` | `com.surajmandal.macpowertoys.logs` | this repo |
| Mac Tweaks | `mac-tweaks` | `com.surajmandal.macpowertoys.mac-tweaks` | this repo |
| Companion Two | `companion-two` | `com.surajmandal.macpowertoys.companion-two` | the private Pro repo |
| Companion One | `companion-one` | `com.surajmandal.macpowertoys.companion-one` | the private Pro repo |
| System Control | `system-control` | `com.surajmandal.macpowertoys.system-control` | this repo and the private Pro repo |

Each app has its own icon in the menu bar and its own process. Quit one from the menu of its icon; MacPowerToys and the other apps keep running.

## Settings

When MacPowerToys is on the Mac, Settings in any of these apps opens the MacPowerToys window on that app's page. The app opens its own settings only when MacPowerToys is missing or too old to have `MPTShowsSeparateApps` in its Info.plist.

MacPowerToys holds no code or text of these apps. Each app saves its settings page as data in its own defaults, and MacPowerToys draws it (`SeparateAppPage`):

- `SeparateAppSettings` (in the app) lists the rows, saves the page under `settingsPage`, and applies the changes it finds under `settingsChanges`. A Pro tool lists its rows in `AppletHooks.separateSettings`.
- `SeparateApps` (in MacPowerToys) finds the apps in `/Applications` and among the Marketplace installs, checks their signature, and saves each change. If the app is not running, MacPowerToys starts it in the background so it can apply the change.
- `macpowertoys://open/main/tool/<tool ID>/<section ID>` opens a page at one of its parts.

A setting that needs the app itself, such as recording a shortcut or drawing a fan curve, is a button that opens it there.

## Build one

```sh
make companion TOOL=fan
```

The app lands next to `MacPowerToys.app` in the Release products of `DERIVED_DATA`. `scripts/companion.zsh` writes its Info.plist, and `Companion` in `powertoys/Core/Companion.swift` limits it to its one tool. Its icon is `powertoys/CompanionIcons/AppIcon-<tool ID>.icon`.

On its first start, a separate app copies the settings that its tool had inside MacPowerToys. MacPowerToys keeps its own copy.

To build one and put it in `/Applications`, commit your changes and run this. It quits the running copy, swaps in the new one, and opens it again if it was running, so an old copy never stays beside a new one:

```sh
make install-companion TOOL=fan ALLOW_INSTALL=1
```

## Install one from Marketplace

MacPowerToys installs these apps through Marketplace, like any other tool (see [MARKETPLACE_TOOLS.md](MARKETPLACE_TOOLS.md)). It adds their source once, and tries again at the next start when the Mac is offline. You can remove the source, and nothing installs until you click. To add it back, paste this in Settings, Marketplace:

```text
https://raw.githubusercontent.com/samhqapp/releases/main/macpowertoys/catalog.json
```

Before you uninstall Companion One, remove its hooks and turn off "Restart a stuck sandbox service" in the app. Uninstalling deletes the app, not its settings or the helper that recovery uses.

## Publish them

Build each app, notarize it with `make notarize-app INSTALL_APP=<app>`, then run `node scripts/separate_apps_catalog.mjs <apps folder> <output folder>`. It writes one zip and one icon for each app, and `catalog.json`. All go to [samhqapp/releases](https://github.com/samhqapp/releases), which holds the download files of every samhq app: each zip to its own release, tagged `macpowertoys-<tool ID>-v<version>`, and the catalog and the `icons` folder to the `macpowertoys` folder on `main`.

## Credits

The fan reader in Fans adapts code from [smctl](https://github.com/leaperone/smctl) (MIT, [license](../powertoys/Core/smctl-LICENSE.txt)).
