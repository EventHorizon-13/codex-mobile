//! Account metadata only. No Codex history, provider secrets or cleartext bearer tokens.
use super::{valid_path, Result};
use argon2::{Algorithm, Argon2, Params, Version};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};
use subtle::ConstantTimeEq;

const AUTH: &str = "unauthorized";
const INVALID: &str = "invalid_request";
const DB: &str = "unavailable";
pub(crate) const LIFETIME: u64 = 30 * 24 * 3600;
pub(super) fn now() -> Result<u64> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .map_err(|_| DB)
}
pub(super) fn digest(s: &str) -> String {
    format!("{:x}", Sha256::digest(s.as_bytes()))
}
fn random<const N: usize>() -> Result<[u8; N]> {
    let mut data = [0u8; N];
    getrandom::fill(&mut data).map_err(|_| DB)?;
    Ok(data)
}
fn hex<const N: usize>() -> Result<String> {
    Ok(random::<N>()?.iter().map(|b| format!("{b:02x}")).collect())
}
fn hash(password: &str, salt: &[u8]) -> Result<[u8; 32]> {
    let params = Params::new(19 * 1024, 2, 1, Some(32)).map_err(|_| DB)?;
    let mut out = [0u8; 32];
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(password.as_bytes(), salt, &mut out)
        .map_err(|_| DB)?;
    Ok(out)
}
fn check(password: &str) -> Result<()> {
    if !(12..=256).contains(&password.len()) || password.trim().is_empty() {
        return Err("password_policy");
    }
    Ok(())
}
fn user(s: &str) -> Result<&str> {
    if s.is_empty()
        || s.len() > 48
        || !s
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_-".contains(&b))
    {
        return Err(INVALID);
    }
    Ok(s)
}
fn required<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key].as_str().ok_or(INVALID)
}
pub(super) struct Session {
    pub username: String,
    pub role: String,
    pub group: String,
    pub account_id: String,
    pub uid: u32,
    pub socket: String,
    pub workspace: String,
    pub device_id: String,
    pub expires: u64,
}
impl Session {
    fn info(&self) -> Value {
        json!({"username":self.username,"accountId":self.account_id,"role":self.role,"group":self.group,"deviceId":self.device_id,"workspace":self.workspace,"expiresAt":self.expires})
    }
}
pub(super) struct Store {
    conn: Connection,
}
impl Store {
    pub fn new(conn: Connection) -> Result<Self> {
        conn.execute_batch("PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON;
            PRAGMA secure_delete=ON; PRAGMA synchronous=FULL; PRAGMA busy_timeout=1500;
            PRAGMA cache_size=-1024;
            CREATE TABLE IF NOT EXISTS accounts(
              id TEXT PRIMARY KEY NOT NULL, username TEXT UNIQUE NOT NULL, uid INTEGER UNIQUE NOT NULL CHECK(uid>0),
              socket TEXT UNIQUE NOT NULL, workspace TEXT UNIQUE NOT NULL,
              role TEXT NOT NULL CHECK(role IN ('admin','user')),
              group_name TEXT NOT NULL CHECK(group_name IN ('viewer','developer','maintainer')),
              enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN(0,1)),
              salt BLOB NOT NULL CHECK(length(salt)=16), argon2id_v1 BLOB NOT NULL CHECK(length(argon2id_v1)=32));
            CREATE TABLE IF NOT EXISTS devices(
              id TEXT PRIMARY KEY NOT NULL, account_id TEXT NOT NULL REFERENCES accounts(id),
              name TEXT NOT NULL, token_hash TEXT UNIQUE NOT NULL, created INTEGER NOT NULL, expires INTEGER NOT NULL);
            CREATE INDEX IF NOT EXISTS by_account ON devices(account_id);
            CREATE INDEX IF NOT EXISTS by_expiry ON devices(expires);").map_err(|_|DB)?;
        Ok(Self { conn })
    }
    pub fn provision(
        &mut self,
        name: &str,
        uid: u32,
        socket: &str,
        workspace: &str,
        role: &str,
        password: &str,
    ) -> Result<()> {
        user(name)?;
        check(password)?;
        if uid == 0
            || !matches!(role, "admin" | "user")
            || !valid_path(socket)
            || !valid_path(workspace)
            || socket.len() > 100
        {
            return Err(INVALID);
        }
        let group = if role == "admin" {
            "maintainer"
        } else {
            "viewer"
        };
        let salt = random::<16>()?;
        let secret = hash(password, &salt)?;
        let tx = self
            .conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(|_| DB)?;
        {
            let mut roots = tx
                .prepare("SELECT workspace FROM accounts")
                .map_err(|_| DB)?;
            let rows = roots
                .query_map([], |row| row.get::<_, String>(0))
                .map_err(|_| DB)?;
            for other in rows {
                let other = other.map_err(|_| DB)?;
                if Path::new(&other).starts_with(workspace)
                    || Path::new(workspace).starts_with(&other)
                {
                    return Err("overlapping_workspace");
                }
            }
        }
        tx.execute("INSERT INTO accounts(id,username,uid,socket,workspace,role,group_name,salt,argon2id_v1) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9)",
            params![hex::<16>()?,name,uid,socket,workspace,role,group,salt.as_slice(),secret.as_slice()]).map_err(|_|"account_or_identity_already_bound")?;
        tx.commit().map_err(|_| DB)
    }
    pub fn authenticate(&self, token_hash: &str) -> Result<Session> {
        self.conn.query_row("SELECT a.username,a.role,a.group_name,a.id,a.uid,a.socket,a.workspace,d.id,d.expires
            FROM accounts a INNER JOIN devices d ON d.account_id=a.id
            WHERE a.enabled=1 AND d.token_hash=?1 AND d.expires>?2",params![token_hash,now()?],|r|Ok(Session{
            username:r.get(0)?,role:r.get(1)?,group:r.get(2)?,account_id:r.get(3)?,uid:r.get(4)?,socket:r.get(5)?,
            workspace:r.get(6)?,device_id:r.get(7)?,expires:r.get(8)?
        })).map_err(|_|AUTH)
    }
    fn password_id(&self, name: &str, password: &str) -> Result<String> {
        if password.len() > 256 {
            return Err(AUTH);
        }
        let row = self
            .conn
            .query_row(
                "SELECT id, salt, argon2id_v1, enabled FROM accounts WHERE username=?1",
                [name],
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, Vec<u8>>(1)?,
                        r.get::<_, Vec<u8>>(2)?,
                        r.get::<_, bool>(3)?,
                    ))
                },
            )
            .optional()
            .map_err(|_| DB)?;
        // Unknown and disabled names incur the same password work as active ones.
        let (id, salt, expected, enabled) =
            row.unwrap_or_else(|| (String::new(), vec![0; 16], vec![0; 32], false));
        let actual = hash(password, &salt)?;
        if !bool::from(actual.as_slice().ct_eq(&expected)) || !enabled {
            return Err(AUTH);
        }
        Ok(id)
    }
    fn login(&mut self, p: &Value) -> Result<Value> {
        let name = user(required(p, "username")?)?;
        let label = required(p, "deviceName")?.trim();
        if label.is_empty() || label.len() > 96 || label.chars().any(char::is_control) {
            return Err(INVALID);
        }
        let id = self.password_id(name, required(p, "password")?)?;
        let now = now()?;
        self.conn
            .execute("DELETE FROM devices WHERE expires<=?1", [now])
            .map_err(|_| DB)?;
        let token = hex::<32>()?;
        let digest = digest(&token);
        let inserted = self
            .conn
            .execute(
                "INSERT INTO devices(id,account_id,name,token_hash,created,expires)
            SELECT ?1,?2,?3,?4,?5,?6 WHERE (SELECT count(*) FROM devices WHERE account_id=?2)<32",
                params![hex::<16>()?, id, label, digest, now, now + LIFETIME],
            )
            .map_err(|_| DB)?;
        if inserted == 0 {
            return Err("device_limit");
        }
        let mut info = self.authenticate(&digest)?.info();
        info["token"] = json!(token);
        Ok(info)
    }
    pub fn call(&mut self, op: &str, token: Option<&str>, p: &Value) -> Result<Value> {
        if op == "login" {
            return self.login(p);
        }
        let session = self.authenticate(token.ok_or(AUTH)?)?;
        let id = &session.account_id;
        match op {
            "me" => return Ok(session.info()),
            "users" | "update" if session.role != "admin" => return Err("forbidden"),
            "users" => {
                let mut stmt=self.conn.prepare("SELECT username,role,group_name,enabled,workspace FROM accounts ORDER BY username").map_err(|_|DB)?;
                let rows=stmt.query_map([],|r|Ok(json!({"username":r.get::<_,String>(0)?,"role":r.get::<_,String>(1)?,
                    "group":r.get::<_,String>(2)?,"enabled":r.get::<_,bool>(3)?,"workspace":r.get::<_,String>(4)?}))).map_err(|_|DB)?;
                return Ok(
                    json!({"users":rows.collect::<rusqlite::Result<Vec<_>>>().map_err(|_|DB)?}),
                );
            }
            "devices" => {
                let mut stmt=self.conn.prepare("SELECT id,name,created,expires FROM devices WHERE account_id=?1 AND expires>?2 ORDER BY created DESC").map_err(|_|DB)?;
                let rows=stmt.query_map(params![id,now()?],|r|{
                    let device:String=r.get(0)?;
                    Ok(json!({"id":device,"name":r.get::<_,String>(1)?,"createdAt":r.get::<_,u64>(2)?,"expiresAt":r.get::<_,u64>(3)?,"current":device==session.device_id}))
                }).map_err(|_|DB)?;
                return Ok(
                    json!({"devices":rows.collect::<rusqlite::Result<Vec<_>>>().map_err(|_|DB)?}),
                );
            }
            _ if p["confirmed"] != true => return Err(INVALID),
            "revoke" => {
                let affected = self
                    .conn
                    .execute(
                        "DELETE FROM devices WHERE id=?1 AND account_id=?2",
                        params![required(p, "id")?, id],
                    )
                    .map_err(|_| DB)?;
                if affected != 1 {
                    return Err("forbidden");
                }
            }
            "password" => {
                self.password_id(&session.username, required(p, "password")?)?;
                let new_password = required(p, "newPassword")?;
                check(new_password)?;
                let salt = random::<16>()?;
                let secret = hash(new_password, &salt)?;
                let tx = self.conn.transaction().map_err(|_| DB)?;
                tx.execute(
                    "UPDATE accounts SET salt=?1,argon2id_v1=?2 WHERE id=?3",
                    params![salt.as_slice(), secret.as_slice(), id],
                )
                .map_err(|_| DB)?;
                tx.execute("DELETE FROM devices WHERE account_id=?1", [id])
                    .map_err(|_| DB)?;
                tx.commit().map_err(|_| DB)?;
            }
            "update" => {
                let target = user(required(p, "username")?)?;
                let group = required(p, "group")?;
                if !matches!(group, "viewer" | "developer" | "maintainer") {
                    return Err(INVALID);
                }
                let enabled = p["enabled"].as_bool().ok_or(INVALID)?;
                let tx = self.conn.transaction().map_err(|_| DB)?;
                let n=tx.execute("UPDATE accounts SET enabled=?1,group_name=?2 WHERE username=?3 AND role='user'",params![enabled,group,target]).map_err(|_|DB)?;
                if n != 1 {
                    return Err("forbidden");
                }
                tx.execute("DELETE FROM devices WHERE account_id IN (SELECT id FROM accounts WHERE username=?1)",[target]).map_err(|_|DB)?;
                tx.commit().map_err(|_| DB)?;
            }
            _ => return Err(INVALID),
        }
        Ok(json!({"ok":true}))
    }
}
