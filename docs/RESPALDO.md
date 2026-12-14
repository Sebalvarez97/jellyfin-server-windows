# Respaldo y restauración

Para rearmar el servidor hacen falta dos cosas: la **receta** (este repositorio: cómo se configura todo) y el **estado** (lo que hay adentro: listas, lo visto, pedidos, usuarios, claves). El respaldo guarda el estado, una vez por semana, cifrado, donde elijas. Con la receta y un respaldo se vuelve a tener el mismo servidor en otra PC, en una compu nueva o en la versión Docker.

```
 domingo 04:30 (tarea "Media - Respaldo", corre como SYSTEM)
   │
   ├─ Radarr, Sonarr, Prowlarr, Bazarr ──► backup propio de cada app (zip)
   ├─ Jellyfin ─────────────────────────► backup propio (base; con "datos", también metadata)
   ├─ lo-visto.json ────────────────────► lo visto por usuario, con ids de TMDB/IMDb/TVDB
   ├─ Seerr ────────────────────────────► base y settings.json (se detiene unos segundos)
   └─ config.local.json y secretos\
            │
            ▼  una carpeta por fecha (aaaa-mm-dd) + manifiesto.json
   rclone crypt (passphrase tuya) ──► disco / Google Drive / OneDrive / GitHub privado
            │                          verifica cada archivo y borra las copias viejas
            ▼
   panel: tarjeta "Respaldo" (fecha, resultado, destinos) y botón "Respaldar ahora"
```

## Qué se guarda

| Alcance | Qué incluye | Tamaño típico |
|---|---|---|
| `configuracion` | Listas y bases de Radarr, Sonarr y Prowlarr (con indexadores); Bazarr; usuarios de Jellyfin, lo visto y en qué minuto quedó cada cosa; pedidos y usuarios de Seerr; `config.local.json` y `secretos\` | ~12 MB |
| `datos` | Lo anterior + metadata de Jellyfin: imágenes, NFO, subtítulos y trickplay (así no hay que volver a escanear todo) | ~0,4 GB cada 1000 títulos |
| `todo` | Lo anterior + películas y series, como **espejo** (solo sube lo nuevo; no es una copia por semana) | Lo que ocupe la biblioteca |

Las películas y series no hacen falta para rearmar: con las listas, Radarr y Sonarr las vuelven a bajar. `todo` sirve solo si tenés un disco con lugar para un espejo.

## Destinos

| Tipo | Para qué | Cifrado | Notas |
|---|---|---|---|
| `carpeta` | Otro disco de esta PC, un disco USB o una carpeta de red (`\\NAS\respaldo`) | Opcional en un disco de esta PC; obligatorio en red | Conviene **otro disco físico** que el del servidor |
| `gdrive` | Google Drive (15 GB gratis) | Siempre | Permiso `drive.file`: rclone solo ve lo que subió él, no el resto de tu Drive. Conviene un [cliente propio de Google](#cliente-propio-de-google) |
| `onedrive` | OneDrive | Siempre | |
| `github` | Un repositorio **privado** | Siempre | Solo `configuracion` (GitHub no es para archivos grandes). Usa una deploy key que sirve solo para ese repo, y cada semana reemplaza el historial (no crece) |

Se pueden combinar: por ejemplo, 8 semanas en otro disco y 6 en Google Drive. `Copias` dice cuántas fechas guarda cada destino.

### Cuánto entra en Google Drive

Con alcance `datos`, ~0,4 GB por semana × 6 copias ≈ 2,5 GB de los 15 GB gratis (que Drive comparte con Gmail y Fotos). Con `configuracion` es despreciable.

## Configurarlo

Windows: doble clic en **`Configurar-Respaldo.bat`** (pide administrador). También lo ofrece el instalador (fase `Respaldo`).

1. Instala [rclone](https://rclone.org) para todo el equipo con winget. Si winget no puede (por ejemplo, porque ya hay un rclone instalado solo para tu usuario), baja el zip oficial de downloads.rclone.org, verifica su SHA-256 y lo deja en `C:\ProgramData\MediaStack\respaldo\bin`. Un rclone dentro de un perfil de usuario no se usa: la tarea corre como SYSTEM.
2. Pregunta el alcance, el día y la hora.
3. Destinos: `carpeta`, `gdrive`, `onedrive` o `github`, uno por vez.
4. **Passphrase**: la elegís vos, una sola para todos los destinos. Mínimo 12 caracteres; mejor 5 palabras al azar. **Guardala en tu gestor de contraseñas**: sin ella el respaldo no se puede abrir, y nadie la puede recuperar.
5. Google Drive y OneDrive: se abre tu navegador e iniciás sesión vos. El script no ve tu contraseña. Para Drive pregunta antes un Client ID propio (ver abajo); con Enter usa el compartido de rclone.
6. Prueba cada destino (sube, lee y borra un archivo) y crea la tarea **Media - Respaldo**.

Se puede volver a correr para cambiar el día, el alcance o los destinos: reusa la passphrase y lo que ya estaba conectado.

Docker: `./respaldo.sh --configurar` (ver [`docker/README.md`](../docker/README.md)).

### Cliente propio de Google

rclone trae un cliente OAuth de Google que comparten todos sus usuarios. Google le limita los inicios de sesión nuevos y suele cortarlo con **`Error 403: rate_limit_exceeded`** ("Acceso bloqueado: error de autorización"). Con un cliente propio, gratis, eso no pasa y la cuota de Drive es solo tuya. Se hace una vez, en 10 minutos, con tu cuenta de Google:

1. [console.cloud.google.com](https://console.cloud.google.com): proyecto nuevo, por ejemplo `MediaStack-Respaldo`.
2. **APIs y servicios → Biblioteca → Google Drive API → Habilitar**.
3. **Google Auth Platform → Comenzar**: nombre de la app (`MediaStack-Respaldo`), tu correo, público **Externo**.
4. **Público → Publicar app** (`En producción`). Si queda en `Prueba`, Google vence el acceso **cada 7 días** y el respaldo deja de subir. Con `drive.file` no hace falta que Google verifique la app.
5. **Clientes → Crear cliente → App de escritorio**. Copiá el **ID de cliente** y el **secreto** a tu gestor de contraseñas, junto a la passphrase.
6. En `Configurar-Respaldo.bat`, al agregar `gdrive`, pegá el ID y el secreto (el secreto no se ve al pegarlo).

Al autorizar, Google avisa que la app `no está verificada`: es la tuya. Entrá en **Configuración avanzada → Ir a MediaStack-Respaldo**.

Para restaurar no hace falta el mismo cliente: la restauración pide permiso de **solo lectura** de todo el Drive (`drive.readonly`), así ve el respaldo aunque lo haya subido otro Client ID.

## Ver el estado y respaldar a mano

- **Panel**, tarjeta "Respaldo": fecha y resultado del último, tamaño, cada destino, y cuándo toca el próximo. Se pone en rojo si el último falló, y en amarillo si pasaron más de 8 días sin uno bueno.
- Botón **Respaldar ahora** (solo desde esta PC, no desde el acceso remoto). Corre la misma tarea, sin pedir administrador.
- Log de cada corrida en `C:\ProgramData\MediaStack\logs\respaldo-*.log`. Estado en `C:\ProgramData\MediaStack\respaldo-estado.json`.
- A mano, como administrador: `powershell -ExecutionPolicy Bypass -File <Raiz>\Respaldo-Media.ps1` (`-Alcance`, `-Destino`, `-SinSubir`).

## Seguridad: dónde está cada clave

| Qué | Dónde | Cómo está protegido |
|---|---|---|
| Lo respaldado fuera de esta PC | Drive, OneDrive, GitHub, red | rclone crypt: contenido y **nombres** cifrados con tu passphrase (XSalsa20-Poly1305, clave derivada con scrypt) |
| Tokens de Drive/OneDrive, deploy key y la passphrase (ofuscada) | `C:\ProgramData\MediaStack\respaldo\` | `rclone.conf` cifrado; su clave, con DPAPI de la máquina. La carpeta solo la abren SYSTEM y Administradores |
| La passphrase en claro | Tu gestor de contraseñas | En ningún archivo de la PC |
| Copia sin cifrar en otro disco (si la elegiste) | Esa carpeta | Permisos: solo SYSTEM, Administradores y quien la configuró. Adentro hay API keys |

**El límite de este modelo:** para que el respaldo corra solo, de madrugada, la PC tiene que poder abrir su propia configuración. Cualquier programa que corra **como administrador en esta PC** podría leer los tokens y la passphrase. Lo que protege el cifrado es lo que sale de la PC: quien entre a tu Drive, robe el disco USB o vea el repositorio no puede leer nada.

## Restaurar

Windows: doble clic en **`Restaurar-Media.bat`** (pide administrador). En una PC nueva, el instalador lo ofrece en la fase `Restaurar`.

1. **De dónde:** un destino ya configurado en esta PC, o uno nuevo (Google Drive, OneDrive o carpeta): iniciás sesión vos en el navegador y escribís la passphrase. Esa conexión temporal se borra al terminar. En Drive pide solo lectura (`drive.readonly`) y acepta un Client ID propio.
2. Baja la última fecha (o `-Fecha aaaa-mm-dd`), la descifra y verifica que coincida.
3. Pide confirmación y restaura cada app con la app detenida:

| App | Qué trae del respaldo | Qué queda como estaba |
|---|---|---|
| Radarr, Sonarr, Prowlarr | Base completa y clave de API | Puerto, dirección y hosts permitidos |
| Bazarr | Base y configuración | Puerto y dirección; apunta a Radarr y Sonarr de acá |
| Jellyfin | Usuarios, lo visto, favoritos, claves de API, bibliotecas; con `datos`, la metadata | La red, ffmpeg y la aceleración si cambia el sistema |
| Seerr | Pedidos, usuarios y configuración | Apunta a Jellyfin, Radarr y Sonarr de acá |
| Esta instalación | `secretos\` y las secciones Respaldo, Reporte, Espacio e Ingesta de `config.local.json` | Carpetas, IP, red y zrok (se guarda el config del otro equipo aparte, para comparar) |

4. **Re-apunta lo que cambió:** carpetas raíz y rutas de cada película y serie (sin mover archivos), qBittorrent en Radarr y Sonarr, y las apps en Prowlarr.
5. Muestra cuántas películas, series, indexadores, usuarios, vistos y pedidos quedaron.

Antes de tocar cada app guarda lo que había en `C:\ProgramData\MediaStack\respaldo\antes-de-restaurar\<fecha>`.

### Si cambian los discos o el sistema

Jellyfin guarda las rutas adentro de su base. Al restaurar, las reescribe según el `manifiesto.json` del respaldo y la configuración de acá:

```
D:\JellyFin\Movies\...        ─►  E:\Media\Movies\...   (otra PC con Windows)
D:\JellyFin\Shows\...         ─►  /data/Shows/...       (Docker)
C:\ProgramData\Jellyfin\Server ─► /config               (Docker)
```

Lo mismo para las rutas de Radarr, Sonarr y Seerr. Un respaldo de Windows se restaura en Docker y al revés.

### Simulacro (sin tocar el servidor)

```powershell
powershell -ExecutionPolicy Bypass -File <Raiz>\Restaurar-Media.ps1 -Desde gdrive -Prueba -Si
# o con un respaldo ya bajado y descifrado:
powershell -ExecutionPolicy Bypass -File <Raiz>\Restaurar-Media.ps1 -Prueba -Carpeta <carpeta aaaa-mm-dd>
```

Restaura en contenedores Docker aparte (`mstest-*`, puertos 1xxxx solo en `127.0.0.1`), cuenta lo que quedó y los borra, junto con la copia bajada y descifrada (`-Conservar` deja todo para mirarlo). Queda solo el informe, `respaldo\restaurar\ultimo-restaurar.json`. Sirve para comprobar que un respaldo se puede abrir y está completo.

## Recuperar sin esta PC

Si la PC se rompió o la robaron, hace falta: **la cuenta** donde está el respaldo (Google, Microsoft, GitHub o el disco) y **la passphrase**.

1. En la PC nueva: `git clone https://github.com/Sebalvarez97/jellyfin-server-windows.git` y `Instalar.bat`.
2. En la fase `Restaurar`, elegí el destino, iniciá sesión y escribí la passphrase.
3. Al final, `Configurar-Respaldo.bat` con **la misma passphrase** para seguir respaldando en el mismo lugar.

Solo con rclone, en cualquier sistema (por ejemplo, para sacar un archivo suelto):

```
rclone config            # 1) remoto "base": drive (o onedrive, o una carpeta)
                         # 2) remoto "respaldo": tipo crypt
                         #      remote = base:MediaStack-Respaldo/cifrado
                         #      filename_encryption = standard, directory_name_encryption = true
                         #      password = tu passphrase, password2 = vacío
rclone lsd respaldo:                     # lista las fechas
rclone copy respaldo:2026-12-13 ./restaurar
```

Cada destino tiene un `LEEME.txt` sin cifrar con estos mismos pasos (no tiene claves).

## Docker

Mismo formato, mismos destinos (carpeta, Google Drive, OneDrive), mismo cifrado:

| | Windows | Docker |
|---|---|---|
| Configurar | `Configurar-Respaldo.bat` | `./respaldo.sh --configurar` |
| Programado | Tarea "Media - Respaldo" | Timer de systemd `mediastack-respaldo` (o cron) |
| Respaldar ya | Panel o la tarea | `./respaldo.sh` |
| Restaurar | `Restaurar-Media.bat` | `./restaurar.sh` (`--nuevo` desde otro equipo) |
| Claves locales | `rclone.conf` cifrado + DPAPI | `config/respaldo/rclone.conf` cifrado; clave en `config/respaldo/.clave-config` (permisos solo de tu usuario) |
