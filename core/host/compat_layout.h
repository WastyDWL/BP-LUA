#pragma once
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <cstdint>
#include <cstddef>
#include <cstring>

namespace bp::compat {
struct Identity {
    uint32_t machine{}, timestamp{}, image_base{}, image_size{}, export_rva{}, export_size{}, sections{};
    uint64_t section_hash{}, export_hash{};
};
struct Profile {
    const char* module;
    const char* family;
    Identity id;
};
struct HookSig {
    const char* module;
    const char* symbol;
    uint32_t rva;
    uint64_t hash;
    uint32_t reloc_mask;
};
inline constexpr uint64_t basis = 14695981039346656037ULL;
inline uint64_t hash_bytes(const void* ptr, size_t n, uint64_t h = basis) {
    auto p = static_cast<const uint8_t*>(ptr);
    for (size_t i=0; i<n; ++i) h = (h ^ p[i]) * 1099511628211ULL;
    return h;
}
inline bool same(const Identity& a, const Identity& b) {
    return a.machine==b.machine && a.timestamp==b.timestamp && a.image_base==b.image_base &&
        a.image_size==b.image_size && a.export_rva==b.export_rva && a.export_size==b.export_size &&
        a.sections==b.sections && a.section_hash==b.section_hash && a.export_hash==b.export_hash;
}
// Reader addresses are file offsets for disk images, RVAs for mapped images.
// The caller must bound every read; this parser never follows an unchecked pointer.
template<class Read> bool identify(Read read, bool mapped, Identity& out) {
    IMAGE_DOS_HEADER dos{};
    if (!read(0, &dos, sizeof dos) || dos.e_magic != IMAGE_DOS_SIGNATURE ||
        dos.e_lfanew < sizeof dos || dos.e_lfanew > 0x100000) return false;
    const auto nt_off = static_cast<uint32_t>(dos.e_lfanew);
    IMAGE_NT_HEADERS32 nt{};
    if (!read(nt_off, &nt, sizeof nt) || nt.Signature != IMAGE_NT_SIGNATURE ||
        nt.FileHeader.Machine != IMAGE_FILE_MACHINE_I386 ||
        nt.OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR32_MAGIC ||
        nt.FileHeader.SizeOfOptionalHeader < sizeof(IMAGE_OPTIONAL_HEADER32) ||
        nt.FileHeader.NumberOfSections<1 || nt.FileHeader.NumberOfSections>96 ||
        nt.OptionalHeader.NumberOfRvaAndSizes<1) return false;
    const auto& opt = nt.OptionalHeader;
    const auto& exp = opt.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXPORT];
    if (!opt.SizeOfImage || opt.SizeOfImage > 0x20000000 ||
        !opt.SizeOfHeaders || opt.SizeOfHeaders > opt.SizeOfImage ||
        !exp.VirtualAddress || !exp.Size || exp.Size > 0x200000 ||
        exp.VirtualAddress >= opt.SizeOfImage || exp.Size > opt.SizeOfImage-exp.VirtualAddress) return false;
    uint32_t section_off=nt_off+sizeof(DWORD)+sizeof(IMAGE_FILE_HEADER)+nt.FileHeader.SizeOfOptionalHeader;
    const auto count=nt.FileHeader.NumberOfSections;
    if (section_off > opt.SizeOfHeaders || count*sizeof(IMAGE_SECTION_HEADER) > opt.SizeOfHeaders-section_off) return false;
    uint64_t sh=basis;
    uint32_t export_off=0;
    for (unsigned i=0;i<count;++i) {
        IMAGE_SECTION_HEADER s{};
        if (!read(section_off+i*sizeof s,&s,sizeof s)) return false;
        if (s.VirtualAddress>opt.SizeOfImage || s.Misc.VirtualSize>opt.SizeOfImage-s.VirtualAddress) return false;
        sh=hash_bytes(s.Name,8,sh);
        const uint32_t fields[]={s.VirtualAddress,s.Misc.VirtualSize,s.SizeOfRawData,s.Characteristics};
        sh=hash_bytes(fields,sizeof fields,sh);
        if (!mapped && exp.VirtualAddress>=s.VirtualAddress) {
            uint32_t delta=exp.VirtualAddress-s.VirtualAddress;
            if (delta<=s.SizeOfRawData && exp.Size<=s.SizeOfRawData-delta &&
                s.PointerToRawData<=UINT32_MAX-delta &&
                s.PointerToRawData+delta<=UINT32_MAX-exp.Size) export_off=s.PointerToRawData+delta;
        }
    }
    if (mapped) export_off=exp.VirtualAddress;
    if (!export_off) return false;
    uint64_t eh=basis;
    uint8_t buf[4096];
    for(uint32_t done=0;done<exp.Size;) {
        uint32_t n=exp.Size-done;
        if(n>sizeof buf) n=sizeof buf;
        if(!read(export_off+done,buf,n)) return false;
        eh=hash_bytes(buf,n,eh); done+=n;
    }
    out={nt.FileHeader.Machine,nt.FileHeader.TimeDateStamp,opt.ImageBase,opt.SizeOfImage,
         exp.VirtualAddress,exp.Size,count,sh,eh};
    return true;
}
inline uint64_t entry_hash(const uint8_t (&code)[32],uint32_t mask) {
    uint8_t normalized[32];
    for(unsigned i=0;i<32;++i) normalized[i]=(mask&(uint32_t(1)<<i)) ? 0 : code[i];
    return hash_bytes(normalized,32);
}
}
#include "compat_profiles.generated.h"
namespace bp::compat {
inline const char* recognize(const char* module,const Identity& identity) {
    const char* family=nullptr;
    for(const auto& p:profiles) {
        if(_stricmp(module,p.module)!=0 || !same(p.id,identity)) continue;
        if(family && strcmp(family,p.family)!=0) return "shared";
        family=p.family;
    }
    return family;
}
inline bool signed_entry(const char* module,const char* symbol,uint32_t rva,const uint8_t (&code)[32]) {
    for(const auto& s:hook_signatures)
        if(_stricmp(s.module,module)==0 && strcmp(s.symbol,symbol)==0 && s.rva==rva &&
           entry_hash(code,s.reloc_mask)==s.hash) return true;
    return false;
}
}
