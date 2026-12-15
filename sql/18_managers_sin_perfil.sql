-- Checador · paso 18
-- Managers que no son empleados del checador: solo nombre y puesto opcional.
-- No tienen PIN ni entran al kiosko. RH aprueba su paso en la admin.
--
-- NO se ejecutó contra la base de producción. Córralo después del 14.
-- El 16 y el 17 no son requisito. Se puede correr más de una vez.
-- No borra empleados ni solicitudes. No trae nombres reales.
-- No lee ni devuelve el secreto de acceso del kiosko.
--
-- Si la bitácora del paso 6 ya existe, esta tabla entra en la lista.
-- Si no existe, el archivo igual crea la tabla y no falla.

CREATE TABLE IF NOT EXISTS public.kiosk_managers_externos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  puesto text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.kiosk_managers_externos IS
  'Manager que no checa y no tiene acceso. Solo lo usa RH al asignar y al aprobar.';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_managers_externos_name_len'
  ) THEN
    ALTER TABLE public.kiosk_managers_externos
      ADD CONSTRAINT kiosk_managers_externos_name_len
      CHECK (char_length(btrim(name)) BETWEEN 2 AND 120);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_managers_externos_puesto_len'
  ) THEN
    ALTER TABLE public.kiosk_managers_externos
      ADD CONSTRAINT kiosk_managers_externos_puesto_len
      CHECK (puesto IS NULL OR char_length(btrim(puesto)) BETWEEN 2 AND 80);
  END IF;
END $$;

ALTER TABLE public.kiosk_managers_externos ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.kiosk_managers_externos FROM PUBLIC, anon, authenticated;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS manager_externo_id uuid;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_manager_externo_fk'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_manager_externo_fk
      FOREIGN KEY (manager_externo_id)
      REFERENCES public.kiosk_managers_externos (id)
      ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_un_manager_chk'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_un_manager_chk
      CHECK (manager_id IS NULL OR manager_externo_id IS NULL);
  END IF;
END $$;

COMMENT ON COLUMN public.kiosk_employees.manager_externo_id IS
  'Manager sin perfil. No puede convivir con manager_id.';

ALTER TABLE public.kiosk_vacation_requests
  ADD COLUMN IF NOT EXISTS manager_actor text;

ALTER TABLE public.kiosk_vacation_requests
  ADD COLUMN IF NOT EXISTS aviso_externo_en timestamptz;

COMMENT ON COLUMN public.kiosk_vacation_requests.manager_actor IS
  'Quien registró el paso del manager. RH cuando el manager no tiene acceso.';
COMMENT ON COLUMN public.kiosk_vacation_requests.aviso_externo_en IS
  'Cuándo se avisó que esta solicitud espera a un manager sin perfil. Vacío = aún no.';

CREATE OR REPLACE FUNCTION kiosk_internal.write_kiosk_audit(
  p_table text,
  p_record_id text,
  p_action text,
  p_old jsonb,
  p_new jsonb,
  p_actor_role text,
  p_actor_uid uuid,
  p_db_role text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_prev text;
  v_at timestamptz := clock_timestamp();
  v_role text := nullif(btrim(coalesce(p_actor_role, '')), '');
  v_db text := nullif(btrim(coalesce(p_db_role, '')), '');
  v_hash text;
  v_genesis constant text := '0babb132451e906d8a2aa08a94a3f40c8e9887ec79983653ade2050cf9dc7e6a';
BEGIN
  IF to_regprocedure('kiosk_internal.kiosk_audit_hash(text,text,text,jsonb,jsonb,text,uuid,text,timestamptz,text)') IS NULL THEN
    RETURN;
  END IF;
  IF p_table NOT IN (
    'kiosk_attendance', 'kiosk_employees', 'kiosk_vacation_requests',
    'kiosk_holidays', 'kiosk_managers_externos'
  ) THEN
    RAISE EXCEPTION 'Tabla fuera de la bitácora';
  END IF;
  IF p_action NOT IN ('INSERT', 'UPDATE', 'DELETE', 'BASELINE') THEN
    RAISE EXCEPTION 'Acción fuera de la bitácora';
  END IF;
  IF v_db IS NULL THEN
    v_db := current_user;
  END IF;
  IF v_role IS NULL THEN
    v_role := v_db;
  END IF;

  PERFORM pg_advisory_xact_lock(872341001);

  SELECT l.row_hash INTO v_prev
  FROM public.kiosk_audit_log AS l
  ORDER BY l.id DESC
  LIMIT 1;

  IF v_prev IS NULL THEN
    v_prev := v_genesis;
  END IF;

  v_hash := kiosk_internal.kiosk_audit_hash(
    p_table, p_record_id, p_action, p_old, p_new, v_role, p_actor_uid, v_db, v_at, v_prev
  );

  INSERT INTO public.kiosk_audit_log (
    logged_at, table_name, record_id, action, old_row, new_row,
    actor_role, actor_uid, db_role, prev_hash, row_hash
  ) VALUES (
    v_at, p_table, coalesce(p_record_id, ''), p_action, p_old, p_new,
    v_role, p_actor_uid, v_db, v_prev, v_hash
  );
END;
$$;

DO $widen$
BEGIN
  IF to_regclass('public.kiosk_audit_log') IS NULL
     OR to_regprocedure('kiosk_internal.audit_kiosk_change()') IS NULL THEN
    RETURN;
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_audit_log_table_chk'
  ) THEN
    ALTER TABLE public.kiosk_audit_log DROP CONSTRAINT kiosk_audit_log_table_chk;
  END IF;
  ALTER TABLE public.kiosk_audit_log
    ADD CONSTRAINT kiosk_audit_log_table_chk
    CHECK (table_name IN (
      'kiosk_attendance', 'kiosk_employees', 'kiosk_vacation_requests',
      'kiosk_holidays', 'kiosk_managers_externos'
    ));
  DROP TRIGGER IF EXISTS kiosk_managers_externos_audit ON public.kiosk_managers_externos;
  CREATE TRIGGER kiosk_managers_externos_audit
    AFTER INSERT OR UPDATE OR DELETE ON public.kiosk_managers_externos
    FOR EACH ROW
    EXECUTE FUNCTION kiosk_internal.audit_kiosk_change();
END
$widen$;

CREATE OR REPLACE FUNCTION public.admin_save_external_manager(
  p_code text,
  p_id uuid,
  p_name text,
  p_puesto text
)
RETURNS TABLE (id uuid, name text, puesto text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_name text;
  v_puesto text;
  v_id uuid;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  v_name := nullif(regexp_replace(btrim(coalesce(p_name, '')), '\s+', ' ', 'g'), '');
  v_puesto := nullif(regexp_replace(btrim(coalesce(p_puesto, '')), '\s+', ' ', 'g'), '');
  IF v_name IS NULL OR char_length(v_name) < 2 OR char_length(v_name) > 120 THEN
    RAISE EXCEPTION 'El nombre debe tener entre 2 y 120 caracteres';
  END IF;
  IF v_puesto IS NOT NULL AND (char_length(v_puesto) < 2 OR char_length(v_puesto) > 80) THEN
    RAISE EXCEPTION 'El puesto debe tener entre 2 y 80 caracteres';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.kiosk_managers_externos x
    WHERE lower(x.name) = lower(v_name)
      AND x.id IS DISTINCT FROM p_id
  ) THEN
    RAISE EXCEPTION 'Ya hay un manager sin perfil con ese nombre';
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO public.kiosk_managers_externos (name, puesto)
    VALUES (v_name, v_puesto)
    RETURNING public.kiosk_managers_externos.id INTO v_id;
  ELSE
    UPDATE public.kiosk_managers_externos x
       SET name = v_name,
           puesto = v_puesto,
           updated_at = now()
     WHERE x.id = p_id
    RETURNING x.id INTO v_id;
    IF v_id IS NULL THEN
      RAISE EXCEPTION 'Ese manager no está en la lista';
    END IF;
  END IF;

  RETURN QUERY SELECT v_id, v_name, v_puesto;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_external_managers(p_code text)
RETURNS TABLE (id uuid, name text, puesto text)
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
  SELECT x.id, x.name, x.puesto
  FROM public.kiosk_managers_externos x
  ORDER BY x.name;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_set_manager(
  p_code text,
  p_employee_id uuid,
  p_manager_id uuid
)
RETURNS TABLE (id uuid, name text, manager_id uuid, manager_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_name text;
  v_manager_name text;
  v_externo boolean := false;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  IF p_employee_id IS NULL THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;
  IF p_manager_id IS NOT NULL AND p_manager_id = p_employee_id THEN
    RAISE EXCEPTION 'Una persona no puede ser su propio manager';
  END IF;

  SELECT e.name INTO v_name
  FROM public.kiosk_employees e
  WHERE e.id = p_employee_id;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;

  IF p_manager_id IS NOT NULL THEN
    SELECT m.name INTO v_manager_name
    FROM public.kiosk_employees m
    WHERE m.id = p_manager_id;
    IF v_manager_name IS NULL THEN
      SELECT x.name INTO v_manager_name
      FROM public.kiosk_managers_externos x
      WHERE x.id = p_manager_id;
      IF v_manager_name IS NULL THEN
        RAISE EXCEPTION 'Manager no encontrado';
      END IF;
      v_externo := true;
    END IF;
  END IF;

  UPDATE public.kiosk_employees e
     SET manager_id = CASE WHEN v_externo THEN NULL ELSE p_manager_id END,
         manager_externo_id = CASE WHEN v_externo THEN p_manager_id ELSE NULL END
   WHERE e.id = p_employee_id;

  RETURN QUERY
  SELECT p_employee_id, v_name,
         CASE WHEN v_externo THEN NULL ELSE p_manager_id END,
         v_manager_name;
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
  area text,
  manager_externo_id uuid,
  manager_externo_name text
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
  SELECT e.id, e.name, e.manager_id,
         coalesce(m.name, x.name),
         e.fecha_ingreso, e.estatus, e.fecha_baja, e.puesto, e.area,
         e.manager_externo_id, x.name
  FROM public.kiosk_employees e
  LEFT JOIN public.kiosk_employees m ON m.id = e.manager_id
  LEFT JOIN public.kiosk_managers_externos x ON x.id = e.manager_externo_id
  ORDER BY e.name;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_decide_vacation(
  p_code text,
  p_id uuid,
  p_decision text,
  p_reason text
)
RETURNS TABLE (id uuid, status text, hr_decided_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_status text;
  v_decision text;
  v_reason text;
  v_at timestamptz;
  v_externo uuid;
  v_externo_name text;
  v_manager uuid;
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
             hr_actor = 'RH'
       WHERE r.id = p_id
         AND r.status = 'pending_manager';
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
    RETURN QUERY SELECT p_id, 'rejected'::text, v_at;
    RETURN;
  END IF;

  IF v_decision = 'approved' AND v_status IS DISTINCT FROM 'pending_hr' THEN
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
         hr_actor = 'RH'
   WHERE r.id = p_id;

  RETURN QUERY
  SELECT p_id, CASE WHEN v_decision = 'approved' THEN 'approved' ELSE 'rejected' END, v_at;
END;
$$;

CREATE OR REPLACE FUNCTION public.vacation_manager_decide(
  p_pin text,
  p_id uuid,
  p_decision text,
  p_reason text
)
RETURNS TABLE (id uuid, status text, manager_decided_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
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

  SELECT r.employee_id, r.status, e.manager_id, e.manager_externo_id
    INTO v_employee, v_status, v_manager, v_externo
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
     AND r.status = 'pending_manager';

  RETURN QUERY
  SELECT p_id,
         CASE WHEN v_decision = 'approved' THEN 'pending_hr' ELSE 'rejected' END,
         v_at;
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_avisos_manager_externo()
RETURNS TABLE (
  solicitud_id uuid,
  employee_id uuid,
  empleado text,
  manager text,
  tipo text,
  etiqueta text,
  inicio date,
  fin date,
  creada_en timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT
    r.id,
    e.id,
    e.name,
    x.name,
    coalesce(r.request_type, 'vacaciones'),
    CASE
      WHEN coalesce(r.request_type, 'vacaciones') = 'personal' THEN 'Día personal'
      ELSE 'Vacaciones'
    END,
    r.start_date,
    r.end_date,
    r.created_at
  FROM public.kiosk_vacation_requests r
  JOIN public.kiosk_employees e ON e.id = r.employee_id
  JOIN public.kiosk_managers_externos x ON x.id = e.manager_externo_id
  WHERE r.status = 'pending_manager'
    AND e.manager_id IS NULL
    AND r.aviso_externo_en IS NULL
  ORDER BY r.created_at, e.name;
END;
$$;

CREATE OR REPLACE FUNCTION public.kiosk_avisos_manager_externo_marcar(p_ids uuid[])
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_n integer;
BEGIN
  UPDATE public.kiosk_vacation_requests r
     SET aviso_externo_en = now()
   WHERE r.id = ANY (coalesce(p_ids, ARRAY[]::uuid[]))
     AND r.status = 'pending_manager'
     AND r.aviso_externo_en IS NULL
     AND EXISTS (
       SELECT 1
       FROM public.kiosk_employees e
       WHERE e.id = r.employee_id
         AND e.manager_externo_id IS NOT NULL
         AND e.manager_id IS NULL
     );
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END;
$$;

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS hora_entrada time;
ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS hora_salida time;

DROP FUNCTION IF EXISTS public.vacation_portal(text);

CREATE OR REPLACE FUNCTION public.vacation_portal(p_pin text)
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
  SELECT p.id, p.name INTO v_emp, v_name
  FROM kiosk_internal.employee_from_pin(p_pin) AS p;
  IF v_emp IS NULL THEN
    RAISE EXCEPTION 'PIN no encontrado';
  END IF;

  SELECT e.puesto, e.area, e.correo, e.estatus, e.hora_entrada, e.hora_salida,
         coalesce(m.name, x.name)
    INTO v_puesto, v_area, v_correo, v_estatus, v_entrada, v_salida, v_manager_name
  FROM public.kiosk_employees e
  LEFT JOIN public.kiosk_employees m ON m.id = e.manager_id
  LEFT JOIN public.kiosk_managers_externos x ON x.id = e.manager_externo_id
  WHERE e.id = v_emp;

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

REVOKE ALL ON FUNCTION public.admin_save_external_manager(text, uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_list_external_managers(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_set_manager(text, uuid, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_list_managers(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_decide_vacation(text, uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.vacation_manager_decide(text, uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_avisos_manager_externo() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.kiosk_avisos_manager_externo_marcar(uuid[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.vacation_portal(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.admin_save_external_manager(text, uuid, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_external_managers(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_set_manager(text, uuid, uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_managers(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_decide_vacation(text, uuid, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.vacation_manager_decide(text, uuid, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_avisos_manager_externo() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_avisos_manager_externo_marcar(uuid[]) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.vacation_portal(text) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_save_external_manager(text, uuid, text, text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_list_external_managers(text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_set_manager(text, uuid, uuid) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_list_managers(text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_decide_vacation(text, uuid, text, text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.vacation_manager_decide(text, uuid, text, text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.kiosk_avisos_manager_externo() TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.kiosk_avisos_manager_externo_marcar(uuid[]) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.vacation_portal(text) TO service_role';
  END IF;
  IF to_regprocedure('public.admin_list_kiosk_audit(text,text,text)') IS NOT NULL THEN
    EXECUTE $fn$
      CREATE OR REPLACE FUNCTION public.admin_list_kiosk_audit(
        p_code text, p_table text, p_record_id text
      )
      RETURNS TABLE (
        id bigint, logged_at timestamptz, table_name text, record_id text, action text,
        old_row jsonb, new_row jsonb, actor_role text, actor_uid uuid, db_role text,
        prev_hash text, row_hash text
      )
      LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
      AS $body$
      #variable_conflict use_column
      BEGIN
        IF NOT kiosk_internal.admin_code_ok(p_code) THEN
          RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
        END IF;
        IF p_table NOT IN (
          'kiosk_attendance', 'kiosk_employees', 'kiosk_vacation_requests',
          'kiosk_holidays', 'kiosk_managers_externos'
        ) THEN
          RAISE EXCEPTION 'Tabla no válida';
        END IF;
        IF p_record_id IS NULL OR p_record_id !~ '^[0-9A-Za-z-]{1,80}$' THEN
          RAISE EXCEPTION 'Identificador inválido';
        END IF;
        RETURN QUERY
        SELECT l.id, l.logged_at, l.table_name, l.record_id, l.action,
               l.old_row, l.new_row, l.actor_role, l.actor_uid, l.db_role,
               l.prev_hash, l.row_hash
        FROM public.kiosk_audit_log AS l
        WHERE l.table_name = p_table AND l.record_id = p_record_id
        ORDER BY l.id DESC
        LIMIT 200;
      END;
      $body$;
    $fn$;
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. tabla_externos, aviso y marcar tienen que ser true.
SELECT to_regclass('public.kiosk_managers_externos') IS NOT NULL AS tabla_externos,
       to_regprocedure('public.kiosk_avisos_manager_externo()') IS NOT NULL AS avisos,
       to_regprocedure('public.kiosk_avisos_manager_externo_marcar(uuid[])') IS NOT NULL AS marcar;
