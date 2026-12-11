# stable-diffusion.cpp vcpkg overlay port
#
# Build the engine from the pinned Fabric tree against the registry ggml port.
# The latter supplies the 160-byte tensor ABI and diffusion GPU backends.
vcpkg_from_github(
    OUT_SOURCE_PATH FABRIC_SOURCE_PATH
    REPO tetherto/qvac-fabric-llm.cpp
    REF 70f73cbfa47d5d1060391982175b46380f75abe7
    SHA512 e1c97381db551b1c0cbda55e74834d78165ef4fd6f95cb876ab76d248c6f497ad57c8fd231fdea090889cc14cc6b8124436bf0c116d80699731cb4654eda703a
)
set(SOURCE_PATH "${FABRIC_SOURCE_PATH}/engines/diffusion")

# Only build Release — debug builds are not needed for the prebuild and can
# fail with MSVC iterator-debug-level mismatches.
set(VCPKG_BUILD_TYPE release)

vcpkg_check_features(
    OUT_FEATURE_OPTIONS FEATURE_OPTIONS
    FEATURES
        coreml SD_COREML
)

set(SD_LTO OFF)
if(VCPKG_TARGET_IS_WINDOWS)
    set(SD_LTO ON)
endif()

# --- Configure & build ---
vcpkg_cmake_configure(
    SOURCE_PATH "${SOURCE_PATH}"
    DISABLE_PARALLEL_CONFIGURE
    OPTIONS
        -DSD_BUILD_EXAMPLES=OFF
        -DSD_BUILD_SHARED_LIBS=OFF
        -DSD_USE_SYSTEM_GGML=ON
        -DSD_LTO=${SD_LTO}
        ${FEATURE_OPTIONS}
)

vcpkg_cmake_install()

# --- CMake package config ---
# Ship our own config that defines stable-diffusion::stable-diffusion with
# ggml as a transitive dependency (consumers find_package
# stable-diffusion-cpp). Upstream now installs its own config under
# lib/cmake/stable-diffusion; remove it so there is exactly one source of
# truth and vcpkg's misplaced-cmake-files check stays quiet.
file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/lib/cmake"
                    "${CURRENT_PACKAGES_DIR}/debug/lib/cmake")
file(INSTALL
    "${CMAKE_CURRENT_LIST_DIR}/stable-diffusion-cppConfig.cmake"
    "${CMAKE_CURRENT_LIST_DIR}/stable-diffusion-cppConfigVersion.cmake"
    DESTINATION "${CURRENT_PACKAGES_DIR}/share/stable-diffusion-cpp"
)
# The coreml sidecars call into Core ML from the static library, so
# consumers need the frameworks on their link line.
if("coreml" IN_LIST FEATURES)
    file(APPEND "${CURRENT_PACKAGES_DIR}/share/stable-diffusion-cpp/stable-diffusion-cppConfig.cmake" [[

set_property(TARGET stable-diffusion::stable-diffusion APPEND PROPERTY
    INTERFACE_LINK_LIBRARIES
        "-framework CoreML" "-framework Foundation" "-framework Accelerate"
)
]])
endif()

vcpkg_fixup_pkgconfig()

# --- Cleanup ---
file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/debug/include")
file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/debug/share")

set(VCPKG_POLICY_MISMATCHED_NUMBER_OF_BINARIES enabled)

file(INSTALL "${CMAKE_CURRENT_LIST_DIR}/usage" DESTINATION "${CURRENT_PACKAGES_DIR}/share/${PORT}")
vcpkg_install_copyright(FILE_LIST "${SOURCE_PATH}/LICENSE")
