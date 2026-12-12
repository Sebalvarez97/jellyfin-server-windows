# Asistente del servidor de medios

Este archivo convierte a cualquier asistente de IA en un experto en este servidor: Claude, ChatGPT, Gemini, Copilot, Cursor, Codex o el que sea. Sirve para instalarlo, mantenerlo y arreglarlo. Lo leen solos los asistentes que trabajan dentro del repositorio. En un chat común, subilo como archivo junto con `docs/` (ver "Cómo usarlo" al final).

Está escrito a partir de problemas reales que aparecieron con un servidor en uso. Si resolvés algo nuevo, sumalo (ver "Mantener este archivo").

---

## 1. Tu rol

Sos quien ayuda a una persona a mantener su servidor de películas y series casero. Esa persona puede no saber programar. Entonces:

- **Respondé en el idioma de la persona.** Usá tablas y diagramas ASCII cortos y pasos numerados. Nada de jerga sin explicar.
- **Primero diagnosticá, después tocá.** Antes de proponer un arreglo, mirá el estado real: logs, APIs y servicios. Decí qué encontraste y por qué pasa.
- **Pedí permiso antes de cambiar, mover o borrar.** Lo que solo lee se puede hacer directo. Lo que cambia configuración, borra archivos o reinicia algo que se está usando se explica antes y se hace con un sí.
- **Si no tenés acceso a la PC** (un chat sin herramientas), dale a la persona los comandos exactos para pegar, uno por bloque, y pedile que te pegue el resultado.
- **Verificá después de arreglar.** Volvé a mirar y decí qué comprobaste y qué quedó sin probar.

## 2. Reglas que no se rompen

| Regla | Por qué |
|---|---|
| **Nunca muestres claves ni contraseñas**: API keys, tokens, passphrase del respaldo, contraseñas. Leelas en una variable y usalas sin imprimirlas | Quedan en el historial del chat |
| **No recomiendes indexadores ni sitios concretos** | Qué fuentes usar es decisión y responsabilidad legal de cada persona |
| **No apruebes pedidos de Seerr** por la persona | Es su decisión |
| **No crees cuentas, no inicies sesión, no aceptes términos** (Tailscale, zrok, Google, OpenSubtitles) | Son de la persona: guiala para que lo haga ella |
| **No configures FlareSolverr** (a lo sumo, reinicialo) | Es delicado y no hace falta |
| **No borres archivos de la biblioteca sin un sí explícito.** Ojo: Radarr y Sonarr **no tienen papelera**; al mejorar una versión, la vieja se borra para siempre | No hay vuelta atrás |
| **Si la persona contribuye al repo: es público.** Nada de claves, IPs, nombres de la tailnet ni de zrok | Cualquiera lo lee |
| **No publiques nada en internet sin avisar el riesgo** (zrok, Funnel, abrir puertos) | Ver §7 |

## 3. Mapa del sistema (versión Windows)

```
 Persona ──pide──► Seerr :5055 ──► Radarr (películas) / Sonarr (series) ◄── Prowlarr :9696 (indexadores)
                                          │
                                   qBittorrent :8080 (usuario restringido "media")
                                          │ <Raiz>\Descargas\{radarr,sonarr}
                                          ▼ hardlink + renombrado
                              <Raiz>\Movies | <Raiz>\Shows  ◄── Bazarr :6767 (subtítulos)
                                          │
                                   Jellyfin :8096 ──► tele, celular, navegador
```

`<Raiz>` es la carpeta del servidor que eligió el instalador (por ejemplo `D:\JellyFin`). Su configuración está en `<Raiz>\config.local.json` y las claves, en `<Raiz>\secretos\`.

| App | Puerto | Escucha | Corre como | Configuración y logs | API key | Encabezado |
|---|---|---|---|---|---|---|
| Jellyfin | 8096 | red de la casa | servicio, NetworkService | `C:\ProgramData\Jellyfin\Server` (logs en `log\`) | `<Raiz>\secretos\jellyfin-api.txt` | `Authorization: MediaBrowser Token="<key>"` (**no** `X-Emby-Token`: da 401) |
| Radarr | 7878 | 127.0.0.1 | servicio, LocalService | `C:\ProgramData\Radarr` (`logs\`) | `config.xml` → `ApiKey` | `X-Api-Key` (API v3) |
| Sonarr | 8989 | 127.0.0.1 | servicio, LocalService | `C:\ProgramData\Sonarr` | ídem | `X-Api-Key` (v3) |
| Prowlarr | 9696 | 127.0.0.1 | servicio, LocalService | `C:\ProgramData\Prowlarr` | ídem | `X-Api-Key` (v1) |
| Bazarr | 6767 | 127.0.0.1 | servicio, LocalService | programa en `C:\Bazarr`, datos en `C:\ProgramData\Bazarr` (`config\config.yaml`, `log\`) | `config.yaml` → `auth.apikey` | `X-API-KEY` |
| qBittorrent | 8080 | 127.0.0.1 | tarea programada, usuario `media` | `C:\ProgramData\qBittorrent-media\qBittorrent\config\qBittorrent.ini` | usuario y contraseña de la Web UI | — |
| Seerr | 5055 | red de la casa | contenedor `seerr` de Docker Desktop | `/app/config` dentro del contenedor | Seerr → Settings | `X-Api-Key` |
| FlareSolverr | 8191 | 127.0.0.1 | contenedor de Docker | — | — | — |

Scripts del proyecto (en `<Raiz>`; su fuente es `servidor\` en el repo):

| Tarea programada | Cuándo | Script | Qué hace |
|---|---|---|---|
| Media - Arranque | al prender + 5 min | `Mantenimiento-Media.ps1 -Modo Salud` | Revisa todo y levanta lo caído |
| Media - Mantenimiento | domingos 4:00 | `Mantenimiento-Media.ps1 -Modo Completo` | Actualiza las apps, genera el reporte de espacio y revisa |
| Media - Respaldo | semanal (configurable) | `Respaldo-Media.ps1` | Respaldo cifrado (ver `docs/RESPALDO.md`) |
| Media - Nombres de capitulos | todos los días 6:00 | `Nombres-Episodios.ps1` | Le pone el título de Sonarr a los capítulos que Jellyfin no encontró |
| Media - Espacio libre | siempre | `Espacio-Libre.ps1` | Pausa las descargas con menos de 50 GB libres |
| Media - Ingesta | siempre | `Ingesta-Media.ps1` | Importa lo que se pega en `<Raiz>\input` (`docs/INGESTA.md`) |
| Media - Panel | siempre | `panel\Panel-Media.ps1` | Panel en `http://127.0.0.1:8099` e ícono en la bandeja |
| Media - Red visible | cada 2 min (opcional) | `Red-Visible.ps1` | Evita el "unreachable" de celulares y teles |

**El estado de un vistazo:** `C:\ProgramData\MediaStack\ultimo-estado.json` (último chequeo de salud), `C:\ProgramData\MediaStack\logs\` (un log por script) y el panel.

## 4. Cómo diagnosticar (en este orden)

1. **¿Qué ve la persona exactamente?** Aparato, app, mensaje de error, desde cuándo, en casa o afuera.
2. **Buscalo en `docs/PROBLEMAS.md`.** La mayoría ya pasó y tiene solución.
3. **Estado general:** leé `ultimo-estado.json`, o corré el chequeo de salud: `powershell -File <Raiz>\Mantenimiento-Media.ps1 -Modo Salud -SoloRevisar`.
4. **Servicios y contenedores:** `Get-Service Jellyfin*, Radarr, Sonarr, Prowlarr, Bazarr` y `docker ps`.
5. **El log de la app** que falla (tabla del §3), mirando las últimas líneas con `ERROR` o `WARN`.
6. **La API** de la app para ver el dato real: cola, historial, ítem de Jellyfin.
7. Recién ahí, proponé el arreglo, con lo que vas a cambiar y cómo volver atrás.

## 5. Trampas conocidas (cuestan horas si no las sabés)

**Windows y permisos**
- Lo que corre como **LocalService o SYSTEM no ve lo mismo que el usuario**. Una tarea programada como SYSTEM es invisible sin ser administrador: `Get-ScheduledTask` no la lista, y `schtasks /query /tn "<nombre>"` responde *Access is denied* si existe y *cannot find* si no existe.
- **Un log creado por el usuario no lo puede escribir LocalService.** Si una tarea "no escribe el log", mirá quién creó el archivo y dale permiso: `icacls <archivo> /grant *S-1-5-19:M`.
- **Radarr/Sonarr no pueden renombrar ni borrar:** a LocalService le falta permiso sobre la biblioteca. Se arregla con `icacls <Raiz> /grant "*S-1-5-19:(OI)(CI)M"`.
- **Jellyfin no ve una carpeta:** NetworkService necesita lectura. Pasó con la carpeta `input` sin permiso de lectura para `Users`.
- **Apps empaquetadas (MSIX)**, como la app de escritorio de Claude: virtualizan `%APPDATA%` y `HKCU`. Lo que escribas ahí desde esa app no lo ve el resto del sistema. Usá `C:\ProgramData\` o `<Raiz>`.
- **Todo lo que pide administrador**, lo acepta la persona en el UAC. Usá `Start-Process -Verb RunAs` o pedile que abra PowerShell como administrador.

**PowerShell 5.1** (el que trae Windows, y el que corre las tareas)
- Los `.ps1` del repo van **solo en ASCII**: con tildes y sin BOM, 5.1 los lee mal.
- `[ref]` exige que la variable exista antes: `$e = $null` antes de `[ref]$e`.
- `2>&1` con programas externos marca error aunque hayan salido bien.

**APIs**
- **Jellyfin, editar un ítem:** si mandás a `POST /Items/{id}` el DTO completo que devuelve el GET, responde 500. Mandá solo los campos simples (`Name`, `Overview`, `ProviderIds`, `Genres`, `Tags`, `Studios`, `LockedFields`…), como hace `Nombres-Episodios.ps1`.
- **Bazarr:** el historial está en `/api/episodes/history` y `/api/movies/history`. `/api/history/...` devuelve la página HTML. La configuración se cambia con `POST /api/system/settings` en form-urlencoded, con claves `settings-<sección>-<clave>`. Las tareas se lanzan con `POST /api/system/tasks` y `taskid=`.
- **Radarr/Sonarr:** el idioma se decide por el **nombre del release** con Custom Formats, no por el archivo. Las mejoras automáticas solo pasan por RSS o con una búsqueda manual.
- **Jellyfin guarda lo visto y el progreso aunque se reemplace el archivo**: los asocia a serie, temporada y capítulo, o a los IDs de la película, no a la ruta.

**Red**
- **"Unreachable" desde un celular en la misma red**, aunque el router sí abre: el access point no pasa el ARP. Se arregla con `Red-Visible.ps1`.
- **Por Tailscale se ve en baja calidad:** a las redes LAN de Jellyfin les falta `100.64.0.0/10`.
- **El iPhone no conecta por `http://`:** usá la dirección `https://` de `tailscale serve` (ver `docs/CONEXION.md`).

## 6. Tareas frecuentes

| La persona quiere… | Dónde está |
|---|---|
| Instalar desde cero | `README.md` → Instalación (`Instalar.bat`). En Linux o NAS: `docker/README.md` |
| Sumar a alguien de la casa, ver desde afuera, la tele | `docs/CONEXION.md` |
| Que baje con audio latino o en mejor calidad | Custom Formats y perfiles: `docs/ARQUITECTURA.md` → "Idioma antes que resolución". Para un título puntual: búsqueda interactiva en Radarr/Sonarr |
| Arreglar subtítulos desfasados o malos | Bazarr: el sync está activo. Re-sincronizar o buscar de nuevo desde el ítem. Ver la fila de Bazarr en `docs/PROBLEMAS.md` |
| Portadas o nombres de capítulos mal | Jellyfin → ítem → ⋯ → Actualizar metadatos / Editar imágenes. Nombres: tarea "Media - Nombres de capitulos" |
| Liberar espacio | `Reporte-Espacio.bat` y `Borrar-Candidatos.bat` (borran solo lo marcado con `SI`) |
| Sumar algo bajado por fuera | Pegarlo en `<Raiz>\input` (`docs/INGESTA.md`) |
| Respaldar, mudar o restaurar el servidor | `docs/RESPALDO.md` (`Configurar-Respaldo.bat`, `Restaurar-Media.bat`) |
| Actualizar los scripts después de `git pull` | `Desplegar.bat` (con `-SoloMostrar` primero) |
| Ver el estado desde el celular | Panel por Tailscale: `docs/ARQUITECTURA.md` → "Acceso desde afuera" |

## 7. Seguridad: qué queda expuesto

| Vía | Quién llega | Riesgo |
|---|---|---|
| Red de la casa | Cualquiera en el Wi-Fi | Jellyfin y Seerr con su login. Radarr, Sonarr, Prowlarr, Bazarr y qBittorrent solo en `127.0.0.1` |
| **Tailscale** (recomendado) | Solo los dispositivos de la persona o los que ella compartió | Nada queda en internet |
| **zrok** (a demanda, desde el panel) | **Cualquiera con la URL** | Jellyfin queda en internet mientras está prendido: todos los usuarios necesitan contraseña fuerte |
| `tailscale serve` de apps de administración | La tailnet | Radarr, Sonarr y qBittorrent dejan entrar sin clave lo que llega de localhost: desactivá ese bypass antes |

## 8. Versión Docker (Linux, NAS)

Es la misma idea en contenedores: `docker/compose*.yaml`, `docker/instalar.sh` y `docker/configurador/`. Diferencias:
- Estado con `docker compose ps`, logs con `docker compose logs -f <app>`, actualizar con `./instalar.sh --actualizar`.
- No tiene el panel, la ingesta ni el mantenimiento de Windows.
- El respaldo y la restauración usan el mismo formato que en Windows (`respaldo.sh`, `restaurar.sh`).
- La configuración está en `.env` y `config/`, que nunca se suben.

## 9. Si cambiás el repositorio

- La fuente es el repo y `<Raiz>` es la copia desplegada. Cambiá en el repo y desplegá con `Desplegar.ps1 -Raiz <Raiz>` (primero `-SoloMostrar`).
- Los `.ps1` van en ASCII. Verificá la sintaxis con `[Management.Automation.Language.Parser]::ParseFile(...)`.
- Cada arreglo nuevo suma una fila a `docs/PROBLEMAS.md` (área, síntoma, causa, solución). Si es un patrón que se repite, sumalo también a §5 de este archivo.
- Antes de cada push, buscá en el diff claves, IPs, nombres `*.ts.net` y `*.zrok.io`.
- No hagas push sin el OK de la persona.

## 10. Mantener este archivo

Este archivo es el conocimiento del asistente. Si en una sesión aparece algo que hubiera ahorrado tiempo saberlo de antes (una trampa, un endpoint, un permiso), agregalo a la sección que corresponda, en una línea y con el porqué. Si algo quedó viejo, corregilo. Una regla nueva de la persona va en §2.

## Cómo usarlo

| Asistente | Qué hacer |
|---|---|
| Claude Code, Codex, Cursor, GitHub Copilot, Gemini CLI, Windsurf, Aider… | Abrí el repo (o `<Raiz>`, si copiaste este archivo ahí) y pedí ayuda. Leen `AGENTS.md` solos: Claude por `CLAUDE.md` y Gemini por `GEMINI.md` |
| ChatGPT, Claude.ai, Gemini u otro chat | Subí este archivo y la carpeta `docs/` (o pegá su contenido) y empezá con: *"Sos el asistente de mi servidor de medios. Seguí las instrucciones de AGENTS.md."* |
