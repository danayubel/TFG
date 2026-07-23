'use strict';

const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

const ENERGY_TYPES = ['eolic', 'photovoltaic', 'hydro', 'biomass'];

/**
 * Creates a fresh open offer per transaction as seller1 (must already exist on the
 * ledger - see README). Exercises CreateOffer including the sourceRef (Guarantee of
 * Origin / meter-reading reference) field, write-only, no shared hot key.
 */
class CreateOfferWorkload extends WorkloadModuleBase {
    constructor() {
        super();
        this.txIndex = 0;
        // Unique per process launch so re-running the benchmark never collides with
        // offer ids created by a previous run against the same ledger.
        this.runId = Math.random().toString(36).slice(2, 8);
    }

    async initializeWorkloadModule(workerIndex, totalWorkers, roundIndex, roundArguments, sutAdapter, sutContext) {
        await super.initializeWorkloadModule(workerIndex, totalWorkers, roundIndex, roundArguments, sutAdapter, sutContext);
        // Idempotent: fine if seller1 already exists on the ledger from prior runs/usage,
        // anything else is a real setup problem and must not be hidden.
        try {
            await this.sutAdapter.sendRequests({
                contractId: 'energy',
                contractFunction: 'Contract:RegisterAccount',
                invokerIdentity: 'SellerAdmin',
                invokerMspId: 'SellerMSP',
                contractArguments: ['seller1', 'seller', '0'],
                readOnly: false,
            });
        } catch (err) {
            if (!/exists/i.test(err.message || String(err))) throw err;
        }
    }

    async submitTransaction() {
        this.txIndex++;
        const offerId = `bench-offer-${this.runId}-r${this.roundIndex}-w${this.workerIndex}-${this.txIndex}`;
        const energyType = ENERGY_TYPES[this.txIndex % ENERGY_TYPES.length];
        await this.sutAdapter.sendRequests({
            contractId: 'energy',
            contractFunction: 'Contract:CreateOffer',
            invokerIdentity: 'SellerAdmin',
            invokerMspId: 'SellerMSP',
            contractArguments: [offerId, 'seller1', energyType, 'EUR', '10', '50', `GO-BENCH-${offerId}`],
            readOnly: false,
        });
    }
}

function createWorkloadModule() {
    return new CreateOfferWorkload();
}

module.exports.createWorkloadModule = createWorkloadModule;
