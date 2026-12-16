'use strict';
/* Panel del servidor de medios. Todo el texto con datos de afuera (nombres de torrents,
   mensajes de las apps) se inserta con textContent: nunca como HTML. */

// ---------- utilidades ----------
const $ = (s, r = document) => r.querySelector(s);
function h(tag, props, ...hijos) {
  const el = document.createElement(tag);
  if (props) for (const [k, v] of Object.entries(props)) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k === 'text') el.textContent = v;
    else if (k === 'style') Object.assign(el.style, v);
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of hijos.flat(Infinity)) {
    if (c == null || c === false) continue;
    el.append(c instanceof Node ? c : String(c));
  }
  return el;
}
const poner = (el, ...hijos) => { el.replaceChildren(...hijos.flat(Infinity).filter(x => x != null && x !== false)); };

const nf1 = new Intl.NumberFormat('es-AR', { maximumFractionDigits: 1 });
const nf0 = new Intl.NumberFormat('es-AR', { maximumFractionDigits: 0 });
function bytes(n) {
  if (n == null || isNaN(n)) return '—';
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  let i = 0;
  while (Math.abs(n) >= 1024 && i < u.length - 1) { n /= 1024; i++; }
  return (i >= 2 ? nf1 : nf0).format(n) + ' ' + u[i];
}
const vel = n => (n == null ? '—' : bytes(n) + '/s');
function duracion(seg) {
  if (seg == null || seg < 0 || seg >= 8640000) return '∞';
  const d = Math.floor(seg / 86400), hs = Math.floor(seg % 86400 / 3600), m = Math.floor(seg % 3600 / 60);
  if (d) return `${d} d ${hs} h`;
  if (hs) return `${hs} h ${m} min`;
  return m ? `${m} min` : `${Math.round(seg)} s`;
}
function fecha(iso) {
  if (!iso) return '—';
  const d = new Date(iso);
  return isNaN(d) ? iso : d.toLocaleString('es-AR', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
}
function hace(iso) {
  if (!iso) return '';
  const s = (Date.now() - new Date(iso).getTime()) / 1000;
  if (s < 50) return 'recién';
  if (s < 3600) return `hace ${Math.round(s / 60)} min`;
  if (s < 86400) return `hace ${Math.round(s / 3600)} h`;
  return `hace ${Math.round(s / 86400)} días`;
}
const plural = (n, uno, varios) => `${n} ${n === 1 ? uno : varios}`;
const cuentaCorta = c => (c || '').replace(/^NT AUTHORITY\\/i, '').replace(/^.*\\/, '');

// ---------- API ----------
let caido = false;
function panelCaido() {
  if (caido) return;
  caido = true;
  $('#caido').hidden = false;
}
// Desde afuera (celular, datos moviles) un pedido que falla no significa que el panel se cerro: la pantalla se
// bloqueo, cambio la red o zrok tuvo un corte. Se avisa "reconectando" y se sigue intentando solo.
let fallasRed = 0;
function reconectando(si) {
  fallasRed = si ? fallasRed + 1 : 0;
  const b = $('#reconectando');
  if (b) b.hidden = !si;
}
async function api(ruta, opciones = {}) {
  if (caido) throw new Error('Sin conexión con el panel');
  let r;
  try {
    r = await fetch(ruta, { credentials: 'same-origin', cache: 'no-store', ...opciones, headers: { 'X-Panel': '1', 'Content-Type': 'application/json' } });
  } catch (e) {
    if (cfg.remoto) { reconectando(true); throw new Error('Sin conexión con la PC, reintentando…'); }
    panelCaido(); throw new Error('Sin conexión con el panel');
  }
  // el tunel (zrok o tailscale serve) contesta 502/504 cuando el panel o la PC no responden
  if (cfg.remoto && (r.status === 502 || r.status === 504)) { reconectando(true); throw new Error('La PC no responde, reintentando…'); }
  if (cfg.remoto && fallasRed) reconectando(false);
  if (r.status === 401 && cfg.remoto) { location.href = '/entrar'; throw new Error('Hay que entrar de nuevo'); }
  if (r.status === 403) { panelCaido(); throw new Error('La sesión del panel venció'); }
  const txt = await r.text();
  let j = null;
  try { j = JSON.parse(txt); } catch { /* texto plano */ }
  if (!r.ok) throw new Error((j && j.error) || txt || `HTTP ${r.status}`);
  return j;
}
// Desde afuera solo algunas acciones: lo que pide permiso de administrador (nadie lo puede aceptar a
// distancia) o borra para siempre queda para la PC de casa. El panel lo vuelve a chequear del lado del servidor.
function soloCasa(tipo, op) {
  if (!cfg.remoto) return false;
  const ok = cfg.accionesRemotas || [];
  return !(ok.includes(tipo) || (op && ok.includes(`${tipo}:${op}`)));
}
const TITULO_CASA = 'Solo desde la PC de casa';
const accion = cuerpo => soloCasa(cuerpo.tipo, cuerpo.op)
  ? Promise.resolve({ ok: false, codigo: 'solo-en-casa' })
  : api('/api/accion', { method: 'POST', body: JSON.stringify(cuerpo) });

// ---------- datos de la instalacion (salen de config.local.json via /api/config) ----------
let cfg = {
  raiz: '', bat: 'Panel-Media.bat', proteger: 'Proteger-Scripts.bat', archivoKeyJellyfin: 'secretos\\jellyfin-api.txt',
  carpetas: { peliculas: 'Movies', series: 'Shows', descargas: 'Descargas' },
  ipServidor: '', redLocal: '', usuarioDescargas: 'media', tareaQbit: 'qBittorrent (media)',
  zrok: false, diasVisto: 60, umbralPct: 80, puertos: {}, web: {}
};
async function cargarConfig() {
  // Desde afuera, un 401 manda a la pantalla de entrada: se sabe que es remoto por la direccion
  if (location.hostname !== '127.0.0.1') cfg.remoto = true;
  try { cfg = { ...cfg, ...(await api('/api/config')) }; } catch { /* quedan los valores por defecto */ }
  $('#caido-bat').textContent = cfg.bat;
  const q = $('#abrir-qbit');
  if (cfg.web.qbittorrent && !cfg.remoto) { q.href = cfg.web.qbittorrent; q.hidden = false; }
  if (cfg.remoto) modoRemoto();
}
function modoRemoto() {
  document.body.classList.add('remoto');
  document.body.prepend(h('div', { id: 'reconectando', class: 'reconectando', hidden: true, role: 'status' },
    h('span', { class: 'girando' }), ' Sin conexión con la PC · reintentando solo…'));
  const vence = cfg.sesionVence ? new Date(cfg.sesionVence) : null;
  $('.barra .sub').textContent = 'Desde afuera' + (vence ? ` · sesión hasta el ${vence.toLocaleDateString('es-AR')}` : '');
  $('.barra-der').prepend(h('span', { class: 'pill pill-remoto', text: 'Desde afuera' }));
  $('.barra-der').append(h('button', { class: 'btn', text: 'Salir', onclick: salirRemoto }));
  $('main').prepend(h('p', { class: 'nota info', text: 'Estás entrando desde afuera: podés mirar todo y hacer lo que no pide permiso de administrador ni borra para siempre. Lo demás aparece desactivado y se hace desde la PC de casa.' }));
  const m = $('#btn-mantenimiento');
  m.disabled = true; m.title = TITULO_CASA + ' (pide permiso de administrador)';
  const rb = $('#btn-respaldo');
  rb.disabled = true; rb.title = TITULO_CASA;
  poner($('#caido > div'), h('h2', { text: 'Se perdió la conexión con el panel' }),
    h('p', { text: 'La PC puede estar apagada, sin sesión iniciada o sin internet. Probá recargar la página en un rato.' }));
}
async function salirRemoto() {
  try { await api('/salir', { method: 'POST', body: '{}' }); } catch { /* igual se va */ }
  location.href = '/entrar';
}

// ---------- estado compartido ----------
const datos = { estado: null, salud: null, diag: null, espacio: null, amenazas: null, ingesta: null, respaldo: null };
const ocupados = new Set();          // botones con una accion en curso
const seleccion = new Set();         // claves de candidatos tildados
let verTodo = false;

// ---------- avisos flotantes ----------
function toast(tipo, titulo, detalle, { fijo = false, hijos = [] } = {}) {
  const t = h('div', { class: `toast ${tipo}` },
    h('b', { text: titulo }),
    detalle ? h('div', { class: 'det', text: detalle }) : null,
    hijos.length ? h('div', { class: 'acciones' }, hijos) : null);
  $('#toasts').append(t);
  if (!fijo) setTimeout(() => t.remove(), tipo === 'error' ? 12000 : 6000);
  return t;
}

// ---------- confirmacion ----------
function confirmar({ titulo, cuerpo, boton = 'Confirmar', peligro = false, uac = false, palabra = null }) {
  const dlg = $('#dlg');
  $('#dlg-titulo').textContent = titulo;
  poner($('#dlg-cuerpo'), cuerpo,
    uac ? h('div', { class: 'uac' }, h('span', { text: '🛡' }), h('span', { text: 'Windows te va a pedir permiso de administrador. Si cancelás ahí, no se cambia nada.' })) : null);
  const si = $('#dlg-si'), lbl = $('#dlg-palabra-lbl'), inp = $('#dlg-palabra');
  si.textContent = boton;
  si.className = 'btn ' + (peligro ? 'btn-peligro' : 'btn-primario');
  lbl.hidden = !palabra;
  inp.value = '';
  const normal = s => s.trim().normalize('NFD').replace(/\p{Mn}/gu, '').toUpperCase();
  const validar = () => { si.disabled = !!palabra && normal(inp.value) !== palabra; };
  if (palabra) $('#dlg-palabra-txt').textContent = `Escribí ${palabra} para confirmar`;
  inp.oninput = validar;
  validar();
  dlg.returnValue = '';
  dlg.showModal();
  (palabra ? inp : $('#dlg-no')).focus();
  return new Promise(res => dlg.addEventListener('close', () => res(dlg.returnValue === 'si'), { once: true }));
}
function mostrar(titulo, cuerpo) {
  const dlg = $('#dlg');
  $('#dlg-titulo').textContent = titulo;
  poner($('#dlg-cuerpo'), cuerpo);
  $('#dlg-palabra-lbl').hidden = true;
  $('#dlg-si').textContent = 'Cerrar';
  $('#dlg-si').className = 'btn btn-primario';
  $('#dlg-si').disabled = false;
  $('#dlg-no').hidden = true;
  dlg.showModal();
  dlg.addEventListener('close', () => { $('#dlg-no').hidden = false; }, { once: true });
}

// ---------- ejecutar una accion confirmada ----------
const MENSAJES = {
  'uac-cancelado': 'Cancelaste el permiso de Windows: no se cambió nada.',
  'no-arranco': 'Windows lo intentó, pero no quedó funcionando.',
  'sin-respuesta': 'No hubo respuesta en 5 minutos.',
  'csv-cambio': 'La lista de candidatos cambió desde que la abriste. Ya se recargó: revisala y volvé a confirmar.',
  'ocupado': 'Ya hay un borrado o una regeneración de la lista en curso.',
  'no-aplica': 'Esa acción no corresponde para esto.',
  'cuenta': 'Windows no dejó cambiar la cuenta del servicio.',
  'no-es-amenaza': 'Ese torrent ya no figura como amenaza (puede que ya se haya quitado). Se recargó la lista.',
  'ingesta-no-esta': 'Ya no está en esa carpeta (quizás lo moviste a mano). La lista se actualiza en el próximo barrido de la ingesta.',
  'cancelado': 'Se canceló: no se borró nada.',
  'solo-en-casa': 'Esto se hace solo desde la PC de casa (pide permiso de administrador o borra para siempre).',
  'respaldo-sin-configurar': 'El respaldo no está configurado: corré Configurar-Respaldo.bat en la carpeta del servidor.',
  'respaldo-permiso': 'Windows no dejó arrancar la tarea "Media - Respaldo" con tu usuario: volvé a correr Configurar-Respaldo.bat.'
};
async function ejecutar(clave, cuerpo, titulo, { alTerminar, mostrarSalida = false } = {}) {
  ocupados.add(clave);
  renderServicios();
  let r;
  try { r = await accion(cuerpo); }
  catch (e) { ocupados.delete(clave); renderServicios(); toast('error', titulo, e.message); return; }
  if (!r.ok) {
    ocupados.delete(clave); renderServicios();
    toast('error', titulo, [MENSAJES[r.codigo], r.mensaje].filter(Boolean).join(' ') || 'No se pudo.');
    if (r.codigo === 'csv-cambio') cargarEspacio();
    return;
  }
  if (!r.trabajo) {
    ocupados.delete(clave);
    toast('ok', titulo, r.mensaje || 'Listo.');
    if (alTerminar) alTerminar(r);
    refrescarPronto();
    return;
  }
  const t = toast('info', titulo, 'En curso…', { fijo: true });
  t.querySelector('b').prepend(h('span', { class: 'girando' }), ' ');
  const seguir = async () => {
    let j;
    try { j = await api('/api/trabajo?id=' + r.trabajo); } catch { if (!caido) setTimeout(seguir, 3000); return; }
    if (j.estado === 'corriendo') { setTimeout(seguir, 2000); return; }
    ocupados.delete(clave);
    t.remove();
    const ok = j.estado === 'ok';
    const det = ok ? 'Listo.' : [MENSAJES[j.codigo] || 'Falló.', j.mensaje].filter(Boolean).join(' ');
    const hijos = j.salida ? [h('button', { class: 'btn btn-chico', text: 'Ver detalle', onclick: () => mostrar(titulo, h('pre', { text: j.salida })) })] : [];
    toast(ok ? 'ok' : 'error', titulo, det, { fijo: mostrarSalida && !!j.salida, hijos });
    if (mostrarSalida && j.salida) mostrar(titulo, h('pre', { text: j.salida }));
    if (alTerminar) alTerminar(j);
    refrescarPronto();
  };
  setTimeout(seguir, 1500);
}
// Despues de una accion: el panel vuelve a medir lo que pudo cambiar (llega solo con el sondeo)
function refrescarPronto() { revisar('estado', 'salud', 'diagnostico'); }

// ---------- KPIs ----------
function estadoServicio(s) {
  if (s.tipo === 'contenedor') {
    if (!s.docker) return ['falla', 'Docker Desktop cerrado'];
    if (!s.motor) return ['aviso', 'Docker arrancando…'];
    if (s.contenedor !== 'running') return ['falla', s.contenedor ? `Contenedor ${s.contenedor}` : 'Contenedor detenido'];
  }
  switch (s.estado) {
    case 'Running':
      if (s.responde === false) return ['falla', s.tipo === 'tunel' ? 'No responde desde internet' : 'Corre pero no responde'];
      if (s.responde == null) return ['ok', 'Corriendo'];
      return ['ok', s.tipo === 'tunel' ? 'Responde desde internet' : 'Funcionando'];
    case 'Apagado': return ['ok', 'Apagado: se prende cuando haga falta'];
    case 'StartPending': return ['aviso', 'Arrancando…'];
    case 'StopPending': return ['aviso', 'Deteniéndose…'];
    case 'NoExiste': return ['falla', 'No está instalado como servicio'];
    default: return ['falla', 'Detenido'];
  }
}
function renderKpis() {
  const e = datos.estado;
  if (!e) return;
  const serv = e.servicios;
  const bien = serv.filter(s => estadoServicio(s)[0] === 'ok' && s.cuentaOk).length;
  const d = e.descargas, g = d.grupos || {};
  const remotos = e.reproducciones.filter(r => r.remoto).length;
  const dsk = e.disco;
  const guardian = dsk.guardian || {};
  const frenado = guardian.instalado && guardian.pausado;
  const nivelDisco = frenado || dsk.pct >= dsk.umbral ? 'falla' : dsk.pct >= dsk.umbral - 10 ? 'aviso' : '';
  const kpi = (tit, val, sub, extra, nivel) => h('div', { class: 'kpi' },
    h('div', { class: 'k-tit' }, nivel ? h('span', { class: 'punto ' + nivel }) : null, tit),
    h('div', { class: 'k-val' }, val), h('div', { class: 'k-sub', text: sub }), extra);
  const md = h('div', { class: 'mini-barra ' + nivelDisco }, h('div', { style: { width: dsk.pct + '%' } }));
  poner($('#kpis'),
    kpi('Servicios', [`${bien}`, h('small', { text: ` / ${serv.length}` })], bien === serv.length ? 'todo funcionando' : `${serv.length - bien} con problemas`, null, bien === serv.length ? 'ok' : 'falla'),
    kpi('Descargas', [`${g.bajando || 0}`, h('small', { text: ' bajando' })],
      [g.trabadas ? `${g.trabadas} trabada${g.trabadas > 1 ? 's' : ''}` : null, g.enCola ? `${g.enCola} en cola` : null, `${g.compartiendo || 0} compartiendo`].filter(Boolean).join(' · '),
      null, d.ok ? (g.trabadas ? 'aviso' : 'ok') : 'falla'),
    kpi('qBittorrent', ['↓ ', vel(d.bajada)], `↑ ${vel(d.subida)}`, null, d.ok ? 'ok' : 'falla'),
    kpi(e.red ? `Red (${e.red.placa})` : 'Red', e.red ? ['↓ ', vel(e.red.bajada)] : '—',
      e.red ? `↑ ${vel(e.red.subida)} · enlace ${nf0.format((e.red.enlace || 0) / 1e6)} Mbps` : 'sin placa activa'),
    kpi('Reproduciendo', [`${e.reproducciones.length}`, h('small', { text: e.reproducciones.length === 1 ? ' persona' : ' personas' })],
      e.reproducciones.length ? (remotos ? `${remotos} desde afuera${cfg.zrok ? ' (zrok)' : ''}` : 'todos en casa') : 'nadie está mirando'),
    kpi('Disco D:', [`${dsk.pct}%`, h('small', { text: ' usado' })], frenado ? `${bytes(dsk.libre)} libres: descargas detenidas hasta tener ${guardian.reanudarGB} GB` : `${bytes(dsk.libre)} libres de ${bytes(dsk.total)}`, md, nivelDisco || 'ok'));

  const rep = e.reproducciones;
  poner($('#reproducciones'), rep.length ? h('div', { class: 'repro' }, rep.map(r => h('span', { class: 'chip' },
    h('span', { class: 'punto ' + (r.remoto ? 'info' : 'ok') }),
    h('b', { text: r.usuario || '—' }), h('span', { text: r.titulo || '' }),
    h('span', { class: 'tenue', text: [r.cliente, r.metodo === 'Transcode' ? `convirtiendo${r.bitrate ? ' a ' + nf1.format(r.bitrate / 1e6) + ' Mbps' : ''}` : r.metodo === 'DirectPlay' ? 'directo' : r.metodo, r.remoto ? 'desde afuera' : 'en casa', r.pausado ? 'en pausa' : null].filter(Boolean).join(' · ') })))) : null);
}

// ---------- servicios ----------
function botonesServicio(s) {
  const b = [];
  const ocupado = k => ocupados.has(k);
  const btn = (texto, clave, fn, primario, tipo) => {
    const casa = soloCasa(tipo);
    return h('button', { class: 'btn btn-chico' + (primario && !casa ? ' btn-primario' : ''), text: ocupado(clave) ? '…' : texto, disabled: ocupado(clave) || casa || null, title: casa ? TITULO_CASA : null, onclick: fn });
  };
  const enCasa = datos.estado ? datos.estado.reproducciones.length : 0;
  if (s.tipo === 'servicio') {
    const corriendo = s.estado === 'Running';
    const op = corriendo ? 'reiniciar' : 'iniciar';
    b.push(btn(corriendo ? 'Reiniciar' : 'Iniciar', s.id + ':svc', async () => {
      const ok = await confirmar({
        titulo: `${corriendo ? 'Reiniciar' : 'Iniciar'} ${s.nombre}`, uac: true, boton: corriendo ? 'Reiniciar' : 'Iniciar',
        cuerpo: h('div', {},
          h('p', { text: corriendo ? `Se reinicia el servicio de Windows de ${s.nombre}. Durante unos segundos no responde.` : `Se inicia el servicio de Windows de ${s.nombre}.` }),
          s.id === 'jellyfin' && corriendo && enCasa ? h('p', { class: 'cuenta-mal', text: `Ahora hay ${plural(enCasa, 'persona mirando', 'personas mirando')}: se le${enCasa > 1 ? 's' : ''} va a cortar.` }) : null)
      });
      if (ok) ejecutar(s.id + ':svc', { tipo: 'servicio', objetivo: s.id, op }, `${s.nombre}: ${corriendo ? 'reiniciar' : 'iniciar'}`);
    }, !corriendo, 'servicio'));
    if (!s.cuentaOk && s.estado !== 'NoExiste') b.push(btn('Corregir cuenta', s.id + ':cuenta', () => corregirCuenta(s.id, s.nombre, s.cuenta, s.cuentaEsperada), true, 'servicio'));
  }
  if (s.tipo === 'tarea') {
    const corriendo = s.estado === 'Running';
    b.push(btn(corriendo ? 'Reiniciar' : 'Iniciar', 'qbit', async () => {
      const ok = await confirmar({
        titulo: `${corriendo ? 'Reiniciar' : 'Iniciar'} qBittorrent`, uac: true, boton: corriendo ? 'Reiniciar' : 'Iniciar',
        cuerpo: h('p', { text: corriendo
          ? `Se le pide a qBittorrent que se cierre ordenadamente (guarda el estado de los torrents) y se vuelve a abrir con la tarea "${cfg.tareaQbit}". Las descargas se pausan unos segundos.`
          : `Se inicia la tarea "${cfg.tareaQbit}", que lo abre con el usuario restringido ${cfg.usuarioDescargas}.` })
      });
      if (ok) ejecutar('qbit', { tipo: 'tarea', objetivo: 'qbittorrent', op: corriendo ? 'reiniciar' : 'iniciar' }, `qBittorrent: ${corriendo ? 'reiniciar' : 'iniciar'}`);
    }, !corriendo, 'tarea'));
    if (s.propias && s.propias.length) b.push(btn('Cerrar copia personal', 'qbit-copia', cerrarCopiaQbit, true, 'qbit-cerrar-copia'));
  }
  if (s.tipo === 'tunel' && s.interruptor) {
    const k = s.id + ':interruptor';
    if (s.interruptor.prendido) {
      b.push(btn('Apagar', k, () => interruptorZrok(s, false), true, 'zrok-interruptor'));
      b.push(btn('24 h más', k, () => interruptorZrok(s, true), false, 'zrok-interruptor'));
    } else b.push(btn('Prender 24 h', k, () => interruptorZrok(s, true), false, 'zrok-interruptor'));
  }
  if (s.tipo === 'tunel' && s.estado !== 'Running' && s.estado !== 'Apagado') b.push(btn('Iniciar', s.id, () => iniciarTunel(s.id, s.nombre), true, 'tarea'));
  if (s.tipo === 'contenedor') {
    if (!s.docker) b.push(btn('Abrir Docker Desktop', 'docker', abrirDocker, true, 'docker-abrir'));
    else if (s.motor && s.contenedor !== 'running') b.push(btn('Iniciar', s.id, () => contenedor(s.id, 'iniciar'), true, 'contenedor'));
    else if (s.motor) b.push(btn('Reiniciar', s.id, () => contenedor(s.id, 'reiniciar'), s.responde === false, 'contenedor'));
  }
  // Los enlaces "Abrir" van a 127.0.0.1 de la PC: desde el celular no llevan a ningun lado
  if (s.web && !cfg.remoto) b.push(h('a', { class: 'btn btn-chico btn-link', href: s.web, target: '_blank', rel: 'noopener', text: 'Abrir' }));
  return h('div', { class: 'acciones' }, b);
}
async function corregirCuenta(id, nombre, actual, esperada) {
  const ok = await confirmar({
    titulo: `Corregir la cuenta de ${nombre}`, uac: true, boton: 'Corregir y reiniciar',
    cuerpo: h('div', {},
      h('p', {}, `${nombre} corre como `, h('b', { text: actual || '(desconocida)' }), '. Se cambia a ', h('b', { text: esperada }), ' y se reinicia.'),
      h('p', { class: 'tenue', text: `Es la cuenta con permisos limitados que se eligió al instalar: solo puede tocar ${cfg.raiz || 'la carpeta del servidor'}, no tus documentos. A veces un instalador la vuelve a cambiar al actualizar.` }))
  });
  if (ok) ejecutar(id + ':cuenta', { tipo: 'servicio', objetivo: id, op: 'cuenta' }, `${nombre}: corregir cuenta`);
}
async function cerrarCopiaQbit() {
  const ok = await confirmar({
    titulo: 'Cerrar la copia personal de qBittorrent', boton: 'Cerrarla',
    cuerpo: h('div', {},
      h('p', { text: 'Hay una copia de qBittorrent abierta con tu usuario (probablemente desde el menú Inicio).' }),
      h('p', { class: 'tenue', text: `Esa copia no usa la configuración del servidor y descarga con tus permisos, así que puede tocar tus documentos. La copia buena es la que corre como ${cfg.usuarioDescargas}.` }))
  });
  if (ok) ejecutar('qbit-copia', { tipo: 'qbit-cerrar-copia' }, 'Cerrar la copia personal de qBittorrent');
}
function fechaHora(iso) {
  const d = new Date(iso);
  return isNaN(d) ? iso : d.toLocaleString('es-AR', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
}
async function interruptorZrok(s, prender) {
  const app = s.app || s.nombre.replace(/^Tunel /, '');
  const ok = await confirmar({
    titulo: prender ? `Publicar ${app} en internet por 24 h` : `Sacar ${app} de internet`, boton: prender ? 'Prender' : 'Apagar',
    cuerpo: prender
      ? h('div', {},
          h('p', { text: `Se publica ${app} por zrok, para entrar desde una tele o un aparato sin Tailscale. Se apaga solo en 24 horas (o antes, con "Apagar").` }),
          h('p', { class: 'tenue', text: 'Mientras esté prendido, cualquiera que tenga la dirección llega a la pantalla de entrada de ' + app + ' (sigue pidiendo usuario y clave), y lo que se mire cuenta para los 5 GB diarios de zrok. Tarda unos 20 segundos en quedar arriba.' }))
      : h('p', { text: `Se corta el túnel de zrok y ${app} queda solo para tu casa y Tailscale.` })
  });
  if (ok) ejecutar(s.id + ':interruptor', { tipo: 'zrok-interruptor', objetivo: app, op: prender ? 'prender' : 'apagar', horas: 24 }, `zrok de ${app}: ${prender ? 'prender' : 'apagar'}`);
}
async function iniciarTunel(id, nombre) {
  const ok = await confirmar({
    titulo: `Iniciar ${nombre}`, uac: true, boton: 'Iniciar',
    cuerpo: h('div', {},
      h('p', { text: `Se inicia la tarea programada "${id.replace('zrok-', 'zrok ').replace(/\b\w/g, c => c.toUpperCase()).replace('Zrok', 'zrok')}".` }),
      h('p', { class: 'tenue', text: 'Los túneles no se reinician a la fuerza: si se cortan mal dejan el nombre ocupado y los reintentos rápidos dan error 429. Si el proceso está corriendo pero no responde, conviene esperar unos minutos: se reconecta solo.' }))
  });
  if (ok) ejecutar(id, { tipo: 'tarea', objetivo: id, op: 'iniciar' }, `${nombre}: iniciar`);
}
const CONTENEDORES = {
  seerr: {
    nombre: 'Seerr',
    iniciar: 'Se inicia el contenedor seerr en Docker Desktop.',
    reiniciar: 'Se reinicia el contenedor seerr en Docker Desktop. La página de pedidos no responde durante unos 20 segundos.'
  },
  flaresolverr: {
    nombre: 'FlareSolverr',
    iniciar: 'Se inicia el contenedor flaresolverr en Docker Desktop.',
    reiniciar: 'Se reinicia el contenedor flaresolverr (unos 10 segundos) con su misma configuración: no se cambia nada de cómo está armado. Sirve cuando su Chrome interno se cuelga ("cannot connect to chrome"). Mientras reinicia, fallan las búsquedas en los indexadores que dependen de él.'
  }
};
async function contenedor(id, op) {
  const c = CONTENEDORES[id];
  const usan = id === 'flaresolverr' && datos.diag ? ((datos.diag.chequeos.find(x => x.id === 'flaresolverr') || {}).datos || {}).usan || [] : [];
  const ok = await confirmar({
    titulo: `${op === 'iniciar' ? 'Iniciar' : 'Reiniciar'} ${c.nombre}`, boton: op === 'iniciar' ? 'Iniciar' : 'Reiniciar',
    cuerpo: h('div', {}, h('p', { text: c[op] }), usan.length ? h('p', { class: 'tenue', text: 'Indexadores que lo usan: ' + usan.join(', ') + '.' }) : null)
  });
  if (ok) ejecutar(id, { tipo: 'contenedor', objetivo: id, op }, `${c.nombre}: ${op}`);
}
const seerr = op => contenedor('seerr', op);
async function abrirDocker() {
  const ok = await confirmar({
    titulo: 'Abrir Docker Desktop', boton: 'Abrir',
    cuerpo: h('p', { text: 'Se abre Docker Desktop con tu usuario. Tarda uno o dos minutos en arrancar; después el contenedor de Seerr se levanta solo.' })
  });
  if (ok) ejecutar('docker', { tipo: 'docker-abrir' }, 'Abrir Docker Desktop');
}

function renderServicios() {
  const e = datos.estado;
  if (!e) return;
  const ver = (datos.salud && datos.salud.versiones) || {};
  const verDe = { jellyfin: ver.jellyfin, radarr: ver.radarr, sonarr: ver.sonarr, prowlarr: ver.prowlarr, bazarr: ver.bazarr, qbittorrent: ver.qbittorrent, seerr: ver.seerr };
  const filas = e.servicios.map(s => {
    const [nivel, texto] = estadoServicio(s);
    let cuenta;
    if (s.tipo === 'tarea') cuenta = s.cuentaOk ? h('span', { text: s.cuentaEsperada, title: 'Corre como otro usuario (sin admin no se puede leer cuál, pero no es el tuyo)' }) : h('span', { class: 'cuenta-mal', text: `tu usuario (debería ser ${s.cuentaEsperada})` });
    else if (s.tipo === 'contenedor') cuenta = h('span', { class: 'tenue', text: 'Docker (tu sesión)' });
    else if (s.tipo === 'tunel') cuenta = h('span', { text: 'LocalService' });
    else cuenta = s.cuentaOk ? h('span', { text: cuentaCorta(s.cuenta) }) : h('span', { class: 'cuenta-mal', text: s.estado === 'NoExiste' ? '—' : `${cuentaCorta(s.cuenta)} (debería ser ${cuentaCorta(s.cuentaEsperada)})` });
    const tipo = { servicio: 'servicio', tarea: 'tarea', tunel: 'túnel', contenedor: 'Docker' }[s.tipo];
    return h('tr', {},
      h('td', {}, h('div', { class: 'nombre-app', text: s.nombre.replace(/^Tunel/, 'Túnel') }), h('div', { class: 'tenue chico', text: tipo + (verDe[s.id] ? ' · ' + String(verDe[s.id]).replace(/^v/, '') : '') })),
      h('td', {}, h('span', { class: 'estado-celda' }, h('span', { class: 'punto ' + nivel }), texto),
        s.tipo === 'tunel' && s.interruptor && s.interruptor.prendido ? h('div', { class: 'tenue chico', text: 'Publicado hasta el ' + fechaHora(s.interruptor.hasta) + ' · se apaga solo' }) : null,
        s.tipo === 'tunel' && s.interruptor && !s.interruptor.prendido ? h('div', { class: 'tenue chico', text: 'En casa y en el celular se entra por Tailscale' }) : null,
        s.tipo === 'tunel' && s.ms ? h('div', { class: 'tenue chico', text: `${nf1.format(s.ms / 1000)} s desde internet` }) : null),
      h('td', {}, cuenta),
      h('td', { class: 'acc' }, botonesServicio(s)));
  });
  poner($('#servicios'), h('div', { class: 'tabla-scroll' }, h('table', {},
    h('thead', {}, h('tr', {}, h('th', { text: 'App' }), h('th', { text: 'Estado' }), h('th', { text: 'Cuenta' }), h('th', { class: 'n', text: '' }))),
    h('tbody', {}, filas))));
}

// ---------- descargas ----------
const ESTADOS_TORRENT = {
  downloading: 'Bajando', forcedDL: 'Bajando (forzado)', metaDL: 'Buscando datos', forcedMetaDL: 'Buscando datos', stalledDL: 'Trabada', queuedDL: 'En cola',
  pausedDL: 'Pausada', stoppedDL: 'Detenida', pausedUP: 'Detenida', stoppedUP: 'Detenida', checkingDL: 'Verificando', allocating: 'Reservando espacio', moving: 'Moviendo', error: 'Error', missingFiles: 'Faltan archivos'
};
function traducirCola(m) {
  if (/stalled with no connections/i.test(m)) return 'Trabada: nadie la está compartiendo ahora (0 conexiones).';
  if (/Manual Import required/i.test(m)) return 'Hay que importarla a mano: Radarr/Sonarr → Actividad → Cola → icono de importar.';
  if (/No files found are eligible for import/i.test(m)) return 'No hay archivos de video para importar (puede ser un release falso o solo extras).';
  if (/Not an upgrade/i.test(m)) return 'No mejora lo que ya hay: no se importa.';
  if (/sample/i.test(m)) return 'Solo trae una muestra (sample).';
  return m;
}
function renderDescargas() {
  const e = datos.estado;
  if (!e) return;
  const d = e.descargas;
  $('#descargas-nota').textContent = d.ok ? `${plural(d.total, 'torrent', 'torrents')} en qBittorrent · ${d.conexion === 'connected' ? 'conectado' : d.conexion === 'firewalled' ? 'conectado sin puerto abierto (CGNAT)' : 'sin conexión'}` : 'qBittorrent no responde';
  if (!d.ok) { poner($('#descargas'), h('p', { class: 'vacio', text: 'No se pudo leer qBittorrent. Mirá su estado en Servicios.' })); return; }
  if (!d.activas.length) {
    poner($('#descargas'), h('p', { class: 'vacio', text: `No hay nada bajando. qBittorrent está compartiendo ${plural(d.grupos.compartiendo || 0, 'torrent', 'torrents')} (los archivos ya están en la biblioteca).` }));
    return;
  }
  const filas = d.activas.map(t => {
    const trabada = t.estado === 'stalledDL';
    const msgs = (t.cola && t.cola.mensajes) || [];
    return h('tr', {},
      h('td', {}, h('div', { class: 'recorte', text: t.nombre, title: t.nombre }),
        h('div', { class: 'tenue chico' }, [t.categoria === 'radarr' ? 'Película' : t.categoria === 'sonarr' ? 'Serie' : t.categoria || '—', bytes(t.tamano)].join(' · ')),
        msgs.map(m => h('div', { class: 'chico', style: { color: 'var(--aviso)' }, text: traducirCola(m) }))),
      h('td', {}, h('span', { class: 'estado-celda' }, h('span', { class: 'punto ' + (trabada ? 'aviso' : /error|missing/i.test(t.estado) ? 'falla' : 'ok') }), ESTADOS_TORRENT[t.estado] || t.estado)),
      h('td', {}, h('div', { class: 'progreso' + (trabada ? ' trabada' : '') }, h('div', { style: { width: t.progreso + '%' } })), h('div', { class: 'tenue chico', text: nf1.format(t.progreso) + ' %' })),
      h('td', { class: 'n' }, vel(t.bajada)),
      h('td', { class: 'n', title: 'conectadas / en total en la red' }, `${t.semillas} / ${t.semillasTotal}`),
      h('td', { class: 'n' }, duracion(t.eta)));
  });
  poner($('#descargas'), h('div', { class: 'tabla-scroll' }, h('table', {},
    h('thead', {}, h('tr', {}, ['Nombre', 'Estado', 'Progreso'].map(x => h('th', { text: x })), h('th', { class: 'n', text: 'Bajada' }), h('th', { class: 'n', text: 'Semillas' }), h('th', { class: 'n', text: 'Falta' }))),
    h('tbody', {}, filas))));
}

// ---------- avisos de salud ----------
const APPS = { radarr: 'Radarr', sonarr: 'Sonarr', prowlarr: 'Prowlarr', bazarr: 'Bazarr', jellyfin: 'Jellyfin', seerr: 'Seerr', qbittorrent: 'qBittorrent', mantenimiento: 'Mantenimiento' };
const FUENTES = {
  IndexerStatusCheck: 'Indexadores sin funcionar por fallas',
  IndexerLongTermStatusCheck: 'Indexadores sin funcionar hace más de 6 horas',
  IndexerRssCheck: 'Ningún indexador tiene RSS activo',
  IndexerSearchCheck: 'Ningún indexador tiene búsqueda activa',
  DownloadClientCheck: 'No se puede conectar con el cliente de descarga',
  DownloadClientStatusCheck: 'Clientes de descarga sin funcionar por fallas',
  ApplicationStatusCheck: 'Apps sin sincronizar por fallas',
  ApplicationLongTermStatusCheck: 'Apps sin sincronizar hace más de 6 horas',
  RootFolderCheck: 'Falta una carpeta raíz',
  ImportMechanismCheck: 'Problema con el mecanismo de importación',
  UpdateCheck: 'No se puede actualizar sola',
  RemovedSeriesCheck: 'Hay series que se borraron de TheTVDB',
  RemovedMovieCheck: 'Hay películas que se borraron de TMDb',
  ProxyCheck: 'Problema con el proxy',
  SystemTimeCheck: 'La hora del sistema está desfasada'
};
function textoCodigo(it) {
  const d = it.datos || {};
  switch (it.codigo) {
    case 'jf-reinicio': return ['Jellyfin necesita reiniciarse para aplicar cambios', 'Reinicialo desde Servicios cuando nadie esté mirando.'];
    case 'jf-actualizacion': return ['Hay una versión nueva de Jellyfin', 'La instala el mantenimiento de los domingos.'];
    case 'jf-logins': return [`${plural(d.cantidad, 'intento fallido', 'intentos fallidos')} de inicio de sesión en 24 h`,
      (cfg.zrok ? 'Jellyfin y Seerr están en internet por zrok. ' : 'Seerr usa el mismo login que Jellyfin. ') + 'Último: ' + fecha(d.ultimo) + (d.ips && d.ips.length ? ' · IP: ' + d.ips.map(x => `${x.ip} (${x.veces})`).join(', ') : '') + '. Después de 5 intentos, Jellyfin bloquea el usuario.'];
    case 'seerr-reinicio': return ['Seerr necesita reiniciarse', 'Reinicialo desde Servicios.'];
    case 'seerr-actualizacion': return ['Hay una versión nueva de Seerr', 'La instala el mantenimiento de los domingos.'];
    case 'bazarr-proveedor': return [`Proveedor de subtítulos ${d.nombre}: ${d.estado}`, d.reintento && d.reintento !== '-' ? `Bazarr lo reintenta: ${d.reintento}` : ''];
    case 'mant-viejo': return ['El mantenimiento automático no corre hace más de 8 días', `Último: ${fecha(d.fecha)}. Revisá las tareas "Media - Arranque" y "Media - Mantenimiento".`];
    case 'mant-falla': return [`Mantenimiento: falló "${d.que}"`, `${d.detalle || ''} (${fecha(d.fecha)})`];
    case 'mant-nunca': return ['El mantenimiento automático nunca dejó un resumen', 'Ejecutá Instalar-Mantenimiento.bat.'];
  }
  return [it.mensaje, ''];
}
function renderSalud() {
  const s = datos.salud;
  if (!s) return;
  const bloques = [];
  const items = s.items.filter(i => i.nivel !== 'ok');
  const indexados = new Set(['IndexerStatusCheck', 'IndexerLongTermStatusCheck']);
  if (s.caidas.length) bloques.push(h('div', { class: 'aviso-item' }, h('span', { class: 'punto falla' }),
    h('div', {}, h('div', { class: 'titulo', text: 'No responden: ' + s.caidas.map(c => APPS[c] || c).join(', ') }), h('div', { class: 'det', text: 'No se pudieron leer sus avisos. Mirá su estado en Servicios.' })), h('span')));
  for (const it of items) {
    let [titulo, det] = it.codigo ? textoCodigo(it) : [it.mensaje, ''];
    if (!it.codigo && FUENTES[it.fuente]) {
      const resto = it.mensaje.includes(':') ? it.mensaje.slice(it.mensaje.indexOf(':') + 1).trim() : '';
      titulo = FUENTES[it.fuente]; det = resto;
      if (indexados.has(it.fuente)) det += (det ? ' · ' : '') + 'Se pueden reintentar abajo.';
    }
    const nivel = it.nivel === 'error' ? 'falla' : it.nivel === 'warning' ? 'aviso' : 'info';
    bloques.push(h('div', { class: 'aviso-item', title: it.mensaje || '' },
      h('span', { class: 'punto ' + nivel }),
      h('div', {}, h('div', { class: 'titulo' }, h('span', { class: 'etiqueta', text: APPS[it.app] || it.app }), ' ', titulo), det ? h('div', { class: 'det', text: det }) : null),
      it.wiki ? h('a', { class: 'btn btn-chico btn-link', href: it.wiki, target: '_blank', rel: 'noopener', text: 'Ayuda' }) : h('span')));
  }
  const cuerpo = [];
  cuerpo.push(bloques.length ? h('div', { class: 'lista' }, bloques) : h('div', { class: 'todo-ok' }, h('span', { class: 'punto ok' }), 'Ninguna app reporta problemas.'));

  if (s.indexadores.length) {
    // Un mismo sitio aparece en Prowlarr, Radarr y Sonarr: se agrupa por sitio
    const grupos = new Map();
    for (const ix of s.indexadores) {
      const base = ix.nombre.replace(/\s*\(Prowlarr\)$/, '');
      if (!grupos.has(base)) grupos.set(base, []);
      grupos.get(base).push(ix);
    }
    cuerpo.push(h('div', { class: 'subtitulo', text: `Indexadores en pausa (${grupos.size})` }));
    cuerpo.push(h('div', { class: 'lista' }, [...grupos].map(([base, ixs]) => {
      const clave = 'idx:' + base;
      const p = ixs.find(x => x.hasta);
      const det = [ixs.map(x => APPS[x.app]).join(', '), p ? `en pausa hasta ${fecha(p.hasta)} · falla desde ${fecha(p.desde)}` : 'sin funcionar hace más de 6 horas'].join(' · ');
      return h('div', { class: 'aviso-item' }, h('span', { class: 'punto aviso' }),
        h('div', {}, h('div', { class: 'titulo', text: base }), h('div', { class: 'det', text: det })),
        h('button', { class: 'btn btn-chico', text: ocupados.has(clave) ? 'Probando…' : 'Reintentar', disabled: ocupados.has(clave) || null, onclick: () => reintentarIndexador(base, ixs) }));
    })));
    cuerpo.push(h('p', { class: 'tenue chico', style: { marginTop: '6px' }, text: 'Reintentar = probar el indexador ahora. Si responde, sale de la pausa; si no, la pausa se alarga. Un sitio que falla varios días seguidos conviene reemplazarlo en Prowlarr.' }));
  }
  if (s.cola.length) {
    cuerpo.push(h('div', { class: 'subtitulo', text: 'Descargas con problemas' }));
    cuerpo.push(h('div', { class: 'lista' }, s.cola.map(c => h('div', { class: 'aviso-item' },
      h('span', { class: 'punto ' + (c.nivel === 'error' ? 'falla' : 'aviso') }),
      h('div', {}, h('div', { class: 'titulo' }, h('span', { class: 'etiqueta', text: APPS[c.app] }), ' ', h('span', { class: 'recorte', style: { display: 'inline-block', maxWidth: '100%', verticalAlign: 'bottom' }, text: c.titulo, title: c.titulo })),
        c.mensajes.map(m => h('div', { class: 'det', text: traducirCola(m) }))),
      cfg.web[c.app] ? h('a', { class: 'btn btn-chico btn-link', href: cfg.web[c.app] + '/activity/queue', target: '_blank', rel: 'noopener', text: 'Ver cola' }) : h('span')))));
  }
  poner($('#salud'), cuerpo);
  $('#salud-nota').textContent = 'Lo que reporta cada app.';
}
async function reintentarIndexador(base, ixs) {
  const apps = ixs.map(x => APPS[x.app]).join(', ');
  const ok = await confirmar({
    titulo: `Reintentar ${base}`, boton: 'Probar ahora',
    cuerpo: h('div', {},
      h('p', { text: `Se prueba ${base} en ${apps}.` }),
      h('p', { class: 'tenue', text: 'Primero en Prowlarr, que es el que llega al sitio. Si responde, sale de la pausa. Si no responde, cuenta como una falla más y la pausa se alarga, así que no conviene reintentar seguido.' }))
  });
  if (!ok) return;
  const clave = 'idx:' + base;
  ocupados.add(clave); renderSalud();
  const orden = [...ixs].sort((a, b) => (a.app === 'prowlarr' ? -1 : 0) - (b.app === 'prowlarr' ? -1 : 0));
  const bien = [];
  for (const ix of orden) {
    let r;
    try { r = await accion({ tipo: 'indexador', app: ix.app, id: ix.id }); } catch (e) { r = { ok: false, mensaje: e.message }; }
    if (!r.ok) { toast('error', `${base}: sigue fallando (${APPS[ix.app]})`, r.mensaje || ''); break; }
    bien.push(APPS[ix.app]);
  }
  if (bien.length === orden.length) toast('ok', `${base}: responde`, `Salió de la pausa en ${bien.join(', ')}.`);
  ocupados.delete(clave);
  cargarSalud(true);
}

// ---------- diagnostico ----------
const lista = arr => h('ul', {}, arr.map(x => h('li', {}, x)));
const DIAG = {
  cuentas: {
    titulo: 'Cuenta de cada servicio',
    detalle: d => (!d.mal.length && !d.faltan.length) ? 'Todos corren con su cuenta limitada (LocalService o NetworkService).'
      : [d.mal.length ? lista(d.mal.map(m => `${m.nombre}: corre como ${cuentaCorta(m.actual)}, debería ser ${cuentaCorta(m.esperada)}`)) : null,
        d.faltan.length ? lista(d.faltan.map(n => `${n}: no está instalado como servicio`)) : null],
    antes: 'Los instaladores de Radarr, Sonarr, Prowlarr y Bazarr pueden volver a poner la cuenta original al actualizar (Bazarr se había instalado como LocalSystem, con control total de la PC). Sonarr una vez quedó instalado sin servicio.',
    hacer: d => d.faltan.includes('Sonarr') ? 'Si falta Sonarr: ejecutar C:\\ProgramData\\Sonarr\\bin\\ServiceInstall.exe como administrador. Para las cuentas, usar el botón.' : 'Corregir la cuenta con el botón: el panel la cambia y reinicia el servicio.',
    acciones: d => d.mal.map(m => ['Corregir cuenta de ' + m.nombre, () => corregirCuenta(m.id, m.nombre, m.actual, m.esperada), 'servicio'])
  },
  puertos: {
    titulo: 'Apps internas cerradas a la red',
    detalle: d => (!d.expuestos.length && !d.sinEscuchar.length) ? 'Radarr, Sonarr, Prowlarr, qBittorrent y Bazarr escuchan solo en 127.0.0.1.'
      : [d.expuestos.length ? lista(d.expuestos.map(x => `${x.app} escucha en ${x.direccion}:${x.puerto}: se puede entrar desde la red`)) : null,
        d.sinEscuchar.length ? h('p', { text: 'No están escuchando (¿detenidas?): ' + d.sinEscuchar.join(', ') }) : null],
    antes: 'Radarr, Sonarr y Prowlarr estaban accesibles desde la red por las reglas "NzbDrone" de sus instaladores. Se cerraron con Bind Address = 127.0.0.1; Sonarr y Prowlarr exigen además completar Allowed Hosts.',
    hacer: () => 'En la app: Settings → General → Bind Address = 127.0.0.1. En Sonarr y Prowlarr, Allowed Hosts = localhost,127.0.0.1,host.docker.internal. Después, reiniciar el servicio.'
  },
  'qbit-copia': {
    get titulo() { return `qBittorrent corre con el usuario ${cfg.usuarioDescargas}`; },
    detalle: d => d.propias.length ? `Hay ${plural(d.propias.length, 'copia', 'copias')} de qBittorrent abiertas con tu usuario.` : 'No hay copias abiertas con tu usuario.',
    antes: 'Si se abre qBittorrent desde el menú Inicio, arranca otra copia con tu usuario y sin la configuración del servidor: descarga con tus permisos y puede tocar tus documentos.',
    hacer: () => `Cerrar esa copia y manejar qBittorrent solo desde ${cfg.web.qbittorrent || 'su Web UI'}.`,
    acciones: d => d.propias.length ? [['Cerrar la copia personal', cerrarCopiaQbit, 'qbit-cerrar-copia']] : []
  },
  'qbit-conexion': {
    titulo: 'Conexión de qBittorrent',
    detalle: d => d.estado === 'connected' ? `Conectado (${nf0.format(d.dht)} nodos DHT).`
      : d.estado === 'firewalled' ? 'Conectado, pero sin puerto abierto desde internet. Es lo esperable con el CGNAT del proveedor: baja igual, con menos pares.'
        : 'qBittorrent no tiene conexión a internet.',
    antes: 'El proveedor usa CGNAT: no se pueden abrir puertos en el router.',
    hacer: d => d.estado === 'disconnected' ? 'Revisar la conexión de la PC y reiniciar qBittorrent desde Servicios.' : 'Nada.'
  },
  'clientes-descarga': {
    titulo: 'Radarr y Sonarr llegan a qBittorrent',
    detalle: d => d.fallas.length ? lista(d.fallas.map(f => `${APPS[f.app]} → ${f.nombre}: ${f.error}`)) : 'La prueba del cliente de descarga da OK en los dos.',
    antes: 'Radarr mostró "All download clients are unavailable" mientras qBittorrent estuvo apagado: pausa el cliente unos minutos y después se recupera solo.',
    hacer: () => 'Si qBittorrent funciona y esto sigue fallando: en Radarr/Sonarr → Settings → Download Clients, el host tiene que ser 127.0.0.1 (no localhost: Windows a veces lo resuelve como IPv6 y la Web UI solo escucha en IPv4).'
  },
  'prowlarr-apps': {
    titulo: 'Prowlarr sincroniza con Radarr y Sonarr',
    detalle: d => d.fallas.length ? lista(d.fallas.map(f => `${f.nombre}: ${f.error}`)) : `La prueba da OK con ${d.apps.join(' y ')}.`,
    antes: 'Prowlarr es el único lugar donde se cargan indexadores. Si pierde la conexión con Radarr o Sonarr, no les llegan los indexadores nuevos.',
    hacer: () => 'Prowlarr → Settings → Apps: probar cada app y revisar la API key y la dirección (127.0.0.1).'
  },
  'seerr-conexiones': {
    titulo: 'Seerr llega a Radarr, Sonarr y Jellyfin',
    detalle: d => !d.docker ? 'Docker Desktop no está abierto: Seerr no funciona.'
      : !d.motor ? 'Docker Desktop está arrancando (o no responde).'
        : d.contenedor !== 'running' ? `El contenedor seerr está "${d.contenedor}".`
          : d.destinos.every(x => x.ok) ? 'Desde el contenedor responden Radarr, Sonarr y Jellyfin (por host.docker.internal).'
            : lista(d.destinos.map(x => `${x.nombre}: ${x.ok ? 'responde' : 'NO responde'}`)),
    antes: 'Docker Desktop arranca solo cuando alguien inicia sesión en Windows: después de un corte de luz, Seerr queda caído hasta que alguien entra. Seerr llega a las apps por host.docker.internal; si Sonarr o Prowlarr pierden "Allowed Hosts", se corta.',
    hacer: d => (!d.docker || d.contenedor !== 'running') ? 'Abrir Docker Desktop o iniciar el contenedor con el botón.' : 'Revisar que Allowed Hosts incluya host.docker.internal en la app que no responde.',
    acciones: d => !d.docker ? [['Abrir Docker Desktop', abrirDocker, 'docker-abrir']] : (d.motor && d.contenedor !== 'running') ? [['Iniciar Seerr', () => seerr('iniciar'), 'contenedor']] : []
  },
  flaresolverr: {
    titulo: 'FlareSolverr (sitios con Cloudflare)',
    detalle: d => !d.existe ? 'No hay contenedor flaresolverr.'
      : !d.corriendo ? `El contenedor flaresolverr no está corriendo${d.contenedor ? ' (' + d.contenedor + ')' : ''}.`
        : [h('p', { text: `${d.responde ? 'Responde' : 'NO responde'} · corriendo desde ${fecha(d.desde)}.` }),
          lista([`Última hora: ${d.h1.ok} pedidos resueltos, ${d.h1.error} fallidos${d.h1.chrome ? `, ${d.h1.chrome} con el Chrome caído` : ''}`,
            `Últimas 24 h: ${d.h24.ok} resueltos, ${d.h24.error} fallidos${d.h24.chrome ? `, ${d.h24.chrome} con el Chrome caído` : ''}`]),
          d.usan.length ? h('p', { class: 'tenue chico', text: 'Lo usan: ' + d.usan.join(', ') }) : null],
    antes: 'Los indexadores con desafío de Cloudflare (dan 403 si se entra directo) solo funcionan a través de FlareSolverr. Su Chrome interno se colgó ("cannot connect to chrome") y esos indexadores quedaron en pausa en Prowlarr, Radarr y Sonarr.',
    hacer: d => !d.existe ? 'Nada.' : 'Reiniciarlo con el botón. Si vuelve a colgarse seguido, conviene actualizar la imagen o desactivar en Prowlarr los indexadores que dependen de él. Después de reiniciarlo, usar "Reintentar" en los indexadores en pausa.',
    acciones: d => !d.existe ? [] : [[d.corriendo ? 'Reiniciar FlareSolverr' : 'Iniciar FlareSolverr', () => contenedor('flaresolverr', d.corriendo ? 'reiniciar' : 'iniciar'), 'contenedor']]
  },
  minseeders: {
    titulo: 'Mínimo de seeders en Radarr',
    detalle: d => d.bajos.length ? lista(d.bajos.map(b => `${b.nombre}: ${b.valor}`)) : 'Todos los indexadores de Radarr piden al menos 5 seeders.',
    antes: 'Prowlarr crea los indexadores nuevos en Radarr con 3 seeders mínimos (sincroniza en modo "solo agregar", así que no pisa el cambio). Con pocos seeders las películas se traban.',
    hacer: () => 'Subirlos a 5 con el botón.',
    acciones: d => d.bajos.length ? [['Subir a 5', async () => {
      const ok = await confirmar({ titulo: 'Subir el mínimo de seeders a 5', boton: 'Subir a 5', cuerpo: h('div', {}, h('p', { text: 'Se cambia en Radarr:' }), lista(d.bajos.map(b => `${b.nombre}: de ${b.valor} a 5`))) });
      if (ok) ejecutar('minseeders', { tipo: 'minseeders' }, 'Mínimo de seeders en Radarr', { alTerminar: r => r.cambiados && toast('ok', 'Cambiados', r.cambiados.join(', ')) });
    }, 'minseeders']] : []
  },
  'jellyfin-red': {
    titulo: 'Jellyfin distingue la casa de afuera',
    detalle: d => !d.key ? `La API key de Jellyfin no funciona (HTTP ${d.codigo || '?'}).`
      : d.faltan.length ? `Falta en la configuración de red: ${d.faltan.join(', ')}.`
        : !d.bitrate ? `No hay límite de bitrate para afuera: alguien remoto puede agotar la subida de la casa${cfg.zrok ? ' y los 5 GB diarios de zrok' : ''}.`
          : `Redes LAN${(d.lan || []).includes('100.64.0.0/10') ? ' (con Tailscale como casa)' : ''}${cfg.zrok ? ', proxies de zrok' : ''} y límite remoto de ${nf1.format(d.bitrate / 1e6)} Mbps en su lugar.`,
    antes: 'Desde afuera Jellyfin veía las conexiones como locales y no aplicaba el límite: faltaban las redes LAN o los proxies conocidos (10.0.0.0/8, los de zrok), o no se había tocado Guardar.',
    hacer: d => !d.key ? `Crear una key en Jellyfin → Panel de control → Claves de API y guardarla en ${cfg.archivoKeyJellyfin}. Va en el encabezado Authorization (X-Emby-Token ya no anda).`
      : `Jellyfin → Panel de control → Redes: LAN = ${[cfg.redLocal, '127.0.0.0/8'].concat(d.faltan.includes('100.64.0.0/10') || (d.lan || []).includes('100.64.0.0/10') ? ['100.64.0.0/10 (Tailscale)'] : []).filter(Boolean).join(', ')}` +
        (cfg.zrok ? ' · Proxies conocidos = 127.0.0.1, 10.0.0.0/8' : '') + ' · Reproducción → límite por internet 4 Mbps. Guardar y reiniciar Jellyfin.'
  },
  'ip-fija': {
    get titulo() { return cfg.ipServidor ? `IP fija ${cfg.ipServidor}` : 'IP fija'; },
    detalle: d => !d.esperada ? ['No hay IP fija en config.local.json (IpServidor). Ahora la PC tiene:', lista(d.actuales.map(a => `${a.ip} (${a.placa}, ${a.origen})`))]
      : d.origen === 'Manual' ? `La PC tiene ${d.esperada} fija.`
        : d.origen ? `Tiene ${d.esperada}, pero por DHCP: puede cambiar.`
          : [`La PC no tiene ${d.esperada}. Ahora tiene:`, lista(d.actuales.map(a => `${a.ip} (${a.placa}, ${a.origen})`))],
    antes: 'La IP se fijó en la PC porque no hay acceso al router del proveedor. Seerr ("Ver en Jellyfin") y las TVs apuntan a esa dirección.',
    hacer: d => !d.esperada ? 'Cargar IpServidor en config.local.json para que el panel la controle.'
      : `Si cambió: volver a fijarla como administrador. Si aparece un conflicto de IP, reservar ${d.esperada} en el DHCP del router cuando haya acceso.`
  },
  dns: {
    titulo: 'DNS',
    detalle: d => !d.resuelve ? `No resuelve ${d.nombre} (servidores: ${d.servidores.join(', ') || 'ninguno'}).`
      : `Resuelve en ${d.ms} ms con ${d.servidores.join(' y ')}${d.servidores.length < 2 ? ' (falta un secundario)' : ''}.`,
    antes: 'El DNS del router a veces tarda 3-7 s, y zrok registró errores "no such host" al reconectarse. Por eso se agregó 1.1.1.1 como secundario.',
    hacer: () => 'Si se repite: poner 1.1.1.1 como DNS primario en la placa Wi-Fi.'
  },
  zrok: {
    titulo: 'Acceso desde afuera (zrok)',
    detalle: d => d.habilitado === false ? 'Deshabilitado en config.local.json: no hay túneles para revisar.' : [
      lista(d.tuneles.map(t => h('span', {}, h('b', { text: t.app }), t.apagado ? ' apagado a propósito (se prende desde la fila del túnel)' : t.ok ? ` responde (${nf1.format(t.ms / 1000)} s)` : ` NO responde${t.codigo ? ' (HTTP ' + t.codigo + ')' : ''}`,
        h('span', { class: 'tenue', text: ` · en 24 h: ${t.errores} errores${t.dns ? `, ${t.dns} de DNS` : ''}${t.r429 ? `, ${t.r429} por 429` : ''}` })))),
      h('p', { class: 'tenue chico', text: `${plural(d.procesos, 'proceso', 'procesos')} zrok2 corriendo.` })],
    antes: 'Si se mata zrok a la fuerza sin borrar el share, el nombre queda ocupado; y los reintentos rápidos provocan error 429 por varios minutos. Los scripts de los túneles ya borran shares huérfanos y esperan entre intentos. Los errores de DNS vienen del router.',
    hacer: d => d.tuneles.some(t => !t.ok) ? 'Esperar unos minutos: se reconecta solo. Si no hay procesos zrok2, iniciar la tarea. No reiniciarlo en loop.' : 'Nada: los errores sueltos de reconexión son normales.',
    acciones: d => d.procesos < d.tuneles.length ? d.tuneles.filter(t => !t.ok).map(t => ['Iniciar túnel ' + t.app, () => iniciarTunel('zrok-' + t.app.toLowerCase(), 'Túnel ' + t.app), 'tarea']) : []
  },
  mantenimiento: {
    titulo: 'Mantenimiento automático',
    detalle: d => !d.existe ? 'Nunca dejó un resumen.'
      : d.fallas.length ? ['Último chequeo ' + fecha(d.fecha) + ' con fallas:', lista(d.fallas.map(f => `${f.que}: ${f.detalle}`))]
        : `Último chequeo ${fecha(d.fecha)} (${d.modo === 'Completo' ? 'completo' : 'de salud'}), sin fallas.`,
    antes: 'Las tareas SYSTEM "Media - Arranque" (al iniciar Windows) y "Media - Mantenimiento" (domingos 4:00) revisan, levantan lo caído y actualizan Jellyfin, Bazarr, qBittorrent y Seerr.',
    hacer: () => 'Si no corre: ejecutar Instalar-Mantenimiento.bat. Logs en C:\\ProgramData\\MediaStack\\logs.'
  },
  'bazarr-proveedores': {
    titulo: 'Subtítulos (Bazarr)',
    detalle: d => d.proveedores.length ? lista(d.proveedores.map(p => `${p.nombre}: ${p.estado === 'Good' ? 'OK' : p.estado}${p.reintento && p.reintento !== '-' ? ' (reintenta ' + p.reintento + ')' : ''}`)) : 'No hay proveedores configurados.',
    antes: 'En Bazarr 1.6 ya no existen Subdivx ni Podnapisi: para español latino hace falta la cuenta de OpenSubtitles.com. Si se pasa del límite diario, Bazarr la pausa un rato.',
    hacer: () => 'Bazarr → Settings → Providers: revisar la cuenta de OpenSubtitles.com.'
  },
  disco: {
    titulo: 'Espacio en D:',
    detalle: d => {
      const g = d.guardian || {};
      const uso = d.pct >= d.umbral ? `${d.pct}% usado: pasó el ${d.umbral}%, conviene borrar candidatos.` : `${d.pct}% usado (${bytes(d.libre)} libres): no hace falta borrar.`;
      const guard = !g.instalado ? 'El guardián de espacio no está instalado: si las descargas llenan el disco, nada las frena.'
        : !g.alDia ? `El guardián de espacio no da señales desde ${fecha(g.fecha)}: revisar la tarea "Media - Espacio libre".`
          : g.pausado ? [`Descargas detenidas por falta de espacio desde ${fecha(g.desde)}. Se reanudan solas con ${g.reanudarGB} GB libres.`, [].concat(g.nombres || []).length ? lista([].concat(g.nombres || []).concat(g.detenidas > g.nombres.length ? [`y ${g.detenidas - g.nombres.length} más`] : [])) : null]
            : `Guardián de espacio activo: con menos de ${g.pausarGB} GB libres detiene las descargas y las reanuda con ${g.reanudarGB} GB.`;
      return [h('p', { text: uso }), Array.isArray(guard) ? [h('p', { text: guard[0] }), guard[1]] : h('p', { text: guard })];
    },
    antes: 'Las mejoras automáticas pueden volver a bajar temporadas enteras: una de anime se reemplazó por la versión multi-audio (38 GB). El espacio se gasta mientras qBittorrent descarga (pasar a la biblioteca es un hardlink y no ocupa nada): por eso el guardián detiene las descargas sin terminar y no toca lo que ya está compartiendo.',
    hacer: d => !(d.guardian || {}).instalado ? 'Ejecutar Instalar-EspacioLibre.bat (pide permiso de administrador).'
      : (d.guardian || {}).pausado ? 'Borrar candidatos en la sección de espacio de abajo: cuando haya lugar, las descargas se reanudan solas.' : 'Usar la sección de candidatos de abajo.'
  },
  'permisos-scripts': {
    titulo: 'Scripts que corren como SYSTEM',
    detalle: d => d.archivos.length ? lista(d.archivos.map(a => `${a.archivo}: lo pueden modificar ${a.cuentas.join(' y ')}`)) : 'Solo los pueden modificar tu usuario y los administradores.',
    get antes() { return `${cfg.raiz || 'La carpeta del servidor'} tenía permiso de Modificar para ${cfg.usuarioDescargas} (qBittorrent) y LocalService, y las tareas de mantenimiento ejecutan scripts de esa carpeta como SYSTEM. Si una descarga maliciosa comprometiera qBittorrent, podría reescribirlos y tomar control de la PC. El panel ya está en una carpeta protegida.`; },
    hacer: () => `Ejecutar ${cfg.proteger} (pide permiso de administrador y guarda un respaldo de los permisos). Las carpetas ${cfg.carpetas.peliculas}, ${cfg.carpetas.series} y ${cfg.carpetas.descargas} no cambian. Para volver atrás: Proteger-Scripts.bat deshacer.`
  },
  firewall: {
    titulo: 'Reglas de firewall viejas',
    detalle: d => d.reglas.length ? `Siguen activas: ${d.reglas.join(', ')}. No abren nada, porque esas apps escuchan solo en 127.0.0.1.` : 'No quedan reglas viejas.',
    antes: 'Los instaladores crean reglas "NzbDrone" (7878, 8989 y 9696) y "Bazarr".',
    hacer: () => 'Opcional: borrarlas desde Firewall de Windows como administrador. La de qBittorrent no se toca: deja entrar a los otros participantes de las descargas.'
  }
};
const ORDEN = { falla: 0, error: 0, aviso: 1, info: 2, ok: 3 };
function renderDiag() {
  const dg = datos.diag;
  if (!dg) return;
  const problemas = dg.chequeos.filter(c => c.estado !== 'ok').sort((a, b) => ORDEN[a.estado] - ORDEN[b.estado]);
  const oks = dg.chequeos.filter(c => c.estado === 'ok');
  const tarjeta = c => {
    const def = DIAG[c.id] || { titulo: c.id, detalle: () => JSON.stringify(c.datos) };
    const nivel = c.estado === 'error' ? 'falla' : c.estado;
    let det;
    try { det = c.estado === 'error' ? `No se pudo revisar: ${c.datos.error}` : def.detalle(c.datos); } catch (e) { det = String(e); }
    const acc = (c.estado !== 'ok' && c.estado !== 'error' && def.acciones) ? def.acciones(c.datos) : [];
    const etiqueta = { falla: 'Falla', error: 'Error', aviso: 'Aviso', info: 'Info', ok: 'OK' }[c.estado];
    return h('div', { class: 'chequeo ' + c.estado },
      h('div', { class: 'cab' }, h('b', { text: def.titulo }), h('span', { class: 'pill pill-' + (nivel === 'falla' ? 'falla' : nivel), text: etiqueta })),
      h('div', { class: 'detalle' }, det),
      def.antes ? h('details', { open: c.estado === 'falla' || null },
        h('summary', { text: 'Qué pasó antes y qué hacer' }),
        h('div', { class: 'bloque' }, h('b', { text: 'Ya pasó: ' }), def.antes),
        def.hacer ? h('div', { class: 'bloque' }, h('b', { text: 'Qué hacer: ' }), def.hacer(c.datos)) : null) : null,
      acc.length ? h('div', { class: 'acciones' }, acc.map(([t, fn, tipo]) => soloCasa(tipo)
        ? h('button', { class: 'btn btn-chico', text: t, disabled: true, title: TITULO_CASA })
        : h('button', { class: 'btn btn-chico btn-primario', text: t, onclick: fn }))) : null);
  };
  poner($('#diag'),
    problemas.length ? h('div', { class: 'diag' }, problemas.map(tarjeta)) : h('div', { class: 'todo-ok' }, h('span', { class: 'punto ok' }), 'No aparece ninguno de los problemas conocidos.'),
    oks.length ? h('details', { class: 'oks-det' },
      h('summary', { class: 'tenue', style: { cursor: 'pointer', marginTop: '12px' }, text: `${oks.length} chequeos en orden: ${oks.map(c => (DIAG[c.id] || { titulo: c.id }).titulo).join(' · ')}` }),
      h('div', { class: 'diag', style: { marginTop: '10px' } }, oks.map(tarjeta))) : null);

}

// ---------- espacio y candidatos ----------
function estadoFila(f) {
  if (f.candidato) return ['falla', 'Candidato'];
  if (/ de \d+/.test(f.vistoPor)) return ['info', 'A medias'];
  if (f.ultimoVisto) return ['ok', 'Visto hace poco'];
  return ['', 'Sin ver'];
}
function renderEspacio() {
  const e = datos.espacio;
  if (!e) return;
  const nivel = e.pct >= e.umbral ? 'falla' : e.pct >= e.umbral - 10 ? 'aviso' : '';
  const c = e.carpetas;
  const filasVisibles = verTodo ? e.filas : e.filas.filter(f => f.candidato);
  const candidatos = e.filas.filter(f => f.candidato);
  for (const k of [...seleccion]) if (!e.filas.some(f => f.clave === k)) seleccion.delete(k);
  const selFilas = e.filas.filter(f => seleccion.has(f.clave));
  const selGb = selFilas.reduce((a, f) => a + f.gb, 0);

  const cab = h('div', { class: 'disco' },
    h('div', { class: 'barra-disco ' + nivel },
      h('div', { class: 'lleno', style: { width: e.pct + '%' } }),
      h('i', { class: 'umbral', style: { left: e.umbral + '%' }, title: `Umbral ${e.umbral}%` }),
      h('span', { class: 'txt', text: `${e.pct}% usado · ${bytes(e.total - e.libre)} de ${bytes(e.total)}` })),
    h('div', { class: 'partes' },
      [['Películas', c.peliculas], ['Series', c.series], ['Descargas (compartiendo)', c.descargas], ['Libre', e.libre]].map(([t, v]) => h('div', { class: 'parte' }, h('b', { text: bytes(v) }), h('span', { text: t })))));
  const gd = (datos.estado && datos.estado.disco && datos.estado.disco.guardian) || {};
  const nota = h('div', { class: 'nota' + (e.pct >= e.umbral || gd.pausado ? ' aviso' : '') },
    gd.instalado && gd.pausado ? `Descargas detenidas: quedan menos de ${gd.pausarGB} GB libres. Al borrar candidatos y llegar a ${gd.reanudarGB} GB, se reanudan solas. ` : '',
    e.pct >= e.umbral ? `El disco pasó el ${e.umbral}%: conviene borrar algunos candidatos.` : `El disco está por debajo del ${e.umbral}%: no hace falta borrar nada.`,
    ' Lo que está en Descargas y en la biblioteca es el mismo archivo (hardlink): ocupa una sola vez y se libera al borrar las dos copias, que es lo que hace el borrado.');

  const tabla = filasVisibles.length ? h('div', { class: 'tabla-scroll' }, h('table', {},
    h('thead', {}, h('tr', {}, h('th', { text: '' }), h('th', { text: 'Título' }), h('th', { class: 'n', text: 'Tamaño' }), h('th', { text: 'Agregado' }), h('th', { text: 'Visto por' }), h('th', { text: 'Última vez' }), h('th', { text: 'Estado' }))),
    h('tbody', {}, filasVisibles.map(f => {
      const [niv, txt] = estadoFila(f);
      const marcado = seleccion.has(f.clave);
      return h('tr', { class: marcado ? 'marcada' : null },
        h('td', {}, h('input', { type: 'checkbox', checked: marcado || null, 'aria-label': 'Seleccionar ' + f.titulo, onchange: ev => { ev.target.checked ? seleccion.add(f.clave) : seleccion.delete(f.clave); renderEspacio(); } })),
        h('td', {}, h('div', { text: f.titulo }), h('div', { class: 'tenue chico', text: f.tipo === 'Serie' ? `Serie · temporada ${f.temporada}` : 'Película' })),
        h('td', { class: 'n', text: nf1.format(f.gb) + ' GB' }),
        h('td', { text: f.agregado }),
        h('td', { text: f.vistoPor || '—' }),
        h('td', { text: f.ultimoVisto || '—' }),
        h('td', {}, h('span', { class: 'estado-celda' }, h('span', { class: 'punto ' + niv }), txt)));
    })))) : h('p', { class: 'vacio', text: verTodo ? 'La lista está vacía.' : `No hay candidatos: nada se vio completo hace más de ${cfg.diasVisto} días.` });

  poner($('#espacio'), cab, nota,
    h('div', { class: 'filtros' },
      h('div', {}, h('b', { text: verTodo ? 'Todo lo que hay en la biblioteca' : `Candidatos (${candidatos.length})` }),
        h('span', { class: 'tenue chico', text: ` · candidato = visto completo hace más de ${cfg.diasVisto} días y que nadie tiene a medias` })),
      h('button', { class: 'btn btn-chico', text: verTodo ? 'Ver solo candidatos' : `Ver todo (${e.filas.length})`, onclick: () => { verTodo = !verTodo; renderEspacio(); } })),
    tabla,
    h('div', { class: 'seleccion' },
      h('span', { text: selFilas.length ? `${plural(selFilas.length, 'seleccionado', 'seleccionados')} · ${nf1.format(selGb)} GB` : 'Tildá lo que quieras borrar.' }),
      h('div', { class: 'acciones' },
        selFilas.length ? h('button', { class: 'btn btn-chico', text: 'Destildar', onclick: () => { seleccion.clear(); renderEspacio(); } }) : null,
        soloCasa('borrar')
          ? h('button', { class: 'btn btn-chico', text: 'Borrar seleccionados', disabled: true, title: TITULO_CASA + ': borra para siempre' })
          : h('button', { class: 'btn btn-chico btn-peligro', text: ocupados.has('borrar') ? 'Borrando…' : 'Borrar seleccionados', disabled: (!selFilas.length || ocupados.has('borrar')) || null, onclick: () => borrar(selFilas) }))),
    e.borrados.length ? h('div', { class: 'borrados' }, h('b', { text: 'Últimos borrados: ' }), e.borrados.slice().reverse().map(b => `${b.titulo}${b.temporada ? ' T' + b.temporada : ''} (${b.gb} GB, ${fecha(b.fecha)})`).join(' · ')) : null);
  const cadaRep = cfg.panel && cfg.panel.minutos ? cfg.panel.minutos.reporte : null;
  $('#espacio-nota').textContent = e.csvFecha ? `Lista generada ${hace(e.csvFecha)} (${fecha(e.csvFecha)}) · se regenera sola ${cadaRep ? 'cada ' + cadaMin(cadaRep) : 'cada tanto'}` : 'Todavía no hay lista: tocá Regenerar lista.';
}
async function borrar(filas) {
  const total = filas.reduce((a, f) => a + f.gb, 0);
  const noCand = filas.filter(f => !f.candidato);
  const ok = await confirmar({
    titulo: `Borrar ${plural(filas.length, 'elemento', 'elementos')} (${nf1.format(total)} GB)`, boton: 'Borrar', peligro: true, palabra: 'SI',
    cuerpo: h('div', {},
      lista(filas.map(f => `${f.titulo}${f.tipo === 'Serie' ? ' · temporada ' + f.temporada : ''} (${nf1.format(f.gb)} GB)`)),
      h('p', { text: 'Películas: Radarr la quita de la biblioteca y borra el archivo. Temporadas: Sonarr borra los episodios y deja de monitorearla, para que no se vuelva a bajar. También se borra el torrent y su copia en Descargas (hardlink).' }),
      noCand.length ? h('p', { class: 'cuenta-mal', text: `Ojo: ${plural(noCand.length, 'no es candidato', 'no son candidatos')} (${noCand.map(f => f.titulo).join(', ')}): nadie lo terminó de ver hace más de ${cfg.diasVisto} días.` }) : null,
      h('p', { class: 'tenue', text: 'No se puede deshacer (se podría volver a pedir por Seerr). Al terminar se regenera la lista.' }))
  });
  if (!ok) return;
  ejecutar('borrar', { tipo: 'borrar', claves: filas.map(f => f.clave), csvFecha: datos.espacio.csvFecha }, 'Borrar candidatos', {
    mostrarSalida: true,
    alTerminar: () => { seleccion.clear(); cargarEspacio(true); }
  });
  renderEspacio();
}
async function correrMantenimiento() {
  const ok = await confirmar({
    titulo: 'Correr el mantenimiento ahora', boton: 'Correr', uac: true,
    cuerpo: h('div', {},
      h('p', { text: 'Ejecuta ya la tarea "Media - Arranque" (la misma que corre como SYSTEM al iniciar Windows): revisa cada servicio, corrige la cuenta con la que corre, levanta lo que esté caído, inicia qBittorrent y los túneles si no corren, arranca Seerr y sube a 5 los seeders mínimos de los indexadores nuevos de Radarr.' }),
      h('p', { class: 'tenue', text: 'No actualiza nada (eso es solo los domingos). Tarda uno o dos minutos; el resultado aparece en Diagnóstico → Mantenimiento automático.' }))
  });
  if (ok) ejecutar('mantenimiento', { tipo: 'mantenimiento' }, 'Mantenimiento: revisar y reparar', { alTerminar: () => revisar('estado', 'salud', 'diagnostico') });
}
async function actualizarCanales() {
  const ok = await confirmar({
    titulo: 'Actualizar los canales de TV en vivo', boton: 'Actualizar',
    cuerpo: h('div', {},
      h('p', { text: 'Jellyfin vuelve a leer la lista de canales y la guía que arma Dispatcharr (la tarea "Refresh Guide", que sola corre una vez por día). Tarda unos 5 minutos; mientras tanto la TV en vivo sigue andando.' }),
      h('p', { class: 'tenue', text: 'Si recién cambiaste canales en Dispatcharr, esperá un minuto antes: Dispatcharr guarda la lista armada un ratito.' }))
  });
  if (ok) ejecutar('canales', { tipo: 'tv-canales' }, 'Canales de TV en vivo');
}
async function regenerar() {
  const ok = await confirmar({
    titulo: 'Regenerar la lista de candidatos', boton: 'Regenerar',
    cuerpo: h('p', { text: 'Se vuelve a leer qué se vio en Jellyfin y qué hay en Radarr y Sonarr, y se rearma candidatos-borrar.csv y Reporte-espacio.html. Tarda uno o dos minutos. No borra nada.' })
  });
  if (ok) ejecutar('reporte', { tipo: 'reporte' }, 'Regenerar la lista de candidatos', { alTerminar: () => cargarEspacio(true) });
}

// ---------- amenazas: descargas falsas o peligrosas ----------
const SITUACION = {
  'en-disco': ['falla', 'Ya en disco'],
  bloqueado: ['aviso', 'Bloqueado por qBittorrent (0%)'],
  nombre: ['aviso', 'Nombre sospechoso'],
  cola: ['aviso', 'La app no lo pudo importar'],
  'no-salio': ['aviso', 'Todavía no salió: probable falso'],
  trabado: ['aviso', 'Trabado: no avanza']
};
const ESTADO_TORRENT = { metaDL: 'sin metadata', forcedMetaDL: 'sin metadata', stalledDL: 'sin fuentes', error: 'con error', missingFiles: 'le faltan archivos' };
function diaTexto(s) { const d = new Date(s); return isNaN(d) ? s : d.toLocaleDateString('es-AR', { day: 'numeric', month: 'numeric', year: 'numeric' }); }
function horasTexto(hs) { return hs >= 48 ? `${Math.round(hs / 24)} días` : `${Math.round(hs)} h`; }
function renderAmenazas() {
  const a = datos.amenazas;
  if (!a) return;
  const cuerpo = [];
  if (!a.okQbit) cuerpo.push(h('p', { class: 'vacio', text: 'No se pudo leer qBittorrent: no se revisaron los torrents.' }));
  if (a.torrents.length) {
    cuerpo.push(h('div', { class: 'lista' }, a.torrents.map(t => {
      const [nivel, txt] = SITUACION[t.situacion] || ['aviso', t.situacion];
      const clave = 'amenaza:' + t.hash;
      const motivos = [];
      if (t.archivos.length) motivos.push('Trae ' + t.archivos.map(f => `${f.nombre.split(/[\\/]/).pop()} (${bytes(f.tamano)}${f.progreso ? ', ' + nf1.format(f.progreso) + '% bajado' : ''})`).join(', '));
      if (t.motivoNombre) motivos.push('El nombre dice "SelfExtract" o "password": es un truco habitual de los releases falsos.');
      if (t.situacion === 'no-salio') motivos.push((t.cola && t.cola.app === 'radarr' ? 'Está anunciada y todavía no se estrenó' + (t.cola.sale ? ` (en cines el ${diaTexto(t.cola.sale)})` : '')
        : t.cola && t.cola.sale ? `Sale el ${diaTexto(t.cola.sale)}` : 'Todavía no salió') + ': un release "completo" de algo que no salió suele ser falso (título normal y un .exe o .scr adentro).');
      if (t.horasSinActividad != null && (t.situacion === 'trabado' || t.horasSinActividad >= a.horasTrabado))
        motivos.push(`qBittorrent: ${ESTADO_TORRENT[t.estadoTorrent] || t.estadoTorrent}, ${nf1.format(t.progreso)}% bajado, ${t.semillas} semillas, sin actividad hace ${horasTexto(t.horasSinActividad)}.`);
      if (t.cola && t.cola.indexador) motivos.push(`Vino de ${t.cola.indexador}.`);
      if (t.cola) for (const m of t.cola.mensajes) motivos.push(`${APPS[t.cola.app]}: ${m}`);
      return h('div', { class: 'aviso-item' },
        h('span', { class: 'punto ' + nivel }),
        h('div', {},
          h('div', { class: 'titulo' }, h('span', { class: 'etiqueta', text: t.cola ? APPS[t.cola.app] : (t.categoria || 'qBittorrent') }), ' ',
            h('span', { class: 'recorte', style: { display: 'inline-block', maxWidth: '100%', verticalAlign: 'bottom' }, text: t.nombre, title: t.nombre })),
          h('div', { class: 'det' }, h('b', { text: txt }), t.cola ? ` · en la cola de ${APPS[t.cola.app]}` : ' · no está en la cola de ninguna app'),
          motivos.map(m => h('div', { class: 'det', text: m }))),
        h('button', { class: 'btn btn-chico btn-peligro', text: ocupados.has(clave) ? 'Quitando…' : 'Quitar y bloquear', disabled: ocupados.has(clave) || null, onclick: () => quitarAmenaza(t) }));
    })));
  }
  if (a.archivos.length) {
    cuerpo.push(h('div', { class: 'subtitulo', text: `Archivos peligrosos en ${cfg.carpetas.descargas}` }));
    cuerpo.push(h('div', { class: 'lista' }, a.archivos.map(f => h('div', { class: 'aviso-item' }, h('span', { class: 'punto falla' }),
      h('div', {}, h('div', { class: 'titulo recorte', text: f.ruta, title: f.ruta }), h('div', { class: 'det', text: `${bytes(f.tamano)} · ${fecha(f.fecha)} · no lo abras; si no pertenece a ninguna descarga de arriba, borralo a mano` })), h('span')))));
  }
  if (a.defender.length) {
    cuerpo.push(h('div', { class: 'subtitulo', text: 'Detectado por Windows Defender (últimos 30 días)' }));
    cuerpo.push(h('div', { class: 'lista' }, a.defender.map(d => h('div', { class: 'aviso-item' }, h('span', { class: 'punto falla' }),
      h('div', {}, h('div', { class: 'titulo', text: d.amenaza || 'Amenaza' }), h('div', { class: 'det', text: `${d.ruta} · ${fecha(d.fecha)}${d.accion === 'True' ? ' · Defender ya actuó' : ''}` })), h('span')))));
  }
  const ingC = datos.ingesta && datos.ingesta.ok && datos.ingesta.datos ? visiblesIng('cuarentena', arr(datos.ingesta.datos.cuarentena)) : [];
  if (ingC.length) {
    cuerpo.push(h('div', { class: 'subtitulo', text: 'En la cuarentena de la ingesta (carpeta input)' }));
    cuerpo.push(h('div', { class: 'lista' }, ingC.slice(0, 10).map(c => itemIngesta('falla', c.nombre,
      [c.motivo, 'ya neutralizado: renombrado a .bloqueado y sin permiso de ejecución', c.ruta].filter(Boolean).map(textoValor).join(' · '), c.fecha ? fecha(c.fecha) : '',
      botonesIng('cuarentena', c)))));
  }
  if (!cuerpo.length) cuerpo.push(h('div', { class: 'todo-ok' }, h('span', { class: 'punto ok' }), 'No hay descargas sospechosas ni archivos peligrosos.'));
  cuerpo.push(h('p', { class: 'tenue chico', style: { marginTop: '10px' }, text: `Se revisan los archivos de cada torrent de Radarr y Sonarr (${a.extensiones.map(x => '.' + x).join(' ')}), lo que se bajó antes de salir, lo trabado hace más de ${horasTexto(a.horasTrabado || 48)}, la carpeta ${cfg.carpetas.descargas} y lo que detectó Windows Defender dentro de la carpeta del servidor.` }));
  poner($('#amenazas'), cuerpo);
  $('#amenazas-nota').textContent = 'Descargas falsas, trabadas o con archivos peligrosos.';
}
async function quitarAmenaza(t) {
  const app = t.cola ? APPS[t.cola.app] : null;
  const ok = await confirmar({
    titulo: 'Quitar y bloquear', boton: 'Quitar y bloquear', peligro: true,
    cuerpo: h('div', {},
      h('p', { class: 'recorte', text: t.nombre, title: t.nombre }),
      app
        ? h('p', { text: `${app} lo saca de la cola, lo agrega a su lista de bloqueo (no lo vuelve a bajar) y borra el torrent y sus archivos de qBittorrent. ` +
            (t.situacion === 'no-salio' ? 'No busca otra versión ahora (traería otro falso): la agarra sola cuando salga de verdad.' : 'Después busca otra versión.') })
        : h('p', { text: 'No está en la cola de ninguna app: se borra el torrent de qBittorrent junto con sus archivos. No queda en ninguna lista de bloqueo.' }),
      t.situacion === 'en-disco' ? h('p', { class: 'cuenta-mal', text: 'Parte del archivo peligroso ya está en disco. No lo abras; después de quitarlo, conviene pasar un análisis de Windows Defender.' }) : null)
  });
  if (!ok) return;
  const clave = 'amenaza:' + t.hash;
  ocupados.add(clave); renderAmenazas();
  try {
    const r = await accion({ tipo: 'amenaza-quitar', hash: t.hash });
    if (r.ok) toast('ok', 'Quitado', r.modo === 'cola' ? `${APPS[r.app]} lo bloqueó y ${r.espera ? 'lo va a buscar cuando salga.' : 'va a buscar otra versión.'}` : 'Se borró de qBittorrent con sus archivos.');
    else toast('error', 'No se quitó', MENSAJES[r.codigo] || r.mensaje || '');
  } catch (e) { toast('error', 'No se quitó', e.message); }
  ocupados.delete(clave);
  cargarAmenazas(true); cargarEstado(); cargarSalud(true);
}

// ---------- resumen general ----------
function renderResumen() {
  const e = datos.estado, s = datos.salud, dg = datos.diag, am = datos.amenazas;
  if (!e) return;
  let fallas = e.servicios.filter(x => estadoServicio(x)[0] === 'falla' || !x.cuentaOk).length;
  let avisos = 0;
  if (am) {
    fallas += am.torrents.filter(t => t.situacion === 'en-disco').length + am.archivos.length + am.defender.length;
    avisos += am.torrents.filter(t => t.situacion !== 'en-disco').length;
  }
  if (s) { avisos += s.items.filter(i => i.nivel === 'warning' || i.nivel === 'error').length + s.cola.length + s.caidas.length; }
  if (dg) { fallas += dg.chequeos.filter(c => c.estado === 'falla' || c.estado === 'error').length; avisos += dg.chequeos.filter(c => c.estado === 'aviso').length; }
  const ing = datos.ingesta && datos.ingesta.ok && datos.ingesta.datos;
  if (ing) { fallas += visiblesIng('cuarentena', arr(ing.cuarentena)).length; avisos += visiblesIng('revisar', arr(ing.revisar)).filter(r => !ignoradoIng(r)).length; }
  avisos += avisosRespaldo().length;
  const p = $('#resumen');
  if (fallas) { p.className = 'pill pill-falla'; p.textContent = `${plural(fallas, 'problema', 'problemas')}${avisos ? ' · ' + plural(avisos, 'aviso', 'avisos') : ''}`; }
  else if (avisos) { p.className = 'pill pill-aviso'; p.textContent = `Funciona · ${plural(avisos, 'aviso', 'avisos')}`; }
  else { p.className = 'pill pill-ok'; p.textContent = 'Todo en orden'; }
}

// ---------- ingesta (modulo aparte: carpeta "input", Ingesta-Media.ps1) ----------
// El archivo lo escribe el servicio de ingesta: todo su contenido se muestra como texto.
const RESULTADO_INGESTA = {
  importado: ['ok', 'Importado'], parcial: ['aviso', 'Importado a medias'], revisar: ['aviso', 'Para revisar'],
  cuarentena: ['falla', 'Cuarentena'], error: ['falla', 'Error']
};
const textoValor = v => v == null ? '' : typeof v === 'object' ? JSON.stringify(v) : String(v);
const arr = v => Array.isArray(v) ? v : (v == null ? [] : [v]);
function itemIngesta(nivel, titulo, det, der, botones) {
  return h('div', { class: 'aviso-item' }, h('span', { class: 'punto ' + nivel }),
    h('div', {}, h('div', { class: 'titulo', text: textoValor(titulo) || '(sin nombre)' }), det ? h('div', { class: 'det', text: det }) : null,
      botones && botones.length ? h('div', { class: 'ing-acciones' }, botones) : null),
    h('span', { class: 'tenue chico', text: der || '' }));
}

// Acciones sobre lo que dejó la ingesta en _revisar y _cuarentena. Se manda solo el nombre de la entrada:
// el panel arma la ruta y verifica que esté directamente en esa carpeta. De la cuarentena nunca se abre nada.
// La ingesta relee las carpetas en cada barrido; mientras tanto, lo que ya se movió o borró queda oculto.
const hoja = r => String(r || '').split(/[\\/]/).pop();
const nombreIng = x => hoja(x.ruta) || textoValor(x.nombre);
const ocultosIng = new Map();   // 'zona|nombre' -> "generado" del estado de la ingesta cuando se actuó
function visiblesIng(zona, lista) {
  const gen = datos.ingesta && datos.ingesta.datos ? datos.ingesta.datos.generado : null;
  for (const [k, g] of ocultosIng) if (g !== gen) ocultosIng.delete(k);
  return lista.filter(x => !ocultosIng.has(`${zona}|${nombreIng(x)}`));
}
// "Ignorar" (solo en _revisar) esconde la entrada en el panel sin moverla: lo guarda el panel con nombre + fecha
// del motivo, asi que si vuelve con otro motivo aparece de nuevo.
let verIgnoradosIng = false;
function ignoradoIng(r) {
  const ign = datos.ingesta ? arr(datos.ingesta.ignorados) : [];
  return ign.some(i => i.nombre === textoValor(r.nombre) && String(i.fecha || '') === String(r.fecha || ''));
}
function botonesIng(zona, x) {
  const nombre = nombreIng(x);
  const ocupado = ocupados.has(`ing:${zona}|${nombre}`);
  const ign = zona === 'revisar' && ignoradoIng(x);
  const b = (op, texto, peligro) => h('button', { class: 'btn btn-chico' + (peligro ? ' btn-peligro' : ''), text: texto, disabled: ocupado || null, onclick: () => accionIngesta(op, zona, nombre) });
  // "Abrir carpeta" abre el Explorador en la PC de casa: desde afuera no sirve
  return [cfg.remoto ? null : b('abrir', 'Abrir carpeta'),
    zona === 'revisar' ? b('motivo', 'Ver motivo') : null,
    zona === 'revisar' && !ign ? b('reintentar', 'Reintentar') : null,
    zona === 'revisar' ? (ign ? b('dejar-de-ignorar', 'Dejar de ignorar') : b('ignorar', 'Ignorar')) : null,
    b('borrar', ocupado ? 'Un momento…' : 'Borrar', true)].filter(Boolean);
}
const TITULO_ING = { abrir: 'Abrir carpeta', motivo: 'Motivo', reintentar: 'Reintentar la importación', borrar: 'Mandar a la Papelera', ignorar: 'Ignorar', 'dejar-de-ignorar': 'Dejar de ignorar' };
async function accionIngesta(op, zona, nombre) {
  const carpetaIn = hoja(cfg.panel && cfg.panel.carpetaIngesta) || 'input';
  if (op === 'reintentar' && !await confirmar({
    titulo: TITULO_ING[op], boton: 'Reintentar',
    cuerpo: h('div', {},
      h('p', { class: 'recorte', text: nombre, title: nombre }),
      h('p', { text: `Vuelve a la carpeta ${carpetaIn} y su MOTIVO.txt va a la Papelera. La ingesta lo procesa sola en 1 o 2 minutos.` }),
      h('p', { class: 'tenue chico', text: 'Si antes no le corregiste nada (por ejemplo, el nombre o el [tvdbid-N] que sugiere el motivo), vuelve a "Para revisar a mano" con el mismo motivo. No se pierde nada.' }))
  })) return;
  if (op === 'borrar' && !await confirmar({
    titulo: TITULO_ING[op], boton: 'Mandar a la Papelera', peligro: true,
    cuerpo: h('div', {},
      h('p', { class: 'recorte', text: nombre, title: nombre }),
      h('p', { text: zona === 'cuarentena'
        ? 'Se manda la carpeta entera de la cuarentena (los archivos .bloqueado y su MOTIVO.txt) a la Papelera de reciclaje.'
        : 'Se manda a la Papelera de reciclaje, junto con su MOTIVO.txt.' }),
      h('p', { class: 'tenue chico', text: 'Se puede recuperar desde la Papelera hasta que la vacíes. Si un video es un hardlink de Descargas, solo se va este nombre: el torrent no se toca. Si algo no entra en la Papelera, Windows pregunta antes de borrarlo para siempre.' }))
  })) return;
  const clave = `ing:${zona}|${nombre}`;
  const gen = datos.ingesta && datos.ingesta.datos ? datos.ingesta.datos.generado : null;
  const ocultar = () => ocultosIng.set(`${zona}|${nombre}`, gen);
  ocupados.add(clave); renderIngesta(); renderAmenazas();
  try {
    const r = await accion({ tipo: 'ingesta', op, zona, nombre });
    if (!r.ok) {
      if (r.codigo === 'ingesta-no-esta') ocultar();
      toast(r.codigo === 'cancelado' ? 'info' : 'error', TITULO_ING[op], MENSAJES[r.codigo] || r.mensaje || 'No se pudo.');
    } else if (op === 'motivo') {
      mostrar(`Motivo: ${nombre}`, h('div', {},
        r.grande ? h('p', { text: 'El MOTIVO.txt pesa más de 256 KB: abrilo desde la carpeta.' })
          : h('pre', { text: r.texto || '(No hay MOTIVO.txt para esta entrada.)' }),
        r.archivo ? h('p', { class: 'tenue chico', text: r.archivo }) : null));
    } else if (op === 'reintentar') {
      ocultar();
      toast('ok', TITULO_ING[op], `Volvió a ${carpetaIn} como "${hoja(r.destino)}". La ingesta lo toma en 1 o 2 minutos.` +
        (r.motivoQuedo ? ' El MOTIVO.txt no se pudo mandar a la Papelera: quedó en _revisar.' : ''));
    } else if (op === 'borrar') {
      ocultar();
      toast('ok', TITULO_ING[op], 'Listo: está en la Papelera de reciclaje.');
    } else if (op === 'ignorar' || op === 'dejar-de-ignorar') {
      if (datos.ingesta) datos.ingesta.ignorados = arr(r.ignorados);
      toast('ok', TITULO_ING[op], op === 'ignorar'
        ? 'Ya no aparece en "Para revisar" ni cuenta como aviso. El archivo queda donde está; lo ves con "Mostrar ignorados".'
        : 'Vuelve a aparecer en "Para revisar".');
    } else toast('ok', TITULO_ING[op], 'Se abrió el Explorador con la entrada seleccionada.');
  } catch (e) { toast('error', TITULO_ING[op], e.message); }
  ocupados.delete(clave); renderIngesta(); renderAmenazas(); renderResumen();
}
function bloqueIngesta(titulo, items, fila, max = 10) {
  if (!items.length) return null;
  return h('div', { class: 'ing-bloque' }, h('b', { text: `${titulo} (${items.length})` }),
    h('div', { class: 'lista' }, items.slice(0, max).map(fila)),
    items.length > max ? h('p', { class: 'tenue chico', text: `… y ${items.length - max} más` }) : null);
}
function renderIngesta() {
  const g = datos.ingesta;
  if (!g) return;
  const caja = $('#ingesta');
  if (!g.instalado) {
    poner(caja, h('div', { class: 'ing-cab' }, h('span', { class: 'pill pill-neutro', text: 'No instalado' })),
      h('p', { class: 'tenue chico', text: `Cuando el módulo de ingesta esté instalado, su estado aparece acá (lee ${g.archivo}).` }));
    return;
  }
  if (!g.ok || !g.datos || typeof g.datos !== 'object') { poner(caja, h('p', { class: 'vacio', text: g.error || 'No se pudo leer el estado de la ingesta.' })); return; }
  const d = g.datos, sv = d.servicio || {}, tot = d.totales || {};
  const cuar = visiblesIng('cuarentena', arr(d.cuarentena)), pend = arr(d.pendientes), ult = arr(d.ultimas);
  const revTodas = visiblesIng('revisar', arr(d.revisar));
  const rev = revTodas.filter(r => !ignoradoIng(r)), revIgn = revTodas.filter(ignoradoIng);
  const generado = d.generado || g.modificado;
  const barrido = d.ultimoBarrido || generado;
  // Si no reescribe el estado en 3 barridos (minimo 10 min), el servicio probablemente esta detenido
  const limite = Math.max(600, 3 * (Number(sv.barridoSegundos) || 120)) * 1000;
  const viejo = barrido && (Date.now() - new Date(barrido).getTime()) > limite;
  const [niv, txt] = d.ok === false ? ['falla', 'Con error']
    : cuar.length ? ['falla', `${plural(cuar.length, 'en cuarentena', 'en cuarentena')}`]
    : rev.length ? ['aviso', `${plural(rev.length, 'para revisar', 'para revisar')}`]
    : pend.length ? ['info', `Procesando ${pend.length}`]
    : viejo ? ['aviso', 'Sin novedades del servicio'] : ['ok', 'Funcionando'];
  const pill = { falla: 'pill-falla', aviso: 'pill-aviso', info: 'pill-info', ok: 'pill-ok' }[niv];
  const textoBarrido = [d.ultimoBarrido ? `último barrido ${haceCorto(d.ultimoBarrido)}` : null, d.proximoBarrido ? `próximo ${falta(d.proximoBarrido)}` : null].filter(Boolean).join(' · ');
  poner(caja,
    h('div', { class: 'ing-cab' },
      h('span', { class: 'pill ' + pill, text: txt }),
      sv.carpeta ? h('span', {}, 'Carpeta ', h('code', { text: textoValor(sv.carpeta) })) : null,
      sv.modo ? h('span', { class: 'etiqueta', text: textoValor(sv.modo) }) : null,
      h('span', { class: 'tenue chico', text: textoBarrido || (generado ? `estado escrito ${hace(generado)}` : '') })),
    d.ok === false && d.error ? h('p', { class: 'nota aviso', text: textoValor(d.error) }) : null,
    viejo ? h('p', { class: 'nota aviso', text: `El servicio de ingesta no hace un barrido desde ${fecha(barrido)}: puede estar detenido (tarea "Media - Ingesta").` }) : null,
    h('div', { class: 'ing-datos' },
      [['Importados', tot.importados], ['Para revisar', tot.revisar], ['Cuarentena', tot.cuarentena], ['Errores', tot.errores]]
        .map(([t, v]) => h('div', { class: 'parte' }, h('b', { text: textoValor(v ?? 0) }), h('span', { text: t })))),
    bloqueIngesta('Cuarentena (posibles amenazas)', cuar, c => itemIngesta('falla', c.nombre,
      [c.motivo, arr(c.archivos).length ? 'archivos: ' + arr(c.archivos).slice(0, 5).map(textoValor).join(', ') : null].filter(Boolean).map(textoValor).join(' · '), c.fecha ? fecha(c.fecha) : '',
      botonesIng('cuarentena', c))),
    bloqueIngesta('Para revisar a mano', rev, r => itemIngesta('aviso', r.nombre, textoValor(r.motivo), r.fecha ? fecha(r.fecha) : '', botonesIng('revisar', r))),
    revIgn.length ? h('div', { class: 'ing-bloque' },
      h('p', { class: 'tenue chico' }, `${plural(revIgn.length, 'entrada ignorada', 'entradas ignoradas')} (los archivos quedan en _revisar) · `,
        h('button', { class: 'btn-link', text: verIgnoradosIng ? 'Ocultar' : 'Mostrar ignorados', onclick: () => { verIgnoradosIng = !verIgnoradosIng; renderIngesta(); } })),
      verIgnoradosIng ? h('div', { class: 'lista' }, revIgn.map(r => itemIngesta('info', r.nombre, textoValor(r.motivo), r.fecha ? fecha(r.fecha) : '', botonesIng('revisar', r)))) : null) : null,
    bloqueIngesta('Procesando', pend, p => itemIngesta('info', p.entrada, [p.estado, p.detalle].filter(Boolean).map(textoValor).join(' · '), p.desde ? 'desde ' + fecha(p.desde) : '')),
    bloqueIngesta('Últimas', ult, u => {
      const [n, t] = RESULTADO_INGESTA[String(u.resultado || '').toLowerCase()] || ['info', textoValor(u.resultado)];
      return itemIngesta(n, u.titulo || u.entrada, [u.titulo && u.entrada !== u.titulo ? u.entrada : null, u.tipo, u.detalle, u.quedo ? 'el resto quedó en ' + textoValor(u.quedo) : null].filter(Boolean).map(textoValor).join(' · '), [t, u.fecha ? fecha(u.fecha) : null].filter(Boolean).join(' · '));
    }, 8),
    !cuar.length && !revTodas.length && !pend.length && !ult.length ? h('p', { class: 'vacio', text: 'Todavía no entró nada por la carpeta.' }) : null);
}

// ---------- respaldo: lo escribe Respaldo-Media.ps1 (tarea SYSTEM "Media - Respaldo") ----------
const ALCANCE = { configuracion: 'configuración', datos: 'configuración + metadata', todo: 'todo, con películas y series' };
const TIPO_DESTINO = { carpeta: 'carpeta', gdrive: 'Google Drive', onedrive: 'OneDrive', github: 'GitHub' };
function avisosRespaldo() {
  const g = datos.respaldo;
  if (!g || !g.configurado) return g && !g.carpetaVieja ? ['sin configurar'] : [];
  const e = g.estado || {}, u = e.ultimo, ok = e.ultimoOk;
  const r = [];
  if (u && !u.ok && !e.enCurso) r.push('el último respaldo tuvo fallas');
  // Semanal: si el último bueno tiene más de 8 días, algo no está corriendo
  if (!u && !ok) { if (!e.enCurso) r.push('todavía no corrió ningún respaldo'); }
  else if (!ok || (Date.now() - new Date(ok.fin || ok.inicio).getTime()) > 8 * 864e5) r.push('sin un respaldo bueno en más de 8 días');
  return r;
}
function renderRespaldo() {
  const g = datos.respaldo;
  if (!g) return;
  const caja = $('#respaldo');
  if (!g.configurado) {
    poner(caja, h('div', { class: 'ing-cab' }, h('span', { class: 'pill pill-aviso', text: 'Sin configurar' })),
      h('p', { class: 'tenue chico', text: g.carpetaVieja
        ? `Hoy se copia solo a ${textoValor(g.carpetaVieja)} con el mantenimiento de los domingos. Para cifrarlo y subirlo a Google Drive, OneDrive o GitHub: Configurar-Respaldo.bat en la carpeta del servidor.`
        : 'Corré Configurar-Respaldo.bat en la carpeta del servidor: elegís qué respaldar, a dónde (disco, red, Google Drive, OneDrive o GitHub) y la passphrase.' }));
    $('#btn-respaldo').disabled = true;
    return;
  }
  const e = g.estado || {}, u = e.ultimo, t = g.tarea || {};
  const corriendo = e.enCurso || t.estado === 'Running';
  const av = avisosRespaldo();
  const [pill, txt] = corriendo ? ['pill-info', 'Respaldando…'] : !u ? ['pill-aviso', 'Nunca corrió'] : !u.ok ? ['pill-falla', 'Con fallas'] : av.length ? ['pill-aviso', 'Viejo'] : ['pill-ok', 'Al día'];
  if (!cfg.remoto) $('#btn-respaldo').disabled = corriendo;
  const partesMal = u ? arr(u.partes).filter(p => !p.Ok) : [];
  poner(caja,
    h('div', { class: 'ing-cab' },
      h('span', { class: 'pill ' + pill, text: txt }),
      h('span', { class: 'etiqueta', text: ALCANCE[g.alcance] || textoValor(g.alcance || 'configuración') }),
      h('span', { class: 'tenue chico', text: [corriendo && e.desde ? `empezó ${haceCorto(e.desde)}` : null, t.proximo ? `próximo ${fechaHora(t.proximo)}` : null].filter(Boolean).join(' · ') })),
    u ? h('p', { class: 'chico', text: `Último: ${fechaHora(u.fin || u.inicio)} (${hace(u.fin || u.inicio)}) · ${nf1.format(u.tamanoMB || 0)} MB${e.ultimoOk && e.ultimoOk !== u && !u.ok ? ` · último completo: ${fechaHora(e.ultimoOk.fin)}` : ''}` }) : null,
    av.length && !corriendo ? h('p', { class: 'nota aviso', text: 'Atención: ' + av.join(' y ') + '.' }) : null,
    u ? h('div', { class: 'lista' },
      arr(u.destinos).map(d => itemIngesta(d.Ok ? 'ok' : 'falla', `${textoValor(d.Nombre)} · ${TIPO_DESTINO[d.Tipo] || textoValor(d.Tipo)}${d.Cifrado ? ' · cifrado' : ''}`, textoValor(d.Detalle), d.Ok ? 'subido' : 'falló')),
      partesMal.map(p => itemIngesta('falla', textoValor(p.Que), textoValor(p.Detalle), 'no se respaldó'))) : null,
    u && u.log ? h('p', { class: 'tenue chico' }, 'Log: ', h('code', { text: textoValor(u.log) })) : null);
}
async function respaldarAhora() {
  const ok = await confirmar({
    titulo: 'Respaldar ahora', boton: 'Respaldar',
    cuerpo: h('div', {},
      h('p', { text: 'Corre ya la tarea "Media - Respaldo": pide un backup a cada app, lo cifra y lo sube a cada destino. Seerr se detiene unos segundos para copiar su base.' }),
      h('p', { class: 'tenue', text: 'Tarda unos minutos. El resultado aparece en esta tarjeta.' }))
  });
  if (ok) ejecutar('respaldo', { tipo: 'respaldo' }, 'Respaldo', { alTerminar: () => revisar('respaldo') });
}

// ---------- tiempo real: el panel revisa en segundo plano y la pagina pregunta que hay de nuevo ----------
// Cada tarjeta muestra cuando se actualizo su dato y cuando toca la proxima revision.
const TARJETAS = { servicios: 'estado', descargas: 'estado', salud: 'salud', amenazas: 'amenazas', diag: 'diagnostico', espacio: 'espacio', ingesta: 'ingesta', respaldo: 'respaldo' };
let version = 0, meta = null, sondeoOk = false, ultimoSondeo = 0;
function cadaMin(m) { return m >= 60 && m % 60 === 0 ? (m === 60 ? '1 h' : `${m / 60} h`) : `${m} min`; }
function haceCorto(iso) {
  if (!iso) return '';
  const s = Math.max(0, (Date.now() - new Date(iso).getTime()) / 1000);
  if (s < 60) return `hace ${Math.round(s)} s`;
  return hace(iso);
}
function falta(iso) {
  if (!iso) return '';
  const s = (new Date(iso).getTime() - Date.now()) / 1000;
  if (s <= 1) return 'ya';
  if (s < 60) return `en ${Math.round(s)} s`;
  if (s < 3600) return `en ${Math.round(s / 60)} min`;
  return `en ${nf1.format(s / 3600)} h`;
}
function renderMeta() {
  if (!meta) return;
  for (const el of document.querySelectorAll('.meta[data-tarea]')) {
    const t = meta.tareas[el.dataset.tarea];
    if (!t) continue;
    const partes = el.dataset.prefijo ? [el.dataset.prefijo + ' '] : [];
    if (t.corriendo) partes.push(h('span', { class: 'girando' }), ' revisando…');
    else if (t.pedido) partes.push(h('span', { class: 'girando' }), ' en cola…');
    else {
      partes.push(t.ultimo ? `actualizado ${haceCorto(t.ultimo)}` : 'todavía sin revisar');
      if (t.proximo) partes.push(` · próxima ${falta(t.proximo)}`);
    }
    if (t.error) partes.push(h('span', { class: 'meta-error', title: t.error, text: ' · falló la última revisión' }));
    poner(el, partes);
    el.title = t.ms != null ? `La última revisión tardó ${nf1.format(t.ms / 1000)} s` : '';
  }
  for (const b of document.querySelectorAll('[data-revisar]')) {
    const ocup = b.dataset.revisar.split(',').some(k => meta.tareas[k] && (meta.tareas[k].corriendo || meta.tareas[k].pedido));
    b.disabled = ocup || null;
  }
  const est = meta.tareas.estado;
  const a = $('#actualizado');
  poner(a, h('span', { class: 'punto ' + (sondeoOk ? 'ok vivo' : 'falla') }), sondeoOk ? ` En vivo${est && est.ultimo ? ' · estado ' + haceCorto(est.ultimo) : ''}` : ' Sin conexión con el panel');
}

async function revisar(...tareas) {
  try { await api('/api/revisar', { method: 'POST', body: JSON.stringify({ tareas }) }); }
  catch (e) { if (!caido) toast('error', 'No se pudo pedir la revisión', e.message); return; }
  sondear();
}
// Nombres de antes: ahora piden la revision y el resultado llega con el sondeo
const cargarEstado = () => revisar('estado');
const cargarSalud = () => revisar('salud');
const cargarDiag = () => revisar('diagnostico');
const cargarAmenazas = () => revisar('amenazas');
const cargarEspacio = () => revisar('espacio');

let sondeando = false;
async function sondear() {
  if (sondeando || caido) return;
  sondeando = true;
  let r;
  try { r = await api('/api/novedades?v=' + version); sondeoOk = true; }
  catch { sondeoOk = false; sondeando = false; renderMeta(); return; }
  sondeando = false;
  ultimoSondeo = Date.now();
  meta = r; version = r.version;
  const d = r.datos || {};
  if (d.estado) { datos.estado = d.estado; renderKpis(); renderServicios(); renderDescargas(); }
  if (d.salud) { datos.salud = d.salud; renderSalud(); renderServicios(); }
  if (d.diagnostico) { datos.diag = d.diagnostico; renderDiag(); }
  if (d.amenazas) { datos.amenazas = d.amenazas; renderAmenazas(); }
  if (d.espacio) {
    // Si la lista se regenero mientras habia algo tildado, se destilda lo que dejo de ser candidato
    const antes = datos.espacio;
    if (antes && antes.csvFecha !== d.espacio.csvFecha && seleccion.size) {
      const sigue = new Set(d.espacio.filas.filter(f => f.candidato).map(f => f.clave));
      const quitados = [...seleccion].filter(k => !sigue.has(k));
      quitados.forEach(k => seleccion.delete(k));
      if (quitados.length) toast('info', 'La lista de candidatos se regeneró', `Se destildó ${plural(quitados.length, 'elemento que ya no es candidato', 'elementos que ya no son candidatos')}.`);
    }
    datos.espacio = d.espacio; renderEspacio();
  }
  if (d.ingesta) { datos.ingesta = d.ingesta; renderIngesta(); renderAmenazas(); }
  if (d.respaldo) { datos.respaldo = d.respaldo; renderRespaldo(); }
  if (Object.keys(d).length) renderResumen();
  renderMeta();
}
function ciclo() {
  // Con la ventana minimizada se pregunta menos seguido
  // Sin conexion (desde afuera) se reintenta cada 8 s para no gastar bateria
  setTimeout(async () => { await sondear(); if (!caido) ciclo(); }, document.hidden ? 15000 : (fallasRed > 2 ? 8000 : 2000));
}

document.addEventListener('DOMContentLoaded', async () => {
  $('#btn-actualizar').addEventListener('click', () => revisar('estado', 'ingesta', 'salud', 'amenazas', 'diagnostico', 'espacio'));
  for (const b of document.querySelectorAll('[data-revisar]')) b.addEventListener('click', () => revisar(...b.dataset.revisar.split(',')));
  $('#btn-reporte').addEventListener('click', regenerar);
  $('#btn-canales').addEventListener('click', actualizarCanales);
  $('#btn-mantenimiento').addEventListener('click', correrMantenimiento);
  $('#btn-respaldo').addEventListener('click', respaldarAhora);
  document.addEventListener('visibilitychange', () => { if (!document.hidden && Date.now() - ultimoSondeo > 3000) sondear(); });
  await cargarConfig();
  await sondear();
  ciclo();
  // "hace N s" y "proxima en N s" avanzan solos
  setInterval(renderMeta, 1000);
  setInterval(() => { if (!document.hidden && !caido && datos.diag) renderDiag(); }, 60000);
});
