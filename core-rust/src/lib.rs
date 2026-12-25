//! BP-Lua native host runtime. Rust owns lifecycle, reload scheduling, clock,
//! reentrancy and cached input; the C ABI adapter owns only game/Lua FFI calls.
mod config;
mod events;
mod mods;
mod resources;
use std::{
    ffi::{c_char, c_void, CStr, CString},
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Callbacks {
    pub ctx: *mut c_void,
    pub create: unsafe extern "C" fn(*mut c_void) -> u8,
    pub load: unsafe extern "C" fn(*mut c_void) -> u8,
    pub shutdown: unsafe extern "C" fn(*mut c_void),
    pub destroy: unsafe extern "C" fn(*mut c_void),
    pub now: unsafe extern "C" fn(*mut c_void) -> f64,
    pub input: unsafe extern "C" fn(*mut c_void, *mut u8),
    pub game_start: unsafe extern "C" fn(*mut c_void, *const c_char),
    pub frame: unsafe extern "C" fn(*mut c_void, f64),
}
struct State {
    frames: u32,
    dt: f64,
    last: Option<f64>,
    pending: bool,
    reason: Option<CString>,
    reload_vk: i32,
    reload_previous: bool,
    current: [u8; 256],
    previous: [u8; 256],
}
impl State {
    const fn new() -> Self {
        Self {
            frames: 0,
            dt: 0.,
            last: None,
            pending: false,
            reason: None,
            reload_vk: 0,
            reload_previous: false,
            current: [0; 256],
            previous: [0; 256],
        }
    }
}
pub struct Runtime {
    state: Mutex<State>,
    active: AtomicBool,
    framing: AtomicBool,
    transition: AtomicBool,
}
struct Flag<'a>(&'a AtomicBool);
impl Drop for Flag<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release)
    }
}
impl Runtime {
    pub const fn new() -> Self {
        Self {
            state: Mutex::new(State::new()),
            active: AtomicBool::new(false),
            framing: AtomicBool::new(false),
            transition: AtomicBool::new(false),
        }
    }
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }
    fn enter(flag: &AtomicBool) -> Option<Flag<'_>> {
        flag.compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .ok()
            .map(|_| Flag(flag))
    }
    pub fn running(&self) -> bool {
        self.active.load(Ordering::Acquire)
    }
    fn frames(&self) -> u32 {
        self.lock().frames
    }
    fn dt(&self) -> f64 {
        self.lock().dt
    }
    fn key(&self, vk: i32, mode: u32) -> bool {
        if !(1..256).contains(&vk) {
            return false;
        }
        let s = self.lock();
        let i = vk as usize;
        let now = s.current[i] != 0;
        let prev = s.previous[i] != 0;
        match mode {
            1 => now && !prev,
            2 => !now && prev,
            _ => now,
        }
    }
    fn request(&self, reason: Option<CString>) {
        if self.running() {
            let mut s = self.lock();
            s.pending = true;
            if reason.is_some() {
                s.reason = reason;
            }
        }
    }
    fn update_key(&self, key: i32) {
        self.lock().reload_vk = key;
    }
    /// Callbacks are invoked with no Rust mutex held: Lua can call back into
    /// request_reload(), time.frame(), input.pressed() and related APIs.
    unsafe fn create(&self, c: &Callbacks) -> bool {
        if (c.create)(c.ctx) == 0 {
            return false;
        }
        self.active.store(true, Ordering::Release);
        if (c.load)(c.ctx) == 0 {
            self.active.store(false, Ordering::Release);
            (c.destroy)(c.ctx);
            return false;
        }
        true
    }
    unsafe fn destroy(&self, c: &Callbacks) {
        if self.running() {
            (c.shutdown)(c.ctx);
            self.active.store(false, Ordering::Release);
            (c.destroy)(c.ctx);
        }
    }
    pub unsafe fn start(&self, c: &Callbacks, key: i32) -> bool {
        let Some(_guard) = Self::enter(&self.transition) else {
            return self.running();
        };
        if self.running() {
            return true;
        }
        let mut fresh = State::new();
        fresh.reload_vk = key;
        *self.lock() = fresh;
        self.create(c)
    }
    pub unsafe fn stop(&self, c: &Callbacks) {
        let Some(_guard) = Self::enter(&self.transition) else {
            return;
        };
        self.destroy(c);
        let mut s = self.lock();
        s.pending = false;
        s.reason = None;
        s.reload_previous = false;
    }
    pub unsafe fn frame(&self, c: &Callbacks) {
        if !self.running() {
            return;
        }
        let Some(_frame) = Self::enter(&self.framing) else {
            return;
        };
        let (reload, reason) = {
            let mut s = self.lock();
            let reload = std::mem::take(&mut s.pending);
            let reason = if reload { s.reason.take() } else { None };
            (reload, reason)
        };
        if reload {
            let Some(_guard) = Self::enter(&self.transition) else {
                self.request(reason);
                return;
            };
            self.destroy(c);
            if !self.create(c) {
                return;
            }
            self.lock().last = None;
            if let Some(reason) = reason {
                if !reason.as_bytes().is_empty() {
                    (c.game_start)(c.ctx, reason.as_ptr());
                }
            }
        }
        if !self.running() {
            return;
        }
        let now = (c.now)(c.ctx);
        let mut keys = [0u8; 256];
        (c.input)(c.ctx, keys.as_mut_ptr());
        let dt = {
            let mut s = self.lock();
            s.dt = match s.last {
                Some(last) if now.is_finite() && last.is_finite() && now >= last => now - last,
                _ => 0.,
            };
            s.last = if now.is_finite() { Some(now) } else { None };
            s.frames = s.frames.saturating_add(1);
            s.previous = s.current;
            s.current = keys;
            if (1..255).contains(&s.reload_vk) {
                let down = s.current[s.reload_vk as usize] != 0;
                if down && !s.reload_previous {
                    s.pending = true;
                }
                s.reload_previous = down;
            }
            s.dt
        };
        (c.frame)(c.ctx, dt);
    }
}
static HOST: Runtime = Runtime::new();
fn fenced<T: Copy>(fallback: T, f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(fallback)
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_start(c: *const Callbacks, key: i32) -> u8 {
    fenced(0, || {
        c.as_ref().map(|c| HOST.start(c, key) as u8).unwrap_or(0)
    })
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_stop(c: *const Callbacks) {
    fenced((), || {
        if let Some(c) = c.as_ref() {
            HOST.stop(c)
        }
    })
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_frame(c: *const Callbacks) {
    fenced((), || {
        if let Some(c) = c.as_ref() {
            HOST.frame(c)
        }
    })
}
#[no_mangle]
pub extern "C" fn bp_rs_running() -> u8 {
    HOST.running() as u8
}
#[no_mangle]
pub extern "C" fn bp_rs_frames() -> u32 {
    fenced(0, || HOST.frames())
}
#[no_mangle]
pub extern "C" fn bp_rs_dt() -> f64 {
    fenced(0., || HOST.dt())
}
#[no_mangle]
pub extern "C" fn bp_rs_key(vk: i32, mode: u32) -> u8 {
    fenced(0, || HOST.key(vk, mode) as u8)
}
#[no_mangle]
pub extern "C" fn bp_rs_reload() {
    fenced((), || HOST.request(None))
}
#[no_mangle]
pub extern "C" fn bp_rs_reload_key(key: i32) {
    fenced((), || HOST.update_key(key))
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_reset(reason: *const c_char) {
    fenced((), || {
        let r = if reason.is_null() {
            None
        } else {
            Some(CStr::from_ptr(reason).to_owned())
        };
        HOST.request(r)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    struct Mock<'a> {
        rt: &'a Runtime,
        trace: Vec<&'static str>,
        clock: f64,
        down: bool,
        fail: bool,
        frame_reentry: bool,
        reset: Vec<u8>,
    }
    unsafe fn m<'a>(p: *mut c_void) -> &'a mut Mock<'a> {
        &mut *(p.cast())
    }
    unsafe extern "C" fn create(p: *mut c_void) -> u8 {
        let m = m(p);
        m.trace.push("create");
        (!m.fail) as u8
    }
    unsafe extern "C" fn load(p: *mut c_void) -> u8 {
        m(p).trace.push("load");
        1
    }
    unsafe extern "C" fn shutdown(p: *mut c_void) {
        m(p).trace.push("shutdown")
    }
    unsafe extern "C" fn destroy(p: *mut c_void) {
        m(p).trace.push("destroy")
    }
    unsafe extern "C" fn now(p: *mut c_void) -> f64 {
        let m = m(p);
        m.clock += 0.016;
        m.clock
    }
    unsafe extern "C" fn input(p: *mut c_void, keys: *mut u8) {
        *keys.add(0x79) = m(p).down as u8;
    }
    unsafe extern "C" fn game_start(p: *mut c_void, r: *const c_char) {
        let m = m(p);
        m.trace.push("game_start");
        m.reset = CStr::from_ptr(r).to_bytes().to_vec()
    }
    unsafe extern "C" fn frame(p: *mut c_void, _: f64) {
        let m = m(p);
        m.trace.push("frame");
        if m.frame_reentry {
            m.rt.request(None);
        }
    }
    fn callbacks(m: &mut Mock<'_>) -> Callbacks {
        Callbacks {
            ctx: m as *mut _ as *mut c_void,
            create,
            load,
            shutdown,
            destroy,
            now,
            input,
            game_start,
            frame,
        }
    }
    #[test]
    fn lifecycle_and_reentry_order() {
        let rt = Runtime::new();
        let mut m = Mock {
            rt: &rt,
            trace: vec![],
            clock: 0.,
            down: false,
            fail: false,
            frame_reentry: false,
            reset: vec![],
        };
        let c = callbacks(&mut m);
        unsafe {
            assert!(rt.start(&c, 0x79));
            rt.frame(&c);
            assert_eq!(rt.frames(), 1);
            assert_eq!(rt.dt(), 0.);
            m.down = true;
            rt.frame(&c);
            assert!(rt.key(0x79, 1));
            rt.frame(&c);
            assert_eq!(&m.trace[4..8], &["shutdown", "destroy", "create", "load"]);
            assert_eq!(rt.dt(), 0.);
            m.down = false;
            rt.frame(&c);
            assert!(rt.key(0x79, 2));
            rt.request(Some(CString::new("load").unwrap()));
            rt.frame(&c);
            assert_eq!(m.reset, b"load");
            assert_eq!(&m.trace[m.trace.len() - 2..], &["game_start", "frame"]);
            m.frame_reentry = true;
            rt.frame(&c);
            rt.stop(&c);
            assert!(!rt.running());
            assert!(rt.start(&c, 0));
            m.frame_reentry = false;
            let n = m.trace.len();
            rt.frame(&c);
            assert_eq!(&m.trace[n..], &["frame"]);
            rt.stop(&c);
        }
    }
    #[test]
    fn failed_create_never_runs_frames() {
        let rt = Runtime::new();
        let mut m = Mock {
            rt: &rt,
            trace: vec![],
            clock: 0.,
            down: false,
            fail: true,
            frame_reentry: false,
            reset: vec![],
        };
        let c = callbacks(&mut m);
        unsafe {
            assert!(!rt.start(&c, 0));
            rt.frame(&c);
            assert_eq!(m.trace, vec!["create"]);
            assert!(!rt.running());
            m.fail = false;
            assert!(rt.start(&c, 0));
            rt.stop(&c);
        }
    }
}
