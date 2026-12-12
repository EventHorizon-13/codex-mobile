use sha2::{Digest, Sha256};
use std::{
    fs::OpenOptions,
    io::{self, Read},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::Path,
};
use subtle::ConstantTimeEq;

pub struct Token([u8; 32]);

impl Token {
    pub fn load(path: &Path) -> io::Result<Self> {
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(path)?;
        let metadata = file.metadata()?;
        if metadata.len() > 256
            || metadata.nlink() != 1
            || !metadata.is_file()
            || metadata.mode() & 0o077 != 0
            || metadata.uid() != unsafe { libc::geteuid() }
        {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "token file must belong to service user and be private",
            ));
        }
        let mut input = String::new();
        file.take(256).read_to_string(&mut input)?;
        let raw = input.trim();
        let value = raw.strip_prefix("sha256:").unwrap_or(raw);
        if value.len() != 64 || !value.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "expected 64 hexadecimal characters",
            ));
        }
        if raw.starts_with("sha256:") {
            let mut hash = [0u8; 32];
            for (i, byte) in hash.iter_mut().enumerate() {
                *byte = u8::from_str_radix(&value[i * 2..i * 2 + 2], 16)
                    .map_err(|_| io::Error::other("invalid bearer digest"))?;
            }
            Ok(Self(hash))
        } else {
            Ok(Self(Sha256::digest(value.as_bytes()).into()))
        }
    }

    pub fn accepts(&self, header: Option<&str>) -> bool {
        let Some(value) = header.and_then(|h| h.strip_prefix("Bearer ")) else {
            return false;
        };
        if value.len() != 64 {
            return false;
        }
        let hash: [u8; 32] = Sha256::digest(value.as_bytes()).into();
        bool::from(self.0.ct_eq(&hash))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn exact_bearer_only() {
        let secret = "a".repeat(64);
        let token = Token(Sha256::digest(secret.as_bytes()).into());
        assert!(token.accepts(Some(&format!("Bearer {secret}"))));
        assert!(!token.accepts(Some(&format!("Basic {secret}"))));
        assert!(!token.accepts(Some(&format!("Bearer {}", "b".repeat(64)))));
        assert!(!token.accepts(None));
    }
}
