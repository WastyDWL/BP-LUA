#pragma once
#include "platform.h"
#include <cstring>
#include <limits>
namespace bp::plat {
// Read at most cap-1 bytes and require a terminator. Invalid pointers/guard
// pages fail through the OS read API, never through an intentional exception.
inline bool read_cstr(uintptr_t addr,char* out,size_t cap){
    if(!out || !cap)return false;
    out[0]=0;if(addr<0x10000)return false;
    const size_t max=cap-1;size_t offset=0;
    while(offset<max && offset<=std::numeric_limits<uintptr_t>::max()-addr){
        size_t n=max-offset;if(n>64)n=64;
        while(n && !safe_read(addr+offset,out+offset,n))n/=2;
        if(!n){out[offset]=0;return false;}
        if(memchr(out+offset,0,n))return true;
        offset+=n;
    }
    out[offset]=0;return false;
}
}
