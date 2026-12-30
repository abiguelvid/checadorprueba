-- Checador · paso 22
-- Fase aditiva. No cierra el acceso actual.
--
-- NO se ejecutó contra producción. Córralo a mano antes de publicar el frontend nuevo.
-- Se puede correr más de una vez.
-- No borra empleados, checadas, fotos ni bitácora.
-- El código de RH no va en este archivo. Se fija aparte, como postgres:
--   SELECT kiosk_internal.set_admin_code('el-codigo-nuevo');
-- Esa función no se concede a anon ni a authenticated.

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS dblink;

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

CREATE TABLE IF NOT EXISTS kiosk_internal.pin_backup (
  employee_id uuid PRIMARY KEY,
  pin text NOT NULL
);

CREATE TABLE IF NOT EXISTS kiosk_internal.photo_grant (
  path text PRIMARY KEY,
  employee_id uuid NOT NULL,
  expires_at timestamptz NOT NULL
);

REVOKE ALL ON TABLE kiosk_internal.admin_secret FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.auth_guard FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.pin_backup FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE kiosk_internal.photo_grant FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION kiosk_internal.request_ip()
RETURNS text
LANGUAGE sql
STABLE
AS $$
  SELECT coalesce(
    nullif(split_part(coalesce(current_setting('request.headers', true)::json->>'x-forwarded-for', ''), ',', 1), ''),
    'local'
  );
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.auth_locked(p_scope text, p_key text)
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

CREATE OR REPLACE FUNCTION kiosk_internal.auth_note(p_scope text, p_key text, p_ok boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
DECLARE
  v_sql text;
BEGIN
  -- dblink confirma el contador aunque la función que llama después haga RAISE.
  v_sql := format(
    $q$
      INSERT INTO kiosk_internal.auth_guard (scope, guard_key, failures, window_start, locked_until)
      VALUES (%L, %L, CASE WHEN %L THEN 0 ELSE 1 END, now(), NULL)
      ON CONFLICT (scope, guard_key) DO UPDATE
        SET failures = CASE
              WHEN %L THEN 0
              WHEN kiosk_internal.auth_guard.window_start < now() - interval '15 minutes' THEN 1
              ELSE kiosk_internal.auth_guard.failures + 1
            END,
            window_start = CASE
              WHEN %L OR kiosk_internal.auth_guard.window_start < now() - interval '15 minutes' THEN now()
              ELSE kiosk_internal.auth_guard.window_start
            END,
            locked_until = CASE
              WHEN %L THEN NULL
              WHEN (CASE
                      WHEN kiosk_internal.auth_guard.window_start < now() - interval '15 minutes' THEN 1
                      ELSE kiosk_internal.auth_guard.failures + 1
                    END) >= CASE WHEN %L = 'admin' THEN 8 ELSE 6 END
                THEN now() + interval '15 minutes'
              ELSE kiosk_internal.auth_guard.locked_until
            END
    $q$,
    p_scope, p_key, p_ok, p_ok, p_ok, p_ok, p_scope
  );
  PERFORM public.dblink_exec('dbname=' || current_database(), v_sql);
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
  IF p_code IS NULL OR char_length(btrim(p_code)) < 10 THEN
    RAISE EXCEPTION 'El código nuevo debe tener al menos 10 caracteres';
  END IF;
  INSERT INTO kiosk_internal.admin_secret (id, code_hash, updated_at)
  VALUES (1, extensions.crypt(btrim(p_code), extensions.gen_salt('bf')), now())
  ON CONFLICT (id) DO UPDATE
    SET code_hash = EXCLUDED.code_hash, updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION kiosk_internal.set_admin_code(text) FROM PUBLIC, anon, authenticated;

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
VOLATILE
SECURITY DEFINER
SET search_path = kiosk_internal, extensions
AS $$
DECLARE
  v_hash text;
  v_key text;
  v_ok boolean;
BEGIN
  v_key := kiosk_internal.request_ip();
  IF kiosk_internal.auth_locked('admin', v_key) THEN
    RETURN false;
  END IF;
  SELECT s.code_hash INTO v_hash FROM kiosk_internal.admin_secret s WHERE s.id = 1;
  IF v_hash IS NOT NULL THEN
    v_ok := p_code IS NOT NULL AND v_hash = extensions.crypt(p_code, v_hash);
  ELSIF to_regprocedure('kiosk_internal.admin_code_ok_before_cierre(text)') IS NOT NULL THEN
    v_ok := kiosk_internal.admin_code_ok_before_cierre(p_code);
  ELSE
    v_ok := false;
  END IF;
  PERFORM kiosk_internal.auth_note('admin', v_key, coalesce(v_ok, false));
  RETURN coalesce(v_ok, false);
END;
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.employee_from_pin(p_pin text)
RETURNS TABLE (id uuid, name text, manager_id uuid)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
DECLARE
  v_key text;
  v_row public.kiosk_employees%ROWTYPE;
BEGIN
  v_key := kiosk_internal.request_ip() || ':' || coalesce(btrim(p_pin), '');
  IF p_pin IS NULL OR btrim(p_pin) !~ '^[0-9]{4}$' THEN
    RETURN;
  END IF;
  IF kiosk_internal.auth_locked('pin', v_key) THEN
    RETURN;
  END IF;
  SELECT e.* INTO v_row
  FROM public.kiosk_employees e
  WHERE kiosk_internal.pin_matches(e, p_pin)
    AND coalesce(e.estatus, 'activo') = 'activo'
  ORDER BY e.created_at NULLS LAST, e.name
  LIMIT 1;
  IF NOT FOUND THEN
    PERFORM kiosk_internal.auth_note('pin', v_key, false);
    RETURN;
  END IF;
  PERFORM kiosk_internal.auth_note('pin', v_key, true);
  id := v_row.id;
  name := v_row.name;
  manager_id := v_row.manager_id;
  RETURN NEXT;
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_pin_blocked(p_pin text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
BEGIN
  IF p_pin IS NULL OR btrim(p_pin) !~ '^[0-9]{4}$' THEN
    RETURN false;
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.kiosk_employees e
    WHERE kiosk_internal.pin_matches(e, p_pin)
      AND coalesce(e.estatus, 'activo') = 'activo'
  ) THEN
    RETURN false;
  END IF;
  RETURN EXISTS (
    SELECT 1 FROM public.kiosk_employees e
    WHERE kiosk_internal.pin_matches(e, p_pin)
      AND e.estatus = 'baja'
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_employees(p_code text)
RETURNS TABLE (id uuid, name text, created_at timestamptz)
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
  SELECT e.id, e.name, e.created_at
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
  v_name text;
  v_pin text;
  v_id uuid;
  v_created timestamptz;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  v_name := btrim(coalesce(p_name, ''));
  v_pin := btrim(coalesce(p_pin, ''));
  IF char_length(v_name) < 2 THEN
    RAISE EXCEPTION 'Escribe el nombre del empleado';
  END IF;
  IF v_pin !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'El PIN debe tener 4 dígitos';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.kiosk_employees e
    WHERE e.pin_hash = extensions.crypt(v_pin, e.pin_hash)
       OR (e.pin_hash IS NULL AND lpad(btrim(e.pin::text), 4, '0') = v_pin)
  ) THEN
    RAISE EXCEPTION 'Ese PIN ya está asignado';
  END IF;
  INSERT INTO public.kiosk_employees (name, pin, pin_hash)
  VALUES (v_name, 'pendiente-' || gen_random_uuid()::text, extensions.crypt(v_pin, extensions.gen_salt('bf')))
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
  v_pin text;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  v_pin := btrim(coalesce(p_pin, ''));
  IF v_pin !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'El PIN debe tener 4 dígitos';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.kiosk_employees e WHERE e.id = p_employee_id) THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.kiosk_employees e
    WHERE e.id <> p_employee_id
      AND (
        (e.pin_hash IS NOT NULL AND e.pin_hash = extensions.crypt(v_pin, e.pin_hash))
        OR (e.pin_hash IS NULL AND lpad(btrim(e.pin::text), 4, '0') = v_pin)
      )
  ) THEN
    RAISE EXCEPTION 'Ese PIN ya está asignado';
  END IF;
  UPDATE public.kiosk_employees e
     SET pin_hash = extensions.crypt(v_pin, extensions.gen_salt('bf'))
   WHERE e.id = p_employee_id;
  RETURN v_pin;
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
  p_code text,
  p_from timestamptz,
  p_to timestamptz,
  p_employee_id uuid,
  p_offset integer,
  p_limit integer
)
RETURNS TABLE (
  id uuid,
  employee_id uuid,
  employee_name text,
  action text,
  "timestamp" timestamptz,
  lat double precision,
  lng double precision,
  accuracy double precision,
  photo_path text,
  photo_sha256 text,
  workplace text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_limit integer;
  v_offset integer;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  v_limit := LEAST(GREATEST(coalesce(p_limit, 500), 1), 500);
  v_offset := GREATEST(coalesce(p_offset, 0), 0);
  RETURN QUERY
  SELECT a.id, a.employee_id, a.employee_name, a.action, a."timestamp",
         a.lat, a.lng, a.accuracy, a.photo_path, a.photo_sha256,
         public.kiosk_workplace_label(a.lat, a.lng)
  FROM public.kiosk_attendance a
  WHERE a."timestamp" >= p_from
    AND a."timestamp" <= p_to
    AND (p_employee_id IS NULL OR a.employee_id = p_employee_id)
  ORDER BY a."timestamp", a.id
  OFFSET v_offset
  LIMIT v_limit;
END;
$$;

CREATE OR REPLACE FUNCTION public.verify_pin(p_pin text)
RETURNS TABLE (id uuid, name text, is_checked_in boolean)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
  v_name text;
  v_action text;
BEGIN
  SELECT p.id, p.name INTO v_id, v_name
  FROM kiosk_internal.employee_from_pin(p_pin) p;
  IF v_id IS NULL THEN
    RETURN;
  END IF;
  SELECT a.action INTO v_action
  FROM public.kiosk_attendance a
  WHERE a.employee_id = v_id
  ORDER BY a."timestamp" DESC
  LIMIT 1;
  RETURN QUERY SELECT v_id, v_name, coalesce(v_action, '') IN ('checkin', 'lunch_in');
END;
$$;

REVOKE ALL ON FUNCTION public.verify_pin(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verify_pin(text) TO anon, authenticated;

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

CREATE OR REPLACE FUNCTION public.kiosk_latest_punch(p_pin text)
RETURNS TABLE (action text, "timestamp" timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
BEGIN
  SELECT p.id INTO v_id FROM kiosk_internal.employee_from_pin(p_pin) p;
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

CREATE OR REPLACE FUNCTION public.kiosk_fetch_attendance(
  p_pin text,
  p_from timestamptz,
  p_to timestamptz
)
RETURNS TABLE (
  action text,
  "timestamp" timestamptz,
  lat double precision,
  lng double precision,
  accuracy double precision,
  workplace text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
BEGIN
  SELECT p.id INTO v_id FROM kiosk_internal.employee_from_pin(p_pin) p;
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;
  RETURN QUERY
  SELECT a.action, a."timestamp", a.lat, a.lng, a.accuracy,
         public.kiosk_workplace_label(a.lat, a.lng)
  FROM public.kiosk_attendance a
  WHERE a.employee_id = v_id
    AND a."timestamp" >= p_from
    AND a."timestamp" <= p_to
  ORDER BY a."timestamp"
  LIMIT 1000;
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_prepare_photo(p_pin text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, kiosk_internal
AS $$
DECLARE
  v_id uuid;
  v_path text;
BEGIN
  SELECT p.id INTO v_id FROM kiosk_internal.employee_from_pin(p_pin) p;
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;
  v_path := v_id::text || '/' || to_char((now() AT TIME ZONE 'America/Mexico_City')::date, 'YYYY-MM-DD')
    || '/' || gen_random_uuid()::text || '.jpg';
  INSERT INTO kiosk_internal.photo_grant (path, employee_id, expires_at)
  VALUES (v_path, v_id, now() + interval '10 minutes');
  RETURN v_path;
END;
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

-- Hash de los PIN actuales, sin quitar todavía el PIN en claro.
UPDATE public.kiosk_employees e
   SET pin_hash = extensions.crypt(lpad(btrim(e.pin::text), 4, '0'), extensions.gen_salt('bf'))
 WHERE e.pin_hash IS NULL
   AND lpad(btrim(e.pin::text), 4, '0') ~ '^[0-9]{4}$';

REVOKE ALL ON FUNCTION public.admin_list_employees(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_add_employee(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_set_pin(text, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_delete_employee(text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_list_attendance(text, timestamptz, timestamptz, uuid, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_list_directory() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_latest_punch(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_fetch_attendance(text, timestamptz, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_prepare_photo(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_office_site_read() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.admin_list_employees(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_add_employee(text, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_set_pin(text, uuid, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_delete_employee(text, uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_attendance(text, timestamptz, timestamptz, uuid, integer, integer) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_list_directory() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_latest_punch(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_fetch_attendance(text, timestamptz, timestamptz) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_prepare_photo(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_office_site_read() TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.register_attendance(p_pin text, p_action text, p_lat double precision DEFAULT NULL::double precision, p_lng double precision DEFAULT NULL::double precision, p_accuracy double precision DEFAULT NULL::double precision, p_photo_path text DEFAULT NULL::text, p_photo_sha256 text DEFAULT NULL::text)
RETURNS TABLE(employee_id uuid, employee_name text, action text, marked_at timestamp with time zone, saved_location boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_id uuid;
  v_name text;
  v_action text;
  v_lat double precision;
  v_lng double precision;
  v_acc double precision;
  v_photo text;
  v_sha text;
  v_ts timestamptz;
  v_saved boolean := false;
  v_last_action text;
  v_last_ts timestamptz;
  v_day_start timestamptz;
  v_key text;
BEGIN
  v_action := lower(btrim(coalesce(p_action, '')));
  IF v_action NOT IN ('checkin', 'checkout', 'lunch_out', 'lunch_in') THEN
    RAISE EXCEPTION 'Acción no válida';
  END IF;
  IF p_pin IS NULL OR p_pin !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;
  v_key := kiosk_internal.request_ip() || ':' || p_pin;
  IF kiosk_internal.auth_locked('pin', v_key) THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;

  SELECT e.id, e.name
    INTO v_id, v_name
  FROM public.kiosk_employees e
  WHERE kiosk_internal.pin_matches(e, p_pin)
  ORDER BY CASE WHEN coalesce(e.estatus, 'activo') = 'activo' THEN 0 ELSE 1 END,
           e.created_at NULLS LAST, e.name
  LIMIT 1;

  IF NOT FOUND THEN
    PERFORM kiosk_internal.auth_note('pin', v_key, false);
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;
  PERFORM kiosk_internal.auth_note('pin', v_key, true);

  IF v_action IN ('checkin', 'checkout') THEN
    v_photo := btrim(coalesce(p_photo_path, ''));
    IF v_photo !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9]{4}-[0-9]{2}-[0-9]{2}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$' THEN
      RAISE EXCEPTION 'Falta la foto. No se registró la asistencia.';
    END IF;
    IF split_part(v_photo, '/', 1) IS DISTINCT FROM v_id::text THEN
      RAISE EXCEPTION 'La foto no corresponde al empleado. No se registró la asistencia.';
    END IF;
    v_sha := lower(btrim(coalesce(p_photo_sha256, '')));
    IF v_sha !~ '^[0-9a-f]{64}$' THEN
      RAISE EXCEPTION 'Falta la huella de la foto. No se registró la asistencia.';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM storage.objects o
      WHERE o.bucket_id = 'attendance-photos' AND o.name = v_photo
    ) THEN
      RAISE EXCEPTION 'La foto no está guardada. No se registró la asistencia.';
    END IF;
  ELSE
    v_photo := NULL;
    v_sha := NULL;
  END IF;

  SELECT a.action, a."timestamp"
    INTO v_last_action, v_last_ts
  FROM public.kiosk_attendance a
  WHERE a.employee_id = v_id
  ORDER BY a."timestamp" DESC
  LIMIT 1;

  v_day_start := date_trunc('day', now() AT TIME ZONE 'America/Mexico_City') AT TIME ZONE 'America/Mexico_City';

  IF v_action = 'lunch_out' THEN
    IF v_last_action IS NULL OR v_last_action NOT IN ('checkin', 'lunch_in') THEN
      RAISE EXCEPTION 'No hay una entrada abierta. Marca Entrada antes de salir a comer.';
    END IF;
  ELSIF v_action = 'lunch_in' THEN
    IF v_last_action IS DISTINCT FROM 'lunch_out'
       OR v_last_ts IS NULL
       OR v_last_ts < v_day_start
       OR v_last_ts >= v_day_start + interval '1 day' THEN
      RAISE EXCEPTION 'No hay una salida a comer de hoy. Marca Salida a comer antes del regreso.';
    END IF;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.kiosk_attendance a
    WHERE a.employee_id = v_id
      AND a.action = v_action
      AND a."timestamp" > now() - interval '60 seconds'
  ) THEN
    RAISE EXCEPTION 'Esta acción ya se registró hace un momento. Espera un minuto para no duplicarla.';
  END IF;

  IF p_lat IS NULL OR p_lng IS NULL OR p_lat < -90 OR p_lat > 90 OR p_lng < -180 OR p_lng > 180 THEN
    RAISE EXCEPTION 'Falta la ubicación. No se registró la asistencia.';
  END IF;
  v_lat := p_lat;
  v_lng := p_lng;
  v_saved := true;
  IF p_accuracy IS NOT NULL AND p_accuracy >= 0 AND p_accuracy < 1000000 THEN
    v_acc := p_accuracy;
  END IF;

  INSERT INTO public.kiosk_attendance
    (employee_id, employee_name, action, "timestamp", lat, lng, accuracy, photo_path, photo_sha256)
  VALUES (v_id, v_name, v_action, now(), v_lat, v_lng, v_acc, v_photo, v_sha)
  RETURNING "timestamp" INTO v_ts;

  RETURN QUERY SELECT v_id, v_name, v_action, v_ts, v_saved;
END;
$function$;

NOTIFY pgrst, 'reload schema';
