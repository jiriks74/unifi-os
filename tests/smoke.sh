#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || -z $1 ]]; then
    printf 'Usage: bash tests/smoke.sh IMAGE\n' >&2
    exit 2
fi
root=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
IFS= read -r run_id < /proc/sys/kernel/random/uuid
project="unifi-smoke-$run_id"
export UNIFI_IMAGE="$1" UOS_SYSTEM_IP=127.0.0.1
log_dir=${SMOKE_LOG_DIR:-"$root/.build/$project"}
mkdir -p -- "$log_dir"
log_dir=$(realpath "$log_dir")
printf 'Smoke diagnostics: %s\n' "$log_dir"
for tool in docker docker-compose curl timeout; do
    if ! command -v "$tool" > /dev/null; then
        printf 'Required command missing: %s\n' "$tool" >&2
        exit 1
    fi
done

compose() {
    timeout 90 docker-compose --project-directory "$root" --project-name "$project" \
        --file "$root/docker-compose.yaml" --file "$root/tests/compose.yaml" "$@"
}
diagnostic() {
    local file=$1 status
    shift
    if "$@" > "$log_dir/$file" 2>&1; then
        return 0
    else
        status=$?
        printf 'Diagnostic %s failed (exit %s)\n' "$file" "$status" | tee -a "$log_dir/$file" >&2
    fi
}
services=(unifi-core unifi nginx postgresql rabbitmq-server)
container=
cleanup() {
    local status=$? cleanup_status
    trap - EXIT INT TERM
    # Diagnostics must not replace the original test failure or prevent teardown.
    set +e
    diagnostic compose.log compose logs --no-color --timestamps
    if [[ -z $container ]]; then
        if container=$(compose ps --all --quiet unifi-os-server 2> "$log_dir/container-id.log"); then
            :
        else
            printf 'Diagnostic container lookup failed\n' >&2
        fi
    fi
    if [[ -n $container ]]; then
        diagnostic inspect.json timeout 30 docker inspect "$container"
        diagnostic services.log timeout 30 docker exec "$container" \
            systemctl --no-pager --full status "${services[@]}"
        diagnostic journal.log timeout 30 docker exec "$container" \
            journalctl --no-pager --boot --lines=500
    fi
    if compose down --volumes --timeout 20 > "$log_dir/cleanup.log" 2>&1; then
        :
    else
        cleanup_status=$?
        printf 'Smoke cleanup failed (exit %s); see %s/cleanup.log\n' "$cleanup_status" "$log_dir" >&2
        if [[ $status == 0 ]]; then status=$cleanup_status; fi
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Parse the override before starting anything; older Compose rejects !override.
compose config > "$log_dir/compose.yaml"
compose up --detach --pull never unifi-os-server > "$log_dir/startup.log" 2>&1
container=$(compose ps --all --quiet unifi-os-server)
if [[ -z $container ]]; then
    printf 'Compose did not create the smoke container\n' >&2
    exit 1
fi

# Both roots share one ten-minute readiness budget, including refused connections
# and HTTP startup errors. Follow application redirects and accept local TLS certs.
deadline=$((SECONDS + 600))
for port in 443 8443; do
    address=$(compose port unifi-os-server "$port")
    remaining=$((deadline - SECONDS))
    if (( remaining <= 0 )); then
        printf 'HTTPS readiness deadline exceeded before port %s\n' "$port" >&2
        exit 1
    fi
    printf 'Waiting for HTTPS root on %s\n' "$address"
    timeout "$remaining" curl --noproxy '*' --insecure --fail --location --max-redirs 10 \
        --silent --show-error --connect-timeout 5 --max-time 15 \
        --retry 300 --retry-all-errors --retry-connrefused --retry-delay 2 \
        --retry-max-time "$remaining" --output /dev/null "https://$address/" \
        > "$log_dir/https-$port.log" 2>&1
done
for service in "${services[@]}"; do
    printf '%s: ' "$service"
    while (( SECONDS < deadline )); do
        if timeout 10 docker exec "$container" systemctl is-active "$service"; then
            break
        fi
        sleep 2
    done
    if (( SECONDS >= deadline )); then
        printf 'Service readiness deadline exceeded for %s\n' "$service" >&2
        exit 1
    fi
done > "$log_dir/service-check.log" 2>&1
state=$(timeout 30 docker inspect --format '{{.State.Running}} {{.RestartCount}}' "$container")
if [[ $state != 'true 0' ]]; then
    printf 'Expected running container without restarts; got %s\n' "$state" >&2
    exit 1
fi
printf 'PASS: Core and Network HTTPS roots respond; required services are active; no restarts\n'
