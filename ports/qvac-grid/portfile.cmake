# Port for QVAC Grid (tetherto/qvac-grid).
#
# Builds the server and worker. Kernel packages may be built separately and
# supplied via QVAC_GRID_PACKAGE_DIR.
#
# CUDA, LibTorch, NCCL, TVM-FFI and the other development libraries are
# located by upstream CMake on the host. Official LibTorch uses libstdc++;
# do not build this port with the monorepo libc++ triplets.

set(VCPKG_BUILD_TYPE release)
# Grid manifests authenticate kernel bytes. vcpkg's automatic patchelf pass
# would invalidate their hashes after install. Upstream installs the server
# and worker with $ORIGIN/../lib; host dependencies use the runtime environment.
set(VCPKG_FIXUP_ELF_RPATH OFF)
set(VCPKG_POLICY_EMPTY_INCLUDE_FOLDER enabled)
set(VCPKG_POLICY_MISMATCHED_NUMBER_OF_BINARIES enabled)
set(VCPKG_POLICY_ALLOW_EXES_IN_BIN enabled)
set(VCPKG_POLICY_SKIP_ABSOLUTE_PATHS_CHECK enabled)

foreach(_required IN ITEMS QVAC_GRID_TVM_FFI_ROOT QVAC_GRID_CUDA_ARCH)
  if(NOT DEFINED ENV{${_required}} OR "$ENV{${_required}}" STREQUAL "")
    message(FATAL_ERROR
      "qvac-grid requires ${_required} so the port can build qvac_grid_server")
  endif()
endforeach()

if(DEFINED ENV{QVAC_GRID_BUILD_AOT_KERNELS}
   AND "$ENV{QVAC_GRID_BUILD_AOT_KERNELS}" MATCHES "^(1|ON|TRUE|YES)$")
  foreach(_required IN ITEMS QVAC_GRID_FLASHINFER_ROOT)
    if(NOT DEFINED ENV{${_required}} OR "$ENV{${_required}}" STREQUAL "")
      message(FATAL_ERROR
        "qvac-grid requires ${_required} when QVAC_GRID_BUILD_AOT_KERNELS is enabled")
    endif()
  endforeach()
endif()

if((NOT DEFINED ENV{Torch_DIR} OR "$ENV{Torch_DIR}" STREQUAL "")
   AND (NOT DEFINED ENV{CMAKE_PREFIX_PATH} OR "$ENV{CMAKE_PREFIX_PATH}" STREQUAL ""))
  message(FATAL_ERROR
    "qvac-grid requires Torch_DIR or CMAKE_PREFIX_PATH pointing at LibTorch")
endif()

set(_grid_revision da31d709674575b8644a9281ec4b5a70a1e75c3d)
vcpkg_from_github(
  OUT_SOURCE_PATH SOURCE_PATH
  REPO tetherto/qvac-grid
  REF ${_grid_revision}
  SHA512 8fe69bd511eeebb3f40a38ee8b95b7a3bbc1b65459fbb53cbb97fc8a300a367e5007d14bbec59d4a50f5538f3bbdbcc854f09f53835a1995742298f7fed138b7
  HEAD_REF main
)

# Upstream records every source pin and patch list in this file; read it so
# the prepared trees below match what its own configure would fetch.
include("${SOURCE_PATH}/cmake/QvacGridDependencies.cmake")

# vcpkg disables FetchContent downloads during configure. Fetch and apply the
# exact upstream patch set up front, then provide the prepared source tree.
# Grid lists the SGLang patches it applies; older revisions applied them all.
if(DEFINED QVAC_GRID_PATCH_FILES_sglang)
  set(_upstream_patches ${QVAC_GRID_PATCH_FILES_sglang})
else()
  file(GLOB _upstream_patches "${SOURCE_PATH}/patches/sglang/*.patch")
endif()
list(SORT _upstream_patches)
vcpkg_from_github(
  OUT_SOURCE_PATH UPSTREAM_SGLANG_SOURCE
  REPO sgl-project/sglang
  REF ${QVAC_GRID_DEP_SGLANG_COMMIT}
  SHA512 43a7f6d8c9342e6489a09a23c1c9d7e64003242b7ef9364da7058c99b6e9fb0d002abe27dcb57529a8464d3adb2bb37493d5a0d52466ee86591400e4e353a8e1
  PATCHES ${_upstream_patches}
)

# Grid compiles the standalone Jinja engine from this pinned source and
# applies its Jinja patches during configure.
vcpkg_from_github(
  OUT_SOURCE_PATH JINJA_SOURCE
  REPO ggml-org/llama.cpp
  REF 2fb989b9e79bf4da8159855e24892c8f4c20300f
  SHA512 daf09dd24e768ab3faf66da2227ff608f04817fa107b11445e01790368ac0d0ac0b468bcc266f93259390e0dbba232e3a3741834a0e6f162ebee16e055367b71
)

# Multimodal request identity hashes with BLAKE3 (CMakeLists.txt).
vcpkg_from_github(
  OUT_SOURCE_PATH BLAKE3_SOURCE
  REPO BLAKE3-team/BLAKE3
  REF 1.8.2
  SHA512 5832d15373a0ec224e3c8dc86e1540e9246efbdf8db88fc2cce8924552f632532d9b74eeb15e1d31e3f13676656b5230d009151b4c57eb9d84224a9e385ba839
)

set(_grid_options "")
macro(grid_option env_name)
  if(DEFINED ENV{${env_name}} AND NOT "$ENV{${env_name}}" STREQUAL "")
    list(APPEND _grid_options "-D${env_name}=$ENV{${env_name}}")
  endif()
endmacro()

grid_option(Torch_DIR)
grid_option(QVAC_GRID_CUDA_ROOT)
grid_option(QVAC_GRID_NCCL_ROOT)
grid_option(QVAC_GRID_ZMQ_ROOT)
grid_option(QVAC_GRID_MSGPACK_ROOT)
grid_option(QVAC_GRID_XGRAMMAR_ROOT)
grid_option(QVAC_GRID_TVM_FFI_ROOT)
grid_option(QVAC_GRID_FLASHINFER_ROOT)
grid_option(QVAC_GRID_DEEP_GEMM_ROOT)
grid_option(QVAC_GRID_CUDA_ARCH)
grid_option(QVAC_GRID_PACKAGE_DIR)
grid_option(QVAC_GRID_BUILD_AOT_KERNELS)
grid_option(QVAC_GRID_DEP_MIRROR)
grid_option(QVAC_GRID_TORCHCODEC_CORE_LIBRARY)
grid_option(QVAC_GRID_FFMPEG_ROOT)

# Optional native video decoding (cmake/QvacGridVideoDecoder.cmake) builds
# only when an installed torchcodec core library is supplied.
if(DEFINED ENV{QVAC_GRID_TORCHCODEC_CORE_LIBRARY}
   AND NOT "$ENV{QVAC_GRID_TORCHCODEC_CORE_LIBRARY}" STREQUAL "")
  vcpkg_from_github(
    OUT_SOURCE_PATH TORCHCODEC_SOURCE
    REPO pytorch/torchcodec
    REF v0.17.0
    SHA512 27d50438972ba4da6b60d0e1b9362a4d772b2ed10ecb4772ee86e2f86eb2e3c0c8f95a9caf2ef4c8638ce827de83d85798b73e24c8ba380527acf5fb887579d0
  )
  list(APPEND _grid_options "-DFETCHCONTENT_SOURCE_DIR_TORCHCODEC=${TORCHCODEC_SOURCE}")
endif()

if(DEFINED ENV{QVAC_GRID_BUILD_AOT_KERNELS}
   AND "$ENV{QVAC_GRID_BUILD_AOT_KERNELS}" MATCHES "^(1|ON|TRUE|YES)$")
  include("${CMAKE_CURRENT_LIST_DIR}/aot-sources.cmake")
endif()

# Evaluate metadata generation at the end of upstream configure, where the
# actual non-cache sidecar defaults and selected Python interpreter are known.
string(CONFIGURE [=[
include("@CMAKE_CURRENT_LIST_DIR@/runtime-requirements.cmake")
qvac_grid_runtime_requirements("${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_BINARY_DIR}/runtime-requirements.json"
  "@VCPKG_TARGET_ARCHITECTURE@" "@_grid_revision@")
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/runtime-requirements.json"
  DESTINATION share/qvac-grid)
]=] _runtime_configure @ONLY)
file(APPEND "${SOURCE_PATH}/CMakeLists.txt" "\n${_runtime_configure}")

vcpkg_cmake_configure(
  SOURCE_PATH "${SOURCE_PATH}"
  OPTIONS
    ${_grid_options}
    -DQVAC_GRID_BUILD_TESTS=OFF
    "-DQVAC_GRID_SOURCE_DIR_sglang=${UPSTREAM_SGLANG_SOURCE}"
    "-DFETCHCONTENT_SOURCE_DIR_JINJA=${JINJA_SOURCE}"
    "-DFETCHCONTENT_SOURCE_DIR_BLAKE3=${BLAKE3_SOURCE}"
)

vcpkg_cmake_install()

if(NOT EXISTS "${CURRENT_PACKAGES_DIR}/bin/qvac_grid_server"
   OR NOT EXISTS "${CURRENT_PACKAGES_DIR}/bin/qvac_grid_rank_worker")
  message(FATAL_ERROR
    "qvac-grid did not install qvac_grid_server and qvac_grid_rank_worker")
endif()

file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/debug")

file(INSTALL "${CMAKE_CURRENT_LIST_DIR}/usage"
  DESTINATION "${CURRENT_PACKAGES_DIR}/share/${PORT}")
vcpkg_install_copyright(FILE_LIST "${SOURCE_PATH}/LICENSE" "${SOURCE_PATH}/NOTICE")

file(INSTALL "${CMAKE_CURRENT_LIST_DIR}/runtime-check.mjs"
  DESTINATION "${CURRENT_PACKAGES_DIR}/share/qvac-grid")

file(INSTALL "${CMAKE_CURRENT_LIST_DIR}/distribution/"
  DESTINATION "${CURRENT_PACKAGES_DIR}/share/qvac-grid/distribution")
file(READ "${CURRENT_PACKAGES_DIR}/share/qvac-grid/runtime-requirements.json" _runtime_requirements)
string(JSON _runtime_python GET "${_runtime_requirements}" defaults python)
vcpkg_execute_required_process(
  COMMAND "${_runtime_python}" "${CMAKE_CURRENT_LIST_DIR}/redistribution.py"
    --source "${SOURCE_PATH}" --dist "${CURRENT_PACKAGES_DIR}"
    --supplement "${CMAKE_CURRENT_LIST_DIR}/distribution"
  WORKING_DIRECTORY "${SOURCE_PATH}"
  LOGNAME redistribution)
