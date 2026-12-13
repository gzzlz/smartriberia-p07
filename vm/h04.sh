#!/usr/bin/env bash
# Hito 04 (P07): aplicación distribuida y recuperación. Cada fase = un paso del enunciado, con sus comprobaciones.
# Se ejecuta DENTRO de la VM cp1 (las fases 'vigilar' y 'estado' valen en cualquier servidor).
# Uso: bash ~/repo/vm/h04.sh <grupo> <fase>
#   previo      Pasos 1-2: seis nodos Ready, sistema sano, kit del profesor revisado, imágenes ya descargadas
#   desplegar   Paso 3:  etiqueta w1,w2,w3, aplica h04-web.yaml y exige una réplica en cada agente
#   cliente     Paso 4:  arranca el cliente en cp1 y comprueba que responde el Service por DNS
#   borrar      Pasos 5-6: borra SOLO el pod de w2, mide la reposición y revisa endpoints y peticiones
#   reserva     Paso 7:  habilita cp2 como destino de reserva sin mover las réplicas
#   vigilar     Pasos 8-10: registra solo los cambios (T1, endpoints, desalojo, T2, T3) mientras w1 se apaga y vuelve
#   recuperar   Paso 10: seis nodos Ready, tres réplicas disponibles y peticiones correctas
#   evidencias  Paso 11: guarda las salidas pedidas + cronología + resumen de peticiones por tramos
#   limpiar     Paso 12: borra el namespace y la etiqueta (solo después de 'evidencias')
#   estado      Solo lectura: nodos, réplicas, endpoints y cronología
# Evidencias (sin colores): ~/evidencias/h04/   ·   Cronología común: ~/evidencias/h04/cronologia.txt
set -euo pipefail
export LC_ALL=C PATH="$PATH:/usr/sbin:/sbin:/usr/local/bin:/var/lib/rancher/rke2/bin"
GRUPO_ARG="${1:-}"; FASE="${2:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
FASES="previo desplegar cliente borrar reserva vigilar recuperar evidencias limpiar estado"
[[ "$GRUPO_ARG" =~ ^[123]$ && " $FASES " == *" $FASE "* ]] || { echo "Uso: bash ~/repo/vm/h04.sh <1|2|3> <${FASES// /|}>"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"
H="$(hostname)"; PUESTO="${H#"g${GRUPO_ARG}-"}"
source "$REPO/lib/puesto.sh"
K=(kubectl --kubeconfig "$HOME/.kube/config")
PY=(python3 "$REPO/lib/h04.py")
NS="$H04_NS"; ETQ="$H04_ETIQUETA"; KIT="$HOME/$H04_KIT_DIR"
EV="$HOME/evidencias/h04"; mkdir -p "$EV"
CRONO="$EV/cronologia.txt"
EVID="$EV/fase_${FASE}_$(date +%Y%m%d_%H%M%S).txt"
[[ -t 1 ]] && export FORCE_COLOR=1
n() { printf 'g%s-%s' "$GRUPO" "$1"; }
utc() { date -u +%FT%TZ; }

# ------------------------------------------------------------------ utilidades -----
kj()      { "${K[@]}" "$@" -o json </dev/null 2>/dev/null || echo '{"items":[]}'; }
nodos()   { kj get nodes | "${PY[@]}" nodos || true; }                       # nombre ready taints etq ip
webpods() { kj -n "$NS" get pods -l app=h04-web | "${PY[@]}" pods || true; } # nombre nodo fase listo borrando ip reinicios creado
eps()     { kj -n "$NS" get endpointslices -l kubernetes.io/service-name=web | "${PY[@]}" eps || true; }
marca()   { local t; t="$(utc)"; printf '%s  %-5s %s\n' "$t" "$1" "$2" >> "$CRONO"; info "${C_N}$1${C_0} $t · $2"; }
existe_ns() { "${K[@]}" get namespace "$NS" </dev/null >/dev/null 2>&1; }
cmd_bloque() { bloque "$*" <<<"$("${K[@]}" "$@" </dev/null 2>&1 || true)"; }
nodos_con_etq() { nodos | awk '$4=="true"{print $1}' | sort | xargs; }
lista_nodos() { local s="" p; for p in $1; do s+="$(n "$p") "; done; echo "$s" | xargs -n1 | sort | xargs; }
listos_en() { webpods | awk '$4==1 && $5==0 {print $2}' | sort | xargs; }   # nodos con réplica lista (no en borrado)

base() {   # comprobaciones comunes de arranque
  local donde="${1:-cp1}"
  if [[ "$donde" == cp1 ]]; then
    [[ "$H" == "$(n "$H04_CLIENTE")" ]] && ok "Se ejecuta en $(n "$H04_CLIENTE")" || ko "Esta fase se ejecuta en la VM $(n "$H04_CLIENTE") (estás en $H)" "ssh iabd@${MGMT_PREFIJO}.11 y repite"
  else
    [[ "$ROL" == server* ]] && ok "Se ejecuta en un servidor ($H)" || ko "Ejecuta esto en un servidor (cp1, cp2 o cp3): en $H no hay kubectl"
  fi
  [[ -z "${AUSENTES:-}" ]] && ok "Ningún puesto ausente en g$GRUPO.env (el hito parte de los seis nodos)" \
    || ko "g$GRUPO.env aún declara ausentes: $AUSENTES" "Incorpora antes los nodos (etiqueta p07-h03.1) y actualiza el repositorio a p07-h04"
  comprobar "API de Kubernetes accesible" "systemctl is-active rke2-server ; ¿existe ~/.kube/config?" "${K[@]}" get --raw=/readyz
  parar_si_ko
}

seis_nodos() {   # exactamente los seis del grupo, todos Ready
  local tab esperados vistos
  tab="$(nodos)"
  esperados="$(lista_nodos "$(for q in $PUESTOS; do printf '%s ' "${q%%:*}"; done)")"
  vistos="$(awk '{print $1}' <<<"$tab" | sort | xargs)"
  [[ "$vistos" == "$esperados" ]] && ok "Están exactamente los seis nodos del grupo" || ko "Nodos en el clúster: '${vistos}' (esperados: '$esperados')" "Un nodo de más o de menos: no sigas hasta entender por qué"
  while read -r nn rd tt _ ip; do
    [[ -z "$nn" ]] && continue
    [[ "$rd" == True ]] && ok "$nn Ready ($ip)" || ko "$nn no está Ready (Ready=$rd)" "En su VM: sudo journalctl -u rke2-$([[ "$nn" == *-w* ]] && echo agent || echo server) -n 50"
    [[ "$tt" == "-" ]] || ko "$nn tiene taints: $tt" "Restos de una parada anterior o un nodo que no admite cargas: revisa antes de seguir"
  done <<<"$tab"
}

kit_ok() {   # valida el kit del profesor contra el enunciado
  local f e m
  for f in h04-web.yaml h04-cliente.yaml; do
    [[ -s "$KIT/$f" ]] && ok "Kit: $KIT/$f" || ko "Falta $KIT/$f" "En el HOST de cp1: bash host/kit-h04.sh $GRUPO ~/Descargas/SmartRiberIA_P07_Hito04_Kit.zip"
  done
  parar_si_ko
  IMG_WEB=""; IMG_CLI=""
  while IFS=$'\t' read -r e m x; do
    case "$e" in
      OK) ok "Kit: $m" ;; KO) ko "Kit: $m" "El kit no coincide con el enunciado: avisa al profesor antes de aplicarlo" ;;
      AVISO) aviso "Kit: $m" ;; INFO) info "Kit: $m" ;;
      IMG) [[ "$x" == web ]] && IMG_WEB="$m" || IMG_CLI="$m" ;;
    esac
  done < <("${PY[@]}" kit "$KIT/h04-web.yaml" "$KIT/h04-cliente.yaml" "$NS" "$ETQ" 2>&1)
  [[ -n "$IMG_WEB" ]] && dato "Imagen web" "$IMG_WEB"
  [[ -n "$IMG_CLI" ]] && dato "Imagen cliente" "$IMG_CLI"
}

# precarga una imagen en un nodo con un pod efímero (IfNotPresent): demuestra que se puede descargar y deja la copia local
precargar() {   # precargar <imagen> <puesto>
  local img="$1" nodo; nodo="$(n "$2")"
  local pod="pre-${2}-$RANDOM" lim r
  "${K[@]}" -n sr-h04-prep apply -f - >/dev/null 2>&1 <<EOF || true
apiVersion: v1
kind: Pod
metadata: {name: $pod, namespace: sr-h04-prep}
spec:
  nodeName: $nodo
  restartPolicy: Never
  terminationGracePeriodSeconds: 0
  containers: [{name: c, image: "$img", imagePullPolicy: IfNotPresent, command: ["sh","-c","exit 0"]}]
EOF
  lim=$(( $(date +%s) + 300 ))
  while (( $(date +%s) < lim )); do
    r="$("${K[@]}" -n sr-h04-prep get pod "$pod" -o jsonpath='{.status.containerStatuses[0].imageID}|{.status.containerStatuses[0].state.waiting.reason}' </dev/null 2>/dev/null || true)"
    [[ "${r%%|*}" == *@sha256:* || "${r%%|*}" == sha256:* ]] && { ok "Imagen $img disponible en $nodo"; return; }
    case "${r#*|}" in ErrImagePull|ImagePullBackOff|InvalidImageName)
      ko "No se pudo descargar $img en $nodo (${r#*|})" "Si es '429 Too Many Requests' (límite de Docker Hub), espera unos minutos y repite 'previo'"; return ;;
    esac
    sleep 3
  done
  ko "La imagen $img no terminó de descargarse en $nodo en 5 min" "kubectl -n sr-h04-prep describe pod $pod"
}

# =================================================================================== FASES
f_previo() {
  titulo "SmartRiberIA · Hito 04 · previo (pasos 1-2) · g$GRUPO" "Desde $H · $(date '+%F %T %Z') · repo $(cat "$REPO/.version" 2>/dev/null || echo '?')"
  seccion "1. Identidad y acceso"; base cp1
  dato "Contexto kubectl" "$("${K[@]}" config current-context 2>/dev/null || echo '?')"
  seccion "2. Grupo: seis nodos Ready y sin taints"; seis_nodos
  cmd_bloque get nodes -o wide
  seccion "3. Componentes del sistema"
  source "$REPO/lib/k8s.sh"
  if esperar_sistema 120; then ok "Cilium, CoreDNS, Hubble y charts listos"; else ko "Siguen sin terminar: $PENDIENTE" "kubectl -n kube-system get pods -o wide"; fi
  local r; r="$("${K[@]}" -n kube-system get ds cilium -o jsonpath='{.status.numberReady}/{.status.desiredNumberScheduled}' </dev/null 2>/dev/null || true)"
  [[ "$r" == 6/6 ]] && ok "DaemonSet cilium 6/6" || ko "DaemonSet cilium $r (esperado 6/6)"
  local malos; malos="$(kj get pods -A | "${PY[@]}" pods | awk '!(($3=="Running" && $4==1) || $3=="Succeeded") {print $1"("$3")"}' | xargs || true)"
  [[ -z "$malos" ]] && ok "Todos los pods del clúster Running o Completed" || ko "Pods con problemas: $malos" "kubectl get pods -A -o wide | grep -v Running"
  seccion "4. Material del hito"
  if existe_ns; then
    ko "El namespace $NS ya existe" "Revisad qué contiene (kubectl -n $NS get all). Si es una prueba vuestra anterior ya guardada: 'limpiar'. No se borra un namespace desconocido"
  else ok "El namespace $NS aún no existe (lo esperado la primera vez)"; fi
  local con; con="$(nodos_con_etq)"
  [[ -z "$con" ]] && ok "Ningún nodo tiene aún la etiqueta $ETQ" || aviso "Nodos con la etiqueta $ETQ de una prueba anterior: $con" "'desplegar' la deja solo en w1, w2 y w3 antes de aplicar la web"
  kit_ok
  parar_si_ko
  seccion "5. Imágenes descargables y ya presentes donde se van a usar"
  info "Se descarga cada imagen en su nodo con un pod efímero (namespace temporal sr-h04-prep): así la recuperación no espera a Docker Hub"
  "${K[@]}" create namespace sr-h04-prep </dev/null >/dev/null 2>&1 || true
  local p; for p in $H04_INICIALES $H04_RESERVA; do precargar "$IMG_WEB" "$p"; done
  precargar "$IMG_CLI" "$H04_CLIENTE"
  "${K[@]}" delete namespace sr-h04-prep --wait=false </dev/null >/dev/null 2>&1 || true
  seccion "6. Datos para explicar el paso 9 (informativo)"
  local sgp; sgp="$("${K[@]}" get --raw "/api/v1/nodes/$(n "$H04_PARADA")/proxy/configz" </dev/null 2>/dev/null | python3 -c 'import json,sys; c=json.load(sys.stdin)["kubeletconfig"]; print(c.get("shutdownGracePeriod","0s"))' 2>/dev/null || echo '?')"
  dato "Kubelet de $(n "$H04_PARADA")" "shutdownGracePeriod=$sgp  ($([[ "$sgp" == 0s || "$sgp" == '?' ]] && echo 'apagado ordenado sin desalojo previo de pods' || echo 'el kubelet intenta cerrar los pods al apagar'))"
  local nmg; nmg="$("${K[@]}" -n kube-system get pod "kube-controller-manager-$(n cp1)" -o jsonpath='{.spec.containers[0].args}' </dev/null 2>/dev/null | grep -o 'node-monitor-grace-period=[^",]*' || true)"
  dato "kube-controller-manager" "${nmg:-node-monitor-grace-period por defecto (no se fija en RKE2)}"
  resumen && info "Siguiente: bash ~/repo/vm/h04.sh $GRUPO desplegar"
}

f_desplegar() {
  titulo "SmartRiberIA · Hito 04 · desplegar (paso 3) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1; seis_nodos
  if "${K[@]}" -n "$NS" get deploy web </dev/null >/dev/null 2>&1; then ko "La web ya está desplegada en $NS" "Para repetir desde cero: 'evidencias' (si interesa) y 'limpiar'"; fi
  kit_ok; parar_si_ko
  seccion "2. Destinos iniciales: solo $H04_INICIALES"
  local nn; for nn in $(nodos_con_etq); do
    [[ " $(lista_nodos "$H04_INICIALES") " == *" $nn "* ]] && continue
    "${K[@]}" label node "$nn" "$ETQ-" </dev/null >/dev/null && info "Retirada la etiqueta de una prueba anterior en $nn"
  done
  "${K[@]}" label node $(lista_nodos "$H04_INICIALES") "$ETQ=true" --overwrite </dev/null >/dev/null
  [[ "$(nodos_con_etq)" == "$(lista_nodos "$H04_INICIALES")" ]] && ok "Etiqueta $ETQ solo en: $(nodos_con_etq)" || ko "La etiqueta está en: '$(nodos_con_etq)'"
  parar_si_ko
  seccion "3. Aplicar la web y esperar a las tres réplicas"
  if "${K[@]}" apply -f "$KIT/h04-web.yaml" </dev/null; then ok "h04-web.yaml aplicado"; else ko "No se pudo aplicar h04-web.yaml"; parar_si_ko; fi
  if "${K[@]}" -n "$NS" rollout status deployment/web --timeout=5m </dev/null; then ok "Deployment web completo"; else ko "La web no terminó en 5 min" "kubectl -n $NS get pods -o wide ; kubectl -n $NS describe pod <pod Pending>"; fi
  seccion "4. Reparto: una réplica en cada agente"
  cmd_bloque -n "$NS" get pods -o wide
  local en; en="$(listos_en)"
  [[ "$en" == "$(lista_nodos "$H04_INICIALES")" ]] && ok "Tres réplicas listas en tres PCs distintos: $en" || ko "Réplicas listas en: '$en' (esperado: $(lista_nodos "$H04_INICIALES"))"
  local ne; ne="$(eps | awk '$2==1' | wc -l)"
  (( ne == 3 )) && ok "El Service web tiene 3 endpoints listos" || ko "El Service web tiene $ne endpoints listos (esperados 3)"
  (( N_KO == 0 )) && marca DESP "web desplegada: $(webpods | awk '{sub(/^g[0-9]-/,"",$2); printf "%s=%s ", $2, $1}')"
  resumen && info "Siguiente: bash ~/repo/vm/h04.sh $GRUPO cliente"
}

f_cliente() {
  titulo "SmartRiberIA · Hito 04 · cliente (paso 4) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  "${K[@]}" -n "$NS" get deploy web </dev/null >/dev/null 2>&1 && ok "La web está desplegada" || { ko "Primero: h04.sh $GRUPO desplegar"; parar_si_ko; }
  seccion "2. Cliente en $(n "$H04_CLIENTE")"
  local fich="$KIT/h04-cliente-grupo.yaml"
  if "${K[@]}" -n "$NS" get pod cliente </dev/null >/dev/null 2>&1; then
    info "El cliente ya existe: no se vuelve a crear"
  else
    sed "s/__CP1__/$(n "$H04_CLIENTE")/g" "$KIT/h04-cliente.yaml" > "$fich"
    grep -q '__CP1__' "$fich" && { ko "Queda el marcador __CP1__ sin sustituir en $fich"; parar_si_ko; }
    ok "Generado $fich (__CP1__ → $(n "$H04_CLIENTE"))"
    "${K[@]}" apply -f "$fich" </dev/null >/dev/null && ok "Cliente aplicado" || ko "No se pudo aplicar $fich"
  fi
  if "${K[@]}" -n "$NS" wait --for=condition=Ready pod/cliente --timeout=5m </dev/null >/dev/null 2>&1; then ok "Cliente Ready"; else ko "El cliente no está Ready en 5 min" "kubectl -n $NS describe pod cliente"; parar_si_ko; fi
  local nodo; nodo="$("${K[@]}" -n "$NS" get pod cliente -o jsonpath='{.spec.nodeName}' </dev/null)"
  [[ "$nodo" == "$(n "$H04_CLIENTE")" ]] && ok "El cliente corre en $nodo (el nodo que no se apaga)" || ko "El cliente corre en $nodo (esperado $(n "$H04_CLIENTE"))"
  seccion "3. Respuestas por el nombre del Service"
  info "Esperando 15 s para tener varias peticiones…"; sleep 15
  local lg; lg="$("${K[@]}" -n "$NS" logs cliente --since=30s </dev/null 2>&1 || true)"
  bloque "kubectl -n $NS logs cliente --since=30s (últimas 6)" <<<"$(tail -6 <<<"$lg")"
  local nok ner vis; nok="$(grep -c 'nodo=' <<<"$lg" || true)"; ner="$(grep -c 'ERROR' <<<"$lg" || true)"
  vis="$(grep -o 'nodo=[^ ]*' <<<"$lg" | sort -u | sed 's/nodo=//' | xargs || true)"
  (( nok >= 3 )) && ok "$nok respuestas con pod y nodo en 30 s" || ko "Solo $nok respuestas correctas en 30 s" "kubectl -n $NS logs cliente --tail=20"
  (( ner == 0 )) && ok "Sin errores en las peticiones" || aviso "$ner peticiones con ERROR en 30 s" "Anótalo: la web debería estar estable en este punto"
  info "Nodos que han respondido: ${vis:-ninguno} (no se exige turno exacto ni frecuencia idéntica)"
  (( N_KO == 0 )) && marca CLI "cliente en $nodo; responden: $vis"
  resumen && info "Siguiente: bash ~/repo/vm/h04.sh $GRUPO borrar   (el alumno de $H04_BORRADO verifica)"
}

f_borrar() {
  titulo "SmartRiberIA · Hito 04 · borrar (pasos 5-6) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  local en; en="$(listos_en)"
  [[ "$en" == "$(lista_nodos "$H04_INICIALES")" ]] && ok "Tres réplicas listas en $en" || ko "Réplicas listas en '$en' (esperado $(lista_nodos "$H04_INICIALES"))"
  [[ "$(nodos_con_etq)" == "$(lista_nodos "$H04_INICIALES")" ]] && ok "$(n "$H04_RESERVA") aún NO es destino (el sustituto debe volver a $(n "$H04_BORRADO"))" \
    || ko "La etiqueta está en '$(nodos_con_etq)'" "El borrado se hace ANTES de 'reserva'"
  "${K[@]}" -n "$NS" get pod cliente </dev/null >/dev/null 2>&1 && ok "El cliente está registrando peticiones" || ko "Falta el cliente: h04.sh $GRUPO cliente"
  parar_si_ko
  seccion "2. Borrar solo el pod de $(n "$H04_BORRADO")"
  local viejo nuevo t0 t1
  viejo="$(webpods | awk -v nd="$(n "$H04_BORRADO")" '$2==nd {print $1}' | xargs)"
  [[ -n "$viejo" && "$viejo" != *" "* ]] && ok "Pod seleccionado: $viejo (en $(n "$H04_BORRADO"))" || { ko "Se esperaba exactamente un pod web en $(n "$H04_BORRADO") y hay: '${viejo}'"; parar_si_ko; }
  t0=$(date +%s); marca B0 "se borra $viejo en $(n "$H04_BORRADO")"
  "${K[@]}" -n "$NS" delete pod "$viejo" --timeout=120s </dev/null && ok "Pod $viejo borrado" || ko "No se pudo borrar $viejo"
  "${K[@]}" -n "$NS" rollout status deployment/web --timeout=5m </dev/null >/dev/null 2>&1 && ok "El Deployment vuelve a tener 3 réplicas disponibles" || ko "El Deployment no se repuso en 5 min" "kubectl -n $NS get pods -o wide"
  t1=$(date +%s)
  nuevo="$(webpods | awk -v nd="$(n "$H04_BORRADO")" -v v="$viejo" '$2==nd && $4==1 && $1!=v {print $1}' | xargs)"
  if [[ -n "$nuevo" ]]; then ok "Sustituto $nuevo listo en $(n "$H04_BORRADO") (≈$((t1 - t0)) s desde el borrado)"; marca B1 "sustituto $nuevo Ready en $(n "$H04_BORRADO") (≈$((t1 - t0)) s)"
  else ko "No hay sustituto listo en $(n "$H04_BORRADO")" "kubectl -n $NS get pods -o wide ; kubectl -n $NS get events --sort-by=.lastTimestamp | tail"; fi
  webpods | awk -v v="$viejo" '$1==v' | grep -q . && ko "El pod antiguo $viejo sigue existiendo" || ok "El pod antiguo $viejo ya no existe"
  seccion "3. El Service conserva su identidad y actualiza sus endpoints"
  cmd_bloque -n "$NS" get endpointslices -l kubernetes.io/service-name=web -o wide
  local ep; ep="$(eps | awk '$2==1 {print $4}' | sort | xargs)"
  [[ " $ep " == *" $nuevo "* && " $ep " != *" $viejo "* ]] && ok "Endpoints listos: $ep (entra el sustituto, sale el antiguo)" || ko "Endpoints listos: '$ep'"
  seccion "4. Peticiones de los últimos 3 minutos"
  local lg ner; lg="$("${K[@]}" -n "$NS" logs cliente --since=3m </dev/null 2>&1 || true)"
  ner="$(grep -c ERROR <<<"$lg" || true)"
  info "Respuestas: $(grep -c 'nodo=' <<<"$lg" || true) · errores observados: $ner (se registra lo que haya: no se promete continuidad absoluta)"
  (( ner > 0 )) && bloque "Errores observados" <<<"$(grep ERROR <<<"$lg" | head -5)"
  resumen && info "Siguiente: bash ~/repo/vm/h04.sh $GRUPO reserva"
}

f_reserva() {
  titulo "SmartRiberIA · Hito 04 · reserva (paso 7) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  local en; en="$(listos_en)"
  [[ "$en" == "$(lista_nodos "$H04_INICIALES")" ]] && ok "Réplicas en $en" || ko "Réplicas listas en '$en' (esperado $(lista_nodos "$H04_INICIALES"))" "Repite 'borrar' o revisa antes de añadir la reserva"
  parar_si_ko
  seccion "2. Habilitar $(n "$H04_RESERVA") como destino de reserva"
  "${K[@]}" label node "$(n "$H04_RESERVA")" "$ETQ=true" --overwrite </dev/null >/dev/null
  local esp; esp="$(lista_nodos "$H04_INICIALES $H04_RESERVA")"
  [[ "$(nodos_con_etq)" == "$esp" ]] && ok "Cuatro destinos elegibles: $esp" || ko "Destinos con la etiqueta: '$(nodos_con_etq)' (esperados $esp)"
  sleep 3
  [[ "$(listos_en)" == "$(lista_nodos "$H04_INICIALES")" ]] && ok "La etiqueta nueva no mueve las réplicas: siguen en $(listos_en)" || ko "Las réplicas están en '$(listos_en)'"
  cmd_bloque -n "$NS" get pods -o wide
  (( N_KO == 0 )) && marca RES "$(n "$H04_RESERVA") habilitado como reserva"
  resumen && info "Siguiente: abre 2 terminales a cp1 → (1) bash ~/repo/vm/h04.sh $GRUPO vigilar  (2) kubectl -n $NS logs -f cliente ; y luz verde a $H04_PARADA para apagar"
}

f_vigilar() {
  titulo "SmartRiberIA · Hito 04 · vigilar (pasos 8-10) · g$GRUPO" "Desde $H · $(date '+%F %T %Z') · Ctrl+C para terminar"
  seccion "1. Punto de partida"; base servidor
  local W; W="$(n "$H04_PARADA")"
  [[ "$(nodos_con_etq)" == "$(lista_nodos "$H04_INICIALES $H04_RESERVA")" ]] && ok "Reserva habilitada ($(n "$H04_RESERVA"))" || ko "Antes: h04.sh $GRUPO reserva"
  local rdy; rdy="$(nodos | awk -v w="$W" '$1==w {print $2}')"
  [[ "$rdy" == True ]] && ok "$W Ready: aún no se ha apagado" || aviso "$W ya está Ready=$rdy al empezar" "Se registra a partir de ahora; la hora de inicio de la parada (T0) la da el HOST de $H04_PARADA"
  local pw; pw="$(webpods | awk -v w="$W" '$2==w && $5==0 {print $1}' | head -1)"
  if [[ -n "$pw" ]]; then
    dato "Réplica en $W" "$pw"
    dato "Tolerancias NoExecute" "$("${K[@]}" -n "$NS" get pod "$pw" -o json </dev/null 2>/dev/null | "${PY[@]}" tol || echo '?')"
    info "Esperado: ≈ tiempo de detección (el nodo deja de enviar latidos) + tolerationSeconds de unreachable, más la programación del sustituto"
  fi
  parar_si_ko
  set +e   # bucle largo: un Ctrl+C o un fallo puntual de kubectl no debe cortar el registro
  seccion "2. Registro de cambios (también en $CRONO)"
  info "Solo se imprime cuando algo cambia. Termina solo al volver a seis nodos Ready y tres réplicas; o con Ctrl+C."
  local fin=0; trap 'fin=1' INT
  local pr_n="" pr_t="" pr_ep="" t1="" t2="" t3="" lim=$(( $(date +%s) + 2700 )) tick=0
  declare -A PST=()
  marca VIG "inicio de la vigilancia ($W Ready=$rdy)"
  while (( fin == 0 )) && (( $(date +%s) < lim )); do
    local tab rd tt ep pods nm nd fa li bo key
    tab="$(nodos)"; rd="$(awk -v w="$W" '$1==w {print $2}' <<<"$tab")"; tt="$(awk -v w="$W" '$1==w {print $3}' <<<"$tab")"
    if [[ "$rd" != "$pr_n" ]]; then
      if [[ "$pr_n" == True && "$rd" != True && -z "$t1" ]]; then
        t1="$(utc)"; marca T1 "$W Ready=$rd (el control plane deja de recibir sus latidos)"
        local lat; lat="$("${K[@]}" -n kube-node-lease get lease "$W" -o jsonpath='{.spec.renewTime}' </dev/null 2>/dev/null || true)"
        [[ -n "$lat" ]] && marca "T0~" "último latido (Lease) de $W: $lat"
      elif [[ -n "$t1" && "$rd" == True && -z "$t3" ]]; then t3="$(utc)"; marca T3 "$W vuelve a Ready"
      elif [[ -n "$pr_n" ]]; then marca NODO "$W Ready=$rd"; fi
      pr_n="$rd"
    fi
    [[ "$tt" != "$pr_t" ]] && { [[ -n "$pr_t" || "$tt" != "-" ]] && marca TAINT "$W taints: $tt"; pr_t="$tt"; }
    ep="$(eps | awk '$2==1 {print $3}' | sed "s/^g$GRUPO-//" | sort | xargs)"
    [[ "$ep" != "$pr_ep" ]] && { [[ -n "$pr_ep" ]] && marca EP "endpoints listos en: ${ep:-ninguno}"; pr_ep="$ep"; }
    pods="$(webpods)"
    while read -r nm nd fa li bo _; do
      [[ -z "$nm" ]] && continue
      key="$nd|$fa|$li|$bo"
      if [[ -z "${PST[$nm]:-}" ]]; then
        if [[ -n "${PST[__init]:-}" ]]; then
          if [[ "$li" == 1 && -n "$t1" && -z "$t2" && "$nd" != "$W" ]]; then t2="$(utc)"; marca T2 "sustituta $nm Ready en $nd"
          else marca POD "nuevo pod $nm → ${nd} ($fa)"; fi
        fi
      elif [[ "${PST[$nm]}" != "$key" ]]; then
        IFS='|' read -r ond ofa oli obo <<<"${PST[$nm]}"
        [[ "$obo" == 0 && "$bo" == 1 ]] && marca DESAL "$nm (en $nd) marcado para borrar: desalojo"
        [[ "$ond" != "$nd" && "$nd" != "-" ]] && marca POD "$nm programado en $nd"
        if [[ "$oli" == 0 && "$li" == 1 ]]; then
          if [[ -n "$t1" && -z "$t2" && "$nd" != "$W" ]]; then t2="$(utc)"; marca T2 "sustituta $nm Ready en $nd"; else marca POD "$nm Ready en $nd"; fi
        fi
        [[ "$oli" == 1 && "$li" == 0 && "$bo" == 0 ]] && marca POD "$nm deja de estar Ready (en $nd)"
      fi
      PST[$nm]="$key"
    done <<<"$pods"
    for nm in "${!PST[@]}"; do [[ "$nm" == __init ]] && continue; grep -q "^$nm " <<<"$pods" || { marca POD "$nm eliminado definitivamente"; unset "PST[$nm]"; }; done
    PST[__init]=1
    # condición de fin: hubo parada y vuelta, seis Ready, tres réplicas listas y nada en borrado
    if [[ -n "$t3" ]] && (( $(awk '$2=="True"' <<<"$tab" | wc -l) == 6 )) && (( $(awk '$4==1 && $5==0' <<<"$pods" | wc -l) == 3 )) && ! awk '$5==1' <<<"$pods" | grep -q .; then
      marca FIN "seis nodos Ready y tres réplicas listas"; break
    fi
    tick=$((tick + 1)); (( tick % 15 == 0 )) && printf '  %s… %s %s=%s · endpoints: %s%s\n' "$C_D" "$(utc)" "$W" "$rd" "${ep:-ninguno}" "$C_0"
    sleep 2 || true
  done
  trap - INT
  seccion "3. Marcas registradas"
  bloque "$CRONO" <<<"$(cat "$CRONO")"
  [[ -n "$t1" ]] && ok "T1 registrado ($t1)" || aviso "No se registró T1 (¿no se llegó a apagar $W?)"
  [[ -n "$t2" ]] && ok "T2 registrado ($t2)" || aviso "No se registró T2: sustituta aún no lista (no forzar: anotad el estado y sus tolerancias)"
  [[ -n "$t3" ]] && ok "T3 registrado ($t3)" || aviso "No se registró T3: $W aún no ha vuelto"
  [[ -n "$t1" && -n "$t2" ]] && info "T1 → T2: $(( $(date -ud "$t2" +%s) - $(date -ud "$t1" +%s) )) s"
  resumen; info "Siguiente: bash ~/repo/vm/h04.sh $GRUPO recuperar"
}

f_recuperar() {
  titulo "SmartRiberIA · Hito 04 · recuperar (paso 10) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  local W; W="$(n "$H04_PARADA")"
  info "Esperando a que $W esté Ready (máx. 10 min)…"
  "${K[@]}" wait --for=condition=Ready "node/$W" --timeout=10m </dev/null >/dev/null 2>&1 && ok "$W Ready" || ko "$W no volvió a Ready en 10 min" "En el HOST de $H04_PARADA: bash host/vm-parada.sh $GRUPO $H04_PARADA arrancar ; virsh domstate"
  "${K[@]}" -n "$NS" rollout status deployment/web --timeout=10m </dev/null >/dev/null 2>&1 && ok "Deployment web completo" || ko "El Deployment web no está completo"
  seccion "2. Seis nodos Ready"; seis_nodos
  seccion "3. Réplicas y endpoints"
  local lim=$(( $(date +%s) + 120 ))
  while webpods | awk '$5==1' | grep -q . && (( $(date +%s) < lim )); do sleep 3; done
  webpods | awk '$5==1' | grep -q . && aviso "Aún queda un pod en borrado: $(webpods | awk '$5==1{print $1" ("$2")"}')" || ok "No quedan pods en borrado (el de $W se ha limpiado)"
  local en; en="$(listos_en)"
  [[ "$(wc -w <<<"$en")" == 3 && "$(tr ' ' '\n' <<<"$en" | sort -u | wc -l)" == 3 ]] && ok "Tres réplicas listas en tres nodos distintos: $en" || ko "Réplicas listas en: '$en'"
  info "No es obligatorio que $W recupere su réplica: Kubernetes no redistribuye por recuperar un nodo"
  local ne; ne="$(eps | awk '$2==1' | wc -l)"; (( ne == 3 )) && ok "3 endpoints listos" || ko "$ne endpoints listos (esperados 3)"
  cmd_bloque -n "$NS" get pods -o wide
  seccion "4. Peticiones correctas"
  sleep 6
  local lg; lg="$("${K[@]}" -n "$NS" logs cliente --since=30s </dev/null 2>&1 || true)"
  local nok ner; nok="$(grep -c 'nodo=' <<<"$lg" || true)"; ner="$(grep -c ERROR <<<"$lg" || true)"
  (( nok >= 3 )) && ok "$nok respuestas correctas en los últimos 30 s" || ko "Solo $nok respuestas correctas en 30 s"
  (( ner == 0 )) && ok "Sin errores en los últimos 30 s" || aviso "$ner errores en los últimos 30 s"
  (( N_KO == 0 )) && marca REC "seis nodos Ready, réplicas en: $en"
  resumen && info "Siguiente: bash ~/repo/vm/h04.sh $GRUPO evidencias"
}

f_evidencias() {
  titulo "SmartRiberIA · Hito 04 · evidencias (paso 11) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  existe_ns && ok "El namespace $NS sigue existiendo (aún no se ha limpiado)" || { ko "El namespace $NS ya no existe: las evidencias tenían que guardarse antes de limpiar"; parar_si_ko; }
  seccion "2. Salidas pedidas por el enunciado"
  "${K[@]}" get nodes -o wide > "$EV/nodos-final.txt" </dev/null 2>&1 && ok "nodos-final.txt"
  "${K[@]}" -n "$NS" get pods -o wide > "$EV/pods-final.txt" </dev/null 2>&1 && ok "pods-final.txt"
  "${K[@]}" -n "$NS" logs cliente > "$EV/peticiones.txt" </dev/null 2>&1 && ok "peticiones.txt ($(wc -l < "$EV/peticiones.txt") líneas)"
  "${K[@]}" -n "$NS" get events --sort-by=.lastTimestamp > "$EV/eventos.txt" </dev/null 2>&1 && ok "eventos.txt"
  seccion "3. Complementos"
  "${K[@]}" -n "$NS" get endpointslices -l kubernetes.io/service-name=web -o wide > "$EV/endpoints-final.txt" </dev/null 2>&1 && ok "endpoints-final.txt"
  "${K[@]}" get nodes -L "$ETQ" > "$EV/destinos-final.txt" </dev/null 2>&1 && ok "destinos-final.txt (qué nodos eran elegibles)"
  local T1 T2 T3; T1="$(awk '$2=="T1"{print $1; exit}' "$CRONO" 2>/dev/null)"; T2="$(awk '$2=="T2"{print $1; exit}' "$CRONO" 2>/dev/null)"; T3="$(awk '$2=="T3"{print $1; exit}' "$CRONO" 2>/dev/null)"
  "${PY[@]}" peticiones "$EV/peticiones.txt" "${T1:--}" "${T2:--}" "${T3:--}" > "$EV/peticiones-resumen.txt" 2>&1 && ok "peticiones-resumen.txt (respuestas y errores por tramo)"
  bloque "Resumen de peticiones" < "$EV/peticiones-resumen.txt"
  seccion "4. Marcas de tiempo (todas en UTC)"
  [[ -s "$CRONO" ]] && bloque "cronologia.txt" < "$CRONO" || aviso "No hay cronología: ¿se ejecutó 'vigilar'?"
  local m; for m in DESP CLI B0 B1 RES T1 T2 T3 REC; do
    grep -q "  $m " "$CRONO" 2>/dev/null && ok "Marca $m registrada" || aviso "Falta la marca $m" "Anótala a mano en el informe si se observó de otra forma"
  done
  info "T0 (inicio de la parada y VM apagada) lo registra el HOST de $H04_PARADA: ~/smartriberia/evidencias/h04_parada_*.txt"
  seccion "5. Sin secretos"
  local s; s="$(grep -rlP '(?<!sha256:)\b[0-9a-f]{64}\b|K10[0-9a-f]{20}' "$EV" 2>/dev/null | xargs || true)"
  [[ -z "$s" ]] && ok "Ninguna evidencia contiene un token" || ko "Posible secreto en: $s" "Revísalo y quítalo antes de publicar"
  bloque "Ficheros en $EV" <<<"$(ls -la "$EV")"
  resumen && info "Revisad las evidencias. Después: bash ~/repo/vm/h04.sh $GRUPO limpiar   ·   En el HOST: scp -r iabd@${MGMT_PREFIJO}.11:evidencias/h04 ~/smartriberia/evidencias/"
}

f_limpiar() {
  titulo "SmartRiberIA · Hito 04 · limpiar (paso 12) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  local f; for f in nodos-final.txt pods-final.txt peticiones.txt eventos.txt; do
    [[ -s "$EV/$f" ]] && ok "Evidencia guardada: $f" || ko "Falta $EV/$f" "Primero: bash ~/repo/vm/h04.sh $GRUPO evidencias"
  done
  parar_si_ko
  seccion "2. Borrar solo el material del hito"
  if existe_ns; then "${K[@]}" delete namespace "$NS" --timeout=3m </dev/null && ok "Namespace $NS borrado" || ko "No se pudo borrar $NS"; else info "El namespace $NS ya no existía"; fi
  local con; con="$(nodos_con_etq)"
  [[ -n "$con" ]] && "${K[@]}" label node $con "$ETQ-" </dev/null >/dev/null
  [[ -z "$(nodos_con_etq)" ]] && ok "Etiqueta $ETQ retirada de todos los nodos" || ko "Aún tienen la etiqueta: $(nodos_con_etq)"
  existe_ns && ko "El namespace $NS sigue existiendo" || ok "No queda el namespace $NS"
  cmd_bloque get nodes -o wide
  (( N_KO == 0 )) && marca LIMP "namespace $NS y etiqueta $ETQ retirados"
  resumen
}

f_estado() {
  titulo "SmartRiberIA · Hito 04 · estado · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  cmd_bloque get nodes -L "$ETQ"
  existe_ns && { cmd_bloque -n "$NS" get pods -o wide; cmd_bloque -n "$NS" get endpointslices -l kubernetes.io/service-name=web -o wide; } || info "No existe el namespace $NS"
  [[ -s "$CRONO" ]] && bloque "Cronología" < "$CRONO"
}

main() { source "$REPO/lib/ui.sh"; "f_$FASE"; }

if [[ "$FASE" == vigilar ]]; then
  # sin tubería: Ctrl+C termina la vigilancia de forma ordenada y la cronología ya está escrita en su fichero
  main; RC=$?; exit "$RC"
fi
set +e
main 2>&1 | tee "$EVID.raw"; RC=${PIPESTATUS[0]}
sed 's/\x1b\[[0-9;]*m//g' "$EVID.raw" > "$EVID" && rm -f "$EVID.raw"
echo "  • Evidencia guardada en: $EVID"
exit "$RC"
