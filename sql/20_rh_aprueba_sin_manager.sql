-- Checador · paso 20
-- RH puede aprobar un permiso aunque el manager interno todavía no lo haya
-- hecho, y también cuando la persona no tiene manager.
--
-- NO se ejecutó contra la base de producción. Córralo en el SQL Editor
-- después del 19. Se puede correr más de una vez.
-- No borra solicitudes, empleados ni checadas. No lee ni devuelve PIN.
--
-- Parte de las funciones que hoy están en producción, no de una versión
-- vieja del repo. Se conserva el flujo del manager externo:
--   si la solicitud sigue en pending_manager y la persona tiene
--   manager_externo_id y no tiene manager_id, RH aprueba o rechaza
--   en nombre de ese manager, en el mismo paso.
-- kiosk_avisos_manager_externo no se toca: sigue avisando solo las
-- solicitudes pending_manager de quien tiene manager externo.
--
-- Flujo normal con manager interno: manager y después RH.
-- Excepción, con el mismo código de las funciones admin_*:
--   RH puede aprobar una pending_manager de manager interno.
--   Queda approved. El guard y assert_time_off siguen aplicando el saldo.
--
-- Si no hay manager_id ni manager_externo_id, la solicitud nueva nace
-- en pending_hr. Las viejas que seguían esperando a nadie pasan a RH.
--
-- Cuando RH aprueba sin el manager interno:
--   hr_skip_manager = true, hr_actor = RH, hr_decided_at = ahora.
-- El mensaje "RH ya decidió esta solicitud..." solo sale si esa marca
-- quedó puesta. En los demás casos se conserva el mensaje anterior.
-- Cada UPDATE exige el estado que se leyó. Si otra decisión ganó la
-- carrera, esta no pisa a la otra.

ALTER TABLE public.kiosk_vacation_requests
  ADD COLUMN IF NOT EXISTS hr_skip_manager boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN public.kiosk_vacation_requests.hr_skip_manager IS
  'True si RH aprobó sin el visto bueno del manager interno. Quién y cuándo quedan en hr_actor y hr_decided_at.';

UPDATE public.kiosk_vacation_requests r
   SET status = 'pending_hr'
 WHERE r.status = 'pending_manager'
   AND NOT EXISTS (
     SELECT 1
     FROM public.kiosk_employees e
     WHERE e.id = r.employee_id
       AND (e.manager_id IS NOT NULL OR e.manager_externo_id IS NOT NULL)
   );

CREATE OR REPLACE FUNCTION public.admin_decide_vacation(p_code text, p_id uuid, p_decision text, p_reason text)
 RETURNS TABLE(id uuid, status text, hr_decided_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_status text;
  v_decision text;
  v_reason text;
  v_at timestamptz;
  v_externo uuid;
  v_externo_name text;
  v_manager uuid;
  v_n integer;
  v_skip boolean := false;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;

  v_decision := lower(btrim(coalesce(p_decision, '')));
  IF v_decision NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'La decisión tiene que ser aprobar o rechazar';
  END IF;
  v_reason := nullif(regexp_replace(btrim(coalesce(p_reason, '')), '\s+', ' ', 'g'), '');

  SELECT r.status, e.manager_id, e.manager_externo_id, x.name
    INTO v_status, v_manager, v_externo, v_externo_name
  FROM public.kiosk_vacation_requests r
  JOIN public.kiosk_employees e ON e.id = r.employee_id
  LEFT JOIN public.kiosk_managers_externos x ON x.id = e.manager_externo_id
  WHERE r.id = p_id;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Solicitud no encontrada';
  END IF;

  v_at := now();

  IF v_status = 'pending_manager' AND v_externo IS NOT NULL AND v_manager IS NULL THEN
    IF v_decision = 'approved' THEN
      UPDATE public.kiosk_vacation_requests r
         SET status = 'approved',
             manager_name = v_externo_name,
             manager_decision = 'approved',
             manager_reason = 'Aprobado por RH en nombre de ' || v_externo_name
               || CASE WHEN v_reason IS NULL THEN '' ELSE '. ' || v_reason END,
             manager_decided_at = v_at,
             manager_actor = 'RH',
             hr_decision = 'approved',
             hr_reason = coalesce(v_reason, 'Visto bueno de RH en el mismo paso.'),
             hr_decided_at = v_at,
             hr_actor = 'RH',
             hr_skip_manager = false
       WHERE r.id = p_id
         AND r.status = 'pending_manager';
      GET DIAGNOSTICS v_n = ROW_COUNT;
      IF v_n = 0 THEN
        RAISE EXCEPTION 'Esta solicitud ya no está pendiente del manager';
      END IF;
      RETURN QUERY SELECT p_id, 'approved'::text, v_at;
      RETURN;
    END IF;

    UPDATE public.kiosk_vacation_requests r
       SET status = 'rejected',
           manager_name = v_externo_name,
           manager_decision = 'rejected',
           manager_reason = 'Rechazado por RH en nombre de ' || v_externo_name
             || CASE WHEN v_reason IS NULL THEN '' ELSE '. ' || v_reason END,
           manager_decided_at = v_at,
           manager_actor = 'RH'
     WHERE r.id = p_id
       AND r.status = 'pending_manager';
    GET DIAGNOSTICS v_n = ROW_COUNT;
    IF v_n = 0 THEN
      RAISE EXCEPTION 'Esta solicitud ya no está pendiente del manager';
    END IF;
    RETURN QUERY SELECT p_id, 'rejected'::text, v_at;
    RETURN;
  END IF;

  IF v_decision = 'approved' AND v_status = 'pending_manager' AND v_manager IS NOT NULL THEN
    v_skip := true;
    IF v_reason IS NULL THEN
      v_reason := 'Aprobada por RH sin pasar por el manager';
    ELSE
      v_reason := 'Aprobada por RH sin pasar por el manager. ' || v_reason;
    END IF;
  ELSIF v_decision = 'approved' AND v_status IS DISTINCT FROM 'pending_hr' THEN
    IF v_status = 'pending_manager' THEN
      RAISE EXCEPTION 'Primero tiene que aprobarla el manager. Si no tiene manager, asígnalo en la ficha. Para un caso excepcional usa la carga directa.';
    END IF;
    RAISE EXCEPTION 'Esta solicitud ya no está pendiente de RH';
  END IF;
  IF v_decision = 'rejected' AND v_status NOT IN ('pending_manager', 'pending_hr') THEN
    RAISE EXCEPTION 'Esta solicitud ya no se puede rechazar';
  END IF;

  UPDATE public.kiosk_vacation_requests r
     SET status = CASE WHEN v_decision = 'approved' THEN 'approved' ELSE 'rejected' END,
         hr_decision = v_decision,
         hr_reason = v_reason,
         hr_decided_at = v_at,
         hr_actor = 'RH',
         hr_skip_manager = v_skip
   WHERE r.id = p_id
     AND r.status = v_status;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n = 0 THEN
    RAISE EXCEPTION 'Esta solicitud ya no está pendiente';
  END IF;

  RETURN QUERY
  SELECT p_id, CASE WHEN v_decision = 'approved' THEN 'approved' ELSE 'rejected' END, v_at;
END;
$function$;

CREATE OR REPLACE FUNCTION public.vacation_request_create(p_pin text, p_start date, p_end date, p_note text, p_type text DEFAULT 'vacaciones'::text)
 RETURNS TABLE(id uuid, status text, start_date date, end_date date, note text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_emp uuid;
  v_note text;
  v_type text;
  v_new uuid;
  v_status text;
  v_manager uuid;
  v_externo uuid;
  v_baja text;
BEGIN
  SELECT p.id INTO v_emp
  FROM kiosk_internal.employee_from_pin(p_pin) AS p;
  IF v_emp IS NULL THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;

  SELECT e.estatus, e.manager_id, e.manager_externo_id
    INTO v_baja, v_manager, v_externo
  FROM public.kiosk_employees e
  WHERE e.id = v_emp;
  IF v_baja = 'baja' THEN
    RAISE EXCEPTION 'Esta persona está dada de baja. El PIN ya no entra al kiosko ni a Mi espacio.';
  END IF;

  v_status := CASE
    WHEN v_manager IS NULL AND v_externo IS NULL THEN 'pending_hr'
    ELSE 'pending_manager'
  END;

  v_type := lower(btrim(coalesce(p_type, 'vacaciones')));
  IF v_type NOT IN ('vacaciones', 'personal') THEN
    RAISE EXCEPTION 'El tipo tiene que ser vacaciones o día personal';
  END IF;
  v_note := nullif(regexp_replace(btrim(coalesce(p_note, '')), '\s+', ' ', 'g'), '');
  IF p_start IS NULL OR p_end IS NULL THEN
    RAISE EXCEPTION 'Elige la fecha de inicio y la de fin';
  END IF;
  IF p_end < p_start THEN
    RAISE EXCEPTION 'La fecha de fin no puede ser anterior a la de inicio';
  END IF;
  IF p_end - p_start > 365 THEN
    RAISE EXCEPTION 'El periodo no puede pasar de un año. Divídelo si hace falta.';
  END IF;

  INSERT INTO public.kiosk_vacation_requests (
    employee_id, start_date, end_date, note, status, source, request_type, forzar_saldo
  ) VALUES (
    v_emp, p_start, p_end, v_note, v_status, 'solicitud', v_type, false
  )
  RETURNING public.kiosk_vacation_requests.id INTO v_new;

  RETURN QUERY
  SELECT v_new, v_status, p_start, p_end, v_note;
END;
$function$;

CREATE OR REPLACE FUNCTION public.vacation_manager_decide(p_pin text, p_id uuid, p_decision text, p_reason text)
 RETURNS TABLE(id uuid, status text, manager_decided_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_me uuid;
  v_my_name text;
  v_employee uuid;
  v_manager uuid;
  v_externo uuid;
  v_status text;
  v_decision text;
  v_reason text;
  v_at timestamptz;
  v_skip boolean;
  v_n integer;
BEGIN
  SELECT p.id, p.name INTO v_me, v_my_name
  FROM kiosk_internal.employee_from_pin(p_pin) AS p;
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;

  v_decision := lower(btrim(coalesce(p_decision, '')));
  IF v_decision NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'La decisión tiene que ser aprobar o rechazar';
  END IF;
  v_reason := nullif(regexp_replace(btrim(coalesce(p_reason, '')), '\s+', ' ', 'g'), '');

  SELECT r.employee_id, r.status, e.manager_id, e.manager_externo_id, coalesce(r.hr_skip_manager, false)
    INTO v_employee, v_status, v_manager, v_externo, v_skip
  FROM public.kiosk_vacation_requests r
  JOIN public.kiosk_employees e ON e.id = r.employee_id
  WHERE r.id = p_id;
  IF v_employee IS NULL THEN
    RAISE EXCEPTION 'Solicitud no encontrada';
  END IF;
  IF v_externo IS NOT NULL AND v_manager IS NULL THEN
    RAISE EXCEPTION 'Este manager no entra al checador. RH aprueba o rechaza el paso desde la admin.';
  END IF;
  IF v_manager IS NULL THEN
    RAISE EXCEPTION 'Esta persona no tiene manager asignado. RH tiene que asignarlo antes de que alguien pueda aprobar.';
  END IF;
  IF v_manager IS DISTINCT FROM v_me THEN
    RAISE EXCEPTION 'Esta solicitud no es de tu equipo.';
  END IF;
  IF v_skip THEN
    RAISE EXCEPTION 'RH ya decidió esta solicitud. El manager ya no puede aprobarla ni rechazarla.';
  END IF;
  IF v_status IS DISTINCT FROM 'pending_manager' THEN
    RAISE EXCEPTION 'Esta solicitud ya no está pendiente del manager';
  END IF;

  v_at := now();
  UPDATE public.kiosk_vacation_requests r
     SET status = CASE WHEN v_decision = 'approved' THEN 'pending_hr' ELSE 'rejected' END,
         manager_employee_id = v_me,
         manager_name = v_my_name,
         manager_decision = v_decision,
         manager_reason = v_reason,
         manager_decided_at = v_at,
         manager_actor = v_my_name
   WHERE r.id = p_id
     AND r.status = 'pending_manager'
     AND coalesce(r.hr_skip_manager, false) = false;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n = 0 THEN
    RAISE EXCEPTION 'Esta solicitud ya no está pendiente del manager';
  END IF;

  RETURN QUERY
  SELECT p_id,
         CASE WHEN v_decision = 'approved' THEN 'pending_hr' ELSE 'rejected' END,
         v_at;
END;
$function$;

DROP FUNCTION IF EXISTS public.admin_list_vacations(text);

CREATE FUNCTION public.admin_list_vacations(p_code text)
 RETURNS TABLE(
   id uuid,
   employee_id uuid,
   employee_name text,
   start_date date,
   end_date date,
   note text,
   status text,
   source text,
   request_type text,
   manager_name text,
   manager_decision text,
   manager_reason text,
   manager_decided_at timestamp with time zone,
   hr_decision text,
   hr_reason text,
   hr_decided_at timestamp with time zone,
   hr_actor text,
   hr_skip_manager boolean
 )
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;

  RETURN QUERY
  SELECT
    v.id, v.employee_id, e.name, v.start_date, v.end_date, v.note,
    v.status, v.source, coalesce(v.request_type, 'vacaciones'),
    v.manager_name, v.manager_decision, v.manager_reason,
    v.manager_decided_at, v.hr_decision, v.hr_reason, v.hr_decided_at, v.hr_actor,
    coalesce(v.hr_skip_manager, false)
  FROM public.kiosk_vacation_requests v
  JOIN public.kiosk_employees e ON e.id = v.employee_id
  ORDER BY v.start_date, e.name;
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_decide_vacation(text, uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.vacation_request_create(text, date, date, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.vacation_manager_decide(text, uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_list_vacations(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.admin_decide_vacation(text, uuid, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.vacation_request_create(text, date, date, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.vacation_manager_decide(text, uuid, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_vacations(text) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_decide_vacation(text, uuid, text, text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.vacation_request_create(text, date, date, text, text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.vacation_manager_decide(text, uuid, text, text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_list_vacations(text) TO service_role';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. columna = 1, decide = true, lista = true, crear = true.
-- crear_firmas tiene que ser 1. avisos tiene que ser true.
SELECT
  (
    SELECT count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'kiosk_vacation_requests'
      AND column_name = 'hr_skip_manager'
  ) AS columna,
  to_regprocedure('public.admin_decide_vacation(text,uuid,text,text)') IS NOT NULL AS decide,
  to_regprocedure('public.admin_list_vacations(text)') IS NOT NULL AS lista,
  to_regprocedure('public.vacation_request_create(text,date,date,text,text)') IS NOT NULL AS crear,
  to_regprocedure('public.kiosk_avisos_manager_externo()') IS NOT NULL AS avisos,
  (
    SELECT count(*)
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'vacation_request_create'
  ) AS crear_firmas;
