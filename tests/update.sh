#!/usr/bin/env bash
set -euo pipefail

updater=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../update.sh")
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
mkdir "$root/bin"
real_nix=$(command -v nix)
export real_nix
export PATH="$root/bin:$PATH"
printf 'amd64 installer fixture\n' > "$root/payload-x64"
printf 'arm64 installer fixture\n' > "$root/payload-arm64"
checksum_x=$(sha256sum "$root/payload-x64"); checksum_x=${checksum_x%% *}
checksum_a=$(sha256sum "$root/payload-arm64"); checksum_a=${checksum_a%% *}
hash_x=$("$real_nix" --store dummy:// hash convert --hash-algo sha256 --to sri "$checksum_x")
hash_a=$("$real_nix" --store dummy:// hash convert --hash-algo sha256 --to sri "$checksum_a")
cat > "$root/bin/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${!#}" >> "$CASE/metadata.log"
case "${!#}" in
  'https://fw-update.ubnt.com/api/firmware-latest?filter=eq%7E%7Eproduct%7E%7Eunifi-os-server')
    [[ $SCENARIO != metadata-failure ]] || exit 22
    cat "$CASE/firmware.json" ;;
  *) exit 24 ;;
esac
SH
cat > "$root/bin/nix" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [[ $1 == hash ]]; then exec "$real_nix" --store dummy:// "$@"; fi
[[ "$*" == 'store prefetch-file --json --hash-type sha256 '* ]]
printf '%s\n' "${!#}" >> "$CASE/prefetch.log"
case "${!#}" in
  https://fw-download.ubnt.com/data/unifi-os-server/test-linux-x64-*-installer) payload=payload-x64 ;;
  https://fw-download.ubnt.com/data/unifi-os-server/test-linux-arm64-*-installer)
    [[ $SCENARIO != prefetch-failure ]] || exit 23
    if [[ $SCENARIO == concurrent-edit ]]; then
      printf '\n# concurrent user edit\n' >> image.nix
    fi
    payload=payload-arm64 ;;
  *) exit 24 ;;
esac
args=("$@")
unset 'args[-1]'
exec "$real_nix" --store "local?root=$CASE/store" "${args[@]}" "file://$CASE/$payload"
SH
sed -i "1c#!$(command -v bash)" "$root/bin/curl" "$root/bin/nix"
chmod +x "$root/bin/curl" "$root/bin/nix"

fixture() {
  cat <<EOF
{ stdenv }:
let
  version = "$1";
  nodeVersion = "24.22.1";
  platform = {
      x86_64-linux = {
        installer = "test-linux-x64-$1-installer";
        installerHash = "$2";
        nodeHash = "sha256-bBcqmrZxj3uAH7WnvUhq8u5eMnWAhqBLhPzOKqdwleY=";
      };
      aarch64-linux = {
        installer = "test-linux-arm64-$1-installer";
        installerHash = "$3";
        nodeHash = "sha256-26v3ocv5R+YFn/rSwnuABB25feoeVTtir97n8T/KM24=";
      };
  };
in { inherit version nodeVersion platform; created = "2026-11-30T19:00:00Z"; untouched = "5.9.0"; }
EOF
}
firmware() {
  jq -n --arg x "$checksum_x" --arg a "$checksum_a" --args '
    {_embedded: {firmware: [$ARGS.positional[] as $version | ["x64", "arm64"][] as $arch |
      {channel: "release", product: "unifi-os-server", version: ("v" + $version),
       platform: ("linux-" + $arch), sha256_checksum: (if $arch == "x64" then $x else $a end),
       _links: {data: {href: ("https://fw-download.ubnt.com/data/unifi-os-server/test-linux-"
         + $arch + "-" + $version + "-installer")}}}]}}' -- "$@" > "$CASE/firmware.json"
}
for SCENARIO in paired-update numeric-order duplicate-records uppercase-checksum \
  unrelated-product other-platform prerelease-channel malformed-versions \
  unchanged unchanged-wrong-hash wrong-product wrong-platform prerelease-only nonstable-only \
  missing-arch mismatched-arch conflicting-url conflicting-checksum missing-checksum \
  short-checksum long-checksum nonhex-checksum null-checksum multiple-checksums \
  invalid-host invalid-filename wrong-url-version missing-url empty-feed malformed-metadata metadata-failure \
  download-checksum-mismatch prefetch-failure malformed-source malformed-current-version \
  duplicate-current-version missing-pin source-layout commented-pin downgrade concurrent-edit; do
  export SCENARIO
  CASE="$root/$SCENARIO"
  export CASE
  mkdir "$CASE"
  cp "$root/payload-x64" "$root/payload-arm64" "$CASE/"
  fixture 5.9.0 "$hash_a" "$hash_x" > "$CASE/image.nix"
  chmod 0640 "$CASE/image.nix"
  firmware 5.10.0
  expected_status=1
  expected_downloads=0
  expected_requests=1
  check_original_stat=1
  filter='.'
  case "$SCENARIO" in
    paired-update|numeric-order|duplicate-records|uppercase-checksum|unrelated-product|other-platform|prerelease-channel|malformed-versions)
      expected_status=0; expected_downloads=2
      check_original_stat=0
      fixture 5.10.0 "$hash_x" "$hash_a" > "$CASE/expected.nix"
      case "$SCENARIO" in
        numeric-order) firmware 5.9.0 5.10.0 5.8.99 ;;
        duplicate-records) filter='._embedded.firmware += ._embedded.firmware' ;;
        uppercase-checksum) filter='._embedded.firmware[].sha256_checksum |= ascii_upcase' ;;
        unrelated-product)
          filter='._embedded.firmware += [._embedded.firmware[] |
            .product = "unifi-os-server-other" | .version = "v99.0.0"]' ;;
        other-platform)
          filter='._embedded.firmware += [._embedded.firmware[] |
            .platform = ("windows-x64", "linux-riscv64", "linux-x64-extra") | .version = "v99.0.0"]' ;;
        prerelease-channel)
          filter='._embedded.firmware += [._embedded.firmware[] |
            .channel = ("beta", "release-candidate") | .version = "v99.0.0"]' ;;
        malformed-versions)
          filter='._embedded.firmware += [._embedded.firmware[] |
            .version = ("99.0.0", "v99.0", "v99x0x0", "v99.0.0.1", "v99.0.0-rc.1", "v99.0.0+build", "", null, 99)]' ;;
      esac ;;
    unchanged)
      fixture 5.9.0 "$hash_x" "$hash_a" > "$CASE/image.nix"
      firmware 5.9.0; expected_status=0 ;;
    unchanged-wrong-hash)
      firmware 5.9.0; expected_status=0; expected_downloads=2
      check_original_stat=0
      fixture 5.9.0 "$hash_x" "$hash_a" > "$CASE/expected.nix" ;;
    wrong-product) filter='._embedded.firmware[1].product = "unifi"' ;;
    wrong-platform) filter='._embedded.firmware[1].platform = "windows-arm64"' ;;
    prerelease-only) filter='._embedded.firmware[].channel = "beta"' ;;
    nonstable-only) filter='._embedded.firmware[].version = "v5.10.0-rc.1"' ;;
    missing-arch)
      firmware 5.9.0 5.10.0
      filter='._embedded.firmware |= map(select(.version != "v5.10.0" or .platform == "linux-x64"))' ;;
    mismatched-arch) filter='._embedded.firmware[1].version = "v5.9.0"' ;;
    conflicting-url)
      filter='._embedded.firmware += [(._embedded.firmware[0] | ._links.data.href += "-duplicate")]' ;;
    conflicting-checksum)
      filter='._embedded.firmware += [(._embedded.firmware[1] | .sha256_checksum = ("0" * 64))]' ;;
    missing-checksum) filter='del(._embedded.firmware[1].sha256_checksum)' ;;
    short-checksum) filter='._embedded.firmware[1].sha256_checksum = ("a" * 63)' ;;
    long-checksum) filter='._embedded.firmware[1].sha256_checksum = ("a" * 65)' ;;
    nonhex-checksum) filter='._embedded.firmware[1].sha256_checksum = ("g" * 64)' ;;
    null-checksum) filter='._embedded.firmware[1].sha256_checksum = null' ;;
    multiple-checksums) filter='._embedded.firmware[1].sha256_checksum |= [., .]' ;;
    invalid-host)
      filter='._embedded.firmware[0]._links.data.href = "https://example.invalid/test-linux-x64-5.10.0-installer"' ;;
    invalid-filename)
      filter='._embedded.firmware[0]._links.data.href |= sub("linux-x64"; "linux-arm64")' ;;
    wrong-url-version) filter='._embedded.firmware[0]._links.data.href |= sub("5[.]10[.]0"; "5.9.0")' ;;
    missing-url) filter='del(._embedded.firmware[1]._links.data.href)' ;;
    empty-feed) filter='._embedded.firmware = []' ;;
    malformed-metadata) filter='del(._embedded)' ;;
    metadata-failure) ;;
    prefetch-failure) expected_downloads=2 ;;
    download-checksum-mismatch)
      printf 'corrupted arm64 installer\n' > "$CASE/payload-arm64"
      expected_downloads=2 ;;
    concurrent-edit)
      expected_downloads=2
      check_original_stat=0
      cp "$CASE/image.nix" "$CASE/expected.nix"
      printf '\n# concurrent user edit\n' >> "$CASE/expected.nix" ;;
    malformed-source) printf '\n(\n' >> "$CASE/image.nix"; expected_downloads=2 ;;
    malformed-current-version)
      sed -i 's/^  version = "5.9.0";/  version = "5.9";/' "$CASE/image.nix"
      expected_requests=0 ;;
    duplicate-current-version)
      printf '\n  version = "5.9.0";\n' >> "$CASE/image.nix"; expected_requests=0 ;;
    missing-pin) sed -i '0,/installerHash = /{/installerHash = /d;}' "$CASE/image.nix" ;;
    source-layout) sed -i 's/^      aarch64-linux = {/    aarch64-linux = {/' "$CASE/image.nix" ;;
    commented-pin) sed -i '0,/installerHash = /{/installerHash = /s/;$/; # preserve this comment/;}' "$CASE/image.nix" ;;
    downgrade) fixture 5.11.0 "$hash_a" "$hash_x" > "$CASE/image.nix" ;;
  esac
  jq "$filter" "$CASE/firmware.json" > "$CASE/changed.json"
  mv "$CASE/changed.json" "$CASE/firmware.json"
  if [[ ! -e $CASE/expected.nix ]]; then cp "$CASE/image.nix" "$CASE/expected.nix"; fi
  : > "$CASE/prefetch.log"
  : > "$CASE/metadata.log"
  : > "$CASE/expected-metadata.log"
  if [[ $expected_requests == 1 ]]; then
    printf '%s\n' 'https://fw-update.ubnt.com/api/firmware-latest?filter=eq%7E%7Eproduct%7E%7Eunifi-os-server' > "$CASE/expected-metadata.log"
  fi
  before=$(stat -c '%a:%i:%y:%z' "$CASE/image.nix")
  status=0
  (cd "$CASE" && bash "$updater") > "$CASE/output.log" 2>&1 || status=$?
  if { [[ $expected_status == 0 ]] && [[ $status != 0 ]]; } ||
     { [[ $expected_status != 0 ]] && [[ $status == 0 ]]; }; then
    printf 'FAIL %s: unexpected exit status %s\n' "$SCENARIO" "$status" >&2
    cat "$CASE/output.log" >&2
    exit 1
  fi
  cmp "$CASE/expected.nix" "$CASE/image.nix"
  [[ $(stat -c %a "$CASE/image.nix") == 640 ]]
  [[ $(wc -l < "$CASE/prefetch.log") == "$expected_downloads" ]]
  cmp "$CASE/expected-metadata.log" "$CASE/metadata.log"
  if [[ $SCENARIO == download-checksum-mismatch ]]; then
    grep -qi 'hash mismatch' "$CASE/output.log"
  fi
  if [[ $check_original_stat == 1 ]]; then
    [[ $(stat -c '%a:%i:%y:%z' "$CASE/image.nix") == "$before" ]]
  fi
  printf 'PASS %s\n' "$SCENARIO"
done
