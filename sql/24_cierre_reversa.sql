-- Checador · paso 24
-- Reabre el acceso directo sin borrar checadas, empleados ni fotos.
-- Conserva el frontend nuevo y los hashes de PIN. No restaura PIN en claro.
--
-- NO se ejecutó contra producción.
-- Córralo completo. Va en una sola transacción.

BEGIN;

UPDATE kiosk_internal.closure_state SET closed = false WHERE id = 1;

ALTER TABLE public.kiosk_attendance DISABLE ROW LEVEL SECURITY;
ALTER TABLE public.kiosk_employees DISABLE ROW LEVEL SECURITY;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.kiosk_attendance TO anon, authenticated;
GRANT DELETE ON TABLE public.kiosk_employees TO anon, authenticated;
GRANT SELECT (id, name, pin, created_at, manager_id, fecha_ingreso) ON TABLE public.kiosk_employees TO anon, authenticated;
GRANT INSERT (name, pin) ON TABLE public.kiosk_employees TO anon, authenticated;
GRANT UPDATE (name, pin, manager_id, fecha_ingreso) ON TABLE public.kiosk_employees TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_attendance_labeled TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_employees_activos TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_employees_recordatorio TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_office_site TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_approved_vacations TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_day_status TO anon, authenticated;

GRANT EXECUTE ON FUNCTION public.register_attendance(text, text, double precision, double precision, double precision, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_pin_blocked(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_avisos_manager_externo() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_avisos_manager_externo_marcar(uuid[]) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_permisos_del_dia(date) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosk_permisos_en_periodo(uuid, date, date) TO anon, authenticated;

DROP POLICY IF EXISTS attendance_photos_insert ON storage.objects;
DROP POLICY IF EXISTS attendance_photos_sign ON storage.objects;
CREATE POLICY attendance_photos_insert
  ON storage.objects FOR INSERT TO anon, authenticated
  WITH CHECK (
    bucket_id = 'attendance-photos'
    AND storage.extension(storage.objects.name) = 'jpg'
    AND storage.objects.name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9]{4}-[0-9]{2}-[0-9]{2}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$'
    AND EXISTS (
      SELECT 1 FROM public.kiosk_employees e
      WHERE e.id::text = (storage.foldername(storage.objects.name))[1]
    )
  );
CREATE POLICY attendance_photos_sign
  ON storage.objects FOR SELECT TO anon, authenticated
  USING (
    bucket_id = 'attendance-photos'
    AND storage.allow_any_operation(ARRAY['storage.object.sign'::text, 'storage.object.sign_many'::text])
    AND kiosk_internal.attendance_photo_registered(storage.objects.name)
  );

NOTIFY pgrst, 'reload schema';

COMMIT;
