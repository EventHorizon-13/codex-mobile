//! One upload per authenticated connection. Files are created only after
//! byte-count and digest verification, never from a user-supplied destination.
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    env,
    ffi::CString,
    fs::{self, File},
    io::{Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::Duration,
};

const MAX: usize = 10 * 1024 * 1024;
const CHUNK: usize = 256 * 1024;
const CAPACITY: u64 = 64 * 1024 * 1024;
const FOLDER: &str = ".codex-mobile-attachments";
const BAD: &str = "invalid_attachment";
const DENIED: &str = "attachments_disabled_or_unsafe";
const FULL: &str = "attachment_quota";
const IO: &str = "attachment_io";
type R<T> = Result<T, &'static str>;

pub(crate) fn root(tenant: Option<&Path>) -> Option<PathBuf> {
    if env::var_os("CODEX_MOBILE_ATTACHMENTS")? != "1" {
        return None;
    }
    let raw = PathBuf::from(env::var_os("CODEX_MOBILE_WORKSPACE")?);
    let p = raw.canonicalize().ok()?;
    if let Some(tenant) = tenant {
        let meta = raw.symlink_metadata().ok()?;
        if tenant != p
            || p != raw
            || !meta.is_dir()
            || meta.uid() != unsafe { libc::geteuid() }
            || meta.mode() & 0o077 != 0
        {
            return None;
        }
    }
    (raw.is_absolute() && p.parent().is_some() && p.is_dir() && p.to_str().is_some()).then_some(p)
}

#[derive(Default)]
pub(crate) struct Session(Mutex<Option<Pending>>);
struct Pending {
    id: String,
    name: String,
    size: usize,
    hash: String,
    bytes: Vec<u8>,
}

impl Session {
    pub(crate) fn call(
        self: &Arc<Self>,
        tenant: Option<&Path>,
        method: &str,
        params: &Value,
    ) -> R<Value> {
        let root = root(tenant).ok_or(DENIED)?;
        let result = self.apply(&root, method, params)?;
        if method == "mobile/attachments/begin" {
            let weak = Arc::downgrade(self);
            let token = result["id"].clone();
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_secs(180)).await;
                if let Some(session) = weak.upgrade() {
                    let _ = session.apply(&root, "mobile/attachments/cancel", &json!({"id":token}));
                }
            });
        }
        Ok(result)
    }

    fn apply(&self, root: &Path, method: &str, p: &Value) -> R<Value> {
        let mut guard = self.0.lock().map_err(|_| IO)?;
        if method == "mobile/attachments/begin" {
            if guard.is_some() {
                return Err("attachment_busy");
            }
            let name = p["name"].as_str().ok_or(BAD)?;
            let size = p["size"]
                .as_u64()
                .filter(|n| (1..=MAX as u64).contains(n))
                .ok_or(BAD)? as usize;
            let hash = p["sha256"]
                .as_str()
                .filter(|s| s.len() == 64 && s.bytes().all(|x| x.is_ascii_hexdigit()))
                .ok_or(BAD)?;
            if name.trim().is_empty()
                || name.len() > 192
                || matches!(name, "." | "..")
                || name.contains(['/', '\\'])
                || name.chars().any(char::is_control)
            {
                return Err(BAD);
            }
            let mut random = [0; 16];
            getrandom::fill(&mut random).map_err(|_| IO)?;
            let id = format!("{:032x}", u128::from_le_bytes(random));
            *guard = Some(Pending {
                id: id.clone(),
                size,
                hash: hash.to_ascii_lowercase(),
                name: name.to_owned(),
                bytes: Vec::new(),
            });
            return Ok(json!({"id":id,"chunkSize":CHUNK}));
        }
        let upload = guard
            .as_mut()
            .filter(|e| Some(e.id.as_str()) == p["id"].as_str())
            .ok_or(BAD)?;
        match method {
            "mobile/attachments/cancel" => {
                *guard = None;
                Ok(json!({"ok":true}))
            }
            "mobile/attachments/chunk" => {
                let encoded = p["data"]
                    .as_str()
                    .filter(|s| !s.is_empty() && s.len() <= CHUNK.div_ceil(3) * 4)
                    .ok_or(BAD)?;
                if p["offset"].as_u64() != Some(upload.bytes.len() as u64) {
                    return Err(BAD);
                }
                let block = STANDARD.decode(encoded).map_err(|_| BAD)?;
                if block.is_empty()
                    || block.len() > CHUNK
                    || block.len() + upload.bytes.len() > upload.size
                {
                    return Err(BAD);
                }
                upload.bytes.extend_from_slice(&block);
                Ok(json!({"offset":upload.bytes.len()}))
            }
            "mobile/attachments/finish" => {
                let completed = guard.take().ok_or(BAD)?;
                if completed.size != completed.bytes.len()
                    || format!("{:x}", Sha256::digest(&completed.bytes)) != completed.hash
                {
                    return Err(BAD);
                }
                let path = store(root, &completed)?;
                Ok(json!({"path":path,"size":completed.size,"sha256":completed.hash}))
            }
            _ => Err(BAD),
        }
    }
}

// Only one authenticated socket can lease a worker. Also serialize quota checks
// with writes by another worker that was explicitly assigned this same root.
fn store(root: &Path, upload: &Pending) -> R<PathBuf> {
    let parent = File::options()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(root)
        .map_err(|_| DENIED)?;
    let folder = CString::new(FOLDER).map_err(|_| IO)?;
    // SAFETY: the directory descriptor is live and names are fixed C strings.
    let created = unsafe { libc::mkdirat(parent.as_raw_fd(), folder.as_ptr(), 0o700) } == 0;
    if !created && std::io::Error::last_os_error().kind() != std::io::ErrorKind::AlreadyExists {
        return Err(IO);
    }
    let fd = unsafe {
        libc::openat(
            parent.as_raw_fd(),
            folder.as_ptr(),
            libc::O_DIRECTORY | libc::O_CLOEXEC | libc::O_RDONLY | libc::O_NOFOLLOW,
        )
    };
    if fd < 0 {
        return Err(DENIED);
    }
    // SAFETY: successful openat returns an owned descriptor.
    let dir = unsafe { File::from_raw_fd(fd) };
    let m = dir.metadata().map_err(|_| IO)?;
    if m.uid() != unsafe { libc::geteuid() } || m.mode() & 0o077 != 0 {
        return Err(DENIED);
    }
    if unsafe { libc::flock(fd, libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Err("attachment_busy");
    }
    let base = root.join(FOLDER);
    let same_dir = || {
        base.symlink_metadata()
            .is_ok_and(|s| s.is_dir() && s.ino() == m.ino() && s.dev() == m.dev())
    };
    if !same_dir() {
        return Err(DENIED);
    }
    if created {
        write_new(&dir, ".gitignore", b"*\n")?;
    }
    // Do not follow a replaced ignore file, or block on a pipe.
    let ignore_fd = unsafe {
        libc::openat(
            fd,
            c".gitignore".as_ptr(),
            libc::O_CLOEXEC | libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK,
        )
    };
    if ignore_fd < 0 {
        return Err(DENIED);
    }
    let mut ignore = unsafe { File::from_raw_fd(ignore_fd) };
    let mut bytes = [0u8; 2];
    if !ignore
        .metadata()
        .is_ok_and(|s| s.is_file() && s.len() == 2 && s.nlink() == 1)
        || ignore.read_exact(&mut bytes).is_err()
        || &bytes != b"*\n"
    {
        return Err(DENIED);
    }
    let mut total = upload.size as u64;
    for (index, entry) in fs::read_dir(&base).map_err(|_| IO)?.enumerate() {
        if index >= 128 {
            return Err(FULL);
        }
        let entry = entry.map_err(|_| IO)?;
        let info = entry.metadata().map_err(|_| IO)?;
        if !info.is_file() || info.nlink() != 1 {
            return Err(DENIED);
        }
        total = total.saturating_add(info.len());
        if total > CAPACITY {
            return Err(FULL);
        }
    }
    let leaf = upload
        .name
        .chars()
        .map(|c| {
            if c.is_alphanumeric() || matches!(c, '.' | '-' | '_') {
                c
            } else {
                '_'
            }
        })
        .collect::<String>();
    let filename = format!("{}-{leaf}", upload.id);
    if !same_dir() {
        return Err(DENIED);
    }
    write_new(&dir, &filename, &upload.bytes)?;
    if !same_dir() {
        return Err(DENIED);
    }
    Ok(base.join(filename))
}

fn write_new(dir: &File, name: &str, bytes: &[u8]) -> R<()> {
    let name = CString::new(name).map_err(|_| BAD)?;
    // SAFETY: live descriptor, non-null C string, explicit creation mode.
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            libc::O_EXCL | libc::O_NOFOLLOW | libc::O_WRONLY | libc::O_CREAT | libc::O_CLOEXEC,
            0o600 as libc::c_int,
        )
    };
    if fd < 0 {
        return Err(IO);
    }
    let mut file = unsafe { File::from_raw_fd(fd) };
    if file.write_all(bytes).and_then(|_| file.sync_all()).is_err() {
        unsafe {
            libc::unlinkat(dir.as_raw_fd(), name.as_ptr(), 0);
        }
        return Err(IO);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn uploads_are_ordered_scoped_and_only_commit_complete_bytes() {
        let base = env::temp_dir().join(format!("cm-attachments-{}", std::process::id()));
        fs::create_dir(&base).unwrap();
        let s = Session::default();
        let mut begin =
            json!({"name":"../escape","size":4,"sha256":format!("{:x}",Sha256::digest(b"test"))});
        let start = "mobile/attachments/begin";
        let chunk = "mobile/attachments/chunk";
        let finish = "mobile/attachments/finish";
        assert!(s.apply(&base, start, &begin).is_err());
        begin["name"] = json!("预算 1.xlsx");
        let ticket = s.apply(&base, start, &begin).unwrap();
        let mut p = json!({"id":ticket["id"],"offset":1,"data":"dGVzdA=="});
        assert!(s.apply(&base, chunk, &p).is_err());
        assert!(Session::default().apply(&base, chunk, &p).is_err());
        assert!(s.apply(&base, finish, &p).is_err());
        assert!(!base.join(FOLDER).exists());
        p["id"] = s.apply(&base, start, &begin).unwrap()["id"].clone();
        p["offset"] = json!(0);
        assert_eq!(s.apply(&base, chunk, &p).unwrap()["offset"], 4);
        let result = s.apply(&base, finish, &p).unwrap();
        let file = PathBuf::from(result["path"].as_str().unwrap());
        assert_eq!(file.parent().unwrap(), base.join(FOLDER));
        assert_eq!(fs::read(&file).unwrap(), b"test");
        assert_eq!(file.metadata().unwrap().mode() & 0o077, 0);
        assert!(s.apply(&base, finish, &p).is_err());
        fs::remove_dir_all(&base).unwrap();
    }
}
