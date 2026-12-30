-- Checador · paso 19
-- Dar de baja y reactivar sin borrar nada.
--
-- NO se ejecutó contra la base de producción. Córralo en el SQL Editor
-- después del 18. Se puede correr más de una vez.
-- No borra empleados, checadas, fotos, vacaciones ni la ficha.
-- No guarda sueldo, CURP, RFC, NSS ni banco.
--
-- Ya existen kiosk_employees.estatus ('activo' o 'baja') y fecha_baja
-- desde el SQL 15. Este archivo los reutiliza. Agrega motivo_baja, opcional.
--
-- Efectos de una baja:
--   * el PIN deja de servir en el kiosko y en Mi espacio
--   * un trigger rechaza checadas nuevas de esa persona
--   * las vistas de activos y de recordatorio ya no la incluyen
--   * el historial, las fotos, las vacaciones y la ficha se quedan
--
-- Las vistas de activos no usan security_invoker. En producción la llave
-- anon no puede leer kiosk_employees.estatus, y una vista invoker que
-- filtra por esa columna responde permission denied. La vista corre con
-- los permisos de quien la crea y solo entrega id, nombre y alta.
-- No abre estatus, PIN, motivo_baja ni el resto de columnas.
--
-- Reactivar (reingreso) vuelve estatus a activo y limpia fecha y motivo.
-- El cambio queda en la bitácora porque actualiza kiosk_employees.
--
-- Recordatorio automático (Ausencio u otro proceso):
--   SELECT id, name FROM public.kiosk_employees_recordatorio;
-- Esa vista solo trae gente activa. No incluye PIN ni motivo.

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS motivo_baja text;

COMMENT ON COLUMN public.kiosk_employees.motivo_baja IS
  'Motivo opcional de la baja. Lo captura RH. Vacío si sigue activa o si no se anotó.';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_motivo_baja_len'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_motivo_baja_len
      CHECK (motivo_baja IS NULL OR char_length(motivo_baja) BETWEEN 2 AND 280);
  END IF;
END $$;

REVOKE SELECT (motivo_baja) ON TABLE public.kiosk_employees FROM PUBLIC, anon, authenticated;
REVOKE UPDATE (motivo_baja) ON TABLE public.kiosk_employees FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE VIEW public.kiosk_employees_activos
WITH (security_invoker = false, security_barrier = true) AS
SELECT id, name, created_at
FROM public.kiosk_employees
WHERE coalesce(estatus, 'activo') = 'activo';

COMMENT ON VIEW public.kiosk_employees_activos IS
  'Personas activas: id, nombre y alta. Sin PIN. El tablero y las listas vivas leen esto.';

CREATE OR REPLACE VIEW public.kiosk_employees_recordatorio
WITH (security_invoker = false, security_barrier = true) AS
SELECT id, name
FROM public.kiosk_employees
WHERE coalesce(estatus, 'activo') = 'activo';

COMMENT ON VIEW public.kiosk_employees_recordatorio IS
  'Lista para el recordatorio del checador. Solo activos. Sin PIN, correo ni motivo de baja.';

-- Si una corrida anterior dejó security_invoker, CREATE OR REPLACE no siempre lo quita.
ALTER VIEW public.kiosk_employees_activos SET (security_invoker = false, security_barrier = true);
ALTER VIEW public.kiosk_employees_recordatorio SET (security_invoker = false, security_barrier = true);

REVOKE ALL ON TABLE public.kiosk_employees_activos FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_employees_recordatorio FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_employees_activos TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_employees_recordatorio TO anon, authenticated;

DO $$
BEGIN
  CREATE OR REPLACE FUNCTION kiosk_internal.employee_from_pin(p_pin text)
  RETURNS TABLE (id uuid, name text, manager_id uuid)
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path = public
  AS $fn$
  #variable_conflict use_column
  BEGIN
    IF p_pin IS NULL OR btrim(p_pin) !~ '^[0-9]{4}$' THEN
      RETURN;
    END IF;

    RETURN QUERY
    SELECT e.id, e.name, e.manager_id
    FROM public.kiosk_employees e
    WHERE lpad(btrim(e.pin::text), 4, '0') = btrim(p_pin)
      AND coalesce(e.estatus, 'activo') = 'activo'
    ORDER BY e.created_at NULLS LAST, e.name
    LIMIT 1;
  END;
  $fn$;
  REVOKE ALL ON FUNCTION kiosk_internal.employee_from_pin(text) FROM PUBLIC, anon, authenticated;
EXCEPTION WHEN others THEN
  RAISE NOTICE 'No se reemplazó employee_from_pin: %. El kiosko y Mi espacio igual bloquean la baja con kiosk_pin_blocked.', SQLERRM;
END $$;

CREATE OR REPLACE FUNCTION public.kiosk_pin_blocked(p_pin text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_pin IS NULL OR btrim(p_pin) !~ '^[0-9]{4}$' THEN
    RETURN false;
  END IF;
  -- Si una persona activa tiene el mismo PIN, no se bloquea.
  -- En producción el PIN es único; esto cubre el caso de que esa regla no aplique.
  IF EXISTS (
    SELECT 1
    FROM public.kiosk_employees e
    WHERE lpad(btrim(e.pin::text), 4, '0') = btrim(p_pin)
      AND coalesce(e.estatus, 'activo') = 'activo'
  ) THEN
    RETURN false;
  END IF;
  RETURN EXISTS (
    SELECT 1
    FROM public.kiosk_employees e
    WHERE lpad(btrim(e.pin::text), 4, '0') = btrim(p_pin)
      AND e.estatus = 'baja'
  );
END;
$$;

COMMENT ON FUNCTION public.kiosk_pin_blocked(text) IS
  'True solo si ese PIN es de una persona dada de baja y ninguna persona activa lo tiene. No devuelve el nombre.';

REVOKE ALL ON FUNCTION public.kiosk_pin_blocked(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.kiosk_pin_blocked(text) TO anon, authenticated;

CREATE OR REPLACE FUNCTION kiosk_internal.reject_punch_if_baja()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_estatus text;
BEGIN
  IF NEW.employee_id IS NULL THEN
    RETURN NEW;
  END IF;
  SELECT e.estatus INTO v_estatus
  FROM public.kiosk_employees e
  WHERE e.id = NEW.employee_id;
  IF v_estatus = 'baja' THEN
    RAISE EXCEPTION 'Esta persona está dada de baja. No se registró la asistencia.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS kiosk_attendance_reject_baja ON public.kiosk_attendance;
CREATE TRIGGER kiosk_attendance_reject_baja
  BEFORE INSERT ON public.kiosk_attendance
  FOR EACH ROW
  EXECUTE FUNCTION kiosk_internal.reject_punch_if_baja();

-- Misma función de producción. Solo cambia la búsqueda del PIN:
-- si hay una persona activa con ese PIN, la checada es de ella.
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
  v_has_loc boolean;
  v_has_photo boolean;
  v_has_sha boolean;
  v_photo text;
  v_sha text;
  v_ts timestamptz;
  v_saved boolean := false;
  v_last_action text;
  v_last_ts timestamptz;
  v_day_start timestamptz;
BEGIN
  v_action := lower(btrim(coalesce(p_action, '')));
  IF v_action NOT IN ('checkin', 'checkout', 'lunch_out', 'lunch_in') THEN
    RAISE EXCEPTION 'Acción no válida';
  END IF;
  IF p_pin IS NULL OR p_pin !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;

  SELECT e.id, e.name
    INTO v_id, v_name
  FROM public.kiosk_employees e
  WHERE lpad(btrim(e.pin::text), 4, '0') = p_pin
  ORDER BY CASE WHEN coalesce(e.estatus, 'activo') = 'activo' THEN 0 ELSE 1 END,
           e.created_at NULLS LAST, e.name
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;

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

  v_lat := NULL;
  v_lng := NULL;
  v_acc := NULL;
  IF p_lat IS NOT NULL AND p_lng IS NOT NULL
     AND p_lat BETWEEN -90 AND 90
     AND p_lng BETWEEN -180 AND 180 THEN
    v_lat := p_lat;
    v_lng := p_lng;
    v_saved := true;
    IF p_accuracy IS NOT NULL AND p_accuracy >= 0 AND p_accuracy < 1000000 THEN
      v_acc := p_accuracy;
    END IF;
  END IF;

  SELECT
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'kiosk_attendance' AND column_name = 'lat'
    )
    AND EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'kiosk_attendance' AND column_name = 'lng'
    )
    AND EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'kiosk_attendance' AND column_name = 'accuracy'
    )
  INTO v_has_loc;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'kiosk_attendance' AND column_name = 'photo_path'
  ) INTO v_has_photo;

  IF NOT v_has_photo THEN
    RAISE EXCEPTION 'Falta la columna photo_path. Corre sql/04_foto_kiosk_attendance.sql. No se registró la asistencia.';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'kiosk_attendance' AND column_name = 'photo_sha256'
  ) INTO v_has_sha;

  IF NOT v_has_sha THEN
    RAISE EXCEPTION 'Falta la columna photo_sha256. Corre sql/06_bitacora_auditoria.sql. No se registró la asistencia.';
  END IF;

  IF v_has_loc THEN
    EXECUTE $q$
      INSERT INTO public.kiosk_attendance
        (employee_id, employee_name, action, "timestamp", lat, lng, accuracy, photo_path, photo_sha256)
      VALUES ($1, $2, $3, now(), $4, $5, $6, $7, $8)
      RETURNING "timestamp"
    $q$
    INTO v_ts
    USING v_id, v_name, v_action, v_lat, v_lng, v_acc, v_photo, v_sha;
    IF v_lat IS NULL OR v_lng IS NULL THEN
      v_saved := false;
    END IF;
  ELSE
    EXECUTE $q$
      INSERT INTO public.kiosk_attendance
        (employee_id, employee_name, action, "timestamp", photo_path, photo_sha256)
      VALUES ($1, $2, $3, now(), $4, $5)
      RETURNING "timestamp"
    $q$
    INTO v_ts
    USING v_id, v_name, v_action, v_photo, v_sha;
    v_saved := false;
  END IF;

  RETURN QUERY
  SELECT v_id, v_name, v_action, v_ts, v_saved;
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_dar_de_baja(
  p_code text,
  p_employee_id uuid,
  p_fecha_baja date,
  p_motivo text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_today date;
  v_motivo text;
  v_ingreso date;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.kiosk_employees e WHERE e.id = p_employee_id) THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;

  v_today := (now() AT TIME ZONE 'America/Mexico_City')::date;
  IF p_fecha_baja IS NULL OR p_fecha_baja < DATE '1970-01-01' OR p_fecha_baja > v_today THEN
    RAISE EXCEPTION 'La fecha de baja tiene que estar entre 1970 y hoy';
  END IF;

  SELECT e.fecha_ingreso INTO v_ingreso
  FROM public.kiosk_employees e
  WHERE e.id = p_employee_id;
  IF v_ingreso IS NOT NULL AND p_fecha_baja < v_ingreso THEN
    RAISE EXCEPTION 'La fecha de baja no puede ser anterior al ingreso';
  END IF;

  v_motivo := nullif(regexp_replace(btrim(coalesce(p_motivo, '')), '\s+', ' ', 'g'), '');
  IF v_motivo IS NOT NULL AND (char_length(v_motivo) < 2 OR char_length(v_motivo) > 280) THEN
    RAISE EXCEPTION 'El motivo debe tener entre 2 y 280 caracteres';
  END IF;

  UPDATE public.kiosk_employees e
     SET estatus = 'baja',
         fecha_baja = p_fecha_baja,
         motivo_baja = v_motivo
   WHERE e.id = p_employee_id;

  RETURN jsonb_build_object(
    'id', p_employee_id,
    'estatus', 'baja',
    'fecha_baja', p_fecha_baja,
    'motivo_baja', v_motivo
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_reactivar_empleado(
  p_code text,
  p_employee_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.kiosk_employees e WHERE e.id = p_employee_id) THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;

  UPDATE public.kiosk_employees e
     SET estatus = 'activo',
         fecha_baja = NULL,
         motivo_baja = NULL
   WHERE e.id = p_employee_id;

  RETURN jsonb_build_object(
    'id', p_employee_id,
    'estatus', 'activo',
    'fecha_baja', NULL,
    'motivo_baja', NULL
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_employee_baja(p_code text, p_employee_id uuid)
RETURNS TABLE (
  id uuid,
  estatus text,
  fecha_baja date,
  motivo_baja text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  RETURN QUERY
  SELECT e.id, e.estatus, e.fecha_baja, e.motivo_baja
  FROM public.kiosk_employees e
  WHERE e.id = p_employee_id;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_dar_de_baja(text, uuid, date, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_reactivar_empleado(text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_employee_baja(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_dar_de_baja(text, uuid, date, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_reactivar_empleado(text, uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_employee_baja(text, uuid) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT SELECT ON TABLE public.kiosk_employees_activos TO service_role';
    EXECUTE 'GRANT SELECT ON TABLE public.kiosk_employees_recordatorio TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.kiosk_pin_blocked(text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_dar_de_baja(text, uuid, date, text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_reactivar_empleado(text, uuid) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_employee_baja(text, uuid) TO service_role';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. motivo = 1, activos = true, recordatorio = true,
-- bloquear = true, baja = true, reactivar = true.
SELECT
  (
    SELECT count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'kiosk_employees'
      AND column_name = 'motivo_baja'
  ) AS motivo,
  to_regclass('public.kiosk_employees_activos') IS NOT NULL AS activos,
  to_regclass('public.kiosk_employees_recordatorio') IS NOT NULL AS recordatorio,
  to_regprocedure('public.kiosk_pin_blocked(text)') IS NOT NULL AS bloquear,
  to_regprocedure('public.admin_dar_de_baja(text,uuid,date,text)') IS NOT NULL AS baja,
  to_regprocedure('public.admin_reactivar_empleado(text,uuid)') IS NOT NULL AS reactivar;
