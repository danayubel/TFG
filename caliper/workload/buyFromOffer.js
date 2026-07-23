'use strict';

const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

const POOL_SIZE = 5;
const OFFER_KWH = 1000000; // large enough that no worker can ever exhaust an offer mid-round
const PRICE_CENTS = 10;

/**
 * Buys 1 kWh from a small pool of pre-created offers, round-robin, using a dedicated
 * per-worker funded buyer account. This is the deliberate "hot key" write workload:
 * every call from a given worker writes to that SAME buyer account's balance, so under
 * open-loop concurrent load (Caliper's fixed-rate control keeps submitting at the
 * target TPS without waiting for prior calls to commit) several in-flight transactions
 * routinely read that account at the same version and race to commit.
 *
 * Expect a real, non-trivial failure rate here with status MVCC_READ_CONFLICT - this is
 * NOT a bug. It is Hyperledger Fabric's optimistic concurrency control doing exactly its
 * job: only the first writer to a key within a block-cut window is validated, the rest
 * are correctly rejected rather than silently corrupting the balance (contrast with the
 * self-trade bug in chaincode/energy/energy_test.go, which corrupted the balance instead
 * of merely failing). It quantifies a real tradeoff worth discussing in the memoria: a
 * marketplace with popular accounts/offers will see write throughput bounded by
 * per-key contention, not just raw peer/orderer capacity.
 */
class BuyFromOfferWorkload extends WorkloadModuleBase {
    constructor() {
        super();
        this.txIndex = 0;
        this.offerIds = [];
        this.buyerId = '';
    }

    async initializeWorkloadModule(workerIndex, totalWorkers, roundIndex, roundArguments, sutAdapter, sutContext) {
        await super.initializeWorkloadModule(workerIndex, totalWorkers, roundIndex, roundArguments, sutAdapter, sutContext);

        await ignoringAlreadyExists(() => this.sutAdapter.sendRequests({
            contractId: 'energy',
            contractFunction: 'Contract:RegisterAccount',
            invokerIdentity: 'SellerAdmin',
            invokerMspId: 'SellerMSP',
            contractArguments: ['seller1', 'seller', '0'],
            readOnly: false,
        }));

        this.buyerId = `bench-buyer-w${this.workerIndex}`;
        await ignoringAlreadyExists(() => this.sutAdapter.sendRequests({
            contractId: 'energy',
            contractFunction: 'Contract:RegisterAccount',
            invokerIdentity: 'BuyerAdmin',
            invokerMspId: 'BuyerMSP',
            contractArguments: [this.buyerId, 'buyer', '100000000'],
            readOnly: false,
        }));

        // Real failures here must NOT be swallowed: an offer id silently missing from the
        // chain but still added to the round-robin pool below would surface later as a
        // confusing "offer not found" error during the timed round instead of here, at setup.
        for (let i = 0; i < POOL_SIZE; i++) {
            const offerId = `bench-pool-w${this.workerIndex}-${i}`;
            await ignoringAlreadyExists(() => this.sutAdapter.sendRequests({
                contractId: 'energy',
                contractFunction: 'Contract:CreateOffer',
                invokerIdentity: 'SellerAdmin',
                invokerMspId: 'SellerMSP',
                contractArguments: [offerId, 'seller1', 'eolic', 'EUR', String(OFFER_KWH), String(PRICE_CENTS), ''],
                readOnly: false,
            }));
            this.offerIds.push(offerId);
        }
    }

    async submitTransaction() {
        const offerId = this.offerIds[this.txIndex % this.offerIds.length];
        this.txIndex++;
        await this.sutAdapter.sendRequests({
            contractId: 'energy',
            contractFunction: 'Contract:BuyFromOffer',
            invokerIdentity: 'BuyerAdmin',
            invokerMspId: 'BuyerMSP',
            contractArguments: [offerId, this.buyerId, '1'],
            readOnly: false,
        });
    }
}

// Swallows only "already exists" rejections (expected on a second run against the same
// ledger); anything else is a real problem and must not be hidden from the caller.
async function ignoringAlreadyExists(fn) {
    try {
        await fn();
    } catch (err) {
        if (!/exists/i.test(err.message || String(err))) {
            throw err;
        }
    }
}

function createWorkloadModule() {
    return new BuyFromOfferWorkload();
}

module.exports.createWorkloadModule = createWorkloadModule;
