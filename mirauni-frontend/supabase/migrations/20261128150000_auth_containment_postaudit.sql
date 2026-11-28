-- R1-01A post-audit D-01/D-02/D-04:
--  * move phone-level verification state out of sms_codes so code lifecycle cannot erase it
--  * add explicit window reset after lock expiry
--  * add a delivery status so an unsent code can never authenticate
-- Forward compatible with the previous auth migration being applied or not.

CREATE OR REPLACE FUNCTION public.greatest_coalesce_timestamptz(a timestamptz, b timestamptz)
RETURNS timestamptz LANGUAGE sql IMMUTABLE AS $$ SELECT GREATEST(COALESCE(a, b), COALESCE(b, a)) $$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'sms_codes' AND column_name = 'verify_attempts'
  ) THEN
    INSERT INTO public.auth_rate_limits (key, attempts, window_started_at, locked_until, updated_at)
    SELECT 'verify_phone:' || phone,
           verify_attempts,
           COALESCE(created_at, now()),
           locked_until,
           now()
      FROM public.sms_codes
     WHERE verify_attempts > 0 OR locked_until IS NOT NULL
    ON CONFLICT (key) DO UPDATE
       SET attempts = GREATEST(public.auth_rate_limits.attempts, EXCLUDED.attempts),
           window_started_at = LEAST(public.auth_rate_limits.window_started_at, EXCLUDED.window_started_at),
           locked_until = public.greatest_coalesce_timestamptz(public.auth_rate_limits.locked_until, EXCLUDED.locked_until),
           updated_at = now();

    ALTER TABLE public.sms_codes DROP COLUMN IF EXISTS verify_attempts;
    ALTER TABLE public.sms_codes DROP COLUMN IF EXISTS locked_until;
  END IF;
END $$;

-- Delivery state for the exact code currently stored in sms_codes.
-- Default 'active' keeps the previously deployed application working until the
-- new application version is released.
CREATE TABLE IF NOT EXISTS public.sms_code_delivery (
  phone text NOT NULL,
  code text NOT NULL,
  expires_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('pending', 'active')),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (phone, code, expires_at)
);

ALTER TABLE public.sms_code_delivery ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.sms_code_delivery FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.sms_code_delivery TO service_role;

CREATE OR REPLACE FUNCTION public.activate_sms_code_delivery(
  p_phone text,
  p_code text,
  p_expires_at timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE v_updated integer;
BEGIN
  UPDATE public.sms_code_delivery
     SET status = 'active'
   WHERE phone = p_phone AND code = p_code AND expires_at = p_expires_at AND status = 'pending';
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  RETURN true; -- legacy rows without delivery state remain valid
END;
$$;

REVOKE ALL ON FUNCTION public.activate_sms_code_delivery(text, text, timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.activate_sms_code_delivery(text, text, timestamptz) TO service_role;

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
  v_delivery_status text;
  v_phone_attempts integer;
  v_union_attempts integer;
  v_ip_attempts integer;
BEGIN
  INSERT INTO public.auth_rate_limits (key) VALUES (v_phone_key), (v_union_key), (v_ip_key)
  ON CONFLICT (key) DO NOTHING;

  SELECT * INTO v_phone FROM public.auth_rate_limits WHERE key = v_phone_key FOR UPDATE;
  SELECT * INTO v_union FROM public.auth_rate_limits WHERE key = v_union_key FOR UPDATE;
  SELECT * INTO v_ip FROM public.auth_rate_limits WHERE key = v_ip_key FOR UPDATE;

  IF v_phone.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_phone_key
     RETURNING * INTO v_phone;
  END IF;
  IF v_union.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_union_key
     RETURNING * INTO v_union;
  END IF;
  IF v_ip.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_ip_key
     RETURNING * INTO v_ip;
  END IF;

  IF v_phone.locked_until IS NOT NULL AND v_phone.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
  END IF;
  IF v_union.locked_until IS NOT NULL AND v_union.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
  END IF;
  IF v_ip.locked_until IS NOT NULL AND v_ip.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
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

  SELECT status INTO v_delivery_status
    FROM public.sms_code_delivery
   WHERE phone = p_phone AND code = p_code AND expires_at = v_code.expires_at;

  IF v_delivery_status = 'pending' THEN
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
