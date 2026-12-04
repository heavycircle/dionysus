cmake_minimum_required(VERSION 3.20)
project(OrgLibrary C)

# Every dino project that has this directory on DINO_LIBRARY_PATH gets the
# targets below. On its own (`dino test -C examples/org_library`) it's an
# ordinary dino project, which is how its tests run.

dino_require_sdk(1.3)

# Prefixed names keep clear of the SDK's dino_* targets and other libraries';
# the alias is the name projects are encouraged to link. include/ is its public
# headers, found by default.
dino_library(org_config ALIAS org::config SOURCES src/config.c LINK PUBLIC dino_util)

# With LIBRARIES the tests exist only when this is the project being tested. In
# the projects that link org::config they aren't even targets, so their names
# can't clash with those projects' own tests.
dino_tests(LIBRARIES org::config)
