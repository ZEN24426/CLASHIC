#!/usr/bin/env bash
# Single-direction sync helper: CLASHIC/mutsumi/ -> standalone mutsumi repo.
# Do NOT force-push or overwrite standalone mutsumi history.
#
# Safe fast-forward workflow (preserves standalone history up to 6b8938f):
#   1. Rsync CLASHIC/mutsumi/ into a clean checkout of standalone mutsumi:
#        rsync -a --delete \
#          --exclude='.git' --exclude='target' \
#          --exclude='*.so' --exclude='*.a' --exclude='*.o' --exclude='*.cjo' --exclude='*.apk' \
#          /path/to/CLASHIC/mutsumi/ /path/to/mutsumi/
#   2. Run host unit tests inside /path/to/mutsumi/ (raana_pal, raana_clash, mortis_ctl) and clean target/.
#   3. Commit on top of standalone HEAD as a normal fast-forward milestone commit (zero AI trailers)
#      referencing the source CLASHIC commit SHA, then push without --force if an origin remote exists.
#
# Initial baseline commit imported into CLASHIC/mutsumi/: 6b8938f
set -euo pipefail
echo "Read-only reference script. See comments above for safe fast-forward sync usage."
