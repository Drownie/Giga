#!/usr/bin/env bash
set -euo pipefail

OUT_CSV="${1:-./giga-soak-$(date +%Y%m%d-%H%M%S).csv}"
INTERVAL_SECONDS="${INTERVAL_SECONDS:-60}"
RECORDINGS_ROOT="${HOME}/Library/Application Support/Giga/Recordings"

echo "timestamp,pid,rss_mb,cpu_pct,open_fds,staging_mb" > "${OUT_CSV}"
echo "Logging Giga soak metrics every ${INTERVAL_SECONDS}s to ${OUT_CSV} (Ctrl+C to stop)..."

while true; do
  TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  PID="$(pgrep -x GigaApp | head -n1 || true)"
  if [[ -n "${PID}" ]]; then
    STATS="$(ps -p "${PID}" -o rss=,%cpu= | awk '{printf "%.2f,%.2f", $1/1024, $2}')"
    FDS="$(lsof -p "${PID}" 2>/dev/null | wc -l | tr -d ' ')"
  else
    STATS="0,0"
    FDS="0"
  fi
  if [[ -d "${RECORDINGS_ROOT}" ]]; then
    STAGING_KB="$(find "${RECORDINGS_ROOT}" -type d -name "staging" -exec du -sk {} + 2>/dev/null | awk '{sum+=$1} END {printf "%.2f", sum/1024}')"
    [[ -z "${STAGING_KB}" ]] && STAGING_KB="0.00"
  else
    STAGING_KB="0.00"
  fi
  echo "${TS},${PID:-none},${STATS},${FDS},${STAGING_KB}" | tee -a "${OUT_CSV}"
  sleep "${INTERVAL_SECONDS}"
done
