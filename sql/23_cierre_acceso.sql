-- Checador · paso 23
-- Cierra el acceso directo. Córralo después del 22 y después de fijar el código nuevo.
--
-- NO se ejecutó contra producción.
-- Si falta el código nuevo, este archivo aborta y no cambia permisos.
-- No borra checadas, fotos ni bitácora.

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM kiosk_internal.admin_secret WHERE id = 1 AND code_hash IS NOT NULL) THEN
    RAISE EXCEPTION 'Falta fijar el código nuevo de RH. No se cerró el acceso.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.kiosk_employees e
    WHERE e.pin_hash IS NULL
  ) THEN
    RAISE EXCEPTION 'Hay empleados sin hash de PIN. Vuelve a correr sql/22_cierre_aditivo.sql.';
  END IF;
END $$;

INSERT INTO kiosk_internal.pin_backup (employee_id, pin)
SELECT e.id, e.pin
FROM public.kiosk_employees e
WHERE lpad(btrim(e.pin::text), 4, '0') ~ '^[0-9]{4}$'
ON CONFLICT (employee_id) DO NOTHING;

UPDATE public.kiosk_employees e
   SET pin = 'h' || replace(e.id::text, '-', '')
 WHERE lpad(btrim(e.pin::text), 4, '0') ~ '^[0-9]{4}$';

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

CREATE OR REPLACE FUNCTION public.admin_list_kiosk_audit(p_code text, p_table text, p_record_id text)
RETURNS TABLE(id bigint, logged_at timestamp with time zone, table_name text, record_id text, action text, old_row jsonb, new_row jsonb, actor_role text, actor_uid uuid, db_role text, prev_hash text, row_hash text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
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
         l.old_row - 'pin' - 'pin_hash',
         l.new_row - 'pin' - 'pin_hash',
         l.actor_role, l.actor_uid, l.db_role,
         l.prev_hash, l.row_hash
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
REVOKE ALL ON TABLE public.kiosk_office_site FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_approved_vacations FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.kiosk_day_status FROM PUBLIC, anon, authenticated;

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

CREATE OR REPLACE FUNCTION kiosk_internal.admin_header_ok()
RETURNS boolean
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = kiosk_internal
AS $$
  SELECT kiosk_internal.admin_code_ok(coalesce(current_setting('request.headers', true)::json->>'x-kiosk-admin', ''));
$$;

GRANT EXECUTE ON FUNCTION kiosk_internal.photo_grant_ok(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION kiosk_internal.admin_header_ok() TO anon, authenticated;

DROP POLICY IF EXISTS attendance_photos_insert ON storage.objects;
DROP POLICY IF EXISTS attendance_photos_sign ON storage.objects;
CREATE POLICY attendance_photos_insert
  ON storage.objects
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (
    bucket_id = 'attendance-photos'
    AND storage.extension(name) = 'jpg'
    AND kiosk_internal.photo_grant_ok(name)
  );
CREATE POLICY attendance_photos_sign
  ON storage.objects
  FOR SELECT
  TO anon, authenticated
  USING (
    bucket_id = 'attendance-photos'
    AND storage.allow_any_operation(ARRAY['storage.object.sign'::text, 'storage.object.sign_many'::text])
    AND kiosk_internal.attendance_photo_registered(name)
    AND kiosk_internal.admin_header_ok()
  );

-- Los avisos de manager externo y los permisos del día siguen concedidos:
-- no se identificó un consumidor único y revocarlos podría cortar un aviso.
-- kiosk_workplace_label sigue disponible porque la vista etiquetada lo usa
-- con el dueño de la vista, no con la llave pública.

CREATE OR REPLACE FUNCTION public.kiosk_approved_for_employee(p_employee_id uuid, p_from date, p_to date)
RETURNS TABLE (employee_id uuid, start_date date, end_date date)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT v.employee_id, v.start_date, v.end_date
  FROM public.kiosk_approved_vacations v
  WHERE v.employee_id = p_employee_id
    AND v.start_date <= p_to
    AND v.end_date >= p_from
  LIMIT 1000;
$$;

REVOKE ALL ON FUNCTION public.kiosk_approved_for_employee(uuid, date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.kiosk_approved_for_employee(uuid, date, date) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
