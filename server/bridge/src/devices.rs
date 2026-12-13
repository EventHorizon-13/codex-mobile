//! Only explicitly enrolled owner devices can log in. Legacy records can be
//! listed and revoked, but never gain new rights on upgrade.
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    fs::{self, OpenOptions},
    io::{Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::PathBuf,
    time::{SystemTime, UNIX_EPOCH},
};
use subtle::ConstantTimeEq;

type Result<T> = std::result::Result<T, &'static str>;
const MAX_DEVICES: usize = 32;
pub(crate) struct Devices {
    dir: PathBuf,
}

fn digest(token: &str) -> String {
    format!("{:x}", Sha256::digest(token.as_bytes()))
}
fn valid(id: &str) -> bool {
    id.len() == 24 && id.bytes().all(|b| b.is_ascii_hexdigit())
}
fn name(value: &Value) -> Result<&str> {
    value["name"]
        .as_str()
        .map(str::trim)
        .filter(|s| !s.is_empty() && s.len() <= 96 && !s.chars().any(char::is_control))
        .ok_or("invalid_device_name")
}

impl Devices {
    pub(crate) fn open(dir: PathBuf) -> Result<Self> {
        let meta = fs::symlink_metadata(&dir).map_err(|_| "invalid device directory")?;
        if !dir.is_absolute()
            || !meta.is_dir()
            || meta.uid() != unsafe { libc::geteuid() }
            || meta.mode() & 0o077 != 0
        {
            return Err("expected absolute, private service-owned device directory");
        }
        Ok(Self { dir })
    }
    fn read(&self, id: &str) -> Result<Value> {
        if !valid(id) {
            return Err("invalid_device");
        }
        let f = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(self.dir.join(format!("{id}.json")))
            .map_err(|_| "unknown_device")?;
        let meta = f.metadata().map_err(|_| "unknown_device")?;
        if !meta.is_file()
            || meta.len() > 1024
            || meta.uid() != unsafe { libc::geteuid() }
            || meta.mode() & 0o077 != 0
            || meta.nlink() != 1
        {
            return Err("invalid_device_record");
        }
        let mut data = vec![];
        f.take(1025)
            .read_to_end(&mut data)
            .map_err(|_| "unreadable_device_record")?;
        let record: Value = serde_json::from_slice(&data).map_err(|_| "invalid_device_record")?;
        if record["id"] != id || record["createdAt"].as_u64().is_none() {
            return Err("invalid_device_record");
        }
        name(&record)?;
        Ok(record)
    }
    pub(crate) fn authenticate(&self, header: &str) -> Option<String> {
        let token = header.strip_prefix("Bearer ")?;
        if token.len() != 64 || !token.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let hash = digest(token);
        let id = &hash[..24];
        let record = self.read(id).ok()?;
        if record["scope"] != "owner-v1" {
            return None;
        }
        let expected = record["hash"].as_str()?;
        bool::from(expected.as_bytes().ct_eq(hash.as_bytes())).then(|| id.to_owned())
    }
    fn list(&self) -> Result<Vec<Value>> {
        let mut output = vec![];
        let entries = fs::read_dir(&self.dir).map_err(|_| "unreadable_device_directory")?;
        for entry in entries.take(MAX_DEVICES + 1) {
            let filename = entry
                .map_err(|_| "unreadable_device_directory")?
                .file_name();
            let id = filename
                .to_str()
                .and_then(|s| s.strip_suffix(".json"))
                .ok_or("unexpected_device_record")?;
            let record = self.read(id)?;
            output.push(json!({"id":id,"name":record["name"],"createdAt":record["createdAt"],"current":false, "ownerAccess":record["scope"]=="owner-v1"}));
        }
        output.sort_by_key(|v| v["createdAt"].as_u64());
        Ok(output)
    }
    pub(crate) fn handle(&self, method: &str, params: &Value) -> Result<Value> {
        match method {
            "mobile/devices/list" => Ok(json!({"devices":self.list()?})),
            "mobile/devices/create"
                if params["confirmed"] == true && params["ownerAccess"] == true =>
            {
                let label = name(params)?;
                if self.list()?.len() >= MAX_DEVICES {
                    return Err("device_limit_reached");
                }
                let mut buffer = [0u8; 32];
                getrandom::fill(&mut buffer).map_err(|_| "device_rng_failed")?;
                let token: String = buffer.iter().map(|b| format!("{b:02x}")).collect();
                let hash = digest(&token);
                let id = &hash[..24];
                let created = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map_err(|_| "clock_error")?
                    .as_secs();
                let data =
                    json!({"id":id,"name":label,"createdAt":created,"hash":hash,"scope":"owner-v1"}).to_string();
                let path = self.dir.join(format!("{id}.json"));
                let mut file = OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .mode(0o600)
                    .open(&path)
                    .map_err(|_| "cannot_create_device")?;
                if file
                    .write_all(data.as_bytes())
                    .and_then(|_| file.sync_all())
                    .is_err()
                {
                    let _ = fs::remove_file(&path);
                    return Err("cannot_save_device");
                }
                Ok(json!({"id":id,"token":token}))
            }
            "mobile/devices/revoke" if params["confirmed"] == true => {
                let id = params["id"].as_str().ok_or("invalid_device")?;
                self.read(id)?;
                fs::remove_file(self.dir.join(format!("{id}.json")))
                    .map_err(|_| "cannot_remove_device")?;
                Ok(json!({"revoked":true}))
            }
            _ => Err("unsupported_or_unconfirmed_device_operation"),
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::DirBuilderExt;

    #[test]
    fn issue_authenticate_revoke_without_plaintext_storage() {
        let dir =
            std::env::temp_dir().join(format!("codex-mobile-device-test-{}", std::process::id()));
        std::fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
        let devices = Devices::open(dir.clone()).unwrap();
        let created = devices
            .handle(
                "mobile/devices/create",
                &json!({"name":"iPhone","confirmed":true,"ownerAccess":true}),
            )
            .unwrap();
        let bearer = format!("Bearer {}", created["token"].as_str().unwrap());
        let identity = devices.authenticate(&bearer).unwrap();
        assert_eq!(identity, created["id"].as_str().unwrap());
        let path = dir.join(format!("{identity}.json"));
        assert!(!std::fs::read_to_string(&path)
            .unwrap()
            .contains(created["token"].as_str().unwrap()));
        let result = devices.handle("mobile/devices/list", &json!({})).unwrap();
        assert_eq!(result["devices"][0]["name"], "iPhone");
        assert!(result["devices"][0].get("hash").is_none());
        assert!(devices
            .handle("mobile/devices/revoke", &json!({"id":identity}))
            .is_err());
        assert!(devices
            .handle(
                "mobile/devices/revoke",
                &json!({"id":"../outside","confirmed":true})
            )
            .is_err());
        assert_eq!(
            devices
                .handle(
                    "mobile/devices/revoke",
                    &json!({"id":identity,"confirmed":true})
                )
                .unwrap()["revoked"],
            true
        );
        assert!(devices.authenticate(&bearer).is_none());
        std::fs::remove_dir(dir).unwrap();
    }
}
