const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const Checador = require('./checador.js');

const EMP_A = '11111111-1111-1111-1111-111111111111';
const EMP_B = '55555555-5555-5555-5555-555555555555';
const PHOTO_FILE = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa.jpg';

function photoFor(id) {
  return id + '/2026-11-03/' + PHOTO_FILE;
}

const PHOTO_SHA = 'ab'.repeat(32);

const RAW_NAMES = [
  'LEON ALBARRAN MENA',
  'MONICA RABASA',
  'PAULINA CÓRDOVA WALTERSPIEL',
  'VIVIANA ABIGUEL VIDAL HERRERA',
  'DIEGO ANTONIO PONCE ELIZALDE',
  'ABRAHAM DEL RÍO  MONTERROSO',
  'RODRIGO LEO SAINT ANDRE',
  'GWYNETH VALERIA MORALES  CASTRO ',
  'ENRIQUE RODRIGUEZ JIMENEZ',
  'JORGE URIEL MENDOZA BOBADILLA',
  'RICARDO ARTEMIO GARCÍA GARCÍA',
  'ROBERTO GONZALEZ FUENTES',
  'CARLOS EDUARDO PEREZ JASSO',
  'ANA KAREN ANDRADE VELEZ',
  'ANGEL  SANCHEZ  JIMENEZ ',
  'MANUEL ABRAHAM PINKUS RODRÍGUEZ',
  'NIVARDO ADRIÁN  ZACATECO  PRAXEDIZ ',
  'FRANCISCO IVÁN GONZÁLEZ MARTÍNEZ',
  'JESÚS RODRIGO  LÓPEZ  ORDAZ'
];

function read(rel) {
  return fs.readFileSync(path.join(__dirname, rel), 'utf8');
}

function seedPairs(sql) {
  const pairs = [];
  const re = /\(\s*\d+\s*,\s*'([^']+)'\s*,\s*'(\d{4})'\s*\)/g;
  let match;
  while ((match = re.exec(sql))) pairs.push([match[1], match[2]]);
  return pairs;
}

function readmePairs(md) {
  const pairs = [];
  for (const line of md.split('\n')) {
    const match = line.match(/^\| ([^|]+?) \| (\d{4}) \|$/);
    if (match && match[1] !== 'Nombre') pairs.push([match[1], match[2]]);
  }
  return pairs;
}

function jsonResponse(status, body) {
  return {
    status,
    ok: status >= 200 && status < 300,
    async text() {
      return body == null ? '' : JSON.stringify(body);
    }
  };
}

function optionalSchemaMiss(url) {
  const text = String(url);
  if (text.includes('/rpc/kiosk_pin_blocked')) return jsonResponse(200, false);
  if (text.includes('/rpc/kiosk_list_directory') || text.includes('/rpc/kiosk_office_site_read') || text.includes('/rpc/admin_list_attendance') || text.includes('/rpc/kiosk_fetch_attendance') || text.includes('/rpc/kiosk_approved_for_employee')) {
    return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function' });
  }
  if (text.includes('kiosk_office_site')) {
    return jsonResponse(404, { code: 'PGRST205', message: "Could not find the table 'public.kiosk_office_site' in the schema cache" });
  }
  if (text.includes('kiosk_attendance_labeled')) {
    return jsonResponse(404, { code: 'PGRST205', message: "Could not find the table 'public.kiosk_attendance_labeled' in the schema cache" });
  }
  if (text.includes('kiosk_employees_activos')) {
    return jsonResponse(404, { code: 'PGRST205', message: "Could not find the table 'public.kiosk_employees_activos' in the schema cache" });
  }
  return null;
}

test('los 19 nombres normalizados coinciden en SQL y README', () => {
  const expected = RAW_NAMES.map(name => Checador.normalizeName(name));
  assert.equal(expected.length, 19);
  assert.equal(new Set(expected).size, 19);
  expected.forEach(name => {
    assert.equal(name, name.normalize('NFC'));
    assert.equal(name, Checador.normalizeName(name));
    assert.doesNotMatch(name, /\s{2}/);
  });

  const fromSql = seedPairs(read('sql/02_seed_empleados.sql'));
  assert.deepEqual(fromSql.map(pair => pair[0]), expected);
  assert.equal(readmePairs(read('README-checador.md')).length, 0);

  const pins = fromSql.map(pair => pair[1]);
  assert.equal(new Set(pins).size, 19);
  assert.equal(pins.includes('5293'), false);
  pins.forEach(pin => {
    assert.match(pin, /^[1-9][0-9]{3}$/);
  });
  const published = [
    'kiosk-check-in.html',
    'admin-empleados.html',
    'external-check-in-dashboard.html',
    'checador.js',
    'README-checador.md'
  ];
  published.forEach(file => {
    const text = read(file);
    pins.forEach(pin => {
      assert.equal(text.includes(pin), false, file + ' publica un PIN del seed');
    });
  });
  assert.equal(read('checador.js').includes('ADMIN_ACCESS_CODE_FALLBACK'), false);
  assert.equal(read('sql/22_cierre_aditivo.sql').includes('nfg-rh'), false);
  assert.match(read('sql/23_cierre_acceso.sql'), /Falta fijar el código nuevo/);
});

test('el PIN aleatorio no choca y conserva 4 dígitos', () => {
  const used = ['5293', 2465, '3352'];
  const seen = new Set(used.map(Checador.padPin));
  for (let i = 0; i < 50; i++) {
    const pin = Checador.generateUniquePin(used, () => (i * 17 % 1000) / 1000);
    assert.match(pin, /^[1-9][0-9]{3}$/);
    assert.equal(seen.has(pin), false);
  }
});

test('arma enlace de mapa solo con coordenadas válidas', () => {
  assert.equal(Checador.mapsUrl(19.43, -99.13), 'https://www.google.com/maps?q=19.43%2C-99.13');
  assert.equal(Checador.mapsUrl(null, -99), null);
  assert.equal(Checador.mapsUrl(91, 0), null);
  assert.deepEqual(Checador.readCoords({ lat: '19.5', lng: '-99.2', accuracy: '12.4' }), {
    lat: 19.5,
    lng: -99.2,
    accuracy: 12.4
  });
  assert.equal(Checador.readCoords({ lat: null, lng: 1 }), null);
});

test('verify_pin usa la función y no el fallback si responde vacío', async () => {
  Checador.resetClientState();
  const calls = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    calls.push({ url, body: options.body ? JSON.parse(options.body) : null });
    return jsonResponse(200, []);
  };
  const found = await Checador.verifyPin('2465');
  assert.equal(found, null);
  assert.equal(calls.length, 1);
  assert.match(calls[0].url, /\/rpc\/kiosk_login$/);
  assert.equal(calls[0].body.p_pin, '2465');
});

test('sin la función, el kiosko busca el PIN en la tabla y registra con ubicación', async () => {
  Checador.resetClientState();
  const calls = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    calls.push({ url, method: options.method || 'GET', body: options.body ? JSON.parse(options.body) : null });
    if (url.endsWith('/rpc/kiosk_login') || url.endsWith('/rpc/register_attendance_session')) {
      return jsonResponse(404, {
        code: 'PGRST202',
        message: 'Could not find the function public.kiosk_login in the schema cache'
      });
    }
    if (url.includes('kiosk_employees?select=id,name&pin=eq.2465')) {
      return jsonResponse(200, [{ id: '11111111-1111-1111-1111-111111111111', name: 'LEON ALBARRAN MENA' }]);
    }
    if (url.includes('kiosk_attendance?select=action')) {
      return jsonResponse(200, [{ action: 'checkout' }]);
    }
    if (url.endsWith('/kiosk_attendance') && options.method === 'POST') {
      assert.equal(calls.at(-1).body.lat, 19.4);
      assert.equal(calls.at(-1).body.lng, -99.2);
      return jsonResponse(201, [{
        employee_name: 'LEON ALBARRAN MENA',
        action: 'checkin',
        timestamp: '2026-11-03T15:00:00Z',
        lat: 19.4,
        lng: -99.2,
        accuracy: 15
      }]);
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: 'inesperado ' + url });
  };

  const row = await Checador.registerAttendance({
    pin: '2465',
    action: 'checkin',
    location: { lat: 19.4, lng: -99.2, accuracy: 15 },
    photoPath: photoFor(EMP_A),
    photoSha256: PHOTO_SHA
  });
  assert.equal(row.employee_name, 'LEON ALBARRAN MENA');
  assert.equal(row.saved_location, true);
  assert.equal(row.action, 'checkin');
  const inserts = calls.filter(call => call.method === 'POST' && String(call.url).endsWith('/kiosk_attendance'));
  assert.equal(inserts.length, 1);
  assert.equal(inserts[0].body.lat, 19.4);
  assert.equal(inserts[0].body.lng, -99.2);
});

test('si faltan columnas de ubicación, no inserta la checada', async () => {
  Checador.resetClientState();
  const bodies = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    const body = options.body ? JSON.parse(options.body) : null;
    if (url.endsWith('/rpc/register_attendance_session')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.register_attendance_session' });
    }
    if (url.endsWith('/rpc/kiosk_login')) {
      return jsonResponse(200, [{ id: '11111111-1111-1111-1111-111111111111', name: 'MONICA RABASA', is_checked_in: false }]);
    }
    if (options.method === 'POST' && !String(url).includes('/rpc/')) {
      bodies.push(body);
      return jsonResponse(400, {
        code: 'PGRST204',
        message: "Could not find the 'lat' column of 'kiosk_attendance' in the schema cache"
      });
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: url });
  };

  await assert.rejects(
    () => Checador.registerAttendance({
      pin: '3352',
      action: 'checkout',
      location: { lat: 19.4, lng: -99.1, accuracy: 20 },
      photoPath: photoFor(EMP_A), photoSha256: PHOTO_SHA
    }),
    /columnas de ubicación/
  );
  assert.equal(bodies.length, 1);
  assert.equal(bodies[0].lat, 19.4);
  assert.equal(bodies[0].lng, -99.1);
  assert.equal(bodies[0].photo_path, photoFor(EMP_A));
});

test('con la función nueva manda la ubicación y no inserta directo', async () => {
  Checador.resetClientState();
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    if (url.endsWith('/rpc/kiosk_login')) {
      return jsonResponse(200, [{ id: '55555555-5555-5555-5555-555555555555', name: 'PAULINA CÓRDOVA WALTERSPIEL', is_checked_in: false }]);
    }
    if (url.endsWith('/rpc/kiosk_pin_blocked')) return jsonResponse(200, false);
    if (url.includes('select=action,timestamp')) return jsonResponse(200, []);
    assert.match(url, /\/rpc\/register_attendance_session$/);
    const body = JSON.parse(options.body);
    assert.deepEqual(body, {
      p_token: '3656',
      p_action: 'checkin',
      p_lat: 19.432,
      p_lng: -99.133,
      p_accuracy: 8,
      p_photo_path: photoFor(EMP_B),
      p_photo_sha256: PHOTO_SHA
    });
    return jsonResponse(200, [{
      employee_name: 'PAULINA CÓRDOVA WALTERSPIEL',
      action: 'checkin',
      marked_at: '2026-11-03T15:04:00Z',
      saved_location: true
    }]);
  };
  const row = await Checador.registerAttendance({
    pin: '3656',
    action: 'checkin',
    location: { latitude: 19.432, longitude: -99.133, accuracy: 8 },
    photoPath: photoFor(EMP_B), photoSha256: PHOTO_SHA
  });
  assert.equal(row.saved_location, true);
  assert.equal(row.employee_name, 'PAULINA CÓRDOVA WALTERSPIEL');
});

test('el tablero pide ubicación y, si no existe la columna, la omite', async () => {
  Checador.resetClientState();
  const urls = [];
  global.fetch = async (url) => {
    urls.push(url);
    if (url.includes('lat,lng,accuracy')) {
      return jsonResponse(400, { code: 'PGRST204', message: "Could not find the 'lat' column of 'kiosk_attendance' in the schema cache" });
    }
    return jsonResponse(200, [{ action: 'checkin', timestamp: '2026-11-03T15:00:00Z' }]);
  };
  const id = '22222222-2222-2222-2222-222222222222';
  const rows = await Checador.fetchAttendance(id, '2026-11-01T00:00:00.000Z', '2026-11-30T23:59:59.000Z');
  assert.equal(rows.length, 1);
  assert.equal(urls.some(url => url.includes('select=action,timestamp,lat,lng,accuracy')), true);
  assert.equal(urls.some(url => url.includes('select=action,timestamp&') && !url.includes('lat')), true);
});

test('el directorio público no pide la columna pin', async () => {
  Checador.resetClientState();
  let seen = '';
  global.fetch = async (url) => {
    seen = url;
    return jsonResponse(200, []);
  };
  await Checador.listDirectory();
  assert.match(seen, /kiosk_list_directory/);
  assert.equal(seen.includes('pin'), false);
});

test('si falta la función de lista, la admin no abre la tabla directo', async () => {
  Checador.resetClientState();
  global.fetch = async () => jsonResponse(404, {
    code: 'PGRST202',
    message: 'Could not find the function public.admin_list_employees'
  });
  const rows = await Checador.adminList('otra-cosa').catch(err => err);
  assert.equal(rows instanceof Error, true);
});

test('la lista de empleados ya no pide el PIN', async () => {
  assert.equal(read('admin-empleados.html').includes('padPin(row.pin)'), false);
  assert.match(read('admin-empleados.html'), /una sola vez/);
  assert.match(read('external-check-in-dashboard.html'), /admin-empleados\.html/);
});

test('con las funciones, la admin manda el código y no lee pin directo', async () => {
  Checador.resetClientState();
  const calls = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    calls.push({ url, body: JSON.parse(options.body) });
    if (url.endsWith('/rpc/admin_login')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.admin_login' });
    }
    if (url.endsWith('/rpc/admin_list_employees')) {
      if (JSON.parse(options.body).p_code !== 'codigo-real') {
        return jsonResponse(400, { code: '28000', message: 'Código de acceso incorrecto' });
      }
      return jsonResponse(200, [{ id: '33333333-3333-3333-3333-333333333333', name: 'LEON ALBARRAN MENA', pin: '2465' }]);
    }
    if (url.endsWith('/rpc/admin_add_employee')) {
      return jsonResponse(200, [{ id: '44444444-4444-4444-4444-444444444444', name: 'NUEVA PERSONA', pin: '4444' }]);
    }
    return jsonResponse(400, { code: '28000', message: 'Código de acceso incorrecto' });
  };

  await assert.rejects(() => Checador.adminList('mal'), /Código de acceso incorrecto/);
  const rows = await Checador.adminList('codigo-real');
  assert.equal(rows[0].pin, '2465');
  await Checador.adminAdd('codigo-real', 'NUEVA PERSONA', '4444');
  assert.equal(calls.every(call => call.url.includes('/rpc/')), true);
  assert.equal(calls.some(call => call.body.p_code === 'codigo-real'), true);
});

test('no repite la misma acción dentro de un minuto', async () => {
  Checador.resetClientState();
  const posts = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    if (url.endsWith('/rpc/kiosk_login') || url.endsWith('/rpc/register_attendance_session')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.kiosk_login in the schema cache' });
    }
    if (url.includes('kiosk_employees?select=id,name&pin=eq.')) {
      return jsonResponse(200, [{ id: '11111111-1111-1111-1111-111111111111', name: 'Persona' }]);
    }
    if (url.includes('select=action,timestamp') || url.includes('select=action&')) {
      return jsonResponse(200, [{ action: 'checkin', timestamp: new Date().toISOString() }]);
    }
    if (options.method === 'POST' && !String(url).includes('/rpc/')) {
      posts.push(JSON.parse(options.body));
      return jsonResponse(201, [{ employee_name: 'Persona', action: 'checkin', timestamp: new Date().toISOString() }]);
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: url });
  };

  await assert.rejects(
    () => Checador.registerAttendance({ pin: '2465', action: 'checkin', location: { lat: 19.4, lng: -99.1, accuracy: 10 }, photoPath: photoFor(EMP_A), photoSha256: PHOTO_SHA }),
    /hace un momento/
  );
  assert.equal(posts.length, 0);

  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    if (url.endsWith('/rpc/kiosk_login') || url.endsWith('/rpc/register_attendance_session')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.register_attendance_session in the schema cache' });
    }
    if (url.includes('kiosk_employees?select=id,name&pin=eq.')) {
      return jsonResponse(200, [{ id: '11111111-1111-1111-1111-111111111111', name: 'Persona' }]);
    }
    if (url.includes('select=action,timestamp') || url.includes('select=action&')) {
      return jsonResponse(200, [{ action: 'checkin', timestamp: new Date(Date.now() - 5 * 60 * 1000).toISOString() }]);
    }
    if (options.method === 'POST') {
      posts.push(JSON.parse(options.body));
      return jsonResponse(201, [{
        employee_name: 'Persona',
        action: 'checkout',
        timestamp: new Date().toISOString(),
        lat: 19.4,
        lng: -99.1,
        accuracy: 10
      }]);
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: url });
  };
  const row = await Checador.registerAttendance({
    pin: '2465',
    action: 'checkout',
    location: { lat: 19.4, lng: -99.1, accuracy: 10 },
    photoPath: photoFor(EMP_A), photoSha256: PHOTO_SHA
  });
  assert.equal(row.action, 'checkout');
  assert.equal(row.saved_location, true);
  assert.equal(posts.length, 1);
  assert.equal(posts[0].lat, 19.4);
  assert.equal(posts[0].photo_path, photoFor(EMP_A));
});

test('quitar colaborador no borra la ficha si ya hay asistencia', async () => {
  Checador.resetClientState();
  const calls = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    calls.push({ url, method: options.method || 'GET' });
    if (url.includes('/rpc/')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.admin_delete_employee' });
    }
    if (url.includes('kiosk_attendance?select=id&')) {
      return jsonResponse(200, [{ id: '99999999-9999-9999-9999-999999999999' }]);
    }
    if (options.method === 'DELETE') return jsonResponse(200, [{ id: '33333333-3333-3333-3333-333333333333' }]);
    return jsonResponse(200, []);
  };
  await assert.rejects(
    () => Checador.adminDelete('nfg-rh', '33333333-3333-3333-3333-333333333333'),
    /ya tiene asistencia/
  );
  assert.equal(calls.some(call => call.method === 'DELETE'), false);
});

test('el día de CDMX y el listado de registros piden la ubicación', async () => {
  Checador.resetClientState();
  const bounds = Checador.cdmxDayBounds('2026-11-03');
  assert.equal(bounds.from, '2026-11-03T06:00:00.000Z');
  assert.equal(bounds.to, '2026-11-04T05:59:59.999Z');
  assert.equal(Checador.actionLabel('checkin'), 'Entrada');
  assert.match(Checador.formatCdmx('2026-11-03T15:10:00Z'), /09:10/);

  let seen = '';
  global.fetch = async (url) => {
    seen = url;
    return jsonResponse(200, [{
      employee_name: 'Persona',
      action: 'checkin',
      timestamp: '2026-11-03T15:10:00Z',
      lat: null,
      lng: null
    }]);
  };
  const id = '22222222-2222-2222-2222-222222222222';
  const rows = await Checador.listRecords(id, '2026-11-03');
  assert.equal(rows[0].lat, null);
  assert.match(seen, /select=id,employee_id,employee_name,action,timestamp,lat,lng,accuracy,photo_path,photo_sha256/);
  assert.match(seen, new RegExp('employee_id=eq.' + id));
  assert.equal(Checador.mapsUrl(rows[0].lat, rows[0].lng), null);
});

test('sin foto no llama a la base', async () => {
  Checador.resetClientState();
  let calls = 0;
  global.fetch = async () => {
    calls += 1;
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: 'no debería llamarse' });
  };
  await assert.rejects(
    () => Checador.registerAttendance({ pin: '2465', action: 'checkin', location: null }),
    /Falta la foto/
  );
  await assert.rejects(
    () => Checador.registerAttendance({ pin: '2465', action: 'checkin', photoPath: 'no-es-ruta' }),
    /Falta la foto/
  );
  assert.equal(calls, 0);
});

test('la foto que no es del empleado no se inserta', async () => {
  Checador.resetClientState();
  const posts = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    if (url.endsWith('/rpc/kiosk_login') || url.endsWith('/rpc/register_attendance_session')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.kiosk_login' });
    }
    if (url.includes('kiosk_employees?select=id,name&pin=eq.')) {
      return jsonResponse(200, [{ id: EMP_A, name: 'Persona' }]);
    }
    if (options && options.method === 'POST') {
      posts.push(JSON.parse(options.body));
      return jsonResponse(201, []);
    }
    return jsonResponse(200, []);
  };
  await assert.rejects(
    () => Checador.registerAttendance({
      pin: '2465',
      action: 'checkin',
      location: { lat: 19.4, lng: -99.1, accuracy: 8 },
      photoPath: photoFor(EMP_B), photoSha256: PHOTO_SHA
    }),
    /no corresponde/
  );
  assert.equal(posts.length, 0);
});

test('si falta la columna photo_path no reintenta sin foto', async () => {
  Checador.resetClientState();
  const bodies = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    if (url.endsWith('/rpc/kiosk_login')) {
      return jsonResponse(200, [{ id: EMP_A, name: 'Persona', is_checked_in: false }]);
    }
    if (url.endsWith('/rpc/register_attendance_session')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.register_attendance_session' });
    }
    if (url.includes('select=action,timestamp') || url.includes('select=action&')) return jsonResponse(200, []);
    if (options && options.method === 'POST' && !String(url).includes('/rpc/')) {
      bodies.push(JSON.parse(options.body));
      return jsonResponse(400, {
        code: 'PGRST204',
        message: "Could not find the 'photo_path' column of 'kiosk_attendance' in the schema cache"
      });
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: url });
  };
  await assert.rejects(
    () => Checador.registerAttendance({
      pin: '2465',
      action: 'checkout',
      location: { lat: 19.4, lng: -99.1, accuracy: 8 },
      photoPath: photoFor(EMP_A), photoSha256: PHOTO_SHA
    }),
    /sql\/04_foto_kiosk_attendance\.sql/
  );
  assert.equal(bodies.length, 1);
  assert.equal(bodies[0].photo_path, photoFor(EMP_A));
});

test('comprime a 640 px y la ruta usa el día de CDMX', async () => {
  const size = Checador.fitPhotoSize(1920, 1080, Checador.PHOTO_MAX_WIDTH);
  assert.deepEqual(size, { width: 640, height: 360 });
  assert.deepEqual(Checador.fitPhotoSize(400, 300), { width: 400, height: 300 });
  assert.throws(() => Checador.fitPhotoSize(0, 10), /no entregó imagen/);

  const path = Checador.attendancePhotoPath(EMP_A, new Date('2026-11-03T15:00:00Z'));
  assert.match(path, new RegExp('^' + EMP_A + '/2026-11-03/[0-9a-f-]{36}\\.jpg$'));
  assert.equal(Checador.isPhotoPath(path), true);

  const calls = [];
  const blob = await Checador.compressPhotoFromVideo(
    { videoWidth: 1920, videoHeight: 1080 },
    {
      createCanvas(width, height) {
        calls.push({ width, height });
        const blobs = [
          { size: Checador.PHOTO_MAX_BYTES + 1, type: 'image/jpeg' },
          { size: 1200, type: 'image/jpeg' }
        ];
        return {
          getContext() { return { drawImage() {} }; },
          toBlob(cb, type, quality) {
            calls.push({ type, quality });
            cb(blobs.shift());
          }
        };
      }
    }
  );
  assert.equal(blob.size, 1200);
  assert.equal(calls[0].width, 640);
  assert.equal(calls[1].quality, Checador.PHOTO_JPEG_QUALITY);
  assert.equal(calls[2].quality, 0.5);
});

test('los errores de cámara quedan en español y no suenan a registro hecho', () => {
  const denied = new Error('Permission denied');
  denied.name = 'NotAllowedError';
  assert.match(Checador.cameraErrorMessage(denied), /permiso de la cámara/);
  assert.match(Checador.cameraErrorMessage(denied), /No se registró la asistencia/);
  const missing = new Error('Requested device not found');
  missing.name = 'NotFoundError';
  assert.match(Checador.cameraErrorMessage(missing), /no tiene una cámara/);
  const insecure = new Error('insecure');
  insecure.name = 'SecurityError';
  assert.match(Checador.cameraErrorMessage(insecure), /HTTPS/);
  assert.match(Checador.AVISO_FOTO, /validar la asistencia/);
  assert.match(Checador.AVISO_FOTO, /aviso de privacidad/);
  assert.match(Checador.AVISO_FOTO, /No se usa para reconocimiento facial/);
});

test('sube el JPEG al bucket privado y firma la URL por 60 segundos', async () => {
  Checador.resetClientState();
  const calls = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    calls.push({ url, method: options.method, body: options.body, headers: options.headers });
    if (url.includes('/object/sign/')) {
      return jsonResponse(200, { signedURL: '/object/sign/attendance-photos/' + photoFor(EMP_A) + '?token=corto' });
    }
    return jsonResponse(200, { Key: 'attendance-photos/' + photoFor(EMP_A) });
  };
  const blob = { size: 800, type: 'image/jpeg' };
  await Checador.uploadAttendancePhoto(photoFor(EMP_A), blob);
  const signed = await Checador.signedPhotoUrl(photoFor(EMP_A));
  assert.equal(calls[0].method, 'POST');
  assert.match(calls[0].url, /\/storage\/v1\/object\/attendance-photos\//);
  assert.equal(calls[0].headers['Content-Type'], 'image/jpeg');
  assert.equal(calls[0].headers['x-upsert'], 'false');
  assert.equal(calls[0].body, blob);
  assert.equal(JSON.parse(calls[1].body).expiresIn, 60);
  assert.equal(signed, Checador.SUPABASE_URL + '/storage/v1/object/sign/attendance-photos/' + photoFor(EMP_A) + '?token=corto');
  await assert.rejects(() => Checador.uploadAttendancePhoto(photoFor(EMP_A), { size: 10, type: 'image/png' }), /JPEG/);
  await assert.rejects(() => Checador.signedPhotoUrl('mal'), /No hay foto/);
});

test('el error de Storage se muestra con su código', async () => {
  Checador.resetClientState();
  global.fetch = async () => jsonResponse(403, {
    statusCode: '403',
    code: '42501',
    message: 'new row violates row-level security policy'
  });
  await assert.rejects(
    () => Checador.uploadAttendancePhoto(photoFor(EMP_A), { size: 20, type: 'image/jpeg' }),
    /403 · 42501 · new row violates row-level security policy/
  );
});

test('el kiosco toma la foto antes de registrar y la admin la abre firmada', () => {
  const kiosk = read('kiosk-check-in.html');
  const mealAt = kiosk.indexOf('async function punchMeal');
  const hashAt = kiosk.indexOf('sha256Hex');
  const uploadAt = kiosk.indexOf('uploadAttendancePhoto');
  const registerAt = kiosk.lastIndexOf('registerAttendance');
  assert.equal(mealAt > 0 && mealAt < hashAt && hashAt < uploadAt && uploadAt < registerAt, true);
  assert.equal(kiosk.slice(mealAt, hashAt).includes('sha256Hex'), false);
  const punchAt = kiosk.indexOf('async function punch(action)');
  const punchBody = kiosk.slice(punchAt);
  const mealBody = kiosk.slice(mealAt, punchAt);
  assert.equal(mealBody.indexOf('obtainLocation') < mealBody.indexOf('registerAttendance'), true);
  assert.equal(punchBody.indexOf('obtainLocation') < punchBody.indexOf('takePhoto()'), true);
  assert.equal(punchBody.indexOf('takePhoto()') < punchBody.indexOf('uploadAttendancePhoto'), true);
  assert.equal(kiosk.includes('se guarda igual'), false);
  assert.equal(kiosk.includes('sin ubicación'), false);
  assert.match(kiosk, /La ubicación es obligatoria/);
  assert.match(kiosk, /Reintentar/);
  assert.match(kiosk, /No se pudo checar/);
  assert.match(kiosk, /facingMode:\s*\{\s*ideal:\s*'user'/);
  assert.match(kiosk, /playsinline/);
  assert.match(kiosk, /Checador\.AVISO_FOTO/);
  assert.match(kiosk, /Sin aceptar el aviso no se toma la foto/);
  const admin = read('admin-empleados.html');
  assert.match(admin, /La foto se abre al dar clic/);
  assert.match(admin, /signedPhotoUrl/);
  assert.match(admin, /dura un minuto/);
  assert.match(admin, /Verificar integridad/);
  assert.match(admin, /Historial/);
  assert.match(admin, /adminVerifyAudit/);
  assert.match(admin, /adminAuditHistory/);
});

test('el SQL de la foto deja el bucket privado y la retención apagada', () => {
  const foto = read('sql/04_foto_kiosk_attendance.sql');
  const retencion = read('sql/05_retencion_fotos_asistencia.sql');
  const paso3 = read('sql/03_seguridad_pin_y_admin.sql');
  assert.match(foto, /attendance-photos/);
  assert.match(foto, /false,\s*\n\s*512000/);
  assert.match(foto, /photo_path/);
  assert.match(foto, /attendance_photos_insert/);
  assert.match(foto, /storage\.object\.sign/);
  assert.match(foto, /p_photo_path/);
  assert.equal(/^\s*select\s+cron\.schedule/im.test(foto), false);
  assert.equal(/delete\s+from\s+storage\.objects/i.test(foto), false);
  assert.equal(/eyJ[A-Za-z0-9_-]{20,}/.test(foto), false);
  assert.match(retencion, /attendance_photos_older_than/);
  assert.match(retencion, /clear_old_attendance_photo_paths/);
  assert.match(retencion, /NO ACTIVADA|NO borra fotos/);
  assert.equal(/^\s*select\s+cron\.schedule/im.test(retencion), false);
  assert.equal(/delete\s+from\s+storage\.objects/i.test(retencion), false);
  assert.match(paso3, /p_photo_path text/);
  assert.match(paso3, /p_photo_sha256 text/);
  assert.match(paso3, /Falta la foto/);
  assert.equal(ownsStorageTable(foto), false);
  assert.equal(ownsStorageTable(retencion), false);
  assert.equal(ownsStorageTable(read('sql/06_bitacora_auditoria.sql')), false);
  assert.equal(ownsStorageTable(read('sql/07_politica_insert_foto.sql')), false);
  assert.match(stripSqlComments(foto), /storage\.foldername\(storage\.objects\.name\)/);
  assert.doesNotMatch(stripSqlComments(foto), /storage\.foldername\(name\)/);
  assert.match(stripSqlComments(read('sql/07_politica_insert_foto.sql')), /storage\.foldername\(storage\.objects\.name\)/);
  const diagnostico = read('sql/diagnostico_foto_solo_lectura.sql');
  assert.match(diagnostico, /foldername\(e\.name\)/);
  assert.equal(/^\s*(insert|update|delete|alter|drop|create)\b/im.test(stripSqlComments(diagnostico)), false);
});

function stripSqlComments(sql) {
  return sql.replace(/\/\*[\s\S]*?\*\//g, '').replace(/--.*$/gm, '');
}

function ownsStorageTable(sql) {
  const code = stripSqlComments(sql);
  return /\b(alter\s+table|comment\s+on|owner\s+to)\b[\s\S]{0,240}?\bstorage\.(objects|buckets)\b/i.test(code)
    || /\bstorage\.(objects|buckets)\b[\s\S]{0,240}?\b(alter\s+table|comment\s+on|owner\s+to)\b/i.test(code);
}

test('la huella de la foto es SHA-256 y sin ella no se llama a la base', async () => {
  const digest = await Checador.sha256Hex(new TextEncoder().encode('abc'));
  assert.equal(digest, 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
  assert.equal(Checador.isPhotoSha256(digest), true);
  assert.deepEqual(Checador.auditChangedKeys({ pin: '1111', name: 'A' }, { pin: '2222', name: 'A' }), ['pin']);
  assert.equal(Checador.auditActionLabel('UPDATE'), 'Cambio');
  assert.equal(Checador.auditActorLabel({ actor_role: 'anon', db_role: 'anon' }), 'anon');

  Checador.resetClientState();
  let calls = 0;
  global.fetch = async () => {
    calls += 1;
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: 'no' });
  };
  await assert.rejects(
    () => Checador.registerAttendance({
      pin: '2465',
      action: 'checkin',
      photoPath: photoFor(EMP_A)
    }),
    /huella de la foto/
  );
  assert.equal(calls, 0);
});

test('la comida no pide foto y respeta la secuencia del día', async () => {
  const day = [
    { action: 'checkin', t: 0 },
    { action: 'lunch_out', t: 4 * 60 * 60 * 1000 },
    { action: 'lunch_in', t: 5 * 60 * 60 * 1000 },
    { action: 'checkout', t: 9 * 60 * 60 * 1000 }
  ];
  const summary = Checador.summarizeDay(day);
  assert.equal(summary.lunchMs, 60 * 60 * 1000);
  assert.equal(summary.siteMs, 8 * 60 * 60 * 1000);
  assert.equal(summary.siteLabel, '8h 0m');
  assert.equal(Checador.actionLabel('lunch_out'), 'Salida a comer');
  assert.equal(Checador.presenceFromAction('lunch_out'), 'lunch');
  assert.equal(Checador.presenceFromAction('lunch_in'), 'in');
  assert.equal(Checador.needsPhoto('lunch_out'), false);
  assert.equal(Checador.needsPhoto('checkin'), true);

  Checador.resetClientState();
  const posts = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    if (url.endsWith('/rpc/kiosk_login') || url.endsWith('/rpc/register_attendance_session')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.register_attendance_session' });
    }
    if (url.includes('kiosk_employees?select=id,name&pin=eq.')) {
      return jsonResponse(200, [{ id: EMP_A, name: 'PERSONA' }]);
    }
    if (url.includes('select=action,timestamp')) {
      return jsonResponse(200, [{ action: 'checkin', timestamp: new Date().toISOString() }]);
    }
    if (options && options.method === 'POST') {
      posts.push(JSON.parse(options.body));
      return jsonResponse(201, [{ employee_name: 'PERSONA', action: 'lunch_out', timestamp: new Date().toISOString(), lat: 19.4, lng: -99.1, accuracy: 8 }]);
    }
    return jsonResponse(200, []);
  };
  const row = await Checador.registerAttendance({ pin: '2465', action: 'lunch_out', location: { lat: 19.4, lng: -99.1, accuracy: 8 } });
  assert.equal(row.action, 'lunch_out');
  assert.equal(row.saved_location, true);
  assert.equal(posts[0].photo_path, undefined);
  assert.equal(posts[0].action, 'lunch_out');

  global.fetch = async (url) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    if (url.endsWith('/rpc/kiosk_login') || url.endsWith('/rpc/register_attendance_session')) {
      return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function public.kiosk_login' });
    }
    if (url.includes('kiosk_employees?select=id,name&pin=eq.')) {
      return jsonResponse(200, [{ id: EMP_A, name: 'PERSONA' }]);
    }
    if (url.includes('select=action,timestamp')) {
      return jsonResponse(200, [{ action: 'checkout', timestamp: new Date().toISOString() }]);
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: url });
  };
  await assert.rejects(
    () => Checador.registerAttendance({ pin: '2465', action: 'lunch_out', location: { lat: 19.4, lng: -99.1, accuracy: 8 } }),
    /entrada abierta/
  );
  await assert.rejects(
    () => Checador.registerAttendance({ pin: '2465', action: 'lunch_in', location: { lat: 19.4, lng: -99.1, accuracy: 8 } }),
    /salida a comer de hoy/
  );

  const sql = read('sql/08_comida_kiosk_attendance.sql');
  assert.match(sql, /lunch_out/);
  assert.match(sql, /lunch_in/);
  assert.match(sql, /NOT VALID/);
  assert.doesNotMatch(sql, /storage\.objects/);
  assert.match(read('kiosk-check-in.html'), /Salida a comer/);
  assert.match(read('kiosk-check-in.html'), /Regreso de comer/);
  assert.equal(read('kiosk-check-in.html').includes('sin foto'), false);
  assert.match(read('admin-empleados.html'), /Salida a comer|Comida/);
  assert.match(read('external-check-in-dashboard.html'), /Minutos de comida/);
});

test('la bitácora es append-only, encadena SHA-256 y no se activa sola', () => {
  const sql = read('sql/06_bitacora_auditoria.sql');
  assert.match(sql, /kiosk_audit_log/);
  assert.match(sql, /0babb132451e906d8a2aa08a94a3f40c8e9887ec79983653ade2050cf9dc7e6a/);
  assert.match(sql, /extensions\.digest/);
  assert.match(sql, /sha256/);
  assert.match(sql, /photo_sha256/);
  assert.match(sql, /BASELINE/);
  assert.match(sql, /reject_kiosk_audit_change/);
  assert.match(sql, /BEFORE UPDATE OR DELETE/);
  assert.match(sql, /BEFORE TRUNCATE/);
  assert.match(sql, /pg_trigger_depth\(\) < 1/);
  assert.match(sql, /admin_verify_kiosk_audit/);
  assert.match(sql, /admin_list_kiosk_audit/);
  assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
  assert.equal(/^\s*(delete|update)\s+from\s+public\.kiosk_audit_log/im.test(sql), false);
  assert.equal(/^\s*select\s+cron\.schedule/im.test(sql), false);
  assert.match(sql, /p_photo_sha256/);
});

test('los festivos de la LFT y las vacaciones no cuentan como falta', () => {
  const y2024 = Checador.statutoryHolidaysMx(2024).map(row => row.holiday_date + ' ' + row.name);
  assert.deepEqual(y2024, [
    '2024-01-01 Año Nuevo',
    '2024-02-05 Día de la Constitución',
    '2024-03-18 Natalicio de Benito Juárez',
    '2024-05-01 Día del Trabajo',
    '2024-09-16 Día de la Independencia',
    '2024-11-18 Día de la Revolución',
    '2024-12-01 Transmisión del Poder Ejecutivo Federal',
    '2024-12-25 Navidad'
  ]);
  const y2026 = Checador.statutoryHolidaysMx(2026);
  assert.deepEqual(y2026.map(row => row.holiday_date), [
    '2026-01-01',
    '2026-02-02',
    '2026-03-16',
    '2026-05-01',
    '2026-09-16',
    '2026-11-16',
    '2026-12-25'
  ]);
  assert.equal(y2026.some(row => row.holiday_date === '2026-12-01'), false);
  assert.throws(() => Checador.statutoryHolidaysMx(1999), /2000 y 2100/);

  const holidays = Checador.indexHolidays([
    { holiday_date: '2026-11-16', name: 'Día de la Revolución' },
    { holiday_date: '2026-12-25T00:00:00', name: '  Navidad  ' }
  ]);
  assert.equal(holidays['2026-12-25'], 'Navidad');
  const vacations = Checador.normalizeVacations([
    { employee_id: EMP_A, start_date: '2026-11-18', end_date: '2026-11-19', note: ' puente ' }
  ]);
  assert.equal(Checador.excuseForDay('2026-11-16', holidays, vacations).kind, 'festivo');
  assert.equal(Checador.excuseForDay('2026-11-18', holidays, vacations).kind, 'vacaciones');
  assert.equal(Checador.excuseForDay('2026-11-16', holidays, [
    { start_date: '2026-11-16', end_date: '2026-11-16' }
  ]).kind, 'festivo');

  const summary = Checador.summarizePeriod({
    fromYmd: '2026-11-16',
    toYmd: '2026-11-20',
    todayYmd: '2026-11-24',
    holidaysByDate: holidays,
    vacations: vacations,
    entries: [
      { ymd: '2026-11-16', cls: 'green' },
      { ymd: '2026-11-17', cls: 'green' },
      { ymd: '2026-11-20', cls: 'red' }
    ]
  });
  assert.equal(summary.expected, 2);
  assert.equal(summary.absences, 0);
  assert.equal(summary.holidayDays, 1);
  assert.equal(summary.vacationDays, 2);
  assert.equal(summary.green, 1);
  assert.equal(summary.red, 1);
  assert.equal(summary.faltaOTarde, 1);
  assert.equal(summary.registered, 3);
  assert.equal(summary.punctuality, 50);

  const plain = Checador.summarizePeriod({
    fromYmd: '2026-11-16',
    toYmd: '2026-11-20',
    todayYmd: '2026-11-20',
    holidaysByDate: {},
    vacations: [],
    entries: [
      { ymd: '2026-11-16', cls: 'green' },
      { ymd: '2026-11-17', cls: 'green' },
      { ymd: '2026-11-18', cls: 'yellow' },
      { ymd: '2026-11-19', cls: 'green' },
      { ymd: '2026-11-20', cls: 'red' }
    ]
  });
  assert.equal(plain.expected, 5);
  assert.equal(plain.absences, 0);
  assert.equal(plain.faltaOTarde, 1);
  assert.equal(plain.punctuality, 60);

  assert.equal(Checador.rangesOverlap('2026-12-01', '2026-12-05', '2026-12-05', '2026-12-06'), true);
  assert.equal(Checador.rangesOverlap('2026-12-01', '2026-12-05', '2026-12-06', '2026-12-08'), false);
  assert.throws(() => Checador.validateVacation({
    employee_id: EMP_A,
    start_date: '2026-12-10',
    end_date: '2026-12-01'
  }), /anterior/);
  assert.throws(() => Checador.validateHoliday({ holiday_date: '2026-12-25', name: 'N' }), /2 y 80/);
  const saved = Checador.validateVacation({
    employee_id: EMP_A,
    start_date: '2026-12-21',
    end_date: '2026-12-23',
    note: '  fin de año  '
  });
  assert.equal(saved.note, 'fin de año');
  assert.equal(Checador.formatYmd('2026-12-25'), '25/12/2026');
});

test('festivos y vacaciones se guardan con el código de admin y el tablero los lee', async () => {
  Checador.resetClientState();
  const calls = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    calls.push({ url, body: options && options.body ? JSON.parse(options.body) : null });
    if (url.endsWith('/rpc/admin_list_holidays')) {
      return jsonResponse(200, [{ id: 'h1', holiday_date: '2026-12-25', name: 'Navidad' }]);
    }
    if (url.endsWith('/rpc/admin_save_holiday')) {
      return jsonResponse(200, [{ id: 'h1', holiday_date: '2026-12-25', name: 'Navidad' }]);
    }
    if (url.endsWith('/rpc/admin_save_vacation')) {
      return jsonResponse(200, [{ id: 'v1', employee_id: EMP_A, start_date: '2026-12-21', end_date: '2026-12-23', note: null }]);
    }
    if (url.includes('/kiosk_holidays?')) {
      return jsonResponse(404, { code: 'PGRST205', message: "Could not find the table 'public.kiosk_holidays' in the schema cache" });
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: url });
  };

  const listed = await Checador.adminListHolidays('nfg-rh');
  assert.equal(listed[0].name, 'Navidad');
  await Checador.adminSaveHoliday('nfg-rh', { holiday_date: '2026-12-25', name: 'Navidad' });
  assert.deepEqual(calls[1].body, { p_code: 'nfg-rh', p_id: null, p_date: '2026-12-25', p_name: 'Navidad' });
  await Checador.adminSaveVacation('nfg-rh', {
    employee_id: EMP_A,
    start_date: '2026-12-21',
    end_date: '2026-12-23',
    note: ''
  });
  assert.equal(calls[2].body.p_employee_id, EMP_A);
  assert.equal(calls[2].body.p_note, null);
  const missing = await Checador.listExcusedCalendar(EMP_A, '2026-12-01', '2026-12-31');
  assert.equal(missing.available, false);
  assert.deepEqual(missing.holidays, []);

  global.fetch = async (url) => {
    if (url.includes('/kiosk_holidays?')) {
      return jsonResponse(200, [{ holiday_date: '2026-12-25', name: 'Navidad' }]);
    }
    if (url.includes('/kiosk_approved_vacations?')) {
      assert.equal(url.includes('note'), false);
      assert.equal(url.includes('pending'), false);
      assert.match(url, new RegExp('employee_id=eq.' + EMP_A));
      return jsonResponse(200, [{ employee_id: EMP_A, start_date: '2026-12-21', end_date: '2026-12-23' }]);
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: url });
  };
  const found = await Checador.listExcusedCalendar(EMP_A, '2026-12-01', '2026-12-31');
  assert.equal(found.available, true);
  assert.equal(found.holidays[0].name, 'Navidad');
  assert.equal(Checador.excuseForDay('2026-12-22', Checador.indexHolidays(found.holidays), Checador.normalizeVacations(found.vacations)).kind, 'vacaciones');

  global.fetch = async () => jsonResponse(404, {
    code: 'PGRST202',
    message: 'Could not find the function public.admin_list_holidays'
  });
  await assert.rejects(() => Checador.adminListHolidays('nfg-rh'), /10_festivos_y_vacaciones/);

  const sql = stripSqlComments(read('sql/10_festivos_y_vacaciones.sql'));
  assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
  assert.match(sql, /kiosk_holidays_select/);
  assert.match(sql, /kiosk_vacation_requests_select_approved/);
  assert.match(sql, /status = 'approved'/);
  assert.match(sql, /pending_manager/);
  assert.match(sql, /pending_hr/);
  assert.match(sql, /vacation_request_create/);
  assert.match(sql, /vacation_manager_decide/);
  assert.match(sql, /admin_set_manager/);
  assert.match(sql, /manager_id/);
  assert.match(sql, /kiosk_vacation_requests_audit/);
  assert.match(sql, /rh_directa/);
  assert.doesNotMatch(sql, /register_attendance/);
  assert.match(sql, /FOR SELECT/);
  assert.match(sql, /TO anon, authenticated/);
  assert.match(sql, /kiosk_internal\.admin_code_ok/);
  assert.match(sql, /admin_save_holiday/);
  assert.match(sql, /admin_save_vacation/);
  assert.match(sql, /admin_delete_holiday/);
  assert.match(sql, /admin_delete_vacation/);
  assert.match(sql, /security_invoker = true/);
  assert.match(sql, /kiosk_day_status/);
  assert.doesNotMatch(sql, /FOR\s+INSERT/i);
  assert.doesNotMatch(sql, /FOR\s+UPDATE/i);
  assert.doesNotMatch(sql, /FOR\s+DELETE/i);
  assert.doesNotMatch(sql, /FOR\s+ALL/i);
  assert.doesNotMatch(sql, /GRANT\s+(INSERT|UPDATE|DELETE|ALL)/i);
  assert.doesNotMatch(sql, /GRANT SELECT\s*\([^)]*\bnote\b/i);
  assert.match(read('sql/10_festivos_y_vacaciones.sql'), /No se precargan/);
  assert.equal(/^\s*select\s+cron\.schedule/im.test(sql), false);

  const admin = read('admin-empleados.html');
  const kiosk = read('kiosk-check-in.html');
  const board = read('external-check-in-dashboard.html');
  assert.ok(admin.indexOf('id="gate"') < admin.indexOf('id="app"'));
  assert.ok(admin.indexOf('id="app"') < admin.indexOf('id="diasCard"'));
  assert.match(admin, /Agregar festivo/);
  assert.match(admin, /Cargar ya aprobadas/);
  assert.match(admin, /adminSetManager/);
  assert.match(admin, /Agregar descanso obligatorio de ese año/);
  const portal = read('vacaciones.html');
  assert.match(portal, /vacationPortal/);
  assert.match(portal, /Solicitar/);
  assert.match(portal, /Solicitudes de tu equipo/);
  assert.equal(portal.includes('diasCard'), false);
  assert.equal(portal.includes('adminList'), false);
  assert.match(kiosk, /vacaciones\.html/);
  assert.match(kiosk, /Buscando la ubicación/);
  assert.match(admin, /adminSaveHoliday/);
  assert.match(admin, /adminSaveVacation/);
  assert.equal(kiosk.includes('diasCard'), false);
  assert.equal(kiosk.includes('Agregar festivo'), false);
  assert.equal(kiosk.includes('kiosk_holidays'), false);
  assert.match(board, /listExcusedCalendar/);
  assert.match(board, /summarizePeriod/);
  assert.match(board, /No cuenta como falta/);
  assert.match(read('README-checador.md'), /sql\/10_festivos_y_vacaciones\.sql/);
});

test('Mi espacio conserva el token y el calendario lo manda', async () => {
  Checador.resetClientState();
  const calls = [];
  global.fetch = async (url, options) => {
    calls.push({ url, body: options && options.body ? JSON.parse(options.body) : null });
    if (String(url).endsWith('/rpc/kiosk_login')) {
      return jsonResponse(200, { ok: true, token: 'token-de-ana', id: EMP_A, name: 'Ana', is_checked_in: false });
    }
    if (String(url).endsWith('/rpc/vacation_portal')) {
      return jsonResponse(200, [{ employee_id: EMP_A, name: 'Ana', requests: [], team: [] }]);
    }
    if (String(url).includes('kiosk_holidays?')) return jsonResponse(200, []);
    if (String(url).endsWith('/rpc/kiosk_approved_for_employee')) {
      return jsonResponse(200, [{ employee_id: EMP_A, start_date: '2026-12-21', end_date: '2026-12-22' }]);
    }
    return jsonResponse(500, { message: url });
  };
  await Checador.vacationPortal('2465');
  const calendar = await Checador.listExcusedCalendar(EMP_A, '2026-12-01', '2026-12-31');
  assert.equal(calendar.vacations.length, 1);
  const approved = calls.find(call => String(call.url).endsWith('/rpc/kiosk_approved_for_employee'));
  assert.equal(approved.body.p_token, 'token-de-ana');
  assert.doesNotMatch(read('checador.js'), /normalizePortal\(rows\[0\]\);\n\s*state\.employeePin = clean/);
  assert.match(read('sql/22_cierre_aditivo.sql'), /La sesión expiró/);
});

test('el cierre y la reversa no dejan el PIN en claro ni rompen la foto', () => {
  const close = read('sql/23_cierre_acceso.sql');
  const undo = read('sql/24_cierre_reversa.sql');
  assert.match(close, /^BEGIN;/m);
  assert.match(close, /COMMIT;/);
  assert.match(undo, /^BEGIN;/m);
  assert.match(undo, /storage\.foldername\(storage\.objects\.name\)/);
  assert.doesNotMatch(undo, /foldername\(name\)/);
  assert.match(undo, /kiosk_day_status/);
  assert.match(close, /pin = 'h' \|\| replace/);
  assert.doesNotMatch(close, /SET pin = v_pin/);
  assert.match(close, /to_jsonb\(e\) - ''pin'' - ''pin_hash''/);
  assert.doesNotMatch(read('sql/22_cierre_aditivo.sql'), /guard_note\('pin-origin', v_origin, true/);
});

test('el portal de vacaciones solo habla con el PIN de quien entra', async () => {
  assert.equal(Checador.vacationStatusLabel('pending_manager'), 'Pendiente del manager');
  assert.equal(Checador.vacationStatusLabel('pending_hr'), 'Pendiente de RH');
  assert.equal(Checador.vacationStatusLabel('approved'), 'Aprobada');
  assert.equal(Checador.vacationBlocksOverlap('pending_hr'), true);
  assert.equal(Checador.vacationBlocksOverlap('approved'), true);
  assert.equal(Checador.vacationBlocksOverlap('rejected'), false);
  assert.equal(Checador.vacationBlocksOverlap('cancelled'), false);

  Checador.resetClientState();
  const calls = [];
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    calls.push({ url, body: options && options.body ? JSON.parse(options.body) : null });
    if (url.endsWith('/rpc/kiosk_login')) {
      return jsonResponse(200, [{ id: EMP_A, name: 'Ana', is_checked_in: false }]);
    }
    if (url.endsWith('/rpc/vacation_portal')) {
      return jsonResponse(200, [{
        employee_id: EMP_A,
        name: 'Ana',
        manager_name: null,
        requests: [{ id: 'aaaaaaaa-aaaa-4aaa-8aaa-000000000001', status: 'pending_manager', start_date: '2026-12-21', end_date: '2026-12-23' }],
        team: []
      }]);
    }
    if (url.endsWith('/rpc/vacation_request_create')) {
      return jsonResponse(200, [{ id: 'aaaaaaaa-aaaa-4aaa-8aaa-000000000002', status: 'pending_manager' }]);
    }
    if (url.endsWith('/rpc/vacation_manager_decide')) {
      return jsonResponse(200, [{ id: 'aaaaaaaa-aaaa-4aaa-8aaa-000000000001', status: 'pending_hr' }]);
    }
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: url });
  };

  const session = await Checador.vacationPortal('2465');
  assert.equal(session.name, 'Ana');
  assert.equal(session.requests[0].status, 'pending_manager');
  assert.deepEqual(session.team, []);
  const portalCall = calls.find(call => String(call.url).endsWith('/rpc/vacation_portal'));
  assert.equal(portalCall.body.p_pin, '2465');
  await Checador.vacationRequestCreate('2465', {
    start_date: '2026-12-21',
    end_date: '2026-12-23',
    note: 'puente'
  });
  const createCall = calls.find(call => String(call.url).endsWith('/rpc/vacation_request_create'));
  assert.equal(createCall.body.p_pin, '2465');
  assert.equal(createCall.body.p_note, 'puente');
  assert.equal(createCall.body.p_employee_id, undefined);
  await Checador.vacationManagerDecide('3352', 'aaaaaaaa-aaaa-4aaa-8aaa-000000000001', 'approved', '');
  const decideCall = calls.find(call => String(call.url).endsWith('/rpc/vacation_manager_decide'));
  assert.equal(decideCall.body.p_pin, '3352');
  assert.equal(decideCall.body.p_decision, 'approved');
  await assert.rejects(() => Checador.vacationPortal('12'), /4 dígitos/);
});

test('la ficha pide el codigo de admin y no acepta un correo mal formado', async () => {
  const id = 'aaaaaaaa-aaaa-4aaa-8aaa-000000000009';
  assert.throws(() => Checador.validateEmployeeProfile({ id, nombre: 'Persona Uno', correo: 'sin-arroba' }), /correo/);
  assert.throws(() => Checador.validateEmployeeProfile({
    id, nombre: 'Persona Uno', estatus: 'baja'
  }), /necesita su fecha/);
  const clean = Checador.validateEmployeeProfile({
    id,
    nombre: 'Persona Uno',
    puesto: 'Analista',
    area: 'Planta',
    correo: 'Persona.Uno@Example.com',
    fecha_ingreso: '2020-03-01',
    estatus: 'activo'
  });
  assert.equal(clean.correo, 'persona.uno@example.com');
  assert.equal(clean.fecha_baja, null);

  Checador.resetClientState();
  global.fetch = async (url, options) => {
    const extraFirst = optionalSchemaMiss(url);
    if (extraFirst) return extraFirst;
    const body = options && options.body ? JSON.parse(options.body) : null;
    if (String(url).endsWith('/rpc/admin_save_employee_profile')) {
      assert.equal(body.p_code, 'nfg-rh');
      assert.equal(body.p_correo, 'persona.uno@example.com');
      return jsonResponse(200, { admin_save_employee_profile: { id, nombre: 'Persona Uno', correo: body.p_correo, estatus: 'activo' } });
    }
    return jsonResponse(404, { code: 'PGRST202', message: 'Could not find the function' });
  };
  const saved = await Checador.adminSaveEmployeeProfile('nfg-rh', clean);
  assert.equal(saved.correo, 'persona.uno@example.com');
  await assert.rejects(() => Checador.adminEmployeeProfile('nfg-rh', id), /15_perfil_colaborador/);
  assert.match(read('sql/15_perfil_colaborador.sql'), /columnas_perfil/);
  assert.doesNotMatch(read('sql/15_perfil_colaborador.sql'), /INSERT\s+INTO\s+public\.kiosk_employees/i);
  assert.match(read('admin-empleados.html'), /id="perfilOverlay"/);
  assert.match(read('plantilla-perfil-colaborador.csv'), /^nombre,puesto,area,correo,fecha_ingreso,estatus,fecha_baja,manager,razon_social\n$/);
});

test('sin ubicación no llama a la base en ningún marcaje', async () => {
  Checador.resetClientState();
  let calls = 0;
  global.fetch = async () => {
    calls += 1;
    const extra = optionalSchemaMiss(url);
    if (extra) return extra;
    return jsonResponse(500, { message: 'no debería llamarse' });
  };
  const attempts = [
    { pin: '2465', action: 'checkin', location: null, photoPath: photoFor(EMP_A), photoSha256: PHOTO_SHA },
    { pin: '2465', action: 'checkout', location: { lat: 91, lng: 0 }, photoPath: photoFor(EMP_A), photoSha256: PHOTO_SHA },
    { pin: '2465', action: 'lunch_out' },
    { pin: '2465', action: 'lunch_in', location: { lat: 19.4, lng: null } }
  ];
  for (const attempt of attempts) {
    await assert.rejects(() => Checador.registerAttendance(attempt), (err) => {
      assert.equal(err.code, 'LOCATION_REQUIRED');
      assert.match(err.message, /ubicaci[oó]n/);
      assert.match(err.message, /Reintentar/);
      assert.match(err.message, /No se guardó nada/);
      return true;
    });
  }
  assert.equal(calls, 0);
});

function withNavigator(mock, fn) {
  const desc = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  Object.defineProperty(globalThis, 'navigator', { configurable: true, writable: true, value: mock });
  return Promise.resolve().then(fn).finally(() => {
    if (desc) Object.defineProperty(globalThis, 'navigator', desc);
    else delete globalThis.navigator;
  });
}

test('readLocation distingue permiso denegado, timeout y navegador sin geolocalización', async () => {
  await withNavigator({
    geolocation: {
      getCurrentPosition(success, error) {
        const err = new Error('denied');
        err.code = 1;
        error(err);
      }
    }
  }, async () => {
    let deniedCalls = 0;
    const geo = globalThis.navigator.geolocation;
    const original = geo.getCurrentPosition;
    geo.getCurrentPosition = function (success, error) {
      deniedCalls += 1;
      return original(success, error);
    };
    const denied = await Checador.readLocation();
    assert.equal(denied.ok, false);
    assert.equal(denied.reason, 'denied');
    assert.equal(denied.location, null);
    assert.match(denied.message, /permiso de ubicación/);
    assert.match(denied.message, /permite la ubicación/);
    assert.match(denied.message, /Reintentar/);
    assert.match(denied.message, /No se guardó nada/);
    assert.equal(deniedCalls, 1);
  });

  await withNavigator({
    geolocation: {
      getCurrentPosition(success, error) {
        const err = new Error('timeout');
        err.code = 3;
        error(err);
      }
    }
  }, async () => {
    let timeoutCalls = 0;
    const geo = globalThis.navigator.geolocation;
    const original = geo.getCurrentPosition;
    geo.getCurrentPosition = function (success, error) {
      timeoutCalls += 1;
      return original(success, error);
    };
    const timed = await Checador.readLocation({ highTimeoutMs: 25, lowTimeoutMs: 25 });
    assert.equal(timed.ok, false);
    assert.equal(timed.reason, 'timeout');
    assert.match(timed.message, /tardó demasiado/);
    assert.match(timed.message, /GPS/);
    assert.match(timed.message, /Reintentar/);
    assert.equal(timeoutCalls, 2);
  });

  let coarseCalls = 0;
  await withNavigator({
    geolocation: {
      getCurrentPosition(success, error, options) {
        coarseCalls += 1;
        if (options.enableHighAccuracy) {
          const err = new Error('timeout');
          err.code = 3;
          error(err);
          return;
        }
        success({ coords: { latitude: '19.43', longitude: '-99.13', accuracy: '30' } });
      }
    }
  }, async () => {
    const coarse = await Checador.readLocation({ highTimeoutMs: 25, lowTimeoutMs: 25 });
    assert.equal(coarse.ok, true);
    assert.deepEqual(coarse.location, { lat: 19.43, lng: -99.13, accuracy: 30 });
    assert.equal(coarseCalls, 2);
  });

  await withNavigator({
    geolocation: {
      getCurrentPosition(success, error) {
        const err = new Error('unavailable');
        err.code = 2;
        error(err);
      }
    }
  }, async () => {
    const unavailable = await Checador.readLocation({ highTimeoutMs: 25, lowTimeoutMs: 25 });
    assert.equal(unavailable.reason, 'unavailable');
    assert.match(unavailable.message, /Activa la ubicación o el GPS/);
  });

  await withNavigator({
    geolocation: {
      getCurrentPosition() {}
    }
  }, async () => {
    const stalled = await Checador.readLocation({ highTimeoutMs: 20, lowTimeoutMs: 20 });
    assert.equal(stalled.reason, 'timeout');
    assert.match(stalled.message, /No se guardó nada/);
  });

  await withNavigator({}, async () => {
    const missing = await Checador.readLocation();
    assert.equal(missing.reason, 'unsupported');
    assert.match(missing.message, /Chrome o Safari/);
    assert.match(missing.message, /No se guardó nada/);
  });

  await withNavigator({
    geolocation: {
      getCurrentPosition(success) {
        success({ coords: { latitude: 120, longitude: 10, accuracy: 4 } });
      }
    }
  }, async () => {
    const invalid = await Checador.readLocation({ highTimeoutMs: 25, lowTimeoutMs: 25 });
    assert.equal(invalid.ok, false);
    assert.equal(invalid.reason, 'invalid');
    assert.match(invalid.message, /No llegó una ubicación válida/);
  });
});

test('el SQL 9 exige ubicación en checadas nuevas y no toca el historial', () => {
  const sql = read('sql/09_ubicacion_obligatoria.sql');
  assert.match(sql, /BEFORE INSERT OR UPDATE/);
  assert.match(sql, /kiosk_attendance_require_location/);
  assert.match(sql, /OLD\.lat IS NOT NULL/);
  assert.match(sql, /v_ok IS NOT TRUE/);
  assert.match(sql, /No se registró la asistencia/);
  assert.match(sql, /NO se ejecutó contra la base/);
  const code = stripSqlComments(sql);
  assert.doesNotMatch(code, /SET NOT NULL/i);
  assert.doesNotMatch(code, /UPDATE\s+public\.kiosk_attendance/i);
  assert.doesNotMatch(code, /DELETE\s+FROM\s+public\.kiosk_attendance/i);
  assert.equal(ownsStorageTable(sql), false);
  assert.match(read('README-checador.md'), /09_ubicacion_obligatoria\.sql/);
  assert.match(read('kiosk-check-in.html'), /Buscando la ubicación/);
});

test('el JS del checador se pide con la huella del archivo', () => {
  const crypto = require('node:crypto');
  const hash = crypto.createHash('sha256').update(read('checador.js')).digest('hex').slice(0, 12);
  const pages = [
    'kiosk-check-in.html',
    'admin-empleados.html',
    'vacaciones.html',
    'external-check-in-dashboard.html'
  ];
  const tag = '<script src="checador.js?v=' + hash + '"></script>';
  pages.forEach(file => {
    const html = read(file);
    assert.equal(html.includes(tag), true, file + ' tiene que cargar ' + tag);
    assert.equal((html.match(/<script src="checador\.js/g) || []).length, 1, file);
  });
});

test('oficina y remoto usan el centro y el radio de Caleta 520', () => {
  const office = Checador.OFFICE_SITE_DEFAULT;
  assert.equal(office.lat, 19.40095);
  assert.equal(office.lng, -99.14935);
  assert.equal(office.radius_m, 100);
  assert.equal(Checador.workplaceLabel({ lat: 19.40095, lng: -99.14935 }), 'Oficina');
  assert.equal(Checador.workplaceLabel({ lat: 19.41, lng: -99.16 }), 'Remoto');
  assert.equal(Checador.workplaceLabel({}), 'Sin ubicación');
  const cerca = Checador.haversineMeters(19.40095, -99.14935, 19.4014, -99.14935);
  assert.equal(cerca < 100, true);
});

test('el historial arma un renglón por día con comida y estado', () => {
  const days = Checador.buildDayHistory({
    people: [{ id: EMP_A, name: 'ANA EJEMPLO NORTE', area: 'Operaciones', hora_entrada: '09:00', estatus: 'activo' }],
    punches: [
      { employee_id: EMP_A, action: 'checkin', timestamp: '2026-12-01T15:20:00.000Z', lat: 19.40095, lng: -99.14935 },
      { employee_id: EMP_A, action: 'lunch_out', timestamp: '2026-12-01T20:00:00.000Z', lat: 19.40095, lng: -99.14935 },
      { employee_id: EMP_A, action: 'lunch_in', timestamp: '2026-12-01T21:00:00.000Z', lat: 19.41, lng: -99.16 },
      { employee_id: EMP_A, action: 'checkout', timestamp: '2026-12-01T23:30:00.000Z', lat: 19.40095, lng: -99.14935 }
    ],
    holidays: [],
    vacations: [],
    fromYmd: '2026-12-01',
    toYmd: '2026-12-01',
    todayYmd: '2026-12-15'
  });
  assert.equal(days.length, 1);
  assert.equal(days[0].status, 'Retardo');
  assert.equal(days[0].workplace_in, 'Oficina');
  assert.equal(!!days[0].lunch_out, true);
  assert.equal(!!days[0].hours, true);
  assert.equal(Checador.mapsUrl(days[0].checkin.lat, days[0].checkin.lng), 'https://www.google.com/maps?q=19.40095%2C-99.14935');
  assert.equal(Checador.mapsUrl(days[0].lunch_in.lat, days[0].lunch_in.lng), 'https://www.google.com/maps?q=19.41%2C-99.16');
  assert.equal(Checador.mapsUrl(null, null), null);
  const admin = read('admin-empleados.html');
  assert.match(admin, /function mapLink/);
  assert.match(admin, /Checador\.mapsUrl/);
  assert.match(admin, /punchLine\(day\.checkin\)/);
  assert.match(admin, /punchLine\(day\.lunch_out\)/);
  assert.match(admin, /punchLine\(day\.checkout\)/);
  assert.match(admin, /personRow\(row, null, hour, last\)/);
  assert.match(admin, /personRow\(row, null, ''\)/);
  assert.match(admin, /text: 'Salió'/);
  assert.match(admin, /Día personal/);
  assert.doesNotMatch(admin, /text: 'Sin entrada'/);
  assert.doesNotMatch(admin, /text: 'Salió a comer'/);
  assert.match(admin, /checador\.css\?v=/);
  const tablero = read('external-check-in-dashboard.html');
  assert.match(tablero, /Checador\.mapsUrl\(rec\.inRec\.lat, rec\.inRec\.lng\)/);
  assert.match(tablero, /mapAnchor\('Ubicación entrada'/);
  assert.match(tablero, /target="_blank"/);
});

test('la nómina de ejemplo no usa personas reales y respeta la baja', () => {
  const Nomina = require('./nomina.js');
  const sample = Nomina.samplePayrollData();
  const report = Nomina.buildPayrollReport(sample);
  const names = report.sheets.flatMap(sheet => sheet.rows.map(row => row.nombre));
  assert.equal(names.includes('HUGO BAJA QUINCENA'), true);
  assert.equal(names.includes('IRIS BAJA ANTERIOR'), false);
  const hugo = report.sheets.flatMap(sheet => sheet.rows).find(row => row.nombre === 'HUGO BAJA QUINCENA');
  assert.equal(hugo.baja_dias, 5);
  assert.equal(hugo.codes[9], 'F');
  assert.equal(hugo.codes[10], '');
  const bytes = Nomina.buildXlsx(report);
  assert.equal(bytes[0], 0x50);
  assert.equal(bytes[1], 0x4b);
  const xml = Buffer.from(bytes).toString('utf8');
  assert.match(xml, /COUNTIF/);
  assert.match(xml, /1RA QUINCENA DICIEMBRE 2026/);
  assert.match(xml, /ECOHABITAD/);
  assert.doesNotMatch(xml, /LEON ALBARRAN/);
});

test('los SQL 17, 18 y 19 no se ejecutaron solos y no borran historial', () => {
  const oficina = read('sql/17_oficina_remoto.sql');
  const razon = read('sql/18_razon_social.sql');
  const baja = read('sql/19_baja_sin_borrar.sql');
  assert.match(oficina, /NO se ejecutó contra la base/);
  assert.match(oficina, /kiosk_attendance_labeled/);
  assert.match(oficina, /19\.40095/);
  assert.match(razon, /razon_social/);
  assert.match(razon, /Sin razón social/);
  assert.match(razon, /No guarda sueldo/);
  assert.match(baja, /kiosk_employees_recordatorio/);
  assert.match(baja, /admin_reactivar_empleado/);
  assert.match(baja, /security_invoker = false/);
  assert.doesNotMatch(baja, /kiosk_employees_activos[\s\S]*security_invoker = true/);
  assert.match(baja, /ninguna persona activa lo tiene/);
  assert.match(baja, /coalesce\(e\.estatus, 'activo'\) = 'activo' THEN 0 ELSE 1 END/);
  assert.doesNotMatch(baja, /DELETE FROM public\.kiosk_employees/i);
  assert.doesNotMatch(baja, /DELETE FROM public\.kiosk_attendance/i);
  assert.match(read('README-checador.md'), /19_baja_sin_borrar\.sql/);
  const salto = read('sql/20_rh_aprueba_sin_manager.sql');
  assert.match(salto, /NO se ejecutó contra la base/);
  assert.match(salto, /hr_skip_manager/);
  assert.match(salto, /pending_manager/);
  assert.match(salto, /pending_hr/);
  assert.match(salto, /manager_externo_id/);
  assert.match(salto, /Aprobado por RH en nombre de/);
  assert.match(salto, /Este manager no entra al checador/);
  assert.match(salto, /kiosk_avisos_manager_externo/);
  assert.match(salto, /RH ya decidió esta solicitud/);
  assert.match(salto, /Esta solicitud ya no está pendiente del manager/);
  assert.match(salto, /AND r.status = v_status/);
  assert.match(salto, /admin_decide_vacation\(text,uuid,text,text\)/);
  assert.doesNotMatch(salto, /DELETE FROM public\.kiosk_vacation_requests/i);
  assert.match(read('admin-empleados.html'), /Aprobar directo/);
  assert.match(read('vacaciones.html'), /llega directo a RH/);
  assert.match(read('README-checador.md'), /20_rh_aprueba_sin_manager\.sql/);
  assert.match(read('admin-empleados.html'), /Dar de baja/);
  assert.match(read('admin-empleados.html'), /Mostrar inactivos/);
});

test('la baja nueva pide fecha y un motivo de la lista', () => {
  assert.equal(Checador.normalizeMotivoBaja('Renuncia voluntaria'), 'Renuncia voluntaria');
  assert.equal(Checador.normalizeMotivoBaja('Desvinculación'), 'Desvinculación');
  assert.equal(Checador.normalizeMotivoBaja('Finalización de periodo de prueba'), 'Finalización de periodo de prueba');
  assert.equal(Checador.normalizeMotivoBaja('Otro: cambio de ciudad'), 'Otro: cambio de ciudad');
  assert.throws(() => Checador.normalizeMotivoBaja(''), /Elige el motivo/);
  assert.throws(() => Checador.normalizeMotivoBaja('Otro'), /Escribe el motivo/);
  assert.throws(() => Checador.normalizeMotivoBaja('Motivo libre'), /tiene que ser/);
  const html = read('admin-empleados.html');
  assert.match(html, /Renuncia voluntaria/);
  assert.match(html, /Desvinculación/);
  assert.match(html, /Finalización de periodo de prueba/);
  assert.match(html, /bajaMotivoOtro/);
  assert.match(html, /Elige la fecha de baja/);
  const sql = read('sql/21_motivo_baja_obligatorio.sql');
  assert.match(sql, /NO se ejecutó contra la base/);
  assert.match(sql, /admin_dar_de_baja\(text,uuid,date,text\)/);
  assert.match(sql, /Elige el motivo de la baja/);
  assert.match(sql, /No cambia bajas que ya existen/);
  assert.doesNotMatch(sql, /CREATE OR REPLACE FUNCTION public\.admin_reactivar_empleado/);
  assert.doesNotMatch(sql, /ADD CONSTRAINT/);
  assert.match(read('README-checador.md'), /21_motivo_baja_obligatorio\.sql/);
});

test('para revisar marca checadas raras sin bloquear', () => {
  const office = { lat: 19.40095, lng: -99.14935, workplace: 'Oficina' };
  const rows = [
    { id: '1', employee_id: EMP_A, employee_name: 'Persona Uno', action: 'checkin', timestamp: '2026-12-01T15:00:00Z', ...office, accuracy: 12 },
    { id: '2', employee_id: EMP_A, employee_name: 'Persona Uno', action: 'checkout', timestamp: '2026-12-01T23:00:00Z', lat: 19.40095, lng: -99.14935, accuracy: 350, workplace: 'Oficina' },
    { id: '3', employee_id: EMP_B, employee_name: 'Persona Dos', action: 'checkin', timestamp: '2026-12-02T15:00:00Z', lat: 19.43, lng: -99.13, accuracy: 1800, workplace: 'Remoto' },
    { id: '4', employee_id: EMP_B, employee_name: 'Persona Dos', action: 'checkout', timestamp: '2026-12-02T15:10:00Z', lat: 20.67, lng: -103.35, accuracy: 20, workplace: 'Remoto' }
  ];
  for (let i = 0; i < 4; i++) {
    rows.push({
      id: 'r' + i,
      employee_id: EMP_A,
      action: 'checkin',
      timestamp: '2026-12-0' + (i + 3) + 'T15:00:00Z',
      lat: 19.41,
      lng: -99.16,
      accuracy: 15,
      workplace: 'Remoto'
    });
  }
  for (let i = 0; i < 4; i++) {
    rows.push({
      id: 'o' + i,
      employee_id: EMP_B,
      action: 'checkin',
      timestamp: '2026-12-1' + i + 'T15:00:00Z',
      lat: 19.40095,
      lng: -99.14935,
      accuracy: 12,
      workplace: 'Oficina'
    });
  }
  const flagged = Checador.flagAttendanceForReview(rows);
  const reasons = flagged.map(item => item.reason + ' · ' + item.count + ' · ' + item.row.id).join('\n');
  assert.match(reasons, /precisión de la ubicación es amplia\. · 1 · 2/);
  assert.match(reasons, /muy amplia\. · 1 · 3/);
  assert.match(reasons, /no es compatible con el tiempo transcurrido\. · 1 · 4/);
  assert.match(reasons, /misma coordenada se repitió varias veces en el periodo\. · 4 · r3/);
  assert.equal(flagged.some(item => item.row.id === '1' || String(item.row.id).startsWith('o')), false);
  assert.equal(flagged.length, 4);
  assert.match(read('admin-empleados.html'), /Para revisar/);
  assert.match(read('admin-empleados.html'), /flagAttendanceForReview/);
  assert.equal(Checador.REVIEW_RULES.lookbackDays, 7);
  assert.equal(Checador.REVIEW_RULES.officeAccuracyM, 300);
  assert.equal(Checador.REVIEW_RULES.repeatCount, 4);
});

test('quien está trabajando se clasifica con el último marcaje ubicado', () => {
  const office = { lat: 19.40095, lng: -99.14935 };
  const remote = { lat: 19.4326, lng: -99.1332 };
  assert.equal(Checador.workplaceForDay([
    { action: 'checkin', timestamp: '2026-12-30T15:00:00Z', ...office },
    { action: 'lunch_out', timestamp: '2026-12-30T19:00:00Z' }
  ]), 'Oficina');
  assert.equal(Checador.workplaceForDay([
    { action: 'checkin', timestamp: '2026-12-30T15:00:00Z', ...office },
    { action: 'lunch_in', timestamp: '2026-12-30T20:00:00Z', ...remote }
  ]), 'Remoto');
  assert.equal(Checador.workplaceForDay([
    { action: 'checkin', timestamp: '2026-12-30T15:00:00Z' }
  ]), 'Sin ubicación');
  assert.match(read('admin-empleados.html'), /Trabajando · /);
  assert.match(read('admin-empleados.html'), /Sin ubicación/);
  assert.match(read('admin-empleados.html'), /workplaceForDay/);
});
