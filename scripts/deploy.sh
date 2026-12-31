#!/usr/bin/env bash
# Deploy ai-xinca.com: build → verify → stage → rsync → CF purge → health → GSC/IndexNow
# Mirrors kfchow deploy.sh conventions (vps-cf-edge-publish skill).
# Usage:
#   bash scripts/deploy.sh "msg"            # full deploy
#   bash scripts/deploy.sh --dry-run        # backup + build + rsync list (no push/purge)
#   bash scripts/deploy.sh --skip-build     # reuse existing dist/
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

VPS="${VPS:-deploy@147.79.18.35}"
WEBROOT="${WEBROOT:-/var/www/help.xinca.com}"
STAMP="$(date +%Y%m%d-%H%M%S)"
DRY=0
SKIP_BUILD=0
MSG="deploy"
for a in "$@"; do
  case "$a" in
    --dry-run) DRY=1 ;;
    --skip-build) SKIP_BUILD=1 ;;
    *) MSG="$a" ;;
  esac
done

log() { echo "[deploy $STAMP] $*"; }

# Transient-network guard: SSH to the VPS is occasionally RST mid-connect by a
# network-path blip before sshd ever sees it (2026-09-23 carousel cron died at
# step 1 with "Connection reset by 147.79.18.35 port 22"; same blip hit the
# weekly watchdog + KB-graph jobs). A single RST must not fail the whole
# deploy — same policy as the health checks below (2026-08-13 incident).
# usage: retry <cmd...>   → 3 attempts (5s, 15s backoff); output preserved;
# returns the last attempt's status so `set -e` still fails after exhaustion.
retry() {
  local attempt=1 max=3 delay=5 out
  while :; do
    if out="$("$@" 2>&1)"; then
      if [[ -n "$out" ]]; then printf '%s\n' "$out"; fi
      return 0
    fi
    if (( attempt >= max )); then
      if [[ -n "$out" ]]; then printf '%s\n' "$out"; fi
      return 1
    fi
    log "transient failure (attempt $attempt/$max): ${*:0:120} — retrying in ${delay}s" >&2
    sleep "$delay"
    attempt=$((attempt + 1)); delay=$((delay * 3))
  done
}

# 1/6 — VPS backup (rollback safety)
log "VPS backup ${WEBROOT} → /tmp/ai-xinca-www-backup-${STAMP}.tgz"
retry ssh -o BatchMode=yes -o ConnectTimeout=20 "$VPS" "sudo tar czf /tmp/ai-xinca-www-backup-${STAMP}.tgz -C ${WEBROOT%/*} ${WEBROOT##*/} && sudo ls -la /tmp/ai-xinca-www-backup-${STAMP}.tgz"
log "Rollback: ssh $VPS \"sudo tar xzf /tmp/ai-xinca-www-backup-${STAMP}.tgz -C ${WEBROOT%/*}\""

# 2/6 — Build
if [[ "$SKIP_BUILD" -eq 0 ]]; then
  log "Building (astro build)"
  npm run build
fi

# 2b/6 — Regenerate llms.txt from fresh build output (dead-link guard;
#        /faq/q/ + /qa/ aliases deduped into /kb/q/). Aborts on failure.
log "Regenerate llms.txt"
node scripts/generate-llms.mjs dist dist/llms.txt

# 3/6 — Verify dist
log "Verify dist"
for f in index.html sitemap-index.xml; do
  [[ -f "dist/$f" ]] || { echo "MISSING dist/$f"; exit 1; }
done
echo "dist HTML count: $(find dist -name '*.html' | wc -l | tr -d ' ')"
echo "dist size: $(du -sh dist | cut -f1)"

# 4/6 — Stage + rsync to VPS (scoped; NO --delete across webroot — hvac/ orphan stays)
RSYNC_EXCLUDES=(--exclude "hvac/")
if [[ "$DRY" -eq 1 ]]; then
  log "DRY-RUN: would rsync dist/ → ${VPS}:${WEBROOT}/ (no push)"
  rsync -avzn "${RSYNC_EXCLUDES[@]}" "dist/" "${VPS}:/tmp/ai-xinca-dry-${STAMP}/" 2>&1 | head -40 || true
  ssh -o BatchMode=yes -o ConnectTimeout=20 "$VPS" "rm -rf /tmp/ai-xinca-dry-${STAMP}" 2>/dev/null || true
else
  log "Stage ai-xinca → ${VPS}:/tmp/ai-xinca-dist-${STAMP}"
  retry ssh -o BatchMode=yes -o ConnectTimeout=20 "$VPS" "rm -rf /tmp/ai-xinca-dist-${STAMP} && mkdir -p /tmp/ai-xinca-dist-${STAMP}"
  retry rsync -az --stats "dist/" "${VPS}:/tmp/ai-xinca-dist-${STAMP}/"
  retry ssh -o BatchMode=yes -o ConnectTimeout=20 "$VPS" "sudo rsync -az --delete ${RSYNC_EXCLUDES[*]} /tmp/ai-xinca-dist-${STAMP}/ ${WEBROOT}/ && sudo chown -R www-data:www-data ${WEBROOT} && sudo rm -rf /tmp/ai-xinca-dist-${STAMP}"
  log "rsync complete → ${WEBROOT}"
fi

# 5/6 — CF purge (files:[] — zone xinca.com)
if [[ "$DRY" -eq 0 ]]; then
  # xinca-scoped token first (Cache Purge on xinca.com); on failure fall back to
  # the shared token (xinca token observed dead 2026-10-27, err 10000 "Authentication error")
  CF_ZONE="${CF_ZONE_XINCA:-a5111dd78fc21ff12d5f48bb982fd8b7}"
  FILES='["https://help.xinca.com/","https://help.xinca.com/kb/","https://help.xinca.com/faq/","https://help.xinca.com/x/","https://help.xinca.com/x/rss.xml","https://help.xinca.com/rss.xml","https://help.xinca.com/sitemap-index.xml","https://help.xinca.com/sitemap-0.xml","https://help.xinca.com/robots.txt","https://help.xinca.com/llms.txt"]'
  do_purge() {
    curl -sS --retry 3 --retry-delay 3 --retry-all-errors -X POST "https://api.cloudflare.com/client/v4/zones/${CF_ZONE}/purge_cache" \
      -H "Authorization: Bearer $1" -H "Content-Type: application/json" \
      --data "{\"files\":${FILES}}"
  }
  PURGE_RESP=""
  if [[ -n "${CF_API_TOKEN_XINCA:-}" ]]; then
    PURGE_RESP="$(do_purge "$CF_API_TOKEN_XINCA" || true)"
  fi
  if ! echo "$PURGE_RESP" | grep -q '"success":true'; then
    [[ -n "$PURGE_RESP" ]] && log "xinca token purge failed — falling back to shared token"
    PURGE_RESP="$(do_purge "${CF_API_TOKEN:-}" || true)"
  fi
  echo "$PURGE_RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("purge_success", d.get("success"))' || log "WARN purge response unparsable"
  echo "$PURGE_RESP" | grep -q '"success":true' || log "WARN purge FAILED — edge may serve stale files"
else
  log "DRY: purge skipped"
fi

# 6/6 — Health checks (origin via SSH loopback: k16 web ports are CF-edge-only since
# D-1003 2026-12-31, so a direct --resolve to the VPS IP times out by design)
# Retry each URL up to 3x (transient VPS/network blips like 000000 must not fail a deploy;
# 2026-08-13 incident: /kb/ returned 000000 once at 06:01 and marked the whole job red).
if [[ "$DRY" -eq 0 ]]; then
  FAIL=0
  for u in \
    "/" \
    "/kb/" \
    "/faq/" \
    "/qa/" \
    "/x/" \
    "/x/rss.xml" \
    "/rss.xml" \
    "/sitemap-index.xml" \
    "/a/ai-building-energy-management/"; do
    code="000"
    for attempt in 1 2 3; do
      code=$(ssh -o BatchMode=yes -o ConnectTimeout=10 "$VPS" "curl -skL -o /dev/null -w '%{http_code}' --max-time 20 https://127.0.0.1${u} -H 'Host: help.xinca.com'" 2>/dev/null || echo 000)
      [[ "$code" == "200" ]] && break
      [[ $attempt -lt 3 ]] && sleep 8
    done
    echo "HEALTH $code ${u} (origin)"
    [[ "$code" == "200" ]] || FAIL=1
  done
  [[ "$FAIL" -eq 0 ]] || { echo "HEALTH_FAIL"; exit 1; }
  # GA tag present on landing (origin)
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$VPS" "curl -skL --max-time 20 https://127.0.0.1/ -H 'Host: help.xinca.com'" 2>/dev/null | grep -q "G-MLH9M91H5W" && echo "GA_OK" || { echo "GA_MISSING"; exit 1; }
  log "Health checks OK (origin)"
fi

# GSC + IndexNow pings (always, unless dry-run)
# Use the Hermes venv python (system python3 is 3.9 and breaks google-auth/cryptography)
PY_BIN="${AI_XINCA_PY:-$HOME/.hermes/hermes-agent/venv/bin/python}"
[[ -x "$PY_BIN" ]] || PY_BIN="python3"
if [[ "$DRY" -eq 0 ]]; then
  log "Pinging search engines"
  "$PY_BIN" scripts/submit-sitemap-gsc.py 2>/dev/null || log "gsc ping skipped/failed"
  "$PY_BIN" scripts/submit-indexnow.py 2>/dev/null || log "indexnow ping skipped/failed"
  # Warm-fetch key URLs with AI-crawler UAs (edge cache + AI Crawl Control signals)
  bash "$HOME/.hermes/scripts/ping-ai-bots.sh" help.xinca.com || log "warm-fetch warnings"
fi

log "Done: $MSG (stamp $STAMP)"

# ============================================================
# CHAT API DEPLOYMENT (optional — only if systemd/service file present)
# ============================================================
# Copies Python chat API to VPS, installs deps, and restarts the service.
# The service is expected to be at /etc/systemd/system/chat-api.service on the VPS.
# Skip this block if scripts/chat_api.py does not exist.
if [[ -f "scripts/chat_api.py" && "$DRY" -eq 0 ]]; then
  log "Deploying chat API to VPS"
  # 1. Create remote directory
  retry ssh -o BatchMode=yes -o ConnectTimeout=20 "$VPS" "sudo mkdir -p /var/www/ai-xinca-chat && sudo chown deploy:deploy /var/www/ai-xinca-chat"

  # 2. Rsync chat_api.py, requirements, and the FAQ dataset (flat layout on VPS)
  retry rsync -az --stats "scripts/chat_api.py" "scripts/requirements-chat.txt" "${VPS}:/var/www/ai-xinca-chat/"
  retry rsync -az --stats "src/data/seed-qa.json" "${VPS}:/var/www/ai-xinca-chat/seed-qa.json"

  # 3. Install deps and restart service
  # 2026-09-07: live unit is havi-chat-api (port 8090, EnvironmentFile=/home/deploy/.hermes/.env).
  # The repo chat-api.service (port 8080) is a stale pre-rename unit name — port 8080 is
  # taken by docker-proxy on k16-vps; do NOT install it.
  retry ssh -o BatchMode=yes -o ConnectTimeout=20 "$VPS" "
    cd /var/www/ai-xinca-chat
    python3 -m pip install -q -r requirements-chat.txt 2>/dev/null || pip3 install -q -r requirements-chat.txt 2>/dev/null || echo 'pip install skipped'
    if systemctl list-unit-files | grep -q '^havi-chat-api.service'; then
      sudo systemctl daemon-reload
      sudo systemctl restart havi-chat-api
      systemctl is-active --quiet havi-chat-api && echo 'havi-chat-api: active' || echo 'havi-chat-api: failed'
    else
      echo 'havi-chat-api.service not installed'
    fi
  "

  # 4. Health check on chat API
  sleep 3
  CHAT_HEALTH=$(retry ssh -o BatchMode=yes -o ConnectTimeout=20 "$VPS" "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8090/api/health || echo '000'")
  if [[ "$CHAT_HEALTH" == "200" ]]; then
    log "Chat API health OK"
  else
    log "WARN Chat API health check returned: $CHAT_HEALTH"
  fi
fi
