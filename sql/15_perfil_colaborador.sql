-- Checador · paso 15
-- Ficha del colaborador: puesto, área, correo de trabajo, estatus y fecha de baja.
-- La antigüedad, el saldo, las solicitudes, los días tomados, los festivos,
-- las entradas recientes y las faltas del mes se calculan. No se guardan aparte.
--
-- NO se ejecutó contra la base de producción. Córralo en el SQL Editor
-- después del 14. Se puede correr más de una vez.
-- No borra empleados, solicitudes, festivos ni checadas. No toca la ubicación.
-- No crea una tabla nueva: las columnas van en kiosk_employees, que ya está
-- en la bitácora. No hace falta cambiar la lista de write_kiosk_audit.
--
-- No guarda salario, CURP, RFC, NSS, banco ni documentos.
-- Este archivo no trae nombres, correos ni PIN de personas reales.
--
-- La ficha se lee y se edita solo con las funciones de abajo. Piden el mismo
-- código de la admin. La llave pública no puede leer ni editar puesto, área,
-- correo, estatus ni fecha de baja.
--
-- El SQL 03 sigue sin ser parte de este paso. Mientras no se corra, la llave
-- pública todavía puede leer el PIN y cambiar nombre, PIN y manager directo
-- en kiosk_employees. El correo de la ficha no queda en esa lectura.
--
-- Supuestos:
--   * Activo no lleva fecha de baja. Baja sí la exige, y no puede ser futura.
--   * La antigüedad sale de fecha_ingreso. En una baja se cuenta hasta esa fecha.
--   * Una falta del mes es un lunes a viernes, hasta hoy en Ciudad de México,
--     que no es festivo, que no está dentro de vacaciones o día personal ya
--     aprobados, y que no tiene entrada. Lo pendiente sigue contando como falta.
--   * El saldo usa las funciones del SQL 14.

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS fecha_ingreso date;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS puesto text;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS area text;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS correo text;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS estatus text;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS fecha_baja date;

UPDATE public.kiosk_employees
   SET estatus = 'activo'
 WHERE estatus IS NULL;

ALTER TABLE public.kiosk_employees
  ALTER COLUMN estatus SET DEFAULT 'activo';

ALTER TABLE public.kiosk_employees
  ALTER COLUMN estatus SET NOT NULL;

COMMENT ON COLUMN public.kiosk_employees.puesto IS
  'Puesto de trabajo. Lo captura RH. No es salario.';
COMMENT ON COLUMN public.kiosk_employees.area IS
  'Área o equipo. Lo captura RH.';
COMMENT ON COLUMN public.kiosk_employees.correo IS
  'Correo de trabajo. Lo captura RH. No es un dato público del kiosko.';
COMMENT ON COLUMN public.kiosk_employees.estatus IS
  'activo o baja. Lo captura RH.';
COMMENT ON COLUMN public.kiosk_employees.fecha_baja IS
  'Día de la baja. Vacío mientras la persona sigue activa.';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_puesto_len'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_puesto_len
      CHECK (puesto IS NULL OR char_length(puesto) BETWEEN 2 AND 80);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_area_len'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_area_len
      CHECK (area IS NULL OR char_length(area) BETWEEN 2 AND 80);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_correo_chk'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_correo_chk
      CHECK (
        correo IS NULL
        OR correo ~ '^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$'
      );
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_estatus_chk'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_estatus_chk
      CHECK (estatus IN ('activo', 'baja'));
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_baja_chk'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_baja_chk
      CHECK (
        (estatus = 'activo' AND fecha_baja IS NULL)
        OR (estatus = 'baja' AND fecha_baja IS NOT NULL)
      );
  END IF;
END $$;

-- La llave pública conserva, mientras el SQL 03 no se haya corrido, lo que ya
-- podía hacer: leer id, nombre, PIN, alta, manager y fecha de ingreso; insertar
-- nombre y PIN; editar esas columnas viejas; y borrar la fila. No puede leer ni
-- editar puesto, área, correo, estatus ni fecha de baja.
-- Si el SQL 03 ya corrió, este archivo no le devuelve el PIN ni las escrituras.

DO $$
DECLARE
  v_abierto boolean;
BEGIN
  v_abierto := has_column_privilege('anon', 'public.kiosk_employees', 'pin', 'SELECT');
  REVOKE ALL ON TABLE public.kiosk_employees FROM PUBLIC, anon, authenticated;
  IF v_abierto THEN
    EXECUTE 'GRANT SELECT (id, name, pin, created_at, manager_id, fecha_ingreso) ON TABLE public.kiosk_employees TO anon, authenticated';
    EXECUTE 'GRANT INSERT (name, pin) ON TABLE public.kiosk_employees TO anon, authenticated';
    EXECUTE 'GRANT UPDATE (name, pin, manager_id, fecha_ingreso) ON TABLE public.kiosk_employees TO anon, authenticated';
    EXECUTE 'GRANT DELETE ON TABLE public.kiosk_employees TO anon, authenticated';
  ELSE
    EXECUTE 'GRANT SELECT (id, name, created_at) ON TABLE public.kiosk_employees TO anon, authenticated';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION kiosk_internal.employee_profile_json(p_employee uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_emp public.kiosk_employees%ROWTYPE;
  v_manager text;
  v_today date;
  v_hasta date;
  v_years integer;
  v_months integer;
  v_antiguedad text;
  v_balance jsonb;
  v_solicitudes jsonb;
  v_tomados jsonb;
  v_tomados_total integer;
  v_festivos jsonb;
  v_entradas jsonb;
  v_faltas jsonb;
  v_faltas_total integer;
  v_month_start date;
BEGIN
  SELECT * INTO v_emp
  FROM public.kiosk_employees e
  WHERE e.id = p_employee;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT m.name INTO v_manager
  FROM public.kiosk_employees m
  WHERE m.id = v_emp.manager_id;

  v_today := (now() AT TIME ZONE 'America/Mexico_City')::date;
  IF v_emp.fecha_ingreso IS NULL THEN
    v_antiguedad := 'Sin fecha de ingreso';
  ELSE
    v_hasta := CASE
      WHEN v_emp.estatus = 'baja' AND v_emp.fecha_baja IS NOT NULL THEN v_emp.fecha_baja
      ELSE v_today
    END;
    v_years := date_part('year', age(v_hasta, v_emp.fecha_ingreso))::integer;
    v_months := date_part('month', age(v_hasta, v_emp.fecha_ingreso))::integer;
    v_antiguedad :=
      CASE WHEN v_years = 1 THEN '1 año' ELSE v_years::text || ' años' END
      || ' y ' ||
      CASE WHEN v_months = 1 THEN '1 mes' ELSE v_months::text || ' meses' END;
    IF v_emp.estatus = 'baja' THEN
      v_antiguedad := v_antiguedad || ', contados hasta la fecha de baja';
    END IF;
  END IF;

  v_balance := kiosk_internal.balance_json(p_employee, v_today);

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'tipo', s.request_type,
    'inicio', s.start_date,
    'fin', s.end_date,
    'estado', s.status,
    'nota', s.note
  ) ORDER BY s.start_date DESC, s.created_at DESC), '[]'::jsonb)
    INTO v_solicitudes
  FROM (
    SELECT r.id, coalesce(r.request_type, 'vacaciones') AS request_type,
           r.start_date, r.end_date, r.status, r.note, r.created_at
    FROM public.kiosk_vacation_requests r
    WHERE r.employee_id = p_employee
    ORDER BY r.start_date DESC, r.created_at DESC
    LIMIT 30
  ) s;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', t.id,
    'tipo', t.request_type,
    'inicio', t.start_date,
    'fin', t.end_date,
    'dias_habiles', t.dias
  ) ORDER BY t.start_date DESC), '[]'::jsonb),
         coalesce(sum(t.dias), 0)::integer
    INTO v_tomados, v_tomados_total
  FROM (
    SELECT r.id, coalesce(r.request_type, 'vacaciones') AS request_type,
           r.start_date, r.end_date,
           kiosk_internal.span_working_days(r.start_date, r.end_date, r.start_date, r.end_date) AS dias
    FROM public.kiosk_vacation_requests r
    WHERE r.employee_id = p_employee
      AND r.status = 'approved'
  ) t;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'fecha', h.holiday_date,
    'nombre', h.name
  ) ORDER BY h.holiday_date), '[]'::jsonb)
    INTO v_festivos
  FROM public.kiosk_holidays h
  WHERE h.holiday_date >= date_trunc('year', v_today::timestamp)::date
    AND h.holiday_date < (date_trunc('year', v_today::timestamp) + interval '1 year')::date;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'accion', a.action,
    'cuando', a.timestamp
  ) ORDER BY a.timestamp DESC), '[]'::jsonb)
    INTO v_entradas
  FROM (
    SELECT att.action, att.timestamp
    FROM public.kiosk_attendance att
    WHERE att.employee_id = p_employee
    ORDER BY att.timestamp DESC
    LIMIT 15
  ) a;

  v_month_start := date_trunc('month', v_today::timestamp)::date;
  SELECT coalesce(jsonb_agg(to_jsonb(d.day) ORDER BY d.day), '[]'::jsonb),
         count(*)::integer
    INTO v_faltas, v_faltas_total
  FROM (
    SELECT g.day::date AS day
    FROM generate_series(v_month_start, v_today, interval '1 day') AS g(day)
    WHERE EXTRACT(DOW FROM g.day) NOT IN (0, 6)
      AND NOT EXISTS (
        SELECT 1 FROM public.kiosk_holidays h
        WHERE h.holiday_date = g.day::date
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.kiosk_vacation_requests r
        WHERE r.employee_id = p_employee
          AND r.status = 'approved'
          AND g.day::date BETWEEN r.start_date AND r.end_date
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.kiosk_attendance att
        WHERE att.employee_id = p_employee
          AND att.action = 'checkin'
          AND (att.timestamp AT TIME ZONE 'America/Mexico_City')::date = g.day::date
      )
  ) d;

  RETURN jsonb_build_object(
    'id', v_emp.id,
    'nombre', v_emp.name,
    'puesto', v_emp.puesto,
    'area', v_emp.area,
    'correo', v_emp.correo,
    'manager_id', v_emp.manager_id,
    'manager_nombre', v_manager,
    'fecha_ingreso', v_emp.fecha_ingreso,
    'antiguedad', v_antiguedad,
    'estatus', v_emp.estatus,
    'fecha_baja', v_emp.fecha_baja,
    'alta_checador', v_emp.created_at,
    'saldo', v_balance,
    'solicitudes', v_solicitudes,
    'dias_tomados', v_tomados,
    'dias_tomados_total', v_tomados_total,
    'festivos', v_festivos,
    'entradas', v_entradas,
    'faltas_mes', jsonb_build_object(
      'mes', to_char(v_today, 'YYYY-MM'),
      'total', v_faltas_total,
      'fechas', v_faltas
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION kiosk_internal.employee_profile_json(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_employee_profile(p_code text, p_employee_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_profile jsonb;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  v_profile := kiosk_internal.employee_profile_json(p_employee_id);
  IF v_profile IS NULL THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;
  RETURN v_profile;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_save_employee_profile(
  p_code text,
  p_employee_id uuid,
  p_name text,
  p_puesto text,
  p_area text,
  p_correo text,
  p_manager_id uuid,
  p_fecha_ingreso date,
  p_estatus text,
  p_fecha_baja date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_name text;
  v_puesto text;
  v_area text;
  v_correo text;
  v_estatus text;
  v_today date;
  v_id uuid;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.kiosk_employees e WHERE e.id = p_employee_id) THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;

  v_name := nullif(regexp_replace(btrim(coalesce(p_name, '')), '\s+', ' ', 'g'), '');
  IF v_name IS NULL OR char_length(v_name) < 2 OR char_length(v_name) > 120 THEN
    RAISE EXCEPTION 'El nombre debe tener entre 2 y 120 caracteres';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.kiosk_employees e
    WHERE e.id <> p_employee_id
      AND lower(e.name) = lower(v_name)
  ) THEN
    RAISE EXCEPTION 'Ya existe un empleado con ese nombre';
  END IF;

  v_puesto := nullif(regexp_replace(btrim(coalesce(p_puesto, '')), '\s+', ' ', 'g'), '');
  v_area := nullif(regexp_replace(btrim(coalesce(p_area, '')), '\s+', ' ', 'g'), '');
  IF v_puesto IS NOT NULL AND (char_length(v_puesto) < 2 OR char_length(v_puesto) > 80) THEN
    RAISE EXCEPTION 'El puesto debe tener entre 2 y 80 caracteres';
  END IF;
  IF v_area IS NOT NULL AND (char_length(v_area) < 2 OR char_length(v_area) > 80) THEN
    RAISE EXCEPTION 'El área debe tener entre 2 y 80 caracteres';
  END IF;

  v_correo := nullif(lower(btrim(coalesce(p_correo, ''))), '');
  IF v_correo IS NOT NULL AND v_correo !~ '^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$' THEN
    RAISE EXCEPTION 'El correo de trabajo no es válido';
  END IF;

  v_today := (now() AT TIME ZONE 'America/Mexico_City')::date;
  IF p_fecha_ingreso IS NOT NULL AND (p_fecha_ingreso < DATE '1970-01-01' OR p_fecha_ingreso > v_today) THEN
    RAISE EXCEPTION 'La fecha de ingreso tiene que estar entre 1970 y hoy';
  END IF;

  v_estatus := lower(btrim(coalesce(p_estatus, 'activo')));
  IF v_estatus NOT IN ('activo', 'baja') THEN
    RAISE EXCEPTION 'El estatus tiene que ser activo o baja';
  END IF;
  IF v_estatus = 'activo' AND p_fecha_baja IS NOT NULL THEN
    RAISE EXCEPTION 'Una persona activa no lleva fecha de baja';
  END IF;
  IF v_estatus = 'baja' AND p_fecha_baja IS NULL THEN
    RAISE EXCEPTION 'La baja necesita su fecha';
  END IF;
  IF p_fecha_baja IS NOT NULL AND (p_fecha_baja < DATE '1970-01-01' OR p_fecha_baja > v_today) THEN
    RAISE EXCEPTION 'La fecha de baja tiene que estar entre 1970 y hoy';
  END IF;
  IF p_fecha_ingreso IS NOT NULL AND p_fecha_baja IS NOT NULL AND p_fecha_baja < p_fecha_ingreso THEN
    RAISE EXCEPTION 'La fecha de baja no puede ser anterior al ingreso';
  END IF;

  IF p_manager_id IS NOT NULL AND p_manager_id = p_employee_id THEN
    RAISE EXCEPTION 'Una persona no puede ser su propio manager';
  END IF;
  IF p_manager_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.kiosk_employees m WHERE m.id = p_manager_id
  ) THEN
    RAISE EXCEPTION 'Ese manager no está en la lista';
  END IF;

  UPDATE public.kiosk_employees e
     SET name = v_name,
         puesto = v_puesto,
         area = v_area,
         correo = v_correo,
         manager_id = p_manager_id,
         fecha_ingreso = p_fecha_ingreso,
         estatus = v_estatus,
         fecha_baja = CASE WHEN v_estatus = 'baja' THEN p_fecha_baja ELSE NULL END
   WHERE e.id = p_employee_id
  RETURNING e.id INTO v_id;

  IF v_id IS NULL THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;
  RETURN kiosk_internal.employee_profile_json(v_id);
END;
$$;

DROP FUNCTION IF EXISTS public.admin_list_managers(text);

CREATE FUNCTION public.admin_list_managers(p_code text)
RETURNS TABLE (
  id uuid,
  name text,
  manager_id uuid,
  manager_name text,
  fecha_ingreso date,
  estatus text,
  fecha_baja date,
  puesto text,
  area text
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
  SELECT e.id, e.name, e.manager_id, m.name, e.fecha_ingreso,
         e.estatus, e.fecha_baja, e.puesto, e.area
  FROM public.kiosk_employees e
  LEFT JOIN public.kiosk_employees m ON m.id = e.manager_id
  ORDER BY e.name;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_employee_profile(text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_save_employee_profile(text, uuid, text, text, text, text, uuid, date, text, date) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_list_managers(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.admin_employee_profile(text, uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_save_employee_profile(text, uuid, text, text, text, text, uuid, date, text, date) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_managers(text) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_employee_profile(text, uuid) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_save_employee_profile(text, uuid, text, text, text, text, uuid, date, text, date) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_list_managers(text) TO service_role';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. columnas_perfil = 5, anon_lee_correo = false, anon_edita_correo = false,
-- ficha = true y guardar = true.
SELECT (
         SELECT count(*)
         FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'kiosk_employees'
           AND column_name IN ('puesto', 'area', 'correo', 'estatus', 'fecha_baja')
       ) AS columnas_perfil,
       has_column_privilege('anon', 'public.kiosk_employees', 'correo', 'SELECT') AS anon_lee_correo,
       has_column_privilege('anon', 'public.kiosk_employees', 'correo', 'UPDATE') AS anon_edita_correo,
       to_regprocedure('public.admin_employee_profile(text,uuid)') IS NOT NULL AS ficha,
       to_regprocedure('public.admin_save_employee_profile(text,uuid,text,text,text,text,uuid,date,text,date)') IS NOT NULL AS guardar;
