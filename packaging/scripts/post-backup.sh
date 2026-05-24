#!/usr/bin/env bash
#
# post-backup hook for kanooptorrentd.
#
# Bring services back up after the gateway has finished tarring state/.
# Restart the web unit too — its httpx connection pool to the daemon
# holds sockets pointing at the pre-stop daemon process and would emit
# stale-connection errors on the first request after the restart. Same
# reasoning as packaging/scripts/deploy-daemon.sh.
#
# The gateway treats post_backup as best-effort: a failure here is
# logged but doesn't fail the backup (the data is already captured).
# Still, set -e so we surface the systemctl exit codes if they're non-zero.

set -euo pipefail

DAEMON_UNIT="app-${APP_ID}-daemon.service"
WEB_UNIT="app-${APP_ID}-web.service"

systemctl start "$DAEMON_UNIT"
systemctl restart "$WEB_UNIT"
