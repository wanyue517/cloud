#!/usr/bin/env bash
set -euo pipefail
stage=$1
shift
origin=https://cloud.prixz.fun
api_check() {
  curl --fail --silent --show-error --max-time 8 http://127.0.0.1:8000/api/v1/public/site-config |
    python3 -c 'import sys,json; d=json.load(sys.stdin); assert d["code"] == 0 and isinstance(d["data"],dict)'
}
for attempt in $(seq 1 30); do
  if systemctl is-active --quiet cloudlane-api && api_check; then break; fi
  [[ "$attempt" != 30 ]] || { echo 'API failed readiness check' >&2; exit 1; }
  sleep 3
done
systemctl is-active --quiet nginx
curl -fsS --max-time 20 "$origin/api/v1/public/site-config" |
  python3 -c 'import sys,json; assert json.load(sys.stdin)["code"] == 0'
for module in "$@"; do
  case "$module" in
    web) prefix=/ ;;
    admin) prefix=/admin/ ;;
    mobile) prefix=/m/ ;;
    backend) continue ;;
    *) exit 2 ;;
  esac
  # Compare actual deployed HTML with the build artifact; HTTP 200 alone is insufficient.
  remote=$(mktemp)
  curl -fsS --max-time 20 -H 'Cache-Control: no-cache' "$origin$prefix?deploy=$(date +%s)" -o "$remote"
  cmp "$stage/$module/index.html" "$remote"
  asset=$(python3 - "$remote" "$prefix" <<'PY'
import re,sys
from urllib.parse import urljoin
html=open(sys.argv[1]).read()
m=re.search(r'<script\b[^>]*\bsrc=["\x27]([^"\x27]+\.js(?:\?[^"\x27]*)?)["\x27]',html)
if not m: raise SystemExit("No entry script")
print(urljoin(sys.argv[2],m.group(1)))
PY
)
  rm -f "$remote"
  [[ "$asset" == /* && "$asset" != //* ]]
  curl -fsS --max-time 30 "$origin$asset" -o /dev/null
  if [[ "$module" == mobile ]]; then
    curl -fsS --max-time 20 "$origin/m/photos" -o /dev/null
  fi
done
echo HEALTH_CHECK_OK
