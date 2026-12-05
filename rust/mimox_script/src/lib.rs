//! The override-script sandbox (SPEC §3.11): runs a Clash Verge Rev style
//! `main(config, profileName)` script over the profile JSON.
//!
//! It lives next to the app instead of inside the core so a core update never
//! touches it. The Go core used goja for the same job; this is QuickJS through
//! rquickjs, with the same sandbox: no file, network or timer access, only
//! `console.*`, a one second budget and a 16 MB output cap.

use std::ffi::{c_char, CStr, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use rquickjs::function::Rest;
use rquickjs::{CaughtError, CatchResultExt, Context, Function, Object, Runtime, Value};

const SCRIPT_TIMEOUT: Duration = Duration::from_secs(1);
const SCRIPT_MAX_OUTPUT: usize = 16 << 20;
const SCRIPT_MAX_LOGS: usize = 200;

/// Runs [script] over [config] and returns `{"config"|"error", "logs"}` as JSON.
///
/// # Safety
/// The three pointers must be valid NUL terminated strings. The result must be
/// released with [`mimox_script_free`].
#[no_mangle]
pub unsafe extern "C" fn mimox_script_eval(
    script: *const c_char,
    config: *const c_char,
    profile: *const c_char,
) -> *mut c_char {
    let (script, config, profile) = unsafe {
        (
            CStr::from_ptr(script).to_str().unwrap_or_default(),
            CStr::from_ptr(config).to_str().unwrap_or_default(),
            CStr::from_ptr(profile).to_str().unwrap_or_default(),
        )
    };
    let out = run(script, config, profile);
    let json = serde_json::to_string(&out).unwrap_or_else(|_| "{\"error\":\"script failed\"}".into());
    CString::new(json).map_or(std::ptr::null_mut(), CString::into_raw)
}

/// Releases a string returned by [`mimox_script_eval`].
///
/// # Safety
/// [ptr] must come from [`mimox_script_eval`] and be freed once.
#[no_mangle]
pub unsafe extern "C" fn mimox_script_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(unsafe { CString::from_raw(ptr) });
    }
}

fn run(script: &str, config: &str, profile: &str) -> serde_json::Value {
    let logs: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    match evaluate(script, config, profile, logs.clone()) {
        Ok(config) => serde_json::json!({"config": config, "logs": *logs.lock().unwrap()}),
        Err(error) => serde_json::json!({"error": error, "logs": *logs.lock().unwrap()}),
    }
}

fn evaluate(
    script: &str,
    config: &str,
    profile: &str,
    logs: Arc<Mutex<Vec<String>>>,
) -> Result<String, String> {
    let rt = Runtime::new().map_err(|e| e.to_string())?;
    rt.set_memory_limit(SCRIPT_MAX_OUTPUT * 4);
    rt.set_max_stack_size(4 << 20);
    let deadline = Instant::now() + SCRIPT_TIMEOUT;
    let timed_out = Arc::new(AtomicBool::new(false));
    let flag = timed_out.clone();
    rt.set_interrupt_handler(Some(Box::new(move || {
        if Instant::now() >= deadline {
            flag.store(true, Ordering::Relaxed);
            true
        } else {
            false
        }
    })));
    let ctx = Context::full(&rt).map_err(|e| e.to_string())?;

    let result = ctx.with(|ctx| {
        let globals = ctx.globals();
        let console = Object::new(ctx.clone()).map_err(|e| e.to_string())?;
        for level in ["log", "info", "debug", "warn", "error"] {
            let logs = logs.clone();
            let prefix = match level {
                "warn" => "[warn] ",
                "error" => "[error] ",
                _ => "",
            };
            let f = Function::new(ctx.clone(), move |args: Rest<Value>| {
                let mut out = logs.lock().unwrap();
                if out.len() < SCRIPT_MAX_LOGS {
                    let mut parts = Vec::new();
                    for a in args.iter() {
                        parts.push(stringify(&a));
                    }
                    out.push(format!("{prefix}{}", parts.join(" ")));
                }
            })
            .map_err(|e| e.to_string())?;
            console.set(level, f).map_err(|e| e.to_string())?;
        }
        globals.set("console", console).map_err(|e| e.to_string())?;

        ctx.eval::<(), _>(script.as_bytes())
            .catch(&ctx)
            .map_err(|e| caught_error(e, &timed_out))?;

        let main: Function = globals.get("main").map_err(|_| {
            "script must define function main(config, profileName)".to_string()
        })?;

        let json: Object = globals.get("JSON").map_err(|e| e.to_string())?;
        let parse: Function = json.get("parse").map_err(|e| e.to_string())?;
        let cfg: Value = parse
            .call((config,))
            .map_err(|_| "config is not valid JSON".to_string())?;
        let mut ret: Value = main
            .call((cfg, profile))
            .catch(&ctx)
            .map_err(|e| caught_error(e, &timed_out))?;

        while ctx.execute_pending_job() {}
        if let Some(promise) = ret.clone().into_promise() {
            match promise.state() {
                rquickjs::promise::PromiseState::Resolved => {}
                _ => return Err("main returned a promise that never settled".into()),
            }
            ret = match promise.result::<Value>() {
                Some(r) => r.map_err(|e| e.to_string())?,
                None => Value::new_undefined(ctx.clone()),
            };
        }

        if !ret.is_object() || ret.as_function().is_some() {
            return Err("main must return the config object".into());
        }
        let is_array: Function = globals
            .get::<_, Object>("Array")
            .and_then(|a| a.get("isArray"))
            .map_err(|e| e.to_string())?;
        if is_array.call((ret.clone(),)).map(|v: bool| v).unwrap_or(false) {
            return Err("main must return the config object".into());
        }
        let stringify: Function = json.get("stringify").map_err(|e| e.to_string())?;
        let out: Value = stringify.call((ret,)).catch(&ctx).map_err(|e| caught_error(e, &timed_out))?;
        let text: String = out.get().map_err(|_| "main must return the config object".to_string())?;
        if !text.trim_start().starts_with('{') {
            return Err("main must return the config object".into());
        }
        if text.len() > SCRIPT_MAX_OUTPUT {
            return Err(format!(
                "script output is larger than {} MB",
                SCRIPT_MAX_OUTPUT >> 20
            ));
        }
        Ok(text)
    });
    result
}

fn caught_error(err: CaughtError<'_>, timed_out: &AtomicBool) -> String {
    if timed_out.load(Ordering::Relaxed) {
        return format!("script ran longer than {}s", SCRIPT_TIMEOUT.as_secs());
    }
    match err {
        CaughtError::Exception(e) => e.message().filter(|m| !m.is_empty()).unwrap_or_else(|| e.to_string()),
        CaughtError::Error(e) => e.to_string(),
        CaughtError::Value(v) => stringify(&v),
    }
}

fn stringify(v: &Value) -> String {
    if let Some(s) = v.as_string() {
        return s.to_string().unwrap_or_default();
    }
    if let Some(b) = v.as_bool() {
        return b.to_string();
    }
    if let Some(i) = v.as_int() {
        return i.to_string();
    }
    if let Some(f) = v.as_float() {
        return f.to_string();
    }
    if v.is_null() {
        return "null".into();
    }
    if v.is_undefined() {
        return "undefined".into();
    }
    // Everything else goes through JSON so log lines read like the Go core's.
    v.clone().into_object().map_or_else(
        || "".into(),
        |o| {
            o.ctx()
                .json_stringify(o.clone())
                .ok()
                .flatten()
                .and_then(|s| s.to_string().ok())
                .unwrap_or_default()
        },
    )
}
