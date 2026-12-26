#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace bp::gfx::mouse_layout {
struct Layout { uint32_t instruction_rva, slot_rva; const char* name; };
inline constexpr Layout known[] = {
    {0x50147u, 0x440DAE4u, "Steam"},
    {0x505E7u, 0x440EAE4u, "SDK/Gold"},
};
inline constexpr size_t signature_size = 38;
// Match the exact DirectInput SetCooperativeLevel(EXCLUSIVE|FOREGROUND)
// and following SetDataFormat call. Both instructions must reference the
// expected relocated global. An unrelated DLL or changed layout fails closed.
inline bool matches(const uint8_t* b, size_t n, uintptr_t base, uint32_t image_size, const Layout& l) {
    if (!b || n < signature_size || l.instruction_rva > image_size ||
        signature_size > image_size - l.instruction_rva || l.slot_rva > image_size ||
        sizeof(uint32_t) > image_size - l.slot_rva || base > UINT32_MAX - l.slot_rva) return false;
    static constexpr uint8_t first[] = {0x8B,0x10,0x6A,0x05,0x56,0x50,0xFF,0x52,0x34,0x85,0xC0,0x0F,0x85};
    static constexpr uint8_t second[] = {0x8B,0x08,0x68};
    static constexpr uint8_t last[] = {0x50,0xFF,0x51,0x2C};
    const uint32_t expected = static_cast<uint32_t>(base + l.slot_rva);
    uint32_t a=0,c=0; std::memcpy(&a,b+1,4); std::memcpy(&c,b+23,4);
    return b[0]==0xA1 && a==expected &&
        std::memcmp(b+5,first,sizeof first)==0 && b[22]==0xA1 && c==expected &&
        std::memcmp(b+27,second,sizeof second)==0 &&
        std::memcmp(b+34,last,sizeof last)==0;
}
} // namespace bp::gfx::mouse_layout
