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
WITH (security_invoker = true) AS
SELECT id, name, created_at
FROM public.kiosk_employees
WHERE coalesce(estatus, 'activo') = 'activo';

COMMENT ON VIEW public.kiosk_employees_activos IS
  'Personas activas: id, nombre y alta. Sin PIN. El tablero y las listas vivas leen esto.';

CREATE OR REPLACE VIEW public.kiosk_employees_recordatorio
WITH (security_invoker = true) AS
SELECT id, name
FROM public.kiosk_employees
WHERE coalesce(estatus, 'activo') = 'activo';

COMMENT ON VIEW public.kiosk_employees_recordatorio IS
  'Lista para el recordatorio del checador. Solo activos. Sin PIN, correo ni motivo de baja.';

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
DECLARE
  v_estatus text;
BEGIN
  IF p_pin IS NULL OR btrim(p_pin) !~ '^[0-9]{4}$' THEN
    RETURN false;
  END IF;
  SELECT e.estatus
    INTO v_estatus
  FROM public.kiosk_employees e
  WHERE lpad(btrim(e.pin::text), 4, '0') = btrim(p_pin)
  ORDER BY e.created_at NULLS LAST, e.name
  LIMIT 1;
  RETURN FOUND AND v_estatus = 'baja';
END;
$$;

COMMENT ON FUNCTION public.kiosk_pin_blocked(text) IS
  'True si ese PIN pertenece a una persona dada de baja. No devuelve el nombre.';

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
