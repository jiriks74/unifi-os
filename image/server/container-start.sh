#!/bin/bash
set -euo pipefail
log_since="@$(date +%s)"

: "${UOS_SYSTEM_IP:?UOS_SYSTEM_IP is required}"
case "$UOS_SYSTEM_IP" in
    *$'\n'*|*$'\r'*)
        printf 'UOS_SYSTEM_IP must be a single line\n' >&2
        exit 1
        ;;
esac

# The vendor persists the first identity; named volumes retain it thereafter.
if [[ ! -f /data/uos_uuid && -z ${UOS_UUID:-} ]]; then
    IFS= read -r UOS_UUID < /proc/sys/kernel/random/uuid
    # UniFi Network requires a version-5 marker in its randomly assigned identity.
    UOS_UUID="${UOS_UUID:0:14}5${UOS_UUID:15}"
    export UOS_UUID
fi

# Network's vendor helper owns directory initialization and permissions.
properties=/var/lib/unifi/system.properties
mkdir -p /var/lib/unifi
touch "$properties"
# An existing file may lack its final newline, which would merge the new key.
sed -i -E -e '/^[[:space:]]*system_ip([[:space:]:=]|$)/d' -e $'$a\\' "$properties"
printf 'system_ip=%s\n' "$UOS_SYSTEM_IP" >> "$properties"

# Keep the engine's stdout open when PID 1 becomes systemd.
exec 3>&1
(
    # systemd 247 can follow an empty journal forever without discovering it.
    # This follower lives with the container, so wait for the journal to exist.
    shopt -s nullglob
    while :; do
        for journal in /var/log/journal/*/*.journal /run/log/journal/*/*.journal; do
            if [[ -f "$journal" ]]; then
                exec journalctl --since="$log_since" --follow --no-tail \
                    --no-pager --output=short-iso
            fi
        done
        sleep 1
    done
) >&3 2>&3 &

# Native headers identify each file; retry creation and follow rotation by name.
# Starting at line 1 includes startup errors before a reader first opens a file.
tail --lines=+1 --follow=name --retry --verbose \
    /data/unifi-core/logs/uos.log \
    /data/unifi/logs/server.log \
    /var/log/postgresql/postgresql-14-main.log >&3 2>&3 &

printf 'Starting vendor UniFi OS entrypoint\n'
# The vendor execs /sbin/init; the image supplies StopSignal=SIGRTMIN+3.
exec /root/uos-entrypoint.sh "$@"
