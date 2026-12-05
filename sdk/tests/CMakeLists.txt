# The SDK's own tests. Every test_*.c is one test executable:
#
#   DINO_SDK_PATH=$PWD/sdk dino test --all -C sdk/tests
cmake_minimum_required(VERSION 3.20)
# Warnings in the SDK's own sources fail this build; in a project they never do.
set(DINO_SDK_WERROR ON)
project(DinoSdkTests C)

dino_tests(test_*.c)

# The version CMake reports to projects, which dino/version.h must agree with.
target_compile_definitions(test_version PRIVATE SDK_VERSION="${DINO_SDK_VERSION}")

set_tests_properties(test_logging_env PROPERTIES ENVIRONMENT DINO_LOG=WaRnInG)
set_tests_properties(test_logging_env_unknown PROPERTIES ENVIRONMENT DINO_LOG=warnings)
set_tests_properties(test_logging_env_off PROPERTIES ENVIRONMENT DINO_LOG=OFF)
# Its sleeping threads are still running, holding their handles, at exit.
set_tests_properties(test_sleep_forever PROPERTIES ENVIRONMENT DINO_LEAK_CHECK=0)

# The TLS and crypto library, which the other tests don't link. The handshake
# tests need a server too, which the shipped library leaves out.
target_link_libraries(test_crypto PRIVATE dino_crypto)
dino_crypto(dino__crypto_server SERVER WARNINGS -Wno-everything -Wall -Wextra -Werror)
target_link_libraries(test_tls PRIVATE dino__crypto_server)
