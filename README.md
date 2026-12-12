# jellyfin-server-windows

Servidor de películas y series para la casa. Alguien pide un título desde el celular o la tele, y el servidor:

1. lo busca y lo descarga;
2. lo guarda con el nombre correcto;
3. le agrega subtítulos en español si hace falta;
4. lo deja listo para ver en Jellyfin.

Todo arranca solo, se mantiene solo y se controla desde un panel.

Hay dos versiones con la misma configuración:

| Versión | Para quién | Dónde |
|---|---|---|
| **Windows nativo** | Una PC con Windows, idealmente con placa NVIDIA, que además se usa para otras cosas | Este README |
| **Docker** | Un mini PC con Linux, un NAS o un servidor dedicado | [`docker/README.md`](docker/README.md) |

```
 Seerr (pedir) ──► Radarr / Sonarr ◄── Prowlarr (indexadores)
                        │
                   qBittorrent (usuario restringido)
                        │  hardlink + nombre correcto
                        ▼
              Biblioteca ◄── Bazarr (subtítulos)
                        │
                   Jellyfin (ver: tele, celular, navegador) ◄── placa de video (NVENC)
```

| Pieza | Para qué |
|---|---|
| [Jellyfin](https://jellyfin.org) | Biblioteca y reproducción, con aceleración por GPU |
| [Seerr](https://github.com/seerr-team/seerr) | Página de pedidos, con el mismo login de Jellyfin |
| [Radarr](https://radarr.video) / [Sonarr](https://sonarr.tv) | Buscan, descargan y ordenan películas y series |
| [Prowlarr](https://prowlarr.com) | Administra los indexadores y los comparte |
| [qBittorrent](https://www.qbittorrent.org) | Cliente de descarga |
| [Bazarr](https://www.bazarr.media) | Subtítulos: latino, con respaldo en español e inglés |
| [Tailscale](https://tailscale.com) (opcional) | Acceso desde fuera de casa solo para tus dispositivos, sin abrir puertos (sirve con CGNAT) |
| [zrok](https://zrok.io) (opcional) | Jellyfin para una tele sin Tailscale, a demanda desde el panel |

## Por qué Windows: la placa de video NVIDIA

Jellyfin manda el archivo tal cual siempre que puede. Cuando el dispositivo no lo puede reproducir, lo **convierte en vivo** (transcodifica). Pasa seguido:

- La tele no soporta HEVC (x265) o AV1, que son los formatos de casi todos los 4K.
- La pantalla no es HDR y hay que convertir los colores para que no se vean lavados (*tone mapping*).
- Los subtítulos son imágenes (PGS de Blu-ray) y hay que dibujarlos sobre el video.
- Se mira desde afuera de casa, con un límite de 4 Mbps.

Convertir un 4K HEVC HDR con el procesador es muy pesado: un Core i7 de escritorio llega justo para uno, al 100%. Una placa NVIDIA tiene chips dedicados, **NVDEC** para decodificar y **NVENC** para codificar, que lo hacen sin tocar el procesador, varios a la vez y con el tone mapping en la placa.

| | Procesador | Placa NVIDIA (NVENC/NVDEC) |
|---|---|---|
| 4K HEVC HDR → 1080p para la tele | Uno a la vez, con el procesador al máximo | Varios a la vez, el procesador queda libre |
| Tone mapping HDR → SDR | Muy lento | En la placa |
| La PC mientras tanto | Se pone lenta, ventiladores al máximo | Se puede seguir usando, jugar incluido |

En Windows esto anda **sin nada extra**: Jellyfin usa el mismo driver de NVIDIA que ya tenés para jugar.

En Docker sobre Windows la placa tiene que pasar por WSL2 y por el runtime de NVIDIA. Puede andar (en la PC de referencia, NVENC funcionó dentro de un contenedor), pero cada actualización del driver, de WSL o de Docker Desktop puede romperlo. Además, Docker Desktop solo arranca cuando alguien inicia sesión.

Por eso esta versión corre **nativa en Windows**, como servicios que arrancan solos aunque nadie inicie sesión.

Qué decodifica cada generación de NVIDIA (el instalador lo configura solo según la placa):

| Placa | H.264 | HEVC 8/10 bits | VP9 | AV1 |
|---|---|---|---|---|
| GTX 10 (Pascal) | ✅ | ✅ | parcial | ❌ |
| GTX 16 / RTX 20 (Turing) | ✅ | ✅ | ✅ | ❌ |
| RTX 30 / 40 / 50 | ✅ | ✅ | ✅ | ✅ |

La salida queda en H.264, que reproduce cualquier tele. Sin placa NVIDIA también funciona: el instalador usa Intel Quick Sync o AMD si los encuentra, y si no, el procesador.

## Lo que hace distinto a este proyecto

- **Aprovecha la placa de video** para convertir video en vivo (ver arriba), con tone mapping HDR.
- **Seguridad por capas:**
  - Cada servicio solo puede escribir en las carpetas de datos.
  - qBittorrent corre con un usuario propio y no descarga ejecutables.
  - Desde la red solo se ven Jellyfin y Seerr.
- **Primero el idioma:**
  - Prefiere audio original o dual con español por sobre el 4K.
  - Si solo hay audio original, baja subtítulos en latino; si no hay, en español, y si tampoco, en inglés.
  - Las versiones dobladas sin el audio original quedan como último recurso.
- **Filtra lo que no sirve:** rechaza los releases con audio descriptivo (narración para personas ciegas) y los falsos, que traen un `.exe` o un comprimido con el nombre de un episodio que todavía no salió.
- **Mantenimiento automático:** chequeo de salud al arrancar, actualizaciones semanales, nombres de capítulos que Jellyfin no encuentra y reporte de espacio con candidatos a borrar (vos aprobás).
- **Las descargas nunca llenan el disco:** si quedan menos de 50 GB libres, el servidor las detiene y te avisa; cuando liberás lugar, las reanuda solo.
- **Panel de control** siempre activo (icono en la bandeja):
  - Muestra el estado de todo en vivo.
  - Avisa en Windows si se cae algo o aparece una amenaza.
  - Tiene acciones, y opcionalmente se abre desde el celular fuera de casa, detrás de un login con Google.
- **Carpeta `input`** para sumar lo que bajaste por fuera: la ingesta lo reconoce, lo renombra y lo pasa a la biblioteca.

## Requisitos

- Windows 10 u 11, con permisos de administrador y [winget](https://learn.microsoft.com/windows/package-manager/winget/).
- Un disco NTFS con espacio para la biblioteca. Descargas y biblioteca van en el **mismo disco**, por los hardlinks.
- Para Seerr: Docker Desktop, con WSL2. El instalador lo instala si falta.
- Recomendado: una placa NVIDIA (GTX 16, RTX 20 o más nueva). También sirven Intel Quick Sync y AMD.

## Instalación

```powershell
git clone https://github.com/Sebalvarez97/jellyfin-server-windows.git
```

Después, doble clic en **`Instalar.bat`** y aceptá el UAC. El instalador:

1. **Pregunta** la carpeta del servidor, las subcarpetas, la IP de la PC, la red de la casa, la zona horaria y si querés acceso remoto. Guarda las respuestas en `<carpeta>\config.local.json`.
2. **Instala** Jellyfin, Radarr, Sonarr, Prowlarr, qBittorrent y Bazarr con winget, y verifica que queden como servicios.
3. **Configura todo por API:**
   - carpetas, nombres de archivo y hardlinks;
   - cliente de descarga, Custom Formats de idioma, audio descriptivo y falsos, y perfiles;
   - conexión entre las apps;
   - bloqueo de red: las apps de administración quedan solo en `127.0.0.1`.
4. **qBittorrent:** crea su usuario restringido y lo deja como tarea programada.
5. **Jellyfin y Seerr:** abre sus asistentes, espera a que los completes y termina de configurarlos, incluida la aceleración por hardware.
6. **Red:** IP fija opcional, DNS de respaldo y reglas de firewall.
7. **Tareas de mantenimiento, guardián de espacio y túneles de zrok** (si los elegiste).
8. **Respaldo:** si venís de otra PC, restaura un respaldo; después ofrece configurar el respaldo semanal cifrado (otro disco, Google Drive, OneDrive o GitHub).
9. **Pasos adicionales** de `extras\` y chequeo de salud final.

Al terminar te muestra la lista de lo que queda de tu lado.

Se puede **volver a ejecutar** cuando quieras: cada paso revisa lo que ya está hecho y solo completa lo que falta. Con `Instalar.bat -SoloRevisar` muestra qué haría, sin cambiar nada.

### Lo que hacés vos (el instalador te lo pide y espera)

| Paso | Por qué no es automático |
|---|---|
| Contraseñas: usuario de qBittorrent, su Web UI y login de Radarr/Sonarr/Prowlarr | Son tuyas: el instalador no guarda ninguna |
| Aceptar el aviso legal de qBittorrent y el acuerdo de Docker Desktop | Son acuerdos que acepta una persona |
| Asistentes de Jellyfin y Seerr, y la clave de API de Jellyfin | Crean tu usuario administrador |
| **Indexadores** en Prowlarr | Qué sitios usar es decisión y responsabilidad tuya |
| Cuenta de OpenSubtitles.com en Bazarr | Es tu cuenta |
| Usuarios de Jellyfin para cada persona de la casa | — |
| Passphrase del respaldo e inicio de sesión en Google Drive u OneDrive | Son tuyas: la passphrase no queda escrita en ningún lado y la sesión la abrís en tu navegador |

## Uso diario

| Quiero… | Dónde |
|---|---|
| Pedir algo | Seerr: `http://<IP>:5055` |
| Ver | Jellyfin: `http://<IP>:8096`, o sus apps para tele y celular |
| Sumar a alguien de la casa, o ver desde afuera | [`docs/CONEXION.md`](docs/CONEXION.md): usuarios, Tailscale, apps por dispositivo y qué hacer si no conecta |
| Ver el estado de todo | Icono del panel en la bandeja, o el acceso directo "Panel del servidor de medios" (lo crea `Instalar-Panel.bat`) |
| Entrar al panel desde afuera (opcional) | `Acceso-Remoto.bat` (clave del panel y activación) y `tailscale serve --bg --https=8443 http://127.0.0.1:8098` (solo tu tailnet; o zrok con `Tunel-zrok.ps1 -Servicio Panel -Nombre <nombre> -ConClave`). Ver "Acceso desde afuera" en `docs/ARQUITECTURA.md` |
| Sumar algo que bajé por fuera de Seerr | Pegalo en `<Raiz>\input` (se instala con `Instalar-Ingesta.bat`; ver `docs\INGESTA.md`) |
| Respaldar, o ver el último respaldo | Tarjeta "Respaldo" del panel (botón *Respaldar ahora*). Se configura con `Configurar-Respaldo.bat`; ver [`docs/RESPALDO.md`](docs/RESPALDO.md) |
| Volver atrás o mudarse a otra PC | `Restaurar-Media.bat` (o la fase `Restaurar` del instalador en la PC nueva) |
| Liberar espacio | `Reporte-Espacio.bat`, después `Borrar-Candidatos.bat` |
| Ordenar una biblioteca que ya tenías | `Reorganizar.bat` |
| Actualizar los scripts después de un `git pull` | `Desplegar.bat` |

## Asistente de IA

El repo trae un **experto en este servidor** para cualquier asistente de IA: [AGENTS.md](AGENTS.md). Explica cómo está armado, cómo diagnosticar, las trampas que ya costaron horas y las reglas de seguridad.

| Usás… | Qué hacer |
|---|---|
| Claude Code, Codex, Cursor, Copilot, Gemini CLI u otro asistente que trabaja en carpetas | Abrí el repo y pedí ayuda: lo lee solo |
| ChatGPT, Claude.ai, Gemini u otro chat | Subí `AGENTS.md` y la carpeta `docs/` y pedile que siga sus instrucciones |

Cuando resuelvas un problema nuevo con su ayuda, pedile que lo sume a `AGENTS.md` y a `docs/PROBLEMAS.md`: así el experto aprende para el próximo.

## Estructura del repositorio

```
├── Instalar.bat / instalador\     Instalador para Windows (fases idempotentes, modo -SoloRevisar)
├── Desplegar.bat / .ps1           Copia servidor\ a la carpeta del servidor
├── servidor\                      Lo que vive en la carpeta del servidor: mantenimiento, reportes,
│                                  reorganizar, qBittorrent restringido, túneles zrok, ingesta, panel
├── extras\                        Tus pasos adicionales (ver extras\README.md)
├── docker\                        Versión Docker para Linux, mini PC o NAS (ver docker\README.md)
├── AGENTS.md                      Experto para asistentes de IA (CLAUDE.md y GEMINI.md lo importan)
├── docs\CONEXION.md               Conectarse: usuarios, Tailscale, apps, si no conecta
├── docs\ARQUITECTURA.md           Cómo funciona y por qué
├── docs\RESPALDO.md               Respaldo cifrado, restauración y migración
├── docs\PROBLEMAS.md              Problemas conocidos y soluciones
├── docs\INGESTA.md                Carpeta input: sumar lo bajado por fuera de Seerr
└── config.ejemplo.json            Ejemplo de la configuración local
```

## Seguridad y privacidad

- `config.local.json`, `secretos\`, `docker\.env`, `docker\config\`, los logs y lo que generan los scripts **no se suben** (ver `.gitignore`). Las API keys se leen de la configuración de cada app al ejecutar: no hay ninguna en el código.
- El proyecto no incluye indexadores ni componentes para saltear protecciones de sitios.
- Descargar contenido con copyright sin permiso es ilegal en muchos países. Usalo con contenido que tengas derecho a descargar.
