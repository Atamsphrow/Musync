# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(musync LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "musync")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# permission_handler_windows still uses C++/WinRT's experimental coroutines,
# an error by default since Visual Studio 2026.
add_definitions(-D_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Installs libraries of Microsoft's (MIT licence) from the Python package they
# come in: its LIBRARIES beside the program, its LICENSES under NAME.
function(install_from_package NAME)
  cmake_parse_arguments(PARSE_ARGV 1 ARG "" "URL;SHA256" "LIBRARIES;LICENSES")
  set(DIRECTORY "${CMAKE_BINARY_DIR}/${NAME}")
  set(FILES ${ARG_LIBRARIES} ${ARG_LICENSES})
  list(TRANSFORM FILES PREPEND "${DIRECTORY}/" OUTPUT_VARIABLE PATHS)
  foreach(PATH IN LISTS PATHS)
    if(NOT EXISTS "${PATH}")
      message(STATUS "Downloading ${NAME}")
      file(DOWNLOAD "${ARG_URL}" "${DIRECTORY}/package.zip"
        EXPECTED_HASH SHA256=${ARG_SHA256})
      file(ARCHIVE_EXTRACT INPUT "${DIRECTORY}/package.zip"
        DESTINATION "${DIRECTORY}" PATTERNS ${FILES})
      break()
    endif()
  endforeach()
  list(TRANSFORM ARG_LIBRARIES PREPEND "${DIRECTORY}/")
  list(TRANSFORM ARG_LICENSES PREPEND "${DIRECTORY}/")
  install(FILES ${ARG_LIBRARIES}
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
  install(FILES ${ARG_LICENSES}
    DESTINATION "${CMAKE_INSTALL_PREFIX}/licenses/${NAME}"
    COMPONENT Runtime)
endfunction()

# ONNX Runtime, which takes the voice out of a song: see
# lib/features/karaoke/engine/onnx_runtime.dart. Taken from the smallest
# package with Microsoft's own build of it: the one for C++ weighs 184 MB.
install_from_package(onnxruntime
  URL "https://files.pythonhosted.org/packages/6f/ee/a776ccc71ba54de3739c20c7c815d9695c55db1d08e2b3c621452676c23f/onnxruntime-1.32.0-cp313-cp313-win_amd64.whl"
  SHA256 c7f9aa98036ba2a47aa041a4a8c6d0a1f7bfe1bde44c131dcd15ce334f2f148d
  LIBRARIES "onnxruntime/capi/onnxruntime.dll"
  LICENSES "onnxruntime/LICENSE" "onnxruntime/ThirdPartyNotices.txt")

# What it takes to do so on a graphics card of any make, with Direct3D 12.
# Not 0.6.0: when Windows is in developer mode, it wants a preview of Direct3D
# in a folder of its own, and without it ends the whole program.
install_from_package(onnxruntime-webgpu
  URL "https://files.pythonhosted.org/packages/7e/36/9935a5b7851099da3da81d9e04f3021bcc61a5a1039e6c098cf08e5c6607/onnxruntime_ep_webgpu-0.5.0-py3-none-win_amd64.whl"
  SHA256 713b94e7b4ce5979a356e19b926ecba2c0d4ba24f857ef4bbb11c75c37cc5b61
  LIBRARIES "onnxruntime_ep_webgpu/onnxruntime_providers_webgpu.dll"
    "onnxruntime_ep_webgpu/dxcompiler.dll"
  LICENSES "onnxruntime_ep_webgpu-0.5.0.dist-info/licenses/LICENSE"
    "onnxruntime_ep_webgpu-0.5.0.dist-info/licenses/ThirdPartyNotices.txt")

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
