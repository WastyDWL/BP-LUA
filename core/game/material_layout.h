#pragma once
#include <cstdint>
namespace bp::gametex {
// Packed DX8RENDER material runtime records: sub_610197F0, TEXTURE1
// arguments to sub_61019370. Verified identical parser bytes in both the
// original SDK and Steam editions. Do not scan unrelated bytes as pointers.
constexpr int texture1_offset(uint8_t type){
    switch(type){
        case 0:return 37;
        case 1:return 29;
        case 2:return 29;
        case 4:return 28;
        case 5:return 44;
        case 7:return 32;
        case 8:return 28;
        default:return -1;
    }
}
}
