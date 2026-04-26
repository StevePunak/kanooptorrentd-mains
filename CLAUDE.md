# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

`kanooptorrentd-mains` is the CMake superproject for **KanoopTorrentD**, a headless Qt6 BitTorrent daemon. The workspace bundles four Kanoop shared libraries (as git submodules) with the daemon source (`KanoopTorrentD/`).

## Build System

CMake + Qt6. The top-level `CMakeLists.txt` builds the four submodule libraries with `EXCLUDE_FROM_ALL` and the daemon as the default target.

**Desktop build:**
```bash
cmake -B build/Desktop -S . -DCMAKE_BUILD_TYPE=Debug
cmake --build build/Desktop
```

The daemon binary lands at `build/Desktop/KanoopTorrentD/kanooptorrentd`.

## Layout

```
kanooptorrentd-mains/
├── CMakeLists.txt                # superproject (MAIN_PROJ=kanooptorrentd-mains)
├── KanoopCommonQt/               # submodule — logging, utilities
├── KanoopDatabaseQt/             # submodule — SQL abstraction (linked, not yet used)
├── KanoopProtocolQt/             # submodule — HTTP / MQTT (linked, not yet used)
├── KanoopTorrentQt/              # submodule — libtorrent-rasterbar wrapper
└── KanoopTorrentD/               # the daemon (== repo name; will become its own repo)
    ├── CMakeLists.txt            # builds executable target `kanooptorrentd`
    └── src/
        ├── main.cpp
        └── kanooptorrentdaemon.{h,cpp}
```

### Naming convention

- Workspace dir: `kanooptorrentd-mains` (matches the CMake `MAIN_PROJ` name).
- Inner application dir / repo name: `KanoopTorrentD` (PascalCase).
- Executable artifact: `kanooptorrentd` (lowercased).

## Architecture

### Submodule libraries

| Library | Purpose |
|---|---|
| `KanoopCommonQt/` | Logging (`Log`), utilities, threading, string/file/date helpers |
| `KanoopDatabaseQt/` | SQL abstraction (linked for future state persistence) |
| `KanoopProtocolQt/` | MQTT, HTTP (linked for a future control plane) |
| `KanoopTorrentQt/` | `Kanoop::Torrent::TorrentClient` — wraps libtorrent-rasterbar |

Public headers are exposed under `include/Kanoop/` and consumed as `#include <Kanoop/...>`.

### Daemon (`KanoopTorrentD/`)

- **`main.cpp`** — bootstraps `QCoreApplication`, parses CLI flags (`-v` / `-d` / `-?`), routes file logging to `~/.local/share/kanooptorrentd/kanooptorrentd.log`, installs SIGINT/SIGTERM handlers (self-pipe + `QSocketNotifier`) that call `QCoreApplication::quit()`, then starts `KanoopTorrentDaemon`.
- **`KanoopTorrentDaemon`** — `QObject` that owns the `TorrentClient` session; `start()` / `stop()` lifecycle hooked to `QCoreApplication::aboutToQuit`. Most behavior is `// TODO`.
- **No settings layer yet.** Waiting on a non-GUI `AppSettings` base class to land in KanoopCommonQt; until then the daemon uses hardcoded defaults from `QStandardPaths::AppLocalDataLocation`.

### Compile rules

C++20 for the daemon (libraries use their own standard, typically C++17/11). All targets compile with `-Wextra -Wall -Werror`. `QT_DEPRECATED_WARNINGS` and `QT_DISABLE_DEPRECATED_BEFORE=0x060000` are set.
