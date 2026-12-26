#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod install;
use std::{
    cell::RefCell,
    ffi::OsString,
    mem::{size_of, zeroed},
    os::windows::ffi::OsStringExt,
    path::{Path, PathBuf},
    ptr::{null, null_mut},
};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    System::LibraryLoader::GetModuleHandleW,
    UI::{
        Controls::{Dialogs::*, BST_CHECKED, BST_UNCHECKED},
        HiDpi::*,
        Input::KeyboardAndMouse::EnableWindow,
        Shell::ShellExecuteW,
        WindowsAndMessaging::*,
    },
};
const W: i32 = 740;
const H: i32 = 590;
const ID_PATH: u16 = 101;
const ID_BROWSE: u16 = 102;
const ID_BACK: u16 = 103;
const ID_NEXT: u16 = 104;
const ID_CANCEL: u16 = 105;
const ID_VISIT: u16 = 106;
const ID_FIRST: u16 = 200;
const WM_FINISHED: u32 = WM_APP + 1;
const OPTIONS: [(&str, &str, &str); 6] = [
    (
        "gta_hud",
        "GTA V HUD",
        "Миникарта, диалоги, настраиваемый прицел",
    ),
    (
        "modern_ui",
        "Modern UI",
        "Новый инвентарь, карта и игровые меню",
    ),
    ("gunplay", "Gunplay", "Хитмаркеры и обновлённая стрельба"),
    ("ragdoll", "Рэгдолл", "Физика падения персонажей"),
    ("carjack", "Угон транспорта", "Угон машины с водителем"),
    (
        "car_thief",
        "Угонщик + отмычки",
        "Задания и мини-игра замков",
    ),
];
const fn rgb(r: u8, g: u8, b: u8) -> u32 {
    r as u32 | (g as u32) << 8 | (b as u32) << 16
}
const BG: u32 = rgb(248, 250, 251);
const HEADER: u32 = rgb(16, 30, 40);
const TEXT: u32 = rgb(25, 41, 52);
const MUTED: u32 = rgb(85, 104, 116);
const ACCENT: u32 = rgb(0, 100, 92);
const WHITE: u32 = rgb(245, 251, 251);
fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}
fn display(p: &Path) -> String {
    let s = p.display().to_string();
    s.strip_prefix(r"\\?\").unwrap_or(&s).to_string()
}
unsafe fn text(h: HWND) -> String {
    let size = GetWindowTextLengthW(h);
    let mut b = vec![0u16; size as usize + 1];
    let n = GetWindowTextW(h, b.as_mut_ptr(), size + 1);
    String::from_utf16_lossy(&b[..n.max(0) as usize])
}
unsafe fn set_text(h: HWND, s: &str) {
    SetWindowTextW(h, wide(s).as_ptr());
}
thread_local! {static APP:RefCell<Option<App>>=const{RefCell::new(None)};}
struct App {
    hwnd: HWND,
    instance: HINSTANCE,
    scale: f64,
    page: u8,
    controls: Vec<HWND>,
    header: Vec<HWND>,
    muted: Vec<HWND>,
    path: HWND,
    status: HWND,
    next: HWND,
    checks: [HWND; 6],
    visit: HWND,
    selection: [bool; 6],
    folder: String,
    installing: bool,
    valid: bool,
    report: Option<install::Report>,
    result_error: Option<String>,
    font: HFONT,
    small: HFONT,
    title: HFONT,
    heading: HFONT,
    bg: HBRUSH,
    head_bg: HBRUSH,
}
impl App {
    fn px(&self, n: i32) -> i32 {
        (n as f64 * self.scale).round() as i32
    }
    unsafe fn new(hwnd: HWND, instance: HINSTANCE, scale: f64) -> Self {
        let font = mkfont(15, scale, false);
        let small = mkfont(13, scale, false);
        let title = mkfont(26, scale, true);
        let heading = mkfont(21, scale, true);
        Self {
            hwnd,
            instance,
            scale,
            page: 0,
            controls: vec![],
            header: vec![],
            muted: vec![],
            path: null_mut(),
            status: null_mut(),
            next: null_mut(),
            checks: [null_mut(); 6],
            visit: null_mut(),
            selection: [false; 6],
            folder: String::new(),
            installing: false,
            valid: false,
            report: None,
            result_error: None,
            font,
            small,
            title,
            heading,
            bg: CreateSolidBrush(BG),
            head_bg: CreateSolidBrush(HEADER),
        }
    }
    unsafe fn ctrl(
        &mut self,
        cls: &str,
        txt: &str,
        id: u16,
        x: i32,
        y: i32,
        w: i32,
        h: i32,
        style: u32,
        ex: u32,
        font: HFONT,
    ) -> HWND {
        let child = CreateWindowExW(
            ex,
            wide(cls).as_ptr(),
            wide(txt).as_ptr(),
            WS_CHILD | WS_VISIBLE | style,
            self.px(x),
            self.px(y),
            self.px(w),
            self.px(h),
            self.hwnd,
            id as usize as HMENU,
            self.instance,
            null(),
        );
        if !child.is_null() {
            SendMessageW(child, WM_SETFONT, font as usize, 1);
            self.controls.push(child);
        }
        child
    }
    unsafe fn label(&mut self, txt: &str, x: i32, y: i32, w: i32, h: i32, font: HFONT) -> HWND {
        self.ctrl("STATIC", txt, 0, x, y, w, h, 0, 0, font)
    }
    unsafe fn muted(&mut self, txt: &str, x: i32, y: i32, w: i32, h: i32) -> HWND {
        let z = self.label(txt, x, y, w, h, self.small);
        self.muted.push(z);
        z
    }
    unsafe fn button(
        &mut self,
        txt: &str,
        id: u16,
        x: i32,
        y: i32,
        w: i32,
        h: i32,
        default: bool,
    ) -> HWND {
        self.ctrl(
            "BUTTON",
            txt,
            id,
            x,
            y,
            w,
            h,
            WS_TABSTOP
                | if default {
                    BS_DEFPUSHBUTTON as u32
                } else {
                    BS_PUSHBUTTON as u32
                },
            0,
            self.font,
        )
    }
    unsafe fn checkbox(
        &mut self,
        txt: &str,
        id: u16,
        x: i32,
        y: i32,
        w: i32,
        h: i32,
        checked: bool,
    ) -> HWND {
        let z = self.ctrl(
            "BUTTON",
            txt,
            id,
            x,
            y,
            w,
            h,
            WS_TABSTOP | BS_AUTOCHECKBOX as u32,
            0,
            self.font,
        );
        SendMessageW(
            z,
            BM_SETCHECK,
            if checked {
                BST_CHECKED as usize
            } else {
                BST_UNCHECKED as usize
            },
            0,
        );
        z
    }
    unsafe fn clear(&mut self) {
        for h in self.controls.drain(..) {
            DestroyWindow(h);
        }
        self.header.clear();
        self.muted.clear();
        self.path = null_mut();
        self.status = null_mut();
        self.next = null_mut();
        self.checks = [null_mut(); 6];
        self.visit = null_mut();
    }
    unsafe fn chrome(&mut self, step: &str) {
        let a = self.label("BP-LUA  •  Установщик", 26, 14, 500, 35, self.title);
        let b = self.label(
            "0.1.0 RC4 EXPERIMENTAL   /   Xenus: Точка кипения",
            28,
            49,
            645,
            23,
            self.small,
        );
        let c = self.label(step, 630, 20, 90, 25, self.small);
        self.header.extend([a, b, c]);
    }
    unsafe fn footer(&mut self, back: bool, next: &str, cancel: bool) {
        if back {
            self.button("Назад", ID_BACK, 28, 535, 110, 34, false);
        }
        if cancel {
            self.button("Отмена", ID_CANCEL, 477, 535, 108, 34, false);
        }
        self.next = self.button(next, ID_NEXT, 596, 535, 116, 34, true);
    }
    unsafe fn render(&mut self) {
        // Recreate page controls without drawing partially-built content.
        SendMessageW(self.hwnd, WM_SETREDRAW, 0, 0);
        self.clear();
        match self.page {
            0 => {
                self.chrome("ШАГ 1 / 3");
                self.label("Выбор папки игры", 28, 112, 680, 33, self.heading);
                self.muted(
                    "Выберите любую установленную копию Xenus. Steam не требуется.",
                    28,
                    151,
                    675,
                    36,
                );
                self.label("Папка с XENUS.EXE", 28, 204, 680, 26, self.font);
                let path = self.folder.clone();
                self.path = self.ctrl(
                    "EDIT",
                    &path,
                    ID_PATH,
                    28,
                    234,
                    555,
                    34,
                    ES_AUTOHSCROLL as u32 | WS_TABSTOP,
                    WS_EX_CLIENTEDGE,
                    self.font,
                );
                self.button("Обзор…", ID_BROWSE, 596, 234, 116, 34, false);
                self.status = self.label("", 28, 285, 680, 60, self.font);
                self.muted("Файлы игры, сохранения и другие моды не удаляются. При обновлении заменённые файлы копируются в BP-LUA-backup.",28,360,675,65);
                self.footer(false, "Далее", true);
                self.validate();
            }
            1 => {
                self.chrome("ШАГ 2 / 3");
                self.label("Компоненты и моды", 28, 105, 680, 30, self.heading);
                self.muted(
                    "Обязательно: BP-LUA, ASI Loader, Lua-библиотеки и песочница.",
                    28,
                    141,
                    680,
                    24,
                );
                self.label("Официальные моды", 28, 173, 680, 25, self.font);
                for i in 0..3 {
                    let y = 203 + i as i32 * 36;
                    self.checks[i] = self.checkbox(
                        OPTIONS[i].1,
                        ID_FIRST + i as u16,
                        28,
                        y,
                        260,
                        27,
                        self.selection[i],
                    );
                    self.muted(OPTIONS[i].2, 292, y + 4, 415, 24);
                }
                self.label(
                    "Экспериментальные — по желанию",
                    28,
                    315,
                    680,
                    25,
                    self.font,
                );
                for i in 3..6 {
                    let y = 345 + (i - 3) as i32 * 36;
                    self.checks[i] = self.checkbox(
                        OPTIONS[i].1,
                        ID_FIRST + i as u16,
                        28,
                        y,
                        260,
                        27,
                        self.selection[i],
                    );
                    self.muted(OPTIONS[i].2, 292, y + 4, 415, 24);
                }
                self.muted("Не выбранные моды не устанавливаются и не удаляются. Экспериментальные моды могут работать нестабильно.",28,462,675,48);
                self.footer(true, "Установить", true);
            }
            2 => {
                self.chrome("ШАГ 3 / 3");
                self.label("Установка BP-LUA", 28, 112, 680, 33, self.heading);
                self.muted(
                    "Сначала проверяются пути. Существующие настройки и сохранения сохраняются.",
                    28,
                    153,
                    675,
                    50,
                );
                let folder = self.folder.clone();
                self.label(&folder, 28, 224, 680, 50, self.font);
                self.status = self.label("Копируются файлы…", 28, 300, 680, 50, self.heading);
                self.installing = true;
            }
            3 => {
                self.chrome("ГОТОВО");
                self.label("BP-LUA установлен", 28, 112, 680, 33, self.heading);
                let mut message = String::new();
                if let Some(r) = &self.report {
                    message = format!(
                        "Установлено файлов: {}. Без изменений: {}.\n{}",
                        r.installed, r.unchanged, self.folder
                    );
                    if let Some(b) = &r.backup {
                        message.push_str(&format!("\nРезервная копия: {}", display(b)))
                    }
                    if r.loader_kept {
                        message.push_str("\nСуществующий ASI-загрузчик оставлен без изменений.")
                    }
                }
                self.label(&message, 28, 170, 680, 145, self.font);
                self.muted("Запустите XENUS.EXE, когда будете готовы. F12 — перезагрузка модов; F10 — HUD (если старая конфигурация использует F10, измените ReloadKey).",28,340,680,60);
                self.visit = self.checkbox(
                    "Посетить GitHub для просмотра модов и обновлений",
                    ID_VISIT,
                    28,
                    432,
                    675,
                    32,
                    false,
                );
                self.footer(false, "Готово", false);
            }
            4 => {
                self.chrome("ОШИБКА");
                self.label(
                    "Не удалось установить BP-LUA",
                    28,
                    112,
                    680,
                    33,
                    self.heading,
                );
                let err = self.result_error.clone().unwrap_or_default();
                self.label(&err, 28, 165, 680, 240, self.font);
                self.footer(true, "Повторить", true);
            }
            _ => {}
        }
        SendMessageW(self.hwnd, WM_SETREDRAW, 1, 0);
        RedrawWindow(
            self.hwnd,
            null(),
            null_mut(),
            RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN,
        );
    }
    unsafe fn validate(&mut self) {
        if self.path.is_null() {
            return;
        }
        self.folder = text(self.path);
        match install::game_path(Path::new(&self.folder)) {
            Ok(p) => {
                self.valid = true;
                set_text(
                    self.status,
                    &format!("XENUS.EXE найден. Папка: {}", display(&p)),
                );
                EnableWindow(self.next, 1)
            }
            Err(e) => {
                self.valid = false;
                set_text(
                    self.status,
                    if self.folder.trim().is_empty() {
                        "Выберите папку с XENUS.EXE"
                    } else {
                        &e
                    },
                );
                EnableWindow(self.next, 0)
            }
        };
        InvalidateRect(self.status, null(), 1);
    }
    unsafe fn browse(&mut self) {
        let mut buf = vec![0u16; 4096];
        let filter: Vec<u16> = "Xenus (Xenus.exe)\0Xenus.exe\0Программы (*.exe)\0*.exe\0\0"
            .encode_utf16()
            .collect();
        let title = wide("Выберите XENUS.EXE");
        let mut of: OPENFILENAMEW = zeroed();
        of.lStructSize = size_of::<OPENFILENAMEW>() as u32;
        of.hwndOwner = self.hwnd;
        of.lpstrFilter = filter.as_ptr();
        of.lpstrFile = buf.as_mut_ptr();
        of.nMaxFile = buf.len() as u32;
        of.lpstrTitle = title.as_ptr();
        of.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
        if GetOpenFileNameW(&mut of) != 0 {
            let n = buf.iter().position(|&x| x == 0).unwrap_or(buf.len());
            let p = PathBuf::from(OsString::from_wide(&buf[..n]));
            if let Ok(g) = install::game_path(&p) {
                self.folder = display(&g);
                set_text(self.path, &self.folder);
            } else {
                set_text(self.path, &display(&p));
            }
            self.validate();
        }
    }
    unsafe fn save_checks(&mut self) {
        for i in 0..6 {
            if !self.checks[i].is_null() {
                self.selection[i] =
                    SendMessageW(self.checks[i], BM_GETCHECK, 0, 0) == BST_CHECKED as isize;
            }
        }
    }
    unsafe fn begin_install(&mut self) {
        self.save_checks();
        let root = match install::game_path(Path::new(&self.folder)) {
            Ok(v) => v,
            Err(e) => {
                MessageBoxW(
                    self.hwnd,
                    wide(&e).as_ptr(),
                    wide("BP-LUA").as_ptr(),
                    MB_OK | MB_ICONWARNING,
                );
                self.page = 0;
                self.render();
                return;
            }
        };
        if install::game_running() {
            MessageBoxW(
                self.hwnd,
                wide("Закройте Xenus перед установкой.").as_ptr(),
                wide("BP-LUA").as_ptr(),
                MB_OK | MB_ICONWARNING,
            );
            return;
        }
        let replace = if install::loader_conflict(&root) {
            let a=MessageBoxW(self.hwnd,wide("В папке игры уже есть другой dinput.dll. Сохранить его копию и заменить комплектным ASI Loader?\n\nНет — оставить существующий загрузчик.\nОтмена — вернуться.").as_ptr(),wide("Совместимость загрузчика").as_ptr(),MB_YESNOCANCEL|MB_ICONWARNING);
            if a == IDCANCEL {
                return;
            }
            a == IDYES
        } else {
            true
        };
        self.folder = display(&root);
        let selected: Vec<String> = OPTIONS
            .iter()
            .enumerate()
            .filter(|(i, _)| self.selection[*i])
            .map(|(_, x)| x.0.to_owned())
            .collect();
        self.page = 2;
        self.render();
        let hwnd = self.hwnd as usize;
        std::thread::spawn(move || {
            let result = std::panic::catch_unwind(|| install::install(&root, &selected, replace))
                .unwrap_or_else(|_| Err("Неожиданная ошибка установщика".into()));
            let boxed = Box::into_raw(Box::new(result));
            if PostMessageW(hwnd as HWND, WM_FINISHED, 0, boxed as LPARAM) == 0 {
                drop(Box::from_raw(boxed));
            }
        });
    }
    unsafe fn command(&mut self, id: u16, notify: u16) {
        if self.installing {
            return;
        }
        match id {
            ID_PATH if self.page == 0 && notify == EN_CHANGE as u16 => self.validate(),
            ID_BROWSE if self.page == 0 => self.browse(),
            ID_CANCEL => {
                DestroyWindow(self.hwnd);
            }
            ID_BACK => {
                if self.page == 1 {
                    self.save_checks();
                    self.page = 0
                } else if self.page == 4 {
                    self.page = 1
                }
                self.render()
            }
            ID_NEXT => match self.page {
                0 => {
                    self.validate();
                    if let Ok(p) = install::game_path(Path::new(&self.folder)) {
                        self.folder = display(&p);
                        self.page = 1;
                        self.render();
                    }
                }
                1 => self.begin_install(),
                3 => {
                    let visit = SendMessageW(self.visit, BM_GETCHECK, 0, 0) == BST_CHECKED as isize;
                    if visit {
                        if ShellExecuteW(
                            self.hwnd,
                            wide("open").as_ptr(),
                            wide("https://github.com/WastyDWL/BP-LUA/releases").as_ptr(),
                            null(),
                            null(),
                            SW_SHOWNORMAL,
                        ) as usize
                            <= 32
                        {
                            MessageBoxW(self.hwnd,wide("Не удалось открыть браузер. Адрес: https://github.com/WastyDWL/BP-LUA/releases").as_ptr(),wide("BP-LUA").as_ptr(),MB_OK|MB_ICONINFORMATION);
                        }
                    }
                    DestroyWindow(self.hwnd);
                }
                4 => {
                    self.page = 1;
                    self.render()
                }
                _ => {}
            },
            _ => {}
        }
    }
}
unsafe fn mkfont(size: i32, scale: f64, bold: bool) -> HFONT {
    CreateFontW(
        -((size as f64 * scale).round() as i32),
        0,
        0,
        0,
        if bold { 700 } else { 400 },
        0,
        0,
        0,
        DEFAULT_CHARSET as u32,
        OUT_DEFAULT_PRECIS as u32,
        CLIP_DEFAULT_PRECIS as u32,
        CLEARTYPE_QUALITY as u32,
        DEFAULT_PITCH as u32,
        wide("Segoe UI").as_ptr(),
    )
}
unsafe extern "system" fn wndproc(h: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    match msg {
        WM_COMMAND => {
            APP.with(|a| {
                if let Ok(mut a) = a.try_borrow_mut() {
                    if let Some(a) = a.as_mut() {
                        a.command((w & 0xffff) as u16, ((w >> 16) & 0xffff) as u16);
                    }
                }
            });
            0
        }
        WM_FINISHED => {
            let result = *Box::from_raw(l as *mut Result<install::Report, String>);
            APP.with(|a| {
                if let Some(a) = a.borrow_mut().as_mut() {
                    a.installing = false;
                    match result {
                        Ok(r) => {
                            a.report = Some(r);
                            a.page = 3
                        }
                        Err(e) => {
                            a.result_error = Some(e);
                            a.page = 4
                        }
                    }
                    a.render();
                }
            });
            0
        }
        WM_ERASEBKGND => {
            APP.with(|a| {
                if let Ok(a) = a.try_borrow() {
                    if let Some(a) = a.as_ref() {
                        let mut rc: RECT = zeroed();
                        GetClientRect(h, &mut rc);
                        FillRect(w as HDC, &rc, a.bg);
                        rc.bottom = a.px(84);
                        FillRect(w as HDC, &rc, a.head_bg);
                    }
                }
            });
            1
        }
        WM_CTLCOLORSTATIC | WM_CTLCOLORBTN => {
            let mut result = 0;
            APP.with(|a| {
                if let Ok(a) = a.try_borrow() {
                    if let Some(a) = a.as_ref() {
                        let hdr = a.header.contains(&(l as HWND));
                        SetTextColor(
                            w as HDC,
                            if hdr {
                                WHITE
                            } else if a.page == 0 && a.status == l as HWND {
                                if a.valid {
                                    ACCENT
                                } else if a.folder.trim().is_empty() {
                                    MUTED
                                } else {
                                    rgb(148, 52, 48)
                                }
                            } else if a.muted.contains(&(l as HWND)) {
                                MUTED
                            } else {
                                TEXT
                            },
                        );
                        SetBkColor(w as HDC, if hdr { HEADER } else { BG });
                        result = if hdr {
                            a.head_bg as LRESULT
                        } else {
                            a.bg as LRESULT
                        };
                    }
                }
            });
            if result != 0 {
                return result;
            }
            DefWindowProcW(h, msg, w, l)
        }
        WM_CLOSE => {
            let busy = APP.with(|a| {
                a.try_borrow()
                    .ok()
                    .and_then(|a| a.as_ref().map(|a| a.installing))
                    .unwrap_or(false)
            });
            if !busy {
                DestroyWindow(h);
            }
            0
        }
        WM_DESTROY => {
            PostQuitMessage(0);
            0
        }
        _ => DefWindowProcW(h, msg, w, l),
    }
}
fn cli(args: &[String]) -> Option<i32> {
    if args.get(1).map(|s| s.as_str()) != Some("--install-to") {
        return None;
    }
    let Some(path) = args.get(2) else {
        return Some(2);
    };
    let groups = args
        .windows(2)
        .find(|x| x[0] == "--mods")
        .map(|x| {
            x[1].split(',')
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();
    if groups.iter().any(|g| !OPTIONS.iter().any(|x| x.0 == g)) {
        return Some(2);
    }
    let replace = args.iter().any(|x| x == "--replace-loader");
    if !replace
        && install::game_path(Path::new(path))
            .ok()
            .is_some_and(|p| install::loader_conflict(&p))
    {
        return Some(3);
    }
    match install::install(Path::new(path), &groups, replace) {
        Ok(_) => Some(0),
        Err(_) => Some(1),
    }
}
fn main() {
    let args: Vec<String> = std::env::args().collect();
    if let Some(code) = cli(&args) {
        std::process::exit(code)
    }
    unsafe {
        SetProcessDPIAware();
        let dpi = GetDpiForSystem().max(96) as f64 / 96.0;
        let mut work: RECT = zeroed();
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &mut work as *mut _ as *mut _, 0);
        let scale = dpi
            .min(((work.right - work.left - 32) as f64 / W as f64).max(0.7))
            .min(((work.bottom - work.top - 50) as f64 / H as f64).max(0.7));
        let instance = GetModuleHandleW(null());
        let cls = wide("BPLuaSetupWindow");
        let mut wc: WNDCLASSW = zeroed();
        wc.lpfnWndProc = Some(wndproc);
        wc.hInstance = instance;
        wc.lpszClassName = cls.as_ptr();
        wc.hCursor = LoadCursorW(null_mut(), IDC_ARROW);
        wc.hIcon = LoadIconW(instance, 1usize as *const u16);
        wc.hbrBackground = (COLOR_WINDOW as usize + 1) as HBRUSH;
        RegisterClassW(&wc);
        let style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
        let mut rc = RECT {
            left: 0,
            top: 0,
            right: (W as f64 * scale) as i32,
            bottom: (H as f64 * scale) as i32,
        };
        AdjustWindowRectEx(&mut rc, style, 0, 0);
        let w = rc.right - rc.left;
        let h = rc.bottom - rc.top;
        let x = work.left + (work.right - work.left - w) / 2;
        let y = work.top + (work.bottom - work.top - h) / 2;
        let hwnd = CreateWindowExW(
            0,
            cls.as_ptr(),
            wide("Установка BP-LUA").as_ptr(),
            style,
            x,
            y,
            w,
            h,
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        if hwnd.is_null() {
            return;
        }
        APP.with(|a| {
            *a.borrow_mut() = Some(App::new(hwnd, instance, scale));
            a.borrow_mut().as_mut().unwrap().render();
        });
        ShowWindow(hwnd, SW_SHOW);
        UpdateWindow(hwnd);
        let mut msg: MSG = zeroed();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            if IsDialogMessageW(hwnd, &mut msg) == 0 {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
        APP.with(|a| {
            if let Some(a) = a.borrow_mut().take() {
                for font in [a.font, a.small, a.title, a.heading] {
                    DeleteObject(font);
                }
                DeleteObject(a.bg);
                DeleteObject(a.head_bg);
            }
        });
    }
}
