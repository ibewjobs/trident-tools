#!/bin/sh
#
# deploy.sh - build the current working copy and install it on your router
#
#   sh scripts/deploy.sh [--core|--all|--telegram|--bands]   (default --all)
#
# For testing changes on your own unit before tagging a release. Needs ssh
# and scp on your computer (Git Bash, WSL, macOS or Linux).
#   ROUTER=root@192.168.100.1   override with ROUTER=... sh scripts/deploy.sh
#
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
ROUTER=${ROUTER:-root@192.168.100.1}
SSH_OPTS="-o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
WHAT=${1:---all}

OUT=$(mktemp -d)
sh "$REPO/scripts/make-release.sh" "$OUT" >/dev/null
echo "copying to $ROUTER ..."
# shellcheck disable=SC2086
scp -O $SSH_OPTS "$OUT/trident-tools.tar.gz" "$ROUTER:/tmp/" 2>/dev/null || \
	scp $SSH_OPTS "$OUT/trident-tools.tar.gz" "$ROUTER:/tmp/"
# shellcheck disable=SC2086
ssh $SSH_OPTS "$ROUTER" "cd /tmp && rm -rf trident-tools && gzip -dc trident-tools.tar.gz | tar -xf - && sh trident-tools/install.sh $WHAT"
rm -rf "$OUT"
