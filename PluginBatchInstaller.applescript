-- Plugin Batch Installer
-- A drag-and-drop GUI for batch-installing audio plugin archives.
--
-- Double-click:  choose a folder of installers via a dialog.
-- Drag & drop:   drop .zip / .pkg / .dmg files (or a whole folder)
--                onto the app icon.
--
-- The install runs in a live Terminal window so you can watch progress.
-- Running inside Terminal also means the script inherits Terminal's disk
-- permissions, which is what allows installing straight from protected
-- folders like Downloads. The window closes automatically when done.

on run
	set targetFolder to choose folder with prompt "Choose the folder containing your plugin installers (.zip / .pkg / .dmg):"
	processItems({targetFolder})
end run

on open droppedItems
	processItems(droppedItems)
end open

on processItems(theItems)
	-- Build a shell-safe list of POSIX paths
	set posixArgs to ""
	set itemCount to 0
	repeat with anItem in theItems
		set posixArgs to posixArgs & " " & quoted form of POSIX path of anItem
		set itemCount to itemCount + 1
	end repeat

	set corePath to POSIX path of (path to resource "installer_core.sh")
	-- Log lives in ~/Library/Logs: the standard location, and unlike
	-- Desktop/Downloads it is not TCC-protected, so the applet can
	-- clear/read/open it without any permission grants.
	set logPath to POSIX path of (path to library folder from user domain) & "Logs/plugin_install_log.txt"

	-- Confirm before touching anything
	set confirmMsg to "Ready to batch-install from " & itemCount & " item(s)." & return & return & ¬
		"• Packages install silently with default settings (all plugin formats)." & return & ¬
		"• Running installers means you accept their license agreements." & return & ¬
		"• Installer apps and unrecognized archives are collected in a \"Manual Install\" folder." & return & return & ¬
		"A Terminal window will open showing live progress — enter your password there when asked. It closes itself when finished."
	display dialog confirmMsg with title "Plugin Batch Installer" buttons {"Cancel", "Install"} default button "Install" with icon note

	-- Start from a clean log so we never read a stale RESULT line
	do shell script "mkdir -p " & quoted form of (POSIX path of (path to library folder from user domain) & "Logs") & " && rm -f " & quoted form of logPath

	-- Run the core in a visible Terminal window (sudo prompts in-window).
	set shellCmd to "clear; echo 'Plugin Batch Installer — enter your password to begin:'; sudo /bin/bash " & quoted form of corePath & " " & quoted form of logPath & posixArgs & "; echo; echo 'Finished. This window will close itself.'; sleep 2"

	-- If Terminal is not already running, launching it opens a default
	-- window; run our command in that one instead of spawning a second.
	set terminalWasRunning to (application "Terminal" is running)

	with timeout of 86400 seconds
		tell application "Terminal"
			activate
			if terminalWasRunning then
				set theTab to do script shellCmd
			else
				try
					set theTab to do script shellCmd in window 1
				on error
					set theTab to do script shellCmd
				end try
			end if
			set theWindow to front window
			-- Wait for the job to finish
			repeat
				delay 1
				try
					if busy of theTab is false then exit repeat
				on error
					exit repeat -- window/tab already gone
				end try
			end repeat
			-- Close our window before showing the summary
			try
				close theWindow
			end try
			-- Tidy up: if no other Terminal windows remain, quit Terminal
			-- entirely; if the user had their own windows open, leave them.
			delay 1
			try
				if (count of windows) is 0 then quit
			end try
		end tell
	end timeout

	-- Read the summary from the log's RESULT line
	set doneMsg to "Batch install finished!"
	set gotResult to false
	try
		set resultLine to do shell script "tail -1 " & quoted form of logPath
		if resultLine starts with "RESULT|" then
			set AppleScript's text item delimiters to "|"
			set resultParts to text items of resultLine
			set AppleScript's text item delimiters to ""
			set doneMsg to "Batch install finished!" & return & return & ¬
				"✓ Installed: " & item 2 of resultParts & return & ¬
				"⏳ In Manual Install folder: " & item 3 of resultParts & return & ¬
				"✗ Corrupted (re-download): " & item 4 of resultParts & return & ¬
				"⚠ Failures: " & item 5 of resultParts
			if (count of resultParts) is greater than or equal to 6 then
				if item 6 of resultParts is not "" then
					set doneMsg to item 6 of resultParts
				end if
			end if
			set gotResult to true
		end if
	end try
	if gotResult is false then
		set doneMsg to "The run ended without completing — it may have been cancelled at the password prompt, or hit an early error." & return & return & "Click Open Log for details."
	end if

	-- Bring ourselves to the front so the summary pops on top
	-- (Terminal had focus during the run).
	tell me to activate
	display dialog doneMsg with title "Plugin Batch Installer" buttons {"Open Log", "Close"} default button "Open Log" with icon note
	if button returned of result is "Open Log" then
		do shell script "open " & quoted form of logPath
	end if
end processItems
