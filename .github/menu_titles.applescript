-- Lists the app's menus and their items, which the only scene before macOS 15 has to carry.
set text item delimiters to " | "
tell application "System Events" to tell process "MacPowerToys"
	set report to ""
	repeat with barItem in menu bar items of menu bar 1
		set report to report & (name of barItem) & ": "
		try
			set report to report & (name of menu items of menu 1 of barItem as string)
		end try
		set report to report & linefeed
	end repeat
	return report
end tell
