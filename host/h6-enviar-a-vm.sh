#!/usr/bin/env bash
# HOST · paso 8 · Envía a la VM los scripts v* y los artefactos de RKE2, y los verifica dentro.
# Uso: bash host/h6-enviar-a-vm.sh                 scripts + artefactos (antes de instalar RKE2)
#      bash host/h6-enviar-a-vm.sh --solo-scripts  solo scripts (p. ej. tras restaurar o actualizar el kit)
# Sustituye al bloque manual de scp: sin variables que exportar a mano.
# Solo viajan paquetes oficiales verificados y los scripts de la VM. Nunca el token,
# certificados ni kubeconfig de nadie (no existen en el host).
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
source "$KIT_RAIZ/lib/artefactos.sh"
ui_trampa
exigir_host
cargar_config
MODO=${1:-completo}
[[ $MODO == completo || $MODO == --solo-scripts ]] || fallo "Opción desconocida: $MODO" 'Uso: h6-enviar-a-vm.sh [--solo-scripts]'
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "iabd@$LAB_IP")
SCP=(scp -q -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)
DEST_KIT='~/lab-kit'
DEST_ART='~/rke2-artefactos'
SCRIPTS_VM=("$KIT_RAIZ/lib/ui.sh" "$KIT_RAIZ"/vm/v*.sh)

ui_titulo "SmartRiberIA · envío a $LAB_VM" "HOST $(hostname) · destino iabd@$LAB_IP · $(date '+%F %T')"
ui_seccion 'Parámetros'
ui_dato 'VM' "$LAB_VM ($LAB_IP, red $LAB_RED_AISLADA)"
ui_dato 'Scripts' "lib/ui.sh + vm/v*.sh -> $DEST_KIT"
if [[ $MODO == completo ]]; then ui_dato 'Artefactos' "$RKE2_ART -> $DEST_ART (~1,2 GB)"
else ui_dato 'Artefactos' 'no se envían (--solo-scripts)'; fi

ui_seccion '1. Comprobaciones en el host'
for f in "${SCRIPTS_VM[@]}"; do exigir "Script $(basename "$f") con sintaxis válida" bash -n "$f"; done
if [[ $MODO == completo ]]; then
  for f in "${RKE2_FICHEROS[@]}"; do
    case $(rke2_estado "$RKE2_ART" "$f") in
      ok) ok "Artefacto $f verificado (SHA-256 fijada)" ;;
      instalador-alternativo) aviso "Artefacto $f de otra fuente válida: se envía" ;;
      falta) fallo "Falta $f" "Ejecuta antes: bash $KIT_RAIZ/host/h3-artefactos.sh" ;;
      *) fallo "$f no cuadra con la suma fijada" "Ejecuta antes: bash $KIT_RAIZ/host/h3-artefactos.sh" ;;
    esac
  done
fi

ui_seccion '2. Conexión con la VM'
[[ $(virsh -c "$LAB_CONN" domstate "$LAB_VM" 2>/dev/null) == running ]] && ok "$LAB_VM en ejecución" || fallo "$LAB_VM no está en ejecución" "Arráncala: virsh -c $LAB_CONN start $LAB_VM"
bash "$KIT_RAIZ/host/ip-lab.sh" --esperar >/dev/null || fallo "$LAB_VM no responde en $LAB_IP"
LISTO=no
for _ in $(seq 1 24); do "${SSH[@]}" true >/dev/null 2>&1 && { LISTO=yes; break; }; sleep 5; done
if [[ $LISTO != yes ]]; then
  ERR=$("${SSH[@]}" true 2>&1 || true)
  if [[ $ERR == *'REMOTE HOST IDENTIFICATION HAS CHANGED'* ]]; then
    fallo 'La clave SSH de la VM ha cambiado (VM recreada)' "Bórrala del host: ssh-keygen -R $LAB_IP y repite"
  fi
  fallo "No hay SSH con clave a iabd@$LAB_IP" '' "$ERR"
fi
ok "SSH con tu clave a iabd@$LAB_IP"
REMOTO=$("${SSH[@]}" 'hostname -s; test -r /etc/smartriberia-lab.env && . /etc/smartriberia-lab.env && echo "$LAB_IP"')
[[ $(sed -n 1p <<<"$REMOTO") == "$LAB_VM" ]] && ok "El destino es $LAB_VM" || fallo "El destino no es $LAB_VM ($(sed -n 1p <<<"$REMOTO"))" 'Revisa lab.env: la IP pertenece a otra máquina.'
[[ $(sed -n 2p <<<"$REMOTO") == "$LAB_IP" ]] && ok "La VM se identifica con la IP fija $LAB_IP" || fallo 'La VM no tiene /etc/smartriberia-lab.env coherente' 'Se creó con otro kit o mesa: recréala con h8 + h5.'
FREE=$("${SSH[@]}" "df --output=avail -k ~ | tail -1")
(( FREE >= 3*1024*1024 )) && ok "Espacio en la VM: $((FREE/1024/1024)) GiB libres" || fallo 'Menos de 3 GiB libres en la VM'

ui_seccion '3. Copia'
"${SSH[@]}" "mkdir -p $DEST_KIT $DEST_ART && chmod 700 $DEST_KIT"
ejecutar "Scripts a $DEST_KIT" "${SCP[@]}" "${SCRIPTS_VM[@]}" "iabd@$LAB_IP:lab-kit/"
"${SSH[@]}" "chmod 755 $DEST_KIT/v*.sh && chmod 644 $DEST_KIT/ui.sh"
if [[ $MODO == completo ]]; then
  for f in "${RKE2_FICHEROS[@]}"; do
    R=$("${SSH[@]}" "test -f $DEST_ART/$f && sha256sum $DEST_ART/$f | cut -d' ' -f1 || true")
    L=$(sha256sum "$RKE2_ART/$f" | cut -d' ' -f1)
    if [[ $R == "$L" ]]; then ok "$f ya estaba en la VM (idéntico): no se copia"; continue; fi
    printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" "Copiando $f"
    "${SCP[@]}" "$RKE2_ART/$f" "iabd@$LAB_IP:rke2-artefactos/$f" || fallo "Copia de $f fallida" 'Repite el script: solo copia lo que falte.'
    ok "$f copiado"
  done
fi

ui_seccion '4. Verificación dentro de la VM'
for f in "${SCRIPTS_VM[@]}"; do
  b=$(basename "$f")
  [[ $("${SSH[@]}" "sha256sum $DEST_KIT/$b | cut -d' ' -f1") == "$(sha256sum "$f" | cut -d' ' -f1)" ]] && ok "lab-kit/$b idéntico al del kit" || fallo "lab-kit/$b no coincide"
done
if [[ $MODO == completo ]]; then
  for f in "${RKE2_FICHEROS[@]}"; do
    [[ $("${SSH[@]}" "sha256sum $DEST_ART/$f | cut -d' ' -f1") == "$(sha256sum "$RKE2_ART/$f" | cut -d' ' -f1)" ]] && ok "rke2-artefactos/$f verificado en la VM" || fallo "rke2-artefactos/$f no coincide en la VM"
  done
fi
info 'Contenido en la VM:'
"${SSH[@]}" "ls -lh $DEST_KIT $( [[ $MODO == completo ]] && echo "$DEST_ART" )" 2>&1 | atenuar

if [[ $MODO == completo ]]; then
  ui_fin "ENVÍO COMPLETO. Siguiente: ssh iabd@$LAB_IP y bash ~/lab-kit/v1-instalar-rke2.sh" 'Revisa los KO.'
else
  ui_fin "SCRIPTS ACTUALIZADOS en $LAB_VM:~/lab-kit" 'Revisa los KO.'
fi
