//! Narrow, opt-in management surface for a single server-side OS identity.
//! Never accept paths, executable packages, credentials or outbound test URLs.
use reqwest::Url;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    env,
    ffi::{CStr, CString},
    fs::{File, OpenOptions},
    io::{ErrorKind, Read, Write},
    os::unix::{
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawFd, FromRawFd},
    },
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Mutex,
    },
};
use toml_edit::{value, DocumentMut, Item, Table};

type Checked<T> = Result<T, &'static str>;
const LIMIT: usize = 128 * 1024;
const IO: &str = "settings_io_error";
const INVALID: &str = "invalid_settings_request";
const UNSAFE: &str = "unsafe_settings_path";
static SERIAL: Mutex<()> = Mutex::new(());

fn next_id() -> u64 {
    static ID: AtomicU64 = AtomicU64::new(0);
    ID.fetch_add(1, Ordering::Relaxed)
}

fn sha(s: &str) -> String {
    format!("{:x}", Sha256::digest(s.as_bytes()))
}
fn revision(s: Option<&str>) -> String {
    s.map(sha).unwrap_or_else(|| "missing".to_owned())
}
fn matches_revision(p: &Value, s: Option<&str>) -> Checked<()> {
    if p["revision"].as_str() == Some(&revision(s)) {
        Ok(())
    } else {
        Err("revision_conflict")
    }
}

pub(crate) fn handle(method: &str, params: &Value) -> Checked<Value> {
    if env::var("CODEX_MOBILE_SETTINGS").as_deref() != Ok("1") {
        return Err("settings_disabled");
    }
    let home = PathBuf::from(env::var_os("CODEX_HOME").ok_or("settings_disabled")?);
    let project = env::var_os("CODEX_MOBILE_WORKSPACE").map(PathBuf::from);
    let writable = env::var("CODEX_MOBILE_SETTINGS_WRITE").as_deref() == Ok("1");
    let _guard = SERIAL.try_lock().map_err(|_| "settings_busy")?;
    dispatch(method, params, &home, project.as_deref(), writable)
}

fn dispatch(
    method: &str,
    p: &Value,
    home: &Path,
    project: Option<&Path>,
    writable: bool,
) -> Checked<Value> {
    let write = match method {
        "mobile/config/read" | "mobile/config/check" | "mobile/skills/list" => false,
        "mobile/config/write"
        | "mobile/config/restore"
        | "mobile/skills/install"
        | "mobile/skills/uninstall" => true,
        _ => return Err("unsupported_settings_method"),
    };
    if write && !writable {
        return Err("settings_read_only");
    }
    if write && p["confirmed"] != true {
        return Err("confirmation_required");
    }
    let base = Dir::open(home)?;
    if method.starts_with("mobile/skills/") {
        return skills(method, p, &base);
    }
    let (name, is_config) = match p["file"].as_str() {
        Some("config.toml") => ("config.toml", true),
        Some("AGENTS.md") => ("AGENTS.md", false),
        _ => return Err(INVALID),
    };
    let is_project = match p["scope"].as_str() {
        Some("global") => false,
        Some("project") => true,
        _ => return Err(INVALID),
    };
    if method == "mobile/config/check" {
        let text = input(p)?;
        return Ok(if is_config {
            syntax(text)
        } else {
            json!({"valid":true})
        });
    }
    let root = if is_project {
        project.ok_or("workspace_disabled")?
    } else {
        home
    };
    let parent = Dir::open(root)?;
    let nested = if is_project && is_config {
        parent.child(".codex", false)?
    } else {
        None
    };
    let dir = if is_project && is_config {
        nested.as_ref()
    } else {
        Some(&parent)
    };
    let current = dir.map(|d| d.read(name)).transpose()?.flatten();
    let old = current.as_deref();
    let backup_name = sha(&format!("{}:{}:{name}", p["scope"], root.display()));
    let cache = base.child(".mobile-backups", false)?;
    let saved = cache
        .as_ref()
        .map(|d| d.read(&backup_name))
        .transpose()?
        .flatten();
    let has_backup = saved.is_some();
    if !write {
        return snapshot(old, has_backup, is_config);
    }
    matches_revision(p, old)?;
    let text = if method == "mobile/config/restore" {
        let previous = saved.ok_or("no_backup")?;
        if is_config && previous.parse::<toml::Table>().is_err() {
            return Err("invalid_toml");
        }
        previous
    } else if is_config {
        let mut doc = parse(old.unwrap_or_default())?;
        match p["action"].as_str().unwrap_or("text") {
            "text" => update_fields(&mut doc, input(p)?)?,
            "mcp" => {
                let key = p["name"].as_str().ok_or(INVALID)?;
                let server = doc
                    .get_mut("mcp_servers")
                    .and_then(|s| s.get_mut(key))
                    .and_then(Item::as_table_like_mut)
                    .ok_or("unknown_mcp_server")?;
                server.insert("enabled", value(p["enabled"].as_bool().ok_or(INVALID)?));
            }
            "provider" | "deleteProvider" | "default" if !is_project => {
                update_provider(&mut doc, p, &targets())?
            }
            _ => return Err(INVALID),
        }
        let text = doc.to_string();
        parse(&text)?;
        text
    } else {
        let text = input(p)?;
        if old.is_some_and(sensitive) || sensitive(text) {
            return Err("sensitive_document");
        }
        text.to_owned()
    };
    if text.len() > LIMIT {
        return Err("settings_too_large");
    }
    if old == Some(text.as_str()) {
        return snapshot(old, has_backup, is_config);
    }
    let created;
    let target = if let Some(d) = dir {
        d
    } else {
        created = parent.child(".codex", true)?.ok_or(IO)?;
        &created
    };
    if let Some(original) = old {
        base.child(".mobile-backups", true)?
            .ok_or(IO)?
            .replace(&backup_name, original)?;
    }
    matches_revision(p, target.read(name)?.as_deref())?;
    target.replace(name, &text)?;
    snapshot(Some(&text), old.is_some() || has_backup, is_config)
}

// Pin each approved directory. All subsequent operations use a single
// validated path component relative to the live fd (not /proc or a second
// lookup of a potentially renamed project root).
struct Dir(File);

fn leaf(name: &str) -> Checked<CString> {
    if matches!(name, "" | "." | "..") || name.contains('/') {
        return Err(UNSAFE);
    }
    CString::new(name).map_err(|_| UNSAFE)
}

impl Dir {
    fn open(path: &Path) -> Checked<Self> {
        if !path.is_absolute() || path.parent().is_none() {
            return Err(UNSAFE);
        }
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_DIRECTORY)
            .open(path)
            .map_err(|_| UNSAFE)?;
        Self::checked(file)
    }

    fn checked(file: File) -> Checked<Self> {
        let meta = file.metadata().map_err(|_| IO)?;
        if !meta.is_dir() || meta.uid() != unsafe { libc::geteuid() } || meta.mode() & 0o022 != 0 {
            return Err(UNSAFE);
        }
        Ok(Self(file))
    }

    fn open_at(&self, name: &str, flags: libc::c_int) -> Checked<Option<File>> {
        let key = leaf(name)?;
        let flags = flags | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK;
        // SAFETY: self owns the dir fd and key is a live NUL-terminated component.
        // openat is variadic, so the permission argument undergoes C int promotion.
        let fd = unsafe {
            libc::openat(
                self.0.as_raw_fd(),
                key.as_ptr(),
                flags,
                0o600 as libc::c_int,
            )
        };
        if fd < 0 {
            if std::io::Error::last_os_error().kind() == ErrorKind::NotFound {
                return Ok(None);
            }
            return Err(UNSAFE);
        }
        // SAFETY: openat returned a fresh descriptor; File takes sole ownership.
        Ok(Some(unsafe { File::from_raw_fd(fd) }))
    }

    fn child(&self, key: &str, create: bool) -> Checked<Option<Self>> {
        let flags = libc::O_RDONLY | libc::O_DIRECTORY;
        let mut file = self.open_at(key, flags)?;
        if create && file.is_none() {
            self.mkdir(key)?;
            file = self.open_at(key, flags)?;
        }
        file.map(Self::checked).transpose()
    }

    fn mkdir(&self, name: &str) -> Checked<()> {
        let name = leaf(name)?;
        // SAFETY: the parent fd and validated name outlive the call.
        if unsafe { libc::mkdirat(self.0.as_raw_fd(), name.as_ptr(), 0o700) } != 0 {
            return Err(IO);
        }
        Ok(())
    }

    fn remove(&self, name: &str, directory: bool) -> Checked<()> {
        let name = leaf(name)?;
        let flags = if directory { libc::AT_REMOVEDIR } else { 0 };
        // SAFETY: single component under a live directory, never recursive.
        if unsafe { libc::unlinkat(self.0.as_raw_fd(), name.as_ptr(), flags) } != 0 {
            return Err(IO);
        }
        Ok(())
    }

    fn read(&self, name: &str) -> Checked<Option<String>> {
        let Some(f) = self.open_at(name, libc::O_RDONLY)? else {
            return Ok(None);
        };
        let meta = f.metadata().map_err(|_| IO)?;
        if !meta.is_file() || meta.nlink() != 1 || meta.uid() != unsafe { libc::geteuid() } {
            return Err(UNSAFE);
        }
        let mut buf = String::new();
        f.take((LIMIT + 1) as u64)
            .read_to_string(&mut buf)
            .map_err(|_| IO)?;
        if buf.len() > LIMIT {
            return Err("settings_too_large");
        }
        Ok(Some(buf))
    }

    fn replace(&self, name: &str, text: &str) -> Checked<()> {
        self.save(name, text, true)
    }

    fn save(&self, name: &str, text: &str, overwrite: bool) -> Checked<()> {
        let tmp = format!(".mobile-{}-{}", std::process::id(), next_id());
        let from = leaf(&tmp)?;
        let to = leaf(name)?;
        let dir = self.0.as_raw_fd();
        let mut f = self
            .open_at(&tmp, libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL)?
            .ok_or(IO)?;
        let result = f.write_all(text.as_bytes()).and_then(|_| f.sync_all()).is_ok() &&
            // SAFETY: both names and dir remain valid. linkat publishes the
            // complete file only if the destination does not already exist.
            unsafe {
                if overwrite {
                    libc::renameat(dir,from.as_ptr(),dir,to.as_ptr()) == 0
                } else {
                    libc::linkat(dir,from.as_ptr(),dir,to.as_ptr(),0) == 0
                }
            };
        if !result || !overwrite {
            let _ = self.remove(&tmp, false);
        }
        if !result {
            return Err(IO);
        }
        self.0.sync_all().map_err(|_| IO)
    }

    fn names(&self, limit: usize) -> Checked<Vec<String>> {
        struct Stream(*mut libc::DIR);
        impl Drop for Stream {
            fn drop(&mut self) {
                // SAFETY: the stream owns exactly one successful fdopendir.
                unsafe {
                    libc::closedir(self.0);
                }
            }
        }
        // A fresh file description avoids changing the parent directory offset.
        // SAFETY: the fixed '.' resolves the pinned directory itself.
        let fd = unsafe {
            libc::openat(
                self.0.as_raw_fd(),
                c".".as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return Err(IO);
        }
        // SAFETY: fdopendir takes ownership only on success.
        let stream = unsafe { libc::fdopendir(fd) };
        if stream.is_null() {
            unsafe {
                libc::close(fd);
            }
            return Err(IO);
        }
        let stream = Stream(stream);
        let mut names = vec![];
        loop {
            // SAFETY: a private stream is used on one thread only. Reset errno
            // to distinguish EOF from an error, and copy the name before the
            // next readdir invalidates the entry.
            let name = unsafe {
                #[cfg(target_os = "linux")]
                let errno = libc::__errno_location();
                #[cfg(target_os = "macos")]
                let errno = libc::__error();
                *errno = 0;
                let entry = libc::readdir(stream.0);
                if entry.is_null() {
                    if *errno != 0 {
                        return Err(IO);
                    }
                    break;
                }
                CStr::from_ptr((*entry).d_name.as_ptr())
                    .to_string_lossy()
                    .into_owned()
            };
            if name == "." || name == ".." {
                continue;
            }
            if names.len() >= limit {
                return Err("too_many_skills");
            }
            names.push(name);
        }
        Ok(names)
    }
}

fn input(p: &Value) -> Checked<&str> {
    let s = p["content"].as_str().ok_or(INVALID)?;
    if s.len() > LIMIT || s.contains('\0') {
        return Err("settings_too_large");
    }
    Ok(s)
}

fn sensitive(s: &str) -> bool {
    let lower = s.to_ascii_lowercase();
    if lower
        .split(|c: char| !c.is_ascii_alphanumeric() && c != '-' && c != '_')
        .any(|s| s.starts_with("sk-") && s.len() >= 14)
    {
        return true;
    }
    [
        "api_key",
        "api-key",
        "api key",
        "apikey",
        "authorization:",
        "bearer ",
        "password",
        "secret",
        "token=",
        "token:",
        "token =",
        "private key",
        "ghp_",
        "github_pat_",
    ]
    .iter()
    .any(|v| lower.contains(v))
}

fn syntax(s: &str) -> Value {
    match s.parse::<toml::Table>() {
        Ok(_) => json!({"valid":true}),
        Err(e) => {
            json!({"valid":false,"line":e.span().map(|span| 1+s.as_bytes()[..span.start].iter().filter(|v| **v == b'\n').count())})
        }
    }
}

fn parse(s: &str) -> Checked<DocumentMut> {
    s.parse().map_err(|_| "invalid_toml")
}

fn id_ok(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 96
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_-.".contains(&b))
        && !sensitive(s)
}
fn model_ok(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 256
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_-.:/@+".contains(&b))
        && !sensitive(s)
}

// This is an editable projection, not a replacement for the real document.
// Auth, command, trust, approval and sandbox fields never cross this boundary.
fn field(key: &str, item: &Item) -> Option<Item> {
    if matches!(
        key,
        "model_context_window" | "model_auto_compact_token_limit" | "project_doc_max_bytes"
    ) {
        return item
            .as_integer()
            .filter(|n| (1..=i32::MAX as i64).contains(n))
            .map(value);
    }
    let v = item.as_str()?;
    let ok = match key {
        "model" | "review_model" => model_ok(v),
        "model_reasoning_effort" | "plan_mode_reasoning_effort" => {
            matches!(v, "none" | "minimal" | "low" | "medium" | "high" | "xhigh")
        }
        "model_reasoning_summary" => matches!(v, "auto" | "concise" | "detailed" | "none"),
        "model_verbosity" => matches!(v, "low" | "medium" | "high"),
        "personality" => matches!(v, "none" | "friendly" | "pragmatic"),
        _ => false,
    };
    if !ok {
        return None;
    }
    let mut sanitized = item.as_value()?.clone();
    sanitized.decor_mut().clear();
    Some(Item::Value(sanitized))
}

fn update_fields(doc: &mut DocumentMut, text: &str) -> Checked<()> {
    let next = parse(text)?;
    for (k, v) in next.iter() {
        if field(k, v).is_none() {
            return Err("unsupported_setting");
        }
    }
    doc.as_table_mut()
        .retain(|k, v| field(k, v).is_none() || next.contains_key(k));
    for (k, v) in next.iter() {
        insert(doc.as_table_mut(), k, field(k, v).ok_or(INVALID)?);
    }
    Ok(())
}

fn insert(t: &mut Table, key: &str, mut item: Item) {
    if let (Some(old), Some(new)) = (t.get(key).and_then(Item::as_value), item.as_value_mut()) {
        *new.decor_mut() = old.decor().clone();
    }
    t.insert(key, item);
}

type Targets = BTreeMap<String, Vec<String>>;
fn targets() -> Targets {
    let mut bindings: Targets = env::var("CODEX_MOBILE_PROVIDER_TARGETS")
        .ok()
        .filter(|s| s.len() < 16384)
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    bindings.retain(|url, vars| {
        Url::parse(url).is_ok_and(|u| {
            u.scheme() == "https"
                && u.username().is_empty()
                && u.password().is_none()
                && u.fragment().is_none()
                && u.query().is_none()
                && u.host_str().is_some()
        }) && !vars.is_empty()
            && vars.iter().all(|s| {
                !s.is_empty()
                    && s.len() <= 128
                    && s.bytes()
                        .all(|b| b.is_ascii_uppercase() || b == b'_' || b.is_ascii_digit())
            })
    });
    bindings
}

/// Construct only the host-approved /models probe. Never return credentials
/// through JSON or use the provider's untrusted base URL without matching it.
pub(crate) fn provider_target(id: &str) -> Checked<(Url, reqwest::header::HeaderMap)> {
    if env::var("CODEX_MOBILE_SETTINGS").as_deref() != Ok("1") || !id_ok(id) {
        return Err("settings_disabled");
    }
    let home = PathBuf::from(env::var_os("CODEX_HOME").ok_or("settings_disabled")?);
    let content = Dir::open(&home)?
        .read("config.toml")?
        .ok_or("unknown_provider")?;
    let doc = parse(&content)?;
    let t = doc
        .get("model_providers")
        .and_then(|p| p.get(id))
        .ok_or("unknown_provider")?;
    catalog_target(id, t, &targets())
}

// https://opencode.ai/docs/go/ and /docs/console/harnesses: Go and Zen
// share a hostname but not a routing prefix. The public Go catalog lives
// outside the OpenAI compatibility path and takes no credential.
const GO_RESPONSES: &str = "https://opencode.ai/inference/go/openai/v1";
const GO_MODELS: &str = "https://opencode.ai/inference/go/v1/models";
fn is_go(url: &str) -> bool {
    url == GO_RESPONSES || url.strip_suffix('/') == Some(GO_RESPONSES)
}
fn catalog_target(
    id: &str,
    t: &Item,
    allowed: &Targets,
) -> Checked<(Url, reqwest::header::HeaderMap)> {
    use reqwest::header::{HeaderMap, HeaderName, HeaderValue, AUTHORIZATION};
    if !managed(t, allowed) {
        return Err("unapproved_endpoint");
    }
    let endpoint = t.get("base_url").and_then(Item::as_str).ok_or(INVALID)?;
    if is_go(endpoint) {
        // Never attach the host key or custom headers to this separate path.
        return Ok((
            Url::parse(GO_MODELS).map_err(|_| INVALID)?,
            HeaderMap::new(),
        ));
    }
    if id == "opencode-go" {
        return Err("unapproved_endpoint");
    }
    let url =
        Url::parse(&format!("{}/models", endpoint.trim_end_matches('/'))).map_err(|_| INVALID)?;
    let secret = |key: &str, prefix: &str| -> Checked<HeaderValue> {
        let data = env::var(key).map_err(|_| "missing_provider_key")?;
        if data.trim().is_empty() || data.len() > 4096 {
            return Err("invalid_provider_key");
        }
        let mut h = HeaderValue::from_str(&format!("{prefix}{data}"))
            .map_err(|_| "invalid_provider_key")?;
        h.set_sensitive(true);
        Ok(h)
    };
    let mut headers = HeaderMap::new();
    headers.insert(
        AUTHORIZATION,
        secret(
            t.get("env_key").and_then(Item::as_str).ok_or(INVALID)?,
            "Bearer ",
        )?,
    );
    if let Some(custom) = t.get("env_http_headers").and_then(Item::as_table_like) {
        if custom.len() > 16 {
            return Err(INVALID);
        }
        for (name, v) in custom.iter() {
            let h = HeaderName::from_bytes(name.as_bytes()).map_err(|_| INVALID)?;
            if !header_ok(name) || headers.contains_key(&h) {
                return Err(INVALID);
            }
            headers.insert(h, secret(v.as_str().ok_or(INVALID)?, "")?);
        }
    }
    Ok((url, headers))
}

fn header_ok(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 96
        && name.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        && !matches!(
            name.to_ascii_lowercase().as_str(),
            "host"
                | "authorization"
                | "cookie"
                | "connection"
                | "content-length"
                | "transfer-encoding"
                | "proxy-authorization"
                | "te"
                | "upgrade"
                | "trailer"
                | "expect"
        )
}

fn managed(t: &Item, allowed: &Targets) -> bool {
    let Some(table) = t.as_table() else {
        return false;
    };
    let Some(vars) = table
        .get("base_url")
        .and_then(Item::as_str)
        .and_then(|k| allowed.get(k))
    else {
        return false;
    };
    table.iter().all(|(key, _)| {
        matches!(
            key,
            "name"
                | "base_url"
                | "wire_api"
                | "env_key"
                | "env_http_headers"
                | "supports_websockets"
        )
    }) && table.get("wire_api").and_then(Item::as_str) == Some("responses")
        && table
            .get("env_key")
            .and_then(Item::as_str)
            .is_some_and(|v| vars.iter().any(|s| s == v))
        && table.get("env_http_headers").is_none_or(|h| {
            h.as_table_like().is_some_and(|headers| {
                headers.iter().all(|(name, v)| {
                    header_ok(name) && vars.iter().any(|s| Some(s.as_str()) == v.as_str())
                })
            })
        })
}

fn snapshot(raw: Option<&str>, backup: bool, config: bool) -> Checked<Value> {
    let text = raw.unwrap_or_default();
    let mut result = json!({"revision":revision(raw),"exists":raw.is_some(),"hasBackup":backup});
    if !config {
        let hide = sensitive(text);
        result["redacted"] = json!(hide);
        result["content"] = json!(if hide { "" } else { text });
        return Ok(result);
    }
    let doc = parse(text)?;
    let mut fields = DocumentMut::new();
    for (k, v) in doc.iter() {
        if let Some(clean) = field(k, v) {
            fields[k] = clean;
        }
    }
    result["content"] = json!(fields.to_string());
    result["redacted"] = json!(doc.len() != fields.len() || text.contains('#'));
    result["defaultProvider"] = json!(doc
        .get("model_provider")
        .and_then(Item::as_str)
        .filter(|v| id_ok(v))
        .unwrap_or("openai"));
    result["model"] = json!(fields.get("model").and_then(Item::as_str));
    result["effort"] = json!(fields.get("model_reasoning_effort").and_then(Item::as_str));
    result["contextWindow"] = json!(fields
        .get("model_context_window")
        .and_then(Item::as_integer));
    let allowed = targets();
    let mut providers = Vec::new();
    if let Some(table) = doc.get("model_providers").and_then(Item::as_table_like) {
        for (key, t) in table.iter().filter(|(key, _)| id_ok(key)) {
            let editable = managed(t, &allowed);
            let mut record = json!({"id":key,"editable":editable});
            if editable {
                let headers: BTreeMap<_, _> = t
                    .get("env_http_headers")
                    .and_then(Item::as_table_like)
                    .map(|h| h.iter().map(|(name, v)| (name, v.as_str())).collect())
                    .unwrap_or_default();
                record["headers"] = json!(headers);
                record["baseURL"] = json!(t.get("base_url").and_then(Item::as_str));
                record["envKey"] = json!(t.get("env_key").and_then(Item::as_str));
                record["name"] = json!(t
                    .get("name")
                    .and_then(Item::as_str)
                    .filter(|v| !sensitive(v) && v.len() <= 96));
            }
            providers.push(record);
        }
    }
    let mut mcp = Vec::new();
    if let Some(table) = doc.get("mcp_servers").and_then(Item::as_table_like) {
        for (name, t) in table
            .iter()
            .filter(|(key, t)| id_ok(key) && t.is_table_like())
        {
            mcp.push(json!({"name":name,"enabled":t.get("enabled").and_then(Item::as_bool).unwrap_or(true)}));
        }
    }
    result["providers"] = json!(providers);
    result["targets"] = json!(allowed);
    result["mcp"] = json!(mcp);
    Ok(result)
}

fn update_provider(doc: &mut DocumentMut, p: &Value, allowed: &Targets) -> Checked<()> {
    let key = p["id"].as_str().filter(|v| id_ok(v)).ok_or(INVALID)?;
    let existing = doc.get("model_providers").and_then(|t| t.get(key));
    if p["action"] == "default" {
        if key != "openai" && existing.is_none() {
            return Err("unknown_provider");
        }
        let model = p["model"]
            .as_str()
            .filter(|m| model_ok(m))
            .ok_or("invalid_model")?;
        insert(doc.as_table_mut(), "model_provider", value(key));
        insert(doc.as_table_mut(), "model", value(model));
        for (name, input) in [
            ("model_reasoning_effort", "effort"),
            ("model_context_window", "contextWindow"),
        ] {
            if p[input].is_null() {
                doc.remove(name);
                continue;
            }
            let v = if let Some(num) = p[input].as_i64() {
                value(num)
            } else {
                value(p[input].as_str().ok_or(INVALID)?)
            };
            insert(doc.as_table_mut(), name, field(name, &v).ok_or(INVALID)?);
        }
        return Ok(());
    }
    if matches!(key, "openai" | "mobile_chat") || existing.is_some_and(|t| !managed(t, allowed)) {
        return Err("protected_provider");
    }
    if p["action"] == "deleteProvider" {
        if existing.is_none() || doc.get("model_provider").and_then(Item::as_str) == Some(key) {
            return Err("protected_provider");
        }
        doc.get_mut("model_providers")
            .and_then(Item::as_table_mut)
            .ok_or(INVALID)?
            .remove(key);
        return Ok(());
    }
    if existing.is_some() != (p["editing"] == true) {
        return Err("revision_conflict");
    }
    let name = p["name"]
        .as_str()
        .filter(|n| {
            !n.trim().is_empty()
                && n.len() <= 96
                && !sensitive(n)
                && !n.chars().any(char::is_control)
        })
        .ok_or(INVALID)?;
    let url = p["baseURL"].as_str().ok_or(INVALID)?;
    let vars = allowed.get(url).ok_or("unapproved_endpoint")?;
    if key == "opencode-go" && !is_go(url) {
        return Err("unapproved_endpoint");
    }
    let env = p["envKey"]
        .as_str()
        .filter(|k| vars.iter().any(|v| v == k))
        .ok_or("unapproved_key")?;
    let mut table = existing
        .and_then(Item::as_table)
        .cloned()
        .unwrap_or_default();
    for (k, v) in [
        ("name", name),
        ("base_url", url),
        ("env_key", env),
        ("wire_api", "responses"),
    ] {
        insert(&mut table, k, value(v));
    }
    if let Some(headers) = p["headers"].as_object() {
        if headers.len() > 16 {
            return Err(INVALID);
        }
        let mut map = Table::new();
        for (h, v) in headers {
            if !header_ok(h) {
                return Err(INVALID);
            }
            let var = v
                .as_str()
                .filter(|k| vars.iter().any(|v| v == k))
                .ok_or("unapproved_key")?;
            map.insert(h, value(var));
        }
        table.remove("env_http_headers");
        if !map.is_empty() {
            table.insert("env_http_headers", Item::Table(map));
        }
    }
    if !doc.contains_key("model_providers") {
        doc["model_providers"] = Item::Table(Table::new());
    }
    doc["model_providers"]
        .as_table_mut()
        .ok_or(INVALID)?
        .insert(key, Item::Table(table));
    Ok(())
}

fn skill_id(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 64
        && !s.starts_with('-')
        && !s.ends_with('-')
        && !s.contains("--")
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}
fn validate_skill(name: &str, content: &str) -> Checked<()> {
    let text = content.replace("\r\n", "\n");
    let (header, body) = text
        .strip_prefix("---\n")
        .and_then(|s| s.split_once("\n---\n"))
        .ok_or("invalid_skill")?;
    let mut title = None;
    let mut description = None;
    for line in header.lines().filter(|l| !l.trim().is_empty()) {
        if let Some(s) = line.strip_prefix("name: ") {
            if title.replace(s.trim()).is_some() {
                return Err("invalid_skill");
            }
        } else if let Some(s) = line.strip_prefix("description: ") {
            if description.replace(s.trim()).is_some() {
                return Err("invalid_skill");
            }
        } else {
            return Err("invalid_skill");
        }
    }
    if title != Some(name)
        || description.is_none_or(|s| {
            s.is_empty()
                || s.len() > 1024
                || s.starts_with(['!', '&', '*', '#', '[', '{', '|', '>'])
                || s.contains(": ")
        })
        || body.trim().is_empty()
    {
        return Err("invalid_skill");
    }
    Ok(())
}
const SKILL: &str = "SKILL.md";
const MARK: &str = ".mobile-sha256";
fn owned_skill(parent: &Dir, name: &str) -> Checked<(Dir, String)> {
    let dir = parent.child(name, false)?.ok_or("unknown_skill")?;
    if dir.names(2).map_err(|_| "skill_modified")?.len() != 2 {
        return Err("skill_modified");
    }
    let content = dir.read(SKILL)?.ok_or("skill_modified")?;
    let rev = sha(&content);
    if dir.read(MARK)?.as_deref() != Some(&rev) {
        return Err("skill_modified");
    }
    Ok((dir, rev))
}

fn skills(method: &str, p: &Value, base: &Dir) -> Checked<Value> {
    if method == "mobile/skills/list" {
        let mut items = Vec::new();
        if let Some(parent) = base.child("skills", false)? {
            for key in parent.names(512)? {
                if skill_id(&key) {
                    if let Ok((_, rev)) = owned_skill(&parent, &key) {
                        items.push(json!({"name":key,"revision":rev}));
                    }
                }
            }
        }
        items.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
        return Ok(json!({"skills":items}));
    }
    let name = p["name"]
        .as_str()
        .filter(|n| skill_id(n))
        .ok_or("invalid_skill")?;
    if method == "mobile/skills/install" {
        let content = input(p)?;
        validate_skill(name, content)?;
        let parent = base.child("skills", true)?.ok_or(IO)?;
        parent.mkdir(name).map_err(|_| "skill_exists")?;
        let dir = parent.child(name, false)?.ok_or(IO)?;
        let rev = sha(content);
        if let Err(e) = dir.save(MARK, &rev, false) {
            let _ = parent.remove(name, true);
            return Err(e);
        }
        if let Err(e) = dir.save(SKILL, content, false) {
            let _ = dir.remove(MARK, false);
            let _ = parent.remove(name, true);
            return Err(e);
        }
        return Ok(json!({"name":name,"revision":rev}));
    }
    let parent = base.child("skills", false)?.ok_or("unknown_skill")?;
    let (dir, rev) = owned_skill(&parent, name)?;
    if p["revision"].as_str() != Some(&rev) {
        return Err("revision_conflict");
    }
    dir.remove(SKILL, false).map_err(|_| IO)?;
    dir.remove(MARK, false).map_err(|_| IO)?;
    parent.remove(name, true).map_err(|_| IO)?;
    Ok(json!({"removed":true}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        fs,
        os::unix::fs::{symlink, DirBuilderExt},
    };

    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self {
            let path =
                env::temp_dir().join(format!("cm-settings-{}-{}", std::process::id(), next_id()));
            fs::DirBuilder::new().mode(0o700).create(&path).unwrap();
            fs::DirBuilder::new()
                .mode(0o700)
                .create(path.join("project"))
                .unwrap();
            Self(path)
        }
        fn call(&self, op: &str, p: Value) -> Result<Value, &'static str> {
            dispatch(op, &p, &self.0, Some(&self.0.join("project")), true)
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn backup_restore_and_stale_writes() {
        let f = Fixture::new();
        let p = json!({"file":"config.toml","scope":"global"});
        let r = f.call("mobile/config/read", p.clone()).unwrap();
        assert_eq!(r["exists"], false);
        let mut w = p;
        w["content"] = json!("model = 'first'\n");
        w["revision"] = r["revision"].clone();
        assert_eq!(
            f.call("mobile/config/write", w.clone()),
            Err("confirmation_required")
        );
        w["confirmed"] = json!(true);
        let first = f.call("mobile/config/write", w.clone()).unwrap();
        assert_eq!(
            f.call("mobile/config/write", w.clone()),
            Err("revision_conflict")
        );
        w["revision"] = first["revision"].clone();
        w["content"] = json!("bad = [");
        assert_eq!(
            f.call("mobile/config/check", w.clone()).unwrap()["valid"],
            false
        );
        assert_eq!(
            f.call("mobile/config/write", w.clone()),
            Err("invalid_toml")
        );
        w["content"] = json!("model = 'second'\n");
        let b = f.call("mobile/config/write", w.clone()).unwrap();
        assert_eq!(b["hasBackup"], true);
        w["revision"] = b["revision"].clone();
        let restored = f.call("mobile/config/restore", w).unwrap();
        assert_eq!(restored["content"], "model = 'first'\n");
        assert_eq!(
            fs::metadata(f.0.join("config.toml")).unwrap().mode() & 0o777,
            0o600
        );
    }

    #[test]
    fn project_scope_and_symlinks_fail_closed() {
        let f = Fixture::new();
        let mut p =
            json!({"file":"AGENTS.md","scope":"project","content":"# Safe","confirmed":true});
        p["revision"] = f.call("mobile/config/read", p.clone()).unwrap()["revision"].clone();
        f.call("mobile/config/write", p.clone()).unwrap();
        assert_eq!(
            fs::read_to_string(f.0.join("project/AGENTS.md")).unwrap(),
            "# Safe"
        );
        assert_eq!(
            dispatch("mobile/config/write", &p, &f.0, None, false),
            Err("settings_read_only")
        );
        p["file"] = json!("../auth.json");
        assert!(f.call("mobile/config/read", p.clone()).is_err());
        p["file"] = json!("config.toml");
        symlink(&f.0, f.0.join("project/.codex")).unwrap();
        assert!(f.call("mobile/config/read", p).is_err());
        symlink("project/AGENTS.md", f.0.join("config.toml")).unwrap();
        assert!(f
            .call(
                "mobile/config/read",
                json!({"file":"config.toml","scope":"global"})
            )
            .is_err());
    }

    #[test]
    fn redact_secrets_preserve_on_mcp_toggle() {
        let f = Fixture::new();
        let t = "model = 'x'\n[mcp_servers.sample]\nenabled = true\n[mcp_servers.sample.env]\nX = 'example-private-value'\n";
        fs::write(f.0.join("config.toml"), t).unwrap();
        let mut p = json!({"file":"config.toml","scope":"global"});
        let r = f.call("mobile/config/read", p.clone()).unwrap();
        assert!(!r.to_string().contains("example-private-value"));
        assert_eq!(r["redacted"], true);
        p["revision"] = r["revision"].clone();
        p["confirmed"] = json!(true);
        p["action"] = json!("mcp");
        p["name"] = json!("sample");
        p["enabled"] = json!(false);
        let r = f.call("mobile/config/write", p).unwrap();
        assert!(!r.to_string().contains("example-private-value"));
        let out = fs::read_to_string(f.0.join("config.toml")).unwrap();
        assert!(out.contains("example-private-value") && out.contains("enabled = false"));
    }

    #[test]
    fn skills_require_confirmation_and_never_overwrite_or_remove_modified_files() {
        let f = Fixture::new();
        let mut p = json!({"name":"local-test", "content":"---\nname: local-test\ndescription: Local fixture\n---\nTest\n"});
        assert_eq!(
            f.call("mobile/skills/install", p.clone()),
            Err("confirmation_required")
        );
        p["confirmed"] = json!(true);
        let r = f.call("mobile/skills/install", p.clone()).unwrap();
        assert_eq!(
            f.call("mobile/skills/install", p.clone()),
            Err("skill_exists")
        );
        assert_eq!(
            f.call("mobile/skills/list", json!({})).unwrap()["skills"][0]["name"],
            "local-test"
        );
        p["revision"] = r["revision"].clone();
        let dir = f.0.join("skills/local-test");
        fs::write(dir.join("other"), "not ours").unwrap();
        assert!(f.call("mobile/skills/uninstall", p.clone()).is_err());
        assert!(dir.join("SKILL.md").exists());
        fs::remove_file(dir.join("other")).unwrap();
        f.call("mobile/skills/uninstall", p.clone()).unwrap();
        assert!(!dir.exists());
        p["name"] = json!("../test");
        assert!(f.call("mobile/skills/install", p).is_err());
    }

    #[test]
    fn provider_targets_require_host_binding_and_never_publish_arbitrary_config() {
        let endpoint = "https://provider.invalid/v1";
        let allow = Targets::from([(endpoint.into(), vec!["FIXTURE_KEY".into()])]);
        let mut doc = parse("# example-private-value\nmodel = 'one' # do not leak\n[other]\nx = 'example-private-value'\n").unwrap();
        let mut p = json!({"action":"provider","id":"demo","name":"Demo","baseURL":endpoint,"envKey":"WRONG"});
        assert_eq!(update_provider(&mut doc, &p, &allow), Err("unapproved_key"));
        p["envKey"] = json!("FIXTURE_KEY");
        update_provider(&mut doc, &p, &allow).unwrap();
        assert!(managed(&doc["model_providers"]["demo"], &allow));
        update_provider(
            &mut doc,
            &json!({"action":"default","id":"demo","model":"vendor/test","contextWindow":8192}),
            &allow,
        )
        .unwrap();
        let r = snapshot(Some(&doc.to_string()), false, true).unwrap();
        assert_eq!(r["defaultProvider"], "demo");
        assert_eq!(r["contextWindow"], 8192);
        assert!(!r.to_string().contains("example-private-value"));
        assert!(!r.to_string().contains("do not leak"));
        assert_eq!(
            update_fields(&mut doc, "approval_policy = 'never'"),
            Err("unsupported_setting")
        );
        assert_eq!(
            update_provider(
                &mut doc,
                &json!({"action":"deleteProvider","id":"demo"}),
                &allow
            ),
            Err("protected_provider")
        );
    }

    #[test]
    fn pinned_directories_cannot_be_redirected_or_clobber_an_installation() {
        let f = Fixture::new();
        let home = Dir::open(&f.0).unwrap();
        let dir = home.child("project", false).unwrap().unwrap();
        let moved = f.0.join("renamed");
        fs::rename(f.0.join("project"), &moved).unwrap();
        symlink(&f.0, f.0.join("project")).unwrap();
        dir.save("SKILL.md", "first", false).unwrap();
        assert!(dir.save("SKILL.md", "other", false).is_err());
        assert_eq!(dir.read("SKILL.md").unwrap().as_deref(), Some("first"));
        assert_eq!(dir.names(2).unwrap(), vec!["SKILL.md"]);
        assert!(dir.read("../config.toml").is_err());
        assert!(!f.0.join("SKILL.md").exists());
        assert!(moved.join("SKILL.md").exists());
    }

    #[test]
    fn go_catalog_uses_public_endpoint_only_after_matching_host_approval() {
        let base = "https://opencode.ai/inference/go/openai/v1";
        let mut p = json!({"action":"provider","name":"OpenCode Go","id":"opencode-go","baseURL":base,"envKey":"GO_KEY"});
        let mut doc = DocumentMut::new();
        let zen = "https://opencode.ai/zen/v1";
        let allow = Targets::from([
            (base.into(), vec!["GO_KEY".into()]),
            (zen.into(), vec!["ZEN_KEY".into()]),
        ]);
        assert_eq!(
            update_provider(&mut doc, &p, &Targets::new()),
            Err("unapproved_endpoint")
        );
        p["baseURL"] = json!(zen);
        p["envKey"] = json!("ZEN_KEY");
        assert_eq!(
            update_provider(&mut doc, &p, &allow),
            Err("unapproved_endpoint")
        );
        p["baseURL"] = json!(base);
        p["envKey"] = json!("GO_KEY");
        update_provider(&mut doc, &p, &allow).unwrap();
        let target = &doc["model_providers"]["opencode-go"];
        assert!(catalog_target("opencode-go", target, &Targets::new()).is_err());
        let (url, headers) = catalog_target("opencode-go", target, &allow).unwrap();
        assert_eq!(url.as_str(), "https://opencode.ai/inference/go/v1/models");
        assert!(headers.is_empty());
    }
}
