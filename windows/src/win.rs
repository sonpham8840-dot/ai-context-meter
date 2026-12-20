//! Win32 helpers: foreground tracking, theme, start-on-login, directory watching, process tree.

use std::ffi::c_void;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use windows_sys::Win32::Foundation::*;
use windows_sys::core::BOOL;
use windows_sys::Win32::Graphics::Dwm::*;
use windows_sys::Win32::Storage::FileSystem::*;
use windows_sys::Win32::System::Diagnostics::ToolHelp::*;
use windows_sys::Win32::System::Registry::*;
use windows_sys::Win32::System::Threading::*;
use windows_sys::Win32::UI::Accessibility::*;
use windows_sys::Win32::UI::WindowsAndMessaging::*;

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn from_wide(buf: &[u16]) -> String {
    let n = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
    String::from_utf16_lossy(&buf[..n])
}

// MARK: - Foreground window

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Foreground {
    pub pid: u32,
    pub exe: String,  // full path, lowercase
    pub name: String, // file name, lowercase
    pub title: String,
    pub class: String,
}

fn process_image(pid: u32) -> String {
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if h.is_null() {
            return String::new();
        }
        let mut buf = [0u16; 1024];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(h, 0, buf.as_mut_ptr(), &mut len);
        CloseHandle(h);
        if ok == 0 {
            String::new()
        } else {
            String::from_utf16_lossy(&buf[..len as usize])
        }
    }
}

fn window_pid(hwnd: HWND) -> u32 {
    let mut pid = 0u32;
    unsafe { GetWindowThreadProcessId(hwnd, &mut pid) };
    pid
}

unsafe extern "system" fn find_child_pid(child: HWND, lp: LPARAM) -> BOOL {
    let data = &mut *(lp as *mut (u32, u32));
    let p = window_pid(child);
    if p != 0 && p != data.0 {
        data.1 = p;
        return 0;
    }
    1
}

pub fn foreground() -> Option<Foreground> {
    unsafe {
        let hwnd = GetForegroundWindow();
        if hwnd.is_null() {
            return None;
        }
        let mut pid = window_pid(hwnd);
        if pid == 0 {
            return None;
        }
        let mut exe = process_image(pid);
        // Store apps are hosted by ApplicationFrameHost: use the real child process.
        if exe.to_lowercase().ends_with("applicationframehost.exe") {
            let mut data = (pid, 0u32);
            EnumChildWindows(hwnd, Some(find_child_pid), &mut data as *mut _ as LPARAM);
            if data.1 != 0 {
                pid = data.1;
                exe = process_image(pid);
            }
        }
        let mut title = [0u16; 512];
        GetWindowTextW(hwnd, title.as_mut_ptr(), title.len() as i32);
        let mut class = [0u16; 256];
        GetClassNameW(hwnd, class.as_mut_ptr(), class.len() as i32);
        let exe_l = exe.to_lowercase();
        let name = Path::new(&exe_l).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        Some(Foreground { pid, exe: exe_l, name, title: from_wide(&title), class: from_wide(&class) })
    }
}

static HOOK_CB: Mutex<Option<Box<dyn Fn() + Send>>> = Mutex::new(None);

unsafe extern "system" fn win_event(_h: HWINEVENTHOOK, event: u32, hwnd: HWND, obj: i32, _c: i32, _t: u32, _time: u32) {
    if event == EVENT_OBJECT_NAMECHANGE {
        // Title changes fire for every window on the desktop; only the foreground one matters
        // (Claude puts the session name in its title, so this is how session switches are seen).
        if obj != OBJID_WINDOW || hwnd.is_null() || hwnd != GetForegroundWindow() {
            return;
        }
    }
    if let Ok(g) = HOOK_CB.lock() {
        if let Some(cb) = g.as_ref() {
            cb();
        }
    }
}

/// Runs WinEvent hooks on a dedicated thread with its own message loop.
pub fn spawn_foreground_hook(cb: impl Fn() + Send + 'static) {
    *HOOK_CB.lock().unwrap() = Some(Box::new(cb));
    std::thread::Builder::new()
        .name("fg-hook".into())
        .spawn(|| unsafe {
            for ev in [EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MINIMIZEEND, EVENT_OBJECT_NAMECHANGE] {
                SetWinEventHook(ev, ev, std::ptr::null_mut(), Some(win_event), 0, 0, WINEVENT_OUTOFCONTEXT);
            }
            let mut msg: MSG = std::mem::zeroed();
            while GetMessageW(&mut msg, std::ptr::null_mut(), 0, 0) > 0 {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        })
        .ok();
}

// MARK: - Theme & registry

fn reg_dword(path: &str, name: &str) -> Option<u32> {
    unsafe {
        let mut v = 0u32;
        let mut size = 4u32;
        let r = RegGetValueW(HKEY_CURRENT_USER, wide(path).as_ptr(), wide(name).as_ptr(), RRF_RT_REG_DWORD, std::ptr::null_mut(),
                             &mut v as *mut u32 as *mut c_void, &mut size);
        (r == ERROR_SUCCESS).then_some(v)
    }
}

const PERSONALIZE: &str = r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";

pub fn apps_use_dark_theme() -> bool {
    reg_dword(PERSONALIZE, "AppsUseLightTheme") == Some(0)
}

pub fn taskbar_dark() -> bool {
    reg_dword(PERSONALIZE, "SystemUsesLightTheme") != Some(1)
}

const RUN_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
const RUN_NAME: &str = "AIContextMeter";

pub fn is_start_on_login() -> bool {
    unsafe {
        let mut size = 0u32;
        RegGetValueW(HKEY_CURRENT_USER, wide(RUN_KEY).as_ptr(), wide(RUN_NAME).as_ptr(), RRF_RT_REG_SZ, std::ptr::null_mut(),
                     std::ptr::null_mut(), &mut size) == ERROR_SUCCESS
    }
}

pub fn set_start_on_login(on: bool) {
    unsafe {
        let mut key: HKEY = std::ptr::null_mut();
        if RegOpenKeyExW(HKEY_CURRENT_USER, wide(RUN_KEY).as_ptr(), 0, KEY_SET_VALUE, &mut key) != ERROR_SUCCESS {
            return;
        }
        if on {
            let exe = std::env::current_exe().map(|p| p.to_string_lossy().into_owned()).unwrap_or_default();
            let v = wide(&format!("\"{exe}\""));
            RegSetValueExW(key, wide(RUN_NAME).as_ptr(), 0, REG_SZ, v.as_ptr() as *const u8, (v.len() * 2) as u32);
        } else {
            RegDeleteValueW(key, wide(RUN_NAME).as_ptr());
        }
        RegCloseKey(key);
    }
}

// MARK: - Window chrome

pub fn style_hud_window(hwnd: isize, dark: bool, collapsed: bool, border_rgb: (u8, u8, u8)) {
    let hwnd = hwnd as HWND;
    unsafe {
        let pref: i32 = if collapsed { DWMWCP_ROUNDSMALL } else { DWMWCP_ROUND };
        DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE as u32, &pref as *const _ as *const c_void, 4);
        let col: u32 = border_rgb.0 as u32 | (border_rgb.1 as u32) << 8 | (border_rgb.2 as u32) << 16;
        DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR as u32, &col as *const _ as *const c_void, 4);
        let d: i32 = dark as i32;
        DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE as u32, &d as *const _ as *const c_void, 4);
    }
}

/// Show without stealing focus from the AI app the user is typing in.
pub fn show_no_activate(hwnd: isize, topmost: bool) {
    let hwnd = hwnd as HWND;
    unsafe {
        ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        let after = if topmost { HWND_TOPMOST } else { HWND_NOTOPMOST };
        SetWindowPos(hwnd, after, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }
}

pub fn hide(hwnd: isize) {
    unsafe {
        ShowWindow(hwnd as HWND, SW_HIDE);
    }
}

pub fn is_visible(hwnd: isize) -> bool {
    unsafe { IsWindowVisible(hwnd as HWND) != 0 }
}

/// Work area (excluding taskbar) of the monitor nearest to a point, in physical pixels.
pub fn work_area_at(x: i32, y: i32) -> (i32, i32, i32, i32) {
    use windows_sys::Win32::Graphics::Gdi::*;
    unsafe {
        let mon = MonitorFromPoint(POINT { x, y }, MONITOR_DEFAULTTONEAREST);
        let mut mi: MONITORINFO = std::mem::zeroed();
        mi.cbSize = std::mem::size_of::<MONITORINFO>() as u32;
        GetMonitorInfoW(mon, &mut mi);
        let r = mi.rcWork;
        (r.left, r.top, r.right, r.bottom)
    }
}

pub fn single_instance() -> bool {
    unsafe {
        let h = CreateMutexW(std::ptr::null(), 0, wide("Local\\AIContextMeter.Rust").as_ptr());
        !h.is_null() && GetLastError() != ERROR_ALREADY_EXISTS
    }
}

pub fn open_path(p: &Path) {
    use windows_sys::Win32::UI::Shell::ShellExecuteW;
    unsafe {
        ShellExecuteW(std::ptr::null_mut(), wide("open").as_ptr(), wide(&p.to_string_lossy()).as_ptr(), std::ptr::null(),
                      std::ptr::null(), SW_SHOWNORMAL);
    }
}

// MARK: - Process tree

/// The process and all its descendants as (pid, exe name).
pub fn descendants(root: u32) -> Vec<(u32, String)> {
    let mut all: Vec<(u32, u32, String)> = vec![];
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snap == INVALID_HANDLE_VALUE {
            return vec![];
        }
        let mut pe: PROCESSENTRY32W = std::mem::zeroed();
        pe.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
        if Process32FirstW(snap, &mut pe) != 0 {
            loop {
                all.push((pe.th32ProcessID, pe.th32ParentProcessID, from_wide(&pe.szExeFile)));
                if Process32NextW(snap, &mut pe) == 0 {
                    break;
                }
            }
        }
        CloseHandle(snap);
    }
    let mut out: Vec<(u32, String)> = all.iter().filter(|p| p.0 == root).map(|p| (p.0, p.2.clone())).collect();
    let mut queue = vec![root];
    let mut seen = std::collections::HashSet::from([root]);
    while let Some(cur) = queue.pop() {
        for p in all.iter().filter(|p| p.1 == cur) {
            if seen.insert(p.0) {
                out.push((p.0, p.2.clone()));
                queue.push(p.0);
            }
        }
    }
    out
}

// MARK: - Directory watcher (ReadDirectoryChangesW)

fn relevant(raw: &[u8]) -> bool {
    let mut off = 0usize;
    loop {
        if off + 12 > raw.len() {
            return false;
        }
        let next = u32::from_le_bytes(raw[off..off + 4].try_into().unwrap()) as usize;
        let len = u32::from_le_bytes(raw[off + 8..off + 12].try_into().unwrap()) as usize;
        let end = (off + 12 + len).min(raw.len());
        let name: Vec<u16> = raw[off + 12..end].chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
        let name = String::from_utf16_lossy(&name).to_lowercase();
        let base = name.rsplit('\\').next().unwrap_or(&name);
        let hit = if base.ends_with(".sqlite") || base.ends_with(".sqlite-wal") {
            // ~/.codex also holds busy log/memory databases; only the thread index matters.
            base.starts_with("state_") || base == ".codex-global-state.sqlite"
        } else {
            [".jsonl", ".json", ".pbtxt"].iter().any(|e| base.ends_with(e)) || !base.contains('.')
        };
        if hit {
            return true;
        }
        if next == 0 {
            return false;
        }
        off += next;
    }
}

pub fn spawn_watchers(roots: Vec<(PathBuf, bool)>, on_change: impl Fn() + Send + Sync + Clone + 'static) {
    for (root, recursive) in roots {
        let cb = on_change.clone();
        std::thread::Builder::new()
            .name("watch".into())
            .spawn(move || unsafe {
                let h = CreateFileW(wide(&root.to_string_lossy()).as_ptr(), FILE_LIST_DIRECTORY,
                                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, std::ptr::null(), OPEN_EXISTING,
                                    FILE_FLAG_BACKUP_SEMANTICS, std::ptr::null_mut());
                if h == INVALID_HANDLE_VALUE {
                    return;
                }
                let mut buf = vec![0u8; 64 * 1024];
                let mask = FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME | FILE_NOTIFY_CHANGE_SIZE | FILE_NOTIFY_CHANGE_LAST_WRITE;
                loop {
                    let mut got = 0u32;
                    let ok = ReadDirectoryChangesW(h, buf.as_mut_ptr() as *mut c_void, buf.len() as u32, recursive as BOOL, mask,
                                                   &mut got, std::ptr::null_mut(), None);
                    if ok == 0 {
                        break;
                    }
                    if got == 0 || relevant(&buf[..got as usize]) {
                        cb();
                    }
                }
                CloseHandle(h);
            })
            .ok();
    }
}
