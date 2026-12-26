from pathlib import Path, PurePosixPath
import argparse,zipfile,hashlib,shutil
root=Path(__file__).resolve().parents[1]
ap=argparse.ArgumentParser(description="Prepare embedded BP-LUA installer payload from the official release archives.");ap.add_argument('archives',type=Path);args=ap.parse_args();archives=args.archives.resolve();payload=root/'installer-rust/payload';payload.mkdir(parents=True,exist_ok=True)
expected={'BP-LUA-0.1.0-rc.4-experimental-Windows-x86.zip':'8c5197411f7eea19ae1aa40742e7b3c69258ecbb28624560488ffcd512c60bca','BP-LUA-GTA-HUD-0.1.0-rc.1.zip':'d1a34b8e1b34bb489ce03a4078eb9675ca4b61d7943ddb682940ae99c566ef45','BP-LUA-Modern-UI-0.1.0-rc.1.zip':'2450a1d7eed39d076a04584746a982d3e2c1f2d1bbab11f0df186413eada56da','BP-LUA-Gunplay-0.1.0-rc.1.zip':'1879623c1ad8dbb37c4cae28a8af832a5d3ca4208c01711197d1403474c78008','BP-LUA-Ragdoll-Experimental.zip':'499b1e2c0369359d66d8f1a341d3e2c9313f08208cd066935f925689795f4526'}
for name,hashval in expected.items():assert hashlib.sha256((archives/name).read_bytes()).hexdigest()==hashval,name

def unpack(group, archive):
 dest=(payload/group).resolve();assert dest.is_relative_to(payload.resolve());dest.mkdir(exist_ok=True)
 with zipfile.ZipFile(archives/archive) as z:
  assert z.testzip() is None
  for n in z.namelist():
   if n.endswith('/'):continue
   if group=='core':
    if n.startswith('LICENSES/'):name='plugins/bp-lua/'+n
    elif n=='dinput.dll' or n.startswith('plugins/'):name=n
    else:continue
   elif n.startswith('plugins/bp-lua/mods/'):name=n
   else:continue
   f=dest/name;assert f.resolve().is_relative_to(dest);f.parent.mkdir(parents=True,exist_ok=True);f.write_bytes(z.read(n))
for group,archive in [('core','BP-LUA-0.1.0-rc.4-experimental-Windows-x86.zip'),('gta_hud','BP-LUA-GTA-HUD-0.1.0-rc.1.zip'),('modern_ui','BP-LUA-Modern-UI-0.1.0-rc.1.zip'),('gunplay','BP-LUA-Gunplay-0.1.0-rc.1.zip'),('ragdoll','BP-LUA-Ragdoll-Experimental.zip')]:unpack(group,archive)
for group,mods in [('carjack',['carjack']),('car_thief',['car_thief','lockpick'])]:
 for name in mods:
  base=root/'mods/experimental'/name;dest=payload/group/'plugins/bp-lua/mods'/name;dest.mkdir(parents=True,exist_ok=True)
  for f in base.iterdir():
   if f.is_file() and f.suffix in ('.lua','.png'):shutil.copy2(f,dest/f.name)
print('Prepared payload',sum(1 for f in payload.rglob('*') if f.is_file()),'files from release archives and experimental sources.')
