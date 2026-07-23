# Proyecto Hyperledger Fabric: Marketplace de Energía Renovable

Ubicación raíz: /home/daniel/TFGv11

Resumen:
- Fabric 2.5.x con etcdraft (3 orderers)
- 3 organizaciones peer: buyer.etsi.com, seller.etsi.com, client.etsi.com (1 peer por org)
- 1 organización de ordenación: orderer.etsi.com con 3 nodos (orderer1, orderer2, orderer3)
- Canal: marketplace
- Chaincode: Go (chaincode/energy)

Versiones recomendadas
- Fabric: 2.5.7
- Fabric CA: 1.5.11
- Go: 1.20.12
- Docker: 20.10+
- Docker Compose plugin: 2.x
- Node.js: 18.x (opcional para SDK)
- jq, curl, git

Limpieza (opcional, destructiva)
- Detener y eliminar contenedores/imágenes:
  docker stop $(docker ps -aq) 2>/dev/null || true
  docker rm $(docker ps -aq) 2>/dev/null || true
  docker rmi -f $(docker images -q) 2>/dev/null || true
- Eliminar artefactos previos del proyecto:
  rm -rf network/crypto-config network/artifacts
- Eliminar Go antiguo (si fuese necesario):
  sudo rm -rf /usr/local/go

Instalación de prerequisitos y binarios Fabric
1) Ejecuta:
   chmod +x network/scripts/*.sh
   ./network/scripts/00_prereqs.sh
   (esto instalará Go 1.20.12 y descargará binarios/imágenes de Fabric 2.5.7 y CA 1.5.11)

Generación de material criptográfico y artefactos de canal
2) Genera MSP/TLS y bloques/tx:
   ./network/scripts/10_generate_artifacts.sh

Levantar la red (orderers, peers, couchdb)
3) Arranca contenedores:
   ./network/scripts/20_network_up.sh

Crear canal y unir peers
4) Crear canal y unir peers (y anchors):
   ./network/scripts/30_create_channel.sh

Desplegar chaincode (lifecycle v2)
5) Empaquetar, instalar, aprobar y commitear:
   ./network/scripts/40_deploy_chaincode.sh

Pruebas rápidas
6) Invocar/consultar chaincode de muestra:
   ./network/scripts/50_invoke_query.sh

Apagar la red y limpiar
- Parar y eliminar contenedores/volúmenes:
  docker compose -f network/docker/docker-compose.yaml down -v
- Borrar artefactos:
  rm -rf network/crypto-config network/artifacts

Estructura principal
- config/
  - configtx.yaml
  - crypto-config.yaml
- network/
  - docker/docker-compose.yaml
  - scripts/*.sh
  - artifacts/ (se genera)
  - crypto-config/ (se genera)
- chaincode/energy/
  - go.mod
  - energy.go

Notas y compatibilidad
- Usamos cryptogen para simplificar (entorno dev). Para producción, usar Fabric-CA.
- Un solo OrdererOrg (orderer.etsi.com) con 3 nodos Raft (orderer1/2/3). Es más estable que múltiples OrdererOrgs.
- TLS habilitado end-to-end.
- CouchDB como state DB para cada peer.
- Asegura PATH a binarios tras 00_prereqs: export PATH="$PATH:$HOME/fabric-samples/bin"
- DNS: Docker Compose crea una red interna; no necesitas /etc/hosts salvo que ejecutes clientes fuera de docker. Si hace falta: 127.0.0.1 orderer1.etsi.com orderer2.etsi.com orderer3.etsi.com peer0.buyer.etsi.com peer0.seller.etsi.com peer0.client.etsi.com

Solución de problemas
- Si falla go build en chaincode por módulos, export GOPROXY=https://proxy.golang.org,direct
- Si el peer no arranca por puertos en uso, cambia los puertos en docker-compose o libera procesos.
- Si lifecycle se queda esperando aprobaciones, revisa CORE_PEER_* y MSP env de cada paso.



cd /home/daniel/TFGv11
chmod +x network/scripts/*.sh

docker compose -f network/docker/docker-compose.yaml -f network/docker/docker-compose.override.yaml down -v --remove-orphans
docker compose -f network/docker/docker-compose.yaml -f network/docker/docker-compose.override.yaml up -d

TIMEOUT=30 ./network/scripts/25_wait_peers.sh
SKIP_ANCHORS=1 ./network/scripts/30_create_channel.sh
./network/scripts/40_deploy_chaincode.sh
./network/scripts/50_invoke_query.sh