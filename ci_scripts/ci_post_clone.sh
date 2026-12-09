#!/bin/sh
# Xcode Cloud runs this right after cloning, before it builds.
#
# Added for the iPhone Duo: the Duo only resizes apps built with the iOS 27
# SDK, which needs Xcode 27 on Apple silicon, so that build runs in Xcode Cloud.
#
# DebugCredentials.swift is gitignored (on a developer's machine it holds a real
# RetroAchievements API key), but the app target cannot compile without it,
# because #Preview blocks reference its symbols.
#
# Every workflow but one gets the placeholder from the committed template, as
# the GitHub Actions workflow does. The "Duo Screenshots" workflow signs the app
# in to photograph real pages (RetroAchievementsUIDuoShots), so there the file
# is written from two SECRET environment variables set on that workflow in
# Xcode Cloud: RA_SHOTS_USERNAME and RA_SHOTS_API_KEY. Their values are never
# printed, and they exist only in Xcode Cloud, never in this public repository.
set -eu
cd "$CI_PRIMARY_REPOSITORY_PATH"

CREDS=RetroAchievementsUI/DebugCredentials.swift

if [ -n "${RA_SHOTS_USERNAME:-}" ] && [ -n "${RA_SHOTS_API_KEY:-}" ]; then
    # Letters, digits, dashes and underscores only, so neither value can break
    # out of its Swift string literal.
    case "$RA_SHOTS_USERNAME$RA_SHOTS_API_KEY" in
        *[!A-Za-z0-9_-]*)
            echo "error: RA_SHOTS_USERNAME or RA_SHOTS_API_KEY has an unexpected character." >&2
            exit 1;;
    esac
    printf 'import Foundation\n\nlet debugWebAPIUsername: String = "%s"\nlet debugWebAPIKey: String = "%s"\n' \
        "$RA_SHOTS_USERNAME" "$RA_SHOTS_API_KEY" > "$CREDS"
    echo "DebugCredentials.swift written from the workflow's secret variables."
    exit 0
fi

cp RetroAchievementsUI/DebugCredentials.example.swift "$CREDS"

if ! grep -q 'let debugWebAPIKey: String = "api_key"' "$CREDS"; then
    echo "error: DebugCredentials.swift is not the placeholder template." >&2
    exit 1
fi
