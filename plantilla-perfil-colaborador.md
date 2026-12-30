# Plantilla para cargar la ficha

El archivo `plantilla-perfil-colaborador.csv` está vacío a propósito. No trae personas. Llénalo desde la hoja de colaboradores y consérvalo fuera de este repositorio público.

La primera fila ya tiene los nombres exactos de las columnas. Una persona por renglón.

| Columna | Qué va | Obligatorio |
| --- | --- | --- |
| nombre | Igual que el nombre que ya está en el checador | Sí |
| puesto | Puesto de trabajo | No |
| area | Área o equipo | No |
| correo | Correo de trabajo, en minúsculas | No |
| fecha_ingreso | Día real de ingreso, formato `AAAA-MM-DD` | Sí, si va a haber saldo de vacaciones |
| estatus | `activo` o `baja` | Sí. Si se deja vacío, se toma como activo |
| fecha_baja | `AAAA-MM-DD` | Solo si el estatus es `baja`. Vacío si sigue activo |
| manager | Nombre del manager, igual que en el checador | No |
| razon_social | Una de las razones de nómina, o vacío | No. Vacío = Sin razón social |

No agregues salario, CURP, RFC, NSS, banco ni documentos. Esas columnas no existen y no hay que crearlas.

Esta plantilla no se carga sola. Cuando esté llena, RH la revisa y la aplica en el SQL Editor, fuera de este repositorio, emparejando por `nombre`. El kiosko no cambia el PIN con esta carga.
