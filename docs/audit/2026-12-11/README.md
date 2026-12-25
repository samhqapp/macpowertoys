# Code audit, 2026-12-11

Code reading audit of Mac Power Toys at commit 088c842 (v2.2.0). Nothing was built or run. Each finding is tracked as a GitHub issue below, worst first.

| File | What it is |
|---|---|
| [audit.md](audit.md) | Full audit: applet status, top problems, fix order, per applet notes |
| [build-recheck.md](build-recheck.md) | A run time recheck that could not run, plus the test plan for when it can |

## Marks

| Mark | Meaning |
|---|---|
| Rechecked | The cited lines were opened and the code does what the finding says |
| Reader confirmed | Traced in code, but not every branch |
| Suspected, not run | Depends on macOS, hardware or tool behavior that was not run |

## Issues

| Issue | Severity | Mark | Title |
|---|---|---|---|
| [#93](https://github.com/samhqapp/macpowertoys/issues/93) | High | Rechecked | Dev Sync: three paths move user files into 30 day history and lose them with no prompt |
| [#94](https://github.com/samhqapp/macpowertoys/issues/94) | High | Rechecked | Dev Sync: choosing Keep Internal, Keep External, Keep Both, Mark Same or Exclude on a conflict does nothing to the files |
| [#95](https://github.com/samhqapp/macpowertoys/issues/95) | High | Rechecked | Dev Sync: deleting a folder that has files in it never finishes and rolls back on every start |
| [#96](https://github.com/samhqapp/macpowertoys/issues/96) | High | Rechecked | RSync UI: "List uploaded" crashes the app when the destination has two items with the same path |
| [#97](https://github.com/samhqapp/macpowertoys/issues/97) | High | Rechecked | App shell: "no cost until opened" is not true at launch, background work starts for every user |
| [#98](https://github.com/samhqapp/macpowertoys/issues/98) | Medium | Rechecked | Fan: control stays locked after sleep during a preset change, and a refused quit never restores the saved preset |
| [#99](https://github.com/samhqapp/macpowertoys/issues/99) | Medium | Rechecked | Awake: timed and until actions ignore their seconds and date values |
| [#100](https://github.com/samhqapp/macpowertoys/issues/100) | Medium | Rechecked | Settings: iCloud settings sync does nothing in Makefile builds |
| [#101](https://github.com/samhqapp/macpowertoys/issues/101) | Medium | Rechecked | CI: nothing runs on push or pull request |
| [#102](https://github.com/samhqapp/macpowertoys/issues/102) | Medium | Rechecked | Privacy: README privacy text and app behavior do not match |
| [#103](https://github.com/samhqapp/macpowertoys/issues/103) | Medium | Reader confirmed | RSync UI and Dev Sync: smaller bugs (double submit, rclone left running after quit, Cleanup deletes folders, stuck Dev Sync states and more) |
| [#104](https://github.com/samhqapp/macpowertoys/issues/104) | Medium | Rechecked | Portman: cleanup stops busy servers, ps output may be cut, remote scan fails with a fish login shell |
| [#105](https://github.com/samhqapp/macpowertoys/issues/105) | Medium | Rechecked | Event Viewer: system log read cannot be cancelled or timed out, and Clear Logs comes back at next launch |
| [#106](https://github.com/samhqapp/macpowertoys/issues/106) | Medium | Rechecked | Ruler: live mouse tick stays off after the first ruler opens, plus restore and save gaps |
| [#107](https://github.com/samhqapp/macpowertoys/issues/107) | Medium | Rechecked | Color Picker: default shortcut Shift Cmd 3 takes over the macOS screenshot shortcut |
| [#108](https://github.com/samhqapp/macpowertoys/issues/108) | Medium | Rechecked | Text Extractor: first capture on a display plugged in after launch fails with "display no longer available" |
| [#109](https://github.com/samhqapp/macpowertoys/issues/109) | Medium | Suspected, not run | Input Devices: mouse vs trackpad is guessed from scroll fields, so a Magic Mouse likely gets trackpad settings |
| [#110](https://github.com/samhqapp/macpowertoys/issues/110) | Medium | Reader confirmed | Mac Tweaks: most catalog items have no code behind them, plus backup store and mic meter issues |
| [#111](https://github.com/samhqapp/macpowertoys/issues/111) | Medium | Reader confirmed | System monitor: network totals wrap at 4 GiB, plus process list and GPU reading issues |
| [#112](https://github.com/samhqapp/macpowertoys/issues/112) | Medium | Reader confirmed | App shell: smaller cleanup items (appearance keys, store migration, usage strings, applet registry, dead links, leftovers) |
| [#113](https://github.com/samhqapp/macpowertoys/issues/113) | Medium | Rechecked | Stage Manager: not behind the Pro gate, and restore at quit moves every window of an app |
| [#114](https://github.com/samhqapp/macpowertoys/issues/114) | Medium | Rechecked | Marketplace: synced sources can be dropped, uninstall text overpromises, and other functional bugs |
| [#115](https://github.com/samhqapp/macpowertoys/issues/115) | Medium | Rechecked | Build: a public clone does not build or install cleanly for contributors |

## Suggested fix order

1. [#96](https://github.com/samhqapp/macpowertoys/issues/96) RSync UI duplicate path crash (one line)
2. [#99](https://github.com/samhqapp/macpowertoys/issues/99) Awake timed and until values (one line)
3. [#98](https://github.com/samhqapp/macpowertoys/issues/98) Fan control stuck after sleep
4. [#93](https://github.com/samhqapp/macpowertoys/issues/93), [#94](https://github.com/samhqapp/macpowertoys/issues/94), [#95](https://github.com/samhqapp/macpowertoys/issues/95) Dev Sync loss paths, then conflicts, then folder deletes. Until fixed, consider hiding Two Way and Move to External
5. [#97](https://github.com/samhqapp/macpowertoys/issues/97) Launch cost
6. [#100](https://github.com/samhqapp/macpowertoys/issues/100) iCloud sync entitlement or hide the toggle
7. [#113](https://github.com/samhqapp/macpowertoys/issues/113) Stage Manager Pro gate and restore at quit
8. [#101](https://github.com/samhqapp/macpowertoys/issues/101) CI on pull requests
9. [#102](https://github.com/samhqapp/macpowertoys/issues/102) Privacy text
10. The rest

Some security hardening items were found and are tracked privately.
