#!/usr/bin/env bash
# instalar.sh - Levanta y configura el servidor de medios completo en Docker (Linux: mini PC, NAS o servidor).
#
#   ./instalar.sh                 instala o completa lo que falte (se puede correr las veces que quieras)
#   ./instalar.sh --solo-revisar  muestra que haria, sin cambiar nada
#   ./instalar.sh --actualizar    baja las versiones de .env y recrea los contenedores
#
# Que hace:
#  1. Pregunta lo minimo (carpeta de datos, usuario, red, placa de video) y arma .env
#  2. Crea las carpetas y prueba que los hardlinks anden entre descargas y biblioteca
#  3. Levanta los contenedores y configura todo por API (configurador/configurar.py)
#  4. Te guia con lo que es tuyo: asistentes de Jellyfin y Seerr, indexadores, cuenta de subtitulos
#  5. Ofrece el respaldo semanal cifrado (respaldo.sh); para traer uno de otro equipo: restaurar.sh
# La clave de administracion se pide en cada corrida y NO se guarda en ningun archivo.
set -o errexit -o nounset -o pipefail
cd "$(dirname "$0")"

SOLO_REVISAR=0; ACTUALIZAR=0
for a in "$@"; do
  case "$a" in
    --solo-revisar) SOLO_REVISAR=1 ;;
    --actualizar) ACTUALIZAR=1 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "Opcion desconocida: $a" >&2; exit 2 ;;
  esac
done

paso()  { printf '\n\033[36m== %s\033[0m\n' "$1"; }
ok()    { printf '  \033[32m[OK]\033[0m %s\n' "$1"; }
aviso() { printf '  \033[33m[!]\033[0m %s\n' "$1"; }
falla() { printf '  \033[31m[X]\033[0m %s\n' "$1" >&2; exit 1; }
preguntar() { local r; read -r -p "  $1 [$2]: " r; echo "${r:-$2}"; }
si_no() { local r; read -r -p "  $1 [s/N]: " r; [[ "${r,,}" == s* ]]; }
poner() { # poner CLAVE VALOR -> reemplaza la linea CLAVE=... de .env
  local v; v=$(printf '%s' "$2" | sed -e 's/[\/&|]/\\&/g')
  sed -i "s|^$1=.*|$1=$v|" .env
}

# --- 0. Requisitos ---
paso 'Requisitos'
command -v docker >/dev/null || falla 'Falta Docker: https://docs.docker.com/engine/install/'
docker compose version >/dev/null 2>&1 || falla 'Falta el plugin "docker compose" (v2)'
docker info >/dev/null 2>&1 || falla 'No puedo hablar con Docker (¿tu usuario esta en el grupo docker? ¿el servicio esta corriendo?)'
command -v curl >/dev/null || falla 'Falta curl'
ok "Docker $(docker version --format '{{.Server.Version}}'), $(docker compose version --short)"

# --- 1. .env ---
if [[ ! -f .env ]]; then
  paso 'Preguntas (se guardan en .env)'
  [[ $SOLO_REVISAR == 1 ]] && falla 'Todavia no hay .env: corre ./instalar.sh sin --solo-revisar'
  cp .env.ejemplo .env && chmod 600 .env
  uid=${SUDO_UID:-$(id -u)}; gid=${SUDO_GID:-$(id -g)}
  [[ "$uid" == 0 ]] && aviso 'Vas a usar root como dueño de los archivos: conviene un usuario comun'
  ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  red=$(ip -o -f inet addr show 2>/dev/null | awk -v ip="$ip" '$4 ~ "^"ip"/" {split($4,a,"/"); split(ip,o,"."); print o[1]"."o[2]"."o[3]".0/"a[2]; exit}')
  tz=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo America/Argentina/Buenos_Aires)
  gpu=ninguna
  if command -v nvidia-smi >/dev/null && nvidia-smi -L >/dev/null 2>&1; then gpu=nvidia
  elif [[ -e /dev/dri/renderD128 ]]; then
    if lspci 2>/dev/null | grep -iE 'vga|display' | grep -qi amd; then gpu=amd; else gpu=intel; fi
  fi
  poner DATOS "$(preguntar 'Carpeta de biblioteca y descargas (mismo disco para todo)' /srv/media)"
  poner PUID "$uid"; poner PGID "$gid"
  poner TZ "$(preguntar 'Zona horaria' "$tz")"
  poner IP_SERVIDOR "$(preguntar 'IP fija de este equipo en la red de la casa' "${ip:-192.168.1.50}")"
  poner RED_LOCAL "$(preguntar 'Red de la casa' "${red:-192.168.1.0/24}")"
  echo '  Las apps de administracion (Radarr, Sonarr, Prowlarr, Bazarr, qBittorrent) pueden verse:'
  echo '    127.0.0.1  solo desde este equipo (lo mas seguro)   |   la IP del equipo: desde la red de la casa'
  poner IP_ADMIN "$(preguntar 'Donde publicarlas' 127.0.0.1)"
  poner GPU "$(preguntar 'Placa de video para Jellyfin (nvidia, intel, amd, ninguna)' "$gpu")"
  ok '.env creado (solo lo puede leer tu usuario)'
fi
set -o allexport; source .env; set +o allexport

case "$GPU" in
  nvidia) compose_file=compose.yaml:compose.nvidia.yaml ;;
  intel|amd) compose_file=compose.yaml:compose.intel.yaml
    rg=$(getent group render | cut -d: -f3 || true)
    if [[ -n "$rg" && "$rg" != "${RENDER_GID:-}" && $SOLO_REVISAR == 0 ]]; then poner RENDER_GID "$rg"; RENDER_GID=$rg; fi ;;
  *) compose_file=compose.yaml ;;
esac
if [[ "${COMPOSE_FILE:-}" != "$compose_file" && $SOLO_REVISAR == 0 ]]; then poner COMPOSE_FILE "$compose_file"; fi
export COMPOSE_FILE=$compose_file RENDER_GID="${RENDER_GID:-105}"
if [[ "$GPU" == nvidia ]] && ! docker info --format '{{json .Runtimes}}' | grep -q nvidia; then
  aviso 'GPU=nvidia pero Docker no tiene el runtime de NVIDIA: instala NVIDIA Container Toolkit (ver README)'
fi

# --- 2. Carpetas y hardlinks ---
paso "Carpetas en $DATOS"
CONFIG=${CONFIG:-./config}
carpetas=("$DATOS/$CARPETA_PELICULAS" "$DATOS/$CARPETA_SERIES" "$DATOS/$CARPETA_DESCARGAS/radarr" "$DATOS/$CARPETA_DESCARGAS/sonarr")
for app in jellyfin jellyfin/cache seerr radarr sonarr prowlarr bazarr qbittorrent zrok/jellyfin zrok/seerr secretos; do carpetas+=("$CONFIG/$app"); done
if [[ $SOLO_REVISAR == 0 ]]; then
  mkdir -p "${carpetas[@]}"
  chown "$PUID:$PGID" "${carpetas[@]}" "$DATOS" 2>/dev/null || sudo chown "$PUID:$PGID" "${carpetas[@]}" "$DATOS"
  chmod 700 "$CONFIG/secretos"
  prueba="$DATOS/$CARPETA_DESCARGAS/.prueba-hardlink"
  touch "$prueba" && ln -f "$prueba" "$DATOS/$CARPETA_PELICULAS/.prueba-hardlink" 2>/dev/null \
    && [[ $(stat -c %h "$prueba") == 2 ]] && ok 'Hardlinks entre descargas y biblioteca: funcionan' \
    || aviso "Los hardlinks no funcionan en $DATOS: descargas y biblioteca tienen que estar en el mismo disco (se copiaria todo dos veces)"
  rm -f "$prueba" "$DATOS/$CARPETA_PELICULAS/.prueba-hardlink"
else
  for c in "${carpetas[@]}"; do [[ -d "$c" ]] || echo "  (revision) crear $c"; done
fi

# --- 3. Clave de administracion (no se guarda) ---
paso 'Clave de administracion'
echo "  La usan Radarr, Sonarr, Prowlarr, Bazarr y qBittorrent (usuario: ${USUARIO_ADMIN:-admin}). No se guarda en ningun archivo:"
echo '  la vas a necesitar para entrar a esas apps. Si ya la elegiste antes, escribi la misma.'
while true; do
  read -r -s -p '  Clave (minimo 10 caracteres): ' CLAVE_ADMIN; echo
  [[ ${#CLAVE_ADMIN} -ge 10 ]] || { aviso 'Muy corta'; continue; }
  read -r -s -p '  Repetila: ' c2; echo
  [[ "$CLAVE_ADMIN" == "$c2" ]] && break || aviso 'No coinciden'
done
export CLAVE_ADMIN
REVISAR=(); [[ $SOLO_REVISAR == 1 ]] && REVISAR=(--solo-revisar)
config() { docker compose --profile herramientas run --rm -T configurador "$@" ${REVISAR[@]+"${REVISAR[@]}"}; }

# --- 4. Contenedores ---
paso 'Contenedores'
config qbittorrent-inicial
if [[ $SOLO_REVISAR == 0 ]]; then
  [[ $ACTUALIZAR == 1 ]] && docker compose pull
  docker compose up -d
  ok 'Jellyfin, Seerr, Radarr, Sonarr, Prowlarr, Bazarr y qBittorrent en marcha'
fi

# --- 5. Configuracion por API ---
paso 'Configuracion por API'
config apps

# --- 6. Jellyfin: asistente y clave de API ---
paso 'Jellyfin'
archivo_key="$CONFIG/secretos/jellyfin-api.txt"
until curl -fsS "http://127.0.0.1:8096/System/Info/Public" 2>/dev/null | grep -q '"StartupWizardCompleted":true'; do
  [[ $SOLO_REVISAR == 1 ]] && { aviso 'Falta el asistente de Jellyfin'; break; }
  echo "  Completa el asistente de Jellyfin en http://$IP_SERVIDOR:8096 (crea tu usuario administrador)."
  echo "  Bibliotecas: podes saltearlas, el instalador las crea (/data/$CARPETA_PELICULAS y /data/$CARPETA_SERIES)."
  read -r -p '  Enter cuando termines... '
done
if [[ ! -s "$archivo_key" && $SOLO_REVISAR == 0 ]]; then
  echo '  Jellyfin > Panel de control > Claves de API > + (nombre: Servidor). Copia la clave.'
  read -r -s -p '  Pega la clave de API de Jellyfin: ' k; echo
  (umask 077; printf '%s' "$k" > "$archivo_key")
fi
[[ -s "$archivo_key" ]] && export JELLYFIN_API_KEY=$(<"$archivo_key")
config jellyfin

# --- 7. Seerr: asistente y conexiones ---
paso 'Seerr'
until curl -fsS "http://127.0.0.1:5055/api/v1/settings/public" 2>/dev/null | grep -q '"initialized":true'; do
  [[ $SOLO_REVISAR == 1 ]] && { aviso 'Falta el asistente de Seerr'; break; }
  echo "  Completa el asistente de Seerr en http://$IP_SERVIDOR:5055:"
  echo '    Jellyfin -> servidor "jellyfin", puerto 8096, tu usuario de Jellyfin.'
  echo '    En Radarr/Sonarr toca "Finish Setup" sin completar nada: los conecta el instalador.'
  read -r -p '  Enter cuando termines... '
done
config seerr

# --- 8. zrok (opcional) ---
if [[ -n "${ZROK_NOMBRE_JELLYFIN:-}${ZROK_NOMBRE_SEERR:-}" ]]; then
  paso 'Acceso desde afuera (zrok)'
  [[ $SOLO_REVISAR == 0 ]] && docker compose --profile zrok up -d zrok-jellyfin zrok-seerr && ok 'Tuneles de zrok en marcha (docker compose logs zrok-jellyfin)'
fi

# --- 9. Respaldo semanal (opcional) ---
if [[ $SOLO_REVISAR == 0 && ! -s "$CONFIG/respaldo/destinos.conf" ]]; then
  paso 'Respaldo'
  echo '  Guarda listas, lo visto, pedidos y claves (y si queres la metadata o la biblioteca) cifrado, una vez por semana.'
  echo '  Si venis de otro equipo con un respaldo: ./restaurar.sh --nuevo'
  if si_no 'Configurar ahora el respaldo (carpeta, Google Drive u OneDrive)?'; then
    ./respaldo.sh --configurar || aviso 'El respaldo quedo a medias: ./respaldo.sh --configurar'
  else
    aviso 'Sin respaldo semanal: ./respaldo.sh --configurar cuando quieras'
  fi
fi

paso 'Listo'
cat <<EOF
  Ver:     http://$IP_SERVIDOR:8096   (Jellyfin: web y apps de tele/celular)
  Pedir:   http://$IP_SERVIDOR:5055   (Seerr)
  Admin:   http://$IP_ADMIN:7878 Radarr | :8989 Sonarr | :9696 Prowlarr | :6767 Bazarr | :8080 qBittorrent
  Estado:  docker compose ps        Logs: docker compose logs -f <app>
  Lo que falte (indexadores, cuenta de OpenSubtitles) figura arriba en "Queda de tu lado".
EOF
