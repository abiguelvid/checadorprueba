-- Checador · paso 18
-- Razón social de cada colaborador, para el reporte de incidencias de nómina.
--
-- NO se ejecutó contra la base de producción. Córralo en el SQL Editor
-- después del 17. Se puede correr más de una vez.
-- No borra empleados ni checadas. No guarda sueldo, CURP, RFC, NSS ni banco.
-- Este archivo no trae nombres ni asignaciones de personas reales.
--
-- kiosk_employees no tenía razón social ni empresa. La tabla public.empleados
-- de este mismo proyecto tampoco trae esa columna. Por eso se agrega aquí
-- y se edita en la ficha del colaborador.
--
-- Valores permitidos:
--   ECOHABITAD
--   NANOSCIENCE SYSTEM
--   FERLOGUER ASIMILADOS
--   FERLOGUER SYS
--   URBAN BOTANICS
--   NANOFACTOR GLOBAL ASIMILADOS
--   NANOFACTOR GLOBAL SYS
-- Vacío = el reporte lo manda a la hoja "Sin razón social".
--
-- No reemplaza admin_employee_profile ni admin_save_employee_profile:
-- en producción esas funciones pueden haber cambiado (por ejemplo manager
-- externo). La ficha lee y guarda la razón social con las funciones nuevas.

ALTER TABLE public.kiosk_employees
  ADD COLUMN IF NOT EXISTS razon_social text;

COMMENT ON COLUMN public.kiosk_employees.razon_social IS
  'Razón social de nómina. La captura RH. Vacío = Sin razón social. No es salario.';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'kiosk_employees_razon_social_chk'
  ) THEN
    ALTER TABLE public.kiosk_employees
      ADD CONSTRAINT kiosk_employees_razon_social_chk
      CHECK (
        razon_social IS NULL
        OR razon_social IN (
          'ECOHABITAD',
          'NANOSCIENCE SYSTEM',
          'FERLOGUER ASIMILADOS',
          'FERLOGUER SYS',
          'URBAN BOTANICS',
          'NANOFACTOR GLOBAL ASIMILADOS',
          'NANOFACTOR GLOBAL SYS'
        )
      );
  END IF;
END $$;

-- La llave pública no lee ni edita razón social, igual que puesto y área.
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

REVOKE SELECT (razon_social) ON TABLE public.kiosk_employees FROM PUBLIC, anon, authenticated;
REVOKE UPDATE (razon_social) ON TABLE public.kiosk_employees FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_list_payroll_people(p_code text)
RETURNS TABLE (
  id uuid,
  name text,
  puesto text,
  area text,
  fecha_ingreso date,
  estatus text,
  fecha_baja date,
  razon_social text,
  hora_entrada time,
  hora_salida time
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
  SELECT e.id, e.name, e.puesto, e.area, e.fecha_ingreso, e.estatus, e.fecha_baja,
         e.razon_social, e.hora_entrada, e.hora_salida
  FROM public.kiosk_employees e
  ORDER BY e.name;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_set_razon_social(
  p_code text,
  p_employee_id uuid,
  p_razon_social text
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
  v_value text;
BEGIN
  IF NOT kiosk_internal.admin_code_ok(p_code) THEN
    RAISE EXCEPTION 'Código de acceso incorrecto' USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.kiosk_employees e WHERE e.id = p_employee_id) THEN
    RAISE EXCEPTION 'Empleado no encontrado';
  END IF;

  v_value := nullif(btrim(coalesce(p_razon_social, '')), '');
  IF v_value IS NOT NULL AND v_value NOT IN (
    'ECOHABITAD',
    'NANOSCIENCE SYSTEM',
    'FERLOGUER ASIMILADOS',
    'FERLOGUER SYS',
    'URBAN BOTANICS',
    'NANOFACTOR GLOBAL ASIMILADOS',
    'NANOFACTOR GLOBAL SYS'
  ) THEN
    RAISE EXCEPTION 'Esa razón social no está en la lista';
  END IF;

  UPDATE public.kiosk_employees e
     SET razon_social = v_value
   WHERE e.id = p_employee_id;

  RETURN v_value;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_list_payroll_people(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_set_razon_social(text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_list_payroll_people(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_set_razon_social(text, uuid, text) TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_list_payroll_people(text) TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.admin_set_razon_social(text, uuid, text) TO service_role';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. columna = 1, anon_lee = false, lista = true, guardar = true.
SELECT
  (
    SELECT count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'kiosk_employees'
      AND column_name = 'razon_social'
  ) AS columna,
  has_column_privilege('anon', 'public.kiosk_employees', 'razon_social', 'SELECT') AS anon_lee,
  to_regprocedure('public.admin_list_payroll_people(text)') IS NOT NULL AS lista,
  to_regprocedure('public.admin_set_razon_social(text,uuid,text)') IS NOT NULL AS guardar;
