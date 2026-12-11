#!/usr/bin/env bash
# Hito 03 (P07): deja TODO listo para incorporar tu VM al clúster. Se ejecuta en TU PC (host), sin sudo.
# Uso: host/listo-para-unirse.sh <grupo> <puesto cp2|cp3|w1|w2|w3>
# Comprueba la versión del repositorio, baja y verifica los artefactos de RKE2, comprueba el token
# (huella) y envía repositorio, artefactos y token a tu VM por la red de gestión.
set -uo pipefail
export LC_ALL=C
G="${1:-}"; P="${2:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
source "$REPO/lib/ui.sh"
[[ "$G" =~ ^[123]$ && -n "$P" ]] || { ko "Uso: host/listo-para-unirse.sh <1|2|3> <cp2|cp3|w1|w2|w3>"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${G}.env"; PUESTO="$P"; source "$REPO/lib/puesto.sh"

titulo "SmartRiberIA · Preparar tu PC para unir $NOMBRE" "Host: $(hostname) · $(date '+%F %T')"
seccion "1. Versión del repositorio"
[[ -n "$X" ]] && ok "Puesto $P ($NOMBRE, rol $ROL)" || ko "Puesto desconocido: $P"
VER="$(git -C "$REPO" describe --tags --exact-match 2>/dev/null || true)"
if [[ "$VER" == p07-h03* ]]; then ok "Repositorio en la etiqueta $VER"; else ko "El repositorio no está en una etiqueta p07-h03 (está en '${VER:-ninguna}')" "cd $REPO && git fetch --tags && git checkout p07-h03"; fi
if [[ -z "$(git -C "$REPO" status --porcelain 2>/dev/null)" ]]; then ok "Sin cambios locales en el repositorio"; else ko "Hay cambios locales en el repositorio" "Los scripts validados no se editan: git checkout -- ."; fi
if ! presente "$P"; then ko "$NOMBRE figura como AUSENTE en grupos/g$G.env" "Aún no participa en este hito"; fi
[[ "$ROL" == server-init ]] && ko "$P es el servidor que ya existe" "cp1 no se vuelve a instalar: este script es para los nodos nuevos"
parar_si_ko

seccion "2. Token del grupo"
T="$SR_HOME/token-g${G}.secreto"
if [[ ! -s "$T" ]]; then ko "No tienes $T" "Descarga token-g$G.enc de Teams y ejecuta: bash host/token-importar.sh $G <ruta>/token-g$G.enc"
elif [[ "$(sha256sum "$T" | cut -c1-12)" == "$TOKEN_HUELLA" ]]; then ok "Token con la huella esperada ($TOKEN_HUELLA)"
else ko "El token local no tiene la huella esperada ($TOKEN_HUELLA)" "Es de otro grupo o está corrupto: renómbralo y vuelve a importarlo"; fi
parar_si_ko

seccion "3. Artefactos de RKE2 (descarga ≈1,2 GB si faltan)"
if bash "$REPO/host/descargar-rke2.sh"; then ok "Artefactos descargados y verificados"; else ko "descargar-rke2.sh ha fallado" "Revisa la salida de arriba y repite"; fi
parar_si_ko

seccion "4. Envío a $NOMBRE"
if bash "$REPO/host/enviar-a-vm.sh" "$G" "$P"; then ok "Repositorio, artefactos y token enviados a $NOMBRE"; else ko "enviar-a-vm.sh ha fallado" "¿VM encendida? ¿SSH sin contraseña? Mira la salida de arriba"; fi

resumen && info "Siguiente (dentro de la VM): ${C_N}bash ~/repo/vm/preparar-nodo.sh $G $P${C_0}"
