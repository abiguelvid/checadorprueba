/* Incidencias de nómina por quincena.
   Arma la hoja de RH y el .xlsx. No guarda sueldos. */
(function (root, factory) {
  const api = factory(root.Checador || (typeof require === 'function' ? require('./checador.js') : null));
  if (typeof module === 'object' && module.exports) module.exports = api;
  root.Nomina = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function (Checador) {
  const MONTHS = ['ENERO', 'FEBRERO', 'MARZO', 'ABRIL', 'MAYO', 'JUNIO',
    'JULIO', 'AGOSTO', 'SEPTIEMBRE', 'OCTUBRE', 'NOVIEMBRE', 'DICIEMBRE'];
  const RAZONES = (Checador && Checador.RAZONES_SOCIALES) || [];
  const CODE_FILL = {
    A: 'C6EFCE',
    D: 'D9D9D9',
    V: 'BDD7EE',
    I: 'F8CBAD',
    F: 'FFC7CE',
    'F/J': 'FFE699',
    FE: 'E2D5F1'
  };

  function pad(n) {
    return String(n).padStart(2, '0');
  }

  function lastDay(year, month) {
    return new Date(Date.UTC(year, month, 0)).getUTCDate();
  }

  function quincenaRange(year, month, half) {
    const y = Number(year);
    const m = Number(month);
    const h = Number(half) === 2 ? 2 : 1;
    if (!Number.isInteger(y) || y < 2000 || y > 2100) throw new Error('Año inválido');
    if (!Number.isInteger(m) || m < 1 || m > 12) throw new Error('Mes inválido');
    const fromDay = h === 1 ? 1 : 16;
    const toDay = h === 1 ? 15 : lastDay(y, m);
    return {
      year: y,
      month: m,
      half: h,
      fromYmd: y + '-' + pad(m) + '-' + pad(fromDay),
      toYmd: y + '-' + pad(m) + '-' + pad(toDay),
      days: Array.from({ length: toDay - fromDay + 1 }, function (_, i) { return fromDay + i; }),
      title: (h === 1 ? '1RA' : '2DA') + ' QUINCENA ' + MONTHS[m - 1] + ' ' + y
    };
  }

  function sheetName(razon) {
    const text = String(razon || 'Sin razón social').slice(0, 31);
    return text || 'Sin razón social';
  }

  function isAsimilados(razon) {
    return /ASIMILADOS/i.test(String(razon || ''));
  }

  function dayCode(opts) {
    const src = opts || {};
    const ymd = src.ymd;
    const today = src.todayYmd;
    if (src.fecha_ingreso && ymd < String(src.fecha_ingreso).slice(0, 10)) return '';
    if (src.fecha_baja && ymd > String(src.fecha_baja).slice(0, 10)) return '';
    if (src.holiday) return 'FE';
    if (src.vacation) return 'V';
    const dow = Checador.weekdayIndex(ymd);
    if (src.checkin) return 'A';
    if (dow === 0 || dow === 6) return 'D';
    if (ymd > today) return '';
    return 'F';
  }

  function bajaDaysInRange(person, range) {
    if (!person || !person.fecha_baja) return '';
    const baja = String(person.fecha_baja).slice(0, 10);
    if (baja < range.fromYmd || baja > range.toYmd) return '';
    let count = 0;
    Checador.eachYmd(range.fromYmd, range.toYmd, function (ymd) {
      if (ymd > baja) count += 1;
    });
    return count;
  }

  function peopleByRazon(people) {
    const groups = {};
    RAZONES.forEach(function (name) { groups[name] = []; });
    groups['Sin razón social'] = [];
    (people || []).forEach(function (person) {
      const key = RAZONES.indexOf(person.razon_social) >= 0 ? person.razon_social : 'Sin razón social';
      groups[key].push(person);
    });
    Object.keys(groups).forEach(function (key) {
      groups[key].sort(function (a, b) {
        return String(a.name || '').localeCompare(String(b.name || ''), 'es');
      });
    });
    return groups;
  }

  function buildPayrollReport(opts) {
    const src = opts || {};
    const range = quincenaRange(src.year, src.month, src.half);
    const today = String(src.todayYmd || Checador.todayCdmx()).slice(0, 10);
    const holidays = {};
    (src.holidays || []).forEach(function (row) {
      holidays[String(row.holiday_date || '').slice(0, 10)] = row.name || 'Festivo';
    });
    const punchesBy = {};
    (src.punches || []).forEach(function (punch) {
      if (!punch || punch.action !== 'checkin' || !punch.employee_id) return;
      const ymd = Checador.cdmxYmd(punch.timestamp);
      punchesBy[punch.employee_id + '|' + ymd] = true;
    });
    const visible = (src.people || []).filter(function (person) {
      return Checador.appearsInPayrollPeriod(person, range.fromYmd, range.toYmd);
    });
    const groups = peopleByRazon(visible);
    const sheets = [];
    RAZONES.concat(['Sin razón social']).forEach(function (razon) {
      const list = groups[razon] || [];
      if (!list.length && razon !== 'Sin razón social') return;
      const rows = list.map(function (person, index) {
        const codes = range.days.map(function (day) {
          const ymd = range.year + '-' + pad(range.month) + '-' + pad(day);
          return dayCode({
            ymd: ymd,
            todayYmd: today,
            fecha_ingreso: person.fecha_ingreso,
            estatus: person.estatus,
            fecha_baja: person.fecha_baja,
            holiday: holidays[ymd],
            vacation: (src.vacations || []).some(function (vac) {
              return vac.employee_id === person.id
                && (vac.status == null || vac.status === 'approved')
                && ymd >= String(vac.start_date).slice(0, 10)
                && ymd <= String(vac.end_date).slice(0, 10);
            }),
            checkin: !!punchesBy[person.id + '|' + ymd]
          });
        });
        return {
          no: index + 1,
          fecha_ingreso: person.fecha_ingreso ? Checador.formatYmd(person.fecha_ingreso) : '',
          id: person.id,
          nombre: person.name || '',
          puesto: person.puesto || '',
          codes: codes,
          baja_dias: bajaDaysInRange(person, range),
          observaciones: person.fecha_baja
            && String(person.fecha_baja).slice(0, 10) >= range.fromYmd
            && String(person.fecha_baja).slice(0, 10) <= range.toYmd
            ? 'Baja el ' + Checador.formatYmd(person.fecha_baja)
            : ''
        };
      });
      sheets.push({
        razon: razon,
        asimilados: isAsimilados(razon),
        title: range.title,
        days: range.days,
        rows: rows
      });
    });
    return { range: range, sheets: sheets };
  }

  function colLetter(index) {
    let n = index;
    let out = '';
    while (n > 0) {
      const rem = (n - 1) % 26;
      out = String.fromCharCode(65 + rem) + out;
      n = Math.floor((n - 1) / 26);
    }
    return out;
  }

  function xmlEscape(value) {
    return String(value == null ? '' : value)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function crc32(bytes) {
    let crc = ~0;
    for (let i = 0; i < bytes.length; i += 1) {
      crc ^= bytes[i];
      for (let j = 0; j < 8; j += 1) crc = (crc >>> 1) ^ (0xEDB88320 & -(crc & 1));
    }
    return ~crc >>> 0;
  }

  function u16(n) {
    return [n & 255, (n >>> 8) & 255];
  }

  function u32(n) {
    return [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, (n >>> 24) & 255];
  }

  function concatBytes(parts) {
    const size = parts.reduce(function (sum, part) { return sum + part.length; }, 0);
    const out = new Uint8Array(size);
    let offset = 0;
    parts.forEach(function (part) {
      out.set(part, offset);
      offset += part.length;
    });
    return out;
  }

  function encodeUtf8(text) {
    if (typeof TextEncoder !== 'undefined') return new TextEncoder().encode(text);
    return Uint8Array.from(Buffer.from(text, 'utf8'));
  }

  function zipStore(files) {
    const locals = [];
    const centrals = [];
    let offset = 0;
    files.forEach(function (file) {
      const name = encodeUtf8(file.name);
      const data = typeof file.data === 'string' ? encodeUtf8(file.data) : file.data;
      const crc = crc32(data);
      const local = concatBytes([
        Uint8Array.from([0x50, 0x4b, 0x03, 0x04, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        Uint8Array.from(u32(crc)),
        Uint8Array.from(u32(data.length)),
        Uint8Array.from(u32(data.length)),
        Uint8Array.from(u16(name.length)),
        Uint8Array.from(u16(0)),
        name,
        data
      ]);
      const central = concatBytes([
        Uint8Array.from([0x50, 0x4b, 0x01, 0x02, 20, 0, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        Uint8Array.from(u32(crc)),
        Uint8Array.from(u32(data.length)),
        Uint8Array.from(u32(data.length)),
        Uint8Array.from(u16(name.length)),
        Uint8Array.from(u16(0)),
        Uint8Array.from(u16(0)),
        Uint8Array.from(u16(0)),
        Uint8Array.from(u16(0)),
        Uint8Array.from(u32(0)),
        Uint8Array.from(u32(offset)),
        name
      ]);
      locals.push(local);
      centrals.push(central);
      offset += local.length;
    });
    const centralDir = concatBytes(centrals);
    const end = concatBytes([
      Uint8Array.from([0x50, 0x4b, 0x05, 0x06, 0, 0, 0, 0]),
      Uint8Array.from(u16(files.length)),
      Uint8Array.from(u16(files.length)),
      Uint8Array.from(u32(centralDir.length)),
      Uint8Array.from(u32(offset)),
      Uint8Array.from(u16(0))
    ]);
    return concatBytes(locals.concat([centralDir, end]));
  }

  function headerLayout(days) {
    const dayStart = 7;
    const afterDays = dayStart + days.length;
    return {
      dayStart: dayStart,
      asistencias: afterDays,
      descanso: afterDays + 1,
      vacaciones: afterDays + 2,
      incRt: afterDays + 3,
      incEg: afterDays + 4,
      faltas: afterDays + 5,
      baja: afterDays + 6,
      laborados: afterDays + 7,
      totalDias: afterDays + 8,
      prima: afterDays + 9,
      festivo: afterDays + 10,
      infonavit: afterDays + 11,
      fonacot: afterDays + 12,
      obs: afterDays + 13,
      last: afterDays + 13
    };
  }

  function sheetXml(sheet) {
    const layout = headerLayout(sheet.days);
    const firstDay = colLetter(layout.dayStart);
    const lastDayCol = colLetter(layout.dayStart + sheet.days.length - 1);
    const rows = [];

    function cell(ref, value, style, formula) {
      if (formula) {
        return '<c r="' + ref + '" s="' + style + '"><f>' + xmlEscape(formula) + '</f></c>';
      }
      if (value == null || value === '') return '<c r="' + ref + '" s="' + style + '"/>';
      if (typeof value === 'number') return '<c r="' + ref + '" s="' + style + '"><v>' + value + '</v></c>';
      return '<c r="' + ref + '" s="' + style + '" t="inlineStr"><is><t>' + xmlEscape(value) + '</t></is></c>';
    }

    rows.push('<row r="1">' + cell('A1', sheet.title, 1) + '</row>');
    rows.push('<row r="2">' + cell('A2', sheet.razon, 2) + '</row>');
    if (sheet.asimilados) {
      rows.push('<row r="3">' + cell('A3', 'Hoja de asimilados. El checador marca los mismos códigos. RH confirma si esta razón social usa otra regla.', 3) + '</row>');
    } else {
      rows.push('<row r="3"/>');
    }

    const group = ['<row r="4">'];
    group.push(cell('A4', 'DATOS EMPLEADO', 4));
    group.push(cell(firstDay + '4', 'DÍAS', 5));
    group.push(cell(colLetter(layout.asistencias) + '4', 'PERCEPCIONES', 6));
    group.push(cell(colLetter(layout.infonavit) + '4', 'DESCUENTOS', 7));
    group.push(cell(colLetter(layout.obs) + '4', 'OBSERVACIONES', 8));
    group.push('</row>');
    rows.push(group.join(''));

    const heads = ['No.', 'FECHA DE INGRESO', 'ID', 'NOMBRE COMPLETO', 'PUESTO', 'SUELDO CONTRATADO'];
    sheet.days.forEach(function (day) { heads.push(String(day)); });
    heads.push('ASISTENCIAS', 'DESCANSO', 'VACACIONES', 'INCAPACIDAD', '', 'FALTAS', 'BAJA',
      'TOTAL DE DIAS LABORADOS', 'TOTAL DE DIAS', 'PRIMA DOMINICAL', 'DIA FESTIVO',
      'CREDITO INFONAVIT', 'CREDITO FONACOT', 'OBSERVACIONES');
    const headRow = ['<row r="5">'];
    heads.forEach(function (text, i) {
      headRow.push(cell(colLetter(i + 1) + '5', text, 9));
    });
    headRow.push('</row>');
    rows.push(headRow.join(''));

    const sub = ['<row r="6">'];
    for (let i = 1; i <= layout.last; i += 1) {
      let text = '';
      if (i === layout.incRt) text = 'R. TRABAJO';
      if (i === layout.incEg) text = 'E. GENERAL';
      sub.push(cell(colLetter(i) + '6', text, 9));
    }
    sub.push('</row>');
    rows.push(sub.join(''));

    sheet.rows.forEach(function (person, idx) {
      const r = 7 + idx;
      const line = ['<row r="' + r + '">'];
      line.push(cell('A' + r, person.no, 10));
      line.push(cell('B' + r, person.fecha_ingreso, 10));
      line.push(cell('C' + r, person.id, 10));
      line.push(cell('D' + r, person.nombre, 10));
      line.push(cell('E' + r, person.puesto, 10));
      line.push(cell('F' + r, '', 11));
      person.codes.forEach(function (code, i) {
        const style = code === 'A' ? 12 : code === 'D' ? 13 : code === 'V' ? 14
          : code === 'F' ? 15 : code === 'F/J' ? 16 : code === 'FE' ? 17 : code === 'I' ? 18 : 10;
        line.push(cell(colLetter(layout.dayStart + i) + r, code, style));
      });
      const range = firstDay + r + ':' + lastDayCol + r;
      line.push(cell(colLetter(layout.asistencias) + r, null, 10, 'COUNTIF(' + range + ',"A")'));
      line.push(cell(colLetter(layout.descanso) + r, null, 10, 'COUNTIF(' + range + ',"D")'));
      line.push(cell(colLetter(layout.vacaciones) + r, null, 10, 'COUNTIF(' + range + ',"V")'));
      line.push(cell(colLetter(layout.incRt) + r, '', 11));
      line.push(cell(colLetter(layout.incEg) + r, '', 11));
      line.push(cell(colLetter(layout.faltas) + r, null, 10, 'COUNTIF(' + range + ',"F")+COUNTIF(' + range + ',"F/J")'));
      line.push(cell(colLetter(layout.baja) + r, person.baja_dias === '' ? '' : person.baja_dias, 10));
      line.push(cell(colLetter(layout.laborados) + r, null, 10, 'COUNTIF(' + range + ',"A")'));
      line.push(cell(colLetter(layout.totalDias) + r, sheet.days.length, 10));
      line.push(cell(colLetter(layout.prima) + r, '', 11));
      line.push(cell(colLetter(layout.festivo) + r, null, 10, 'COUNTIF(' + range + ',"FE")'));
      line.push(cell(colLetter(layout.infonavit) + r, '', 11));
      line.push(cell(colLetter(layout.fonacot) + r, '', 11));
      line.push(cell(colLetter(layout.obs) + r, person.observaciones, 10));
      line.push('</row>');
      rows.push(line.join(''));
    });

    const merges = [
      'A1:' + colLetter(layout.last) + '1',
      'A2:' + colLetter(layout.last) + '2',
      'A4:F4',
      firstDay + '4:' + lastDayCol + '4',
      colLetter(layout.asistencias) + '4:' + colLetter(layout.festivo) + '4',
      colLetter(layout.infonavit) + '4:' + colLetter(layout.fonacot) + '4',
      colLetter(layout.incRt) + '5:' + colLetter(layout.incEg) + '5'
    ];
    if (sheet.asimilados) merges.push('A3:' + colLetter(layout.last) + '3');

    const cols = [];
    for (let i = 1; i <= layout.last; i += 1) {
      const width = i === 4 ? 28 : i === 3 ? 38 : i === 5 || i === layout.obs ? 22 : i >= layout.dayStart && i < layout.asistencias ? 5 : 14;
      cols.push('<col min="' + i + '" max="' + i + '" width="' + width + '" customWidth="1"/>');
    }

    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      + 'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      + '<sheetViews><sheetView workbookViewId="0"><pane xSplit="6" ySplit="6" topLeftCell="G7" activePane="bottomRight" state="frozen"/></sheetView></sheetViews>'
      + '<cols>' + cols.join('') + '</cols>'
      + '<sheetData>' + rows.join('') + '</sheetData>'
      + '<mergeCells count="' + merges.length + '">'
      + merges.map(function (ref) { return '<mergeCell ref="' + ref + '"/>'; }).join('')
      + '</mergeCells>'
      + '</worksheet>';
  }

  function stylesXml() {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      + '<fonts count="4">'
      + '<font><sz val="11"/><name val="Calibri"/></font>'
      + '<font><b/><sz val="16"/><name val="Calibri"/><color rgb="FF1B25A8"/></font>'
      + '<font><b/><sz val="13"/><name val="Calibri"/></font>'
      + '<font><b/><sz val="10"/><name val="Calibri"/><color rgb="FFFFFFFF"/></font>'
      + '</fonts>'
      + '<fills count="14">'
      + '<fill><patternFill patternType="none"/></fill>'
      + '<fill><patternFill patternType="gray125"/></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF1B25A8"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF2F3FE0"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF0F7A5A"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF8A3A12"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF4A4F6A"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF' + CODE_FILL.A + '"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF' + CODE_FILL.D + '"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF' + CODE_FILL.V + '"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF' + CODE_FILL.F + '"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF' + CODE_FILL['F/J'] + '"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF' + CODE_FILL.FE + '"/></patternFill></fill>'
      + '<fill><patternFill patternType="solid"><fgColor rgb="FF' + CODE_FILL.I + '"/></patternFill></fill>'
      + '</fills>'
      + '<borders count="2"><border/><border>'
      + '<left style="thin"><color rgb="FFD0D4E8"/></left><right style="thin"><color rgb="FFD0D4E8"/></right>'
      + '<top style="thin"><color rgb="FFD0D4E8"/></top><bottom style="thin"><color rgb="FFD0D4E8"/></bottom>'
      + '</border></borders>'
      + '<cellStyleXfs count="1"><xf/></cellStyleXfs>'
      + '<cellXfs count="19">'
      + '<xf/>'
      + '<xf fontId="1" applyFont="1"/>'
      + '<xf fontId="2" applyFont="1"/>'
      + '<xf fontId="0" applyFont="1"/>'
      + '<xf fontId="3" fillId="2" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf fontId="3" fillId="3" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf fontId="3" fillId="4" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf fontId="3" fillId="5" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf fontId="3" fillId="6" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf fontId="3" fillId="2" borderId="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" wrapText="1"/></xf>'
      + '<xf borderId="1" applyBorder="1"/>'
      + '<xf borderId="1" applyBorder="1"/>'
      + '<xf borderId="1" fillId="7" applyBorder="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf borderId="1" fillId="8" applyBorder="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf borderId="1" fillId="9" applyBorder="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf borderId="1" fillId="10" applyBorder="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf borderId="1" fillId="11" applyBorder="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf borderId="1" fillId="12" applyBorder="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '<xf borderId="1" fillId="13" applyBorder="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf>'
      + '</cellXfs>'
      + '</styleSheet>';
  }

  function workbookXml(sheetNames) {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      + 'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      + '<sheets>'
      + sheetNames.map(function (name, i) {
        return '<sheet name="' + xmlEscape(name) + '" sheetId="' + (i + 1) + '" r:id="rId' + (i + 1) + '"/>';
      }).join('')
      + '</sheets></workbook>';
  }

  function workbookRels(count) {
    let xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">';
    for (let i = 1; i <= count; i += 1) {
      xml += '<Relationship Id="rId' + i + '" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet' + i + '.xml"/>';
    }
    xml += '<Relationship Id="rId' + (count + 1) + '" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>';
    xml += '</Relationships>';
    return xml;
  }

  function contentTypes(count) {
    let xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      + '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      + '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      + '<Default Extension="xml" ContentType="application/xml"/>'
      + '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      + '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>';
    for (let i = 1; i <= count; i += 1) {
      xml += '<Override PartName="/xl/worksheets/sheet' + i + '.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>';
    }
    xml += '</Types>';
    return xml;
  }

  function buildXlsx(report) {
    const sheets = (report && report.sheets) || [];
    if (!sheets.length) throw new Error('No hay hojas para exportar');
    const names = sheets.map(function (sheet) { return sheetName(sheet.razon); });
    const files = [
      { name: '[Content_Types].xml', data: contentTypes(sheets.length) },
      { name: '_rels/.rels', data: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>' },
      { name: 'xl/workbook.xml', data: workbookXml(names) },
      { name: 'xl/_rels/workbook.xml.rels', data: workbookRels(sheets.length) },
      { name: 'xl/styles.xml', data: stylesXml() }
    ];
    sheets.forEach(function (sheet, i) {
      files.push({ name: 'xl/worksheets/sheet' + (i + 1) + '.xml', data: sheetXml(sheet) });
    });
    return zipStore(files);
  }

  function samplePayrollData() {
    return {
      year: 2026,
      month: 12,
      half: 1,
      todayYmd: '2026-12-15',
      people: [
        { id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', name: 'ANA EJEMPLO NORTE', puesto: 'Analista', razon_social: 'NANOFACTOR GLOBAL SYS', fecha_ingreso: '2024-03-01', estatus: 'activo' },
        { id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', name: 'LUIS MUESTRA SUR', puesto: 'Operador', razon_social: 'FERLOGUER ASIMILADOS', fecha_ingreso: '2025-01-10', estatus: 'activo' },
        { id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', name: 'MARA PRUEBA CENTRO', puesto: 'Coordinación', razon_social: '', fecha_ingreso: '2023-06-15', estatus: 'activo' },
        { id: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd', name: 'HUGO BAJA QUINCENA', puesto: 'Auxiliar', razon_social: 'ECOHABITAD', fecha_ingreso: '2022-02-01', estatus: 'baja', fecha_baja: '2026-12-10' },
        { id: 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', name: 'IRIS BAJA ANTERIOR', puesto: 'Auxiliar', razon_social: 'ECOHABITAD', fecha_ingreso: '2021-01-01', estatus: 'baja', fecha_baja: '2026-11-20' }
      ],
      holidays: [{ holiday_date: '2026-12-12', name: 'Día de ejemplo' }],
      vacations: [{ employee_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', start_date: '2026-12-03', end_date: '2026-12-04', status: 'approved', request_type: 'vacaciones' }],
      punches: [
        { employee_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', action: 'checkin', timestamp: '2026-12-01T15:02:00.000Z' },
        { employee_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', action: 'checkin', timestamp: '2026-12-02T15:05:00.000Z' },
        { employee_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', action: 'checkin', timestamp: '2026-12-07T15:00:00.000Z' },
        { employee_id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', action: 'checkin', timestamp: '2026-12-01T14:58:00.000Z' },
        { employee_id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', action: 'checkin', timestamp: '2026-12-01T16:10:00.000Z' }
      ]
    };
  }

  return {
    CODE_FILL: CODE_FILL,
    quincenaRange: quincenaRange,
    dayCode: dayCode,
    buildPayrollReport: buildPayrollReport,
    buildXlsx: buildXlsx,
    samplePayrollData: samplePayrollData,
    headerLayout: headerLayout,
    colLetter: colLetter,
    isAsimilados: isAsimilados,
    bajaDaysInRange: bajaDaysInRange
  };
});
