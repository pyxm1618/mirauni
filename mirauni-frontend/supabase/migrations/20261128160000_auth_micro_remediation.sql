-- R1-01A final micro-remediation:
--  M-01 lock priority: a live lock must be checked before any window reset.
--  M-02 pending codes never enter sms_codes; publishing is an exact atomic step.
--  M-03 code-level IPv4-mapped IPv6 normalization is handled in the application.

DROP FUNCTION IF EXISTS public.activate_sms_code_delivery(text, text, timestamptz);
DROP FUNCTION IF EXISTS public.greatest_coalesce_timestamptz(timestamptz, timestamptz);

DO $$
BEGIN
  IF to_regclass('public.sms_code_delivery') IS NOT NULL THEN
    -- Any pending code written into sms_codes by the previous application
    -- version is unsafe and must not survive this migration.
    DELETE FROM public.sms_codes s
     USING public.sms_code_delivery d
     WHERE d.phone = s.phone
       AND d.code = s.code
       AND d.expires_at = s.expires_at
       AND d.status = 'pending';
  END IF;
END $$;

DROP TABLE IF EXISTS public.sms_code_delivery CASCADE;

CREATE TABLE public.sms_code_delivery (
  phone text PRIMARY KEY,
  code text NOT NULL,
  expires_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'active')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE public.sms_code_delivery ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.sms_code_delivery FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.sms_code_delivery TO service_role;

-- Atomically publish the exact pending code to sms_codes. Returns false when
-- the delivery is missing, no longer current, or not pending. Never reports a
-- false success for a superseded or already-consumed request.
CREATE OR REPLACE FUNCTION public.publish_sms_code_delivery(
  p_phone text,
  p_code text,
  p_expires_at timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_delivery public.sms_code_delivery%ROWTYPE;
BEGIN
  SELECT * INTO v_delivery
    FROM public.sms_code_delivery
   WHERE phone = p_phone
   FOR UPDATE;

  IF v_delivery.phone IS NULL
     OR v_delivery.code IS DISTINCT FROM p_code
     OR v_delivery.expires_at IS DISTINCT FROM p_expires_at
     OR v_delivery.status <> 'pending' THEN
    RETURN false;
  END IF;

  INSERT INTO public.sms_codes (phone, code, expires_at, created_at)
  VALUES (p_phone, p_code, p_expires_at, now())
  ON CONFLICT (phone) DO UPDATE
    SET code = EXCLUDED.code,
        expires_at = EXCLUDED.expires_at,
        created_at = EXCLUDED.created_at;

  DELETE FROM public.sms_code_delivery WHERE phone = p_phone;
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.publish_sms_code_delivery(text, text, timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.publish_sms_code_delivery(text, text, timestamptz) TO service_role;

CREATE OR REPLACE FUNCTION public.verify_sms_code(
  p_phone text,
  p_code text,
  p_ip_hash text,
  p_consume boolean DEFAULT false,
  p_now timestamptz DEFAULT now(),
  p_max_attempts integer DEFAULT 5,
  p_ip_max_attempts integer DEFAULT 15,
  p_window_seconds integer DEFAULT 300
)
RETURNS TABLE(ok boolean, reason text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone_key text := 'verify_phone:' || p_phone;
  v_union_key text := 'verify_code:' || p_phone || ':' || p_ip_hash;
  v_ip_key text := 'verify_ip:' || p_ip_hash;
  v_phone public.auth_rate_limits%ROWTYPE;
  v_union public.auth_rate_limits%ROWTYPE;
  v_ip public.auth_rate_limits%ROWTYPE;
  v_code public.sms_codes%ROWTYPE;
  v_phone_attempts integer;
  v_union_attempts integer;
  v_ip_attempts integer;
BEGIN
  INSERT INTO public.auth_rate_limits (key) VALUES (v_phone_key), (v_union_key), (v_ip_key)
  ON CONFLICT (key) DO NOTHING;

  SELECT * INTO v_phone FROM public.auth_rate_limits WHERE key = v_phone_key FOR UPDATE;
  SELECT * INTO v_union FROM public.auth_rate_limits WHERE key = v_union_key FOR UPDATE;
  SELECT * INTO v_ip FROM public.auth_rate_limits WHERE key = v_ip_key FOR UPDATE;

  -- M-01: active locks win over window expiry. Only after proving no lock is
  -- live may an expired lock/window restore the attempt budget.
  IF v_phone.locked_until IS NOT NULL AND v_phone.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
  END IF;
  IF v_union.locked_until IS NOT NULL AND v_union.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
  END IF;
  IF v_ip.locked_until IS NOT NULL AND v_ip.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
  END IF;

  IF v_phone.locked_until IS NOT NULL
     OR v_phone.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_phone_key RETURNING * INTO v_phone;
  END IF;
  IF v_union.locked_until IS NOT NULL
     OR v_union.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_union_key RETURNING * INTO v_union;
  END IF;
  IF v_ip.locked_until IS NOT NULL
     OR v_ip.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_ip_key RETURNING * INTO v_ip;
  END IF;

  SELECT * INTO v_code FROM public.sms_codes WHERE phone = p_phone FOR UPDATE;

  IF v_code.id IS NULL OR v_code.expires_at <= p_now OR v_code.code IS DISTINCT FROM p_code THEN
    UPDATE public.auth_rate_limits
       SET attempts = attempts + 1,
           locked_until = CASE WHEN attempts + 1 >= p_max_attempts
             THEN p_now + make_interval(secs => p_window_seconds) ELSE locked_until END,
           updated_at = p_now
     WHERE key = v_phone_key RETURNING attempts INTO v_phone_attempts;
    UPDATE public.auth_rate_limits
       SET attempts = attempts + 1,
           locked_until = CASE WHEN attempts + 1 >= p_max_attempts
             THEN p_now + make_interval(secs => p_window_seconds) ELSE locked_until END,
           updated_at = p_now
     WHERE key = v_union_key RETURNING attempts INTO v_union_attempts;
    UPDATE public.auth_rate_limits
       SET attempts = attempts + 1,
           locked_until = CASE WHEN attempts + 1 >= p_ip_max_attempts
             THEN p_now + make_interval(secs => p_window_seconds) ELSE locked_until END,
           updated_at = p_now
     WHERE key = v_ip_key RETURNING attempts INTO v_ip_attempts;

    IF v_phone_attempts >= p_max_attempts OR v_union_attempts >= p_max_attempts OR v_ip_attempts >= p_ip_max_attempts THEN
      RETURN QUERY SELECT false, 'locked';
    ELSE
      RETURN QUERY SELECT false, 'invalid';
    END IF;
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.sms_code_delivery
     WHERE phone = p_phone AND code = p_code AND expires_at = v_code.expires_at AND status = 'pending'
  ) THEN
    RETURN QUERY SELECT false, 'invalid';
    RETURN;
  END IF;

  IF p_consume THEN
    DELETE FROM public.sms_codes WHERE phone = p_phone;
    DELETE FROM public.sms_code_delivery
     WHERE phone = p_phone AND code = p_code AND expires_at = v_code.expires_at;
    DELETE FROM public.auth_rate_limits WHERE key IN (v_phone_key, v_union_key);
  END IF;

  RETURN QUERY SELECT true, 'ok';
END;
$$;

REVOKE ALL ON FUNCTION public.verify_sms_code(text, text, text, boolean, timestamptz, integer, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_sms_code(text, text, text, boolean, timestamptz, integer, integer, integer) TO service_role;

NOTIFY pgrst, 'reload schema';
