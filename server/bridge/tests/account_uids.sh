#!/usr/bin/env bash
# Linux integration fixture for the dedicated GitHub-hosted job only.
# The ordinary tests and developer machines must never invoke this script.
set -euo pipefail
umask 077

inside_namespace() {
    # The privileged launcher can run only inside the fresh, short-lived test
    # namespaces. The three service processes always run without privileges.
    [[ $EUID == 0 && $$ == 1 && $1 == isolated-ci ]]
    [[ $(readlink /proc/self/ns/net) != "$2" ]]
    [[ $(readlink /proc/self/ns/mnt) != "$3" ]]
    [[ $(readlink /proc/self/ns/pid) != "$4" ]]
    local binary=$5 python=$6 client_uid=$7 client_gid=$8 fixture=$9
    [[ $client_uid -gt 0 && $client_gid -gt 0 ]]
    [[ $(ip -o link show | wc -l) -eq 1 ]]
    ip link set lo up
    # No external routes or persistent test homes. Nothing in the host's /tmp
    # is touched. All children die with this PID namespace on success or timeout.
    mount -t tmpfs -o size=64m,mode=1777,nosuid,nodev tmpfs /tmp
    local base=/tmp/cm-uid-check
    install -d -m 0711 -o root -g root "$base"
    install -m 0755 -o root -g root "$binary" "$base/bridge"
    install -m 0755 -o root -g root "$fixture" "$base/mock-codex"
    cd "$base"

    local broker alice bob
    broker=$(id -u cmcibroker)
    alice=$(id -u cmcialice)
    bob=$(id -u cmcibob)
    [[ $broker != "$alice" && $alice != "$bob" && $broker != "$bob" ]]
    [[ $broker -gt 0 && $alice -gt 0 && $bob -gt 0 ]]
    install -d -m 0700 -o cmcibroker -g cmcibroker "$base/db"
    install -d -m 0700 -o "$client_uid" -g "$client_gid" "$base/client"
    local -a as_broker=(
        setpriv --reuid="$broker" --regid="$(id -g cmcibroker)"
        --groups="$(id -g cmcialice),$(id -g cmcibob)" --no-new-privs --
        /usr/bin/env -i PATH=/usr/bin:/bin HOME="$base/db" "$base/bridge"
    )
    local name role uid runtime home
    for name in alice bob; do
        uid=$(id -u "cmci$name")
        home="$base/$name"
        runtime="$base/$name-run"
        install -d -m 0700 -o "cmci$name" -g "cmci$name" "$home" "$home/project" "$home/codex"
        install -d -m 0710 -o "cmci$name" -g "cmci$name" "$runtime"
        printf '%s\n' "fixture-$name" > "$home/project/note"
        chown "cmci$name:cmci$name" "$home/project/note"
        role=user
        if [[ $name == alice ]]; then role=admin; fi
        # Deliberately synthetic, never a repository or account secret.
        printf 'ci-example-only-%s\n' "$name" | "${as_broker[@]}" --provision \
            "$base/db" "$name" "$uid" "$runtime/worker.sock" "$home/project" "$role"
        setpriv --reuid="$uid" --regid="$(id -g "cmci$name")" --clear-groups --no-new-privs -- \
            /usr/bin/env -i PATH=/usr/bin:/bin HOME="$home" CODEX_HOME="$home/codex" \
            CODEX_MOBILE_WORKSPACE="$home/project" \
            "$base/bridge" --tenant "$runtime/worker.sock" "$broker" "$base/mock-codex" &
    done
    for _ in {1..100}; do
        if [[ -S alice-run/worker.sock && -S bob-run/worker.sock ]]; then break; fi
        sleep 0.05
    done
    [[ -S alice-run/worker.sock && -S bob-run/worker.sock ]]
    "${as_broker[@]}" --accounts "$base/db" 45162 &
    setpriv --reuid="$client_uid" --regid="$client_gid" --clear-groups --no-new-privs -- \
        /usr/bin/env -i PATH=/usr/bin:/bin HOME="$base/client" \
        "$python" -I -B "$base/mock-codex" check "$alice" "$bob"
}

if [[ ${1:-} == isolated-ci ]]; then
    inside_namespace "$@"
    exit 0
fi

[[ $EUID -ne 0 && ${GITHUB_ACTIONS:-} == true && ${CM_RUNNER_ENVIRONMENT:-} == github-hosted ]]
[[ ${GITHUB_JOB:-} == account-isolation && ${RUNNER_OS:-} == Linux ]]
[[ $(. /etc/os-release; printf '%s:%s' "$ID" "$VERSION_ID") == ubuntu:24.04 ]]
[[ $# == 2 && -x $1 && -x $2 ]]
binary=$(realpath "$1")
# Preserve the virtualenv path: resolving its python symlink loses site packages.
python=$2
[[ $python == /* ]]
self=$(realpath "$0")
fixture=$(dirname "$self")/account_uids.py
[[ -f $fixture ]]
created=()
cleanup() {
    local user
    for user in "${created[@]}"; do
        sudo -n userdel "$user"
    done
}
trap cleanup EXIT
for name in cmcibroker cmcialice cmcibob; do
    if getent passwd "$name" >/dev/null || getent group "$name" >/dev/null; then
        echo 'Fixture name already exists; refusing to use a pre-existing identity.' >&2
        exit 1
    fi
    sudo -n useradd --system --user-group --no-create-home --home-dir /nonexistent \
        --shell /usr/sbin/nologin "$name"
    created+=("$name")
done
# No private credentials, proxy settings or runner tokens reach the namespace.
sudo -n timeout --kill-after=5s 75s unshare --net --pid --fork --mount-proc --kill-child \
    /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin /bin/bash --noprofile --norc "$self" \
    isolated-ci "$(readlink /proc/self/ns/net)" "$(readlink /proc/self/ns/mnt)" \
    "$(readlink /proc/self/ns/pid)" "$binary" "$python" "$(id -u)" "$(id -g)" "$fixture"
