#!/bin/sh
# Point an end-of-life OpenWrt rootfs image at archive.openwrt.org.
#
# Usage: tools/ci/eol-feeds.sh <image>   (run on the CI host after docker pull)
#
# OpenWrt moves releases that are out of support to archive.openwrt.org, and
# downloads.openwrt.org stops serving their package lists reliably: on
# 2026-11-30 every Packages.gz of 21.02, 22.03 and 23.05 there answered
# "503 Backend unavailable", while the archive served the same files. The
# images still name downloads.openwrt.org in /etc/opkg/distfeeds.conf, so
# their `opkg update` fails and every job that installs a dependency goes red.
#
# For 22.03 and 23.05 this rewrites the feed URLs to the archive and commits
# the result under the same tag, so the job's later `docker run "$IMAGE"`
# uses the fixed image. Any other release is left untouched.
set -eu
IMAGE=$1
case "$IMAGE" in
    *-v22.03.*|*-v23.05.*) ;;
    *) exit 0 ;;
esac
# The file is edited from the host (docker cp), so the committed image keeps
# its own entrypoint and command.
f=$(mktemp)
c=$(docker create "$IMAGE")
docker cp "$c:/etc/opkg/distfeeds.conf" "$f"
sed -i.orig 's#https\{0,1\}://downloads\.openwrt\.org/releases/#https://archive.openwrt.org/releases/#' "$f"
grep -q 'archive\.openwrt\.org/releases/' "$f" ||
    { echo "::error::eol-feeds: no release feed in $IMAGE distfeeds.conf"; exit 1; }
docker cp "$f" "$c:/etc/opkg/distfeeds.conf"
docker commit "$c" "$IMAGE" >/dev/null
docker rm "$c" >/dev/null
rm -f "$f" "$f.orig"
echo "eol-feeds: $IMAGE now reads its feeds from archive.openwrt.org"
