-- Checador · paso 17
-- Etiqueta Oficina / Remoto / Sin ubicación en cada checada.
--
-- NO se ejecutó contra la base de producción. Córralo en el SQL Editor
-- después del 16, o después del último archivo que ya haya corrido.
-- Se puede correr más de una vez. No borra checadas ni cambia lat/lng.
-- No rellena coordenadas vacías.
--
-- Oficina = Caleta 520, Narvarte, CDMX.
-- Centro: lat 19.40095, lng -99.14935 (configurable en kiosk_office_site).
-- Radio: 100 m. Dentro o justo en el radio = Oficina.
-- Fuera = Remoto. Sin lat o lng = Sin ubicación.
--
-- La etiqueta no se guarda en la fila. Sale de la vista
-- public.kiosk_attendance_labeled, así el historial viejo y el nuevo
-- se leen igual. Si RH cambia el centro o el radio, todas las checadas
-- se reclasifican solas.
--
-- El centro y el radio viven en un solo renglón: public.kiosk_office_site.
-- Para cambiarlos:
--   UPDATE public.kiosk_office_site
--      SET lat = 19.40095, lng = -99.14935, radius_m = 100
--    WHERE id = 1;

CREATE TABLE IF NOT EXISTS public.kiosk_office_site (
  id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  name text NOT NULL,
  address text NOT NULL,
  lat double precision NOT NULL,
  lng double precision NOT NULL,
  radius_m double precision NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT kiosk_office_site_lat_chk CHECK (lat BETWEEN -90 AND 90),
  CONSTRAINT kiosk_office_site_lng_chk CHECK (lng BETWEEN -180 AND 180),
  CONSTRAINT kiosk_office_site_radius_chk CHECK (radius_m > 0 AND radius_m <= 5000)
);

COMMENT ON TABLE public.kiosk_office_site IS
  'Un solo renglón con el centro y el radio de la oficina. La vista de asistencia lee esto.';
COMMENT ON COLUMN public.kiosk_office_site.lat IS
  'Latitud WGS84 del centro de la oficina.';
COMMENT ON COLUMN public.kiosk_office_site.lng IS
  'Longitud WGS84 del centro de la oficina.';
COMMENT ON COLUMN public.kiosk_office_site.radius_m IS
  'Radio en metros. Dentro o en el borde = Oficina.';

INSERT INTO public.kiosk_office_site (id, name, address, lat, lng, radius_m)
VALUES (1, 'Oficina', 'Caleta 520, Narvarte, CDMX', 19.40095, -99.14935, 100)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.kiosk_office_site ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS kiosk_office_site_read ON public.kiosk_office_site;
CREATE POLICY kiosk_office_site_read
  ON public.kiosk_office_site
  FOR SELECT
  TO anon, authenticated
  USING (true);

REVOKE ALL ON TABLE public.kiosk_office_site FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_office_site TO anon, authenticated;

CREATE SCHEMA IF NOT EXISTS kiosk_internal;

CREATE OR REPLACE FUNCTION kiosk_internal.haversine_m(
  p_lat1 double precision,
  p_lng1 double precision,
  p_lat2 double precision,
  p_lng2 double precision
)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
AS $$
  SELECT CASE
    WHEN p_lat1 IS NULL OR p_lng1 IS NULL OR p_lat2 IS NULL OR p_lng2 IS NULL THEN NULL
    ELSE 6371000 * 2 * asin(sqrt(
      power(sin(radians(p_lat2 - p_lat1) / 2), 2)
      + cos(radians(p_lat1)) * cos(radians(p_lat2))
        * power(sin(radians(p_lng2 - p_lng1) / 2), 2)
    ))
  END;
$$;

REVOKE ALL ON FUNCTION kiosk_internal.haversine_m(double precision, double precision, double precision, double precision)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.kiosk_workplace_label(
  p_lat double precision,
  p_lng double precision
)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_lat double precision;
  v_lng double precision;
  v_radius double precision;
  v_dist double precision;
BEGIN
  IF p_lat IS NULL OR p_lng IS NULL THEN
    RETURN 'Sin ubicación';
  END IF;
  IF p_lat < -90 OR p_lat > 90 OR p_lng < -180 OR p_lng > 180 THEN
    RETURN 'Sin ubicación';
  END IF;

  SELECT s.lat, s.lng, s.radius_m
    INTO v_lat, v_lng, v_radius
  FROM public.kiosk_office_site s
  WHERE s.id = 1;

  IF v_lat IS NULL OR v_lng IS NULL OR v_radius IS NULL THEN
    RETURN 'Sin ubicación';
  END IF;

  v_dist := kiosk_internal.haversine_m(p_lat, p_lng, v_lat, v_lng);
  IF v_dist IS NULL THEN
    RETURN 'Sin ubicación';
  END IF;
  IF v_dist <= v_radius THEN
    RETURN 'Oficina';
  END IF;
  RETURN 'Remoto';
END;
$$;

COMMENT ON FUNCTION public.kiosk_workplace_label(double precision, double precision) IS
  'Oficina si la checada cae dentro del radio de kiosk_office_site. Remoto si queda fuera. Sin ubicación si faltan coordenadas.';

REVOKE ALL ON FUNCTION public.kiosk_workplace_label(double precision, double precision) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.kiosk_workplace_label(double precision, double precision) TO anon, authenticated;

CREATE OR REPLACE VIEW public.kiosk_attendance_labeled
WITH (security_invoker = true) AS
SELECT
  a.id,
  a.employee_id,
  a.employee_name,
  a.action,
  a.timestamp,
  a.closed_at,
  a.lat,
  a.lng,
  a.accuracy,
  a.photo_path,
  a.photo_sha256,
  public.kiosk_workplace_label(a.lat, a.lng) AS workplace
FROM public.kiosk_attendance a;

COMMENT ON VIEW public.kiosk_attendance_labeled IS
  'Checadas con la etiqueta Oficina, Remoto o Sin ubicación. El panel y los reportes leen esta vista.';

REVOKE ALL ON TABLE public.kiosk_attendance_labeled FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.kiosk_attendance_labeled TO anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    EXECUTE 'GRANT SELECT ON TABLE public.kiosk_office_site TO service_role';
    EXECUTE 'GRANT SELECT ON TABLE public.kiosk_attendance_labeled TO service_role';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.kiosk_workplace_label(double precision, double precision) TO service_role';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

-- Verificación. sitio = 1, vista = true, etiqueta_nula = Sin ubicación.
SELECT
  (SELECT count(*) FROM public.kiosk_office_site) AS sitio,
  to_regclass('public.kiosk_attendance_labeled') IS NOT NULL AS vista,
  public.kiosk_workplace_label(NULL, NULL) AS etiqueta_nula,
  public.kiosk_workplace_label(19.40095, -99.14935) AS etiqueta_centro;
