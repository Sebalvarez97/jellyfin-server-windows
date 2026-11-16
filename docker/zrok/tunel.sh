#!/usr/bin/env bash
# Tunel de zrok para una app (lo usa compose.yaml, perfil "zrok").
# Publica DESTINO en https://NOMBRE.shares.zrok.io sin abrir puertos en el router y lo relanza si se cae.
# Variables: ZROK2_ENABLE_TOKEN (solo la primera vez), NOMBRE (nombre reservado), DESTINO, ZROK_AUTH (opcional:
# argumentos extra de "zrok2 share public", por ejemplo --oauth-provider google --oauth-email-domain tu@gmail.com)
set -o errexit -o nounset -o pipefail

if [[ -z "${NOMBRE:-}" ]]; then
  echo "Sin nombre reservado para ${DESTINO}: no se publica (ZROK_NOMBRE_* vacio en .env)."
  exec sleep infinity
fi

# El entorno de zrok queda en $HOME/.zrok2 (volumen): el token solo hace falta la primera vez
if [[ ! -s "${HOME}/.zrok2/environment.json" ]]; then
  if [[ -z "${ZROK2_ENABLE_TOKEN:-}" ]]; then
    echo "Falta ZROK_TOKEN en .env para habilitar zrok la primera vez." >&2
    exec sleep infinity
  fi
  zrok2-enable
fi

espera=30
while true; do
  # Un corte brusco deja el share anterior registrado ocupando el nombre: se borra antes de crear el nuevo
  for token in $(zrok2 list shares --json --target "${DESTINO}" 2>/dev/null | grep -oE '"(shareToken|token)"[[:space:]]*:[[:space:]]*"[^"]+"' | sed -E 's/.*"([^"]+)"$/\1/'); do
    echo "borrando share anterior ${token}"
    zrok2 delete share "${token}" || true
  done
  echo "$(date -Iseconds) iniciando https://${NOMBRE}.shares.zrok.io -> ${DESTINO}"
  inicio=$(date +%s)
  # shellcheck disable=SC2086  # ZROK_AUTH son varios argumentos a proposito
  zrok2 share public "${DESTINO}" -n "public:${NOMBRE}" --headless ${ZROK_AUTH:-} || true
  # Si anduvo un buen rato se reintenta enseguida; si falla al toque, cada vez se espera mas (zrok pide backoff)
  if (( $(date +%s) - inicio >= 600 )); then espera=30; else espera=$(( espera * 2 > 900 ? 900 : espera * 2 )); fi
  echo "$(date -Iseconds) el tunel termino, reintento en ${espera} s"
  sleep "${espera}"
done
