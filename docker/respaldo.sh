#!/usr/bin/env bash
# respaldo.sh - Respaldo del servidor en Docker: la version Linux de Respaldo-Media.ps1 y Configurar-Respaldo.ps1.
# Mismo formato que en Windows: un respaldo de un lado se restaura del otro (restaurar.sh / Restaurar-Media.ps1).
#
#   ./respaldo.sh --configurar   que respaldar, a donde (carpeta, Google Drive, OneDrive), la passphrase y el timer semanal
#   ./respaldo.sh                arma el respaldo y lo sube cifrado a cada destino (lo corre el timer de systemd)
#   ./respaldo.sh --sin-subir    solo lo arma en config/respaldo/trabajo/<fecha>
#
# Que guarda (RESPALDO_ALCANCE en .env): configuracion (listas, lo visto, pedidos, claves; ~12 MB),
# datos (+ metadata de Jellyfin) o todo (+ peliculas y series como espejo incremental).
# Secretos: config/respaldo/rclone.conf (tokens y remotos cifrados) va cifrado con la clave de
# config/respaldo/.clave-config; la carpeta es solo de tu usuario (700). La passphrase del respaldo la elegis vos
# y no queda legible en ningun lado: guardala en tu gestor de contrasenas. Sin ella el respaldo no se abre.
set -o errexit -o nounset -o pipefail
cd "$(dirname "$0")"

MODO=subir
for a in "$@"; do
  case "$a" in
    --configurar) MODO=configurar ;;
    --sin-subir) MODO=armar ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "Opcion desconocida: $a" >&2; exit 2 ;;
  esac
done

paso()  { printf '\n\033[36m== %s\033[0m\n' "$1"; }
ok()    { printf '  \033[32m[OK]\033[0m %s\n' "$1"; }
aviso() { printf '  \033[33m[!]\033[0m %s\n' "$1"; }
falla() { printf '  \033[31m[X]\033[0m %s\n' "$1" >&2; exit 1; }
preguntar() { local r; read -r -p "  $1 [$2]: " r; echo "${r:-$2}"; }
si_no() { local r; read -r -p "  $1 [s/N]: " r; [[ "${r,,}" == s* ]]; }
poner() { # poner CLAVE VALOR en .env (la agrega si falta)
  local v; v=$(printf '%s' "$2" | sed -e 's/[\/&|]/\\&/g')
  if grep -q "^$1=" .env; then sed -i "s|^$1=.*|$1=$v|" .env; else printf '%s=%s\n' "$1" "$2" >> .env; fi
}

[[ -f .env ]] || falla 'Falta .env: primero ./instalar.sh'
set -o allexport; source .env; set +o allexport
CONFIG=${CONFIG:-./config}
RESP="$(realpath -m "$CONFIG/respaldo")"
CLAVE="$RESP/.clave-config"
DESTINOS="$RESP/destinos.conf"     # nombre tipo copias ruta   (sin secretos)
IMG_RCLONE="rclone/rclone:${VERSION_RCLONE:-1.76.0}"
ALCANCE=${RESPALDO_ALCANCE:-configuracion}
mkdir -p "$RESP"; chmod 700 "$RESP"

# rclone en contenedor. La clave de rclone.conf va por el entorno (no aparece en la linea de comandos).
# Las carpetas de destino se montan en /destinos/<nombre>.
rclone_() {
  local m=() n t c r
  if [[ -f "$DESTINOS" ]]; then
    while read -r n t c r <&3; do
      [[ -n "$n" && "$n" != \#* && "$t" == carpeta* ]] && { mkdir -p "$r"; m+=(-v "$r:/destinos/$n"); }
    done 3< "$DESTINOS"
  fi
  RCLONE_CONFIG_PASS="$(cat "$CLAVE")" docker run --rm -i --user "${PUID:-1000}:${PGID:-1000}" -e RCLONE_CONFIG_PASS \
    -v "$RESP:/respaldo" -v "${DATOS:?Falta DATOS en .env}:/datos:ro" ${m[@]+"${m[@]}"} \
    "$IMG_RCLONE" --config /respaldo/rclone.conf --ask-password=false "$@"
}
# Google Drive / OneDrive sin navegador en este equipo: el usuario corre "rclone authorize" en una PC con navegador,
# inicia sesion el y pega aca el resultado. El token entra por el entorno, no por la linea de comandos ni la pantalla.
conectar_nube() { # conectar_nube <remoto> gdrive|onedrive
  local tok cid='' sec='' json
  if [[ $2 == gdrive ]]; then
    # El cliente OAuth que trae rclone lo comparten todos sus usuarios y Google suele cortarlo (403
    # rate_limit_exceeded). Con uno propio no pasa: ver docs/RESPALDO.md, "Cliente propio de Google".
    echo '  Recomendado: tu propio Client ID de Google (docs/RESPALDO.md, "Cliente propio de Google").'
    while :; do
      cid=$(preguntar 'Client ID (Enter = el compartido de rclone)' '')
      [[ -z "$cid" || "$cid" =~ ^[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$ ]] && break
    done
    if [[ -n "$cid" ]]; then
      while [[ -z "$sec" ]]; do read -r -s -p '  Client secret: ' sec; echo; done
      json="{\"scope\":\"drive.file\",\"client_id\":\"$cid\",\"client_secret\":\"$sec\"}"
    else json='{"scope":"drive.file"}'; fi
    echo '  En una PC con navegador y rclone (https://rclone.org/downloads/) corre:'
    echo "      rclone authorize \"drive\" \"$(printf '%s' "$json" | base64 | tr -d '\n')\""
    echo '  Inicia sesion vos en el navegador. Despues copia el bloque {...} que muestra y pegalo aca (no se ve al pegar).'
    read -r -s -p '  Token: ' tok; echo
    [[ "$tok" == \{*\} ]] || { aviso 'Eso no parece el token (empieza con { y termina con })'; return 1; }
    MS_TOKEN="$tok" MS_CID="$cid" MS_SEC="$sec" RCLONE_CONFIG_PASS="$(cat "$CLAVE")" docker run --rm --user "${PUID:-1000}:${PGID:-1000}" \
      -e RCLONE_CONFIG_PASS -e MS_TOKEN -e MS_CID -e MS_SEC -v "$RESP:/respaldo" --entrypoint sh "$IMG_RCLONE" -c \
      "rclone --config /respaldo/rclone.conf config create '$1' drive scope=drive.file client_id=\"\$MS_CID\" client_secret=\"\$MS_SEC\" token=\"\$MS_TOKEN\" config_change_team_drive=false --non-interactive >/dev/null"
    tok=; sec=
  else
    echo '  OneDrive: rclone hace sus preguntas (cuenta personal, la unidad). En "Use web browser" contesta n y segui'
    echo '  las instrucciones de "rclone authorize" en una PC con navegador. Al final no compartas lo que muestra.'
    rclone_ config create "$1" onedrive config_is_local=false
  fi
}
config_py() { docker compose --profile herramientas run --rm -T --entrypoint python configurador -I /app/respaldo.py "$@"; }
remoto_datos() { # nombre tipo -> donde van las fechas
  if [[ "$2" == carpeta-sin-cifrar ]]; then echo "/destinos/$1"; else echo "$1:"; fi
}
remoto_base() { case "$2" in carpeta*) echo "/destinos/$1" ;; *) echo "$1-base:$3" ;; esac; }

leeme() { cat <<EOF
Respaldo del servidor de medios (Jellyfin, Radarr, Sonarr, Prowlarr, Bazarr, Seerr)
Una carpeta por fecha (aaaa-mm-dd)$( [[ "$1" != carpeta-sin-cifrar ]] && echo ' dentro de "cifrado", cifrada con rclone crypt').
Esta carpeta NO tiene claves: para abrirlo hace falta la cuenta donde esta y la passphrase del respaldo.

Recuperar: clonar https://github.com/Sebalvarez97/jellyfin-server-windows
  Linux/Docker: ./instalar.sh y despues ./restaurar.sh      Windows: Instalar.bat y despues Restaurar-Media.bat
Solo con rclone: remoto "base" (drive con scope drive.readonly, onedrive o local) y arriba un remoto crypt con
  remote = base:<carpeta>/cifrado, filename_encryption = standard, directory_name_encryption = true,
  password = la passphrase, password2 = vacio.   rclone lsd respaldo:   rclone copy respaldo:aaaa-mm-dd ./restaurar
EOF
}

# ===================== --configurar =====================
if [[ $MODO == configurar ]]; then
  paso 'rclone'
  docker pull -q "$IMG_RCLONE" >/dev/null && ok "imagen $IMG_RCLONE"
  if [[ ! -s "$CLAVE" ]]; then
    (umask 077; head -c 32 /dev/urandom | base64 > "$CLAVE")
    rm -f "$RESP/rclone.conf"
  fi
  if [[ ! -s "$RESP/rclone.conf" ]]; then
    : > "$RESP/rclone.conf"; chmod 600 "$RESP/rclone.conf"
    MS_CLAVE="$(cat "$CLAVE")" docker run --rm --user "${PUID:-1000}:${PGID:-1000}" -e MS_CLAVE -v "$RESP:/respaldo" "$IMG_RCLONE" \
      --config /respaldo/rclone.conf config encryption set --password-command 'printenv MS_CLAVE' >/dev/null
    grep -q RCLONE_ENCRYPT_V0 "$RESP/rclone.conf" || falla 'No se pudo cifrar la configuracion de rclone'
  fi
  ok "configuracion de rclone cifrada en $RESP/rclone.conf"

  paso 'Que se respalda y cuando'
  echo '  configuracion  listas, lo visto, pedidos, claves (~12 MB)'
  echo '  datos          + metadata de Jellyfin: imagenes, NFO, trickplay (~0,5 GB)'
  echo '  todo           + peliculas y series (cientos de GB; solo a un disco con lugar)'
  until [[ "$ALCANCE" =~ ^(configuracion|datos|todo)$ ]] && [[ -n "${listo_alcance:-}" ]]; do
    ALCANCE=$(preguntar 'Alcance' "$ALCANCE"); listo_alcance=1
  done
  CUANDO=$(preguntar 'Cuando (formato OnCalendar de systemd)' "${RESPALDO_CUANDO:-Sun *-*-* 04:30:00}")
  poner RESPALDO_ALCANCE "$ALCANCE"; poner RESPALDO_CUANDO "$CUANDO"

  paso 'Destinos'
  touch "$DESTINOS"
  while true; do
    if [[ -s "$DESTINOS" ]]; then nl -ba "$DESTINOS" | sed 's/^/  /'; else echo '  (todavia no hay destinos)'; fi
    op=$(preguntar 'Agregar: carpeta / gdrive / onedrive. Quitar: quitar N. Enter = listo' '')
    [[ -z "$op" ]] && { [[ -s "$DESTINOS" ]] && break; aviso 'Hace falta al menos un destino'; continue; }
    if [[ "$op" =~ ^quitar\ ([0-9]+)$ ]]; then sed -i "${BASH_REMATCH[1]}d" "$DESTINOS"; continue; fi
    [[ "$op" =~ ^(carpeta|gdrive|onedrive)$ ]] || { aviso 'Opcion desconocida'; continue; }
    nombre=$(preguntar 'Nombre corto (letras, numeros, guiones)' "$op")
    [[ "$nombre" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || { aviso 'Nombre invalido'; continue; }
    grep -q "^$nombre " "$DESTINOS" && { aviso 'Ya existe'; continue; }
    tipo=$op
    if [[ $op == carpeta ]]; then
      ruta=$(preguntar 'Carpeta (otro disco o un montaje de red)' /mnt/respaldo)
      si_no 'Sin cifrar? (solo si es un disco de este equipo)' || tipo=carpeta
      [[ "$tipo" == carpeta ]] && ! si_no 'Cifrado (recomendado)?' && tipo=carpeta-sin-cifrar
    else
      ruta=$(preguntar 'Carpeta en la nube' MediaStack-Respaldo)
    fi
    copias=$(preguntar 'Cuantas copias semanales guardar' 8)
    echo "$nombre $tipo $copias $ruta" >> "$DESTINOS"
  done

  # Passphrase: una sola para todos los destinos cifrados (si ya habia uno, se reusa)
  ob=$(rclone_ config dump 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next((v["password"] for v in d.values() if v.get("type")=="crypt" and v.get("password")), ""))' 2>/dev/null || true)
  if [[ -z "$ob" ]] && grep -qv ' carpeta-sin-cifrar ' "$DESTINOS"; then
    paso 'Passphrase del respaldo'
    echo '  Cifra todo lo que sale. La elegis vos y no se guarda legible. GUARDALA en tu gestor de contrasenas:'
    echo '  sin ella el respaldo NO se puede abrir. Recomendado: 5 o mas palabras al azar (minimo 12 caracteres).'
    while true; do
      read -r -s -p '  Passphrase: ' p1; echo; [[ ${#p1} -ge 12 ]] || { aviso 'Minimo 12 caracteres'; continue; }
      read -r -s -p '  Repetila: ' p2; echo; [[ "$p1" == "$p2" ]] && break || aviso 'No coinciden'
    done
    ob=$(printf '%s\n' "$p1" | docker run --rm -i "$IMG_RCLONE" obscure -); p1=; p2=
    until si_no 'La guardaste en tu gestor de contrasenas?'; do aviso 'Guardala antes de seguir'; done
  fi

  paso 'Conectando los destinos'
  remotos=$(rclone_ listremotes 2>/dev/null || true)
  while read -r n t c r <&3; do
    [[ -z "$n" ]] && continue
    case "$t" in
      gdrive|onedrive)
        # Una autorizacion cortada deja el remoto creado sin token: se borra y se vuelve a pedir
        if grep -qx "$n-base:" <<<"$remotos" && ! rclone_ config show "$n-base" 2>/dev/null | grep -q '^token = {'; then
          aviso "$n: la conexion quedo sin autorizar de un intento anterior; se vuelve a pedir"
          rclone_ config delete "$n-base" >/dev/null; remotos=$(rclone_ listremotes 2>/dev/null || true)
        fi
        if ! grep -qx "$n-base:" <<<"$remotos"; then
          echo "  $n:"; until conectar_nube "$n-base" "$t"; do :; done
        fi
        grep -qx "$n:" <<<"$remotos" || rclone_ config create "$n" crypt "remote=$n-base:$r/cifrado" "password=$ob" \
          filename_encryption=standard directory_name_encryption=true --non-interactive --no-obscure >/dev/null ;;
      carpeta)
        grep -qx "$n:" <<<"$remotos" || rclone_ config create "$n" crypt "remote=/destinos/$n/cifrado" "password=$ob" \
          filename_encryption=standard directory_name_encryption=true --non-interactive --no-obscure >/dev/null ;;
    esac
    ok "$n conectado"
  done 3< "$DESTINOS"

  paso 'Prueba de cada destino'
  texto="prueba $(date -Is) $RANDOM$RANDOM"; mkdir -p "$RESP/trabajo"; printf '%s\n' "$texto" > "$RESP/trabajo/prueba.txt"
  while read -r n t c r <&3; do
    [[ -z "$n" ]] && continue
    d=$(remoto_datos "$n" "$t")
    if rclone_ copyto /respaldo/trabajo/prueba.txt "$d/_prueba/prueba.txt" && [[ "$(rclone_ cat "$d/_prueba/prueba.txt" | tr -d '\r')" == "$texto" ]] \
       && rclone_ purge "$d/_prueba" --drive-use-trash=false; then ok "$n: sube, lee y borra"; else aviso "$n: fallo la prueba"; fi
  done 3< "$DESTINOS"
  rm -f "$RESP/trabajo/prueba.txt"

  paso 'Respaldo semanal'
  if command -v systemctl >/dev/null && [[ -d /etc/systemd/system ]]; then
    dir=$(pwd); usuario=$(id -un)
    sudo tee /etc/systemd/system/mediastack-respaldo.service >/dev/null <<EOF
[Unit]
Description=Respaldo del servidor de medios (respaldo.sh)
After=docker.service network-online.target
Wants=network-online.target
[Service]
Type=oneshot
User=$usuario
WorkingDirectory=$dir
ExecStart=$dir/respaldo.sh
EOF
    sudo tee /etc/systemd/system/mediastack-respaldo.timer >/dev/null <<EOF
[Unit]
Description=Respaldo semanal del servidor de medios
[Timer]
OnCalendar=$CUANDO
Persistent=true
[Install]
WantedBy=timers.target
EOF
    sudo systemctl daemon-reload && sudo systemctl enable --now mediastack-respaldo.timer >/dev/null
    ok "timer mediastack-respaldo ($CUANDO). Estado: systemctl list-timers mediastack-respaldo"
  else
    aviso "Sin systemd: agrega a tu crontab (crontab -e):  30 4 * * 0  $(pwd)/respaldo.sh >> $RESP/respaldo.log 2>&1"
  fi
  si_no 'Correr un respaldo ahora?' && exec "$0"
  exit 0
fi

# ===================== armar y subir =====================
fecha=$(date +%F)
trabajo="$RESP/trabajo/$fecha"
estado="$RESP/estado.json"
inicio=$(date -Is)
rm -rf "$trabajo"; mkdir -p "$trabajo"
paso "Armando el respaldo ($ALCANCE) en $trabajo"
config_py armar "/apps/respaldo/trabajo/$fecha" "$ALCANCE" | tee "$RESP/ultimo.log"

# Seerr: la base es SQLite con WAL; se detiene unos segundos para que la copia sea coherente
if docker compose ps --status running --services 2>/dev/null | grep -qx seerr; then
  docker compose stop -t 30 seerr >/dev/null
  mkdir -p "$trabajo/seerr"; cp -a "$CONFIG/seerr/db" "$CONFIG/seerr/settings.json" "$trabajo/seerr/" || true
  docker compose start seerr >/dev/null
  [[ -f "$trabajo/seerr/db/db.sqlite3" ]] && ok 'Seerr' || aviso 'Seerr: no se copio la base'
fi
mkdir -p "$trabajo/instalacion"; cp .env "$trabajo/instalacion/env"; cp -a "$CONFIG/secretos" "$trabajo/instalacion/" 2>/dev/null || true
ok '.env y secretos/'
fallas=$(grep -c ' FALLA ' "$RESP/ultimo.log" || true)

if [[ $MODO == armar ]]; then echo "Quedo armado en $trabajo"; exit 0; fi
[[ -s "$DESTINOS" ]] || falla 'No hay destinos: ./respaldo.sh --configurar'
paso 'Subiendo'
res=()
while read -r n t c r <&3; do
  [[ -z "$n" ]] && continue
  d=$(remoto_datos "$n" "$t")
  leeme "$t" > "$RESP/trabajo/LEEME.txt"
  det=''
  if rclone_ sync "/respaldo/trabajo/$fecha" "$d/$fecha" --retries 5 --drive-use-trash=false --stats=0 \
     && { if [[ $t == carpeta-sin-cifrar ]]; then rclone_ check "/respaldo/trabajo/$fecha" "$d/$fecha" --one-way; else rclone_ cryptcheck "/respaldo/trabajo/$fecha" "$d/$fecha" --one-way; fi; } \
     && rclone_ copyto /respaldo/trabajo/LEEME.txt "$(remoto_base "$n" "$t" "$r")/LEEME.txt" --drive-use-trash=false; then
    viejas=$(rclone_ lsf --dirs-only "$d" | tr -d '\r/' | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' | sort -r | tail -n +"$((c + 1))" || true)
    for v in $viejas; do rclone_ purge "$d/$v" --drive-use-trash=false; done
    det="$fecha verificado$( [[ $t != carpeta-sin-cifrar ]] && echo ', cifrado')"
    if [[ $ALCANCE == todo ]]; then
      rclone_ sync "/datos/${CARPETA_PELICULAS:-Movies}" "$d/biblioteca/peliculas" --transfers 2 --stats=0 \
        && rclone_ sync "/datos/${CARPETA_SERIES:-Shows}" "$d/biblioteca/series" --transfers 2 --stats=0 && det+=', biblioteca al dia' || det+=', BIBLIOTECA CON FALLA'
    fi
    ok "$n: $det"; res+=("{\"Nombre\":\"$n\",\"Tipo\":\"$t\",\"Ok\":true,\"Detalle\":\"$det\"}")
  else
    aviso "$n: fallo"; fallas=$((fallas + 1)); res+=("{\"Nombre\":\"$n\",\"Tipo\":\"$t\",\"Ok\":false,\"Detalle\":\"fallo la subida o la verificacion\"}")
  fi
done 3< "$DESTINOS"

tam=$(du -sm "$trabajo" | cut -f1)
okj=$([[ $fallas == 0 ]] && echo true || echo false)
printf '{"enCurso":false,"ultimo":{"inicio":"%s","fin":"%s","fecha":"%s","ok":%s,"alcance":"%s","tamanoMB":%s,"destinos":[%s]}}\n' \
  "$inicio" "$(date -Is)" "$fecha" "$okj" "$ALCANCE" "$tam" "$(IFS=,; echo "${res[*]}")" > "$estado"
rm -rf "$trabajo" "$RESP/trabajo/LEEME.txt"
echo "Respaldo $fecha: $fallas con falla, ${tam} MB"
[[ $fallas == 0 ]]
