#!/usr/bin/env python3
"""
respaldo.py - Arma y restaura el respaldo del servidor en Docker. Es la version para Linux de
servidor/Respaldo-Media.ps1 y servidor/Restaurar-Media.ps1: mismo formato, asi que un respaldo de Windows se
restaura en Docker y al reves.

Lo corren respaldo.sh y restaurar.sh dentro del contenedor "configurador" (python, sin dependencias):
  docker compose run --rm --entrypoint python configurador -I /app/respaldo.py <paso> <carpeta> [alcance]

Pasos:
  armar <carpeta> <alcance>   backups de Radarr, Sonarr, Prowlarr, Bazarr y Jellyfin, lo-visto.json y manifiesto.json
                              (Seerr, .env y secretos los suma respaldo.sh desde afuera)
  archivos <carpeta>          con las apps DETENIDAS: pone bases y configuracion del respaldo; la red de cada app
                              queda la de aca. Deja el zip de Jellyfin (rutas reescritas) en jellyfin/data/backups
  conexiones <carpeta>        con las apps andando: carpetas raiz y rutas de peliculas y series (sin mover archivos),
                              qBittorrent y Prowlarr -> Radarr/Sonarr, y cuenta lo que quedo
"""
import io
import json
import os
import re
import shutil
import sys
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from datetime import datetime

APPS = '/apps'
DATOS = '/data'
PELICULAS = f"{DATOS}/{os.environ.get('CARPETA_PELICULAS', 'Movies')}"
SERIES = f"{DATOS}/{os.environ.get('CARPETA_SERIES', 'Shows')}"
DESCARGAS = f"{DATOS}/{os.environ.get('CARPETA_DESCARGAS', 'Descargas')}"
PUERTOS = {'radarr': 7878, 'sonarr': 8989, 'prowlarr': 9696, 'bazarr': 6767, 'qbittorrent': 8080, 'jellyfin': 8096, 'seerr': 5055}
VERSION_API = {'radarr': 'v3', 'sonarr': 'v3', 'prowlarr': 'v1'}
JF_DATOS, JF_CACHE = '/config', '/cache'   # rutas de Jellyfin dentro de su contenedor


def ok(t): print(f'  [OK] {t}', flush=True)
def aviso(t): print(f'  [!] {t}', flush=True)
def falla(t): print(f'  [X] {t}', flush=True)


def http(metodo, url, headers=None, cuerpo=None, timeout=120):
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    h = dict(headers or {})
    if datos is not None:
        h['Content-Type'] = 'application/json'
    req = urllib.request.Request(url, data=datos, headers=h, method=metodo)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        t = r.read().decode('utf-8', 'replace')
    return json.loads(t) if t.strip() else None


def esperar(url, segundos=180):
    fin = time.time() + segundos
    while time.time() < fin:
        try:
            with urllib.request.urlopen(url, timeout=10):
                return True
        except urllib.error.HTTPError:
            return True
        except Exception:
            time.sleep(3)
    return False


def key_arr(app, base=APPS):
    return ET.parse(f'{base}/{app}/config.xml').getroot().findtext('ApiKey')


def key_bazarr():
    t = open(f'{APPS}/bazarr/config/config.yaml', encoding='utf-8').read()
    m = re.search(r'(?ms)^auth:.*?^\s+apikey:\s*([0-9a-f]+)', t)
    return m.group(1) if m else ''


def key_jellyfin():
    return open(f'{APPS}/secretos/jellyfin-api.txt', encoding='utf-8').read().strip()


def arr(app, metodo, ruta, cuerpo=None, key=None):
    return http(metodo, f'http://{app}:{PUERTOS[app]}/api/{VERSION_API[app]}/{ruta}', {'X-Api-Key': key or key_arr(app)}, cuerpo)


def mas_nuevo(carpeta, desde):
    zips = [os.path.join(r, f) for r, _, fs in os.walk(carpeta) for f in fs if f.endswith('.zip')]
    zips = [z for z in zips if os.path.getmtime(z) >= desde - 60]
    return max(zips, key=os.path.getmtime) if zips else None


# ===================== armar =====================
def armar(dest, alcance):
    os.makedirs(dest, exist_ok=True)
    partes, versiones = [], {}

    def hecho(que, bien, det):
        partes.append({'Que': que, 'Ok': bien, 'Detalle': det})
        print(f'  {que:<22} {"OK   " if bien else "FALLA"}  {det}', flush=True)

    for app in ('radarr', 'sonarr', 'prowlarr'):
        try:
            try:
                versiones[app.capitalize()] = arr(app, 'GET', 'system/status').get('version')
            except Exception:
                pass
            inicio = time.time()
            c = arr(app, 'POST', 'command', {'name': 'Backup'})
            for _ in range(60):
                s = arr(app, 'GET', f'command/{c["id"]}')
                if s['status'] in ('completed', 'failed', 'aborted'):
                    break
                time.sleep(2)
            if s['status'] != 'completed':
                raise RuntimeError(f"el backup termino en '{s['status']}'")
            z = mas_nuevo(f'{APPS}/{app}/Backups', inicio)
            if not z:
                raise RuntimeError('no aparecio el zip nuevo')
            shutil.copy2(z, f'{dest}/{app}-{os.path.basename(z)}')
            hecho(app.capitalize(), True, f'{os.path.getsize(z) / 1048576:.1f} MB')
        except Exception as e:
            hecho(app.capitalize(), False, str(e))

    try:
        h = {'X-API-KEY': key_bazarr()}
        try:
            versiones['Bazarr'] = http('GET', f'http://bazarr:{PUERTOS["bazarr"]}/api/system/status', h)['data']['bazarr_version']
        except Exception:
            pass
        inicio = time.time()
        req = urllib.request.Request(f'http://bazarr:{PUERTOS["bazarr"]}/api/system/backups', headers=h, method='POST')
        urllib.request.urlopen(req, timeout=120).read()
        z = None
        for _ in range(30):
            time.sleep(2)
            z = mas_nuevo(f'{APPS}/bazarr/backup', inicio)
            if z:
                break
        if not z:
            raise RuntimeError('no aparecio el zip nuevo')
        shutil.copy2(z, f'{dest}/bazarr-{os.path.basename(z)}')
        hecho('Bazarr', True, f'{os.path.getsize(z) / 1048576:.1f} MB')
    except Exception as e:
        hecho('Bazarr', False, str(e))

    jf = f'http://jellyfin:{PUERTOS["jellyfin"]}'
    hj = {}
    try:
        hj = {'Authorization': f'MediaBrowser Token="{key_jellyfin()}"'}
    except Exception:
        pass

    def backup_jf(completo, carpeta, etiqueta):
        cuerpo = {'Metadata': completo, 'Trickplay': completo, 'Subtitles': completo, 'Database': True}
        r = http('POST', f'{jf}/Backup/Create', hj, cuerpo, timeout=3600)
        ruta = r.get('Path', '')
        local = APPS + '/jellyfin' + ruta[len(JF_DATOS):] if ruta.startswith(JF_DATOS + '/') else None
        if not local or not os.path.exists(local):
            raise RuntimeError(f'Jellyfin no devolvio el archivo ({ruta})')
        os.makedirs(carpeta, exist_ok=True)
        shutil.copy2(local, f'{carpeta}/jellyfin-{etiqueta}{os.path.basename(local)}')
        viejos = sorted((os.path.join(os.path.dirname(local), f) for f in os.listdir(os.path.dirname(local)) if f.endswith('.zip')), key=os.path.getmtime, reverse=True)
        for v in viejos[2:]:
            try:
                os.remove(v)
            except OSError:
                pass
        return os.path.getsize(local)

    try:
        if not hj:
            raise RuntimeError('falta secretos/jellyfin-api.txt')
        try:
            versiones['Jellyfin'] = http('GET', f'{jf}/System/Info/Public')['Version']
        except Exception:
            pass
        hecho('Jellyfin', True, f'{backup_jf(False, dest, "") / 1048576:.1f} MB')
    except Exception as e:
        hecho('Jellyfin', False, str(e))
    if alcance in ('datos', 'todo'):
        try:
            hecho('Jellyfin metadata', True, f'{backup_jf(True, dest + "/datos", "completo-") / 1048576:.0f} MB')
        except Exception as e:
            hecho('Jellyfin metadata', False, str(e))

    # Lo visto por usuario, con ids de TMDB/IMDb/TVDB (mismo formato que Windows)
    try:
        usuarios = http('GET', f'{jf}/Users', hj)
        salida, total = [], 0
        for us in usuarios:
            base = f'{jf}/Items?userId={us["Id"]}&Recursive=true&Fields=ProviderIds&EnableImages=false&EnableTotalRecordCount=false&IncludeItemTypes='
            series = {s['Id']: s for s in http('GET', base + 'Series', hj, timeout=600)['Items']}
            items = []
            for it in http('GET', base + 'Movie,Episode', hj, timeout=600)['Items']:
                ud = it.get('UserData') or {}
                if not (ud.get('Played') or (ud.get('PlaybackPositionTicks') or 0) > 0 or ud.get('IsFavorite')):
                    continue
                o = {'Tipo': it['Type'], 'Nombre': it.get('Name'), 'Anio': it.get('ProductionYear'), 'Ids': it.get('ProviderIds'),
                     'Visto': bool(ud.get('Played')), 'Veces': ud.get('PlayCount') or 0, 'Posicion': ud.get('PlaybackPositionTicks') or 0,
                     'Favorito': bool(ud.get('IsFavorite')), 'Ultima': ud.get('LastPlayedDate')}
                if it['Type'] == 'Episode':
                    o.update({'Serie': it.get('SeriesName'), 'Temporada': it.get('ParentIndexNumber'), 'Episodio': it.get('IndexNumber'),
                              'SerieIds': (series.get(it.get('SeriesId')) or {}).get('ProviderIds')})
                items.append(o)
            fav = [{'Nombre': s.get('Name'), 'Ids': s.get('ProviderIds')} for s in series.values() if (s.get('UserData') or {}).get('IsFavorite')]
            salida.append({'Nombre': us['Name'], 'EsAdmin': bool(us.get('Policy', {}).get('IsAdministrator')), 'Items': items, 'SeriesFavoritas': fav})
            total += len(items)
        json.dump({'Version': 1, 'Generado': datetime.now().isoformat(timespec='seconds'), 'Usuarios': salida}, open(f'{dest}/lo-visto.json', 'w', encoding='utf-8'))
        hecho('Lo visto (portable)', True, f'{len(usuarios)} usuarios, {total} items')
    except Exception as e:
        hecho('Lo visto (portable)', False, str(e))

    json.dump({'Version': 1, 'Fecha': datetime.now().isoformat(timespec='seconds'), 'Equipo': os.environ.get('HOSTNAME', ''), 'Plataforma': 'docker',
               'Alcance': alcance, 'Raiz': DATOS, 'Rutas': {'Peliculas': PELICULAS, 'Series': SERIES, 'Descargas': DESCARGAS},
               'Puertos': PUERTOS, 'Versiones': versiones, 'Partes': partes}, open(f'{dest}/manifiesto.json', 'w', encoding='utf-8'), indent=2)


# ===================== restaurar: rutas =====================
def mapa_rutas(manif):
    src = manif.get('Rutas') or {}
    win = manif.get('Plataforma') == 'windows'
    pares = [(src.get('Peliculas'), PELICULAS), (src.get('Series'), SERIES), (src.get('Descargas'), DESCARGAS),
             ('C:\\ProgramData\\Jellyfin\\Server\\cache' if win else JF_CACHE, JF_CACHE),
             ('C:\\ProgramData\\Jellyfin\\Server' if win else JF_DATOS, JF_DATOS)]
    return sorted([(a, b) for a, b in pares if a and b], key=lambda x: -len(x[0])), win


def convertir_ruta(p, mapa, win):
    for viejo, nuevo in mapa:
        v = viejo.rstrip('\\/')
        cab = p[:len(v)]
        if (cab.lower() == v.lower() if win else cab == v) and (len(p) == len(v) or p[len(v)] in '\\/'):
            return nuevo.rstrip('/') + p[len(v):].replace('\\', '/')
    if re.match(r'^%[A-Za-z]+%[\\/]', p):
        return p.replace('\\', '/')
    return p


def zip_jellyfin(origen, destino, mapa, win, cambia_sistema):
    cambian = cambia_sistema or any(a != b for a, b in mapa)

    def json_str(m):
        s = m.group(1)
        if not re.match(r'^(?:[A-Za-z]:|%[A-Za-z]+%|/)', s):
            return m.group(0)
        crudo = s.replace('\\\\', '\\')
        nuevo = convertir_ruta(crudo, mapa, win)
        return m.group(0) if nuevo == crudo else '"' + nuevo.replace('\\', '\\\\') + '"'

    with zipfile.ZipFile(origen) as zi, zipfile.ZipFile(destino, 'w', zipfile.ZIP_DEFLATED, compresslevel=1) as zo:
        for e in zi.infolist():
            if cambia_sistema and e.filename.startswith('Config/'):
                continue  # red, ffmpeg y aceleracion quedan los de aca
            datos = zi.read(e.filename)
            if cambian and re.search(r'\.(json|xml|mblink)$', e.filename) and e.filename != 'manifest.json':
                t = datos.decode('utf-8-sig')
                if e.filename.endswith('.json'):
                    t = re.sub(r'"((?:[^"\\]|\\.)*)"', json_str, t)
                else:
                    t = re.sub(r'(?m)(?<![^\s>])((?:[A-Za-z]:\\|/)[^<\r\n]*)', lambda m: convertir_ruta(m.group(1), mapa, win), t)
                datos = t.encode('utf-8')
            zo.writestr(e.filename, datos)


# ===================== restaurar: archivos (apps detenidas) =====================
RED_ARR = ('Port', 'SslPort', 'EnableSsl', 'BindAddress', 'UrlBase', 'AllowedHosts', 'TrustedNetworks', 'SslCertPath', 'SslCertPassword', 'LaunchBrowser')


def yaml_campo(t, seccion, clave, valor=None):
    rx = re.compile(rf'(?m)(^{seccion}:\r?\n(?:[ \t]+.*\r?\n|\r?\n)*?[ \t]+{clave}:)[ \t]*(.*)$')
    m = rx.search(t)
    if valor is None:
        return m.group(2).strip() if m else None
    return rx.sub(lambda m: f'{m.group(1)} {valor}', t, count=1) if m else t


def zip_de(origen, prefijo):
    zs = sorted(f for f in os.listdir(origen) if f.startswith(prefijo + '-') and f.endswith('.zip'))
    return os.path.join(origen, zs[-1]) if zs else None


def archivos(origen):
    manif = json.load(open(f'{origen}/manifiesto.json', encoding='utf-8-sig'))
    mapa, win = mapa_rutas(manif)
    cambia_sistema = manif.get('Plataforma') == 'windows'
    resultado = {}
    for app, db in (('prowlarr', 'prowlarr.db'), ('radarr', 'radarr.db'), ('sonarr', 'sonarr.db')):
        try:
            z = zip_de(origen, app)
            if not z:
                raise RuntimeError('no esta en el respaldo')
            d = f'{APPS}/{app}'
            with zipfile.ZipFile(z) as zf:
                nuevo = ET.fromstring(zf.read('config.xml'))
                base = f'{d}/config.xml'
                if os.path.exists(base):
                    actual = ET.parse(base).getroot()
                    for campo in RED_ARR:
                        for n in nuevo.findall(campo):
                            nuevo.remove(n)
                        a = actual.find(campo)
                        if a is not None:
                            nuevo.append(a)
                for f in (db, db + '-wal', db + '-shm'):
                    if os.path.exists(f'{d}/{f}'):
                        os.remove(f'{d}/{f}')
                open(f'{d}/{db}', 'wb').write(zf.read(db))
            ET.ElementTree(nuevo).write(f'{d}/config.xml', encoding='utf-8')
            resultado[app] = 'restaurado'
            ok(f'{app}: base y clave del respaldo (la red queda la de aca)')
        except Exception as e:
            resultado[app] = f'FALLA: {e}'
            falla(f'{app}: {e}')
    try:
        z = zip_de(origen, 'bazarr')
        if not z:
            raise RuntimeError('no esta en el respaldo')
        with zipfile.ZipFile(z) as zf:
            y = zf.read('config.yaml').decode('utf-8')
            dbb = zf.read('bazarr.db')
        actual = f'{APPS}/bazarr/config/config.yaml'
        if os.path.exists(actual):
            ta = open(actual, encoding='utf-8').read()
            for c in ('ip', 'port', 'base_url'):
                v = yaml_campo(ta, 'general', c)
                if v is not None:
                    y = yaml_campo(y, 'general', c, v)
        # La carpeta de sus backups es una ruta de este equipo (si vino de Windows, la de alla no existe)
        y = yaml_campo(y, 'backup', 'folder', (yaml_campo(ta, 'backup', 'folder') if os.path.exists(actual) else None) or '/config/backup')
        for a in ('radarr', 'sonarr'):
            y = yaml_campo(y, a, 'ip', a)
            y = yaml_campo(y, a, 'port', str(PUERTOS[a]))
        os.makedirs(f'{APPS}/bazarr/db', exist_ok=True)
        for f in ('bazarr.db-wal', 'bazarr.db-shm'):
            if os.path.exists(f'{APPS}/bazarr/db/{f}'):
                os.remove(f'{APPS}/bazarr/db/{f}')
        open(f'{APPS}/bazarr/db/bazarr.db', 'wb').write(dbb)
        open(actual, 'w', encoding='utf-8').write(y)
        resultado['bazarr'] = 'restaurado'
        ok('bazarr: base y configuracion (red de aca, conectado a radarr y sonarr)')
    except Exception as e:
        resultado['bazarr'] = f'FALLA: {e}'
        falla(f'bazarr: {e}')
    try:
        dS = f'{origen}/seerr'
        if not os.path.exists(f'{dS}/db/db.sqlite3'):
            raise RuntimeError('no esta en el respaldo')
        st = json.load(open(f'{dS}/settings.json', encoding='utf-8-sig'))
        st['jellyfin']['ip'], st['jellyfin']['port'] = 'jellyfin', PUERTOS['jellyfin']
        for a in ('radarr', 'sonarr'):
            for x in st.get(a) or []:
                x['hostname'], x['port'] = a, PUERTOS[a]
                for k in ('activeDirectory', 'activeAnimeDirectory'):
                    if x.get(k):
                        x[k] = convertir_ruta(x[k], mapa, win)
        shutil.rmtree(f'{APPS}/seerr/db', ignore_errors=True)
        shutil.copytree(f'{dS}/db', f'{APPS}/seerr/db')
        json.dump(st, open(f'{APPS}/seerr/settings.json', 'w', encoding='utf-8'), indent=1)
        resultado['seerr'] = 'restaurado'
        ok('seerr: pedidos y usuarios (apunta a jellyfin, radarr y sonarr)')
    except Exception as e:
        resultado['seerr'] = f'FALLA: {e}'
        falla(f'seerr: {e}')
    try:
        zs = [os.path.join(f'{origen}/datos', f) for f in os.listdir(f'{origen}/datos')] if os.path.isdir(f'{origen}/datos') else []
        z = next((f for f in zs if os.path.basename(f).startswith('jellyfin-')), None) or zip_de(origen, 'jellyfin')
        if not z:
            raise RuntimeError('no esta en el respaldo')
        os.makedirs(f'{APPS}/jellyfin/data/backups', exist_ok=True)
        nombre = f'restaurar-{datetime.now():%Y%m%d%H%M%S}.zip'
        zip_jellyfin(z, f'{APPS}/jellyfin/data/backups/{nombre}', mapa, win, cambia_sistema)
        open(f'{APPS}/jellyfin/data/backups/restaurar-pendiente.txt', 'w').write(nombre)
        sec = f'{origen}/instalacion/secretos/jellyfin-api.txt'
        if os.path.exists(sec):
            os.makedirs(f'{APPS}/secretos', exist_ok=True)
            if os.path.exists(f'{APPS}/secretos/jellyfin-api.txt'):
                shutil.copy2(f'{APPS}/secretos/jellyfin-api.txt', f'{APPS}/secretos/jellyfin-api.txt.anterior')
            shutil.copy2(sec, f'{APPS}/secretos/jellyfin-api.txt')
        resultado['jellyfin'] = 'listo-para-restaurar'
        ok(f'jellyfin: {nombre} listo (rutas: ' + '; '.join(f'{a} -> {b}' for a, b in mapa) + ')')
    except Exception as e:
        resultado['jellyfin'] = f'FALLA: {e}'
        falla(f'jellyfin: {e}')
    json.dump(resultado, open(f'{origen}/resultado-archivos.json', 'w'))


# ===================== restaurar: conexiones (apps andando) =====================
def conexiones(origen):
    resultado = json.load(open(f'{origen}/resultado-archivos.json'))
    for app in ('radarr', 'sonarr', 'prowlarr'):
        if not esperar(f'http://{app}:{PUERTOS[app]}/ping', 240):
            aviso(f'{app} no responde')
    for app, raiz, recurso in (('radarr', PELICULAS, 'movie'), ('sonarr', SERIES, 'series')):
        if resultado.get(app) != 'restaurado':
            continue
        try:
            if not any(r['path'].rstrip('/') == raiz for r in arr(app, 'GET', 'rootfolder')):
                arr(app, 'POST', 'rootfolder', {'path': raiz})
            mover = [x['id'] for x in arr(app, 'GET', recurso) if x.get('path') and not x['path'].startswith(raiz + '/')]
            if mover:
                arr(app, 'PUT', f'{recurso}/editor', {('movieIds' if app == 'radarr' else 'seriesIds'): mover, 'rootFolderPath': raiz, 'moveFiles': False})
                ok(f'{app}: {len(mover)} rutas a {raiz} (sin mover archivos)')
            for r in arr(app, 'GET', 'rootfolder'):
                if r['path'].rstrip('/') != raiz:
                    arr(app, 'DELETE', f'rootfolder/{r["id"]}')
            for dc in arr(app, 'GET', 'downloadclient'):
                if dc['implementation'] != 'QBittorrent':
                    continue
                f = {x['name']: x for x in dc['fields']}
                if f['host'].get('value') != 'qbittorrent' or int(f['port'].get('value') or 0) != PUERTOS['qbittorrent']:
                    f['host']['value'], f['port']['value'] = 'qbittorrent', PUERTOS['qbittorrent']
                    arr(app, 'PUT', f'downloadclient/{dc["id"]}?forceSave=true', dc)
                    ok(f'{app}: qBittorrent en qbittorrent:{PUERTOS["qbittorrent"]}')
        except Exception as e:
            aviso(f'{app}: re-apuntar fallo: {e}')
    if resultado.get('prowlarr') == 'restaurado':
        try:
            for ap in arr('prowlarr', 'GET', 'applications'):
                a = ap['implementation'].lower()
                if a not in ('radarr', 'sonarr'):
                    continue
                f = {x['name']: x for x in ap['fields']}
                p, b = f'http://prowlarr:{PUERTOS["prowlarr"]}', f'http://{a}:{PUERTOS[a]}'
                if f['prowlarrUrl'].get('value') != p or f['baseUrl'].get('value') != b:
                    f['prowlarrUrl']['value'], f['baseUrl']['value'] = p, b
                    arr('prowlarr', 'PUT', f'applications/{ap["id"]}?forceSave=true', ap)
                    ok(f'prowlarr: {ap["name"]} en {b}')
        except Exception as e:
            aviso(f'prowlarr: re-apuntar fallo: {e}')
    if resultado.get('jellyfin') == 'listo-para-restaurar':
        try:
            http('GET', f'http://jellyfin:{PUERTOS["jellyfin"]}/Users', {'Authorization': f'MediaBrowser Token="{key_jellyfin()}"'})
            resultado['jellyfin'] = 'restaurado'
        except Exception:
            resultado['jellyfin'] = 'FALLA: no responde con la clave del respaldo (docker compose logs jellyfin)'
    print('\n== Que quedo', flush=True)
    for k, v in resultado.items():
        print(f'  {k:<12} {v}')
    for nombre, f in (('Radarr: peliculas', lambda: len(arr('radarr', 'GET', 'movie'))), ('Sonarr: series', lambda: len(arr('sonarr', 'GET', 'series'))),
                      ('Prowlarr: indexadores', lambda: len(arr('prowlarr', 'GET', 'indexer')))):
        try:
            print(f'  {nombre:<46} {f()}')
        except Exception:
            pass
    try:
        hj = {'Authorization': f'MediaBrowser Token="{key_jellyfin()}"'}
        jf = f'http://jellyfin:{PUERTOS["jellyfin"]}'
        us = http('GET', f'{jf}/Users', hj)
        vistos = sum(http('GET', f'{jf}/Items?userId={u["Id"]}&Recursive=true&Filters=IsPlayed&IncludeItemTypes=Movie,Episode&Limit=0', hj)['TotalRecordCount'] for u in us)
        print(f'  {"Jellyfin: usuarios":<46} {len(us)}')
        print(f'  {"Jellyfin: items vistos (con archivo presente)":<46} {vistos}')
    except Exception as e:
        aviso(f'jellyfin: no respondio con la clave del respaldo ({e})')
    try:
        ks = json.load(open(f'{APPS}/seerr/settings.json', encoding='utf-8'))['main']['apiKey']
        n = http('GET', f'http://seerr:{PUERTOS["seerr"]}/api/v1/request?take=1', {'X-Api-Key': ks})['pageInfo']['results']
        print(f'  {"Seerr: pedidos":<46} {n}')
    except Exception:
        pass


if __name__ == '__main__':
    if len(sys.argv) < 3 or sys.argv[1] not in ('armar', 'archivos', 'conexiones'):
        print(__doc__)
        sys.exit(2)
    paso, carpeta = sys.argv[1], sys.argv[2]
    if paso == 'armar':
        armar(carpeta, sys.argv[3] if len(sys.argv) > 3 else 'configuracion')
    elif paso == 'archivos':
        archivos(carpeta)
    else:
        conexiones(carpeta)
