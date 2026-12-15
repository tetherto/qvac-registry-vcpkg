# ggml vcpkg overlay port
#
# Builds the ggml tensor library from tetherto/qvac-ext-ggml for the QVAC
# diffusion stack (paired with the stable-diffusion-cpp port from the same
# branch date).
#
# Installed artefacts:
#   include/ggml.h  (+ other ggml public headers)
#   lib/libggml.a, lib/libggml-base.a, lib/libggml-cpu.a, ...
#   lib/libqvac-diffusion-ggml-*.so  (dlopen'd GPU backend modules, see below)
#   lib/qvac-diffusion-ggml-*.dll    (the same modules on Windows)
#   share/ggml/      (CMake package config)
#
# GPU backend selection via vcpkg features:
#   metal  -> GGML_METAL=ON  (macOS/iOS, default-feature on Apple platforms)
#   vulkan -> GGML_VULKAN=ON
#   cuda   -> GGML_CUDA=ON
#   opencl -> GGML_OPENCL=ON

# Server CUDA architectures (#141) and compatibility/fallback support (#130):
# https://github.com/tetherto/qvac-ext-ggml/pull/141
# https://github.com/tetherto/qvac-ext-ggml/pull/130
# OpenCL GROUP_NORM over every batch item and flash-attention query chunks at
# the right output rows (#150): batched-CFG and 768x768 images on Adreno.
# https://github.com/tetherto/qvac-ext-ggml/pull/150
# MiniMax-H3 FlashAttention and BF16 projections on DGX Spark (#158).
vcpkg_from_github(
    OUT_SOURCE_PATH SOURCE_PATH
    REPO tetherto/qvac-ext-ggml
    REF 0e034bf158440e94e4f7952e452a73e5f4127677
    SHA512 b74168e387d94e0933830c943c0beb4ef196fb894084d5c3597d3de62a196cc8416082a433a49b37e9e9cbc7b279b442f32a342b1b6a54951b82d56ef4461e93
)

# --- GPU feature flags ---
set(GGML_METAL  OFF)
set(GGML_VULKAN OFF)
set(GGML_CUDA   OFF)
set(GGML_OPENCL OFF)

if("metal" IN_LIST FEATURES)
    set(GGML_METAL ON)
endif()

if("vulkan" IN_LIST FEATURES)
    set(GGML_VULKAN ON)
endif()

set(GGML_CUDA_OPTIONS "")

if("cuda" IN_LIST FEATURES)
    set(GGML_CUDA ON)
    include("${CMAKE_CURRENT_LIST_DIR}/cuda-toolkit.cmake")
    qvac_ggml_cuda_options(GGML_CUDA_OPTIONS)
endif()

if("opencl" IN_LIST FEATURES)
    set(GGML_OPENCL ON)
endif()

# --- Platform options ---
set(PLATFORM_OPTIONS)

if(VCPKG_TARGET_IS_LINUX AND GGML_CUDA)
    list(APPEND PLATFORM_OPTIONS
        "-DCMAKE_PROJECT_ggml_INCLUDE=${CMAKE_CURRENT_LIST_DIR}/linux-cuda-runtime.cmake"
    )
endif()

if(VCPKG_TARGET_IS_WINDOWS)
    list(APPEND PLATFORM_OPTIONS -DGGML_LTO=ON)
endif()

if(GGML_CUDA)
    # Keep the supported four FlashAttention combinations fixed. This fork's
    # CUDA graphs implementation is llama.cpp-only and is not used by diffusion.
    list(APPEND GGML_CUDA_OPTIONS
        -DGGML_CUDA_FA=ON
        -DGGML_CUDA_FA_ALL_QUANTS=OFF
        -DGGML_CUDA_GRAPHS=OFF)
endif()

# The Linux ARM64 CUDA port targets SM121a. Fetch the same sources as GGML
# before configure because vcpkg runs FetchContent in disconnected mode.
set(GGML_CUDA_H3_FLASH_ATTN OFF)
if(GGML_CUDA AND VCPKG_TARGET_IS_LINUX AND VCPKG_TARGET_ARCHITECTURE STREQUAL "arm64")
    set(GGML_CUDA_H3_FLASH_ATTN ON)
    vcpkg_from_github(
        OUT_SOURCE_PATH SPARK_FLASH_SOURCE_PATH
        REPO Dao-AILab/flash-attention
        REF e2743ab5b3803bb672b16437ba98a3b1d4576c50
        SHA512 ff187c6a6ffe43b7bd646714e6f4c5fcfc2b3896ecf3bc709c67b78d656b101091d093dab0e81dcf66dbc39c39dbfaa4be858ec5bfab8fa6d7c1c9bfeeffa78e
    )
    vcpkg_from_github(
        OUT_SOURCE_PATH SPARK_CUTLASS_SOURCE_PATH
        REPO NVIDIA/cutlass
        REF 0d2b201e8c1c4a03efa6e9c468161916e2334725
        SHA512 2b1bedeed963189dde1c005f11b413de0758543126f8163a5cadbcc1c264723345c14cef4c8d2fe5cea5578d08a5ef0c6ab252cbc4313e179d779f1c0b041fd4
    )
    list(APPEND GGML_CUDA_OPTIONS
        -DGGML_CUDA_H3_FLASH_ATTN=ON
        "-DFETCHCONTENT_SOURCE_DIR_GGML_SPARK_FLASH=${SPARK_FLASH_SOURCE_PATH}"
        "-DFETCHCONTENT_SOURCE_DIR_GGML_SPARK_CUTLASS=${SPARK_CUTLASS_SOURCE_PATH}")
endif()

if(VCPKG_TARGET_IS_IOS)
    list(APPEND PLATFORM_OPTIONS -DGGML_BLAS=OFF -DGGML_ACCELERATE=OFF)
endif()

# --- Android: allow the pinned Vulkan C++ / SPIRV header fetch ---
# The NDK ships only the C Vulkan headers; the 2026-08-11 ggml fetches pinned
# header-only copies of Vulkan-Headers and SPIRV-Headers itself via
# FetchContent (src/ggml-vulkan/CMakeLists.txt, `if (ANDROID)` block). The
# registry vcpkg-cmake sets FETCHCONTENT_FULLY_DISCONNECTED=ON globally, so
# allow the fetch here (same pattern as the qvac-fabric port).
if(VCPKG_TARGET_IS_ANDROID AND "vulkan" IN_LIST FEATURES)
    list(APPEND PLATFORM_OPTIONS -DFETCHCONTENT_FULLY_DISCONNECTED=OFF)
endif()

# Hybrid backend mode for Android, desktop Linux and Windows: GPU backends
# are runtime-loaded modules. The consuming addon carries no libvulkan.so.1 /
# libOpenCL.so / vulkan-1.dll import, so it loads on hosts without any
# graphics stack (the GPU module simply fails to load and ggml falls back to
# CPU).  The CPU backend is statically linked (GGML_CPU_STATIC) so that SD
# can call ggml_set_f32, ggml_backend_cpu_init, etc. directly at link time.
if(VCPKG_TARGET_IS_ANDROID OR VCPKG_TARGET_IS_LINUX OR VCPKG_TARGET_IS_WINDOWS)
    list(APPEND PLATFORM_OPTIONS
        -DGGML_BACKEND_DL=ON
        -DGGML_CPU_STATIC=ON
    )
endif()

# Adreno-specific coopmat workarounds stay Android-only; desktop Vulkan keeps
# coopmat, matching the previous statically-linked desktop builds.
if(VCPKG_TARGET_IS_ANDROID)
    list(APPEND PLATFORM_OPTIONS
        -DGGML_VULKAN_DISABLE_COOPMAT=ON
        -DGGML_VULKAN_DISABLE_COOPMAT2=ON
    )
endif()

# The desktop-Linux triplets build with -stdlib=libc++.  Backend MODULE .so
# files are dlopen'd on end-user machines that may not have libc++ installed
# (e.g. stock ubuntu-24.04), where an unresolved libc++.so.1 NEEDED makes the
# dlopen fail silently and the GPU backend never registers.  Statically link
# the C++ runtime into the modules so they are self-contained. Non-CUDA modules
# match qvac-fabric's DL modules and the consuming addons. The
# module<->addon boundary is the C ggml-backend ABI. Vulkan uses libc++;
# linux-cuda-runtime.cmake gives nvcc and its private GGML core a static
# libstdc++ runtime instead. Android ships libc++_shared via the NDK STL.
if(VCPKG_TARGET_IS_LINUX)
    string(APPEND VCPKG_LINKER_FLAGS " -static-libstdc++")
endif()

# --- Configure & build ---
# Only build Release, matching the release-only consumers in this package
# family.
set(VCPKG_BUILD_TYPE release)

vcpkg_cmake_configure(
    SOURCE_PATH "${SOURCE_PATH}"
    OPTIONS
        -DBUILD_SHARED_LIBS=OFF
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON
        -DGGML_NATIVE=OFF
        -DGGML_CCACHE=OFF
        -DGGML_OPENMP=OFF
        -DGGML_LLAMAFILE=OFF
        -DGGML_BUILD_TESTS=OFF
        -DGGML_BUILD_EXAMPLES=OFF
        -DGGML_METAL=${GGML_METAL}
        -DGGML_VULKAN=${GGML_VULKAN}
        -DGGML_CUDA=${GGML_CUDA}
        -DGGML_OPENCL=${GGML_OPENCL}
        -DGGML_MAX_NAME=160  # match the 2026-11-01 engine and all consumers
        ${GGML_CUDA_OPTIONS}
        ${PLATFORM_OPTIONS}
)

vcpkg_cmake_install()

# Keep runtime modules in lib/, matching qvac-fabric's package layout.
# Windows CMake exports still reference bin/, so retain that installed copy.
if(VCPKG_TARGET_IS_ANDROID OR VCPKG_TARGET_IS_LINUX OR VCPKG_TARGET_IS_WINDOWS)
    set(backend_prefix "${VCPKG_TARGET_SHARED_LIBRARY_PREFIX}")
    set(backend_suffix "${VCPKG_TARGET_SHARED_LIBRARY_SUFFIX}")
    file(GLOB _backend_modules
        "${CURRENT_BUILDTREES_DIR}/${TARGET_TRIPLET}-rel/bin/${backend_prefix}qvac-diffusion-ggml-*${backend_suffix}"
        "${CURRENT_BUILDTREES_DIR}/${TARGET_TRIPLET}-rel/bin/Release/${backend_prefix}qvac-diffusion-ggml-*${backend_suffix}")
    if(_backend_modules)
        file(INSTALL ${_backend_modules} DESTINATION "${CURRENT_PACKAGES_DIR}/lib")
    endif()
endif()

if(VCPKG_TARGET_IS_WINDOWS)
    # These DLLs are plugins loaded at runtime, not shared dependencies of
    # the static core, and MODULE targets do not produce import libraries.
    set(VCPKG_POLICY_DLLS_IN_STATIC_LIBRARY enabled)
    set(VCPKG_POLICY_DLLS_WITHOUT_LIBS enabled)
    set(VCPKG_POLICY_ALLOW_DLLS_IN_LIB enabled)
endif()

# A missing CUDA module must never populate the CUDA feature's cache entry.
if(GGML_CUDA)
    set(cuda_module "${CURRENT_PACKAGES_DIR}/lib/${VCPKG_TARGET_SHARED_LIBRARY_PREFIX}qvac-diffusion-ggml-cuda${VCPKG_TARGET_SHARED_LIBRARY_SUFFIX}")
    if(NOT EXISTS "${cuda_module}")
        message(FATAL_ERROR "ggml: expected CUDA module was not installed at ${cuda_module}")
    endif()
endif()

# Check the installed payload, including weak imports: -z defs alone does
# not catch a missing __cxa_pure_virtual from the private CUDA runtime.
if(VCPKG_TARGET_IS_LINUX AND (GGML_CUDA OR GGML_VULKAN OR GGML_OPENCL))
    include("${CMAKE_CURRENT_LIST_DIR}/qvac-check-cxx-runtime.cmake")
    file(GLOB QVAC_MODULES "${CURRENT_PACKAGES_DIR}/lib/libqvac-diffusion-ggml-*.so")
    qvac_check_cxx_runtime(${QVAC_MODULES})
endif()

# Fix up the CMake package config installed by ggml's own build system.
vcpkg_cmake_config_fixup(PACKAGE_NAME ggml CONFIG_PATH share/ggml)

# ggml installs a .pc to share/pkgconfig; move it to lib/pkgconfig and fix
# absolute paths so vcpkg's post-build checks pass.
if(EXISTS "${CURRENT_PACKAGES_DIR}/share/pkgconfig/ggml.pc")
    file(MAKE_DIRECTORY "${CURRENT_PACKAGES_DIR}/lib/pkgconfig")
    file(RENAME "${CURRENT_PACKAGES_DIR}/share/pkgconfig/ggml.pc"
                "${CURRENT_PACKAGES_DIR}/lib/pkgconfig/ggml.pc")
endif()
if(EXISTS "${CURRENT_PACKAGES_DIR}/debug/share/pkgconfig/ggml.pc")
    file(MAKE_DIRECTORY "${CURRENT_PACKAGES_DIR}/debug/lib/pkgconfig")
    file(RENAME "${CURRENT_PACKAGES_DIR}/debug/share/pkgconfig/ggml.pc"
                "${CURRENT_PACKAGES_DIR}/debug/lib/pkgconfig/ggml.pc")
endif()
file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/share/pkgconfig"
                    "${CURRENT_PACKAGES_DIR}/debug/share/pkgconfig")
vcpkg_fixup_pkgconfig()

file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/debug/include")
file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/debug/share")

# DL backends are only built for release; debug build produces fewer binaries.
set(VCPKG_POLICY_MISMATCHED_NUMBER_OF_BINARIES enabled)

file(INSTALL "${CMAKE_CURRENT_LIST_DIR}/usage" DESTINATION "${CURRENT_PACKAGES_DIR}/share/${PORT}")
set(license_files "${CMAKE_CURRENT_LIST_DIR}/LICENSE")
if(GGML_CUDA_H3_FLASH_ATTN)
    foreach(notice IN ITEMS flash-attention.txt cutlass-spark.txt)
        set(installed_notice "${CURRENT_PACKAGES_DIR}/share/licenses/ggml/${notice}")
        if(NOT EXISTS "${installed_notice}")
            message(FATAL_ERROR "ggml: the Spark CUDA module is missing ${notice}")
        endif()
        file(SIZE "${installed_notice}" notice_size)
        if(notice_size EQUAL 0)
            message(FATAL_ERROR "ggml: ${notice} is empty")
        endif()
        set(package_notice "${CURRENT_PACKAGES_DIR}/share/${PORT}/${notice}")
        file(RENAME "${installed_notice}" "${package_notice}")
        list(APPEND license_files "${package_notice}")
    endforeach()
endif()
vcpkg_install_copyright(FILE_LIST ${license_files})
