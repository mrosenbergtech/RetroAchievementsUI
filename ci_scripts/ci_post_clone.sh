#!/bin/sh
# Xcode Cloud runs this right after cloning, before it builds.
#
# Added for the iPhone Duo: the Duo only resizes apps built with the iOS 27
# SDK, which needs Xcode 27 on Apple silicon, so that build runs in Xcode Cloud.
#
# DebugCredentials.swift is gitignored (on a developer's machine it holds a real
# RetroAchievements API key), but the app target cannot compile without it,
# because #Preview blocks reference its symbols. Write the placeholder from the
# committed template, as the GitHub Actions workflow does, and prove it is the
# placeholder.
set -eu
cd "$CI_PRIMARY_REPOSITORY_PATH"

cp RetroAchievementsUI/DebugCredentials.example.swift \
   RetroAchievementsUI/DebugCredentials.swift

if ! grep -q 'let debugWebAPIKey: String = "api_key"' \
       RetroAchievementsUI/DebugCredentials.swift; then
    echo "error: DebugCredentials.swift is not the placeholder template." >&2
    exit 1
fi
