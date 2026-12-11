#!/usr/bin/env bash
# Hito 03 (P07), paso 2: snapshot de etcd de cp1 COPIADO FUERA de la VM, más el token de recuperación.
# Solo el responsable de cp1. Uso: host/guardar-snapshot.sh <grupo>
# Resultado en ~/smartriberia/backups/gN/ (permisos 600; NUNCA se entrega ni se sube a Git).
set -euo pipefail
export LC_ALL=C
G="${1:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
source "$REPO/lib/ui.sh"
[[ "$G" =~ ^[123]$ ]] || { ko "Uso: host/guardar-snapshot.sh <1|2|3>"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${G}.env"; PUESTO=cp1; source "$REPO/lib/puesto.sh"
DEST="$USUARIO_VM@$MGMT_VM_IP"; SSHO=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)
B="$SR_HOME/backups/g$G"; SNAPDIR=/var/lib/rancher/rke2/server/db/snapshots

titulo "SmartRiberIA · Snapshot de etcd de $NOMBRE fuera de la VM" "Host: $(hostname) · $(date '+%F %T')"
seccion "1. Conexión"
comprobar "SSH sin contraseña a $DEST" "¿VM apagada? Prueba: ssh $DEST" ssh "${SSHO[@]}" "$DEST" true
comprobar "La VM es $NOMBRE" "Estás conectando a otra VM" bash -c "[[ \$(ssh ${SSHO[*]} $DEST hostname) == '$NOMBRE' ]]"
comprobar "RKE2 responde en la VM" "sudo systemctl status rke2-server" ssh "${SSHO[@]}" "$DEST" "systemctl is-active --quiet rke2-server"
parar_si_ko

seccion "2. Snapshot nuevo"
SN="h03-previo-${NOMBRE}"
if ssh "${SSHO[@]}" "$DEST" "sudo /usr/local/bin/rke2 etcd-snapshot save --name $SN" >/dev/null 2>&1; then ok "Snapshot '$SN' creado"; else ko "No se pudo crear el snapshot" "ssh $DEST 'sudo rke2 etcd-snapshot save --name $SN'"; fi
FICH="$(ssh "${SSHO[@]}" "$DEST" "sudo ls -1t $SNAPDIR | grep '^$SN' | head -1" || true)"
if [[ -n "$FICH" ]]; then ok "Fichero: $FICH"; else ko "No aparece el snapshot en $SNAPDIR"; fi
parar_si_ko

seccion "3. Copia fuera de la VM"
umask 077; mkdir -p "$B"
ssh "${SSHO[@]}" "$DEST" "sudo cat $SNAPDIR/$FICH" > "$B/$FICH"
chmod 600 "$B/$FICH"
R="$(ssh "${SSHO[@]}" "$DEST" "sudo sha256sum $SNAPDIR/$FICH" | cut -c1-16)"; L="$(sha256sum "$B/$FICH" | cut -c1-16)"
if [[ "$R" == "$L" && -s "$B/$FICH" ]]; then ok "Copia en $B/$FICH (sha256 idéntico: $L…)"; else ko "La copia no coincide con el original" "Repite el script"; fi
if ssh "${SSHO[@]}" "$DEST" "sudo test -s /var/lib/rancher/rke2/server/token"; then
  ssh "${SSHO[@]}" "$DEST" "sudo cat /var/lib/rancher/rke2/server/token" > "$B/server-token.secreto"; chmod 600 "$B/server-token.secreto"
  ok "Token de recuperación del servidor guardado en $B/server-token.secreto (600)"
else aviso "No existe /var/lib/rancher/rke2/server/token en la VM" "Se conserva el token del grupo (token-g$G.secreto)"; fi
comprobar "Token del grupo conservado (token-g$G.secreto)" "Debería existir desde el hito 02" test -s "$SR_HOME/token-g${G}.secreto"
comprobar "Copias fuera del repositorio" "No deben estar dentro de $REPO" bash -c "[[ '$B' != '$REPO'/* ]]"
resumen
info "Guarda $B también fuera del PC (USB cifrado). Son secretos: no van a las evidencias ni a Teams."
