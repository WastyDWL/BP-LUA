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
// Renderer slot builder at sub_6101B1C0 and texture info accessor
// 0x6101BD70, both verified byte-identical in SDK and Steam.
// Type 7 stores a variable array of packed 5-byte texture records; its
// inline index at +0 is an auxiliary mask, not the first colour layer.
constexpr int texture_layer_offset(uint8_t type, unsigned layer) {
    if(layer==0)return texture1_offset(type);
    switch(type){
        case 0: return layer==1 ? 42 : -1;
        case 4: return layer==1 ? 33 : -1;
        case 5: return layer<3 ? 44+5*int(layer) : -1;
        case 7: return layer<32 ? 32+5*int(layer) : -1;
        default: return -1;
    }
}
constexpr unsigned texture_layer_count(uint8_t type, uint32_t dynamic_count=0, bool second=false){
    switch(type){
        case 0: return second?2:1;
        case 4: return 2;
        case 5: return 3;
        case 7: return dynamic_count>=1 && dynamic_count<=32 ? dynamic_count : 0;
        default: return 1;
    }
}
}
