// The row "Performance oriented": [state, short words, the reason, link, name of the link]. Checked on 27 December 2026.
// Our own numbers: `footprint` on an Apple silicon Mac.
const GH = 'https://github.com/';
export const PERF = {
  us: ['yes', 'Yes, high performance and lag free', 'Version 2.2.0 used 108 MB of memory on our own Mac after 7 hours. A tool that is turned off is not loaded.'],
  raycast: ['part', 'Fast, but uses more memory', 'Its maker measured 350 to 450 MB of memory for the version 2 beta in May 2026, and 200 to 300 MB for version 1. Later updates use less. On our own Mac, version 2.18.1 used about 230 MB.', 'https://www.raycast.com/blog/a-technical-deep-dive-into-the-new-raycast', 'Raycast blog'],
  vorssaint: ['part', 'Light, but some freezes', 'A reviewer measured 122 MB of memory in November 2026. Users have reported freezes and slowdowns in several 2026 versions. Many of them are fixed, some reports are still open.', GH + 'vorssaint/vorssaint-utils/issues', 'Vorssaint reports'],
  bettertouchtool: ['part', 'Mostly smooth, some spikes', 'One user saw it grow to 2.4 GB of memory over two to three days in May 2026. The maker says that newer versions use less.', 'https://community.folivora.ai/t/47050', 'BetterTouchTool forum'],
  protoys: ['unlisted', 'Too few reports', 'We found no user reports and no measurements.'],
  cleanshot: ['part', 'Fast, with a recent freeze', 'One user called it the fastest screenshot app they had used in December 2026. Another user\'s app froze that month, and they had to restart the Mac.', 'https://setapp.com/apps/cleanshot/customer-reviews', 'Setapp reviews'],
  shottr: ['yes', 'Fast and light', 'Its maker says that a screenshot takes 17 milliseconds. One user measured 58 MB of memory in 2024.', 'https://shottr.cc/', 'Shottr website'],
  pixelsnap: ['part', 'Light, but recent freezes', 'In October and November 2026, three users reported that version 2.6.4 locked up or crashed the whole Mac. Version 2.6.5 came out in December, and we found no reports about it.', 'https://setapp.com/apps/pixelsnap/customer-reviews', 'Setapp reviews'],
  xscope: ['unlisted', 'Too few reports', 'We found no user reports about speed or crashes from the last two years.'],
  sip: ['unlisted', 'Too few reports', 'We found no user reports about speed, memory or crashes.'],
  pika: ['yes', 'Light', 'Its maker measured 22 MB of memory in 2024. One user saw 480 MB at that time, and the maker could not repeat it.', GH + 'superhighfives/pika/issues/115', 'Pika report'],
  textsniper: ['part', 'Light, but slow on macOS 27', 'Users wait about a minute for the text on macOS 27. The maker calls it a bug in macOS. An update fixed it for some users.', 'https://setapp.com/apps/textsniper/customer-reviews', 'Setapp reviews'],
  rectangle: ['yes', 'Light, few problems', 'We found 27 reports about crashes, freezes or slowness among 778. None of them is open.', GH + 'rxhanson/Rectangle/issues', 'Rectangle reports'],
  magnet: ['part', 'Small, some typing lag', 'The download is 3.2 MB. In December 2025, one user reported up to 2 seconds of typing lag in some apps. There has been no update since April 2025.', 'https://apps.apple.com/us/app/magnet/id441258766', 'App Store'],
  linearmouse: ['part', 'Light, had memory leaks', 'It usually needs little memory: one user saw 19 MB. Two bugs in 2026 pushed it to 400 MB and to about 1 GB. Both are fixed.', GH + 'linearmouse/linearmouse/issues/1504', 'LinearMouse report'],
  macmousefix: ['part', 'Light, crashes on macOS 27.3', 'Since November 2026, users report that version 3.1.0 keeps crashing on macOS 27.3. There is no update yet.', GH + 'noah-nuebling/mac-mouse-fix/issues/2122', 'Mac Mouse Fix report'],
  amphetamine: ['part', 'Light, some menu problems', 'Users call it light. At least 14 of 396 reviews since January 2025 say that the app or its menu no longer opens correctly. The last update is from 2023.', 'https://apps.apple.com/us/app/amphetamine/id937984704', 'App Store'],
  keepingyouawake: ['yes', 'Light and stable', 'We found 3 reports about crashes or hangs among 163. All are from 2014 and 2015, and all are closed.', GH + 'newmarcel/KeepingYouAwake/issues', 'KeepingYouAwake reports'],
  lungo: ['yes', 'Small, no complaints found', 'The app is 6 MB. None of the 23 reviews we read reports a crash or high memory use.', 'https://apps.apple.com/us/app/lungo/id1263070803', 'App Store'],
  sidenotes: ['part', 'Small bugs, now fixed', 'Updates in 2025 and 2026 fixed a crash and a slowdown. We found no memory measurements.', 'https://www.apptorium.com/sidenotes/release-notes/1.5.4', 'SideNotes release notes'],
  googledrive: ['part', 'Heavy at times', 'In November 2024, Google fixed high processor use on Macs with several displays. One user reported very high memory use in March 2026.', 'https://support.google.com/a/answer/7577057', 'Google release notes'],
  rcloneui: ['part', 'Mostly smooth, some freezes', 'We found 11 reports about crashes or freezes among 248. All of them are closed. Some are about Linux and Windows.', GH + 'rclone/rclone-ui/issues', 'Rclone UI reports'],
};
