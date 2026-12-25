# Privacy

MacPowerToys has no accounts, no ads, and no tracking. The full policy lives at
https://macpowertoys.samhq.app/privacy. Its source is
[site/public/privacy.html](site/public/privacy.html).

## Anonymous daily counts

Sent automatically once a day to `crumb.samhq.app` while **Share anonymous
usage** is on in Settings > General. They tell us how many Macs use each version
per day and month. If the app updates later the same day, it sends one more.

- App version and build number, and the earlier version after a same-day update
- macOS version (the major number, such as 26)
- Chip type: Apple silicon or Intel
- Release channel, such as production or beta
- A random ID made on your Mac, not taken from your hardware or account. It
  changes every 90 days. The server uses it to limit repeated requests and does
  not store it.

The counts are on by default in every release build, including one you build from
source. Debug builds do not send them. Turn the switch off to stop them.

They hold no name, email, file, file name, or list of the tools you use. The
server sees your IP address, as with any web request, but does not store it.

## Crash reports

Sent only when you click Send. After a crash, the next launch asks you and shows
the exact text first. If you do not send it, the report is deleted. The switch
above does not send or stop these reports. A report holds:

- App version, build, and source commit
- macOS version, chip type, and Mac model
- When it crashed, the error, and the place in the app's code. Your home folder
  is replaced with `~`.
- The app window in front, time since launch, memory use, and the last 30 window
  events, by internal name
- Your comment, if you write one

A permission problem report is also sent only when you click its Send button. It
holds the permission, what failed, the app version and build, the macOS version,
and the Mac model. While the switch above is on, it also carries the random ID.

## Services the app contacts for you

The update check, the Marketplace, and the storage you add in RSync UI connect
to other services. The [full policy](https://macpowertoys.samhq.app/privacy)
lists them.
