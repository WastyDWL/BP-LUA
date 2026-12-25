// Real production Win32 memory API; only synthetic local pages are touched.
#include "../core/host/platform.h"
#include "../core/host/safe_string.h"
#include "../core/game/material_layout.h"
#include <windows.h>
#include <cstdio>
#include <cstring>
static int failed=0;
#define CHECK(x) do{if(!(x)){printf("FAIL line %d: %s\n",__LINE__,#x);++failed;}}while(0)
int main(){
    SYSTEM_INFO si{};GetSystemInfo(&si);size_t page=si.dwPageSize;
    auto* p=(unsigned char*)VirtualAlloc(nullptr,page*3,MEM_RESERVE|MEM_COMMIT,PAGE_READWRITE);
    CHECK(p!=nullptr);if(!p)return 1;
    CHECK(bp::gametex::texture1_offset(0)==37 && bp::gametex::texture1_offset(1)==29 && bp::gametex::texture1_offset(2)==29 && bp::gametex::texture1_offset(4)==28 && bp::gametex::texture1_offset(5)==44 && bp::gametex::texture1_offset(7)==32 && bp::gametex::texture1_offset(8)==28 && bp::gametex::texture1_offset(255)==-1);
    using bp::gametex::texture_layer_offset;using bp::gametex::texture_layer_count;
    CHECK(texture_layer_offset(5,0)==44 && texture_layer_offset(5,1)==49 && texture_layer_offset(5,2)==54 && texture_layer_offset(5,3)==-1);
    CHECK(texture_layer_offset(7,0)==32 && texture_layer_offset(7,3)==47 && texture_layer_offset(7,31)==187 && texture_layer_offset(7,32)==-1);
    CHECK(texture_layer_offset(0,1)==42 && texture_layer_offset(4,1)==33 && texture_layer_offset(1,1)==-1);
    CHECK(texture_layer_count(7,0)==0 && texture_layer_count(7,4)==4 && texture_layer_count(7,32)==32 && texture_layer_count(7,33)==0);
    CHECK(texture_layer_count(0,0,false)==1 && texture_layer_count(0,0,true)==2 && texture_layer_count(4)==2 && texture_layer_count(5)==3);
    char str[128];memcpy(p+page*2-5,"test",5);
    DWORD tmp;CHECK(VirtualProtect(p+page*2,page,PAGE_NOACCESS,&tmp));
    CHECK(bp::plat::read_cstr((uintptr_t)(p+page*2-5),str,sizeof(str)) && strcmp(str,"test")==0);
    CHECK(!bp::plat::read_cstr((uintptr_t)(p+page*2),str,sizeof(str)));
    CHECK(VirtualProtect(p+page*2,page,PAGE_READWRITE,&tmp));

    DWORD old;CHECK(VirtualProtect(p,page,PAGE_READONLY,&old));
    CHECK(VirtualProtect(p+page,page,PAGE_EXECUTE_READ,&old));
    unsigned char data[8]={1,2,3,4,5,6,7,8},got[8]{};
    CHECK(bp::plat::safe_write((uintptr_t)(p+page-4),data,sizeof(data)));
    CHECK(bp::plat::safe_read((uintptr_t)(p+page-4),got,sizeof(got)) && memcmp(data,got,8)==0);
    MEMORY_BASIC_INFORMATION a{},b{};VirtualQuery(p,&a,sizeof(a));VirtualQuery(p+page,&b,sizeof(b));
    CHECK(a.Protect==PAGE_READONLY);CHECK(b.Protect==PAGE_EXECUTE_READ);
    CHECK(VirtualProtect(p+page*2,page,PAGE_NOACCESS,&old));
    CHECK(!bp::plat::safe_read((uintptr_t)(p+page*2),got,1));
    CHECK(!bp::plat::safe_write((uintptr_t)(p+page*2),data,1));
    VirtualQuery(p+page*2,&b,sizeof(b));CHECK(b.Protect==PAGE_NOACCESS);
    CHECK(!bp::plat::safe_write((uintptr_t)(p+page*2-4),data,8));
    VirtualQuery(p+page,&b,sizeof(b));CHECK(b.Protect==PAGE_EXECUTE_READ);
    CHECK(VirtualProtect(p+page*2,page,PAGE_READWRITE|PAGE_GUARD,&old));
    CHECK(!bp::plat::safe_read((uintptr_t)(p+page*2),got,1));
    CHECK(!bp::plat::safe_write((uintptr_t)(p+page*2),data,1));
    VirtualQuery(p+page*2,&b,sizeof(b));CHECK(b.Protect==(PAGE_READWRITE|PAGE_GUARD));
    CHECK(!bp::plat::safe_read(1,got,1));VirtualFree(p,0,MEM_RELEASE);
    printf("WIN32 MEMORY: %d failures\n",failed);return failed!=0;
}
