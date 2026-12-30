if(TARGET sentencepiece::sentencepiece)
  return()
endif()

find_package(sentencepiece CONFIG QUIET)
if(TARGET sentencepiece::sentencepiece)
  return()
endif()

if(WIN32)
  find_path(FABRIC_SPM_INCLUDE_DIR NAMES sentencepiece_processor.h REQUIRED)
  find_library(FABRIC_SPM_LIBRARY NAMES sentencepiece REQUIRED)
  add_library(sentencepiece::sentencepiece UNKNOWN IMPORTED)
  set_target_properties(sentencepiece::sentencepiece PROPERTIES
    IMPORTED_LOCATION "${FABRIC_SPM_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${FABRIC_SPM_INCLUDE_DIR}")
else()
  find_package(PkgConfig REQUIRED)
  pkg_check_modules(FABRIC_SPM REQUIRED IMPORTED_TARGET sentencepiece)
  add_library(sentencepiece::sentencepiece INTERFACE IMPORTED)
  target_link_libraries(sentencepiece::sentencepiece INTERFACE PkgConfig::FABRIC_SPM)
endif()
