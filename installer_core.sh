#!/bin/bash
#
# installer_core.sh
# Core engine for Plugin Batch Installer.app — runs with root privileges
# via the applet's native authorization dialog (do NOT run with sudo yourself;
# the app handles elevation).
#
# Usage (called by the applet):
#   installer_core.sh <log_path> <target> [<target> ...]
#
# Each <target> may be a folder (scanned for zip/pkg/mpkg/dmg) or an
# individual .zip / .pkg / .mpkg / .dmg file.
#

LOG="$1"
shift

if [ $# -eq 0 ]; then
    echo "No targets given." >&2
    exit 1
fi

WORKDIR="$(mktemp -d /tmp/plugin_install.XXXXXX)"

# Standalone apps that go to /Applications instead of Manual Install.
# Lowercase substring match on the .app name.
STANDALONE_APPS=("drumatom")

CORRUPTED=()
UNTRUSTED_OK=()
MANUAL_ITEMS=()
FAILED_PKGS=()
COPIED_APPS=()
INSTALLED_COUNT=0

# ---------------------------------------------------------------
# Build work lists from the targets
# ---------------------------------------------------------------
shopt -s nullglob
ZIPS=()
PKGS=()
DMGS=()
FIRST_DIR=""

for TARGET in "$@"; do
    # Bundle-style packages (older .pkg / .mpkg installers) are DIRECTORIES.
    # Classify by name first so they're installed, not scanned as folders.
    case "$(basename "$TARGET" | tr '[:upper:]' '[:lower:]')" in
        *.pkg|*.mpkg)
            if [ -e "$TARGET" ]; then
                [ -z "$FIRST_DIR" ] && FIRST_DIR="$(dirname "$TARGET")"
                PKGS+=("$TARGET")
            fi
            continue
            ;;
    esac
    if [ -d "$TARGET" ]; then
        [ -z "$FIRST_DIR" ] && FIRST_DIR="$TARGET"
        # Recursive discovery so vendor-organized subfolders work.
        # Prune without printing: "Manual Install" (would reprocess our own
        # quarantine on re-runs) and .app bundles (never harvest packages
        # embedded in apps). Prune WITH printing: .pkg/.mpkg — matches both
        # flat files and bundle directories, without descending inside them.
        while IFS= read -r -d '' f; do
            case "$(basename "$f" | tr '[:upper:]' '[:lower:]')" in
                *.zip)        ZIPS+=("$f") ;;
                *.pkg|*.mpkg) PKGS+=("$f") ;;
                *.dmg)        DMGS+=("$f") ;;
            esac
        done < <(find "$TARGET" \( -name "Manual Install" -o -iname "*.app" \) -prune -o \
                 \( -iname "*.pkg" -o -iname "*.mpkg" \) -prune -print0 -o \
                 -type f \( -iname "*.zip" -o -iname "*.dmg" \) -print0)
    elif [ -f "$TARGET" ]; then
        [ -z "$FIRST_DIR" ] && FIRST_DIR="$(dirname "$TARGET")"
        case "$(echo "$TARGET" | tr '[:upper:]' '[:lower:]')" in
            *.zip)          ZIPS+=("$TARGET") ;;
            *.dmg)          DMGS+=("$TARGET") ;;
        esac
    fi
done

MANUAL_DIR="${FIRST_DIR%/}/Manual Install"
mkdir -p "$MANUAL_DIR"

# Figure out who to hand file ownership back to (we're running as root)
CONSOLE_USER="$(stat -f %Su "$FIRST_DIR" 2>/dev/null)"
[ -z "$CONSOLE_USER" ] || [ "$CONSOLE_USER" = "root" ] && CONSOLE_USER="$(stat -f %Su /dev/console)"

echo "Plugin batch install (GUI core) started $(date)" | tee "$LOG"
echo "Targets: $*" | tee -a "$LOG"
echo "Manual Install folder: $MANUAL_DIR" | tee -a "$LOG"

# ---------------------------------------------------------------
# Safety: always clean up temp files and detach any DMGs we mounted,
# even if the run is cancelled or the Terminal window is closed.
# ---------------------------------------------------------------
MOUNTED_POINTS=()
cleanup () {
    local mp
    for mp in "${MOUNTED_POINTS[@]}"; do
        hdiutil detach "$mp" -quiet 2>/dev/null || hdiutil detach "$mp" -force -quiet 2>/dev/null
    done
    rm -rf "$WORKDIR"
}
trap cleanup EXIT INT TERM

move_to_manual () {
    # Checked, collision-safe move into the Manual Install folder.
    # Returns 0 on success (and records the item), 1 on failure.
    local src="$1"
    local name="$(basename "$src")"
    local dest="$MANUAL_DIR/$name"
    local stem="${name%.*}" ext="${name##*.}" n=1
    while [ -e "$dest" ]; do
        dest="$MANUAL_DIR/${stem}_$n.$ext"
        n=$((n + 1))
    done
    if mv "$src" "$dest" 2>>"$LOG"; then
        MANUAL_ITEMS+=("$(basename "$dest")")
        return 0
    else
        echo "     FAILED to move to Manual Install (see log): $name" | tee -a "$LOG"
        FAILED_PKGS+=("$name (move to Manual Install)")
        return 1
    fi
}

is_standalone_app () {
    local base="$(basename "$1" | tr '[:upper:]' '[:lower:]')"
    local w
    for w in "${STANDALONE_APPS[@]}"; do
        case "$base" in *"$w"*) return 0 ;; esac
    done
    return 1
}

handle_apps_in_dir () {
    local dir="$1"
    local label="$2"
    local did=1
    while IFS= read -r -d '' app; do
        local appname="$(basename "$app")"
        if is_standalone_app "$app"; then
            echo "  -> Standalone app, copying to /Applications: $appname" | tee -a "$LOG"
            if ditto "$app" "/Applications/$appname" >>"$LOG" 2>&1; then
                xattr -dr com.apple.quarantine "/Applications/$appname" 2>/dev/null
                echo "     OK" | tee -a "$LOG"
                COPIED_APPS+=("$appname")
                INSTALLED_COUNT=$((INSTALLED_COUNT + 1))
                did=0
            else
                echo "     FAILED to copy (see log): $label / $appname" | tee -a "$LOG"
                FAILED_PKGS+=("$label / $appname (app copy)")
            fi
        else
            echo "  -> Installer app, moving to Manual Install: $appname" | tee -a "$LOG"
            # Collision-safe destination: two vendors both shipping
            # "Install.app" must never merge or overwrite each other.
            local dest="$MANUAL_DIR/$appname" n=1
            while [ -e "$dest" ]; do
                dest="$MANUAL_DIR/${appname%.app}_$n.app"
                n=$((n + 1))
            done
            if ditto "$app" "$dest" >>"$LOG" 2>&1; then
                xattr -dr com.apple.quarantine "$dest" 2>/dev/null
                echo "     OK" | tee -a "$LOG"
                MANUAL_ITEMS+=("$(basename "$dest")")
                did=0
            else
                rm -rf "$dest" 2>/dev/null
                echo "     FAILED to move (see log): $label / $appname" | tee -a "$LOG"
                FAILED_PKGS+=("$label / $appname (move to manual)")
            fi
        fi
    done < <(find "$dir" -mindepth 1 -maxdepth 3 -iname "*.app" -prune -print0)
    return $did
}

install_pkgs_in_dir () {
    local dir="$1"
    local label="$2"
    local any=1
    while IFS= read -r -d '' pkg; do
        install_pkg "$pkg" "$label" && any=0
    done < <(find "$dir" -mindepth 1 -iname "*.app" -prune -o \( -iname "*.pkg" -o -iname "*.mpkg" \) -prune -print0)
    return $any
}

is_trust_error () {
    # Match only macOS installer's certificate-trust failure wording, so a
    # vendor script that happens to print "not trusted" can never trigger
    # the -allowUntrusted retry.
    echo "$1" | grep -qiE "certificate[^\n]*not trusted|use -allowUntrusted to override"
}

install_pkg () {
    # Single install path for every package (loose, zipped, or in a DMG).
    # Returns 0 if the package installed.
    local pkg="$1"
    local label="$2"
    PKG_SEEN=1
    echo "  -> Installing: $(basename "$pkg")" | tee -a "$LOG"
    local inst_out
    if inst_out="$(installer -pkg "$pkg" -target / 2>&1)"; then
        echo "$inst_out" >> "$LOG"
        echo "     OK" | tee -a "$LOG"
        INSTALLED_COUNT=$((INSTALLED_COUNT + 1))
        return 0
    elif is_trust_error "$inst_out"; then
        echo "$inst_out" >> "$LOG"
        # Legacy packages are often signed with since-expired certificates.
        # Retry with -allowUntrusted, but say so loudly and report it.
        echo "     !! Package signature not trusted (usually an expired legacy certificate)." | tee -a "$LOG"
        echo "     -> Retrying with -allowUntrusted..." | tee -a "$LOG"
        if installer -allowUntrusted -pkg "$pkg" -target / >>"$LOG" 2>&1; then
            echo "     OK (installed with untrusted signature)" | tee -a "$LOG"
            INSTALLED_COUNT=$((INSTALLED_COUNT + 1))
            UNTRUSTED_OK+=("$label / $(basename "$pkg")")
            return 0
        fi
    else
        echo "$inst_out" >> "$LOG"
    fi
    echo "     FAILED (see log): $label / $(basename "$pkg")" | tee -a "$LOG"
    FAILED_PKGS+=("$label / $(basename "$pkg")")
    return 1
}

process_dmg () {
    local dmg="$1"
    local label="$2"
    local ok=1
    echo "  -> Mounting: $(basename "$dmg")" | tee -a "$LOG"
    # Parse the mount point from hdiutil's plist output rather than
    # scraping human-readable text (reliable across macOS versions).
    # NOTE: license-agreement DMGs print the EULA text to stdout BEFORE
    # the plist, so extract from the <?xml marker onward before parsing.
    local raw_file="$WORKDIR/mount_raw_$RANDOM.out"
    local plist_file="$WORKDIR/mount_$RANDOM.plist"
    yes | hdiutil attach -nobrowse -noautoopen -plist "$dmg" > "$raw_file" 2>>"$LOG"
    local attach_rc=$?
    sed -n '/<?xml/,$p' "$raw_file" > "$plist_file"
    local mount_point="" dev_entry="" i=0 mp de
    while /usr/libexec/PlistBuddy -c "Print :system-entities:$i" "$plist_file" >/dev/null 2>&1; do
        de="$(/usr/libexec/PlistBuddy -c "Print :system-entities:$i:dev-entry" "$plist_file" 2>/dev/null)"
        [ -n "$de" ] && [ -z "$dev_entry" ] && dev_entry="$de"
        mp="$(/usr/libexec/PlistBuddy -c "Print :system-entities:$i:mount-point" "$plist_file" 2>/dev/null)"
        [ -n "$mp" ] && mount_point="$mp"
        i=$((i + 1))
    done
    rm -f "$raw_file" "$plist_file"
    # Attach succeeded but no mount point found: detach by device so we
    # never leave the image stuck attached ("resource busy" on next mount).
    if [ -z "$mount_point" ] && [ "$attach_rc" -eq 0 ] && [ -n "$dev_entry" ]; then
        echo "  !! Attached but no mountable volume found; detaching $dev_entry" | tee -a "$LOG"
        hdiutil detach "$dev_entry" -quiet 2>/dev/null || hdiutil detach "$dev_entry" -force -quiet 2>/dev/null
    fi
    if [ -n "$mount_point" ]; then
        MOUNTED_POINTS+=("$mount_point")
        install_pkgs_in_dir "$mount_point" "$label" && ok=0
        handle_apps_in_dir "$mount_point" "$label" && ok=0
        if [ "$ok" -ne 0 ]; then
            echo "  !! Nothing installable inside DMG. Contents:" | tee -a "$LOG"
            ls "$mount_point" 2>/dev/null | sed 's/^/       /' | tee -a "$LOG"
        fi
        hdiutil detach "$mount_point" -quiet >>"$LOG" 2>&1
    else
        echo "  !! Could not mount DMG: $(basename "$dmg")" | tee -a "$LOG"
    fi
    return $ok
}

TOTAL=$(( ${#ZIPS[@]} + ${#PKGS[@]} + ${#DMGS[@]} ))
COUNT=0

if [ "$TOTAL" -eq 0 ]; then
    # Distinguish "genuinely empty" from "macOS privacy protection blocked us"
    TCC_BLOCKED=0
    for TARGET in "$@"; do
        if [ -d "$TARGET" ]; then
            if ! ls "$TARGET" >/dev/null 2>&1; then
                TCC_BLOCKED=1
            elif [ "$(stat -f %l "$TARGET" 2>/dev/null || echo 0)" -gt 5 ] && [ -z "$(ls -A "$TARGET" 2>/dev/null)" ]; then
                TCC_BLOCKED=1
            fi
        fi
    done
    if [ "$TCC_BLOCKED" -eq 1 ]; then
        echo "BLOCKED by macOS privacy protection (TCC)." | tee -a "$LOG"
        echo "The app cannot read protected folders like Downloads, Desktop, or Documents." | tee -a "$LOG"
        echo "Fix: System Settings > Privacy & Security > Full Disk Access >" | tee -a "$LOG"
        echo "     add Plugin Batch Installer.app, enable it, then run again." | tee -a "$LOG"
        echo "     (Or move your installers to an unprotected folder like /Users/Shared.)" | tee -a "$LOG"
        echo "RESULT|0|0|0|0|Blocked by macOS privacy protection (TCC). Grant Terminal access to this folder (or Full Disk Access) and run again." | tee -a "$LOG"
        exit 3
    fi
    echo "No zip/pkg/dmg files found in the given targets." | tee -a "$LOG"
    echo "RESULT|0|0|0|0|No installer files (.zip / .pkg / .dmg) were found in what you dropped." | tee -a "$LOG"
    exit 2
fi

# ---------------------------------------------------------------
# Pass 1: zip archives
# ---------------------------------------------------------------
for ZIP in "${ZIPS[@]}"; do
    COUNT=$((COUNT + 1))
    NAME="$(basename "$ZIP")"
    echo "" | tee -a "$LOG"
    echo "[$COUNT/$TOTAL] $NAME" | tee -a "$LOG"

    if ! unzip -tqq "$ZIP" >/dev/null 2>&1; then
        FILETYPE="$(file -b "$ZIP")"
        echo "  !! CORRUPTED - re-download this one. (file says: $FILETYPE)" | tee -a "$LOG"
        CORRUPTED+=("$NAME")
        continue
    fi

    # Neutral name: an archive called "X.pkg.zip" must not produce an
    # extraction folder named "X.pkg" (discovery would mistake the folder
    # itself for a bundle package and never look inside).
    EXTRACT="$WORKDIR/extract_$COUNT"
    mkdir -p "$EXTRACT"
    if ! ditto -x -k "$ZIP" "$EXTRACT" >>"$LOG" 2>&1; then
        echo "  !! Extraction failed despite passing integrity check — see log." | tee -a "$LOG"
        CORRUPTED+=("$NAME")
        continue
    fi

    # Nested zips: queue loop — keep extracting until no zips remain
    # (depth-capped). Each nested zip is integrity-checked, extracted to a
    # unique folder, and removed so it isn't found again next pass.
    DEPTH=0
    NEST_ID=0
    while [ "$DEPTH" -lt 5 ]; do
        NESTED=()
        while IFS= read -r -d '' INNER; do
            NESTED+=("$INNER")
        done < <(find "$EXTRACT" -iname "*.app" -prune -o -type f -iname "*.zip" -print0)
        [ ${#NESTED[@]} -eq 0 ] && break
        for INNER in "${NESTED[@]}"; do
            NEST_ID=$((NEST_ID + 1))
            echo "  -> Extracting nested zip: $(basename "$INNER")" | tee -a "$LOG"
            if ! unzip -tqq "$INNER" >/dev/null 2>&1; then
                echo "     !! Nested zip is corrupted, skipping: $(basename "$INNER")" | tee -a "$LOG"
                CORRUPTED+=("$NAME / $(basename "$INNER") (nested)")
            elif ! ditto -x -k "$INNER" "$EXTRACT/nested_${NEST_ID}_$(basename "$INNER" .zip)" >>"$LOG" 2>&1; then
                echo "     !! Nested zip failed to extract, skipping: $(basename "$INNER")" | tee -a "$LOG"
                FAILED_PKGS+=("$NAME / $(basename "$INNER") (nested extract failed)")
            fi
            rm -f "$INNER"
        done
        DEPTH=$((DEPTH + 1))
    done

    GOT_ONE=1
    PKG_SEEN=0
    install_pkgs_in_dir "$EXTRACT" "$NAME" && GOT_ONE=0
    while IFS= read -r -d '' DMG; do
        process_dmg "$DMG" "$NAME" && GOT_ONE=0
    done < <(find "$EXTRACT" -iname "*.dmg" -print0)
    handle_apps_in_dir "$EXTRACT" "$NAME" && GOT_ONE=0

    if [ "$GOT_ONE" -ne 0 ] && [ "$PKG_SEEN" -ne 0 ]; then
        echo "  !! Installer found but failed — leaving zip in place (see Failures): $NAME" | tee -a "$LOG"
    elif [ "$GOT_ONE" -ne 0 ]; then
        echo "  !! Nothing installable found — moving zip to Manual Install: $NAME" | tee -a "$LOG"
        echo "     Archive contents were:" | tee -a "$LOG"
        find "$EXTRACT" -maxdepth 3 -not -path "*/.*" | sed "s|$EXTRACT|       .|" | tee -a "$LOG"
        move_to_manual "$ZIP"
    fi

    rm -rf "$EXTRACT"
done

# ---------------------------------------------------------------
# Pass 2: loose .pkg / .mpkg files
# ---------------------------------------------------------------
for PKG in "${PKGS[@]}"; do
    COUNT=$((COUNT + 1))
    NAME="$(basename "$PKG")"
    echo "" | tee -a "$LOG"
    echo "[$COUNT/$TOTAL] $NAME (loose pkg)" | tee -a "$LOG"
    install_pkg "$PKG" "$NAME" || true
done

# ---------------------------------------------------------------
# Pass 3: loose .dmg files
# ---------------------------------------------------------------
for DMG in "${DMGS[@]}"; do
    COUNT=$((COUNT + 1))
    NAME="$(basename "$DMG")"
    echo "" | tee -a "$LOG"
    echo "[$COUNT/$TOTAL] $NAME (loose dmg)" | tee -a "$LOG"
    PKG_SEEN=0
    if ! process_dmg "$DMG" "$NAME"; then
        if [ "$PKG_SEEN" -ne 0 ]; then
            echo "  !! Installer found but failed — leaving dmg in place (see Failures): $NAME" | tee -a "$LOG"
        else
            echo "  !! Nothing installable found — moving dmg to Manual Install: $NAME" | tee -a "$LOG"
            move_to_manual "$DMG"
        fi
    fi
done

rm -rf "$WORKDIR"

# ---------------------------------------------------------------
# Summary
# ---------------------------------------------------------------
{
    echo ""
    echo "=================================================="
    echo "SUMMARY  ($(date))"
    echo "  Installed silently (pkgs + standalone apps): $INSTALLED_COUNT"
    echo "  Standalone apps copied to /Applications: ${#COPIED_APPS[@]}"
    for a in "${COPIED_APPS[@]}"; do echo "    - $a"; done
    echo "  Waiting in \"Manual Install\" folder: ${#MANUAL_ITEMS[@]}"
    for m in "${MANUAL_ITEMS[@]}"; do echo "    - $m"; done
    echo "  Installed with untrusted signature (legacy certs): ${#UNTRUSTED_OK[@]}"
    for u in "${UNTRUSTED_OK[@]}"; do echo "    - $u"; done
    echo "  Corrupted archives (re-download): ${#CORRUPTED[@]}"
    for c in "${CORRUPTED[@]}"; do echo "    - $c"; done
    echo "  Failures: ${#FAILED_PKGS[@]}"
    for f in "${FAILED_PKGS[@]}"; do echo "    - $f"; done
    echo "=================================================="
} | tee -a "$LOG"

# Hand ownership of what we created back to the logged-in user
if [ -n "$CONSOLE_USER" ] && [ "$CONSOLE_USER" != "root" ]; then
    chown "$CONSOLE_USER" "$LOG" 2>/dev/null
    chown -R "$CONSOLE_USER" "$MANUAL_DIR" 2>/dev/null
fi

# Machine-readable last line for the applet's result dialog (also into the
# log so the GUI can read it after a Terminal-hosted run)
echo "RESULT|$INSTALLED_COUNT|${#MANUAL_ITEMS[@]}|${#CORRUPTED[@]}|${#FAILED_PKGS[@]}|" | tee -a "$LOG"
