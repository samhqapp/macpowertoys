# Mac Power Toys: run time recheck (blocked)

Date: 2026-12-11. Audit under recheck: [audit.md](audit.md) at commit 088c842 (v2.2.0).

## Result in one line

A run time recheck on a Mac was attempted and could not run. The test machine's tool access did not reach the checkout or Xcode, so nothing was built, tested or launched. Every finding stays at its code reading mark.

## Package pins

From Package.resolved at 088c842.

| Package | Pin |
|---|---|
| sam-ui | 2.4.36 |
| indiecrumb-swift | 0.3.8 |
| sam-permissions | 0.3.2 |
| PermissionFlow (jaywcjlove) | 2.11.4 |

A plain `git ls-remote` reached indiecrumb-swift and sam-permissions with no login. sam-ui asked for a login. So sam-ui may be private, and a public clone may not build until that is resolved.

## Recheck of the fix list

Marks: Confirmed, Not reproduced, Still unverified.

| Item | Mark | Evidence |
|---|---|---|
| RSync UI duplicate name crash, TransferFileTreeView.swift:551 | Still unverified at run time | Line re-read at 088c842: `Dictionary(uniqueKeysWithValues:)` on `entries.map { ($0.path, $0) }` with no dedupe before it. Swift could not be run on the test machine |
| Awake deep link values, ToolActionRouter.swift:228 to 229 | Still unverified at run time | Lines re-read: a Bool is added to userInfo, AwakeService.swift:39 casts to [String: String]. Not run |
| Fan lock after sleep, FanControlService.swift:380 | Still unverified | Not run. Needs a sleep during a preset change |
| Dev Sync loss paths | Still unverified | Nothing run |
| Launch cost, timers at launch | Still unverified | Process list not reachable, app not reachable |
| iCloud entitlement in Makefile builds | Confirmed in source only | Local.entitlements has no ubiquity kvstore key, powertoys.entitlements has it, Makefile signs every build with Local.entitlements. The installed app could not be read |
| Three samhqapp packages resolve | Partly checked | See Package pins above |
| `ps` cutting long lines with no terminal | Still unverified | Process list not reachable |

## Note for the test step

`make test` stops unless `TEST_SESSION=isolated` is set, because the unit tests launch MacPowerToys as their host on the desktop (Makefile and docs/DEVELOPMENT.md). Plan for when access works:

| Step | Runs where | Needs the owner's OK |
|---|---|---|
| `make build ADHOC=1 PRO=0` on a clone in a scratch folder | Launches nothing, does not use the owner's signing keys | No |
| `make build-for-testing` | Compiles app and tests, launches nothing | No |
| `make props` | Property tests, no app host | No |
| `TEST_SESSION=isolated make test` | Launches the app on the desktop | Yes |
