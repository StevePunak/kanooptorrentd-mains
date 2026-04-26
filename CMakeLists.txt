cmake_minimum_required(VERSION 3.16)

set(PROJ_MAINS_DIR "${CMAKE_CURRENT_SOURCE_DIR}")

# -- Project specific config --------------------------------------------------
# Modify MAIN_PROJ for this specific project
set(MAIN_PROJ kanooptorrentd-mains)
project(${MAIN_PROJ} VERSION 1.0.0 LANGUAGES CXX)

# EXCLUDE_FROM_ALL suppresses submodule install() rules from cmake --install.
# When packaging is added later, bundle.cmake will explicitly install the
# shared libs we need.
add_subdirectory(KanoopCommonQt   EXCLUDE_FROM_ALL)
add_subdirectory(KanoopDatabaseQt EXCLUDE_FROM_ALL)
add_subdirectory(KanoopProtocolQt EXCLUDE_FROM_ALL)
add_subdirectory(KanoopTorrentQt  EXCLUDE_FROM_ALL)
add_subdirectory(KanoopTorrentD)
