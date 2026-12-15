#!/usr/bin/env bash
# Hito 05, paso 6 (solo el HOST de cp1): extrae el kit del profesor, lo revisa y lo deja en la VM cp1 (~/h05).
# Uso: bash host/kit-h05.sh <grupo> <SmartRiberIA_P07_Hito05_Kit.zip>
# No necesita 'unzip' (usa python3). Copia en el host: ~/smartriberia/h05-kit/
set -euo pipefail
export LC_ALL=C
GRUPO_ARG="${1:-}"; ZIP="${2:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
source "$REPO/lib/ui.sh"
[[ "$GRUPO_ARG" =~ ^[123]$ && -n "$ZIP" ]] || { ko "Uso: bash host/kit-h05.sh <1|2|3> <ruta del .zip del kit>"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"; PUESTO=cp1; source "$REPO/lib/puesto.sh"
DEST="$USUARIO_VM@$MGMT_VM_IP"
SSHO=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)
LOCAL="$SR_HOME/h05-kit"

titulo "SmartRiberIA · Hito 05 · kit → $NOMBRE" "Host: $(hostname) · $(date '+%F %T')"
seccion "1. El kit"
[[ -s "$ZIP" ]] && ok "Existe $ZIP" || { ko "No existe $ZIP" "Descárgalo de Teams y pasa su ruta (p. ej. ~/Descargas/SmartRiberIA_P07_Hito05_Kit.zip)"; parar_si_ko; }
LISTA="$(python3 -c 'import sys,zipfile; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ZIP" 2>/dev/null || true)"
[[ -n "$LISTA" ]] && ok "ZIP legible ($(wc -l <<<"$LISTA") entradas)" || { ko "El fichero no es un ZIP válido"; parar_si_ko; }
for f in h05-pvc.yaml h05-pod.yaml; do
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
    if b in ("h05-pvc.yaml", "h05-pod.yaml"):
        open(os.path.join(sys.argv[2], b), "wb").write(z.read(n))
PY
ok "Extraído en $LOCAL"
bloque "SHA-256 del kit (anótalo: identifica la versión del kit usada)" <<<"$(cd "$LOCAL" && sha256sum h05-pvc.yaml h05-pod.yaml)"

seccion "2. Revisión del contenido contra el enunciado"
if python3 -c 'import yaml' 2>/dev/null; then
  while IFS=$'\t' read -r e m x; do
    case "$e" in OK) ok "$m" ;; KO) ko "$m" "El kit no coincide con el enunciado: avisa al profesor antes de aplicarlo" ;; AVISO) aviso "$m" ;; INFO) info "$m" ;; IMG) info "Imagen: $m" ;; esac
  done < <(python3 "$REPO/lib/h05.py" kit "$LOCAL/h05-pvc.yaml" "$LOCAL/h05-pod.yaml" "$H05_NS" "$CEPH_SC")
else
  info "Este PC no tiene python3-yaml: el kit se revisa en la VM con 'h05.sh $GRUPO escribir'"
fi
parar_si_ko

seccion "3. Envío a $NOMBRE (~/$H05_KIT_DIR)"
comprobar "SSH sin contraseña a $DEST" "¿VM apagada? Prueba: ssh $DEST" ssh "${SSHO[@]}" "$DEST" true
comprobar "La VM es $NOMBRE" "Estás conectando a otra VM" bash -c "[[ \$(ssh ${SSHO[*]} $DEST hostname) == '$NOMBRE' ]]"
parar_si_ko
ssh "${SSHO[@]}" "$DEST" "mkdir -p ~/$H05_KIT_DIR"
scp -q "${SSHO[@]}" "$LOCAL/h05-pvc.yaml" "$LOCAL/h05-pod.yaml" "$DEST:$H05_KIT_DIR/" && ok "Copiados h05-pvc.yaml y h05-pod.yaml" || ko "Copia por scp"
comprobar "SHA-256 idéntico en la VM" "Copia corrupta: repite" bash -c "[[ \"\$(ssh ${SSHO[*]} $DEST 'cd ~/$H05_KIT_DIR && sha256sum h05-pvc.yaml h05-pod.yaml')\" == \"\$(cd '$LOCAL' && sha256sum h05-pvc.yaml h05-pod.yaml)\" ]]"
resumen && info "Siguiente (VM cp1): bash ~/repo/vm/h05.sh $GRUPO escribir"
