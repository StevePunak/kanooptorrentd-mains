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

### Database schema and migrations

`LibraryDataSource` (subclass of `KanoopDatabaseQt`'s `DataSource`) owns the SQLite library DB at `~/.local/share/.../library.sqlite`. The schema is managed by a versioned-migration framework keyed off SQLite's `PRAGMA user_version`.

**Single source of truth for the baseline**: `KanoopTorrentD/src/database/schema.sql`. This is the **frozen v1 baseline** — never grow it. Author it via a modelling tool (sqlitestudio / DBeaver / dbschema / …), export the DDL, and let the tool round-trip the file. **Do not inline schema as C++ string literals** in `createSql()`; it just calls `QFile(":/database/schema.sql")` and returns the bytes.

**Forward changes**: every schema change after v1 ships as a script under `KanoopTorrentD/src/database/migrate/kanooptorrentd/<N>/NN-<short-name>.sql`, registered in `KanoopTorrentD/src/migrations.qrc`. Bump `SCHEMA_VERSION` in `librarydatasource.cpp` to match the highest dir.

**Lifecycle on open** (see `LibraryDataSource::migrate()`):
1. `createSql()` runs first — `IF NOT EXISTS` makes it idempotent on populated DBs.
2. Read `PRAGMA user_version`. If `0` and no scripts exist in `(0, SCHEMA_VERSION]`, stamp `SCHEMA_VERSION` and exit (bootstrap path for fresh installs and the original stilgar deployment).
3. Otherwise walk script dirs in `(stored, SCHEMA_VERSION]` in numeric order, run each `.sql` (scripts within a dir sort by filename — use `NN-` prefixes), stamp the new version at the end.
4. Fail-loud on any script error — `migrate()` returns false and the daemon refuses to bring up libtorrent against a half-migrated DB.

**Pitfall to avoid**: if you find yourself editing `schema.sql` to add a column, stop. The convention is that `schema.sql` is frozen at v1; the new column belongs in `migrate/<next-N>/`. Editing the baseline silently breaks any DB that's already been stamped, because the migration walker won't re-run the baseline against existing tables (`CREATE TABLE IF NOT EXISTS` is a no-op once the table exists).

### Compile rules

C++20 for the daemon (libraries use their own standard, typically C++17/11). All targets compile with `-Wextra -Wall -Werror`. `QT_DEPRECATED_WARNINGS` and `QT_DISABLE_DEPRECATED_BEFORE=0x060000` are set.
