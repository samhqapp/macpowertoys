<p align="center">
  <img src="docs/readme/icon.png" alt="MacPowerToys app icon" width="112" height="112">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/wordmark-dark.png">
    <img src="docs/readme/wordmark-light.png" alt="MacPowerToys" height="44">
  </picture>
</p>

<p align="center">
  <b>Handy Mac tools in one menu bar app.</b><br>
  Free and open source.
</p>

<p align="center">
  <a href="https://github.com/samhqapp/macpowertoys/releases/latest"><b>Download for Mac</b></a> &nbsp;·&nbsp;
  <a href="https://macpowertoys.samhq.app/">Website</a> &nbsp;·&nbsp;
  <a href="#installation">Installation</a> &nbsp;·&nbsp;
  <a href="https://forum.samhq.app/">Report a problem</a> ·
  <a href="mailto:support@samhq.app">Email support</a>
</p>

<p align="center">
  <picture>
    <source type="image/avif" media="(prefers-color-scheme: dark)" srcset="docs/readme/cover-dark.avif">
    <source type="image/avif" media="(prefers-color-scheme: light)" srcset="docs/readme/cover-light.avif">
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/cover-dark.webp">
    <img src="docs/readme/cover-light.webp" alt="Six tools, each in its own window with a caption: RSync UI, Color Picker, Text Extractor, Awake, Input Control and Ruler" width="880">
  </picture>
</p>

<!-- Intro film: replace this line with the film's github.com/user-attachments link, alone on its line. -->

## Why MacPowerToys

MacPowerToys gives you small tools that macOS does not have, all in one menu bar app.

- **One place.** Open every tool from one menu bar panel.
- **Light.** A tool loads only when you use it.
- **Your choice.** Turn each tool on or off. Show it in the main panel, as its own menu bar icon, or hide it.
- **Private.** No ads and no tracking. Reading text from the screen happens on your Mac.
- **Made for Mac.** A small native app, signed and checked by Apple.

## Tools

| | Tool | What it does |
|:--:|---|---|
| <img src="site/public/assets/tools/ruler.webp" width="28" alt=""> | **Ruler** | Measure anything on screen in pixels, millimeters, or inches, and mark the space between two edges. |
| <img src="site/public/assets/tools/awake.webp" width="28" alt=""> | **Awake** | Keep the Mac awake for a time, until a time, or while an app runs. |
| <img src="site/public/assets/tools/color-picker.webp" width="28" alt=""> | **Color Picker** | Pick any pixel, copy it in nine formats, and keep colors in projects. |
| <img src="site/public/assets/tools/text-extractor.webp" width="28" alt=""> | **Text Extractor** | Select part of the screen and copy its text, with its lines or table columns kept. Drop in images and PDF files, and search what you copied before. |
| <img src="site/public/assets/tools/rsync.webp" width="28" alt=""> | **RSync UI** | Copy files to Google Drive, S3 and other clouds with rclone. Big copies can pause and continue later. |
| <img src="site/public/assets/tools/input-devices.webp" width="28" alt=""> | **Input Control** | Set scrolling for mouse and trackpad, and every extra button and wheel tilt for all mice or each one. Middle click on the trackpad, and lock the keyboard to clean it. |

## Installation

<details open>
<summary><b>Mac</b> (macOS 26.2 or later)</summary>

<br>

Run this in Terminal:

```sh
brew install --cask samhqapp/tap/macpowertoys
```

Or [download the `.dmg`](https://github.com/samhqapp/macpowertoys/releases/latest), open it, and drag **MacPowerToys** to **Applications**.

Then:

1. Open MacPowerToys. Its icon shows in the menu bar.
2. Turn on the tools you want.
3. Allow access only when a tool asks. Each tool shows a button that opens the right privacy pane.

</details>

<details>
<summary>Permissions and extra parts</summary>

<br>

| Tool | What it needs |
| --- | --- |
| Text Extractor | Screen Recording |
| Input Control, the Pick Color shortcut | Accessibility |
| RSync UI | [rclone](https://rclone.org/install/): `brew install rclone` |

</details>

## Screenshots

RSync UI, Color Picker, Text Extractor, Input Control, and Ruler. Click one to see it full size.

<sub>Every shot uses made-up sample data.</sub>

<p>
<a href="docs/readme/shots/rsync.webp"><img src="docs/readme/shots/rsync.webp" alt="RSync UI" width="120"></a>
<a href="docs/readme/shots/color-picker.webp"><img src="docs/readme/shots/color-picker.webp" alt="Color Picker" width="120"></a>
<a href="docs/readme/shots/text-extractor.webp"><img src="docs/readme/shots/text-extractor.webp" alt="Text Extractor" width="120"></a>
<a href="docs/readme/shots/input-devices.webp"><img src="docs/readme/shots/input-devices.webp" alt="Input Control" width="120"></a>
<a href="docs/readme/shots/ruler.webp"><img src="docs/readme/shots/ruler.webp" alt="Ruler" width="120"></a>
</p>

## Learn more

<details>
<summary><b>Keyboard shortcuts</b></summary>

<br>

| Shortcut | Action |
| --- | --- |
| Command-Shift-3 | Pick a color, in any app |
| Command-Shift-2 | Copy text from part of the screen, in any app |
| Shift-drag | Ruler: mark and measure the space between two edges, anywhere on screen. Click a ruler first. |
| Delete | Ruler: remove the selected mark |
| Command-1 to Command-9 | Open launcher pages: All tools, then the first eight tools |
| Command-O | Open the selected tool |
| Command-F | Search in the current window |
| Command-comma | Open settings for the current window |
| Command-W | Close the window. The app keeps running in the menu bar. |
| Option-Command-Q | Quit MacPowerToys |

Change or turn off the global shortcuts in each tool's settings.

</details>

<details>
<summary><b>Privacy</b></summary>

<br>

MacPowerToys has no accounts, no ads, and no tracking. Text recognition runs on your Mac. Anonymous daily counts (app version, macOS version, chip type, and a random ID that changes every 90 days) are sent once a day. They are on by default, also in a build from source; turn off "Share anonymous usage" in Settings > General to stop them. Crash reports are sent only when you click Send. [PRIVACY.md](PRIVACY.md) lists what is sent. rclone keeps your cloud logins in its own settings file. Text Extractor saves its texts on your Mac for 30 days, and under 100 MB in total. Pinned texts stay longer. Turn off History on its page to stop that.

[Privacy Policy](https://macpowertoys.samhq.app/privacy) · [Terms and license](https://macpowertoys.samhq.app/terms) · [Security Policy](SECURITY.md)

</details>

<details>
<summary><b>Limits</b></summary>

<br>

- RSync UI cannot reorder files inside a running folder transfer. A paused file can restart; finished files stay complete.
- Google Drive setup needs your own OAuth client ID.
- Input Control tells mouse and trackpad apart by the kind of scroll, so a Magic Mouse can count as a trackpad.
- A wireless receiver does not say which extra buttons its mouse has. Press a button under More options to add it.
- macOS restores a window's position and display, but not its Space.

</details>

<details>
<summary><b>Build it yourself</b></summary>

<br>

```sh
brew install rclone
git clone https://github.com/samhqapp/macpowertoys.git
cd macpowertoys
make build ADHOC=1
```

[Development guide](docs/DEVELOPMENT.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [Build your own tool](docs/MARKETPLACE_TOOLS.md)
The build needs two private packages, so a public clone cannot build the app. The [development guide](docs/DEVELOPMENT.md#packages) lists what works without them.

</details>

<details id="credits">
<summary><b>Credits</b></summary>

<br>

Ruler includes [Free Ruler](https://github.com/pascalpp/FreeRuler) by Pascal Balthrop (MIT, [license](powertoys/FreeRuler/FreeRuler-LICENSE.txt)). RSync UI is a native app for [rclone](https://rclone.org/). The menu bar glyph is adapted from [Lucide](https://lucide.dev) (ISC).

</details>

<br>

<p align="center">
  If you like MacPowerToys, please give it a star on GitHub. It helps more people find it.<br>
  <a href="https://github.com/samhqapp/macpowertoys"><b>⭐ Star MacPowerToys on GitHub</b></a>
</p>

## License

MacPowerToys is released under the [MIT license](LICENSE).
