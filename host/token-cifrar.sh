#!/usr/bin/env bash
# Hito 03 (P07): cifra el token del grupo para repartirlo SIN enseñarlo. Solo el piloto (cp1).
# Uso: host/token-cifrar.sh <grupo 1|2|3>
# Resultado: ~/smartriberia/token-gN.enc (AES-256, clave derivada con PBKDF2). El .enc se puede
# enviar por Teams; la CONTRASEÑA que muestra este script se dice en voz alta, nunca por chat.
set -euo pipefail
export LC_ALL=C
G="${1:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
source "$REPO/lib/ui.sh"
[[ "$G" =~ ^[123]$ ]] || { ko "Uso: host/token-cifrar.sh <1|2|3>"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${G}.env"
F="$SR_HOME/token-g${G}.secreto"; E="$SR_HOME/token-g${G}.enc"

titulo "SmartRiberIA · Cifrar el token de G$G para repartirlo" "Host: $(hostname) · $(date '+%F %T')"
seccion "1. Token de origen"
comprobar "Existe $F" "Se crea con host/crear-token.sh $G" test -s "$F"
comprobar "Formato: 64 caracteres hexadecimales" "Fichero dañado" grep -qxE '[0-9a-f]{64}' "$F"
parar_si_ko
HUELLA="$(sha256sum "$F" | cut -c1-12)"
if [[ -n "$TOKEN_HUELLA" && "$HUELLA" != "$TOKEN_HUELLA" ]]; then
  ko "La huella $HUELLA no coincide con TOKEN_HUELLA=$TOKEN_HUELLA de grupos/g$G.env" "¿Es el token del grupo correcto?"; parar_si_ko
fi
ok "Huella $HUELLA"

seccion "2. Cifrado"
CLAVE=""
while (( ${#CLAVE} < 12 )); do CLAVE="$(openssl rand -base64 30 | tr -dc 'a-km-np-zA-HJ-NP-Z2-9')"; done
CLAVE="${CLAVE:0:12}"; MOSTRAR="${CLAVE:0:4}-${CLAVE:4:4}-${CLAVE:8:4}"
( umask 077; SR_PASS="$CLAVE" openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass env:SR_PASS -in "$F" -out "$E" )
ok "Fichero cifrado: $E"
PRUEBA="$(SR_PASS="$CLAVE" openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:SR_PASS -in "$E" | sha256sum | cut -c1-12)"
if [[ "$PRUEBA" == "$HUELLA" ]]; then ok "Prueba de descifrado: la huella coincide"; else ko "Prueba de descifrado fallida"; fi
resumen || exit 1
printf '\n  %sContraseña de descifrado (díctala en voz alta; no la escribas en ningún chat):%s\n\n      %s%s%s\n\n' "$C_Y" "$C_0" "$C_N" "$MOSTRAR" "$C_0"
info "Los guiones y las mayúsculas/minúsculas se escriben tal cual; el script de importación ignora los guiones."
info "El fichero .enc se puede enviar por Teams: sin la contraseña no sirve de nada. No se vuelve a mostrar esta contraseña."
