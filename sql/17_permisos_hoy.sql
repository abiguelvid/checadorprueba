-- Checador · paso 17
-- Permisos aprobados de un día, para que Ausencio no mande recordatorio
-- y para que el reporte distinga vacaciones de día personal.
--
-- NO se ejecutó contra la base de producción. Córralo en el SQL Editor
-- después del 14. El 16 no hace falta para este archivo.
-- Se puede correr más de una vez.
-- No borra solicitudes, festivos, empleados ni checadas.
-- No crea tablas. No toca la bitácora.
-- No lee ni devuelve el secreto de acceso del kiosko.
--
-- Un permiso cuenta si está aprobado: las dos firmas, o la carga directa de RH.
-- Los dos quedan con estado approved. Lo pendiente no sale en la función del día.
-- El esquema guarda el día completo. medio_dia queda en false: no hay medio día.

CREATE OR REPLACE VIEW public.kiosk_approved_vacations
WITH (security_invoker = true) AS
SELECT
  id,
  employee_id,
  start_date,
  end_date,
  coalesce(request_type, 'vacaciones') AS request_type
FROM public.kiosk_vacation_requests
WHERE status = 'approved';

COMMENT ON VIEW public.kiosk_approved_vacations IS
  'Permisos ya aprobados, sin nota. Incluye vacaciones y día personal.';

REVOKE ALL ON TABLE public.kiosk_approved_vacations FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_approved_vacations TO anon, authenticated;

CREATE OR REPLACE VIEW public.kiosk_day_status
WITH (security_invoker = true) AS
SELECT
  h.holiday_date AS day,
  NULL::uuid AS employee_id,
  'festivo'::text AS kind,
  h.name AS label
FROM public.kiosk_holidays h
UNION ALL
SELECT
  (v.start_date + offs.n)::date AS day,
  v.employee_id,
  CASE WHEN coalesce(v.request_type, 'vacaciones') = 'personal' THEN 'personal' ELSE 'vacaciones' END AS kind,
  CASE WHEN coalesce(v.request_type, 'vacaciones') = 'personal' THEN 'Día personal' ELSE 'Vacaciones' END AS label
FROM public.kiosk_vacation_requests v
CROSS JOIN LATERAL generate_series(0, (v.end_date - v.start_date)) AS offs(n)
WHERE v.status = 'approved';

COMMENT ON VIEW public.kiosk_day_status IS
  'Días que no son falta. Vacaciones y día personal ya aprobados, sin notas.';

REVOKE ALL ON TABLE public.kiosk_day_status FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_day_status TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.kiosk_permisos_del_dia(p_fecha date DEFAULT NULL)
RETURNS TABLE (
  employee_id uuid,
  nombre text,
  tipo text,
  etiqueta text,
  medio_dia boolean,
  inicio date,
  fin date
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_fecha date;
BEGIN
  v_fecha := coalesce(p_fecha, (now() AT TIME ZONE 'America/Mexico_City')::date);

  RETURN QUERY
  SELECT
    e.id,
    e.name,
    coalesce(r.request_type, 'vacaciones'),
    CASE
      WHEN coalesce(r.request_type, 'vacaciones') = 'personal' THEN 'Día personal'
      WHEN coalesce(r.request_type, 'vacaciones') = 'vacaciones' THEN 'Vacaciones'
      ELSE coalesce(r.request_type, 'vacaciones')
    END,
    false,
    r.start_date,
    r.end_date
  FROM public.kiosk_vacation_requests r
  JOIN public.kiosk_employees e ON e.id = r.employee_id
  WHERE r.status = 'approved'
    AND v_fecha BETWEEN r.start_date AND r.end_date
  ORDER BY e.name, r.start_date;
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_permisos_en_periodo(
  p_employee_id uuid,
  p_desde date,
  p_hasta date
)
RETURNS TABLE (
  employee_id uuid,
  nombre text,
  tipo text,
  etiqueta text,
  estado text,
  medio_dia boolean,
  inicio date,
  fin date
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
BEGIN
  IF p_employee_id IS NULL OR p_desde IS NULL OR p_hasta IS NULL OR p_hasta < p_desde THEN
    RETURN;
  END IF;

  RETURN QUERY
  SELECT
    e.id,
    e.name,
    coalesce(r.request_type, 'vacaciones'),
    CASE
      WHEN r.status <> 'approved' THEN 'Permiso pendiente'
      WHEN coalesce(r.request_type, 'vacaciones') = 'personal' THEN 'Día personal'
      ELSE 'Vacaciones'
    END,
    CASE WHEN r.status = 'approved' THEN 'aprobado' ELSE 'pendiente' END,
    false,
    r.start_date,
    r.end_date
  FROM public.kiosk_vacation_requests r
  JOIN public.kiosk_employees e ON e.id = r.employee_id
  WHERE e.id = p_employee_id
    AND r.status IN ('approved', 'pending_manager', 'pending_hr')
    AND r.end_date >= p_desde
    AND r.start_date <= p_hasta
  ORDER BY r.start_date;
END;
$$;

REVOKE ALL ON FUNCTION public.kiosk_permisos_del_dia(date) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_permisos_en_periodo(uuid, date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.kiosk_permisos_del_dia(date) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_permisos_en_periodo(uuid, date, date) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.kiosk_permisos_del_dia(date) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.kiosk_permisos_en_periodo(uuid, date, date) TO service_role';
    EXECUTE 'GRANT SELECT ON TABLE public.kiosk_approved_vacations TO service_role';
    EXECUTE 'GRANT SELECT ON TABLE public.kiosk_day_status TO service_role';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. funcion_del_dia y funcion_periodo tienen que ser true.
-- La vista aprobada tiene que incluir request_type.
SELECT to_regprocedure('public.kiosk_permisos_del_dia(date)') IS NOT NULL AS funcion_del_dia,
       to_regprocedure('public.kiosk_permisos_en_periodo(uuid,date,date)') IS NOT NULL AS funcion_periodo,
       EXISTS (
         SELECT 1
         FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'kiosk_approved_vacations'
           AND column_name = 'request_type'
       ) AS vista_trae_tipo;
