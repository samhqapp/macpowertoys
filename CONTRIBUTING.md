# Contributing

Thanks for helping improve MacPowerToys.

## Before starting

1. Search existing issues and pull requests.
2. Open an issue before you start, unless one already covers the change.
3. Keep changes focused and avoid unrelated formatting or generated files.

## Local setup

The app uses two private packages, so a public clone cannot build it or its Xcode
tests. These checks work without them, on macOS 26.2 with Swift 6.2 and
[uv](https://docs.astral.sh/uv/):

```bash
git clone https://github.com/samhqapp/macpowertoys.git
cd macpowertoys
make version-guard
make props
uv run --script scripts/validate-marketplace-fixtures.py
```

The Raycast extension also builds on its own, as shown below.
[Packages](docs/DEVELOPMENT.md#packages) lists what is private.

With access to the packages, install Xcode 26.2 and rclone (for the RSync UI
integration tests), then compile everything:

```bash
brew install rclone
make build-for-testing DERIVED_DATA=/tmp/macpowertoys-build-tests
```

## Local verification

Hosted macOS workflows run the unit, package, and UI checks. On the owner's
desktop, compile only. Run executable tests in hosted CI or a separate macOS
account. With access to the private packages, use these checks before you open a
pull request. Run only the tests of the tools or modules you touched; the full
suite runs for a release.

```bash
make build-for-testing DERIVED_DATA=/tmp/macpowertoys-build-tests
TEST_SESSION=isolated make test ADHOC=1 DERIVED_DATA=/tmp/macpowertoys-tests TEST_ARGS=-only-testing:powertoysTests/PortmanTests
make build ADHOC=1 DERIVED_DATA=/tmp/macpowertoys-release
```

`make build-for-testing` compiles the app and all test targets without launching the app. `make test` runs the macOS unit and integration target. Do not run tests during an important RSync UI transfer.

For UI changes, open a signed current build and test each affected flow. Never launch an unsigned UI test runner.

Tests should assert observable behavior at a public or internal module seam. Prefer exhaustive state/enum tables and boundary cases over tests coupled to private methods. Every bug fix should include a test that fails before the fix.

For the Raycast extension:

```bash
cd raycast
npm ci
npm run lint
npm run build
```

`npm run lint` validates source and formatting without requiring a Raycast account. Store submission additionally requires the owner's Raycast username in `raycast/package.json` and a successful `npm run lint:store`, which also validates store metadata and icons.

## Releases

The maintainer makes releases. [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md#signing-install-and-release)
lists what signing, installing, and releasing need.

## Pull requests

- Add or update tests for behavior changes.
- Do not include real user paths, credentials, logs, conversation content, or cloud data.
- Update `CHANGELOG.md` for user-visible changes.
- Keep user-facing names as `MacPowerToys` and `RSync UI`; internal compatibility identifiers may remain unchanged.
- Confirm that no running RSync UI transfer is interrupted during manual testing.

By contributing, you agree that your contribution is licensed under the MIT License.
