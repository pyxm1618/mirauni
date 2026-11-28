#!/usr/bin/env bash
# Post-audit API runtime checks. Requires:
#   MIRAUNI_BASE_URL   - running local build/API
#   SUPABASE_DB_URL    - postgres://... for the same isolated Supabase instance
#   SUPABASE_API_URL   - PostgREST base URL (e.g. http://127.0.0.1:54321)
#   SUPABASE_SERVICE_KEY - service role key for the isolated instance
# No real SMS or production service is contacted.
set -euo pipefail

: "${MIRAUNI_BASE_URL:?}"
: "${SUPABASE_DB_URL:?}"
: "${SUPABASE_API_URL:?}"
: "${SUPABASE_SERVICE_KEY:?}"

HERE="$(cd "$(dirname "$0")" && pwd)"
B="$MIRAUNI_BASE_URL"
DB="$SUPABASE_DB_URL"
API="$SUPABASE_API_URL"
KEY="$SUPABASE_SERVICE_KEY"

psqlx() { psql "$DB" -v ON_ERROR_STOP=1 -q "$@"; }

echo '== D-03: direct Node ignores forged client IP headers =='
psqlx -c 'TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;'
STATUSES=''
for i in $(seq 1 11); do
  C="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/send-code" \
    -H 'content-type: application/json' -H "x-real-ip: 192.0.2.$i" \
    --data "{\"phone\":\"1391000$(printf '%04d' "$i")\"}")"
  STATUSES="$STATUSES$C"
done
echo "FORGED_HEADER_STATUSES=$STATUSES"
case "$STATUSES" in
  500500500500500500500500500500429) echo 'PASS forged headers ignored; 11th request rate-limited' ;;
  *) echo 'FAIL forged header boundary'; exit 1 ;;
esac

echo '== M-01: live phone lock survives window-end (API path) =='
psqlx -c "TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;"
psqlx -c "INSERT INTO public.sms_codes(phone,code,expires_at) VALUES('13900000030','303030',now()+interval '20 minutes');"
psqlx -c "INSERT INTO public.auth_rate_limits(key,attempts,window_started_at,locked_until,updated_at) VALUES('verify_phone:13900000030',4,now()-interval '299 seconds',NULL,now()-interval '299 seconds');"
LOCK_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/check-reset-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.230' \
  --data '{"phone":"13900000030","code":"000000"}')"
[ "$LOCK_STATUS" = "429" ] || { echo "FAIL lock setup status=$LOCK_STATUS"; exit 1; }
psqlx -c "UPDATE public.auth_rate_limits SET window_started_at=now()-interval '301 seconds' WHERE key='verify_phone:13900000030' AND locked_until > now();"
WINDOW_END_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/check-reset-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.231' \
  --data '{"phone":"13900000030","code":"000000"}')"
[ "$WINDOW_END_STATUS" = "429" ] || { echo "FAIL live lock cleared at window end: $WINDOW_END_STATUS"; exit 1; }
echo 'PASS live phone lock outranks window-end reset through the API'

echo '== D-04/M-02: DB failure and failed send never expose a code to old/new readers =='
psqlx -c 'TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery; REVOKE INSERT, UPDATE ON public.sms_code_delivery FROM service_role;'
DB_FAIL_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/send-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.190' \
  --data '{"phone":"13900000039"}')"
[ "$DB_FAIL_STATUS" = "500" ] || { echo "FAIL db-failure send status=$DB_FAIL_STATUS"; exit 1; }
[ "$(psqlx -At -c "SELECT count(*) FROM public.sms_codes WHERE phone='13900000039';")" = "0" ] || {
  echo 'FAIL db failure leaked a code into sms_codes'; exit 1;
}
psqlx -c 'GRANT INSERT, UPDATE ON public.sms_code_delivery TO service_role;'

SEND_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/send-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.200' \
  --data '{"phone":"13900000040"}')"
[ "$SEND_STATUS" = "500" ] || { echo "FAIL send status=$SEND_STATUS"; exit 1; }
CODE="$(psqlx -At -c "SELECT code FROM public.sms_code_delivery WHERE phone='13900000040';")"
EXPIRES="$(psqlx -At -c "SELECT expires_at FROM public.sms_code_delivery WHERE phone='13900000040';")"
OLD_READER_COUNT="$(psqlx -At -c "SELECT count(*) FROM public.sms_codes WHERE phone='13900000040';")"
[ "$OLD_READER_COUNT" = "0" ] || { echo "FAIL pending code visible to old reader: $OLD_READER_COUNT"; exit 1; }
PENDING_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/verify-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.201' \
  --data "{\"phone\":\"13900000040\",\"code\":\"$CODE\"}")"
[ "$PENDING_STATUS" = "400" ] || { echo "FAIL pending code status=$PENDING_STATUS"; exit 1; }

PUBLISHED="$(curl -s -X POST "$API/rest/v1/rpc/publish_sms_code_delivery" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" -H 'content-type: application/json' \
  --data "{\"p_phone\":\"13900000040\",\"p_code\":\"$CODE\",\"p_expires_at\":\"$EXPIRES\"}")"
[ "$PUBLISHED" = "true" ] || { echo "FAIL publish response=$PUBLISHED"; exit 1; }
ACTIVE_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/verify-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.202' \
  --data "{\"phone\":\"13900000040\",\"code\":\"$CODE\"}")"
[ "$ACTIVE_STATUS" = "200" ] || { echo "FAIL published code status=$ACTIVE_STATUS"; exit 1; }

echo '== D-04: delayed success cannot publish a replaced code =='
psqlx -c 'TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;'
curl -s -o /dev/null -X POST "$B/api/auth/send-code" -H 'content-type: application/json' \
  -H 'x-real-ip: 203.0.113.210' --data '{"phone":"13900000041"}'
OLD_CODE="$(psqlx -At -c "SELECT code FROM public.sms_code_delivery WHERE phone='13900000041';")"
OLD_EXPIRES="$(psqlx -At -c "SELECT expires_at FROM public.sms_code_delivery WHERE phone='13900000041';")"
psqlx -c "UPDATE public.auth_rate_limits SET updated_at = now() - interval '2 minutes' WHERE key='send_phone:13900000041';"
curl -s -o /dev/null -X POST "$B/api/auth/send-code" -H 'content-type: application/json' \
  -H 'x-real-ip: 203.0.113.211' --data '{"phone":"13900000041"}'
NEW_CODE="$(psqlx -At -c "SELECT code FROM public.sms_code_delivery WHERE phone='13900000041';")"
NEW_EXPIRES="$(psqlx -At -c "SELECT expires_at FROM public.sms_code_delivery WHERE phone='13900000041';")"

SUPERSEDED="$(curl -s -X POST "$API/rest/v1/rpc/publish_sms_code_delivery" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" -H 'content-type: application/json' \
  --data "{\"p_phone\":\"13900000041\",\"p_code\":\"$OLD_CODE\",\"p_expires_at\":\"$OLD_EXPIRES\"}")"
[ "$SUPERSEDED" = "false" ] || { echo "FAIL superseded publish response=$SUPERSEDED"; exit 1; }
[ "$(psqlx -At -c "SELECT count(*) FROM public.sms_codes WHERE phone='13900000041';")" = "0" ] || {
  echo 'FAIL superseded publish wrote a code'; exit 1;
}

curl -s -o /dev/null -X POST "$API/rest/v1/rpc/publish_sms_code_delivery" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" -H 'content-type: application/json' \
  --data "{\"p_phone\":\"13900000041\",\"p_code\":\"$NEW_CODE\",\"p_expires_at\":\"$NEW_EXPIRES\"}"
NEW_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/verify-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.213' \
  --data "{\"phone\":\"13900000041\",\"code\":\"$NEW_CODE\"}")"
[ "$NEW_STATUS" = "200" ] || { echo "FAIL current code status=$NEW_STATUS"; exit 1; }

echo 'PASS DB failure/failed send invisible to old reader; exact publish truthful; superseded publish rejected'

echo 'ALL_API_RUNTIME_POST_AUDIT_CHECKS_PASSED'
