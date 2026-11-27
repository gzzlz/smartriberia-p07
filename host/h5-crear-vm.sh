#!/usr/bin/env bash
# HOST · paso 6 · Crea la VM personal lab-aNN (sin sudo).
# Uso: bash host/h5-crear-vm.sh [imagen.qcow2]   (por defecto, la imagen de H01)
# Identidad (LAB_ID y LAB_MESA) desde ~/smartriberia-lab-system/lab.env (h1-configurar.sh).
#   - Dos NIC: nat0 en "default" (NAT, DHCP, solo Internet) y lan0 en la red aislada
#     "lab-aislada" con IP FIJA 192.168.210.(100 + mesa) (identidad del nodo y SSH).
#   - /etc/smartriberia-lab.env en la VM: los scripts v1 y v2 validan esa IP.
#   - ACL para libvirt-qemu en las carpetas padre (sin chmod o+x).
#   - Semilla cloud-init propia (seed.iso, volumen CIDATA) dentro de la carpeta del lab.
#   - Q35, osinfo debian13, vídeo virtio (sin vídeo se colgaba tras GRUB).
# Todas las comprobaciones (secciones 1 y 2) se hacen ANTES de crear nada. Si algo falla
# antes de definir la VM, se borra lo creado para poder repetir sin restos.
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
ui_trampa
exigir_host
cargar_config
BASE=${1:-$LAB_BASE_IMG}
[[ -e $BASE ]] || fallo "No existe la imagen base $BASE" 'Es la imagen Debian verificada en H01.'
BASE=$(realpath "$BASE")
V=$LAB_CONN
VM=$LAB_VM
ROOT=$LAB_RAIZ
DIR=$LAB_DIR

ui_titulo "SmartRiberIA · creación de $VM" "HOST $(hostname) · qemu:///system · $(date '+%F %T')"
ui_seccion 'Parámetros'
ui_dato 'VM' "$VM"
ui_dato 'Recursos' '4 vCPU (host-passthrough) · 16 GiB RAM · Q35 · vídeo virtio'
ui_dato 'Disco' "$DIR/disk.qcow2 (100 GiB, sin backing file)"
ui_dato 'Mesa' "$LAB_MESA"
ui_dato 'nat0 (Internet)' "red $LAB_RED_NAT (NAT, DHCP) · MAC $LAB_MAC_NAT"
ui_dato 'lan0 (IP fija)' "red $LAB_RED_AISLADA · $LAB_IP/24 · MAC $LAB_MAC_LAN"
ui_dato 'Imagen base' "$(basename "$BASE")"

ui_seccion '1. Comprobaciones del host'
for cmd in virsh virt-install qemu-img python3 xorrisofs setfacl; do
  exigir "Comando $cmd" command -v "$cmd"
done
exigir 'Usuario libvirt-qemu' getent passwd libvirt-qemu
exigir 'Clave pública ~/.ssh/id_ed25519.pub' test -s "$HOME/.ssh/id_ed25519.pub"
exigir 'Imagen base existe' test -f "$BASE"
[[ $(basename "$BASE") == debian-13-generic-amd64-20261103-2651.qcow2 ]] && ok 'Es la imagen fijada en H01' || fallo 'No es la imagen fijada en H01'
if (cd "$(dirname "$BASE")"; awk -v f="$(basename "$BASE")" '$2 == f || $2 == "*"f {print; found=1} END{if(!found)exit 1}' SHA512SUMS | sha512sum -c - >/dev/null 2>&1); then
  ok 'SHA-512 de la imagen base coincide con SHA512SUMS'
else
  fallo 'SHA-512 de la imagen base NO coincide'
fi
INFO=$(qemu-img info --output=json "$BASE")
[[ $(python3 -c 'import json,sys;print(json.load(sys.stdin)["format"])' <<<"$INFO") == qcow2 ]] && ok 'Formato qcow2' || fallo 'La base no es qcow2'
[[ -z $(python3 -c 'import json,sys;print(json.load(sys.stdin).get("backing-filename",""))' <<<"$INFO") ]] && ok 'Base sin backing file' || fallo 'La base tiene backing file'

ui_seccion '2. Red, duplicados y recursos'
[[ $(virsh -c "$V" net-info "$LAB_RED_NAT") =~ Active:[[:space:]]+yes ]] && ok "Red $LAB_RED_NAT (NAT) activa" || fallo "La red $LAB_RED_NAT no está activa"
AINFO=$(virsh -c "$V" net-info "$LAB_RED_AISLADA" 2>/dev/null || true)
[[ $AINFO =~ Active:[[:space:]]+yes ]] && ok "Red $LAB_RED_AISLADA activa" || fallo "La red $LAB_RED_AISLADA no existe o no está activa" "Créala con: bash $KIT_RAIZ/host/h2-red-aislada.sh"
[[ $(virsh -c "$V" net-dumpxml "$LAB_RED_AISLADA") != *'<forward'* ]] && ok "Red $LAB_RED_AISLADA aislada (sin forward)" || fallo "La red $LAB_RED_AISLADA no está aislada"
if virsh -c "$V" dominfo "$VM" >/dev/null 2>&1; then fallo "Ya existe la VM $VM" "No se sobrescribe. Para volver a la base: host/h7-punto-retorno.sh; para empezar de cero: host/h8-borrar-vm.sh"; else ok "Nombre $VM libre"; fi
[[ ! -e $DIR ]] && ok "Carpeta $DIR libre" || fallo "Ya existe $DIR sin VM definida (restos)" "Bórrala con: bash $KIT_RAIZ/host/h8-borrar-vm.sh"
# Se recoge en una variable antes de buscar: "| grep -q" con pipefail puede dar
# falsos negativos por SIGPIPE (lección de H01).
MACS_USADAS=$(for d in $(virsh -c "$V" list --all --name); do virsh -c "$V" domiflist "$d" 2>/dev/null; done)
for M in "$LAB_MAC_NAT" "$LAB_MAC_LAN"; do
  if [[ ${MACS_USADAS,,} == *"$M"* ]]; then fallo "La MAC $M ya la usa otra VM"; else ok "MAC $M no usada por otra VM"; fi
done
if ping -c1 -W1 "$LAB_IP" >/dev/null 2>&1; then fallo "$LAB_IP ya responde a ping" 'La usa otra máquina: no se crea la VM.'; else ok "$LAB_IP libre (no responde a ping)"; fi
AVAIL=$(awk '/MemAvailable/{print $2}' /proc/meminfo)
(( AVAIL >= 18*1024*1024 )) && ok "RAM disponible $((AVAIL/1024/1024)) GiB (mínimo 18)" || fallo 'Menos de 18 GiB de RAM disponibles'
FREE=$(df --output=avail -k "$HOME" | tail -1)
(( FREE >= 100*1024*1024 )) && ok "Disco libre $((FREE/1024/1024)) GiB (mínimo 100)" || fallo 'Reserva al menos 100 GiB libres en HOME'

ui_seccion '3. Carpeta del laboratorio y ACL para libvirt-qemu'
# libvirt-qemu solo necesita ATRAVESAR (x) las carpetas hasta los ficheros:
# no puede listar HOME ni leer nada más. El resto de usuarios no gana acceso.
# Limpieza automática si la creación falla o se interrumpe ANTES de definir la VM.
LIMPIAR=0
limpiar_si_falla() {
  local rc=$?
  if (( rc != 0 && LIMPIAR == 1 )) && ! virsh -c "$V" dominfo "$VM" >/dev/null 2>&1; then
    rm -rf -- "$DIR"
    info "Creación incompleta: se ha borrado $DIR. Corrige el KO y repite el script."
  elif (( rc != 0 )) && virsh -c "$V" dominfo "$VM" >/dev/null 2>&1; then
    info "La VM $VM quedó definida. Para empezar de cero: bash $KIT_RAIZ/host/h8-borrar-vm.sh"
  fi
}
trap limpiar_si_falla EXIT
trap 'echo; exit 130' INT
mkdir -p "$ROOT"
mkdir -m 700 "$DIR"
LIMPIAR=1
ok "Creada $DIR (700)"
ejecutar "ACL u:libvirt-qemu:x en HOME, smartriberia-lab-system y $VM" setfacl -m u:libvirt-qemu:x "$HOME" "$ROOT" "$DIR"
umask 077
printf 'nat0 %s\nlan0 %s\n' "$LAB_MAC_NAT" "$LAB_MAC_LAN" > "$DIR/mac"
ok "MAC de nat0 y lan0 guardadas en $DIR/mac"

ui_seccion '4. Semilla cloud-init'
python3 - "$DIR" "$VM" "$LAB_MAC_NAT" "$LAB_MAC_LAN" "$HOME/.ssh/id_ed25519.pub" "$LAB_IP" "$LAB_HOST_IP" "$LAB_ID" "$LAB_MESA" <<'PY'
import json, sys, uuid
from pathlib import Path
p = Path(sys.argv[1]); vm, mac_nat, mac_lan, key, ip, host_ip, lab_id, mesa = sys.argv[2:]
pub = Path(key).read_text().strip()
(p/'meta-data').write_text('instance-id: ' + str(uuid.uuid4()) + '\nlocal-hostname: ' + vm + '\n')
(p/'user-data').write_text('''#cloud-config
hostname: ''' + vm + '''
manage_etc_hosts: true
timezone: Europe/Madrid
disable_root: true
ssh_pwauth: false
ssh_deletekeys: true
users:
  - name: iabd
    groups: [sudo]
    shell: /bin/bash
    lock_passwd: true
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    ssh_authorized_keys:
      - ''' + json.dumps(pub) + '''
package_update: true
packages: [openssh-server, qemu-guest-agent, curl, ca-certificates, openssl, zstd, iptables, iproute2, systemd-resolved, systemd-timesyncd]
growpart:
  mode: auto
  devices: ['/']
resize_rootfs: true
ntp:
  enabled: true
  ntp_client: systemd-timesyncd
  servers: [ntp.ubuntu.com]
write_files:
  - path: /etc/smartriberia-lab.env
    owner: root:root
    permissions: '0644'
    content: |
      LAB_ID=''' + lab_id + '''
      LAB_MESA=''' + mesa + '''
      LAB_IP=''' + ip + '''
      LAB_HOST_IP=''' + host_ip + '''
runcmd:
  - [systemctl, enable, --now, ssh]
  - [systemctl, start, qemu-guest-agent]
''')
(p/'network-config').write_text('''version: 2
renderer: networkd
ethernets:
  nat0:
    match:
      macaddress: "''' + mac_nat + '''"
    set-name: nat0
    dhcp4: true
    dhcp-identifier: mac
  lan0:
    match:
      macaddress: "''' + mac_lan + '''"
    set-name: lan0
    dhcp4: false
    addresses: [''' + ip + '''/24]
''')
PY
ok "user-data, meta-data (instance-id nuevo) y network-config (IP fija $LAB_IP) generados"
ejecutar 'seed.iso (volumen CIDATA)' bash -c "cd '$DIR' && xorrisofs -quiet -output seed.iso -volid CIDATA -joliet -rock user-data meta-data network-config"

ui_seccion '5. Disco independiente de 100 GiB'
ejecutar 'Copia de la imagen base (qemu-img convert, sin backing file)' qemu-img convert -f qcow2 -O qcow2 "$BASE" "$DIR/disk.qcow2"
ejecutar 'Ampliación a 100 GiB (dinámico)' qemu-img resize "$DIR/disk.qcow2" 100G
ejecutar 'ACL de libvirt-qemu sobre disk.qcow2 (rw) y seed.iso (r)' bash -c "setfacl -m u:libvirt-qemu:rw '$DIR/disk.qcow2' && setfacl -m u:libvirt-qemu:r '$DIR/seed.iso'"

ui_seccion '6. Definición y arranque de la VM'
# Igual que g1-cp1 (H01), que arranca en este host: osinfo debian13 + vídeo virtio
# con SPICE solo en 127.0.0.1. Sin vídeo (--graphics none) la VM se quedaba tras
# GRUB con vCPU0 al 100 % y sin pedir DHCP (incidencia del 17/11/2026).
OSL=$(virt-install --osinfo list 2>/dev/null || true)
if grep -Eq '^debian13(,|$)' <<<"$OSL"; then OSINFO=debian13; ok 'osinfo debian13 disponible'
else OSINFO=detect=on,require=off; aviso 'osinfo debian13 no disponible: se usa detección genérica'; fi
ejecutar "virt-install $VM" virt-install --connect "$V" --name "$VM" --machine q35 \
  --memory 16384 --vcpus 4 --cpu host-passthrough \
  --osinfo "$OSINFO" --import \
  --disk "path=$DIR/disk.qcow2,format=qcow2,bus=virtio" \
  --disk "path=$DIR/seed.iso,device=cdrom,bus=sata" \
  --network "network=$LAB_RED_NAT,model=virtio,mac=$LAB_MAC_NAT" \
  --network "network=$LAB_RED_AISLADA,model=virtio,mac=$LAB_MAC_LAN" \
  --channel unix,target_type=virtio,name=org.qemu.guest_agent.0 \
  --graphics spice,listen=127.0.0.1 --video virtio \
  --console pty,target_type=serial --noautoconsole
LIMPIAR=0
[[ $(virsh -c "$V" domstate "$VM") == running ]] && ok "$VM en ejecución" || fallo "$VM no está en ejecución"
umask 022
printf 'LAB_ID=%s\nLAB_MESA=%s\nLAB_IP=%s\nKIT=%s\nCREADA=%s\n' "$LAB_ID" "$LAB_MESA" "$LAB_IP" "$LAB_VERSION_KIT" "$(date '+%F %T')" > "$DIR/identidad"
ok "Identidad de la VM guardada en $DIR/identidad"
info 'Sin autoarranque: tú decides cuándo encender el laboratorio.'

ui_seccion "7. Primer arranque: red, SSH y cloud-init"
ssh-keygen -R "$LAB_IP" >/dev/null 2>&1 || true
ok "Clave SSH antigua de $LAB_IP eliminada de known_hosts (si la había)"
bash "$KIT_RAIZ/host/ip-lab.sh" --esperar >/dev/null || fallo "$VM no responde en $LAB_IP" "Revisa: virsh -c $V console $VM (salir con Ctrl+])"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "iabd@$LAB_IP")
LISTO=no
for _ in $(seq 1 60); do "${SSH[@]}" true >/dev/null 2>&1 && { LISTO=yes; break; }; sleep 5; done
[[ $LISTO == yes ]] && ok "SSH con tu clave a iabd@$LAB_IP" || fallo "SSH a $LAB_IP no responde tras 5 min"
printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" 'Esperando a que cloud-init termine (paquetes; 1-4 min)'
CI=0; "${SSH[@]}" 'sudo cloud-init status --wait' >/dev/null 2>&1 || CI=$?
case $CI in
  0) ok 'cloud-init terminado sin errores' ;;
  2) aviso 'cloud-init terminado con avisos recuperables (revisa en la VM: sudo cloud-init status --long)' ;;
  *) fallo "cloud-init terminó con error (código $CI)" "En la VM: sudo cloud-init status --long" ;;
esac

ui_fin "VM $VM CREADA Y LISTA. Siguiente: ssh iabd@$LAB_IP (paso 7)." 'Revisa los KO.'
