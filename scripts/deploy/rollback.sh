#!/usr/bin/env bash
# Restore only the components modified by the failed transaction.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
backup=$1
backend_safe=$2
shift 2
root=/var/www/cloudlane
jar=/opt/cloudlane/backend/cloud-api/target/cloud-api-0.0.1-SNAPSHOT.jar
failed=0
for module in "$@"; do
  case "$module" in
    web)
      rsync -a --delete --exclude='/admin/' --exclude='/m/' --exclude='/manifest.json' --exclude='/Sw.js' --exclude='/sw.js' "$backup/web/" "$root/" || failed=1 ;;
    admin|mobile)
      dest=$root/admin
      [[ "$module" != mobile ]] || dest=$root/m
      rsync -a --delete "$backup/$module/" "$dest/" || failed=1 ;;
    backend)
      if [[ "$backend_safe" == true ]] && backend_snapshot_compatible "$backup"; then
        cp -p "$backup/api.jar" "$jar.rollback" && mv -f "$jar.rollback" "$jar" && systemctl restart cloudlane-api || failed=1
      else
        echo "Backend rollback requires operator review: migration fingerprint missing or different. Database backup: $backup/database.sql.gz" >&2
        failed=1
      fi ;;
    *) failed=1 ;;
  esac
done
exit "$failed"
