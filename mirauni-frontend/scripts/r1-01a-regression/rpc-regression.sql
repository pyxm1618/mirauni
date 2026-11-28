\set ON_ERROR_STOP on
\pset pager off

\echo '=== R1-01A T1: phone/challenge dimension survives IP change and resend ==='
TRUNCATE public.sms_codes, public.auth_rate_limits;
INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000001', '111111', now() + interval '10 minutes');

DO $$
DECLARE v record; i integer; n integer;
BEGIN
  FOR i IN 1..4 LOOP
    SELECT * INTO v FROM public.verify_sms_code('13900000001','000000','ip-A',true,now() + (i || ' seconds')::interval);
  END LOOP;
  IF v.ok OR v.reason <> 'invalid' THEN RAISE EXCEPTION 'T1a first four failures should be invalid'; END IF;

  -- Simulate send-code resend: code/expires_at change, verify_attempts/locked_until preserved.
  UPDATE public.sms_codes
     SET code = '222222', expires_at = now() + interval '10 minutes'
   WHERE phone = '13900000001';

  SELECT * INTO v FROM public.verify_sms_code('13900000001','000000','ip-B',true,now() + interval '10 seconds');
  IF v.ok OR v.reason <> 'locked' THEN RAISE EXCEPTION 'T1b phone dimension should lock across a new IP after resend'; END IF;

  SELECT * INTO v FROM public.verify_sms_code('13900000001','222222','ip-B',true,now() + interval '11 seconds');
  IF v.ok OR v.reason <> 'locked' THEN RAISE EXCEPTION 'T1c correct code must be rejected while phone/challenge is locked'; END IF;

  SELECT count(*) INTO n FROM public.sms_codes WHERE phone='13900000001' AND verify_attempts >= 5 AND locked_until > now();
  IF n <> 1 THEN RAISE EXCEPTION 'T1d phone-level counter/lock not persisted on sms_codes'; END IF;

  SELECT * INTO v FROM public.verify_sms_code('13900000001','222222','ip-B',true,now() + interval '6 minutes');
  IF NOT v.ok THEN RAISE EXCEPTION 'T1e legitimate recovery after lock window failed'; END IF;
  RAISE NOTICE 'PASS T1: independent phone dimension, resend-safe counter, recovery after lock expiry';
END $$;

\echo '=== R1-01A T2: expired code and one-time consumption ==='
TRUNCATE public.sms_codes, public.auth_rate_limits;
INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000002', '333333', now() - interval '1 second');

DO $$
DECLARE v record; n integer;
BEGIN
  SELECT * INTO v FROM public.verify_sms_code('13900000002','333333','ip-C',true,now());
  IF v.ok OR v.reason <> 'invalid' THEN RAISE EXCEPTION 'T2a expired code accepted'; END IF;

  INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000003', '444444', now() + interval '10 minutes');

  SELECT * INTO v FROM public.verify_sms_code('13900000003','444444','ip-C',false,now());
  IF NOT v.ok THEN RAISE EXCEPTION 'T2b precheck should accept valid code'; END IF;
  SELECT count(*) INTO n FROM public.sms_codes WHERE phone='13900000003';
  IF n <> 1 THEN RAISE EXCEPTION 'T2c precheck must not consume code'; END IF;

  SELECT * INTO v FROM public.verify_sms_code('13900000003','444444','ip-C',true,now());
  IF NOT v.ok THEN RAISE EXCEPTION 'T2d consume should accept valid code'; END IF;

  SELECT * INTO v FROM public.verify_sms_code('13900000003','444444','ip-C',true,now());
  IF v.ok OR v.reason <> 'invalid' THEN RAISE EXCEPTION 'T2e reused code accepted'; END IF;
  RAISE NOTICE 'PASS T2: expired rejected, precheck non-consuming, code consumed once';
END $$;

\echo '=== R1-01A T3: shared IP isolation after successful verification ==='
TRUNCATE public.sms_codes, public.auth_rate_limits;
INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000004', '555555', now() + interval '10 minutes');

DO $$
DECLARE v record; i integer; n integer;
BEGIN
  FOR i IN 1..4 LOOP
    SELECT * INTO v FROM public.verify_sms_code('13900000004','000000','ip-shared',true,now() + (i || ' seconds')::interval,5,5,300);
  END LOOP;

  SELECT * INTO v FROM public.verify_sms_code('13900000004','555555','ip-shared',true,now() + interval '10 seconds',5,5,300);
  IF NOT v.ok THEN RAISE EXCEPTION 'T3a correct code should be accepted before IP cap'; END IF;

  SELECT count(*) INTO n FROM public.auth_rate_limits WHERE key='verify_ip:ip-shared' AND attempts=4;
  IF n <> 1 THEN RAISE EXCEPTION 'T3b successful consume must not clear shared IP counter'; END IF;
  SELECT count(*) INTO n FROM public.auth_rate_limits WHERE key='verify_code:13900000004:ip-shared';
  IF n <> 0 THEN RAISE EXCEPTION 'T3c phone+IP union counter should be cleared on success'; END IF;

  INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000005', '666666', now() + interval '10 minutes');
  SELECT * INTO v FROM public.verify_sms_code('13900000005','000000','ip-shared',true,now() + interval '11 seconds',5,5,300);
  IF v.ok OR v.reason <> 'locked' THEN RAISE EXCEPTION 'T3d shared IP protection lost after another phone succeeded'; END IF;
  RAISE NOTICE 'PASS T3: shared IP counter retained, union counter isolated';
END $$;

\echo '=== R1-01A T4: restricted RPC/table privileges ==='
DO $$
DECLARE v_role text;
BEGIN
  FOREACH v_role IN ARRAY ARRAY['anon','authenticated'] LOOP
    EXECUTE format('SET LOCAL ROLE %I', v_role);
    BEGIN
      PERFORM * FROM public.verify_sms_code('13900000001','111111','ip-x',true,now());
      RAISE EXCEPTION 'T4a % must not execute verify_sms_code', v_role;
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
      PERFORM * FROM public.reserve_sms_send('13900000001','ip-x',now());
      RAISE EXCEPTION 'T4b % must not execute reserve_sms_send', v_role;
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
      PERFORM 1 FROM public.auth_rate_limits LIMIT 1;
      RAISE EXCEPTION 'T4c % must not read auth_rate_limits', v_role;
    EXCEPTION WHEN insufficient_privilege OR invalid_authorization_specification THEN NULL;
    END;
    RESET ROLE;
  END LOOP;
  RAISE NOTICE 'PASS T4: anon/authenticated cannot call restricted RPCs or read counters';
END $$;

\echo '=== R1-01A T5: conservative send failure semantics ==='
DO $$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public' AND p.proname='release_sms_send';
  IF n <> 0 THEN RAISE EXCEPTION 'T5a release_sms_send must not exist'; END IF;
  RAISE NOTICE 'PASS T5: no generic release path can roll back another request counter';
END $$;

\echo 'ALL_RPC_REGRESSION_TESTS_PASSED'
