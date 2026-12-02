#!/usr/bin/env bash
set -euo pipefail

image=${1:?Usage: bash tests/smoke.sh IMAGE}
root=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
IFS= read -r run_id < /proc/sys/kernel/random/uuid
project="unify-smoke-$run_id"
export UNIFI_IMAGE="$image" UOS_SYSTEM_IP=127.0.0.1
log_dir=${SMOKE_LOG_DIR:-"$root/.build/$project"}
mkdir -p "$log_dir"
log_dir=$(realpath "$log_dir")

compose() {
    docker-compose --project-directory "$root" --project-name "$project" \
        --file "$root/docker-compose.yaml" --file "$root/tests/compose.yaml" "$@"
}
cleanup() {
    local status=$? container
    trap - EXIT
    set +e
    compose logs --no-color --timestamps > "$log_dir/compose.log" 2>&1
    container=$(compose ps --all --quiet unify-os)
    if [[ -n $container ]]; then
        docker inspect "$container" > "$log_dir/inspect.json" 2>&1
        docker exec "$container" journalctl --no-pager --boot --lines=200 > "$log_dir/journal.log" 2>&1
        docker exec "$container" ss -lntp > "$log_dir/tcp-listeners.log" 2>&1
        docker exec "$container" ss -anup > "$log_dir/udp-sockets.log" 2>&1
        if (( status != 0 )); then
            jq -r '.[0].State.Health.Log[-1]? | select(.) | "Last healthcheck exit \(.ExitCode): \(.Output)"' "$log_dir/inspect.json"
        fi
    fi
    if ! compose down --volumes --timeout 20 > "$log_dir/cleanup.log" 2>&1; then
        if (( status == 0 )); then status=1; fi
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf 'Smoke diagnostics: %s\n' "$log_dir"
compose up --wait --wait-timeout 600 --pull never unify-os 2>&1 | tee "$log_dir/startup.log"
address=$(compose port unify-os 443)
printf 'Checking published HTTPS endpoint: https://%s/ (container port 443)\n' "$address"
curl --noproxy '*' -kfsSL --max-redirs 10 --connect-timeout 5 --max-time 15 \
    --output /dev/null "https://$address/" 2>&1 | tee "$log_dir/https-443.log"
container=$(compose ps --quiet unify-os)
# Network restricts its HTTPS routes; its startup status endpoint accepts loopback HTTP.
printf 'Checking Network status: http://127.0.0.1:8080/status inside the container\n'
docker exec "$container" curl --noproxy '*' -fsS --connect-timeout 5 --max-time 15 \
    http://127.0.0.1:8080/status | tee "$log_dir/network-status.json"
jq -e '.meta.server_running == true' "$log_dir/network-status.json"
[[ $(docker inspect --format '{{.State.Running}} {{.RestartCount}}' "$container") == 'true 0' ]]
printf 'PASS: healthy services, published HTTPS, Network status, and no restarts\n'
