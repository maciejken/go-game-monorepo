cmake_minimum_required(VERSION 3.20)
project(katago_convert CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_BUILD_TYPE Release)

# Where a KataGo checkout is (the converter is vendored in it). Pass
# -DKATAGO_SRC=/path/to/KataGo, or let convert.sh clone one.
if(NOT KATAGO_SRC)
  message(FATAL_ERROR "pass -DKATAGO_SRC=/path/to/KataGo")
endif()

add_subdirectory(${KATAGO_SRC}/cpp/external/katagocoreml katagocoreml)
add_executable(convert convert.cpp)
target_link_libraries(convert katagocoreml ${KATAGOCOREML_DEP_LDFLAGS})
