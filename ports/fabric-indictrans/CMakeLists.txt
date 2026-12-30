cmake_minimum_required(VERSION 3.25)
project(fabric-indictrans LANGUAGES C CXX)

include(GNUInstallDirs)
include(CMakePackageConfigHelpers)
find_package(ggml CONFIG REQUIRED)
include(fabric-indictrans-sentencepiece.cmake)

add_library(ggml ALIAS ggml::ggml)
file(TO_CMAKE_PATH "${FABRIC_SOURCE_DIR}/engines/translation/indictrans" engine_dir)
add_subdirectory("${engine_dir}" engine)

option(FABRIC_INDICTRANS_TEST_HOOKS "Enable the addon test thread cap" OFF)
if(FABRIC_INDICTRANS_TEST_HOOKS)
  target_compile_definitions(fabric-indictrans PUBLIC QVAC_TRANSLATION_NMTCPP_TESTING)
endif()

set_target_properties(fabric-indictrans PROPERTIES
  INTERFACE_INCLUDE_DIRECTORIES "$<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}>"
  CXX_VISIBILITY_PRESET hidden
  VISIBILITY_INLINES_HIDDEN ON)

set(package_dir "${CMAKE_INSTALL_DATAROOTDIR}/fabric-indictrans")
install(TARGETS fabric-indictrans EXPORT fabric-indictrans-targets
  ARCHIVE DESTINATION "${CMAKE_INSTALL_LIBDIR}")
install(DIRECTORY "${engine_dir}/" DESTINATION "${CMAKE_INSTALL_INCLUDEDIR}/fabric-indictrans"
  FILES_MATCHING PATTERN "*.hpp")
install(EXPORT fabric-indictrans-targets NAMESPACE fabric-indictrans:: DESTINATION "${package_dir}")

configure_package_config_file(fabric-indictrans-config.cmake.in
  "${CMAKE_CURRENT_BINARY_DIR}/fabric-indictrans-config.cmake" INSTALL_DESTINATION "${package_dir}")
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/fabric-indictrans-config.cmake"
  fabric-indictrans-sentencepiece.cmake DESTINATION "${package_dir}")
