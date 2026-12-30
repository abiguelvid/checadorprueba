/* Checador Nanofactor
   Cliente compartido del tablero, el kiosko y la admin.
   Habla con Supabase por la anon key. El código de RH no va en este archivo. */
(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  root.Checador = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  const SUPABASE_URL = 'https://pjicnaamvuluommctphb.supabase.co';
  const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InBqaWNuYWFtdnVsdW9tbWN0cGhiIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzI0ODUwMjcsImV4cCI6MjA4ODA2MTAyN30.RevJFA0u6Ts4la2vyjgaTgtvqFWeqJTo0zrCg8wOCOY';
  const DUPLICATE_WINDOW_MS = 60 * 1000;
  const PHOTO_BUCKET = 'attendance-photos';
  const PHOTO_MAX_WIDTH = 640;
  const PHOTO_JPEG_QUALITY = 0.72;
  const PHOTO_MAX_BYTES = 500 * 1024;
  const SIGNED_URL_SECONDS = 60;
  /* Texto del aviso. Edítalo aquí si cambia el aviso de privacidad
     y sube AVISO_FOTO_VERSION para que el kiosco lo vuelva a mostrar. */
  const AVISO_FOTO_VERSION = '1';
  const AVISO_FOTO = 'La foto se toma solo para validar la asistencia, conforme al aviso de privacidad de Nanofactor. No se usa para reconocimiento facial.';
  const PHOTO_PATH_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9]{4}-[0-9]{2}-[0-9]{2}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$/;
  /* Mismos valores que sql/17_oficina_remoto.sql. Si la tabla ya existe,
     loadOfficeSite() pisa esto con el renglón de la base. */
  const OFFICE_SITE_DEFAULT = {
    name: 'Oficina',
    address: 'Caleta 520, Narvarte, CDMX',
    lat: 19.40095,
    lng: -99.14935,
    radius_m: 100
  };
  const RAZONES_SOCIALES = [
    'ECOHABITAD',
    'NANOSCIENCE SYSTEM',
    'FERLOGUER ASIMILADOS',
    'FERLOGUER SYS',
    'URBAN BOTANICS',
    'NANOFACTOR GLOBAL ASIMILADOS',
    'NANOFACTOR GLOBAL SYS'
  ];

  const state = {
    adminMode: null,
    verifyMode: null,
    registerMode: null,
    adminCode: '',
    employeePin: '',
    officeSite: null,
    labeledAttendance: null
  };

  function resetClientState() {
    state.adminMode = null;
    state.verifyMode = null;
    state.registerMode = null;
    state.officeSite = null;
    state.labeledAttendance = null;
    state.adminCode = '';
    state.employeePin = '';
    state.employeePinRaw = '';
    state.employeeToken = '';
  }

  function normalizeName(name) {
    return String(name ?? '').replace(/\s+/g, ' ').trim();
  }

  function isValidPin(pin) {
    return /^[0-9]{4}$/.test(String(pin ?? '').trim());
  }

  function padPin(pin) {
    const digits = String(pin ?? '').replace(/\D/g, '');
    if (!digits) return '';
    return digits.padStart(4, '0').slice(-4);
  }

  function generateUniquePin(existingPins, rng) {
    const random = typeof rng === 'function' ? rng : Math.random;
    const used = new Set();
    for (const pin of existingPins || []) {
      const padded = padPin(pin);
      if (padded) used.add(padded);
    }
    if (used.size >= 9000) {
      throw new Error('No quedan PIN de 4 dígitos disponibles');
    }
    for (let i = 0; i < 2000; i++) {
      const pin = String(1000 + Math.floor(random() * 9000));
      if (!used.has(pin)) return pin;
    }
    for (let n = 1000; n <= 9999; n++) {
      const pin = String(n);
      if (!used.has(pin)) return pin;
    }
    throw new Error('No quedan PIN de 4 dígitos disponibles');
  }

  function asCoord(value) {
    if (value == null || value === '') return null;
    const n = Number(value);
    return Number.isFinite(n) ? n : null;
  }

  function mapsUrl(lat, lng) {
    const la = asCoord(lat);
    const ln = asCoord(lng);
    if (la == null || ln == null) return null;
    if (la < -90 || la > 90 || ln < -180 || ln > 180) return null;
    return 'https://www.google.com/maps?q=' + encodeURIComponent(la + ',' + ln);
  }

  function readCoords(row) {
    if (!row) return null;
    const lat = asCoord(row.lat != null ? row.lat : row.latitude);
    const lng = asCoord(row.lng != null ? row.lng : row.longitude);
    if (lat == null || lng == null) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    const accuracy = row.accuracy == null || row.accuracy === '' ? null : Number(row.accuracy);
    return {
      lat,
      lng,
      accuracy: Number.isFinite(accuracy) ? accuracy : null
    };
  }

  function sanitizeLocation(location) {
    return readCoords(location);
  }

  function officeSite() {
    return state.officeSite || OFFICE_SITE_DEFAULT;
  }

  function haversineMeters(lat1, lng1, lat2, lng2) {
    const aLat = asCoord(lat1);
    const aLng = asCoord(lng1);
    const bLat = asCoord(lat2);
    const bLng = asCoord(lng2);
    if (aLat == null || aLng == null || bLat == null || bLng == null) return null;
    const toRad = Math.PI / 180;
    const dLat = (bLat - aLat) * toRad;
    const dLng = (bLng - aLng) * toRad;
    const h = Math.sin(dLat / 2) * Math.sin(dLat / 2)
      + Math.cos(aLat * toRad) * Math.cos(bLat * toRad)
      * Math.sin(dLng / 2) * Math.sin(dLng / 2);
    return 6371000 * 2 * Math.asin(Math.min(1, Math.sqrt(h)));
  }

  function workplaceLabel(row, site) {
    if (row && (row.workplace === 'Oficina' || row.workplace === 'Remoto' || row.workplace === 'Sin ubicación')) {
      return row.workplace;
    }
    const coords = readCoords(row);
    if (!coords) return 'Sin ubicación';
    const office = site || officeSite();
    const dist = haversineMeters(coords.lat, coords.lng, office.lat, office.lng);
    if (dist == null) return 'Sin ubicación';
    return dist <= Number(office.radius_m) ? 'Oficina' : 'Remoto';
  }

  function workplaceClass(label) {
    if (label === 'Oficina') return 'ok';
    if (label === 'Remoto') return 'vac';
    return 'hol';
  }

  /* Umbrales de «Para revisar». Solo avisan; no bloquean la checada. */
  const REVIEW_RULES = {
    lookbackDays: 7,
    maxDays: 30,
    officeAccuracyM: 300,
    veryPoorAccuracyM: 1000,
    repeatCount: 4,
    repeatIgnoreMs: 60000,
    jumpKm: 1,
    jumpKmh: 120
  };

  function reviewAccuracy(row) {
    if (row == null || row.accuracy == null || row.accuracy === '') return null;
    const value = Number(row.accuracy);
    return Number.isFinite(value) ? value : null;
  }

  function flagAttendanceForReview(rows, rules) {
    const cfg = Object.assign({}, REVIEW_RULES, rules || {});
    const list = (rows || []).slice().sort(function (a, b) {
      return String(a && a.timestamp || '').localeCompare(String(b && b.timestamp || ''));
    });
    const repeatCount = {};
    const lastSameCoord = {};
    list.forEach(function (row) {
      const coords = readCoords(row);
      if (!coords || !row.employee_id) return;
      const key = row.employee_id + '|' + coords.lat + '|' + coords.lng;
      const at = new Date(row.timestamp).getTime();
      const prev = lastSameCoord[key];
      if (prev != null && Number.isFinite(at) && at - prev <= cfg.repeatIgnoreMs) return;
      repeatCount[key] = (repeatCount[key] || 0) + 1;
      if (Number.isFinite(at)) lastSameCoord[key] = at;
    });

    const previous = {};
    const flagged = new Map();
    list.forEach(function (row) {
      const reasons = [];
      const coords = readCoords(row);
      const accuracy = reviewAccuracy(row);
      const place = workplaceLabel(row);
      if (!coords || accuracy == null || accuracy === 0) {
        reasons.push('La ubicación llegó sin una precisión usable.');
      } else {
        if (place === 'Oficina' && accuracy > cfg.officeAccuracyM) {
          reasons.push('La checada quedó como Oficina, pero la precisión de la ubicación es amplia.');
        }
        if (accuracy > cfg.veryPoorAccuracyM) {
          reasons.push('La precisión de la ubicación es muy amplia.');
        }
      }
      if (coords && row.employee_id && place !== 'Oficina') {
        const key = row.employee_id + '|' + coords.lat + '|' + coords.lng;
        if ((repeatCount[key] || 0) >= cfg.repeatCount) {
          reasons.push('Esta misma coordenada se repitió varias veces en el periodo.');
        }
      }
      const prev = row.employee_id ? previous[row.employee_id] : null;
      if (coords && prev && readCoords(prev)) {
        const prevCoords = readCoords(prev);
        const meters = haversineMeters(prevCoords.lat, prevCoords.lng, coords.lat, coords.lng);
        const prevAcc = reviewAccuracy(prev) || 0;
        const thisAcc = accuracy || 0;
        const effective = meters == null ? null : Math.max(0, meters - prevAcc - thisAcc);
        const dt = new Date(row.timestamp).getTime() - new Date(prev.timestamp).getTime();
        if (effective != null && effective > cfg.jumpKm * 1000 && dt > 0) {
          const kmh = (effective / 1000) / (dt / 3600000);
          if (kmh > cfg.jumpKmh) {
            reasons.push('El desplazamiento respecto de la checada anterior no es compatible con el tiempo transcurrido.');
          }
        }
      }
      if (row.employee_id && coords) previous[row.employee_id] = row;
      reasons.forEach(function (reason) {
        const groupKey = String(row.employee_id || row.employee_name || '') + '|' + reason;
        const current = flagged.get(groupKey);
        if (!current) {
          flagged.set(groupKey, {
            employee_id: row.employee_id,
            employee_name: row.employee_name,
            reason: reason,
            count: 1,
            row: row
          });
        } else {
          current.count += 1;
          current.row = row;
        }
      });
    });
    return Array.from(flagged.values());
  }

  function workplaceForDay(punches) {
    const rows = (punches || []).slice().sort(function (a, b) {
      return String(a && a.timestamp || '').localeCompare(String(b && b.timestamp || ''));
    });
    for (let i = rows.length - 1; i >= 0; i--) {
      if (readCoords(rows[i])) return workplaceLabel(rows[i]);
    }
    const entrada = rows.find(function (row) { return row && row.action === 'checkin'; });
    if (entrada) return workplaceLabel(entrada);
    return 'Sin ubicación';
  }

  async function loadOfficeSite() {
    if (state.officeSite) return state.officeSite;
    try {
      const viaRpc = await rpc('kiosk_office_site_read', {});
      const row = viaRpc && viaRpc[0];
      if (row && asCoord(row.lat) != null && asCoord(row.lng) != null && Number(row.radius_m) > 0) {
        state.officeSite = {
          name: row.name || OFFICE_SITE_DEFAULT.name,
          address: row.address || OFFICE_SITE_DEFAULT.address,
          lat: Number(row.lat),
          lng: Number(row.lng),
          radius_m: Number(row.radius_m)
        };
        return state.officeSite;
      }
    } catch (err) {
      if (!isMissingFunction(err)) { /* sigue con la lectura directa si todavía existe */ }
    }
    try {
      const rows = await request('kiosk_office_site?select=name,address,lat,lng,radius_m&id=eq.1&limit=1');
      const row = rows && rows[0];
      if (row && asCoord(row.lat) != null && asCoord(row.lng) != null && Number(row.radius_m) > 0) {
        state.officeSite = {
          name: row.name || OFFICE_SITE_DEFAULT.name,
          address: row.address || OFFICE_SITE_DEFAULT.address,
          lat: Number(row.lat),
          lng: Number(row.lng),
          radius_m: Number(row.radius_m)
        };
        return state.officeSite;
      }
    } catch (_) { /* todavía no corre el SQL 17 */ }
    state.officeSite = OFFICE_SITE_DEFAULT;
    return state.officeSite;
  }

  function attendanceSource() {
    return state.labeledAttendance === false ? 'kiosk_attendance' : 'kiosk_attendance_labeled';
  }

  function stampWorkplace(rows) {
    return (rows || []).map(function (row) {
      const copy = Object.assign({}, row);
      copy.workplace = workplaceLabel(copy);
      return copy;
    });
  }

  function escapeAttr(value) {
    return String(value)
      .replace(/&/g, '&amp;')
      .replace(/"/g, '&quot;')
      .replace(/</g, '&lt;');
  }

  function errText(err) {
    if (!err) return '';
    return [err.code, err.status, err.message, err.details].filter(Boolean).join(' ');
  }

  function isMissingFunction(err) {
    const blob = errText(err);
    return err.status === 404
      || err.code === 'PGRST202'
      || err.code === '42883'
      || /PGRST202/.test(blob)
      || /Could not find the function/i.test(blob)
      || /function .+ does not exist/i.test(blob);
  }

  function isMissingLocationColumn(err) {
    const blob = errText(err);
    const missing = err.code === 'PGRST204'
      || err.code === '42703'
      || /PGRST204/.test(blob)
      || /42703/.test(blob)
      || /schema cache/i.test(blob)
      || /does not exist/i.test(blob);
    return missing && /\b(lat|lng|accuracy)\b/i.test(blob);
  }

  function isMissingNamedColumn(err, column) {
    const blob = errText(err);
    const missing = err.code === 'PGRST204'
      || err.code === '42703'
      || /PGRST204/.test(blob)
      || /42703/.test(blob)
      || /schema cache/i.test(blob)
      || /does not exist/i.test(blob);
    return missing && new RegExp('\\b' + column + '\\b', 'i').test(blob);
  }

  function isMissingPhotoColumn(err) {
    return isMissingNamedColumn(err, 'photo_path');
  }

  function isMissingPhotoHashColumn(err) {
    return isMissingNamedColumn(err, 'photo_sha256');
  }

  function photoColumnError() {
    return new Error('Falta la columna de la foto. Corre sql/04_foto_kiosk_attendance.sql en Supabase. No se registró la asistencia.');
  }

  function photoHashColumnError() {
    return new Error('Falta la columna de la huella. Corre sql/06_bitacora_auditoria.sql en Supabase. No se registró la asistencia.');
  }

  function throwIfPhotoSchema(err) {
    if (isMissingPhotoHashColumn(err)) throw photoHashColumnError();
    if (isMissingPhotoColumn(err)) throw photoColumnError();
  }

  function isAdminAuthError(err) {
    const blob = errText(err);
    return err.code === '28000' || /C[oó]digo de acceso incorrecto/.test(blob);
  }

  function isPinForbidden(err) {
    const blob = errText(err);
    return err.code === '42501' && /pin/i.test(blob)
      || /permission denied for column pin/i.test(blob);
  }

  function assertId(id) {
    if (!/^[0-9a-fA-F-]{8,40}$/.test(String(id || ''))) {
      throw new Error('Identificador inválido');
    }
  }

  function isPhotoPath(value) {
    return PHOTO_PATH_RE.test(String(value || ''));
  }

  function isPhotoSha256(value) {
    return /^[0-9a-f]{64}$/.test(String(value || ''));
  }

  async function sha256Hex(data) {
    let buffer;
    if (data instanceof ArrayBuffer) buffer = data;
    else if (ArrayBuffer.isView(data)) {
      buffer = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
    } else if (data && typeof data.arrayBuffer === 'function') {
      buffer = await data.arrayBuffer();
    } else {
      throw new Error('No se pudo calcular la huella de la foto. No se registró la asistencia.');
    }
    if (!crypto || !crypto.subtle || typeof crypto.subtle.digest !== 'function') {
      throw new Error('Este navegador no puede calcular la huella de la foto. No se registró la asistencia.');
    }
    const digest = await crypto.subtle.digest('SHA-256', buffer);
    return Array.from(new Uint8Array(digest), function (b) {
      return b.toString(16).padStart(2, '0');
    }).join('');
  }

  function auditActionLabel(action) {
    if (action === 'INSERT') return 'Alta';
    if (action === 'UPDATE') return 'Cambio';
    if (action === 'DELETE') return 'Baja';
    if (action === 'BASELINE') return 'Registro inicial';
    return action || '—';
  }

  function auditActorLabel(row) {
    const src = row || {};
    const role = src.actor_role || src.db_role || 'desconocido';
    if (src.actor_uid) return role + ' · ' + src.actor_uid;
    if (src.db_role && src.db_role !== role) return role + ' · ' + src.db_role;
    return role;
  }

  function auditChangedKeys(oldRow, newRow) {
    const prev = oldRow && typeof oldRow === 'object' ? oldRow : {};
    const next = newRow && typeof newRow === 'object' ? newRow : {};
    const keys = {};
    Object.keys(prev).forEach(function (key) { keys[key] = true; });
    Object.keys(next).forEach(function (key) { keys[key] = true; });
    return Object.keys(keys).filter(function (key) {
      return JSON.stringify(prev[key]) !== JSON.stringify(next[key]);
    }).sort();
  }

  function newFileId() {
    const cryptoObj = typeof crypto !== 'undefined' ? crypto : null;
    if (cryptoObj && typeof cryptoObj.randomUUID === 'function') {
      return String(cryptoObj.randomUUID()).toLowerCase();
    }
    const bytes = new Uint8Array(16);
    if (cryptoObj && typeof cryptoObj.getRandomValues === 'function') cryptoObj.getRandomValues(bytes);
    else {
      for (let i = 0; i < bytes.length; i++) bytes[i] = Math.floor(Math.random() * 256);
    }
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    const hex = Array.from(bytes, function (b) { return b.toString(16).padStart(2, '0'); }).join('');
    return hex.slice(0, 8) + '-' + hex.slice(8, 12) + '-' + hex.slice(12, 16) + '-' + hex.slice(16, 20) + '-' + hex.slice(20);
  }

  function attendancePhotoPath(employeeId, now) {
    const id = String(employeeId || '').toLowerCase();
    assertId(id);
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(id)) {
      throw new Error('Identificador inválido');
    }
    const ymd = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'America/Mexico_City',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit'
    }).format(now instanceof Date ? now : new Date());
    const path = id + '/' + ymd + '/' + newFileId() + '.jpg';
    if (!isPhotoPath(path)) throw new Error('No se pudo armar la ruta de la foto. No se registró la asistencia.');
    return path;
  }

  function fitPhotoSize(width, height, maxWidth) {
    const max = Number(maxWidth) > 0 ? Number(maxWidth) : PHOTO_MAX_WIDTH;
    const w = Number(width);
    const h = Number(height);
    if (!Number.isFinite(w) || !Number.isFinite(h) || w <= 0 || h <= 0) {
      throw new Error('La cámara no entregó imagen. No se registró la asistencia.');
    }
    if (w <= max) return { width: Math.round(w), height: Math.round(h) };
    return { width: max, height: Math.max(1, Math.round(h * (max / w))) };
  }

  function locationMessage(reason) {
    if (reason === 'denied') {
      return 'El navegador bloqueó el permiso de ubicación. En la barra de direcciones, permite la ubicación para este sitio y pulsa Reintentar. No se guardó nada.';
    }
    if (reason === 'timeout') {
      return 'La ubicación tardó demasiado. Activa el GPS del aparato, acércate a una ventana o sal un momento al aire libre y pulsa Reintentar. No se guardó nada.';
    }
    if (reason === 'unsupported') {
      return 'Este navegador no puede compartir la ubicación. Ábrelo en Chrome o Safari, activa la ubicación y pulsa Reintentar. No se guardó nada.';
    }
    if (reason === 'unavailable') {
      return 'El aparato no pudo obtener la ubicación. Activa la ubicación o el GPS en los ajustes del sistema y pulsa Reintentar. No se guardó nada.';
    }
    return 'No llegó una ubicación válida. Activa la ubicación del aparato, permite que el navegador la use y pulsa Reintentar. No se guardó nada.';
  }

  function locationRequiredError(reason) {
    const err = new Error(locationMessage(reason));
    err.code = 'LOCATION_REQUIRED';
    err.reason = reason || 'invalid';
    return err;
  }

  function locationOutcome(reason, location) {
    if (reason === 'ok' && location) {
      return { ok: true, location: location, reason: 'ok', message: '' };
    }
    const why = reason && reason !== 'ok' ? reason : 'invalid';
    return { ok: false, location: null, reason: why, message: locationMessage(why) };
  }

  function cameraErrorMessage(err) {
    const name = err && (err.name || '') || '';
    const blob = String(err && err.message || '');
    if (/No se registró la asistencia/.test(blob) && (!name || name === 'Error')) return blob;
    if (name === 'NotAllowedError' || name === 'PermissionDeniedError' || /permission|denied|notallowed/i.test(blob)) {
      return 'No se pudo usar la cámara. Autoriza el permiso de la cámara en el navegador y vuelve a intentar. No se registró la asistencia.';
    }
    if (name === 'NotFoundError' || name === 'DevicesNotFoundError' || /not found|no camera|requested device/i.test(blob)) {
      return 'Este aparato no tiene una cámara que podamos usar. No se registró la asistencia.';
    }
    if (name === 'NotReadableError' || name === 'TrackStartError' || /could not start/i.test(blob)) {
      return 'La cámara está ocupada o no responde. Cierra otras aplicaciones que la usen e inténtalo de nuevo. No se registró la asistencia.';
    }
    if (name === 'SecurityError' || name === 'NotSupportedError' || /secure context|insecure|getUserMedia is not/i.test(blob)) {
      return 'La cámara solo funciona en una página segura (HTTPS). Ábrela desde el enlace del kiosco. No se registró la asistencia.';
    }
    if (name === 'TimeoutError' || /tardó demasiado/i.test(blob)) {
      return 'La cámara tardó demasiado en abrir. No se registró la asistencia.';
    }
    if (name === 'AbortError') {
      return 'Se canceló la cámara. No se registró la asistencia.';
    }
    return 'No se pudo tomar la foto. La asistencia no se registró.';
  }

  function authError() {
    const err = new Error('Código de acceso incorrecto');
    err.code = '28000';
    return err;
  }

  async function toError(res) {
    const text = await res.text();
    let message = text || ('Error ' + res.status);
    let code = '';
    let details = '';
    try {
      const body = JSON.parse(text);
      message = body.message || message;
      code = body.code || '';
      details = body.details || '';
      if (body.hint) details = (details + ' ' + body.hint).trim();
    } catch (_) { /* cuerpo de texto */ }
    const err = new Error(message);
    err.status = res.status;
    err.code = code;
    err.details = details;
    return err;
  }

  async function request(path, options) {
    const opts = options || {};
    const headers = {
      apikey: SUPABASE_KEY,
      Authorization: 'Bearer ' + SUPABASE_KEY,
      Accept: 'application/json'
    };
    if (opts.body !== undefined) headers['Content-Type'] = 'application/json';
    if (opts.prefer) headers.Prefer = opts.prefer;
    const init = {
      method: opts.method || 'GET',
      headers
    };
    if (opts.body !== undefined) init.body = JSON.stringify(opts.body);
    if (typeof AbortSignal !== 'undefined' && typeof AbortSignal.timeout === 'function') {
      init.signal = AbortSignal.timeout(20000);
    }
    const res = await fetch(SUPABASE_URL + '/rest/v1/' + path, init);
    if (res.status === 204) return null;
    if (!res.ok) throw await toError(res);
    const text = await res.text();
    if (!text) return null;
    return JSON.parse(text);
  }

  async function rpc(fn, args) {
    const body = Object.assign({}, args || {});
    if (body.p_code && state.adminCode && fn !== 'admin_login') body.p_code = state.adminCode;
    if (fn !== 'kiosk_login' && body.p_pin && state.employeeToken && String(body.p_pin) === String(state.employeePinRaw || '')) {
      body.p_pin = state.employeeToken;
    }
    const data = await request('rpc/' + fn, { method: 'POST', body: body });
    if (data == null) return [];
    return Array.isArray(data) ? data : [data];
  }

  async function insertRow(table, row) {
    const data = await request(table, {
      method: 'POST',
      body: row,
      prefer: 'return=representation'
    });
    if (Array.isArray(data)) return data[0] || null;
    return data || null;
  }

  async function listDirectory() {
    try {
      return await rpc('kiosk_list_directory', {}) || [];
    } catch (err) {
      if (!isMissingFunction(err)) throw err;
    }
    try {
      return await request('kiosk_employees_activos?select=id,name&order=name.asc') || [];
    } catch (err) {
      if (!isMissingRelation(err, 'kiosk_employees_activos')) throw err;
      return await request('kiosk_employees?select=id,name&order=name.asc') || [];
    }
  }

  function cdmxDayBounds(ymd) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(String(ymd || ''))) {
      throw new Error('Fecha inválida');
    }
    const from = new Date(ymd + 'T00:00:00.000-06:00');
    const to = new Date(ymd + 'T23:59:59.999-06:00');
    if (Number.isNaN(from.getTime()) || Number.isNaN(to.getTime())) {
      throw new Error('Fecha inválida');
    }
    return { from: from.toISOString(), to: to.toISOString() };
  }

  function formatCdmx(iso) {
    const date = new Date(iso);
    if (Number.isNaN(date.getTime())) return '—';
    return new Intl.DateTimeFormat('es-MX', {
      timeZone: 'America/Mexico_City',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23'
    }).format(date);
  }

  function formatCdmxTime(iso) {
    const date = new Date(iso);
    if (Number.isNaN(date.getTime())) return '—';
    return new Intl.DateTimeFormat('es-MX', {
      timeZone: 'America/Mexico_City',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23'
    }).format(date);
  }

  function cdmxYmd(iso) {
    const date = new Date(iso);
    if (Number.isNaN(date.getTime())) return '';
    return new Intl.DateTimeFormat('en-CA', {
      timeZone: 'America/Mexico_City',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit'
    }).format(date);
  }

  function actionLabel(action) {
    if (action === 'checkin') return 'Entrada';
    if (action === 'checkout') return 'Salida';
    if (action === 'lunch_out') return 'Salida a comer';
    if (action === 'lunch_in') return 'Regreso de comer';
    return action || '—';
  }

  function needsPhoto(action) {
    return action === 'checkin' || action === 'checkout';
  }

  function isLunchAction(action) {
    return action === 'lunch_out' || action === 'lunch_in';
  }

  function isAttendanceAction(action) {
    return needsPhoto(action) || isLunchAction(action);
  }

  function presenceFromAction(action) {
    if (action === 'checkin' || action === 'lunch_in') return 'in';
    if (action === 'lunch_out') return 'lunch';
    return 'out';
  }

  function formatDuration(ms) {
    if (ms == null || !Number.isFinite(ms)) return null;
    const diffMin = Math.round(ms / 60000);
    if (diffMin < 0) return null;
    return Math.floor(diffMin / 60) + 'h ' + (diffMin % 60) + 'm';
  }

  function summarizeDay(punches) {
    const list = (punches || []).map(function (p) {
      const t = typeof p.t === 'number' ? p.t : new Date(p.timestamp).getTime();
      return { action: p.action, t: t };
    }).filter(function (p) { return Number.isFinite(p.t); })
      .sort(function (a, b) { return a.t - b.t; });
    let checkin = null;
    let checkout = null;
    let lunchMs = 0;
    let open = null;
    let firstOut = null;
    let lastIn = null;
    let meals = 0;
    list.forEach(function (p) {
      if (p.action === 'checkin' && !checkin) checkin = p;
      if (p.action === 'checkout') checkout = p;
      if (p.action === 'lunch_out') {
        open = p;
        if (!firstOut) firstOut = p;
      } else if (p.action === 'lunch_in' && open) {
        if (p.t > open.t) lunchMs += p.t - open.t;
        lastIn = p;
        meals += 1;
        open = null;
      } else if (p.action === 'checkout' && open) {
        if (p.t > open.t) lunchMs += p.t - open.t;
        meals += 1;
        open = null;
      }
    });
    let siteMs = null;
    if (checkin && checkout && checkout.t >= checkin.t) {
      siteMs = Math.max(0, checkout.t - checkin.t - lunchMs);
    }
    return {
      lunchMs: lunchMs,
      siteMs: siteMs,
      meals: meals,
      firstOut: firstOut,
      lastIn: lastIn,
      openLunch: !!open,
      lunchLabel: formatDuration(lunchMs) || '0h 0m',
      siteLabel: siteMs == null ? null : formatDuration(siteMs)
    };
  }

  function todayCdmx() {
    return new Intl.DateTimeFormat('en-CA', {
      timeZone: 'America/Mexico_City',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit'
    }).format(new Date());
  }

  async function listAttendanceRpc(employeeId, fromIso, toIso) {
    if (!state.adminCode) return null;
    const all = [];
    let offset = 0;
    for (let page = 0; page < 40; page++) {
      let rows;
      try {
        rows = await rpc('admin_list_attendance', {
          p_code: state.adminCode,
          p_from: fromIso,
          p_to: toIso,
          p_employee_id: employeeId || null,
          p_offset: offset,
          p_limit: 500
        }) || [];
      } catch (err) {
        if (isMissingFunction(err)) return null;
        throw err;
      }
      all.push.apply(all, rows);
      if (rows.length < 500) break;
      offset += rows.length;
    }
    return stampWorkplace(all);
  }

  async function listRecords(employeeId, ymd) {
    const bounds = cdmxDayBounds(ymd);
    const viaRpc = await listAttendanceRpc(employeeId, bounds.from, bounds.to);
    if (viaRpc) return viaRpc;
    let filter = '&timestamp=gte.' + encodeURIComponent(bounds.from)
      + '&timestamp=lte.' + encodeURIComponent(bounds.to)
      + '&order=timestamp.desc&limit=500';
    if (employeeId) {
      assertId(employeeId);
      filter += '&employee_id=eq.' + employeeId;
    }
    await loadOfficeSite();
    const source = attendanceSource();
    const labeled = source === 'kiosk_attendance_labeled' ? ',workplace' : '';
    const full = source + '?select=id,employee_id,employee_name,action,timestamp,lat,lng,accuracy,photo_path,photo_sha256' + labeled + filter;
    const noHash = source + '?select=id,employee_id,employee_name,action,timestamp,lat,lng,accuracy,photo_path' + labeled + filter;
    const noPhoto = source + '?select=id,employee_id,employee_name,action,timestamp,lat,lng,accuracy' + labeled + filter;
    const plain = 'kiosk_attendance?select=id,employee_id,employee_name,action,timestamp' + filter;
    try {
      const rows = await request(full) || [];
      state.labeledAttendance = source === 'kiosk_attendance_labeled';
      return stampWorkplace(rows);
    } catch (err) {
      if (source === 'kiosk_attendance_labeled' && (isMissingRelation(err, 'kiosk_attendance_labeled') || isMissingNamedColumn(err, 'workplace'))) {
        state.labeledAttendance = false;
        return listRecords(employeeId, ymd);
      }
      if (isMissingPhotoHashColumn(err)) {
        try {
          return stampWorkplace(await request(noHash) || []);
        } catch (err2) {
          return stampWorkplace(await listRecordsFallback(err2, noPhoto, plain));
        }
      }
      return stampWorkplace(await listRecordsFallback(err, noPhoto, plain));
    }
  }

  async function listRecordsRange(employeeId, fromYmd, toYmd) {
    const from = assertYmdInRange(fromYmd, 'Fecha inválida');
    const to = assertYmdInRange(toYmd, 'Fecha inválida');
    if (from > to) throw new Error('La fecha de inicio no puede ser posterior a la de fin');
    if (daysInclusive(from, to) > 62) throw new Error('El historial admite hasta 62 días. Acorta el rango.');
    const start = cdmxDayBounds(from);
    const end = cdmxDayBounds(to);
    const viaRpc = await listAttendanceRpc(employeeId, start.from, end.to);
    if (viaRpc) return viaRpc;
    let filter = '&timestamp=gte.' + encodeURIComponent(start.from)
      + '&timestamp=lte.' + encodeURIComponent(end.to)
      + '&order=timestamp.asc';
    if (employeeId) {
      assertId(employeeId);
      filter += '&employee_id=eq.' + employeeId;
    }
    await loadOfficeSite();
    const source = attendanceSource();
    const labeled = source === 'kiosk_attendance_labeled' ? ',workplace' : '';
    const full = source + '?select=id,employee_id,employee_name,action,timestamp,lat,lng,accuracy,photo_path,photo_sha256' + labeled + filter;
    const noHash = source + '?select=id,employee_id,employee_name,action,timestamp,lat,lng,accuracy,photo_path' + labeled + filter;
    const noPhoto = source + '?select=id,employee_id,employee_name,action,timestamp,lat,lng,accuracy' + labeled + filter;
    const plain = 'kiosk_attendance?select=id,employee_id,employee_name,action,timestamp' + filter;
    try {
      const rows = await requestPages(full);
      state.labeledAttendance = source === 'kiosk_attendance_labeled';
      return stampWorkplace(rows);
    } catch (err) {
      if (source === 'kiosk_attendance_labeled' && (isMissingRelation(err, 'kiosk_attendance_labeled') || isMissingNamedColumn(err, 'workplace'))) {
        state.labeledAttendance = false;
        return listRecordsRange(employeeId, fromYmd, toYmd);
      }
      if (isMissingPhotoHashColumn(err)) {
        try {
          return stampWorkplace(await requestPages(noHash));
        } catch (err2) {
          return stampWorkplace(await listRecordsFallback(err2, noPhoto, plain));
        }
      }
      return stampWorkplace(await listRecordsFallback(err, noPhoto, plain));
    }
  }

  async function requestPages(path) {
    const pageSize = 1000;
    const all = [];
    for (let offset = 0; offset < 50000; offset += pageSize) {
      const rows = await request(path + '&limit=' + pageSize + '&offset=' + offset) || [];
      all.push.apply(all, rows);
      if (rows.length < pageSize) return all;
    }
    throw new Error('Hay más registros de los que se pueden leer de una vez. Acorta el periodo.');
  }

  async function listRecordsFallback(err, noPhoto, plain) {
    if (isMissingPhotoColumn(err)) {
      try {
        return await request(noPhoto) || [];
      } catch (err2) {
        if (!isMissingLocationColumn(err2)) throw err2;
        return await request(plain) || [];
      }
    }
    if (!isMissingLocationColumn(err)) throw err;
    return await request(plain) || [];
  }

  async function fetchAttendance(empId, dateFrom, dateTo) {
    assertId(empId);
    if (state.adminCode) {
      const fromYmd = String(dateFrom).slice(0, 10);
      const toYmd = String(dateTo).slice(0, 10);
      return await listRecordsRange(empId, fromYmd, toYmd);
    }
    if (state.employeePin) {
      try {
        const rows = await rpc('kiosk_fetch_attendance', {
          p_pin: state.employeePin,
          p_from: dateFrom,
          p_to: dateTo
        });
        return stampWorkplace(rows || []);
      } catch (err) {
        if (!isMissingFunction(err)) throw err;
      }
    }
    const filter = 'employee_id=eq.' + empId
      + '&timestamp=gte.' + encodeURIComponent(dateFrom)
      + '&timestamp=lte.' + encodeURIComponent(dateTo)
      + '&order=timestamp.asc';
    await loadOfficeSite();
    const source = attendanceSource();
    const labeled = source === 'kiosk_attendance_labeled' ? ',workplace' : '';
    try {
      const rows = await request(source + '?select=action,timestamp,lat,lng,accuracy' + labeled + '&' + filter);
      state.labeledAttendance = source === 'kiosk_attendance_labeled';
      return stampWorkplace(rows || []);
    } catch (err) {
      if (source === 'kiosk_attendance_labeled' && (isMissingRelation(err, 'kiosk_attendance_labeled') || isMissingNamedColumn(err, 'workplace'))) {
        state.labeledAttendance = false;
        return fetchAttendance(empId, dateFrom, dateTo);
      }
      if (!isMissingLocationColumn(err)) throw err;
      const rows = await request('kiosk_attendance?select=action,timestamp&' + filter);
      return stampWorkplace(rows || []);
    }
  }

  async function verifyPin(pin) {
    const clean = String(pin || '').trim();
    if (!isValidPin(clean)) return null;

    try {
      const rows = await rpc('kiosk_login', { p_pin: clean, p_device: deviceId() });
      const session = rows && rows[0] ? rows[0] : rows;
      if (session && session.ok === false) throw new Error(session.error || 'PIN no encontrado');
      if (!session || !session.id) return null;
      state.employeePinRaw = clean;
      state.employeeToken = session.token || '';
      state.employeePin = session.token || clean;
      state.employeeId = session.id;
      let presence = session.is_checked_in ? 'in' : 'out';
      try {
        const last = await latestPunch(session.id);
        presence = presenceFromAction(last && last.action);
      } catch (_) { /* el indicador es opcional */ }
      return {
        id: session.id,
        name: session.name,
        is_checked_in: presence === 'in',
        presence: presence
      };
    } catch (err) {
      if (!isMissingFunction(err)) throw err;
    }

    let rows;
    try {
      rows = await request('kiosk_employees?select=id,name&pin=eq.' + clean + '&limit=1');
    } catch (err) {
      if (isPinForbidden(err)) {
        throw new Error('No se puede validar el PIN desde el navegador. Corre sql/03_seguridad_pin_y_admin.sql en Supabase y recarga.');
      }
      throw err;
    }
    const emp = rows && rows[0];
    if (!emp) return null;
    await assertPinActive(clean);

    let isCheckedIn = false;
    let presence = 'out';
    try {
      const last = await latestPunch(emp.id);
      presence = presenceFromAction(last && last.action);
      isCheckedIn = presence === 'in';
    } catch (_) { /* el indicador de dentro/fuera es opcional */ }

    state.employeePin = clean;
    return { id: emp.id, name: emp.name, is_checked_in: isCheckedIn, presence: presence };
  }

  function normalizePunch(row, fallback) {
    const src = row || {};
    const fb = fallback || {};
    let saved;
    if (typeof src.saved_location === 'boolean') saved = src.saved_location;
    else if (src.lat != null && src.lng != null) saved = true;
    else if (row) saved = false;
    else saved = !!fb.saved_location;
    return {
      employee_id: src.employee_id || src.id || fb.employee_id || null,
      employee_name: src.employee_name || src.name || fb.employee_name || '',
      action: src.action || fb.action,
      marked_at: src.marked_at || src.timestamp || new Date().toISOString(),
      saved_location: saved
    };
  }

  function duplicateMessage(action) {
    if (action === 'checkin') return 'Esta entrada ya se registró hace un momento. Espera un minuto para no duplicarla.';
    if (action === 'lunch_out') return 'Esta salida a comer ya se registró hace un momento. Espera un minuto para no duplicarla.';
    if (action === 'lunch_in') return 'Este regreso de comer ya se registró hace un momento. Espera un minuto para no duplicarlo.';
    return 'Esta salida ya se registró hace un momento. Espera un minuto para no duplicarla.';
  }

  async function latestPunch(employeeId) {
    assertId(employeeId);
    if (state.employeePin && !/^[0-9]{4}$/.test(state.employeePin)) {
      try {
        const rows = await rpc('kiosk_latest_punch', { p_token: state.employeeToken || state.employeePin });
        return (rows && rows[0]) || null;
      } catch (err) {
        if (!isMissingFunction(err)) throw err;
      }
      return null;
    }
    const rows = await request(
      'kiosk_attendance?select=action,timestamp&employee_id=eq.' + employeeId + '&order=timestamp.desc&limit=1'
    );
    return (rows && rows[0]) || null;
  }

  async function assertSequence(employeeId, action) {
    if (action !== 'lunch_out' && action !== 'lunch_in') return;
    let last;
    try {
      last = await latestPunch(employeeId);
    } catch (_) {
      throw new Error('No pude revisar la entrada abierta. No se registró la comida.');
    }
    const lastAction = last && last.action;
    if (action === 'lunch_out') {
      if (lastAction !== 'checkin' && lastAction !== 'lunch_in') {
        throw new Error('No hay una entrada abierta. Marca Entrada antes de salir a comer.');
      }
      return;
    }
    if (lastAction !== 'lunch_out' || !last.timestamp) {
      throw new Error('No hay una salida a comer de hoy. Marca Salida a comer antes del regreso.');
    }
    const bounds = cdmxDayBounds(todayCdmx());
    const t = new Date(last.timestamp).getTime();
    const from = new Date(bounds.from).getTime();
    const to = new Date(bounds.to).getTime();
    if (!(t >= from && t <= to)) {
      throw new Error('No hay una salida a comer de hoy. Marca Salida a comer antes del regreso.');
    }
  }

  async function assertFresh(employeeId, action) {
    assertId(employeeId);
    let rows;
    try {
      rows = await request(
        'kiosk_attendance?select=action,timestamp&employee_id=eq.' + employeeId + '&order=timestamp.desc&limit=1'
      );
    } catch (_) {
      return;
    }
    const last = rows && rows[0];
    if (!last || last.action !== action || !last.timestamp) return;
    const age = Date.now() - new Date(last.timestamp).getTime();
    if (Number.isFinite(age) && age >= 0 && age < DUPLICATE_WINDOW_MS) {
      throw new Error(duplicateMessage(action));
    }
  }

  async function registerAttendance(input) {
    const cleanPin = String(input && input.pin || '').trim();
    const action = input && input.action;
    const photoRequired = needsPhoto(action);
    const photoPath = String(input && input.photoPath || '');
    const photoSha256 = String(input && input.photoSha256 || '').toLowerCase();
    if (!isValidPin(cleanPin)) throw new Error('Ingresa un PIN de 4 dígitos');
    if (!isAttendanceAction(action)) throw new Error('Acción no válida');
    if (photoRequired) {
      if (!isPhotoPath(photoPath)) throw new Error('Falta la foto. No se registró la asistencia.');
      if (!isPhotoSha256(photoSha256)) throw new Error('Falta la huella de la foto. No se registró la asistencia.');
    }
    const loc = sanitizeLocation(input.location);
    if (!loc) throw locationRequiredError('invalid');
    const emp = await verifyPin(cleanPin);
    if (!emp) throw new Error('PIN no encontrado');
    if (photoRequired && photoPath.split('/')[0] !== String(emp.id || '').toLowerCase()) {
      throw new Error('La foto no corresponde al empleado. No se registró la asistencia.');
    }
    await assertFresh(emp.id, action);
    await assertSequence(emp.id, action);

    if (state.registerMode !== 'direct') {
      try {
        const rows = await rpc('register_attendance_session', {
          p_token: state.employeeToken || state.employeePin,
          p_action: action,
          p_lat: loc.lat,
          p_lng: loc.lng,
          p_accuracy: loc.accuracy,
          p_photo_path: photoRequired ? photoPath : null,
          p_photo_sha256: photoRequired ? photoSha256 : null
        });
        state.registerMode = 'rpc';
        if (!rows[0]) throw new Error('No se pudo registrar');
        return normalizePunch(rows[0], { action, saved_location: !!loc });
      } catch (err) {
        throwIfPhotoSchema(err);
        if (isLunchAction(action) && /Acci[oó]n no v[aá]lida/.test(String(err && err.message || ''))) {
          throw new Error('La comida todavía no está habilitada en la base. Corre sql/08_comida_kiosk_attendance.sql. No se registró.');
        }
        if (!isMissingFunction(err)) throw err;
        state.registerMode = 'direct';
      }
    }

    const base = {
      employee_id: emp.id,
      employee_name: emp.name,
      action: action,
      timestamp: new Date().toISOString()
    };
    if (photoRequired) {
      base.photo_path = photoPath;
      base.photo_sha256 = photoSha256;
    }

    let inserted = null;
    try {
      inserted = await insertRow('kiosk_attendance', Object.assign({
        employee_id: base.employee_id,
        employee_name: base.employee_name,
        action: base.action,
        timestamp: base.timestamp,
        lat: loc.lat,
        lng: loc.lng,
        accuracy: loc.accuracy
      }, photoRequired ? { photo_path: photoPath, photo_sha256: photoSha256 } : {}));
    } catch (err) {
      throwIfPhotoSchema(err);
      if (isMissingLocationColumn(err)) {
        throw new Error('Faltan las columnas de ubicación. No se registró la asistencia.');
      }
      throw err;
    }

    return normalizePunch(inserted, {
      action,
      employee_id: emp.id,
      employee_name: emp.name,
      saved_location: true
    });
  }

  function geolocationReason(err) {
    const code = err && err.code;
    if (code === 1) return 'denied';
    if (code === 3) return 'timeout';
    if (code === 2) return 'unavailable';
    return 'unavailable';
  }

  function askPosition(geo, options) {
    const timeoutMs = options.timeout;
    const watchdogMs = timeoutMs >= 1000 ? timeoutMs + 1500 : timeoutMs + 40;
    return new Promise(function (resolve) {
      let done = false;
      const finish = function (reason, location) {
        if (done) return;
        done = true;
        resolve({ reason: reason, location: location || null });
      };
      const timer = setTimeout(function () { finish('timeout', null); }, watchdogMs);
      try {
        geo.getCurrentPosition(
          function (pos) {
            clearTimeout(timer);
            const loc = sanitizeLocation(pos && pos.coords);
            finish(loc ? 'ok' : 'invalid', loc);
          },
          function (err) {
            clearTimeout(timer);
            finish(geolocationReason(err), null);
          },
          {
            enableHighAccuracy: options.enableHighAccuracy,
            timeout: timeoutMs,
            maximumAge: options.maximumAge
          }
        );
      } catch (_) {
        clearTimeout(timer);
        finish('unsupported', null);
      }
    });
  }

  /* Pide un punto válido. Si la ubicación precisa tarda o no está
     disponible, reintenta una vez con la ubicación aproximada.
     El permiso denegado no se reintenta: el navegador no vuelve a preguntar. */
  async function readLocation(options) {
    const scope = typeof globalThis !== 'undefined' ? globalThis : null;
    const nav = scope && scope.navigator;
    const geo = nav && nav.geolocation;
    if (!geo || typeof geo.getCurrentPosition !== 'function') {
      return locationOutcome('unsupported');
    }
    const opts = options || {};
    const highTimeout = Number(opts.highTimeoutMs) > 0 ? Number(opts.highTimeoutMs) : 8000;
    const lowTimeout = Number(opts.lowTimeoutMs) > 0 ? Number(opts.lowTimeoutMs) : 7000;
    const first = await askPosition(geo, {
      enableHighAccuracy: true,
      timeout: highTimeout,
      maximumAge: 60000
    });
    if (first.reason === 'ok') return locationOutcome('ok', first.location);
    if (opts.attempts === 1 || first.reason === 'denied' || first.reason === 'unsupported') {
      return locationOutcome(first.reason);
    }
    const second = await askPosition(geo, {
      enableHighAccuracy: false,
      timeout: lowTimeout,
      maximumAge: 0
    });
    if (second.reason === 'ok') return locationOutcome('ok', second.location);
    return locationOutcome(second.reason);
  }

  async function listEmployeesDirect() {
    try {
      return await request('kiosk_employees?select=id,name,pin,created_at&order=name.asc') || [];
    } catch (err) {
      if (isPinForbidden(err)) {
        throw new Error('La columna PIN ya no es visible y falta la función de administración. Corre sql/03_seguridad_pin_y_admin.sql.');
      }
      throw err;
    }
  }

  function deviceId() {
    try {
      const key = 'checador.device';
      let id = localStorage.getItem(key);
      if (!id) {
        id = Math.random().toString(16).slice(2) + Date.now().toString(16);
        localStorage.setItem(key, id);
      }
      return id;
    } catch (_) {
      return 'sin-dispositivo';
    }
  }

  async function adminList(code) {
    const clean = String(code || '');
    if (!clean.trim()) throw authError();
    try {
      const login = await rpc('admin_login', { p_code: clean, p_device: deviceId() });
      const session = login && login[0] ? login[0] : login;
      if (!session || session.ok !== true || !session.token) {
        throw new Error((session && session.error) || 'Código de acceso incorrecto');
      }
      state.adminMode = 'rpc';
      state.adminCode = session.token;
      return await rpc('admin_list_employees', { p_code: session.token });
    } catch (err) {
      if (!isMissingFunction(err)) throw err;
    }
    const rows = await rpc('admin_list_employees', { p_code: clean });
    state.adminMode = 'rpc';
    state.adminCode = clean;
    return rows;
  }

  async function adminAdd(code, name, pin) {
    const cleanName = normalizeName(name);
    const cleanPin = String(pin || '').trim();
    if (cleanName.length < 2) throw new Error('Escribe el nombre del empleado');
    if (!isValidPin(cleanPin)) throw new Error('El PIN debe tener 4 dígitos');

    try {
      const rows = await rpc('admin_add_employee', {
        p_code: String(code || ''),
        p_name: cleanName,
        p_pin: cleanPin
      });
      state.adminMode = 'rpc';
      return rows[0] || { name: cleanName, pin: cleanPin };
    } catch (err) {
      if (!isMissingFunction(err)) throw err;
    }

    const existing = await listEmployeesDirect();
    const nameKey = cleanName.toLocaleLowerCase('es');
    if ((existing || []).some(function (row) {
      return normalizeName(row.name).toLocaleLowerCase('es') === nameKey;
    })) {
      throw new Error('Ya existe un empleado con ese nombre');
    }
    if ((existing || []).some(function (row) { return padPin(row.pin) === cleanPin; })) {
      throw new Error('Ese PIN ya está asignado');
    }
    try {
      const inserted = await insertRow('kiosk_employees', { name: cleanName, pin: cleanPin });
      state.adminMode = 'direct';
      return inserted || { name: cleanName, pin: cleanPin };
    } catch (err) {
      if (err.code === '42501' || /permission denied/i.test(errText(err))) {
        throw new Error('La base ya no acepta altas directas. Recarga la página; si sigue igual, corre sql/03_seguridad_pin_y_admin.sql.');
      }
      throw err;
    }
  }

  async function employeeHasHistory(id, code) {
    assertId(id);
    try {
      const rows = await rpc('admin_employee_has_history', { p_code: state.adminCode || String(code || ''), p_id: id });
      return rows === true || rows[0] === true;
    } catch (err) {
      if (!isMissingFunction(err)) throw err;
    }
    try {
      const rows = await request('kiosk_attendance?select=id&employee_id=eq.' + id + '&limit=1');
      return !!(rows && rows.length);
    } catch (err) {
      const blocked = new Error('No quité a esta persona porque no pude confirmar si tiene asistencia. No se borró nada.');
      blocked.cause = err;
      throw blocked;
    }
  }

  async function adminSetPin(code, id, pin) {
    assertId(id);
    const cleanPin = String(pin || '').trim();
    if (!isValidPin(cleanPin)) throw new Error('El PIN debe tener 4 dígitos');
    const saved = await rpc('admin_set_pin', {
      p_code: String(code || ''),
      p_employee_id: id,
      p_pin: cleanPin
    });
    return saved;
  }

  async function adminDelete(code, id) {
    assertId(id);
    if (await employeeHasHistory(id, code)) {
      throw new Error('No se quitó: esta persona ya tiene asistencia. Borrar la ficha podría eliminar ese historial y no se cambia el esquema. La ficha se queda.');
    }
    try {
      await rpc('admin_delete_employee', { p_code: String(code || ''), p_id: id });
      state.adminMode = 'rpc';
      return true;
    } catch (err) {
      if (!isMissingFunction(err)) throw err;
    }
    try {
      const data = await request('kiosk_employees?id=eq.' + id, {
        method: 'DELETE',
        prefer: 'return=representation'
      });
      const rows = Array.isArray(data) ? data : [];
      if (data && !Array.isArray(data)) return true;
      if (!rows.length && data !== null) throw new Error('Empleado no encontrado');
      state.adminMode = 'direct';
      return true;
    } catch (err) {
      if (err.code === '42501' || /permission denied/i.test(errText(err))) {
        throw new Error('La base ya no acepta bajas directas. Recarga la página; si sigue igual, corre sql/03_seguridad_pin_y_admin.sql.');
      }
      throw err;
    }
  }

  async function storageRequest(path, options) {
    const opts = options || {};
    const headers = {
      apikey: SUPABASE_KEY,
      Authorization: 'Bearer ' + SUPABASE_KEY,
      Accept: 'application/json'
    };
    const extra = opts.headers || {};
    Object.keys(extra).forEach(function (key) { headers[key] = extra[key]; });
    const init = { method: opts.method || 'GET', headers };
    if (opts.body !== undefined) init.body = opts.body;
    if (typeof AbortSignal !== 'undefined' && typeof AbortSignal.timeout === 'function') {
      init.signal = AbortSignal.timeout(20000);
    }
    const res = await fetch(SUPABASE_URL + '/storage/v1/' + path, init);
    if (!res.ok) throw await toError(res);
    const text = await res.text();
    if (!text) return null;
    try { return JSON.parse(text); } catch (_) { return null; }
  }

  function storageHint(err) {
    if (!err) return '';
    const status = err.status ? String(err.status) : '';
    const code = err.code ? String(err.code) : '';
    const message = String(err.message || '').replace(/\s+/g, ' ').trim().slice(0, 180);
    const bits = [status, code, message].filter(Boolean);
    return bits.length ? ' Detalle: ' + bits.join(' · ') + '.' : '';
  }

  function uploadErrorMessage(err) {
    const blob = errText(err);
    if (err && (err.status === 404 || /bucket/i.test(blob) && /not found/i.test(blob))) {
      return 'No existe el bucket privado attendance-photos. Corre sql/04_foto_kiosk_attendance.sql en Supabase.' + storageHint(err) + ' No se registró la asistencia.';
    }
    if (err && (err.status === 401 || err.status === 403 || /row-level security|unauthorized|permission/i.test(blob))) {
      return 'La base no aceptó la foto. Revisa las políticas del bucket en sql/04_foto_kiosk_attendance.sql.' + storageHint(err) + ' No se registró la asistencia.';
    }
    if (err && (err.status === 413 || /too large|payload|exceeded/i.test(blob))) {
      return 'La foto pesa demasiado.' + storageHint(err) + ' No se registró la asistencia.';
    }
    return 'No se pudo guardar la foto.' + storageHint(err) + ' No se registró la asistencia.';
  }

  function signedUrlErrorMessage(err) {
    const blob = errText(err);
    if (err && (err.status === 404 || /not found|Object not found/i.test(blob))) {
      return 'No se encontró la foto. Si el SQL todavía no se corre, o si ya se borró, no se puede abrir.';
    }
    if (err && (err.status === 401 || err.status === 403 || /row-level security|unauthorized|permission/i.test(blob))) {
      return 'No hay permiso para ver la foto. Revisa la política de lectura del bucket attendance-photos.';
    }
    return 'No se pudo abrir la foto.';
  }

  async function prepareAttendancePhoto(pin) {
    const path = await rpc('kiosk_prepare_photo', { p_token: state.employeeToken || state.employeePin || String(pin || '').trim() });
    if (!isPhotoPath(path)) throw new Error('No se pudo preparar la foto. No se registró la asistencia.');
    return path;
  }

  async function uploadAttendancePhoto(photoPath, blob) {
    if (!isPhotoPath(photoPath)) {
      throw new Error('La ruta de la foto no es válida. No se registró la asistencia.');
    }
    if (!blob || typeof blob.size !== 'number' || blob.size <= 0) {
      throw new Error('No se pudo preparar la foto. No se registró la asistencia.');
    }
    if (blob.size > PHOTO_MAX_BYTES) {
      throw new Error('La foto pesa demasiado. No se registró la asistencia.');
    }
    if (blob.type && blob.type !== 'image/jpeg') {
      throw new Error('La foto tiene que ser JPEG. No se registró la asistencia.');
    }
    const encoded = String(photoPath).split('/').map(encodeURIComponent).join('/');
    try {
      await storageRequest('object/' + PHOTO_BUCKET + '/' + encoded, {
        method: 'POST',
        headers: {
          'Content-Type': 'image/jpeg',
          'cache-control': 'max-age=60',
          'x-upsert': 'false'
        },
        body: blob
      });
    } catch (err) {
      throw new Error(uploadErrorMessage(err));
    }
    return photoPath;
  }

  function absoluteSignedUrl(signed) {
    const raw = String(signed || '');
    const absolute = /^https?:\/\//i.test(raw)
      ? raw
      : SUPABASE_URL + '/storage/v1' + (raw.startsWith('/') ? raw : '/' + raw);
    let parsed;
    try { parsed = new URL(absolute); } catch (_) { parsed = null; }
    const origin = new URL(SUPABASE_URL).origin;
    if (!parsed || parsed.protocol !== 'https:' || parsed.origin !== origin || !parsed.pathname.includes('/storage/v1/object/sign/')) {
      throw new Error('No se pudo abrir la foto.');
    }
    return parsed.toString();
  }

  async function signedPhotoUrl(photoPath) {
    if (!isPhotoPath(photoPath)) throw new Error('No hay foto para esta checada.');
    if (state.adminCode) {
      const allowed = await rpc('admin_prepare_photo_sign', { p_token: state.adminCode, p_path: photoPath });
      if (allowed !== true && !(Array.isArray(allowed) && allowed[0] === true)) {
        throw new Error('No hay permiso para ver la foto.');
      }
    }
    const encoded = String(photoPath).split('/').map(encodeURIComponent).join('/');
    let data;
    try {
      data = await storageRequest('object/sign/' + PHOTO_BUCKET + '/' + encoded, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'x-kiosk-admin': state.adminCode || ''
        },
        body: JSON.stringify({ expiresIn: SIGNED_URL_SECONDS })
      });
    } catch (err) {
      throw new Error(signedUrlErrorMessage(err));
    }
    const signed = data && (data.signedURL || data.signedUrl);
    if (!signed) throw new Error('No se pudo abrir la foto.');
    return absoluteSignedUrl(signed);
  }

  function defaultCreateCanvas(width, height) {
    if (typeof document === 'undefined' || typeof document.createElement !== 'function') {
      throw new Error('No se pudo preparar la foto. No se registró la asistencia.');
    }
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    return canvas;
  }

  function canvasToJpeg(canvas, quality) {
    return new Promise(function (resolve, reject) {
      if (!canvas || typeof canvas.toBlob !== 'function') {
        reject(new Error('No se pudo preparar la foto. No se registró la asistencia.'));
        return;
      }
      canvas.toBlob(function (blob) {
        if (!blob) reject(new Error('No se pudo preparar la foto. No se registró la asistencia.'));
        else resolve(blob);
      }, 'image/jpeg', quality);
    });
  }

  function auditSchemaError() {
    return new Error('Falta la bitácora. Corre sql/06_bitacora_auditoria.sql en Supabase.');
  }

  async function adminAuditHistory(code, tableName, recordId) {
    if (tableName !== 'kiosk_attendance' && tableName !== 'kiosk_employees' && tableName !== 'kiosk_vacation_requests') {
      throw new Error('Tabla no válida');
    }
    if (!/^[0-9A-Za-z-]{1,80}$/.test(String(recordId || ''))) {
      throw new Error('Identificador inválido');
    }
    try {
      return await rpc('admin_list_kiosk_audit', {
        p_code: String(code || ''),
        p_table: tableName,
        p_record_id: String(recordId)
      }) || [];
    } catch (err) {
      if (isMissingFunction(err)) throw auditSchemaError();
      throw err;
    }
  }

  async function adminVerifyAudit(code) {
    try {
      const rows = await rpc('admin_verify_kiosk_audit', { p_code: String(code || '') });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw auditSchemaError();
      throw err;
    }
  }

  function isYmd(value) {
    const text = String(value || '').slice(0, 10);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(text)) return false;
    const parts = text.split('-').map(Number);
    const dt = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2]));
    return dt.getUTCFullYear() === parts[0]
      && dt.getUTCMonth() === parts[1] - 1
      && dt.getUTCDate() === parts[2];
  }

  function formatYmd(value) {
    const text = String(value || '').slice(0, 10);
    if (!isYmd(text)) return '—';
    const parts = text.split('-');
    return parts[2] + '/' + parts[1] + '/' + parts[0];
  }

  function weekdayIndex(ymd) {
    const text = String(ymd || '').slice(0, 10);
    if (!isYmd(text)) return null;
    const parts = text.split('-').map(Number);
    return new Date(Date.UTC(parts[0], parts[1] - 1, parts[2])).getUTCDay();
  }

  function daysInclusive(start, end) {
    if (!isYmd(start) || !isYmd(end) || end < start) return null;
    const a = start.split('-').map(Number);
    const b = end.split('-').map(Number);
    const from = Date.UTC(a[0], a[1] - 1, a[2]);
    const to = Date.UTC(b[0], b[1] - 1, b[2]);
    return Math.round((to - from) / 86400000) + 1;
  }

  function eachYmd(from, to, fn) {
    if (!isYmd(from) || !isYmd(to) || from > to) return;
    const parts = from.split('-').map(Number);
    const cursor = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2]));
    let guard = 0;
    while (guard < 4000) {
      const ymd = cursor.toISOString().slice(0, 10);
      if (ymd > to) return;
      fn(ymd);
      cursor.setUTCDate(cursor.getUTCDate() + 1);
      guard += 1;
    }
  }

  function nthWeekday(year, monthIndex, weekday, n) {
    const firstDow = new Date(Date.UTC(year, monthIndex, 1)).getUTCDay();
    const day = 1 + ((weekday - firstDow + 7) % 7) + (n - 1) * 7;
    return new Date(Date.UTC(year, monthIndex, day)).toISOString().slice(0, 10);
  }

  function statutoryHolidaysMx(year) {
    const y = Number(year);
    if (!Number.isInteger(y) || y < 2000 || y > 2100) {
      throw new Error('Elige un año entre 2000 y 2100');
    }
    const rows = [
      { holiday_date: y + '-01-01', name: 'Año Nuevo' },
      { holiday_date: nthWeekday(y, 1, 1, 1), name: 'Día de la Constitución' },
      { holiday_date: nthWeekday(y, 2, 1, 3), name: 'Natalicio de Benito Juárez' },
      { holiday_date: y + '-05-01', name: 'Día del Trabajo' },
      { holiday_date: y + '-09-16', name: 'Día de la Independencia' },
      { holiday_date: nthWeekday(y, 10, 1, 3), name: 'Día de la Revolución' },
      { holiday_date: y + '-12-25', name: 'Navidad' }
    ];
    if ((y - 2018) % 6 === 0) {
      rows.push({
        holiday_date: y + '-12-01',
        name: 'Transmisión del Poder Ejecutivo Federal'
      });
    }
    rows.sort(function (a, b) {
      return a.holiday_date < b.holiday_date ? -1 : 1;
    });
    return rows;
  }

  function indexHolidays(rows) {
    const map = {};
    (rows || []).forEach(function (row) {
      const date = String(row && (row.holiday_date || row.day) || '').slice(0, 10);
      const name = normalizeName(row && (row.name || row.label));
      if (isYmd(date) && name) map[date] = name;
    });
    return map;
  }

  function normalizeVacations(rows) {
    return (rows || []).map(function (row) {
      return {
        id: row && row.id || null,
        employee_id: row && row.employee_id || null,
        start_date: String(row && row.start_date || '').slice(0, 10),
        end_date: String(row && row.end_date || '').slice(0, 10),
        note: row && row.note ? normalizeName(row.note) : ''
      };
    }).filter(function (row) {
      return isYmd(row.start_date) && isYmd(row.end_date) && row.start_date <= row.end_date;
    });
  }

  function vacationStatusLabel(status) {
    if (status === 'pending_manager') return 'Pendiente del manager';
    if (status === 'pending_hr') return 'Pendiente de RH';
    if (status === 'approved') return 'Aprobada';
    if (status === 'rejected') return 'Rechazada';
    if (status === 'cancelled') return 'Cancelada';
    return status || '—';
  }

  function assertWorkDate(value, message) {
    const text = String(value || '').slice(0, 10);
    if (!isYmd(text)) throw new Error(message);
    const year = Number(text.slice(0, 4));
    if (year < 1970 || year > 2100 || text > todayCdmx()) throw new Error(message);
    return text;
  }

  function cleanOptionalText(value, label, max) {
    const text = normalizeName(value || '');
    if (!text) return null;
    if (text.length < 2 || text.length > max) {
      throw new Error(label + ' debe tener entre 2 y ' + max + ' caracteres');
    }
    return text;
  }

  function validateEmployeeProfile(input) {
    const src = input || {};
    assertId(src.id);
    const name = normalizeName(src.nombre || src.name || '');
    if (name.length < 2 || name.length > 120) {
      throw new Error('El nombre debe tener entre 2 y 120 caracteres');
    }
    const puesto = cleanOptionalText(src.puesto, 'El puesto', 80);
    const area = cleanOptionalText(src.area, 'El área', 80);
    const correo = String(src.correo || '').trim().toLowerCase();
    if (correo && !/^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$/.test(correo)) {
      throw new Error('El correo de trabajo no es válido');
    }
    const estatus = src.estatus === 'baja' ? 'baja' : 'activo';
    const ingreso = src.fecha_ingreso ? assertWorkDate(src.fecha_ingreso, 'La fecha de ingreso tiene que estar entre 1970 y hoy') : null;
    const baja = src.fecha_baja ? assertWorkDate(src.fecha_baja, 'La fecha de baja tiene que estar entre 1970 y hoy') : null;
    if (estatus === 'activo' && baja) throw new Error('Una persona activa no lleva fecha de baja');
    if (estatus === 'baja' && !baja) throw new Error('La baja necesita su fecha');
    if (ingreso && baja && baja < ingreso) throw new Error('La fecha de baja no puede ser anterior al ingreso');
    if (src.manager_id) assertId(src.manager_id);
    if (src.manager_id && src.manager_id === src.id) throw new Error('Una persona no puede ser su propio manager');
    return {
      id: String(src.id),
      nombre: name,
      puesto: puesto,
      area: area,
      correo: correo || null,
      manager_id: src.manager_id || null,
      fecha_ingreso: ingreso,
      estatus: estatus,
      fecha_baja: estatus === 'baja' ? baja : null
    };
  }

  function describeBalance(balance) {
    if (!balance || typeof balance !== 'object') return '';
    const parts = [];
    if (balance.aviso) parts.push(String(balance.aviso));
    if (balance.fecha_ingreso) {
      parts.push('Vacaciones de este aniversario: ' + (balance.dias_disponibles ?? 0)
        + ' disponibles (' + (balance.dias_derecho ?? 0) + ' de derecho, '
        + (balance.dias_usados ?? 0) + ' usados, '
        + (balance.dias_pendientes ?? 0) + ' pendientes).');
    }
    parts.push('Días personales: ' + (balance.personales_disponibles_anio ?? 0)
      + ' en el año y ' + (balance.personales_disponibles_mes ?? 0)
      + ' en este mes. Máximo 5 al año y 2 en el mismo mes.');
    return parts.join(' ');
  }

  function vacationBlocksOverlap(status) {
    return status === 'approved'
      || status === 'pending_manager'
      || status === 'pending_hr'
      || status == null
      || status === '';
  }

  function asJsonArray(value) {
    if (Array.isArray(value)) return value;
    if (typeof value === 'string') {
      try {
        const parsed = JSON.parse(value);
        return Array.isArray(parsed) ? parsed : [];
      } catch (_) {
        return [];
      }
    }
    return [];
  }

  function excuseForDay(ymd, holidaysByDate, vacations) {
    const text = String(ymd || '').slice(0, 10);
    if (!isYmd(text)) return null;
    const holidayName = holidaysByDate && holidaysByDate[text];
    if (holidayName) return { kind: 'festivo', label: holidayName };
    const hit = (vacations || []).find(function (row) {
      return text >= row.start_date && text <= row.end_date;
    });
    if (hit) return { kind: 'vacaciones', label: 'Vacaciones' };
    return null;
  }

  function rangesOverlap(aStart, aEnd, bStart, bEnd) {
    return aStart <= bEnd && bStart <= aEnd;
  }

  function tallyAttendance(opts) {
    const src = opts || {};
    const holidays = src.holidaysByDate || {};
    const vacations = src.vacations || [];
    const checkins = new Set((src.checkinYmds || []).map(function (ymd) {
      return String(ymd || '').slice(0, 10);
    }).filter(isYmd));
    const today = String(src.todayYmd || '').slice(0, 10);
    let expected = 0;
    let present = 0;
    let holidayDays = 0;
    let vacationDays = 0;
    if (!isYmd(src.fromYmd) || !isYmd(src.toYmd) || !isYmd(today)) {
      return { expected: 0, present: 0, absences: 0, holidayDays: 0, vacationDays: 0 };
    }
    eachYmd(src.fromYmd, src.toYmd, function (ymd) {
      if (ymd > today) return;
      const dow = weekdayIndex(ymd);
      if (dow === 0 || dow === 6) return;
      const excuse = excuseForDay(ymd, holidays, vacations);
      if (excuse) {
        if (excuse.kind === 'festivo') holidayDays += 1;
        else vacationDays += 1;
        return;
      }
      expected += 1;
      if (checkins.has(ymd)) present += 1;
    });
    return {
      expected: expected,
      present: present,
      absences: Math.max(0, expected - present),
      holidayDays: holidayDays,
      vacationDays: vacationDays
    };
  }

  function summarizePeriod(opts) {
    const src = opts || {};
    const entries = src.entries || [];
    const holidays = src.holidaysByDate || {};
    const vacations = src.vacations || [];
    const tally = tallyAttendance({
      fromYmd: src.fromYmd,
      toYmd: src.toYmd,
      todayYmd: src.todayYmd,
      holidaysByDate: holidays,
      vacations: vacations,
      checkinYmds: entries.map(function (entry) { return entry && entry.ymd; })
    });
    let green = 0;
    let yellow = 0;
    let red = 0;
    let registered = 0;
    entries.forEach(function (entry) {
      if (!entry || !isYmd(entry.ymd)) return;
      registered += 1;
      if (excuseForDay(entry.ymd, holidays, vacations)) return;
      if (entry.cls === 'green') green += 1;
      else if (entry.cls === 'yellow') yellow += 1;
      else red += 1;
    });
    return {
      registered: registered,
      green: green,
      yellow: yellow,
      red: red,
      absences: tally.absences,
      faltaOTarde: red + tally.absences,
      expected: tally.expected,
      punctuality: tally.expected > 0 ? Math.round((green / tally.expected) * 100) : 0,
      holidayDays: tally.holidayDays,
      vacationDays: tally.vacationDays
    };
  }

  function assertYmdInRange(value, emptyMessage) {
    const text = String(value || '').slice(0, 10);
    if (!isYmd(text)) throw new Error(emptyMessage || 'Fecha inválida');
    const year = Number(text.slice(0, 4));
    if (year < 2000 || year > 2100) throw new Error('La fecha tiene que estar entre 2000 y 2100');
    return text;
  }

  function validateHoliday(input) {
    const src = input || {};
    const date = assertYmdInRange(src.holiday_date, 'Elige la fecha del festivo');
    const name = normalizeName(src.name);
    if (name.length < 2 || name.length > 80) {
      throw new Error('El nombre del festivo debe tener entre 2 y 80 caracteres');
    }
    const id = src.id ? String(src.id) : null;
    if (id) assertId(id);
    return { id: id, holiday_date: date, name: name };
  }

  function validateVacationSpan(input) {
    const src = input || {};
    const start = assertYmdInRange(src.start_date, 'Elige la fecha de inicio');
    const end = assertYmdInRange(src.end_date, 'Elige la fecha de fin');
    if (end < start) throw new Error('La fecha de fin no puede ser anterior a la de inicio');
    if (daysInclusive(start, end) > 366) {
      throw new Error('El periodo no puede pasar de un año. Divídelo si hace falta.');
    }
    const note = normalizeName(src.note || '');
    if (note.length > 280) throw new Error('La nota es demasiado larga');
    const id = src.id ? String(src.id) : null;
    if (id) assertId(id);
    return { id: id, start_date: start, end_date: end, note: note || null };
  }

  function validateVacation(input) {
    const src = input || {};
    if (!src.employee_id) throw new Error('Elige a la persona');
    assertId(src.employee_id);
    const span = validateVacationSpan(src);
    return {
      id: span.id,
      employee_id: String(src.employee_id),
      start_date: span.start_date,
      end_date: span.end_date,
      note: span.note
    };
  }

  function diasSchemaError() {
    const err = new Error('Faltan las tablas de festivos y vacaciones. Corre sql/10_festivos_y_vacaciones.sql en Supabase.');
    err.code = 'DIAS_SCHEMA';
    return err;
  }

  function isDiasSchemaError(err) {
    if (!err) return false;
    return err.code === 'DIAS_SCHEMA' || /10_festivos_y_vacaciones/.test(String(err.message || ''));
  }

  function payrollSchemaError() {
    const err = new Error('Falta la razón social. Corre sql/18_razon_social.sql en Supabase.');
    err.code = 'PAYROLL_SCHEMA';
    return err;
  }

  function isPayrollSchemaError(err) {
    if (!err) return false;
    return err.code === 'PAYROLL_SCHEMA' || /18_razon_social/.test(String(err.message || ''));
  }

  async function adminListPayrollPeople(code) {
    try {
      return await rpc('admin_list_payroll_people', { p_code: String(code || '') }) || [];
    } catch (err) {
      if (isMissingFunction(err)) throw payrollSchemaError();
      throw err;
    }
  }

  async function adminSetRazonSocial(code, employeeId, razon) {
    assertId(employeeId);
    const clean = String(razon || '').trim();
    if (clean && RAZONES_SOCIALES.indexOf(clean) === -1) {
      throw new Error('Esa razón social no está en la lista');
    }
    try {
      return await rpc('admin_set_razon_social', {
        p_code: String(code || ''),
        p_employee_id: employeeId,
        p_razon_social: clean || null
      });
    } catch (err) {
      if (isMissingFunction(err)) throw payrollSchemaError();
      throw err;
    }
  }

  function isOperationalArea(area) {
    const text = String(area || '').trim().toLocaleLowerCase('es');
    return text === 'operaciones' || text === 'producción' || text === 'produccion';
  }

  function parseTimeToMinutes(value) {
    const text = String(value || '');
    const match = text.match(/^(\d{1,2}):(\d{2})/);
    if (!match) return null;
    return Number(match[1]) * 60 + Number(match[2]);
  }

  function punchMinutesCdmx(iso) {
    const date = new Date(iso);
    if (Number.isNaN(date.getTime())) return null;
    const parts = new Intl.DateTimeFormat('en-GB', {
      timeZone: 'America/Mexico_City',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23'
    }).formatToParts(date);
    const hour = Number((parts.find(function (p) { return p.type === 'hour'; }) || {}).value);
    const minute = Number((parts.find(function (p) { return p.type === 'minute'; }) || {}).value);
    if (!Number.isFinite(hour) || !Number.isFinite(minute)) return null;
    return hour * 60 + minute;
  }

  function approvedOnDay(vacations, employeeId, ymd) {
    return (vacations || []).find(function (row) {
      return row && row.employee_id === employeeId
        && (row.status == null || row.status === 'approved')
        && String(row.start_date).slice(0, 10) <= ymd
        && String(row.end_date).slice(0, 10) >= ymd;
    }) || null;
  }

  function holidayOnDay(holidays, ymd) {
    return (holidays || []).find(function (row) {
      return String(row.holiday_date || row.day || '').slice(0, 10) === ymd;
    }) || null;
  }

  function buildDayHistory(opts) {
    const src = opts || {};
    const people = src.people || [];
    const punches = src.punches || [];
    const holidays = src.holidays || [];
    const vacations = src.vacations || [];
    const from = String(src.fromYmd || '').slice(0, 10);
    const to = String(src.toYmd || '').slice(0, 10);
    const today = String(src.todayYmd || todayCdmx()).slice(0, 10);
    const workplaceFilter = src.workplace || '';
    const employeeFilter = src.employeeId || '';
    const rows = [];
    if (!isYmd(from) || !isYmd(to) || from > to) return rows;

    const byPersonDay = {};
    punches.forEach(function (punch) {
      if (!punch || !punch.employee_id) return;
      const ymd = cdmxYmd(punch.timestamp);
      if (!ymd) return;
      const key = punch.employee_id + '|' + ymd;
      (byPersonDay[key] || (byPersonDay[key] = [])).push(punch);
    });

    people.forEach(function (person) {
      if (!person || !person.id) return;
      if (employeeFilter && person.id !== employeeFilter) return;
      eachYmd(from, to, function (ymd) {
        if (person.fecha_ingreso && ymd < String(person.fecha_ingreso).slice(0, 10)) return;
        const dayPunches = (byPersonDay[person.id + '|' + ymd] || []).slice()
          .sort(function (a, b) { return String(a.timestamp).localeCompare(String(b.timestamp)); });
        if (person.fecha_baja && ymd > String(person.fecha_baja).slice(0, 10) && !dayPunches.length) return;
        const labels = dayPunches.map(function (p) { return workplaceLabel(p); });
        if (workplaceFilter && labels.indexOf(workplaceFilter) === -1) return;

        const checkin = dayPunches.find(function (p) { return p.action === 'checkin'; }) || null;
        const checkout = dayPunches.slice().reverse().find(function (p) { return p.action === 'checkout'; }) || null;
        const lunchOut = dayPunches.find(function (p) { return p.action === 'lunch_out'; }) || null;
        const lunchIn = dayPunches.slice().reverse().find(function (p) { return p.action === 'lunch_in'; }) || null;
        const summary = summarizeDay(dayPunches);
        const holiday = holidayOnDay(holidays, ymd);
        const vacation = approvedOnDay(vacations, person.id, ymd);
        const dow = weekdayIndex(ymd);
        const weekend = dow === 0 || dow === 6;
        let status = 'Sin registro';
        let statusKind = 'miss';
        if (holiday) {
          status = 'Festivo: ' + (holiday.name || holiday.label || 'Festivo');
          statusKind = 'hol';
        } else if (vacation) {
          status = vacation.request_type === 'personal' ? 'Día personal' : 'Vacaciones';
          statusKind = vacation.request_type === 'personal' ? 'per' : 'vac';
        } else if (weekend) {
          status = checkin ? 'Descanso con checada' : 'Descanso';
          statusKind = 'hol';
        } else if (checkin) {
          status = 'Asistencia';
          statusKind = 'ok';
          const scheduled = parseTimeToMinutes(person.hora_entrada);
          const arrived = punchMinutesCdmx(checkin.timestamp);
          if (isOperationalArea(person.area) && scheduled != null && arrived != null && arrived > scheduled) {
            status = 'Retardo';
            statusKind = 'warn';
          }
        } else if (ymd > today) {
          status = 'Pendiente';
          statusKind = 'hol';
        } else if (ymd === today) {
          status = 'Sin entrada';
          statusKind = 'warn';
        } else {
          status = 'Falta';
          statusKind = 'bad';
        }

        rows.push({
          employee_id: person.id,
          employee_name: person.name,
          ymd: ymd,
          weekday: dow,
          checkin: checkin,
          lunch_out: lunchOut,
          lunch_in: lunchIn,
          checkout: checkout,
          punches: dayPunches,
          hours: summary.siteLabel,
          lunch: summary.meals ? summary.lunchLabel : null,
          workplace_in: checkin ? workplaceLabel(checkin) : null,
          workplace_out: checkout ? workplaceLabel(checkout) : null,
          workplaces: labels,
          status: status,
          statusKind: statusKind
        });
      });
    });
    return rows;
  }

  function isMissingRelation(err, name) {
    const blob = errText(err);
    const missing = err.status === 404
      || err.code === '42P01'
      || err.code === 'PGRST205'
      || /PGRST205/.test(blob)
      || /42P01/.test(blob)
      || /Could not find the table/i.test(blob)
      || /relation .+ does not exist/i.test(blob)
      || (/schema cache/i.test(blob) && /table/i.test(blob));
    if (!missing) return false;
    if (!name) return true;
    return new RegExp(name, 'i').test(blob);
  }

  async function listExcusedCalendar(employeeId, fromYmd, toYmd) {
    const from = assertYmdInRange(fromYmd, 'Fecha inválida');
    const to = assertYmdInRange(toYmd, 'Fecha inválida');
    if (from > to) throw new Error('Fecha inválida');
    if (employeeId) assertId(employeeId);
    const holidayPath = 'kiosk_holidays?select=holiday_date,name'
      + '&holiday_date=gte.' + from
      + '&holiday_date=lte.' + to
      + '&order=holiday_date.asc&limit=1000';
    try {
      const holidays = await request(holidayPath) || [];
      let vacations = [];
      if (employeeId) {
        try {
          if (state.adminCode) {
            vacations = await rpc('admin_approved_for_employee', {
              p_code: state.adminCode,
              p_employee_id: employeeId,
              p_from: from,
              p_to: to
            }) || [];
          } else {
            vacations = await rpc('kiosk_approved_for_employee', {
              p_token: state.employeeToken || state.employeePin,
              p_from: from,
              p_to: to
            }) || [];
          }
        } catch (err) {
          if (!isMissingFunction(err)) throw err;
          vacations = await request(
            'kiosk_approved_vacations?select=employee_id,start_date,end_date'
            + '&employee_id=eq.' + employeeId
            + '&start_date=lte.' + to
            + '&end_date=gte.' + from
            + '&limit=1000'
          ) || [];
        }
      }
      return { available: true, holidays: holidays, vacations: vacations };
    } catch (err) {
      if (isMissingRelation(err, 'kiosk_holidays') || isMissingRelation(err, 'kiosk_approved_vacations') || isMissingRelation(err, 'kiosk_vacation_requests')) {
        return { available: false, holidays: [], vacations: [] };
      }
      throw err;
    }
  }

  async function adminListHolidays(code) {
    try {
      return await rpc('admin_list_holidays', { p_code: String(code || '') }) || [];
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminSaveHoliday(code, input) {
    const clean = validateHoliday(input);
    try {
      const rows = await rpc('admin_save_holiday', {
        p_code: String(code || ''),
        p_id: clean.id,
        p_date: clean.holiday_date,
        p_name: clean.name
      });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminDeleteHoliday(code, id) {
    assertId(id);
    try {
      await rpc('admin_delete_holiday', { p_code: String(code || ''), p_id: id });
      return true;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminListVacations(code) {
    try {
      return await rpc('admin_list_vacations', { p_code: String(code || '') }) || [];
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminSaveVacation(code, input) {
    const clean = validateVacation(input);
    try {
      const rows = await rpc('admin_save_vacation', {
        p_code: String(code || ''),
        p_id: clean.id,
        p_employee_id: clean.employee_id,
        p_start: clean.start_date,
        p_end: clean.end_date,
        p_note: clean.note,
        p_type: input && input.request_type === 'personal' ? 'personal' : 'vacaciones',
        p_forzar: !!(input && input.forzar)
      });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminDeleteVacation(code, id) {
    assertId(id);
    try {
      await rpc('admin_delete_vacation', { p_code: String(code || ''), p_id: id });
      return true;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminListManagers(code) {
    try {
      return await rpc('admin_list_managers', { p_code: String(code || '') }) || [];
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminSetHireDate(code, employeeId, fecha) {
    assertId(employeeId);
    const clean = fecha ? assertYmdInRange(fecha, 'La fecha de ingreso no es válida') : null;
    try {
      const rows = await rpc('admin_set_fecha_ingreso', {
        p_code: String(code || ''),
        p_employee_id: employeeId,
        p_fecha: clean
      });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminEmployeeBalance(code, employeeId) {
    assertId(employeeId);
    try {
      const rows = await rpc('admin_employee_balance', {
        p_code: String(code || ''),
        p_employee_id: employeeId
      });
      const row = rows[0];
      if (row && row.admin_employee_balance) return row.admin_employee_balance;
      return row || null;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  function profileSchemaError() {
    const err = new Error('Falta la ficha del colaborador. Corre sql/15_perfil_colaborador.sql en Supabase.');
    err.code = 'PERFIL_SCHEMA';
    return err;
  }

  function unwrapProfile(row) {
    if (!row || typeof row !== 'object') return null;
    if (row.admin_employee_profile && typeof row.admin_employee_profile === 'object') return row.admin_employee_profile;
    if (row.admin_save_employee_profile && typeof row.admin_save_employee_profile === 'object') return row.admin_save_employee_profile;
    return row;
  }

  async function adminEmployeeProfile(code, employeeId) {
    assertId(employeeId);
    try {
      const rows = await rpc('admin_employee_profile', {
        p_code: String(code || ''),
        p_employee_id: employeeId
      });
      return unwrapProfile(rows[0]);
    } catch (err) {
      if (isMissingFunction(err)) throw profileSchemaError();
      throw err;
    }
  }

  async function adminSaveEmployeeProfile(code, input) {
    const clean = validateEmployeeProfile(input);
    try {
      const rows = await rpc('admin_save_employee_profile', {
        p_code: String(code || ''),
        p_employee_id: clean.id,
        p_name: clean.nombre,
        p_puesto: clean.puesto,
        p_area: clean.area,
        p_correo: clean.correo,
        p_manager_id: clean.manager_id,
        p_fecha_ingreso: clean.fecha_ingreso,
        p_estatus: clean.estatus,
        p_fecha_baja: clean.fecha_baja
      });
      return unwrapProfile(rows[0]);
    } catch (err) {
      if (isMissingFunction(err)) throw profileSchemaError();
      throw err;
    }
  }

  async function adminSetManager(code, employeeId, managerId) {
    assertId(employeeId);
    if (managerId) assertId(managerId);
    try {
      const rows = await rpc('admin_set_manager', {
        p_code: String(code || ''),
        p_employee_id: employeeId,
        p_manager_id: managerId || null
      });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function adminDecideVacation(code, id, decision, reason) {
    assertId(id);
    if (decision !== 'approved' && decision !== 'rejected') {
      throw new Error('La decisión tiene que ser aprobar o rechazar');
    }
    try {
      const rows = await rpc('admin_decide_vacation', {
        p_code: String(code || ''),
        p_id: id,
        p_decision: decision,
        p_reason: reason ? normalizeName(reason) : null
      });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  function normalizePortal(row) {
    const src = row || {};
    return {
      employee_id: src.employee_id || null,
      name: src.name || '',
      manager_name: src.manager_name || '',
      requests: asJsonArray(src.requests),
      team: asJsonArray(src.team),
      direct_reports: Number(src.direct_reports) || 0,
      balance: src.balance && typeof src.balance === 'object' ? src.balance : null,
      puesto: src.puesto || '',
      area: src.area || '',
      correo: src.correo || '',
      estatus: src.estatus || '',
      hora_entrada: src.hora_entrada || '',
      hora_salida: src.hora_salida || ''
    };
  }

  async function assertPinActive(pin) {
    try {
      const blocked = await rpc('kiosk_pin_blocked', { p_pin: String(pin || '') });
      if (blocked === true || blocked === 'true' || (Array.isArray(blocked) && blocked[0] === true)) {
        throw new Error('Esta persona está dada de baja. El PIN ya no entra al kiosko ni a Mi espacio.');
      }
    } catch (err) {
      if (err && /dada de baja/.test(String(err.message || ''))) throw err;
      if (isMissingFunction(err)) return;
      throw err;
    }
  }

  function bajaSchemaError() {
    const err = new Error('Falta la baja sin borrar. Corre sql/19_baja_sin_borrar.sql en Supabase.');
    err.code = 'BAJA_SCHEMA';
    return err;
  }

  function isBajaSchemaError(err) {
    if (!err) return false;
    return err.code === 'BAJA_SCHEMA' || /19_baja_sin_borrar/.test(String(err.message || ''));
  }

  const MOTIVOS_BAJA = [
    'Renuncia voluntaria',
    'Desvinculación',
    'Finalización de periodo de prueba'
  ];

  function normalizeMotivoBaja(motivo) {
    const clean = String(motivo || '').trim().replace(/\s+/g, ' ');
    if (!clean) throw new Error('Elige el motivo de la baja');
    if (MOTIVOS_BAJA.indexOf(clean) >= 0) return clean;
    if (clean === 'Otro' || clean.indexOf('Otro:') === 0) {
      const detalle = clean === 'Otro' ? '' : clean.slice(5).trim();
      if (detalle.length < 2) throw new Error('Escribe el motivo de la baja');
      const stored = 'Otro: ' + detalle;
      if (stored.length > 280) throw new Error('El motivo debe tener entre 2 y 280 caracteres');
      return stored;
    }
    throw new Error('El motivo tiene que ser Renuncia voluntaria, Desvinculación, Finalización de periodo de prueba u Otro');
  }

  async function adminDarDeBaja(code, employeeId, fecha, motivo) {
    assertId(employeeId);
    const cleanFecha = assertYmdInRange(fecha, 'Elige la fecha de baja');
    const cleanMotivo = normalizeMotivoBaja(motivo);
    try {
      return await rpc('admin_dar_de_baja', {
        p_code: String(code || ''),
        p_employee_id: employeeId,
        p_fecha_baja: cleanFecha,
        p_motivo: cleanMotivo
      });
    } catch (err) {
      if (isMissingFunction(err)) throw bajaSchemaError();
      throw err;
    }
  }

  async function adminReactivarEmpleado(code, employeeId) {
    assertId(employeeId);
    try {
      return await rpc('admin_reactivar_empleado', {
        p_code: String(code || ''),
        p_employee_id: employeeId
      });
    } catch (err) {
      if (isMissingFunction(err)) throw bajaSchemaError();
      throw err;
    }
  }

  async function adminEmployeeBaja(code, employeeId) {
    assertId(employeeId);
    try {
      const rows = await rpc('admin_employee_baja', {
        p_code: String(code || ''),
        p_employee_id: employeeId
      });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw bajaSchemaError();
      throw err;
    }
  }

  function appearsInPayrollPeriod(person, fromYmd, toYmd) {
    if (!person) return false;
    const ingreso = person.fecha_ingreso ? String(person.fecha_ingreso).slice(0, 10) : '';
    if (ingreso && ingreso > toYmd) return false;
    if (person.estatus === 'baja') {
      const baja = person.fecha_baja ? String(person.fecha_baja).slice(0, 10) : '';
      return !!(baja && baja >= fromYmd && baja <= toYmd);
    }
    return true;
  }

  function isInactiveEmployee(person) {
    return !!(person && person.estatus === 'baja');
  }

  async function vacationPortal(pin) {
    const clean = String(pin || '').trim();
    if (!isValidPin(clean)) throw new Error('Ingresa un PIN de 4 dígitos');
    try {
      const found = await verifyPin(clean);
      if (!found) throw new Error('PIN no encontrado');
      const rows = await rpc('vacation_portal', { p_pin: state.employeePin });
      if (!rows[0]) throw new Error('PIN no encontrado');
      const portal = normalizePortal(rows[0]);
      if (portal.estatus === 'baja') {
        throw new Error('Esta persona está dada de baja. El PIN ya no entra al kiosko ni a Mi espacio.');
      }
      return portal;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function vacationRequestCreate(pin, input) {
    const cleanPin = String(pin || '').trim();
    if (!isValidPin(cleanPin)) throw new Error('Ingresa un PIN de 4 dígitos');
    const clean = validateVacationSpan(input);
    try {
      const rows = await rpc('vacation_request_create', {
        p_pin: cleanPin,
        p_start: clean.start_date,
        p_end: clean.end_date,
        p_note: clean.note,
        p_type: input && input.request_type === 'personal' ? 'personal' : 'vacaciones'
      });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function vacationRequestCancel(pin, id) {
    const cleanPin = String(pin || '').trim();
    if (!isValidPin(cleanPin)) throw new Error('Ingresa un PIN de 4 dígitos');
    assertId(id);
    try {
      await rpc('vacation_request_cancel', { p_pin: cleanPin, p_id: id });
      return true;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function vacationManagerDecide(pin, id, decision, reason) {
    const cleanPin = String(pin || '').trim();
    if (!isValidPin(cleanPin)) throw new Error('Ingresa un PIN de 4 dígitos');
    assertId(id);
    if (decision !== 'approved' && decision !== 'rejected') {
      throw new Error('La decisión tiene que ser aprobar o rechazar');
    }
    try {
      const rows = await rpc('vacation_manager_decide', {
        p_pin: cleanPin,
        p_id: id,
        p_decision: decision,
        p_reason: reason ? normalizeName(reason) : null
      });
      return rows[0] || null;
    } catch (err) {
      if (isMissingFunction(err)) throw diasSchemaError();
      throw err;
    }
  }

  async function photoMatchesStoredHash(photoPath, expected) {
    if (!isPhotoPath(photoPath) || !isPhotoSha256(expected)) {
      return { checked: false, ok: false, detail: 'sin huella' };
    }
    const url = await signedPhotoUrl(photoPath);
    const res = await fetch(url);
    if (!res.ok) return { checked: true, ok: false, detail: 'no se pudo leer la foto' };
    const got = await sha256Hex(await res.arrayBuffer());
    const ok = got === expected;
    return { checked: true, ok, detail: ok ? 'coincide' : 'la foto no coincide con la huella guardada' };
  }

  async function compressPhotoFromVideo(video, deps) {
    const source = video || {};
    const size = fitPhotoSize(source.videoWidth, source.videoHeight, PHOTO_MAX_WIDTH);
    const maker = deps && deps.createCanvas ? deps.createCanvas : defaultCreateCanvas;
    const canvas = maker(size.width, size.height);
    const ctx = canvas.getContext('2d');
    if (!ctx || typeof ctx.drawImage !== 'function') {
      throw new Error('No se pudo preparar la foto. No se registró la asistencia.');
    }
    ctx.drawImage(source, 0, 0, size.width, size.height);
    let blob = await canvasToJpeg(canvas, PHOTO_JPEG_QUALITY);
    if (blob.size > PHOTO_MAX_BYTES) blob = await canvasToJpeg(canvas, 0.5);
    if (!blob || blob.size <= 0 || blob.size > PHOTO_MAX_BYTES || (blob.type && blob.type !== 'image/jpeg')) {
      throw new Error('La foto pesa demasiado. No se registró la asistencia.');
    }
    return blob;
  }

  return {
    SUPABASE_URL,
    DUPLICATE_WINDOW_MS,
    PHOTO_BUCKET,
    PHOTO_MAX_WIDTH,
    PHOTO_JPEG_QUALITY,
    PHOTO_MAX_BYTES,
    SIGNED_URL_SECONDS,
    AVISO_FOTO_VERSION,
    AVISO_FOTO,
    OFFICE_SITE_DEFAULT,
    RAZONES_SOCIALES,
    officeSite,
    haversineMeters,
    REVIEW_RULES,
    flagAttendanceForReview,
    workplaceLabel,
    workplaceForDay,
    workplaceClass,
    loadOfficeSite,
    formatCdmxTime,
    cdmxYmd,
    listRecordsRange,
    adminListPayrollPeople,
    adminSetRazonSocial,
    isPayrollSchemaError,
    MOTIVOS_BAJA,
    normalizeMotivoBaja,
    adminDarDeBaja,
    adminReactivarEmpleado,
    adminEmployeeBaja,
    isBajaSchemaError,
    appearsInPayrollPeriod,
    isInactiveEmployee,
    isOperationalArea,
    buildDayHistory,
    resetClientState,
    normalizeName,
    isValidPin,
    padPin,
    generateUniquePin,
    mapsUrl,
    readCoords,
    escapeAttr,
    isMissingFunction,
    isMissingLocationColumn,
    isMissingPhotoColumn,
    isMissingPhotoHashColumn,
    isPhotoPath,
    isPhotoSha256,
    sha256Hex,
    auditActionLabel,
    auditActorLabel,
    auditChangedKeys,
    attendancePhotoPath,
    fitPhotoSize,
    cameraErrorMessage,
    compressPhotoFromVideo,
    prepareAttendancePhoto,
    uploadAttendancePhoto,
    signedPhotoUrl,
    isAdminAuthError,
    isPinForbidden,
    listDirectory,
    cdmxDayBounds,
    formatCdmx,
    actionLabel,
    needsPhoto,
    isLunchAction,
    presenceFromAction,
    formatDuration,
    summarizeDay,
    todayCdmx,
    listRecords,
    fetchAttendance,
    verifyPin,
    registerAttendance,
    readLocation,
    adminList,
    adminAdd,
    adminSetPin,
    adminDelete,
    adminAuditHistory,
    adminVerifyAudit,
    photoMatchesStoredHash,
    isYmd,
    formatYmd,
    weekdayIndex,
    eachYmd,
    daysInclusive,
    statutoryHolidaysMx,
    indexHolidays,
    normalizeVacations,
    excuseForDay,
    rangesOverlap,
    tallyAttendance,
    summarizePeriod,
    validateHoliday,
    validateVacation,
    validateVacationSpan,
    vacationStatusLabel,
    vacationBlocksOverlap,
    describeBalance,
    validateEmployeeProfile,
    isDiasSchemaError,
    listExcusedCalendar,
    adminListHolidays,
    adminSaveHoliday,
    adminDeleteHoliday,
    adminListVacations,
    adminSaveVacation,
    adminDeleteVacation,
    adminListManagers,
    adminSetManager,
    adminSetHireDate,
    adminEmployeeBalance,
    adminEmployeeProfile,
    adminSaveEmployeeProfile,
    adminDecideVacation,
    vacationPortal,
    vacationRequestCreate,
    vacationRequestCancel,
    vacationManagerDecide
  };
});
