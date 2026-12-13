#!/bin/sh
# DustTrack: Ollama model initialisation for the OFFICIAL ollama/ollama image.
# Single source of truth used by BOTH environments:
#   Docker Compose : mounted read-only; mode "serve" is the container command
#   Kubernetes     : ConfigMap (Helm chart); mode "init" runs in an initContainer
#                    that shares the model PVC, mode "serve" in the main container
#
# Lifecycle:
#   1. start "ollama serve"           4. pull it ONLY if missing (retry with backoff)
#   2. wait until the API answers     5. verify the model is available
#   3. check whether OLLAMA_MODEL is   6. serve: load the model into memory and keep it
#      already in the volume/PVC          there, then write the ready file (health/readiness
#                                         check); init: stop the server and exit 0
#
# Why step 6: loading the 3 GB model takes 1-3 minutes on CPU. Without it, the
# first photo after a start (or after an idle period) paid for the load and could
# exceed the AI service's 240 s limit (OLLAMA_TIMEOUT). The preload uses the same
# load-time options as the AI service (OLLAMA_NUM_CTX, OLLAMA_NUM_THREAD), otherwise
# Ollama would reload the model on the first request. keep_alive -1 keeps it loaded until shutdown.
#
# The model lives in the persistent volume (/root/.ollama), so restarts reuse it
# and never download it again. Nothing here prints secrets.
set -eu

MODE="${1:-serve}"
MODEL="${OLLAMA_MODEL:?OLLAMA_MODEL must be set (e.g. qwen2.5vl:3b-q4_K_M)}"
WAIT_SECONDS="${OLLAMA_STARTUP_WAIT_SECONDS:-120}"
PULL_ATTEMPTS="${OLLAMA_PULL_ATTEMPTS:-5}"
NUM_CTX="${OLLAMA_NUM_CTX:-8192}"     # load-time options: must equal the AI service's OLLAMA_NUM_CTX and
NUM_THREAD="${OLLAMA_NUM_THREAD:-}"   # OLLAMA_NUM_THREAD, or Ollama reloads the model on the first request
PRELOAD="${OLLAMA_PRELOAD:-true}"
PRELOAD_TIMEOUT="${OLLAMA_PRELOAD_TIMEOUT_SECONDS:-900}"
READY_FILE="${OLLAMA_READY_FILE:-/tmp/dusttrack-model-loaded}"
API_PORT="${OLLAMA_HOST##*:}"; case "$API_PORT" in ''|*[!0-9]*) API_PORT=11434 ;; esac

log() { echo "[ensure-model] $(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

case "$MODE" in serve|init) ;; *) echo "usage: $0 [serve|init]" >&2; exit 2 ;; esac

rm -f "$READY_FILE"
ollama serve &
SERVER_PID=$!

stop_server() {
  if kill -0 "$SERVER_PID" 2>/dev/null; then
    kill -TERM "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
}
trap 'log "signal received, stopping"; stop_server; exit 143' TERM INT

# 2. wait for the API
waited=0
until ollama list >/dev/null 2>&1; do
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then log "ollama serve exited during startup"; exit 1; fi
  if [ "$waited" -ge "$WAIT_SECONDS" ]; then log "API not responsive after ${WAIT_SECONDS}s"; stop_server; exit 1; fi
  sleep 1; waited=$((waited + 1))
done
log "Ollama API is up ($(ollama --version 2>/dev/null | tail -n1))"

# 3-4. pull only when missing
if ollama show "$MODEL" >/dev/null 2>&1; then
  log "model $MODEL already present in persistent storage; no download"
else
  attempt=1
  until ollama pull "$MODEL"; do
    if [ "$attempt" -ge "$PULL_ATTEMPTS" ]; then
      log "pull of $MODEL failed after $attempt attempts"; stop_server; exit 1
    fi
    delay=$((attempt * 15))
    log "pull attempt $attempt failed; retrying in ${delay}s"
    sleep "$delay"; attempt=$((attempt + 1))
  done
fi

# 5. verify
if ! ollama show "$MODEL" >/dev/null 2>&1; then
  log "model $MODEL is still not available after pull"; stop_server; exit 1
fi
log "model $MODEL is available: $(ollama list | awk -v m="$MODEL" '$1==m {print $3, $4}')"

if [ "$MODE" = "init" ]; then
  stop_server
  log "init complete"
  exit 0
fi

# 6. load the model into memory (no curl in the official image: bash /dev/tcp)
preload_model() {
  options="\"num_ctx\":$NUM_CTX"
  [ -n "$NUM_THREAD" ] && options="$options,\"num_thread\":$NUM_THREAD"
  body="{\"model\":\"$MODEL\",\"keep_alive\":-1,\"options\":{$options}}"
  timeout "$PRELOAD_TIMEOUT" bash -c '
    exec 3<>"/dev/tcp/127.0.0.1/$1" || exit 1
    printf "POST /api/generate HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s" "${#2}" "$2" >&3
    cat <&3 | grep -q "\"done\":true"' _ "$API_PORT" "$body"
}

if [ "$PRELOAD" = "true" ]; then
  log "loading $MODEL into memory (context $NUM_CTX, threads ${NUM_THREAD:-default}, kept loaded until shutdown)"
  started=$(date +%s)
  attempt=1
  while :; do
    # In the background, so a TERM signal is handled while the model loads.
    preload_model & PRELOAD_PID=$!
    if wait "$PRELOAD_PID"; then
      log "model loaded in $(( $(date +%s) - started ))s: $(ollama ps | awk -v m="$MODEL" '$1==m {print $3, $4, "context", $(NF-2)}')"
      break
    fi
    if [ "$attempt" -ge 3 ]; then
      log "WARNING: preload failed $attempt times; serving anyway, the first request will load the model"
      break
    fi
    log "preload attempt $attempt failed; retrying in 10s"
    sleep 10; attempt=$((attempt + 1))
  done
fi

touch "$READY_FILE"
log "ready to serve inference"
wait "$SERVER_PID"
