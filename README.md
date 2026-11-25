# Marketplace de energía renovable sobre Hyperledger Fabric

TFG del Grado en Ingeniería de las Tecnologías de Telecomunicación (ETSI, Universidad de Sevilla).

Mercado de energía entre pares en el que cada operación queda registrada en una red
Hyperledger Fabric y se puede rastrear con su histórico.

## Red

- Hyperledger Fabric 2.5.7, consenso Raft con 3 orderers (organización `OrdererMSP`, dominio `etsi.com`).
- 3 organizaciones con un peer cada una: `buyer.etsi.com`, `seller.etsi.com`, `client.etsi.com`.
- Canal `marketplace`.
- Política de endoso del canal: `MAJORITY Endorsement` (2 de las 3 organizaciones).
- World state en LevelDB (goleveldb). CouchDB está preparado en docker-compose con el perfil `couchdb`, pero no se usa.
- Material criptográfico generado con `cryptogen` (sin servidor Fabric CA).
- Chaincode `energy` en Go (`chaincode/energy`).
- API REST + interfaz web en Node.js/Express (`app/`), dentro del contenedor `app`.
- Cada orderer y cada peer guarda su ledger en un volumen de Docker, así que los datos se conservan aunque se recree el contenedor.
- La aplicación conoce los tres orderers y, si el peer de una organización no responde, usa los de las otras: sigue funcionando con un orderer o un peer caído.

## Requisitos

- Docker 20.10 o superior con el plugin `docker compose` 2.x, y el usuario en el grupo `docker`.
- Binarios de Fabric 2.5.7 (`configtxgen`, `cryptogen`, `peer`…) en `bin/` o en `~/fabric-samples/bin`:

  ```bash
  curl -sSL -o /tmp/fabric.tgz https://github.com/hyperledger/fabric/releases/download/v2.5.7/hyperledger-fabric-linux-amd64-2.5.7.tar.gz
  tar -xzf /tmp/fabric.tgz bin && rm /tmp/fabric.tgz
  ```

- `curl` y `git`. Node.js 18 en el host solo hace falta para Caliper.

## Despliegue

```bash
chmod +x network/scripts/*.sh
./network/scripts/00_prereqs.sh          # comprueba requisitos y descarga las imágenes de Fabric
./network/scripts/10_generate_artifacts.sh
./network/scripts/20_network_up.sh
./network/scripts/25_wait_peers.sh
./network/scripts/30_create_channel.sh
./network/scripts/40_deploy_chaincode.sh
./network/scripts/50_invoke_query.sh     # prueba rápida
./network/scripts/60_init_app.sh         # app en http://localhost:5173
```

Para apagar todo y borrar los artefactos generados:

```bash
./network/scripts/99_network_down.sh
```

Si se reinicia la máquina, los contenedores vuelven a arrancar solos. Si no, basta con:

```bash
docker compose -f network/docker/docker-compose.yaml --profile app up -d
./network/scripts/10_patch_hosts.sh
```

## Pruebas

- Unitarias del chaincode (sin red): `cd chaincode/energy && go test ./...`
  (sin Go instalado: `docker run --rm -v "$PWD":/src -w /src -e GOFLAGS=-mod=vendor hyperledger/fabric-ccenv:2.5 go test ./...`).
- Rendimiento con Caliper: ver `caliper/README.md`.
- Latencia de commit sin Caliper: `./network/scripts/perf_runner.sh`.

## Estructura

```
app/                API REST (server.js) e interfaz web (public/index.html)
caliper/            benchmark con Hyperledger Caliper
chaincode/energy/   chaincode en Go y sus tests
config/             configtx.yaml, crypto-config.yaml, core.yaml, orderer.yaml
network/docker/     docker-compose.yaml
network/scripts/    scripts de despliegue numerados
```

`config/crypto-config/`, `network/artifacts/` y `bin/` se generan y no se suben al repositorio.

## Problemas habituales

- Puertos ocupados: liberar 7050–9050, 7051, 8051, 9051 y 5173, o cambiarlos en docker-compose.
- La app no conecta: comprobar con `docker ps` que los contenedores están `healthy` y ver `docker logs app`.
