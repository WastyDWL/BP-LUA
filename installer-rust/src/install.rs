use std::os::windows::ffi::OsStrExt;
use std::{
    fs, io,
    os::windows::fs::MetadataExt,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};
use windows_sys::Win32::{
    Foundation::{CloseHandle, INVALID_HANDLE_VALUE},
    Storage::FileSystem::{MoveFileExW, MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH},
    System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W,
        TH32CS_SNAPPROCESS,
    },
};
pub struct Entry {
    pub group: &'static str,
    pub path: &'static str,
    pub data: &'static [u8],
}
include!(concat!(env!("OUT_DIR"), "/payload.rs"));
#[derive(Debug)]
pub struct Report {
    pub installed: usize,
    pub unchanged: usize,
    pub backup: Option<PathBuf>,
    pub loader_kept: bool,
}
pub fn game_path(input: &Path) -> Result<PathBuf, String> {
    let p = if input
        .file_name()
        .and_then(|s| s.to_str())
        .is_some_and(|s| s.eq_ignore_ascii_case("xenus.exe"))
    {
        input.parent().ok_or("Укажите папку игры")?
    } else {
        input
    };
    let p = fs::canonicalize(p).map_err(|_| "Папка не найдена".to_owned())?;
    if !p.is_dir() || !p.join("Xenus.exe").is_file() {
        return Err("В этой папке нет XENUS.EXE".into());
    }
    Ok(p)
}
pub fn game_running() -> bool {
    unsafe {
        let h = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if h == INVALID_HANDLE_VALUE {
            return true;
        }
        let mut e: PROCESSENTRY32W = std::mem::zeroed();
        e.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
        let mut ok = Process32FirstW(h, &mut e);
        let mut found = false;
        while ok != 0 {
            let n = e
                .szExeFile
                .iter()
                .position(|&x| x == 0)
                .unwrap_or(e.szExeFile.len());
            if String::from_utf16_lossy(&e.szExeFile[..n]).eq_ignore_ascii_case("xenus.exe") {
                found = true;
                break;
            }
            ok = Process32NextW(h, &mut e)
        }
        CloseHandle(h);
        found
    }
}
fn safe_target(root: &Path, rel: &str, create: bool) -> Result<PathBuf, String> {
    let mut p = root.to_owned();
    let parts: Vec<_> = rel.split('/').collect();
    for (i, x) in parts.iter().enumerate() {
        if x.is_empty() || *x == "." || *x == ".." || x.contains(':') || x.contains('\\') {
            return Err("Небезопасный путь установки".into());
        }
        p.push(x);
        match fs::symlink_metadata(&p) {
            Ok(m) => {
                if m.file_attributes() & 0x400 != 0 {
                    return Err(format!(
                        "Символическая ссылка/перенаправление: {}",
                        p.display()
                    ));
                }
                if i + 1 < parts.len() && !m.is_dir() {
                    return Err(format!("Путь не является папкой: {}", p.display()));
                }
                if i + 1 == parts.len() && !m.is_file() {
                    return Err(format!("Путь не является файлом: {}", p.display()));
                }
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                if create && i + 1 < parts.len() {
                    fs::create_dir(&p)
                        .map_err(|e| format!("Не удалось создать {}: {e}", p.display()))?
                }
            }
            Err(e) => return Err(format!("Нет доступа к {}: {e}", p.display())),
        }
    }
    Ok(p)
}
pub fn loader_conflict(root: &Path) -> bool {
    let p = root.join("dinput.dll");
    match fs::read(p) {
        Ok(b) => FILES
            .iter()
            .find(|f| f.path == "dinput.dll")
            .is_some_and(|f| f.data != b),
        Err(_) => false,
    }
}
fn atomic_write(path: &Path, data: &[u8], nonce: u128) -> io::Result<()> {
    let tmp = path.with_file_name(format!(
        ".bp-lua-setup-{}-{}.tmp",
        std::process::id(),
        nonce
    ));
    let mut opts = fs::OpenOptions::new();
    opts.write(true).create_new(true);
    use std::io::Write;
    let mut f = opts.open(&tmp)?;
    let result = f.write_all(data).and_then(|_| f.sync_all());
    drop(f);
    if let Err(e) = result {
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    let a: Vec<u16> = tmp.as_os_str().encode_wide().chain([0]).collect();
    let b: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    if unsafe {
        MoveFileExW(
            a.as_ptr(),
            b.as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    } == 0
    {
        let e = io::Error::last_os_error();
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    Ok(())
}
pub fn install(input: &Path, groups: &[String], replace_loader: bool) -> Result<Report, String> {
    let root = game_path(input)?;
    if game_running() {
        return Err("Закройте Xenus перед установкой".into());
    }
    let files: Vec<_> = FILES
        .iter()
        .filter(|f| f.group == "core" || groups.iter().any(|g| g == f.group))
        .collect();
    let mut planned = Vec::new();
    let mut unchanged = 0;
    let mut loader_kept = false;
    for f in files {
        let target = safe_target(&root, f.path, false)?;
        match fs::read(&target) {
            Ok(old) => {
                if f.path == "plugins/bp-lua/bp-lua.ini" || old == f.data {
                    unchanged += 1;
                    continue;
                }
                if f.path == "dinput.dll" && !replace_loader {
                    loader_kept = true;
                    unchanged += 1;
                    continue;
                }
                planned.push((f, Some(old)))
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => planned.push((f, None)),
            Err(e) => return Err(format!("Не удалось прочитать {}: {e}", target.display())),
        }
    }
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis();
    let backup = root.join(format!("BP-LUA-backup-{}-{}", nonce, std::process::id()));
    let mut written = Vec::new();
    let mut b_created = false;
    let run = (|| -> Result<(), String> {
        for (i, (f, old)) in planned.iter().enumerate() {
            let target = safe_target(&root, f.path, true)?;
            if let Some(original) = old {
                let b = backup.join(f.path);
                fs::create_dir_all(b.parent().unwrap()).map_err(|e| e.to_string())?;
                fs::write(&b, original).map_err(|e| e.to_string())?;
                b_created = true;
            }
            atomic_write(&target, f.data, nonce + i as u128)
                .map_err(|e| format!("Не удалось установить {}: {e}", target.display()))?;
            written.push((target, old.as_ref()));
        }
        let _ = safe_target(&root, "plugins/bp-lua/mods/.keep", true)?;
        Ok(())
    })();
    if let Err(e) = run {
        let mut faults = Vec::new();
        for (i, (p, old)) in written.into_iter().rev().enumerate() {
            let res = if let Some(b) = old {
                atomic_write(&p, b, nonce + 100000 + i as u128)
            } else {
                fs::remove_file(&p)
            };
            if let Err(err) = res {
                faults.push(format!("{}: {err}", p.display()))
            }
        }
        return Err(if faults.is_empty() {
            format!("{e}\nИзменённые файлы восстановлены.")
        } else {
            format!(
                "{e}\nНе удалось восстановить: {}. Проверьте копию {}",
                faults.join("; "),
                backup.display()
            )
        });
    }
    Ok(Report {
        installed: planned.len(),
        unchanged,
        backup: b_created.then_some(backup),
        loader_kept,
    })
}
