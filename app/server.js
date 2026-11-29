import express from 'express';
import morgan from 'morgan';
import path from 'path';
import { fileURLToPath } from 'url';
import { Gateway, Wallets, DefaultEventHandlerStrategies } from 'fabric-network';
import fs from 'fs';
import { randomUUID } from 'crypto';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

const app = express();
// Log de peticiones HTTP (desactivado por defecto)
const LOG_HTTP = process.env.LOG_HTTP === '1';
if (LOG_HTTP) {
  app.use(morgan('dev'));
}
app.use(express.json());
// JSON mal formado o demasiado grande: respuesta JSON, sin la traza de error de Express
app.use((err, req, res, next) => {
  if (err && err.type === 'entity.parse.failed') return res.status(400).json({ error: 'JSON no válido' });
  if (err && err.type === 'entity.too.large') return res.status(413).json({ error: 'Petición demasiado grande' });
  next(err);
});
app.use(express.static(path.join(__dirname, 'public')));

const CCP_PATH = path.join(__dirname, '../network/artifacts/connection.json');
const ORGS = path.join(__dirname, '../config/crypto-config');
const CHANNEL = process.env.CHANNEL || 'marketplace';
const CC_NAME = process.env.CC_NAME || 'energy';
const DISCOVERY = process.env.DISCOVERY === '1';

function mspFor(role){
  if(role==='buyer') return 'BuyerMSP';
  if(role==='seller') return 'SellerMSP';
  return 'ClientMSP';
}

function firstExisting(paths){
  for(const p of paths){ try{ fs.accessSync(p, fs.constants.R_OK); return p; }catch{/*continue*/} }
  return undefined;
}

function findIdentityPaths(orgBase){
  // Primero Admin@org; si no existe, el primer usuario que haya
  const baseUsers = path.join(ORGS, `peerOrganizations/${orgBase}/users`);
  const adminDir = path.join(baseUsers, `Admin@${orgBase}`);
  const adminSigncerts = path.join(adminDir, 'msp/signcerts');
  const adminKeystore = path.join(adminDir, 'msp/keystore');
  let signcertsDir, keystoreDir;
  try {
    if (fs.existsSync(adminSigncerts) && fs.existsSync(adminKeystore)) {
      signcertsDir = adminSigncerts; keystoreDir = adminKeystore;
    }
  } catch {}
  if(!signcertsDir || !keystoreDir){
    // respaldo: cualquier carpeta de usuario (p. ej. User1@org)
    let userDir;
    try {
      const entries = fs.readdirSync(baseUsers).filter(n=>fs.statSync(path.join(baseUsers,n)).isDirectory());
      userDir = entries.find(n=>n.includes('@'+orgBase)) || entries[0];
    } catch {}
    if(userDir){
      signcertsDir = path.join(baseUsers, userDir, 'msp/signcerts');
      keystoreDir = path.join(baseUsers, userDir, 'msp/keystore');
    }
  }
  return { signcertsDir, keystoreDir };
}

function loadCCP() {
  try {
    const raw = fs.readFileSync(CCP_PATH, 'utf8');
    if (raw && raw.trim().startsWith('{')) {
      return JSON.parse(raw);
    }
    console.warn(`[ccp] ${CCP_PATH} is empty or not JSON, generating fallback`);
  } catch (e) {
    console.warn(`[ccp] Failed to read/parse ${CCP_PATH}: ${e}. Generating fallback profile.`);
  }
  // Perfil estático de respaldo (puertos localhost con TLS; rutas calculadas desde este fichero)
  const base = ORGS;
  return {
    name: 'marketplace-network',
    version: '1.0.0',
    client: { organization: 'ClientMSP', connection: { timeout: { peer: { endorser: '300' }, orderer: '300' } } },
    organizations: {
      BuyerMSP: { mspid: 'BuyerMSP', peers: ['peer0.buyer.etsi.com'] },
      SellerMSP: { mspid: 'SellerMSP', peers: ['peer0.seller.etsi.com'] },
      ClientMSP: { mspid: 'ClientMSP', peers: ['peer0.client.etsi.com'] }
    },
    orderers: {
      'orderer1.etsi.com': {
        url: 'grpcs://localhost:7050',
        grpcOptions: { 'ssl-target-name-override': 'orderer1.etsi.com', hostnameOverride: 'orderer1.etsi.com', 'request-timeout': 120001 },
        tlsCACerts: { path: `${base}/ordererOrganizations/etsi.com/msp/tlscacerts/tlsca.etsi.com-cert.pem` }
      },
      'orderer2.etsi.com': {
        url: 'grpcs://localhost:8050',
        grpcOptions: { 'ssl-target-name-override': 'orderer2.etsi.com', hostnameOverride: 'orderer2.etsi.com', 'request-timeout': 120001 },
        tlsCACerts: { path: `${base}/ordererOrganizations/etsi.com/msp/tlscacerts/tlsca.etsi.com-cert.pem` }
      },
      'orderer3.etsi.com': {
        url: 'grpcs://localhost:9050',
        grpcOptions: { 'ssl-target-name-override': 'orderer3.etsi.com', hostnameOverride: 'orderer3.etsi.com', 'request-timeout': 120001 },
        tlsCACerts: { path: `${base}/ordererOrganizations/etsi.com/msp/tlscacerts/tlsca.etsi.com-cert.pem` }
      }
    },
    peers: {
      'peer0.buyer.etsi.com': {
        url: 'grpcs://localhost:7051',
        grpcOptions: { 'ssl-target-name-override': 'peer0.buyer.etsi.com', hostnameOverride: 'peer0.buyer.etsi.com' },
        tlsCACerts: { path: `${base}/peerOrganizations/buyer.etsi.com/msp/tlscacerts/tlsca.buyer.etsi.com-cert.pem` }
      },
      'peer0.seller.etsi.com': {
        url: 'grpcs://localhost:8051',
        grpcOptions: { 'ssl-target-name-override': 'peer0.seller.etsi.com', hostnameOverride: 'peer0.seller.etsi.com' },
        tlsCACerts: { path: `${base}/peerOrganizations/seller.etsi.com/msp/tlscacerts/tlsca.seller.etsi.com-cert.pem` }
      },
      'peer0.client.etsi.com': {
        url: 'grpcs://localhost:9051',
        grpcOptions: { 'ssl-target-name-override': 'peer0.client.etsi.com', hostnameOverride: 'peer0.client.etsi.com' },
        tlsCACerts: { path: `${base}/peerOrganizations/client.etsi.com/msp/tlscacerts/tlsca.client.etsi.com-cert.pem` }
      }
    },
    channels: {
      marketplace: {
        orderers: ['orderer1.etsi.com', 'orderer2.etsi.com', 'orderer3.etsi.com'],
        peers: {
          'peer0.buyer.etsi.com': { endorsingPeer: true, chaincodeQuery: true, ledgerQuery: true, eventSource: true },
          'peer0.seller.etsi.com': { endorsingPeer: true, chaincodeQuery: true, ledgerQuery: true, eventSource: true },
          'peer0.client.etsi.com': { endorsingPeer: true, chaincodeQuery: true, ledgerQuery: true, eventSource: true }
        }
      }
    }
  };
}

// Consultas: primero el peer de la propia organización y, si no responde, los de las otras.
// Un error del chaincode (respuesta no endosada) no se reintenta en otro peer.
function queryOwnPeerFirst(network) {
  const channel = network.getChannel();
  const own = channel.getEndorsers(network.getGateway().getIdentity().mspId);
  const peers = own.concat(channel.getEndorsers().filter(p => !own.includes(p)));
  return {
    async evaluate(query) {
      const errors = [];
      for (const peer of peers) {
        const result = (await query.evaluate([peer]))[peer.name];
        if (result instanceof Error) { errors.push(`${peer.name}: ${result.message}`); continue; }
        if (result.isEndorsed) return result.payload;
        throw new Error(result.message);
      }
      throw new Error('Ningún peer ha respondido a la consulta: ' + errors.join('; '));
    }
  };
}

async function buildGateway(asRole){
  const ccp = loadCCP();
  const wallet = await Wallets.newInMemoryWallet();
  const orgBase = asRole==='buyer' ? 'buyer.etsi.com' : asRole==='seller' ? 'seller.etsi.com' : 'client.etsi.com';
  const { signcertsDir, keystoreDir } = findIdentityPaths(orgBase);
  if(!signcertsDir || !keystoreDir){
    throw new Error(`MSP folders not found for ${orgBase}`);
  }
  let certPath = firstExisting([
    path.join(signcertsDir, 'cert.pem'),
    ...(() => { try { return fs.readdirSync(signcertsDir).filter(f=>f.endsWith('.pem')).map(f=>path.join(signcertsDir,f)); } catch { return []; } })()
  ]);
  if(!certPath){ throw new Error(`Certificate PEM not found under ${signcertsDir}`); }
  let keyPath = firstExisting([
    ...(() => { try { return fs.readdirSync(keystoreDir).map(f=>path.join(keystoreDir,f)); } catch { return []; } })()
  ]);
  if(!keyPath){ throw new Error(`Private key not found under ${keystoreDir}`); }
  const cert = fs.readFileSync(certPath, 'utf8');
  const key = fs.readFileSync(keyPath, 'utf8');
  const mspId = mspFor(asRole);
  const LOG_GATEWAY = process.env.LOG_GATEWAY === '1';
  if (LOG_GATEWAY) {
    console.log(`[gateway] role=${asRole} msp=${mspId} discovery=${DISCOVERY} cert=${certPath} key=${path.basename(keyPath)}`);
  }
  await wallet.put('appUser', { credentials: { certificate: cert, privateKey: key }, mspId, type: 'X.509' });
  const gw = new Gateway();
  // Si el peer de la propia organización está caído, la confirmación y las consultas pasan a los de las otras
  await gw.connect(ccp, { wallet, identity: 'appUser', discovery: { enabled: DISCOVERY, asLocalhost: true },
    eventHandlerOptions: { strategy: DefaultEventHandlerStrategies.NETWORK_SCOPE_ANYFORTX },
    queryHandlerOptions: { strategy: queryOwnPeerFirst } });
  return gw;
}

async function submit(role, fcn, ...args) {
  const gw = await buildGateway(role);
  try {
    const network = await gw.getNetwork(CHANNEL);
    const contract = network.getContract(CC_NAME);
    const res = await contract.submitTransaction(fcn, ...args);
    return res.length ? JSON.parse(res.toString()) : { ok: true };
  } finally {
    gw.disconnect();
  }
}

async function evaluate(role, fcn, ...args) {
  const gw = await buildGateway(role);
  try {
    const network = await gw.getNetwork(CHANNEL);
    const contract = network.getContract(CC_NAME);
    const res = await contract.evaluateTransaction(fcn, ...args);
    return res.length ? JSON.parse(res.toString()) : {};
  } finally {
    gw.disconnect();
  }
}

// Comprueba en los metadatos del contrato si existe una función
async function supportsFcn(name){
  const bareName = name.includes(':') ? name.split(':').pop() : name;
  try { const meta = await evaluate('client', 'org.hyperledger.fabric:GetMetadata'); return JSON.stringify(meta).includes(`"${bareName}"`); } catch { return false; }
}

// --- Registro en memoria de las cuentas conocidas por la app (id -> rol) ---
const KNOWN_ACCOUNTS = new Map();
function addKnownAccount(id, role){ if(!id) return; const r=role||'client'; if(!KNOWN_ACCOUNTS.has(id)) KNOWN_ACCOUNTS.set(id,{id,role:r}); }
function seedDefaults(){ ['buyer','seller','client'].forEach(r=> addKnownAccount(r+'1', r)); }
seedDefaults();

// Comprueba si la cuenta ya existe en el ledger
async function accountExists(id){
  try { await evaluate('buyer','Contract:GetBalance', id); return true; } catch { return false; }
}

// Registra una cuenta de demostración si no existe. QUIET_DEFAULTS=1 lo desactiva.
async function tryRegisterDefault(id, role, balanceCents){
  if(process.env.QUIET_DEFAULTS === '1') return;
  if(await accountExists(id)) return;
  try { await submit(role, 'Contract:RegisterAccount', id, role, String(balanceCents)); }
  catch(e){ /* p. ej. el chaincode aún no está listo; se ignora */ }
}

// Se lanza unos segundos después de arrancar para dar tiempo a la red (un intento por cuenta)
setTimeout(()=>{ tryRegisterDefault('buyer1','buyer',0); tryRegisterDefault('seller1','seller',0); tryRegisterDefault('client1','client',0); }, 2500);

// Cubre una demanda con las ofertas abiertas compatibles, de la más barata a la más cara
async function autoFulfillDemand({ demandId, requesterId, requesterRole, energyType, currency, kWh, maxPriceCents }) {
  let remaining = Number(kWh)||0; if(remaining<=0) return { matched:0, buys:[] };
  let openOffers=[];
  try { openOffers = await evaluate(requesterRole==='client'?'client':'buyer','Contract:ListOpenOffers'); } catch { return { matched:0, buys:[], note:'ListOpenOffers not available' }; }
  const usable = (openOffers||[])
    .filter(o=> o.energyType===energyType && o.currency===currency && Number(o.priceCentsPerKWh)<=Number(maxPriceCents) && Number(o.remainingKWh)>0)
    .sort((a,b)=> Number(a.priceCentsPerKWh)-Number(b.priceCentsPerKWh));
  const buys=[]; let matched=0;
  const roleToUse = requesterRole === 'client' ? 'client' : 'buyer';
  for(const o of usable){
    if(remaining<=0) break;
    const offerRemain = Number(o.remainingKWh);
    if(offerRemain<=0) continue;
    const take = offerRemain>=remaining? remaining : offerRemain;
    try { await submit(roleToUse,'Contract:MatchOfferDemand', randomUUID(), o.id, demandId, String(take)); matched += take; remaining -= take; buys.push({ offerId:o.id, kWh:take, priceCentsPerKWh:o.priceCentsPerKWh }); }
    catch(e){ buys.push({ offerId:o.id, kWh:0, error:String(e) }); }
  }
  return { matched, remaining, buys };
}

// Rol de una cuenta. Si no está en el registro en memoria (p. ej. tras reiniciar la app),
// se consulta en el ledger con ReadAccount y se guarda. Sin respuesta, se usa client.
async function roleOfAccount(id){
  const acc = KNOWN_ACCOUNTS.get(id);
  if(acc) return acc.role;
  try { const a = await evaluate('client','Contract:ReadAccount', id); if(a && a.role){ addKnownAccount(id, a.role); return a.role; } } catch { /* no existe o no hay red */ }
  return 'client';
}

// Identificadores: letras, números, guion, guion bajo y punto (máximo 64)
// Código HTTP de un error: si el chaincode ha rechazado la operación por sus propias reglas
// (lo dicen los peers con status=500 o devuelve "... not found"), es un error de la petición
// (422, o 404 si el elemento no existe); el resto (red caída, fallo interno) es un 500.
function errStatus(e) {
  const msg = String(e);
  const chaincode = /status=500, message=/.test(msg);
  if (/ not found\b/.test(msg) && (chaincode || !/No valid responses|failed|timeout|UNAVAILABLE/i.test(msg))) return 404;
  return chaincode ? 422 : 500;
}
const validId = (s) => typeof s === 'string' && /^[\p{L}\p{N}_.-]{1,64}$/u.test(s);
const badIds = (obj) => Object.entries(obj).filter(([, v]) => !validId(v)).map(([k]) => k);
// Cantidades e importes: enteros. Un número JSON por encima de 2^53 llega redondeado, así que se rechaza
const validInt = (v) => (typeof v === 'number' && Number.isSafeInteger(v)) || (typeof v === 'string' && /^-?\d+$/.test(v));
const badNums = (obj) => Object.entries(obj).filter(([, v]) => !validInt(v)).map(([k]) => k);
const numError = (res, bad) => res.status(400).json({ error: 'debe ser un número entero: ' + bad.join(', ') });

// API
app.get('/api/metadata', async (req,res)=>{
  try { const meta = await evaluate('client', 'org.hyperledger.fabric:GetMetadata'); res.json(meta); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/balance/:id', async (req,res)=>{
  try { const bal = await evaluate('buyer', 'Contract:GetBalance', req.params.id); res.json(bal); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
// Cuentas conocidas por la app (no consulta el ledger)
app.get('/api/accounts', async (req,res)=>{
  try { seedDefaults(); res.json(Array.from(KNOWN_ACCOUNTS.values())); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.post('/api/account', async (req,res)=>{
  const {id, role, balanceCents} = req.body;
  if (badIds({ id }).length) return res.status(400).json({ error: 'id no válido' });
  if (!['buyer', 'seller', 'client'].includes(role)) return res.status(400).json({ error: 'role debe ser buyer, seller o client' });
  if (balanceCents !== undefined && badNums({ balanceCents }).length) return numError(res, ['balanceCents']);
  try { const out = await submit(role||'client', 'Contract:RegisterAccount', id, role, String(balanceCents||0)); addKnownAccount(id, role); res.json(out); } catch(e){
    // Si ya existía, se añade igualmente al registro para que la interfaz la muestre
    if(String(e).toLowerCase().includes('exists')){ addKnownAccount(id, role); return res.json({ ok:true, note:'already existed' }); }
    res.status(errStatus(e)).json({error:String(e)});
  }
});
// Borrado de cuenta (admite /api/account/:id y /api/account?id=)
app.delete('/api/account/:id?', async (req,res)=>{
  const idRaw = req.params.id || req.query.id || (req.body && req.body.id) || '';
  const id = String(idRaw).trim();
  if(!id) return res.status(400).json({error:'id required'});
  try {
    const ok = await supportsFcn('Contract:DeleteAccount');
    let onChain = false;
    if(ok){
      const submitRole = await roleOfAccount(id);
      try { await submit(submitRole,'Contract:DeleteAccount', id); onChain = true; }
      catch(e){
        if(!String(e).toLowerCase().includes('not found')) return res.status(errStatus(e)).json({ error:String(e) });
      }
    }
    KNOWN_ACCOUNTS.delete(id);
    res.json({ ok:true, onChain });
  } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.post('/api/offer', async (req,res)=>{
  // Se aceptan los dos nombres de campo que usa la interfaz
  const offerId = req.body.offerId || req.body.id;
  const sellerId = req.body.sellerId || req.body.seller;
  const energyType = req.body.energyType;
  const currency = req.body.currency;
  const kWh = req.body.kWh || req.body.amountKWh;
  const priceCents = req.body.priceCents || req.body.priceCentsPerKWh;
  const sourceRef = req.body.sourceRef || '';
  const badO = badIds({ offerId, sellerId }); if (badO.length) return res.status(400).json({ error: 'identificador no válido: ' + badO.join(', ') });
  const nO = badNums({ kWh, priceCents }); if (nO.length) return numError(res, nO);
  const sellerRole = await roleOfAccount(sellerId);
  // Firma la organización del rol de la cuenta vendedora
  const submitRole = sellerRole === 'seller' ? 'seller' : (sellerRole === 'client' ? 'client' : 'seller');
  try { const out = await submit(submitRole, 'Contract:CreateOffer', offerId, sellerId, energyType, currency, String(kWh), String(priceCents), String(sourceRef)); addKnownAccount(sellerId, sellerRole); res.json({ ...out, submitRole }); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.post('/api/buy', async (req,res)=>{
  const offerId = req.body.offerId || req.body.id;
  const buyerId = req.body.buyerId || req.body.buyer;
  const kWh = req.body.kWh || req.body.amount || req.body.amountKWh;
  const badB = badIds({ offerId, buyerId }); if (badB.length) return res.status(400).json({ error: 'identificador no válido: ' + badB.join(', ') });
  if (badNums({ kWh }).length) return numError(res, ['kWh']);
  const buyerRole = await roleOfAccount(buyerId);
  const submitRole = buyerRole === 'buyer' ? 'buyer' : (buyerRole === 'client' ? 'client' : 'buyer');
  try { const out = await submit(submitRole, 'Contract:BuyFromOffer', offerId, buyerId, String(kWh)); addKnownAccount(buyerId, buyerRole); res.json({ ...out, submitRole }); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/offer/:id', async (req,res)=>{
  try { const o = await evaluate('client', 'Contract:ReadOffer', req.params.id); res.json(o); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/offers/open', async (req,res)=>{
  try { const o = await evaluate('client', 'Contract:ListOpenOffers'); res.json(o); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/offers/history/:id', async (req,res)=>{
  try { const o = await evaluate('client', 'Contract:GetOfferHistory', req.params.id); res.json(o); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});

// Demandas (cuentas buyer o client)
app.post('/api/demand', async (req,res)=>{
  const demandId = req.body.demandId || req.body.id;
  const requesterId = req.body.requesterId || req.body.requester;
  const energyType = req.body.energyType;
  const currency = req.body.currency;
  const kWh = req.body.kWh || req.body.requestedKWh;
  const maxPriceCents = req.body.maxPriceCents || req.body.maxPriceCentsPerKWh;
  const badD = badIds({ demandId, requesterId }); if (badD.length) return res.status(400).json({ error: 'identificador no válido: ' + badD.join(', ') });
  const nD = badNums({ kWh, maxPriceCents }); if (nD.length) return numError(res, nD);
  const requesterRole = await roleOfAccount(requesterId);
  const submitRole = requesterRole === 'client' ? 'client' : 'buyer';
  try {
    const out = await submit(submitRole, 'Contract:CreateDemand', demandId, requesterId, energyType, currency, String(kWh), String(maxPriceCents));
    addKnownAccount(requesterId, requesterRole);
    const auto = await autoFulfillDemand({ demandId, requesterId, requesterRole, energyType, currency, kWh, maxPriceCents });
    res.json({ created: out, auto, submitRole });
  } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/demand/:id', async (req,res)=>{
  try { const d = await evaluate('client', 'Contract:ReadDemand', req.params.id); res.json(d); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.post('/api/demand/cancel', async (req,res)=>{
  const { demandId } = req.body;
  try {
    // Firma la organización de la cuenta que hizo la demanda (buyer o client)
    let submitRole = 'buyer';
    try { const d = await evaluate('client','Contract:ReadDemand', demandId); if(d && d.requester && await roleOfAccount(d.requester)==='client') submitRole = 'client'; } catch{ /* se usa buyer */ }
    const out = await submit(submitRole, 'Contract:CancelDemand', demandId);
    res.json(out);
  } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/demands/open', async (req,res)=>{
  try { const list = await evaluate('client', 'Contract:ListOpenDemands'); res.json(list); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});

// Emparejamiento y trades
app.post('/api/match', async (req,res)=>{
  const { tradeId, offerId, demandId, kWh } = req.body;
  const badM = badIds({ tradeId, offerId, demandId }); if (badM.length) return res.status(400).json({ error: 'identificador no válido: ' + badM.join(', ') });
  if (badNums({ kWh }).length) return numError(res, ['kWh']);
  try {
    let submitRole = 'buyer';
    try { const d = await evaluate('client','Contract:ReadDemand', demandId); if(d && d.requester){ submitRole = await roleOfAccount(d.requester)==='client' ? 'client' : 'buyer'; } } catch{ /* se usa buyer */ }
    const out = await submit(submitRole, 'Contract:MatchOfferDemand', tradeId, offerId, demandId, String(kWh));
    res.json({ ...out, submitRole });
  } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/trade/:id', async (req,res)=>{
  try { const t = await evaluate('client', 'Contract:ReadTrade', req.params.id); res.json(t); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/trades/byAccount/:id', async (req,res)=>{
  try { const list = await evaluate('client', 'Contract:ListTradesByAccount', req.params.id); res.json(list); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/trades/history/:id', async (req,res)=>{
  try { const list = await evaluate('client', 'Contract:GetTradeHistory', req.params.id); res.json(list); } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
// Borrado de oferta (si el chaincode desplegado tiene DeleteOffer)
app.delete('/api/offer/:id', async (req,res)=>{
  const id = String(req.params.id||'').trim();
  if(!id) return res.status(400).json({error:'id required'});
  try {
    const ok = await supportsFcn('Contract:DeleteOffer');
    if(ok){
      // El rol se deduce de la cuenta vendedora
      let submitRole = 'seller';
      try { const offer = await evaluate('client','Contract:ReadOffer', id); if(offer && offer.seller){ submitRole = await roleOfAccount(offer.seller)==='client'?'client':'seller'; } } catch{ /* se usa seller */ }
      try { await submit(submitRole,'Contract:DeleteOffer', id); }
      catch(e){ if(!String(e).toLowerCase().includes('not found')) return res.status(errStatus(e)).json({ error:String(e) }); }
      return res.json({ ok:true, onChain:true, supported:true, submitRole });
    } else {
      return res.json({ ok:false, onChain:false, supported:false, message:'DeleteOffer not supported' });
    }
  } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
// Borrado de demanda (si el chaincode desplegado tiene DeleteDemand)
app.delete('/api/demand/:id', async (req,res)=>{
  const id = String(req.params.id||'').trim();
  if(!id) return res.status(400).json({error:'id required'});
  try {
    const ok = await supportsFcn('Contract:DeleteDemand');
    if(ok){
      let submitRole = 'buyer';
      try { const d = await evaluate('client','Contract:ReadDemand', id); if(d && d.requester){ const r=await roleOfAccount(d.requester); submitRole = r==='client'?'client':'buyer'; } } catch{ /* se usa buyer */ }
      try { await submit(submitRole,'Contract:DeleteDemand', id); }
      catch(e){ if(!String(e).toLowerCase().includes('not found')) return res.status(errStatus(e)).json({ error:String(e) }); }
      return res.json({ ok:true, onChain:true, supported:true, submitRole });
    } else {
      return res.json({ ok:false, onChain:false, supported:false, message:'DeleteDemand not supported' });
    }
  } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
app.get('/api/capabilities', async (req,res)=>{
  try {
    const deleteOffer = await supportsFcn('Contract:DeleteOffer');
    const deleteDemand = await supportsFcn('Contract:DeleteDemand');
    res.json({ deleteOffer, deleteDemand });
  } catch(e){ res.status(errStatus(e)).json({error:String(e)}); }
});
// Rutas /api que no existen
app.all('/api/*', (req, res) => res.status(404).json({ error: 'ruta no encontrada' }));
// Interfaz: cualquier otra ruta devuelve la SPA
app.get('*', (req,res)=>{
  res.sendFile(path.join(__dirname, 'public/index.html'));
});

// Al arrancar se cancelan las ofertas y demandas que quedaron abiertas de la sesión
// anterior. Se cancelan (no se borran) para que sigan siendo consultables en el
// ledger. SKIP_PURGE=1 lo desactiva.
async function purgeMarketplace(){
  if(process.env.SKIP_PURGE==='1') { console.log('[purge] omitida (SKIP_PURGE=1)'); return; }
  const LOG = process.env.LOG_PURGE==='1';
  const maxRetries = parseInt(process.env.PURGE_RETRIES||'12',10); // unos 24 s con intervalos de 2 s
  const intervalMs = parseInt(process.env.PURGE_INTERVAL_MS||'2000',10);
  let offers=[], demands=[]; let ready=false; let attempt=0;
  // Se reintenta hasta que el chaincode responde
  while(attempt<maxRetries && !ready){
    attempt++;
    try {
      offers = await evaluate('client','Contract:ListOpenOffers');
      demands = await evaluate('client','Contract:ListOpenDemands');
      if(Array.isArray(offers) && Array.isArray(demands)) ready=true; else throw new Error('lists not ready');
    } catch(e){
      if(LOG) console.log('[purge] intento', attempt, 'error', String(e));
      if(attempt>=maxRetries){ console.log('[purge] sin respuesta del chaincode:', String(e)); break; }
      await new Promise(r=>setTimeout(r, intervalMs));
    }
  }
  if(!ready){ return; }
  let nOffers=0, nDemands=0;
  for(const o of offers){
    try {
      const role = await roleOfAccount(o.seller)==='client' ? 'client' : 'seller';
      await submit(role,'Contract:CancelOffer', o.id);
      nOffers++;
    } catch(e){ if(LOG) console.log('[purge] oferta', o.id, 'error', String(e)); }
  }
  for(const d of demands){
    try {
      const role = await roleOfAccount(d.requester)==='client' ? 'client' : 'buyer';
      await submit(role,'Contract:CancelDemand', d.id);
      nDemands++;
    } catch(e){ if(LOG) console.log('[purge] demanda', d.id, 'error', String(e)); }
  }
  console.log(`[purge] ofertas canceladas: ${nOffers}, demandas canceladas: ${nDemands}`);
}

const PORT = process.env.PORT || 5173;
app.listen(PORT, ()=> {
  console.log(`App on http://localhost:${PORT}`);
  // La purga va en segundo plano para no retrasar el arranque si hay muchas ofertas abiertas
  purgeMarketplace().catch(e=> console.log('[purge] error:', String(e)));
});
