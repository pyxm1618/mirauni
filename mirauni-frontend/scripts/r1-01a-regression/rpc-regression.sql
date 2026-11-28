\set ON_ERROR_STOP on
\pset pager off

\echo '=== D-01: phone counter survives code deletion and resend ==='
TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;
INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000001', '111111', now() + interval '10 minutes');

DO $$
DECLARE v record; i integer; n integer;
BEGIN
  FOR i IN 1..4 LOOP
    SELECT * INTO v FROM public.verify_sms_code('13900000001','000000','ip-A',true,now() + (i || ' seconds')::interval);
  END LOOP;
  SELECT count(*) INTO n FROM public.auth_rate_limits WHERE key='verify_phone:13900000001' AND attempts=4;
  IF n <> 1 THEN RAISE EXCEPTION 'D-01a phone counter not in auth_rate_limits'; END IF;

  DELETE FROM public.sms_codes WHERE phone='13900000001';
  INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000001', '222222', now() + interval '10 minutes');

  SELECT * INTO v FROM public.verify_sms_code('13900000001','000000','ip-B',true,now() + interval '20 seconds');
  IF v.ok OR v.reason <> 'locked' THEN RAISE EXCEPTION 'D-01b resend/new IP reset phone protection'; END IF;
  RAISE NOTICE 'PASS D-01: phone protection survives code deletion, resend and IP change';
END $$;

\echo '=== D-02: lock expiry restores a fresh attempt window ==='
TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;
INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000002', '333333', now() + interval '10 minutes');
INSERT INTO public.auth_rate_limits (key, attempts, window_started_at, locked_until, updated_at)
VALUES ('verify_phone:13900000002', 5, now() - interval '10 minutes', now() - interval '1 second', now() - interval '1 second');

DO $$
DECLARE v record; n integer;
BEGIN
  SELECT * INTO v FROM public.verify_sms_code('13900000002','000000','ip-C',true,now());
  IF v.ok OR v.reason <> 'invalid' THEN RAISE EXCEPTION 'D-02a expired lock should restore attempts, got %', v.reason; END IF;
  SELECT count(*) INTO n FROM public.auth_rate_limits WHERE key='verify_phone:13900000002' AND attempts=1 AND locked_until IS NULL;
  IF n <> 1 THEN RAISE EXCEPTION 'D-02b attempts not reset after window expiry'; END IF;
  RAISE NOTICE 'PASS D-02: expired lock resets phone window to one used attempt';
END $$;

\echo '=== M-01: live lock wins over window-end reset (phone/union/IP) ==='
TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;

INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000021', '212121', now() + interval '20 minutes');
INSERT INTO public.auth_rate_limits (key, attempts, window_started_at, locked_until, updated_at)
VALUES ('verify_phone:13900000021', 4, now() - interval '299 seconds', NULL, now() - interval '299 seconds');
DO $$
DECLARE v record;
BEGIN
  SELECT * INTO v FROM public.verify_sms_code('13900000021','000000','ip-w1',true,now(),5,15,300);
  IF v.reason <> 'locked' THEN RAISE EXCEPTION 'M-01 phone setup did not lock'; END IF;
  SELECT * INTO v FROM public.verify_sms_code('13900000021','000000','ip-w1',true,now()+interval '2 seconds',5,15,300);
  IF v.reason <> 'locked' THEN RAISE EXCEPTION 'M-01 phone live lock cleared by window end'; END IF;
  RAISE NOTICE 'PASS M-01 phone lock priority';
END $$;

TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;
INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000022', '222222', now() + interval '20 minutes');
INSERT INTO public.auth_rate_limits (key, attempts, window_started_at, locked_until, updated_at)
VALUES ('verify_code:13900000022:ip-w2', 4, now() - interval '299 seconds', NULL, now() - interval '299 seconds');
DO $$
DECLARE v record;
BEGIN
  SELECT * INTO v FROM public.verify_sms_code('13900000022','000000','ip-w2',true,now(),5,15,300);
  IF v.reason <> 'locked' THEN RAISE EXCEPTION 'M-01 union setup did not lock'; END IF;
  SELECT * INTO v FROM public.verify_sms_code('13900000022','000000','ip-w2',true,now()+interval '2 seconds',5,15,300);
  IF v.reason <> 'locked' THEN RAISE EXCEPTION 'M-01 union live lock cleared by window end'; END IF;
  RAISE NOTICE 'PASS M-01 union lock priority';
END $$;

TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;
INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000023', '232323', now() + interval '20 minutes');
INSERT INTO public.auth_rate_limits (key, attempts, window_started_at, locked_until, updated_at)
VALUES ('verify_ip:ip-w3', 4, now() - interval '299 seconds', NULL, now() - interval '299 seconds');
DO $$
DECLARE v record;
BEGIN
  SELECT * INTO v FROM public.verify_sms_code('13900000023','000000','ip-w3',true,now(),5,5,300);
  IF v.reason <> 'locked' THEN RAISE EXCEPTION 'M-01 IP setup did not lock'; END IF;
  SELECT * INTO v FROM public.verify_sms_code('13900000023','000000','ip-w3',true,now()+interval '2 seconds',5,5,300);
  IF v.reason <> 'locked' THEN RAISE EXCEPTION 'M-01 IP live lock cleared by window end'; END IF;
  RAISE NOTICE 'PASS M-01 IP lock priority';
END $$;

\echo '=== Shared IP isolation plus expired/one-time code ==='
TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;
INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000003', '444444', now() + interval '10 minutes');

DO $$
DECLARE v record; i integer; n integer;
BEGIN
  FOR i IN 1..4 LOOP
    SELECT * INTO v FROM public.verify_sms_code('13900000003','000000','ip-shared',true,now() + (i || ' seconds')::interval,5,5,300);
  END LOOP;
  SELECT * INTO v FROM public.verify_sms_code('13900000003','444444','ip-shared',true,now() + interval '10 seconds',5,5,300);
  IF NOT v.ok THEN RAISE EXCEPTION 'IP-1 correct code should pass'; END IF;
  SELECT count(*) INTO n FROM public.auth_rate_limits WHERE key='verify_ip:ip-shared' AND attempts=4;
  IF n <> 1 THEN RAISE EXCEPTION 'successful consume cleared shared IP counter'; END IF;
  SELECT count(*) INTO n FROM public.auth_rate_limits WHERE key='verify_phone:13900000003';
  IF n <> 0 THEN RAISE EXCEPTION 'successful consume should clear phone counter'; END IF;

  INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000004', '555555', now() + interval '10 minutes');
  SELECT * INTO v FROM public.verify_sms_code('13900000004','000000','ip-shared',true,now() + interval '11 seconds',5,5,300);
  IF v.ok OR v.reason <> 'locked' THEN RAISE EXCEPTION 'shared IP protection lost'; END IF;

  INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000005', '666666', now() - interval '1 second');
  SELECT * INTO v FROM public.verify_sms_code('13900000005','666666','ip-C',true,now());
  IF v.ok OR v.reason <> 'invalid' THEN RAISE EXCEPTION 'expired code accepted'; END IF;

  INSERT INTO public.sms_codes (phone, code, expires_at) VALUES ('13900000006', '777777', now() + interval '10 minutes');
  SELECT * INTO v FROM public.verify_sms_code('13900000006','777777','ip-C',false,now());
  IF NOT v.ok THEN RAISE EXCEPTION 'precheck should accept valid code'; END IF;
  SELECT * INTO v FROM public.verify_sms_code('13900000006','777777','ip-C',true,now());
  IF NOT v.ok THEN RAISE EXCEPTION 'consume should accept valid code'; END IF;
  SELECT * INTO v FROM public.verify_sms_code('13900000006','777777','ip-C',true,now());
  IF v.ok OR v.reason <> 'invalid' THEN RAISE EXCEPTION 'reused code accepted'; END IF;
  RAISE NOTICE 'PASS shared IP isolation, expiry and one-time consumption';
END $$;

\echo '=== D-04: pending exists only in delivery; publish is exact and truthful ==='
TRUNCATE public.sms_codes, public.auth_rate_limits, public.sms_code_delivery;
INSERT INTO public.sms_code_delivery (phone, code, expires_at, status)
VALUES ('13900000007', '888888', now() + interval '10 minutes', 'pending');

DO $$
DECLARE v record; n integer; exp timestamptz; published boolean;
BEGIN
  -- Pending is absent from sms_codes, so both old and new readers cannot see it.
  SELECT count(*) INTO n FROM public.sms_codes WHERE phone='13900000007';
  IF n <> 0 THEN RAISE EXCEPTION 'pending code leaked into sms_codes'; END IF;
  SELECT * INTO v FROM public.verify_sms_code('13900000007','888888','ip-D',true,now());
  IF v.ok THEN RAISE EXCEPTION 'pending delivery must not authenticate'; END IF;

  SELECT expires_at INTO exp FROM public.sms_code_delivery WHERE phone='13900000007';
  published := public.publish_sms_code_delivery('13900000007','888888',exp);
  IF NOT published THEN RAISE EXCEPTION 'current pending code should publish'; END IF;
  IF public.publish_sms_code_delivery('13900000007','888888',exp) THEN
    RAISE EXCEPTION 'duplicate publish must return false';
  END IF;

  SELECT * INTO v FROM public.verify_sms_code('13900000007','888888','ip-D',true,now());
  IF NOT v.ok THEN RAISE EXCEPTION 'published code should authenticate'; END IF;
  SELECT count(*) INTO n FROM public.sms_code_delivery WHERE phone='13900000007';
  IF n <> 0 THEN RAISE EXCEPTION 'delivery row not consumed with publish'; END IF;

  -- Delayed success of a replaced request must not publish the new code.
  INSERT INTO public.sms_code_delivery (phone, code, expires_at, status)
  VALUES ('13900000008', '999999', now() + interval '10 minutes', 'pending');
  UPDATE public.sms_code_delivery
     SET code='101010', expires_at=now() + interval '11 minutes'
   WHERE phone='13900000008';
  IF public.publish_sms_code_delivery('13900000008','999999',now() + interval '10 minutes') THEN
    RAISE EXCEPTION 'superseded publish must return false';
  END IF;
  SELECT count(*) INTO n FROM public.sms_codes WHERE phone='13900000008';
  IF n <> 0 THEN RAISE EXCEPTION 'superseded publish wrote a code'; END IF;
  RAISE NOTICE 'PASS D-04: pending isolated, exact publish truthful, superseded publish rejected';
END $$;

\echo '=== Privilege boundary ==='
DO $$
DECLARE v_role text;
BEGIN
  FOREACH v_role IN ARRAY ARRAY['anon','authenticated'] LOOP
    EXECUTE format('SET LOCAL ROLE %I', v_role);
    BEGIN
      PERFORM * FROM public.verify_sms_code('13900000001','111111','ip-x',true,now());
      RAISE EXCEPTION '% must not execute verify_sms_code', v_role;
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
      PERFORM * FROM public.reserve_sms_send('13900000001','ip-x',now());
      RAISE EXCEPTION '% must not execute reserve_sms_send', v_role;
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
      PERFORM public.publish_sms_code_delivery('13900000001','111111',now());
      RAISE EXCEPTION '% must not publish delivery', v_role;
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
      PERFORM 1 FROM public.auth_rate_limits LIMIT 1;
      RAISE EXCEPTION '% must not read auth_rate_limits', v_role;
    EXCEPTION WHEN insufficient_privilege OR invalid_authorization_specification THEN NULL;
    END;
    BEGIN
      PERFORM 1 FROM public.sms_code_delivery LIMIT 1;
      RAISE EXCEPTION '% must not read sms_code_delivery', v_role;
    EXCEPTION WHEN insufficient_privilege OR invalid_authorization_specification THEN NULL;
    END;
    RESET ROLE;
  END LOOP;
  RAISE NOTICE 'PASS privilege boundary';
END $$;

DO $$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public' AND p.proname='release_sms_send';
  IF n <> 0 THEN RAISE EXCEPTION 'release_sms_send must not exist'; END IF;
  RAISE NOTICE 'PASS no generic release path';
END $$;

\echo 'ALL_POST_AUDIT_RPC_TESTS_PASSED'
