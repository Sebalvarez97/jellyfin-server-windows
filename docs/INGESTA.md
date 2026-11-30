# Ingesta: sumar lo que bajaste por fuera de Seerr

Pegás la carpeta o el archivo **tal cual lo bajaste** en `<Raiz>\input` (por ejemplo `D:\JellyFin\input`). Un servicio que corre todo el tiempo lo detecta, espera a que termine la copia y se lo pasa a Radarr (películas) o a Sonarr (series). Ellos lo renombran y lo ordenan como lo espera Jellyfin, igual que lo que pedís por Seerr.

```
 input\Peli.2024.1080p.WEB-DL\           input\Serie.S01E02.1080p.mkv
        │                                        │
        ▼  espera a que deje de crecer y no esté en uso (copia en curso)
        │
        ├─ .exe/.scr/.zip/… o un "video" que por dentro es un ejecutable ──► input\_cuarentena  (amenaza)
        ├─ no se puede identificar con seguridad ───────────────────────────► input\_revisar     (+ MOTIVO.txt)
        └─ Radarr/Sonarr lo identifica
               ├─ si no estaba: lo agrega (sin buscar ni seguir nada)
               ├─ lo MUEVE a Movies\Título (Año)\…  o  Shows\Serie (Año)\Season 01\…
               └─ lo que sobra (.nfo, .txt, samples, la carpeta) ──────────► input\_importado
```

## Cómo usarlo

1. Copiá o mové lo que bajaste a `input`. Puede ser la carpeta entera del torrent o un archivo suelto. Si es suelto, el video y sus subtítulos (`Peli.mkv` + `Peli.es.srt`) se juntan solos en una carpeta.
2. Esperá uno o dos minutos. El servicio procesa cada entrada recién cuando lleva **60 segundos sin cambiar**.
3. Mirá el resultado en el panel (tarjeta **Ingesta**) o en las carpetas:

| Carpeta | Qué hay | Qué hacés vos |
|---|---|---|
| `Movies` / `Shows` | Lo importado, ya renombrado | Nada: aparece en Jellyfin y Bazarr le busca subtítulos |
| `input\_importado` | Lo que sobró de cada entrada importada (`.nfo`, `.txt`, samples, carpeta vacía) | Vaciala cuando quieras: **nada se borra solo** |
| `input\_revisar` | Lo que no se pudo importar, con un `<nombre> - MOTIVO.txt` al lado | Leé el motivo, corregí y volvé a mover la carpeta a `input` (o borrala) |
| `input\_cuarentena` | Archivos peligrosos, renombrados a `.bloqueado` y sin permiso de ejecución | **No los abras.** Borralos. Si era un torrent, bloqueá ese release |

## Qué hace y qué no

- **Nunca ejecuta, abre con otro programa ni descomprime nada.** De cada video solo lee los primeros bytes, para comprobar que es de verdad un MKV, MP4, AVI o TS.
- **Solo importa video** (`mkv`, `mp4`, `avi`, `m4v`, `ts`) **y subtítulos** (`srt`, `ass`, `ssa`, `sub`, `idx`).
  - Van a cuarentena: `exe`, `scr`, `lnk`, `bat`, `cmd`, `com`, `pif`, `vbs`, `js`, `msi`, `zip`, `zipx`, `rar`, `7z`, `iso`, `ps1`, `hta` y `jar`. También otros parecidos: `dll`, `reg`, `url`, `cab`, `img`, `vhd`, `gz` y más.
  - Si una entrada trae algo peligroso, **todo lo demás de esa entrada va a `_revisar`**: casi seguro es un release falso.
  - Otros tipos raros (`.pdf`, `.html`, …) también mandan la entrada a `_revisar`.
- **No reemplaza lo que ya tenés.** Si la película o el episodio ya tiene archivo en la biblioteca, va a `_revisar`, porque reemplazarlo sería borrar el anterior. Si el nuevo es mejor, importalo a mano desde Radarr o Sonarr (*Importación manual*).
- **Títulos nuevos:** los agrega solo si el título y el año coinciden **exactos** con TMDB (películas) o TVDB (series). También vale el título en español, por ejemplo `El Padrino (1972)` o `Volver al futuro (1985)`.
  - Películas: perfil *Mejor disponible*, sin monitorear y sin buscar.
  - Series: perfil *HD-1080p*. La serie queda **sin seguir**: solo se importa lo que pegaste. Si después la querés seguir, pedila por Seerr o marcala en Sonarr.
  - Si el nombre coincide con más de un título (por ejemplo *Shōgun* de 1980 y de 2024) o falta el año, va a `_revisar`.
  - Si el nombre trae el id, como `[tvdbid-157521]`, `[tmdbid-10331]` o `[imdbid-tt0063350]` (la convención de Jellyfin), usa ese título sin buscar por nombre. Para películas, si Radarr no puede leer el nombre, antes de importar le antepone `Título (Año)` al archivo dentro de `input`.
- **Series protegidas:** las que figuran en `Ingesta.SeriesProtegidas` nunca se importan solas. Hoy está *Los Simuladores* (TVDB 81045), porque su título en TVDB está en inglés y no se tiene que renombrar.
- **Descargas a medias:** si una entrada tiene archivos `.!qB`, `.part` o `.crdownload`, o un video está en uso, espera.

## Si algo va a `_revisar`

| Motivo | Solución |
|---|---|
| *no tiene el año* / *no pudo sacar título y año* | Renombrá la carpeta como `Título (Año)`, por ejemplo `Volver al futuro (1985)` |
| *coincide con varias series* | Agregá el año: `Shogun (2024) S01E01` |
| *no encontré en TMDB/TVDB* | Suele pasar con títulos en otro idioma: TVDB tiene *Yo soy Betty, la fea* como *I Am Betty, the Ugly One*. El motivo sugiere el id de la más parecida: agregalo al nombre de la carpeta, por ejemplo `Yo soy Betty la fea [tvdbid-157521]` (series) o `Noche de los muertos vivientes (1968) [tmdbid-10331]` (películas; también vale `[imdbid-tt0063350]`). Con el id no busca por título |
| *ya está en la biblioteca* | Si el nuevo es mejor: Radarr/Sonarr → Importación manual. Si no, borralo |
| *no se reconoce como episodio* | Renombrá el archivo con el formato `Serie S01E02` |
| *venía junto con archivos peligrosos* | No lo importes: es casi seguro un release falso |

Después de corregir, **mové** la carpeta de `_revisar` a `input`. El archivo `MOTIVO.txt` lo podés borrar.

## Instalación y configuración

- **Instalar o reinstalar:** `Instalar-Ingesta.bat`, en la carpeta del servidor; pide permiso de administrador. Crea `input` con sus permisos y la tarea **"Media - Ingesta"**. La tarea corre como **LocalService**, nunca como SYSTEM: arranca con Windows y cada 15 minutos se asegura de que siga viva.
- **Sacar el servicio:** `Instalar-Ingesta.bat quitar`. Borra solo la tarea; no toca carpetas ni archivos.
- **Configuración:** sección `Ingesta` de `config.local.json`. Si falta un valor, se usa el predeterminado de `Config-Media.ps1`:

| Clave | Predeterminado | Para qué |
|---|---|---|
| `Carpeta` | `input` | Relativa a la raíz. Tiene que estar en el **mismo disco** que la biblioteca, así mover es instantáneo |
| `EsperaSegundos` | 60 | Cuánto tiempo sin cambios necesita una entrada para considerar terminada la copia |
| `BarridoSegundos` | 120 | Cada cuánto revisa aunque no haya avisos de cambios |
| `Modo` | `mover` | `copiar` hace un hardlink y deja el original en `input` |
| `AgregarNuevos` | `true` | `false`: nunca agrega títulos y los manda a `_revisar` |
| `SeguirSeriesNuevas` | `false` | `true`: Sonarr baja también los episodios futuros de las series que agrega |
| `PerfilPeliculas` / `PerfilSeries` | `Mejor disponible` / `HD-1080p` | Perfiles de calidad para lo que agrega |
| `TamanoMinimoMB` | 50 | Un video más chico va a `_revisar`, porque probablemente es falso o un sample |
| `SeriesProtegidas` | `[]` | TVDB ids que nunca se importan solos |

- **Log:** `C:\ProgramData\MediaStack\logs\ingesta-<año-mes>.log`.
- **Estado:** `C:\ProgramData\MediaStack\ingesta-estado.json`. Lo lee el panel.
- **Prueba a mano** (un barrido y sale), desde la carpeta del servidor:

```
powershell -NoProfile -ExecutionPolicy Bypass -File .\Ingesta-Media.ps1 -UnaVez
```

## Permisos

| Quién | `input` | Por qué |
|---|---|---|
| Tu usuario, Administradores, SYSTEM | Control total | Para que pegues ahí |
| LocalService (Radarr, Sonarr, la ingesta) | Modificar | Para mover a la biblioteca y a `_revisar`/`_cuarentena` |
| Usuarios (incluye `media` y Jellyfin, que corre como NetworkService) | Solo leer | Radarr y Sonarr **mueven** el archivo y, en el mismo disco, el archivo se lleva los permisos de `input`. Sin lectura, Jellyfin no lo puede abrir y muestra "el cliente no admite los medios" |

Nadie más que los de arriba puede escribir: una descarga no puede dejar cosas para que se importen solas.

`input` no hereda los permisos de la raíz. Por eso `Proteger-Scripts.bat` no la afecta. En `_cuarentena`, además, nadie puede ejecutar archivos.
