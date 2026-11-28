#!/usr/bin/env bash
# R1-01A bounded regression suite. Uses an isolated PostgreSQL container and
# never contacts real SMS or production services.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
FRONTEND="$(cd "$HERE/../.." && pwd)"
REPO="$(cd "$FRONTEND/.." && pwd)"
MIGRATIONS="$FRONTEND/supabase/migrations"
PORT="${MIRAUNI_PG_PORT:-55433}"
CONTAINER="mirauni-r1a-regression-$$"
DB=mirauni_r1a_regression
export PGPASSWORD=test

cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

pq() {
  psql -h 127.0.0.1 -p "$PORT" -U postgres -d "$DB" -v ON_ERROR_STOP=1 "$@"
}

echo "== starting isolated PostgreSQL =="
docker run -d --name "$CONTAINER" -e POSTGRES_PASSWORD=test -e POSTGRES_DB="$DB" -p "127.0.0.1:${PORT}:5432" postgres:16 >/dev/null

for _ in $(seq 1 30); do
  pg_isready -h 127.0.0.1 -p "$PORT" -U postgres >/dev/null 2>&1 && break
  sleep 1
done
pg_isready -h 127.0.0.1 -p "$PORT" -U postgres >/dev/null

echo "== replaying migrations =="
pq -q -f "$HERE/bootstrap-roles.sql"
for f in \
  20251226_legacy_schema_baseline.sql \
  20260108_add_has_password.sql \
  20260602_security_and_admin_fixes.sql \
  20260603_create_mirauni_projects.sql \
  20260603000001_lockdown_mirauni_projects_privileges.sql \
  20260604_create_seo_url_push_queue.sql \
  20260910090644_targeted_closeout_fixes_20260910.sql \
  20260911030442_project_square_curated_v1.sql \
  20261110_task_templates_enable_rls.sql \
  20261128140000_auth_sms_abuse_containment.sql \
  20261128150000_auth_containment_postaudit.sql \
  20261128160000_auth_micro_remediation.sql; do
  pq -q -f "$MIGRATIONS/$f"
done

echo "== RPC regression assertions =="
pq -f "$HERE/rpc-regression.sql"

echo "== concurrent one-time consumption =="
pq -q -c "TRUNCATE public.sms_codes, public.auth_rate_limits; INSERT INTO public.sms_codes(phone,code,expires_at) VALUES('13900000009','777777',now()+interval '10 minutes');"
NOW="$(pq -At -q -c 'SELECT now()::text')"
pq -At -c "SELECT ok FROM public.verify_sms_code('13900000009','777777','ip-concurrent',true,'$NOW'::timestamptz)" >"$HERE/.conc-verify-1" &
P1=$!
pq -At -c "SELECT ok FROM public.verify_sms_code('13900000009','777777','ip-concurrent',true,'$NOW'::timestamptz)" >"$HERE/.conc-verify-2" &
P2=$!
wait "$P1"; wait "$P2"
OK_COUNT="$(cat "$HERE/.conc-verify-1" "$HERE/.conc-verify-2" | grep -c '^t$' || true)"
rm -f "$HERE/.conc-verify-1" "$HERE/.conc-verify-2"
[ "$OK_COUNT" = "1" ] || { echo "FAIL concurrent verify: ok_count=$OK_COUNT"; exit 1; }
echo "PASS concurrent verify: exactly one success"

echo "== concurrent SMS reservation =="
pq -q -c "TRUNCATE public.auth_rate_limits;"
NOW="$(pq -At -q -c 'SELECT now()::text')"
pq -At -c "SELECT allowed FROM public.reserve_sms_send('13910000009','ip-concurrent','$NOW'::timestamptz)" >"$HERE/.conc-send-1" &
S1=$!
pq -At -c "SELECT allowed FROM public.reserve_sms_send('13910000009','ip-concurrent','$NOW'::timestamptz)" >"$HERE/.conc-send-2" &
S2=$!
wait "$S1"; wait "$S2"
SEND_COUNT="$(cat "$HERE/.conc-send-1" "$HERE/.conc-send-2" | grep -c '^t$' || true)"
rm -f "$HERE/.conc-send-1" "$HERE/.conc-send-2"
[ "$SEND_COUNT" = "1" ] || { echo "FAIL concurrent send reservation: allowed_count=$SEND_COUNT"; exit 1; }
echo "PASS concurrent send reservation: exactly one allowed"

echo "== restart persistence =="
pq -q -c "TRUNCATE public.sms_codes, public.auth_rate_limits; INSERT INTO public.sms_codes(phone,code,expires_at) VALUES('13900000010','888888',now()+interval '10 minutes');"
for i in 1 2 3 4 5; do
  pq -q -c "SELECT reason FROM public.verify_sms_code('13900000010','000000','ip-restart',true,now()+interval '$i seconds')" >/dev/null
done
pq -q -c "SELECT allowed FROM public.reserve_sms_send('13910000010','ip-restart',now())" >/dev/null
docker restart "$CONTAINER" >/dev/null
for _ in $(seq 1 30); do
  pg_isready -h 127.0.0.1 -p "$PORT" -U postgres >/dev/null 2>&1 && break
  sleep 1
done
LOCKED="$(pq -At -q -c "SELECT reason FROM public.verify_sms_code('13900000010','888888','ip-restart',true,now()+interval '20 seconds')")"
SMS_ALLOWED="$(pq -At -q -c "SELECT allowed FROM public.reserve_sms_send('13910000010','ip-restart',now())")"
[ "$LOCKED" = "locked" ] || { echo "FAIL restart verify lock: $LOCKED"; exit 1; }
[ "$SMS_ALLOWED" = "f" ] || { echo "FAIL restart SMS cooldown: $SMS_ALLOWED"; exit 1; }
echo "PASS restart persistence: verification lock and SMS cooldown retained"

echo "== redirect boundary =="
cd "$FRONTEND"
npx --no-install tsx "$HERE/redirect-regression.ts"

echo "== IP normalization =="
npx --no-install tsx "$HERE/ip-normalization-regression.ts"

if [ -n "${MIRAUNI_BASE_URL:-}" ]; then
  echo "== app runtime: bind-phone fixed rejection =="
  STATUS="$(curl -s -o "$HERE/.bind-phone-body" -w '%{http_code}' -X POST "${MIRAUNI_BASE_URL}/api/auth/bind-phone" -H 'content-type: application/json' --data '{"phone":"13900000000","code":"000000","openid":"attacker"}')"
  BODY="$(cat "$HERE/.bind-phone-body")"
  rm -f "$HERE/.bind-phone-body"
  [ "$STATUS" = "410" ] || { echo "FAIL bind-phone status: $STATUS"; exit 1; }
  case "$BODY" in
    *'"success":false'*'"session":null'*) echo "PASS bind-phone returns 410 with no session" ;;
    *) echo "FAIL bind-phone body: $BODY"; exit 1 ;;
  esac

  echo "== app runtime: URL session injection rejection =="
  MIRAUNI_BASE_URL="$MIRAUNI_BASE_URL" python3 "$HERE/wechat-session-regression.py"

  if [ -n "${SUPABASE_DB_URL:-}" ] && [ -n "${SUPABASE_API_URL:-}" ] && [ -n "${SUPABASE_SERVICE_KEY:-}" ]; then
    echo "== post-audit API runtime checks =="
    MIRAUNI_BASE_URL="$MIRAUNI_BASE_URL" SUPABASE_DB_URL="$SUPABASE_DB_URL" \
      SUPABASE_API_URL="$SUPABASE_API_URL" SUPABASE_SERVICE_KEY="$SUPABASE_SERVICE_KEY" \
      "$HERE/api-runtime-regression.sh"
  else
    echo "SKIP post-audit API runtime checks: set SUPABASE_DB_URL/SUPABASE_API_URL/SUPABASE_SERVICE_KEY"
  fi
else
  echo "SKIP app runtime checks: set MIRAUNI_BASE_URL to a running local build to include them"
fi

echo "ALL_R1_01A_REGRESSION_CHECKS_PASSED"
