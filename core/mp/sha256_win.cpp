// SHA-256 файла через Windows CNG (bcrypt.dll): хэши файлов ресурсов мультиплеера (M4) — у сервера (meta.lua) и у
// клиента (кэш rescache) один и тот же код. Файл читается кусками — подходят и гигабайтные.
#include "sha256_win.h"
#include <windows.h>
#include <bcrypt.h>
#include <cstdio>
#include <vector>

namespace bp {

bool sha256_file(const std::string& path, std::string& hex, uint64_t& size, std::string& err) {
    hex.clear();
    size = 0;
    HANDLE f = CreateFileA(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
    if (f == INVALID_HANDLE_VALUE) { err = "не открывается: " + path; return false; }
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE h = nullptr;
    bool ok = BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0
           && BCryptCreateHash(alg, &h, nullptr, 0, nullptr, 0, 0) == 0;
    std::vector<unsigned char> buf(1 << 20);
    while (ok) {
        DWORD got = 0;
        if (!ReadFile(f, buf.data(), (DWORD)buf.size(), &got, nullptr)) { ok = false; err = "ошибка чтения: " + path; break; }
        if (got == 0) break;
        size += got;
        if (BCryptHashData(h, buf.data(), got, 0) != 0) ok = false;
    }
    unsigned char digest[32] = {};
    if (ok) ok = BCryptFinishHash(h, digest, sizeof digest, 0) == 0;
    if (h) BCryptDestroyHash(h);
    if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    CloseHandle(f);
    if (!ok) { if (err.empty()) err = "BCrypt: SHA-256 не посчитан: " + path; return false; }
    char s[65];
    for (int i = 0; i < 32; ++i) std::snprintf(s + i * 2, 3, "%02x", digest[i]);
    hex.assign(s, 64);
    return true;
}

} // namespace bp
