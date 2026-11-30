#!/usr/bin/env bash
# Compare each module with its last successful deployment, not the previous push.
set -euo pipefail
state=$1
head=$2
[[ "$head" =~ ^[0-9a-f]{40}$ ]]
declare -A old=()
while read -r module sha extra; do
  [[ -z "$module" ]] && continue
  [[ "$module" =~ ^(web|admin|mobile|backend)$ && "$sha" =~ ^[0-9a-f]{40}$ && -z "$extra" ]] || { echo "Invalid deployment state" >&2; exit 1; }
  old[$module]=$sha
done < "$state"
changed() {
  local module=$1 base
  base=${old[$module]:-}
  shift
  if [[ -z "$base" ]] || ! git cat-file -e "$base^{commit}" 2>/dev/null || ! git merge-base --is-ancestor "$base" "$head"; then
    echo true
  elif git diff --quiet "$base" "$head" -- "$@"; then
    echo false
  else
    echo true
  fi
}
for module in web admin mobile; do
  printf '%s=%s\n' "$module" "$(changed "$module" "frontend/apps/$module" frontend/packages frontend/package.json frontend/pnpm-lock.yaml frontend/pnpm-workspace.yaml frontend/turbo.json frontend/.npmrc docs/api)" 
done
printf 'backend=%s\n' "$(changed backend backend)"
# Never automatically restore an old JAR if schema migrations differ or history is unknown.
base=${old[backend]:-}
safe=false
if [[ -n "$base" ]] && git cat-file -e "$base^{commit}" 2>/dev/null && git merge-base --is-ancestor "$base" "$head" && git diff --quiet "$base" "$head" -- backend/cloud-api/src/main/resources/db/migration backend/cloud-common/src/main/resources/db/migration; then
  safe=true
fi
printf 'backend_rollback=%s\n' "$safe"
