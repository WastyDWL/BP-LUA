//! Native allocations are made and freed by the same C++ CRT. Rust owns their
//! registration, byte accounting, double-free protection and drain policy.
use std::{
    collections::HashMap,
    sync::{Mutex, OnceLock},
};
#[derive(Default)]
struct Allocations {
    owned: HashMap<usize, usize>,
    bytes: u64,
}
impl Allocations {
    fn insert(&mut self, addr: usize, size: usize) -> bool {
        if addr == 0 || size == 0 || self.owned.contains_key(&addr) {
            return false;
        }
        self.owned.insert(addr, size);
        self.bytes = self.bytes.saturating_add(size as u64);
        true
    }
    fn remove(&mut self, addr: usize) -> bool {
        if let Some(size) = self.owned.remove(&addr) {
            self.bytes = self.bytes.saturating_sub(size as u64);
            true
        } else {
            false
        }
    }
    fn take(&mut self) -> usize {
        let addr = self.owned.keys().next().copied().unwrap_or(0);
        if addr != 0 {
            self.remove(addr);
        }
        addr
    }
}
static ALLOC: OnceLock<Mutex<Allocations>> = OnceLock::new();
fn alloc() -> std::sync::MutexGuard<'static, Allocations> {
    ALLOC
        .get_or_init(|| Mutex::new(Allocations::default()))
        .lock()
        .unwrap_or_else(|e| e.into_inner())
}
#[no_mangle]
pub extern "C" fn bp_rs_alloc_register(addr: usize, size: usize) -> u8 {
    super::fenced(0, || alloc().insert(addr, size) as u8)
}
#[no_mangle]
pub extern "C" fn bp_rs_alloc_remove(addr: usize) -> u8 {
    super::fenced(0, || alloc().remove(addr) as u8)
}
#[no_mangle]
pub extern "C" fn bp_rs_alloc_take() -> usize {
    super::fenced(0, || alloc().take())
}
#[no_mangle]
pub extern "C" fn bp_rs_alloc_count() -> usize {
    super::fenced(0, || alloc().owned.len())
}
#[no_mangle]
pub extern "C" fn bp_rs_alloc_bytes() -> u64 {
    super::fenced(0, || alloc().bytes)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn no_double_free_account_and_drain() {
        let mut a = Allocations::default();
        assert!(a.insert(0x10, 1024));
        assert!(!a.insert(0x10, 16));
        assert!(a.insert(0x20, 4096));
        assert_eq!(a.bytes, 5120);
        assert!(a.remove(0x10));
        assert!(!a.remove(0x10));
        assert_eq!(a.take(), 0x20);
        assert_eq!(a.bytes, 0);
        assert_eq!(a.take(), 0);
    }
}
