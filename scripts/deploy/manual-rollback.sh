#!/usr/bin/env bash
# Called over SSH from the rollback workflow. Never restores a database dump.
set -euo pipefail
umask 077
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
[[ "$EUID" == 0 ]]
action=$1
selection=$2
version=$3
request=$4
allow_backend=$5
[[ "$action" =~ ^(list|rollback)$ && "$selection" =~ ^(web|admin|mobile|backend|all)$ ]]
[[ "$version" =~ ^(latest|second|third)$ && "$request" =~ ^[A-Za-z0-9._-]{1,80}$ && "$allow_backend" =~ ^(true|false)$ ]]
state=/var/lib/cloudlane-deploy
backups=/var/backups/cloudlane/releases
root=/var/www/cloudlane
jar=/opt/cloudlane/backend/cloud-api/target/cloud-api-0.0.1-SNAPSHOT.jar
install -d -m 700 "$state" "$state/rollback-requests" "$backups"
exec 9>"$state/lock"
flock -n 9 || { echo 'Another deployment or rollback is active' >&2; exit 1; }
case "$selection" in
  all) modules=(backend web admin mobile) ;;
  *) modules=("$selection") ;;
esac
declare -a candidates=()
while IFS= read -r directory; do
  snapshot_has "$directory" "$selection" && candidates+=("$directory")
done < <(successful_snapshots)
if [[ "$action" == list ]]; then
  echo "Available snapshots for $selection (newest first):"
  for i in "${!candidates[@]}"; do
    directory=${candidates[$i]}
    printf '%s  %s\n' "$((i+1))" "$(basename "$directory")"
    for module in "${modules[@]}"; do
      prior=$(awk -v module="$module" '$1==module {print $2; exit}' "$directory/previous.versions" 2>/dev/null || true)
      printf '  %s: %s\n' "$module" "${prior:-unknown}"
    done
    if snapshot_has "$directory" backend; then
      if backend_snapshot_compatible "$directory"; then echo '  backend schema: matches current Flyway history'; else echo '  backend schema: unknown or different'; fi
    fi
  done
  [[ "${#candidates[@]}" -gt 0 ]] || echo 'No successful snapshots available'
  exit 0
fi
# Mark requests only after validation and successful snapshot selection. A started request
# cannot run twice, even on workflow rerun; failed requests require a fresh request ID.
receipt="$state/rollback-requests/$request"
[[ ! -e "$receipt" ]] || { echo 'Request ID already used; create a new request ID' >&2; exit 1; }
case "$version" in latest) index=0 ;; second) index=1 ;; third) index=2 ;; esac
target=${candidates[$index]:-}
[[ -n "$target" ]] || { echo 'No matching snapshot; all requires one complete release backup, not mixed versions' >&2; exit 1; }
if [[ "$selection" == backend || "$selection" == all ]]; then
  [[ "$allow_backend" == true ]] || { echo 'Backend rollback requires explicit compatibility acknowledgement' >&2; exit 1; }
  backend_snapshot_compatible "$target" || { echo 'Flyway migration fingerprint unavailable or different; backend rollback blocked before any changes' >&2; exit 1; }
fi
# Read and validate current and target version manifests before any live mutations.
declare -A versions=() restored=()
read_versions() {
  local file=$1 kind=$2 module sha extra
  [[ -f "$file" ]] || return 0
  while read -r module sha extra; do
    [[ "$module" =~ ^(web|admin|mobile|backend)$ && "$sha" =~ ^[0-9a-f]{40}$ && -z "$extra" ]] || return 1
    if [[ "$kind" == current ]]; then versions[$module]=$sha; else restored[$module]=$sha; fi
  done < "$file"
}
read_versions "$state/versions" current
read_versions "$target/previous.versions" restored
need=0
for module in "${modules[@]}"; do
  case "$module" in
    web) dest=$root; old_size=$(du -sk "$dest" | cut -f1); new_size=$(du -sk "$target/web" | cut -f1) ;;
    admin|mobile) dest=$root/admin; [[ "$module" != mobile ]] || dest=$root/m; old_size=$(du -sk "$dest" | cut -f1); new_size=$(du -sk "$target/$module" | cut -f1) ;;
    backend) old_size=$(du -sk "$jar" | cut -f1); new_size=$(du -sk "$target/api.jar" | cut -f1) ;;
  esac
  need=$((need + old_size + new_size))
done
(( $(df -Pk / | awk 'NR==2 {print $4}') >= 2097152 + need )) || { echo 'Insufficient disk for rollback snapshot and restore' >&2; exit 1; }
printf 'started %s %s %s\n' "$selection" "$version" "$(basename "$target")" > "$receipt"
snapshot=$(mktemp -d "$backups/$(date -u +%Y%m%dT%H%M%SZ)-rollback.XXXXXX")
snapshot_metadata "$snapshot"
printf '%s\n' "$(basename "$target")" > "$snapshot/rollback-target"
for module in "${modules[@]}"; do
  case "$module" in
    web) mkdir "$snapshot/web"; rsync -a --exclude='/admin/' --exclude='/m/' --exclude='/manifest.json' --exclude='/Sw.js' --exclude='/sw.js' "$root/" "$snapshot/web/" ;;
    admin|mobile) dest=$root/admin; [[ "$module" != mobile ]] || dest=$root/m; mkdir "$snapshot/$module"; rsync -a "$dest/" "$snapshot/$module/" ;;
    backend) snapshot_backend "$snapshot" ;;
  esac
done
(( $(df -Pk / | awk 'NR==2 {print $4}') >= 2097152 )) || { echo 'Disk reserve exhausted by rollback snapshot' >&2; exit 1; }
applied=()
finished=false
recover() {
  local rc=$?
  trap - EXIT
  if [[ "$finished" != true ]]; then
    printf 'failed %s\n' "$(basename "$snapshot")" >> "$receipt" || true
    if (( ${#applied[@]} > 0 )); then
      echo "Rollback failed; attempting to recover the pre-rollback version from $snapshot" >&2
      bash "$(dirname "${BASH_SOURCE[0]}")/rollback.sh" "$snapshot" true "${applied[@]}" &&
      bash "$(dirname "${BASH_SOURCE[0]}")/health-check.sh" "$snapshot" "${applied[@]}" ||
        echo 'Recovery incomplete: operator intervention required' >&2
    fi
  fi
  exit "$rc"
}
trap recover EXIT
for module in "${modules[@]}"; do
  applied+=("$module")
  bash "$(dirname "${BASH_SOURCE[0]}")/rollback.sh" "$target" true "$module"
done
bash "$(dirname "${BASH_SOURCE[0]}")/health-check.sh" "$target" "${modules[@]}"
for module in "${modules[@]}"; do
  if [[ -n "${restored[$module]:-}" ]]; then versions[$module]=${restored[$module]}
  else unset 'versions[$module]'; fi
done
tmp=$(mktemp "$state/versions.XXXXXX")
for module in web admin mobile backend; do
  if [[ -n "${versions[$module]:-}" ]]; then printf '%s %s\n' "$module" "${versions[$module]}"; fi
done > "$tmp"
mv -f "$tmp" "$state/versions"
finished=true
trap - EXIT
touch "$snapshot/success"
printf 'success %s\n' "$(basename "$snapshot")" >> "$receipt"
prune_snapshots || echo 'Warning: backup retention cleanup incomplete' >&2
echo "ROLLBACK_SUCCESS $(basename "$target")"
