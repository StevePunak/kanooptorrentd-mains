#!/usr/bin/env bash
#
# Runs before stilgar removes the bundle directory. Used to pause the daemon
# so it has a chance to flush resume data before the binaries vanish.
#
# stilgar handles `systemctl stop` of the units around this hook; we use it
# only for app-specific cleanup that needs the binary to still exist.
#
set -euo pipefail

: "${INSTALL:?INSTALL not set}"

# No-op for now. Resume data flushes on SIGTERM (handled by main.cpp's
# self-pipe + KanoopTorrentDaemon::stop).
exit 0
