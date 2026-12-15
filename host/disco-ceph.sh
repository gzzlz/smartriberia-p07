#!/usr/bin/env bash
# Hito 05, paso 2 (HOST de cada alumno, por turnos): añade el segundo disco a SU VM de forma ordenada.
# Uso: bash host/disco-ceph.sh <grupo> <puesto>
# Hace lo mismo que virt-manager, sin ratón ni errores de selección:
#   qcow2 NUEVO de 100 GiB (sin preasignación) → apagado ordenado → disco virtio con serial ceph-gN-<puesto> → arranque
#   → espera a la VM → envía el repositorio → ejecuta vm/disco-ceph.sh dentro (identificación sin borrar).
# Nunca: destroy, reutilizar un qcow2 existente, tocar otra VM, mkfs/wipefs/dd.
# Si el disco ya está conectado, no repite nada: solo vuelve a comprobarlo.
set -euo pipefail
export LC_ALL=C
GRUPO_ARG="${1:-}"; PUESTO="${2:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
[[ "$GRUPO_ARG" =~ ^[123]$ && -n "$PUESTO" ]] || { echo "Uso: bash host/disco-ceph.sh <1|2|3> <cp1|cp2|cp3|w1|w2|w3>"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"; source "$REPO/lib/puesto.sh"
V=(virsh -c qemu:///system)
DISCO="$SR_HOME/vms/${NOMBRE}-ceph.qcow2"
SERIAL="ceph-g${GRUPO}-${PUESTO}"
DEST="$USUARIO_VM@$MGMT_VM_IP"
SSHO=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)
mkdir -p "$SR_HOME/evidencias"; EVID="$SR_HOME/evidencias/h05_disco_${NOMBRE}_$(date +%Y%m%d_%H%M%S).txt"
[[ -t 1 ]] && export FORCE_COLOR=1
estado() { "${V[@]}" domstate "$NOMBRE" 2>/dev/null | head -1 || echo "?"; }
conectado() { "${V[@]}" domblklist "$NOMBRE" --details 2>/dev/null | awk -v f="$DISCO" '$4==f' | grep -q .; }

main() {
source "$REPO/lib/ui.sh"
titulo "SmartRiberIA · Hito 05 · segundo disco de $NOMBRE" "Host: $(hostname) · $(date '+%F %T %Z')"
seccion "1. Comprobaciones"
[[ -n "$X" ]] && ok "Puesto $PUESTO del grupo $GRUPO" || { ko "Puesto desconocido: $PUESTO"; parar_si_ko; }
command -v virsh >/dev/null && command -v qemu-img >/dev/null && ok "virsh y qemu-img disponibles" || ko "Faltan virsh o qemu-img"
parar_si_ko
"${V[@]}" dominfo "$NOMBRE" >/dev/null 2>&1 && ok "La VM $NOMBRE existe en ESTE PC" || { ko "$NOMBRE no existe en este PC" "Cada alumno añade el disco a SU VM, desde SU PC"; parar_si_ko; }
dato "Estado" "$(estado)"
bloque "Discos actuales (virsh domblklist)" <<<"$("${V[@]}" domblklist "$NOMBRE" --details 2>&1)"
local YA=0
if conectado; then YA=1; ok "El disco $DISCO ya está conectado: no se repite nada, solo se comprueba"
else
  [[ ! -e "$DISCO" ]] && ok "No existe aún $DISCO (se creará nuevo)" || ko "Ya existe $DISCO pero NO está conectado" "No se reutiliza un archivo de disco: avisa al profesor"
  "${V[@]}" domblklist "$NOMBRE" | awk '{print $1}' | grep -qx "$CEPH_TARGET" && ko "La VM ya tiene un dispositivo $CEPH_TARGET" "Revisadlo con el profesor antes de seguir" || ok "El dispositivo $CEPH_TARGET está libre en la VM"
  local libre; libre=$(( $(df -Pk "$SR_HOME/vms" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
  if (( libre < CEPH_LIBRE_MIN_GB )); then ko "Solo quedan ${libre} GiB libres en $SR_HOME/vms (mínimo ${CEPH_LIBRE_MIN_GB})" "El profesor revisa el espacio físico antes de seguir"
  elif (( libre < CEPH_DISCO_GB )); then aviso "Quedan ${libre} GiB libres: menos que la capacidad virtual del disco (${CEPH_DISCO_GB} GiB)" "El qcow2 crece al usarse: el profesor debe aprobarlo"
  else ok "Espacio libre en el host: ${libre} GiB"; fi
  [[ "$(estado)" == running ]] && ok "$NOMBRE está encendida (se apagará de forma ordenada)" || ko "$NOMBRE no está encendida ($(estado))" "Arráncala y espera a que cp1 la vea Ready"
fi
parar_si_ko

if (( YA == 0 )); then
  seccion "2. Confirmación"
  info "Solo con luz verde de cp1 (bash ~/repo/vm/h05.sh $GRUPO turno $PUESTO dio 0 KO). Un nodo cada vez."
  [[ "$PUESTO" == cp* ]] && info "Es un servidor: los otros dos servidores DEBEN estar Ready (quórum de etcd). Nunca dos servidores apagados a la vez."
  local r; read -r -p "  Escribe el nombre de TU VM para continuar ($NOMBRE): " r
  [[ "$r" == "$NOMBRE" ]] && ok "Confirmado" || { ko "No coincide ('$r'): no se toca nada"; parar_si_ko; }

  seccion "3. Disco nuevo"
  qemu-img create -q -f qcow2 -o preallocation=off "$DISCO" "${CEPH_DISCO_GB}G" && ok "Creado $DISCO (qcow2, ${CEPH_DISCO_GB} GiB virtuales, sin preasignar)" || { ko "qemu-img create falló"; parar_si_ko; }

  seccion "4. Apagado ordenado"
  local t0; t0="$(date -u +%FT%TZ)"
  "${V[@]}" shutdown "$NOMBRE" >/dev/null && ok "$t0 · orden de apagado enviada (virsh shutdown)" || { ko "virsh shutdown falló"; parar_si_ko; }
  local lim=$(( $(date +%s) + 240 ))
  until [[ "$(estado)" == "shut off" ]] || (( $(date +%s) >= lim )); do sleep 2; done
  [[ "$(estado)" == "shut off" ]] && ok "$(date -u +%FT%TZ) · $NOMBRE apagada" || { ko "$NOMBRE no se apagó en 4 min" "Avisa al profesor. NO uses destroy. El disco creado no está conectado: no pasa nada"; parar_si_ko; }

  seccion "5. Conectar el disco (bus virtio, serial $SERIAL)"
  if "${V[@]}" attach-disk "$NOMBRE" "$DISCO" "$CEPH_TARGET" --driver qemu --subdriver qcow2 --targetbus virtio --serial "$SERIAL" --config >/dev/null; then
    ok "Disco conectado de forma persistente como $CEPH_TARGET"
  else ko "virsh attach-disk falló" "La VM está apagada: arráncala (virsh start $NOMBRE) y avisa"; fi
  conectado && ok "Aparece en la definición de la VM" || ko "No aparece en virsh domblklist"

  seccion "6. Arranque"
  "${V[@]}" start "$NOMBRE" >/dev/null && ok "$(date -u +%FT%TZ) · arranque enviado" || { ko "virsh start falló" "Avisa a cp1 y al profesor"; parar_si_ko; }
fi

seccion "7. Esperar a la VM y comprobar el disco por dentro"
local lim=$(( $(date +%s) + 300 ))
until ssh "${SSHO[@]}" "$DEST" true 2>/dev/null || (( $(date +%s) >= lim )); do sleep 3; done
if ssh "${SSHO[@]}" "$DEST" true 2>/dev/null; then ok "$NOMBRE responde por SSH"
else ko "$NOMBRE no responde por SSH en 5 min" "virsh console / virt-manager para ver qué pasa; avisa a cp1"; parar_si_ko; fi
local VER; VER="$(git -C "$REPO" describe --tags --always --dirty 2>/dev/null || echo sin-git)"
tar -C "$REPO" --exclude=.git -czf - . | ssh "${SSHO[@]}" "$DEST" "rm -rf ~/repo && mkdir -p ~/repo && tar -xzf - -C ~/repo && echo '$VER' > ~/repo/.version" \
  && ok "Repositorio $VER enviado a la VM" || ko "No se pudo enviar el repositorio"
ssh -t "${SSHO[@]}" "$DEST" "bash ~/repo/vm/disco-ceph.sh $GRUPO $PUESTO '$DISCO'" && ok "Identificación dentro de la VM sin KO" || ko "La identificación dentro de la VM tiene KO" "Lee el KO de arriba y avisa al profesor: no se borra nada"
resumen && info "Avisa a cp1: comprobará que $NOMBRE vuelve a Ready antes de dar turno al siguiente"
}
set +e
main 2>&1 | tee "$EVID.raw"; RC=${PIPESTATUS[0]}
sed 's/\x1b\[[0-9;]*m//g' "$EVID.raw" > "$EVID" && rm -f "$EVID.raw"
echo "  • Evidencia guardada en: $EVID"
exit "$RC"
