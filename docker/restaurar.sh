#!/usr/bin/env bash
# restaurar.sh - Restaura un respaldo (hecho en Docker o en Windows) en este servidor Docker.
# La version Linux de Restaurar-Media.ps1: mismo formato, y reescribe las rutas de Windows (D:\...\Movies -> /data/Movies).
#
#   ./restaurar.sh                        baja el ultimo respaldo de un destino configurado (./respaldo.sh --configurar)
#   ./restaurar.sh --nuevo                sin configuracion de esta maquina: pide destino, cuenta y passphrase
#                                         (lo normal al migrar o si se rompio el equipo); no deja nada guardado
#   ./restaurar.sh --carpeta DIR          usa una carpeta ya descifrada (la que tiene manifiesto.json)
#   --desde NOMBRE  --fecha AAAA-MM-DD    destino y fecha (por defecto: el primero y la ultima)
#   --solo-bajar                          baja y descifra en config/respaldo/restaurar/<fecha>, sin tocar las apps
#   --si                                  sin la pregunta de confirmacion
#
# Antes: ./instalar.sh (al menos hasta que levanta los contenedores). Las apps quedan con las bases, claves,
# usuarios, lo visto y pedidos del respaldo; la red, los puertos y las carpetas quedan los de esta maquina.
set -o errexit -o nounset -o pipefail
cd "$(dirname "$0")"

CARPETA=''; DESDE=''; FECHA=''; NUEVO=0; SOLO_BAJAR=0; SI=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --carpeta) CARPETA=$(realpath "$2"); shift ;;
    --desde) DESDE=$2; shift ;;
    --fecha) FECHA=$2; shift ;;
    --nuevo) NUEVO=1 ;;
    --solo-bajar) SOLO_BAJAR=1 ;;
    --si) SI=1 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "Opcion desconocida: $1" >&2; exit 2 ;;
  esac
  shift
done

paso()  { printf '\n\033[36m== %s\033[0m\n' "$1"; }
ok()    { printf '  \033[32m[OK]\033[0m %s\n' "$1"; }
aviso() { printf '  \033[33m[!]\033[0m %s\n' "$1"; }
falla() { printf '  \033[31m[X]\033[0m %s\n' "$1" >&2; exit 1; }
preguntar() { local r; read -r -p "  $1 [$2]: " r; echo "${r:-$2}"; }

[[ -f .env ]] || falla 'Falta .env: primero ./instalar.sh (crea .env y los contenedores), despues ./restaurar.sh'
set -o allexport; source .env; set +o allexport
CONFIG=${CONFIG:-./config}
RESP="$(realpath -m "$CONFIG/respaldo")"
IMG_RCLONE="rclone/rclone:${VERSION_RCLONE:-1.76.0}"
mkdir -p "$RESP"; chmod 700 "$RESP"
config_py() { docker compose --profile herramientas run --rm -T --entrypoint python configurador -I /app/respaldo.py "$@"; }

# ===================== 1. Conseguir el respaldo =====================
if [[ -z "$CARPETA" ]]; then
  CONF=/respaldo/rclone.conf; TMP=''
  extra_env=()
  if [[ $NUEVO == 1 || ! -s "$RESP/rclone.conf" ]]; then
    # Configuracion de rclone temporal (se borra al final): la cuenta y la passphrase las pone el usuario
    paso 'De donde se baja'
    TMP=$(mktemp -d "$RESP/tmp.XXXXXX"); trap 'rm -rf "$TMP"' EXIT
    CONF="/respaldo/$(basename "$TMP")/rclone.conf"; : > "$TMP/rclone.conf"; chmod 600 "$TMP/rclone.conf"
    tipo=$(preguntar 'Donde esta (gdrive, onedrive, carpeta)' gdrive)
    case "$tipo" in
      gdrive)
        ruta=$(preguntar 'Carpeta en Google Drive' MediaStack-Respaldo)
        # Solo lectura de todo el Drive: con drive.file solo se ve lo que subio el mismo Client ID
        echo '  Si Google bloquea el acceso con "rate_limit_exceeded", usa tu propio Client ID (docs/RESPALDO.md).'
        cid=''; sec=''
        while :; do
          cid=$(preguntar 'Client ID propio (Enter = el compartido de rclone)' '')
          [[ -z "$cid" || "$cid" =~ ^[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$ ]] && break
        done
        if [[ -n "$cid" ]]; then
          while [[ -z "$sec" ]]; do read -r -s -p '  Client secret: ' sec; echo; done
          json="{\"scope\":\"drive.readonly\",\"client_id\":\"$cid\",\"client_secret\":\"$sec\"}"
        else json='{"scope":"drive.readonly"}'; fi
        echo '  En una PC con navegador y rclone (https://rclone.org/downloads/) corre:'
        echo "      rclone authorize \"drive\" \"$(printf '%s' "$json" | base64 | tr -d '\n')\""
        echo '  Inicia sesion vos con la cuenta del respaldo, copia el bloque {...} que muestra y pegalo aca (no se ve).'
        read -r -s -p '  Token: ' tok; echo
        MS_TOKEN="$tok" MS_CID="$cid" MS_SEC="$sec" docker run --rm --user "${PUID:-1000}:${PGID:-1000}" -e MS_TOKEN -e MS_CID -e MS_SEC \
          -v "$RESP:/respaldo" --entrypoint sh "$IMG_RCLONE" -c \
          "rclone --config '$CONF' config create base drive scope=drive.readonly client_id=\"\$MS_CID\" client_secret=\"\$MS_SEC\" token=\"\$MS_TOKEN\" config_change_team_drive=false --non-interactive >/dev/null"
        tok=; sec=; base="base:$ruta" ;;
      onedrive)
        ruta=$(preguntar 'Carpeta en OneDrive' MediaStack-Respaldo)
        echo '  rclone hace sus preguntas: en "Use web browser" contesta n y segui las de "rclone authorize" en una PC con navegador.'
        docker run --rm -it --user "${PUID:-1000}:${PGID:-1000}" -v "$RESP:/respaldo" "$IMG_RCLONE" --config "$CONF" config create base onedrive config_is_local=false
        base="base:$ruta" ;;
      carpeta)
        echo '  (si el respaldo de esa carpeta NO esta cifrado, usa ./restaurar.sh --carpeta <carpeta>/<fecha>)'
        ruta=$(preguntar 'Carpeta del respaldo (la que tiene LEEME.txt)' /mnt/respaldo)
        extra_env=(-v "$ruta:/origen:ro"); base=/origen ;;
      *) falla 'Tipo desconocido' ;;
    esac
    read -r -s -p '  Passphrase del respaldo: ' p; echo
    ob=$(printf '%s\n' "$p" | docker run --rm -i "$IMG_RCLONE" obscure -); p=
    docker run --rm --user "${PUID:-1000}:${PGID:-1000}" -v "$RESP:/respaldo" "$IMG_RCLONE" --config "$CONF" config create origen crypt \
      "remote=$base/cifrado" "password=$ob" filename_encryption=standard directory_name_encryption=true --non-interactive --no-obscure >/dev/null
    ob=
    DESDE=origen
  else
    extra_env=(-e RCLONE_CONFIG_PASS)
    export RCLONE_CONFIG_PASS; RCLONE_CONFIG_PASS=$(cat "$RESP/.clave-config")
    if [[ -z "$DESDE" ]]; then DESDE=$(awk '$2 != "carpeta-sin-cifrar" && $1 !~ /^#/ {print $1; exit}' "$RESP/destinos.conf" 2>/dev/null || true); fi
    [[ -n "$DESDE" ]] || falla 'No hay destinos configurados: ./restaurar.sh --nuevo'
    # Las carpetas de destino se montan como en respaldo.sh
    while read -r n t c r; do [[ -n "$n" && "$t" == carpeta* ]] && extra_env+=(-v "$r:/destinos/$n:ro"); done < "$RESP/destinos.conf"
    DESDE="$DESDE:"
    [[ "$(awk -v n="${DESDE%:}" '$1==n {print $2}' "$RESP/destinos.conf")" == carpeta-sin-cifrar ]] && DESDE="/destinos/${DESDE%:}"
  fi
  rc() { docker run --rm -i --user "${PUID:-1000}:${PGID:-1000}" -v "$RESP:/respaldo" ${extra_env[@]+"${extra_env[@]}"} "$IMG_RCLONE" --config "$CONF" --ask-password=false "$@"; }
  [[ "$DESDE" == origen ]] && DESDE=origen:

  paso "Respaldos en $DESDE"
  fechas=$(rc lsf --dirs-only "$DESDE" | tr -d '\r/' | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' | sort -r || true)
  [[ -n "$fechas" ]] || falla 'No encontre respaldos (revisa la carpeta y la passphrase: con otra passphrase no se ve nada)'
  echo "$fechas" | head -8 | sed 's/^/  /'
  FECHA=${FECHA:-$(head -1 <<<"$fechas")}
  grep -qx "$FECHA" <<<"$fechas" || falla "No hay respaldo del $FECHA"
  CARPETA="$RESP/restaurar/$FECHA"
  rm -rf "$CARPETA"; mkdir -p "$CARPETA"
  rc copy "$DESDE$( [[ $DESDE == */* && $DESDE != *: ]] && echo / )$FECHA" "/respaldo/restaurar/$FECHA" --exclude 'biblioteca/**' --stats=0
  rc check "$DESDE$( [[ $DESDE == */* && $DESDE != *: ]] && echo / )$FECHA" "/respaldo/restaurar/$FECHA" --exclude 'biblioteca/**' --one-way --download >/dev/null 2>&1 \
    && ok "bajado y verificado en $CARPETA" || falla 'La copia bajada no coincide con la del destino'
fi
[[ -f "$CARPETA/manifiesto.json" ]] || falla "$CARPETA no tiene manifiesto.json"
manif=$(tr -d '\r\n' < "$CARPETA/manifiesto.json")
plat=$(grep -o '"Plataforma": *"[^"]*"' <<<"$manif" | cut -d'"' -f4)
fch=$(grep -o '"Fecha": *"[^"]*"' <<<"$manif" | cut -d'"' -f4)
alc=$(grep -o '"Alcance": *"[^"]*"' <<<"$manif" | cut -d'"' -f4)
echo "  Respaldo del $fch ($plat, alcance $alc)"
[[ $SOLO_BAJAR == 1 ]] && { echo "  Quedo en $CARPETA"; exit 0; }

# ===================== 2. Restaurar =====================
case "$CARPETA" in "$RESP"/*) DENTRO="/apps/respaldo/${CARPETA#"$RESP"/}" ;; *)
  mkdir -p "$RESP/restaurar"; rm -rf "$RESP/restaurar/_carpeta"; cp -a "$CARPETA" "$RESP/restaurar/_carpeta"; DENTRO=/apps/respaldo/restaurar/_carpeta ;; esac
if [[ $SI == 0 ]]; then
  echo
  echo '  Esto REEMPLAZA en este servidor las bases de Radarr, Sonarr, Prowlarr, Bazarr, Jellyfin y Seerr por las del respaldo.'
  read -r -p '  Escribi RESTAURAR para seguir: ' r; [[ "$r" == RESTAURAR ]] || falla 'Cancelado'
fi

paso 'Preparando las apps'
docker compose up -d >/dev/null
for _ in $(seq 60); do curl -fsS http://127.0.0.1:8096/System/Info/Public >/dev/null 2>&1 && break; sleep 3; done
sleep 5
docker compose stop -t 30 radarr sonarr prowlarr bazarr seerr jellyfin >/dev/null
ok 'apps detenidas'
# Copia de lo que habia, por las dudas (queda en config/respaldo/antes-<fecha>)
antes="$RESP/antes-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$antes"
for a in radarr sonarr prowlarr; do cp -a "$CONFIG/$a/config.xml" "$CONFIG/$a/$a.db" "$antes/" 2>/dev/null || true; done
cp -a "$CONFIG/bazarr/config/config.yaml" "$antes/bazarr-config.yaml" 2>/dev/null || true
cp -a "$CONFIG/seerr/settings.json" "$antes/seerr-settings.json" 2>/dev/null || true
ok "lo anterior quedo en $antes"

paso 'Bases y configuracion'
config_py archivos "$DENTRO"

if grep -q '"jellyfin": "listo-para-restaurar"' "$RESP/${DENTRO#/apps/respaldo/}/resultado-archivos.json"; then
  paso 'Jellyfin'
  zip=$(cat "$CONFIG/jellyfin/data/backups/restaurar-pendiente.txt")
  key=$(cat "$CONFIG/secretos/jellyfin-api.txt")
  docker rm -f jellyfin-restaurar >/dev/null 2>&1 || true
  docker compose run -d --no-deps --name jellyfin-restaurar jellyfin --restore-archive "/config/data/backups/$zip" >/dev/null
  listo=0
  for _ in $(seq 120); do
    sleep 5
    docker exec jellyfin-restaurar curl -fsS -H "Authorization: MediaBrowser Token=\"$key\"" http://localhost:8096/Users >/dev/null 2>&1 && { listo=1; break; }
    docker ps -q --filter name=^jellyfin-restaurar$ | grep -q . || break
  done
  docker rm -f jellyfin-restaurar >/dev/null 2>&1 || true
  rm -f "$CONFIG/jellyfin/data/backups/restaurar-pendiente.txt"
  [[ $listo == 1 ]] && ok 'Jellyfin: usuarios, lo visto y claves del respaldo' || aviso 'Jellyfin no termino de restaurar (docker compose logs jellyfin). Lo visto tambien esta en lo-visto.json'
fi

paso 'Arrancando y re-apuntando conexiones'
docker compose up -d >/dev/null
config_py conexiones "$DENTRO"

paso 'Listo'
[[ -f "$CARPETA/instalacion/env" ]] && echo "  El .env del otro equipo quedo en $CARPETA/instalacion/env (no se toca el de aca)."
[[ -f "$CARPETA/instalacion/config.local.json" ]] && echo '  Venia de Windows: las carpetas de la biblioteca quedaron en /data (revisa que esten los archivos).'
echo '  Si queres respaldar este servidor: ./respaldo.sh --configurar (con la MISMA passphrase para seguir usando los respaldos viejos).'
echo "  La copia bajada (tiene claves) esta en $CARPETA: borrala cuando confirmes que anda todo."
