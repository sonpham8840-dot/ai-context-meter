//! Read-only SQLite access through `winsqlite3.dll`, which ships with Windows 10+.
//! Avoids compiling SQLite into the binary; used only for Codex's thread index.

use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::path::Path;
use std::sync::OnceLock;

const SQLITE_OK: c_int = 0;
const SQLITE_ROW: c_int = 100;
const SQLITE_OPEN_READONLY: c_int = 0x1;
const SQLITE_OPEN_URI: c_int = 0x40;

fn lib() -> Option<usize> {
    use windows_sys::Win32::System::LibraryLoader::LoadLibraryW;
    static L: OnceLock<usize> = OnceLock::new();
    let h = *L.get_or_init(|| {
        let name: Vec<u16> = "winsqlite3.dll".encode_utf16().chain(std::iter::once(0)).collect();
        unsafe { LoadLibraryW(name.as_ptr()) as usize }
    });
    (h != 0).then_some(h)
}

unsafe fn sym<T: Copy>(lib: usize, name: &[u8]) -> Option<T> {
    use windows_sys::Win32::System::LibraryLoader::GetProcAddress;
    let f = GetProcAddress(lib as _, name.as_ptr())?;
    Some(std::mem::transmute_copy::<_, T>(&f))
}

pub enum Value {
    Text(String),
    Int(i64),
}

/// Runs `sql` and returns every row as text/int columns (ints for INTEGER columns, text otherwise).
pub fn query(db_path: &Path, sql: &str, cols: usize) -> Option<Vec<Vec<Value>>> {
    let lib = lib()?;
    unsafe {
        type Open = unsafe extern "C" fn(*const c_char, *mut *mut c_void, c_int, *const c_char) -> c_int;
        type Prepare = unsafe extern "C" fn(*mut c_void, *const c_char, c_int, *mut *mut c_void, *mut *const c_char) -> c_int;
        type Step = unsafe extern "C" fn(*mut c_void) -> c_int;
        type ColText = unsafe extern "C" fn(*mut c_void, c_int) -> *const c_char;
        type ColInt = unsafe extern "C" fn(*mut c_void, c_int) -> i64;
        type ColType = unsafe extern "C" fn(*mut c_void, c_int) -> c_int;
        type Finalize = unsafe extern "C" fn(*mut c_void) -> c_int;
        type Close = unsafe extern "C" fn(*mut c_void) -> c_int;
        type Busy = unsafe extern "C" fn(*mut c_void, c_int) -> c_int;

        let open: Open = sym(lib, b"sqlite3_open_v2\0")?;
        let prepare: Prepare = sym(lib, b"sqlite3_prepare_v2\0")?;
        let step: Step = sym(lib, b"sqlite3_step\0")?;
        let col_text: ColText = sym(lib, b"sqlite3_column_text\0")?;
        let col_int: ColInt = sym(lib, b"sqlite3_column_int64\0")?;
        let col_type: ColType = sym(lib, b"sqlite3_column_type\0")?;
        let finalize: Finalize = sym(lib, b"sqlite3_finalize\0")?;
        let close: Close = sym(lib, b"sqlite3_close\0")?;
        let busy: Busy = sym(lib, b"sqlite3_busy_timeout\0")?;

        let uri = format!("file:{}?mode=ro", db_path.to_string_lossy().replace('\\', "/").replace('?', "%3f"));
        let c_uri = CString::new(uri).ok()?;
        let mut db: *mut c_void = std::ptr::null_mut();
        if open(c_uri.as_ptr(), &mut db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, std::ptr::null()) != SQLITE_OK {
            if !db.is_null() {
                close(db);
            }
            return None;
        }
        busy(db, 500);
        let c_sql = CString::new(sql).ok()?;
        let mut stmt: *mut c_void = std::ptr::null_mut();
        if prepare(db, c_sql.as_ptr(), -1, &mut stmt, std::ptr::null_mut()) != SQLITE_OK || stmt.is_null() {
            close(db);
            return None;
        }
        let mut rows = Vec::new();
        while step(stmt) == SQLITE_ROW {
            let mut row = Vec::with_capacity(cols);
            for i in 0..cols as c_int {
                if col_type(stmt, i) == 1 {
                    row.push(Value::Int(col_int(stmt, i)));
                } else {
                    let p = col_text(stmt, i);
                    let s = if p.is_null() { String::new() } else { CStr::from_ptr(p).to_string_lossy().into_owned() };
                    row.push(Value::Text(s));
                }
            }
            rows.push(row);
        }
        finalize(stmt);
        close(db);
        Some(rows)
    }
}

impl Value {
    pub fn text(&self) -> String {
        match self {
            Value::Text(s) => s.clone(),
            Value::Int(i) => i.to_string(),
        }
    }
    pub fn int(&self) -> i64 {
        match self {
            Value::Int(i) => *i,
            Value::Text(s) => s.parse().unwrap_or(0),
        }
    }
}
