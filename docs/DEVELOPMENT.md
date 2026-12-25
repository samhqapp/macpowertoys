# Development

## Build

You need macOS 26.2 or later, Xcode 26.2 or later, and
[rclone](https://rclone.org/install/) for RSync UI.

```bash
brew install rclone
make build ADHOC=1         # ad hoc signature, works on every Mac
make build                 # signed with the maintainer's Developer ID certificate
make build-for-testing     # compiles the app and test bundles, launches nothing
```

You can also open `powertoys.xcodeproj` and run the `powertoys` scheme.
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
- `make release` reads the notary key from the file in `ASC_ENV`, the crash
  symbol key from `IC_SECRET_KEY` or the file in `IC_KEYS`, and the publish
  scripts from the folder in `RELEASE_BACKEND`. Without the last two it prints
  what it skipped.

## Packages

Sam UI and some other `samhqapp` packages are private for now. Without access
to them, Xcode cannot resolve the packages and nothing builds.

| Package | Repository | Used for |
| --- | --- | --- |
| Sam UI | [samhqapp/sam-ui](https://github.com/samhqapp/sam-ui) | Every window, page, card, control, and menu panel |

The package is pinned to an exact version tag in
`powertoys.xcodeproj/project.pbxproj`. To update it, tag a new version in its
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
