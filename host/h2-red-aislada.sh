#!/usr/bin/env bash
# HOST · paso 3 · Crea UNA VEZ por PC la red libvirt aislada del laboratorio (sin sudo):
#   lab-aislada · puente virbr-labais · 192.168.210.0/24 · host 192.168.210.1
#   sin <forward> (no sale a ninguna parte) y sin DHCP (cada VM lleva IP fija).
# Si ya existe, no la redefine: solo comprueba que coincide con el diseño.
# No toca default, rke2-mgmt, eno1 ni la red del grupo.
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
ui_trampa
exigir_host
V=$LAB_CONN
NET=$LAB_RED_AISLADA

ui_titulo "SmartRiberIA · red aislada del laboratorio" "HOST $(hostname) · qemu:///system · $(date '+%F %T')"
ui_seccion 'Diseño'
ui_dato 'Red / puente' "$NET / $LAB_BRIDGE_AISLADA"
ui_dato 'Subred' "$LAB_PREFIJO.0/24 · host $LAB_HOST_IP"
ui_dato 'Tipo' 'Aislada: sin forward, sin NAT, sin DHCP'
ui_dato 'IP de cada VM' "$LAB_PREFIJO.(100 + mesa), fija en cloud-init"

ui_seccion '1. Definición'
if virsh -c "$V" net-info "$NET" >/dev/null 2>&1; then
  info "La red $NET ya existe: se comprueba sin redefinirla"
else
  CONFLICTO=$(python3 -I - "$LAB_PREFIJO.0/24" <<'PY'
import ipaddress, json, subprocess, sys
n = ipaddress.ip_network(sys.argv[1])
for r in json.loads(subprocess.check_output(["ip", "-j", "-4", "route", "show", "table", "all"])):
    d = r.get("dst", "default")
    if d in ("default", "broadcast") or r.get("type") in ("broadcast", "local"):
        continue
    try:
        if n.overlaps(ipaddress.ip_network(d, strict=False)):
            print(d, r.get("dev", "")); break
    except ValueError:
        pass
PY
)
  [[ -z $CONFLICTO ]] && ok "$LAB_PREFIJO.0/24 no se solapa con ninguna ruta del host" || fallo "Solapamiento con la ruta $CONFLICTO" 'Hay que elegir otra subred para todo el kit.'
  XML=$(mktemp); trap 'rm -f "$XML"' EXIT
  cat > "$XML" <<EOF
<network>
  <name>$NET</name>
  <bridge name='$LAB_BRIDGE_AISLADA' stp='on' delay='0'/>
  <ip address='$LAB_HOST_IP' netmask='255.255.255.0'/>
</network>
EOF
  ejecutar "net-define $NET" virsh -c "$V" net-define "$XML"
fi

ui_seccion '2. Arranque y autoarranque'
[[ $(virsh -c "$V" net-info "$NET") =~ Active:[[:space:]]+yes ]] || ejecutar "net-start $NET" virsh -c "$V" net-start "$NET"
[[ $(virsh -c "$V" net-info "$NET") =~ Autostart:[[:space:]]+yes ]] || ejecutar "net-autostart $NET" virsh -c "$V" net-autostart "$NET"

ui_seccion '3. Comprobación'
INFO=$(virsh -c "$V" net-info "$NET")
DUMP=$(virsh -c "$V" net-dumpxml "$NET")
[[ $INFO =~ Active:[[:space:]]+yes ]] && ok 'Activa' || ko 'No está activa'
[[ $INFO =~ Autostart:[[:space:]]+yes ]] && ok 'Autoarranque activado (sobrevive a reinicios del host)' || ko 'Sin autoarranque'
[[ $DUMP != *'<forward'* ]] && ok 'Aislada: sin <forward>' || ko 'Tiene <forward>: no está aislada'
[[ $DUMP != *'<dhcp'* ]] && ok 'Sin DHCP' || ko 'Tiene DHCP'
[[ $DUMP == *"address='$LAB_HOST_IP'"* && $DUMP == *"netmask='255.255.255.0'"* ]] && ok "IP del host $LAB_HOST_IP/24" || ko "IP del host distinta de $LAB_HOST_IP/24"
[[ $DUMP == *"name='$LAB_BRIDGE_AISLADA'"* ]] && ok "Puente $LAB_BRIDGE_AISLADA" || ko "Puente distinto de $LAB_BRIDGE_AISLADA"
[[ $(ip -4 -o addr show dev "$LAB_BRIDGE_AISLADA" 2>/dev/null) == *"$LAB_HOST_IP/24"* ]] && ok "El host tiene $LAB_HOST_IP en $LAB_BRIDGE_AISLADA" || ko "El host no tiene $LAB_HOST_IP en $LAB_BRIDGE_AISLADA"

ui_fin "RED $NET LISTA." 'Revisa los KO.'
