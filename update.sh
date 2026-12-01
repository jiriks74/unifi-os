#!/usr/bin/env bash
set -euo pipefail

file=image.nix
original=$(sha256sum "$file")
current=$(sed -nE 's/^  version = "([0-9]+\.[0-9]+\.[0-9]+)";$/\1/p' "$file")
[[ "$current" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    printf 'Cannot find one OS Server version in %s\n' "$file" >&2
    exit 1
}

releases=$(curl --fail --silent --show-error --location \
    --connect-timeout 15 --max-time 60 \
    'https://fw-update.ubnt.com/api/firmware-latest?filter=eq%7E%7Eproduct%7E%7Eunifi-os-server' |
    jq -ce '
      [._embedded.firmware[]
        | select(.product == "unifi-os-server" and .channel == "release")
        | select(.platform == "linux-x64" or .platform == "linux-arm64")
        | select(.version | strings | test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))
        | {version: (.version | ltrimstr("v")), platform,
           url: ._links.data.href, checksum: .sha256_checksum}]
      | (max_by(.version | split(".") | map(tonumber)).version) as $version
      | . as $all
      | ["linux-x64", "linux-arm64"] | map(. as $platform
          | [$all[] | select(.version == $version)
            | select(.platform == $platform)]
          | unique_by(.url, .checksum)
          | if length != 1 then error("Latest release must have one installer for each Linux architecture")
            else .[0] end)
    ')
version=$(jq -r '.[0].version' <<< "$releases")
if [[ "$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -n 1)" != "$version" ]]; then
    printf 'Refusing to downgrade %s to %s\n' "$current" "$version" >&2
    exit 1
fi

systems=(x86_64-linux aarch64-linux)
arches=(x64 arm64)
declare -a urls filenames hashes old_filenames old_hashes
for i in 0 1; do
    urls[i]=$(jq -er ".[$i].url" <<< "$releases")
    filenames[i]=${urls[i]##*/}
    [[ "${urls[i]}" == "https://fw-download.ubnt.com/data/unifi-os-server/${filenames[i]}" &&
       "${filenames[i]}" =~ ^[a-zA-Z0-9._-]+$ &&
       "${filenames[i]}" == *"-linux-${arches[i]}-${version}-"* ]] || {
        printf 'Unexpected installer URL: %s\n' "${urls[i]}" >&2
        exit 1
    }
    block=$(sed -n "/^      ${systems[i]} = {$/,/^      };/p" "$file")
    old_filenames[i]=$(sed -nE 's/^[[:space:]]*installer = "([^"]+)";$/\1/p' <<< "$block")
    old_hashes[i]=$(sed -nE 's/^[[:space:]]*installerHash = "([^"]+)";$/\1/p' <<< "$block")
    [[ $(grep -Ec '^[[:space:]]*installer = "[a-zA-Z0-9._-]+";$' <<< "$block") == 1 &&
       $(grep -Ec '^[[:space:]]*installerHash = "sha256-[A-Za-z0-9+/]{43}=";$' <<< "$block") == 1 ]] || {
        printf 'Cannot find unique installer pins for %s\n' "${systems[i]}" >&2
        exit 1
    }
    checksum=$(jq -er --argjson i "$i" '
      .[$i].checksum
      | if type == "string" and test("^[A-Fa-f0-9]{64}$") then ascii_downcase
        else error("Invalid Ubiquiti SHA-256 checksum") end
    ' <<< "$releases")
    hashes[i]=$(nix hash convert --hash-algo sha256 --to sri "$checksum")
done

if [[ "$current" == "$version" && "${old_filenames[*]}" == "${filenames[*]}" &&
      "${old_hashes[*]}" == "${hashes[*]}" ]]; then
    printf 'UniFi OS Server %s installer pins match Ubiquiti checksums.\n' "$version"
    exit 0
fi

# Nix rejects downloaded bytes that do not match the published expected hashes.
for i in 0 1; do
    printf 'Verifying %s installer for %s...\n' "$version" "${systems[i]}"
    nix store prefetch-file --json --hash-type sha256 \
        --expected-hash "${hashes[i]}" "${urls[i]}" > /dev/null
done

# A sibling temporary file allows one atomic rename on the same filesystem.
temporary=$(mktemp "${file}.XXXXXX")
trap 'rm -f -- "$temporary"' EXIT
cp --preserve=mode -- "$file" "$temporary"
sed -i -E "s/^(  version = \")[^\"]+(\";)$/\1${version}\2/" "$temporary"
for i in 0 1; do
    sed -i -E "/^      ${systems[i]} = \{$/,/^      \};/ {
      s|^([[:space:]]*installer = \")[^\"]+(\";)$|\1${filenames[i]}\2|
      s|^([[:space:]]*installerHash = \")[^\"]+(\";)$|\1${hashes[i]}\2|
    }" "$temporary"
done
nix-instantiate --store dummy:// --parse "$temporary" > /dev/null
[[ "$(sha256sum "$file")" == "$original" ]] || {
    printf '%s changed during the update; refusing to overwrite it.\n' "$file" >&2
    exit 1
}
mv -- "$temporary" "$file"
printf 'Updated UniFi OS Server %s -> %s for both Linux architectures.\n' "$current" "$version"
