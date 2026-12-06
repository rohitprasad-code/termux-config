#!/usr/bin/env bats
# Tests for lib/common.sh: settings, locks, ports, backups, ssh config rewriting.

load helpers

setup() { isolate; }

# ---------- settings ----------

@test "defaults load when nothing is set" {
    run with_lib 'echo "$SSH_PORT $HTTP_PORT $SSH_KEY_TYPE"'
    [ "$status" -eq 0 ]
    [ "$output" = "8022 8080 ed25519" ]
}

@test "user config overrides defaults" {
    mkdir -p "$(dirname "$TX_USER_CONFIG")"
    echo 'SSH_PORT=9000' > "$TX_USER_CONFIG"
    run with_lib 'echo "$SSH_PORT $HTTP_PORT"'
    [ "$output" = "9000 8080" ]
}

@test "environment variable overrides user config" {
    mkdir -p "$(dirname "$TX_USER_CONFIG")"
    echo 'SSH_PORT=9000' > "$TX_USER_CONFIG"
    SSH_PORT=7777 run with_lib 'echo "$SSH_PORT"'
    [ "$output" = "7777" ]
}

@test "empty environment variable still counts as set" {
    HOST_ALIAS="" run with_lib 'echo "[$HOST_ALIAS]"'
    [ "$output" = "[]" ]
}

# ---------- locks ----------

@test "second run of the same task is refused with the first one's PID" {
    with_lib 'acquire_lock demo; sleep 5' &
    holder=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$STATE_DIR/demo.lock/pid" ] && break; sleep 0.2; done
    run with_lib 'acquire_lock demo; echo got'
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    [ "$status" -ne 0 ]
    [[ "$output" == *"already running"* ]] || false
    [[ "$output" != *"got"* ]] || false
}

@test "different tasks don't block each other" {
    with_lib 'acquire_lock one; sleep 3' &
    holder=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$STATE_DIR/one.lock/pid" ] && break; sleep 0.2; done
    run with_lib 'acquire_lock two; echo got'
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    [ "$status" -eq 0 ]
    [[ "$output" == *"got"* ]] || false
}

@test "stale lock from a dead process is cleared" {
    sleep 0 & dead=$!; wait "$dead"          # a PID that has definitely exited
    mkdir -p "$STATE_DIR/stale.lock"
    echo "$dead" > "$STATE_DIR/stale.lock/pid"
    run with_lib 'acquire_lock stale; echo got'
    [ "$status" -eq 0 ]
    [[ "$output" == *"stale lock"* ]] || false
    [[ "$output" == *"got"* ]] || false
}

@test "lock is released when the script exits" {
    run with_lib 'acquire_lock tidy; true'
    [ "$status" -eq 0 ]
    [ ! -e "$STATE_DIR/tidy.lock" ]
}

# ---------- ports ----------

@test "free_port skips a port that is in use" {
    command -v python3 >/dev/null || skip "python3 not available"
    base=$(( 20000 + RANDOM % 20000 ))
    python3 -m http.server "$base" --bind 127.0.0.1 >/dev/null 2>&1 &
    srv=$!
    for _ in $(seq 1 25); do with_lib "port_in_use $base" && break; sleep 0.2; done
    run with_lib "free_port $base"
    kill "$srv"; wait "$srv" 2>/dev/null || true
    [ "$status" -eq 0 ]
    [ "$output" -gt "$base" ]
}

@test "free_port returns the start port when it is free" {
    base=$(( 40000 + RANDOM % 10000 ))
    run with_lib "free_port $base"
    [ "$output" = "$base" ]
}

@test "free_port fails clearly when the whole range is busy" {
    run with_lib 'port_in_use() { return 0; }; PORT_SEARCH_RANGE=3; free_port 5000'
    [ "$status" -ne 0 ]
    [[ "$output" == *"No free port between 5000 and 5002"* ]] || false
}

# ---------- files ----------

@test "backup_file moves a file aside with a timestamp" {
    echo hello > "$HOME/f"
    run with_lib "backup_file '$HOME/f'"
    [ "$status" -eq 0 ]
    [ ! -e "$HOME/f" ]
    ls "$HOME"/f.bak-* >/dev/null
}

@test "backup_file does nothing when the file is missing" {
    run with_lib "backup_file '$HOME/missing'"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "default_host_alias uses HOST_ALIAS when set" {
    HOST_ALIAS=myphone run with_lib 'default_host_alias'
    [ "$output" = "myphone" ]
}

# ---------- ssh config rewriting (tx connect) ----------

sample_config() {
    cat > "$1" <<'EOF'
Include config.d/*.conf

Host mac work
    HostName 10.0.0.5

Host phone
    HostName 192.168.1.11
    Port 8022
    User u0_a324

Host nohost
    Port 22

Host phone-ts
    HostName 100.1.2.3
EOF
}

@test "ssh_config_set_hostname changes only the named host" {
    sample_config "$HOME/cfg"
    run with_lib "ssh_config_set_hostname '$HOME/cfg' phone 192.168.1.42"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Host phone"$'\n'"    HostName 192.168.1.42"* ]] || false
    [[ "$output" == *"HostName 10.0.0.5"* ]] || false
    [[ "$output" == *"HostName 100.1.2.3"* ]] || false
    [[ "$output" != *"192.168.1.11"* ]] || false
    [ "$(echo "$output" | grep -c HostName)" -eq 3 ]
}

@test "ssh_config_set_hostname adds HostName when the block has none" {
    sample_config "$HOME/cfg"
    run with_lib "ssh_config_set_hostname '$HOME/cfg' nohost 192.168.1.7"
    [[ "$output" == *"Host nohost"$'\n'"    HostName 192.168.1.7"$'\n'"    Port 22"* ]] || false
}

@test "ssh_config_set_hostname matches one name in a multi-name Host line" {
    sample_config "$HOME/cfg"
    run with_lib "ssh_config_set_hostname '$HOME/cfg' work 10.9.9.9"
    [[ "$output" == *"Host mac work"$'\n'"    HostName 10.9.9.9"* ]] || false
    [[ "$output" != *"10.0.0.5"* ]] || false
}

@test "ssh_config_set_hostname doesn't match a prefix (phone vs phone-ts)" {
    sample_config "$HOME/cfg"
    run with_lib "ssh_config_set_hostname '$HOME/cfg' phone 1.2.3.4"
    [[ "$output" == *"Host phone-ts"$'\n'"    HostName 100.1.2.3"* ]] || false
}
