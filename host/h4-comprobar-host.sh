#!/usr/bin/env bash
# HOST · paso 5 · SOLO LECTURA: no crea ni modifica nada.
# Comprueba todo lo que necesita h5-crear-vm.sh antes de crear la VM.
set -uo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
source "$KIT_RAIZ/lib/artefactos.sh"
exigir_host
cargar_config
V=$LAB_CONN
VM=$LAB_VM
ROOT=$LAB_RAIZ
BASE=$LAB_BASE_IMG
IMG_DIR=$(dirname "$BASE")

ui_titulo "SmartRiberIA · laboratorio personal $VM" "Comprobación del HOST (solo lectura) · $(hostname) · $(date '+%F %T')"

ui_seccion '0. Configuración del laboratorio (lab.env)'
ui_dato 'Fichero' "$LAB_ENV"
ui_dato 'ID / VM' "$LAB_ID / $LAB_VM"
ui_dato 'Mesa' "$LAB_MESA"
ui_dato 'nat0 (Internet)' "red $LAB_RED_NAT, DHCP · MAC $LAB_MAC_NAT"
ui_dato 'lan0 (IP fija)' "red $LAB_RED_AISLADA, $LAB_IP/24 · MAC $LAB_MAC_LAN"

ui_seccion '1. Identidad y permisos'
info "Host $(hostname) · usuario $(whoami) · kit $LAB_VERSION_KIT"
ok 'Se ejecuta en el HOST, sin sudo'
GRUPOS=" $(id -nG) "
if [[ $GRUPOS == *" libvirt "* ]]; then ok 'Pertenece al grupo libvirt'; else ko 'No pertenece al grupo libvirt'; fi
if [[ $GRUPOS == *" kvm "* ]]; then ok 'Pertenece al grupo kvm'; else ko 'No pertenece al grupo kvm'; fi

ui_seccion '2. Herramientas'
for c in virsh virt-install qemu-img xorrisofs python3 setfacl getfacl sha512sum ping; do
  comprobar "Comando $c" command -v "$c"
done
comprobar 'Usuario libvirt-qemu (destino de la ACL)' getent passwd libvirt-qemu
comprobar 'Clave pública ~/.ssh/id_ed25519.pub (H01)' test -s "$HOME/.ssh/id_ed25519.pub"

ui_seccion '3. Recursos'
AVAIL=$(awk '/MemAvailable/{printf "%d", $2/1024/1024}' /proc/meminfo)
if (( AVAIL >= 18 )); then ok "RAM disponible ${AVAIL} GiB (mínimo 18)"; else ko "RAM disponible ${AVAIL} GiB (mínimo 18)"; fi
FREE=$(df --output=avail -k "$HOME" | tail -1 | awk '{printf "%d", $1/1024/1024}')
if (( FREE >= 100 )); then ok "Disco libre en HOME ${FREE} GiB (mínimo 100)"; else ko "Disco libre en HOME ${FREE} GiB (mínimo 100)"; fi
info "CPU lógicas del host: $(nproc)"

ui_seccion '4. libvirt'
if virsh -c "$V" list --all >/dev/null 2>&1; then ok 'Acceso a qemu:///system'; else ko 'Sin acceso a qemu:///system'; fi
info 'VMs en qemu:///system:'
virsh -c "$V" list --all 2>&1 | atenuar
info 'VMs en qemu:///session (pueden consumir RAM):'
virsh -c qemu:///session list --all 2>&1 | atenuar
NETINFO=$(virsh -c "$V" net-info default 2>/dev/null || true)
NETXML=$(virsh -c "$V" net-dumpxml default 2>/dev/null || true)
if [[ $NETINFO =~ Active:[[:space:]]+yes ]]; then ok 'Red default activa'; else ko 'Red default no existe o no está activa (prueba: virsh -c qemu:///system net-start default; si falla, avisa al profesor)'; fi
if [[ $NETXML == *"mode='nat'"* ]]; then ok 'Red default en modo NAT'; else ko 'Red default sin NAT'; fi
if [[ $NETXML == *'<dhcp>'* ]]; then ok 'Red default con DHCP'; else ko 'Red default sin DHCP'; fi
info 'Direccionamiento de default:'
grep -E '<ip |<range' <<<"$NETXML" | sed 's/^ *//' | atenuar
info 'Concesiones DHCP actuales en default:'
virsh -c "$V" net-dhcp-leases default 2>&1 | atenuar
AINFO=$(virsh -c "$V" net-info "$LAB_RED_AISLADA" 2>/dev/null || true)
ADUMP=$(virsh -c "$V" net-dumpxml "$LAB_RED_AISLADA" 2>/dev/null || true)
if [[ $AINFO =~ Active:[[:space:]]+yes && $ADUMP != *'<forward'* ]]; then
  ok "Red aislada $LAB_RED_AISLADA activa y sin forward"
else
  ko "Red aislada $LAB_RED_AISLADA no creada o no activa (ejecuta host/h2-red-aislada.sh)"
fi
if ping -c1 -W1 "$LAB_IP" >/dev/null 2>&1; then
  if virsh -c "$V" dominfo "$VM" >/dev/null 2>&1; then info "$LAB_IP responde (puede ser la propia $VM)"; else ko "$LAB_IP ya responde a ping: la usa otra máquina"; fi
else
  ok "$LAB_IP libre (no responde a ping)"
fi
if virsh -c "$V" dominfo "$VM" >/dev/null 2>&1; then aviso "Ya existe la VM $VM: h5 no la recrea (para empezar de cero: host/h8-borrar-vm.sh)"; else ok "La VM $VM aún no existe"; fi
if [[ -e $ROOT/$VM && ! -f $ROOT/$VM/identidad ]] && ! virsh -c "$V" dominfo "$VM" >/dev/null 2>&1; then ko "Hay una carpeta $ROOT/$VM sin VM (restos de una creación fallida): bórrala con host/h8-borrar-vm.sh"
elif [[ ! -e $ROOT/$VM ]]; then ok "Carpeta $ROOT/$VM libre"; fi
info "Permisos de HOME: $(stat -c '%A %U' "$HOME")"

ui_seccion '5. Imagen base (H01)'
comprobar "Imagen $(basename "$BASE") en $IMG_DIR" test -f "$BASE"
comprobar 'SHA512SUMS junto a la imagen' test -f "$IMG_DIR/SHA512SUMS"
[[ -f $BASE ]] || info 'La imagen se descarga y verifica en el Hito 01 (H01). Sin ella no se puede crear la VM.'

ui_seccion "6. Artefactos RKE2 $RKE2_VER (SHA-256 fijadas)"
for f in "${RKE2_FICHEROS[@]}"; do
  case $(rke2_estado "$RKE2_ART" "$f") in
    ok) ok "Artefacto $f" ;;
    instalador-alternativo) aviso "Artefacto $f de otra fuente válida (H02/get.rke2.io): se acepta" ;;
    falta) ko "Falta $f (ejecuta host/h3-artefactos.sh)" ;;
    *) ko "$f no cuadra con la suma fijada (ejecuta host/h3-artefactos.sh)" ;;
  esac
done

ui_fin 'HOST LISTO para crear el laboratorio (host/h5-crear-vm.sh).' 'Corrige los KO antes de crear la VM: cada línea dice qué script ejecutar.'
