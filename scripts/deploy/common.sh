#!/usr/bin/env bash
# Shared production snapshot metadata and retention. Source only from trusted scripts.
schema_fingerprint() {
  local rows
  rows=$(printf '%s\n' 'SELECT installed_rank, COALESCE(version,""), description, type, script, COALESCE(checksum,""), success FROM flyway_schema_history ORDER BY installed_rank;' |
    docker exec -i cloudlane-mysql-1 sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot --batch --raw --skip-column-names cloudlane') || return 1
  [[ -n "$rows" ]] || return 1
  printf '%s\n' "$rows" | sha256sum | cut -d' ' -f1
}
snapshot_metadata() {
  local destination=$1
  if [[ -f /var/lib/cloudlane-deploy/versions ]]; then
    cp /var/lib/cloudlane-deploy/versions "$destination/previous.versions"
  else
    : > "$destination/previous.versions"
  fi
}
snapshot_backend() {
  local destination=$1
  local jar=/opt/cloudlane/backend/cloud-api/target/cloud-api-0.0.1-SNAPSHOT.jar
  cp -p "$jar" "$destination/api.jar"
  schema_fingerprint > "$destination/schema.sha256"
  [[ -s "$destination/schema.sha256" ]]
  docker exec cloudlane-mysql-1 sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot --single-transaction --quick --no-tablespaces cloudlane' |
    gzip -c > "$destination/database.sql.gz"
  gzip -t "$destination/database.sql.gz"
}
backend_snapshot_compatible() {
  local destination=$1 expected actual
  [[ -s "$destination/api.jar" && -s "$destination/schema.sha256" ]] || return 1
  expected=$(cat "$destination/schema.sha256")
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || return 1
  actual=$(schema_fingerprint) || return 1
  [[ "$actual" == "$expected" ]]
}
snapshot_has() {
  local directory=$1 module=$2
  case "$module" in
    web|admin|mobile) [[ -s "$directory/$module/index.html" ]] ;;
    backend) [[ -s "$directory/api.jar" ]] ;;
    database) [[ -s "$directory/database.sql.gz" ]] ;;
    all) snapshot_has "$directory" web && snapshot_has "$directory" admin && snapshot_has "$directory" mobile && snapshot_has "$directory" backend ;;
    *) return 1 ;;
  esac
}
successful_snapshots() {
  find /var/backups/cloudlane/releases -mindepth 2 -maxdepth 2 -type f -name success -printf '%h\n' | sort -r
}
prune_snapshots() {
  # Independent retention per module and database; never remove failed snapshots.
  local module directory count
  local -a dirs
  mapfile -t dirs < <(successful_snapshots)
  for module in web admin mobile backend database; do
    count=0
    for directory in "${dirs[@]}"; do
      snapshot_has "$directory" "$module" || continue
      count=$((count + 1))
      (( count > 3 )) || continue
      case "$module" in
        web|admin|mobile) rm -rf -- "$directory/$module" || return 1 ;;
        backend) rm -f -- "$directory/api.jar" "$directory/schema.sha256" || return 1 ;;
        database) rm -f -- "$directory/database.sql.gz" || return 1 ;;
      esac
    done
  done
  # Keep metadata only while some backup content remains.
  for directory in "${dirs[@]}"; do
    if ! snapshot_has "$directory" web && ! snapshot_has "$directory" admin &&
       ! snapshot_has "$directory" mobile && ! snapshot_has "$directory" backend &&
       ! snapshot_has "$directory" database; then
      rm -rf -- "$directory" || return 1
    fi
  done
}
