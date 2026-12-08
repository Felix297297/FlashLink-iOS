# SPDX-License-Identifier: GPL-3.0-only
cmake_minimum_required(VERSION 3.24)
project(flashlink_ios_native LANGUAGES C CXX)

include(FetchContent)
set(CMAKE_SKIP_INSTALL_RULES ON)
set(CMAKE_POLICY_VERSION_MINIMUM 3.5)
set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(ENABLE_TESTING OFF CACHE BOOL "" FORCE)
set(ENABLE_PROGRAMS OFF CACHE BOOL "" FORCE)
set(USE_MBEDTLS ON CACHE BOOL "" FORCE)
set(NO_WEBSOCKET ON CACHE BOOL "" FORCE)
set(NO_MEDIA ON CACHE BOOL "" FORCE)
set(NO_TESTS ON CACHE BOOL "" FORCE)
set(NO_EXAMPLES ON CACHE BOOL "" FORCE)
add_compile_definitions(MBEDTLS_SSL_DTLS_SRTP)

FetchContent_Declare(mbedtls
    GIT_REPOSITORY https://github.com/Mbed-TLS/mbedtls.git
    GIT_TAG 82e69999f91126589a28b70dd75b69fbcabe2711) # 3.6.8
FetchContent_MakeAvailable(mbedtls)
add_library(MbedTLS::MbedTLS ALIAS mbedtls)

FetchContent_Declare(libdatachannel
    GIT_REPOSITORY https://github.com/paullouisageneau/libdatachannel.git
    GIT_SUBMODULES deps/json deps/libjuice deps/plog deps/usrsctp
    GIT_TAG bdd115e4f8f303591cb8d1932efed4375036a112) # 0.24.9
FetchContent_MakeAvailable(libdatachannel)

set(OPUS_BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_PROGRAMS OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_SHARED_LIBRARY OFF CACHE BOOL "" FORCE)
FetchContent_Declare(opus
    GIT_REPOSITORY https://github.com/xiph/opus.git
    GIT_TAG v1.5.2)
FetchContent_MakeAvailable(opus)

if(NOT DEFINED MOONLIGHT_COMMON_DIR OR NOT EXISTS "${MOONLIGHT_COMMON_DIR}/CMakeLists.txt")
    message(FATAL_ERROR "Set -DMOONLIGHT_COMMON_DIR=<path to patched moonlight-common-c>")
endif()

set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(USE_MBEDTLS ON CACHE BOOL "" FORCE)
add_subdirectory("${MOONLIGHT_COMMON_DIR}" moonlight-common-c-build EXCLUDE_FROM_ALL)
target_include_directories(moonlight-common-c PRIVATE "${mbedtls_SOURCE_DIR}/include")

add_library(flashlink_ios_native STATIC
    FlashLinkCrypto.c
    FlashLinkWanBridge.cpp
    FlashLinkMoonlightBridge.c
)
target_include_directories(flashlink_ios_native PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${MOONLIGHT_COMMON_DIR}/src"
    "${mbedtls_SOURCE_DIR}/include"
    "${opus_SOURCE_DIR}/include"
    "${libdatachannel_SOURCE_DIR}/include"
    "${libdatachannel_SOURCE_DIR}/deps/libjuice/include"
    "${libdatachannel_SOURCE_DIR}/deps/json/single_include"
)
target_link_libraries(flashlink_ios_native PUBLIC
    moonlight-common-c
    opus
    LibDataChannel::LibDataChannel
    LibJuice::LibJuice
    mbedtls
    mbedx509
    mbedcrypto
)
