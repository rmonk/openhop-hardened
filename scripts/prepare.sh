#!/usr/bin/env bash
# Fetch upstream openhop_repeater at the pinned tag and set up the hardened build context.
# Result: build/src (Docker context) with build/src/Dockerfile.hardened, and
# build/build-args (KEY=VALUE lines for docker build --build-arg).
#
# Our Dockerfile replaces upstream's, so upstream Dockerfile changes must be reviewed by
# a person: if upstream's `dockerfile` differs from overlay/upstream-dockerfile.reviewed
# the script prints the diff and fails. After porting the change into overlay/Dockerfile,
# copy the new upstream file over overlay/upstream-dockerfile.reviewed.
#
# Usage: scripts/prepare.sh [upstream-ref]   (default: contents of UPSTREAM_VERSION)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
ref="${1:-$(tr -d '[:space:]' < "$root/UPSTREAM_VERSION")}"
src="$root/build/src"
upstream="${UPSTREAM_REPO:-https://github.com/openhop-dev/openhop_repeater.git}"

rm -rf "$src"
mkdir -p "$root/build"
git clone --quiet --depth 1 --branch "$ref" "$upstream" "$src" 2>/dev/null
echo "prepare: upstream $ref @ $(git -C "$src" rev-parse --short HEAD)"

if ! diff -u "$root/overlay/upstream-dockerfile.reviewed" "$src/dockerfile"; then
  echo "prepare: upstream dockerfile changed since it was last reviewed (diff above)." >&2
  echo "prepare: port the change into overlay/Dockerfile, then update overlay/upstream-dockerfile.reviewed." >&2
  exit 1
fi

# yq: newest release that is at least 14 days old (supply-chain cool-off),
# and never older than the version upstream pins.
yq_version="${YQ_VERSION:-}"
if [ -z "$yq_version" ]; then
  cutoff="$(date -u -d '14 days ago' +%Y-%m-%dT%H:%M:%SZ)"
  auth=(); [ -n "${GH_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GH_TOKEN")
  yq_version="$(curl -fsSL "${auth[@]}" 'https://api.github.com/repos/mikefarah/yq/releases?per_page=30' \
    | jq -r --arg c "$cutoff" '[.[] | select(.prerelease|not) | select(.draft|not)
        | select(.published_at <= $c) | .tag_name][0]')"
fi
[ -n "$yq_version" ] && [ "$yq_version" != null ] || { echo "prepare: could not resolve yq version" >&2; exit 1; }
upstream_yq="$(sed -nE 's/^ARG YQ_VERSION=(.+)$/\1/p' "$src/dockerfile")"
if [ "$(printf '%s\n%s\n' "$upstream_yq" "$yq_version" | sort -V | tail -n1)" != "$yq_version" ]; then
  yq_version="$upstream_yq"
fi
echo "prepare: yq $yq_version (upstream pins $upstream_yq)"

cp "$root/overlay/Dockerfile" "$src/Dockerfile.hardened"
mkdir -p "$src/hardening"
cp "$root/overlay/go-bump.sh" "$root/overlay/go-bumps.txt" "$src/hardening/"

# Python dependency caps: upstream only declares lower bounds, so a fresh resolve can
# jump to new major versions upstream never shipped. Read what upstream's published
# image for this version actually contains and cap each package below its next major
# (next minor for 0.x packages).
# Minor/patch updates (where the security fixes land) are still allowed.
docker="${DOCKER:-docker}"
upstream_image="${UPSTREAM_IMAGE:-docker.io/openhop/openhop-repeater}:v${ref#v}"
echo "prepare: reading package versions from $upstream_image"
$docker pull -q "$upstream_image" >/dev/null
$docker run --rm --entrypoint pip "$upstream_image" list --user --format=freeze 2>/dev/null \
  | awk -F'==' 'tolower($1) !~ /^openhop[-_]repeater$/ && $2 ~ /^[0-9]/ {
        split($2, v, ".")
        if (v[1] == 0) printf "%s<0.%d\n", $1, v[2] + 1   # 0.x: a minor bump may break
        else           printf "%s<%d\n",   $1, v[1] + 1 }' \
  > "$src/hardening/constraints.txt"
[ -s "$src/hardening/constraints.txt" ] || { echo "prepare: no constraints extracted" >&2; exit 1; }
echo "prepare: $(wc -l < "$src/hardening/constraints.txt") dependency caps"

cat > "$root/build/build-args" <<EOF
PACKAGE_VERSION=${ref#v}
YQ_VERSION=$yq_version
EOF
echo "prepare: build context ready at $src"
