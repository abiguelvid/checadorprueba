-- Checador · paso 16, opcional
-- Horario solo para personal operativo y datos de la ficha en Mi espacio.
--
-- NO se ejecutó contra la base de producción. No hace falta para el rediseño.
-- Mientras no se corra, nadie ve "Retardo" ni una salida estimada.
-- Se puede correr más de una vez, después del 15.
-- No borra empleados, checadas, festivos ni solicitudes.
-- No trae nombres, correos ni PIN.
--
-- El horario solo aplica si el área es Operaciones o producción.
-- El resto del personal sigue en horario flexible.

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS hora_entrada time;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS hora_salida time;

COMMENT ON COLUMN public.kiosk_employees.hora_entrada IS
  'Hora de entrada. Solo se usa si el área es Operaciones o producción. Vacío = sin retardo.';
COMMENT ON COLUMN public.kiosk_employees.hora_salida IS
  'Hora de salida prevista. Solo para Operaciones o producción.';

REVOKE SELECT (hora_entrada, hora_salida) ON TABLE public.kiosk_employees FROM PUBLIC, anon, authenticated;
REVOKE UPDATE (hora_entrada, hora_salida) ON TABLE public.kiosk_employees FROM PUBLIC, anon, authenticated;

DROP FUNCTION IF EXISTS public.vacation_portal(text);

CREATE FUNCTION public.vacation_portal(p_pin text)
RETURNS TABLE (
  employee_id uuid,
  name text,
  manager_name text,
  requests jsonb,
  team jsonb,
  direct_reports integer,
  balance jsonb,
  puesto text,
  area text,
  correo text,
  estatus text,
  hora_entrada time,
  hora_salida time
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_emp uuid;
  v_name text;
  v_manager uuid;
  v_manager_name text;
  v_puesto text;
  v_area text;
  v_correo text;
  v_estatus text;
  v_entrada time;
  v_salida time;
  v_requests jsonb;
  v_team jsonb;
  v_reports integer;
  v_balance jsonb;
BEGIN
  SELECT p.id, p.name, p.manager_id
    INTO v_emp, v_name, v_manager
  FROM kiosk_internal.employee_from_pin(p_pin) AS p;
  IF v_emp IS NULL THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;

  SELECT e.puesto, e.area, e.correo, e.estatus, e.hora_entrada, e.hora_salida
    INTO v_puesto, v_area, v_correo, v_estatus, v_entrada, v_salida
  FROM public.kiosk_employees e
  WHERE e.id = v_emp;

  SELECT m.name INTO v_manager_name
  FROM public.kiosk_employees m
  WHERE m.id = v_manager;

  v_balance := kiosk_internal.balance_json(v_emp, NULL);

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'start_date', r.start_date,
    'end_date', r.end_date,
    'note', r.note,
    'status', r.status,
    'source', r.source,
    'request_type', coalesce(r.request_type, 'vacaciones'),
    'manager_name', r.manager_name,
    'manager_reason', r.manager_reason,
    'hr_reason', r.hr_reason,
    'created_at', r.created_at
  ) ORDER BY r.start_date DESC, r.created_at DESC), '[]'::jsonb)
    INTO v_requests
  FROM public.kiosk_vacation_requests r
  WHERE r.employee_id = v_emp;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'employee_id', r.employee_id,
    'employee_name', e.name,
    'start_date', r.start_date,
    'end_date', r.end_date,
    'note', r.note,
    'status', r.status,
    'request_type', coalesce(r.request_type, 'vacaciones'),
    'balance', kiosk_internal.balance_json(e.id, NULL),
    'created_at', r.created_at
  ) ORDER BY r.created_at DESC), '[]'::jsonb)
    INTO v_team
  FROM public.kiosk_vacation_requests r
  JOIN public.kiosk_employees e ON e.id = r.employee_id
  WHERE e.manager_id = v_emp
    AND r.status = 'pending_manager';

  SELECT count(*)::integer INTO v_reports
  FROM public.kiosk_employees e
  WHERE e.manager_id = v_emp;

  RETURN QUERY
  SELECT v_emp, v_name, v_manager_name, v_requests, v_team, v_reports, v_balance,
         v_puesto, v_area, v_correo, v_estatus, v_entrada, v_salida;
END;
$$;

REVOKE ALL ON FUNCTION public.vacation_portal(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.vacation_portal(text) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.vacation_portal(text) TO service_role';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. columnas_horario = 2 y portal = true.
SELECT (
         SELECT count(*)
         FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'kiosk_employees'
           AND column_name IN ('hora_entrada', 'hora_salida')
       ) AS columnas_horario,
       to_regprocedure('public.vacation_portal(text)') IS NOT NULL AS portal;
