# Problemas conocidos y soluciones

Casi todos vienen de detalles de Windows o de versiones nuevas de las apps. Si algo falla, empezá por esta tabla y por el log de `C:\ProgramData\MediaStack\logs`.

| Área | Síntoma | Causa | Solución |
|---|---|---|---|
| Sonarr | Instalado pero sin servicio | El instalador silencioso saltea ese paso | `C:\ProgramData\Sonarr\bin\ServiceInstall.exe` como administrador (el instalador del proyecto lo hace) |
| Bazarr | `winget install` falla | El paquete exige carpeta | `--location C:\Bazarr` |
| Permisos | Radarr/Sonarr no pueden renombrar ni borrar | LocalService sin permiso sobre archivos ajenos | `icacls <Raiz> /grant "*S-1-5-19:(OI)(CI)M"` |
| PowerShell | `Access is denied` | La ventana no es de administrador | Clic derecho → Ejecutar como administrador (el prompt arranca en `C:\WINDOWS\system32`) |
| qBittorrent | La Web UI no levanta ("Credentials are not set") | qBittorrent 5.x exige usuario y contraseña | Configurarlos (el instalador los pide) |
| qBittorrent | La tarea programada nunca arranca (`0x00041303`) | El usuario restringido no tiene "Iniciar sesión como proceso por lotes" | `secedit` (el instalador lo otorga) |
| qBittorrent | No aparece la configuración en `%APPDATA%` | Se abrió desde una app empaquetada (MSIX), que virtualiza `AppData` | Buscar en `%LOCALAPPDATA%\Packages\<app>\LocalCache\Roaming` |
| Jellyfin | La API responde 401 con una key válida | Jellyfin 12 no acepta `X-Emby-Token` | Encabezado `Authorization: MediaBrowser Token="<key>"` |
| Jellyfin | Lo remoto se ve como local (sin límite de bitrate) | Faltan Redes LAN y Proxies conocidos, o no se tocó Guardar | Ver la sección de seguridad de ARQUITECTURA.md y reiniciar Jellyfin |
| Sonarr/Prowlarr | No deja cambiar Bind Address | Con login desactivado para la red local exige Allowed Hosts | `localhost,127.0.0.1,host.docker.internal` |
| Red | El celular (u otro aparato) da "unreachable" con la IP de la PC, aunque está en la misma red y el router sí abre | El celular pregunta por difusión (ARP) quién tiene esa IP y el access point/router no le pasa la pregunta a la PC | Arreglo al instante: `powershell -File <Raiz>\Red-Visible.ps1 -UnaVez` en la PC. Para que no vuelva: `Instalar-RedVisible.bat` (tarea "Media - Red visible"). De fondo: reservar la IP de la PC en el DHCP del router o sacar el filtro de difusión, o conectar la PC por cable |
| Red | Radarr/Sonarr/Prowlarr visibles desde la red | Reglas de firewall "NzbDrone" de sus instaladores | Bind Address `127.0.0.1` (opcional: borrar esas reglas) |
| Red | "Host desconocido" intermitente | DNS del router lento | Agregar un DNS secundario (por ejemplo `1.1.1.1`) |
| Radarr | Elige un 4K que nunca baja | Los seeders que informan los indexadores públicos son viejos o inflados | Mínimo de 5 seeders en Radarr; quitar de la cola con "bloquear" |
| Radarr/Sonarr | Vuelve a bajar lo mismo por un "REPACK" | Por defecto los repacks cuentan como mejora | Media Management → Propers and Repacks: Do not Prefer |
| Radarr/Sonarr | Reemplaza por una versión doblada a otro idioma | Un Custom Format premiaba cualquier DUAL/MULTi | "Multi-audio con español" exige que uno de los idiomas sea español |
| Radarr/Sonarr | Un episodio queda con una sola pista en inglés que narra lo que pasa | Release con audio descriptivo (para personas ciegas) | Custom Format "Audio descriptiva" (−5000): se rechaza. Para reemplazar uno ya bajado: buscar el episodio a mano en Sonarr |
| Radarr/Sonarr | En la cola aparece un episodio que todavía no salió, trabado o "sin metadata" | Release falso: nombre normal y adentro un `.exe`/`.scr` o un comprimido | Custom Format "Falso o ejecutable" (−10000). Quitarlo de la cola con "bloquear" y "quitar del cliente"; qBittorrent ya no baja el ejecutable |
| Bazarr/Jellyfin | Un subtítulo para sordos figura como "hindi" | Bazarr lo guardaba como `.hi.srt` y Jellyfin lee `hi` como hindi | Bazarr → Settings → Subtitles → extensión `sdh` (el instalador ya lo deja así). Renombrar los `.hi.srt` existentes a `.sdh.srt` |
| Bazarr | Subtítulos desfasados, para sordos o traducidos a máquina | Casi todos vienen de otra versión del video, y el perfil aceptaba subtítulos para sordos y traducciones automáticas | El instalador deja: español y latino sin subtítulos para sordos, `remove_HI`, sincronización automática con el audio y OpenSubtitles sin traducciones automáticas ni por IA. Para uno puntual: Bazarr → el episodio → Sincronizar o Búsqueda manual |
| Sonarr/Bazarr | Un animé tiene subtítulos en inglés, chino, coreano… pero no en español | La versión bajada es de Netflix Asia ("NF … Multi-Subs") y OpenSubtitles no tiene ese capítulo | Custom Format "Crunchyroll (anime)" (+300): las versiones CR traen latino y español adentro, y Sonarr cambia solas las otras cuando las ve |
| Jellyfin | Los capítulos de una temporada se llaman "Episode #2.1" o como el archivo, y la temporada no tiene portada | TMDB (la fuente de Jellyfin) numera las temporadas distinto que TVDB (la de Sonarr) y no encuentra esos capítulos | La tarea "Media - Nombres de capitulos" les pone el título de Sonarr todos los días. La portada de la temporada se elige a mano: temporada → ⋯ → Editar imágenes |
| Jellyfin | Un 4K se corta o la PC se pone lenta al verlo | Decodifica HEVC con el procesador: falta en "Decodificar por hardware" | Panel de control → Reproducción → Transcodificación: tildar HEVC, VP9 y HEVC 10 bits (ver ARQUITECTURA.md) |
| Disco | Las descargas quedan detenidas ("stopped") y el panel dice "Disco casi lleno" | El guardián de espacio las frenó: quedaban menos de 50 GB libres | Borrar candidatos (`Reporte-Espacio.bat` y `Borrar-Candidatos.bat`, o desde el panel). Con 60 GB libres se reanudan solas |
| Disco | Se llenó el disco por las descargas | Falta el guardián de espacio (la opción de espacio mínimo de Radarr/Sonarr no alcanza: el espacio se gasta al descargar, no al importar) | `Instalar-EspacioLibre.bat` (tarea "Media - Espacio libre") |
| Seerr | Muestra "Disponible" algo sin archivos | Su escaneo de Sonarr marca mal el estado | Confiar en lo que muestra Jellyfin |
| Seerr | No responde después de reiniciar | Docker Desktop no arrancó (desactivado al inicio, o nadie inició sesión) | Configuración → Aplicaciones → Inicio → Docker Desktop |
| Bazarr | No encuentra subtítulos en latino | En 1.6 ya no existen Subdivx ni Podnapisi | Cuenta en OpenSubtitles.com |
| Indexadores | "Blocked by CloudFlare Protection" | Protección anti-bots del sitio | Elegir otro indexador que pase el test |
| Indexadores | En pausa después de un reinicio | Fallaron mientras faltaba algo de lo que dependen | Prowlarr → Indexers → Test |
| Archivos | `algo.txt.txt` | El Explorador esconde extensiones | Mostrar extensiones de archivo en el Explorador |
