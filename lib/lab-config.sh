# shellcheck shell=bash
# lab-config.sh - identidad, red y rutas del laboratorio (scripts del HOST).
# Fuente única de identidad: ~/smartriberia-lab-system/lab.env, creado por h1-configurar.sh:
#   export LAB_ID=a07     # ID asignado por el profesor (a01 ... a18)
#   export LAB_MESA=18    # mesa del aula -> IP fija 192.168.210.(100 + mesa)
# Si existe lab.env, manda sobre las variables exportadas en la terminal.
# Requiere lib/ui.sh cargado antes (usa ok/fallo).
#
# Dos NIC por VM:
#   nat0 -> red libvirt "default" (NAT, DHCP)       : solo salida a Internet
#   lan0 -> red libvirt aislada "lab-aislada" (fija) : identidad del nodo y SSH

export LAB_VERSION_KIT=v9
export LAB_RAIZ=$HOME/smartriberia-lab-system
export LAB_ENV=$LAB_RAIZ/lab.env
export LAB_CONN=qemu:///system
export LAB_RED_NAT=default
export LAB_RED_AISLADA=lab-aislada
export LAB_BRIDGE_AISLADA=virbr-labais
export LAB_PREFIJO=192.168.210
export LAB_HOST_IP=192.168.210.1
export LAB_GW_NAT=192.168.122.1
export LAB_BASE_IMG=$HOME/smartriberia/imagenes/debian-13-generic-amd64-20261103-2651.qcow2

# Validadores reutilizados por h1-configurar.sh y cargar_config.
id_valido()   { [[ ${1:-} =~ ^a(0[1-9]|1[0-8])$ ]]; }
mesa_valida() { [[ ${1:-} =~ ^[0-9]{1,2}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 99 )); }

# Calcula todos los derivados a partir de LAB_ID y LAB_MESA (ya validados).
derivar() {
  LAB_MESA=$((10#$LAB_MESA))
  LAB_VM=lab-$LAB_ID
  LAB_IP=$LAB_PREFIJO.$((100 + LAB_MESA))
  LAB_MAC_NAT=$(printf '52:54:00:7e:00:%02x' "$((10#${LAB_ID#a}))")
  LAB_MAC_LAN=$(printf '52:54:00:7e:01:%02x' "$((10#${LAB_ID#a}))")
  LAB_DIR=$LAB_RAIZ/$LAB_VM
  export LAB_ID LAB_MESA LAB_VM LAB_IP LAB_MAC_NAT LAB_MAC_LAN LAB_DIR
}

cargar_config() {
  if [[ -f $LAB_ENV ]]; then
    # shellcheck source=/dev/null
    source "$LAB_ENV"
  else
    fallo "No existe $LAB_ENV" "Créalo con: bash $KIT_RAIZ/host/h1-configurar.sh"
  fi
  id_valido "${LAB_ID:-}" || fallo "LAB_ID inválido en lab.env ('${LAB_ID:-}')" "Repite: bash $KIT_RAIZ/host/h1-configurar.sh"
  mesa_valida "${LAB_MESA:-}" || fallo "LAB_MESA inválida en lab.env ('${LAB_MESA:-}')" "Repite: bash $KIT_RAIZ/host/h1-configurar.sh"
  derivar
}

# Guarda: los scripts h* solo se ejecutan en el HOST, nunca dentro de una VM del laboratorio.
exigir_host() {
  if [[ -f /etc/smartriberia-lab.env || $(hostname -s) =~ ^lab-a[0-9]{2}$ ]]; then
    fallo "Estás DENTRO de la VM $(hostname -s): este script es del HOST" 'Sal con exit y repite en el PC del aula.'
  fi
  [[ $EUID -ne 0 ]] || fallo 'No ejecutes el kit con sudo ni como root' 'Ejecútalo como iabd.'
}
