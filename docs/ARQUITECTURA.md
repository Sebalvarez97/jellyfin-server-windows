# Cómo funciona

Una PC con Windows funciona como servidor de películas y series para la casa. Alguien pide un título en **Seerr**. El sistema lo busca, lo descarga, lo guarda con el nombre correcto, le agrega subtítulos en español latino si hace falta, y aparece solo en **Jellyfin**.

```
 Persona ──pide──► Seerr :5055 ──► Radarr (películas) / Sonarr (series) ◄── Prowlarr :9696 (indexadores)
 (casa o                                  │ envía el torrent con su categoría
  remoto)                                 ▼
                                   qBittorrent :8080 (usuario restringido)
                                          │ baja a <Raiz>\Descargas\{radarr,sonarr}
                                          ▼
                       Radarr/Sonarr: hardlink + renombrado → <Raiz>\Movies | <Raiz>\Shows
                                          │                          ▲
                                          │              Bazarr :6767 (subtítulos .es-MX.srt)
                                          ▼
                                   Jellyfin :8096 ──► TV, celular, navegador
```

## Componentes

| App | Para qué | Puerto | Escucha en | Corre como |
|---|---|---|---|---|
| Jellyfin | Biblioteca y reproducción | 8096 | Red de la casa | Servicio, NetworkService |
| Seerr | Pedidos | 5055 | Red de la casa | Contenedor de Docker Desktop |
| Radarr | Películas | 7878 | `127.0.0.1` | Servicio, LocalService |
| Sonarr | Series | 8989 | `127.0.0.1` | Servicio, LocalService |
| Prowlarr | Indexadores | 9696 | `127.0.0.1` | Servicio, LocalService |
| qBittorrent | Descargas | 8080 | `127.0.0.1` | Usuario restringido (`media`), tarea programada |
| Bazarr | Subtítulos | 6767 | `127.0.0.1` | Servicio, LocalService |
| Tailscale (opcional, recomendado) | Acceso desde fuera de casa solo para tus dispositivos (Jellyfin, Seerr y el panel) | — | Red privada (WireGuard) | Servicio de Windows |
| zrok (opcional) | Jellyfin para aparatos sin Tailscale (una tele de afuera), a demanda | — | Túnel saliente | Tarea programada, LocalService |
| Ingesta | Importa lo que se pega en `input`, vía Radarr/Sonarr | — | — | Tarea programada "Media - Ingesta", LocalService |
| Guardián de espacio | Detiene las descargas si el disco se está por llenar y las reanuda cuando hay lugar | — | — | Tarea programada "Media - Espacio libre", LocalService |
| Red visible (opcional) | Ping a la red de la casa cada 2 minutos, para que el celular y la tele no "pierdan" a la PC (`Instalar-RedVisible.bat`) | — | — | Tarea programada "Media - Red visible", LocalService |

## Carpetas

Biblioteca y descargas están **en el mismo disco a propósito**. Radarr y Sonarr usan *hardlinks*: el mismo archivo con dos nombres, que pasa a la biblioteca al instante sin ocupar el doble y deja a qBittorrent seguir compartiendo. Por eso, para liberar espacio, hay que borrar **las dos** copias: `Borrar-Candidatos` lo hace.

```
<Raiz>                     (por ejemplo D:\JellyFin, la elige el instalador)
├── Movies\Título (Año)\Título (Año).mkv  (+ .es-MX.srt)
├── Shows\Título (Año)\Season 01\Título - S01E01 - Episodio.mkv
├── Descargas\radarr\  y  Descargas\sonarr\
├── input\                 Lo bajado por fuera de Seerr: la ingesta lo pasa a Radarr/Sonarr (docs\INGESTA.md)
├── secretos\              API keys y tokens (permisos solo para el dueño)
├── panel\                 Panel de control (siempre activo: tarea "Media - Panel", Panel-Media.bat)
├── config.local.json      Configuración de esta instalación (no se sube al repo)
└── *.bat / *.ps1          Scripts del servidor
```

## Idioma antes que resolución

Radarr y Sonarr deciden el idioma por el **nombre del release**, con *Custom Formats*. Como la prioridad es el idioma y no la resolución, en el perfil **"Mejor disponible"** 1080p y 4K son el mismo grupo de calidad, y el 4K suma pocos puntos.

| Custom Format | Detecta | Puntos |
|---|---|---|
| Multi-audio con español | `MULTi`/`DUAL` en el nombre y uno de los idiomas es español o latino | +150 |
| Original + español | Incluye el idioma original de la película y dice español/latino | +150 |
| Latino | Idioma "Spanish (Latino)" o `LATINO`/`LATAM` en el nombre | +100 |
| 4K | 2160p (solo en "Mejor disponible") | +50 |
| Doblada sin original | Español sin el idioma original y sin `MULTi`/`DUAL` | −300 |
| Audio descriptiva | `Audio Description` / `Descriptive Audio` en el nombre (narración para personas ciegas, casi siempre como única pista en inglés) | −5000 |
| Falso o ejecutable | El nombre termina en `.exe`, `.scr`, `.zip`, `.rar`, `.iso`… o dice `SelfExtract` / `Password` | −10000 |

Resultado: original o dual con español > 4K > doblada sin original. Las dobladas quedan como último recurso. Si después aparece una versión mejor por **100 puntos o más**, la reemplaza sola.

Los perfiles tienen un mínimo de −1000 puntos, así que los dos últimos **se rechazan siempre**. Los falsos suelen aparecer para episodios que todavía no se emitieron: llevan un nombre normal (`Serie.S03E10.1080p...`) y adentro traen un ejecutable o un comprimido. Si alguno igual se descarga, qBittorrent no baja los ejecutables, y el panel lo muestra en **Amenazas**.

Otros ajustes de los perfiles:
- **Sin Remux:** pesan de 30 a 60 GB por película.
- **Repacks:** no se consideran mejora.
- **Seeders:** Radarr pide 5 como mínimo, para no elegir un 4K que figura con seeders pero está muerto.

Si el audio no está en español, Bazarr baja subtítulos con el perfil **"Latino (respaldo español e inglés)"**:

| Orden | Idioma | Cuándo |
|---|---|---|
| 1 | Español latino (`ea`) | Siempre que exista. Es el *cutoff*: cuando aparece, reemplaza a los otros. |
| 2 | Español (`es`) | Si no hay latino |
| 3 | Inglés (`en`) | Si no hay ninguno en español. También cuando el audio ya es español, por si se quiere ver en original. |

- **Proveedores:** subtítulos incluidos en el archivo, Subtis, YIFY y OpenSubtitles.com (con la cuenta del dueño).
- **Para sordos:** los subtítulos llevan la extensión `.sdh` y no `.hi`, porque Jellyfin lee `.hi` como el código del idioma hindi.

## Seguridad

- Si algo malicioso entra por una descarga, solo puede tocar `<Raiz>`: ningún servicio tiene acceso a los documentos del usuario.
- qBittorrent, que es lo más expuesto, corre con un usuario estándar propio, oculto del inicio de sesión, y no descarga ejecutables (`*.exe`, `*.lnk`, `*.scr` y otros).
- Desde la red de la casa solo se ven Jellyfin y Seerr.
- Radarr, Sonarr y Prowlarr escuchan en `127.0.0.1` y exigen **Allowed Hosts**: `localhost,127.0.0.1,host.docker.internal`. Seerr los alcanza igual, porque Docker Desktop reenvía por localhost.
- Desde afuera se entra por **Tailscale** (nada queda en internet): Jellyfin `http://<pc>:8096`, Seerr `http://<pc>:5055` y el panel `https://<pc>.<tailnet>.ts.net:8443`.
- **zrok solo para Jellyfin y a demanda** (`Tunel-zrok.ps1 -Servicio Jellyfin -Interruptor`): arranca apagado y se prende desde el panel (fila "Túnel Jellyfin" → "Prender 24 h", también desde afuera por Tailscale, sin UAC). El panel escribe `C:\ProgramData\MediaStack\control\zrok-jellyfin.json` (solo tu usuario lo escribe; LocalService lo lee) y el túnel se apaga solo al vencer. En Jellyfin:
  - Redes LAN: la red de la casa y, con Tailscale, `100.64.0.0/10` y `fd7a:115c:a1e0::/48`: por la tailnet, calidad completa.
  - Proxies conocidos: `127.0.0.1, 10.0.0.0/8` (zrok manda la IP real en X-Forwarded-For).
  - Límite de bitrate remoto: 4 Mbps (queda para zrok, que tiene 5 GB por día).
  - Bloqueo tras 5 intentos fallidos.

## Mantenimiento automático

| Tarea | Cuándo | Qué hace |
|---|---|---|
| Media - Arranque | 5 min después de iniciar Windows | Revisa servicios, tareas y contenedores, y levanta lo caído |
| Media - Mantenimiento | Domingos 4:00 | Actualiza Jellyfin, Bazarr, qBittorrent (winget) y Seerr (imagen nueva), revisa todo, genera el reporte de espacio y hace el respaldo del estado |
| Media - Espacio libre | Siempre (revisa cada minuto) | Guardián de espacio: ver abajo |
| Media - Nombres de capitulos | Todos los días 6:00 | A los capítulos que Jellyfin no encontró en TMDB (aparecen como "Episode #2.1" o con el nombre del archivo) les pone el título que tiene Sonarr y lo bloquea. Pasa con series, sobre todo anime, cuyas temporadas TMDB numera distinto que TVDB. Nombres-Episodios.ps1 -SoloMostrar muestra qué cambiaría |

Radarr, Sonarr y Prowlarr se actualizan solos. Los logs quedan en `C:\ProgramData\MediaStack\logs`.

El reporte de espacio (`Reporte-espacio.html`) marca como candidato a borrar lo visto completo hace más de 60 días, y sugiere borrar solo si el disco pasa el 80%. No borra nada sin un `SI` explícito en `candidatos-borrar.csv`.

### Guardián de espacio

El espacio se gasta **mientras qBittorrent descarga**: pasar a la biblioteca es un hardlink y no ocupa nada. Por eso la opción de Radarr y Sonarr "espacio libre mínimo para importar" no evita que el disco se llene. Lo que sí lo evita es frenar las descargas a tiempo:

```
cada minuto: ¿cuánto queda libre en el disco de la biblioteca?
  ├─ menos de 50 GB  → detiene en qBittorrent las descargas sin terminar y anota cuáles
  │                    (lo que ya terminó sigue compartiendo: no ocupa más lugar)
  ├─ entre 50 y 60   → espera (así no pausa y reanuda cada minuto)
  └─ 60 GB o más     → reanuda solo las que detuvo él; las que pausaste a mano quedan como estaban
```

- Mientras siga bajo el mínimo, también detiene lo nuevo que agreguen Radarr y Sonarr.
- Los umbrales están en `config.local.json` → `Espacio` (`PausarGB`, `ReanudarGB`, `Segundos`).
- El panel lo muestra en la tarjeta "Disco" y en el diagnóstico, pone el icono en rojo y avisa en Windows cuando detiene y cuando reanuda.
- Estado en `C:\ProgramData\MediaStack\espacio-estado.json` y log en `logs\espacio-*.log`. Para ver qué haría en este momento, sin cambiar nada si hay espacio de sobra: `powershell -File <Raiz>\Espacio-Libre.ps1 -UnaVez`.
- Lo instala el instalador (fase Tareas). En una instalación existente: `Instalar-EspacioLibre.bat`.

Una partición aparte para el servidor daría lo mismo (las descargas no podrían comerse el espacio de tus archivos), pero con más costo: tamaño fijo, mudar la biblioteca y cambiar todas las rutas. Y no protege si el disco se rompe: para eso hace falta un backup.

### Respaldo: receta y estado

Para rearmar el servidor en otra PC, o en una compu dedicada con la versión Docker, hacen falta dos cosas:

| Qué | Dónde queda | Qué incluye |
|---|---|---|
| **Receta**: cómo se configura todo | Este repositorio (GitHub) | Puntajes de idioma, perfiles, custom formats, Bazarr, Jellyfin, panel, tareas. El instalador (Windows) o `docker/instalar.sh` la aplican |
| **Estado**: lo que hay adentro | `Respaldo-Media.ps1`, domingos, en `Respaldo.Carpeta` | Listas de Radarr, Sonarr y Prowlarr; historial de Bazarr; usuarios de Jellyfin, lo visto y en qué minuto quedó cada cosa; pedidos de Seerr; `config.local.json` y `secretos\` |

- Configuración en `config.local.json` → `Respaldo`: `Carpeta` (vacía = no se hace; conviene **otro disco físico**) y `Semanas` (cuántas copias guarda, 8 por defecto).
- Deja una carpeta por fecha, de unos 10 MB. Adentro hay claves: solo la pueden abrir SYSTEM, Administradores y quien la creó.
- Las películas y series no se copian: con las listas, Radarr y Sonarr las vuelven a bajar.
- A mano, como administrador: `powershell -ExecutionPolicy Bypass -File <Raiz>\Respaldo-Media.ps1`.

Para restaurar, después de instalar en la PC nueva:

| App | Cómo |
|---|---|
| Radarr, Sonarr, Prowlarr | System → Backup → Restore Backup, con el zip de cada una |
| Bazarr | System → Backups → subir el zip y Restore |
| Jellyfin | Panel de control → Copias de seguridad → Restaurar, con el zip `jellyfin-…` |
| Seerr | `docker stop seerr`, `docker cp db seerr:/app/config/` y `docker cp settings.json seerr:/app/config/`, `docker start seerr` |
| Esta instalación | `config.local.json` y `secretos\` a la carpeta del servidor (revisar rutas si cambian los discos) |

## Panel siempre activo

`Instalar-Panel.bat` crea la tarea **Media - Panel**: al iniciar sesión corre `panel\Panel-Media.ps1 -Servicio` con el usuario de la casa, sin administrador y sin ventana (`conhost --headless`). Queda un icono en la bandeja (verde, amarillo o rojo según el estado) y un acceso directo en el menú Inicio y el Escritorio.

```
 Tarea "Media - Panel" (tu usuario, al iniciar sesión)
   └─ Panel-Media.ps1 ─┬─ HttpListener 127.0.0.1:8099  (token + cookie, Origin en los POST)
                       ├─ runspace "rapido": estado, ingesta
                       ├─ runspace "lento":  salud, amenazas, diagnóstico, espacio (de a uno)
                       ├─ Reporte-Espacio.ps1 (proceso aparte, como el botón "Regenerar lista")
                       └─ icono de la bandeja + notificaciones de Windows
 Página (Edge --app) ── GET /api/novedades cada 2 s: solo lo que cambió desde la última vez
```

| Qué | Cada cuánto | Config (`config.local.json` → `Panel`) |
|---|---|---|
| Estado: servicios, descargas, red | 10 s con la página abierta, 60 s sin ella | — |
| Ingesta (`C:\ProgramData\MediaStack\ingesta-estado.json`) | 30 s | — |
| Avisos de salud y amenazas | 5 min | `MinutosSalud` |
| Diagnóstico | 15 min | `MinutosDiagnostico` |
| Espacio (disco y carpetas) | 30 min | `MinutosEspacio` |
| Lista de candidatos a borrar | 60 min | `MinutosReporte` |

- Cada tarjeta tiene **Revisar ahora** y muestra cuándo se actualizó y cuándo toca la próxima revisión. Los resultados quedan en `panel\estado\datos-*.json`: al reiniciar, la página los muestra al instante.
- **Por qué con el usuario de la casa:** el panel sirve una página web, así que nunca SYSTEM. LocalService no puede usar Docker, ni leer `secretos\`, ni mostrar el icono o las notificaciones, y es la cuenta de Radarr y Sonarr. Lo que necesita administrador (reiniciar servicios, **Correr mantenimiento** = la tarea "Media - Arranque") sigue pidiendo UAC.
- **Puerto fijo, sin exponer el token:** el token cambia en cada arranque y queda en `panel\estado\instancia.json` (solo lo leen el usuario, Administradores y SYSTEM). Antes de abrir la ventana, el acceso directo verifica con un desafío (HMAC del token) que quien escucha en el puerto es el panel y no otro programa.
- **Avisos** (`Avisos: false` los apaga): un servicio caído más de 3 minutos (no en los primeros 5 del arranque), cuando vuelve, una amenaza nueva en las descargas o algo nuevo en la cuarentena de la ingesta.

### Acceso desde afuera (opcional, apagado por defecto)

Recomendado: **Tailscale**. El panel solo lo ven los dispositivos de tu tailnet; nada queda en internet.

```
Celular (app Tailscale) ─► https://<pc>.<tailnet>.ts.net:8443 ─► tailscale serve (en la PC) ─► 127.0.0.1:8098 ─► panel
                           capa 1: estar en la tailnet               capa 2: clave del panel + sesión de 30 días
```

Alternativa pública (para quien no tiene Tailscale): zrok, `https://<nombre>.shares.zrok.io` con usuario y clave de zrok como capa 1.

| Qué | Cómo |
|---|---|
| Puerto aparte | `Panel.PuertoRemoto` (8098). Todo lo que llega ahí se trata como de afuera; el puerto de la PC (8099) no cambia. |
| Nombre y puerto público | `Panel.HostRemoto` y `Panel.PuertoPublico` los pone `Acceso-Remoto.bat` → Activar, que es lo único que necesita administrador: reserva la URL en Windows (`netsh http add urlacl`, porque el túnel manda el nombre público en el Host) y agrega una regla de firewall que bloquea ese puerto desde la red. `PuertoPublico` es el que ve el navegador: 8443 con `tailscale serve` (el 443 puede estar ocupado por otra app) y 443 con zrok; el panel exige ese `Host` exacto y `Origin: https://<nombre>[:puerto]`. Además rechaza todo lo que no venga de 127.0.0.1. |
| Túnel y capa 1 | Tailscale: `tailscale serve --bg --https=8443 http://127.0.0.1:8098` (sin administrador, persiste entre reinicios; baja con `tailscale serve --https=8443 off`). Hace falta HTTPS activado en la tailnet. zrok: `Tunel-zrok.ps1 -Servicio Panel -Nombre <nombre reservado> -ConClave` (el login con Google de zrok.io no funciona). |
| Clave del panel | La elegís en `Acceso-Remoto.bat` (mínimo 12 caracteres). Se guarda solo el hash PBKDF2-SHA256 (310 000 iteraciones) en `panel\estado\remoto-clave.json`. Sin ese archivo, desde afuera no entra nadie. |
| Bloqueo | 5 claves incorrectas seguidas → 15 min, después 30, 1 h... hasta 24 h. Sobrevive a los reinicios y avisa en la bandeja. |
| Sesión | Cookie `__Host-panel` (HttpOnly, Secure, SameSite=Lax), 30 días; en disco queda solo su hash. Se cierran todas desde el ícono de la bandeja ("Cerrar las sesiones de afuera") o con `Acceso-Remoto.bat`; cambiar la clave también las cierra. Cada entrada nueva avisa en la bandeja con la IP (y, por Tailscale, la cuenta de la tailnet). |
| Qué se puede desde afuera | Mirar todo; reiniciar Seerr o FlareSolverr; quitar amenazas; probar indexadores; regenerar la lista de candidatos; ingesta: ver motivo, reintentar, mandar a la Papelera. **Solo en casa**: lo que pide UAC (servicios, tareas, mantenimiento: nadie lo puede aceptar a distancia), borrar candidatos (borra para siempre), cambiar seeders, cerrar la copia de qBittorrent. El servidor lo chequea en cada pedido; la página solo los muestra desactivados. |
| Encabezados | Los mismos de siempre (CSP sin scripts de afuera, sin marcos, no-store) más HSTS. Los POST exigen `Origin: https://<nombre>[:PuertoPublico]` y `X-Panel: 1`. |

## Aceleración de video (Jellyfin)

Jellyfin convierte en vivo lo que el dispositivo no puede reproducir: HEVC o AV1 en una tele vieja, HDR en una pantalla SDR, subtítulos en imagen (PGS) o el límite de 4 Mbps de afuera. Con la placa de video lo hace sin cargar el procesador (ver "Por qué Windows" en el README). El instalador lo configura solo, si todavía está en "ninguna":

| Ajuste (Panel de control → Reproducción → Transcodificación) | Valor con NVIDIA |
|---|---|
| Aceleración por hardware | NVIDIA NVENC |
| Decodificar por hardware | H.264, HEVC, MPEG-2, VC-1 y VP9 (GTX 16 / RTX 20 o más nueva). AV1 solo en RTX 30 o más nueva. |
| HEVC 10 bits y VP9 10 bits | Activados (los 4K HDR son HEVC 10 bits) |
| Decodificador NVDEC mejorado | Activado |
| Tone mapping | Activado (bt2390): HDR → SDR en la placa |
| Codificar en HEVC / AV1 | Desactivado: la salida en H.264 la reproduce cualquier tele |

Si un formato no figura en "Decodificar por hardware", Jellyfin lo decodifica con el procesador aunque la placa pueda hacerlo. Es el caso típico de los 4K HEVC: vale la pena revisar esa lista.

Con Intel usa Quick Sync (`qsv`); con AMD, AMF en Windows o VA-API en Linux.

## Por qué no todo en Docker (en Windows)

Se probó, y funciona: los hardlinks andan desde los contenedores y el disco rinde al 80%. Pero Docker Desktop solo arranca cuando alguien inicia sesión en Windows, mientras que los servicios nativos arrancan solos después de un corte de luz. Además, NVENC dentro de Docker en Windows depende de que coincidan el driver, WSL2 y Docker Desktop. En la PC de referencia funcionó (`h264_nvenc` dentro de la imagen de Jellyfin, 16/11/2026), pero cualquier actualización de una de las tres piezas puede romperlo, y nativo no hay nada que coincidir. Seerr es lo único en Docker, porque no tiene versión nativa para Windows.

En **Linux** la cuenta da al revés: Docker arranca con el sistema y la placa pasa directo a los contenedores (`/dev/dri` para Intel/AMD, NVIDIA Container Toolkit para NVIDIA). Para un mini PC, un NAS o un servidor dedicado está la versión Docker: [`docker/README.md`](../docker/README.md). Tiene la misma configuración de idioma, filtros y subtítulos, armada por `docker/configurador/configurar.py`. El panel y la ingesta todavía son solo para Windows.
