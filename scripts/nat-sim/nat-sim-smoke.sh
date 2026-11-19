#!/usr/bin/env bash
# Deterministic dual-NAT cold-start verification: two independent NATs
# (address/port-dependent mapping, configurable strict filtering / direct
# blackhole, step/consumption/loss/reordering), 4+ independent STUN observers,
# relay safety net, two daemons with P2WLAN_DISABLE_TUN=1 behind the NATs.
#
# Modes:
# - direct (default): every round is a completely cold start; a round PASSES
#   only when BOTH sides reach Direct *and* complete a bidirectional encrypted
#   overlay loopback that targets confirmed Direct paths only. Host candidates
#   are never advertised, so the Direct path must traverse the simulated NATs.
# - relay-only: the NAT simulators run --block-direct so Direct can NEVER
#   establish (a deterministic CGNAT bidirectional UDP blackhole); both daemons
#   run --validate-overlay --overlay-any-path and a round PASSES when BOTH
#   sides complete the bidirectional encrypted overlay loopback over Relay.
#   Direct results are reported separately as informational and must be 0.
# - normal: production traversal without rendezvous gates or lane isolation;
#   observes both encrypted business directions for NORMAL_OBSERVE_S seconds.
# - hard-hard: the same production daemons and encrypted overlay validator run
#   with an unforced data path. Direct success, Relay fallback, and bounded
#   failure are experimental outcomes; this mode never weakens either gate.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/diagnostics-auth.sh"

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT_DIR/scripts/nat-sim/baseline_gate.sh"
# Explicit calibration input uses the existing product CLI. Resolve it before
# reserving ports or starting any owned process; an unset input keeps legacy
# harness semantics, including PREFER_RELAY=1 meaning --relay-only.
STARTUP_POLICY=${STARTUP_POLICY:-}
STARTUP_POLICY_FLAG=$(python3 "$ROOT_DIR/scripts/nat-sim/run-startup-policy-matrix.py" \
  --daemon-flag "$STARTUP_POLICY" --legacy-prefer-relay "${PREFER_RELAY:-0}")
# The standalone local control DB provisions only `default`; the real dual-end
# harness uses NETWORK_ID explicitly and requires a provisioned test network.
NAT_SIM_BUILD_ONLY=${NAT_SIM_BUILD_ONLY:-0}
case "$NAT_SIM_BUILD_ONLY" in 0|1) ;; *) echo "invalid build-only input" >&2; exit 2 ;; esac
NAT_SIM_PROCESS_BIRTH=${NAT_SIM_PROCESS_BIRTH:-0}
case "$NAT_SIM_PROCESS_BIRTH" in 0|1) ;; *) echo "invalid process-birth input" >&2; exit 2 ;; esac
PROCESS_BIRTH_ARGS=()
if [[ "$NAT_SIM_PROCESS_BIRTH" == 1 ]]; then PROCESS_BIRTH_ARGS=(--process-birth); fi
NAT_SIM_TCP_OBSERVER=${NAT_SIM_TCP_OBSERVER:-0}
case "$NAT_SIM_TCP_OBSERVER" in 0|1) ;; *) echo "invalid TCP observer input" >&2; exit 2 ;; esac
if [[ "$NAT_SIM_TCP_OBSERVER" == 1 && "$NAT_SIM_PROCESS_BIRTH" != 1 ]]; then
  echo "TCP observer requires the original process-birth fence" >&2
  exit 2
fi
source "$ROOT_DIR/scripts/nat-sim/owned_tcp_observer.sh"
NETWORK_ID=${NETWORK_ID:-default}
MODE=${MODE:-direct}
NORMAL_OBSERVE_S=${NORMAL_OBSERVE_S:-20}
NORMAL_REQUIRE_DIRECT_BEFORE_FAULT=${NORMAL_REQUIRE_DIRECT_BEFORE_FAULT:-0}
NETWORK_PROFILE=${NETWORK_PROFILE:-}
BACKGROUND_DEVICES=${BACKGROUND_DEVICES:-0}
BACKGROUND_FLOWS=${BACKGROUND_FLOWS:-32}
BACKGROUND_INTERVAL_MS=${BACKGROUND_INTERVAL_MS:-250}
BACKGROUND_DURATION_MS=${BACKGROUND_DURATION_MS:-0}
# Keep the local regression logs at the same diagnostic granularity as the
# dual-end harness: per-packet counter/order and transport handoff boundaries
# are DEBUG, while the rest remains INFO. Override this for a quieter run.
  NAT_SIM_RUST_LOG=${NAT_SIM_RUST_LOG:-info,p2pnet_daemon::transport=debug,p2pnet_daemon::network_outbound=debug,p2pnet_daemon::relay=debug,p2pnet_daemon::relay_runtime=debug,p2pnet_daemon::connection_timeline=debug,p2pnet_daemon::overlay_native_credit=debug,p2pnet_daemon::direct_validation=debug,p2pnet_daemon::peer::connection=debug,p2pnet_daemon::peer::connection::events=debug,p2pnet_daemon::peer::manager::relay=debug,p2pnet_relay::client=debug}
ROUNDS=${ROUNDS:-5}
NAT_SEED_BASE=${NAT_SEED_BASE:-20260806}
# Number of relay candidates offered in the catalog. With RELAY_FAILOVER=1,
# the ACTIVE relay is killed after the round's first confirmation and the
# daemon must fail over to another candidate and re-confirm.
RELAY_COUNT=${RELAY_COUNT:-1}
# Avoid collisions between parallel smoke invocations and unrelated clients
# using the Linux ephemeral range. The reservation helper atomically locks
# every control/relay/metrics/diagnostics port and rejects ports that are
# already bound. An explicit PORT keeps the caller-controlled behavior.
PORT_LOCK_DIR=""
if [[ -z "${PORT:-}" ]]; then
  PORT_RESERVATION=$(python3 "$ROOT_DIR/scripts/nat-sim/reserve_port_block.py" \
    --lock-root "${TMPDIR:-/tmp}/p2wlan-natsim-port-locks" \
    --seed "$$" --relay-count "$RELAY_COUNT")
  PORT=$(printf '%s\n' "$PORT_RESERVATION" | sed -n '1p')
  PORT_LOCK_DIR=$(printf '%s\n' "$PORT_RESERVATION" | sed -n '2p')
  if ! [[ "$PORT" =~ ^[0-9]+$ && -d "$PORT_LOCK_DIR" ]]; then
    echo "[nat-sim] failed to parse reserved port block" >&2
    exit 2
  fi
fi
RELAY_PORT=${RELAY_PORT:-$((PORT + 1))}
RELAY_METRICS_PORT=${RELAY_METRICS_PORT:-$((PORT + 1001))}
DIAG_A_PORT=${DIAG_A_PORT:-$((PORT + 301))}
DIAG_B_PORT=${DIAG_B_PORT:-$((PORT + 302))}
STEP_A=${STEP_A:-1}
STEP_B=${STEP_B:-1}
CONSUME_A=${CONSUME_A:-0}
CONSUME_B=${CONSUME_B:-0}
SWEEP_NOISE_EVERY=${SWEEP_NOISE_EVERY:-0}
SWEEP_NOISE_COUNT=${SWEEP_NOISE_COUNT:-0}
SWEEP_NOISE_LIMIT=${SWEEP_NOISE_LIMIT:-64}
# Hard-Hard captures every loopback UDP send from the daemon's original fd.
# Legacy gates retain their existing simulator route unless explicitly opted in.
EGRESS_CAPTURE=${EGRESS_CAPTURE:-}
if [[ -z "$EGRESS_CAPTURE" ]]; then
  if [[ "$MODE" == "hard-hard" || "$MODE" == "normal" ]]; then EGRESS_CAPTURE=shim; else EGRESS_CAPTURE=listeners; fi
fi
if [[ "$EGRESS_CAPTURE" != shim && "$EGRESS_CAPTURE" != listeners ]]; then
  echo "[nat-sim] EGRESS_CAPTURE must be shim or listeners" >&2
  exit 2
fi
LOSS=${LOSS:-0.0}
REORDER=${REORDER:-0}
STRICT_FILTERING=${STRICT_FILTERING:-0}
STRICT_FILTERING_A=${STRICT_FILTERING_A:-$STRICT_FILTERING}
STRICT_FILTERING_B=${STRICT_FILTERING_B:-$STRICT_FILTERING}
MAPPING_MODE_A=${MAPPING_MODE_A:-step}
MAPPING_MODE_B=${MAPPING_MODE_B:-step}
DELAY_A_MS=${DELAY_A_MS:-0}
DELAY_B_MS=${DELAY_B_MS:-0}
STUN_DELAY_A_MS=${STUN_DELAY_A_MS:-0}
STUN_DELAY_B_MS=${STUN_DELAY_B_MS:-0}
SIGNAL_DELAY_A_MS=${SIGNAL_DELAY_A_MS:-0}
SIGNAL_DELAY_B_MS=${SIGNAL_DELAY_B_MS:-0}
PREPARE_DELAY_A_MS=${PREPARE_DELAY_A_MS:-0}
PREPARE_DELAY_B_MS=${PREPARE_DELAY_B_MS:-0}
DUPLICATE_RATE=${DUPLICATE_RATE:-0.0}
# The ordinary Direct/Relay gates always reject any WireGuard replay.  The
# dedicated fault-injection experiment may instead require at least one
# duplicate to reach (and be rejected by) WireGuard while still forbidding an
# invalid overlay payload.  This is opt-in and is never inherited by the
# established gates.
ALLOW_REPLAY_REJECTS=${ALLOW_REPLAY_REJECTS:-0}
HARD_HARD_GATE_MAX_SKEW_MS=${HARD_HARD_GATE_MAX_SKEW_MS:-250}
UNASSIGNED_EGRESS_LISTENERS=${UNASSIGNED_EGRESS_LISTENERS:-}
if [[ -z "$UNASSIGNED_EGRESS_LISTENERS" ]]; then
  if [[ "$MODE" == "hard-hard" && "$EGRESS_CAPTURE" == listeners ]]; then
    UNASSIGNED_EGRESS_LISTENERS=32
  else
    UNASSIGNED_EGRESS_LISTENERS=0
  fi
fi
FRESH_MAPPING_PUNCH=${FRESH_MAPPING_PUNCH:-1}
PREDICTED_CANDIDATES=${PREDICTED_CANDIDATES:-1}
BIRTHDAY_PROBING=${BIRTHDAY_PROBING:-1}
SOCKET_POOL=${SOCKET_POOL:-}
BASE_A=${BASE_A:-16000}
BASE_B=${BASE_B:-26000}
DIRECT_TIMEOUT_S=${DIRECT_TIMEOUT_S:-60}
OVERLAY_TIMEOUT_S=${OVERLAY_TIMEOUT_S:-30}
ROUND_TIMEOUT_S=${ROUND_TIMEOUT_S:-$((DIRECT_TIMEOUT_S + OVERLAY_TIMEOUT_S))}
# Keep the final authenticated status and relay metrics samples inside the
# same round deadline instead of starting them after validation has expired.
FINALIZE_BUDGET_S=15
NAT_SIM_ARTIFACT_DIR=${NAT_SIM_ARTIFACT_DIR:-}
NAT_TOPOLOGY_HEAD_SHA=${NAT_TOPOLOGY_HEAD_SHA:-$(git -C "$ROOT_DIR" rev-parse HEAD)}
NAT_TOPOLOGY_WORKFLOW_SHA=${NAT_TOPOLOGY_WORKFLOW_SHA:-$(git -C "$ROOT_DIR" rev-parse "$NAT_TOPOLOGY_HEAD_SHA:.github/workflows/nat-topology-gate.yml")}
# Give every local daemon timeline an explicit, bounded correlation namespace.
# The dual-end harness already supplies P2WLAN_TEST_RUN_ID; NAT-sim used to
# leave it unset, which made the logs harder to join even though each daemon
# still had a correlation_id.  This value is diagnostic-only and never carries
# credentials or control-plane material.
NAT_SIM_RUN_ID=${NAT_SIM_RUN_ID:-nat-sim-${MODE}-${NAT_SEED_BASE}}
EXPERIMENT_VARIANT=${EXPERIMENT_VARIANT:-$MODE}
EXPERIMENT_SCENARIO=${EXPERIMENT_SCENARIO:-$MODE}
EXPERIMENT_BASELINE_SHA=${EXPERIMENT_BASELINE_SHA:-$NAT_TOPOLOGY_HEAD_SHA}
P2WLAN_A0_SIGNAL_TRACE=0
if [[ "$MODE" == "hard-hard" && "$EXPERIMENT_VARIANT" == "a0-phase-diagnosis" ]]; then
  P2WLAN_A0_SIGNAL_TRACE=1
fi
export P2WLAN_A0_SIGNAL_TRACE
# Post-first-usable burst verification: fire this many business payloads per
# peer right after first-usable evidence and require EVERY echo (zero loss /
# duplicate / replay).  Relay-only rounds default to a 256-packet burst.
OVERLAY_BURST=${OVERLAY_BURST:-0}
# Relay-only rounds verify a full 256-packet burst by default (the acceptance
# requirement: 100 continuous + 256 burst with zero loss).
if [[ "$OVERLAY_BURST" -eq 0 && "$MODE" == "relay-only" ]]; then
  OVERLAY_BURST=256
fi
# Artificial per-frame relay forwarding delay in ms (slow-relay diagnostics;
# the relay observes the full one-way delay). Informational: a delayed relay
# that exceeds the remaining DirectFirst protection plus the 3000ms post-wait
# SLO cannot pass, so no availability claim is made for this diagnostic mode.
RELAY_DELAY_MS=${RELAY_DELAY_MS:-0}
# Kill and restart the relay mid-round and require the overlay to recover
# (relay disconnect/reconnect verification).
RELAY_KILL_RESTART=${RELAY_KILL_RESTART:-0}
RELAY_FAILOVER=${RELAY_FAILOVER:-0}
# Failure-injection hooks exercise the harness' own observability gate.  They
# deliberately make a required endpoint unavailable or malformed; the smoke
# run must FAIL with a reason code instead of manufacturing an empty JSON
# object or a zero delta.
STATUS_FAILURE_INJECTION=${STATUS_FAILURE_INJECTION:-0}
METRICS_FAILURE_INJECTION=${METRICS_FAILURE_INJECTION:-0}
STATUS_SCHEMA_INJECTION=${STATUS_SCHEMA_INJECTION:-0}

if ! [[ "$ROUND_TIMEOUT_S" =~ ^[1-9][0-9]*$ ]]; then
  echo "[nat-sim] ROUND_TIMEOUT_S must be a positive integer" >&2
  exit 2
fi

ROUND_DEADLINE=0
WORK_DEADLINE=0
deadline_remaining_s() {
  local remaining=$((ROUND_DEADLINE - SECONDS))
  if (( remaining > 0 )); then
    echo "$remaining"
  else
    echo 0
  fi
}

work_remaining_s() {
  local remaining=$((WORK_DEADLINE - SECONDS))
  if (( remaining > 0 )); then
    echo "$remaining"
  else
    echo 0
  fi
}

deadline_pause() {
  local interval=${1:-0.25} target_deadline=${2:-$WORK_DEADLINE}
  if (( target_deadline > WORK_DEADLINE )); then target_deadline=$WORK_DEADLINE; fi
  (( SECONDS < target_deadline )) || return 1
  sleep "$interval"
  (( SECONDS < target_deadline ))
}

stage_deadline() {
  local budget=$1 deadline
  deadline=$((SECONDS + budget))
  if (( WORK_DEADLINE < SECONDS )); then
    WORK_DEADLINE=$SECONDS
  fi
  if (( deadline > WORK_DEADLINE )); then
    deadline=$WORK_DEADLINE
  fi
  echo "$deadline"
}

deadline_curl_timeout() {
  local remaining=$((WORK_DEADLINE - SECONDS))
  if (( remaining > 5 )); then remaining=5; fi
  if (( remaining < 1 )); then remaining=1; fi
  echo "$remaining"
}

if ! [[ "$NAT_SEED_BASE" =~ ^[0-9]+$ ]]; then
  echo "[nat-sim] NAT_SEED_BASE must be a non-negative integer" >&2
  exit 2
fi
if ! [[ "$NAT_SIM_RUN_ID" =~ ^[A-Za-z0-9_.-]{1,80}$ ]]; then
  echo "[nat-sim] NAT_SIM_RUN_ID must contain only letters, digits, '.', '_' or '-' and be <= 80 characters" >&2
  exit 2
fi
if [[ "$MODE" != "direct" && "$MODE" != "relay-only" && "$MODE" != "hard-hard" && "$MODE" != "normal" ]]; then
  echo "[nat-sim] MODE must be direct, relay-only, hard-hard, or normal" >&2
  exit 2
fi
if ! [[ "$NORMAL_OBSERVE_S" =~ ^[0-9]+$ ]] || (( NORMAL_OBSERVE_S < 10 || NORMAL_OBSERVE_S > 120 )); then
  echo "[nat-sim] NORMAL_OBSERVE_S must be in 10..120" >&2
  exit 2
fi
if [[ "$NORMAL_REQUIRE_DIRECT_BEFORE_FAULT" != 0 && "$NORMAL_REQUIRE_DIRECT_BEFORE_FAULT" != 1 ]] \
    || [[ "$NORMAL_REQUIRE_DIRECT_BEFORE_FAULT" == 1 && "$MODE" != normal ]]; then
  echo "[nat-sim] NORMAL_REQUIRE_DIRECT_BEFORE_FAULT must be 0 or 1 and requires normal mode" >&2
  exit 2
fi
if [[ "$MODE" == normal && ( "$EGRESS_CAPTURE" != shim || "$UNASSIGNED_EGRESS_LISTENERS" != 0 ) ]]; then
  echo "[nat-sim] normal mode requires complete shim capture without preview listeners" >&2
  exit 2
fi
if [[ -n "$NETWORK_PROFILE" ]]; then
  python3 - "$ROOT_DIR/scripts/nat-sim" "$NETWORK_PROFILE" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from network_conditions import load_profiles
load_profiles(sys.argv[2])
PY
fi
for label in "$EXPERIMENT_VARIANT" "$EXPERIMENT_SCENARIO" "$EXPERIMENT_BASELINE_SHA"; do
  if ! [[ "$label" =~ ^[A-Za-z0-9_.-]{1,80}$ ]]; then
    echo "[nat-sim] experiment labels must contain only letters, digits, '.', '_' or '-' and be <= 80 characters" >&2
    exit 2
  fi
done
if [[ "$MAPPING_MODE_A" != "step" && "$MAPPING_MODE_A" != "random" ]] \
   || [[ "$MAPPING_MODE_B" != "step" && "$MAPPING_MODE_B" != "random" ]]; then
  echo "[nat-sim] mapping modes must be step or random" >&2
  exit 2
fi
for value in "$DELAY_A_MS" "$DELAY_B_MS" "$STUN_DELAY_A_MS" "$STUN_DELAY_B_MS" \
             "$SIGNAL_DELAY_A_MS" "$SIGNAL_DELAY_B_MS" \
             "$PREPARE_DELAY_A_MS" "$PREPARE_DELAY_B_MS"; do
  if ! [[ "$value" =~ ^[0-9]+$ ]]; then
    echo "[nat-sim] experiment delay values must be non-negative integers" >&2
    exit 2
  fi
done
if (( SIGNAL_DELAY_A_MS > 2000 || SIGNAL_DELAY_B_MS > 2000 )); then
  echo "[nat-sim] signaling delay values must not exceed 2000ms" >&2
  exit 2
fi
for value in "$STRICT_FILTERING" "$STRICT_FILTERING_A" "$STRICT_FILTERING_B" "$REORDER" \
             "$ALLOW_REPLAY_REJECTS"; do
  if [[ "$value" != "0" && "$value" != "1" ]]; then
    echo "[nat-sim] filtering, reorder, and replay-policy flags must be 0 or 1" >&2
    exit 2
  fi
done
if ! [[ "$HARD_HARD_GATE_MAX_SKEW_MS" =~ ^[0-9]+$ ]] \
   || (( HARD_HARD_GATE_MAX_SKEW_MS > 1000 )); then
  echo "[nat-sim] HARD_HARD_GATE_MAX_SKEW_MS must be an integer in 0..1000" >&2
  exit 2
fi
if [[ "$ALLOW_REPLAY_REJECTS" == "1" && "$MODE" != "hard-hard" ]]; then
  echo "[nat-sim] ALLOW_REPLAY_REJECTS is restricted to the hard-hard experiment" >&2
  exit 2
fi
if ! [[ "$UNASSIGNED_EGRESS_LISTENERS" =~ ^[0-9]+$ ]] \
   || (( UNASSIGNED_EGRESS_LISTENERS > 32 )); then
  echo "[nat-sim] UNASSIGNED_EGRESS_LISTENERS must be an integer in 0..32" >&2
  exit 2
fi

if [[ -n "$NAT_SIM_ARTIFACT_DIR" ]]; then
  case "$NAT_SIM_ARTIFACT_DIR" in
    /*) ;;
    *)
      echo "[nat-sim] NAT_SIM_ARTIFACT_DIR must be an absolute path" >&2
      exit 2
      ;;
  esac
  if [[ -e "$NAT_SIM_ARTIFACT_DIR" ]]; then
    echo "[nat-sim] NAT_SIM_ARTIFACT_DIR already exists: $NAT_SIM_ARTIFACT_DIR" >&2
    exit 2
  fi
  BASE_DIR="$NAT_SIM_ARTIFACT_DIR"
  umask 077
  mkdir -p "$BASE_DIR"
else
  umask 077
  BASE_DIR=$(mktemp -d /tmp/p2wlan-natsim.XXXXXX)
fi
chmod 700 "$BASE_DIR"
PIDS=()
# Per-round sum of the two ends' relay-ready -> usable deltas (monotonic, ms).
DELTA_SUMS=()
# Per-round failure reason codes (first relay_unavailable_or_first_packet_expired
# reason_code seen on either node, if any).
FAILURE_CODES=()

# Strip ANSI color codes from a log line so structured fields match cleanly.
strip_ansi() {
  sed $'s/\x1b\\[[0-9;]*m//g'
}

# Extract the first t_ms (monotonic, ms since daemon start) of a timeline event
# from one node's log.  Each daemon computes its OWN delta; the harness only
# SUMS the two ends' deltas, never subtracts wall clocks across machines.
node_event_tms() {
  local log="$1" ev="$2"
  # The same event is intentionally logged twice: a subsystem DEBUG line and
  # a structured ConnectionTimeline INFO line.  The DEBUG line has no t_ms.
  # Do not use grep -m1 before extracting t_ms, or a perfectly valid timeline
  # event is reported as missing (this made Direct rounds fail closed with
  # first_usable_delta_missing even though both timestamps were present).
  strip_ansi < "$log" \
    | grep "event=\"${ev}\"" \
    | grep -oE 't_ms=[0-9]+' \
    | head -1 \
    | cut -d= -f2 || true
}

# Extract the real ingress path of the first production business evidence
# (relay:<endpoint> or direct), from first_real_business_ingress (never
# inferred from active_path or the stronger harness-only echo event).
node_first_usable_ingress() {
  local log="$1"
  local line
  line=$(strip_ansi < "$log" | grep -m1 'event="first_real_business_ingress"' || true)
  if [[ -n "$line" ]]; then
    local path
    path=$(printf '%s\n' "$line" | grep -oE 'path="[^"]+"' | tail -1 | cut -d= -f2 | tr -d '"' || true)
    if [[ "$path" == "relay" ]]; then
      local relay_id
      relay_id=$(printf '%s\n' "$line" | grep -oE 'relay_id=[^ ]+' | head -1 | cut -d= -f2 | sed -E 's/[",)]+$//' || true)
      printf 'relay:%s\n' "${relay_id:-unknown}"
    elif [[ "$path" == "direct" ]]; then
      printf 'direct\n'
    fi
    return 0
  fi
  # Backward-compatible fallback for a harness-only log that predates the
  # production timeline event. It is still never inferred from active_path.
  strip_ansi < "$log" | grep -m1 'event="first_usable_confirmed"' | grep -oE 'ingress=[^ ]+' | head -1 | cut -d= -f2 || true
}

# Extract the per-daemon monotonic relay-ready -> first production business
# delta. The subtraction is performed only on one daemon's own t_ms values;
# a missing baseline/evidence remains missing and is never converted to zero.
node_first_usable_delta_ms() {
  local log="$1"
  local first_ready first_business
  first_ready=$(node_event_tms "$log" relay_transport_ready_peer)
  first_business=$(node_event_tms "$log" first_real_business_ingress)
  if [[ "$first_ready" =~ ^[0-9]+$ && "$first_business" =~ ^[0-9]+$ ]]; then
    echo $((first_business - first_ready))
    return 0
  fi
  # Backward-compatible fallback for older harness logs.
  strip_ansi < "$log" | grep -m1 'event="first_usable_confirmed"' | grep -oE 'relay_ready_to_usable_ms=Some\([0-9]+\)' | head -1 | grep -oE '[0-9]+' || true
}

# First stable drop/cancel reason_code seen on a node's timeline (if any).
node_failure_code() {
  local log="$1"
  strip_ansi < "$log" | grep "relay_unavailable_or_first_packet_expired" | grep -oE 'reason_code=(Some\()?"[A-Za-z0-9_]+"\)?' | head -1 | sed -E 's/.*reason_code=(Some\()?"([A-Za-z0-9_]+)"\)?.*/\2/' || true
}

# A structured timeline event and its human-readable log line are both
# emitted for each confirmation.  Never count log lines as confirmations:
# failover evidence must be based on unique relay endpoints, otherwise the
# diagnostic itself can report a false second confirmation.
node_relay_confirmed_endpoints() {
  local log="$1"
  strip_ansi < "$log" \
    | grep 'event="relay_peer_confirmed"' \
    | grep -oE 'relay_endpoint=[^ ]+' \
    | cut -d= -f2 \
    | sed -E 's/[",)]+$//' \
    | sort -u || true
}

node_relay_confirmed_count() {
  local log="$1"
  node_relay_confirmed_endpoints "$log" | awk 'NF { count++ } END { print count + 0 }'
}

node_replacement_relay_endpoint() {
  local log="$1" active_endpoint="$2"
  node_relay_confirmed_endpoints "$log" \
    | grep -Fvx "$active_endpoint" \
    | head -1 || true
}

# Require post-action business ingress on the selected replacement endpoint.
# Other live relays must not satisfy this endpoint's acceptance check.
node_post_failover_relay_ingress() {
  local log="$1" start_line="$2" replacement_endpoint="$3"
  [[ -n "$replacement_endpoint" ]] || return 0
  tail -n +"$start_line" "$log" 2>/dev/null \
    | strip_ansi \
    | grep 'overlay_payload_verified' \
    | grep -oE 'ingress=relay:[^ ]+' \
    | cut -d= -f2 \
    | grep -Fx "relay:${replacement_endpoint}" \
    | head -1 || true
}

# Fetch a required JSON endpoint.  A failed request, an empty document, or an
# incomplete schema is an acceptance failure.  In particular, this function
# never writes `{}` as a substitute for missing status/metrics evidence.
fetch_required_json() {
  local url="$1" output="$2" kind="$3" token_file="${4:-}" max_time="${5:-5}"
  local curl_status=0 validation_error
  local round_remaining
  round_remaining=$(deadline_remaining_s)
  if (( round_remaining > 0 && max_time > round_remaining )); then
    max_time=$round_remaining
  elif (( round_remaining == 0 )); then
    max_time=1
  fi
  FETCH_REASON_CODE=""
  FETCH_HTTP_STATUS=000
  if [[ "$kind" == "status" && "$STATUS_FAILURE_INJECTION" == "1" ]]; then
    FETCH_REASON_CODE=status_http_500_injected
    FETCH_HTTP_STATUS=500
    echo "[nat-sim] FAIL reason_code=status_http_500_injected url=$url" >&2
    return 1
  fi
  if [[ "$kind" == "metrics" && "$METRICS_FAILURE_INJECTION" == "1" ]]; then
    FETCH_REASON_CODE=metrics_http_500_injected
    FETCH_HTTP_STATUS=500
    echo "[nat-sim] FAIL reason_code=metrics_http_500_injected url=$url" >&2
    return 1
  fi
  if [[ "$kind" == "status" ]]; then
    if [[ -z "$token_file" || ! -s "$token_file" ]]; then
      FETCH_REASON_CODE=status_auth_token_missing
      echo "[nat-sim] FAIL reason_code=status_auth_token_missing path=${token_file:-missing}" >&2
      return 1
    fi
    FETCH_HTTP_STATUS=$(DIAGNOSTICS_AUTH_TOKEN_FILE="$token_file" \
      p2wlan_diagnostics_curl -fsS --max-time "$max_time" -w '%{http_code}' \
      "$url" -o "$output" 2>/dev/null) || curl_status=$?
  else
    FETCH_HTTP_STATUS=$(curl -fsS --max-time "$max_time" -w '%{http_code}' \
      "$url" -o "$output" 2>/dev/null) || curl_status=$?
  fi
  if ! [[ "$FETCH_HTTP_STATUS" =~ ^[0-9]{3}$ ]]; then
    FETCH_HTTP_STATUS=000
  fi
  if [[ "$curl_status" -ne 0 ]]; then
    FETCH_REASON_CODE="${kind}_unavailable"
    echo "[nat-sim] FAIL reason_code=$FETCH_REASON_CODE http_status=$FETCH_HTTP_STATUS url=$url" >&2
    return 1
  fi
  if validation_error=$(python3 - "$output" "$kind" "$STATUS_SCHEMA_INJECTION" 2>&1 <<'PY'
import json
import sys

path, kind, schema_injection = sys.argv[1:]
try:
    with open(path, encoding="utf-8") as handle:
        value = json.load(handle)
except Exception as exc:
    raise SystemExit(f"{kind}_invalid_json: {exc}")
if not isinstance(value, dict) or not value:
    raise SystemExit(f"{kind}_empty_or_non_object")
if kind == "status":
    if schema_injection == "1":
        raise SystemExit("status_schema_injected")
    stats = value.get("stats")
    timeline = value.get("connection_timeline")
    if not isinstance(stats, dict) or not isinstance(timeline, dict):
        raise SystemExit("status_schema_incomplete")
    if not isinstance(stats.get("outbound_drops"), dict):
        raise SystemExit("status_schema_missing_outbound_drops")
    if not isinstance(stats.get("outbound_loss_events"), list):
        raise SystemExit("status_schema_missing_outbound_loss_events")
    if not isinstance(timeline.get("correlation_id"), str) or not timeline["correlation_id"]:
        raise SystemExit("status_schema_missing_correlation_id")
    if not isinstance(timeline.get("events"), list):
        raise SystemExit("status_schema_missing_timeline_events")
    summaries = timeline.get("first_usable_summaries", [])
    if not isinstance(summaries, list):
        raise SystemExit("status_schema_invalid_first_usable_summaries")
elif kind == "metrics":
    required = (
        "active_connections",
        "registered_peers",
        "forwarded_frames_total",
        "forward_errors_total",
    )
    for field in required:
        if not isinstance(value.get(field), (int, float)) or isinstance(value.get(field), bool):
            raise SystemExit(f"metrics_schema_missing_{field}")
    # Metrics are intentionally aggregate-only; source identifiers do not
    # belong on this unauthenticated diagnostic endpoint.
    if "auth_failure_sources" in value:
        raise SystemExit("metrics_schema_contains_source_identifiers")
PY
  ); then
    :
  else
    FETCH_REASON_CODE="${kind}_schema_invalid"
    echo "[nat-sim] FAIL reason_code=$FETCH_REASON_CODE detail=$validation_error file=$output" >&2
    return 1
  fi
}

# Persist a machine-readable baseline outcome alongside the status JSON. The
# record deliberately excludes the diagnostics token itself.
write_baseline_readiness() {
  local side="$1" pid="$2" token_file="$3" result="$4" reason="$5" http="$6" attempts="$7" path="$8"
  local alive=false token_present=false
  kill -0 "$pid" 2>/dev/null && alive=true
  [[ -s "$token_file" ]] && token_present=true
  python3 - "$side" "$pid" "$result" "$reason" "$http" "$attempts" "$alive" "$token_present" \
    "$ROUND_DIR/business-validation.started" "$path" <<'PY'
import json
import sys
from pathlib import Path

side, pid, result, reason, http, attempts, alive, token_present, marker, path = sys.argv[1:]
record = {
    "schema_version": 1,
    "stage": "baseline",
    "side": side,
    "state": "STATUS_READY" if result == "ready" else "TOKEN_READY",
    "target": "STATUS_READY",
    "result": result,
    "business_validation_started": Path(marker).is_file(),
    "pid": int(pid),
    "process_alive": alive == "true",
    "token_present": token_present == "true",
    "http_status": int(http) if http.isdigit() else 0,
    "attempts": int(attempts),
    "reason_code": reason or None,
}
output = Path(path)
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text(json.dumps(record, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY
}

write_process_exit_readiness() {
  local side="$1" pid="$2" token_file="$3" path="$4"
  local token_present=false
  [[ -s "$token_file" ]] && token_present=true
  python3 - "$side" "$pid" "$token_present" "$ROUND_DIR/business-validation.started" "$path" <<'PY'
import json
import sys
from pathlib import Path

side, pid, token_present, marker, path = sys.argv[1:]
record = {
    "schema_version": 1,
    "stage": "token",
    "side": side,
    "state": "RUNNING",
    "target": "process_alive",
    "result": "process_exited",
    "business_validation_started": Path(marker).is_file(),
    "pid": int(pid),
    "process_alive": False,
    "token_present": token_present == "true",
}
output = Path(path)
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text(json.dumps(record, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY
}

# Establish the per-daemon baseline before the topology wait begins. The
# baseline is a daemon-local (process id, revision, monotonic uptime) fence;
# it is not a wall-clock sample and is never reconstructed after the fact.
capture_baseline_status() {
  local url="$1" output="$2" token_file="$3" side="$4" pid="$5"
  local baseline_deadline attempts=0 last_reason=baseline_status_not_available
  local last_http=000 result timeout_s readiness_path="$ROUND_DIR/node-$side.baseline.readiness.json"
  baseline_deadline=$(stage_deadline 30)

  while (( SECONDS < baseline_deadline && SECONDS < ROUND_DEADLINE )); do
    if ! kill -0 "$pid" 2>/dev/null; then
      result=process_exited
      last_reason=daemon_process_exited
      write_baseline_readiness "$side" "$pid" "$token_file" "$result" "$last_reason" "$last_http" "$attempts" "$readiness_path"
      echo "[nat-sim] FAIL reason_code=daemon_process_exited side=$side pid=$pid stage=baseline record=$readiness_path" >&2
      return 1
    fi
    timeout_s=$((baseline_deadline - SECONDS))
    if (( timeout_s > ROUND_DEADLINE - SECONDS )); then
      timeout_s=$((ROUND_DEADLINE - SECONDS))
    fi
    if (( timeout_s > 5 )); then timeout_s=5; fi
    if (( timeout_s <= 0 )); then break; fi
    attempts=$((attempts + 1))
    if fetch_required_json "$url" "$output" status "$token_file" "$timeout_s"; then
      write_baseline_readiness "$side" "$pid" "$token_file" ready "" "$FETCH_HTTP_STATUS" "$attempts" "$readiness_path"
      echo "[nat-sim] baseline captured side=$side file=$output" >&2
      return 0
    fi
    last_reason=${FETCH_REASON_CODE:-baseline_status_not_available}
    last_http=${FETCH_HTTP_STATUS:-000}
    if [[ "$last_reason" == status_schema_invalid || "$last_reason" == status_http_500_injected ]]; then
      result=schema_invalid
      [[ "$last_reason" == status_http_500_injected ]] && result=http_failure
      write_baseline_readiness "$side" "$pid" "$token_file" "$result" "$last_reason" "$last_http" "$attempts" "$readiness_path"
      return 1
    fi
    if (( SECONDS < baseline_deadline && SECONDS < ROUND_DEADLINE )); then
      deadline_pause 0.25 "$baseline_deadline" || break
    fi
  done

  result=timeout
  if [[ "$last_reason" == status_schema_invalid ]]; then result=schema_invalid; fi
  if [[ "$last_reason" == status_unavailable || "$last_reason" == status_auth_token_missing ]]; then
    result=http_failure
  fi
  if ! kill -0 "$pid" 2>/dev/null; then
    result=process_exited
    last_reason=daemon_process_exited
  fi
  write_baseline_readiness "$side" "$pid" "$token_file" "$result" "$last_reason" "$last_http" "$attempts" "$readiness_path"
  echo "[nat-sim] FAIL reason_code=baseline_status_not_available side=$side file=$output stage=baseline record=$readiness_path" >&2
  return 1
}

# Bounded, poll-based readiness gate (DaemonReadyState): CREATED -> STARTING
# -> TOKEN_READY.  The daemon publishes its diagnostics session token
# atomically right after acquiring the instance lock, so a missing token
# means the process is still starting (or died) — never that status should be
# sampled anyway.  The wait is strictly bounded (30s), polls every 0.25s,
# fails fast on a dead process, and on failure writes a structured record
# (pid, liveness, token path, runtime dir listing, log tail) next to the
# other round artifacts so a startup race is diagnosable from the evidence.
wait_daemon_token_ready() {
  local side="$1" pid="$2" runtime_dir="$3" log="$4"
  local record="$ROUND_DIR/node-$side.readiness.json"
  local timeout_s
  timeout_s=$(work_remaining_s)
  if (( timeout_s > 30 )); then timeout_s=30; fi
  if (( timeout_s < 0 )); then timeout_s=0; fi
  echo "[nat-sim] node-$side ready state=STARTING pid=$pid" >&2
  if python3 "$ROOT_DIR/scripts/nat-sim/daemon_readiness.py" wait-token \
      --pid "$pid" \
      --side "$side" \
      --token-file "$runtime_dir/p2wlan-daemon.diag-auth" \
      --log "$log" \
      --runtime-dir "$runtime_dir" \
      --business-started "$ROUND_DIR/business-validation.started" \
      --timeout-s "$timeout_s" \
      --poll-s 0.25 \
      --output "$record"; then
    echo "[nat-sim] node-$side ready state=TOKEN_READY record=$record" >&2
    return 0
  fi
  local readiness_result=invalid
  if [[ -f "$record" ]]; then
    readiness_result=$(python3 - "$record" <<'PY'
import json
import sys
try:
    print(json.load(open(sys.argv[1], encoding="utf-8")).get("result", "invalid"))
except Exception:
    print("invalid")
PY
)
  fi
  local failure_code=daemon_readiness_timeout
  [[ "$readiness_result" == process_exited ]] && failure_code=daemon_process_exited
  round_fail "$failure_code" 1
  echo "[nat-sim] FAIL reason_code=$failure_code side=$side pid=$pid readiness_result=$readiness_result record=$record" >&2
  return 1
}

# Sample the authenticated status endpoint without writing credentials or a
# response body. Preserve timing and curl failure details in the protected
# round artifact, but never include the authorization header or token.
status_http_code() {
  local side="$1" url="$2" token_file="$3" process_pid="$4"
  local timeout_s="${5:-2}" connect_timeout_s="${6:-0.2}" header_file="$ROUND_DIR/.status-${1}-headers"
  local observer_pid=0 sampler_pid sampler_status
  if [[ -n "${_TCP_CONTEXT_DIR:-}" ]]; then
    if [[ "$side" == a ]]; then observer_pid=${_TCP_A_OBSERVER_PID:-0}
    else observer_pid=${_TCP_B_OBSERVER_PID:-0}; fi
  fi
  if [[ "$observer_pid" == 0 ]]; then
    python3 "$ROOT_DIR/scripts/nat-sim/status_http_sampler.py" "$side" "$url" "$token_file" \
      "$process_pid" "$timeout_s" "$connect_timeout_s" "$header_file" "$ROOT_DIR" "" 0
    return $?
  fi
  python3 "$ROOT_DIR/scripts/nat-sim/status_http_sampler.py" "$side" "$url" "$token_file" \
    "$process_pid" "$timeout_s" "$connect_timeout_s" "$header_file" "$ROOT_DIR" \
    "$_TCP_CONTEXT_DIR" "$observer_pid" &
  sampler_pid=$!
  # This function is the original background status Bash. Forward cancellation
  # to its actual direct child, which owns and joins curl and its observer.
  trap 'kill -TERM "$sampler_pid" 2>/dev/null || true; wait "$sampler_pid" 2>/dev/null || true; exit 143' TERM
  trap 'kill -TERM "$sampler_pid" 2>/dev/null || true; wait "$sampler_pid" 2>/dev/null || true; exit 130' INT
  if wait "$sampler_pid"; then sampler_status=0; else sampler_status=$?; fi
  trap - TERM INT
  return "$sampler_status"
}

record_relay_status_code() {
  local side="$1" code="$2" sample_file="$3"
  python3 - "$side" "$sample_file" "$ROUND_DIR/status-http-samples.log" <<'PY'
import json
import sys
from pathlib import Path

side, source, destination = sys.argv[1:]
try:
    record = json.loads(Path(source).read_text(encoding="utf-8"))
except (OSError, json.JSONDecodeError):
    record = {"side": side, "http_status": "000", "sample_record_error": "unreadable"}
record["side"] = side
with Path(destination).open("a", encoding="utf-8") as output:
    output.write(json.dumps(record, sort_keys=True) + "\n")
PY
  case "$side" in
    a)
      A_STATUS_SAMPLE_COUNT=$((A_STATUS_SAMPLE_COUNT + 1))
      if [[ "$code" == 200 ]]; then
        A_STATUS_SEEN_200=1
        A_STATUS_200_COUNT=$((A_STATUS_200_COUNT + 1))
      elif [[ "$code" != 000 || "$A_STATUS_SEEN_200" -eq 1 ]]; then
        A_STATUS_ALWAYS_200=0
      fi
      ;;
    b)
      B_STATUS_SAMPLE_COUNT=$((B_STATUS_SAMPLE_COUNT + 1))
      if [[ "$code" == 200 ]]; then
        B_STATUS_SEEN_200=1
        B_STATUS_200_COUNT=$((B_STATUS_200_COUNT + 1))
      elif [[ "$code" != 000 || "$B_STATUS_SEEN_200" -eq 1 ]]; then
        B_STATUS_ALWAYS_200=0
      fi
      ;;
  esac
}

# Sample both daemons concurrently so observability cannot lengthen the
# topology deadline by one client timeout per endpoint. Hidden scratch files
# carry the two subshell results back to this shell; only the final bounded
# code/timestamp stream is retained as acceptance evidence.
# This classifies a failed gate only; it cannot change any acceptance flag.
normal_round_failure_reason() {
  if [[ "${ATTEMPTS_OK:-0}" -ne 1 ]]; then echo hard_hard_attempt_missing
  elif [[ "${overlay_ok:-0}" -ne 1 ]]; then echo overlay_verification_failed
  elif [[ "${A_TASKS_OK:-0}" -ne 1 || "${B_TASKS_OK:-0}" -ne 1 ]]; then echo critical_tasks_unhealthy
  elif [[ "${REPLAY_POLICY_OK:-0}" -ne 1 ]]; then echo replay_policy_unsatisfied
  elif [[ "${A_STATUS_ALWAYS_200:-0}" -ne 1 || "${B_STATUS_ALWAYS_200:-0}" -ne 1 ]]; then echo status_http_failure
  elif [[ "${STATUS_SCHEMA_OK:-0}" -ne 1 ]]; then echo status_schema_invalid
  elif [[ "${METRICS_SCHEMA_OK:-0}" -ne 1 ]]; then echo metrics_schema_invalid
  elif [[ "${OBSERVATION_OK:-0}" -ne 1 ]]; then echo observation_window_incomplete
  elif [[ -n "${EVIDENCE_REASON:-}" && "$EVIDENCE_REASON" != none ]]; then echo "$EVIDENCE_REASON"
  elif [[ "${MODE:-normal}" == normal ]]; then echo normal_business_gate_failed
  else echo hard_hard_experiment_invalid
  fi
}

sample_relay_status_pair() {
  local a_url="$1" a_token_file="$2" a_process_pid="$3"
  local b_url="$4" b_token_file="$5" b_process_pid="$6"
  local timeout_s connect_timeout_s=0.2
  timeout_s=$(deadline_curl_timeout)
  # Hard<->Hard can briefly saturate this shared local runner with the
  # bounded multi-socket sweep. Give its diagnostics listener one second to
  # accept the connection, while retaining the same fixed round deadline and
  # the all-samples-must-be-200 verdict. Other modes keep their calibrated
  # 200ms probe unchanged.
  if [[ "$MODE" == "hard-hard" ]]; then
    connect_timeout_s=1
  fi
  local a_code_file="$ROUND_DIR/.status-a-code.json"
  local b_code_file="$ROUND_DIR/.status-b-code.json"
  local a_pid b_pid a_code b_code a_status b_status

  owned_tcp_select_pair "$a_process_pid" "$b_process_pid" "$DIAG_A_PORT" "$DIAG_B_PORT"
  status_http_code a "$a_url" "$a_token_file" "$a_process_pid" \
    "$timeout_s" "$connect_timeout_s" >"$a_code_file" &
  a_pid=$!
  if [[ -n "${_TCP_CONTEXT_DIR:-}" ]]; then round_register_process tcp-status-a "$a_pid"; fi
  status_http_code b "$b_url" "$b_token_file" "$b_process_pid" \
    "$timeout_s" "$connect_timeout_s" >"$b_code_file" &
  b_pid=$!
  if [[ -n "${_TCP_CONTEXT_DIR:-}" ]]; then round_register_process tcp-status-b "$b_pid"; fi
  if wait "$a_pid"; then a_status=0; else a_status=$?; fi
  round_record_wait "$a_pid" "$a_status"
  if wait "$b_pid"; then b_status=0; else b_status=$?; fi
  round_record_wait "$b_pid" "$b_status"
  owned_tcp_join_pair
  (( a_status == 0 )) || return "$a_status"
  (( b_status == 0 )) || return "$b_status"
  a_code=$(python3 - "$a_code_file" <<'PY'
import json, sys
try: print(json.load(open(sys.argv[1], encoding="utf-8")).get("http_status", "000"))
except Exception: print("000")
PY
)
  b_code=$(python3 - "$b_code_file" <<'PY'
import json, sys
try: print(json.load(open(sys.argv[1], encoding="utf-8")).get("http_status", "000"))
except Exception: print("000")
PY
)

  record_relay_status_code a "${a_code:-000}" "$a_code_file"
  record_relay_status_code b "${b_code:-000}" "$b_code_file"
  rm -f "$a_code_file" "$b_code_file"
}

# The Relay confirmation barrier needs the full authenticated JSON snapshots,
# not only HTTP codes. Fetch both sides concurrently so a busy shared runner
# cannot charge two independent diagnostics timeouts against one topology
# deadline. The two subshells persist only result metadata; tokens never leave
# their existing files and every JSON snapshot still goes through the same
# fail-closed schema validation as a serial fetch.
fetch_relay_barrier_status_pair() {
  local request_timeout="$1" fixed_stage_end_ms="$2" fixed_round_end_ms="$3" fixed_work_end_ms="$4"
  local a_meta="$ROUND_DIR/.barrier-a-fetch"
  local b_meta="$ROUND_DIR/.barrier-b-fetch"
  local a_pid b_pid a_ok a_http a_reason b_ok b_http b_reason a_status b_status
  local launch_round_remaining http_declarations pair_sequence a_role b_role previous_state
  _round_context || return 1
  if (( ${#_ROUND_OWNER_PID[@]} + 2 > 128 )); then
    round_fail http_owner_capacity_exceeded 1
    return 1
  fi
  launch_round_remaining=$(deadline_remaining_s)
  if ! [[ "$launch_round_remaining" =~ ^[1-9][0-9]*$ ]]; then
    round_fail http_request_deadline_exhausted 1
    return 1
  fi
  http_declarations=$(declare -f fetch_required_json deadline_remaining_s \
    p2wlan_diagnostics_curl p2wlan_read_diagnostics_token) || {
    round_fail http_request_declarations_missing 1
    return 1
  }
  if (( ${#http_declarations} > 65536 )); then
    round_fail http_request_declarations_oversize 1
    return 1
  fi
  _ROUND_HTTP_PAIR_SEQUENCE=$((_ROUND_HTTP_PAIR_SEQUENCE + 1))
  pair_sequence=$_ROUND_HTTP_PAIR_SEQUENCE
  a_role="http-barrier-$pair_sequence-a"; b_role="http-barrier-$pair_sequence-b"
  # Defer a signal through each spawn/register transaction. Both original $!
  # identities enter the ledger before a pending signal can leave this frame.
  previous_state=$_ROUND_STATE
  _ROUND_STATE=initializing
  (
    round_http_exec_request "$a_role" "$pair_sequence" a "$request_timeout" \
      "$fixed_stage_end_ms" "$fixed_round_end_ms" "$fixed_work_end_ms" "$launch_round_remaining" \
      "$http_declarations" "http://127.0.0.1:$DIAG_A_PORT/status" \
      "$ROUND_DIR/node-a.barrier.status.json" "$NODE_A_RUNTIME/p2wlan-daemon.diag-auth" "$a_meta"
  ) &
  a_pid=$!
  round_register_process "$a_role" "$a_pid" || {
    _ROUND_STATE=$previous_state
    round_fail http_owner_registration_failed 1
    return 1
  }
  (
    round_http_exec_request "$b_role" "$pair_sequence" b "$request_timeout" \
      "$fixed_stage_end_ms" "$fixed_round_end_ms" "$fixed_work_end_ms" "$launch_round_remaining" \
      "$http_declarations" "http://127.0.0.1:$DIAG_B_PORT/status" \
      "$ROUND_DIR/node-b.barrier.status.json" "$NODE_B_RUNTIME/p2wlan-daemon.diag-auth" "$b_meta"
  ) &
  b_pid=$!
  round_register_process "$b_role" "$b_pid" || {
    _ROUND_STATE=$previous_state
    round_fail http_owner_registration_failed 1
    return 1
  }
  _ROUND_STATE=$previous_state
  if (( ${_ROUND_SIGNAL_EXIT:-0} != 0 )); then exit "$_ROUND_SIGNAL_EXIT"; fi

  if wait "$a_pid"; then a_status=0; else a_status=$?; fi
  round_record_wait "$a_pid" "$a_status"
  if wait "$b_pid"; then b_status=0; else b_status=$?; fi
  round_record_wait "$b_pid" "$b_status"
  (( a_status == 0 )) || return "$a_status"
  (( b_status == 0 )) || return "$b_status"

  {
    IFS= read -r a_ok || a_ok=0
    IFS= read -r a_http || a_http=000
    IFS= read -r a_reason || a_reason=""
  } <"$a_meta"
  {
    IFS= read -r b_ok || b_ok=0
    IFS= read -r b_http || b_http=000
    IFS= read -r b_reason || b_reason=""
  } <"$b_meta"
  rm -f "$a_meta" "$b_meta"

  BARRIER_FETCH_A_OK=${a_ok:-0}
  BARRIER_FETCH_A_HTTP=${a_http:-000}
  BARRIER_FETCH_A_REASON=${a_reason:-}
  BARRIER_FETCH_B_OK=${b_ok:-0}
  BARRIER_FETCH_B_HTTP=${b_http:-000}
  BARRIER_FETCH_B_REASON=${b_reason:-}
}

# A topology run introduces no one-shot Relay owner tasks. Every supervised
# critical task present in the final status must still be running, unfinished,
# and error-free; this turns a silent task exit into a Relay acceptance failure.
node_task_health_ok() {
  python3 - "$1" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        status = json.load(handle)
    health = status["health"]
    tasks = health["critical_tasks"]
    critical = [task for task in tasks if task.get("critical") is True]
    ok = bool(critical) and all(
        task.get("running") is True
        and task.get("finished") is False
        and task.get("error") is None
        for task in critical
    )
except Exception:
    ok = False
print(1 if ok else 0)
PY
}

write_barrier_readiness() {
  local result="$1" a_confirmed="$2" b_confirmed="$3" a_alive="$4" b_alive="$5"
  local a_http="$6" b_http="$7" a_tasks="$8" b_tasks="$9" reason="${10}"
  local path="$ROUND_DIR/relay-barrier.readiness.json"
  python3 - "$result" "$NODE_A_PID" "$NODE_B_PID" "$a_confirmed" "$b_confirmed" "$a_alive" "$b_alive" \
    "$a_http" "$b_http" "$a_tasks" "$b_tasks" "$reason" \
    "$ROUND_DIR/business-validation.started" "$path" <<'PY'
import json
import sys
from pathlib import Path

result, pid_a, pid_b, a_confirmed, b_confirmed, a_alive, b_alive, a_http, b_http, a_tasks, b_tasks, reason, marker, path = sys.argv[1:]
record = {
    "schema_version": 1,
    "stage": "barrier",
    "state": "RUNNING" if result == "ready" else "STATUS_READY",
    "target": "RUNNING" if result == "ready" else "STATUS_READY",
    "result": result,
    "business_validation_started": Path(marker).is_file(),
    "pid_a": int(pid_a),
    "pid_b": int(pid_b),
    "process_alive_a": a_alive == "true",
    "process_alive_b": b_alive == "true",
    "relay_peer_confirmed_a": a_confirmed == "true",
    "relay_peer_confirmed_b": b_confirmed == "true",
    "http_status_a": int(a_http) if a_http.isdigit() else 0,
    "http_status_b": int(b_http) if b_http.isdigit() else 0,
    "task_health_a": a_tasks == "true",
    "task_health_b": b_tasks == "true",
    "reason_code": reason or None,
}
output = Path(path)
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text(json.dumps(record, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY
}

wait_for_relay_confirmation_barrier() {
  local deadline="$1" a_http=000 b_http=000 a_alive=false b_alive=false
  local a_confirmed=false b_confirmed=false a_tasks=false b_tasks=false
  local result=barrier_timeout reason=relay_peer_confirmation_timeout
  local request_timeout stage_end_ms round_end_ms work_end_ms input_end_ms now remaining observed_seconds
  # Production deadlines use the original fixed clock tuple. All-unset callers
  # retain the existing conservative conversion without renewing its window.
  _round_context || return 1
  now=$(_round_now) || return 1
  observed_seconds=$SECONDS
  _round_capture_window "$now" "$observed_seconds" || return 1
  if _round_clock_origin_present; then
    stage_end_ms=$(_round_project_deadline_ms "$deadline") || return 1
    work_end_ms=$(_round_project_deadline_ms "$WORK_DEADLINE") || return 1
  else
    [[ "$deadline" =~ ^(0|[1-9][0-9]{0,9})$ &&
       "$WORK_DEADLINE" =~ ^(0|[1-9][0-9]{0,9})$ ]] || return 1
    remaining=$((deadline - observed_seconds - 1)); (( remaining >= 0 )) || remaining=0
    stage_end_ms=$((now + remaining * 1000))
    remaining=$((WORK_DEADLINE - observed_seconds - 1)); (( remaining >= 0 )) || remaining=0
    work_end_ms=$((now + remaining * 1000))
  fi
  round_end_ms=$_ROUND_CAPTURE_END_MS
  input_end_ms=$stage_end_ms
  (( round_end_ms < input_end_ms )) && input_end_ms=$round_end_ms
  (( work_end_ms < input_end_ms )) && input_end_ms=$work_end_ms
  while (( SECONDS < deadline && now < input_end_ms )); do
    now=$(_round_now) || return 1
    [[ "$now" =~ ^[1-9][0-9]{0,14}$ ]] || return 1
    (( now < input_end_ms )) || break
    if kill -0 "$NODE_A_PID" 2>/dev/null; then a_alive=true; else a_alive=false; fi
    if kill -0 "$NODE_B_PID" 2>/dev/null; then b_alive=true; else b_alive=false; fi
    if [[ "$a_alive" != true || "$b_alive" != true ]]; then
      result=process_exited
      reason=daemon_process_exited
      break
    fi

    request_timeout=$((deadline - SECONDS))
    if (( request_timeout > ROUND_DEADLINE - SECONDS )); then
      request_timeout=$((ROUND_DEADLINE - SECONDS))
    fi
    if (( request_timeout > 5 )); then request_timeout=5; fi
    if (( request_timeout < 1 )); then request_timeout=1; fi

    fetch_relay_barrier_status_pair "$request_timeout" "$stage_end_ms" "$round_end_ms" "$work_end_ms"
    a_http=${BARRIER_FETCH_A_HTTP:-000}
    b_http=${BARRIER_FETCH_B_HTTP:-000}

    if [[ "${BARRIER_FETCH_A_OK:-0}" != 1 ]]; then
      result=http_failure
      reason=${BARRIER_FETCH_A_REASON:-status_unavailable}
      [[ "$reason" == status_schema_invalid ]] && result=schema_invalid
      break
    fi
    if [[ "$(node_task_health_ok "$ROUND_DIR/node-a.barrier.status.json")" == 1 ]]; then
      a_tasks=true
    else
      result=task_failed
      reason=critical_tasks_unhealthy
      break
    fi

    if [[ "${BARRIER_FETCH_B_OK:-0}" != 1 ]]; then
      result=http_failure
      reason=${BARRIER_FETCH_B_REASON:-status_unavailable}
      [[ "$reason" == status_schema_invalid ]] && result=schema_invalid
      break
    fi
    if [[ "$(node_task_health_ok "$ROUND_DIR/node-b.barrier.status.json")" == 1 ]]; then
      b_tasks=true
    else
      result=task_failed
      reason=critical_tasks_unhealthy
      break
    fi

    grep -q 'event="relay_peer_confirmed"' "$ROUND_DIR/node-a.log" 2>/dev/null && a_confirmed=true
    grep -q 'event="relay_peer_confirmed"' "$ROUND_DIR/node-b.log" 2>/dev/null && b_confirmed=true
    if (( SECONDS >= deadline )); then
      result=barrier_timeout
      reason=relay_peer_confirmation_timeout
      break
    fi
    if [[ "$a_confirmed" == true && "$b_confirmed" == true ]]; then
      result=ready
      reason=""
      break
    fi
    deadline_pause 0.25 "$deadline" || break
  done

  if kill -0 "$NODE_A_PID" 2>/dev/null; then a_alive=true; else a_alive=false; fi
  if kill -0 "$NODE_B_PID" 2>/dev/null; then b_alive=true; else b_alive=false; fi
  if [[ "$a_alive" != true || "$b_alive" != true ]]; then
    result=process_exited
    reason=daemon_process_exited
  fi
  write_barrier_readiness "$result" "$a_confirmed" "$b_confirmed" "$a_alive" "$b_alive" \
    "$a_http" "$b_http" "$a_tasks" "$b_tasks" "$reason"
  BARRIER_RESULT="$result"
  BARRIER_REASON="$reason"
  BARRIER_A_CONFIRMED="$a_confirmed"
  BARRIER_B_CONFIRMED="$b_confirmed"
  BARRIER_A_HTTP="$a_http"
  BARRIER_B_HTTP="$b_http"
}

source "$ROOT_DIR/scripts/nat-sim/round_cleanup.sh"
round_install_traps

# The original normal teardown phases run once inside the common transaction.
# Earlier callers do not enter these business-tail phases.
round_finish_normal_tail() {
  (( _ROUND_NORMAL_TAIL_ENTERED == 0 )) || return 0
  _ROUND_NORMAL_TAIL_ENTERED=1
  local now drain_timeout_ms
  if [[ -n "${HARD_HARD_WATCHER_PID:-}" ]]; then
    if stop_pid_group_bounded "$HARD_HARD_WATCHER_PID"; then :; else round_fail cleanup_incomplete 1; fi
  fi
  if stop_pid_group_bounded "$NODE_A_PID" "$NODE_B_PID"; then :; else round_fail cleanup_incomplete 1; fi
  if [[ "$EGRESS_CAPTURE" == shim ]]; then
    drain_timeout_ms=0
    if now=$(_round_now); then
      drain_timeout_ms=$((_ROUND_CAPTURE_END_MS - now))
      if (( _ROUND_RESOURCE_END_MS - now < drain_timeout_ms )); then
        drain_timeout_ms=$((_ROUND_RESOURCE_END_MS - now))
      fi
      (( drain_timeout_ms <= 2000 )) || drain_timeout_ms=2000
    fi
    if (( drain_timeout_ms > 0 )) && round_run_live_phase drain \
        python3 "$ROOT_DIR/scripts/nat-sim/udp_egress.py" --drain "$ROUND_DIR" \
        --drain-timeout-ms "$drain_timeout_ms"; then
      :
    else
      echo "[nat-sim] ROUND $round: FAIL reason_code=egress_capture_drain_incomplete" >&2
      round_fail egress_capture_drain_incomplete 1
    fi
  fi
  if stop_pid_group_bounded "$SERVER_PID" "$NAT_PID" "${RELAY_PIDS[@]}"; then :; else round_fail cleanup_incomplete 1; fi
  if [[ "$EGRESS_CAPTURE" == shim ]]; then
    if ! STRICT_FILTERING_A="$STRICT_FILTERING_A" STRICT_FILTERING_B="$STRICT_FILTERING_B" \
      CONSUME_A="$CONSUME_A" CONSUME_B="$CONSUME_B" SWEEP_NOISE_EVERY="$SWEEP_NOISE_EVERY" \
      SWEEP_NOISE_COUNT="$SWEEP_NOISE_COUNT" SWEEP_NOISE_LIMIT="$SWEEP_NOISE_LIMIT" \
      BACKGROUND_DEVICES="$BACKGROUND_DEVICES" BACKGROUND_FLOWS="$BACKGROUND_FLOWS" \
      BACKGROUND_INTERVAL_MS="$BACKGROUND_INTERVAL_MS" \
      BACKGROUND_DURATION_MS="$BACKGROUND_DURATION_MS" NETWORK_PROFILE="$NETWORK_PROFILE" \
      round_run_collector mapping python3 "$ROOT_DIR/scripts/nat-sim/mapping_evidence.py" "$ROUND_DIR"; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=mapping_evidence_invalid" >&2
      round_fail mapping_evidence_invalid 1
    fi
  fi
  if [[ "$MODE" == normal ]]; then
    CONTINUITY_ARGS=(verify "$ROUND_DIR")
    if [[ -n "$NETWORK_PROFILE" ]]; then CONTINUITY_ARGS+=(--network-profile "$NETWORK_PROFILE"); fi
    if [[ "$NORMAL_REQUIRE_DIRECT_BEFORE_FAULT" == 1 ]]; then CONTINUITY_ARGS+=(--require-direct-before-fault); fi
    if ! round_run_collector continuity python3 "$ROOT_DIR/scripts/nat-sim/continuity_evidence.py" "${CONTINUITY_ARGS[@]}"; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=continuity_evidence_invalid" >&2
      round_fail continuity_evidence_invalid 1
    fi
  fi
  return 0
}

echo "[nat-sim] mode=$MODE isolated network id: $NETWORK_ID"
echo "[nat-sim] exact_head_sha=${NAT_TOPOLOGY_HEAD_SHA:-unknown} replica=${NAT_TOPOLOGY_REPLICA:-1}"
echo "[nat-sim] reserved control port base: $PORT"
echo "[nat-sim] traversal flags: strict_filtering_a=$STRICT_FILTERING_A strict_filtering_b=$STRICT_FILTERING_B mapping_a=$MAPPING_MODE_A mapping_b=$MAPPING_MODE_B delay_a_ms=$DELAY_A_MS delay_b_ms=$DELAY_B_MS stun_delay_a_ms=$STUN_DELAY_A_MS stun_delay_b_ms=$STUN_DELAY_B_MS signal_delay_a_ms=$SIGNAL_DELAY_A_MS signal_delay_b_ms=$SIGNAL_DELAY_B_MS prepare_delay_a_ms=$PREPARE_DELAY_A_MS prepare_delay_b_ms=$PREPARE_DELAY_B_MS duplicate_rate=$DUPLICATE_RATE unassigned_egress_listeners=$UNASSIGNED_EGRESS_LISTENERS fresh_mapping=$FRESH_MAPPING_PUNCH predicted_candidates=$PREDICTED_CANDIDATES birthday=$BIRTHDAY_PROBING socket_pool=${SOCKET_POOL:-default}"
python3 "$ROOT_DIR/scripts/nat-sim/launch_identity.py" source \
  --repository "$ROOT_DIR" --output "$BASE_DIR/source-at-build.json"
if [[ -n "${NAT_SIM_REUSE_ARTIFACT_SET:-}" ]]; then
  SNAPSHOT_ARGS=(prepare --base-dir "$BASE_DIR" --repository "$ROOT_DIR"
    --source-file "$BASE_DIR/source-at-build.json"
    --reuse-artifact-set "$NAT_SIM_REUSE_ARTIFACT_SET"
    --require-component daemon --require-component control --require-component relay)
  if [[ "$EGRESS_CAPTURE" == shim ]]; then SNAPSHOT_ARGS+=(--require-component udp-shim); fi
  python3 "$ROOT_DIR/scripts/nat-sim/launch_identity.py" "${SNAPSHOT_ARGS[@]}"
else
  if [[ "$EGRESS_CAPTURE" == shim ]]; then
    python3 "$ROOT_DIR/scripts/nat-sim/udp_egress.py" --build "$BASE_DIR/udp-egress-shim.so"
  fi
  echo "[nat-sim] building control server, relay and daemon..."
  (
    cd "$ROOT_DIR/server"
    go build -o "$BASE_DIR/control-server" .
    go build -o "$BASE_DIR/relay-server" ./relay
  )
  cargo build -p p2wlan-daemon --manifest-path "$ROOT_DIR/client/daemon/Cargo.toml" >/dev/null
  DAEMON_TARGET_DIR=$(cargo metadata --no-deps --format-version 1 --manifest-path "$ROOT_DIR/client/daemon/Cargo.toml" | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')
  SNAPSHOT_ARGS=(prepare --base-dir "$BASE_DIR" --repository "$ROOT_DIR" \
    --source-file "$BASE_DIR/source-at-build.json" \
    --daemon "$DAEMON_TARGET_DIR/debug/p2wlan-daemon" \
    --control "$BASE_DIR/control-server" --relay "$BASE_DIR/relay-server")
  if [[ "$EGRESS_CAPTURE" == shim ]]; then SNAPSHOT_ARGS+=(--udp-shim "$BASE_DIR/udp-egress-shim.so"); fi
  python3 "$ROOT_DIR/scripts/nat-sim/launch_identity.py" "${SNAPSHOT_ARGS[@]}"
fi
ARTIFACT_SET="$BASE_DIR/artifact-set.json"
if [[ "$NAT_SIM_TCP_OBSERVER" == 1 ]]; then
  TCP_IMAGE_ARGS=(prepare --base "$BASE_DIR")
  if [[ -n "${NAT_SIM_REUSE_TCP_OBSERVER:-}" ]]; then TCP_IMAGE_ARGS+=(--reuse "$NAT_SIM_REUSE_TCP_OBSERVER"); fi
  if ! python3 "$ROOT_DIR/scripts/nat-sim/owned_tcp_manifest.py" "${TCP_IMAGE_ARGS[@]}"; then
    echo "[nat-sim] owned_tcp_unavailable:image_preparation_failed" >&2
  fi
fi
if [[ "$NAT_SIM_BUILD_ONLY" == 1 ]]; then
  echo "[nat-sim] BUILD ONLY: retained source-verified artifacts; no daemon round executed"
  exit 0
fi
DAEMON_IDENTITY_ENV=(
  --env-key P2WLAN_DISABLE_TUN --env-key P2WLAN_TEST_RUN_ID \
  --env-key P2WLAN_EXPERIMENT_BASELINE_SHA --env-key P2WLAN_EXPERIMENT_VARIANT \
  --env-key P2WLAN_EXPERIMENT_SCENARIO --env-key P2WLAN_EXPERIMENT_SEED \
  --env-key P2WLAN_EXPERIMENT_SIGNAL_DELAY_MS --env-key P2WLAN_A0_SIGNAL_TRACE \
  --env-key RUST_LOG --env-key LD_PRELOAD --env-key DYLD_INSERT_LIBRARIES \
  --env-key P2WLAN_NAT_SIM_GATEWAY_PORT --env-key P2WLAN_NAT_SIM_EGRESS_STATS
)

# One relay keypair for the whole run (tickets are per-device). The helper
# uses only Go's standard library, so the harness does not depend on Python
# cryptography packages being installed on the test host.
read -r RELAY_SEED RELAY_PUB < <(go run "$ROOT_DIR/scripts/relay_keygen.go")

overall=0
round_num=0
# TCP services do not consume simulated UDP mappings. Start their existing
# owners while STUN initializes in the ordinary single-relay listener mode.
# Each helper runs in the round's owning shell and registers the real $! PID.
round_start_relays() {
  KEYRING_JSON="{\"relay-sim\":\"$RELAY_PUB\"}"
  RELAY_PIDS=()
  RELAY_ENDPOINTS=""
  if [[ "$RELAY_COUNT" -lt 1 ]]; then RELAY_COUNT=1; fi
  for relay_idx in $(seq 1 "$RELAY_COUNT"); do
    R_PORT=$((RELAY_PORT + relay_idx - 1))
    R_METRICS=$((RELAY_METRICS_PORT + relay_idx - 1))
    R_AUDIENCE="relay-sim"
    R_REGION="local"
    if [[ "$relay_idx" -gt 1 ]]; then
      R_AUDIENCE="relay-sim-$relay_idx"
    fi
    RELAY_AUDIENCE="$R_AUDIENCE" RELAY_REGION="$R_REGION" \
      python3 "$ROOT_DIR/scripts/nat-sim/launch_identity.py" exec \
      --artifact-set "$ARTIFACT_SET" --component relay --role "relay-$relay_idx" \
      --record "$ROUND_DIR/launches/relay-$relay_idx.json" \
      --env-key RELAY_AUDIENCE --env-key RELAY_REGION -- \
      -bind "127.0.0.1:$R_PORT" \
      -ticket-keyring "$KEYRING_JSON" -require-auth -allow-insecure-plaintext \
      -metrics-bind "127.0.0.1:$R_METRICS" \
      -forward-delay "${RELAY_DELAY_MS}ms" \
      >"$ROUND_DIR/relay-$relay_idx.log" 2>&1 &
    RELAY_PIDS+=($!)
    round_register_process "relay-$relay_idx" "${RELAY_PIDS[$((relay_idx - 1))]}"
    if [[ -n "$RELAY_ENDPOINTS" ]]; then RELAY_ENDPOINTS="$RELAY_ENDPOINTS,"; fi
    RELAY_ENDPOINTS="${RELAY_ENDPOINTS}{\"region\":\"$R_REGION\",\"audience\":\"$R_AUDIENCE\",\"endpoint\":\"tcp://127.0.0.1:$R_PORT\"}"
  done
  RELAY_PID="${RELAY_PIDS[0]}"
}

round_start_control() {
  export PORT DB_PATH="$ROUND_DIR/control.db" JWT_SECRET=smoke \
    P2WLAN_A0_SIGNAL_TRACE \
    RELAY_TICKET_SIGNER_JSON="{\"active\":{\"kid\":\"relay-sim\",\"private_key\":\"$RELAY_SEED\"}}" \
    RELAY_CATALOG_JSON="[$RELAY_ENDPOINTS]"
  python3 "$ROOT_DIR/scripts/nat-sim/launch_identity.py" exec \
    --artifact-set "$ARTIFACT_SET" --component control --role control \
    --record "$ROUND_DIR/launches/control.json" \
    --env-key PORT --env-key DB_PATH --env-key JWT_SECRET --env-key P2WLAN_A0_SIGNAL_TRACE \
    --env-key RELAY_TICKET_SIGNER_JSON --env-key RELAY_CATALOG_JSON -- \
    >"$ROUND_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  round_register_process control "$SERVER_PID"
}

TCP_STARTUP_OVERLAP_ELIGIBLE=0
if [[ "$MODE" == direct && "$RELAY_COUNT" == 1 && "$EGRESS_CAPTURE" == listeners ]]; then
  TCP_STARTUP_OVERLAP_ELIGIBLE=1
fi

for round in $(seq 1 "$ROUNDS"); do
  round_num=$round
  ROUND_DEADLINE=$((SECONDS + ROUND_TIMEOUT_S))
  WORK_DEADLINE=$((ROUND_DEADLINE - FINALIZE_BUDGET_S))
  if (( WORK_DEADLINE < SECONDS )); then WORK_DEADLINE=$SECONDS; fi
  # Observe monotonic floor and Unix ceil at original budget creation.
  # A crossed parent shell second only tightens this fixed projection.
  ROUND_CLOCK_ORIGIN_SAMPLE=$(python3 "$ROOT_DIR/scripts/nat-sim/monotonic_clock.py" origin)
  read -r ROUND_CLOCK_ORIGIN_MONOTONIC_MS ROUND_CLOCK_ORIGIN_UNIX_S ROUND_CLOCK_ORIGIN_UNIX_MS ROUND_CLOCK_ORIGIN_EXTRA <<< "$ROUND_CLOCK_ORIGIN_SAMPLE"
  [[ -z "$ROUND_CLOCK_ORIGIN_EXTRA" ]] || exit 1
  ROUND_CLOCK_ORIGIN_SECONDS=$SECONDS
  ROUND_DIR="$BASE_DIR/round-$round"
  reset_baseline_pair
  NODE_A_RUNTIME="$ROUND_DIR/node-a-runtime"
  NODE_B_RUNTIME="$ROUND_DIR/node-b-runtime"
  mkdir -p "$ROUND_DIR" "$NODE_A_RUNTIME" "$NODE_B_RUNTIME" "$ROUND_DIR/launches"
  NAT_SEED=$((NAT_SEED_BASE + round))
  ROUND_RUN_ID="${NAT_SIM_RUN_ID}-round-${round}"
  round_init business

  echo "[nat-sim] round $round: starting NAT simulator (mode=$MODE step_a=$STEP_A step_b=$STEP_B consume_a=$CONSUME_A consume_b=$CONSUME_B loss=$LOSS reorder=$REORDER strict_filtering_a=$STRICT_FILTERING_A strict_filtering_b=$STRICT_FILTERING_B mapping_a=$MAPPING_MODE_A mapping_b=$MAPPING_MODE_B delay_a_ms=$DELAY_A_MS delay_b_ms=$DELAY_B_MS stun_delay_a_ms=$STUN_DELAY_A_MS stun_delay_b_ms=$STUN_DELAY_B_MS duplicate_rate=$DUPLICATE_RATE seed=$NAT_SEED round_timeout_s=$ROUND_TIMEOUT_S)"
  REORDER_FLAG=""
  if [[ "$REORDER" == "1" ]]; then REORDER_FLAG="--reorder"; fi
  STRICT_FILTERING_FLAG=""
  if [[ "$STRICT_FILTERING" == "1" ]]; then STRICT_FILTERING_FLAG="--strict-filtering"; fi
  NAT_FEATURE_FLAGS=(
    --egress-capture "$EGRESS_CAPTURE"
    --background-devices "$BACKGROUND_DEVICES"
    --background-flows "$BACKGROUND_FLOWS"
    --background-interval-ms "$BACKGROUND_INTERVAL_MS"
    --background-duration-ms "$BACKGROUND_DURATION_MS"
    --sweep-noise-every "$SWEEP_NOISE_EVERY"
    --sweep-noise-count "$SWEEP_NOISE_COUNT"
    --sweep-noise-limit "$SWEEP_NOISE_LIMIT"
    --mapping-mode-a "$MAPPING_MODE_A" --mapping-mode-b "$MAPPING_MODE_B"
    --delay-a-ms "$DELAY_A_MS" --delay-b-ms "$DELAY_B_MS"
    --stun-delay-a-ms "$STUN_DELAY_A_MS" --stun-delay-b-ms "$STUN_DELAY_B_MS"
    --duplicate-rate "$DUPLICATE_RATE"
    --unassigned-egress-listeners "$UNASSIGNED_EGRESS_LISTENERS"
  )
  if [[ -n "$NETWORK_PROFILE" ]]; then
    NAT_FEATURE_FLAGS+=(--network-profile "$NETWORK_PROFILE")
  fi
  DIRECT_GATE_FILE=""
  if [[ "$MODE" == "hard-hard" ]]; then
    # Hold only inter-NAT UDP while STUN, signaling and Relay continue. This
    # prevents the ordinary startup probes from winning the loopback race
    # before the freshly observed NAT profile is rebound to the current
    # candidate epoch. The gate remains closed after both real Hard<->Hard
    # workers have activated the same final SYNC start, then opens 10ms before
    # their validated server-clock start. The initial deadline may be superseded. This keeps earlier control-path
    # Direct copies from winning before the measured experiment. The shim
    # still allocates their source mappings; the gate affects delivery only.
    DIRECT_GATE_FILE="$ROUND_DIR/hard-hard-direct.open"
    rm -f -- "$DIRECT_GATE_FILE"
    NAT_FEATURE_FLAGS+=(--direct-gate-file "$DIRECT_GATE_FILE")
  fi
  if [[ "$STRICT_FILTERING_A" == "1" && "$STRICT_FILTERING" != "1" ]]; then
    NAT_FEATURE_FLAGS+=(--strict-filtering-a)
  fi
  if [[ "$STRICT_FILTERING_B" == "1" && "$STRICT_FILTERING" != "1" ]]; then
    NAT_FEATURE_FLAGS+=(--strict-filtering-b)
  fi
  MODE_FLAGS=""
  if [[ "$MODE" == "relay-only" ]]; then
    # Deterministic Direct impossibility: a bidirectional UDP blackhole that
    # keeps STUN observers working.  Direct can never establish; only Relay can
    # carry the encrypted overlay loopback.
    MODE_FLAGS="--block-direct"
  fi
  python3 "$ROOT_DIR/scripts/nat-sim/nat_sim.py" \
    --step-a "$STEP_A" --step-b "$STEP_B" \
    --consume-a "$CONSUME_A" --consume-b "$CONSUME_B" \
    --loss "$LOSS" $REORDER_FLAG $STRICT_FILTERING_FLAG $MODE_FLAGS \
    "${NAT_FEATURE_FLAGS[@]}" \
    --seed "$NAT_SEED" --base-a "$BASE_A" --base-b "$BASE_B" \
    --trace-file "$ROUND_DIR/nat-trace.jsonl" \
    >"$ROUND_DIR/nat-sim.out" 2>&1 &
  NAT_PID=$!
  round_register_process nat "$NAT_PID"
  ROUND_TCP_STARTED_EARLY=0
  if [[ "$TCP_STARTUP_OVERLAP_ELIGIBLE" == 1 ]]; then
    round_start_relays
    round_start_control
    ROUND_TCP_STARTED_EARLY=1
  fi
  for _ in {1..200}; do
    if grep -q 'STUN_A=' "$ROUND_DIR/nat-sim.out" 2>/dev/null && \
      grep -q 'STUN_B=' "$ROUND_DIR/nat-sim.out" 2>/dev/null; then break; fi
    deadline_pause 0.05 || break
  done
  STUN_A=$(sed -n 's/^STUN_A=//p' "$ROUND_DIR/nat-sim.out")
  STUN_B=$(sed -n 's/^STUN_B=//p' "$ROUND_DIR/nat-sim.out")
  if [[ -z "$STUN_A" || -z "$STUN_B" ]]; then
    echo "[nat-sim] round $round: FAIL reason_code=test_harness_startup_failure stage=nat_simulator" >&2
    exit 1
  fi

  # Carry capture intent through the recorder without injecting its Python.
  # Only the verified final native exec arms the shim, preserving token stdin.
  DAEMON_A_CMD=(python3 "$ROOT_DIR/scripts/nat-sim/launch_identity.py" exec \
    --artifact-set "$ARTIFACT_SET" --component daemon --role node-a \
    --record "$ROUND_DIR/launches/node-a.json" --config-file "$NODE_A_RUNTIME/config.json" \
    --stdin-authorization "${DAEMON_IDENTITY_ENV[@]}" ${PROCESS_BIRTH_ARGS[@]+"${PROCESS_BIRTH_ARGS[@]}"} --)
  DAEMON_B_CMD=(python3 "$ROOT_DIR/scripts/nat-sim/launch_identity.py" exec \
    --artifact-set "$ARTIFACT_SET" --component daemon --role node-b \
    --record "$ROUND_DIR/launches/node-b.json" --config-file "$NODE_B_RUNTIME/config.json" \
    --stdin-authorization "${DAEMON_IDENTITY_ENV[@]}" ${PROCESS_BIRTH_ARGS[@]+"${PROCESS_BIRTH_ARGS[@]}"} --)
  if [[ "$EGRESS_CAPTURE" == shim ]]; then
    EGRESS_A_PORT=$(sed -n 's/^EGRESS_A_PORT=//p' "$ROUND_DIR/nat-sim.out")
    EGRESS_B_PORT=$(sed -n 's/^EGRESS_B_PORT=//p' "$ROUND_DIR/nat-sim.out")
    if ! [[ "$EGRESS_A_PORT" =~ ^[1-9][0-9]*$ && "$EGRESS_B_PORT" =~ ^[1-9][0-9]*$ ]]; then
      echo "[nat-sim] round $round: FAIL reason_code=egress_gateway_missing" >&2
      exit 1
    fi
    DAEMON_A_CMD=(python3 "$ROOT_DIR/scripts/nat-sim/udp_egress.py" --recorder --library "$BASE_DIR/artifacts/udp-shim" --port "$EGRESS_A_PORT" --stats "$ROUND_DIR/node-a.egress-stats" -- "${DAEMON_A_CMD[@]}")
    DAEMON_B_CMD=(python3 "$ROOT_DIR/scripts/nat-sim/udp_egress.py" --recorder --library "$BASE_DIR/artifacts/udp-shim" --port "$EGRESS_B_PORT" --stats "$ROUND_DIR/node-b.egress-stats" -- "${DAEMON_B_CMD[@]}")
  fi

  # Relay(s) (safety net; TCP, bypasses the NATs).  Multiple relays offer a
  # catalog with several candidates; the daemon selects one and fails over to
  # another when the active one dies (RELAY_FAILOVER).
  if [[ "$ROUND_TCP_STARTED_EARLY" != 1 ]]; then
    round_start_relays
  fi

  if [[ "$RELAY_COUNT" -ge 2 && "$RELAY_ENDPOINTS" != *'"region":"local"'* ]]; then
    echo "[nat-sim] relay failover catalog must contain the primary local region" >&2
    exit 2
  fi

  # Control server with the relay catalog (no UDP observer in the catalog:
  # every STUN flow must traverse the simulated NATs).
  if [[ "$ROUND_TCP_STARTED_EARLY" != 1 ]]; then
    round_start_control
  fi

  for _ in {1..40}; do
    if curl -fsS --max-time "$(deadline_curl_timeout)" "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then break; fi
    deadline_pause 0.25 || break
  done
  if ! curl -fsS --max-time "$(deadline_curl_timeout)" "http://127.0.0.1:$PORT/health" >/dev/null; then
    echo "[nat-sim] FAIL reason_code=test_harness_startup_failure stage=control_server" >&2
    exit 1
  fi

  REGISTER_JSON=""
  for _ in {1..20}; do
    REGISTER_JSON=$(curl -fsS --max-time "$(deadline_curl_timeout)" -X POST "http://127.0.0.1:$PORT/api/v1/register" \
      -H 'Content-Type: application/json' \
      -d '{"email":"smoke@example.com","password":"passw0rd"}' 2>/dev/null) && break
    deadline_pause 0.5 || break
  done
  TOKEN=$(printf '%s' "$REGISTER_JSON" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
  if [[ -z "$TOKEN" ]]; then
    echo "[nat-sim] round $round: FAIL reason_code=test_harness_startup_failure stage=registration" >&2
    exit 1
  fi

  START_MS=$(python3 -c 'import time; print(int(time.time()*1000))')

  # In direct mode the validation loop targets confirmed Direct peers only;
  # in availability/experiment modes it may use Relay so fallback remains a
  # measured outcome rather than a harness failure.
  OVERLAY_FLAGS=(--validate-overlay)
  BUSINESS_START_GATE_FILE=""
  if [[ "$MODE" != "direct" ]]; then
    # Availability mode: drive the real encrypted overlay loopback through the
    # production dataplane over whatever path is usable (Relay here), and let
    # the outbound selector ride Relay since Direct is blackholed.
    OVERLAY_FLAGS+=(--overlay-any-path)
  fi
  if [[ "$MODE" == direct || "$MODE" == hard-hard ]]; then
    # Both generators stay closed through the authenticated baseline pair
    # and the original peer confirmation barrier below.
    BUSINESS_START_GATE_FILE="$ROUND_DIR/business-validation.start-gate"
    OVERLAY_FLAGS+=(--overlay-start-gate-file "$BUSINESS_START_GATE_FILE")
  fi
  if [[ "$OVERLAY_BURST" -gt 0 ]]; then
    OVERLAY_FLAGS+=(--overlay-burst "$OVERLAY_BURST")
  fi

  TRAVERSAL_FLAGS=""
  if [[ "$RELAY_COUNT" -ge 2 ]]; then
    # Both daemons must converge on the PRIMARY relay first for the failover
    # scenario to be deterministic.  Equal-region selection uses catalog
    # order as the tie-break, while the selector still connects candidates in
    # parallel and bounds the preference window.
    TRAVERSAL_FLAGS="$TRAVERSAL_FLAGS --relay-regions local"
  fi
  if [[ "$FRESH_MAPPING_PUNCH" == "0" ]]; then TRAVERSAL_FLAGS="$TRAVERSAL_FLAGS --disable-fresh-mapping-punch"; fi
  if [[ "$PREDICTED_CANDIDATES" == "0" ]]; then TRAVERSAL_FLAGS="$TRAVERSAL_FLAGS --disable-predicted-candidates"; fi
  if [[ "$BIRTHDAY_PROBING" == "0" ]]; then TRAVERSAL_FLAGS="$TRAVERSAL_FLAGS --disable-birthday-probing"; fi
  if [[ -n "$SOCKET_POOL" ]]; then TRAVERSAL_FLAGS="$TRAVERSAL_FLAGS --socket-pool $SOCKET_POOL"; fi
  if [[ -n "$STARTUP_POLICY_FLAG" ]]; then TRAVERSAL_FLAGS="$TRAVERSAL_FLAGS $STARTUP_POLICY_FLAG"; fi
  if [[ "$MODE" == "hard-hard" ]]; then
    # This independent entry isolates the existing planner-authorized
    # Hard<->Hard worker from the ordinary offer/punch lane. It does not force
    # planner eligibility or bypass the encrypted validation/business gates.
    TRAVERSAL_FLAGS="$TRAVERSAL_FLAGS --hard-hard-experiment-only"
  fi

  if [[ "$MODE" == hard-hard ]]; then
    if ! grep -q '^DIRECT_GATE=1$' "$ROUND_DIR/nat-sim.out" 2>/dev/null; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=hard_hard_direct_gate_not_active" >&2
      round_fail hard_hard_direct_gate_not_active 1
      finish_round
      continue
    fi
    # Spend the original 20s stage inside the unchanged work/round budget.
    # Load and arm the observer before either daemon can activate its start.
    HARD_HARD_GATE_DEADLINE=$(stage_deadline 20)
    HARD_HARD_GATE_DEADLINE_MS=$(((ROUND_CLOCK_ORIGIN_UNIX_S + HARD_HARD_GATE_DEADLINE - ROUND_CLOCK_ORIGIN_SECONDS) * 1000))
    # Bash SECONDS and the wall-clock origin have independent second ticks.
    # Keep the original outer cutoff and the watcher's actual 20-second cap.
    WATCH_CAP_MS=$(python3 -c 'import time; print(time.time_ns() // 1000000 + 20000)')
    if (( HARD_HARD_GATE_DEADLINE_MS > WATCH_CAP_MS )); then
      HARD_HARD_GATE_DEADLINE_MS=$WATCH_CAP_MS
    fi
    HARD_HARD_WATCHER_ARMED="$ROUND_DIR/hard-hard-direct-gate.armed"
    python3 "$ROOT_DIR/scripts/nat-sim/hard_hard_gate.py" --watch \
      --node-a-log "$ROUND_DIR/node-a.log" --node-b-log "$ROUND_DIR/node-b.log" \
      --gate-file "$DIRECT_GATE_FILE" --evidence-file "$ROUND_DIR/hard-hard-direct-gate.json" \
      --armed-file "$HARD_HARD_WATCHER_ARMED" --deadline-ms "$HARD_HARD_GATE_DEADLINE_MS" \
      --max-skew-ms "$HARD_HARD_GATE_MAX_SKEW_MS" \
      >"$ROUND_DIR/hard-hard-direct-gate.out" 2>&1 &
    HARD_HARD_WATCHER_PID=$!
    round_register_process watcher "$HARD_HARD_WATCHER_PID"
    while [[ ! -f "$HARD_HARD_WATCHER_ARMED" ]] && (( SECONDS < HARD_HARD_GATE_DEADLINE )); do
      kill -0 "$HARD_HARD_WATCHER_PID" 2>/dev/null || break
      deadline_pause 0.01 "$HARD_HARD_GATE_DEADLINE" || break
    done
    if [[ ! -f "$HARD_HARD_WATCHER_ARMED" ]]; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=hard_hard_gate_watcher_not_armed" >&2
      round_fail hard_hard_gate_watcher_not_armed 1
      finish_round
      continue
    fi
  fi

  if (( PREPARE_DELAY_A_MS > 0 )); then
    python3 -c 'import sys,time; time.sleep(int(sys.argv[1]) / 1000)' "$PREPARE_DELAY_A_MS"
  fi
  NODE_A_ARGS=(--config "$NODE_A_RUNTIME/config.json"
    --control "http://127.0.0.1:$PORT" --network "$NETWORK_ID" --token-stdin
    --device-name node-a --udp-bind 127.0.0.1:0 --stun "$STUN_A"
    --fresh-mapping-harness-loopback --no-host-candidates --allow-insecure-plaintext-relay
    --diagnostics-bind 127.0.0.1:$DIAG_A_PORT --heartbeat-interval 5
    $TRAVERSAL_FLAGS "${OVERLAY_FLAGS[@]}")
  if [[ -n "$STARTUP_POLICY" ]]; then
    python3 "$ROOT_DIR/scripts/nat-sim/run-startup-policy-matrix.py" \
      --record-policy-input "$ROUND_DIR/node-a.startup-policy.json" \
      --startup-policy "$STARTUP_POLICY" --role node-a -- "${NODE_A_ARGS[@]}"
  fi
  printf '%s\n' "$TOKEN" | P2WLAN_DISABLE_TUN=1 P2WLAN_TEST_RUN_ID="$ROUND_RUN_ID" P2WLAN_EXPERIMENT_BASELINE_SHA="$EXPERIMENT_BASELINE_SHA" P2WLAN_EXPERIMENT_VARIANT="$EXPERIMENT_VARIANT" P2WLAN_EXPERIMENT_SCENARIO="$EXPERIMENT_SCENARIO" P2WLAN_EXPERIMENT_SEED="$NAT_SEED" P2WLAN_EXPERIMENT_SIGNAL_DELAY_MS="$SIGNAL_DELAY_A_MS" RUST_LOG="$NAT_SIM_RUST_LOG" "${DAEMON_A_CMD[@]}" \
    "${NODE_A_ARGS[@]}" \
    >"$ROUND_DIR/node-a.log" 2>&1 &
  NODE_A_PID=$!
  round_register_process node-a "$NODE_A_PID"

  # Direct and Hard↔Hard start both daemons before their bounded registration
  # waits. This shares startup time within the original work deadline and
  # prevents one endpoint punching before its peer gathers its NAT profile.
  # Other modes retain sequential startup.
  if [[ "$MODE" != "hard-hard" && "$MODE" != "direct" ]]; then
    for _ in {1..200}; do
      grep -q 'Control plane registration confirmed' "$ROUND_DIR/node-a.log" 2>/dev/null && break
      deadline_pause 0.05 || break
    done
  fi

  if (( PREPARE_DELAY_B_MS > 0 )); then
    python3 -c 'import sys,time; time.sleep(int(sys.argv[1]) / 1000)' "$PREPARE_DELAY_B_MS"
  fi
  NODE_B_ARGS=(--config "$NODE_B_RUNTIME/config.json"
    --control "http://127.0.0.1:$PORT" --network "$NETWORK_ID" --token-stdin
    --device-name node-b --udp-bind 127.0.0.1:0 --stun "$STUN_B"
    --fresh-mapping-harness-loopback --no-host-candidates --allow-insecure-plaintext-relay
    --diagnostics-bind 127.0.0.1:$DIAG_B_PORT --heartbeat-interval 5
    $TRAVERSAL_FLAGS "${OVERLAY_FLAGS[@]}")
  if [[ -n "$STARTUP_POLICY" ]]; then
    python3 "$ROOT_DIR/scripts/nat-sim/run-startup-policy-matrix.py" \
      --record-policy-input "$ROUND_DIR/node-b.startup-policy.json" \
      --startup-policy "$STARTUP_POLICY" --role node-b -- "${NODE_B_ARGS[@]}"
  fi
  printf '%s\n' "$TOKEN" | P2WLAN_DISABLE_TUN=1 P2WLAN_TEST_RUN_ID="$ROUND_RUN_ID" P2WLAN_EXPERIMENT_BASELINE_SHA="$EXPERIMENT_BASELINE_SHA" P2WLAN_EXPERIMENT_VARIANT="$EXPERIMENT_VARIANT" P2WLAN_EXPERIMENT_SCENARIO="$EXPERIMENT_SCENARIO" P2WLAN_EXPERIMENT_SEED="$NAT_SEED" P2WLAN_EXPERIMENT_SIGNAL_DELAY_MS="$SIGNAL_DELAY_B_MS" RUST_LOG="$NAT_SIM_RUST_LOG" "${DAEMON_B_CMD[@]}" \
    "${NODE_B_ARGS[@]}" \
    >"$ROUND_DIR/node-b.log" 2>&1 &
  NODE_B_PID=$!
  round_register_process node-b "$NODE_B_PID"

  # Both daemons were launched with --validate-overlay, so the business
  # verification contract is armed from this point onward. Direct and HH
  # shared file gates still prevent generated payloads until both Relay
  # confirmations below. Any later data-plane failure cannot be auto-retried.
  : >"$ROUND_DIR/business-validation.started"

  for _ in {1..200}; do
    grep -q 'Control plane registration confirmed' "$ROUND_DIR/node-b.log" 2>/dev/null && break
    deadline_pause 0.05 || break
  done
  if [[ "$MODE" == "hard-hard" || "$MODE" == "direct" ]]; then
    for _ in {1..200}; do
      grep -q 'Control plane registration confirmed' "$ROUND_DIR/node-a.log" 2>/dev/null && break
      deadline_pause 0.05 || break
    done
  fi

  # Readiness gate: the status collector below must never run before the
  # daemon has published its diagnostics token (TOKEN_READY).  Each gate is
  # bounded (30s), poll-based, and emits a structured readiness record into
  # the round artifacts.
  wait_daemon_token_ready a "$NODE_A_PID" "$NODE_A_RUNTIME" "$ROUND_DIR/node-a.log"
  wait_daemon_token_ready b "$NODE_B_PID" "$NODE_B_RUNTIME" "$ROUND_DIR/node-b.log"

  if ! capture_baseline_pair \
    "http://127.0.0.1:$DIAG_A_PORT/status" \
    "$ROUND_DIR/node-a.baseline.status.json" \
    "$NODE_A_RUNTIME/p2wlan-daemon.diag-auth" a "$NODE_A_PID" \
    "http://127.0.0.1:$DIAG_B_PORT/status" \
    "$ROUND_DIR/node-b.baseline.status.json" \
    "$NODE_B_RUNTIME/p2wlan-daemon.diag-auth" b "$NODE_B_PID"; then
    echo "[nat-sim] ROUND $round: FAIL reason_code=baseline_status_not_available stage=baseline" >&2
    round_fail baseline_status_not_available 1
    finish_round
    continue
  fi

  if [[ "$MODE" != "direct" ]]; then
    if [[ "$MODE" == "hard-hard" ]]; then
      # The already armed round-owned observer ran concurrently with token
      # and baseline capture. Joining it cannot renew its original deadline.
      while kill -0 "$HARD_HARD_WATCHER_PID" 2>/dev/null && (( SECONDS < HARD_HARD_GATE_DEADLINE )); do
        deadline_pause 0.01 "$HARD_HARD_GATE_DEADLINE" || break
      done
      HARD_HARD_WATCHER_STATUS=0
      if kill -0 "$HARD_HARD_WATCHER_PID" 2>/dev/null; then
        stop_pid_group_bounded "$HARD_HARD_WATCHER_PID"
        HARD_HARD_WATCHER_STATUS=1
      else
        if wait "$HARD_HARD_WATCHER_PID"; then
          HARD_HARD_WATCHER_STATUS=0
        else
          HARD_HARD_WATCHER_STATUS=$?
        fi
        round_record_wait "$HARD_HARD_WATCHER_PID" "$HARD_HARD_WATCHER_STATUS"
      fi
      REMAINING_ROUND_PIDS=()
      for owned_pid in "${PIDS[@]}"; do
        if [[ "$owned_pid" != "$HARD_HARD_WATCHER_PID" ]]; then
          REMAINING_ROUND_PIDS+=("$owned_pid")
        fi
      done
      PIDS=("${REMAINING_ROUND_PIDS[@]}")
      if [[ "$HARD_HARD_WATCHER_STATUS" -ne 0 || ! -f "$ROUND_DIR/hard-hard-direct-gate.json" ]]; then
        echo "[nat-sim] ROUND $round: FAIL reason_code=hard_hard_rendezvous_gate_invalid" >&2
        # Retain diagnostic-only snapshots; these cannot stand in for valid
        # final matrix evidence or turn a gate failure into a NAT negative.
        fetch_required_json \
          "http://127.0.0.1:$DIAG_A_PORT/status" "$ROUND_DIR/node-a.gate-timeout.status.json" \
          status "$NODE_A_RUNTIME/p2wlan-daemon.diag-auth" || true
        fetch_required_json \
          "http://127.0.0.1:$DIAG_B_PORT/status" "$ROUND_DIR/node-b.gate-timeout.status.json" \
          status "$NODE_B_RUNTIME/p2wlan-daemon.diag-auth" || true
        round_fail hard_hard_rendezvous_gate_invalid 1
        finish_round
        continue
      fi
      # Success means release or the existing paired pre-rendezvous terminal
      # observation. The normal matrix's final evidence gates decide validity.
      if [[ -f "$DIRECT_GATE_FILE" ]]; then
        echo "[nat-sim] round $round: released Hard<->Hard direct gate at the validated rendezvous deadline" >&2
      else
        echo "[nat-sim] round $round: kept Hard<->Hard direct gate closed after terminal pre-rendezvous reports on both endpoints" >&2
      fi
    fi
    # Availability pass condition: BOTH sides complete a bidirectional
    # encrypted overlay loopback (overlay_payload_verified), which here rides
    # Relay.  Direct must not establish (informational, not a failure signal).
    # When OVERLAY_BURST is set, the round additionally waits for the burst to
    # complete on both sides.
    overlay_ok=0
    # Both authenticated baselines succeeded; a subsequent HTTP failure during
    # the barrier or verification window is therefore a real control-plane
    # failure, not pre-readiness noise.
    A_STATUS_SEEN_200=1
    B_STATUS_SEEN_200=1
    A_STATUS_ALWAYS_200=1
    B_STATUS_ALWAYS_200=1
    A_STATUS_SAMPLE_COUNT=0
    B_STATUS_SAMPLE_COUNT=0
    A_STATUS_200_COUNT=0
    B_STATUS_200_COUNT=0
    # The verification window is fixed from here (never extended); the
    # event-based readiness barrier below spends its budget inside it.  The
    # counters referenced by the gate are initialized here because the barrier
    # may legitimately consume the whole window, leaving the verification loop
    # zero iterations — the gate must still emit a complete FAIL verdict.
    A_OVERLAY=0
    B_OVERLAY=0
    A_BURST=0
    B_BURST=0
    A_BURST_BAD=0
    B_BURST_BAD=0
    OVERLAY_DEADLINE=$(stage_deadline "$OVERLAY_TIMEOUT_S")
    NORMAL_OBSERVE_UNTIL=$((SECONDS + NORMAL_OBSERVE_S))
    # Deterministic Direct impossibility must be active before verification:
    # the blackhole is asserted from the simulator banner, not assumed.  Like
    # a simulator that failed to start, a missing banner is an infrastructure
    # failure of this attempt, not a topology verdict.
    if [[ "$MODE" == "relay-only" ]] && ! grep -q '^BLOCK_DIRECT=1$' "$ROUND_DIR/nat-sim.out" 2>/dev/null; then
      echo "[nat-sim] FAIL reason_code=blackhole_not_active round=$round evidence=$ROUND_DIR/nat-sim.out" >&2
      exit 1
    fi
    # Event-based peer-handshake barrier: require both confirmations while
    # continuing to observe process liveness, authenticated HTTP status and
    # critical task health. A timeout or failed observation ends the attempt.
    wait_for_relay_confirmation_barrier "$OVERLAY_DEADLINE"
    if [[ "$BARRIER_RESULT" != ready ]]; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=${BARRIER_REASON:-relay_peer_confirmation_timeout} stage=barrier relay_peer_confirmed_a=$BARRIER_A_CONFIRMED relay_peer_confirmed_b=$BARRIER_B_CONFIRMED http_a=$BARRIER_A_HTTP http_b=$BARRIER_B_HTTP" >&2
      round_fail "${BARRIER_REASON:-relay_peer_confirmation_timeout}" 1
      finish_round
      continue
    fi
    if [[ "$MODE" == hard-hard ]] && ! release_hard_hard_business_gate "$BUSINESS_START_GATE_FILE"; then
      round_fail "${BUSINESS_GATE_REASON:-hard_hard_business_gate_not_ready}" 1
      finish_round
      continue
    fi
    echo "[nat-sim] round $round: barrier relay_peer_confirmed a=$BARRIER_A_CONFIRMED b=$BARRIER_B_CONFIRMED http_a=$BARRIER_A_HTTP http_b=$BARRIER_B_HTTP (window budget preserved)" >&2
    echo "[nat-sim] node-a ready state=RUNNING" >&2
    echo "[nat-sim] node-b ready state=RUNNING" >&2
    while [[ "$SECONDS" -lt "$OVERLAY_DEADLINE" ]]; do
      sample_relay_status_pair \
        "http://127.0.0.1:$DIAG_A_PORT/status" \
        "$NODE_A_RUNTIME/p2wlan-daemon.diag-auth" \
        "$NODE_A_PID" \
        "http://127.0.0.1:$DIAG_B_PORT/status" \
        "$NODE_B_RUNTIME/p2wlan-daemon.diag-auth" \
        "$NODE_B_PID"
      A_OVERLAY=$(grep -c 'overlay_payload_verified' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
      B_OVERLAY=$(grep -c 'overlay_payload_verified' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
      if [[ "$MODE" == normal ]]; then
        python3 "$ROOT_DIR/scripts/nat-sim/continuity_evidence.py" sample "$ROUND_DIR"
      fi
      A_BURST=$(grep -c 'overlay_burst_complete' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
      B_BURST=$(grep -c 'overlay_burst_complete' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
      if [[ "$A_OVERLAY" -gt 0 && "$B_OVERLAY" -gt 0 ]]; then
        if [[ "$OVERLAY_BURST" -gt 0 ]]; then
          if [[ "$A_BURST" -ge 1 && "$B_BURST" -ge 1 ]]; then
            overlay_ok=1
          fi
        else
          overlay_ok=1
        fi
        # Hard↔Hard acceptance needs the terminal typed attempt from both
        # endpoints. Business traffic may succeed over Relay before the fixed
        # punch/sweep window closes, so keep observing within this same bounded
        # overlay deadline instead of snapshotting a still-running attempt.
        if [[ "$overlay_ok" -eq 1 ]]; then
          if [[ "$MODE" == normal && "$SECONDS" -lt "$NORMAL_OBSERVE_UNTIL" ]]; then
            deadline_pause 0.5 "$OVERLAY_DEADLINE" || break
            continue
          fi
          if [[ "$MODE" != "hard-hard" ]] || {
            grep -q 'event="hard_hard_attempt_report"' "$ROUND_DIR/node-a.log" 2>/dev/null &&
            grep -q 'event="hard_hard_attempt_report"' "$ROUND_DIR/node-b.log" 2>/dev/null
          }; then
            break
          fi
        fi
      fi
      deadline_pause 0.5 "$OVERLAY_DEADLINE" || break
    done
    A_DIRECT=$(grep -c '→ direct' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_DIRECT=$(grep -c '→ direct' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    direct_ok=0
  else
    # Direct mode proves make-before-break without asking the Direct-only
    # overlay generator to manufacture Relay business traffic. Each side must
    # confirm Relay with an encrypted probe ACK before its first Direct
    # business ingress, then promote Direct via the owned encrypted request/ACK
    # flow and complete a real bidirectional business overlay whose
    # authenticated ingress is Direct. Direct promotion itself may precede the
    # Relay confirmation: an authenticated Direct ACK is authoritative and
    # must not be hidden behind relay catalog publication.
    # Field checks are order-independent because tracing may render fields in
    # either order on the same structured log record.
    direct_ok=0
    DIRECT_DEADLINE=$(stage_deadline "$DIRECT_TIMEOUT_S")
    wait_for_relay_confirmation_barrier "$DIRECT_DEADLINE"
    if [[ "$BARRIER_RESULT" != ready ]]; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=${BARRIER_REASON:-relay_peer_confirmation_timeout} stage=barrier relay_peer_confirmed_a=$BARRIER_A_CONFIRMED relay_peer_confirmed_b=$BARRIER_B_CONFIRMED http_a=$BARRIER_A_HTTP http_b=$BARRIER_B_HTTP" >&2
      round_fail "${BARRIER_REASON:-relay_peer_confirmation_timeout}" 1
      finish_round
      continue
    fi
    # Both peers now have authoritative encrypted Relay confirmation. Keep the
    # shared business gate closed until both local Direct state machines have
    # also committed Direct. Otherwise the faster endpoint can send a real
    # Direct business packet into the slower endpoint's pre-promotion window;
    # production correctly rejects that packet as first-usable evidence, but
    # the Direct ordering gate must prove that no such race is admitted.
    direct_promotion_barrier_ok=0
    while (( SECONDS < DIRECT_DEADLINE )) || ! kill -0 "$NODE_A_PID" 2>/dev/null || ! kill -0 "$NODE_B_PID" 2>/dev/null; do
      if ! kill -0 "$NODE_A_PID" 2>/dev/null || ! kill -0 "$NODE_B_PID" 2>/dev/null; then
        break
      fi
      if grep -q 'event="direct_promoted"' "$ROUND_DIR/node-a.log" 2>/dev/null && \
         grep -q 'event="direct_promoted"' "$ROUND_DIR/node-b.log" 2>/dev/null; then
        direct_promotion_barrier_ok=1
        break
      fi
      deadline_pause 0.1 "$DIRECT_DEADLINE" || :
    done
    if [[ "$direct_promotion_barrier_ok" -ne 1 ]]; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=direct_promotion_barrier_timeout node_a_alive=$(kill -0 "$NODE_A_PID" 2>/dev/null && echo 1 || echo 0) node_b_alive=$(kill -0 "$NODE_B_PID" 2>/dev/null && echo 1 || echo 0)" >&2
      round_fail direct_promotion_barrier_timeout 1
      finish_round
      continue
    fi
    # The daemon's Direct overlay loop additionally waits for the authoritative
    # DPLPMTUD business budget before injecting the first payload.
    : >"$BUSINESS_START_GATE_FILE"
    gate_release_ok=0
    while (( SECONDS < DIRECT_DEADLINE )) || ! kill -0 "$NODE_A_PID" 2>/dev/null || ! kill -0 "$NODE_B_PID" 2>/dev/null; do
      if ! kill -0 "$NODE_A_PID" 2>/dev/null || ! kill -0 "$NODE_B_PID" 2>/dev/null; then
        break
      fi
      if grep -q 'event="overlay_start_gate_released"' "$ROUND_DIR/node-a.log" 2>/dev/null && \
         grep -q 'event="overlay_start_gate_released"' "$ROUND_DIR/node-b.log" 2>/dev/null; then
        gate_release_ok=1
        break
      fi
      deadline_pause 0.1 "$DIRECT_DEADLINE" || :
    done
    if [[ "$gate_release_ok" -ne 1 ]]; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=overlay_start_gate_release_timeout node_a_alive=$(kill -0 "$NODE_A_PID" 2>/dev/null && echo 1 || echo 0) node_b_alive=$(kill -0 "$NODE_B_PID" 2>/dev/null && echo 1 || echo 0)" >&2
      round_fail overlay_start_gate_release_timeout 1
      finish_round
      continue
    fi
    echo "[nat-sim] node-a ready state=RUNNING" >&2
    echo "[nat-sim] node-b ready state=RUNNING" >&2
    while (( SECONDS < DIRECT_DEADLINE )); do
      if grep -q 'event="relay_peer_confirmed"' "$ROUND_DIR/node-a.log" 2>/dev/null && \
         grep -q 'event="relay_peer_confirmed"' "$ROUND_DIR/node-b.log" 2>/dev/null && \
         grep -q 'event="direct_promoted"' "$ROUND_DIR/node-a.log" 2>/dev/null && \
         grep -q 'event="direct_promoted"' "$ROUND_DIR/node-b.log" 2>/dev/null && \
         awk 'index($0, "overlay_payload_verified") && index($0, "ingress=direct") { found=1; exit } END { exit(found ? 0 : 1) }' "$ROUND_DIR/node-a.log" && \
         awk 'index($0, "overlay_payload_verified") && index($0, "ingress=direct") { found=1; exit } END { exit(found ? 0 : 1) }' "$ROUND_DIR/node-b.log"; then
        direct_ok=1
        break
      fi
      deadline_pause 0.5 "$DIRECT_DEADLINE" || break
    done
    overlay_ok=0
    A_OVERLAY=$(grep -c 'overlay_payload_verified' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_OVERLAY=$(grep -c 'overlay_payload_verified' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_DIRECT=$(grep -c '→ direct' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_DIRECT=$(grep -c '→ direct' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
  fi
  END_MS=$(python3 -c 'import time; print(int(time.time()*1000))')
  ELAPSED_MS=$((END_MS - START_MS))
  STATUS_SCHEMA_OK=1
  round_capture_final_statuses business
  METRICS_SCHEMA_OK=1
  fetch_required_json "http://127.0.0.1:$((RELAY_METRICS_PORT))/metrics" "$ROUND_DIR/relay.metrics.json" metrics || METRICS_SCHEMA_OK=0

  # Record the evidence stream for this round.
  {
    echo "== STUN observer allocations (fresh_mapping_observer) =="
    grep -h 'fresh_mapping_observer' "$ROUND_DIR"/node-*.log 2>/dev/null | head -8
    echo "== fresh mapping model =="
    grep -h 'fresh_mapping_model' "$ROUND_DIR"/node-*.log 2>/dev/null | head -2
    echo "== prediction signaled (top-1 + window) =="
    grep -h 'fresh_mapping_prediction_signaled' "$ROUND_DIR"/node-*.log 2>/dev/null | head -2
    echo "== peer-reflexive ports observed =="
    grep -h 'peer_reflexive' "$ROUND_DIR"/node-*.log 2>/dev/null | head -4
    echo "== matched punch ACKs =="
    grep -h 'received authenticated UDP punch ACK\|received UDP punch ACK' "$ROUND_DIR"/node-*.log 2>/dev/null | head -2
    echo "== direct validation request/ack =="
    grep -h -E 'direct_validation_(queued|started|waiting_for_session|session_ready|request_sent|request_received|request_dropped|ack_sent|ack_received|ack_wait_timeout|ack_unmatched|ack_not_promoted|ack_send_failed|emit_lock_timeout|timed_out|failed|cancelled|completed|promoted|suppressed)|direct_path_promoted' "$ROUND_DIR"/node-*.log 2>/dev/null | head -120
    echo "== direct traversal plan lifecycle =="
    grep -h -E 'direct_punch_(started|completed|failed|cancelled)|direct_fast_probe_(started|sent|failed|confirmed)|direct_probe_(ack_timeout|budget_exhausted)|direct_candidates_ready|candidate_pair_probe_succeeded|retry_(punch_started|probes_sent|ack_timeout|probe_succeeded|send_error)|direct_reclaim_(punch_started|probes_sent|ack_timeout|probe_succeeded|send_error)|fresh_mapping_(generation_started|generation_completed|generation_failed|prediction_signaled)' "$ROUND_DIR"/node-*.log 2>/dev/null | head -160
    echo "== promotion times =="
    grep -h 'direct_path_promoted\|candidate_pair_selected' "$ROUND_DIR"/node-*.log 2>/dev/null | head -2
    echo "== relay hedge =="
    grep -h 'relay' "$ROUND_DIR"/node-*.log 2>/dev/null | grep -i 'selected\|fallback' | head -2
    echo "== connection timeline (first usable / relay / direct milestones) =="
    grep -hE 'relay_selection_started|relay_transport_connected|relay_transport_ready_peer|relay_probe_sent|relay_probe_ack_consumed|relay_peer_confirmed|first_direct_probe_sent|direct_promoted|outbound_first_packet_wait_started|outbound_first_packet_flushed|first_usable_path|first_usable_bidirectional_overlay_ms|relay_unavailable_or_first_packet_expired' "$ROUND_DIR"/node-*.log 2>/dev/null | head -16
    echo "== per-packet dataplane boundaries (counter -> handoff -> peer decrypt) =="
    grep -hE 'wireguard_outbound_counter_allocated|outbound_business_emit_lock_acquired|outbound_counter_allocation_rejected|outbound_transport_handoff_started|control_transport_handoff_started|control_transport_handoff_completed|relay_writer_queue_accepted|relay_writer_queue_rejected|relay_writer_completion_received|relay_writer_completion_missing|relay_write_started|relay_write_completed|relay_write_failed|relay_data_send_started|relay_data_write_started|relay_data_write_completed|relay_data_send_failed|relay_outbound_write_started|relay_outbound_write_completed|relay_outbound_write_failed|relay_inbound_frame_accepted|direct_data_send_started|direct_data_handoff_accepted|direct_data_send_failed|wireguard_inbound_decrypt_succeeded|hedge_duplicate_replay|outbound_send_timeout|outbound_terminal_drop' "$ROUND_DIR"/node-*.log 2>/dev/null | head -220
    echo "== overlay loopback evidence =="
    grep -h 'overlay_payload_verified\|overlay_payload_sent\|overlay_payload_echo\|first_usable_confirmed' "$ROUND_DIR"/node-*.log 2>/dev/null | head -6
  } >"$ROUND_DIR/evidence.log" 2>&1 || true

  TOPOLOGY="direct-cold-start"
  EXPECTED_PATH="direct"
  if [[ "$MODE" == "relay-only" ]]; then
    TOPOLOGY="relay-blackhole"
    EXPECTED_PATH="relay"
  elif [[ "$MODE" == "hard-hard" || "$MODE" == normal ]]; then
    TOPOLOGY="hard-hard-experiment"
    if [[ "$MODE" == normal ]]; then TOPOLOGY="normal-join"; fi
    OBSERVED_PATHS=$(python3 - \
      "$ROUND_DIR/node-a.status.json" "$ROUND_DIR/node-b.status.json" <<'PY'
import json
import sys

def first_usable_path(path):
    try:
        status = json.load(open(path, encoding="utf-8"))
        summaries = status["connection_timeline"]["first_usable_summaries"]
        value = summaries[-1]["path"]
        return value if value in {"direct", "relay"} else "unknown"
    except Exception:
        return "unknown"

print(first_usable_path(sys.argv[1]), first_usable_path(sys.argv[2]))
PY
    )
    OBSERVED_PATH_A=${OBSERVED_PATHS%% *}
    OBSERVED_PATH_B=${OBSERVED_PATHS#* }
    if [[ "$OBSERVED_PATH_A" == "$OBSERVED_PATH_B" \
          && ( "$OBSERVED_PATH_A" == "direct" || "$OBSERVED_PATH_A" == "relay" ) ]]; then
      EXPECTED_PATH="$OBSERVED_PATH_A"
    elif [[ "$MODE" == normal && ( "$OBSERVED_PATH_A" == direct || "$OBSERVED_PATH_A" == relay ) \
          && ( "$OBSERVED_PATH_B" == direct || "$OBSERVED_PATH_B" == relay ) ]]; then
      EXPECTED_PATH="mixed"
    else
      # Fail closed through the existing collector while retaining both raw
      # status snapshots for diagnosis.
      EXPECTED_PATH="direct"
    fi
  fi
  COLLECT_REPLAY_FLAG=
  if [[ "$MODE" == "hard-hard" && "$ALLOW_REPLAY_REJECTS" == "1" ]]; then
    COLLECT_REPLAY_FLAG=--allow-replay-rejects
  fi
  round_run_original_collector python3 "$ROOT_DIR/scripts/nat-sim/collect_evidence.py" \
    --topology "$TOPOLOGY" \
    --replica "${NAT_TOPOLOGY_REPLICA:-1}" \
    --round "$round" \
    --source-head-sha "$NAT_TOPOLOGY_HEAD_SHA" \
    --workflow-sha "$NAT_TOPOLOGY_WORKFLOW_SHA" \
    --baseline-a "$ROUND_DIR/node-a.baseline.status.json" \
    --baseline-b "$ROUND_DIR/node-b.baseline.status.json" \
    --final-a "$ROUND_DIR/node-a.status.json" \
    --final-b "$ROUND_DIR/node-b.status.json" \
    --log-a "$ROUND_DIR/node-a.log" \
    --log-b "$ROUND_DIR/node-b.log" \
    --expected-path "${EXPECTED_PATH/mixed/direct}" \
    --overlay-burst "$OVERLAY_BURST" \
    $COLLECT_REPLAY_FLAG \
    --output "$ROUND_DIR/nat-evidence.json"
  read -r EVIDENCE_PASS EVIDENCE_REASON EVIDENCE_A_DELTA EVIDENCE_B_DELTA \
    EVIDENCE_A_BUDGET EVIDENCE_B_BUDGET \
    EVIDENCE_A_DIRECT_FIRST_REMAINING EVIDENCE_B_DIRECT_FIRST_REMAINING \
    EVIDENCE_A_BUDGET_DIRECT_FIRST_REMAINING \
    EVIDENCE_B_BUDGET_DIRECT_FIRST_REMAINING < <(
    python3 - "$ROUND_DIR/nat-evidence.json" <<'PY'
import json
import sys

try:
    record = json.load(open(sys.argv[1], encoding="utf-8"))
    observed = record["observed"]
    result = record["result"] == "pass"
    reason = record.get("decision", {}).get("reason_code") or "none"
    a_delta = observed["a"]["first_usable"].get("delta_ms")
    b_delta = observed["b"]["first_usable"].get("delta_ms")
    a_budget = observed["a"]["first_usable"].get("budget_ms")
    b_budget = observed["b"]["first_usable"].get("budget_ms")
    a_remaining = observed["a"]["first_usable"].get(
        "direct_first_remaining_ms_at_relay_ready"
    )
    b_remaining = observed["b"]["first_usable"].get(
        "direct_first_remaining_ms_at_relay_ready"
    )
    a_budget_remaining = observed["a"]["first_usable"].get(
        "budget_direct_first_remaining_ms"
    )
    b_budget_remaining = observed["b"]["first_usable"].get(
        "budget_direct_first_remaining_ms"
    )
    a_delta = a_delta if isinstance(a_delta, int) else -1
    b_delta = b_delta if isinstance(b_delta, int) else -1
    a_budget = a_budget if isinstance(a_budget, int) else -1
    b_budget = b_budget if isinstance(b_budget, int) else -1
    a_remaining = a_remaining if isinstance(a_remaining, int) else -1
    b_remaining = b_remaining if isinstance(b_remaining, int) else -1
    a_budget_remaining = a_budget_remaining if isinstance(a_budget_remaining, int) else -1
    b_budget_remaining = b_budget_remaining if isinstance(b_budget_remaining, int) else -1
    print(
        int(result),
        reason,
        a_delta,
        b_delta,
        a_budget,
        b_budget,
        a_remaining,
        b_remaining,
        a_budget_remaining,
        b_budget_remaining,
    )
except Exception:
    print("0 collector_record_invalid -1 -1 -1 -1 -1 -1 -1 -1")
PY
  )

  # Per-daemon monotonic relay-ready -> first production business delta: the
  # collector reads each daemon's own persistent summary/event fence and only
  # reports their sum as a convenience; it never subtracts wall clocks across
  # machines or promotes a log-only timestamp to acceptance evidence.
  A_DELTA="$EVIDENCE_A_DELTA"
  B_DELTA="$EVIDENCE_B_DELTA"
  A_BUDGET="$EVIDENCE_A_BUDGET"
  B_BUDGET="$EVIDENCE_B_BUDGET"
  A_DIRECT_FIRST_REMAINING="$EVIDENCE_A_DIRECT_FIRST_REMAINING"
  B_DIRECT_FIRST_REMAINING="$EVIDENCE_B_DIRECT_FIRST_REMAINING"
  A_BUDGET_DIRECT_FIRST_REMAINING="$EVIDENCE_A_BUDGET_DIRECT_FIRST_REMAINING"
  B_BUDGET_DIRECT_FIRST_REMAINING="$EVIDENCE_B_BUDGET_DIRECT_FIRST_REMAINING"
  DELTA_OK=1
  BUDGET_EVIDENCE_OK=1
  if [[ "$MODE" == normal && "$EVIDENCE_PASS" -eq 1 \
        && ( "$A_DELTA" -lt 0 || "$B_DELTA" -lt 0 ) ]]; then
    echo "[nat-sim] normal Direct business preceded Relay readiness; Relay delta is not applicable"
    SUM_DELTA=-1
  elif [[ -z "$A_DELTA" || -z "$B_DELTA" || -z "$A_BUDGET" || -z "$B_BUDGET" \
        || "$A_DELTA" -lt 0 || "$B_DELTA" -lt 0 \
        || "$A_BUDGET" -lt 0 || "$B_BUDGET" -lt 0 ]]; then
    echo "[nat-sim] ROUND $round: FAIL reason_code=${EVIDENCE_REASON:-first_usable_delta_missing} a_delta=${A_DELTA:-missing} b_delta=${B_DELTA:-missing} a_budget_ms=${A_BUDGET:-missing} b_budget_ms=${B_BUDGET:-missing}" >&2
    DELTA_OK=0
    round_fail "${EVIDENCE_REASON:-first_usable_delta_missing}" 1
    A_DELTA=${A_DELTA:--1}
    B_DELTA=${B_DELTA:--1}
    A_BUDGET=${A_BUDGET:--1}
    B_BUDGET=${B_BUDGET:--1}
    A_DIRECT_FIRST_REMAINING=${A_DIRECT_FIRST_REMAINING:--1}
    B_DIRECT_FIRST_REMAINING=${B_DIRECT_FIRST_REMAINING:--1}
    A_BUDGET_DIRECT_FIRST_REMAINING=${A_BUDGET_DIRECT_FIRST_REMAINING:--1}
    B_BUDGET_DIRECT_FIRST_REMAINING=${B_BUDGET_DIRECT_FIRST_REMAINING:--1}
    SUM_DELTA=-1
  else
    SUM_DELTA=$((A_DELTA + B_DELTA))
    DELTA_SUMS+=("$SUM_DELTA")
  fi

  # Depending on Relay-ready order and initial business/echo direction, either
  # endpoint's protection can gate first ingress. Pair the authoritative
  # remainders by their maximum and reject missing or forged budget evidence.
  if [[ "$MODE" == "relay-only" && "$DELTA_OK" -eq 1 ]]; then
    PAIRED_DIRECT_FIRST_REMAINING="$A_DIRECT_FIRST_REMAINING"
    if [[ "$B_DIRECT_FIRST_REMAINING" -gt "$PAIRED_DIRECT_FIRST_REMAINING" ]]; then
      PAIRED_DIRECT_FIRST_REMAINING="$B_DIRECT_FIRST_REMAINING"
    fi
    if [[ "$A_DIRECT_FIRST_REMAINING" -lt 0 || "$A_DIRECT_FIRST_REMAINING" -gt 5000 \
          || "$B_DIRECT_FIRST_REMAINING" -lt 0 || "$B_DIRECT_FIRST_REMAINING" -gt 5000 \
          || "$A_BUDGET_DIRECT_FIRST_REMAINING" -ne "$PAIRED_DIRECT_FIRST_REMAINING" \
          || "$B_BUDGET_DIRECT_FIRST_REMAINING" -ne "$PAIRED_DIRECT_FIRST_REMAINING" \
          || "$A_BUDGET" -ne $((3000 + A_BUDGET_DIRECT_FIRST_REMAINING)) \
          || "$B_BUDGET" -ne $((3000 + B_BUDGET_DIRECT_FIRST_REMAINING)) ]]; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=evidence_parser_loss a_budget_ms=$A_BUDGET b_budget_ms=$B_BUDGET a_direct_first_remaining_ms=$A_DIRECT_FIRST_REMAINING b_direct_first_remaining_ms=$B_DIRECT_FIRST_REMAINING a_budget_direct_first_remaining_ms=$A_BUDGET_DIRECT_FIRST_REMAINING b_budget_direct_first_remaining_ms=$B_BUDGET_DIRECT_FIRST_REMAINING slo_base_ms=3000" >&2
      BUDGET_EVIDENCE_OK=0
      round_fail evidence_parser_loss 1
    fi
  fi

  if [[ "$MODE" == "relay-only" && "$RELAY_DELAY_MS" -gt 0 ]]; then
    if [[ "$DELTA_OK" -ne 1 || "$BUDGET_EVIDENCE_OK" -ne 1 \
          || "$A_DELTA" -gt "$A_BUDGET" || "$B_DELTA" -gt "$B_BUDGET" ]]; then
      echo "[nat-sim] ROUND $round: FAIL reason_code=relay_first_slo_exceeded slow_relay_delay_ms=$RELAY_DELAY_MS a_delta_ms=$A_DELTA b_delta_ms=$B_DELTA a_budget_ms=$A_BUDGET b_budget_ms=$B_BUDGET a_direct_first_remaining_ms=$A_DIRECT_FIRST_REMAINING b_direct_first_remaining_ms=$B_DIRECT_FIRST_REMAINING a_budget_direct_first_remaining_ms=$A_BUDGET_DIRECT_FIRST_REMAINING b_budget_direct_first_remaining_ms=$B_BUDGET_DIRECT_FIRST_REMAINING slo_base_ms=3000" >&2
      round_fail relay_first_slo_exceeded 1
    else
      echo "[nat-sim] ROUND $round: FAIL reason_code=slow_relay_test_not_exercised delay_ms=$RELAY_DELAY_MS" >&2
      round_fail slow_relay_test_not_exercised 1
    fi
  fi
  A_INGRESS=$(node_first_usable_ingress "$ROUND_DIR/node-a.log")
  B_INGRESS=$(node_first_usable_ingress "$ROUND_DIR/node-b.log")
  A_RELAY_CONFIRMED=$(node_relay_confirmed_count "$ROUND_DIR/node-a.log")
  B_RELAY_CONFIRMED=$(node_relay_confirmed_count "$ROUND_DIR/node-b.log")
  # First failure reason_code seen on either node this round (drop/cancel reason).
  FAIL_CODE=$(node_failure_code "$ROUND_DIR/node-a.log")
  [[ -z "$FAIL_CODE" ]] && FAIL_CODE=$(node_failure_code "$ROUND_DIR/node-b.log")
  [[ -n "$FAIL_CODE" ]] && FAILURE_CODES+=("$FAIL_CODE")

  if [[ "$MODE" == "relay-only" ]]; then
    # Availability: the relay-first evidence gate is STRICT.  A round PASSES
    # only when EVERY one of these holds:
    #   - the encrypted overlay loopback completed on BOTH sides;
    #   - Direct never established (blackholed) on either side;
    #   - BOTH sides emitted RelayPeerConfirmed (forced-probe ACK, real relay
    #     ingress);
    #   - BOTH sides' first usable path had real relay ingress (ingress=relay:),
    #     which by construction required a locally-sent, matching-nonce echo;
    #   - each daemon's OWN monotonic relay-ready -> usable delta is at most
    #     the authoritative remaining DirectFirst protection plus 3000ms;
    #   - zero structured outbound drops, zero WireGuard replay rejects and
    #     zero overlay duplicate/invalid on BOTH sides;
    #   - when OVERLAY_BURST is set: the full burst completed on BOTH sides.
    a_relay_first=0
    b_relay_first=0
    [[ "$A_INGRESS" == relay:* ]] && a_relay_first=1
    [[ "$B_INGRESS" == relay:* ]] && b_relay_first=1
    read -r A_DROPS A_DROP_BYTES < <(python3 -c "
import json,sys
try:
    d=json.load(open('$ROUND_DIR/node-a.status.json'))
    s=d.get('stats',{})
    drops=s['outbound_drops']
    if not isinstance(drops, dict): raise ValueError('outbound_drops schema')
    packets=sum(int(v['packets']) for v in drops.values())
    bytes_=sum(int(v['bytes']) for v in drops.values())
    print(packets, bytes_)
except Exception:
    print('-1 -1')")
    read -r B_DROPS B_DROP_BYTES < <(python3 -c "
import json,sys
try:
    d=json.load(open('$ROUND_DIR/node-b.status.json'))
    s=d.get('stats',{})
    drops=s['outbound_drops']
    if not isinstance(drops, dict): raise ValueError('outbound_drops schema')
    packets=sum(int(v['packets']) for v in drops.values())
    bytes_=sum(int(v['bytes']) for v in drops.values())
    print(packets, bytes_)
except Exception:
    print('-1 -1')")
    A_REPLAY=$(grep -c 'replay detected' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_REPLAY=$(grep -c 'replay detected' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_INVALID=$(grep -c 'overlay_payload_invalid' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_INVALID=$(grep -c 'overlay_payload_invalid' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_BURST=$(grep -c 'overlay_burst_complete' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_BURST=$(grep -c 'overlay_burst_complete' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_BURST_BAD=$(grep -c 'overlay_burst_incomplete' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_BURST_BAD=$(grep -c 'overlay_burst_incomplete' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_TASKS_OK=$(node_task_health_ok "$ROUND_DIR/node-a.status.json")
    B_TASKS_OK=$(node_task_health_ok "$ROUND_DIR/node-b.status.json")
    BURST_OK=1
    if [[ "$OVERLAY_BURST" -gt 0 ]]; then
      [[ "$A_BURST" -ge 1 && "$B_BURST" -ge 1 && "$A_BURST_BAD" -eq 0 && "$B_BURST_BAD" -eq 0 ]] || BURST_OK=0
    fi
    relay_direct_ok=0
    if [[ "$A_DIRECT" -eq 0 && "$B_DIRECT" -eq 0 ]]; then
      relay_direct_ok=1
    elif [[ "$a_relay_first" -eq 1 && "$b_relay_first" -eq 1 && "$A_RELAY_CONFIRMED" -ge 1 && "$B_RELAY_CONFIRMED" -ge 1 ]]; then
      relay_direct_ok=1
    fi
    if [[ "$STATUS_SCHEMA_OK" -eq 1 && "$METRICS_SCHEMA_OK" -eq 1 && "$DELTA_OK" -eq 1 \
          && "$BUDGET_EVIDENCE_OK" -eq 1 \
          && "$EVIDENCE_PASS" -eq 1 \
          && "$overlay_ok" -eq 1 && "$relay_direct_ok" -eq 1 \
          && "$A_RELAY_CONFIRMED" -ge 1 && "$B_RELAY_CONFIRMED" -ge 1 \
          && "$a_relay_first" -eq 1 && "$b_relay_first" -eq 1 \
          && "$A_DIRECT_FIRST_REMAINING" -ge 0 && "$A_DIRECT_FIRST_REMAINING" -le 5000 \
          && "$B_DIRECT_FIRST_REMAINING" -ge 0 && "$B_DIRECT_FIRST_REMAINING" -le 5000 \
          && "$A_BUDGET_DIRECT_FIRST_REMAINING" -eq "$PAIRED_DIRECT_FIRST_REMAINING" \
          && "$B_BUDGET_DIRECT_FIRST_REMAINING" -eq "$PAIRED_DIRECT_FIRST_REMAINING" \
          && "$A_BUDGET" -eq $((3000 + A_BUDGET_DIRECT_FIRST_REMAINING)) \
          && "$B_BUDGET" -eq $((3000 + B_BUDGET_DIRECT_FIRST_REMAINING)) \
          && "$A_DELTA" -ge 0 && "$A_DELTA" -le "$A_BUDGET" \
          && "$B_DELTA" -ge 0 && "$B_DELTA" -le "$B_BUDGET" \
          && "$A_DROPS" -eq 0 && "$B_DROPS" -eq 0 \
          && "$A_REPLAY" -eq 0 && "$B_REPLAY" -eq 0 \
          && "$A_INVALID" -eq 0 && "$B_INVALID" -eq 0 \
          && "$A_STATUS_SEEN_200" -eq 1 && "$B_STATUS_SEEN_200" -eq 1 \
          && "$A_STATUS_ALWAYS_200" -eq 1 && "$B_STATUS_ALWAYS_200" -eq 1 \
          && "$A_TASKS_OK" -eq 1 && "$B_TASKS_OK" -eq 1 \
          && "$BURST_OK" -eq 1 ]]; then
      echo "[nat-sim] ROUND $round: PASS relay_first_evidence overlay_ok=1 a_direct=$A_DIRECT b_direct=$B_DIRECT a_overlay=$A_OVERLAY b_overlay=$B_OVERLAY a_relay_confirmed=$A_RELAY_CONFIRMED b_relay_confirmed=$B_RELAY_CONFIRMED a_ingress=${A_INGRESS:-none} b_ingress=${B_INGRESS:-none} a_delta_ms=$A_DELTA b_delta_ms=$B_DELTA a_budget_ms=$A_BUDGET b_budget_ms=$B_BUDGET a_direct_first_remaining_ms=$A_DIRECT_FIRST_REMAINING b_direct_first_remaining_ms=$B_DIRECT_FIRST_REMAINING a_budget_direct_first_remaining_ms=$A_BUDGET_DIRECT_FIRST_REMAINING b_budget_direct_first_remaining_ms=$B_BUDGET_DIRECT_FIRST_REMAINING slo_base_ms=3000 sum_delta_ms=$SUM_DELTA drops_a=$A_DROPS drops_b=$B_DROPS replay_a=$A_REPLAY replay_b=$B_REPLAY invalid_a=$A_INVALID invalid_b=$B_INVALID burst_a=$A_BURST burst_b=$B_BURST status_http_200_a=$A_STATUS_200_COUNT/$A_STATUS_SAMPLE_COUNT status_http_200_b=$B_STATUS_200_COUNT/$B_STATUS_SAMPLE_COUNT task_leak_a=$((1 - A_TASKS_OK)) task_leak_b=$((1 - B_TASKS_OK)) elapsed_ms=$ELAPSED_MS failure_reason=${FAIL_CODE:-none} evidence=$ROUND_DIR/evidence.log"
    else
      RELAY_REASON=relay_business_gate_failed
      if [[ "$A_DIRECT" -ne 0 || "$B_DIRECT" -ne 0 ]]; then
        RELAY_REASON=relay_direct_violation
      elif [[ "$A_RELAY_CONFIRMED" -lt 1 || "$B_RELAY_CONFIRMED" -lt 1 ]]; then
        RELAY_REASON=relay_confirmation_missing
      elif [[ "$a_relay_first" -ne 1 || "$b_relay_first" -ne 1 ]]; then
        RELAY_REASON=first_usable_path_mismatch
      elif [[ "$BUDGET_EVIDENCE_OK" -ne 1 ]]; then
        RELAY_REASON=evidence_parser_loss
      elif [[ "$DELTA_OK" -ne 1 || "$A_DELTA" -lt 0 || "$B_DELTA" -lt 0 ]]; then
        RELAY_REASON=first_usable_delta_missing
      elif [[ "$A_DELTA" -gt "$A_BUDGET" || "$B_DELTA" -gt "$B_BUDGET" ]]; then
        RELAY_REASON=relay_first_slo_exceeded
      elif [[ "$A_DROPS" -ne 0 || "$B_DROPS" -ne 0 ]]; then
        RELAY_REASON=outbound_drop
      elif [[ "$A_REPLAY" -ne 0 || "$B_REPLAY" -ne 0 ]]; then
        RELAY_REASON=replay_detected
      elif [[ "$A_INVALID" -ne 0 || "$B_INVALID" -ne 0 ]]; then
        RELAY_REASON=overlay_invalid
      elif [[ "$A_TASKS_OK" -ne 1 || "$B_TASKS_OK" -ne 1 ]]; then
        RELAY_REASON=critical_tasks_unhealthy
      elif [[ "$A_STATUS_ALWAYS_200" -ne 1 || "$B_STATUS_ALWAYS_200" -ne 1 ]]; then
        RELAY_REASON=status_http_failure
      elif [[ "$BURST_OK" -ne 1 ]]; then
        RELAY_REASON=overlay_burst_incomplete
      elif [[ "$overlay_ok" -ne 1 ]]; then
        RELAY_REASON=overlay_verification_failed
      fi
      echo "[nat-sim] ROUND $round: FAIL reason_code=$RELAY_REASON relay_first_evidence overlay_ok=$overlay_ok a_direct=$A_DIRECT b_direct=$B_DIRECT a_overlay=$A_OVERLAY b_overlay=$B_OVERLAY a_relay_confirmed=$A_RELAY_CONFIRMED b_relay_confirmed=$B_RELAY_CONFIRMED a_ingress=${A_INGRESS:-none} b_ingress=${B_INGRESS:-none} a_delta_ms=$A_DELTA b_delta_ms=$B_DELTA a_budget_ms=$A_BUDGET b_budget_ms=$B_BUDGET a_direct_first_remaining_ms=$A_DIRECT_FIRST_REMAINING b_direct_first_remaining_ms=$B_DIRECT_FIRST_REMAINING a_budget_direct_first_remaining_ms=$A_BUDGET_DIRECT_FIRST_REMAINING b_budget_direct_first_remaining_ms=$B_BUDGET_DIRECT_FIRST_REMAINING slo_base_ms=3000 sum_delta_ms=$SUM_DELTA drops_a=$A_DROPS drops_b=$B_DROPS replay_a=$A_REPLAY replay_b=$B_REPLAY invalid_a=$A_INVALID invalid_b=$B_INVALID burst_a=$A_BURST burst_b=$B_BURST burst_bad_a=$A_BURST_BAD burst_bad_b=$B_BURST_BAD status_http_200_a=$A_STATUS_200_COUNT/$A_STATUS_SAMPLE_COUNT status_http_200_b=$B_STATUS_200_COUNT/$B_STATUS_SAMPLE_COUNT status_always_200_a=$A_STATUS_ALWAYS_200 status_always_200_b=$B_STATUS_ALWAYS_200 task_health_a=$A_TASKS_OK task_health_b=$B_TASKS_OK elapsed_ms=$ELAPSED_MS failure_reason=${FAIL_CODE:-none} (strict relay-first evidence required: both RelayPeerConfirmed, ingress=relay:*, per-daemon delta <= paired maximum remaining DirectFirst protection + 3000ms, zero drops/replay/invalid, burst complete, status always HTTP 200, no supervised task exit)"
      round_fail "$RELAY_REASON" 1
    fi
  elif [[ "$MODE" == "hard-hard" || "$MODE" == normal ]]; then
    read -r A_DROPS A_DROP_BYTES < <(python3 -c "
import json
try:
    drops=json.load(open('$ROUND_DIR/node-a.status.json')).get('stats',{})['outbound_drops']
    print(sum(int(v['packets']) for v in drops.values()), sum(int(v['bytes']) for v in drops.values()))
except Exception:
    print('-1 -1')")
    read -r B_DROPS B_DROP_BYTES < <(python3 -c "
import json
try:
    drops=json.load(open('$ROUND_DIR/node-b.status.json')).get('stats',{})['outbound_drops']
    print(sum(int(v['packets']) for v in drops.values()), sum(int(v['bytes']) for v in drops.values()))
except Exception:
    print('-1 -1')")
    A_REPLAY=$(grep -c 'replay detected' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_REPLAY=$(grep -c 'replay detected' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_INVALID=$(grep -c 'overlay_payload_invalid' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_INVALID=$(grep -c 'overlay_payload_invalid' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_TASKS_OK=$(node_task_health_ok "$ROUND_DIR/node-a.status.json")
    B_TASKS_OK=$(node_task_health_ok "$ROUND_DIR/node-b.status.json")
    A_HARD_HARD=$(grep -c 'event="hard_hard_attempt_report"' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_HARD_HARD=$(grep -c 'event="hard_hard_attempt_report"' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    REPLAY_POLICY_OK=0
    if [[ "$ALLOW_REPLAY_REJECTS" == "0" && "$A_REPLAY" -eq 0 && "$B_REPLAY" -eq 0 ]]; then
      REPLAY_POLICY_OK=1
    elif [[ "$ALLOW_REPLAY_REJECTS" == "1" && $((A_REPLAY + B_REPLAY)) -gt 0 ]]; then
      REPLAY_POLICY_OK=1
    fi
    ATTEMPTS_OK=0
    if [[ "$MODE" == normal || ( "$A_HARD_HARD" -ge 1 && "$B_HARD_HARD" -ge 1 ) ]]; then ATTEMPTS_OK=1; fi
    OBSERVATION_OK=1
    if [[ "$MODE" == normal && "$SECONDS" -lt "$NORMAL_OBSERVE_UNTIL" ]]; then OBSERVATION_OK=0; fi
    outcome="relay_fallback"
    if [[ "$EXPECTED_PATH" == "direct" ]]; then
      outcome="direct_first_usable"
    elif [[ "$EXPECTED_PATH" == mixed ]]; then
      outcome="mixed_first_usable"
    elif [[ "$A_DIRECT" -gt 0 && "$B_DIRECT" -gt 0 ]]; then
      outcome="relay_then_direct"
    fi
    if [[ "$STATUS_SCHEMA_OK" -eq 1 && "$METRICS_SCHEMA_OK" -eq 1 \
          && "$EVIDENCE_PASS" -eq 1 && "$overlay_ok" -eq 1 \
          && "$A_STATUS_ALWAYS_200" -eq 1 && "$B_STATUS_ALWAYS_200" -eq 1 \
          && "$A_TASKS_OK" -eq 1 && "$B_TASKS_OK" -eq 1 \
          && "$ATTEMPTS_OK" -eq 1 && "$OBSERVATION_OK" -eq 1 \
          && "$A_DROPS" -eq 0 && "$B_DROPS" -eq 0 \
          && "$REPLAY_POLICY_OK" -eq 1 \
          && "$A_INVALID" -eq 0 && "$B_INVALID" -eq 0 ]]; then
      echo "[nat-sim] ROUND $round: PASS traversal_mode=$MODE outcome=$outcome first_path=$EXPECTED_PATH overlay_ok=$overlay_ok a_direct=$A_DIRECT b_direct=$B_DIRECT a_ingress=${A_INGRESS:-none} b_ingress=${B_INGRESS:-none} hard_hard_a=$A_HARD_HARD hard_hard_b=$B_HARD_HARD drops_a=$A_DROPS drops_b=$B_DROPS replay_a=$A_REPLAY replay_b=$B_REPLAY invalid_a=$A_INVALID invalid_b=$B_INVALID elapsed_ms=$ELAPSED_MS evidence=$ROUND_DIR/nat-evidence.json"
    else
      EXPERIMENT_REASON=$(normal_round_failure_reason)
      echo "[nat-sim] ROUND $round: FAIL reason_code=$EXPERIMENT_REASON traversal_mode=$MODE outcome=$outcome first_path=$EXPECTED_PATH overlay_ok=$overlay_ok a_direct=$A_DIRECT b_direct=$B_DIRECT a_ingress=${A_INGRESS:-none} b_ingress=${B_INGRESS:-none} hard_hard_a=$A_HARD_HARD hard_hard_b=$B_HARD_HARD drops_a=$A_DROPS drops_b=$B_DROPS replay_a=$A_REPLAY replay_b=$B_REPLAY invalid_a=$A_INVALID invalid_b=$B_INVALID elapsed_ms=$ELAPSED_MS evidence=$ROUND_DIR/nat-evidence.json" >&2
      round_fail "$EXPERIMENT_REASON" 1
    fi
  else
    # A single-sided Direct, Relay confirmation after the first Direct business
    # ingress, unverified Direct business ingress, loss/replay/invalid packets,
    # or a missing/slow relay-ready-to-business delta is a failure. The
    # Direct-only overlay generator intentionally does not create Relay
    # business traffic.
    read -r A_DROPS A_DROP_BYTES < <(python3 -c "
import json,sys
try:
    d=json.load(open('$ROUND_DIR/node-a.status.json'))
    drops=d.get('stats',{})['outbound_drops']
    print(sum(int(v['packets']) for v in drops.values()), sum(int(v['bytes']) for v in drops.values()))
except Exception:
    print('-1 -1')")
    read -r B_DROPS B_DROP_BYTES < <(python3 -c "
import json,sys
try:
    d=json.load(open('$ROUND_DIR/node-b.status.json'))
    drops=d.get('stats',{})['outbound_drops']
    print(sum(int(v['packets']) for v in drops.values()), sum(int(v['bytes']) for v in drops.values()))
except Exception:
    print('-1 -1')")
    A_REPLAY=$(grep -c 'replay detected' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_REPLAY=$(grep -c 'replay detected' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_INVALID=$(grep -c 'overlay_payload_invalid' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_INVALID=$(grep -c 'overlay_payload_invalid' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    A_RELAY_CONFIRMED_TMS=$(node_event_tms "$ROUND_DIR/node-a.log" relay_peer_confirmed)
    B_RELAY_CONFIRMED_TMS=$(node_event_tms "$ROUND_DIR/node-b.log" relay_peer_confirmed)
    A_DIRECT_PROMOTED_TMS=$(node_event_tms "$ROUND_DIR/node-a.log" direct_promoted)
    B_DIRECT_PROMOTED_TMS=$(node_event_tms "$ROUND_DIR/node-b.log" direct_promoted)
    A_DIRECT_BUSINESS_TMS=$(node_event_tms "$ROUND_DIR/node-a.log" first_real_business_ingress)
    B_DIRECT_BUSINESS_TMS=$(node_event_tms "$ROUND_DIR/node-b.log" first_real_business_ingress)
    read -r A_ORDER_TIMESTAMPS_OK A_DIRECT_BEFORE_BUSINESS A_RELAY_BEFORE_BUSINESS < <(
      python3 "$ROOT_DIR/scripts/nat-sim/direct_order.py" \
        "$A_DIRECT_PROMOTED_TMS" "$A_RELAY_CONFIRMED_TMS" "$A_DIRECT_BUSINESS_TMS"
    )
    read -r B_ORDER_TIMESTAMPS_OK B_DIRECT_BEFORE_BUSINESS B_RELAY_BEFORE_BUSINESS < <(
      python3 "$ROOT_DIR/scripts/nat-sim/direct_order.py" \
        "$B_DIRECT_PROMOTED_TMS" "$B_RELAY_CONFIRMED_TMS" "$B_DIRECT_BUSINESS_TMS"
    )
    direct_order_timestamps_ok=1
    if [[ "$A_ORDER_TIMESTAMPS_OK" -ne 1 || "$B_ORDER_TIMESTAMPS_OK" -ne 1 ]]; then
      direct_order_timestamps_ok=0
    fi
    direct_before_business_ok=1
    if [[ "$A_DIRECT_BEFORE_BUSINESS" -ne 1 || "$B_DIRECT_BEFORE_BUSINESS" -ne 1 ]]; then
      direct_before_business_ok=0
    fi
    relay_before_direct_business_ok=1
    if [[ "$A_RELAY_BEFORE_BUSINESS" -ne 1 || "$B_RELAY_BEFORE_BUSINESS" -ne 1 ]]; then
      relay_before_direct_business_ok=0
    fi
    a_direct_business=0
    b_direct_business=0
    [[ "$A_INGRESS" == "direct" ]] && a_direct_business=1
    [[ "$B_INGRESS" == "direct" ]] && b_direct_business=1
    if [[ "$direct_ok" -eq 1 && "$STATUS_SCHEMA_OK" -eq 1 && "$METRICS_SCHEMA_OK" -eq 1 \
          && "$DELTA_OK" -eq 1 && "$A_BUDGET" -eq 3000 && "$B_BUDGET" -eq 3000 \
          && "$A_DELTA" -ge 0 && "$A_DELTA" -le "$A_BUDGET" \
          && "$B_DELTA" -ge 0 && "$B_DELTA" -le "$B_BUDGET" \
          && "$A_RELAY_CONFIRMED" -ge 1 && "$B_RELAY_CONFIRMED" -ge 1 \
          && "$direct_order_timestamps_ok" -eq 1 \
          && "$direct_before_business_ok" -eq 1 \
          && "$relay_before_direct_business_ok" -eq 1 \
          && "$a_direct_business" -eq 1 && "$b_direct_business" -eq 1 \
          && "$A_DROPS" -eq 0 && "$B_DROPS" -eq 0 \
          && "$A_REPLAY" -eq 0 && "$B_REPLAY" -eq 0 \
          && "$A_INVALID" -eq 0 && "$B_INVALID" -eq 0 ]]; then
      echo "[nat-sim] ROUND $round: PASS both_direct relay_before_direct_business=1 a_relay_confirmed_t_ms=$A_RELAY_CONFIRMED_TMS b_relay_confirmed_t_ms=$B_RELAY_CONFIRMED_TMS a_direct_promoted_t_ms=$A_DIRECT_PROMOTED_TMS b_direct_promoted_t_ms=$B_DIRECT_PROMOTED_TMS a_direct_business_t_ms=$A_DIRECT_BUSINESS_TMS b_direct_business_t_ms=$B_DIRECT_BUSINESS_TMS a_delta_ms=$A_DELTA b_delta_ms=$B_DELTA sum_delta_ms=$SUM_DELTA a_ingress=${A_INGRESS:-none} b_ingress=${B_INGRESS:-none} elapsed_ms=$ELAPSED_MS failure_reason=${FAIL_CODE:-none} (a_direct=$A_DIRECT b_direct=$B_DIRECT) a_overlay=$A_OVERLAY b_overlay=$B_OVERLAY evidence=$ROUND_DIR/evidence.log"
    else
      if [[ "$EVIDENCE_PASS" -ne 1 ]]; then
        DIRECT_REASON="${EVIDENCE_REASON:-component_evidence_invalid}"
      elif [[ "$direct_ok" -ne 1 ]]; then
        DIRECT_REASON="direct_overlay_unverified"
      elif [[ "$DELTA_OK" -ne 1 || "$A_DELTA" -lt 0 || "$B_DELTA" -lt 0 ]]; then
        DIRECT_REASON="first_usable_delta_missing"
      elif [[ "$A_BUDGET" -ne 3000 || "$B_BUDGET" -ne 3000 ]]; then
        DIRECT_REASON="evidence_parser_loss"
      elif [[ "$A_DELTA" -gt "$A_BUDGET" || "$B_DELTA" -gt "$B_BUDGET" ]]; then
        DIRECT_REASON="relay_first_slo_exceeded"
      elif [[ "$A_RELAY_CONFIRMED" -lt 1 || "$B_RELAY_CONFIRMED" -lt 1 ]]; then
        DIRECT_REASON="relay_confirmation_missing"
      elif [[ "$direct_order_timestamps_ok" -ne 1 ]]; then
        DIRECT_REASON="direct_order_timestamps_missing"
      elif [[ "$direct_before_business_ok" -ne 1 ]]; then
        DIRECT_REASON="direct_business_before_direct_promotion"
      elif [[ "$relay_before_direct_business_ok" -ne 1 ]]; then
        DIRECT_REASON="relay_not_confirmed_before_direct_business"
      elif [[ "$a_direct_business" -ne 1 || "$b_direct_business" -ne 1 ]]; then
        DIRECT_REASON="direct_business_ingress_missing"
      elif [[ "$A_DROPS" -ne 0 || "$B_DROPS" -ne 0 ]]; then
        DIRECT_REASON="outbound_drop"
      elif [[ "$A_REPLAY" -ne 0 || "$B_REPLAY" -ne 0 ]]; then
        DIRECT_REASON="replay_detected"
      elif [[ "$A_INVALID" -ne 0 || "$B_INVALID" -ne 0 ]]; then
        DIRECT_REASON="overlay_invalid"
      elif [[ "$STATUS_SCHEMA_OK" -ne 1 ]]; then
        DIRECT_REASON="status_schema_invalid"
      else
        DIRECT_REASON="metrics_schema_invalid"
      fi
      echo "[nat-sim] ROUND $round: FAIL reason_code=$DIRECT_REASON a_direct=$A_DIRECT b_direct=$B_DIRECT a_overlay=$A_OVERLAY b_overlay=$B_OVERLAY a_relay_confirmed=$A_RELAY_CONFIRMED b_relay_confirmed=$B_RELAY_CONFIRMED a_ingress=${A_INGRESS:-none} b_ingress=${B_INGRESS:-none} a_delta_ms=$A_DELTA b_delta_ms=$B_DELTA sum_delta_ms=$SUM_DELTA drops_a=$A_DROPS drops_b=$B_DROPS replay_a=$A_REPLAY replay_b=$B_REPLAY invalid_a=$A_INVALID invalid_b=$B_INVALID elapsed_ms=$ELAPSED_MS failure_reason=${FAIL_CODE:-none} evidence=$ROUND_DIR/evidence.log"
      round_fail "$DIRECT_REASON" 1
    fi
  fi

  # Relay resilience scenarios remain deterministic in relay-only mode and
  # are also available to the Hard↔Hard experiment (where the manifest keeps
  # the observed first path instead of claiming Relay was the only path).
  if [[ ( "$MODE" == "relay-only" || "$MODE" == "hard-hard" ) && "$RELAY_KILL_RESTART" == "1" ]]; then
    # Kill the active relay and restart it on the same port: the daemon must
    # reconnect and the encrypted overlay must recover (verified round trips
    # continue growing) within the window.
    A_BEFORE=$(grep -c 'overlay_payload_verified' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
    B_BEFORE=$(grep -c 'overlay_payload_verified' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
    kill "${RELAY_PIDS[0]}" 2>/dev/null || true
    if wait "${RELAY_PIDS[0]}" 2>/dev/null; then RELAY_WAIT_STATUS=0; else RELAY_WAIT_STATUS=$?; fi
    round_record_wait "${RELAY_PIDS[0]}" "$RELAY_WAIT_STATUS"
    deadline_pause 1 || true
    KEYRING_JSON="{\"relay-sim\":\"$RELAY_PUB\"}"
    RELAY_AUDIENCE="relay-sim" RELAY_REGION="local" \
      python3 "$ROOT_DIR/scripts/nat-sim/launch_identity.py" exec \
      --artifact-set "$ARTIFACT_SET" --component relay --role relay-1-restart-1 \
      --record "$ROUND_DIR/launches/relay-1-restart-1.json" \
      --env-key RELAY_AUDIENCE --env-key RELAY_REGION -- \
      -bind "127.0.0.1:$RELAY_PORT" \
      -ticket-keyring "$KEYRING_JSON" -require-auth -allow-insecure-plaintext \
      -metrics-bind "127.0.0.1:$RELAY_METRICS_PORT" \
      -forward-delay "${RELAY_DELAY_MS}ms" \
      >"$ROUND_DIR/relay-restarted.log" 2>&1 &
    RELAY_PIDS[0]=$!
    round_register_process relay-1-restart-1 "${RELAY_PIDS[0]}"
    recovered=0
    while (( SECONDS < OVERLAY_DEADLINE )); do
      A_AFTER=$(grep -c 'overlay_payload_verified' "$ROUND_DIR/node-a.log" 2>/dev/null || true)
      B_AFTER=$(grep -c 'overlay_payload_verified' "$ROUND_DIR/node-b.log" 2>/dev/null || true)
      if [[ "$A_AFTER" -gt "$A_BEFORE" && "$B_AFTER" -gt "$B_BEFORE" ]]; then
        recovered=1
        break
      fi
      deadline_pause 0.5 "$OVERLAY_DEADLINE" || break
    done
    if [[ "$recovered" -eq 1 ]]; then
      echo "[nat-sim] ROUND $round: PASS relay_kill_restart_recovery overlay_before=$A_BEFORE after_a=$A_AFTER"
    else
      echo "[nat-sim] ROUND $round: FAIL relay_kill_restart_recovery (overlay did not recover after relay restart)"
      round_fail relay_kill_restart_recovery_failed 1
    fi
  fi

  if [[ ( "$MODE" == "relay-only" || "$MODE" == "hard-hard" ) && "$RELAY_FAILOVER" == "1" && "$RELAY_COUNT" -ge 2 ]]; then
    # Kill the ACTIVE relay (the one the daemons confirmed on); with another
    # candidate in the catalog the daemon must fail over, re-probe and
    # re-confirm on the replacement relay, and the overlay must keep running.
    # Capture line offsets before the kill so old business traffic cannot be
    # mistaken for post-failover recovery.
    A_FAILOVER_START_LINE=$(($(wc -l < "$ROUND_DIR/node-a.log") + 1))
    B_FAILOVER_START_LINE=$(($(wc -l < "$ROUND_DIR/node-b.log") + 1))
    ACTIVE_ENDPOINT=$(node_relay_confirmed_endpoints "$ROUND_DIR/node-a.log" | head -1 || true)
    if [[ -z "$ACTIVE_ENDPOINT" ]]; then
      echo "[nat-sim] ROUND $round: FAIL relay_failover (could not determine the active relay endpoint)"
      round_fail relay_failover_active_endpoint_missing 1
    else
      ACTIVE_PORT=$(printf '%s' "$ACTIVE_ENDPOINT" | grep -oE '[0-9]+$')
      killed=0
      for idx in $(seq 1 "$RELAY_COUNT"); do
        R_PORT=$((RELAY_PORT + idx - 1))
        if [[ "$R_PORT" == "$ACTIVE_PORT" ]]; then
          kill "${RELAY_PIDS[$((idx - 1))]}" 2>/dev/null || true
          if wait "${RELAY_PIDS[$((idx - 1))]}" 2>/dev/null; then RELAY_WAIT_STATUS=0; else RELAY_WAIT_STATUS=$?; fi
          round_record_wait "${RELAY_PIDS[$((idx - 1))]}" "$RELAY_WAIT_STATUS"
          killed=1
          break
        fi
      done
      if [[ "$killed" -eq 0 ]]; then
        echo "[nat-sim] ROUND $round: FAIL relay_failover (active relay $ACTIVE_ENDPOINT not among the started relays)"
        round_fail relay_failover_active_endpoint_not_owned 1
      else
        re_confirmed=0
        while (( SECONDS < OVERLAY_DEADLINE )); do
          A_REPLACEMENT=$(node_replacement_relay_endpoint "$ROUND_DIR/node-a.log" "$ACTIVE_ENDPOINT")
          B_REPLACEMENT=$(node_replacement_relay_endpoint "$ROUND_DIR/node-b.log" "$ACTIVE_ENDPOINT")
          A_POST_INGRESS=$(node_post_failover_relay_ingress "$ROUND_DIR/node-a.log" "$A_FAILOVER_START_LINE" "$A_REPLACEMENT")
          B_POST_INGRESS=$(node_post_failover_relay_ingress "$ROUND_DIR/node-b.log" "$B_FAILOVER_START_LINE" "$B_REPLACEMENT")
          if [[ -n "$A_REPLACEMENT" && "$A_REPLACEMENT" == "$B_REPLACEMENT" \
                && -n "$A_POST_INGRESS" && -n "$B_POST_INGRESS" ]]; then
            re_confirmed=1
            break
          fi
          deadline_pause 0.5 "$OVERLAY_DEADLINE" || break
        done
        if [[ "$re_confirmed" -eq 1 ]]; then
          echo "[nat-sim] ROUND $round: PASS relay_failover_reconfirmed active=$ACTIVE_ENDPOINT replacement=$A_REPLACEMENT post_ingress_a=$A_POST_INGRESS post_ingress_b=$B_POST_INGRESS"
        else
          echo "[nat-sim] ROUND $round: FAIL reason_code=relay_failover_no_replacement_business active=$ACTIVE_ENDPOINT replacement_a=${A_REPLACEMENT:-none} replacement_b=${B_REPLACEMENT:-none} post_ingress_a=${A_POST_INGRESS:-none} post_ingress_b=${B_POST_INGRESS:-none}"
          round_fail relay_failover_no_replacement_business 1
        fi
      fi
    fi
  fi

  # Also check for daemon crashes before tearing down and preserve structured
  # process-exit evidence so the classifier does not infer lifecycle from text.
  if ! kill -0 "$NODE_A_PID" 2>/dev/null; then
    write_process_exit_readiness a "$NODE_A_PID" "$NODE_A_RUNTIME/p2wlan-daemon.diag-auth" "$ROUND_DIR/node-a.final.readiness.json"
    echo "[nat-sim] ROUND $round: FAIL reason_code=daemon_process_exited side=a stage=final"
    round_fail daemon_process_exited 1
  fi
  if ! kill -0 "$NODE_B_PID" 2>/dev/null; then
    write_process_exit_readiness b "$NODE_B_PID" "$NODE_B_RUNTIME/p2wlan-daemon.diag-auth" "$ROUND_DIR/node-b.final.readiness.json"
    echo "[nat-sim] ROUND $round: FAIL reason_code=daemon_process_exited side=b stage=final"
    round_fail daemon_process_exited 1
  fi

  _ROUND_NORMAL_TAIL_READY=1
  finish_round
  sleep 0.5
done

echo "[nat-sim] base dir: $BASE_DIR"
# p95 of the per-round summed relay-ready -> usable deltas (monotonic, ms).
if [[ "${#DELTA_SUMS[@]}" -gt 0 ]]; then
  DELTA_P95=$(printf '%s\n' "${DELTA_SUMS[@]}" | sort -n | python3 -c 'import sys,math; vals=[int(x) for x in sys.stdin]; n=len(vals); idx=max(0, min(n-1, math.ceil(0.95*n)-1)); print(vals[idx])')
  DELTA_MEAN=$(printf '%s\n' "${DELTA_SUMS[@]}" | awk '{s+=$1; n++} END {print (n>0 ? int(s/n) : 0)}')
  echo "[nat-sim] delta_sum_ms rounds=${#DELTA_SUMS[@]} mean=$DELTA_MEAN p95=$DELTA_P95 values=${DELTA_SUMS[*]}"
fi
if [[ "${#FAILURE_CODES[@]}" -gt 0 ]]; then
  echo "[nat-sim] failure reason_codes seen: ${FAILURE_CODES[*]}"
fi
echo "[nat-sim] RESULT: $([ "$overall" -eq 0 ] && echo PASS || echo FAIL)"
exit $overall
