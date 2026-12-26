#ifdef NDEBUG
#undef NDEBUG
#endif
#include "compat_layout.h"
#include <cassert>
#include <cstdio>
#include <fstream>
#include <vector>
#include <iterator>
#include <filesystem>
using namespace bp::compat;
static auto reader(const std::vector<uint8_t>& b) {
    return [&b](uint32_t off,void* p,size_t n) {
        if(off>b.size() || n>b.size()-off) return false;
        memcpy(p,b.data()+off,n); return true;
    };
}
template<class T> void set(std::vector<uint8_t>& b,size_t off,const T& a) { memcpy(b.data()+off,&a,sizeof a); }
int main(int argc,char** argv) {
    std::vector<uint8_t> disk(0x500),mapped(0x3000);
    IMAGE_DOS_HEADER dos{}; dos.e_magic=IMAGE_DOS_SIGNATURE; dos.e_lfanew=0x80;
    IMAGE_NT_HEADERS32 nt{}; nt.Signature=IMAGE_NT_SIGNATURE;
    nt.FileHeader.Machine=IMAGE_FILE_MACHINE_I386; nt.FileHeader.NumberOfSections=1;
    nt.FileHeader.SizeOfOptionalHeader=sizeof(IMAGE_OPTIONAL_HEADER32);
    nt.FileHeader.TimeDateStamp=123;
    nt.OptionalHeader.Magic=IMAGE_NT_OPTIONAL_HDR32_MAGIC;
    nt.OptionalHeader.ImageBase=0x400000; nt.OptionalHeader.SizeOfImage=0x3000;
    nt.OptionalHeader.SizeOfHeaders=0x200; nt.OptionalHeader.NumberOfRvaAndSizes=16;
    nt.OptionalHeader.DataDirectory[0]={0x1000,0x100};
    IMAGE_SECTION_HEADER sec{};
    memcpy(sec.Name,".edata",6);sec.VirtualAddress=0x1000;sec.Misc.VirtualSize=0x200;
    sec.SizeOfRawData=0x200;sec.PointerToRawData=0x200;sec.Characteristics=IMAGE_SCN_MEM_READ;
    set(disk,0,dos);set(disk,0x80,nt);set(disk,0x80+sizeof nt,sec);
    for(unsigned i=0;i<0x100;++i) disk[0x200+i]=static_cast<uint8_t>(i);
    memcpy(mapped.data(),disk.data(),0x200);memcpy(mapped.data()+0x1000,disk.data()+0x200,0x100);
    Identity a{},b{};
    assert(identify(reader(disk),false,a));
    assert(identify(reader(mapped),true,b)&&same(a,b));
    assert(!recognize("game.dll",a));
    mapped[0x1001]^=1;assert(identify(reader(mapped),true,b)&&!same(a,b));
    disk.resize(0x280);assert(!identify(reader(disk),false,b));
    std::vector<uint8_t> invalid(64);assert(!identify(reader(invalid),false,b));
    uint8_t bytes[32]{};uint64_t h=entry_hash(bytes,0x0f);
    bytes[2]=42;assert(entry_hash(bytes,0x0f)==h);
    bytes[12]=42;assert(entry_hash(bytes,0x0f)!=h);
    assert(strcmp(recognize("vital.dll",profiles[2].id),"sdk")==0);
    assert(strcmp(recognize("vital.dll",profiles[7].id),"steam")==0);
    assert(strcmp(recognize("game.dll",profiles[1].id),"shared")==0);
    // Optional real game file probe (only reads supplied local binaries).
    for(int i=1;i<argc;++i) {
        std::filesystem::path path(argv[i]);
        std::ifstream in(path,std::ios::binary);
        std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)),{});
        assert(identify(reader(data),false,a));
        auto family=recognize(path.filename().string().c_str(),a);
        assert(family);
        printf("%s: %s\n",path.filename().string().c_str(),family);
    }
    puts("compat tests passed");
}
