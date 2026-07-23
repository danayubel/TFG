# TFGv11 — Marketplace de Energía Renovable sobre Blockchain

## Documento de contexto completo (arquitectura, funcionamiento y razones de diseño)

Este documento describe **qué es** el proyecto, **cómo funciona** de principio a fin (backend, blockchain, frontend, scripts, tests) y **por qué** está construido así. No es un registro de cambios ni un historial de incidencias: es una fotografía completa y autocontenida del sistema tal como está hoy, pensada para que cualquiera (humano o modelo de lenguaje) pueda entender el proyecto entero sin necesitar contexto previo.

---

## 1. Qué es este proyecto y por qué existe

TFGv11 es un **Trabajo de Fin de Grado** de la **ETSI (Escuela Técnica Superior de Ingeniería) de la Universidad de Sevilla**, orientado al **departamento de Ingeniería Eléctrica / Energía de Potencia**. Implementa un **marketplace descentralizado de compraventa de energía renovable** sobre una blockchain permissioned (de permiso, no pública), con el objetivo de demostrar cómo una blockchain puede aportar **verificación y trazabilidad confiable** a las transacciones de energía entre productores y consumidores, sin depender de una autoridad central única.

La idea central del dominio: existen **vendedores** (generadores de energía renovable: eólica, fotovoltaica, hidráulica, biomasa), **compradores** (consumidores) y **clientes** (rol dual: pueden comprar y vender, modelando a los "prosumidores" — por ejemplo, alguien con paneles solares en su tejado que a veces genera excedente y a veces consume). Cada transacción de energía queda registrada de forma **inmutable** en el ledger, con un histórico completo consultable en cualquier momento — esa inmutabilidad y trazabilidad es precisamente la propuesta de valor que una blockchain aporta frente a una base de datos convencional, y es el hilo conductor que justifica todas las decisiones de arquitectura del proyecto.

No es un proyecto que persiga complejidad por sí misma: el alcance está deliberadamente acotado a lo que hace falta para demostrar el concepto (mercado + verificación + auditoría), sin construir infraestructura de nivel productivo (sin PKI por usuario, sin integración real con contadores inteligentes, sin oráculos).

---

## 2. Arquitectura general — visión de las tres capas

```
┌──────────────────────────────────────────────────────────────┐
│  CAPA 1 — FRONTEND                                            │
│  app/public/index.html                                        │
│  HTML + CSS + JavaScript vanilla (sin framework), un solo     │
│  fichero. Servido como estático por Express.                  │
└───────────────────────────┬────────────────────────────────────┘
                             │ HTTP REST (fetch, JSON) — /api/*
┌───────────────────────────▼────────────────────────────────────┐
│  CAPA 2 — BACKEND (gateway/API)                                │
│  app/server.js                                                 │
│  Node.js + Express + fabric-network SDK v2.2                   │
│  Traduce peticiones HTTP a invocaciones de chaincode Fabric     │
└───────────────────────────┬────────────────────────────────────┘
                             │ gRPC + TLS (fabric-network SDK)
┌───────────────────────────▼────────────────────────────────────┐
│  CAPA 3 — BLOCKCHAIN                                            │
│  Hyperledger Fabric 2.5.7                                       │
│  3 organizaciones peer (Buyer/Seller/Client) + 1 organización   │
│  orderer con 3 nodos Raft. Chaincode en Go: energy.go.          │
│  Estado del mundo en goleveldb embebido por peer.                │
└──────────────────────────────────────────────────────────────┘
```

**Por qué esta separación en tres capas:** es el patrón estándar para cualquier dApp sobre Hyperledger Fabric. Fabric no expone una API HTTP directamente — se invoca vía SDKs (Node.js, Go, Java) que hablan gRPC con los peers y el orderer. Por eso hace falta una capa intermedia (el backend) que actúe de **gateway**: recibe peticiones HTTP normales del navegador y las traduce a transacciones firmadas contra la red Fabric. El frontend nunca habla directamente con la blockchain — ni podría, porque necesitaría manejar certificados X.509, gRPC y TLS mutuo, cosas que no tienen sentido en un navegador sin una capa de wallet dedicada.

---

## 3. Capa blockchain — Hyperledger Fabric

### 3.1. Organizaciones y topología de red

| Organización | MSP ID | Peer | Puerto host |
|---|---|---|---|
| buyer.etsi.com | `BuyerMSP` | peer0.buyer.etsi.com | 7051 |
| seller.etsi.com | `SellerMSP` | peer0.seller.etsi.com | 8051 |
| client.etsi.com | `ClientMSP` | peer0.client.etsi.com | 9051 |
| etsi.com (orderer) | `OrdererMSP` | orderer1/2/3.etsi.com | 7050/8050/9050 |

Cada organización tiene exactamente **un peer**. Esto es una simplificación deliberada frente a un despliegue real (donde cada organización tendría varios peers por redundancia), justificada por el alcance de un TFG: lo que hay que demostrar es la existencia de **múltiples organizaciones independientes que deben ponerse de acuerdo** para validar una transacción (el concepto de "trust descentralizado"), no la tolerancia a fallos dentro de una misma organización.

- **Canal único**: `marketplace`. Todas las organizaciones participan del mismo canal; no hay necesidad de canales privados porque el dominio (mercado abierto de energía) no requiere confidencialidad entre participantes — al contrario, la transparencia de quién compra/vende qué es parte del valor del sistema.
- **Consenso**: `etcdraft` (Raft) con **3 nodos orderer**, tolerante a la caída de 1 nodo sin perder disponibilidad (quorum de 2 de 3). Raft se eligió sobre Solo (obsoleto, un único orderer sin tolerancia a fallos) precisamente para poder mostrar en la memoria un mecanismo de consenso real con tolerancia a fallos, sin la complejidad operativa de Kafka (el otro mecanismo histórico de Fabric, ya deprecado).
- **TLS de extremo a extremo**: todas las comunicaciones peer-peer, peer-orderer y cliente-peer/orderer van cifradas con TLS, usando certificados generados por `cryptogen`.
- **Política de endorsement del canal/chaincode**: `OR(BuyerMSP.peer, SellerMSP.peer, ClientMSP.peer)` — basta con que **una sola** de las tres organizaciones respalde (endorse) una transacción para que sea válida. Esto es intencionadamente laxo (una política real de mercado probablemente exigiría `AND` entre comprador y vendedor, o un quorum) porque el foco del TFG es la lógica de negocio y la trazabilidad, no el modelo de confianza entre organizaciones — con una política `OR`, cualquier peer puede validar cualquier transacción, lo que simplifica mucho el despliegue y las pruebas.

### 3.2. Material criptográfico

Generado con **`cryptogen`** (herramienta de desarrollo de Fabric que crea material criptográfico determinista a partir de un fichero de configuración YAML), **no** con Fabric-CA (la autoridad certificadora completa que permitiría inscripción dinámica de identidades). Esta es una decisión de alcance importante: `cryptogen` genera de golpe un conjunto fijo de identidades (un `Admin` y un conjunto de `User1`, `User2`... por organización) sin necesidad de levantar un servidor de CA ni gestionar un flujo de inscripción/revocación. Es la opción estándar para entornos de desarrollo y demos, y evita meses de trabajo adicional en gestión de identidades que no aportarían nada al objetivo del TFG.

- Ubicación real: `config/crypto-config/`
- Enlace simbólico de conveniencia: `network/crypto-config` → apunta al mismo directorio, para que los scripts que se ejecutan desde `network/` puedan referenciar las rutas de forma relativa sin duplicar material.
- Estructura estándar de cryptogen: `peerOrganizations/<org>/{msp,peers,users}` y `ordererOrganizations/etsi.com/{msp,orderers}`. Cada organización tiene una identidad `Admin@<org>` (usada como identidad "administrativa" para invocar el chaincode) con su certificado (`msp/signcerts/*.pem`) y clave privada (`msp/keystore/priv_sk`).

### 3.3. Estado del mundo (world state)

Cada peer mantiene su copia del **world state** en **goleveldb** (una base clave-valor embebida, sin proceso aparte). El `docker-compose` del proyecto también levanta contenedores CouchDB (`couchdb_buyer`, `couchdb_seller`, `couchdb_client`) pensados para poder activar rich queries en el futuro, pero **en el despliegue realmente en marcha los peers usan goleveldb** (`CORE_LEDGER_STATE_STATEDATABASE=goleveldb`), no CouchDB. Esto importa porque explica por qué el chaincode no usa `GetQueryResult` (la función de rich query que solo funciona con CouchDB) y en su lugar todas las funciones de listado hacen **full scan por rango de claves** filtrando por prefijo en memoria (ver 4.6).

---

## 4. Chaincode — `chaincode/energy/energy.go`

Escrito en **Go**, usando el framework **`fabric-contract-api-go`** (la forma moderna y recomendada de escribir chaincode en Fabric 2.x, frente a la API de bajo nivel `shim.Chaincode`). Este framework permite definir un `struct Contract` embebiendo `contractapi.Contract`, y cada método público del struct se convierte automáticamente en una función invocable del chaincode — de ahí que todas las invocaciones lleven el prefijo `Contract:` (p. ej. `Contract:CreateOffer`), que es la convención con la que `contractapi` cualifica el nombre del contrato dentro del chaincode.

### 4.1. Modelo de datos

Todos los objetos se serializan como JSON en el ledger, bajo claves con prefijo por tipo:

| Tipo | Clave (`acctKey`, etc.) | Campos |
|---|---|---|
| `Account` | `acct:<id>` | `ID`, `Role` (buyer/seller/client), `Balance` (int64, céntimos), `OwnerMSP` |
| `Offer` | `offer:<id>` | `ID`, `Seller`, `EnergyType`, `Currency`, `AmountKWh`, `RemainingKWh`, `PriceCentsPerKWh`, `Status`, `SourceRef` (opcional) |
| `Demand` | `demand:<id>` | `ID`, `Requester`, `EnergyType`, `Currency`, `AmountKWh`, `RemainingKWh`, `MaxPriceCentsPerKWh`, `Status` |
| `Trade` | `trade:<id>` | `ID`, `OfferID`, `DemandID` (opcional), `EnergyType`, `Currency`, `KWh`, `UnitPriceCents`, `TotalCents`, `Buyer`, `Seller`, `Status`, `CreatedSeconds/Nanos` |

**Por qué céntimos y no decimales**: todos los importes monetarios (`Balance`, `PriceCentsPerKWh`, `TotalCents`...) se almacenan como enteros (`int64`) en céntimos de euro, nunca como `float`. Es la práctica estándar para evitar errores de redondeo de coma flotante en sistemas financieros — 100,00 € se representa como `10000`, nunca como `100.00`. El frontend es el único punto donde se hace la conversión a euros para mostrar al usuario (`fmtEur()`).

**`SourceRef` en `Offer`** es un campo opcional (string vacío por defecto) que el vendedor puede rellenar al crear una oferta con una referencia declarada de origen — por ejemplo el ID de un certificado de Garantía de Origen o de una lectura de contador inteligente. **No está verificado por el chaincode**: es un dato que el vendedor declara y que queda grabado de forma inmutable junto a la oferta, reforzando la trazabilidad sin pretender ser una prueba criptográfica de generación física real (eso requeriría integración con oráculos/IoT, fuera del alcance del proyecto). El campo usa el tag `metadata:",optional"` de `fabric-contract-api-go` — importante distinguirlo del tag `json:",omitempty"`: el primero le dice al framework que el campo es opcional en el *schema* de metadatos que expone el chaincode (usado para validar argumentos de transacción), el segundo solo controla la serialización JSON. Son mecanismos independientes y ambos hacen falta para que un campo opcional funcione correctamente de principio a fin.

### 4.2. Roles y modelo de autorización

- **`buyer`**: puede comprar (`BuyFromOffer`) y crear demandas (`CreateDemand`).
- **`seller`**: puede crear ofertas (`CreateOffer`).
- **`client`**: rol dual — puede hacer ambas cosas. Modela al "prosumidor".

Cada `Account` guarda un campo `OwnerMSP`: la organización (MSP) que la registró. **Toda operación sensible sobre una cuenta comprueba que la identidad que invoca la transacción (`ctx.GetClientIdentity().GetMSPID()`) coincide con el `OwnerMSP` de la cuenta afectada.** Esto es lo que impide, por ejemplo, que alguien firmando como `SellerMSP` mueva el saldo de una cuenta cuyo dueño es `BuyerMSP`. Es importante entender el matiz: la autorización es **por organización**, no por usuario individual — cualquier identidad válida de `BuyerMSP` puede operar sobre cualquier cuenta cuyo `OwnerMSP` sea `BuyerMSP`, no solo sobre "su propia" cuenta en un sentido más granular. Esto es coherente con cómo `cryptogen` genera identidades (una identidad `Admin` por organización, no una por usuario final) y es una simplificación deliberada y razonable para el alcance del proyecto: la garantía real que ofrece Fabric aquí es "solo alguien con credenciales de esta organización puede tocar estas cuentas", no "solo el dueño exacto de la cuenta puede tocarla" — ese segundo nivel de granularidad existiría si se emitiera un certificado X.509 por usuario final vía Fabric-CA, cosa que el proyecto no hace.

### 4.3. Funciones del chaincode

**Cuentas:**
- `RegisterAccount(accountId, role, initialBalanceCents)` — crea una cuenta nueva. Valida rol (`buyer`/`seller`/`client`), balance inicial ≥ 0, ID no vacío y no duplicado. El `OwnerMSP` se fija automáticamente a la identidad del invocador.
- `GetBalance(accountId)` — lectura pura del saldo.
- `DeleteAccount(accountId)` — borra la cuenta. Antes de borrar, recorre **todo** el world state (full scan) comprobando que no haya ninguna oferta o demanda abierta que pertenezca a esa cuenta; si la hay, rechaza el borrado. Solo el `OwnerMSP` puede borrar.

**Ofertas:**
- `CreateOffer(offerId, sellerAccountId, energyType, currency, amountKWh, priceCentsPerKWh, sourceRef)` — valida tipo de energía (`eolic`/`photovoltaic`/`hydro`/`biomass`), moneda (solo `EUR`), cantidad y precio > 0, ID no duplicado, que la cuenta vendedora tenga rol `seller` o `client`, y que el invocador sea dueño de esa cuenta (mismo MSP). Crea la oferta con `Status: "open"`.
- `ReadOffer` / `ListOpenOffers` / `ListAllOffers` / `GetOfferHistory` — lecturas.
- `CancelOffer(offerId)` — solo el vendedor dueño puede cancelar una oferta abierta (pasa a `Status: "canceled"`, no se borra del ledger).
- `DeleteOffer(offerId)` — borrado físico (`DelState`), solo el dueño; a diferencia de `CancelOffer`, esto elimina la entrada del world state actual (aunque el histórico vía `GetHistoryForKey` sigue siendo consultable, porque Fabric guarda el histórico de versiones de una clave independientemente de si la clave "actual" existe).

**Demandas:** simétrico a ofertas — `CreateDemand`, `ReadDemand`, `CancelDemand`, `DeleteDemand`, `ListOpenDemands`, `ListAllDemands`, con `maxPriceCentsPerKWh` en vez de precio fijo.

**Compra y emparejamiento (el núcleo del negocio):**

- **`BuyFromOffer(offerId, buyerAccountId, kWh)`** — compra directa contra una oferta existente. Verifica que la oferta esté abierta, que haya `RemainingKWh` suficiente, que la cuenta compradora tenga rol válido y sea dueña (mismo MSP), **que comprador y vendedor no sean la misma cuenta** (guarda anti-autocomercio), calcula el importe total, comprueba fondos suficientes, mueve el saldo de comprador a vendedor, reduce `RemainingKWh` de la oferta (marcándola `filled` si llega a 0), y crea un `Trade` cuyo **ID es el `TxID` de la propia transacción Fabric** (`ctx.GetStub().GetTxID()`) — es decir, el identificador del trade coincide siempre con el identificador de la transacción blockchain que lo originó, reforzando la trazabilidad.

- **`MatchOfferDemand(tradeId, offerId, demandId, kWh)`** — empareja una oferta y una demanda existentes. Verifica que ambas estén abiertas, que coincidan tipo de energía y moneda, que el precio de la oferta no supere el precio máximo de la demanda, que haya cantidad suficiente en ambas, **que el invocador sea dueño (mismo MSP) de la cuenta compradora** (la de la demanda, no la del vendedor — es la demanda quien "acepta" la oferta), **que comprador y vendedor no sean la misma cuenta**, liquida igual que `BuyFromOffer` pero actualizando `RemainingKWh` en **ambos** lados (oferta y demanda), y el `Trade` resultante lleva tanto `OfferID` como `DemandID`.

  Ambas funciones comparten el mismo patrón de liquidación: leer la cuenta compradora, leer la cuenta vendedora, restar de una y sumar a la otra, y escribir ambas de vuelta al ledger (`PutState` dos veces). Es importante para entender el sistema que comprador y vendedor se leen y escriben como **dos objetos `Account` independientes en memoria**, cada uno reflejando el estado del ledger en el momento en que se leyó — el diseño depende de que sean dos cuentas *distintas*, y de ahí la necesidad explícita de la guarda anti-autocomercio.

- **Auto-fulfillment (lógica en el backend, no en el chaincode)**: cuando se crea una demanda vía la API REST, el backend busca automáticamente ofertas abiertas compatibles (mismo tipo de energía/moneda, precio ≤ máximo de la demanda), las ordena por precio ascendente, y va emparejándolas contra la demanda nueva llamando a `Contract:MatchOfferDemand` hasta cubrir la cantidad pedida o agotar ofertas disponibles. Esto vive en el backend (no en el chaincode) porque requiere hacer varias llamadas de lectura y escritura orquestadas — el chaincode expone las piezas atómicas (`MatchOfferDemand`), el backend compone el flujo de "mercado automático" por encima.

- **Consultas de trades**: `ReadTrade`, `ListTradesByAccount` (todos los trades donde la cuenta es comprador o vendedor), `GetTradeHistory`.

### 4.4. Eventos

El chaincode emite eventos Fabric (`ctx.GetStub().SetEvent(...)`) en cada operación relevante: `AccountRegistered`, `AccountDeleted`, `OfferCreated`, `OfferCanceled`, `OfferUpdated`, `OfferDeleted`, `DemandCreated`, `DemandCanceled`, `DemandUpdated`, `DemandDeleted`, `TradeCreated`, `TradeExecuted`. Estos eventos no se consumen actualmente en el frontend (no hay suscripción a eventos vía WebSocket ni Server-Sent Events), pero forman parte del diseño pensando en una futura capa de monitorización en tiempo real — es infraestructura de auditoría ya presente, aunque su consumo activo quede fuera del alcance actual.

### 4.5. Historial inmutable (la pieza clave de "verificación")

`GetOfferHistory(offerId)` y `GetTradeHistory(tradeId)` usan `ctx.GetStub().GetHistoryForKey(key)`, una función nativa de Fabric que devuelve **todas las versiones históricas** de una clave del world state, en orden de más reciente a más antigua, cada una con su `TxID`, marca de tiempo y si esa versión fue un borrado (`IsDelete`). Esto es, conceptualmente, el corazón de la propuesta del TFG: cualquiera puede reconstruir la vida completa de una oferta o un trade —quién la creó, cuándo, con qué condiciones, si se modificó o se borró— sin depender de que nadie "recuerde" o audite manualmente nada, porque el propio ledger lo garantiza. Esta es la funcionalidad que se expone en la pestaña **Historial** del frontend.

### 4.6. Por qué no hay índices secundarios

`ListOpenOffers`, `ListOpenDemands`, `ListAllOffers`, `ListAllDemands`, y la comprobación de cuentas abiertas dentro de `DeleteAccount`, todas hacen lo mismo: `ctx.GetStub().GetStateByRange("", "")` — es decir, **recorren absolutamente todas las claves del world state** y filtran en memoria por prefijo (`offer:`, `demand:`, etc.) y por campos (p. ej. `Status == "open"`). Esto es así porque, como se explica en 3.3, los peers corren sobre **goleveldb**, que no soporta *rich queries* (consultas tipo Mongo/SQL con filtros arbitrarios) — esa capacidad solo la ofrece CouchDB como state database. Es una limitación de escalabilidad conocida y aceptada: funciona perfectamente para un TFG con decenas o cientos de registros, pero no escalaría a un mercado con millones de ofertas sin migrar a CouchDB y añadir índices secundarios (algo que el propio `docker-compose` ya deja preparado, con los contenedores CouchDB definidos aunque no en uso).

---

## 5. Backend — `app/server.js`

### 5.1. Stack y responsabilidad

Node.js con **Express** para el servidor HTTP y **`fabric-network` SDK v2.2** (la API de alto nivel de Fabric para clientes Node.js, basada en el patrón *Gateway* — en contraste con `fabric-common`, la API de bajo nivel). El fichero usa módulos ES (`type: "module"` en `package.json`, `import`/`export`).

El backend cumple una única responsabilidad conceptual: **ser el puente entre HTTP/JSON y Fabric/gRPC**. No tiene base de datos propia — el chaincode/ledger *es* la base de datos. Lo único que el backend guarda en memoria es una caché ligera de qué cuentas conoce y su rol (`KNOWN_ACCOUNTS`, ver 5.4), puramente como optimización de UX (para no tener que preguntarle a la blockchain "¿qué rol tiene esta cuenta?" antes de decidir con qué identidad firmar cada petición).

### 5.2. Conexión a Fabric — identidad por rol, no por usuario

Para cada petición HTTP entrante, el backend construye un **`Gateway` efímero** (se conecta, ejecuta la transacción, y se desconecta) — no mantiene una conexión persistente por usuario. La identidad con la que firma cada transacción se decide **por el rol de la cuenta implicada**, no por quién hace la petición HTTP (no hay autenticación de usuarios en el backend en absoluto — cualquiera que pueda llegar al puerto 5173 puede pedir cualquier operación sobre cualquier cuenta):

- Si la cuenta relevante tiene rol `buyer` → firma como `Admin@buyer.etsi.com` (identidad `BuyerMSP`).
- Si tiene rol `seller` → firma como `Admin@seller.etsi.com` (`SellerMSP`).
- Si tiene rol `client` → firma como `Admin@client.etsi.com` (`ClientMSP`).

Las credenciales (certificado + clave privada) se leen directamente del sistema de ficheros en `config/crypto-config/` en cada petición y se cargan en una wallet en memoria (`Wallets.newInMemoryWallet()`) — no hay una wallet persistida en disco. `submit(role, fcn, ...args)` se usa para transacciones de escritura (pasan por endorsement + ordering + commit, con coste y latencia reales de consenso); `evaluate(role, fcn, ...args)` para consultas de solo lectura (se resuelven contra un único peer, sin pasar por el orderer, mucho más rápidas).

**Por qué un Gateway efímero por petición y no una conexión persistente**: simplifica muchísimo el modelo — no hay que gestionar pools de conexión, reconexión tras caídas, ni estado de sesión. El coste es una latencia algo mayor por petición (hay que reconectar cada vez), aceptable para el volumen de un TFG/demo.

**El perfil de conexión (CCP — Common Connection Profile)**: `server.js` intenta leer `network/artifacts/connection.json` (generado por los scripts de despliegue, con las direcciones `grpcs://localhost:PORT` de cada peer/orderer y las rutas a los certificados TLS). Si ese fichero no existe o está vacío, cae a un **perfil de conexión estático embebido en el propio código** (`loadCCP()`), con las mismas direcciones y rutas absolutas a `config/crypto-config`. Este fallback existe para que la aplicación pueda arrancar de forma robusta incluso si el pipeline de generación de artefactos falla o no se ha ejecutado, siempre que la red esté efectivamente corriendo con la topología esperada.

### 5.3. Purga al arranque

Al iniciar, `purgeMarketplace()` recorre las ofertas y demandas abiertas del ledger (herencia de sesiones anteriores) y las cancela, dejando el mercado en un estado limpio para empezar una nueva sesión de demo/pruebas. Es configurable (`SKIP_PURGE=1` para omitirlo) porque durante desarrollo interesa a veces conservar el estado entre reinicios del servidor.

### 5.4. Registro de cuentas conocidas (`KNOWN_ACCOUNTS`)

Un `Map` en memoria del proceso Node que asocia `id → {id, role}`. Se puebla: (a) al arrancar, registrando automáticamente `buyer1`, `seller1`, `client1` como cuentas demo si no existen ya en el ledger; (b) cada vez que una operación que involucra una cuenta **tiene éxito** (se añade solo tras confirmar éxito en el chaincode, nunca antes, para no poblar el registro con cuentas fantasma que en realidad no llegaron a crearse). Su función es puramente de comodidad: permite que rutas como `/api/offer` sepan "¿esta cuenta es seller o buyer?" sin tener que consultarlo contra el ledger en cada petición, y así decidir con qué identidad firmar. **Esta caché se pierde por completo al reiniciar el servidor** — las cuentas siguen existiendo en la blockchain (que es la fuente de verdad), pero el backend olvida qué rol tenían hasta que vuelvan a aparecer en alguna operación o se re-registren; mientras tanto, el backend trata a una cuenta desconocida con un rol por defecto razonable según el contexto de cada ruta (normalmente intentando `buyer`/`seller` según lo que la operación necesite, dejando que sea el propio chaincode quien rechace la operación si el rol real no encaja).

### 5.5. Variables de entorno

| Variable | Por defecto | Efecto |
|---|---|---|
| `PORT` | `5173` | Puerto HTTP del servidor |
| `CHANNEL` | `marketplace` | Canal Fabric a usar |
| `CC_NAME` | `energy` | Nombre del chaincode |
| `DISCOVERY` | `0` | Service discovery de Fabric (desactivado: se usa el perfil de conexión estático, no descubrimiento dinámico de topología) |
| `LOG_HTTP` | `0` | Logs HTTP (Morgan) |
| `LOG_GATEWAY` | `0` | Logs de conexión al gateway |
| `SKIP_PURGE` | `0` | Omitir la purga al arrancar |
| `QUIET_DEFAULTS` | `0` | No registrar las cuentas demo automáticamente |

### 5.6. API REST

| Método | Ruta | Función de chaincode |
|---|---|---|
| GET | `/api/balance/:id` | `GetBalance` |
| GET | `/api/accounts` | (registro en memoria, no toca el ledger) |
| POST | `/api/account` | `RegisterAccount` |
| DELETE | `/api/account/:id` | `DeleteAccount` |
| POST | `/api/offer` | `CreateOffer` |
| GET | `/api/offers/open` | `ListOpenOffers` |
| GET | `/api/offer/:id` | `ReadOffer` |
| DELETE | `/api/offer/:id` | `DeleteOffer` |
| GET | `/api/offers/history/:id` | `GetOfferHistory` |
| POST | `/api/demand` | `CreateDemand` + auto-fulfillment |
| GET | `/api/demands/open` | `ListOpenDemands` |
| GET | `/api/demand/:id` | `ReadDemand` |
| DELETE | `/api/demand/:id` | `DeleteDemand` |
| POST | `/api/demand/cancel` | `CancelDemand` |
| POST | `/api/buy` | `BuyFromOffer` |
| POST | `/api/match` | `MatchOfferDemand` |
| GET | `/api/trade/:id` | `ReadTrade` |
| GET | `/api/trades/byAccount/:id` | `ListTradesByAccount` |
| GET | `/api/trades/history/:id` | `GetTradeHistory` |
| GET | `/api/capabilities` | Introspección: qué funciones opcionales (borrado) expone el chaincode desplegado |
| GET | `/api/metadata` | `org.hyperledger.fabric:GetMetadata` (metadata estándar de contractapi) |
| GET | `*` | Sirve `public/index.html` (SPA fallback) |

`/api/capabilities` merece explicación: como el borrado (`DeleteOffer`/`DeleteDemand`) es una funcionalidad que podría no estar presente en todas las versiones desplegadas del chaincode, el backend consulta dinámicamente los metadatos del chaincode en marcha para saber si esas funciones existen, y el frontend usa esa respuesta para mostrar u ocultar los botones de borrar correspondientes — el sistema se adapta a lo que el chaincode realmente soporta, en vez de asumirlo estáticamente.

---

## 6. Frontend — `app/public/index.html`

Un único fichero HTML con CSS y JavaScript embebidos (sin build step, sin framework, sin dependencias externas de JS aparte de fuentes de Google Fonts). Se sirve tal cual como estático desde Express.

### 6.1. Filosofía de diseño visual

Estética **clara/institucional**, deliberadamente alejada del patrón "dashboard SaaS oscuro con gradientes" — fondo blanco/gris muy claro, un único color de acento (rojo granate, en línea con la identidad de la Universidad de Sevilla/ETSI) usado con moderación (botones primarios, estado activo de navegación), bordes finos en vez de sombras, radios de esquina pequeños, sin iconografía decorativa superflua. Los logos de ETSI y la Universidad de Sevilla se cargan desde sus URLs institucionales oficiales, con degradación silenciosa (`onerror`) si no están disponibles. Tipografía: **Inter** para el cuerpo (legible, neutra), un toque de **serif** (Georgia) reservado para el título de marca y los encabezados de los modales, aportando un carácter más "documento institucional" que "producto de startup".

### 6.2. Estructura

- **Barra lateral** (`aside`): marca + navegación por pestañas (Resumen / Ofertas / Demandas / Historial).
- **Cabecera** (`header`): estado de conexión, logos institucionales, botón de refrescar.
- **Pestaña Resumen**: franja de estadísticas (saldo de las tres cuentas demo), precio medio de mercado (calculado como la media del precio de las ofertas abiertas), acciones rápidas (crear cuentas demo, nuevo usuario, nueva oferta, nueva demanda), y la tabla de cuentas conocidas.
- **Pestaña Ofertas**: tabla de ofertas abiertas (con barra de progreso de cuánto se ha vendido, y la referencia de origen si el vendedor la declaró), con acciones de comprar/eliminar por fila. Tiene un modo "degradado" alternativo (si el chaincode desplegado no expusiera `ListOpenOffers`) que permite crear y leer ofertas puntualmente sin listado — pensado como salvaguarda ante despliegues parciales.
- **Pestaña Demandas**: análoga a ofertas.
- **Pestaña Historial**: dos formularios independientes para consultar el histórico inmutable de una oferta o de un trade por su ID, mostrando el JSON crudo devuelto por `GetOfferHistory`/`GetTradeHistory` — es la ventana directa a la funcionalidad de auditoría del chaincode descrita en 4.5.
- **Modales**: nuevo usuario, nueva oferta (incluye el campo opcional de referencia de origen), nueva demanda, comprar energía.

### 6.3. Lógica JavaScript

Todo en un único bloque `<script type="module">`, sin build ni transpilación, usando únicamente APIs nativas del navegador (`fetch`, `localStorage`, manipulación directa del DOM). Piezas principales:

- **`api(path, opts)`**: wrapper mínimo sobre `fetch` que lanza una excepción con el cuerpo de la respuesta como mensaje si el HTTP status no es 2xx.
- **`friendlyError(raw)`**: traductor de errores. Los errores que llegan desde Fabric a través del backend son mensajes técnicos en inglés, y además Fabric los repite una vez por cada peer que participó en el endorsement (así que un mismo error puede aparecer three veces seguidas en el cuerpo de la respuesta). Esta función: (1) desenvuelve el JSON `{"error": "..."}` que envuelve el backend, (2) colapsa la repetición por peer quedándose con el mensaje único, y (3) aplica una tabla de patrones (expresiones regulares) que traduce los mensajes técnicos más comunes del chaincode a frases claras en español pensadas para alguien sin conocimientos técnicos ("Esa cuenta es compradora y no puede crear ofertas", "Saldo insuficiente: hacen falta X y la cuenta solo tiene Y", etc.), con un mensaje genérico de reserva si el patrón no se reconoce.
- **`esc(s)`**: escapado HTML aplicado a todo dato de origen externo (IDs de cuenta/oferta/demanda, roles, estados) antes de interpolarlo en `innerHTML`, para que el sistema sea seguro frente a valores arbitrarios que un usuario pudiera introducir como identificador.
- **Renderizado de listas** (`loadOffers`, `loadDemands`, `renderAccounts`): peticiones a la API, construcción de filas de tabla, aplicación de las capacidades (`CAPS`) para mostrar/ocultar botones de borrado según lo que el chaincode desplegado soporte.
- **Gestión de formularios**: validación básica en cliente (campos obligatorios, cantidades/precios > 0) antes de siquiera llamar al backend, para dar respuesta inmediata sin ida y vuelta de red en los casos más evidentes; el chaincode sigue siendo la autoridad final de validación.
- **Actualización periódica**: `setInterval` que refresca saldos/ofertas/demandas cada 8 segundos, para reflejar cambios hechos por otros clientes sin necesidad de recargar la página.
- **`populateAccountDatalist()`**: rellena los `<select>` de vendedor/solicitante/comprador en los modales, mostrando junto a cada cuenta su rol (y una advertencia visual si ese rol no encaja con la acción del modal), para que quien esté rellenando el formulario vea de antemano qué cuentas son válidas para cada operación en vez de descubrirlo tras un rechazo del servidor.

---

## 7. Scripts de despliegue — `network/scripts/`

Flujo completo, en orden:

```bash
# 1. Prerrequisitos: Go, binarios de Fabric 2.5.7, imágenes Docker
./network/scripts/00_prereqs.sh

# 2. Generar material criptográfico (cryptogen) + artefactos de canal (configtxgen)
./network/scripts/10_generate_artifacts.sh

# 3. Levantar contenedores: 3 orderers, 3 peers, 3 couchdb (aunque los peers usan goleveldb), tools
docker compose -f network/docker/docker-compose.yaml \
               -f network/docker/docker-compose.override.yaml up -d

# 4. Crear el canal 'marketplace' y unir los 3 peers
./network/scripts/30_create_channel.sh

# 5. Empaquetar, instalar en los 3 peers, aprobar (las 3 orgs) y comprometer (commit) el chaincode
./network/scripts/40_deploy_chaincode.sh

# 6. Prueba de humo del chaincode (flujo vendedor→comprador vía CLI de peer)
./network/scripts/50_invoke_query.sh

# 7. Arrancar la aplicación
cd app && node server.js   # http://localhost:5173
```

**`40_deploy_chaincode.sh`** merece detalle porque encapsula el ciclo de vida completo de chaincode de Fabric 2.x (*chaincode lifecycle*, introducido en Fabric 2.0, que sustituyó al modelo `instantiate`/`upgrade` de Fabric 1.x): empaqueta el chaincode (`peer lifecycle chaincode package`), lo instala en cada peer de las 3 organizaciones, recupera el `PACKAGE_ID` resultante, y hace que **las tres organizaciones aprueben** la definición (`approveformyorg`) antes de comprometerla (`commit`) — este paso de aprobación multiorganizacional es precisamente el mecanismo de Fabric que garantiza que ninguna organización puede desplegar código arbitrario sin el visto bueno de las demás, coherente con el modelo de confianza distribuida del proyecto. El script detecta automáticamente la versión/secuencia (`sequence`) actualmente comprometida y calcula la siguiente secuencia necesaria cuando se sube de versión, para que redesplegar una nueva versión del chaincode (`CC_VERSION=X.Y ./network/scripts/40_deploy_chaincode.sh`) sea una operación de un solo comando sin tener que calcular manualmente el número de secuencia.

**`network/scripts/perf_runner.sh`** / **`perf_inner_loop.sh`**: un benchmark ligero adicional (independiente de Caliper, ver sección 8.2) que mide la latencia de commit invocando `RegisterAccount` repetidamente vía `peer chaincode invoke --waitForEvent` directamente contra la red, capturando estadísticas de latencia y una foto de uso de recursos (CPU/memoria) de los contenedores antes/después.

---

## 8. Testing

### 8.1. Tests unitarios del chaincode — `chaincode/energy/`

- `fakestub_test.go`: una implementación mínima **en memoria** de las interfaces `shim.ChaincodeStubInterface` y `cid.ClientIdentity` de Fabric, usando el truco de **embeber la interfaz real** dentro del struct fake (como campo, sin inicializar) — así el struct satisface automáticamente el contrato completo de la interfaz (decenas de métodos) por promoción de métodos de Go, y solo hace falta sobrescribir explícitamente los pocos métodos que el chaincode realmente usa (`GetState`, `PutState`, `DelState`, `GetStateByRange`, `GetHistoryForKey`, `GetTxID`, `GetTxTimestamp`, `SetEvent`, `GetMSPID`). El resto de métodos, nunca invocados por la lógica de negocio, simplemente no se llaman nunca en los tests. `FakeLedger` mantiene el estado persistente (un `map[string][]byte`) y el histórico de versiones por clave entre varias "transacciones" simuladas dentro de un mismo test, igual que el world state real persiste entre invocaciones sucesivas del chaincode.
- `energy_test.go`: ~36 casos de test que ejercitan el chaincode **sin necesidad de red Fabric ni Docker**, cubriendo registro de cuentas y sus validaciones, todo el ciclo de vida de ofertas y demandas, las reglas de autorización por rol y por MSP, los flujos de compra directa y de emparejamiento (incluyendo los cálculos de saldo y las transiciones de estado `open`→`filled`), el listado filtrado por estado, y el histórico inmutable (incluida la correcta ausencia de campos opcionales cuando no se aportan). Se ejecutan con `go test ./...` en milisegundos.

### 8.2. Benchmarks de rendimiento — `caliper/`

Un proyecto Node.js independiente (con su propio `package.json`) que usa **Hyperledger Caliper** (la herramienta estándar de la comunidad Fabric para medir rendimiento) contra la red real desplegada — no simula nada, ejecuta transacciones de verdad contra los peers y el orderer en marcha, reutilizando exactamente las mismas identidades Admin por organización que ya usa `server.js`.

- **`networkconfig.yaml`**: define, por cada organización (`BuyerMSP`/`SellerMSP`/`ClientMSP`), la identidad con la que Caliper firmará (certificado + clave privada, las mismas rutas que usa `server.js`) y un perfil de conexión de red compartido.
- **`connection-profile.yaml`**: topología de red (peers, orderer, canal), con descubrimiento de servicio (`discover`) desactivado a propósito — Caliper se ejecuta desde el host, no desde dentro de la red Docker, así que necesita las direcciones `localhost:PUERTO` publicadas, no las que el descubrimiento automático de Fabric devolvería (nombres de contenedor solo resolubles dentro de la red Docker interna).
- **`workload/*.js`**: un módulo de carga por tipo de transacción, siguiendo la API estándar de Caliper (`WorkloadModuleBase`, con `initializeWorkloadModule` para preparar datos antes de la ronda cronometrada y `submitTransaction` como el código que se repite en el bucle medido):
  - `registerAccount.js` — throughput de escritura sin contención (cada llamada crea una cuenta nueva, sin clave compartida).
  - `createOffer.js` — throughput de escritura sin contención, ejercitando también el campo `sourceRef`.
  - `buyFromOffer.js` — throughput de escritura **con contención deliberada**: cada worker compra repetidamente contra su propia cuenta compradora dedicada, de forma que varias transacciones en vuelo a la vez compiten por escribir el mismo saldo — pensado para poner de manifiesto cómo el control de concurrencia optimista de Fabric (que valida en el momento del commit si la versión leída sigue siendo la vigente) limita el throughput de escritura sobre claves populares, más allá de la capacidad bruta de los peers.
  - `listOpenOffers.js` — throughput de consulta pura (sin pasar por el orderer), para contrastar frente al coste de una escritura.
- **`benchconfig.yaml`**: define 4 rondas (una por módulo de carga anterior) con tasas de transacción y número de workers modestos, apropiados para una red de desarrollo de 3 peers en una única máquina, no para un clúster de producción.

Al ejecutar (`npm install`, `npx caliper bind --caliper-bind-sut fabric:2.2`, `npm run benchmark`) se genera `report.html` con TPS y percentiles de latencia por ronda — el complemento cuantitativo al benchmark más simple de `perf_runner.sh`.

---

## 9. Limitaciones de diseño conocidas (y por qué son aceptables)

Estas no son fallos sino **decisiones de alcance conscientes**, importantes de tener presentes al razonar sobre el sistema:

1. **Identidad por organización, no por usuario final.** Todas las cuentas de una misma organización (p. ej. todos los "buyer") comparten la misma identidad criptográfica subyacente (`Admin@buyer.etsi.com`). El sistema distingue cuentas individuales a **nivel de aplicación** (el campo `OwnerMSP` guardado en cada `Account`), no a nivel de certificado X.509 individual. Implementar identidad por usuario requeriría desplegar Fabric-CA y un flujo de inscripción, una pieza de infraestructura considerable y fuera del foco del TFG (que es el modelo de mercado y la trazabilidad, no la gestión de identidad).
2. **`SourceRef` es una declaración, no una prueba.** El chaincode no verifica de ninguna forma que la energía "realmente" provenga de donde el vendedor dice — no hay integración con contadores inteligentes ni con un registro de Garantías de Origen real. Refuerza la trazabilidad (queda grabado de forma inmutable qué se declaró y cuándo) sin simular una verificación física que no existe.
3. **Sin índices secundarios / sin CouchDB en uso real** (ver 4.6 y 3.3): todas las consultas de listado son full-scan. Funcional y rápido a la escala de una demo, no pensado para escalar a un mercado de producción sin migrar el state database.
4. **Backend sin autenticación de usuarios.** Cualquier petición HTTP al backend puede operar sobre cualquier cuenta, con la única barrera siendo lo que el propio chaincode valida (rol y `OwnerMSP`). No hay sesión de usuario, login, ni control de acceso a nivel HTTP — el backend confía en que quien llega a él ya está autorizado a actuar en nombre de cualquier cuenta de las tres organizaciones. Razonable para una demo de red cerrada, no para exponer el backend a internet sin una capa adicional.
5. **Política de endorsement laxa (`OR` entre las tres organizaciones)** en vez de un esquema más estricto que reflejara, por ejemplo, que comprador y vendedor deban avalar cada uno su lado de la transacción.

---

## 10. Cómo se levanta y se prueba el sistema, de principio a fin

1. Prerrequisitos instalados (Docker, Go 1.20+, binarios Fabric 2.5.7 en `bin/`).
2. `network/scripts/00_prereqs.sh` → `10_generate_artifacts.sh` → `docker compose up -d` → `30_create_channel.sh` → `40_deploy_chaincode.sh`: la red queda arriba, con el canal creado y el chaincode `energy` comprometido en los 3 peers.
3. `cd app && node server.js`: el backend arranca, purga estado residual (salvo `SKIP_PURGE=1`), registra las cuentas demo (`buyer1`/`seller1`/`client1`) si no existen, y sirve tanto la API REST como el frontend estático en `http://localhost:5173`.
4. Desde el navegador: crear cuentas, crear ofertas/demandas, comprar, consultar historial — todo pasa por `fetch` → Express → `fabric-network` SDK → gRPC/TLS → peers/orderer → chaincode Go → world state en goleveldb, y la respuesta recorre el camino inverso.
5. Para verificar la lógica de negocio de forma aislada y rápida: `cd chaincode/energy && go test ./...`.
6. Para medir rendimiento contra la red real: `cd caliper && npm install && npx caliper bind --caliper-bind-sut fabric:2.2 && npm run benchmark`.
7. Para invocar el chaincode directamente sin pasar por el backend (depuración/verificación manual): `docker exec tools peer chaincode invoke ...` usando las identidades y rutas TLS de `config/crypto-config/`, como hace `network/scripts/50_invoke_query.sh`.
