#!/usr/bin/env bash
# Hito 04, paso 2 (solo el HOST de cp1): toma el kit, lo revisa contra el enunciado y lo deja en la VM cp1 (~/h04).
# Uso: bash host/kit-h04.sh <grupo>                      → kit PROPIO del repositorio (kits/h04/), el que usa G1
#      bash host/kit-h04.sh <grupo> <Kit.zip del profesor> → kit del profesor, si lo facilita
# No necesita 'unzip' (usa python3). Copia en el host: ~/smartriberia/h04-kit/
set -euo pipefail
export LC_ALL=C
GRUPO_ARG="${1:-}"; ZIP="${2:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
source "$REPO/lib/ui.sh"
[[ "$GRUPO_ARG" =~ ^[123]$ ]] || { ko "Uso: bash host/kit-h04.sh <1|2|3> [ruta del .zip del kit del profesor]"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"; PUESTO="$H04_CLIENTE"; source "$REPO/lib/puesto.sh"
DEST="$USUARIO_VM@$MGMT_VM_IP"
SSHO=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)
LOCAL="$SR_HOME/h04-kit"

titulo "SmartRiberIA · Hito 04 · kit → $NOMBRE" "Host: $(hostname) · $(date '+%F %T')"
seccion "1. El kit"
mkdir -p "$LOCAL"
if [[ -z "$ZIP" ]]; then
  info "Kit PROPIO del grupo (kits/h04/ del repositorio): equivalente al del enunciado; el profesor no facilitó el suyo"
  for f in h04-web.yaml h04-cliente.yaml; do
    [[ -s "$REPO/kits/h04/$f" ]] && cp -f "$REPO/kits/h04/$f" "$LOCAL/$f" && ok "Kit propio: $f" || ko "Falta kits/h04/$f en el repositorio" "¿Repositorio en p07-h04.2 o posterior?"
  done
  parar_si_ko
else
  [[ -s "$ZIP" ]] && ok "Existe $ZIP" || { ko "No existe $ZIP" "Descárgalo de Teams y pasa su ruta (p. ej. ~/Descargas/SmartRiberIA_P07_Hito04_Kit.zip)"; parar_si_ko; }
  LISTA="$(python3 -c 'import sys,zipfile; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ZIP" 2>/dev/null || true)"
  [[ -n "$LISTA" ]] && ok "ZIP legible ($(wc -l <<<"$LISTA") entradas)" || { ko "El fichero no es un ZIP válido"; parar_si_ko; }
  for f in h04-web.yaml h04-cliente.yaml; do
    c="$(grep -cE "(^|/)$f\$" <<<"$LISTA" || true)"
    [[ "$c" == 1 ]] && ok "Contiene $f" || ko "El ZIP contiene $c copias de $f (se esperaba 1)"
  done
  parar_si_ko
  mkdir -p "$LOCAL"
  python3 - "$ZIP" "$LOCAL" <<'PY'
import sys, zipfile, os
z = zipfile.ZipFile(sys.argv[1])
for n in z.namelist():
    b = os.path.basename(n)
    if b in ("h04-web.yaml", "h04-cliente.yaml"):
        open(os.path.join(sys.argv[2], b), "wb").write(z.read(n))
PY
  ok "Extraído en $LOCAL"
fi
bloque "SHA-256 del kit (anótalo: identifica la versión del kit usada)" <<<"$(cd "$LOCAL" && sha256sum h04-web.yaml h04-cliente.yaml)"

seccion "2. Revisión del contenido contra el enunciado"
if python3 -c 'import yaml' 2>/dev/null; then
  while IFS=$'\t' read -r e m x; do
    case "$e" in OK) ok "$m" ;; KO) ko "$m" "El kit no coincide con el enunciado: avisa al profesor antes de aplicarlo" ;; AVISO) aviso "$m" ;; INFO) info "$m" ;; IMG) info "Imagen ($x): $m" ;; esac
  done < <(python3 "$REPO/lib/h04.py" kit "$LOCAL/h04-web.yaml" "$LOCAL/h04-cliente.yaml" "$H04_NS" "$H04_ETIQUETA")
else
  info "Este PC no tiene python3-yaml: el kit se revisa en la VM con 'h04.sh $GRUPO previo'"
fi
parar_si_ko

seccion "3. Envío a $NOMBRE (~/$H04_KIT_DIR)"
comprobar "SSH sin contraseña a $DEST" "¿VM apagada? Prueba: ssh $DEST" ssh "${SSHO[@]}" "$DEST" true
comprobar "La VM es $NOMBRE" "Estás conectando a otra VM" bash -c "[[ \$(ssh ${SSHO[*]} $DEST hostname) == '$NOMBRE' ]]"
parar_si_ko
ssh "${SSHO[@]}" "$DEST" "mkdir -p ~/$H04_KIT_DIR"
scp -q "${SSHO[@]}" "$LOCAL/h04-web.yaml" "$LOCAL/h04-cliente.yaml" "$DEST:$H04_KIT_DIR/" && ok "Copiados h04-web.yaml y h04-cliente.yaml" || ko "Copia por scp"
comprobar "SHA-256 idéntico en la VM" "Copia corrupta: repite" bash -c "[[ \"\$(ssh ${SSHO[*]} $DEST 'cd ~/$H04_KIT_DIR && sha256sum h04-web.yaml h04-cliente.yaml')\" == \"\$(cd '$LOCAL' && sha256sum h04-web.yaml h04-cliente.yaml)\" ]]"
resumen && info "Siguiente (VM cp1): bash ~/repo/vm/h04.sh $GRUPO previo"
