-- Checador · paso 24
-- Reabre el acceso anterior sin borrar checadas, empleados ni fotos.
--
-- NO se ejecutó contra producción. Úsalo solo si hay que volver atrás.
-- Restaura los PIN desde el respaldo interno. Ese respaldo no se concede a anon.

UPDATE public.kiosk_employees e
   SET pin = b.pin
  FROM kiosk_internal.pin_backup b
 WHERE b.employee_id = e.id;

ALTER TABLE public.kiosk_attendance DISABLE ROW LEVEL SECURITY;
ALTER TABLE public.kiosk_employees DISABLE ROW LEVEL SECURITY;

GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON TABLE public.kiosk_attendance TO anon, authenticated;
GRANT DELETE ON TABLE public.kiosk_employees TO anon, authenticated;
GRANT SELECT (id, name, pin, created_at, manager_id, fecha_ingreso) ON TABLE public.kiosk_employees TO anon, authenticated;
GRANT INSERT (name, pin) ON TABLE public.kiosk_employees TO anon, authenticated;
GRANT UPDATE (name, pin, manager_id, fecha_ingreso) ON TABLE public.kiosk_employees TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_attendance_labeled TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_employees_activos TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_office_site TO anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_approved_vacations TO anon, authenticated;

DROP POLICY IF EXISTS attendance_photos_insert ON storage.objects;
DROP POLICY IF EXISTS attendance_photos_sign ON storage.objects;
CREATE POLICY attendance_photos_insert
  ON storage.objects
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (
    bucket_id = 'attendance-photos'
    AND storage.extension(name) = 'jpg'
    AND name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9]{4}-[0-9]{2}-[0-9]{2}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$'
    AND EXISTS (
      SELECT 1 FROM public.kiosk_employees e
      WHERE e.id::text = (storage.foldername(name))[1]
    )
  );
CREATE POLICY attendance_photos_sign
  ON storage.objects
  FOR SELECT
  TO anon, authenticated
  USING (
    bucket_id = 'attendance-photos'
    AND storage.allow_any_operation(ARRAY['storage.object.sign'::text, 'storage.object.sign_many'::text])
    AND kiosk_internal.attendance_photo_registered(name)
  );

DO $$
BEGIN
  IF to_regprocedure('kiosk_internal.admin_code_ok_before_cierre(text)') IS NOT NULL THEN
    DROP FUNCTION IF EXISTS kiosk_internal.admin_code_ok(text);
    ALTER FUNCTION kiosk_internal.admin_code_ok_before_cierre(text) RENAME TO admin_code_ok;
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';
