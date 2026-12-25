//! Mod discovery policy, independent of Win32 and Lua. Paths are bytes so legacy
//! ANSI game installations are not accidentally interpreted as UTF-8.
use std::{
    collections::HashSet,
    ffi::{c_char, c_void, CStr, CString},
};
#[derive(Debug, PartialEq, Eq)]
struct Mod {
    name: Vec<u8>,
    dir: Vec<u8>,
    main: Vec<u8>,
}
fn join(a: &[u8], b: &[u8]) -> Vec<u8> {
    if a.is_empty() {
        return b.to_vec();
    }
    let mut p = a.to_vec();
    if !matches!(a.last(), Some(b'/' | b'\\')) {
        p.push(b'/');
    }
    p.extend(b);
    p
}
fn split(p: &[u8]) -> (&[u8], &[u8]) {
    p.iter()
        .rposition(|&b| b == b'/' || b == b'\\')
        .map(|i| (&p[..i], &p[i + 1..]))
        .unwrap_or((b".", p))
}
fn path_mod(path: &[u8], kind: &mut impl FnMut(&[u8]) -> u8) -> Option<Mod> {
    let mut p = path;
    while matches!(p.last(), Some(b'/' | b'\\')) {
        p = &p[..p.len() - 1];
    }
    let (parent, base) = split(p);
    match kind(p) {
        2 => {
            let main = join(p, b"main.lua");
            if kind(&main) != 1 {
                return None;
            }
            Some(Mod {
                name: base.to_vec(),
                dir: p.to_vec(),
                main,
            })
        }
        1 if base.ends_with(b".lua") => {
            let name = if base == b"main.lua" {
                split(parent).1
            } else {
                &base[..base.len() - 4]
            };
            Some(Mod {
                name: name.to_vec(),
                dir: parent.to_vec(),
                main: p.to_vec(),
            })
        }
        _ => None,
    }
}
fn discover(
    root: &[u8],
    explicit: bool,
    paths: &[&[u8]],
    extras: &[&[u8]],
    mut names: Vec<&[u8]>,
    mut kind: impl FnMut(&[u8]) -> u8,
    mut warn: impl FnMut(&[u8]),
) -> Vec<Mod> {
    let mut out = Vec::new();
    let mut used = HashSet::new();
    let mut add = |mut m: Mod| {
        let base = m.name.clone();
        let mut suffix = 1;
        while !used.insert(m.name.clone()) {
            m.name = base.clone();
            m.name.extend(format!("_{suffix}").bytes());
            suffix += 1;
        }
        out.push(m);
    };
    if explicit || !paths.is_empty() {
        for &p in paths {
            if let Some(m) = path_mod(p, &mut kind) {
                add(m)
            } else {
                warn(p)
            }
        }
    } else {
        let dir = join(root, b"mods");
        names.sort_unstable();
        for n in names {
            if n.is_empty() || matches!(n[0], b'.' | b'_') {
                continue;
            }
            let full = join(&dir, n);
            match kind(&full) {
                2 => {
                    let main = join(&full, b"main.lua");
                    if kind(&main) == 1 {
                        add(Mod {
                            name: n.to_vec(),
                            dir: full,
                            main,
                        })
                    } else {
                        warn(&full)
                    }
                }
                1 if n.ends_with(b".lua") => add(Mod {
                    name: n[..n.len() - 4].to_vec(),
                    dir: dir.clone(),
                    main: full,
                }),
                _ => {}
            }
        }
    }
    for &p in extras {
        if let Some(m) = path_mod(p, &mut kind) {
            add(m)
        } else {
            warn(p)
        }
    }
    out
}
#[repr(C)]
pub struct Inputs {
    root: *const c_char,
    explicit: u8,
    paths: *const *const c_char,
    paths_len: usize,
    extras: *const *const c_char,
    extras_len: usize,
    names: *const *const c_char,
    names_len: usize,
    ctx: *mut c_void,
    kind: unsafe extern "C" fn(*mut c_void, *const c_char) -> u8,
    warn: unsafe extern "C" fn(*mut c_void, *const c_char),
    add: unsafe extern "C" fn(*mut c_void, *const c_char, *const c_char, *const c_char) -> u8,
}
unsafe fn strings<'a>(p: *const *const c_char, len: usize) -> Vec<&'a [u8]> {
    if len == 0 || p.is_null() {
        return Vec::new();
    }
    std::slice::from_raw_parts(p, len)
        .iter()
        .filter_map(|&p| {
            if p.is_null() {
                None
            } else {
                Some(CStr::from_ptr(p).to_bytes())
            }
        })
        .collect()
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_discover_mods(input: *const Inputs) -> u8 {
    super::fenced(0, || {
        let Some(i) = input.as_ref() else {
            return 0;
        };
        if i.root.is_null() {
            return 0;
        }
        let root = CStr::from_ptr(i.root).to_bytes();
        let paths = strings(i.paths, i.paths_len);
        let extras = strings(i.extras, i.extras_len);
        let names = strings(i.names, i.names_len);
        let found = discover(
            root,
            i.explicit != 0,
            &paths,
            &extras,
            names,
            |p| {
                CString::new(p)
                    .map(|p| (i.kind)(i.ctx, p.as_ptr()))
                    .unwrap_or(0)
            },
            |p| {
                if let Ok(p) = CString::new(p) {
                    (i.warn)(i.ctx, p.as_ptr());
                }
            },
        );
        for m in found {
            let (Ok(n), Ok(d), Ok(f)) = (
                CString::new(m.name),
                CString::new(m.dir),
                CString::new(m.main),
            ) else {
                return 0;
            };
            if (i.add)(i.ctx, n.as_ptr(), d.as_ptr(), f.as_ptr()) == 0 {
                return 0;
            }
        }
        1
    })
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ordered_discovery_and_explicit_empty() {
        let kind = |p: &[u8]| match p {
            b"r/mods/a.lua" | b"r/mods/z/main.lua" | b"extras/a.lua" => 1,
            b"r/mods/z" | b"r/mods/missing" => 2,
            _ => 0,
        };
        let mut warnings = Vec::new();
        let mods = discover(
            b"r",
            false,
            &[],
            &[b"extras/a.lua"],
            vec![b"z", b"_ignored.lua", b"missing", b"a.lua"],
            kind,
            |x| warnings.push(x.to_vec()),
        );
        assert_eq!(
            mods.iter().map(|m| m.name.as_slice()).collect::<Vec<_>>(),
            vec![&b"a"[..], &b"z"[..], &b"a_1"[..]]
        );
        assert_eq!(warnings, vec![b"r/mods/missing".to_vec()]);
        assert!(discover(b"r", true, &[], &[], vec![b"a.lua"], kind, |_| {}).is_empty());
    }
    #[test]
    fn explicit_preserves_ansi_and_order() {
        let mods = discover(
            b"r",
            true,
            &[b"foo\\\xE9.lua", b"foo\\\xE9.lua"],
            &[],
            vec![],
            |_| 1,
            |_| {},
        );
        assert_eq!(mods[0].name, b"\xE9");
        assert_eq!(mods[1].name, b"\xE9_1");
    }
}
