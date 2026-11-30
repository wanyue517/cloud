#!/usr/bin/env bash
# Executed on the server through sudo; no git pull or local dependency installation.
set -euo pipefail
umask 077
[[ "$EUID" == 0 ]]
stage=$1
sha=$2
backend_safe=$3
shift 3
modules=("$@")
[[ "$stage" =~ ^/tmp/cloudlane-deploy\.[A-Za-z0-9]+$ && "$sha" =~ ^[0-9a-f]{40}$ ]]
[[ "$backend_safe" == true || "$backend_safe" == false ]]
[[ "${#modules[@]}" -gt 0 ]]
root=/var/www/cloudlane
jar=/opt/cloudlane/backend/cloud-api/target/cloud-api-0.0.1-SNAPSHOT.jar
state=/var/lib/cloudlane-deploy
backups=/var/backups/cloudlane/releases
install -d -m 700 "$state" "$backups"
exec 9>"$state/lock"
flock -n 9 || { echo 'Another deployment is active' >&2; exit 1; }
# Do not delete database backups or old unrelated backups.
free_kb() { df -Pk / | awk 'NR==2 {print $4}'; }
need=0
for module in "${modules[@]}"; do
  case "$module" in
    web) [[ -s "$stage/web/index.html" ]]; need=$((need + $(du -sk "$root" | cut -f1) + $(du -sk "$stage/web" | cut -f1))) ;;
    admin|mobile) [[ -s "$stage/$module/index.html" ]]; dest=$root/admin; [[ "$module" != mobile ]] || dest=$root/m; need=$((need + $(du -sk "$dest" | cut -f1) + $(du -sk "$stage/$module" | cut -f1))) ;;
    backend) [[ -s "$stage/api.jar" && -s "$jar" ]]; need=$((need + $(du -sk "$jar" "$stage/api.jar" | awk '{s+=$1} END{print s}'))) ;;
    *) echo "Unknown module" >&2; exit 2 ;;
  esac
done
(( $(free_kb) >= 2097152 + need )) || { echo 'Insufficient disk: need backup and release space plus 2 GiB reserve' >&2; exit 1; }
backup=$(mktemp -d "$backups/$(date -u +%Y%m%dT%H%M%SZ)-${sha:0:12}.XXXXXX")
printf '%s\n' "$sha" > "$backup/target.sha"
# Complete all snapshots before modifying live files.
for module in "${modules[@]}"; do
  case "$module" in
    web) mkdir "$backup/web"; rsync -a --exclude='/admin/' --exclude='/m/' --exclude='/manifest.json' --exclude='/Sw.js' --exclude='/sw.js' "$root/" "$backup/web/" ;;
    admin|mobile) dest=$root/admin; [[ "$module" != mobile ]] || dest=$root/m; mkdir "$backup/$module"; rsync -a "$dest/" "$backup/$module/" ;;
    backend)
      cp -p "$jar" "$backup/api.jar"
      docker exec cloudlane-mysql-1 sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot --single-transaction --quick --no-tablespaces cloudlane' | gzip -c > "$backup/database.sql.gz"
      gzip -t "$backup/database.sql.gz"
      ;;
  esac
done
(( $(free_kb) >= 2097152 )) || { echo 'Disk reserve exhausted by backup' >&2; exit 1; }
applied=()
on_error() {
  rc=$?
  trap - EXIT
  if (( rc != 0 && ${#applied[@]} > 0 )); then
    echo "Deploy failed; restoring applicable modules from $backup" >&2
    bash "$stage/scripts/rollback.sh" "$backup" "$backend_safe" "${applied[@]}" || echo 'Rollback incomplete: operator intervention required' >&2
  fi
  exit "$rc"
}
trap on_error EXIT
for module in "${modules[@]}"; do
  applied+=("$module")
  case "$module" in
    backend)
      install -o "$(stat -c %U "$jar")" -g "$(stat -c %G "$jar")" -m "$(stat -c %a "$jar")" "$stage/api.jar" "$jar.next"
      mv -f "$jar.next" "$jar"
      systemctl restart cloudlane-api ;;
    web|admin|mobile)
      dest=$root
      exclude=()
      case "$module" in
        web) exclude=(--exclude='/admin/' --exclude='/m/' --exclude='/manifest.json' --exclude='/Sw.js' --exclude='/sw.js') ;;
        admin) dest=$root/admin ;;
        mobile) dest=$root/m ;;
      esac
      # Upload new assets first. Keep the old entry until all its replacements exist.
      rsync -a --chown=www-data:www-data --exclude='/index.html' "${exclude[@]}" "$stage/$module/" "$dest/"
      install -o www-data -g www-data -m 644 "$stage/$module/index.html" "$dest/index.html.next"
      mv -f "$dest/index.html.next" "$dest/index.html"
      # Remove obsolete files only after the new entry is live; protect server-owned files.
      rsync -a --delete-delay --chown=www-data:www-data "${exclude[@]}" "$stage/$module/" "$dest/" ;;
  esac
done
bash "$stage/scripts/health-check.sh" "$stage" "${modules[@]}"
# Single atomic manifest: failed deploys never advance the baseline.
declare -A versions=()
if [[ -f "$state/versions" ]]; then
  while read -r module version; do
    [[ "$module" =~ ^(web|admin|mobile|backend)$ && "$version" =~ ^[0-9a-f]{40}$ ]] || exit 1
    versions[$module]=$version
  done < "$state/versions"
fi
for module in "${modules[@]}"; do versions[$module]=$sha; done
tmp=$(mktemp "$state/versions.XXXXXX")
for module in web admin mobile backend; do
  if [[ -n "${versions[$module]:-}" ]]; then printf '%s %s\n' "$module" "${versions[$module]}"; fi
done > "$tmp"
mv -f "$tmp" "$state/versions"
trap - EXIT
touch "$backup/success"
# Keep three successful release snapshots; failed snapshots are retained for diagnosis.
mapfile -t successful < <(find "$backups" -mindepth 2 -maxdepth 2 -type f -name success -printf '%h\n' | sort -r)
for dir in "${successful[@]:3}"; do rm -rf -- "$dir" || true; done
echo "DEPLOY_SUCCESS $sha"
