#!/usr/bin/env bash
# Hito 05, paso 3 (DENTRO de cada VM): identificar el segundo disco SIN borrar nada y registrar sus datos.
# Uso: bash ~/repo/vm/disco-ceph.sh <grupo> <puesto> [ruta del qcow2 en el HOST]
# Solo lee: lsblk, findmnt, blkid/wipefs en modo consulta. No hace mkfs, ni monta, ni borra firmas.
# Evidencia: ~/evidencias/h05/disco_<vm>_<fecha>.txt
set -euo pipefail
export LC_ALL=C PATH="$PATH:/usr/sbin:/sbin"
GRUPO_ARG="${1:-}"; PUESTO="${2:-}"; QCOW="${3:-(no indicado)}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
[[ "$GRUPO_ARG" =~ ^[123]$ && -n "$PUESTO" ]] || { echo "Uso: bash ~/repo/vm/disco-ceph.sh <1|2|3> <puesto> [qcow2]"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"; source "$REPO/lib/puesto.sh"
SERIAL="ceph-g${GRUPO}-${PUESTO}"
mkdir -p "$HOME/evidencias/h05"; EVID="$HOME/evidencias/h05/disco_${NOMBRE}_$(date +%Y%m%d_%H%M%S).txt"
[[ -t 1 ]] && export FORCE_COLOR=1

main() {
source "$REPO/lib/ui.sh"
titulo "SmartRiberIA · Hito 05 · disco de $NOMBRE (paso 3)" "$(date '+%F %T %Z') · solo lectura"
seccion "1. Es la VM correcta"
[[ "$(hostname)" == "$NOMBRE" ]] && ok "Hostname $NOMBRE" || { ko "Hostname $(hostname) (esperado $NOMBRE)" "Revisa grupo y puesto"; parar_si_ko; }
seccion "2. Discos de esta VM"
bloque "lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,MODEL,SERIAL" <<<"$(lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,MODEL,SERIAL)"
bloque "findmnt /" <<<"$(findmnt /)"
seccion "3. El segundo disco (serial $SERIAL)"
local DEV="" SIZE="" KER=""
while IFS=$'\t' read -r e m x; do
  case "$e" in
    OK) ok "$m" ;; KO) ko "$m" "Detente: avisa al profesor. No uses wipefs ni dd para hacerlo encajar" ;; AVISO) aviso "$m" ;; INFO) info "$m" ;;
    DATO) case "$m" in DEV) DEV="$x" ;; SIZE) SIZE="$x" ;; KERNEL) KER="$x" ;; esac ;;
  esac
done < <(bash "$REPO/lib/disco-secciones.sh" "$SERIAL" | python3 "$REPO/lib/h05.py" disco "$SERIAL" "$CEPH_DISCO_GB" auto)
if [[ -n "$DEV" ]]; then
  local f; f="$(sudo -n blkid -p -o value -s TYPE "$DEV" 2>/dev/null || true)"
  local w; w="$(sudo -n wipefs --no-act --noheadings "$DEV" 2>/dev/null || true)"   # --no-act: solo consulta
  if [[ -z "$f$w" ]]; then ok "blkid y wipefs (solo consulta) no encuentran ninguna firma"
  elif [[ "$f" == ceph* || "$w" == *ceph* ]]; then info "Firma de Ceph: el OSD ya se ha creado sobre este disco"
  else ko "Firmas encontradas en $DEV: ${f:-} ${w:-}" "Detente y avisa: no se borra nada para hacerlo encajar"; fi
fi
seccion "4. Requisitos de Ceph en este nodo"
dato "Kernel" "${KER:-$(uname -r)}"
[[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]] && ok "Reloj sincronizado" || ko "Reloj sin sincronizar" "Los MON de Ceph exigen la hora correcta: systemctl status systemd-timesyncd"
local h; for h in quay.io docker.io registry.k8s.io; do getent hosts "$h" >/dev/null && ok "DNS resuelve $h" || ko "DNS no resuelve $h" "Sin esto no se descargan las imágenes de Ceph"; done
info "lvm2 no es necesario: los OSD se crean sobre el disco entero (raw), sin cifrado ni disco de metadatos"
seccion "5. Registro para la entrega"
bloque "Nodo · archivo qcow2 · dispositivo real · tamaño" <<<"$NOMBRE · $QCOW · ${DEV:-?} (/dev/disk/by-id/virtio-$SERIAL) · ${SIZE:-?}"
resumen && info "Pasa este registro a cp1. Si hay KO: no sigas y avisa al profesor"
}
set +e
main 2>&1 | tee "$EVID.raw"; RC=${PIPESTATUS[0]}
sed 's/\x1b\[[0-9;]*m//g' "$EVID.raw" > "$EVID" && rm -f "$EVID.raw"
echo "  • Evidencia guardada en: $EVID"
exit "$RC"
