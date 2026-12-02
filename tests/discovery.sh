#!/usr/bin/env bash
set -euo pipefail

image=${1:?Usage: bash tests/discovery.sh IMAGE}
root=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
IFS= read -r run_id < /proc/sys/kernel/random/uuid
name="unify-discovery-$run_id"
log_dir=${DISCOVERY_LOG_DIR:-"$root/.build/$name"}
mkdir -p "$log_dir"
log_dir=$(realpath "$log_dir")
scan_pid=

cleanup() {
    local status=$? cleanup_status=0
    trap - EXIT
    set +e
    if [[ -n $scan_pid ]]; then
        wait "$scan_pid" 2> /dev/null
    fi
    docker logs "$name" > "$log_dir/docker.log" 2>&1
    docker inspect "$name" > "$log_dir/inspect.json" 2>&1
    docker cp "$name:/tmp/uos-discovery-client.log" "$log_dir/helper.log" 2> "$log_dir/log-copy.err"
    docker rm --force "$name" > "$log_dir/cleanup.log" 2>&1 || cleanup_status=$?
    docker network rm "$name" >> "$log_dir/cleanup.log" 2>&1 || cleanup_status=$?
    if (( status == 0 )); then status=$cleanup_status; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf 'Discovery diagnostics: %s\n' "$log_dir"
docker network create --internal "$name" > /dev/null
docker run --detach --pull never --name "$name" --network "$name" \
    --env DISCOVERY_CLIENT_SERVER_HOST=127.0.0.1 "$image" > /dev/null
pid=$(docker inspect --format '{{.State.Pid}}' "$name")

# Verify that Docker's PID and network namespace belong to this host before entering them.
namespace_path=$(docker inspect --format '{{.NetworkSettings.SandboxKey}}' "$name")
sudo -n test "/proc/$pid/ns/net" -ef "$namespace_path"

# Resolve the host's Nix tools before sudo replaces PATH with its system-only secure_path.
# The minimal image has no curl or ss; only the network namespace changes below.
nsenter_bin=$(command -v nsenter)
curl_bin=$(command -v curl)
ss_bin=$(command -v ss)
in_container_network() {
    sudo -n "$nsenter_bin" --target "$pid" --net -- "$@"
}

# Wait for the helper's localhost API to answer, retrying during startup.
in_container_network "$curl_bin" --noproxy '*' --fail --silent --show-error \
    --connect-timeout 2 --max-time 5 \
    --retry 60 --retry-all-errors --retry-delay 1 --retry-max-time 60 \
    http://127.0.0.1:11002/interfaces > "$log_dir/interfaces.json"

# Scan the single isolated test interface for two seconds (duration is milliseconds).
# Keep the request in the background so we can observe its short-lived UDP sockets.
scan_address=$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$name")
scan_request=$(jq -nc --arg address "$scan_address" '{address: $address, duration: 2000}')
in_container_network "$curl_bin" --noproxy '*' --fail --silent --show-error --max-time 10 \
    --header 'Content-Type: application/json' --data "$scan_request" \
    http://127.0.0.1:11002/scan > "$log_dir/scan.json" 2> "$log_dir/scan.err" &
scan_pid=$!

# Record fixed TCP/UDP listeners; "not autobound" excludes kernel-assigned ports.
# The scan is our only background job, so jobs -pr tells us when sampling is done.
: > "$log_dir/sockets.log"
while :; do
    in_container_network "$ss_bin" --no-header --listening --numeric --tcp --udp \
        'not autobound' >> "$log_dir/sockets.log"
    if [[ -z $(jobs -pr) ]]; then break; fi
done

# Propagate HTTP failures and require the device-array response expected by Core.
wait "$scan_pid"
scan_pid=
jq -e 'type == "array"' "$log_dir/scan.json" > /dev/null

# Compare protocol/port pairs with the documented list, independent of order or duplicates.
jq -r '.[] | "\(.protocol) \(.port)"' "$root/image/discovery/ports.json" \
    | sort -u > "$log_dir/expected-ports"

# ss columns: protocol=$1, local address:port=$5. Exclude Docker's own DNS socket,
# then remove the address through its last colon (also handles IPv6 addresses).
awk '
    $5 !~ /^127[.]0[.]0[.]11:/ {
        sub(/^.*:/, "", $5)
        print $1, $5
    }
' "$log_dir/sockets.log" \
    | sort -u > "$log_dir/actual-ports"
diff -u "$log_dir/expected-ports" "$log_dir/actual-ports"

# The helper must still be running and must not have restarted during the check.
state=$(docker inspect --format '{{.State.Running}} {{.RestartCount}}' "$name")
[[ $state == 'true 0' ]]
cat "$log_dir/actual-ports"
printf 'PASS: discovery API, scan, and documented listeners\n'
