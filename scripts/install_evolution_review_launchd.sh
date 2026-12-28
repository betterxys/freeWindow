#!/usr/bin/env bash
set -euo pipefail

DRY_RUN=false
for arg in "$@"; do
    case "$arg" in
        --dry-run)
            DRY_RUN=true
            ;;
        -h|--help)
            cat << 'USAGE'
Usage: install_evolution_review_launchd.sh [--dry-run]
Generates and installs the 48-hour FreeWindowNext AI evolution review LaunchAgent
(com.freewindow.next.evolution-review, StartInterval=172800).
  --dry-run   Print and lint-validate the plist without writing or calling launchctl load.
USAGE
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 2
            ;;
    esac
done

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_PATH="$ROOT_DIR/scripts/evolution_review.py"
LABEL="com.freewindow.next.evolution-review"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$PLIST_DIR/${LABEL}.plist"
REVIEWS_DIR="$HOME/.freewindow/reviews"
LOG_OUT="$REVIEWS_DIR/launchd.stdout.log"
LOG_ERR="$REVIEWS_DIR/launchd.stderr.log"

PLIST_CONTENT="$(cat << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/python3</string>
        <string>${SCRIPT_PATH}</string>
        <string>--days</string>
        <string>2</string>
        <string>--baseline-days</string>
        <string>7</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>NO_PROXY</key>
        <string>*.woa.com,localhost,127.0.0.1</string>
        <key>no_proxy</key>
        <string>*.woa.com,localhost,127.0.0.1</string>
    </dict>
    <key>Umask</key>
    <integer>63</integer>
    <key>RunAtLoad</key>
    <false/>
    <key>StartInterval</key>
    <integer>172800</integer>
    <key>StandardOutPath</key>
    <string>${LOG_OUT}</string>
    <key>StandardErrorPath</key>
    <string>${LOG_ERR}</string>
</dict>
</plist>
PLIST
)"

if [ "$DRY_RUN" = true ]; then
    printf '%s\n' "$PLIST_CONTENT"
    if command -v plutil >/dev/null 2>&1; then
        printf '%s\n' "$PLIST_CONTENT" | plutil -lint - >&2
    fi
    exit 0
fi

mkdir -p "$PLIST_DIR" "$REVIEWS_DIR"
chmod 700 "$REVIEWS_DIR"
touch "$LOG_OUT" "$LOG_ERR"
chmod 600 "$LOG_OUT" "$LOG_ERR"

printf '%s\n' "$PLIST_CONTENT" > "$PLIST_PATH"
chmod 644 "$PLIST_PATH"
if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$PLIST_PATH" >/dev/null
fi

launchctl unload "$PLIST_PATH" 2>/dev/null || true
launchctl load "$PLIST_PATH"
chmod 600 "$LOG_OUT" "$LOG_ERR"
echo "Installed and loaded $PLIST_PATH"
