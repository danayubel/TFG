# Instrucciones de instalación y uso

Marketplace de energía renovable sobre Hyperledger Fabric 2.5.7. Estas instrucciones permiten
levantar la red completa (3 organizaciones, 3 orderers Raft, chaincode `energy`) y la aplicación
web en un único equipo, y repetir las pruebas descritas en la memoria.

## 1. Requisitos

- Ubuntu 20.04 o posterior (equipo físico o máquina virtual; probado en 20.04). Mínimo 2 núcleos y 4 GB de RAM;
  recomendado 4 núcleos y 8 GB. Unos 15 GB libres en disco.
- Docker Engine 20.10 o superior con el plugin `docker compose` (versión 2). La guía oficial es
  <https://docs.docker.com/engine/install/ubuntu/>. Después hay que añadir el usuario al grupo
  `docker` y volver a iniciar sesión:

  ```bash
  sudo usermod -aG docker $USER
  ```

- `curl` y `unzip` (o `git`).
- Node.js 18 o superior, solo si se quieren repetir las pruebas de rendimiento con Caliper.

La aplicación web corre en su propio contenedor, así que no hace falta instalar Node.js para usarla.

## 2. Obtener el código

Descomprimir `TFG_codigo.zip` (o clonar el repositorio) y entrar en la carpeta:

```bash
unzip TFG_codigo.zip -d TFG && cd TFG
```

## 3. Binarios de Fabric

Los scripts usan `cryptogen`, `configtxgen` y `peer`. Se descargan una sola vez en `bin/`:

```bash
curl -sSL -o /tmp/fabric.tgz https://github.com/hyperledger/fabric/releases/download/v2.5.7/hyperledger-fabric-linux-amd64-2.5.7.tar.gz
tar -xzf /tmp/fabric.tgz bin && rm /tmp/fabric.tgz
```

## 4. Levantar la red y la aplicación

```bash
chmod +x network/scripts/*.sh
./network/scripts/00_prereqs.sh            # comprueba requisitos y descarga las imágenes de Fabric
./network/scripts/10_generate_artifacts.sh # certificados (cryptogen), bloque génesis y transacción del canal
./network/scripts/20_network_up.sh         # 3 orderers, 3 peers y el contenedor tools
./network/scripts/25_wait_peers.sh         # espera a que los peers respondan
./network/scripts/30_create_channel.sh     # canal marketplace, unión de los peers y anchor peers
./network/scripts/40_deploy_chaincode.sh   # empaqueta, instala, aprueba y confirma energy 2.0
./network/scripts/50_invoke_query.sh       # prueba rápida: cuentas, oferta y compra
./network/scripts/60_init_app.sh           # aplicación web
```

La primera vez tarda unos 10 minutos, porque descarga las imágenes de Fabric (unos 2 GB). Las
siguientes, uno o dos minutos. Cada script termina con una línea en verde si todo ha ido bien.

Para comprobar el estado:

```bash
docker compose -f network/docker/docker-compose.yaml --profile app ps
```

Deben aparecer `orderer1`, `orderer2`, `orderer3`, los tres `peer0.*` y `app` como `healthy`.

## 5. Usar la aplicación

Abrir <http://localhost:5173> en el navegador del mismo equipo. Si la red corre en una máquina
virtual, usar su IP: `http://<IP de la VM>:5173` (la IP se ve con `hostname -I`).

Recorrido básico:

1. **Resumen**: muestra las cuentas de prueba `buyer1`, `seller1` y `client1`. Con *Nuevo usuario*
   se crean más, indicando el rol (buyer, seller o client) y el saldo inicial.
2. **Nueva oferta**: un vendedor (`seller1` o una cuenta client) publica energía con su tipo,
   cantidad, precio por kWh y, opcionalmente, una referencia de origen.
3. **Ofertas**: un comprador (`buyer1` o una cuenta client) compra parte de una oferta con
   *Comprar*. Los saldos se actualizan en el Resumen.
4. **Nueva demanda**: un comprador indica cuánta energía quiere y el precio máximo; la aplicación
   la cubre automáticamente con las ofertas compatibles más baratas.
5. **Historial**: con el identificador de una oferta o de una operación se ve su histórico
   completo tal y como quedó en el ledger (cada versión con su identificador de transacción).

La aplicación no tiene inicio de sesión: es un prototipo y firma cada operación con la identidad
de la organización de la cuenta afectada (apartado 6.3.3 de la memoria).

## 6. Pruebas

Pruebas unitarias del chaincode (41), sin necesidad de red y sin instalar Go:

```bash
docker run --rm -v "$PWD/chaincode/energy":/src -w /src -e GOFLAGS=-mod=vendor hyperledger/fabric-ccenv:2.5 go test -cover ./...
```

Latencia de commit, estabilidad de Raft y uso de recursos (30 transacciones):

```bash
./network/scripts/perf_runner.sh
```

Rendimiento con Hyperledger Caliper (necesita Node.js 18):

```bash
cd caliper
npm install
npx caliper bind --caliper-bind-sut fabric:2.2   # solo la primera vez
npm run benchmark                                # resultados en consola y en report.html
cd ..
```

Tolerancia a fallos. Con la red en marcha se puede parar un orderer o un peer y seguir usando la
aplicación; al volver a arrancarlo recupera los bloques que le faltan:

```bash
docker stop orderer1.etsi.com      # Raft elige otro líder; la aplicación sigue funcionando
docker start orderer1.etsi.com
docker stop peer0.client.etsi.com  # las operaciones siguen con los otros dos peers
docker start peer0.client.etsi.com
```

## 7. Parar, reiniciar y empezar de cero

- Si se reinicia el equipo, los contenedores vuelven a arrancar solos y el ledger se conserva
  (está en volúmenes de Docker).
- Para parar la red sin perder datos: `docker compose -f network/docker/docker-compose.yaml --profile app stop`
  y para volver a arrancarla, el mismo comando con `start`.
- Para borrarlo todo (contenedores, volúmenes, certificados y artefactos) y empezar de cero:

  ```bash
  ./network/scripts/99_network_down.sh
  ```

  Después se vuelve a ejecutar la secuencia del apartado 4.

## 8. Problemas habituales

- **`permission denied` al usar Docker**: el usuario no está en el grupo `docker` o no ha vuelto a
  iniciar sesión después de añadirlo.
- **`No encuentro el comando 'cryptogen'`**: faltan los binarios del apartado 3 (deben quedar en `bin/`).
- **Puertos ocupados**: la red usa 7050, 8050, 9050, 7051, 8051, 9051 y 5173. Hay que liberarlos
  o parar otra red de Fabric que esté en marcha.
- **La aplicación no carga datos**: comprobar con `docker ps` que todo está `healthy` y revisar
  `docker logs app`. Si se ha reiniciado la red, volver a ejecutar `60_init_app.sh`.
- **Un script falla a mitad**: lo más rápido es `./network/scripts/99_network_down.sh` y repetir el
  apartado 4 desde el principio.

## 9. Estructura del código

```
app/                API REST (server.js) e interfaz web (public/index.html)
caliper/            pruebas de rendimiento con Hyperledger Caliper
chaincode/energy/   chaincode en Go, pruebas unitarias y dependencias (vendor)
config/             crypto-config.yaml, configtx.yaml, core.yaml y orderer.yaml
network/docker/     docker-compose.yaml
network/scripts/    scripts de despliegue numerados
```
