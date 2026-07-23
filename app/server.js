import express from 'express';
import morgan from 'morgan';
import path from 'path';
import { fileURLToPath } from 'url';
import { Gateway, Wallets } from 'fabric-network';
import fs from 'fs';
import { randomUUID } from 'crypto';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

const app = express();
// Toggle HTTP logs with env (disabled by default)
const LOG_HTTP = process.env.LOG_HTTP === '1';
if (LOG_HTTP) {
  app.use(morgan('dev'));
}
app.use(express.json());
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
  // Prefer Admin@org, then fall back to first user dir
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
    // fallback to any user folder (e.g., User1@org)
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
  // Fallback static profile (localhost TLS, absolute crypto paths)
  const base = '/home/daniel/TFGv11/config/crypto-config';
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
        orderers: ['orderer1.etsi.com'],
        peers: {
          'peer0.buyer.etsi.com': { endorsingPeer: true, chaincodeQuery: true, ledgerQuery: true, eventSource: true },
          'peer0.seller.etsi.com': { endorsingPeer: true, chaincodeQuery: true, ledgerQuery: true, eventSource: true },
          'peer0.client.etsi.com': { endorsingPeer: true, chaincodeQuery: true, ledgerQuery: true, eventSource: true }
        }
      }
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
  await gw.connect(ccp, { wallet, identity: 'appUser', discovery: { enabled: DISCOVERY, asLocalhost: true } });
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

// Helper: check if chaincode supports a function from metadata
async function supportsFcn(name){
  const bareName = name.includes(':') ? name.split(':').pop() : name;
  try { const meta = await evaluate('client', 'org.hyperledger.fabric:GetMetadata'); return JSON.stringify(meta).includes(`"${bareName}"`); } catch { return false; }
}

// --- Known accounts registry (ensure defaults & optional on-chain bootstrap) ---
const KNOWN_ACCOUNTS = new Map();
function addKnownAccount(id, role){ if(!id) return; const r=role||'client'; if(!KNOWN_ACCOUNTS.has(id)) KNOWN_ACCOUNTS.set(id,{id,role:r}); }
function seedDefaults(){ ['buyer','seller','client'].forEach(r=> addKnownAccount(r+'1', r)); }
seedDefaults();

// Helper to check if an on-chain account already exists to avoid noisy endorsement errors
async function accountExists(id){
  try { await evaluate('buyer','Contract:GetBalance', id); return true; } catch { return false; }
}

// Quiet registration of defaults (skips if already present). Set QUIET_DEFAULTS=1 to disable attempts entirely.
async function tryRegisterDefault(id, role, balanceCents){
  if(process.env.QUIET_DEFAULTS === '1') return; // allow disabling via env
  if(await accountExists(id)) return; // already on-chain, skip
  try { await submit(role, 'Contract:RegisterAccount', id, role, String(balanceCents)); }
  catch(e){
    // If some other transient error (e.g. chaincode not ready yet) we ignore; we purposely avoided the 'exists' case above
  }
}

// Kick off background registration after small delay so network is presumably up (single attempt per account)
setTimeout(()=>{ tryRegisterDefault('buyer1','buyer',0); tryRegisterDefault('seller1','seller',0); tryRegisterDefault('client1','client',0); }, 2500);

// Helper auto-fulfill demand using open offers <= max price (role aware)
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

// Helper to get role of a known account (defaults to client so it has broad perms)
function roleOfAccount(id){ const acc = Array.from(KNOWN_ACCOUNTS.values()).find(a=>a.id===id); return acc?acc.role:'client'; }

// API
app.get('/api/metadata', async (req,res)=>{
  try { const meta = await evaluate('client', 'org.hyperledger.fabric:GetMetadata'); res.json(meta); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/balance/:id', async (req,res)=>{
  try { const bal = await evaluate('buyer', 'Contract:GetBalance', req.params.id); res.json(bal); } catch(e){ res.status(500).json({error:String(e)}); }
});
// List accounts known to the app (with roles)
app.get('/api/accounts', async (req,res)=>{
  try { seedDefaults(); res.json(Array.from(KNOWN_ACCOUNTS.values())); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.post('/api/account', async (req,res)=>{
  const {id, role, balanceCents} = req.body;
  try { const out = await submit(role||'client', 'Contract:RegisterAccount', id, role, String(balanceCents||0)); addKnownAccount(id, role); res.json(out); } catch(e){
    // If already exists, still track it so UI can use it
    if(String(e).toLowerCase().includes('exists')){ addKnownAccount(id, role); return res.json({ ok:true, note:'already existed' }); }
    res.status(500).json({error:String(e)});
  }
});
// Delete account if supported by chaincode (supports /api/account/:id and /api/account?id=)
app.delete('/api/account/:id?', async (req,res)=>{
  const idRaw = req.params.id || req.query.id || (req.body && req.body.id) || '';
  const id = String(idRaw).trim();
  if(!id) return res.status(400).json({error:'id required'});
  try {
    const ok = await supportsFcn('Contract:DeleteAccount');
    let onChain = false;
    if(ok){
      const submitRole = roleOfAccount(id);
      try { await submit(submitRole,'Contract:DeleteAccount', id); onChain = true; }
      catch(e){
        if(!String(e).toLowerCase().includes('not found')) return res.status(500).json({ error:String(e) });
      }
    }
    KNOWN_ACCOUNTS.delete(id);
    res.json({ ok:true, onChain });
  } catch(e){ res.status(500).json({error:String(e)}); }
});
app.post('/api/offer', async (req,res)=>{
  // Accept both legacy and new body field names
  const offerId = req.body.offerId || req.body.id;
  const sellerId = req.body.sellerId || req.body.seller;
  const energyType = req.body.energyType;
  const currency = req.body.currency;
  const kWh = req.body.kWh || req.body.amountKWh;
  const priceCents = req.body.priceCents || req.body.priceCentsPerKWh;
  const sourceRef = req.body.sourceRef || '';
  if(!offerId || !sellerId) return res.status(400).json({error:'offerId & sellerId required'});
  const sellerRole = roleOfAccount(sellerId);
  // seller or client can create offers (and even buyer if desired)
  const submitRole = sellerRole === 'seller' ? 'seller' : (sellerRole === 'client' ? 'client' : 'seller');
  try { const out = await submit(submitRole, 'Contract:CreateOffer', offerId, sellerId, energyType, currency, String(kWh), String(priceCents), String(sourceRef)); addKnownAccount(sellerId, sellerRole); res.json({ ...out, submitRole }); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.post('/api/buy', async (req,res)=>{
  const offerId = req.body.offerId || req.body.id;
  const buyerId = req.body.buyerId || req.body.buyer;
  const kWh = req.body.kWh || req.body.amount || req.body.amountKWh;
  if(!offerId || !buyerId) return res.status(400).json({error:'offerId & buyerId required'});
  const buyerRole = roleOfAccount(buyerId);
  const submitRole = buyerRole === 'buyer' ? 'buyer' : (buyerRole === 'client' ? 'client' : 'buyer');
  try { const out = await submit(submitRole, 'Contract:BuyFromOffer', offerId, buyerId, String(kWh)); addKnownAccount(buyerId, buyerRole); res.json({ ...out, submitRole }); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/offer/:id', async (req,res)=>{
  try { const o = await evaluate('client', 'Contract:ReadOffer', req.params.id); res.json(o); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/offers/open', async (req,res)=>{
  try { const o = await evaluate('client', 'Contract:ListOpenOffers'); res.json(o); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/offers/history/:id', async (req,res)=>{
  try { const o = await evaluate('client', 'Contract:GetOfferHistory', req.params.id); res.json(o); } catch(e){ res.status(500).json({error:String(e)}); }
});

// New: Demands (allow buyer or client)
app.post('/api/demand', async (req,res)=>{
  // Normalize field names from UI
  const demandId = req.body.demandId || req.body.id;
  const requesterId = req.body.requesterId || req.body.requester;
  const energyType = req.body.energyType;
  const currency = req.body.currency;
  const kWh = req.body.kWh || req.body.requestedKWh;
  const maxPriceCents = req.body.maxPriceCents || req.body.maxPriceCentsPerKWh;
  if(!requesterId || !/^[\w-]+$/.test(requesterId)) return res.status(400).json({error:'Invalid requester'});
  if(!demandId) return res.status(400).json({error:'demandId required'});
  const requesterRole = roleOfAccount(requesterId);
  const submitRole = requesterRole === 'client' ? 'client' : 'buyer';
  try {
    const out = await submit(submitRole, 'Contract:CreateDemand', demandId, requesterId, energyType, currency, String(kWh), String(maxPriceCents));
    addKnownAccount(requesterId, requesterRole);
    const auto = await autoFulfillDemand({ demandId, requesterId, requesterRole, energyType, currency, kWh, maxPriceCents });
    res.json({ created: out, auto, submitRole });
  } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/demand/:id', async (req,res)=>{
  try { const d = await evaluate('client', 'Contract:ReadDemand', req.params.id); res.json(d); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.post('/api/demand/cancel', async (req,res)=>{
  const { demandId } = req.body;
  try { const out = await submit('buyer', 'Contract:CancelDemand', demandId); res.json(out); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/demands/open', async (req,res)=>{
  try { const list = await evaluate('client', 'Contract:ListOpenDemands'); res.json(list); } catch(e){ res.status(500).json({error:String(e)}); }
});

// New: Matching and Trades
app.post('/api/match', async (req,res)=>{
  const { tradeId, offerId, demandId, kWh } = req.body;
  try {
    let submitRole = 'buyer';
    try { const d = await evaluate('client','Contract:ReadDemand', demandId); if(d && d.requester){ submitRole = roleOfAccount(d.requester)==='client' ? 'client' : 'buyer'; } } catch{/* fall back to buyer */}
    const out = await submit(submitRole, 'Contract:MatchOfferDemand', tradeId, offerId, demandId, String(kWh));
    res.json({ ...out, submitRole });
  } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/trade/:id', async (req,res)=>{
  try { const t = await evaluate('client', 'Contract:ReadTrade', req.params.id); res.json(t); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/trades/byAccount/:id', async (req,res)=>{
  try { const list = await evaluate('client', 'Contract:ListTradesByAccount', req.params.id); res.json(list); } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/trades/history/:id', async (req,res)=>{
  try { const list = await evaluate('client', 'Contract:GetTradeHistory', req.params.id); res.json(list); } catch(e){ res.status(500).json({error:String(e)}); }
});
// Delete offer if supported by chaincode
app.delete('/api/offer/:id', async (req,res)=>{
  const id = String(req.params.id||'').trim();
  if(!id) return res.status(400).json({error:'id required'});
  try {
    const ok = await supportsFcn('Contract:DeleteOffer');
    if(ok){
      // Determine seller to infer role (fallback seller)
      let submitRole = 'seller';
      try { const offer = await evaluate('client','Contract:ReadOffer', id); if(offer && offer.seller){ submitRole = roleOfAccount(offer.seller)==='client'?'client':'seller'; } } catch{/* ignore */}
      try { await submit(submitRole,'Contract:DeleteOffer', id); } catch(e){ /* swallow not found / status errors */ }
      return res.json({ ok:true, onChain:true, supported:true, submitRole });
    } else {
      return res.json({ ok:false, onChain:false, supported:false, message:'DeleteOffer not supported' });
    }
  } catch(e){ res.status(500).json({error:String(e)}); }
});
// Delete demand if supported by chaincode
app.delete('/api/demand/:id', async (req,res)=>{
  const id = String(req.params.id||'').trim();
  if(!id) return res.status(400).json({error:'id required'});
  try {
    const ok = await supportsFcn('Contract:DeleteDemand');
    if(ok){
      let submitRole = 'buyer';
      try { const d = await evaluate('client','Contract:ReadDemand', id); if(d && d.requester){ const r=roleOfAccount(d.requester); submitRole = r==='client'?'client':'buyer'; } } catch{/* ignore */}
      try { await submit(submitRole,'Contract:DeleteDemand', id); } catch(e){ }
      return res.json({ ok:true, onChain:true, supported:true, submitRole });
    } else {
      return res.json({ ok:false, onChain:false, supported:false, message:'DeleteDemand not supported' });
    }
  } catch(e){ res.status(500).json({error:String(e)}); }
});
app.get('/api/capabilities', async (req,res)=>{
  try {
    const deleteOffer = await supportsFcn('Contract:DeleteOffer');
    const deleteDemand = await supportsFcn('Contract:DeleteDemand');
    res.json({ deleteOffer, deleteDemand });
  } catch(e){ res.status(500).json({error:String(e)}); }
});
// UI
app.get('*', (req,res)=>{
  res.sendFile(path.join(__dirname, 'public/index.html'));
});

async function purgeMarketplace(){
  if(process.env.SKIP_PURGE==='1') { console.log('[purge] skipped (SKIP_PURGE=1)'); return; }
  const LOG = process.env.LOG_PURGE==='1';
  const maxRetries = parseInt(process.env.PURGE_RETRIES||'12',10); // ~24s if interval=2s
  const intervalMs = parseInt(process.env.PURGE_INTERVAL_MS||'2000',10);
  let supportsDeleteOffer=false, supportsDeleteDemand=false, supportsCancelOffer=false, supportsCancelDemand=false;
  let offers=[], demands=[]; let ready=false; let attempt=0;
  while(attempt<maxRetries && !ready){
    attempt++;
    try {
      supportsDeleteOffer = await supportsFcn('Contract:DeleteOffer');
      supportsDeleteDemand = await supportsFcn('Contract:DeleteDemand');
      supportsCancelOffer = await supportsFcn('Contract:CancelOffer');
      supportsCancelDemand = await supportsFcn('Contract:CancelDemand');
      try { offers = await evaluate('client','Contract:ListOpenOffers'); } catch(e){ if(LOG) console.log('[purge] ListOpenOffers fail', String(e)); }
      try { demands = await evaluate('client','Contract:ListOpenDemands'); } catch(e){ if(LOG) console.log('[purge] ListOpenDemands fail', String(e)); }
      if(Array.isArray(offers) && Array.isArray(demands)) ready=true; else throw new Error('lists not ready');
    } catch(e){
      if(LOG) console.log('[purge] attempt', attempt, 'err', String(e));
      if(attempt>=maxRetries){ console.log('[purge] giving up:', String(e)); break; }
      await new Promise(r=>setTimeout(r, intervalMs));
    }
  }
  if(!ready){ return; }
  let delOffers=0, delDemands=0;
  if(Array.isArray(offers)){
    for(const o of offers){
      try {
        if(supportsDeleteOffer){
          const sellerRole = (o && o.seller && o.seller.toLowerCase().includes('client')) ? 'client':'seller';
          await submit(sellerRole,'Contract:DeleteOffer', o.id);
        } else if(supportsCancelOffer){
          await submit('seller','Contract:CancelOffer', o.id);
        }
        delOffers++;
      } catch(e){ if(LOG) console.log('[purge] offer', o.id, 'err', String(e)); }
    }
  }
  if(Array.isArray(demands)){
    for(const d of demands){
      try {
        if(supportsDeleteDemand){
          const reqRole = (d && d.requester && d.requester.toLowerCase().includes('client')) ? 'client':'buyer';
          await submit(reqRole,'Contract:DeleteDemand', d.id);
        } else if(supportsCancelDemand){
          await submit('buyer','Contract:CancelDemand', d.id);
        }
        delDemands++;
      } catch(e){ if(LOG) console.log('[purge] demand', d.id, 'err', String(e)); }
    }
  }
  console.log(`[purge] offers:${delOffers} demands:${delDemands} (deleteOffer=${supportsDeleteOffer} deleteDemand=${supportsDeleteDemand})`);
}

const PORT = process.env.PORT || 5173;
(async () => {
  await purgeMarketplace();
  app.listen(PORT, ()=> console.log(`App on http://localhost:${PORT}`));
})();
