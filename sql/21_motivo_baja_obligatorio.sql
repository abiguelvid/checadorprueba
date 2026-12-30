-- Checador · paso 21
-- El motivo de una baja nueva es obligatorio.
--
-- NO se ejecutó contra la base de producción. Córralo en el SQL Editor
-- después del 20. El 17, el 18, el 19 y el 20 ya están aplicados.
-- Se puede correr más de una vez.
-- No borra empleados, checadas, fotos, vacaciones ni la ficha.
-- No cambia bajas que ya existen, aunque el motivo esté vacío o sea texto libre.
-- No agrega un CHECK nuevo sobre motivo_baja: esas filas viejas se quedan como están.
--
-- Motivos nuevos, uno de estos:
--   Renuncia voluntaria
--   Desvinculación
--   Finalización de periodo de prueba
--   Otro: seguido del texto que escribe RH
--
-- Conserva la misma firma:
--   admin_dar_de_baja(p_code text, p_employee_id uuid, p_fecha_baja date, p_motivo text)
-- No crea otra sobrecarga. Reactivar sigue igual: vuelve a activo y limpia fecha y motivo.
-- La fecha de baja sigue siendo obligatoria.

DO $$
DECLARE
  v_firmas integer;
BEGIN
  SELECT count(*) INTO v_firmas
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname = 'admin_dar_de_baja';

  IF v_firmas <> 1
     OR to_regprocedure('public.admin_dar_de_baja(text,uuid,date,text)') IS NULL THEN
    RAISE EXCEPTION 'admin_dar_de_baja tiene que existir una sola vez, con firma text, uuid, date, text';
  END IF;
END $$;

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
  v_detalle text;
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
  IF v_motivo IS NULL THEN
    RAISE EXCEPTION 'Elige el motivo de la baja';
  END IF;

  IF v_motivo IN (
    'Renuncia voluntaria',
    'Desvinculación',
    'Finalización de periodo de prueba'
  ) THEN
    NULL;
  ELSIF v_motivo = 'Otro' OR v_motivo LIKE 'Otro:%' THEN
    v_detalle := nullif(btrim(substr(v_motivo, char_length('Otro:') + 1)), '');
    IF v_motivo = 'Otro' OR v_detalle IS NULL OR char_length(v_detalle) < 2 THEN
      RAISE EXCEPTION 'Escribe el motivo de la baja';
    END IF;
    v_motivo := 'Otro: ' || v_detalle;
    IF char_length(v_motivo) > 280 THEN
      RAISE EXCEPTION 'El motivo debe tener entre 2 y 280 caracteres';
    END IF;
  ELSE
    RAISE EXCEPTION 'El motivo tiene que ser Renuncia voluntaria, Desvinculación, Finalización de periodo de prueba u Otro';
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

COMMENT ON FUNCTION public.admin_dar_de_baja(text, uuid, date, text) IS
  'Da de baja sin borrar. Pide fecha y un motivo de la lista. Otro exige el texto. No cambia bajas anteriores.';

REVOKE ALL ON FUNCTION public.admin_dar_de_baja(text, uuid, date, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_dar_de_baja(text, uuid, date, text) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_dar_de_baja(text, uuid, date, text) TO service_role';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. firmas = 1, baja = true, reactivar = true.
SELECT
  (
    SELECT count(*)
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'admin_dar_de_baja'
  ) AS firmas,
  to_regprocedure('public.admin_dar_de_baja(text,uuid,date,text)') IS NOT NULL AS baja,
  to_regprocedure('public.admin_reactivar_empleado(text,uuid)') IS NOT NULL AS reactivar;
