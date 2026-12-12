#!/usr/bin/env python3
"""
configurar.py - Configura por API el servidor de medios en Docker (idempotente: se puede correr las veces que quieras).
Es la version para Linux/Docker de instalador/lib/Arr.ps1 y Apps.ps1: mismos criterios, mismos puntajes.

Lo corre instalar.sh dentro del contenedor "configurador" (python, sin dependencias), en la red interna de Docker:
  docker compose run --rm configurador <paso> [--solo-revisar]

Pasos:
  qbittorrent-inicial  Antes del primer arranque: acepta el aviso legal y pone usuario y clave de la Web UI
  apps                 qBittorrent, Radarr, Sonarr, Prowlarr y Bazarr
  jellyfin             Bibliotecas, redes, limites remotos y aceleracion por hardware (necesita JELLYFIN_API_KEY)
  seerr                Conecta Seerr con Radarr y Sonarr (despues de su asistente)
  todo                 apps + jellyfin + seerr (los dos ultimos solo si ya se puede)

Variables (las pasa compose.yaml desde .env): CARPETA_*, RED_LOCAL, SUBRED_DOCKER, IP_SERVIDOR, GPU,
USUARIO_ADMIN, CLAVE_ADMIN (no se guarda en ningun lado), JELLYFIN_API_KEY.
Las API keys de cada app se leen de su configuracion (/apps/<app>/...): no hay ninguna en el codigo.
"""
import base64
import hashlib
import http.cookiejar
import json
import os
import re
import secrets
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

APPS = '/apps'
SOLO_REVISAR = '--solo-revisar' in sys.argv
DATOS = '/data'
PELICULAS = f"{DATOS}/{os.environ.get('CARPETA_PELICULAS', 'Movies')}"
SERIES = f"{DATOS}/{os.environ.get('CARPETA_SERIES', 'Shows')}"
DESCARGAS = f"{DATOS}/{os.environ.get('CARPETA_DESCARGAS', 'Descargas')}"
USUARIO = os.environ.get('USUARIO_ADMIN') or 'admin'
CLAVE = os.environ.get('CLAVE_ADMIN') or ''
IP = os.environ.get('IP_SERVIDOR') or '127.0.0.1'
GPU = (os.environ.get('GPU') or 'ninguna').lower()

PUERTOS = {'radarr': 7878, 'sonarr': 8989, 'prowlarr': 9696, 'bazarr': 6767, 'qbittorrent': 8080, 'jellyfin': 8096, 'seerr': 5055}
EXCLUIDOS = ['*.exe', '*.lnk', '*.scr', '*.bat', '*.cmd', '*.com', '*.pif', '*.vbs', '*.js', '*.msi', '*.zipx']
EXT_SUBTITULOS = 'srt,ass,ssa,sub,idx,vtt'

# Mismas expresiones que instalador/lib/Arr.ps1
RE_ESPANOL = r'\b(LATINO|LATAM|CASTELLANO|SPANISH|ESPA(N|Ñ)OL|ESP|SPA)\b'
RE_MULTI = r'\b(MULTi(\d+)?|DUAL([ ._-]?AUDIO)?)\b'
RE_AUDIO_DESCRIPTIVO = r'\bAudio[ ._-]?Descri(ption|ptive)\b|\bDescriptive[ ._-]?Audio\b'
RE_FALSO = r'SelfExtract|Self[ ._-]?Extract|\.(zip|rar|7z|exe|scr|lnk|bat|cmd|msi|iso)\s*$|\bPassword(ed)?\b'
# Idioma antes que resolucion. minFormatScore -1000: lo de -5000 y -10000 queda siempre rechazado
PUNTOS = {'Multi-audio con espanol': 150, 'Original + espanol': 150, 'Latino': 100, 'Doblada sin original': -300,
          '4K': 0, 'Audio descriptiva': -5000, 'Falso o ejecutable': -10000, 'Crunchyroll (anime)': 300}

pendientes = []


# --- Salida ---
def ok(t): print(f'  [OK] {t}', flush=True)
def info(t): print(f'  {t}', flush=True)
def aviso(t): print(f'  [!] {t}', flush=True)
def falla(t): print(f'  [X] {t}', flush=True)
def paso(t): print(f'\n== {t}', flush=True)


def cambio(descripcion, accion):
    """Todo lo que cambia algo pasa por aca, para respetar --solo-revisar."""
    if SOLO_REVISAR:
        info(f'(revision) {descripcion}')
        return None
    r = accion()
    ok(descripcion)
    return r


# --- HTTP ---
class Api:
    def __init__(self, base, headers=None, cookies=False):
        self.base = base.rstrip('/')
        self.headers = headers or {}
        handlers = [urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar())] if cookies else []
        self.opener = urllib.request.build_opener(*handlers)

    def __call__(self, metodo, ruta, cuerpo=None, form=None, crudo=False):
        datos, h = None, dict(self.headers)
        if form is not None:
            datos = urllib.parse.urlencode(form).encode()
            h['Content-Type'] = 'application/x-www-form-urlencoded'
        elif cuerpo is not None:
            datos = json.dumps(cuerpo).encode()
            h['Content-Type'] = 'application/json'
        req = urllib.request.Request(f'{self.base}/{ruta.lstrip("/")}', data=datos, headers=h, method=metodo)
        try:
            with self.opener.open(req, timeout=60) as r:
                texto = r.read().decode('utf-8', 'replace')
        except urllib.error.HTTPError as e:
            detalle = e.read().decode('utf-8', 'replace')[:300]
            raise RuntimeError(f'{metodo} {ruta}: HTTP {e.code} {detalle}') from None
        if crudo:
            return texto
        return json.loads(texto) if texto.strip() else None


def esperar(url, segundos=180):
    fin = time.time() + segundos
    while time.time() < fin:
        try:
            with urllib.request.urlopen(url, timeout=10):
                return True
        except urllib.error.HTTPError:
            return True  # responde (aunque pida login)
        except Exception:
            time.sleep(3)
    return False


# --- Claves de cada app (se leen de su configuracion) ---
def key_arr(app):
    return ET.parse(f'{APPS}/{app}/config.xml').getroot().findtext('ApiKey')


def key_bazarr():
    texto = open(f'{APPS}/bazarr/config/config.yaml', encoding='utf-8').read()
    m = re.search(r'(?ms)^auth:.*?^\s+apikey:\s*([0-9a-f]+)', texto)
    if not m:
        raise RuntimeError('no encontre la API key de Bazarr en config/config.yaml')
    return m.group(1)


def key_seerr():
    return json.load(open(f'{APPS}/seerr/settings.json', encoding='utf-8'))['main']['apiKey']


def arr(app):
    version = 'v1' if app == 'prowlarr' else 'v3'
    return Api(f'http://{app}:{PUERTOS[app]}/api/{version}', {'X-Api-Key': key_arr(app)})


def campos(obj, valores):
    for f in obj.get('fields', []):
        if f['name'] in valores:
            f['value'] = valores[f['name']]
    return obj


def campo(obj, nombre):
    return next((f.get('value') for f in obj.get('fields', []) if f['name'] == nombre), None)


def exigir_clave():
    if not CLAVE:
        raise RuntimeError('falta CLAVE_ADMIN (instalar.sh la pide y la pasa sin guardarla)')


# --- qBittorrent ---
def hash_qbittorrent(clave):
    """Mismo formato que qBittorrent: PBKDF2-SHA512, 100000 iteraciones, sal de 16 bytes."""
    sal = secrets.token_bytes(16)
    clave_derivada = hashlib.pbkdf2_hmac('sha512', clave.encode(), sal, 100000, 64)
    return f'@ByteArray({base64.b64encode(sal).decode()}:{base64.b64encode(clave_derivada).decode()})'


def qbittorrent_inicial():
    paso('qBittorrent: configuracion inicial')
    conf = f'{APPS}/qbittorrent/qBittorrent/qBittorrent.conf'
    if os.path.exists(conf):
        ok('qBittorrent ya tiene configuracion')
        return
    exigir_clave()

    def escribir():
        os.makedirs(os.path.dirname(conf), exist_ok=True)
        with open(conf, 'w', encoding='utf-8') as f:
            f.write('[LegalNotice]\nAccepted=true\n\n[Preferences]\nWebUI\\Port=8080\n'
                    f'WebUI\\Username={USUARIO}\nWebUI\\Password_PBKDF2="{hash_qbittorrent(CLAVE)}"\n')
        os.chmod(conf, 0o600)
    cambio(f'qBittorrent: aviso legal aceptado y Web UI con usuario {USUARIO}', escribir)


def configurar_qbittorrent():
    paso('qBittorrent')
    exigir_clave()
    base = f'http://qbittorrent:{PUERTOS["qbittorrent"]}'
    if not esperar(f'{base}/api/v2/app/version'):
        raise RuntimeError('qBittorrent no responde')
    qb = Api(f'{base}/api/v2', {'Referer': base}, cookies=True)
    # qBittorrent 5.x responde 204 sin cuerpo; los anteriores, "Ok." (y "Fails." si la clave no es)
    try:
        respuesta = qb('POST', 'auth/login', form={'username': USUARIO, 'password': CLAVE}, crudo=True).strip()
    except RuntimeError:
        respuesta = 'Fails.'
    if respuesta not in ('Ok.', ''):
        raise RuntimeError('qBittorrent rechazo el usuario o la clave (¿es la misma clave de la primera instalacion?)')
    p = qb('GET', 'app/preferences')
    deseado = {'save_path': DESCARGAS, 'auto_tmm_enabled': True, 'torrent_changed_tmm_enabled': True,
               'save_path_changed_tmm_enabled': True, 'category_changed_tmm_enabled': True,
               'excluded_file_names_enabled': True, 'excluded_file_names': '\n'.join(EXCLUIDOS)}
    distinto = {k: v for k, v in deseado.items() if str(p.get(k, '')).rstrip('/') != str(v)}
    if distinto:
        cambio(f'qBittorrent: {", ".join(distinto)}', lambda: qb('POST', 'app/setPreferences', form={'json': json.dumps(distinto)}, crudo=True))
    else:
        ok('qBittorrent: rutas, modo automatico y archivos peligrosos excluidos')
    cats = qb('GET', 'torrents/categories') or {}
    for c in ('radarr', 'sonarr'):
        ruta = f'{DESCARGAS}/{c}'
        if c in cats and cats[c].get('savePath', '').rstrip('/') == ruta:
            ok(f'qBittorrent: categoria {c}')
            continue
        accion = 'editCategory' if c in cats else 'createCategory'
        cambio(f'qBittorrent: categoria {c} -> {ruta}', lambda c=c, ruta=ruta, accion=accion: qb('POST', f'torrents/{accion}', form={'category': c, 'savePath': ruta}, crudo=True))


# --- Radarr / Sonarr / Prowlarr ---
def login_arr(app):
    a = arr(app)
    h = a('GET', 'config/host')
    if h.get('authenticationMethod') == 'forms' and h.get('authenticationRequired') == 'enabled':
        ok(f'{app}: pide usuario y clave')
        return
    exigir_clave()

    def aplicar():
        h.update({'authenticationMethod': 'forms', 'authenticationRequired': 'enabled', 'username': USUARIO,
                  'password': CLAVE, 'passwordConfirmation': CLAVE})
        a('PUT', f'config/host/{h["id"]}', h)
        try:
            a('POST', 'system/restart')
        except Exception:
            pass
        time.sleep(8)
        if not esperar(f'http://{app}:{PUERTOS[app]}/ping', 120):
            raise RuntimeError(f'{app} no volvio despues del reinicio')
    # En Docker todo llega desde una IP privada: "deshabilitado para direcciones locales" seria nunca pedirlo
    cambio(f'{app}: usuario y clave siempre (Forms)', aplicar)


def carpeta_raiz(app, ruta):
    a = arr(app)
    if any(r['path'].rstrip('/') == ruta for r in a('GET', 'rootfolder')):
        ok(f'{app}: carpeta raiz {ruta}')
        return
    cambio(f'{app}: carpeta raiz {ruta}', lambda: a('POST', 'rootfolder', {'path': ruta}))


def nombres(app):
    a = arr(app)
    n = a('GET', 'config/naming')
    if app == 'radarr':
        deseado = {'renameMovies': True, 'standardMovieFormat': '{Movie Title} ({Release Year})', 'movieFolderFormat': '{Movie Title} ({Release Year})'}
    else:
        ep = '{Series Title} - S{season:00}E{episode:00} - {Episode Title}'
        deseado = {'renameEpisodes': True, 'standardEpisodeFormat': ep, 'animeEpisodeFormat': ep, 'seasonFolderFormat': 'Season {season:00}',
                   'seriesFolderFormat': '{Series TitleYear}', 'multiEpisodeStyle': 5}
    dif = [k for k, v in deseado.items() if n.get(k) != v]
    if not dif:
        ok(f'{app}: formato de nombres')
        return
    n.update(deseado)
    cambio(f'{app}: formato de nombres ({", ".join(dif)})', lambda: a('PUT', f'config/naming/{n["id"]}', n))


def manejo_archivos(app):
    a = arr(app)
    m = a('GET', 'config/mediamanagement')
    deseado = {'copyUsingHardlinks': True, 'importExtraFiles': True, 'extraFileExtensions': EXT_SUBTITULOS, 'downloadPropersAndRepacks': 'doNotPrefer'}
    dif = [k for k, v in deseado.items() if m.get(k) != v]
    if not dif:
        ok(f'{app}: hardlinks, subtitulos y repacks')
        return
    m.update(deseado)
    cambio(f'{app}: manejo de archivos ({", ".join(dif)})', lambda: a('PUT', f'config/mediamanagement/{m["id"]}', m))


def cliente_descarga(app):
    exigir_clave()
    a = arr(app)
    deseado = {'host': 'qbittorrent', 'port': PUERTOS['qbittorrent'], 'useSsl': False, 'urlBase': '', 'username': USUARIO, 'password': CLAVE,
               'movieCategory' if app == 'radarr' else 'tvCategory': app}
    existente = next((c for c in a('GET', 'downloadclient') if c['implementation'] == 'QBittorrent'), None)
    if existente:
        if campo(existente, 'host') == 'qbittorrent' and int(campo(existente, 'port') or 0) == PUERTOS['qbittorrent'] and campo(existente, 'username') == USUARIO:
            ok(f'{app}: cliente qBittorrent')
            return
        cambio(f'{app}: cliente qBittorrent en qbittorrent:8080', lambda: a('PUT', f'downloadclient/{existente["id"]}', campos(existente, deseado)))
        return
    s = next(c for c in a('GET', 'downloadclient/schema') if c['implementation'] == 'QBittorrent')
    s.update({'name': 'qBittorrent', 'enable': True, 'priority': 1, 'removeCompletedDownloads': True, 'removeFailedDownloads': True})
    cambio(f'{app}: agregar qBittorrent (categoria {app})', lambda: a('POST', 'downloadclient', campos(s, deseado)))


def spec(esquema, impl, nombre, valor, requerido, negado=False):
    s = json.loads(json.dumps(next(x for x in esquema if x['implementation'] == impl)))
    s.update({'name': nombre, 'required': requerido, 'negate': negado})
    for f in s.get('fields', []):
        if f['name'] == 'value':
            f['value'] = valor
    return s


def custom_formats(app):
    a = arr(app)
    esq = a('GET', 'customformat/schema')
    idiomas = {l['name']: l['id'] for l in a('GET', 'language')}
    latino, espanol, original = idiomas.get('Spanish (Latino)'), idiomas.get('Spanish'), -2
    defs = {
        'Multi-audio con espanol': [spec(esq, 'ReleaseTitleSpecification', 'MULTi / DUAL en el titulo', RE_MULTI, True),
                                    spec(esq, 'LanguageSpecification', 'Uno de los idiomas es Spanish', espanol, False),
                                    spec(esq, 'LanguageSpecification', 'Uno de los idiomas es Spanish (Latino)', latino, False)],
        'Original + espanol': [spec(esq, 'LanguageSpecification', 'Incluye el idioma original', original, True),
                               spec(esq, 'ReleaseTitleSpecification', 'Espanol o latino en el titulo', RE_ESPANOL, True)],
        'Latino': [spec(esq, 'LanguageSpecification', 'Idioma Spanish (Latino)', latino, False),
                   spec(esq, 'ReleaseTitleSpecification', 'LATINO / LATAM en el titulo', r'\b(LATINO|LATAM|LAT)\b', False)],
        'Doblada sin original': [spec(esq, 'LanguageSpecification', 'NO incluye el idioma original', original, True, True),
                                 spec(esq, 'ReleaseTitleSpecification', 'Espanol o latino en el titulo', RE_ESPANOL, True),
                                 spec(esq, 'ReleaseTitleSpecification', 'NO es MULTi ni DUAL', RE_MULTI, True, True)],
        'Audio descriptiva': [spec(esq, 'ReleaseTitleSpecification', 'Audio Description en el titulo', RE_AUDIO_DESCRIPTIVO, True)],
        'Falso o ejecutable': [spec(esq, 'ReleaseTitleSpecification', 'Archivo comprimido o ejecutable en el titulo', RE_FALSO, True)],
    }
    if app == 'radarr':
        defs['4K'] = [spec(esq, 'ResolutionSpecification', 'Resolucion 2160p', 2160, True)]
    # Anime: las versiones de Crunchyroll traen subtitulos latino y espanol adentro; las de Netflix "Multi-Subs" (Asia) no
    if app == 'sonarr':
        defs['Crunchyroll (anime)'] = [spec(esq, 'ReleaseTitleSpecification', 'CR o Crunchyroll en el titulo', r'\b(CR|Crunchyroll)\b', True)]
    existentes = {c['name']: c for c in a('GET', 'customformat')}
    for nombre, specs in defs.items():
        e = existentes.get(nombre)
        if e and len(e['specifications']) == len(specs):
            ok(f"{app}: Custom Format '{nombre}'")
            continue
        cuerpo = {'name': nombre, 'includeCustomFormatWhenRenaming': False, 'specifications': specs}
        if e:
            cuerpo['id'] = e['id']
            cambio(f"{app}: Custom Format '{nombre}'", lambda e=e, cuerpo=cuerpo: a('PUT', f'customformat/{e["id"]}', cuerpo))
        else:
            cambio(f"{app}: Custom Format '{nombre}'", lambda cuerpo=cuerpo: a('POST', 'customformat', cuerpo))


def agrupar(perfil, resoluciones, id_grupo, nombre):
    """Junta las calidades de esas resoluciones (sin Remux) en un grupo: valen igual y decide el idioma."""
    todas = []
    for it in perfil['items']:
        todas += [it['quality']] if it.get('quality') else [s['quality'] for s in it.get('items', [])]
    elegidas = [q for q in todas if int(q.get('resolution') or 0) in resoluciones and not re.search('Remux|BR-DISK|Raw-HD', q['name'])]
    ids = {q['id'] for q in elegidas}
    resto = [{'quality': q, 'items': [], 'allowed': False} for q in todas if q['id'] not in ids]
    grupo = {'id': id_grupo, 'name': nombre, 'items': [{'quality': q, 'items': [], 'allowed': True} for q in elegidas], 'allowed': True}
    perfil['items'] = resto + [grupo]
    perfil['cutoff'] = id_grupo
    return perfil


def perfiles(app):
    a = arr(app)
    cfs = {c['id']: c['name'] for c in a('GET', 'customformat')}
    lista = a('GET', 'qualityprofile')
    # Radarr: "Mejor disponible" (1080p y 4K en un solo grupo; el 4K suma poco)
    if app == 'radarr' and not any(p['name'] == 'Mejor disponible' for p in lista):
        base = json.loads(json.dumps(next(p for p in lista if p['name'] == 'HD-1080p')))
        base.pop('id', None)
        base['name'] = 'Mejor disponible'
        cambio('radarr: crear el perfil "Mejor disponible"', lambda: a('POST', 'qualityprofile', agrupar(base, [1080, 2160], 1004, '1080p o 4K')))
        lista = a('GET', 'qualityprofile')
    grupos = {'HD-1080p': ([1080], 1001, '1080p'), 'Ultra-HD': ([2160], 1002, '2160p')}
    for p in lista:
        antes = json.dumps(p, sort_keys=True)
        for fi in p.get('formatItems', []):
            n = cfs.get(fi['format'])
            if n in PUNTOS:
                fi['score'] = PUNTOS[n]
            if app == 'radarr' and p['name'] == 'Mejor disponible' and n == '4K':
                fi['score'] = 50
        p['minFormatScore'] = -1000
        if 'language' in p and (p['language'] or {}).get('id') != -1:
            p['language'] = {'id': -1, 'name': 'Any'}
        permitidos = [i for i in p['items'] if i.get('allowed')]
        agrupado = len(permitidos) == 1 and not permitidos[0].get('quality')
        if p['name'] in grupos and not agrupado:
            p = agrupar(p, *grupos[p['name']])
        if p['name'] in ('HD-1080p', 'Ultra-HD', 'Mejor disponible'):
            # Tope 400 = original + latino (150 + 150 + 100): un dual con castellano (300) sigue esperando uno con latino
            p.update({'upgradeAllowed': True, 'cutoffFormatScore': 400, 'minUpgradeFormatScore': 100})
        if json.dumps(p, sort_keys=True) == antes:
            ok(f"{app}: perfil '{p['name']}'")
            continue
        cambio(f"{app}: perfil '{p['name']}' (puntajes de idioma y calidades)", lambda p=p: a('PUT', f'qualityprofile/{p["id"]}', p))


def prowlarr_apps():
    a = arr('prowlarr')
    existentes = a('GET', 'applications')
    esq = a('GET', 'applications/schema')
    for impl, app, sync in (('Radarr', 'radarr', 'addOnly'), ('Sonarr', 'sonarr', 'fullSync')):
        if any(x['implementation'] == impl for x in existentes):
            ok(f'prowlarr: conectado a {impl}')
            continue
        s = json.loads(json.dumps(next(x for x in esq if x['implementation'] == impl)))
        s.update({'name': impl, 'syncLevel': sync})
        campos(s, {'prowlarrUrl': f'http://prowlarr:{PUERTOS["prowlarr"]}', 'baseUrl': f'http://{app}:{PUERTOS[app]}', 'apiKey': key_arr(app)})
        cambio(f'prowlarr: conectar {impl}', lambda s=s: a('POST', 'applications', s))
    perfil = next((p for p in a('GET', 'appprofile') if p['name'] == 'Standard'), None)
    if perfil and perfil.get('minimumSeeders', 0) < 3:
        perfil['minimumSeeders'] = 3
        cambio('prowlarr: minimo 3 seeders', lambda: a('PUT', f'appprofile/{perfil["id"]}', perfil))


def seeders_radarr(minimo=5):
    """Los indexadores que agrega Prowlarr llegan con 3; para peliculas se piden 5 (los 4K muertos figuran con seeders)."""
    a = arr('radarr')
    for ix in a('GET', 'indexer'):
        v = campo(ix, 'minimumSeeders')
        if v is None or int(v) >= minimo:
            continue
        campos(ix, {'minimumSeeders': minimo})
        cambio(f'radarr: {ix["name"]} con minimo {minimo} seeders', lambda ix=ix: a('PUT', f'indexer/{ix["id"]}?forceSave=true', ix))


# --- Bazarr ---
def configurar_bazarr():
    paso('Bazarr')
    if not esperar(f'http://bazarr:{PUERTOS["bazarr"]}/', 180):
        raise RuntimeError('Bazarr no responde')
    b = Api(f'http://bazarr:{PUERTOS["bazarr"]}/api', {'X-API-KEY': key_bazarr()})
    s = b('GET', 'system/settings')
    g = s.get('general', {})
    aviso_cuenta = f'Bazarr: cargar tu cuenta de OpenSubtitles.com (Settings > Providers) en http://{IP}:{PUERTOS["bazarr"]} o 127.0.0.1'
    if g.get('use_radarr') and g.get('use_sonarr') and s.get('radarr', {}).get('ip') == 'radarr' and s.get('auth', {}).get('type') == 'form':
        ok('Bazarr ya configurado')
        if 'opensubtitlescom' not in (g.get('enabled_providers') or []):
            pendientes.append(aviso_cuenta)
        return
    exigir_clave()
    # Latino primero; si no hay, espanol de Espana; si tampoco, ingles. Cutoff en latino: cuando aparece, reemplaza a los otros.
    # audio_exclude: no baja subtitulos en espanol si el audio ya es espanol
    perfil = [{'profileId': 1, 'name': 'Latino (respaldo espanol e ingles)', 'cutoff': 1, 'originalFormat': None, 'tag': None,
               'mustContain': [], 'mustNotContain': [],
               # hi Excluded: en espanol nunca subtitulos para sordos; en ingles acepta los dos (remove_HI los limpia)
               'items': [{'id': 1, 'language': 'ea', 'audio_exclude': 'True', 'audio_only_include': 'False', 'hi': 'Excluded', 'forced': 'False'},
                         {'id': 3, 'language': 'es', 'audio_exclude': 'True', 'audio_only_include': 'False', 'hi': 'Excluded', 'forced': 'False'},
                         {'id': 2, 'language': 'en', 'audio_exclude': 'False', 'audio_only_include': 'False', 'hi': 'False', 'forced': 'False'}]}]
    # Las listas van como pares repetidos (un JSON en languages-enabled los deshabilita a todos)
    form = [('settings-general-use_radarr', 'true'), ('settings-general-use_sonarr', 'true'),
            ('settings-radarr-ip', 'radarr'), ('settings-radarr-port', str(PUERTOS['radarr'])), ('settings-radarr-apikey', key_arr('radarr')),
            ('settings-sonarr-ip', 'sonarr'), ('settings-sonarr-port', str(PUERTOS['sonarr'])), ('settings-sonarr-apikey', key_arr('sonarr')),
            ('languages-enabled', 'ea'), ('languages-enabled', 'es'), ('languages-enabled', 'en'),
            ('languages-profiles', json.dumps(perfil)),
            ('settings-general-serie_default_enabled', 'true'), ('settings-general-serie_default_profile', '1'),
            ('settings-general-movie_default_enabled', 'true'), ('settings-general-movie_default_profile', '1'),
            ('settings-general-enabled_providers', 'embeddedsubtitles'), ('settings-general-enabled_providers', 'subtis'),
            ('settings-general-enabled_providers', 'yifysubtitles'),
            # .sdh en vez de .hi: Jellyfin lee ".hi" como el codigo de idioma hindi
            ('settings-general-hi_extension', 'sdh'),
            # Calidad: limpia marcas para sordos, sincroniza con el audio (ffsubsync), sin traducciones automaticas ni por IA,
            # y durante 30 dias cambia un subtitulo por uno mejor (series semanales)
            ('subzero-remove_HI', 'true'), ('settings-subsync-use_subsync', 'true'),
            ('settings-opensubtitlescom-include_ai_translated', 'false'), ('settings-opensubtitlescom-include_machine_translated', 'false'),
            ('settings-general-upgrade_subs', 'true'), ('settings-general-days_to_upgrade_subs', '30'),
            ('settings-auth-type', 'form'), ('settings-auth-username', USUARIO), ('settings-auth-password', CLAVE)]

    def aplicar():
        b('POST', 'system/settings', form=form, crudo=True)
        try:
            b('POST', 'system?action=restart', crudo=True)
        except Exception:
            pass
    cambio('Bazarr: Radarr y Sonarr conectados, perfil latino > espanol > ingles, usuario y clave', aplicar)
    pendientes.append(aviso_cuenta)


def configurar_apps():
    for app in ('radarr', 'sonarr', 'prowlarr'):
        if not esperar(f'http://{app}:{PUERTOS[app]}/ping', 180):
            raise RuntimeError(f'{app} no responde')
    paso('Radarr, Sonarr y Prowlarr')
    for app in ('radarr', 'sonarr', 'prowlarr'):
        login_arr(app)
    carpeta_raiz('radarr', PELICULAS)
    carpeta_raiz('sonarr', SERIES)
    for app in ('radarr', 'sonarr'):
        nombres(app)
        manejo_archivos(app)
        cliente_descarga(app)
        custom_formats(app)
        perfiles(app)
    prowlarr_apps()
    seeders_radarr(5)
    if not arr('prowlarr')('GET', 'indexer'):
        pendientes.append('Prowlarr: agregar tus indexadores (qué sitios usar es decision tuya) y volver a correr ./instalar.sh')


# --- Jellyfin ---
def aceleracion(jf):
    enc = jf('GET', 'System/Configuration/encoding')
    if enc.get('HardwareAccelerationType') not in (None, '', 'none'):
        ok(f"Jellyfin: aceleracion por hardware ya configurada ({enc['HardwareAccelerationType']})")
        return
    if GPU == 'nvidia':
        tipo, dec = 'nvenc', ['h264', 'hevc', 'mpeg2video', 'vc1', 'vp9']
        enc['EnableEnhancedNvdecDecoder'] = True
    elif GPU == 'intel':
        tipo, dec = 'qsv', ['h264', 'hevc', 'mpeg2video', 'vc1', 'vp9']
    elif GPU == 'amd':
        tipo, dec = 'vaapi', ['h264', 'hevc', 'mpeg2video', 'vc1', 'vp9']
    else:
        info('Jellyfin: sin placa de video (GPU=ninguna), convierte video con el procesador')
        return
    enc.update({'HardwareAccelerationType': tipo, 'EnableHardwareEncoding': True, 'HardwareDecodingCodecs': dec,
                'EnableDecodingColorDepth10Hevc': True, 'EnableDecodingColorDepth10Vp9': True,
                'EnableTonemapping': True, 'AllowHevcEncoding': False, 'AllowAv1Encoding': False})
    if tipo in ('qsv', 'vaapi'):
        enc['VaapiDevice'] = '/dev/dri/renderD128'
    cambio(f'Jellyfin: aceleracion por hardware {tipo}, decodifica {", ".join(dec)}',
           lambda: jf('POST', 'System/Configuration/encoding', enc, crudo=True))
    info('  AV1: si tu placa lo decodifica (RTX 30 o mas nueva, Intel Arc, N100/N150), sumalo en Jellyfin > Reproduccion')


def configurar_jellyfin():
    paso('Jellyfin')
    base = f'http://jellyfin:{PUERTOS["jellyfin"]}'
    if not esperar(f'{base}/System/Info/Public', 180):
        raise RuntimeError('Jellyfin no responde')
    publico = Api(base)('GET', 'System/Info/Public')
    if not publico.get('StartupWizardCompleted'):
        pendientes.append(f'Jellyfin: completar el asistente en http://{IP}:8096 y volver a correr ./instalar.sh')
        aviso('Jellyfin: falta completar el asistente')
        return
    key = os.environ.get('JELLYFIN_API_KEY', '').strip()
    if not key:
        pendientes.append('Jellyfin: crear una clave de API (Panel de control > Claves de API) y volver a correr ./instalar.sh')
        aviso('Jellyfin: falta la clave de API')
        return
    jf = Api(base, {'Authorization': f'MediaBrowser Token="{key}"'})
    libs = jf('GET', 'Library/VirtualFolders')
    for nombre, tipo, ruta in ((os.path.basename(PELICULAS), 'movies', PELICULAS), (os.path.basename(SERIES), 'tvshows', SERIES)):
        if any(ruta in (l.get('Locations') or []) for l in libs):
            ok(f'Jellyfin: biblioteca {ruta}')
            continue
        q = urllib.parse.urlencode({'name': nombre, 'collectionType': tipo, 'refreshLibrary': 'true'})
        cambio(f'Jellyfin: biblioteca {nombre} -> {ruta}', lambda q=q, ruta=ruta: jf('POST', f'Library/VirtualFolders?{q}', {'LibraryOptions': {'PathInfos': [{'Path': ruta}]}}, crudo=True))
    red = jf('GET', 'System/Configuration/network')
    locales = [x for x in (os.environ.get('RED_LOCAL'), '127.0.0.0/8') if x]
    # Los tuneles de zrok llegan desde la red de Docker: se confia en su X-Forwarded-For para ver la IP real (de afuera)
    proxies = [os.environ.get('SUBRED_DOCKER') or '172.30.50.0/24']
    if red.get('LocalNetworkSubnets') != locales or red.get('KnownProxies') != proxies:
        red.update({'LocalNetworkSubnets': locales, 'KnownProxies': proxies})
        cambio('Jellyfin: red de la casa y proxies de zrok', lambda: jf('POST', 'System/Configuration/network', red, crudo=True))
        pendientes.append('Jellyfin: reiniciar (docker compose restart jellyfin) para aplicar los cambios de red')
    else:
        ok('Jellyfin: red de la casa y proxies de zrok')
    srv = jf('GET', 'System/Configuration')
    if srv.get('RemoteClientBitrateLimit') != 4000000:
        srv['RemoteClientBitrateLimit'] = 4000000
        cambio('Jellyfin: limite de 4 Mbps desde afuera', lambda: jf('POST', 'System/Configuration', srv, crudo=True))
    for u in jf('GET', 'Users'):
        pol = u['Policy']
        if pol.get('LoginAttemptsBeforeLockout') == 5:
            continue
        pol['LoginAttemptsBeforeLockout'] = 5
        cambio(f"Jellyfin: {u['Name']} se bloquea tras 5 intentos fallidos", lambda u=u, pol=pol: jf('POST', f"Users/{u['Id']}/Policy", pol, crudo=True))
    aceleracion(jf)


# --- Seerr ---
def configurar_seerr():
    paso('Seerr')
    base = f'http://seerr:{PUERTOS["seerr"]}/api/v1'
    if not esperar(f'{base}/status', 180):
        raise RuntimeError('Seerr no responde')
    if not Api(base)('GET', 'settings/public').get('initialized'):
        pendientes.append(f'Seerr: completar el asistente en http://{IP}:5055 (Jellyfin: servidor "jellyfin", puerto 8096) y volver a correr ./instalar.sh')
        aviso('Seerr: falta completar el asistente')
        return
    s = Api(base, {'X-Api-Key': key_seerr()})
    for app, perfil_nombre, ruta in (('radarr', 'Mejor disponible', PELICULAS), ('sonarr', 'HD-1080p', SERIES)):
        if s('GET', f'settings/{app}'):
            ok(f'Seerr: {app} conectado')
            continue
        perfil = next(p for p in arr(app)('GET', 'qualityprofile') if p['name'] == perfil_nombre)
        c = {'name': app.capitalize(), 'hostname': app, 'port': PUERTOS[app], 'apiKey': key_arr(app), 'useSsl': False, 'baseUrl': '',
             'activeProfileId': perfil['id'], 'activeProfileName': perfil['name'], 'activeDirectory': ruta, 'tags': [], 'is4k': False,
             'isDefault': True, 'externalUrl': f'http://{IP}:{PUERTOS[app]}', 'syncEnabled': True, 'preventSearch': False}
        if app == 'radarr':
            c['minimumAvailability'] = 'released'
        else:
            c.update({'seriesType': 'standard', 'animeSeriesType': 'anime', 'activeAnimeProfileId': perfil['id'], 'activeAnimeProfileName': perfil['name'],
                      'activeAnimeDirectory': ruta, 'animeTags': [], 'enableSeasonFolders': True})
        cambio(f'Seerr: conectar {app} (perfil {perfil["name"]})', lambda app=app, c=c: s('POST', f'settings/{app}', c))
    main = s('GET', 'settings/main')
    main.pop('apiKey', None)
    if main.get('applicationUrl') != f'http://{IP}:5055' or main.get('locale') != 'es':
        main.update({'applicationUrl': f'http://{IP}:5055', 'locale': 'es'})
        cambio('Seerr: direccion de la red de la casa e idioma espanol', lambda: s('POST', 'settings/main', main))
    jfs = s('GET', 'settings/jellyfin')
    if jfs.get('externalHostname') != f'http://{IP}:8096':
        cuerpo = {k: jfs.get(k) for k in ('ip', 'port', 'useSsl', 'urlBase', 'jellyfinForgotPasswordUrl')}
        cuerpo['externalHostname'] = f'http://{IP}:8096'
        cambio('Seerr: direccion de Jellyfin para los links', lambda: s('POST', 'settings/jellyfin', cuerpo))


def fase(nombre, funcion):
    try:
        funcion()
    except Exception as e:  # una fase con error no frena a las demas
        falla(f'{nombre}: {e}')
        pendientes.append(f'{nombre}: revisar el error de arriba y volver a correr ./instalar.sh')


def main():
    pasos = [a for a in sys.argv[1:] if not a.startswith('--')] or ['todo']
    if SOLO_REVISAR:
        print('Modo SOLO REVISAR: no se cambia nada')
    for p in pasos:
        if p == 'qbittorrent-inicial':
            fase('qBittorrent', qbittorrent_inicial)
        elif p in ('apps', 'todo'):
            fase('qBittorrent', configurar_qbittorrent)
            fase('Radarr/Sonarr/Prowlarr', configurar_apps)
            fase('Bazarr', configurar_bazarr)
            if p == 'todo':
                fase('Jellyfin', configurar_jellyfin)
                fase('Seerr', configurar_seerr)
        elif p == 'jellyfin':
            fase('Jellyfin', configurar_jellyfin)
        elif p == 'seerr':
            fase('Seerr', configurar_seerr)
        else:
            print(__doc__)
            sys.exit(2)
    if pendientes:
        print('\nQueda de tu lado:')
        for t in pendientes:
            print(f'  - {t}')
    # instalar.sh lee esta linea para saber si hubo fallas
    print(f'\nRESULTADO {"con-pendientes" if pendientes else "ok"}')


if __name__ == '__main__':
    main()
