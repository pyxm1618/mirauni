-- R1-01A / #3 + #4: database-backed, cross-instance SMS verification and send limits.
-- No new infrastructure: counters and atomic RPCs live in the existing Supabase/PostgreSQL project.

ALTER TABLE public.sms_codes
  ADD COLUMN IF NOT EXISTS verify_attempts integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS locked_until timestamptz;

CREATE TABLE IF NOT EXISTS public.auth_rate_limits (
  key text PRIMARY KEY,
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  window_started_at timestamptz NOT NULL DEFAULT now(),
  locked_until timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.auth_rate_limits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.auth_rate_limits FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.auth_rate_limits TO service_role;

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
  v_union_key text := 'verify_code:' || p_phone || ':' || p_ip_hash;
  v_ip_key text := 'verify_ip:' || p_ip_hash;
  v_union public.auth_rate_limits%ROWTYPE;
  v_ip public.auth_rate_limits%ROWTYPE;
  v_code public.sms_codes%ROWTYPE;
  v_union_attempts integer;
  v_ip_attempts integer;
BEGIN
  INSERT INTO public.auth_rate_limits (key) VALUES (v_union_key), (v_ip_key)
  ON CONFLICT (key) DO NOTHING;

  SELECT * INTO v_union FROM public.auth_rate_limits WHERE key = v_union_key FOR UPDATE;
  SELECT * INTO v_ip FROM public.auth_rate_limits WHERE key = v_ip_key FOR UPDATE;

  IF v_union.locked_until IS NOT NULL AND v_union.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked';
    RETURN;
  END IF;
  IF v_ip.locked_until IS NOT NULL AND v_ip.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked';
    RETURN;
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

  SELECT * INTO v_code FROM public.sms_codes WHERE phone = p_phone FOR UPDATE;

  IF v_code.id IS NULL OR v_code.expires_at <= p_now OR v_code.code IS DISTINCT FROM p_code THEN
    UPDATE public.auth_rate_limits
       SET attempts = attempts + 1,
           locked_until = CASE
             WHEN attempts + 1 >= p_max_attempts
               THEN p_now + make_interval(secs => p_window_seconds)
             ELSE locked_until
           END,
           updated_at = p_now
     WHERE key = v_union_key
     RETURNING attempts INTO v_union_attempts;

    UPDATE public.auth_rate_limits
       SET attempts = attempts + 1,
           locked_until = CASE
             WHEN attempts + 1 >= p_ip_max_attempts
               THEN p_now + make_interval(secs => p_window_seconds)
             ELSE locked_until
           END,
           updated_at = p_now
     WHERE key = v_ip_key
     RETURNING attempts INTO v_ip_attempts;

    IF v_union_attempts >= p_max_attempts OR v_ip_attempts >= p_ip_max_attempts THEN
      RETURN QUERY SELECT false, 'locked';
    ELSE
      RETURN QUERY SELECT false, 'invalid';
    END IF;
    RETURN;
  END IF;

  IF p_consume THEN
    DELETE FROM public.sms_codes WHERE phone = p_phone;
    DELETE FROM public.auth_rate_limits WHERE key IN (v_union_key, v_ip_key);
  END IF;

  RETURN QUERY SELECT true, 'ok';
END;
$$;

REVOKE ALL ON FUNCTION public.verify_sms_code(text, text, text, boolean, timestamptz, integer, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_sms_code(text, text, text, boolean, timestamptz, integer, integer, integer) TO service_role;

CREATE OR REPLACE FUNCTION public.reserve_sms_send(
  p_phone text,
  p_ip_hash text,
  p_now timestamptz DEFAULT now(),
  p_phone_cooldown_seconds integer DEFAULT 60,
  p_ip_max_per_hour integer DEFAULT 10,
  p_window_seconds integer DEFAULT 3600
)
RETURNS TABLE(allowed boolean, wait_seconds integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone_key text := 'send_phone:' || p_phone;
  v_ip_key text := 'send_ip:' || p_ip_hash;
  v_phone public.auth_rate_limits%ROWTYPE;
  v_ip public.auth_rate_limits%ROWTYPE;
  v_wait integer;
BEGIN
  INSERT INTO public.auth_rate_limits (key) VALUES (v_phone_key), (v_ip_key)
  ON CONFLICT (key) DO NOTHING;

  SELECT * INTO v_phone FROM public.auth_rate_limits WHERE key = v_phone_key FOR UPDATE;
  SELECT * INTO v_ip FROM public.auth_rate_limits WHERE key = v_ip_key FOR UPDATE;

  -- A freshly inserted counter has attempts = 0 and must not be treated as a prior send.
  v_wait := 0;
  IF v_phone.attempts > 0 THEN
    v_wait := ceil(extract(epoch FROM (v_phone.updated_at + make_interval(secs => p_phone_cooldown_seconds) - p_now)))::integer;
  END IF;
  IF v_wait > 0 THEN
    RETURN QUERY SELECT false, v_wait;
    RETURN;
  END IF;

  IF v_ip.locked_until IS NOT NULL AND v_ip.locked_until > p_now THEN
    v_wait := ceil(extract(epoch FROM (v_ip.locked_until - p_now)))::integer;
    RETURN QUERY SELECT false, v_wait;
    RETURN;
  END IF;

  IF v_ip.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_ip_key
     RETURNING * INTO v_ip;
  END IF;

  IF v_ip.attempts >= p_ip_max_per_hour THEN
    UPDATE public.auth_rate_limits
       SET locked_until = p_now + make_interval(secs => p_window_seconds), updated_at = p_now
     WHERE key = v_ip_key;
    RETURN QUERY SELECT false, p_window_seconds;
    RETURN;
  END IF;

  UPDATE public.auth_rate_limits
     SET attempts = attempts + 1, window_started_at = p_now, locked_until = NULL, updated_at = p_now
   WHERE key = v_phone_key;
  UPDATE public.auth_rate_limits
     SET attempts = attempts + 1, updated_at = p_now
   WHERE key = v_ip_key;

  RETURN QUERY SELECT true, 0;
END;
$$;

REVOKE ALL ON FUNCTION public.reserve_sms_send(text, text, timestamptz, integer, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_sms_send(text, text, timestamptz, integer, integer, integer) TO service_role;

CREATE OR REPLACE FUNCTION public.release_sms_send(
  p_phone text,
  p_ip_hash text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.auth_rate_limits
     SET attempts = GREATEST(attempts - 1, 0), locked_until = NULL, updated_at = now()
   WHERE key IN ('send_phone:' || p_phone, 'send_ip:' || p_ip_hash);
END;
$$;

REVOKE ALL ON FUNCTION public.release_sms_send(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_sms_send(text, text) TO service_role;

NOTIFY pgrst, 'reload schema';
