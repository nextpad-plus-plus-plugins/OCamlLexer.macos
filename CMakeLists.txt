cmake_minimum_required(VERSION 3.20)
project(OCamlLexer VERSION 1.0.0 LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0")
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64")
if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

# Host plugin interface + Scintilla/Lexilla headers (read-only; NO host
# changes). The ILexer5 the factory returns crosses the dylib boundary into
# the host's NppExternalLexerManager.
set(NPP_MACOS_DIR      "${CMAKE_SOURCE_DIR}/../../notepad-plus-plus-macos")
set(NPP_PLUGIN_INCLUDE "${NPP_MACOS_DIR}/src")
set(SCINTILLA_INCLUDE  "${NPP_MACOS_DIR}/scintilla/include")
set(LEXILLA_INCLUDE    "${NPP_MACOS_DIR}/lexilla/include")

add_library(OCamlLexer SHARED
    src/ocaml_ilexer.cpp
    src/OCamlLexerPlugin.mm
)
target_include_directories(OCamlLexer PRIVATE
    src ${NPP_PLUGIN_INCLUDE} ${SCINTILLA_INCLUDE} ${LEXILLA_INCLUDE})
target_link_libraries(OCamlLexer PRIVATE "-framework Cocoa")
target_compile_options(OCamlLexer PRIVATE
    -Wall -Wno-unused-parameter -fvisibility=hidden
    $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
set_target_properties(OCamlLexer PROPERTIES PREFIX "" SUFFIX ".dylib")
target_link_options(OCamlLexer PRIVATE "-Wl,-current_version,${PROJECT_VERSION}")

set(PLUGIN_INSTALL_DIR "$ENV{HOME}/Library/Application Support/Nextpad++/plugins/OCamlLexer")
install(TARGETS OCamlLexer DESTINATION "${PLUGIN_INSTALL_DIR}")
install(FILES resources/OCamlLexer.xml DESTINATION "${PLUGIN_INSTALL_DIR}/resources")
# Load-bearing: the host refuses a lexer plugin without plugins/Config/<module>.xml
# (release zips ship it as a top-level Config/ entry).
install(FILES resources/OCamlLexer.xml
        DESTINATION "$ENV{HOME}/Library/Application Support/Nextpad++/plugins/Config")
