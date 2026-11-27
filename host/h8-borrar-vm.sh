#!/usr/bin/env bash
# HOST · Borra la VM personal y su carpeta para empezar de cero (o cambiar de mesa).
# Uso: bash host/h8-borrar-vm.sh
# Borra: definición de la VM, disco, seed.iso, cloud-init, identidad y base-limpia.
# NO borra: lab.env, la red lab-aislada, los artefactos de RKE2, la imagen de H01,
# el kit ni las evidencias copiadas a ~/smartriberia-lab-system/evidencias-vm.
# NUNCA toca la VM del grupo (gN-cpN / gN-wN): solo actúa sobre lab-<LAB_ID>.
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
ui_trampa
exigir_host
cargar_config
V=$LAB_CONN; VM=$LAB_VM; DIR=$LAB_DIR

ui_titulo "SmartRiberIA · borrar $VM" "HOST $(hostname) · $(date '+%F %T')"

ui_seccion '1. Qué se va a borrar'
[[ $VM =~ ^lab-a(0[1-9]|1[0-8])$ ]] && ok "Solo se actúa sobre $VM" || fallo "Nombre inesperado: $VM"
EXISTE_VM=no; virsh -c "$V" dominfo "$VM" >/dev/null 2>&1 && EXISTE_VM=yes
[[ $EXISTE_VM == yes ]] && info "VM $VM: $(virsh -c "$V" domstate "$VM")" || info "La VM $VM no está definida"
[[ -d $DIR ]] && info "Carpeta $DIR ($(du -sh "$DIR" 2>/dev/null | cut -f1))" || info "La carpeta $DIR no existe"
[[ $EXISTE_VM == yes || -d $DIR ]] || { ok 'No hay nada que borrar'; ui_fin 'NADA QUE BORRAR.' 'Revisa los KO.'; }
[[ -d $DIR/base-limpia ]] && aviso 'Se borrará también base-limpia (tu punto de retorno)'

[[ -t 0 ]] || fallo 'Hace falta una terminal interactiva para confirmar'
read -r -p "  Escribe BORRAR-$VM para confirmar: " CONFIRM || true
[[ $CONFIRM == "BORRAR-$VM" ]] && ok 'Confirmación correcta' || fallo 'Confirmación incorrecta: cancelado, no se ha borrado nada'

ui_seccion '2. Borrado'
if [[ $EXISTE_VM == yes ]]; then
  if [[ $(virsh -c "$V" domstate "$VM") != 'shut off' ]]; then
    # Se descarta la VM entera, así que aquí sí se permite el apagado forzado.
    ejecutar "virsh destroy $VM (se descarta)" virsh -c "$V" destroy "$VM"
  fi
  ejecutar "virsh undefine $VM" virsh -c "$V" undefine "$VM"
fi
[[ -d $DIR ]] && { rm -rf -- "$DIR"; ok "Borrada $DIR"; }
ssh-keygen -R "$LAB_IP" >/dev/null 2>&1 || true
ok "Clave SSH de $LAB_IP eliminada de known_hosts"
! virsh -c "$V" dominfo "$VM" >/dev/null 2>&1 && ok "$VM ya no existe" || fallo "$VM sigue definida"

ui_fin "BORRADA $VM. Para recrearla: (h1-configurar.sh si cambias de mesa) y h5-crear-vm.sh" 'Revisa los KO.'
