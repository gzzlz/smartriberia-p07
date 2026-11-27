# SmartRiberIA · Laboratorio personal de Kubernetes (kit v9)

VM personal `lab-aNN` con un RKE2 de un solo nodo para probar y romper cosas sin tocar el
clúster del grupo. Validado en el aula F01 (17/11/2026). Guía completa: el PDF que acompaña a esta versión.

> No ejecutes nada de este kit en las VM del grupo (`gN-cpN`, `gN-wN`).

## Estructura

| Carpeta | Dónde se ejecuta | Contenido |
|---|---|---|
| `host/` | **HOST** (PC del aula, usuario iabd, sin sudo) | `h1`…`h8` e `ip-lab.sh` |
| `vm/` | **Dentro de la VM** `lab-aNN` | `v1`…`v3` (los copia `h6` a `~/lab-kit`) |
| `lib/` | Librerías | `ui.sh` (salida OK/KO), `lab-config.sh` (identidad y red), `artefactos.sh` (SHA-256 fijadas) |

Cada script comprueba que se ejecuta en su sitio y se detiene si no.

## Orden

| Paso | Comando | Dónde |
|---|---|---|
| 1 | `git clone --branch lab-v9 --depth 1 https://github.com/gzzlz/smartriberia-p07.git ~/smartriberia-lab-system/kit` | HOST |
| 2 | `bash host/h1-configurar.sh` (pregunta tu ID y tu mesa) | HOST |
| 3 | `bash host/h2-red-aislada.sh` (una vez por PC) | HOST |
| 4 | `bash host/h3-artefactos.sh` (una vez por PC; acepta una carpeta de USB como argumento) | HOST |
| 5 | `bash host/h4-comprobar-host.sh` | HOST |
| 6 | `bash host/h5-crear-vm.sh` | HOST |
| 7 | `ssh iabd@192.168.210.(100+mesa)` y validación del primer arranque | HOST → VM |
| 8 | `bash host/h6-enviar-a-vm.sh` | HOST |
| 9 | `bash ~/lab-kit/v1-instalar-rke2.sh` | VM |
| 10 | `bash ~/lab-kit/v2-comprobar.sh` | VM |
| 11 | `bash ~/lab-kit/v3-local-path.sh` | VM |
| 12 | `bash ~/lab-kit/v2-comprobar.sh` (comprobación final) | VM |
| 13-14 | `bash host/h7-punto-retorno.sh guardar` (apaga de forma ordenada) | HOST |
| 15-16 | `bash host/h7-punto-retorno.sh restaurar` · `h6 --solo-scripts` · `v2` · `h7 limpiar` | HOST / VM |

Otros: `h7-punto-retorno.sh estado`, `h8-borrar-vm.sh` (empezar de cero), `ip-lab.sh --esperar`.

## Configuración por alumno

Solo dos datos, guardados por `h1-configurar.sh` en `~/smartriberia-lab-system/lab.env` (fuera del repositorio):

| Variable | Valores | Deriva |
|---|---|---|
| `LAB_ID` | `a01` … `a18` (lo asigna el profesor) | VM `lab-aNN`, carpeta y MAC de las dos NIC |
| `LAB_MESA` | `1` … `99` | IP fija de `lan0` = `192.168.210.(100 + mesa)` |

## Red

| NIC | Red libvirt | Dirección | Uso |
|---|---|---|---|
| `nat0` | `default` (NAT, DHCP) | `192.168.122.x` | Solo Internet |
| `lan0` | `lab-aislada` (sin forward ni DHCP) | `192.168.210.(100+mesa)` | node-ip, API, certificados y SSH |

## Qué nunca sale de su sitio

- Token y `config.yaml` de RKE2 (600, en una carpeta 700 de root) y kubeconfig: solo dentro de la VM.
- `base-limpia`: solo en el host del alumno (700/600). No es una plantilla para otros.
- `lab.env`, artefactos, discos y evidencias: fuera del repositorio (ver `.gitignore`).

## Incidencias del kit original corregidas

1. `00-red-lab.sh` exige root → red `default` + red aislada creada sin sudo.
2. IP `192.168.210.10` fija → IP por mesa en `lan0`.
3. `NTPSynchronized` vale yes/no (buscaba `true`) → comparación correcta y plan B con la cabecera Date HTTP.
4. Traefik en v1.36 es DaemonSet → se detecta `ds/` o `deploy/`.
5. `kubectl wait` antes de registrar el nodo → bucle de espera.
6. `dnsutils:1.3` → `busybox:1.36`.
7. `libvirt-qemu` no atraviesa HOME → ACL `u:libvirt-qemu:x`.
8. Semilla cloud-init temporal → `seed.iso` propia.
9. `| grep -q` con pipefail (SIGPIPE) → comparaciones `[[ ]]`.
10. Sin provisionador de volúmenes → local-path v0.0.37 por defecto.
11. Sin salida OK/KO → `lib/ui.sh`.
12. `--graphics none` + osinfo genérico colgaba tras GRUB → debian13 + vídeo virtio.
13. local-path con imagen auxiliar sin versión → `busybox:1.36`.
14. Una NIC por DHCP → dos NIC (NAT + aislada con IP fija).
15. Pods `Running` pero no `Ready` tras arrancar → `v2` espera a `/readyz`, pods Ready y ServiceAccount.
16. Se daba por hecho que existían los artefactos de RKE2 → `h3` descarga, verifica o importa con SHA-256 fijadas.
17. Envío manual con variables (`KIT`, `ART`, `LAB_IP`) y bloques pegados en la VM → `h6-enviar-a-vm.sh` y guardas de ubicación.
18. Creación interrumpida dejaba restos → `h5` limpia lo creado si falla antes de definir la VM.
19. Recrear o cambiar de mesa a mano → `h8-borrar-vm.sh`; `h1` impide cambiar la mesa de una VM ya creada.
20. `disk.pre-restauracion.qcow2` bloqueaba la siguiente restauración → `h7 limpiar` y `h7 estado`.
