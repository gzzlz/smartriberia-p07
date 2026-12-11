#!/usr/bin/env bash
# Hito 03 (P07): descifra el token del grupo recibido y lo deja donde lo esperan los scripts.
# Uso: host/token-importar.sh <grupo 1|2|3> <fichero token-gN.enc>
# Resultado: ~/smartriberia/token-gN.secreto (600), solo si su huella coincide con TOKEN_HUELLA del grupo.
set -euo pipefail
export LC_ALL=C
G="${1:-}"; ENC="${2:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
source "$REPO/lib/ui.sh"
[[ "$G" =~ ^[123]$ && -n "$ENC" ]] || { ko "Uso: host/token-importar.sh <1|2|3> <ruta/token-gN.enc>"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${G}.env"
DEST="$SR_HOME/token-g${G}.secreto"

titulo "SmartRiberIA · Importar el token de G$G" "Host: $(hostname) · $(date '+%F %T')"
seccion "1. Comprobaciones"
comprobar "Existe el fichero cifrado $ENC" "Descárgalo de Teams y pasa su ruta completa" test -s "$ENC"
if [[ -z "$TOKEN_HUELLA" ]]; then ko "grupos/g$G.env no tiene TOKEN_HUELLA" "Usa la versión etiquetada del repositorio (git checkout p07-h03)"; fi
parar_si_ko

seccion "2. Descifrado"
if [[ -n "${SR_PASS:-}" ]]; then CLAVE="$SR_PASS"; else read -r -s -p "  Contraseña de descifrado (se oculta al escribir): " CLAVE </dev/tty; echo; fi
CLAVE="${CLAVE//-/}"; CLAVE="${CLAVE//[[:space:]]/}"
TMP="$(mktemp)"; trap 'rm -f "$TMP"' EXIT
if SR_PASS="$CLAVE" openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:SR_PASS -in "$ENC" -out "$TMP" 2>/dev/null; then ok "Fichero descifrado"
else ko "No se pudo descifrar" "Contraseña incorrecta o fichero dañado: pídela de nuevo a cp1 (distingue mayúsculas de minúsculas)"; fi
parar_si_ko
comprobar "Formato: 64 caracteres hexadecimales" "La contraseña era incorrecta o el fichero no es un token" grep -qxE '[0-9a-f]{64}' "$TMP"
HUELLA="$(sha256sum "$TMP" | cut -c1-12)"
if [[ "$HUELLA" == "$TOKEN_HUELLA" ]]; then ok "Huella $HUELLA = la esperada para G$G"; else ko "Huella $HUELLA (esperada $TOKEN_HUELLA)" "Es el token de otro grupo o está corrupto: NO se instala"; fi
parar_si_ko

seccion "3. Instalación local"
mkdir -p "$SR_HOME"
if [[ -s "$DEST" ]]; then
  if [[ "$(sha256sum "$DEST" | cut -c1-12)" == "$HUELLA" ]]; then ok "Ya tenías este mismo token: sin cambios"
  else ko "Ya existe $DEST con OTRA huella" "Renómbralo (mv) y repite; no se sobrescribe nada"; fi
else
  install -m 0600 "$TMP" "$DEST" && ok "Token guardado en $DEST (permisos 600)"
fi
comprobar "Permisos 600" "chmod 600 $DEST" bash -c "[[ \$(stat -c %a '$DEST') == 600 ]]"
comprobar "Fuera del repositorio" "No debe estar dentro de $REPO" bash -c "[[ '$DEST' != '$REPO'/* ]]"
resumen
