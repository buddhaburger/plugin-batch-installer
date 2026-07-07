#!/bin/bash
#
# build_app.sh
# Builds "Plugin Batch Installer.app" from the AppleScript source and
# embeds the shell core inside the bundle. Run this on your Mac:
#
#   chmod +x build_app.sh && ./build_app.sh
#
set -e
cd "$(dirname "$0")"

APP="Plugin Batch Installer.app"

echo "Compiling applet..."
rm -rf "$APP"
osacompile -o "$APP" PluginBatchInstaller.applescript

echo "Setting bundle identity and permissions metadata..."
# A stable bundle ID lets TCC create and keep permission records for the app.
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.shane.pluginbatchinstaller' "$APP/Contents/Info.plist" 2>/dev/null || \
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.shane.pluginbatchinstaller' "$APP/Contents/Info.plist"
# Required since Mojave: apps without this string are silently denied
# Apple events (error -1743) instead of being prompted.
/usr/libexec/PlistBuddy -c 'Add :NSAppleEventsUsageDescription string "Opens a Terminal window to show live install progress."' "$APP/Contents/Info.plist" 2>/dev/null || true

echo "Embedding installer core..."
cp installer_core.sh "$APP/Contents/Resources/installer_core.sh"
chmod +x "$APP/Contents/Resources/installer_core.sh"

# Mark the applet as accepting dropped files of any type
/usr/libexec/PlistBuddy -c 'Delete :CFBundleDocumentTypes' "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy \
    -c 'Add :CFBundleDocumentTypes array' \
    -c 'Add :CFBundleDocumentTypes:0 dict' \
    -c 'Add :CFBundleDocumentTypes:0:CFBundleTypeName string "Plugin Installer Files"' \
    -c 'Add :CFBundleDocumentTypes:0:CFBundleTypeRole string Viewer' \
    -c 'Add :CFBundleDocumentTypes:0:LSItemContentTypes array' \
    -c 'Add :CFBundleDocumentTypes:0:LSItemContentTypes:0 string public.item' \
    "$APP/Contents/Info.plist"

echo "Ad-hoc code signing (gives TCC a stable identity; no Apple account needed)..."
codesign --force --deep --sign - "$APP"

echo ""
echo "Done: $APP"
echo "Drag plugin zips/pkgs/dmgs (or a folder) onto it, or double-click to pick a folder."
