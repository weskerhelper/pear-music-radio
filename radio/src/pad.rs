//! Hold D-pad Left and double-press RT for the next song or LT for the previous song.
//! Read the controller only while the game window is in front:
//! through XInput (as larp reads it), or, for those two, which are not XInput devices and which vodka reads over HID, from their HID
//! reports (hidpad.rs). link.rs acts on a press only while the game plays our station. `controller_skip = false` in
//! ytm_pear_radio.toml turns it off.

use crate::log;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::Mutex;
use std::thread::JoinHandle;
use std::time::{Duration, Instant};
use windows_sys::Win32::Foundation::WAIT_OBJECT_0;
use windows_sys::Win32::Foundation::{FreeLibrary, HMODULE};
use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
use windows_sys::Win32::System::Threading::WaitForSingleObject;
use windows_sys::Win32::UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowThreadProcessId};

// XINPUT_GAMEPAD wButtons (hidpad.rs reports a DualSense or DualShock 4 in the same layout)
pub(crate) const DPAD_LEFT: u16 = 0x0004;
pub(crate) const B: u16 = 0x2000;
pub(crate) const X: u16 = 0x4000;
// Internal input bits. XInput reports the analog triggers separately.
pub(crate) const LEFT_TRIGGER: u16 = 0x0400;
pub(crate) const RIGHT_TRIGGER: u16 = 0x0800;
const TRIGGER_THRESHOLD: u8 = 30;
/// A press waits this long for link.rs (a busy tick can take a moment); older ones are dropped, never acted on late.
const FRESH: Duration = Duration::from_secs(2);
const POLL: Duration = Duration::from_millis(10);
/// Two distinct trigger presses must finish within this window; a release is required between them.
const DOUBLE_TAP: Duration = Duration::from_millis(450);
/// An empty controller slot is slow to ask (XInput); empty ones are looked at this often.
const SCAN: Duration = Duration::from_secs(2);

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Skip { Next, Previous }

static STOP: AtomicBool = AtomicBool::new(false);
// Phone prompt family: 0 unknown/auto, 1 Xbox, 2 PlayStation, 3 keyboard override.
static PAD_KIND: AtomicU32 = AtomicU32::new(0);
static PAD_ACTIVITY_MS: AtomicU64 = AtomicU64::new(0);
static PROMPT_OVERRIDE: AtomicU32 = AtomicU32::new(0);
#[link(name = "kernel32")]
extern "system" { fn GetTickCount64() -> u64; }
#[no_mangle]
pub extern "system" fn vi_phone_pad_kind() -> u32 { PAD_KIND.load(Ordering::Relaxed) }
#[no_mangle]
pub extern "system" fn vi_phone_pad_activity_ms() -> u64 { PAD_ACTIVITY_MS.load(Ordering::Relaxed) }
#[no_mangle]
pub extern "system" fn vi_phone_prompt_override() -> u32 { PROMPT_OVERRIDE.load(Ordering::Relaxed) }
pub fn set_prompt_override(kind: u32) { PROMPT_OVERRIDE.store(kind.min(3), Ordering::Relaxed); }
static THREAD: Mutex<Option<JoinHandle<()>>> = Mutex::new(None);
static PRESSES: Mutex<Vec<(Instant, Skip)>> = Mutex::new(Vec::new());

/// XINPUT_STATE
#[repr(C)]
#[derive(Default)]
struct State { packet: u32, buttons: u16, lt: u8, rt: u8, lx: i16, ly: i16, rx: i16, ry: i16 }
type GetState = unsafe extern "system" fn(u32, *mut State) -> u32;

fn presses() -> std::sync::MutexGuard<'static, Vec<(Instant, Skip)>> { PRESSES.lock().unwrap_or_else(|p| p.into_inner()) }

/// The presses waiting for link.rs, oldest first, with when each was made; each is handed out once.
pub fn take() -> Vec<(Instant, Skip)> {
    presses().drain(..).filter(|(t, _)| fresh(*t)).collect()
}

/// A press made at `t` may still be acted on (link.rs checks again right before it skips).
pub fn fresh(t: Instant) -> bool { t.elapsed() < FRESH }

/// A press is waiting (link.rs then ticks at once).
pub fn pending() -> bool { presses().iter().any(|(t, _)| fresh(*t)) }

pub fn start() {
    let mut t = match THREAD.lock() { Ok(t) => t, Err(_) => return };
    // an unload has begun (vi_link_stop): nothing new starts (checked under the lock stop() takes)
    if t.is_some() || crate::QUIT.load(Ordering::SeqCst) { return; }
    STOP.store(false, Ordering::SeqCst);
    match std::thread::Builder::new().name("vi_radio pad".into()).spawn(run) {
        Ok(h) => { *t = Some(h); }
        Err(e) => log(&format!("pad: thread spawn failed: {e}")),
    }
}

/// Stop the thread and wait for it (up to 5 s). true = gone.
pub fn stop() -> bool {
    STOP.store(true, Ordering::SeqCst);
    let h = match THREAD.lock() { Ok(mut t) => t.take(), Err(_) => return false };
    let Some(h) = h else { return true };
    use std::os::windows::io::AsRawHandle;
    if unsafe { WaitForSingleObject(h.as_raw_handle() as _, 5000) } != WAIT_OBJECT_0 {
        log("pad: thread did not stop within 5 s");
        if let Ok(mut t) = THREAD.lock() { *t = Some(h); }
        return false;
    }
    let _ = h.join();
    PAD_KIND.store(0, Ordering::Relaxed);
    true
}

/// XInput, loaded here (no import of ours, so no load failure where it is missing); run() frees it when it ends.
fn xinput() -> Option<(HMODULE, GetState)> {
    for name in ["xinput1_4.dll", "xinput9_1_0.dll"] {
        let w: Vec<u16> = name.encode_utf16().chain(Some(0)).collect();
        unsafe {
            let m = LoadLibraryW(w.as_ptr());
            if m.is_null() { continue; }
            if let Some(f) = GetProcAddress(m, b"XInputGetState\0".as_ptr()) {
                return Some((m, std::mem::transmute::<unsafe extern "system" fn() -> isize, GetState>(f)));
            }
            FreeLibrary(m);
        }
    }
    None
}

/// The foreground window belongs to this process (the game), so a press meant for another window is not taken.
fn game_in_front() -> bool {
    unsafe {
        let w = GetForegroundWindow();
        if w.is_null() { return false; }
        let mut pid = 0u32;
        GetWindowThreadProcessId(w, &mut pid);
        pid == std::process::id()
    }
}

/// Detect a fresh trigger press while D-pad Left is held.
#[derive(Default)]
struct DoubleTap {
    first: [Option<Instant>; 2],
}

impl DoubleTap {
    fn update(&mut self, last: u16, now: u16, at: Instant) -> Vec<Skip> {
        // Releasing the radio-wheel button cancels an unfinished gesture.
        if now & DPAD_LEFT == 0 {
            self.first = [None, None];
            return Vec::new();
        }
        let down = now & !last;
        let mut result = Vec::new();
        for (index, (bit, action)) in [(LEFT_TRIGGER, Skip::Previous), (RIGHT_TRIGGER, Skip::Next)].into_iter().enumerate() {
            if down & bit == 0 { continue; }
            if self.first[index].is_some_and(|first| at.duration_since(first) <= DOUBLE_TAP) {
                result.push(action);
                self.first[index] = None;
            } else {
                self.first[index] = Some(at);
            }
        }
        result
    }
}

/// Queues the skips a new reading asks for (only while the game window is in front).
fn note(taps: &mut DoubleTap, last: u16, now: u16, front: bool) {
    if !front { taps.first = [None, None]; return; }
    let new = taps.update(last, now, Instant::now());
    if new.is_empty() { return; }
    let mut p = presses();
    p.retain(|(t, _)| t.elapsed() < FRESH); // none taken (the link thread gone): no pile-up
    p.extend(new.into_iter().map(|s| (Instant::now(), s)));
}

fn run() {
    let xi = xinput();
    match xi { Some(_) => log("pad: hold D-pad Left and double-press RT for next song or LT for previous"),
               None => log("pad: XInput not found (a DualSense or DualShock 4 is still read over HID)") }
    log("pad: PlayStation: hold D-pad Left and double-press R2 for next song or L2 for previous");
    let mut last = [0u16; 4];
    let mut taps: [DoubleTap; 4] = std::array::from_fn(|_| DoubleTap::default());
    let mut last_packet = [0u32; 4];
    let mut connected = [false; 4];
    // a DualSense or DualShock 4 is not an XInput device and vodka reads it over HID (hidpad.rs); read here only
    // while no XInput pad is connected, or a pad seen both ways would skip twice for one press
    let mut hid: Option<crate::hidpad::Hid> = None;
    let mut hid_last: Option<u16> = None; // None: the first reading is the baseline
    let mut hid_taps = DoubleTap::default();
    let mut hid_err = String::new();
    let mut next_scan = Instant::now();
    while !STOP.load(Ordering::SeqCst) {
        let scan = Instant::now() >= next_scan;
        if scan { next_scan = Instant::now() + SCAN; }
        let front = game_in_front();
        if let Some((_, get)) = xi {
            for i in 0..4 {
                if !connected[i] && !scan { continue; }
                let mut s = State::default();
                let ok = unsafe { get(i as u32, &mut s) } == 0;
                if ok && front && s.packet != last_packet[i] &&
                    (s.buttons != 0 || s.lt > TRIGGER_THRESHOLD || s.rt > TRIGGER_THRESHOLD ||
                     s.lx.unsigned_abs() > 8000 || s.ly.unsigned_abs() > 8000 ||
                     s.rx.unsigned_abs() > 8000 || s.ry.unsigned_abs() > 8000) {
                    PAD_ACTIVITY_MS.store(unsafe { GetTickCount64() }, Ordering::Relaxed);
                }
                if ok { last_packet[i] = s.packet; }
                let now = if ok {
                    let mut buttons = s.buttons & (DPAD_LEFT | B | X);
                    if s.lt > TRIGGER_THRESHOLD { buttons |= LEFT_TRIGGER; }
                    if s.rt > TRIGGER_THRESHOLD { buttons |= RIGHT_TRIGGER; }
                    buttons
                } else { 0 };
                if ok != connected[i] {
                    log(&format!("pad: controller {} {}", i + 1, if ok { "connected" } else { "gone" }));
                    connected[i] = ok;
                    // the first reading is the baseline: buttons already down then (held through a reconnect, or at
                    // start) are not new presses
                    last[i] = now;
                    taps[i] = DoubleTap::default();
                    continue;
                }
                note(&mut taps[i], last[i], now, front);
                last[i] = now;
            }
        }
        if connected.iter().any(|&c| c) {
            if let Some(h) = hid.take() { log(&format!("pad: an XInput controller is connected; the {} is no longer read over HID", h.name())); }
        } else {
            if hid.is_none() && scan {
                match crate::hidpad::Hid::open() {
                    Ok(Some(h)) => { hid = Some(h); hid_last = None; hid_taps = DoubleTap::default(); hid_err.clear(); }
                    Ok(None) => hid_err.clear(),
                    Err(e) => if e != hid_err { log(&format!("pad: controller found but not readable: {e}")); hid_err = e; },
                }
            }
            if let Some(h) = hid.as_mut() {
                match h.poll() {
                    Ok(Some(now)) => {
                        if front && now != 0 && hid_last != Some(now) {
                            PAD_ACTIVITY_MS.store(unsafe { GetTickCount64() }, Ordering::Relaxed);
                        }
                        if let Some(prev) = hid_last { note(&mut hid_taps, prev, now, front); }
                        hid_last = Some(now);
                    }
                    Ok(None) => {}
                    Err(()) => { log(&format!("pad: the {} is gone", h.name())); hid = None; hid_taps = DoubleTap::default(); }
                }
            }
        }
        PAD_KIND.store(if connected.iter().any(|&c| c) { 1 } else if hid.is_some() { 2 } else { 0 }, Ordering::Relaxed);
        std::thread::sleep(POLL);
    }
    drop(hid); // cancels its pending read and closes the device before the DLL can be unloaded
    if let Some((module, _)) = xi { unsafe { FreeLibrary(module); } }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn triggers_skip_only_on_two_presses_with_wheel_held() {
        let mut taps = DoubleTap::default();
        let t = Instant::now();
        assert!(taps.update(DPAD_LEFT, DPAD_LEFT | RIGHT_TRIGGER, t).is_empty());
        assert!(taps.update(DPAD_LEFT | RIGHT_TRIGGER, DPAD_LEFT | RIGHT_TRIGGER, t + Duration::from_millis(100)).is_empty());
        assert!(taps.update(DPAD_LEFT | RIGHT_TRIGGER, DPAD_LEFT, t + Duration::from_millis(150)).is_empty());
        assert_eq!(taps.update(DPAD_LEFT, DPAD_LEFT | RIGHT_TRIGGER, t + Duration::from_millis(300)), vec![Skip::Next]);
        assert!(taps.update(DPAD_LEFT | RIGHT_TRIGGER, 0, t + Duration::from_millis(350)).is_empty());
        assert!(taps.update(0, DPAD_LEFT | RIGHT_TRIGGER, t + Duration::from_millis(400)).is_empty());
        assert!(taps.update(DPAD_LEFT | RIGHT_TRIGGER, DPAD_LEFT, t + Duration::from_millis(500)).is_empty());
        assert!(taps.update(DPAD_LEFT, DPAD_LEFT | RIGHT_TRIGGER, t + Duration::from_millis(950)).is_empty());
        assert!(taps.update(DPAD_LEFT | RIGHT_TRIGGER, DPAD_LEFT, t + Duration::from_millis(1000)).is_empty());
        assert_eq!(taps.update(DPAD_LEFT, DPAD_LEFT | RIGHT_TRIGGER, t + Duration::from_millis(1100)), vec![Skip::Next]);
        let mut taps = DoubleTap::default();
        assert!(taps.update(0, LEFT_TRIGGER, t).is_empty());
        assert!(taps.update(LEFT_TRIGGER, DPAD_LEFT | LEFT_TRIGGER, t + Duration::from_millis(40)).is_empty());
        assert!(taps.update(DPAD_LEFT | LEFT_TRIGGER, DPAD_LEFT, t + Duration::from_millis(100)).is_empty());
        assert!(taps.update(DPAD_LEFT, DPAD_LEFT | LEFT_TRIGGER, t + Duration::from_millis(120)).is_empty());
        assert!(taps.update(DPAD_LEFT | LEFT_TRIGGER, DPAD_LEFT, t + Duration::from_millis(180)).is_empty());
        assert_eq!(taps.update(DPAD_LEFT, DPAD_LEFT | LEFT_TRIGGER, t + Duration::from_millis(240)), vec![Skip::Previous]);
    }
}
