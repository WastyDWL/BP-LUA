"""Verify the bundled compatibility fingerprints against legally available game files.

Read-only. Requires pefile. It never writes game files or regenerates trust for
unknown DLLs. For a new layout, reverse-engineer/verify the ABI and internal
addresses before changing the profile or its entry fingerprints.
"""
from pathlib import Path
import argparse, re, struct
import pefile
ROOT=Path(__file__).resolve().parents[1]
HEADER=ROOT/'core/host/compat_profiles.generated.h'
def fnv(data):
 h=14695981039346656037
 for x in data:h=((h^x)*1099511628211)&0xffffffffffffffff
 return h
def identity(pe):
 o=pe.OPTIONAL_HEADER;e=o.DATA_DIRECTORY[0]
 sections=b''.join(s.Name+struct.pack('<IIII',s.VirtualAddress,s.Misc_VirtualSize,s.SizeOfRawData,s.Characteristics) for s in pe.sections)
 raw=pe.get_data(e.VirtualAddress,e.Size)
 assert len(raw)==e.Size
 return (pe.FILE_HEADER.Machine,pe.FILE_HEADER.TimeDateStamp,o.ImageBase,o.SizeOfImage,e.VirtualAddress,e.Size,pe.FILE_HEADER.NumberOfSections,fnv(sections),fnv(raw))
def entry(pe,rva):
 raw=bytearray(pe.get_data(rva,32))
 assert len(raw)==32
 mask=0
 for block in getattr(pe,'DIRECTORY_ENTRY_BASERELOC',[]):
  for rel in block.entries:
   if rel.type==3 and rel.rva<rva+32 and rel.rva+4>rva:
    for j in range(max(0,rel.rva-rva),min(32,rel.rva-rva+4)):
     mask|=1<<j;raw[j]=0
 return fnv(raw),mask
def main():
 ap=argparse.ArgumentParser(description=__doc__)
 ap.add_argument('installation',type=Path)
 ap.add_argument('--profile',required=True,choices=('sdk','steam'))
 args=ap.parse_args()
 text=HEADER.read_text(encoding='utf-8')
 profiles={}
 hooks={}
 for line in text.splitlines():
  m=re.fullmatch(r'\{"([^"]+)","([^"]+)",(.+)\},',line.strip())
  if not m:continue
  module,symbol,n=m.groups()
  fields=tuple(int(x.removesuffix('ULL').removesuffix('u'),0) for x in n.split(','))
  if len(fields)==9 and symbol==args.profile:profiles[module]=fields
  elif len(fields)==3:hooks.setdefault((module,symbol),set()).add(fields)
 assert len(profiles)==5
 pes={}
 for mod,expect in profiles.items():
  file=next(f for f in args.installation.iterdir() if f.name.lower()==mod)
  p=pefile.PE(str(file));assert identity(p)==expect,mod
  pes[mod]=p
 verified=0
 for (mod,sym),choices in hooks.items():
  p=pes[mod]
  if sym.startswith('@'):
   # Several internal functions share an identifier (HUD/dialog/pose).
   for rva in {r for r,_,_ in choices}:
    h,mask=entry(p,rva)
    assert (rva,h,mask) in choices,(mod,sym,hex(rva))
    verified+=1
  else:
   exp=next((x for x in p.DIRECTORY_ENTRY_EXPORT.symbols if x.name and x.name.decode('ascii','replace')==sym),None)
   assert exp is not None,(mod,sym)
   h,mask=entry(p,exp.address)
   assert (exp.address,h,mask) in choices,(mod,sym)
   verified+=1
 print(f'PASS: {len(profiles)} known PE profiles; {verified} native entries; game files unchanged')
if __name__=='__main__':main()
