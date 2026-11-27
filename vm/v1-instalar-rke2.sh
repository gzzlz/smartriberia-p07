#!/usr/bin/env bash
# VM · paso 9 · SOLO DENTRO DE LA VM lab-aNN. Ejecutar como iabd, sin sudo en el comando.
# Lo copia h6-enviar-a-vm.sh a ~/lab-kit junto con ui.sh y los artefactos (~/rke2-artefactos).
# Cambios respecto al kit original (ver LEEME.txt):
#   - Dos NIC: lan0 (red aislada, IP fija de la mesa 192.168.210.(100 + mesa), leída de
#     /etc/smartriberia-lab.env) es la identidad del nodo; nat0 (NAT, DHCP) da Internet.
#   - NTPSynchronized vale yes/no (el original buscaba "true" y abortaba siempre).
#   - Si el aula bloquea NTP (UDP 123): se compara con la cabecera Date HTTP y,
#     si hay desfase, se fija la hora antes de crear los certificados de RKE2.
#   - Espera explícita a que exista node/<nombre> antes de esperar Ready.
#   - Traefik en v1.36 es DaemonSet: se espera ds/ o deploy/ según exista.
set -eEuo pipefail
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
export LC_ALL=C.UTF-8
KIT=$(cd "$(dirname "$0")" && pwd)
# En la VM ui.sh está junto a los scripts (~/lab-kit); en el repositorio, en ../lib.
if [[ -f $KIT/ui.sh ]]; then source "$KIT/ui.sh"; else source "$KIT/../lib/ui.sh"; fi
ui_trampa
# Guarda: los scripts v* solo se ejecutan DENTRO de la VM personal.
[[ -f /etc/smartriberia-lab.env && $(hostname -s) =~ ^lab-a(0[1-9]|1[0-8])$ ]] || fallo "Este script es de la VM personal lab-aNN y estás en $(hostname -s)" 'Entra antes en la VM: ssh iabd@192.168.210.(100+mesa)'
VER=v1.36.6+rke2r1
ART=$HOME/rke2-artefactos
NAME=$(hostname -s)
KCFG=$HOME/.kube/lab-personal.yaml
ip_dev() { ip -4 -o addr show dev "$1" 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}'; }
ip_lan0() { ip_dev lan0; }
CFG=/etc/smartriberia-lab.env
[[ -r $CFG ]] || fallo "Falta $CFG" 'La VM no se creó con el kit (host/h5-crear-vm.sh).'
# shellcheck source=/dev/null
source "$CFG"
IP=${LAB_IP:?}

ui_titulo "SmartRiberIA · RKE2 en $NAME" "Laboratorio personal · servidor único · $(date '+%F %T')"
ui_seccion 'Parámetros'
ui_dato 'Nodo' "$NAME · mesa ${LAB_MESA:-?} · IP fija $IP"
ui_dato 'Versión' "$VER (air-gap, $ART)"
ui_dato 'Pods / servicios' '10.60.0.0/16 / 10.61.0.0/16 (DNS 10.61.0.10)'
ui_dato 'Red' "lan0 $IP (nodo, API) · nat0 $(ip_dev nat0) (Internet)"
ui_dato 'Cilium' "clúster $NAME · interfaces lan0 y nat0 · operator x1 · sin Hubble · kube-proxy activo"
ui_dato 'Reservas' 'kube 500m/1Gi · system 500m/1Gi'

ui_seccion '1. Identidad y estado previo'
[[ $NAME =~ ^lab-a(0[1-9]|1[0-8])$ ]] && ok "Hostname $NAME es una VM personal" || fallo 'No es una VM personal lab-a01 ... lab-a18'
[[ $IP =~ ^192\.168\.210\.[0-9]+$ ]] && ok "IP fija de la mesa $LAB_MESA: $IP" || fallo "IP fija inválida en $CFG: '$IP'"
[[ $(ip_lan0) == "$IP" ]] && ok "lan0 tiene la IP fija $IP" || fallo "lan0 tiene '$(ip_lan0)' y debería tener $IP"
[[ $(ip_dev nat0) =~ ^192\.168\.122\.[0-9]+$ ]] && ok "nat0 con IP de la NAT: $(ip_dev nat0)" || fallo "nat0 sin IP de la red default (actual: '$(ip_dev nat0)')"
[[ $(ip route show default) == *'via 192.168.122.1 dev nat0'* ]] && ok 'Ruta por defecto vía 192.168.122.1 (nat0)' || fallo 'La ruta por defecto no sale por 192.168.122.1/nat0'
[[ $(ip route show default) != *'dev lan0'* ]] && ok 'lan0 sin ruta por defecto (red aislada)' || fallo 'lan0 tiene ruta por defecto: revisar network-config'
[[ ! -e /etc/rancher/rke2/config.yaml && ! -d /var/lib/rancher/rke2/server ]] && ok 'RKE2 no está instalado ya' || fallo 'RKE2 ya está configurado' 'No se reinstala ni se sobrescribe. Para volver al estado inicial: h7-punto-retorno.sh restaurar, o h8 + h5 desde cero.'
# cloud-init status: 0 = done, 2 = done con avisos recuperables, otro = error.
CI=0; sudo cloud-init status --wait >/dev/null 2>&1 || CI=$?
case $CI in
  0) ok 'cloud-init terminado sin errores' ;;
  2) aviso 'cloud-init terminado con avisos recuperables (revisa: sudo cloud-init status --long)' ;;
  *) fallo "cloud-init terminó con error (código $CI)" 'sudo cloud-init status --long' ;;
esac
[[ $(uname -m) == x86_64 ]] && ok 'Arquitectura x86_64' || fallo 'Arquitectura no soportada'
[[ -z $(swapon --noheadings --show) ]] && ok 'Sin swap activa' || fallo 'Hay swap activa: revisar la imagen'

ui_seccion '2. Hora del sistema (los certificados de RKE2 dependen de ella)'
SYNC=no
for _ in $(seq 1 12); do
  [[ $(timedatectl show -p NTPSynchronized --value) == yes ]] && { SYNC=yes; break; }
  sleep 5
done
if [[ $SYNC == yes ]]; then
  ok 'NTP sincronizado'
else
  aviso 'NTP sin sincronizar tras 60 s (¿UDP 123 bloqueado?). Referencia: cabecera Date HTTP'
  WEB=$(curl -sI --max-time 10 http://deb.debian.org/ | awk -F': ' 'tolower($1)=="date"{print $2}' | tr -d '\r')
  [[ -n $WEB ]] || fallo 'No se pudo obtener una hora de referencia' 'Revisa la red de la VM.'
  REF=$(date -u -d "$WEB" +%s); NOW=$(date -u +%s)
  DIFF=$(( REF > NOW ? REF - NOW : NOW - REF ))
  info "Desfase con la referencia: ${DIFF} s"
  if (( DIFF > 2 )); then
    sudo timedatectl set-ntp false
    sudo date -u -s "@$REF" >/dev/null
    ok 'Hora fijada desde la referencia (NTP desactivado en esta VM)'
  else
    ok 'Desfase despreciable: no se toca la hora'
  fi
fi

ui_seccion '3. Artefactos air-gap (SHA-256)'
for f in rke2.linux-amd64.tar.gz rke2-images-core.linux-amd64.tar.zst rke2-images-cilium.linux-amd64.tar.zst; do
  exigir "Existe $f" test -f "$ART/$f"
  if (cd "$ART"; awk -v f="$f" '$2 == f || $2 == "*"f {print; found=1} END{if(!found)exit 1}' sha256sum-amd64.txt | sha256sum -c - >/dev/null 2>&1); then
    ok "SHA-256 de $f"
  else
    fallo "SHA-256 de $f NO coincide"
  fi
done
exigir 'install.sh presente y con sintaxis válida' bash -c "test -s '$ART/install.sh' && sh -n '$ART/install.sh'"

ui_seccion '4. Preparación del sistema'
sudo mkdir -p /etc/modules-load.d /etc/sysctl.d /etc/systemd/networkd.conf.d
printf 'overlay\nbr_netfilter\n' | sudo tee /etc/modules-load.d/90-rke2-lab.conf >/dev/null
ejecutar 'Módulos overlay y br_netfilter (persistentes en /etc/modules-load.d)' bash -c 'sudo modprobe overlay && sudo modprobe br_netfilter'
sudo tee /etc/sysctl.d/90-rke2-lab.conf >/dev/null <<'EOF'
net.ipv4.ip_forward=1
net.bridge.bridge-nf-call-iptables=1
net.bridge.bridge-nf-call-ip6tables=1
EOF
exigir 'sysctl: ip_forward y bridge-nf-call (/etc/sysctl.d/90-rke2-lab.conf)' sudo sysctl --system
sudo tee /etc/systemd/networkd.conf.d/90-cilium-lab.conf >/dev/null <<'EOF'
[Network]
ManageForeignRoutes=no
ManageForeignRoutingPolicyRules=no
ManageForeignNextHops=no
EOF
exigir 'networkd no borra rutas ajenas (Cilium)' sudo systemctl restart systemd-networkd
sleep 3
[[ $(ip_lan0) == "$IP" ]] && ok "lan0 conserva $IP tras reiniciar networkd" || fallo 'La IP de lan0 cambió al reiniciar networkd'
[[ -n $(ip_dev nat0) ]] && ok "nat0 conserva IP ($(ip_dev nat0)) tras reiniciar networkd" || fallo 'nat0 perdió la IP al reiniciar networkd'
exigir 'resolv.conf real (/run/systemd/resolve/resolv.conf)' test -s /run/systemd/resolve/resolv.conf

ui_seccion '5. Configuración de RKE2 y Cilium'
sudo install -d -m 700 /etc/rancher/rke2
sudo install -d -m 755 /var/lib/rancher/rke2/server/manifests
# El fichero se crea con 600 ANTES de escribir el token (la carpeta ya es 700 y de root).
sudo install -m 600 -o root -g root /dev/null /etc/rancher/rke2/config.yaml
TOKEN=$(openssl rand -hex 32)
sudo tee /etc/rancher/rke2/config.yaml >/dev/null <<EOF
token: "$TOKEN"
node-name: "$NAME"
node-ip: $IP
advertise-address: $IP
tls-san:
  - "$NAME"
  - $IP
cni: cilium
cluster-cidr: 10.60.0.0/16
service-cidr: 10.61.0.0/16
cluster-dns: 10.61.0.10
write-kubeconfig-mode: "0600"
kubelet-arg:
  - "resolv-conf=/run/systemd/resolve/resolv.conf"
  - "kube-reserved=cpu=500m,memory=1Gi"
  - "system-reserved=cpu=500m,memory=1Gi"
EOF
unset TOKEN
sudo chmod 600 /etc/rancher/rke2/config.yaml
ok '/etc/rancher/rke2/config.yaml (600, token personal generado aquí, no se muestra)'
sudo tee /var/lib/rancher/rke2/server/manifests/rke2-cilium-config.yaml >/dev/null <<EOF
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: rke2-cilium
  namespace: kube-system
spec:
  valuesContent: |-
    cluster:
      name: "$NAME"
    devices:
      - lan0
      - nat0
    ipam:
      mode: kubernetes
    operator:
      replicas: 1
    hubble:
      enabled: false
EOF
ok 'HelmChartConfig de Cilium en server/manifests (antes del primer arranque)'

ui_seccion '6. Instalación air-gap y arranque (varios minutos)'
# Se conserva kube-proxy. Traefik viene con el paquete de esta versión.
ejecutar 'install.sh (tarball e imágenes locales)' sudo env INSTALL_RKE2_VERSION="$VER" INSTALL_RKE2_TYPE=server \
  INSTALL_RKE2_ARTIFACT_PATH="$ART" sh "$ART/install.sh"
[[ $(sudo /usr/local/bin/rke2 --version | head -1) == *"$VER"* ]] && ok "Binario rke2 $VER" || fallo "La versión instalada no es $VER"
ejecutar 'systemctl enable --now rke2-server' sudo systemctl enable --now rke2-server

ui_seccion '7. kubectl y contexto lab-personal'
sudo ln -sf /var/lib/rancher/rke2/bin/kubectl /usr/local/bin/kubectl
mkdir -p "$HOME/.kube"
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/rke2/rke2.yaml "$KCFG"
K=(/usr/local/bin/kubectl --kubeconfig "$KCFG")
exigir 'Contexto renombrado a lab-personal' "${K[@]}" config rename-context default lab-personal
LINE='export KUBECONFIG="$HOME/.kube/lab-personal.yaml"'
grep -Fqx "$LINE" "$HOME/.bashrc" || printf '\n%s\n' "$LINE" >> "$HOME/.bashrc"
ok "KUBECONFIG=$KCFG en ~/.bashrc"

esperar() {  # esperar <descripción> <segundos> <comando...>
  local d=$1 t=$2; shift 2
  printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" "Esperando: $d"
  for ((i = 0; i < t; i += 5)); do "$@" >/dev/null 2>&1 && { ok "$d"; return 0; }; sleep 5; done
  fallo "Agotado el plazo: $d" 'Diagnostica con: sudo journalctl -u rke2-server -n 80. No reinstales.'
}
rollout() { esperar "existe $1" 600 "${K[@]}" -n kube-system get "$1"
            ejecutar "rollout $1" "${K[@]}" -n kube-system rollout status "$1" --timeout=10m; }
traefik() { "${K[@]}" -n kube-system get ds/rke2-traefik || "${K[@]}" -n kube-system get deploy/rke2-traefik; }

ui_seccion '8. API, registro del nodo y componentes'
esperar 'API de Kubernetes responde' 900 "${K[@]}" get nodes
esperar "node/$NAME registrado" 600 "${K[@]}" get "node/$NAME"
ejecutar "node/$NAME Ready" "${K[@]}" wait --for=condition=Ready "node/$NAME" --timeout=10m
rollout ds/cilium
rollout deploy/cilium-operator
rollout deploy/rke2-coredns-rke2-coredns
esperar 'Traefik (ds o deploy rke2-traefik)' 600 traefik
if "${K[@]}" -n kube-system get ds/rke2-traefik >/dev/null 2>&1; then rollout ds/rke2-traefik; else rollout deploy/rke2-traefik; fi
info 'Nodo:'
"${K[@]}" get nodes -o wide | atenuar

ui_fin 'INSTALACIÓN LISTA. Siguiente: bash ~/lab-kit/v2-comprobar.sh' 'Revisa los KO.'
