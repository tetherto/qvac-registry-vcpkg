# Port for QVAC Grid (tetherto/qvac-grid).
#
# Builds the server and rank worker, and the AOT kernel packages of every
# selected GPU target feature (sm90, sm103, sm120, sm121). Grid configures one
# target per build, so the port builds Grid once per target into the same
# package: each build adds lib/qvac-grid/<target>, and the server serves the
# target of the device it runs on. Features are part of the package ABI, so
# a binary cache never returns a build for other GPUs.
#
# CUDA, LibTorch, NCCL, TVM-FFI and the other development libraries are
# located by upstream CMake on the host. Official LibTorch uses libstdc++;
# do not build this port with the monorepo libc++ triplets. See usage for the
# environment variables the port reads and how to track them in a triplet.

set(VCPKG_BUILD_TYPE release)
# Grid manifests authenticate kernel bytes. vcpkg's automatic patchelf pass
# would invalidate their hashes after install. Upstream installs the server
# and worker with $ORIGIN/../lib; host dependencies use the runtime environment.
set(VCPKG_FIXUP_ELF_RPATH OFF)
set(VCPKG_POLICY_EMPTY_INCLUDE_FOLDER enabled)
set(VCPKG_POLICY_MISMATCHED_NUMBER_OF_BINARIES enabled)
set(VCPKG_POLICY_ALLOW_EXES_IN_BIN enabled)
set(VCPKG_POLICY_SKIP_ABSOLUTE_PATHS_CHECK enabled)

set(_grid_targets "")
foreach(_target IN ITEMS sm90 sm103 sm120 sm121)
  if(_target IN_LIST FEATURES)
    list(APPEND _grid_targets ${_target})
  endif()
endforeach()
if(NOT _grid_targets)
  message(FATAL_ERROR
    "qvac-grid needs at least one GPU target feature (sm90, sm103, sm120 or "
    "sm121): a server without kernel packages cannot run inference")
endif()

foreach(_required IN ITEMS QVAC_GRID_TVM_FFI_ROOT QVAC_GRID_FLASHINFER_ROOT)
  if(NOT DEFINED ENV{${_required}} OR "$ENV{${_required}}" STREQUAL "")
    message(FATAL_ERROR
      "qvac-grid requires ${_required} to build the server and its kernel packages")
  endif()
endforeach()

if((NOT DEFINED ENV{Torch_DIR} OR "$ENV{Torch_DIR}" STREQUAL "")
   AND (NOT DEFINED ENV{CMAKE_PREFIX_PATH} OR "$ENV{CMAKE_PREFIX_PATH}" STREQUAL ""))
  message(FATAL_ERROR
    "qvac-grid requires Torch_DIR or CMAKE_PREFIX_PATH pointing at LibTorch")
endif()

set(_grid_revision 0ec9c544bb37238968d71713b8938c929a8e0a13)
vcpkg_from_github(
  OUT_SOURCE_PATH SOURCE_PATH
  REPO tetherto/qvac-grid
  REF ${_grid_revision}
  SHA512 e3358324229aec514382ebda8a3d17e63493e2f241a856f392862964c66d5c355de06410982b2e8d0ce2d07bfc0cde35a7b8eb66ecdebfcaa005af651fefa10b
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

# Grid pins the Jinja engine (llama.cpp) and BLAKE3 in CMakeLists.txt, not in
# QvacGridDependencies.cmake. A tree passed through FETCHCONTENT_SOURCE_DIR_*
# skips Grid's own hash check, so fail if a Grid bump changed either pin.
set(_jinja_revision 2fb989b9e79bf4da8159855e24892c8f4c20300f)
set(_blake3_version 1.8.2)
file(READ "${SOURCE_PATH}/CMakeLists.txt" _grid_cmake)
foreach(_pin IN ITEMS "jinja \"${_jinja_revision}\"" "blake3 \"${_blake3_version}\"")
  string(FIND "${_grid_cmake}" "qvac_grid_fetch_release(${_pin}" _found)
  if(_found EQUAL -1)
    message(FATAL_ERROR
      "Grid no longer pins qvac_grid_fetch_release(${_pin}); update the port's source")
  endif()
endforeach()

# Grid compiles the standalone Jinja engine from this pinned source and
# applies its Jinja patches during configure.
vcpkg_from_github(
  OUT_SOURCE_PATH JINJA_SOURCE
  REPO ggml-org/llama.cpp
  REF ${_jinja_revision}
  SHA512 daf09dd24e768ab3faf66da2227ff608f04817fa107b11445e01790368ac0d0ac0b468bcc266f93259390e0dbba232e3a3741834a0e6f162ebee16e055367b71
)

# Multimodal request identity hashes with BLAKE3.
vcpkg_from_github(
  OUT_SOURCE_PATH BLAKE3_SOURCE
  REPO BLAKE3-team/BLAKE3
  REF ${_blake3_version}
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
# nvcc --threads of each kernel sub-build translation unit (Grid default 8).
# Lower it with VCPKG_MAX_CONCURRENCY to bound peak build memory.
grid_option(QVAC_GRID_KERNEL_COMPILE_THREADS)

include("${CMAKE_CURRENT_LIST_DIR}/aot-sources.cmake")

# Evaluate metadata generation at the end of upstream configure, where the
# actual non-cache sidecar defaults and selected Python interpreter are known.
# Every per-target build writes the same file, listing all targets.
string(REPLACE "sm" "" _grid_cuda_archs "${_grid_targets}")
list(TRANSFORM _grid_cuda_archs APPEND "a")
string(CONFIGURE [=[
include("@CMAKE_CURRENT_LIST_DIR@/runtime-requirements.cmake")
qvac_grid_runtime_requirements("${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_BINARY_DIR}/runtime-requirements.json"
  "@VCPKG_TARGET_ARCHITECTURE@" "@_grid_revision@" "@_grid_cuda_archs@")
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/runtime-requirements.json"
  DESTINATION share/qvac-grid)
]=] _runtime_configure @ONLY)
file(APPEND "${SOURCE_PATH}/CMakeLists.txt" "\n${_runtime_configure}")

# One build per target. Each installs the same server, worker and shared
# files, and its own lib/qvac-grid/<target>.
foreach(_cuda_arch IN LISTS _grid_cuda_archs)
  string(REGEX REPLACE "^([0-9]+)([0-9])a$" "\\1.\\2a" _torch_arch "${_cuda_arch}")
  set(ENV{TORCH_CUDA_ARCH_LIST} "${_torch_arch}")
  vcpkg_cmake_configure(
    SOURCE_PATH "${SOURCE_PATH}"
    LOGFILE_BASE "config-sm${_cuda_arch}"
    OPTIONS
      ${_grid_options}
      -DQVAC_GRID_BUILD_TESTS=OFF
      -DQVAC_GRID_BUILD_AOT_KERNELS=ON
      "-DQVAC_GRID_CUDA_ARCH=${_cuda_arch}"
      "-DQVAC_GRID_SOURCE_DIR_sglang=${UPSTREAM_SGLANG_SOURCE}"
      "-DFETCHCONTENT_SOURCE_DIR_JINJA=${JINJA_SOURCE}"
      "-DFETCHCONTENT_SOURCE_DIR_BLAKE3=${BLAKE3_SOURCE}"
    MAYBE_UNUSED_VARIABLES
      QVAC_GRID_SOURCE_DIR_flashmla
      QVAC_GRID_SOURCE_DIR_flashmla_cutlass
      QVAC_GRID_SOURCE_DIR_flashattention
  )
  vcpkg_cmake_build(TARGET install LOGFILE_BASE "install-sm${_cuda_arch}")
endforeach()

foreach(_tool IN ITEMS qvac_grid_server qvac_grid_rank_worker)
  if(NOT EXISTS "${CURRENT_PACKAGES_DIR}/bin/${_tool}")
    message(FATAL_ERROR "qvac-grid did not install ${_tool}")
  endif()
endforeach()
foreach(_target IN LISTS _grid_targets)
  file(GLOB _manifests "${CURRENT_PACKAGES_DIR}/lib/qvac-grid/${_target}/*/manifest.json")
  if(NOT _manifests)
    message(FATAL_ERROR "qvac-grid installed no ${_target} kernel package")
  endif()
endforeach()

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
