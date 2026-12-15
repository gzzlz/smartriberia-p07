#!/usr/bin/env bash
# Hito 05, pasos 4-5 (solo el HOST de cp1): descarga los manifiestos oficiales de Rook de la versión fijada,
# comprueba su SHA-256 contra rook/<versión>.sha256 (en el repositorio) y los deja en la VM cp1 (~/rook/<versión>).
# Uso: bash host/descargar-rook.sh <grupo>
set -euo pipefail
export LC_ALL=C
GRUPO_ARG="${1:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
source "$REPO/lib/ui.sh"
[[ "$GRUPO_ARG" =~ ^[123]$ ]] || { ko "Uso: bash host/descargar-rook.sh <1|2|3>"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"; PUESTO=cp1; source "$REPO/lib/puesto.sh"
SUMAS="$REPO/rook/${ROOK_VERSION}.sha256"
DIR="$SR_HOME/rook/$ROOK_VERSION"
DEST="$USUARIO_VM@$MGMT_VM_IP"
SSHO=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)

titulo "SmartRiberIA · Hito 05 · Rook $ROOK_VERSION → $NOMBRE" "Host: $(hostname) · $(date '+%F %T')"
seccion "1. Descarga y verificación"
[[ -s "$SUMAS" ]] && ok "Sumas fijadas en el repositorio: rook/${ROOK_VERSION}.sha256" || { ko "Falta $SUMAS"; parar_si_ko; }
mkdir -p "$DIR"
for f in $ROOK_FICHEROS; do
  if [[ -s "$DIR/$f" ]] && (cd "$DIR" && grep " $f\$" "$SUMAS" | sha256sum -c --quiet - 2>/dev/null); then ok "$f ya descargado y correcto"; continue; fi
  if curl -fsSL --retry 3 -o "$DIR/$f.tmp" "$ROOK_URL/$f"; then mv "$DIR/$f.tmp" "$DIR/$f"; else rm -f "$DIR/$f.tmp"; ko "No se pudo descargar $f" "¿Hay salida a Internet? $ROOK_URL/$f"; continue; fi
  (cd "$DIR" && grep " $f\$" "$SUMAS" | sha256sum -c --quiet - 2>/dev/null) && ok "$f descargado · SHA-256 correcto" || { ko "SHA-256 de $f NO coincide con el fijado" "No se usa: no es la versión revisada"; rm -f "$DIR/$f"; }
done
parar_si_ko
seccion "2. Envío a $NOMBRE (~/rook/$ROOK_VERSION)"
comprobar "SSH sin contraseña a $DEST" "¿VM apagada? Prueba: ssh $DEST" ssh "${SSHO[@]}" "$DEST" true
comprobar "La VM es $NOMBRE" "Estás conectando a otra VM" bash -c "[[ \$(ssh ${SSHO[*]} $DEST hostname) == '$NOMBRE' ]]"
parar_si_ko
tar -C "$DIR" -cf - . | ssh "${SSHO[@]}" "$DEST" "mkdir -p ~/rook/$ROOK_VERSION && tar -xf - -C ~/rook/$ROOK_VERSION" && ok "Copiados a la VM" || ko "Copia a la VM"
comprobar "SHA-256 correcto también en la VM" "Copia corrupta: repite" ssh "${SSHO[@]}" "$DEST" "cd ~/rook/$ROOK_VERSION && cat > /tmp/sumas-rook && sha256sum -c --quiet /tmp/sumas-rook" < "$SUMAS"
resumen && info "Siguiente (VM cp1): bash ~/repo/vm/h05.sh $GRUPO instalar"
