use super::*;
use serde_json::json;

fn setup() -> store::Store {
    let mut db = store::Store::new(rusqlite::Connection::open_in_memory().unwrap()).unwrap();
    for (name, uid, role) in [("admin", 30001, "admin"), ("other", 30002, "user")] {
        db.provision(
            name,
            uid,
            &format!("/run/{name}.sock"),
            &format!("/srv/{name}"),
            role,
            "long-example-pass",
        )
        .unwrap();
    }
    db
}
fn login(db: &mut store::Store, name: &str) -> Value {
    db.call(
        "login",
        None,
        &json!({"username":name,"password":"long-example-pass","deviceName":"Test device"}),
    )
    .unwrap()
}
#[test]
fn accounts_are_disjoint_and_role_updates_revoke_all_sessions() {
    let mut db = setup();
    assert!(db
        .provision(
            "more",
            30002,
            "/run/more.sock",
            "/srv/more",
            "user",
            "long-example-pass"
        )
        .is_err());
    let a = login(&mut db, "admin");
    let b = login(&mut db, "other");
    let c = login(&mut db, "other");
    assert_ne!(a["accountId"], b["accountId"]);
    assert_eq!(b["accountId"], c["accountId"]);
    let ah = store::digest(a["token"].as_str().unwrap());
    let bh = store::digest(b["token"].as_str().unwrap());
    let ch = store::digest(c["token"].as_str().unwrap());
    assert!(db.call("users", Some(&bh), &json!({})).is_err());
    assert!(db
        .call(
            "revoke",
            Some(&bh),
            &json!({"id":a["deviceId"],"confirmed":true})
        )
        .is_err());
    assert_eq!(
        db.call("devices", Some(&bh), &json!({})).unwrap()["devices"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    assert!(db
        .call("me", Some(&ah), &json!({}))
        .unwrap()
        .get("token")
        .is_none());
    db.call(
        "update",
        Some(&ah),
        &json!({"username":"other","group":"developer","enabled":true,"confirmed":true}),
    )
    .unwrap();
    assert!(db.authenticate(&bh).is_err() && db.authenticate(&ch).is_err());
    assert_eq!(login(&mut db, "other")["group"], "developer");
    db.call(
        "update",
        Some(&ah),
        &json!({"username":"other","group":"viewer","enabled":false,"confirmed":true}),
    )
    .unwrap();
    assert!(db
        .call(
            "login",
            None,
            &json!({"username":"other","password":"long-example-pass","deviceName":"Phone"})
        )
        .is_err());
    assert!(db
        .call(
            "update",
            Some(&ah),
            &json!({"username":"admin","enabled":false,"group":"viewer","confirmed":true})
        )
        .is_err());
}

#[test]
fn credential_rotation_invalidates_devices_and_never_returns_the_hash() {
    let mut db = setup();
    let a = login(&mut db, "admin");
    let ah = store::digest(a["token"].as_str().unwrap());
    let users = db.call("users", Some(&ah), &json!({})).unwrap().to_string();
    assert!(!users.contains("password") && !users.contains("argon2") && !users.contains(&ah));
    assert!(db
        .call(
            "password",
            Some(&ah),
            &json!({"password":"wrong","newPassword":"new-example-pass","confirmed":true})
        )
        .is_err());
    db.call(
        "password",
        Some(&ah),
        &json!({"password":"long-example-pass","newPassword":"new-example-pass","confirmed":true}),
    )
    .unwrap();
    assert!(db.authenticate(&ah).is_err());
    let b = db
        .call(
            "login",
            None,
            &json!({"username":"admin","password":"new-example-pass","deviceName":"Phone"}),
        )
        .unwrap();
    let bh = store::digest(b["token"].as_str().unwrap());
    db.call(
        "revoke",
        Some(&bh),
        &json!({"id":b["deviceId"],"confirmed":true}),
    )
    .unwrap();
    assert!(db.authenticate(&bh).is_err());
}
#[test]
fn deny_unknown_mutation_and_cross_workspace_access() {
    let op = |group, method: &str, params: Value| {
        let mut request = json!({"id":1,"method":method,"params":params});
        policy::authorize(group, "/srv/a", &mut request).map(|_| request)
    };
    assert!(op("viewer", "thread/list", json!({})).is_ok());
    assert!(op("viewer", "turn/start", json!({})).is_err());
    assert!(op(
        "viewer",
        "mobile/files/read",
        json!({"cwd":"/srv/b","path":"a"})
    )
    .is_err());
    assert!(op("maintainer", "command/exec", json!({})).is_err());
    assert!(op(
        "maintainer",
        "thread/resume",
        json!({"path":"/srv/b/history"})
    )
    .is_err());
    assert!(op(
        "developer",
        "turn/start",
        json!({"sandboxPolicy":{"type":"dangerFullAccess"}})
    )
    .is_err());
    assert!(op(
        "developer",
        "thread/start",
        json!({"config":{"shell":"foo"}})
    )
    .is_err());
    let start = op("developer", "thread/start", json!({})).unwrap();
    assert_eq!(start["params"]["cwd"], "/srv/a");
    assert_eq!(start["params"]["sandbox"], "workspace-write");
    assert_eq!(start["params"]["approvalPolicy"], "untrusted");
}

#[tokio::test]
async fn never_accept_same_uid_or_wrong_uid_as_peer() {
    let (a, _) = tokio::net::UnixStream::pair().unwrap();
    let own = unsafe { libc::geteuid() };
    assert!(isolation::verify_peer(&a, own).is_err());
    assert!(isolation::verify_peer(&a, own + 1).is_err());
    assert!(isolation::verify_peer(&a, 0).is_err());
}
