# Changelog

Notable changes are documented here. The project follows semantic versioning after its first stable release.

## [Unreleased]

### Changed

- A row in a list lights up as a whole, out to the edges of its card. Before, a
  rounded box stood inside or around it (#444).

## [3.0.0] - 2027-01-01

### Added

- Window Control is a new, free tool. Move the front window to a half, a third
  or a quarter of the screen with a shortcut, and switch between groups of
  windows from a strip at the edge of the display.
- Marketplace lists every app that belongs to MacPowerToys on your Mac, with
  its state, size and price. You can turn each one on or off, open its
  settings, and remove it. The parts and add-ons of an app stand under it,
  joined by lines, also when one of them is not installed.
- Remove takes the whole app: its settings, saved data, caches, logs, login
  item, background jobs, and the helper tool when no other app uses it. Before
  that it lists what goes to the Trash and what stays.
- The MacPowerToys app list is always one of the Marketplace sources.
- A Marketplace catalog can name the price of a tool.
- Every tool that can show in the menu bar has a control at the right of the
  title bar: Combined, Separate, Both or Hidden, and On or Off. Its list
  previews each choice in a small menu bar.
- Both is a new place in the menu bar: a row in the MacPowerToys menu and an
  icon of its own.
- Drag the rows and cards of the MacPowerToys menu into the order you want.
- A separate app can have a button beside Settings in the MacPowerToys menu that
  opens the app's own window.
- A separate app can have a tab of its own in the MacPowerToys menu, with its
  live readings, controls and settings.
- Hold Command and drag the tabs of the MacPowerToys menu into the order you
  want, like the icons in the menu bar.
- Click CPU or Memory above Top processes to sort the list by it.
- The Ruler can have its own menu bar icon.
- Ruler: hold Shift and drag to mark the space between two edges and read its
  size. Click the number to copy it, drag an end to change it, and press Delete
  to remove it.
- Input Control: middle click with a three-finger click or tap, a Force Click,
  or a held key; side button actions, per app and per mouse, including your own shortcut; a
  filter for the double clicks of a worn mouse; and a keyboard cleaning lock.
- Input Control finds the extra buttons of your mouse, from button 6 up, and a
  wheel that tilts, and lists each one with an action and a name you can change.
  Each mouse has its own page of buttons with a drawing. When a mouse does not
  report a button, press it under More options to add it.
- Input Control: a mouse can have its own scroll settings, apart from the
  other mice.
- Text Extractor has a Keep history setting. Turn it off and new texts are
  copied but not saved.
- Text Extractor keeps the layout of the text it reads. Keep lines keeps
  indents, gaps and paragraphs, Join lines joins wrapped lines, and Table
  separates columns with tabs.
- Text Extractor shows each capture on a small card in the corner, where you
  can copy, pin, edit, or change the line breaks.
- Text Extractor reads the image or PDF on the clipboard, and image and PDF
  files that you drop on its menu bar panel or icon.
- The Text Extractor menu bar panel has a search, pinned and recent texts, and
  keys for the language, the quality and the line breaks.
- Text Extractor can pin and edit texts, and filter them by pinned, links and
  tables.
- Awake can stop when an app you pick quits.
- To remove a shortcut, click it and press Delete.

### Changed

- MacPowerToys now holds only everyday tools. The others become separate apps,
  which come later to Settings, Marketplace. If you use one of them, stay on
  2.2.0 until then.
- A tool that is off shows its settings in gray, in the same place as when
  it is on.
- The main window can no longer get too short to read a page.
- MacPowerToys runs on macOS 14 and later. It needed macOS 26.2.
- Input Devices is now called Input Control.
- Ruler: the F and S keys no longer change floating and shadow. Use the menu
  instead.
- Segmented controls mark the current choice with a white key that glides to
  the next one.
- The setting None for a menu bar icon is now called Hidden.
- Right-click a reading in the combined menu to open its settings.
- Awake is one row in the menu. Keep display on is on the Awake page.
- Text Extractor is one page in the main window, with the last text, the
  settings and the history. The separate history window is gone.
- Text Extractor deletes texts after 30 days, except pinned ones, and keeps the
  history under 100 MB. You can choose 7 or 90 days under Advanced. Before, it
  kept the last 50 texts.
- Text Extractor has a new icon: a handwritten a in a blue selection. The
  sidebar and the menu bar show the same shape.
- Text Extractor languages are a list with a search, not a text field for
  language codes.
- Hold Shift while you drag to move the Text Extractor box. The box shows its
  size.
- Settings you rarely change now sit under Advanced at the bottom, in
  General, Awake, Ruler, Input Control and Dev Sync.
- Settings, empty pages and Dev Sync use plainer words. For example,
  "Parallel transfers" is now "Files copied at once".
- Empty lists say what to do next. Remotes has an Add Remote button.
- MacPowerToys no longer keeps a log of which apps were in front when one of
  its windows opened. The old log is deleted.
- The iCloud sync switch is off, with a note, in builds that cannot use iCloud.
- PRIVACY.md and the help in Settings list what the daily counts send. Crash
  reports are sent only when you click Send.
- The Ruler menus are in English, like the rest of the app's menus.
- Dev Sync no longer shows "Protect destination changes", which had no effect.
- The small sidebar and menu bar symbols now trace each tool's icon, and the
  sidebar and menu bar draw the same symbol.

### Fixed

- RSync UI shows transfer errors and restarts a paused queue.
- Awake turns off at the time you set, also after a link starts it.
- The ruler lets clicks through again.
- Dev Sync no longer refuses a conflict choice as an unsafe action while a sync
  is ending. It waits for the sync, and asks you to try again if the sync takes
  longer. A choice for a file changed on the drive waits the same way.
- An update check that fails runs again when the connection returns, and About
  shows that it failed until then.
- Settings shows when a change has not reached iCloud because the Mac is offline.
- Dev Sync now copies files whose names start with `#` or `;`, checks
  symlink parents even when filenames start with combining marks, and
  reports progress for hard links. Cancelling before rsync starts now
  prevents the transfer from launching.
- Turning off Text Extractor during recognition stops the result from
  replacing the clipboard.
- Color Picker keeps saved colors in range and calculates HSL saturation
  more accurately for colors close to white.
- Ruler skips redraws when the mouse tick stays hidden or outside the ruler.
- Less runs in the background: the menu panel graphs sample only for 5 minutes
  after you close the panel, Awake and RSync UI are not started for menu bar
  items you do not use, and saved transfers are not read while RSync UI is off.
- The open Home panel uses less CPU: its rolling numbers are drawn once, not
  again on every frame.
- Input Control keeps trying for the full 30 seconds after you allow
  Accessibility, and its "Trying again" message goes away once it works.
- When MacPowerToys cannot quit, for example because a save failed, every tool
  that is on keeps working. Before, some could stay off until the next start.
- Input Control: smooth scrolling also comes back when MacPowerToys cannot
  quit. Before, it stayed off until the next start.
- Text Extractor: copying an older text while a new one is read no longer
  lets a second capture start beside it. Turning Text Extractor off now stops
  all reading.
- Text Extractor reads popovers and other windows that close when you click
  elsewhere. It takes the picture of the screen before you drag the box. The
  crosshair is smaller, the box has a thinner line, and both also show when
  macOS keeps another app in front.
- Ruler: a space marked along the top or right edge of a display stays on
  that display and shows its number.
- The RSync UI menu bar icon plays its finish animation again after you moved
  the icon out of the menu bar and back.
- The list of menu bar places keeps the row that you chose with the arrow
  keys when the pointer leaves the list.
- With two displays, a menu bar panel stays open when you click its icon on
  the other display. Before, it opened and closed at once.
- A Marketplace source that cannot load no longer disappears from your other
  Macs, and a source URL with a token stays on the Mac where you added it.
- The Marketplace opens faster: it loads a source again only after 6 hours or
  an error. Each source shows its own icons, and new icons appear.
- Data that you deleted no longer comes back from the old PowerToys folder.
- RSync UI: Clean Up no longer selects folders for you, and it shows how many
  files each selected folder holds before it deletes anything.
- RSync UI: "Ignore this file" changes only that transfer, and pausing a
  transfer while it starts no longer runs it twice.
- RSync UI asks before continuous Sync or Move, which can remove files, and
  says so when it cannot open an encrypted rclone config.
- Dev Sync puts files back when a sync fails or is cancelled. If it cannot,
  you choose which version to keep.
- Dev Sync asks before it deletes many files at once, and it follows renamed
  folders, links and folders that become their own project.
- Dev Sync keeps replaced files for the number of days in its settings.
  Before, it used the number for deleted files.
- Text Extractor keeps accents and umlauts, such as é and ü, when no language
  is set. Accurate is now the default, and Fast is used only with a language
  that it can read, such as en-US.
- Turning Awake, Text Extractor, Color Picker or RSync UI off
  and on with its page open no longer leaves an old copy running. Awake could
  keep the Mac awake after it was turned off.
- Ruler comes back to the main screen when its display is unplugged, and its
  mouse ticks work as soon as it opens.
- Color Picker keeps very bright colors from wide color displays. Before,
  they could disappear at the next launch.
- The sleep timer tells you when it missed its time or macOS refused to sleep.
- Network totals no longer start again at 4 GB.
- In Apps by Sam, Get opens the download page of every app. For three apps
  it did nothing.

## [2.2.0] - 2026-11-27

### Added

- The Raycast Color Picker command starts picking a color right away, and
  the Text Extractor command starts a capture right away.
- When Text Extractor has no Screen Recording access, its notice says why
  in plain words, such as "never asked" or "turned off", and its Fix button
  picks the right step for you.

### Changed

- New look in Light mode: a gray window with flat controls and thin lines.
- Each tool page has a bigger header, as tall as its Open card.
- Sheets have the standard macOS look, with a red close button and the
  usual keys for their buttons.
- Warning notices use the macOS 15 notice look.
- Popups and popovers are fully solid, never see-through.
- Text Extractor copies text without a sound.

### Fixed

- Quitting MacPowerToys works while a sheet is open.
- Windows keep their place when you close and open them again.
- Raycast commands open only the tool you picked, never the main window.
- Text Extractor works again after an update that left an old Screen
  Recording approval behind. Fix resets it and reopens the app.

## [2.1.0] - 2026-11-25

### Added

- MacPowerToys checks for updates at launch and once a day.
- After a crash, the next launch shows the report with a Send button.
  Nothing is sent unless you press Send.
- Settings > General > Privacy has a "Share anonymous usage" switch. When
  on, the app sends one anonymous count a day. It is on by default; turn it
  off there.

### Changed

- New look for menus, from OnePlusUI 1.5.0.

## [2.0.0] - 2026-11-23

### Added

- Install with Homebrew: `brew install --cask samhqapp/tap/macpowertoys`.
- Releases are signed with Developer ID and notarized by Apple, so macOS
  opens them without a Gatekeeper warning.
- An attention bell in the panel bars and an Apps by Sam page.

### Changed

- New main window, menu panel, and tool panels built on OnePlusUI.
- Kwake is now Awake.
- Each tool asks for macOS access only at its first use.

### Removed

- Removed the Partition Manager, System Care, and NetToys tools: their
  windows, pages, menu bar content, routes, and Raycast commands. They continue
  as Sam's Partition Manager, Sam's System Care, and Sam's NetToys. An old
  link to one of them ends as an unknown tool route. The NetToys package
  dependency is removed.
- Removed the Task Manager tool: its window, pages, menu bar panel and metric
  items, Remote Stats, routes, and Raycast command. It continues as a separate
  app. The metric sampler stays for the main panel's Home page.

## [1.9.4] - 2026-10-02

### Fixed

- The first NetToys scan after launch no longer reports every port closed.
  It waits briefly while macOS finishes enabling Local Network access.
- NetToys can no longer hang while reading Tailscale status.

## [1.9.3] - 2026-10-02

### Fixed

- NetToys reads this Mac's own MAC address from the neighbor table instead
  of showing macOS's 02:00:00:00:00:00 privacy placeholder.

## [1.9.2] - 2026-10-02

### Fixed

- NetToys shows this Mac's own MAC address instead of "macOS restricted".
- NetToys labels randomized Wi-Fi MAC addresses as "Private address".

## [1.9.1] - 2026-10-02

### Fixed

- NetToys shows MAC addresses again. The neighbor helper kept running after
  app updates and its replies were rejected; it now exits when idle, and the
  app restarts an outdated helper once.
- NetToys lists devices that answer only ARP, such as phones with no open
  port, as alive with their MAC address and vendor.
- NetToys finds host names from the router when the system DNS (for example
  1.1.1.1) has none, then falls back to multicast DNS.
- The NetToys scan row no longer jumps when you pick a preset or edit the
  target. The "Results are from…" notice moved to the status bar.

## [1.9.0] - 2026-10-02

### Added

- Diskman: map disk usage as a treemap or rings, see the largest files, and
  manage removable drives and partitions with guarded operations.
- Switch: switch Codex CLI, Grok Build, and Claude Code accounts and review
  usage, using the shared Switch Core.
- A menu bar popup with tabs for Home, Cloud Sync, Input Devices, System Care,
  NetToys, and Switch, plus separate menu bar items for tools that support them.
- Task Manager remote hosts over SSH, process details, and System Report.
- An Appearance setting: Dark, Light, or Automatic.

### Changed

- Redesigned every window, page, and popup on the shared OnePlusUI package:
  fixed dark canvases, one accent color, and native controls.
- Renamed Live Graphs to Task Manager.
- NetToys and OnePlusUI now live in their own repositories and are used by
  exact version.
- New icons for several tools, and sidebar glyphs drawn from each tool's icon.
- Accent buttons use white text. Text contrast is measured with APCA.

### Removed

- The main window's Modified page. Tools that change system settings keep
  their own reset controls.

## [1.8.1] - 2026-09-21

### Changed

- Moved Dev Sync baselines from per-project JSON files into one native SQLite
  database, with automatic migration of existing baselines.

### Fixed

- Replaced the filled Dock and Raycast artwork with the padded outline arm used
  by the menu-bar identity, and prevented duplicate local Raycast registrations.
- Made Marketplace subprocess output asynchronous and cancellation prompt.
- Kept deep-verified Dev Sync drift visible when a delayed file-system event
  arrives.
- Removed the remaining Swift concurrency and unused-result warnings from the
  Release and test builds.

### Security

- Updated the Raycast lockfile to js-yaml 4.3.2 to resolve
  GHSA-2883-xcg3-v3hh.

## [1.8.0] - 2026-09-21

### Added

- Added Dev Sync to Cloud Sync: Dev One-Way and Dev Bidirectional pairs
  between an internal dev folder and an external drive, with Git-aware
  filtering, sensitive-file backup, managed links for drive-only projects,
  debounced batches, safety retention, and conflict resolution.
- Added Input Devices with separate mouse and trackpad profiles for direction,
  horizontal scrolling, speed, wheel smoothing, and available hardware details.
- Added System Care with storage drill-down, reviewed cleanup to Trash, app
  removal, history, and guided Mole installation and maintenance.
- Added Live Graphs with CPU, memory, GPU, disk, network, battery, thermal,
  and load data.
- Added independent Live Graphs menu items with saved order, icons, styles,
  update intervals, and metric formats.
- Added NetToys with IP Scanner, SSH Anchor, Network History, and Wi-Fi
  Priority.
- IP Scanner accepts hosts, ranges, CIDR blocks, lists, random targets,
  hostnames, and files. It saves, annotates, filters, and exports results.
- SSH Anchor monitors the selected port, tracks local identity, updates changing
  addresses, and can use a guarded Tailscale fallback.
- Network History records SSID uptime and outages. Wi-Fi Priority manages
  saved-network failover without storing passwords.
- Added None, Combined, and Separate menu-bar placement for Cloud Sync, Awake,
  Color Picker, Text Extractor, and Input Devices.
- Added Raycast launchers for Input Devices, System Care, Live Graphs, and
  NetToys.

### Changed

- Redesigned the combined menu-bar popover around compact tabs, focused quick
  actions, and on-demand tool pages instead of embedding full settings screens.
- Replaced the custom Ruler with the behavior and settings from pinned FreeRuler commit `d38ca4f673f16c51485940e63eeee68babfbfeed` under its MIT license.
- Made Ruler Settings and Defaults independent native windows. Added Border
  Opacity, set its default to 25%, and disabled new-ruler shadows.
- Expanded Text Extractor with recognition quality, language correction,
  preferred languages, barcode detection, and a configurable shortcut.
- Changed the default Text Extractor shortcut to Command-Shift-2 and the default
  Color Picker shortcut to Command-Shift-3.
- Renamed Claude History to AI History and separated app activity from recent
  macOS errors and faults in Logs.
- Changed Awake's inactive state to Off and replaced its quick modes with a
  compact segmented control.
- Moved Cloud Sync priority to queued files. Added supported provider folder
  links and menu-bar Pause and Resume controls.
- Standardized launcher and workspace layout, adaptive columns, quiet dividers,
  thin overlay scroll indicators, compact search, rounded tool icons, and clear
  hover and pressed feedback.
- Changed menu-bar left-click to open the popover immediately. Right-click now
  shows only Open MacPowerToys and Quit.

### Fixed

- Made NetToys request Location access only from its explicit permission
  action, and made switching between NetToys and Live Graphs responsive.
- Fixed Text Extractor region capture on multiple displays, blank selections,
  cancellation, permission recovery, clipboard content, and completion cues.
- Matched native titlebar chrome, traffic-light alignment, focus behavior, and
  compact body spacing across utility windows.
- Fixed window size, position, and display restoration. Added minimum sizes for
  the launcher and workspace windows.
- Changed Command-Q to close only the active sub-app. The launcher now requires
  a second Command-Q before it quits the process.
- Fixed Input Devices scroll control after macOS disables its event tap.
- Fixed NetToys result streaming, scan persistence, MAC address recovery,
  background approval recovery, and SSH host-key identity.
- Fixed SSH Anchor fallback so failed Tailscale probes cannot bypass the local
  recovery delay.
- Fixed Raycast cold launches that showed the main window first and kept local
  extension icons and commands in sync with the installed app.

### Performance

- Prewarmed Text Extractor recognition, reduced selection-overlay latency, and
  avoided screenshot data on the clipboard.
- Deferred and cancelled heavyweight NetToys and Live Graphs content when
  their windows are not active.
- Changed Live Graphs to one scheduler with safe update intervals for each
  metric. Detailed sampling runs only while its window is open.
- Stopped unused Cloud Sync daemons, polls, tasks, and volume observers when no
  active transfer, continuous job, launch setting, or window needs them.
- Avoided unchanged menu-item writes and redundant Ruler, Dock icon, and status
  updates.

### Security

- Limited System Care cleanup to approved roots, rejected symbolic links, and
  moved reviewed items to Trash.
- Made SSH Anchor update only the selected `HostName` token with atomic writes,
  private backups, concurrent-change checks, and post-write verification.
- Kept SSH enrollment passwords out of arguments, environment variables,
  configuration, and logs. Added key-only and host-key checks.
- Limited the NetToys MAC helper to trusted MacPowerToys processes and returned
  only requested addresses on the active interface.
- Updated vulnerable Raycast dependencies.

## [1.7.1] - 2026-07-15

### Changed

- Made compact applet titlebars borderless and consistently aligned, with one padded row, compact rounded controls, outline-free initial focus, and app names reclaiming the hidden zoom-button space.
- Reduced the Raycast extension to MacPowerToys and built-in app launchers; separate tool-action commands are no longer exposed.
- Embedded the source commit in local builds and made installation refuse stale DerivedData products.
- Finalized the Text Extractor identity with the Cobalt 051 scanning-text icon.
- Reworked the product README around native transparent window screenshots and a direct macOS download path.

## [1.7.0] - 2026-07-14

### Added

- Marketplace for installing independently signed, notarized companion tools from user-added catalog sources, with a public catalog schema (`marketplace.schema.json`), checksum and Developer ID/notarization verification, atomic install with rollback, and two-tier source removal.
- Tabbed App Settings sheet with General, Marketplace, and About tabs.
- Optional iCloud settings sync for an explicit allowlist of preferences, marketplace source URLs, and opt-in host-managed tool settings, with a first-enable conflict prompt.
- MacPowerToys product identity with copy-only migration from PowerToys data.
- Cloud Sync provider discovery for the connector catalog exposed by rclone.
- Authenticated loopback rclone control API with per-launch random credentials.
- Persistent transfer-row expansion.
- Uploaded and not-uploaded split view with persistent ignore visibility controls.
- A latest-100 local change audit for every Cloud Sync transfer, with added, edited, moved, and removed file events.
- Optional continuous Cloud Sync runs that rescan after a configurable quiet interval.
- An explicit rclone dry-run Recalculate action for checking new remaining work without replacing completed progress.
- Paired horizontal and vertical rulers with sharp corners and right-click group or ungroup controls.
- Public contribution, security, privacy, CI, and release documentation.

### Changed

- Renamed the RSync utility to Cloud Sync.
- Preserved both `macpowertoys://` and legacy `powertoys://` deep links.
- Made pause and recovery progress exclude uncommitted bytes from an active file.
- Prevented the new app identity from migrating or resuming work while legacy PowerToys is still running.
- Matched Cloud Sync byte labels to macOS decimal storage units and kept recalculated plans monotonic: totals only grow when rclone finds new work.
- Removed the misleading transfer-level priority control because rclone does not expose safe reprioritization for an active file, and compacted transfer progress, ETA, direction, and comparison status.
- Unified utility-window insets, translucent titlebar/body material, compact sizing, card hover treatment, and thin overlay scroll indicators.
- Enforced one running MacPowerToys process and one window per utility while still allowing multiple ruler overlays.
- Moved Color Picker settings into a focused view and added a confirmed clear-all action that preserves projects.
- Moved Text Extractor recognition settings to an unobtrusive floating control while keeping extraction as the primary titlebar action.
- Credited rclone in Cloud Sync About and documentation.

### Fixed

- Prevented destination-folder contents and resumed bytes from inflating a transfer plan beyond the source data.
- Restored the Cloud Sync transfer Changes tab and aligned its tab strip with the detail content.
- Removed excess top spacing from Logs and clipped top content from compact utility windows.
- Aligned the launcher card grid with the sidebar search field.

### Security

- Removed unauthenticated access to the local rclone remote-control server.
- Preserved existing rclone credentials when reconnect setup is cancelled or the app closes.
