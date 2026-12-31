// A small command line around KataGo's own Core ML converter, which ships
// inside KataGo (cpp/external/katagocoreml, by Chin-Chang Yang; BSD-3-Clause
// parts from Apple's coremltools, see its NOTICE).
//
//   convert IN.bin.gz OUT.mlpackage BOARD_SIZE FLOAT16|FLOAT32
//
// The app uses BOARD_SIZE 19 and FLOAT16: one model serves every board size.
#include "katagocoreml/KataGoConverter.hpp"
#include <cstdlib>
#include <iostream>

int main(int argc, char** argv) {
    if (argc < 5) {
        std::cerr << "usage: convert IN.bin.gz OUT.mlpackage BOARD_SIZE FLOAT16|FLOAT32\n";
        return 2;
    }
    auto info = katagocoreml::KataGoConverter::getModelInfo(argv[1]);
    std::cout << info.name << " v" << info.version << " blocks " << info.num_blocks << " channels "
              << info.trunk_channels << " human-metadata " << info.has_metadata_encoder << "\n";
    katagocoreml::ConversionOptions options;
    options.board_x_size = options.board_y_size = std::atoi(argv[3]);
    options.compute_precision = argv[4];
    katagocoreml::KataGoConverter::convert(argv[1], argv[2], options);
    std::cout << "ok\n";
    return 0;
}
