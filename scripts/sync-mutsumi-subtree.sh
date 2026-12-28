#!/usr/bin/env bash
# Single-direction sync helper: CLASHIC/mutsumi/ -> standalone mutsumi repo.
# Do NOT run with --push unless you explicitly intend to publish to the standalone repo.
#
# Standard workflow:
#   1. Split subtree commits from CLASHIC's current branch:
#        git -C /path/to/CLASHIC subtree split --prefix=mutsumi -b mutsumi-sync-split
#   2. Push the split branch to the standalone mutsumi repository:
#        git -C /path/to/CLASHIC push <mutsumi-remote-url> mutsumi-sync-split:refs/heads/<target-branch>
#   3. Clean up the temporary split branch locally:
#        git -C /path/to/CLASHIC branch -D mutsumi-sync-split
#
# Baseline commit imported into CLASHIC/mutsumi/: 6b8938f
set -euo pipefail
echo "Read-only reference script. See comments above for git subtree split --prefix=mutsumi usage."
