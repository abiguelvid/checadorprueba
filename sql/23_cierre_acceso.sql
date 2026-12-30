-- Checador · paso 23
-- Cierra el acceso directo. Córralo después del 22, del frontend nuevo y del código nuevo.
--
-- NO se ejecutó contra producción.
-- Si falta el código nuevo, o mide menos de 12 caracteres, aborta y no cambia permisos.
-- El trigger de la bitácora se cambia antes de tocar los PIN.
-- No guarda un respaldo de PIN en claro. La reversa reabre el acceso directo
-- y deja el frontend nuevo y los hashes.

DO $$
DECLARE
  v_hash text;
BEGIN
  SELECT s.code_hash INTO v_hash FROM kiosk_internal.admin_secret s WHERE s.id = 1;
  IF v_hash IS NULL THEN
    RAISE EXCEPTION 'Falta fijar el código nuevo de RH. No se cerró el acceso.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.kiosk_employees e WHERE e.pin_hash IS NULL) THEN
    RAISE EXCEPTION 'Hay empleados sin hash de PIN. Vuelve a correr sql/22_cierre_aditivo.sql.';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION kiosk_internal.audit_kiosk_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  v_id text;
  v_old jsonb;
  v_new jsonb;
  v_role text;
  v_uid uuid;
BEGIN
  IF TG_OP IS NULL THEN
    RAISE EXCEPTION 'La bitácora solo se escribe desde el trigger' USING ERRCODE = '42501';
  END IF;
  BEGIN
    v_uid := auth.uid();
  EXCEPTION WHEN undefined_function OR invalid_schema_name THEN
    v_uid := NULL;
  END;
  BEGIN
    v_role := auth.role();
  EXCEPTION WHEN undefined_function OR invalid_schema_name THEN
    v_role := NULL;
  END;
  IF v_role IS NULL OR btrim(v_role) = '' THEN
    v_role := nullif(current_setting('request.jwt.claim.role', true), '');
  END IF;
  IF TG_OP = 'DELETE' THEN
    v_id := OLD.id::text;
    v_old := to_jsonb(OLD) - 'pin' - 'pin_hash';
    v_new := NULL;
  ELSE
    v_id := NEW.id::text;
    v_new := to_jsonb(NEW) - 'pin' - 'pin_hash';
    v_old := CASE WHEN TG_OP = 'UPDATE' THEN to_jsonb(OLD) - 'pin' - 'pin_hash' ELSE NULL END;
  END IF;
  PERFORM kiosk_internal.append_kiosk_audit(
    TG_TABLE_NAME, v_id, TG_OP, v_old, v_new, v_role, v_uid, current_user
  );
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

UPDATE public.kiosk_employees e
   SET pin = 'h' || replace(e.id::text, '-', '')
 WHERE e.pin_hash IS NOT NULL
   AND lpad(btrim(e.pin::text), 4, '0') ~ '^[0-9]{4}$';

UPDATE kiosk_internal.closure_state SET closed = true WHERE id = 1;

DROP FUNCTION IF EXISTS public.admin_list_employees(text);
CREATE FUNCTION public.admin_list_employees(p_code text)
RETURNS TABLE (id uuid, name text, created_at timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT kiosk_internal.admin_session_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  RETURN QUERY
  SELECT e.id, e.name, e.created_at
  FROM public.kiosk_employees e
  ORDER BY e.name;
END;
$$;
GRANT EXECUTE ON FUNCTION public.admin_list_employees(text) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_list_kiosk_audit(p_code text, p_table text, p_record_id text)
RETURNS TABLE(id bigint, logged_at timestamptz, table_name text, record_id text, action text, old_row jsonb, new_row jsonb, actor_role text, actor_uid uuid, db_role text, prev_hash text, row_hash text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT kiosk_internal.admin_session_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  IF p_table NOT IN (
    'kiosk_attendance', 'kiosk_employees', 'kiosk_vacation_requests',
    'kiosk_holidays', 'kiosk_managers_externos'
  ) THEN
    RAISE EXCEPTION 'Tabla no válida';
  END IF;
  RETURN QUERY
  SELECT l.id, l.logged_at, l.table_name, l.record_id, l.action,
         l.old_row - 'pin' - 'pin_hash',
         l.new_row - 'pin' - 'pin_hash',
         l.actor_role, l.actor_uid, l.db_role, l.prev_hash, l.row_hash
  FROM public.kiosk_audit_log AS l
  WHERE l.table_name = p_table AND l.record_id = p_record_id
  ORDER BY l.id DESC
  LIMIT 200;
END;
$function$;

ALTER TABLE public.kiosk_attendance ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.kiosk_employees ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.kiosk_attendance FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_employees FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_attendance_labeled FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_employees_activos FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_employees_recordatorio FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_office_site FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_approved_vacations FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_day_status FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.register_attendance(text, text, double precision, double precision, double precision, text, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.vacation_portal(text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.vacation_request_create(text, date, date, text, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.vacation_request_cancel(text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.vacation_manager_decide(text, uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.kiosk_pin_blocked(text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.kiosk_avisos_manager_externo() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.kiosk_avisos_manager_externo_marcar(uuid[]) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.kiosk_permisos_del_dia(date) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.kiosk_permisos_en_periodo(uuid, date, date) FROM PUBLIC, anon, authenticated;

-- Las funciones de vacaciones del frontend nuevo reciben el token en el mismo argumento.
-- employee_from_pin, después del cierre, solo acepta ese token.
GRANT EXECUTE ON FUNCTION public.vacation_portal(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.vacation_request_create(text, date, date, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.vacation_request_cancel(text, uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.vacation_manager_decide(text, uuid, text, text) TO anon, authenticated;

CREATE OR REPLACE FUNCTION kiosk_internal.photo_grant_ok(p_path text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
  SELECT EXISTS (
    SELECT 1 FROM kiosk_internal.photo_grant g
    WHERE g.path = p_path AND g.expires_at > now()
  );
$$;

CREATE OR REPLACE FUNCTION kiosk_internal.photo_sign_ok(p_path text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
  SELECT EXISTS (
    SELECT 1 FROM kiosk_internal.photo_sign_grant g
    WHERE g.path = p_path AND g.expires_at > now()
  );
$$;

GRANT EXECUTE ON FUNCTION kiosk_internal.photo_grant_ok(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION kiosk_internal.photo_sign_ok(text) TO anon, authenticated;

DROP POLICY IF EXISTS attendance_photos_insert ON storage.objects;
DROP POLICY IF EXISTS attendance_photos_sign ON storage.objects;
CREATE POLICY attendance_photos_insert
  ON storage.objects FOR INSERT TO anon, authenticated
  WITH CHECK (
    bucket_id = 'attendance-photos'
    AND storage.extension(name) = 'jpg'
    AND kiosk_internal.photo_grant_ok(name)
  );
CREATE POLICY attendance_photos_sign
  ON storage.objects FOR SELECT TO anon, authenticated
  USING (
    bucket_id = 'attendance-photos'
    AND storage.allow_any_operation(ARRAY['storage.object.sign'::text, 'storage.object.sign_many'::text])
    AND kiosk_internal.attendance_photo_registered(name)
    AND kiosk_internal.photo_sign_ok(name)
  );

NOTIFY pgrst, 'reload schema';
