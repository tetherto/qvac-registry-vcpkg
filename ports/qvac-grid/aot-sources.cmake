# Fetch AOT inputs during vcpkg's download phase, before configure is offline.
# Pins and patch lists come from the selected Grid source's
# cmake/QvacGridDependencies.cmake, which portfile.cmake has already included.
# Every per-target build receives the same trees; each uses the ones its
# target needs (cmake/QvacGridAotKernels.cmake).

macro(grid_aot_source name repository revision sha512)
  # Upstream names an explicit patch list for some projects (for example
  # flashattention uses patches/sgl_fa3); otherwise it applies patches/<name>.
  if(DEFINED QVAC_GRID_PATCH_FILES_${name})
    set(_patches ${QVAC_GRID_PATCH_FILES_${name}})
  else()
    file(GLOB _patches "${SOURCE_PATH}/patches/${name}/*.patch")
  endif()
  list(SORT _patches)
  vcpkg_from_github(
    OUT_SOURCE_PATH _aot_source
    REPO ${repository}
    REF ${revision}
    SHA512 ${sha512}
    PATCHES ${_patches})
  list(APPEND _grid_options "-DQVAC_GRID_SOURCE_DIR_${name}=${_aot_source}")
endmacro()

grid_aot_source(flashinfer flashinfer-ai/flashinfer
  ${QVAC_GRID_DEP_FLASHINFER_SRC_COMMIT}
  6b2f95155a084dd0a9e29d29f2896d3024df8b96f241bf262bbe760c6417352f8537a50023af4b85e7f8bfc6f30d2e70f77d4e01dbcf8780c551ce681200a817)

# Only packages that ship common_ops need its separate CUTLASS release.
set(_needs_common_ops OFF)
foreach(_target IN LISTS _grid_targets)
  file(GLOB _templates "${SOURCE_PATH}/kernels/packages/${_target}/*/manifest.json")
  foreach(_template IN LISTS _templates)
    file(READ "${_template}" _manifest)
    string(FIND "${_manifest}" "libsgl_kernel_common_ops_${_target}a.so" _common_ops)
    if(NOT _common_ops EQUAL -1)
      set(_needs_common_ops ON)
    endif()
  endforeach()
endforeach()
if(_needs_common_ops)
  vcpkg_from_github(
    OUT_SOURCE_PATH _cutlass_source
    REPO NVIDIA/cutlass
    REF v${QVAC_GRID_DEP_CUTLASS_VERSION}
    SHA512 7125941c306796ca51e57e8555e37e940111f36d98a7b0f677aa83b6ce90fd34804ccd56398c68f23f1efdbcca3b79f0cec2bc97f2f37e82792c7cf7ebc0ef9b)
  string(REPLACE "." "_" _cutlass_version "${QVAC_GRID_DEP_CUTLASS_VERSION}")
  list(APPEND _grid_options "-DFETCHCONTENT_SOURCE_DIR_CUTLASS_${_cutlass_version}=${_cutlass_source}")
endif()

# FlashMLA builds for SM90a and SM103a.
if("sm90" IN_LIST _grid_targets OR "sm103" IN_LIST _grid_targets)
  grid_aot_source(flashmla sgl-project/FlashMLA
    ${QVAC_GRID_DEP_FLASHMLA_COMMIT}
    49e900fdde3bf8e11a679d29374bd039e76db97cff7cc4db67e46d22125fd3e44a4cfe9d40c5c187d82db9cc06c441c2078cade8bfb4a89e6ba1f0350a640d35)
  grid_aot_source(flashmla_cutlass NVIDIA/cutlass
    ${QVAC_GRID_DEP_FLASHMLA_CUTLASS_COMMIT}
    ec8e5bb4aa3dc15257f5098cb4ef7bfd9dc2e01e886e024fb85300811ed58f2f1741dc15e5035d9aa4cb90cb57e12af8a225b8ff0327787d607f52f39bb9f4a6)
endif()

# FA3 is SM90a only.
if("sm90" IN_LIST _grid_targets)
  grid_aot_source(flashattention ${QVAC_GRID_DEP_FLASHATTENTION_REPOSITORY}
    ${QVAC_GRID_DEP_FLASHATTENTION_COMMIT}
    79a771d9a99b01652ff973ead784fabd1c8cee2e605cdb2b9f2f96ff9430887157a95a9b29e11843cf03ac22eaceb0283ff14dc229aa4ae5ee760f4a75a0c0b1)
endif()
