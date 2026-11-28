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

echo '== D-03: equivalent IPv6 spellings share one bucket =='
psqlx -c 'TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;'
curl -s -o /dev/null -X POST "$B/api/auth/check-reset-code" -H 'content-type: application/json' \
  -H 'x-real-ip: 2001:0db8:0000:0000:0000:0000:0000:0001' \
  --data '{"phone":"13900000031","code":"000000"}'
curl -s -o /dev/null -X POST "$B/api/auth/check-reset-code" -H 'content-type: application/json' \
  -H 'x-real-ip: 2001:db8::1' \
  --data '{"phone":"13900000032","code":"000000"}'
BUCKETS="$(psqlx -At -c "SELECT count(*) FROM public.auth_rate_limits WHERE key LIKE 'verify_ip:%';")"
[ "$BUCKETS" = "1" ] || { echo "FAIL IPv6 buckets=$BUCKETS"; exit 1; }
echo 'PASS equivalent IPv6 maps to one rate-limit bucket'

echo '== D-04: failed send leaves code pending and unusable =='
psqlx -c 'TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery; REVOKE DELETE ON public.sms_codes FROM service_role;'
SEND_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/send-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.200' \
  --data '{"phone":"13900000040"}')"
[ "$SEND_STATUS" = "500" ] || { echo "FAIL send status=$SEND_STATUS"; exit 1; }
CODE="$(psqlx -At -c "SELECT code FROM public.sms_codes WHERE phone='13900000040';")"
EXPIRES="$(psqlx -At -c "SELECT expires_at FROM public.sms_codes WHERE phone='13900000040';")"
PENDING_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/verify-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.201' \
  --data "{\"phone\":\"13900000040\",\"code\":\"$CODE\"}")"
[ "$PENDING_STATUS" = "400" ] || { echo "FAIL pending code status=$PENDING_STATUS"; exit 1; }

ACTIVATED="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$API/rest/v1/rpc/activate_sms_code_delivery" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" -H 'content-type: application/json' \
  --data "{\"p_phone\":\"13900000040\",\"p_code\":\"$CODE\",\"p_expires_at\":\"$EXPIRES\"}")"
[ "$ACTIVATED" = "200" ] || { echo "FAIL activation status=$ACTIVATED"; exit 1; }
ACTIVE_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/verify-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.202' \
  --data "{\"phone\":\"13900000040\",\"code\":\"$CODE\"}")"
[ "$ACTIVE_STATUS" = "200" ] || { echo "FAIL activated code status=$ACTIVE_STATUS"; exit 1; }

echo '== D-04: delayed success cannot reactivate a replaced code =='
psqlx -c 'TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;'
curl -s -o /dev/null -X POST "$B/api/auth/send-code" -H 'content-type: application/json' \
  -H 'x-real-ip: 203.0.113.210' --data '{"phone":"13900000041"}'
OLD_CODE="$(psqlx -At -c "SELECT code FROM public.sms_codes WHERE phone='13900000041';")"
OLD_EXPIRES="$(psqlx -At -c "SELECT expires_at FROM public.sms_codes WHERE phone='13900000041';")"
psqlx -c "UPDATE public.auth_rate_limits SET updated_at = now() - interval '2 minutes' WHERE key='send_phone:13900000041';"
curl -s -o /dev/null -X POST "$B/api/auth/send-code" -H 'content-type: application/json' \
  -H 'x-real-ip: 203.0.113.211' --data '{"phone":"13900000041"}'
NEW_CODE="$(psqlx -At -c "SELECT code FROM public.sms_codes WHERE phone='13900000041';")"
NEW_EXPIRES="$(psqlx -At -c "SELECT expires_at FROM public.sms_codes WHERE phone='13900000041';")"

curl -s -o /dev/null -X POST "$API/rest/v1/rpc/activate_sms_code_delivery" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" -H 'content-type: application/json' \
  --data "{\"p_phone\":\"13900000041\",\"p_code\":\"$OLD_CODE\",\"p_expires_at\":\"$OLD_EXPIRES\"}"
REPLACED_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/verify-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.212' \
  --data "{\"phone\":\"13900000041\",\"code\":\"$NEW_CODE\"}")"
[ "$REPLACED_STATUS" = "400" ] || { echo "FAIL replaced code activated by old success: $REPLACED_STATUS"; exit 1; }

curl -s -o /dev/null -X POST "$API/rest/v1/rpc/activate_sms_code_delivery" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" -H 'content-type: application/json' \
  --data "{\"p_phone\":\"13900000041\",\"p_code\":\"$NEW_CODE\",\"p_expires_at\":\"$NEW_EXPIRES\"}"
NEW_STATUS="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/api/auth/verify-code" \
  -H 'content-type: application/json' -H 'x-real-ip: 203.0.113.213' \
  --data "{\"phone\":\"13900000041\",\"code\":\"$NEW_CODE\"}")"
[ "$NEW_STATUS" = "200" ] || { echo "FAIL current code status=$NEW_STATUS"; exit 1; }

psqlx -c 'GRANT DELETE ON public.sms_codes TO service_role;'
echo 'PASS failed send code unusable; exact activation enables one-time use; delayed success cannot revive replaced code'

echo 'ALL_API_RUNTIME_POST_AUDIT_CHECKS_PASSED'
