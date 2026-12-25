"""Read exact SDK PE/PDB metadata without running game code. Windows only.

Usage: python tools/extract_sdk_api_metadata.py --sdk <installed SDK root>
Stores only exported function names/types/parameters, no game code/binaries.
Requires the pefile package and Windows DbgHelp.
"""
import argparse
import collections
import csv
import ctypes as C
import ctypes.wintypes as W
import hashlib
import json
import math
from pathlib import Path
import struct
import uuid
import pefile

ROOT = Path(__file__).resolve().parents[1]
U64 = C.c_ulonglong
PTR = C.c_void_p

class SymbolInfo(C.Structure):
    _fields_ = [('size_of_struct',W.ULONG),('type_index',W.ULONG),('reserved',U64*2),('index',W.ULONG),('size',W.ULONG),('mod_base',U64),('flags',W.ULONG),('value',U64),('address',U64),('register',W.ULONG),('scope',W.ULONG),('tag',W.ULONG),('name_len',W.ULONG),('max_name_len',W.ULONG),('name',C.c_char*1)]

class Frame(C.Structure):
    _fields_ = [('instruction_offset',U64),('return_offset',U64),('frame_offset',U64),('stack_offset',U64),('backing_store_offset',U64),('func_table_entry',U64),('params',U64*4),('reserved',U64*5),('virtual',W.BOOL),('reserved2',W.ULONG)]

Callback = C.WINFUNCTYPE(W.BOOL,C.POINTER(SymbolInfo),W.ULONG,PTR)


def name_of(info):
    return C.string_at(C.addressof(info)+SymbolInfo.name.offset,info.name_len).decode('utf-8','replace')


def pdb_id(pdb):
    # MSF 7.0 stream 1 header: Version, Signature, Age, GUID.
    data = pdb.read_bytes()
    if not data.startswith(b'Microsoft C/C++ MSF 7.00\r\n\x1aDS'):
        raise ValueError(f'Unsupported PDB format: {pdb}')
    block, _, page_count, directory_size, _, map_block = struct.unpack_from('<6I',data,32)
    if block < 512 or block > 65536 or page_count*block > len(data):
        raise ValueError('Malformed PDB superblock')
    directory_pages = struct.unpack_from(f'<{math.ceil(directory_size/block)}I',data,map_block*block)
    if any(n>=page_count for n in directory_pages): raise ValueError('Malformed PDB directory')
    directory = b''.join(data[x*block:(x+1)*block] for x in directory_pages)[:directory_size]
    count=struct.unpack_from('<I',directory)[0]
    if count<2 or count>directory_size//4: raise ValueError('Malformed PDB stream table')
    sizes=struct.unpack_from(f'<{count}I',directory,4)
    if sizes[1] == 0xffffffff or sizes[1]<28: raise ValueError('Missing PDB metadata stream')
    offset=4+4*count+4*(0 if sizes[0]==0xffffffff else math.ceil(sizes[0]/block))
    stream_pages=struct.unpack_from(f'<{math.ceil(sizes[1]/block)}I',directory,offset)
    if any(n>=page_count for n in stream_pages): raise ValueError('Malformed PDB metadata stream')
    header=b''.join(data[x*block:(x+1)*block] for x in stream_pages)[:28]
    return uuid.UUID(bytes_le=header[12:28]),struct.unpack_from('<I',header,8)[0]


def verified_pe(dll,pdb):
    pe=pefile.PE(str(dll),fast_load=True)
    pe.parse_data_directories(directories=[pefile.DIRECTORY_ENTRY['IMAGE_DIRECTORY_ENTRY_DEBUG'],pefile.DIRECTORY_ENTRY['IMAGE_DIRECTORY_ENTRY_EXPORT']])
    codeview=next(pe.get_data(x.struct.AddressOfRawData,x.struct.SizeOfData) for x in pe.DIRECTORY_ENTRY_DEBUG if x.struct.Type==2)
    if codeview[:4]!=b'RSDS':raise ValueError('PE has no RSDS record')
    expected=(uuid.UUID(bytes_le=codeview[4:20]),struct.unpack_from('<I',codeview,20)[0])
    if pdb_id(pdb)!=expected: raise ValueError('DLL/PDB GUID or Age mismatch')
    return pe,expected


class PdbReader:
    def __init__(self):
        d=self.d=C.WinDLL('dbghelp.dll',use_last_error=True)
        k=self.k=C.WinDLL('kernel32.dll');k.GetCurrentProcess.restype=W.HANDLE;k.LocalFree.argtypes=[PTR];k.LocalFree.restype=PTR
        self.h=k.GetCurrentProcess()
        for name,args,ret in [
          ('SymInitializeW',[W.HANDLE,W.LPCWSTR,W.BOOL],W.BOOL),('SymLoadModuleExW',[W.HANDLE,W.HANDLE,W.LPCWSTR,W.LPCWSTR,U64,W.DWORD,PTR,W.DWORD],U64),
          ('SymSetOptions',[W.DWORD],W.DWORD),('SymFromAddr',[W.HANDLE,U64,C.POINTER(U64),PTR],W.BOOL),
          ('SymFromName',[W.HANDLE,C.c_char_p,PTR],W.BOOL),('SymSetContext',[W.HANDLE,C.POINTER(Frame),PTR],W.BOOL),
          ('SymEnumSymbols',[W.HANDLE,U64,C.c_char_p,Callback,PTR],W.BOOL),('SymGetTypeInfo',[W.HANDLE,U64,W.ULONG,W.ULONG,PTR],W.BOOL),
          ('SymUnloadModule64',[W.HANDLE,U64],W.BOOL),('SymCleanup',[W.HANDLE],W.BOOL)]:
            fn=getattr(d,name);fn.argtypes=args;fn.restype=ret
        if not d.SymInitializeW(self.h,None,False): raise C.WinError(C.get_last_error())
        # undecorate names, load lazily, no network search paths or process invasion
        d.SymSetOptions(0x10|0x4|0x2|0x400|0x200|0x80000)
        self.base=0
        self.cache={}
    def close(self): self.d.SymCleanup(self.h)
    def load(self,pdb,pe,mod):
        if self.base: self.d.SymUnloadModule64(self.h,self.base)
        self.cache={}
        self.base=self.d.SymLoadModuleExW(self.h,None,str(pdb),mod,pe.OPTIONAL_HEADER.ImageBase,pe.OPTIONAL_HEADER.SizeOfImage,None,0)
        if not self.base: raise C.WinError(C.get_last_error())
    def info(self,t,kind,typ=W.ULONG):
        data=typ()
        if self.d.SymGetTypeInfo(self.h,self.base,t,kind,C.byref(data)): return data.value
        return None
    def typename(self,t):
        ptr=PTR()
        if not self.d.SymGetTypeInfo(self.h,self.base,t,1,C.byref(ptr)) or not ptr.value:return None
        try:return C.wstring_at(ptr.value)
        finally:self.k.LocalFree(ptr)
    def children(self,t):
        n=self.info(t,13)
        if n is None or n>100:return None
        if n==0:return []
        data=(W.ULONG*(n+2))();data[0]=n
        return list(data[2:]) if self.d.SymGetTypeInfo(self.h,self.base,t,7,data) else None
    def type_name(self,t,depth=0):
        if not t or depth>8:return None
        if t in self.cache:return self.cache[t]
        tag=self.info(t,0); size=self.info(t,2,U64)
        if tag==16:
            base=self.info(t,5)
            result={1:'void',2:'char',3:'wchar_t',10:'bool',13:'long',14:'unsigned long'}.get(base)
            if base==6:result={1:'signed char',2:'short',4:'int',8:'int64'}.get(size)
            if base==7:result={1:'unsigned char',2:'unsigned short',4:'unsigned int',8:'uint64'}.get(size)
            if base==8:result={4:'float',8:'double',10:'long double'}.get(size)
        elif tag in (11,12,17):result=self.typename(t)
        elif tag in (14,20):
            inner=self.type_name(self.info(t,4) or self.info(t,3),depth+1)
            result=(inner+(' & ' if self.info(t,31) else ' *')).strip() if inner and tag==14 else inner
        elif tag==15:
            inner=self.type_name(self.info(t,4) or self.info(t,3),depth+1); count=self.info(t,12)
            result=f'{inner}[{count}]' if inner and count is not None else None
        elif tag==13:result='function'
        else:result=self.typename(t)
        self.cache[t]=result
        return result
    def symbol(self,address,expected):
        buf=C.create_string_buffer(C.sizeof(SymbolInfo)+2048);i=SymbolInfo.from_buffer(buf)
        i.size_of_struct=C.sizeof(SymbolInfo);i.max_name_len=2048;delta=U64()
        ok=self.d.SymFromAddr(self.h,address,C.byref(delta),buf)
        if not ok or delta.value!=0 or i.tag!=5 or name_of(i)!=expected: return None
        t=i.type_index
        if not t or self.info(t,0)!=13:return None
        child_ids=self.children(t)
        if child_ids is None:return None
        arg_types=[self.type_name(self.info(c,4) or self.info(c,3)) for c in child_ids]
        count=self.info(t,12);conv=self.info(t,26)
        ret=self.type_name(self.info(t,4) or self.info(t,3))
        # Exact argument list from FunctionType. If local parameter enumeration
        # does not have matching count, retain types but no guessed names.
        values=[];frame=Frame();frame.instruction_offset=i.address+min(1,max(0,i.size-1))
        if self.d.SymSetContext(self.h,C.byref(frame),None):
            @Callback
            def cb(p,size,ctx):
                x=p.contents;n=name_of(x)
                if x.flags&0x40 or n=='this': values.append((n,self.type_name(x.type_index)))
                return 1
            self.d.SymEnumSymbols(self.h,0,None,cb,None)
        # DbgHelp reports this in parameter_count but excludes it from FunctionType children.
        # Recover regular arguments from their debug locals, and add explicit receiver.
        receiver=next((x for x in values if x[0]=='this'),None) if conv==11 else None
        values=[x for x in values if x[0]!='this'] if conv==11 else values
        names=[n for n,_ in values]
        if len(names)!=len(arg_types) or any(t and u and t!=u for t,(_,u) in zip(arg_types,values)):
            # Optimized register parameters / folded functions can lack symbols.
            names=[None]*len(arg_types)
        if conv==11:
            arg_types.insert(0,receiver[1] if receiver and receiver[1] else expected.rsplit('::',1)[0]+' *')
            names.insert(0,'this')
        return {'calling_convention':{0:'cdecl',4:'fastcall',7:'stdcall',11:'thiscall'}.get(conv, str(conv) if conv is not None else None),
                'return_type':ret,'parameters':[{'name':n,'type':t} for n,t in zip(names,arg_types)],'parameter_count':count}


def main():
    parser=argparse.ArgumentParser();parser.add_argument('--sdk',required=True,type=Path);args=parser.parse_args()
    metadata={'schema_version':1,'scope':'SDK debug symbols only; not a runtime test or authorization to call','modules':{}}
    reader=PdbReader()
    try:
        for mod in ('game','vital'):
            dll=args.sdk/f'{mod}.dll';pdb=args.sdk/f'{mod}.pdb';pe,identity=verified_pe(dll,pdb)
            reader.load(pdb,pe,mod)
            exports={s.name.decode('ascii','replace'):s.address for s in pe.DIRECTORY_ENTRY_EXPORT.symbols if s.name}
            rows=list(csv.DictReader((ROOT/f'docs/reverse/{mod}.dll.exports.csv').open(encoding='utf-8-sig')))
            entries={};skips=collections.Counter();names_ok=0
            for row in rows:
                export=row['mangled']
                if row['kind']!='func' or export.startswith('??'):continue
                if export not in exports:skips['missing_sdk_export']+=1;continue
                expected=(row['class']+'::' if row['class'] else '')+export[1:].split('@',1)[0] if export.startswith('?') else export
                entry=reader.symbol(reader.base+exports[export],expected)
                if not entry:skips['no_exact_function_symbol']+=1;continue
                entries[export]=entry
                if all(x['name'] for x in entry['parameters']):names_ok+=1
            metadata['modules'][mod]={'pdb_guid':str(identity[0]),'pdb_age':identity[1],
                'sdk_sha256':hashlib.sha256(dll.read_bytes()).hexdigest(),'functions':entries,'skips':dict(skips),
                'with_complete_parameter_names':names_ok}
            print(f'{mod}: {len(entries)} exact debug signatures, {names_ok} complete parameter-name sets, skipped {dict(skips)}')
    finally:reader.close()
    (ROOT/'docs/core/sdk-api-metadata.json').write_text(json.dumps(metadata,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')

if __name__=='__main__':main()
