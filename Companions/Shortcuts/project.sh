#!/bin/bash
set -euo pipefail
here=$(dirname "$(realpath "$0")")
cd "$here"
case "$1" in
  dashboard)
    if ! systemctl --user is-active --quiet atlas-dev.service; then
      systemd-run --user --collect --unit=atlas-dev --property=RuntimeMaxSec=8h /usr/bin/python3 "$here/dashboard.py" "$(cat project)"
    fi
    for i in {1..10}; do
      if curl -fsS --max-time 2 http://127.0.0.1:43827/ | grep -q 'Atlas development'; then exit 0; fi
      sleep 1
    done
    exit 1 ;;
  backup)
    project=$(cat project)
    commit=$(git -C "$project" rev-parse --verify 'refs/remotes/origin/main^{commit}')
    [[ $commit =~ ^[0-9a-f]{40}$ ]]
    # Only published source, never the checkout, Git database or local configuration.
    git -C "$project" archive --format=tar.gz "$commit" |
      ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$here/hosts" "$(cat destination)" \
      "set -eu; umask 077; mkdir -p AtlasBackups; cd AtlasBackups; f=atlas-$commit.tar.gz; t=\$(mktemp); trap 'rm -f \"\$t\"' EXIT; cat >\"\$t\"; tar tzf \"\$t\" >/dev/null; mv -n \"\$t\" \"\$f\"; tar tzf \"\$f\" >/dev/null" ;;
  *) exit 2 ;;
esac
