# Checador de empleados

Tablero, kiosko y administración del registro de asistencia de Nanofactor. Los datos viven en el proyecto de Supabase `pjicnaamvuluommctphb`. **No hace falta pegar nada en otro proyecto.**

Estas páginas son HTML estático (GitHub Pages):

| Página | Archivo | Para qué |
| --- | --- | --- |
| Tablero | `external-check-in-dashboard.html` | Ver asistencia, mapa y CSV |
| Admin | `admin-empleados.html` | Registros con mapa, altas y bajas |
| Kiosko | `kiosk-check-in.html` | Entrada, salida y comida, con ubicación obligatoria. Entrada y salida además piden foto |
| Vacaciones | `vacaciones.html` | Solicitar vacaciones con PIN, o aprobar las del equipo |

Cuando este fork publique GitHub Pages, las rutas quedan así:

- https://abiguelvid.github.io/checadorprueba/external-check-in-dashboard.html
- https://abiguelvid.github.io/checadorprueba/admin-empleados.html
- https://abiguelvid.github.io/checadorprueba/kiosk-check-in.html

Hay que fusionar el cambio a `main` antes de que Pages lo sirva. El tablero enlaza a Admin y a Kiosko.

Esas páginas cargan `checador.js?v=…`. La `v` es el inicio del SHA-256 de ese archivo. GitHub Pages puede guardar el JS anterior unos minutos. Si el HTML nuevo siguiera pidiendo `checador.js` sin versión, el navegador usaría el JS viejo y fallarían funciones nuevas. Al cambiar `checador.js` hay que poner la huella nueva en el kiosko, la admin, vacaciones y el tablero. La prueba lo exige.

## SQL

En el proyecto ya se corrieron `sql/01_ubicacion_kiosk_attendance.sql` y `sql/02_seed_empleados.sql`. **No hace falta volver a correrlos.**

Para la foto y la bitácora hay que correr, en el SQL Editor y en este orden:

1. `sql/04_foto_kiosk_attendance.sql` — columna `photo_path`, bucket privado `attendance-photos` y políticas. Léelo antes. No usa ni pide la service role.
2. `sql/06_bitacora_auditoria.sql` — huella SHA-256 de cada foto, bitácora que solo crece, y la verificación de la cadena.
3. `sql/07_politica_insert_foto.sql` — corrige la política de subida.
4. `sql/08_comida_kiosk_attendance.sql` — habilita salida a comer y regreso. Entrada y salida siguen funcionando si este archivo todavía no se corre; los botones de comida avisan y no registran.
5. `sql/05_retencion_fotos_asistencia.sql` — opcional. Solo crea funciones para listar fotos de más de 90 días y, después, limpiar la ruta. **No borra archivos y no queda programado.** El cron de ejemplo está comentado.
6. `sql/09_ubicacion_obligatoria.sql` — todavía no se corre. Rechaza checadas **nuevas** sin lat/lng válidos, vengan de esta página o de otro cliente. No rellena ni borra las que ya están sin ubicación, y esas filas viejas se pueden seguir actualizando.
7. `sql/10_festivos_y_vacaciones.sql` — festivos de toda la empresa, el manager de cada persona y las vacaciones con dos aprobaciones. Sin este archivo el kiosko sigue checando igual. No cambia la ubicación obligatoria del paso 9. Si este archivo ya se corrió antes del arreglo del `id` ambiguo, no hace falta volver a correrlo entero.
8. `sql/11_funciones_id_sin_ambiguedad.sql` — primer intento de quitar el `id` ambiguo. Si al solicitar vacaciones el error sigue, corre el paso 9.
9. `sql/12_id_sin_ambiguedad.sql` — borra cualquier firma vieja de esas funciones y las vuelve a crear con la regla que evita el choque de `id`. No borra solicitudes. Al final muestra una consulta: `vacation_request_create` tiene que salir una sola vez, con argumentos `text, date, date, text`, `fija` en true y `suelto` en false.
10. `sql/13_bitacora_festivos_vacaciones.sql` — si al solicitar vacaciones dice `Tabla fuera de la bitácora`. Mete solicitudes y festivos en la lista de la bitácora. No borra datos ni apaga la auditoría.
11. `sql/14_saldo_vacaciones_y_dias_personales.sql` — saldo de vacaciones por antigüedad (LFT art. 76, reforma 2023) y días personales. Agrega `fecha_ingreso` al empleado. `created_at` del checador no es la fecha de ingreso. Sin esa fecha no se pueden pedir vacaciones. El derecho se gana en cada aniversario y no se arrastra al siguiente. Un día personal son 5 al año y máximo 2 en el mismo mes, y no puede pegarse a vacaciones. RH puede forzar solo el número de días del saldo, en la carga directa, y queda anotado. Sigue pidiendo fecha de ingreso y que las fechas caigan en el periodo vigente. No crea tablas nuevas, así que la lista de la bitácora no cambia. Al final, `anio_1` tiene que ser 12 y `anio_31` tiene que ser 32.
12. `sql/15_perfil_colaborador.sql` — ficha de cada persona: puesto, área, correo de trabajo, estatus y fecha de baja. La antigüedad, el saldo, las solicitudes, los días tomados, los festivos, las entradas y las faltas del mes se calculan. No guarda salario, CURP, RFC, NSS, banco ni documentos. No trae datos de personas. Al final, `columnas_perfil` tiene que ser 5, `anon_lee_correo` y `anon_edita_correo` tienen que ser false, y `ficha` y `guardar` tienen que ser true.
13. `sql/16_horario_operativos.sql` — opcional. Agrega hora de entrada y de salida, y deja que Mi espacio vea puesto y área. El retardo solo tendría sentido para Operaciones o producción, y solo después de cargar esas horas. Si no se corre, el panel no muestra retardos.
14. `sql/17_oficina_remoto.sql` — centro y radio de la oficina en `kiosk_office_site` (Caleta 520, 19.40095, -99.14935, 100 m) y la vista `kiosk_attendance_labeled` con Oficina, Remoto o Sin ubicación. El historial viejo se etiqueta al leer, sin reescribir checadas.
15. `sql/18_razon_social.sql` — razón social en la ficha. Quien no tenga queda en la hoja Sin razón social. No guarda sueldo.
16. `sql/19_baja_sin_borrar.sql` — reutiliza `estatus` y `fecha_baja`. Agrega motivo opcional, bloquea el PIN, rechaza checadas nuevas y crea `kiosk_employees_recordatorio` para que el recordatorio ignore inactivos. No borra historial. Las vistas de activos no piden permiso de lectura sobre `estatus`: la llave anon no tiene esa columna.
17. `sql/20_rh_aprueba_sin_manager.sql` — ya corrido en producción. RH puede aprobar un permiso aunque el manager no lo haya hecho. Si la persona no tiene manager, la solicitud nace pendiente de RH. El manager ya no decide después. No borra solicitudes.
18. `sql/21_motivo_baja_obligatorio.sql` — una baja nueva pide fecha y motivo: Renuncia voluntaria, Desvinculación, Finalización de periodo de prueba u Otro con texto. No cambia bajas que ya existían.

**No corras el paso 3** mientras el kiosko y la admin tengan que seguir con la llave anon y el esquema actual. `sql/03_seguridad_pin_y_admin.sql` sigue sin correrse. Si algún día se corre, su `register_attendance` ya pide la foto y la huella, y la anon key deja de leer el PIN y de escribir empleados directo. Hasta entonces el riesgo de abajo sigue abierto. El paso 15 no lo cierra: solo esconde el puesto, el área, el correo, el estatus y la fecha de baja de esa llave.

Los archivos 01 y 02 ya se corrieron. El 17, el 18, el 19 y el 20 también. Falta el 21, en el SQL Editor. No hace falta repetir los que ya están aplicados.

Los PIN asignados no se republican en este documento. Están en la base y se consultan desde la admin.

## Kiosko

`kiosk-check-in.html` sigue pidiendo el PIN igual que antes. Al pulsar cualquier botón pide primero la ubicación. Entrada y salida, solo si esa ubicación es válida, piden la foto.

- La cámara es la frontal (`facingMode: user`). Hay vista previa, se toma la foto y se puede repetir.
- Sin foto no hay checada. Si niegan el permiso, no hay cámara o falla, sale un mensaje en español y **no se escribe el registro**.
- La foto se comprime a JPEG de máximo 640 px de ancho y se sube al bucket privado `attendance-photos`, en `empleado/fecha/archivo.jpg`. La ruta queda en `photo_path`.
- Antes de la primera foto de ese navegador aparece un aviso. El texto se edita en `AVISO_FOTO`, dentro de `checador.js`. Si lo cambias, sube `AVISO_FOTO_VERSION` para que el kiosco lo vuelva a mostrar.
- La ubicación es obligatoria en entrada, salida, salida a comer y regreso. Se pide al abrir y otra vez al marcar, antes de la foto y antes de guardar. Si el permiso está denegado, el GPS no responde, pasa el tiempo de espera o el navegador no tiene geolocalización, **no se guarda nada** y la pantalla dice cómo activarlo, con un botón Reintentar.
- Un doble clic, o la misma acción repetida en menos de un minuto, no crea otro renglón. Una salida justo después de una entrada sí se guarda.
- Hasta que se corra el SQL 9, otro cliente todavía puede insertar sin coordenadas. Ese archivo, cuando se corre, también rechaza esos insert nuevos. El aparato de Nanofactor tiene que abrir esta página.
- La foto guarda también su huella SHA-256 en `photo_sha256`.
- Publica la página cuando quieras: entrada y salida siguen igual si el SQL 8 no se ha corrido. La comida pide ese archivo antes de usarse.

## Página de admin

1. Abre `admin-empleados.html`.
2. Escribe el código de acceso (`nfg-rh` hasta que lo cambies) y pulsa **Entrar**.
3. **Historial:** un renglón por persona y día, con entrada, comida, salida, horas, Oficina o Remoto y el estado del día. Cada marcaje con coordenadas tiene un enlace Mapa a Google Maps. Filtros de empleado, fechas, lugar y Bajas / inactivos. La foto se abre al dar clic, con una URL firmada de 60 segundos. En Hoy en vivo, el enlace Mapa abre la ubicación del marcaje que se está mostrando.
3a. **Para revisar:** un aviso por persona y motivo, con el conteo y la checada más reciente. Cubre precisión muy amplia, Oficina con precisión pobre, un salto incompatible con el tiempo, o la misma coordenada remota repetida varias veces. Cada aviso muestra la foto y el mapa. No bloquea ni cambia el registro. El periodo por defecto es de 7 días y el máximo es de 30.
3b. **Reportes → Incidencias de nómina:** quincena en pantalla y Excel, una hoja por razón social. Quien se dio de baja solo sale en la quincena de esa fecha.
4. **Verificar integridad** recorre la cadena de la bitácora y contrasta la huella de las fotos de esa lista. El último hash conviene copiarlo fuera de Supabase.
5. Para agregar: nombre, PIN de 4 dígitos o **Generar PIN** (no repite los que ya están) y **Agregar**. En la fila también está **Historial** y **Ficha**.
6. **Borrar** pide confirmación. Si esa persona **ya tiene asistencia**, no se borra la ficha ni se toca `kiosk_attendance`: no sabemos si la base borraría el historial en cascada, y no se cambia esa relación. Si **no** tiene asistencia, solo se quita la ficha. La bitácora, si ya existe, conserva el intento.
7. **Ficha** abre el perfil. RH edita nombre, puesto, área, razón social, correo de trabajo, manager y fecha de ingreso. **Quién está en planta** separa a quien está trabajando en Oficina y Remoto, con el total. Sin ubicación solo aparece si alguien de ese grupo no tiene coordenadas. La etiqueta sale del marcaje más reciente del día que tenga ubicación, o de la entrada. **Dar de baja** pide fecha, motivo de la lista y confirmación. Si el motivo es Otro, hay que escribirlo. El motivo se ve en la ficha. No borra nada. **Reactivar** la vuelve a dejar activa. El filtro **Mostrar inactivos** enseña a quien ya está de baja. Abajo se ve la antigüedad, el saldo de vacaciones, las solicitudes, los días ya aprobados, los festivos del año, las últimas checadas y las faltas del mes. En el celular la ficha ocupa la pantalla y se desplaza. Hace falta el SQL 15. La carga masiva de esos datos no va en el código: la plantilla vacía está en `plantilla-perfil-colaborador.csv`.

**Cerrar sesión** olvida el código en esa pestaña.

En la misma página, **Días que no cuentan como falta** (hace falta el SQL 10):

1. **Festivo:** fecha y nombre, por ejemplo 25/12/2026 Navidad, y **Agregar festivo**. **Editar** y **Borrar** están en la fila. Aplica a toda la empresa.
2. **Agregar descanso obligatorio de ese año** propone los de la LFT artículo 74 (Año Nuevo, Constitución, Juárez, Trabajo, Independencia, Revolución, Navidad y, cada seis años, el 1 de diciembre). No pisa los que ya están. Después se pueden cambiar el nombre o borrar. El día de la elección no viene incluido.
3. En la lista, la columna **Manager** elige a su jefe directo. Nadie puede ser su propio manager. Si queda en **Sin manager**, esa persona puede pedir vacaciones, pero el primer visto bueno no existe hasta que RH asigne a alguien. La ficha también puede cambiar el manager.
4. **Cargar ya aprobadas** es la excepción: RH deja unas vacaciones aprobadas sin las dos firmas. Queda anotado como carga directa. **Aprobar** solo aparece cuando el manager ya dijo que sí. **Rechazar** puede usarse antes o después. **Cancelar** las saca del tablero.

La persona pide las suyas en `vacaciones.html` (también hay un enlace en el kiosko), con su PIN. Ve solo sus solicitudes y, si es manager, las pendientes de su equipo. No entra a la admin.

El orden es manager y después RH. Solo cuando las dos aprueban, o cuando RH cargó la excepción, el día deja de ser falta. Si cualquiera rechaza, queda rechazada. La persona puede cancelar mientras sigue pendiente.

En el tablero, esos días de lunes a viernes dejan de salir como falta. El calendario dice Festivo o Vacaciones y el CSV usa ese texto en vez de «Sin registro». Si alguien sí checó en un festivo, la checada se ve y el día igual no se cuenta como falta. Una solicitud pendiente sigue contando como falta.

## Cambiar el código de acceso

Es una protección ligera. El código viaja en la petición del navegador y, antes de correr el SQL 3, también está escrito en `checador.js`. Sirve para que altas y bajas no queden a un clic. No es una contraseña de Supabase y no alcanza para datos más sensibles.

Después de correr el paso 3, el código que vale es el de la base. Cámbialo en el SQL Editor:

```sql
update public.kiosk_settings
set value = 'tu-codigo-nuevo'
where key = 'admin_code';
```

Vuelve a correr el archivo 3 **no** regresa el código a `nfg-rh`.

`ADMIN_ACCESS_CODE_FALLBACK` en `checador.js` solo se usa si las funciones del paso 3 todavía no existen. Si quieres otro código también en ese modo previo, cambia esa constante y vuelve a publicar la página. Cuando el paso 3 ya corrió, el servidor ignora la constante: hay que escribir el valor de `kiosk_settings`.

El tablero de calendario sigue mostrando el mapa del día y el CSV con latitud, longitud, precisión y enlace. Si no hubo ubicación, esas celdas van vacías. Las fotos no van en el CSV: se revisan en la admin, porque el enlace firmado caduca.

## Cómo probar la foto

1. Corre el SQL 4 en Supabase y recarga el kiosco con HTTPS (la cámara no abre en una página suelta).
2. Escribe un PIN válido y pulsa Entrada. La primera vez tiene que salir el aviso. Cancelar no debe crear un registro.
3. Acepta, toma la foto y úsala. La pantalla dice que la entrada quedó registrada, con ubicación y con foto. Si niegas la ubicación antes, no abre la cámara y no crea un registro.
4. Niega la cámara en el navegador: el mensaje pide el permiso y en la admin no aparece una checada nueva.
5. Entra a la admin, elige a la persona y el día, y pulsa **Ver foto**. La imagen abre. Al minuto ese enlace deja de servir; el botón pide otro.

## Bitácora

Cada alta, cambio o baja de `kiosk_attendance` y de `kiosk_employees` deja una fila en `kiosk_audit_log`, aunque el cambio se haga en el SQL Editor o por la API. La fila trae el valor anterior, el nuevo, el rol (el del JWT si hay sesión, y si no el rol de la base) y la hora del servidor. Las filas se encadenan con SHA-256. La app no puede editarlas ni borrarlas.

Al correr el SQL 6, lo que ya existía queda como **registro inicial**. Lo de antes de ese momento no está en la bitácora.

Límites, dichos en corto:

- Un superusuario de Postgres puede apagar los triggers y entonces sí puede cambiar datos o reescribir la bitácora. Mientras los triggers sigan activos, ese cambio lo rechaza el trigger.
- Si alguien reescribe la bitácora y recalcula todos los hashes, la verificación de adentro vuelve a decir que está bien. Lo que lo delata es un hash guardado **fuera** de Supabase. **Verificar integridad** muestra el último hash: cópialo a un correo, a otro sistema, o a un repositorio al que no entre quien administra esta base. Si el hash de afuera no coincide, la historia se reescribió.
- Un cambio hecho con el trigger de auditoría apagado no encaja con la última entrada. La verificación lo cuenta como registro que no coincide.
- Reemplazar el archivo de la foto sin tocar el renglón no rompe la cadena. Lo nota la huella SHA-256: el botón contrasta las fotos de la lista que estás viendo.
- La bitácora no se lee con un SELECT abierto. Hace falta el código de la admin, el mismo límite ligero que el resto de esa página.

Conviene verificar seguido, guardar ese hash fuera, y no usar el usuario `postgres` para el trabajo de todos los días.

## Retención

La propuesta está en `sql/05_retencion_fotos_asistencia.sql`. No está activa. Cuando se decida borrar fotos de más de 90 días, primero se listan, después se borran por la API de Storage y al final se limpia `photo_path`. El archivo lo explica. No se programa solo.

## Riesgo de la llave anon

El código de la admin solo evita que la pantalla quede abierta de un clic. Está en `checador.js`, el repositorio es público y la llave anon del sitio puede leer y escribir `kiosk_employees` y `kiosk_attendance`, incluidos los PIN, porque el paso 3 no está aplicado. Quien tenga el enlace puede saltarse la pantalla. El bucket de fotos es privado, pero esa misma llave puede pedir una URL firmada de una foto cuya ruta ya esté en un registro.

El paso 15 quita a esa llave el permiso de leer y editar puesto, área, correo, estatus y fecha de baja. Esas columnas solo salen por la función de la ficha, y la función pide el código de la admin. El resto de la fila —nombre, PIN, manager y las checadas— sigue abierto mientras el paso 3 no se corra. El código de la admin viaja en la petición del navegador. No pongas salario, CURP, RFC, NSS, banco ni documentos en esta página. El archivo `sql/02_seed_empleados.sql` también lista los PIN que ya se dieron de alta.

Orden recomendado para quien administra Supabase:

1. No repetir `sql/01` ni `sql/02`.
2. Si todavía no están, correr en este orden los que falten: `sql/04`, `sql/06`, `sql/07`, `sql/08`, `sql/09`, `sql/10`, `sql/12`, `sql/13`, `sql/14`. El `sql/11` solo hace falta si el `sql/12` no se corrió.
3. Correr `sql/15_perfil_colaborador.sql` y revisar la consulta del final.
4. Dejar `sql/03_seguridad_pin_y_admin.sql` para después. Corrérlo ahora cambia el registro del kiosko: la checada nueva tiene que pasar por `register_attendance` con foto. Hasta que se corra, el PIN y el resto de la ficha que no sea puesto, área, correo, estatus o fecha de baja siguen al alcance de la llave pública.
