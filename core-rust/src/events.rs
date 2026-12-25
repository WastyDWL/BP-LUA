//! Rust owns event registration, scheduling and failure isolation. Lua functions
//! remain referenced by the native adapter; no Lua call crosses a Rust frame.
use std::{
    collections::HashMap,
    ffi::{c_char, c_int, CStr, CString},
    sync::{Arc, Mutex, OnceLock},
};
struct Listener {
    reference: c_int,
    identity: usize,
    owner: Arc<CString>,
    fails: u8,
    event: Vec<u8>,
}
#[derive(Default)]
struct Bus {
    listeners: HashMap<u64, Listener>,
    events: HashMap<Vec<u8>, Vec<u64>>,
    next: u64,
    depth: usize,
    event_depth: HashMap<Vec<u8>, usize>,
    generation: u64,
}
struct Dispatch {
    event: Vec<u8>,
    ids: Vec<u64>,
    index: usize,
    generation: u64,
    owner: Option<Arc<CString>>,
}
impl Bus {
    fn add(&mut self, event: &[u8], owner: &CStr, identity: usize, reference: c_int) -> bool {
        if reference <= 0 {
            return false;
        }
        let Some(id) = self.next.checked_add(1) else {
            return false;
        };
        self.next = id;
        self.listeners.insert(
            id,
            Listener {
                reference,
                identity,
                owner: Arc::new(owner.to_owned()),
                fails: 0,
                event: event.to_vec(),
            },
        );
        self.events.entry(event.to_vec()).or_default().push(id);
        true
    }
    fn remove(&mut self, id: u64) -> c_int {
        let Some(l) = self.listeners.remove(&id) else {
            return 0;
        };
        if let Some(ids) = self.events.get_mut(&l.event) {
            ids.retain(|&v| v != id);
            if ids.is_empty() {
                self.events.remove(&l.event);
            }
        }
        l.reference
    }
    fn off(&mut self, event: &[u8], identity: usize) -> c_int {
        let id = self.events.get(event).and_then(|ids| {
            ids.iter().copied().find(|id| {
                self.listeners
                    .get(id)
                    .is_some_and(|l| l.identity == identity)
            })
        });
        id.map(|id| self.remove(id)).unwrap_or(0)
    }
    fn rollback(&mut self, owner: &CStr) -> c_int {
        let id = self.listeners.iter().find_map(|(&id, l)| {
            if l.owner.as_c_str() == owner {
                Some(id)
            } else {
                None
            }
        });
        id.map(|id| self.remove(id)).unwrap_or(0)
    }
    fn begin(&mut self, event: &[u8]) -> Result<Option<Dispatch>, ()> {
        let Some(ids) = self.events.get(event) else {
            return Ok(None);
        };
        let depth = self.event_depth.get(event).copied().unwrap_or(0);
        if self.depth >= 64 || depth >= 32 {
            return Err(());
        }
        let snapshot = Dispatch {
            event: event.to_vec(),
            ids: ids.clone(),
            index: 0,
            generation: self.generation,
            owner: None,
        };
        self.depth += 1;
        self.event_depth.insert(event.to_vec(), depth + 1);
        Ok(Some(snapshot))
    }
    fn next(&self, s: &mut Dispatch) -> Option<(u64, c_int, *const c_char)> {
        if s.generation != self.generation {
            return None;
        }
        while s.index < s.ids.len() {
            let id = s.ids[s.index];
            s.index += 1;
            if let Some(l) = self.listeners.get(&id) {
                s.owner = Some(l.owner.clone());
                return Some((id, l.reference, s.owner.as_ref().unwrap().as_ptr()));
            }
        }
        None
    }
    fn result(&mut self, id: u64, ok: bool) -> c_int {
        let Some(l) = self.listeners.get_mut(&id) else {
            return 0;
        };
        if ok {
            l.fails = 0;
        } else {
            l.fails = l.fails.saturating_add(1);
            if l.fails >= 5 {
                return self.remove(id);
            }
        }
        0
    }
    fn end(&mut self, s: &Dispatch) {
        if s.generation != self.generation {
            return;
        }
        self.depth = self.depth.saturating_sub(1);
        if let Some(depth) = self.event_depth.get_mut(&s.event) {
            *depth = depth.saturating_sub(1);
            if *depth == 0 {
                self.event_depth.remove(&s.event);
            }
        }
    }
    fn clear(&mut self) {
        let generation = self.generation.wrapping_add(1);
        let next = self.next;
        *self = Self {
            generation,
            next,
            ..Self::default()
        };
    }
}
static BUS: OnceLock<Mutex<Bus>> = OnceLock::new();
fn bus() -> std::sync::MutexGuard<'static, Bus> {
    BUS.get_or_init(|| Mutex::new(Bus::default()))
        .lock()
        .unwrap_or_else(|e| e.into_inner())
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_event_on(
    event: *const c_char,
    owner: *const c_char,
    identity: usize,
    reference: c_int,
) -> u8 {
    super::fenced(0, || {
        if event.is_null() || owner.is_null() {
            return 0;
        }
        bus().add(
            CStr::from_ptr(event).to_bytes(),
            CStr::from_ptr(owner),
            identity,
            reference,
        ) as u8
    })
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_event_off(event: *const c_char, identity: usize) -> c_int {
    super::fenced(0, || {
        if event.is_null() {
            0
        } else {
            bus().off(CStr::from_ptr(event).to_bytes(), identity)
        }
    })
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_event_rollback(owner: *const c_char) -> c_int {
    super::fenced(0, || {
        if owner.is_null() {
            0
        } else {
            bus().rollback(CStr::from_ptr(owner))
        }
    })
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_event_begin(
    event: *const c_char,
    rejected: *mut u8,
) -> *mut std::ffi::c_void {
    super::fenced(std::ptr::null_mut(), || {
        if event.is_null() {
            return std::ptr::null_mut();
        }
        if let Some(r) = rejected.as_mut() {
            *r = 0;
        }
        match bus().begin(CStr::from_ptr(event).to_bytes()) {
            Ok(Some(s)) => Box::into_raw(Box::new(s)).cast(),
            Ok(None) => std::ptr::null_mut(),
            Err(()) => {
                if let Some(r) = rejected.as_mut() {
                    *r = 1;
                }
                std::ptr::null_mut()
            }
        }
    })
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_event_next(
    snapshot: *mut std::ffi::c_void,
    id: *mut u64,
    owner: *mut *const c_char,
) -> c_int {
    super::fenced(0, || {
        let (Some(s), Some(id), Some(owner)) = (
            snapshot.cast::<Dispatch>().as_mut(),
            id.as_mut(),
            owner.as_mut(),
        ) else {
            return 0;
        };
        if let Some((i, r, o)) = bus().next(s) {
            *id = i;
            *owner = o;
            r
        } else {
            0
        }
    })
}
#[no_mangle]
pub extern "C" fn bp_rs_event_result(id: u64, ok: u8) -> c_int {
    super::fenced(0, || bus().result(id, ok != 0))
}
#[no_mangle]
pub unsafe extern "C" fn bp_rs_event_end(snapshot: *mut std::ffi::c_void) {
    super::fenced((), || {
        if !snapshot.is_null() {
            let s = Box::from_raw(snapshot.cast::<Dispatch>());
            bus().end(&s);
        }
    })
}
#[no_mangle]
pub extern "C" fn bp_rs_event_clear() {
    super::fenced((), || bus().clear())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reentrant_mutation_and_ref_reuse() {
        let mut b = Bus::default();
        let owner = CString::new("mod").unwrap();
        b.add(b"x", &owner, 1, 1);
        b.add(b"x", &owner, 2, 2);
        let mut s = b.begin(b"x").unwrap().unwrap();
        let (id, r, _) = b.next(&mut s).unwrap();
        assert_eq!(r, 1);
        assert_eq!(b.off(b"x", 2), 2);
        b.add(b"x", &owner, 3, 2);
        assert!(b.next(&mut s).is_none());
        let mut nested = b.begin(b"x").unwrap().unwrap();
        assert_eq!(b.next(&mut nested).unwrap().1, 1);
        assert_eq!(b.next(&mut nested).unwrap().1, 2);
        b.end(&nested);
        for _ in 0..4 {
            assert_eq!(b.result(id, false), 0);
        }
        assert_eq!(b.result(id, false), 1);
        b.end(&s);
        assert_eq!(b.rollback(&owner), 2);
        assert_eq!(b.rollback(&owner), 0);
        assert!(b.begin(b"x").unwrap().is_none());
    }
    #[test]
    fn recursion_limit_and_generation() {
        let mut b = Bus::default();
        let o = CString::new("m").unwrap();
        b.add(b"x", &o, 1, 1);
        let mut stack = Vec::new();
        for _ in 0..32 {
            stack.push(b.begin(b"x").unwrap().unwrap());
        }
        assert!(b.begin(b"x").is_err());
        let mut s = stack.pop().unwrap();
        b.clear();
        assert!(b.next(&mut s).is_none());
        b.end(&s);
        assert_eq!(b.depth, 0);
    }
}
