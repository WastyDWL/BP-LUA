//! INI parsing, defaults and bounds validation live in Rust. Win32 file access remains native.
use std::ffi::{c_char, c_void, CString};
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct IniConfig {
    pub reload_vk: i32,
    pub disable_frame_hook: i32,
    pub disable_console_hook: i32,
    pub disable_event_hooks: i32,
    pub disable_gui: i32,
    pub disable_hud_hooks: i32,
    pub disable_file_override: i32,
    pub reset_on_new_game: i32,
    pub log_first_calls: i32,
    pub wait_game_seconds: i32,
    pub callback_instruction_budget: i32,
    pub load_instruction_budget: i32,
    pub lua_unsafe_os: i32,
    pub safe_fullscreen: i32,
}
impl Default for IniConfig {
    fn default() -> Self {
        Self {
            reload_vk: 121,
            disable_frame_hook: 0,
            disable_console_hook: 0,
            disable_event_hooks: 0,
            disable_gui: 0,
            disable_hud_hooks: 0,
            disable_file_override: 0,
            reset_on_new_game: 1,
            log_first_calls: 3,
            wait_game_seconds: 60,
            callback_instruction_budget: 5000000,
            load_instruction_budget: 30000000,
            lua_unsafe_os: 0,
            safe_fullscreen: 1,
        }
    }
}
fn trim(s: &[u8]) -> &[u8] {
    let a = s
        .iter()
        .position(|v| !v.is_ascii_whitespace())
        .unwrap_or(s.len());
    let b = s
        .iter()
        .rposition(|v| !v.is_ascii_whitespace())
        .map(|i| i + 1)
        .unwrap_or(a);
    &s[a..b]
}
fn boolean(v: &[u8]) -> Option<i32> {
    match v.to_ascii_lowercase().as_slice() {
        b"1" | b"true" | b"yes" | b"on" => Some(1),
        b"0" | b"false" | b"no" | b"off" => Some(0),
        _ => None,
    }
}
fn integer(v: &[u8], lo: i32, hi: i32) -> Option<i32> {
    let s = std::str::from_utf8(v).ok()?;
    let (sign, s) = if let Some(s) = s.strip_prefix('-') {
        (-1i64, s)
    } else {
        (1, s.strip_prefix('+').unwrap_or(s))
    };
    let (radix, s) = if let Some(s) = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")) {
        (16, s)
    } else if s.len() > 1 && s.starts_with('0') {
        (8, s)
    } else {
        (10, s)
    };
    if s.is_empty() || s.starts_with('+') || s.starts_with('-') {
        return None;
    }
    let n = i64::from_str_radix(s, radix).ok()?.checked_mul(sign)?;
    if n < (lo as i64) || n > (hi as i64) {
        None
    } else {
        Some(n as i32)
    }
}
fn parse(bytes: &[u8], mut diagnostic: impl FnMut(&[u8], u8)) -> IniConfig {
    let mut c = IniConfig::default();
    for line in bytes.split(|&v| v == b'\n') {
        let line = trim(line);
        if line.is_empty() || matches!(line[0], b';' | b'#' | b'[') {
            continue;
        }
        let Some(eq) = line.iter().position(|&b| b == b'=') else {
            continue;
        };
        let key = trim(&line[..eq]).to_ascii_lowercase();
        let value = trim(&line[eq + 1..]);
        let valid = match key.as_slice() {
            b"reloadkey" => integer(value, 0, 254).map(|v| c.reload_vk = v),
            b"disableframehook" => boolean(value).map(|v| c.disable_frame_hook = v),
            b"disableconsolehook" => boolean(value).map(|v| c.disable_console_hook = v),
            b"disableeventhooks" => boolean(value).map(|v| c.disable_event_hooks = v),
            b"disablegui" => boolean(value).map(|v| c.disable_gui = v),
            b"disablehudhooks" => boolean(value).map(|v| c.disable_hud_hooks = v),
            b"disablefileoverride" => boolean(value).map(|v| c.disable_file_override = v),
            b"resetonnewgame" => boolean(value).map(|v| c.reset_on_new_game = v),
            b"logfirstcalls" => integer(value, 0, 100).map(|v| c.log_first_calls = v),
            b"waitgameseconds" => integer(value, 0, 300).map(|v| c.wait_game_seconds = v),
            b"callbackinstructionbudget" => {
                integer(value, 0, 100000000).map(|v| c.callback_instruction_budget = v)
            }
            b"loadinstructionbudget" => {
                integer(value, 0, 100000000).map(|v| c.load_instruction_budget = v)
            }
            b"luaunsafeos" => boolean(value).map(|v| c.lua_unsafe_os = v),
            b"safefullscreen" => boolean(value).map(|v| c.safe_fullscreen = v),
            _ => {
                diagnostic(&key, 2);
                continue;
            }
        };
        if valid.is_none() {
            diagnostic(&key, 1);
        }
    }
    c
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_parse_ini(
    data: *const u8,
    len: usize,
    out: *mut IniConfig,
    ctx: *mut c_void,
    diag: unsafe extern "C" fn(*mut c_void, *const c_char, u8),
) -> u8 {
    super::fenced(0, || {
        let Some(out) = out.as_mut() else {
            return 0;
        };
        if len != 0 && data.is_null() {
            return 0;
        }
        let bytes = if len == 0 {
            &[][..]
        } else {
            std::slice::from_raw_parts(data, len)
        };
        *out = parse(bytes, |key, kind| {
            if let Ok(key) = CString::new(key) {
                diag(ctx, key.as_ptr(), kind)
            }
        });
        1
    })
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn retains_valid_values_and_limits() {
        let mut warnings = Vec::new();
        let c=parse(b"[core]\nReloadKey=0x79\r\nDisableGui=on\nWaitGameSeconds=4294967296\nLogFirstCalls=010\nResetOnNewGame=no\nResetOnNewGame=bad\nUNKNOWN=12\nCallbackInstructionBudget=+0",|k,t|warnings.push((k.to_vec(),t)));
        assert_eq!(c.reload_vk, 121);
        assert_eq!(c.disable_gui, 1);
        assert_eq!(c.wait_game_seconds, 60);
        assert_eq!(c.log_first_calls, 8);
        assert_eq!(c.reset_on_new_game, 0);
        assert_eq!(c.callback_instruction_budget, 0);
        assert_eq!(warnings.len(), 3);
    }
}
