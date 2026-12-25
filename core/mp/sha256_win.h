#pragma once
#include <cstdint>
#include <string>

namespace bp {

// SHA-256 файла (64 hex, строчные) и его размер; false — err с причиной
bool sha256_file(const std::string& path, std::string& hex, uint64_t& size, std::string& err);

} // namespace bp
