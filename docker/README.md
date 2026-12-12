# Versión Docker (Linux: mini PC, NAS o servidor)

Es el mismo servidor de medios que la versión para Windows, empaquetado en contenedores. Con Docker instalado, un comando lo deja andando en unos minutos, con la misma configuración: idioma antes que resolución, filtros de releases falsos y de audio descriptivo, subtítulos en latino y aceleración de video por hardware.

```
 Seerr :5055 (pedir) ─► Radarr / Sonarr ◄── Prowlarr (indexadores)
                             │
                        qBittorrent ─► /data/Descargas/{radarr,sonarr}
                             │  hardlink + nombre correcto
                             ▼
                   /data/Movies  /data/Shows ◄── Bazarr (subtítulos)
                             │
                        Jellyfin :8096 ─► tele, celular, navegador
                             │
                (opcional) zrok ─► acceso desde afuera sin abrir puertos
```

## Qué incluye y qué no

| Pieza | Docker | Notas |
|---|---|---|
| Jellyfin, Seerr, Radarr, Sonarr, Prowlarr, Bazarr, qBittorrent | ✅ | Las mismas versiones que la instalación de Windows de referencia |
| Configuración automática por API | ✅ | `configurador/configurar.py`, el equivalente de `instalador\lib\*.ps1` |
| Custom Formats de idioma, audio descriptivo y releases falsos | ✅ | Mismos puntajes que en Windows (ver `docs/ARQUITECTURA.md`) |
| Subtítulos: latino > español > inglés, `.sdh` en vez de `.hi` | ✅ | |
| Aceleración de video (NVIDIA, Intel Quick Sync, AMD) | ✅ | `compose.nvidia.yaml` / `compose.intel.yaml` |
| Túneles de zrok para Jellyfin y Seerr | ✅ | Perfil `zrok`, opcional |
| Panel de control, ingesta de la carpeta `input`, mantenimiento | ❌ todavía | Están escritos en PowerShell para Windows. En Docker: `docker compose ps` para ver el estado, `docker compose logs` para los registros, y las actualizaciones son un comando |

## Requisitos

- Linux con [Docker Engine](https://docs.docker.com/engine/install/) y el plugin `docker compose` (v2). Sirve casi cualquier distro, y también los NAS que corren Docker (Synology, QNAP, Unraid, TrueNAS SCALE).
- Un disco o volumen para la biblioteca. **Descargas y biblioteca van en el mismo disco**: así funcionan los hardlinks y nada ocupa el doble. `instalar.sh` lo prueba.
- La configuración de las apps (`config/`) conviene que esté en un SSD.
- Para convertir video por hardware, una de estas opciones:

| Placa | Qué instalar en el equipo | `GPU=` |
|---|---|---|
| NVIDIA | Driver de NVIDIA y [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html) | `nvidia` |
| Intel con gráficos integrados (N100, N150, Core) | Nada: el driver ya viene en el kernel | `intel` |
| AMD con gráficos (Ryzen con Radeon) | Nada | `amd` |

Un mini PC con Intel N100 o N150 es la opción más eficiente para la casa: consume alrededor de 10 W y, con Quick Sync, convierte 4K HDR a 1080p para las teles y celulares que no lo soportan.

## Instalación

```bash
git clone https://github.com/Sebalvarez97/jellyfin-server-windows.git
cd jellyfin-server-windows/docker
./instalar.sh
```

El instalador:

1. **Pregunta lo mínimo** y lo guarda en `.env`: la carpeta de datos, la red de la casa, dónde publicar las apps de administración y la placa de video (la detecta sola). `.env` queda con permisos solo para tu usuario.
2. **Crea las carpetas** y prueba que los hardlinks funcionen entre descargas y biblioteca.
3. **Pide una clave de administración** para Radarr, Sonarr, Prowlarr, Bazarr y qBittorrent. No la guarda en ningún archivo.
4. **Levanta los contenedores y configura todo por API:**
   - carpetas, nombres de archivo y hardlinks;
   - el cliente de descarga y las categorías;
   - los Custom Formats y los perfiles;
   - Prowlarr conectado a Radarr y Sonarr;
   - en Bazarr, el perfil de idiomas y los proveedores sin cuenta;
   - en Jellyfin, las bibliotecas, la red de la casa, el límite remoto y la aceleración por hardware;
   - en Seerr, la conexión con Radarr y Sonarr.
5. **Te guía con lo que es tuyo:** los asistentes de Jellyfin y Seerr, y la clave de API de Jellyfin.

Se puede **volver a correr** cuando quieras: cada paso revisa lo que ya está hecho y completa lo que falta. `./instalar.sh --solo-revisar` muestra qué haría, sin cambiar nada.

### Lo que hacés vos

| Paso | Por qué no es automático |
|---|---|
| Asistente de Jellyfin (usuario administrador) y su clave de API | Es tu cuenta |
| Asistente de Seerr (servidor `jellyfin`, puerto `8096`) | Entra con tu usuario de Jellyfin |
| **Indexadores** en Prowlarr | Qué sitios usar es decisión y responsabilidad tuya |
| Cuenta de OpenSubtitles.com en Bazarr | Es tu cuenta |
| Usuarios de Jellyfin para cada persona de la casa | — |

## Uso diario

| Quiero… | Dónde |
|---|---|
| Ver | Jellyfin: `http://<IP>:8096`, o sus apps para tele y celular (encuentran el servidor solas) |
| Pedir algo | Seerr: `http://<IP>:5055` |
| Administrar | `http://<IP_ADMIN>:7878` Radarr, `:8989` Sonarr, `:9696` Prowlarr, `:6767` Bazarr, `:8080` qBittorrent |
| Ver el estado | `docker compose ps` |
| Ver los registros de una app | `docker compose logs -f radarr` |
| Actualizar | Cambiar las versiones en `.env` y correr `./instalar.sh --actualizar` |
| Apagar o prender todo | `docker compose down` / `docker compose up -d` |

Con `IP_ADMIN=127.0.0.1` las apps de administración solo se abren desde el mismo equipo. Desde otra PC se puede usar un túnel SSH (`ssh -L 7878:127.0.0.1:7878 usuario@servidor` y abrir `http://localhost:7878`), o poner la IP del servidor en `IP_ADMIN`: igual piden usuario y clave.

## Acceso desde afuera (opcional)

zrok publica Jellyfin y Seerr en `https://<nombre>.shares.zrok.io` con un túnel saliente: no abre puertos en el router y funciona con CGNAT.

1. Creá una cuenta en [zrok.io](https://zrok.io) y reservá un nombre para cada app con `zrok2 create name <nombre>`.
2. En `.env` completá `ZROK_TOKEN`, `ZROK_NOMBRE_JELLYFIN` y `ZROK_NOMBRE_SEERR`.
3. Corré `./instalar.sh` o `docker compose --profile zrok up -d`.

El token solo se usa la primera vez: después el entorno queda en `config/zrok/` y podés borrarlo de `.env`. Jellyfin limita a 4 Mbps lo que se ve desde afuera y bloquea a un usuario después de 5 intentos fallidos.

## Seguridad

- **Nada corre como root.** Todas las apps usan tu usuario (`PUID`/`PGID`) y no pueden ganar privilegios (`no-new-privileges`).
- **Cada app ve solo lo que necesita:**
  - Jellyfin ve la biblioteca en solo lectura.
  - qBittorrent ve solo las descargas.
  - Ninguna ve el resto del equipo.
- **Desde la red de la casa** solo se ven Jellyfin y Seerr. Las apps de administración siempre piden usuario y clave.
- **qBittorrent no descarga ejecutables.** Radarr y Sonarr rechazan los releases que traen un comprimido o un ejecutable con nombre de película o episodio.
- **Las imágenes van con versión fija:** nada se actualiza solo sin que lo decidas.
- `.env` y `config/` (donde están las API keys) **no se suben** al repositorio.

## Respaldo y mudanza

Mismo respaldo que la versión de Windows y mismo formato: un respaldo de un lado se restaura del otro.

```bash
./respaldo.sh --configurar   # alcance, destinos (carpeta, Google Drive, OneDrive), passphrase y timer semanal
./respaldo.sh                # respaldar ahora (lo corre el timer de systemd "mediastack-respaldo")
./restaurar.sh               # bajar el último respaldo y restaurar cada app
./restaurar.sh --nuevo       # desde otro equipo: pide destino, cuenta y passphrase, y no deja nada guardado
```

- **Qué guarda:** `RESPALDO_ALCANCE` en `.env`: `configuracion` (listas, lo visto, pedidos, claves, `.env`), `datos` (+ metadata de Jellyfin) o `todo` (+ la biblioteca como espejo).
- **Cifrado:** rclone crypt con tu passphrase (guardala en tu gestor de contraseñas). La configuración de rclone (tokens de Drive, la passphrase ofuscada) queda cifrada en `config/respaldo/rclone.conf`; su clave, en `config/respaldo/.clave-config`, que solo puede leer tu usuario.
- **Google Drive y OneDrive sin navegador en el servidor:** corrés `rclone authorize ...` en una PC con navegador, iniciás sesión vos y pegás el resultado.
- **Restaurar** deja las bases, claves, usuarios, lo visto y pedidos del respaldo; la red, los puertos y las carpetas quedan los de este equipo. Reescribe las rutas de Windows (`D:\JellyFin\Movies` → `/data/Movies`) también dentro de la base de Jellyfin.
- La biblioteca se copia aparte (no está en el respaldo salvo con `todo`): `Movies`, `Shows` y `Descargas` usan los mismos nombres en Windows y en Docker.

Detalle, seguridad y recuperación solo con rclone: [`docs/RESPALDO.md`](../docs/RESPALDO.md).

