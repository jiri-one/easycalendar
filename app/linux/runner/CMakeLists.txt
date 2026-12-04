cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "reminder_surface.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

apply_standard_settings(${BINARY_NAME})

add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

option(EASYCALENDAR_LAYER_SHELL "Use gtk-layer-shell when available" ON)
if(EASYCALENDAR_LAYER_SHELL)
  pkg_check_modules(LAYER_SHELL QUIET IMPORTED_TARGET gtk-layer-shell-0>=0.10.1)
  if(LAYER_SHELL_FOUND)
    target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::LAYER_SHELL)
    target_compile_definitions(${BINARY_NAME} PRIVATE HAVE_GTK_LAYER_SHELL)
  endif()
endif()

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
