# stable-diffusion.cpp vcpkg overlay port
#
# Build the engine from the pinned Fabric tree against the registry ggml port.
# The latter supplies the 160-byte tensor ABI and diffusion GPU backends.
vcpkg_from_github(
    OUT_SOURCE_PATH FABRIC_SOURCE_PATH
    REPO tetherto/qvac-fabric
    REF 9574a74c77ac09979c02082d23b9a8e201533ba3
    SHA512 118f9e197ed8c8f1558bb3c77d98abb39fd78ee8f10e797db8a742c165e6acb27dbd1b324a1380f178637ec37444abf0af7eb28139ebf249fb0a4fb3c9c4d99a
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
