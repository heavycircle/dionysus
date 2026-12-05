# dino_crypto (docs/sdk/tls.md): mbedTLS and Ascon from sdk/vendor
# (scripts/vendor-crypto.sh), and dino's helpers in src/crypto. Always compiled
# inside the project, even with a prebuilt SDK, so a program that doesn't link
# it never builds it. dino_crypto(dino_crypto WARNINGS <flags>...) is called
# once, from the SDK's CMakeLists.txt or from prebuilt.cmake; SERVER adds TLS
# server support, for the SDK's tests (sdk/tests/CMakeLists.txt).
include_guard(GLOBAL)

function(dino_crypto name)
    cmake_parse_arguments(PARSE_ARGV 1 arg "SERVER" "" "WARNINGS")
    # Its sources are C: a C++-only project (project(app CXX)) with a prebuilt
    # SDK has no C compiler, and must add C to its languages to link it.
    get_property(languages GLOBAL PROPERTY ENABLED_LANGUAGES)
    if(NOT "C" IN_LIST languages)
        return()
    endif()
    get_filename_component(sdk "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/.." ABSOLUTE)
    set(m "${sdk}/vendor/mbedtls")
    set(a "${sdk}/vendor/ascon")
    set(crypto "${m}/tf-psa-crypto")
    file(GLOB mbedtls_sources "${m}/library/*.c" "${crypto}/core/*.c" "${crypto}/drivers/builtin/src/*.c"
        "${crypto}/utilities/*.c" "${crypto}/platform/*.c" "${crypto}/extras/*.c")
    set(aead_sources "${a}/aead/aead.c" "${a}/aead/crypto_aead.c" "${a}/aead/permutations.c" "${a}/aead/update.c")
    set(hash_sources "${a}/hash/hash.c" "${a}/hash/permutations.c")
    set(own_sources "${sdk}/src/crypto/tls.c" "${sdk}/src/crypto/ascon.c")
    if(WIN32)
        list(APPEND own_sources "${sdk}/src/crypto/tls_ca_win32.c")
    else()
        list(APPEND own_sources "${sdk}/src/crypto/tls_ca_posix.c")
    endif()

    add_library(${name} STATIC ${own_sources} ${mbedtls_sources} ${aead_sources} ${hash_sources})
    set_target_properties(${name} PROPERTIES EXCLUDE_FROM_ALL ON C_STANDARD 11 C_STANDARD_REQUIRED ON)
    target_link_libraries(${name} PUBLIC dino_core)
    if(WIN32)
        # BCryptGenRandom for mbedTLS's entropy; the certificate store.
        target_link_libraries(${name} PUBLIC bcrypt crypt32 ws2_32)
    endif()
    # The headers programs include, and the configuration they must agree on.
    # System headers, so mbedTLS's never warn in a project.
    target_include_directories(${name} SYSTEM PUBLIC "${sdk}/src/crypto/config" "${m}/include"
        "${crypto}/include" "${crypto}/drivers/builtin/include")
    target_compile_definitions(${name} PUBLIC MBEDTLS_CONFIG_FILE="dino_mbedtls_config.h"
        TF_PSA_CRYPTO_CONFIG_FILE="dino_crypto_config.h")
    if(arg_SERVER)
        target_compile_definitions(${name} PUBLIC MBEDTLS_USER_CONFIG_FILE="dino_mbedtls_server.h")
    endif()

    # Upstream code, built as is: its own include folders, and no warnings.
    set(private_includes "${m}/library" "${crypto}/core" "${crypto}/dispatch" "${crypto}/drivers/builtin/src"
        "${crypto}/utilities" "${crypto}/platform" "${crypto}/extras" "${crypto}/drivers/pqcp/include")
    set_source_files_properties(${mbedtls_sources} PROPERTIES
        INCLUDE_DIRECTORIES "${private_includes}" COMPILE_OPTIONS "-w")
    # Both Ascon folders define P, ascon_update and the NIST names, the hash
    # folder's headers declaring the AEAD's too: each gets a prefix of its own.
    # ascon_update steps a NULL output pointer while absorbing, which debug
    # builds' UBSan would abort on.
    set_source_files_properties(${aead_sources} ${hash_sources} PROPERTIES COMPILE_OPTIONS "-w;-fno-sanitize=undefined")
    set_source_files_properties(${aead_sources} PROPERTIES
        INCLUDE_DIRECTORIES "${a}/aead;${a}/include"
        COMPILE_DEFINITIONS "P=dino__ascon_aead_P;ascon_update=dino__ascon_aead_update;ascon_aead=dino__ascon_aead;crypto_aead_encrypt=dino__ascon_aead_encrypt;crypto_aead_decrypt=dino__ascon_aead_decrypt")
    set_source_files_properties(${hash_sources} PROPERTIES
        INCLUDE_DIRECTORIES "${a}/hash;${a}/include"
        COMPILE_DEFINITIONS "P=dino__ascon_hash_P;ascon_update=dino__ascon_hash_update;ascon_aead=dino__ascon_hash_aead;ascon_xof=dino__ascon_xof;crypto_hash=dino__ascon_hash")

    # dino's own sources, as the rest of the SDK's (CMakeLists.txt).
    set_source_files_properties(${own_sources} PROPERTIES
        COMPILE_OPTIONS "${arg_WARNINGS}" COMPILE_DEFINITIONS "_GNU_SOURCE;DINO__SDK_SOURCE;DINO_ALLOW_PLATFORM_CALLS")
    if(WIN32)
        set_source_files_properties(${own_sources} PROPERTIES
            INCLUDE_DIRECTORIES "${sdk}/portability/win32-posix")
        target_compile_definitions(${name} PRIVATE __USE_MINGW_ANSI_STDIO=0)
    endif()
endfunction()
