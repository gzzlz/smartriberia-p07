# SmartRiberIA - infraestructura reproducible (P07)

Regla: lo único que cambia entre grupos es `grupos/gN.env`. Todo lo demás es común.
G2 y G3 solo ejecutan versiones etiquetadas (`p07-h01`, `p07-h02`, `p07-h03`, ...). Nada se arregla a mano:
se corrige aquí, se etiqueta y se vuelve a ejecutar.

## Estructura
| Ruta | Qué es |
|---|---|
| `lib/ui.sh` | Salida visual común: colores, `[ OK ]` / `[ KO ]` / `[AVISO]` y resumen |
| `lib/puesto.sh` | **Regla única** que calcula hostname, IP y MACs a partir de grupo y puesto |
| `vm/comprobar-hito01.sh` | Comprobación del hito 01 dentro de la VM; guarda la evidencia en `~/evidencias/` |
| `grupos/comun.env` | Imagen fijada, recursos, red del aula, NTP, red de gestión, puestos |
| `grupos/g1.env` ... `g3.env` | `IP_BASE` del grupo, CIDR de pods/servicios, nombre e ID de Cilium |
| `host/crear-red-mgmt.sh` | Red aislada `rke2-mgmt` (192.168.200.0/24) para entrar a la VM desde su PC |
| `host/descargar-rke2.sh` | Hito 02: descarga y verifica (SHA-256) los artefactos air-gap de la versión fijada de RKE2 |
| `host/crear-token.sh` | Hito 02: genera el token del grupo (solo el piloto); fuera del repositorio |
| `host/enviar-a-vm.sh` | Envía a la VM el repositorio, los artefactos y el token |
| `vm/preparar-nodo.sh` | Hito 02: módulos, sysctl y networkd para RKE2 + Cilium |
| `vm/instalar-rke2.sh` | Hito 02: genera config.yaml según el rol e instala RKE2 (con --dry-run) |
| `vm/comprobar-hito02.sh` | Hito 02: comprobación y evidencia del primer servidor |
| `host/token-cifrar.sh` | Hito 03: cifra el token del grupo (AES-256) para repartirlo sin enseñarlo; el piloto dicta la contraseña en voz alta |
| `host/token-importar.sh` | Hito 03: descifra el token recibido y lo instala solo si su huella coincide con `TOKEN_HUELLA` del grupo |
| `host/listo-para-unirse.sh` | Hito 03: en un solo comando comprueba versión, token y artefactos y envía todo a la VM del puesto |
| `host/guardar-snapshot.sh` | Hito 03: snapshot de etcd de cp1 copiado fuera de la VM, más el token de recuperación (600, fuera de Git) |
| `vm/comprobar-red.sh` | Hito 03: ping, nombres y puertos hacia el resto del grupo, antes y después de unirse |
| `vm/comprobar-hito03.sh` | Hito 03: inventario, etcd, Cilium, un pod por nodo y petición por Service/DNS entre PCs; consciente del paso |
| `host/kit-h04.sh` | Hito 04: extrae el kit del profesor (sin `unzip`), lo revisa contra el enunciado y lo deja en `~/h04` de cp1 con SHA-256 verificado |
| `host/vm-parada.sh` | Hito 04: apagado ORDENADO y arranque de la VM acordada (solo w1), con confirmación y marcas T0 en UTC |
| `vm/h04.sh` | Hito 04: una fase por paso (previo, desplegar, cliente, borrar, reserva, vigilar, recuperar, evidencias, limpiar, estado) |
| `lib/h04.py` | Hito 04: interpreta el JSON de kubectl, valida el kit y resume las peticiones por tramos |
| `host/disco-ceph.sh` | Hito 05: segundo disco de 100 GiB para Ceph (qcow2 nuevo, apagado ordenado, virtio con serial `ceph-gN-<puesto>`, arranque y comprobación) |
| `host/descargar-rook.sh` | Hito 05: manifiestos oficiales de Rook de la versión fijada, verificados con `rook/<versión>.sha256`, a la VM cp1 |
| `host/kit-h05.sh` | Hito 05: kit del profesor (PVC y pod) revisado y enviado a `~/h05` de cp1 |
| `vm/disco-ceph.sh` | Hito 05: identifica el segundo disco dentro de la VM, solo lectura |
| `vm/h05.sh` | Hito 05: previo, turno, discos, instalar, ceph, escribir, leer, evidencias, estado |
| `rook/` | Hito 05: SHA-256 de los manifiestos de Rook y pool + StorageClass del proyecto |
| `host/crear-vm.sh` | Copia independiente del disco + semilla cloud-init + `virt-install` |

## Fuera del repositorio (en `~/smartriberia/`)
`imagenes/` (base + SHA512SUMS), `vms/` (discos y semillas), `secreto.env` (hash de la contraseña, chmod 600), `rke2/<versión>/` (artefactos), `token-gN.secreto` (token del grupo, chmod 600).

## Esquema de cada puesto (N = grupo, X = 1..6 para cp1..w3)
IP aula `172.30.101.(200+10N+X)/16` (G1 .211-216, G2 .221-226, G3 .231-236) · IP gestión `192.168.200.(10+X)` ·
MAC aula `52:54:00:00:0N:0X` · MAC gestión `52:54:00:00:0N:1X` · hostname `gN-<puesto>`

El router del aula solo encamina 172.30.101.0/24 (aunque el host tenga /16): por eso todas las VMs van en 101.x.

## Uso (en el host, sin sudo)
```bash
bash host/crear-red-mgmt.sh
bash host/crear-vm.sh <N> <puesto> --dry-run   # revisar
bash host/crear-vm.sh <N> <puesto>             # crear
```

## Hito 03 (ampliar el clúster)
`AUSENTES` en `grupos/gN.env` lista los puestos que aún no participan (G1: `w2`); todos los scripts los saltan.
`TOKEN_HUELLA` es la huella (no el token) con la que se verifica el token de cada grupo.
Orden: cp2 → cp3 → w1 → w3 (→ w2 cuando se incorpore). Tras cada nodo: `vm/comprobar-hito03.sh <g> cp1 <paso>`.

## Hito 04 (aplicación distribuida y recuperación)
Parte de los seis nodos (`AUSENTES=""`; g1-w2 se incorporó con `p07-h03.1`). Todo se ejecuta desde cp1 salvo el kit y la parada:
```
bash host/kit-h04.sh 1 ~/Descargas/SmartRiberIA_P07_Hito04_Kit.zip      # HOST de cp1
bash ~/repo/vm/h04.sh 1 previo|desplegar|cliente|borrar|reserva        # VM cp1, en orden
bash ~/repo/vm/h04.sh 1 vigilar                                         # VM cp1, durante la parada
bash host/vm-parada.sh 1 w1 parar   ...   bash host/vm-parada.sh 1 w1 arrancar   # HOST de w1
bash ~/repo/vm/h04.sh 1 recuperar|evidencias|limpiar                    # VM cp1
```
Evidencias en `~/evidencias/h04/` de cp1 (cronología común en `cronologia.txt`, todo en UTC).

## Hito 05 (persistencia con Rook-Ceph)
Rook `v1.21.4` + Ceph `v20.2.4`. Un segundo disco por VM (6 OSD), pool `datos-rbd` (réplica 3, dominio host) y StorageClass `smartriberia-rbd` (Retain, Immediate).
```
bash ~/repo/vm/h05.sh 1 previo                       # VM cp1
bash ~/repo/vm/h05.sh 1 turno <puesto>               # VM de un servidor, antes de cada disco (orden: w3 w2 w1 cp3 cp2 cp1)
bash host/disco-ceph.sh 1 <puesto>                   # HOST de ese alumno
bash ~/repo/vm/h05.sh 1 discos                       # los seis discos vistos desde cp1
bash host/descargar-rook.sh 1 ; bash ~/repo/vm/h05.sh 1 instalar     # HOST y VM de cp1
bash host/kit-h05.sh 1 <zip> ; bash ~/repo/vm/h05.sh 1 escribir|leer|evidencias
```
No hay fase de limpieza: Ceph, pool, StorageClass y PVC se conservan.
