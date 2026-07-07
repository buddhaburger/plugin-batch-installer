# Changelog

All notable changes to Plugin Batch Installer.

## [1.1.5] — 2026-07-08

Third external code review (both findings implemented).

### Fixed
- The `-allowUntrusted` retry for expired-certificate packages now applies to
  directly dropped (loose) `.pkg`/`.mpkg` files, not only packages found
  inside archives and DMGs. All package installs now go through a single
  `install_pkg` code path.
- The certificate-trust detection is anchored to macOS installer's actual
  error wording (case-insensitive) instead of matching any output containing
  "not trusted", so vendor scripts printing those words can never trigger
  the retry.

## [1.1.4] — 2026-07-08

### Changed
- The final summary dialog now pops to the front automatically after the
  Terminal window closes (previously it could appear behind other apps).
- Terminal now quits entirely after the run if no other Terminal windows
  remain; if the user had their own windows open, only the installer's
  window is closed.

## [1.1.3] — 2026-07-08

### Fixed
- Archives named like `X.pkg.zip` failed to install: the extraction folder
  inherited the `.pkg` name and was mistaken for a bundle package. Extraction
  folders now use neutral names, and no scan can match its own root
  (`-mindepth 1`), which also prevents the mirror-image `X.app.zip` case.
- Archives whose installer was found but failed were confusingly moved to
  "Manual Install" in addition to being counted as failures. They now stay
  in place and appear only under Failures.

### Added
- Automatic `-allowUntrusted` retry when a package fails specifically with a
  certificate-trust error (common with legacy installers whose signing
  certificates have expired). Retries are logged explicitly and reported in
  a dedicated "Installed with untrusted signature (legacy certs)" summary
  section. No other failure type triggers the retry.

## [1.1.2] — 2026-07-08

Second external code review (all findings implemented).

### Fixed
- Directory-style bundle packages (older `.pkg` and `.mpkg` installers,
  which are folders rather than flat files) are now discovered and
  installed — recursively, inside archives and DMGs, and when dropped
  directly onto the app. Bundle packages are installed as whole units;
  their internal component packages are never harvested individually.
- Installer `.app` bundles copied to "Manual Install" now get
  collision-safe names, so two vendors both shipping `Install.app` can no
  longer merge or overwrite each other.
- Corrupted nested zips are now counted under "Corrupted archives" (with an
  `Outer.zip / Inner.zip` label) instead of generic failures.

### Changed
- Replaced the Unicode `≥` operator in the AppleScript with
  `is greater than or equal to` for maximum compatibility with older
  Script Editor encodings.

## [1.1.1] — 2026-07-07

### Fixed
- License-agreement DMGs (click-through EULAs) failed to process and could
  leave the disk image stuck attached ("resource busy"): the EULA text
  printed before hdiutil's plist output corrupted parsing. The plist is now
  extracted from the `<?xml` marker onward, and if a mount point still
  cannot be determined after a successful attach, the image is detached by
  its device entry rather than leaked.

## [1.1.0] — 2026-07-07

First external code review (all findings implemented).

### Added
- Recursive folder discovery: vendor-organized subfolders are scanned.
  "Manual Install" folders and `.app` bundles are excluded from discovery,
  so re-runs never reprocess the quarantine folder.
- Nested-zip queue: zips inside zips are integrity-checked and extracted
  iteratively (depth-capped) until none remain.
- Cleanup trap: mounted DMGs are tracked and detached, and temp files
  removed, on any exit — including cancellation or a closed Terminal window.
- Early exits (nothing found, folder blocked by macOS privacy protection)
  now report a clear explanation in the summary dialog instead of a generic
  incomplete-run message.

### Fixed
- Moves into "Manual Install" are verified and collision-safe; failed moves
  are reported as failures instead of silently claimed as successes.
- DMG mount points are parsed from `hdiutil attach -plist` output instead of
  scraping human-readable text.

## [1.0.0] — 2026-07-07

Initial release.

- Drag-and-drop droplet (or double-click to choose a folder) for
  batch-installing `.zip` / `.pkg` / `.mpkg` / `.dmg` plugin installers.
- Silent package installation with default settings via macOS `installer`.
- Zip integrity checking with corrupted-download reporting.
- DMGs mounted, scanned, installed from, and unmounted automatically.
- Installer-type `.app` bundles collected into a "Manual Install" folder;
  whitelisted standalone apps copied to /Applications.
- Live progress in a real Terminal window (which also grants the run
  Terminal's disk permissions — the fix for TCC-protected folders like
  Downloads); the window closes itself when done.
- Summary dialog with installed / manual / corrupted / failed counts and
  an Open Log button; full log at `~/Library/Logs/plugin_install_log.txt`.
- One-command build (`./build_app.sh`) that compiles the applet, sets a
  stable bundle identifier and the Apple-events usage description, and
  ad-hoc code signs the app — no Xcode or developer account required.
