from pathlib import Path
import argparse, hashlib, json, shutil, zipfile

ROOT = Path(__file__).resolve().parent.parent

def main():
    parser=argparse.ArgumentParser(description="Package the officially supported BP-Lua single-player mods.")
    parser.add_argument("output",type=Path)
    opts=parser.parse_args(); out=opts.output.resolve(); out.mkdir(parents=True,exist_ok=True)
    manifest=json.loads((ROOT/"mods/official.json").read_text(encoding="utf-8"))
    packages=manifest["packages"]; assets=manifest["assets"]; modules=[n for p in packages for n in p["modules"]]
    assert len(modules)==len(set(modules)) and set(modules)==set(assets)
    base=ROOT/"mods/singleplayer"; version=manifest["core_version"]
    readme=(ROOT/"mods/README-official.md").read_text(encoding="utf-8"); intro=readme.split("## Модификации")[0]
    results=[]; release=out/"archives"; release.mkdir(exist_ok=True)
    stage=out/"github-mods-stage"; stage.mkdir(exist_ok=True); (stage/"mods").mkdir(exist_ok=True)
    (stage/"README.md").write_text(readme,encoding="utf-8"); shutil.copy2(ROOT/"mods/official.json",stage/"mods/official.json")
    for mod in modules:
        for name in assets[mod]:
            src=base/mod/name; assert src.is_file() and src.resolve().is_relative_to((base/mod).resolve())
            target=stage/"mods/singleplayer"/mod/name; target.parent.mkdir(parents=True,exist_ok=True); shutil.copy2(src,target)
    def pack(label,selected,notes):
        names=[n for p in selected for n in p["modules"]]; f=release/f"BP-Lua-{label}-{version}-rc.zip"
        payload={"README.md":notes.encode("utf-8")}
        for mod in names:
            for name in assets[mod]: payload[f"plugins/bp-lua/mods/{mod}/{name}"]=(base/mod/name).read_bytes()
        with zipfile.ZipFile(f,"w",zipfile.ZIP_DEFLATED,compresslevel=9) as z:
            for name,data in payload.items(): z.writestr(name,data)
        with zipfile.ZipFile(f) as z:
            assert z.testzip() is None and set(z.namelist())==set(payload)
            assert all(z.read(n)==data for n,data in payload.items())
        results.append({"file":f.name,"size":f.stat().st_size,"sha256":hashlib.sha256(f.read_bytes()).hexdigest(),"modules":names})
    for p in packages:
        notes=intro+f"### {p['title']}\n\n{p['summary']}\n\n{p['controls']}\n\n{p['note']}\n"
        pack(p["id"],[p],notes)
    pack("Official-Mods",packages,readme)
    state=out/"release-manifest.json"; m=json.loads(state.read_text(encoding="utf-8")) if state.exists() else {"candidate":True}
    m["files"]=list({r["file"]:r for r in results+[r for r in m.get("files",[]) if r.get("file", "").startswith("BP-Lua-Core-") and (release/r["file"]).exists()]}.values()); state.write_text(json.dumps(m,ensure_ascii=False,indent=2),encoding="utf-8")
    (release/"SHA256SUMS.txt").write_text("".join(f"{r['sha256']}  {r['file']}\n" for r in m["files"]),encoding="ascii")
    print("Verified archives:",len(results),"packages:",len(packages),"modules:",len(modules))

if __name__=="__main__": main()
