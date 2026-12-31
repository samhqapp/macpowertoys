# Development

## Build

You need macOS 26.2 or later, Xcode 26.2 or later, and
[rclone](https://rclone.org/install/) for RSync UI. Building the app also needs
two private packages; [Packages](#packages) lists what works without them.

```bash
brew install rclone
make build ADHOC=1         # ad hoc signature, needs no certificate
make build                 # signed with the maintainer's Developer ID certificate
make build-for-testing     # compiles the app and test bundles, launches nothing
```

You can also open `powertoys.xcodeproj` and run the `powertoys` scheme.
A routine PR that is not a release needs only the tests of the tools or modules
it touches, such as
`TEST_SESSION=isolated make test TEST_ARGS=-only-testing:powertoysTests/PortmanTests`. The full suite
runs for a release.

Executable tests launch the app as a test host. Run them with
`TEST_SESSION=isolated make test` while nothing you need is in front. Add
`ADHOC=1` without the maintainer's Apple Development certificate.

## Signing, install, and release

- `DEVELOPMENT_TEAM=<team>` signs `make build` with your own Developer ID.
- `make install` and `make release` are for the maintainer. They accept only an
  app signed by the maintainer's team, built from a clean commit.
- `make install` also builds the Raycast extension, which needs Node.
  `RAYCAST=0` skips it.
- Fan control needs a root helper. The app and the helper accept each other only
  with the maintainer's signature, so fan control does not work in a build that
  you sign yourself or with `ADHOC=1`.
- iCloud settings sync needs an iCloud entitlement that these builds do not have.
  Its switch is off and says so.
- The paths of your Mac go in `local.mk` beside the Makefile, one
  `NAME ?= value` on each line, or in the environment. Git ignores that file.
  Without it, `make build` builds the free app.
- `PRO_ROOT` is the folder of the optional Pro sources. A build stops when that
  folder has none. `make install` and `make release` also stop without
  `PRO_ROOT`, unless you pass `PRO=0`.
- `make release` reads the notary key from the file in `ASC_ENV`, the crash
  symbol key from `IC_SECRET_KEY` or the file in `IC_KEYS`, and the publish
  scripts from the folder in `RELEASE_BACKEND`. Without the last two it prints
  what it skipped.
- `release.json` names the version and the edition of the DMG: `pro` with the
  Pro tools, or `free` with only the code in this repository.

## Packages

Two packages are private and stay private. Xcode resolves every package before
it builds, so without access to both, no app or Xcode test target builds.

| Package | Access | Used for |
| --- | --- | --- |
| Sam UI | Private | Every window, page, card, control, and menu panel |
| Usage and crash reports | Private | The daily counts and crash reports in [PRIVACY.md](../PRIVACY.md) |
| [Sam Permissions](https://github.com/samhqapp/sam-permissions) | Public | Permission requests and their guides |
| [PermissionFlow](https://github.com/jaywcjlove/PermissionFlow) | Public | Used by Sam Permissions |

What works in a public clone:

| Command | Needs | Result |
| --- | --- | --- |
| `make props` | macOS 26.2, Swift 6.2 | Property tests on the app's own logic, with no app or window |
| `make version-guard` | A shell | Checks that `VERSION` and the project agree |
| `uv run --script scripts/validate-marketplace-fixtures.py` | uv | Checks the Marketplace schema and examples |
| `npm ci`, `npm run lint`, `npm run build` in `raycast` | Node | The Raycast extension |

What needs the private packages: `make build` (also with `ADHOC=1`),
`make build-for-testing`, `make test`, `make demo`, `make install`, and a build
in Xcode.

Pull requests from a public clone are welcome. GitHub runs the first three
checks on each one, and the maintainer builds the app before merging.

Each package the app uses directly is pinned to an exact version tag in
`powertoys.xcodeproj/project.pbxproj`. To update one, tag a new version in its
repository, change the exact version here, resolve, review
`Package.resolved`, and run the tests.

## Tool lifetime

Each tool keeps its own window and saved state. Windows restore their display
and position before they appear. Heavy work runs only while a window or panel
needs it. Optional menu bar summaries and enabled background features keep
their own lifetimes.

## RSync UI and rclone

Provider credentials and remote configuration stay under rclone's control.
Every transfer is planned with a dry run before data moves. Completed progress
survives relaunches, **Recalculate** adds only newly found work, and each
transfer keeps its latest 100 local changes. Never replace a running
installation during a transfer.

## Raycast

Import the `raycast` directory into Raycast. The extension opens the launcher
and supported tools. `make install` rebuilds and reloads it.
