-- Checador · paso 22
-- Fase aditiva. No cierra el acceso actual y no cambia el código de RH vigente.
--
-- NO se ejecutó contra producción. Córralo antes de publicar el frontend nuevo.
-- Se puede correr más de una vez. No borra empleados, checadas, fotos ni bitácora.
--
-- El código nuevo se fija aparte, como postgres, y solo justo antes de publicar:
--   SELECT kiosk_internal.set_admin_code('un-codigo-largo');
-- Hasta el cierre, el código anterior sigue abriendo el panel viejo.

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS pin_hash text;

CREATE TABLE IF NOT EXISTS kiosk_internal.admin_secret (
  id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  code_hash text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS kiosk_internal.auth_guard (
  scope text NOT NULL,
  guard_key text NOT NULL,
  failures integer NOT NULL DEFAULT 0,
  window_start timestamptz NOT NULL DEFAULT now(),
  locked_until timestamptz,
  PRIMARY KEY (scope, guard_key)
);

CREATE TABLE IF NOT EXISTS kiosk_internal.kiosk_session (
  token_hash text PRIMARY KEY,
  kind text NOT NULL CHECK (kind IN ('pin', 'admin')),
  employee_id uuid,
  device_id text,
  expires_at timestamptz NOT NULL
);

CREATE TABLE IF NOT EXISTS kiosk_internal.known_device (
  device_id text PRIMARY KEY,
  last_ok timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS kiosk_internal.photo_grant (
  path text PRIMARY KEY,
  employee_id uuid NOT NULL,
  expires_at timestamptz NOT NULL
);

CREATE TABLE IF NOT EXISTS kiosk_internal.photo_sign_grant (
  path text PRIMARY KEY,
  expires_at timestamptz NOT NULL
);

CREATE TABLE IF NOT EXISTS kiosk_internal.closure_state (
  id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  closed boolean NOT NULL DEFAULT false
);
INSERT INTO kiosk_internal.closure_state (id, closed)
VALUES (1, false)
ON CONFLICT (id) DO NOTHING;

REVOKE ALL ON TABLE kiosk_internal.admin_secret FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.auth_guard FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.kiosk_session FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.known_device FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.photo_grant FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.photo_sign_grant FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.closure_state FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION kiosk_internal.request_origin()
RETURNS text
LANGUAGE sql
STABLE
AS $$
  SELECT coalesce(
    nullif(btrim(coalesce(current_setting('request.headers', true)::json->>'cf-connecting-ip', '')), ''),
    'local'
  );
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.token_hash(p_token text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex');
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.guard_locked(p_scope text, p_key text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
  SELECT EXISTS (
    SELECT 1 FROM kiosk_internal.auth_guard g
    WHERE g.scope = p_scope AND g.guard_key = p_key
      AND g.locked_until IS NOT NULL AND g.locked_until > now()
  );
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.guard_note(p_scope text, p_key text, p_ok boolean, p_limit integer)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
BEGIN
  INSERT INTO kiosk_internal.auth_guard (scope, guard_key, failures, window_start, locked_until)
  VALUES (p_scope, p_key, CASE WHEN p_ok THEN 0 ELSE 1 END, now(), NULL)
  ON CONFLICT (scope, guard_key) DO UPDATE
    SET failures = CASE
          WHEN p_ok THEN 0
          WHEN kiosk_internal.auth_guard.window_start < now() - interval '15 minutes' THEN 1
          ELSE kiosk_internal.auth_guard.failures + 1
        END,
        window_start = CASE
          WHEN p_ok OR kiosk_internal.auth_guard.window_start < now() - interval '15 minutes' THEN now()
          ELSE kiosk_internal.auth_guard.window_start
        END,
        locked_until = CASE
          WHEN p_ok THEN NULL
          WHEN (CASE
                  WHEN kiosk_internal.auth_guard.window_start < now() - interval '15 minutes' THEN 1
                  ELSE kiosk_internal.auth_guard.failures + 1
                END) >= p_limit
            THEN now() + interval '15 minutes'
          ELSE NULL
        END;
END;
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.global_pin_paused(p_device text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
DECLARE
  v_failures integer;
BEGIN
  IF p_device IS NOT NULL AND EXISTS (
    SELECT 1 FROM kiosk_internal.known_device d WHERE d.device_id = p_device
  ) THEN
    RETURN false;
  END IF;
  SELECT coalesce(sum(g.failures), 0) INTO v_failures
  FROM kiosk_internal.auth_guard g
  WHERE g.scope = 'pin-origin'
    AND g.window_start > now() - interval '5 minutes';
  RETURN v_failures >= 80;
END;
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.pin_matches(p_employee public.kiosk_employees, p_pin text)
RETURNS boolean
LANGUAGE sql
STABLE
AS $$
  SELECT CASE
    WHEN p_pin IS NULL OR btrim(p_pin) !~ '^[0-9]{4}$' THEN false
    WHEN p_employee.pin_hash IS NOT NULL THEN p_employee.pin_hash = extensions.crypt(btrim(p_pin), p_employee.pin_hash)
    ELSE lpad(btrim(p_employee.pin::text), 4, '0') = btrim(p_pin)
  END;
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.set_admin_code(p_code text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosk_internal, extensions
AS $$
BEGIN
  IF p_code IS NULL OR char_length(btrim(p_code)) < 12 THEN
    RAISE EXCEPTION 'El código nuevo debe tener al menos 12 caracteres';
  END IF;
  INSERT INTO kiosk_internal.admin_secret (id, code_hash, updated_at)
  VALUES (1, extensions.crypt(btrim(p_code), extensions.gen_salt('bf')), now())
  ON CONFLICT (id) DO UPDATE
    SET code_hash = EXCLUDED.code_hash, updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION kiosk_internal.set_admin_code(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION kiosk_internal.session_employee(p_token text)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
  SELECT s.employee_id
  FROM kiosk_internal.kiosk_session s
  WHERE s.kind = 'pin'
    AND s.token_hash = kiosk_internal.token_hash(p_token)
    AND s.expires_at > now();
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.admin_session_ok(p_token text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
  SELECT EXISTS (
    SELECT 1 FROM kiosk_internal.kiosk_session s
    WHERE s.kind = 'admin'
      AND s.token_hash = kiosk_internal.token_hash(p_token)
      AND s.expires_at > now()
  );
$$;

DO $$
BEGIN
  IF to_regprocedure('kiosk_internal.admin_code_ok_before_cierre(text)') IS NULL
     AND to_regprocedure('kiosk_internal.admin_code_ok(text)') IS NOT NULL THEN
    ALTER FUNCTION kiosk_internal.admin_code_ok(text) RENAME TO admin_code_ok_before_cierre;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION kiosk_internal.admin_code_ok(p_code text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = kiosk_internal, extensions
AS $$
DECLARE
  v_hash text;
BEGIN
  IF kiosk_internal.admin_session_ok(p_code) THEN
    RETURN true;
  END IF;
  -- Hasta el cierre, el código anterior sigue abriendo el panel viejo.
  -- El código nuevo, si ya se fijó, también vale. Esta comprobación no suma intentos.
  IF NOT EXISTS (SELECT 1 FROM kiosk_internal.closure_state c WHERE c.closed) THEN
    SELECT s.code_hash INTO v_hash FROM kiosk_internal.admin_secret s WHERE s.id = 1;
    IF v_hash IS NOT NULL AND p_code IS NOT NULL AND v_hash = extensions.crypt(p_code, v_hash) THEN
      RETURN true;
    END IF;
    IF to_regprocedure('kiosk_internal.admin_code_ok_before_cierre(text)') IS NOT NULL THEN
      RETURN kiosk_internal.admin_code_ok_before_cierre(p_code);
    END IF;
  END IF;
  RETURN false;
END;
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.employee_from_pin(p_pin text)
RETURNS TABLE (id uuid, name text, manager_id uuid)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
DECLARE
  v_id uuid;
BEGIN
  v_id := kiosk_internal.session_employee(p_pin);
  IF v_id IS NOT NULL THEN
    RETURN QUERY
    SELECT e.id, e.name, e.manager_id
    FROM public.kiosk_employees e
    WHERE e.id = v_id AND coalesce(e.estatus, 'activo') = 'activo';
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM kiosk_internal.closure_state c WHERE c.closed) THEN
    RETURN;
  END IF;
  IF p_pin IS NULL OR btrim(p_pin) !~ '^[0-9]{4}$' THEN
    RETURN;
  END IF;
  RETURN QUERY
  SELECT e.id, e.name, e.manager_id
  FROM public.kiosk_employees e
  WHERE kiosk_internal.pin_matches(e, p_pin)
    AND coalesce(e.estatus, 'activo') = 'activo'
  ORDER BY e.created_at NULLS LAST, e.name
  LIMIT 1;
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_login(p_pin text, p_device text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, kiosk_internal, extensions
AS $$
DECLARE
  v_origin text := kiosk_internal.request_origin();
  v_device text := nullif(btrim(coalesce(p_device, '')), '');
  v_id uuid;
  v_name text;
  v_token text;
  v_action text;
BEGIN
  IF kiosk_internal.guard_locked('pin-origin', v_origin) OR kiosk_internal.global_pin_paused(v_device) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Demasiados intentos. Espera unos minutos.');
  END IF;
  IF p_pin IS NULL OR btrim(p_pin) !~ '^[0-9]{4}$' THEN
    PERFORM kiosk_internal.guard_note('pin-origin', v_origin, false, 40);
    RETURN jsonb_build_object('ok', false, 'error', 'PIN no encontrado');
  END IF;
  SELECT e.id, e.name INTO v_id, v_name
  FROM public.kiosk_employees e
  WHERE kiosk_internal.pin_matches(e, p_pin)
    AND coalesce(e.estatus, 'activo') = 'activo'
  ORDER BY e.created_at NULLS LAST, e.name
  LIMIT 1;
  IF v_id IS NULL THEN
    PERFORM kiosk_internal.guard_note('pin-origin', v_origin, false, 40);
    RETURN jsonb_build_object('ok', false, 'error', 'PIN no encontrado');
  END IF;
  -- Un PIN correcto no borra los fallos de este origen.
  IF v_device IS NOT NULL THEN
    INSERT INTO kiosk_internal.known_device (device_id, last_ok)
    VALUES (v_device, now())
    ON CONFLICT (device_id) DO UPDATE SET last_ok = now();
  END IF;
  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  INSERT INTO kiosk_internal.kiosk_session (token_hash, kind, employee_id, device_id, expires_at)
  VALUES (kiosk_internal.token_hash(v_token), 'pin', v_id, v_device, now() + interval '2 hours');
  SELECT a.action INTO v_action
  FROM public.kiosk_attendance a
  WHERE a.employee_id = v_id
  ORDER BY a."timestamp" DESC
  LIMIT 1;
  RETURN jsonb_build_object(
    'ok', true,
    'token', v_token,
    'id', v_id,
    'name', v_name,
    'is_checked_in', coalesce(v_action, '') IN ('checkin', 'lunch_in')
  );
END;
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.admin_secret_ok(p_code text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = kiosk_internal, extensions
AS $$
DECLARE
  v_hash text;
  v_closed boolean;
BEGIN
  SELECT c.closed INTO v_closed FROM kiosk_internal.closure_state c WHERE c.id = 1;
  SELECT s.code_hash INTO v_hash FROM kiosk_internal.admin_secret s WHERE s.id = 1;
  IF v_hash IS NOT NULL AND p_code IS NOT NULL AND v_hash = extensions.crypt(p_code, v_hash) THEN
    RETURN true;
  END IF;
  IF coalesce(v_closed, false) THEN
    RETURN false;
  END IF;
  IF to_regprocedure('kiosk_internal.admin_code_ok_before_cierre(text)') IS NOT NULL THEN
    RETURN kiosk_internal.admin_code_ok_before_cierre(p_code);
  END IF;
  RETURN false;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_login(p_code text, p_device text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosk_internal, extensions
AS $$
DECLARE
  v_origin text := kiosk_internal.request_origin();
  v_token text;
BEGIN
  IF kiosk_internal.guard_locked('admin-origin', v_origin) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Demasiados intentos. Espera unos minutos.');
  END IF;
  IF NOT kiosk_internal.admin_secret_ok(p_code) THEN
    PERFORM kiosk_internal.guard_note('admin-origin', v_origin, false, 8);
    RETURN jsonb_build_object('ok', false, 'error', 'Código de acceso incorrecto');
  END IF;
  PERFORM kiosk_internal.guard_note('admin-origin', v_origin, true, 8);
  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  INSERT INTO kiosk_internal.kiosk_session (token_hash, kind, employee_id, device_id, expires_at)
  VALUES (kiosk_internal.token_hash(v_token), 'admin', NULL, nullif(btrim(coalesce(p_device, '')), ''), now() + interval '8 hours');
  RETURN jsonb_build_object('ok', true, 'token', v_token);
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_latest_punch(p_token text)
RETURNS TABLE (action text, "timestamp" timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
DECLARE
  v_id uuid := kiosk_internal.session_employee(p_token);
BEGIN
  IF v_id IS NULL THEN
    RETURN;
  END IF;
  RETURN QUERY
  SELECT a.action, a."timestamp"
  FROM public.kiosk_attendance a
  WHERE a.employee_id = v_id
  ORDER BY a."timestamp" DESC
  LIMIT 1;
END;
$$;

CREATE OR REPLACE FUNCTION public.register_attendance_session(
  p_token text,
  p_action text,
  p_lat double precision,
  p_lng double precision,
  p_accuracy double precision,
  p_photo_path text,
  p_photo_sha256 text
)
RETURNS TABLE(employee_id uuid, employee_name text, action text, marked_at timestamptz, saved_location boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
DECLARE
  v_id uuid := kiosk_internal.session_employee(p_token);
  v_name text;
  v_action text;
  v_photo text;
  v_sha text;
  v_ts timestamptz;
  v_last_action text;
  v_last_ts timestamptz;
  v_day_start timestamptz;
BEGIN
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'La sesión expiró. Vuelve a escribir el PIN.';
  END IF;
  SELECT e.name INTO v_name FROM public.kiosk_employees e WHERE e.id = v_id AND coalesce(e.estatus, 'activo') = 'activo';
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'Esta persona está dada de baja.';
  END IF;
  v_action := lower(btrim(coalesce(p_action, '')));
  IF v_action NOT IN ('checkin', 'checkout', 'lunch_out', 'lunch_in') THEN
    RAISE EXCEPTION 'Acción no válida';
  END IF;
  IF v_action IN ('checkin', 'checkout') THEN
    v_photo := btrim(coalesce(p_photo_path, ''));
    IF split_part(v_photo, '/', 1) IS DISTINCT FROM v_id::text THEN
      RAISE EXCEPTION 'La foto no corresponde al empleado. No se registró la asistencia.';
    END IF;
    v_sha := lower(btrim(coalesce(p_photo_sha256, '')));
    IF v_sha !~ '^[0-9a-f]{64}$' THEN
      RAISE EXCEPTION 'Falta la huella de la foto. No se registró la asistencia.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'attendance-photos' AND o.name = v_photo) THEN
      RAISE EXCEPTION 'La foto no está guardada. No se registró la asistencia.';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM kiosk_internal.photo_grant g
      WHERE g.path = v_photo AND g.employee_id = v_id AND g.expires_at > now()
    ) THEN
      RAISE EXCEPTION 'La foto no corresponde a esta entrada. No se registró la asistencia.';
    END IF;
  END IF;
  IF p_lat IS NULL OR p_lng IS NULL OR p_lat < -90 OR p_lat > 90 OR p_lng < -180 OR p_lng > 180 THEN
    RAISE EXCEPTION 'Falta la ubicación. No se registró la asistencia.';
  END IF;
  SELECT a.action, a."timestamp" INTO v_last_action, v_last_ts
  FROM public.kiosk_attendance a
  WHERE a.employee_id = v_id
  ORDER BY a."timestamp" DESC
  LIMIT 1;
  v_day_start := date_trunc('day', now() AT TIME ZONE 'America/Mexico_City') AT TIME ZONE 'America/Mexico_City';
  IF v_action = 'lunch_out' AND (v_last_action IS NULL OR v_last_action NOT IN ('checkin', 'lunch_in')) THEN
    RAISE EXCEPTION 'No hay una entrada abierta. Marca Entrada antes de salir a comer.';
  END IF;
  IF v_action = 'lunch_in' AND (
    v_last_action IS DISTINCT FROM 'lunch_out' OR v_last_ts IS NULL
    OR v_last_ts < v_day_start OR v_last_ts >= v_day_start + interval '1 day'
  ) THEN
    RAISE EXCEPTION 'No hay una salida a comer de hoy. Marca Salida a comer antes del regreso.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.kiosk_attendance a
    WHERE a.employee_id = v_id AND a.action = v_action AND a."timestamp" > now() - interval '60 seconds'
  ) THEN
    RAISE EXCEPTION 'Esta acción ya se registró hace un momento. Espera un minuto para no duplicarla.';
  END IF;
  INSERT INTO public.kiosk_attendance
    (employee_id, employee_name, action, "timestamp", lat, lng, accuracy, photo_path, photo_sha256)
  VALUES (
    v_id, v_name, v_action, now(), p_lat, p_lng, p_accuracy,
    CASE WHEN v_action IN ('checkin', 'checkout') THEN v_photo ELSE NULL END,
    CASE WHEN v_action IN ('checkin', 'checkout') THEN v_sha ELSE NULL END
  )
  RETURNING "timestamp" INTO v_ts;
  DELETE FROM kiosk_internal.photo_grant g WHERE g.path = v_photo;
  RETURN QUERY SELECT v_id, v_name, v_action, v_ts, true;
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_prepare_photo(p_token text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
DECLARE
  v_id uuid := kiosk_internal.session_employee(p_token);
  v_path text;
BEGIN
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'La sesión expiró. Vuelve a escribir el PIN.';
  END IF;
  v_path := v_id::text || '/' || to_char((now() AT TIME ZONE 'America/Mexico_City')::date, 'YYYY-MM-DD')
    || '/' || gen_random_uuid()::text || '.jpg';
  INSERT INTO kiosk_internal.photo_grant (path, employee_id, expires_at)
  VALUES (v_path, v_id, now() + interval '10 minutes');
  RETURN v_path;
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_fetch_attendance(p_token text, p_from timestamptz, p_to timestamptz)
RETURNS TABLE (action text, "timestamp" timestamptz, lat double precision, lng double precision, accuracy double precision, workplace text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
DECLARE
  v_id uuid := kiosk_internal.session_employee(p_token);
BEGIN
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'La sesión expiró. Vuelve a escribir el PIN.';
  END IF;
  RETURN QUERY
  SELECT a.action, a."timestamp", a.lat, a.lng, a.accuracy, public.kiosk_workplace_label(a.lat, a.lng)
  FROM public.kiosk_attendance a
  WHERE a.employee_id = v_id AND a."timestamp" >= p_from AND a."timestamp" <= p_to
  ORDER BY a."timestamp"
  LIMIT 1000;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_prepare_photo_sign(p_token text, p_path text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
BEGIN
  IF NOT kiosk_internal.admin_session_ok(p_token) THEN
    RETURN false;
  END IF;
  IF NOT kiosk_internal.attendance_photo_registered(p_path) THEN
    RETURN false;
  END IF;
  INSERT INTO kiosk_internal.photo_sign_grant (path, expires_at)
  VALUES (p_path, now() + interval '2 minutes')
  ON CONFLICT (path) DO UPDATE SET expires_at = now() + interval '2 minutes';
  RETURN true;
END;
$$;

DROP FUNCTION IF EXISTS public.admin_list_employees(text);
CREATE FUNCTION public.admin_list_employees(p_code text)
RETURNS TABLE (id uuid, name text, pin text, created_at timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  RETURN QUERY
  SELECT e.id, e.name, e.pin, e.created_at
  FROM public.kiosk_employees e
  ORDER BY e.name;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_add_employee(p_code text, p_name text, p_pin text)
RETURNS TABLE (id uuid, name text, pin text, created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_name text := btrim(coalesce(p_name, ''));
  v_pin text := btrim(coalesce(p_pin, ''));
  v_id uuid;
  v_created timestamptz;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  IF char_length(v_name) < 2 OR v_pin !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'Revisa el nombre y el PIN';
  END IF;
  IF EXISTS (SELECT 1 FROM public.kiosk_employees e WHERE kiosk_internal.pin_matches(e, v_pin)) THEN
    RAISE EXCEPTION 'Ese PIN ya está asignado';
  END IF;
  INSERT INTO public.kiosk_employees (name, pin, pin_hash)
  VALUES (v_name, v_pin, extensions.crypt(v_pin, extensions.gen_salt('bf')))
  RETURNING kiosk_employees.id, kiosk_employees.created_at INTO v_id, v_created;
  RETURN QUERY SELECT v_id, v_name, v_pin, v_created;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_set_pin(p_code text, p_employee_id uuid, p_pin text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_pin text := btrim(coalesce(p_pin, ''));
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  IF v_pin !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'El PIN debe tener 4 dígitos';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.kiosk_employees e
    WHERE e.id <> p_employee_id AND kiosk_internal.pin_matches(e, v_pin)
  ) THEN
    RAISE EXCEPTION 'Ese PIN ya está asignado';
  END IF;
  UPDATE public.kiosk_employees
     SET pin = v_pin,
         pin_hash = extensions.crypt(v_pin, extensions.gen_salt('bf'))
   WHERE id = p_employee_id;
  RETURN v_pin;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_employee_has_history(p_code text, p_id uuid)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  RETURN EXISTS (SELECT 1 FROM public.kiosk_attendance a WHERE a.employee_id = p_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_delete_employee(p_code text, p_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  IF EXISTS (SELECT 1 FROM public.kiosk_attendance a WHERE a.employee_id = p_id) THEN
    RAISE EXCEPTION 'No se quitó: esta persona ya tiene asistencia.';
  END IF;
  DELETE FROM public.kiosk_employees e WHERE e.id = p_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_attendance(
  p_code text, p_from timestamptz, p_to timestamptz, p_employee_id uuid, p_offset integer, p_limit integer
)
RETURNS TABLE (
  id uuid, employee_id uuid, employee_name text, action text, "timestamp" timestamptz,
  lat double precision, lng double precision, accuracy double precision,
  photo_path text, photo_sha256 text, workplace text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  RETURN QUERY
  SELECT a.id, a.employee_id, a.employee_name, a.action, a."timestamp",
         a.lat, a.lng, a.accuracy, a.photo_path, a.photo_sha256,
         public.kiosk_workplace_label(a.lat, a.lng)
  FROM public.kiosk_attendance a
  WHERE a."timestamp" >= p_from AND a."timestamp" <= p_to
    AND (p_employee_id IS NULL OR a.employee_id = p_employee_id)
  ORDER BY a."timestamp", a.id
  OFFSET GREATEST(coalesce(p_offset, 0), 0)
  LIMIT LEAST(GREATEST(coalesce(p_limit, 500), 1), 500);
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_list_directory()
RETURNS TABLE (id uuid, name text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT e.id, e.name
  FROM public.kiosk_employees e
  WHERE coalesce(e.estatus, 'activo') = 'activo'
  ORDER BY e.name;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_office_site_read()
RETURNS TABLE (name text, address text, lat double precision, lng double precision, radius_m double precision)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT s.name, s.address, s.lat, s.lng, s.radius_m
  FROM public.kiosk_office_site s
  WHERE s.id = 1;
$$;

CREATE OR REPLACE FUNCTION public.admin_approved_for_employee(p_code text, p_employee_id uuid, p_from date, p_to date)
RETURNS TABLE (employee_id uuid, start_date date, end_date date)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  RETURN QUERY
  SELECT v.employee_id, v.start_date, v.end_date
  FROM public.kiosk_approved_vacations v
  WHERE v.employee_id = p_employee_id AND v.start_date <= p_to AND v.end_date >= p_from
  LIMIT 1000;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_approved_for_employee(text, uuid, date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_approved_for_employee(text, uuid, date, date) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.kiosk_approved_for_employee(p_token text, p_from date, p_to date)
RETURNS TABLE (employee_id uuid, start_date date, end_date date)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
DECLARE
  v_id uuid := kiosk_internal.session_employee(p_token);
BEGIN
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'La sesión expiró. Vuelve a escribir el PIN.';
  END IF;
  RETURN QUERY
  SELECT v.employee_id, v.start_date, v.end_date
  FROM public.kiosk_approved_vacations v
  WHERE v.employee_id = v_id AND v.start_date <= p_to AND v.end_date >= p_from
  LIMIT 1000;
END;
$$;

UPDATE public.kiosk_employees e
   SET pin_hash = extensions.crypt(lpad(btrim(e.pin::text), 4, '0'), extensions.gen_salt('bf'))
 WHERE e.pin_hash IS NULL
   AND lpad(btrim(e.pin::text), 4, '0') ~ '^[0-9]{4}$';

REVOKE ALL ON FUNCTION public.kiosk_login(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_login(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_latest_punch(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.register_attendance_session(text, text, double precision, double precision, double precision, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_prepare_photo(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_fetch_attendance(text, timestamptz, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_prepare_photo_sign(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_list_employees(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_add_employee(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_set_pin(text, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_employee_has_history(text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_delete_employee(text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_list_attendance(text, timestamptz, timestamptz, uuid, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_list_directory() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_office_site_read() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_approved_for_employee(text, date, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.kiosk_login(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_login(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_latest_punch(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.register_attendance_session(text, text, double precision, double precision, double precision, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_prepare_photo(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_fetch_attendance(text, timestamptz, timestamptz) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_prepare_photo_sign(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_employees(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_add_employee(text, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_set_pin(text, uuid, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_employee_has_history(text, uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_delete_employee(text, uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_attendance(text, timestamptz, timestamptz, uuid, integer, integer) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_list_directory() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_office_site_read() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_approved_for_employee(text, date, date) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
