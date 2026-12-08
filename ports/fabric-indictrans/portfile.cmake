vcpkg_check_linkage(ONLY_STATIC_LIBRARY)

vcpkg_from_github(
  OUT_SOURCE_PATH SOURCE_PATH
  REPO tetherto/qvac-fabric-llm.cpp
  REF 6764e487e824a5c9779a079cf10be6902a16233b
  SHA512 fca94b28ccbb6b4df6319371c81ab55b15e3b42e0f91c47291a4ca599d03faf92d68622a4de8a7e705725376f984b98b38efb75997d74be67ab0c9c216962f10
)

vcpkg_check_features(OUT_FEATURE_OPTIONS FEATURE_OPTIONS FEATURES
  opencl TRANSLATION_INDICTRANS_USE_OPENCL
  test-hooks FABRIC_INDICTRANS_TEST_HOOKS)

vcpkg_cmake_configure(SOURCE_PATH "${CMAKE_CURRENT_LIST_DIR}" OPTIONS
  "-DFABRIC_SOURCE_DIR=${SOURCE_PATH}"
  ${FEATURE_OPTIONS})
vcpkg_cmake_install()
vcpkg_cmake_config_fixup()
vcpkg_copy_pdbs()

file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/debug/include" "${CURRENT_PACKAGES_DIR}/debug/share")
vcpkg_install_copyright(FILE_LIST "${SOURCE_PATH}/LICENSE")
