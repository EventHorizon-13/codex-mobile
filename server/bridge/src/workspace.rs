//! Authenticated mobile workspace extension. No client-selected executable, root, raw
//! command line or patch. Run on the blocking pool. An OS identity and workspace
//! must only be shared by mutually trusted clients; do not share with other tenants.
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    env,
    fs::{self, File},
    io::{Read, Seek, SeekFrom, Write},
    path::{Component, Path, PathBuf},
    process::{Command, Stdio},
    sync::Mutex,
    thread,
    time::{Duration, Instant},
};
type R<T> = Result<T, &'static str>;
const BAD: &str = "invalid_params";
const DENIED: &str = "workspace_denied";
const STALE: &str = "workspace_changed_refresh";
const IO: &str = "workspace_io_error";
const TOO_LARGE: &str = "workspace_response_too_large";
const PAGE_BYTES: usize = 120 * 1024;
const MAX_GIT_BYTES: usize = 8 * 1024 * 1024;
static GIT_LOCK: Mutex<()> = Mutex::new(());

pub(crate) fn handle(method: &str, params: &Value) -> R<Value> {
    let root = env::var_os("CODEX_MOBILE_WORKSPACE").ok_or(DENIED)?;
    let root = PathBuf::from(root);
    if !root.is_absolute() {
        return Err(DENIED);
    }
    let root = root.canonicalize().map_err(|_| DENIED)?;
    if root.parent().is_none() {
        return Err(DENIED);
    }
    let allow_write = env::var("CODEX_MOBILE_GIT_WRITE").as_deref() == Ok("1");
    let result = dispatch(&root, allow_write, method, params)?;
    if serde_json::to_vec(&result).map_err(|_| IO)?.len() > 950_000 {
        return Err(TOO_LARGE);
    }
    Ok(result)
}

fn nonempty<'a>(p: &'a Value, key: &str) -> R<&'a str> {
    p[key]
        .as_str()
        .filter(|s| !s.is_empty() && s.len() <= 4096 && !s.contains('\0'))
        .ok_or(BAD)
}
fn num(p: &Value, key: &str, default: usize) -> R<usize> {
    if p.get(key).is_none() {
        return Ok(default);
    }
    p[key]
        .as_u64()
        .and_then(|v| usize::try_from(v).ok())
        .ok_or(BAD)
}
fn safe_relative(s: &str) -> R<&Path> {
    if s.len() > 4096 || s.contains(['\\', '\0']) || s.chars().any(char::is_control) {
        return Err(DENIED);
    }
    let path = Path::new(s);
    for part in path.components() {
        match part {
            Component::Normal(n) if !n.eq_ignore_ascii_case(".git") => {}
            _ => return Err(DENIED),
        }
    }
    Ok(path)
}
fn dispatch(root: &Path, write: bool, method: &str, p: &Value) -> R<Value> {
    let cwd = Path::new(nonempty(p, "cwd")?);
    let rel = cwd.strip_prefix(root).map_err(|_| DENIED)?;
    safe_relative(rel.to_str().ok_or(DENIED)?)?;
    let dir = open_scoped(root, rel, true)?;
    let cwd = root.join(rel);
    if let Some(op) = method.strip_prefix("mobile/files/") {
        // Pin the authorized cwd across traversal, including a concurrent parent rename.
        #[cfg(target_os = "linux")]
        let cwd = PathBuf::from(format!(
            "/proc/self/fd/{}/.",
            std::os::fd::AsRawFd::as_raw_fd(&dir)
        ));
        let path = match p.get("path") {
            None => Path::new(""),
            Some(v) => safe_relative(v.as_str().ok_or(BAD)?)?,
        };
        return match op {
            "read" => read_file(&cwd, path, p),
            "list" => list(&cwd, path, p),
            "search" => search(&cwd, path, p),
            _ => Err(BAD),
        };
    }
    let op = method.strip_prefix("mobile/git/").ok_or(BAD)?;
    let _lock = GIT_LOCK.try_lock().map_err(|_| "git_busy")?;
    let metadata = cwd.join(".git");
    if !metadata.symlink_metadata().is_ok_and(|m| m.is_dir()) || metadata.join("commondir").exists()
    {
        return Err("workspace_git_root_required");
    }
    // Require a real in-scope repository, never implicitly discover a parent repo
    // (including a worktree whose .git file points outside the authorized tree).
    let git = Git {
        cwd: &cwd,
        dir: &dir,
    };
    git.check_config()?;
    if Path::new(git.text(&["rev-parse", "--show-toplevel"])?.trim_end()) != cwd {
        return Err(DENIED);
    }
    match op {
        "status" => git.status(write),
        "diff" => git.diff_page(p),
        "history" => git.history(p),
        "refs" => git.refs(),
        _ if !write => Err("git_read_only"),
        _ => git.mutate(op, p),
    }
}

// Pin every parent descriptor. O_NONBLOCK prevents a FIFO replacing a scanned
// file from blocking the pool. A file is read only after its type was verified.
#[cfg(unix)]
fn open_scoped(root: &Path, path: &Path, directory: bool) -> R<File> {
    use std::ffi::CString;
    use std::os::{
        fd::{AsRawFd, FromRawFd},
        unix::{ffi::OsStrExt, fs::OpenOptionsExt},
    };
    let mut file = File::options()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(root)
        .map_err(|_| DENIED)?;
    let mut parts = path.components().peekable();
    while let Some(part) = parts.next() {
        let Component::Normal(n) = part else {
            return Err(DENIED);
        };
        let n = CString::new(n.as_bytes()).map_err(|_| DENIED)?;
        let mut flags = libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK | libc::O_RDONLY;
        if directory || parts.peek().is_some() {
            flags |= libc::O_DIRECTORY;
        }
        // SAFETY: the parent remains open, n is a NUL-terminated owned string.
        let fd = unsafe { libc::openat(file.as_raw_fd(), n.as_ptr(), flags) };
        if fd < 0 {
            return Err(DENIED);
        }
        // SAFETY: openat returned a newly owned descriptor.
        file = unsafe { File::from_raw_fd(fd) };
    }
    let meta = file.metadata().map_err(|_| IO)?;
    if (directory && !meta.is_dir()) || (!directory && !meta.is_file()) {
        return Err(DENIED);
    }
    Ok(file)
}

#[cfg(not(unix))]
fn open_scoped(_: &Path, _: &Path, _: bool) -> R<File> {
    Err(DENIED)
}

fn read_file(root: &Path, path: &Path, p: &Value) -> R<Value> {
    let mut f = open_scoped(root, path, false)?;
    let m = f.metadata().map_err(|_| IO)?;
    let len = m.len();
    let revision = format!(
        "{:x}",
        Sha256::digest(format!("{:?}-{len}-{:?}", path, m.modified()))
    );
    if p.get("expected").is_some() && p["expected"] != revision {
        return Err(STALE);
    }
    let off = num(p, "offset", 0)? as u64;
    if off > len {
        return Err(BAD);
    }
    let max = num(p, "limit", 256 * 1024)?.clamp(1, 384 * 1024) as u64;
    f.seek(SeekFrom::Start(off)).map_err(|_| IO)?;
    let mut data = Vec::new();
    f.take(max).read_to_end(&mut data).map_err(|_| IO)?;
    let next = off + data.len() as u64;
    if next < len && data.is_empty() {
        return Err(STALE);
    }
    Ok(
        json!({"dataBase64":STANDARD.encode(&data),"size":len,"revision":revision,"nextOffset":(next<len).then_some(next)}),
    )
}

#[derive(PartialEq, Eq, PartialOrd, Ord)]
struct Entry {
    file: bool,
    name: String,
}
fn children(root: &Path, rel: &Path, hidden: bool) -> R<Vec<Entry>> {
    let dir = open_scoped(root, rel, true)?;
    #[cfg(target_os = "linux")]
    let target = PathBuf::from(format!(
        "/proc/self/fd/{}",
        std::os::fd::AsRawFd::as_raw_fd(&dir)
    ));
    #[cfg(not(target_os = "linux"))]
    let target = {
        let _ = &dir;
        root.join(rel)
    };
    let mut out = Vec::new();
    for item in fs::read_dir(target).map_err(|_| IO)? {
        let Ok(item) = item else { continue };
        let Ok(name) = item.file_name().into_string() else {
            continue;
        };
        if (!hidden && name.starts_with('.')) || safe_relative(&name).is_err() {
            continue;
        }
        let Ok(kind) = item.file_type() else { continue };
        if !kind.is_dir() && !kind.is_file() {
            continue;
        }
        if out.len() >= 50_000 {
            return Err("directory_entry_limit");
        }
        out.push(Entry {
            file: kind.is_file(),
            name,
        });
    }
    out.sort_unstable();
    Ok(out)
}
fn list(root: &Path, rel: &Path, p: &Value) -> R<Value> {
    let items = children(root, rel, p["hidden"] == true)?;
    let offset = num(p, "offset", 0)?;
    let limit = num(p, "limit", 150)?.clamp(1, 250);
    let mut entries = Vec::new();
    let mut bytes = 0;
    for e in items.iter().skip(offset).take(limit) {
        let path = rel.join(&e.name);
        bytes += path.as_os_str().len() + e.name.len();
        if bytes > 360_000 {
            break;
        }
        entries.push(json!({"fileName":e.name,"isDirectory":!e.file,"path":path}));
    }
    let next = offset.saturating_add(entries.len());
    Ok(json!({"entries":entries,"nextOffset":(next<items.len()).then_some(next)}))
}
fn search(root: &Path, rel: &Path, p: &Value) -> R<Value> {
    let q = nonempty(p, "query")?.to_lowercase();
    if q.len() > 256 || q.trim().is_empty() {
        return Err(BAD);
    }
    let hidden = p["hidden"] == true;
    let offset = num(p, "offset", 0)?;
    let limit = num(p, "limit", 50)?.clamp(1, 100);
    let mut hits = Vec::new();
    let mut dirs = vec![rel.to_path_buf()];
    let mut seen = 0usize;
    let mut scanned = 0usize;
    let mut files = 0;
    let mut bounded = false;
    let mut more = false;
    let deadline = Instant::now() + Duration::from_secs(5);
    'walk: while let Some(dir) = dirs.pop() {
        let entries = match children(root, &dir, hidden) {
            Ok(v) => v,
            Err(_) if dir != rel => {
                bounded = true;
                continue;
            }
            Err(e) => return Err(e),
        };
        for item in entries {
            let path = dir.join(&item.name);
            if path.as_os_str().len() > 4096 || path.components().count() > 64 {
                bounded = true;
                continue;
            }
            if Instant::now() > deadline
                || scanned > 128 * 1024 * 1024
                || files >= 20_000
                || dirs.len() > 4096
            {
                bounded = true;
                break 'walk;
            }
            if !item.file {
                dirs.push(path.clone());
            }
            if p["namesOnly"] == true {
                if item.name.to_lowercase().contains(&q) {
                    if seen >= offset {
                        if hits.len() >= limit {
                            more = true;
                            break 'walk;
                        }
                        hits.push(json!({"path":path,"isDirectory":!item.file}));
                    }
                    seen += 1;
                }
                continue;
            }
            if !item.file {
                continue;
            }
            files += 1;
            let Ok(file) = open_scoped(root, &path, false) else {
                continue;
            };
            let mut buf = Vec::new();
            let Ok(count) = file.take(2 * 1024 * 1024 + 1).read_to_end(&mut buf) else {
                continue;
            };
            scanned += count;
            if count > 2 * 1024 * 1024 {
                bounded = true;
                continue;
            }
            if buf.contains(&0) {
                continue;
            }
            let Ok(text) = std::str::from_utf8(&buf) else {
                continue;
            };
            for (i, line) in text.lines().enumerate() {
                if !line.to_lowercase().contains(&q) {
                    continue;
                }
                if seen >= offset {
                    if hits.len() >= limit {
                        more = true;
                        break 'walk;
                    }
                    hits.push(json!({"path":path,"line":i+1,"text":line.chars().take(250).collect::<String>()}));
                }
                seen += 1;
            }
        }
    }
    Ok(json!({"matches":hits,"truncated":bounded,"nextOffset":more.then_some(seen)}))
}

struct Git<'a> {
    cwd: &'a Path,
    dir: &'a File,
}
impl Git<'_> {
    // The host must provision the repository and own .git. Fail closed on
    // redirection and locally configured executable drivers, even on status.
    fn check_config(&self) -> R<()> {
        for item in [
            ".git/config",
            ".git/HEAD",
            ".git/index",
            ".git/objects",
            ".git/refs",
        ] {
            if self
                .cwd
                .join(item)
                .symlink_metadata()
                .is_ok_and(|m| m.is_symlink())
            {
                return Err(DENIED);
            }
        }
        if self.cwd.join(".git/objects/info/alternates").exists() {
            return Err(DENIED);
        }
        let names = self.text(&[
            "config",
            "--local",
            "--no-includes",
            "--name-only",
            "--null",
            "--list",
        ])?;
        for k in names.split_terminator('\0') {
            let k = k.to_ascii_lowercase();
            let unsafe_key = [
                "include.",
                "includeif.",
                "filter.",
                "url.",
                "protocol.",
                "credential.",
                "gpg.",
                "diff.",
                "merge.",
                "http.",
                "https.",
                "submodule.",
                "extensions.",
                "alias.",
                "maintenance.",
                "fsck.",
                "pager.",
            ]
            .iter()
            .any(|prefix| k.starts_with(prefix))
                || matches!(
                    k.as_str(),
                    "core.worktree"
                        | "core.gitproxy"
                        | "core.sshcommand"
                        | "core.askpass"
                        | "core.attributesfile"
                        | "core.excludesfile"
                        | "core.alternaterefscommand"
                        | "core.fsmonitor"
                        | "core.hookspath"
                        | "core.editor"
                        | "core.pager"
                        | "commit.template"
                        | "commit.gpgsign"
                        | "interactive.difffilter"
                        | "log.showsignature"
                )
                || (k.starts_with("remote.") && !k.ends_with(".url") && !k.ends_with(".fetch"))
                || k.ends_with(".mergeoptions");
            if unsafe_key {
                return Err(DENIED);
            }
        }
        Ok(())
    }
    fn run(&self, args: &[&str], input: Option<&[u8]>) -> R<Vec<u8>> {
        let mut cmd = Command::new("git");
        cmd.current_dir(self.cwd)
            .env_clear()
            .env(
                "PATH",
                env::var_os("PATH").unwrap_or_else(|| "/usr/bin:/bin".into()),
            )
            .env(
                "HOME",
                env::var_os("HOME").unwrap_or_else(|| "/nonexistent".into()),
            )
            .env("GIT_TERMINAL_PROMPT", "0")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_ALLOW_PROTOCOL", "https")
            .env("GIT_NO_REPLACE_OBJECTS", "1")
            .env("GIT_NO_LAZY_FETCH", "1")
            .env("GIT_OPTIONAL_LOCKS", "0")
            .env("LC_ALL", "C")
            .args([
                "--no-pager",
                "--literal-pathspecs",
                "-c",
                "core.hooksPath=/dev/null",
                "-c",
                "core.fsmonitor=false",
                "-c",
                "credential.helper=",
                "-c",
                "commit.gpgsign=false",
                "-c",
                "tag.gpgsign=false",
                "-c",
                "diff.external=",
                "-c",
                "submodule.recurse=false",
                "-c",
                "fetch.recurseSubmodules=false",
                "-c",
                "fetch.prune=false",
                "-c",
                "fetch.pruneTags=false",
                "-c",
                "protocol.file.allow=never",
                "-c",
                "http.followRedirects=false",
                "-c",
                "gc.auto=0",
                "-c",
                "maintenance.auto=false",
            ])
            .args(args)
            .stdin(if input.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        #[cfg(unix)]
        {
            use std::os::{fd::AsRawFd, unix::process::CommandExt};
            cmd.process_group(0);
            let fd = self.dir.as_raw_fd();
            // SAFETY: only async-signal-safe fchdir is called between fork and exec;
            // the borrowed directory outlives spawn. This also pins Git's cwd.
            unsafe {
                cmd.pre_exec(move || {
                    if libc::fchdir(fd) == 0 {
                        Ok(())
                    } else {
                        Err(std::io::Error::last_os_error())
                    }
                });
            }
        }
        let mut child = cmd.spawn().map_err(|_| "git_unavailable")?;
        let mut out = child.stdout.take().ok_or(IO)?;
        let receive = thread::spawn(move || {
            let mut bytes = Vec::new();
            (&mut out)
                .take((MAX_GIT_BYTES + 1) as u64)
                .read_to_end(&mut bytes)
                .map_err(|_| IO)?;
            if bytes.len() > MAX_GIT_BYTES {
                Err(TOO_LARGE)
            } else {
                Ok(bytes)
            }
        });
        let writer = if let (Some(mut stdin), Some(data)) = (child.stdin.take(), input) {
            let data = data.to_owned();
            Some(thread::spawn(move || stdin.write_all(&data)))
        } else {
            None
        };
        let start = Instant::now();
        let status = loop {
            if let Some(s) = child.try_wait().map_err(|_| IO)? {
                break s;
            }
            if start.elapsed() > Duration::from_secs(45) {
                #[cfg(unix)]
                {
                    // SAFETY: spawn gave this still-running child a dedicated process group.
                    unsafe {
                        libc::kill(-(child.id() as i32), libc::SIGKILL);
                    }
                }
                let _ = child.kill();
                let _ = child.wait();
                return Err("git_timeout_refresh");
            }
            thread::sleep(Duration::from_millis(5));
        };
        let bytes = receive.join().map_err(|_| IO)??;
        if let Some(t) = writer {
            t.join().map_err(|_| IO)?.map_err(|_| "git_apply_failed")?;
        }
        if status.success() {
            Ok(bytes)
        } else {
            Err("git_failed_refresh")
        }
    }
    fn text(&self, args: &[&str]) -> R<String> {
        String::from_utf8(self.run(args, None)?).map_err(|_| "git_non_utf8")
    }
    fn status(&self, write: bool) -> R<Value> {
        let raw = self.text(&[
            "status",
            "--porcelain=v1",
            "--branch",
            "-z",
            "--no-renames",
            "-uall",
            "--ignore-submodules=all",
        ])?;
        let mut records = raw.split('\0');
        let branch = records.next().unwrap_or("").trim_start_matches("## ");
        let mut result = json!({"branch":branch,"staged":[],"unstaged":[],"untracked":[],"conflicted":[],"writable":write,"truncated":false});
        let mut n = 0;
        let mut bytes = 0;
        for record in records.filter(|r| !r.is_empty()) {
            if record.len() < 4 {
                continue;
            }
            let Some(path) = record.get(3..) else {
                continue;
            };
            if safe_relative(path).is_err() {
                result["truncated"] = json!(true);
                continue;
            }
            bytes += path.len();
            if n >= 400 || bytes > 240_000 {
                result["truncated"] = json!(true);
                break;
            }
            let xy = &record[..2];
            let mut add = |key: &str| {
                result[key]
                    .as_array_mut()
                    .unwrap()
                    .push(json!({"path":path,"status":xy}));
            };
            match xy {
                "??" => add("untracked"),
                "DD" | "AU" | "UD" | "UA" | "DU" | "AA" | "UU" => add("conflicted"),
                _ => {
                    if !xy.starts_with(' ') {
                        add("staged")
                    }
                    if !xy.ends_with(' ') {
                        add("unstaged")
                    }
                }
            }
            n += 1;
        }
        result["revision"] = json!(self.snapshot(&raw)?);
        Ok(result)
    }
    fn snapshot(&self, raw: &str) -> R<String> {
        let mut h = Sha256::new();
        h.update(raw);
        h.update(self.run(&["for-each-ref", "--format=%(refname) %(objectname)"], None)?);
        h.update(self.run(
            &["config", "--no-includes", "--local", "--null", "--list"],
            None,
        )?);
        h.update(self.run(&["stash", "list", "--format=%H"], None)?);
        for rec in raw.split_terminator('\0').skip(1).take(400) {
            if let Some(path) = rec.get(3..).filter(|p| safe_relative(p).is_ok()) {
                h.update(stamp(&self.cwd.join(path)));
            }
        }
        h.update(self.run(&["ls-files", "-s", "-z"], None)?);
        Ok(format!("{:x}", h.finalize()))
    }
    fn refs(&self) -> R<Value> {
        let names = |args: &[&str]| -> R<Vec<String>> {
            Ok(self
                .text(args)?
                .lines()
                .take(500)
                .map(str::to_owned)
                .collect())
        };
        Ok(
            json!({"branches":names(&["branch","--format=%(refname:short)"])?,
            "remotes":names(&["remote"])?,"tags":names(&["tag","--list"])?,
            "stashes":names(&["stash","list","--format=%gd: %s"])?}),
        )
    }
    fn history(&self, p: &Value) -> R<Value> {
        let offset = num(p, "offset", 0)?;
        if offset > 100_000 {
            return Err(BAD);
        }
        let count = num(p, "limit", 50)?.clamp(1, 100);
        let text = self.text(&[
            "log",
            "--all",
            "--graph",
            "--no-color",
            "--decorate=short",
            "--pretty=format:%h %d %s · %an",
            "--max-count",
            &count.to_string(),
            "--skip",
            &offset.to_string(),
        ])?;
        let more = text.lines().count() >= count && offset + count <= 100_000;
        Ok(
            json!({"graph":text.chars().take(PAGE_BYTES/4).collect::<String>(),"nextOffset":more.then_some(offset+count)}),
        )
    }
    fn patch(&self, path: &str, staged: bool) -> R<String> {
        file_path(self.cwd, path)?;
        let mut args = vec![
            "diff",
            "--no-ext-diff",
            "--no-textconv",
            "--no-renames",
            "--no-color",
            "--ignore-submodules=all",
            "--src-prefix=a/",
            "--dst-prefix=b/",
        ];
        if staged {
            args.push("--cached")
        }
        args.extend(["--", path]);
        self.text(&args)
    }
    fn patch_revision(&self, path: &str, raw: &str) -> String {
        let mut h = Sha256::new();
        h.update(path);
        h.update(raw);
        // A binary diff may not encode the working copy's content.
        if raw.lines().any(|line| line.starts_with("Binary files ")) {
            h.update(stamp(&self.cwd.join(path)));
        }
        format!("{:x}", h.finalize())
    }
    fn diff_page(&self, p: &Value) -> R<Value> {
        let path = nonempty(p, "path")?;
        let staged = match p["side"].as_str().unwrap_or("unstaged") {
            "staged" => true,
            "unstaged" => false,
            _ => return Err(BAD),
        };
        let raw = self.patch(path, staged)?;
        let revision = self.patch_revision(path, &raw);
        if p.get("expected").is_some() {
            expected(p, &revision)?
        }
        let hunks = boundaries(&raw);
        let hunk_count = hunks.len().saturating_sub(1);
        let selected = num(p, "hunk", 0)?;
        if selected > hunk_count {
            return Err(BAD);
        }
        let (start, end) = if hunk_count == 0 && selected == 0 {
            (0, raw.len())
        } else {
            (
                *hunks.get(selected).ok_or(BAD)?,
                *hunks.get(selected + 1).ok_or(BAD)?,
            )
        };
        let text = &raw[start..end];
        let offset = num(p, "offset", 0)?;
        if !text.is_char_boundary(offset) {
            return Err(BAD);
        }
        let mut next = (offset + PAGE_BYTES).min(text.len());
        while !text.is_char_boundary(next) {
            next -= 1
        }
        if next < text.len() {
            if let Some(pos) = text[offset..next].rfind('\n') {
                next = offset + pos + 1
            }
        }
        let mut view = String::new();
        if hunk_count > 0 && offset == 0 && hunks[0] < 4096 {
            view.push_str(&raw[..hunks[0]])
        }
        view.push_str(&text[offset..next]);
        let (mut added, mut removed) = (0, 0);
        for line in raw[hunks[0]..].lines() {
            match line.as_bytes().first() {
                Some(b'+') => added += 1,
                Some(b'-') => removed += 1,
                _ => {}
            }
        }
        Ok(
            json!({"patch":view,"revision":revision,"hunkCount":hunk_count,"hunk":selected,
            "added":added,"removed":removed,"nextOffset":(next<text.len()).then_some(next),
            "canApplyHunk":hunk_count>0 && can_split(&raw[..hunks[0]])}),
        )
    }
    fn mutate(&self, op: &str, p: &Value) -> R<Value> {
        if p["confirm"] != true {
            return Err("git_confirmation_required");
        }
        if matches!(op, "stage" | "unstage" | "discard") {
            self.change_path(op, p)?;
        } else {
            let status = self.status(true)?;
            expected(p, status["revision"].as_str().ok_or(STALE)?)?;
            if status["truncated"] == true {
                return Err("git_too_many_changes");
            }
            let name = || -> R<&str> { valid_ref(nonempty(p, "name")?) };
            match op {
                "commit" => {
                    let msg = nonempty(p, "message")?;
                    if msg.trim().is_empty()
                        || status["staged"].as_array().is_none_or(|a| a.is_empty())
                    {
                        return Err(BAD);
                    }
                    self.run(&["commit", "--no-verify", "-F", "-"], Some(msg.as_bytes()))?;
                }
                "createBranch" => {
                    self.run(&["switch", "-c", name()?], None)?;
                }
                "switch" => {
                    self.run(&["switch", "--no-guess", name()?], None)?;
                }
                "merge" => {
                    self.run(
                        &[
                            "merge",
                            "--no-edit",
                            "--no-autostash",
                            &format!("refs/heads/{}", name()?),
                        ],
                        None,
                    )?;
                }
                "stash" => {
                    self.run(
                        &[
                            "stash",
                            "push",
                            "-m",
                            p["message"].as_str().unwrap_or("Codex Mobile"),
                        ],
                        None,
                    )?;
                }
                "applyStash" | "dropStash" => {
                    let index = num(p, "index", 501)?;
                    if index > 500 {
                        return Err(BAD);
                    }
                    self.run(
                        &[
                            "stash",
                            if op == "dropStash" { "drop" } else { "apply" },
                            &format!("stash@{{{index}}}"),
                        ],
                        None,
                    )?;
                }
                "tag" => {
                    self.run(&["tag", name()?], None)?;
                }
                "deleteTag" => {
                    self.run(&["tag", "-d", name()?], None)?;
                }
                "removeRemote" => {
                    self.run(&["remote", "remove", remote_name(p)?], None)?;
                }
                "addRemote" | "setRemote" => {
                    let url = nonempty(p, "url")?;
                    check_remote(url)?;
                    self.run(
                        &[
                            "remote",
                            if op == "addRemote" { "add" } else { "set-url" },
                            remote_name(p)?,
                            url,
                        ],
                        None,
                    )?;
                }
                "fetch" | "push" | "pull" => {
                    let remote = remote_name(p)?;
                    let mut cmd = vec!["remote", "get-url", "--all"];
                    if op == "push" {
                        cmd.push("--push")
                    }
                    cmd.push(remote);
                    let urls = self.text(&cmd)?;
                    let mut iter = urls.lines();
                    check_remote(iter.next().ok_or(DENIED)?)?;
                    if iter.next().is_some() {
                        return Err(DENIED);
                    }
                    match op {
                        "fetch" => {
                            self.run(
                                &[
                                    "fetch",
                                    "--no-recurse-submodules",
                                    "--no-prune",
                                    remote,
                                    &format!("refs/heads/*:refs/remotes/{remote}/*"),
                                ],
                                None,
                            )?;
                        }
                        "push" | "pull" => {
                            let branch = self.text(&["symbolic-ref", "--short", "HEAD"])?;
                            let branch = valid_ref(branch.trim_end())?;
                            let target = format!("refs/heads/{branch}");
                            if op == "push" {
                                self.run(
                                    &[
                                        "push",
                                        "--porcelain",
                                        "--no-follow-tags",
                                        remote,
                                        &format!("{target}:{target}"),
                                    ],
                                    None,
                                )?;
                            } else {
                                self.run(
                                    &["pull", "--ff-only", "--no-rebase", remote, &target],
                                    None,
                                )?;
                            }
                        }
                        _ => unreachable!(),
                    }
                }
                _ => return Err(BAD),
            }
        }
        Ok(json!({"ok":true}))
    }
    fn change_path(&self, op: &str, p: &Value) -> R<()> {
        let path = nonempty(p, "path")?;
        let file = file_path(self.cwd, path)?;
        let raw = self.patch(path, op == "unstage")?;
        if raw.is_empty() && op == "stage" {
            let status = self.status(true)?;
            if !status["untracked"]
                .as_array()
                .is_some_and(|entries| entries.iter().any(|item| item["path"] == path))
            {
                return Err(STALE);
            }
            expected(p, status["revision"].as_str().ok_or(STALE)?)?;
            if !file.is_file() {
                return Err(BAD);
            }
        } else {
            if raw.is_empty() {
                return Err(STALE);
            }
            expected(p, &self.patch_revision(path, &raw))?;
        }
        if p.get("hunk").is_some() {
            let lines = boundaries(&raw);
            if lines.len() < 2 || !can_split(&raw[..lines[0]]) {
                return Err("git_hunk_unsupported");
            }
            let k = num(p, "hunk", 0)?;
            if k >= lines.len() - 1 {
                return Err(BAD);
            }
            let mut block = raw[..lines[0]].to_owned();
            block.push_str(&raw[lines[k]..lines[k + 1]]);
            let mut cmd = vec!["apply", "--whitespace=nowarn"];
            if op != "discard" {
                cmd.push("--cached")
            }
            if op != "stage" {
                cmd.push("--reverse")
            }
            cmd.push("-");
            self.run(&cmd, Some(block.as_bytes()))?;
        } else {
            match op {
                "stage" => {
                    self.run(&["add", "--", path], None)?;
                }
                "unstage" => {
                    self.run(&["reset", "-q", "--", path], None)?;
                }
                "discard" => {
                    self.run(&["restore", "--worktree", "--", path], None)?;
                }
                _ => return Err(BAD),
            }
        }
        Ok(())
    }
}
fn stamp(file: &Path) -> String {
    file.symlink_metadata()
        .map(|m| format!("{}:{:?}", m.len(), m.modified()))
        .unwrap_or_default()
}
fn can_split(header: &str) -> bool {
    ![
        "new file mode",
        "deleted file mode",
        "old mode",
        "new mode",
        "diff --cc",
        "diff --combined",
    ]
    .iter()
    .any(|v| header.lines().any(|l| l.starts_with(v)))
}
fn boundaries(raw: &str) -> Vec<usize> {
    let mut locations: Vec<_> = raw.match_indices("\n@@ ").map(|(i, _)| i + 1).collect();
    locations.push(raw.len());
    locations
}
fn expected(p: &Value, revision: &str) -> R<()> {
    if p["expected"].as_str() == Some(revision) {
        Ok(())
    } else {
        Err(STALE)
    }
}
fn file_path(root: &Path, path: &str) -> R<PathBuf> {
    let rel = safe_relative(path)?;
    if rel.as_os_str().is_empty() || path.ends_with('/') {
        return Err(BAD);
    }
    open_scoped(root, rel.parent().ok_or(BAD)?, true)?;
    let abs = root.join(rel);
    match abs.symlink_metadata() {
        Ok(m) if !m.is_file() => return Err(DENIED),
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(DENIED),
        _ => (),
    }
    Ok(abs)
}
fn valid_ref(s: &str) -> R<&str> {
    if s.starts_with(['-', '/', '.'])
        || s.ends_with(['.', '/'])
        || s.len() > 255
        || s.contains("..")
        || s.contains("//")
        || s.split('/')
            .any(|v| v.starts_with('.') || v.ends_with(".lock"))
        || !s
            .chars()
            .all(|c| c.is_alphanumeric() || matches!(c, '.' | '_' | '/' | '-'))
    {
        return Err(BAD);
    }
    Ok(s)
}
fn remote_name(p: &Value) -> R<&str> {
    let n = valid_ref(nonempty(p, "remote")?)?;
    if n.contains('/') || n.contains('.') {
        return Err(BAD);
    }
    Ok(n)
}
fn check_remote(url: &str) -> R<()> {
    let rest = url.strip_prefix("https://").ok_or(DENIED)?;
    let (host, path) = rest.split_once('/').ok_or(DENIED)?;
    let approved = env::var("CODEX_MOBILE_GIT_HOSTS").unwrap_or_default();
    if host.is_empty()
        || !host
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-'))
        || !approved
            .split(',')
            .any(|h| h.trim().eq_ignore_ascii_case(host))
        || path.is_empty()
        || path.contains("..")
        || !path
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'/' | b'.' | b'-' | b'_'))
    {
        return Err(DENIED);
    }
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU32, Ordering};
    static REPO_TEST: Mutex<()> = Mutex::new(());
    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self {
            static N: AtomicU32 = AtomicU32::new(0);
            let p = std::env::temp_dir().join(format!(
                "cm-rpc-{}-{}",
                std::process::id(),
                N.fetch_add(1, Ordering::Relaxed)
            ));
            fs::create_dir(&p).unwrap();
            Self(p.canonicalize().unwrap())
        }
        fn call(&self, route: &str, mut params: Value) -> R<Value> {
            params["cwd"] = json!(self.0);
            dispatch(&self.0, true, route, &params)
        }
        fn git(&self, args: &[&str]) {
            assert!(Command::new("git")
                .current_dir(&self.0)
                .args(args)
                .status()
                .unwrap()
                .success());
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    #[test]
    fn bounded_reads_search_and_containment() {
        let f = Fixture::new();
        fs::write(f.0.join("a file"), "first\nneedle\n").unwrap();
        fs::write(f.0.join(".hidden"), "needle").unwrap();
        let read = f
            .call("mobile/files/read", json!({"path":"a file","limit":5}))
            .unwrap();
        assert_eq!(read["dataBase64"], "Zmlyc3Q=");
        assert_eq!(read["nextOffset"], 5);
        let found = f
            .call("mobile/files/search", json!({"query":"needle"}))
            .unwrap();
        assert_eq!(found["matches"].as_array().unwrap().len(), 1);
        assert_eq!(found["matches"][0]["line"], 2);
        #[cfg(unix)]
        std::os::unix::fs::symlink(std::env::temp_dir(), f.0.join("link")).unwrap();
        for path in ["../escape", "/etc/passwd", ".git/config", "link/outside"] {
            assert!(f.call("mobile/files/read", json!({"path":path})).is_err());
        }
        assert!(dispatch(&f.0, true, "mobile/files/list", &json!({"cwd":"/"})).is_err());
    }
    #[test]
    fn guards_repo_operations_and_refreshes_revisions() {
        let _guard = REPO_TEST.lock().unwrap();
        let f = Fixture::new();
        f.git(&["init", "-q"]);
        f.git(&["config", "user.name", "Fixture"]);
        f.git(&["config", "user.email", "test@example.invalid"]);
        fs::write(f.0.join("sample.txt"), "initial").unwrap();
        let status = f.call("mobile/git/status", json!({})).unwrap();
        let old = json!({"path":"sample.txt","expected":status["revision"],"confirm":true});
        f.call("mobile/git/stage", old.clone()).unwrap();
        assert_eq!(f.call("mobile/git/commit", old), Err(STALE));
        let current = f.call("mobile/git/status", json!({})).unwrap();
        f.call(
            "mobile/git/commit",
            json!({"message":"fixture","expected":current["revision"],"confirm":true}),
        )
        .unwrap();
        assert!(f.call("mobile/git/history", json!({})).unwrap()["graph"]
            .as_str()
            .unwrap()
            .contains("fixture"));
        f.git(&["config", "filter.fixture.clean", "unsafe"]);
        assert_eq!(f.call("mobile/git/status", json!({})), Err(DENIED));
    }
    #[test]
    fn per_hunk_stage_unstage_and_guarded_discard() {
        let _guard = REPO_TEST.lock().unwrap();
        let f = Fixture::new();
        f.git(&["init", "-q"]);
        let original = (1..=32).map(|i| format!("line {i}\n")).collect::<String>();
        let path = "a space.txt";
        fs::write(f.0.join(path), &original).unwrap();
        f.git(&["add", path]);
        f.git(&[
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=test@example.invalid",
            "commit",
            "-qm",
            "base",
        ]);
        fs::write(
            f.0.join(path),
            original
                .replace("line 2\n", "changed\n")
                .replace("line 31\n", "more\n"),
        )
        .unwrap();
        let diff = f.call("mobile/git/diff", json!({"path":path})).unwrap();
        assert_eq!(diff["hunkCount"], 2);
        let mut params =
            json!({"path":path,"hunk":0,"expected":diff["revision"],"cwd":f.0,"confirm":true});
        assert!(dispatch(&f.0, false, "mobile/git/stage", &params).is_err());
        f.call("mobile/git/stage", params.clone()).unwrap();
        assert!(f.call("mobile/git/stage", params.clone()).is_err());
        let staged = f
            .call("mobile/git/diff", json!({"path":path,"side":"staged"}))
            .unwrap();
        assert_eq!(staged["hunkCount"], 1);
        params["expected"] = staged["revision"].clone();
        f.call("mobile/git/unstage", params.clone()).unwrap();
        params["expected"] = diff["revision"].clone();
        params["confirm"] = json!(false);
        assert!(f.call("mobile/git/discard", params.clone()).is_err());
        params["confirm"] = json!(true);
        f.call("mobile/git/discard", params).unwrap();
        assert_eq!(
            fs::read_to_string(f.0.join(path)).unwrap(),
            original.replace("line 31\n", "more\n")
        );
    }
}
