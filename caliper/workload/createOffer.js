'use strict';

const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

const ENERGY_TYPES = ['eolic', 'photovoltaic', 'hydro', 'biomass'];

/**
 * Crea una oferta nueva por transacción a nombre de seller1, con sourceRef.
 * Sin claves compartidas entre transacciones.
 */
class CreateOfferWorkload extends WorkloadModuleBase {
    constructor() {
        super();
        this.txIndex = 0;
        // Sufijo aleatorio para no repetir IDs entre ejecuciones
        this.runId = Math.random().toString(36).slice(2, 8);
    }

    async initializeWorkloadModule(workerIndex, totalWorkers, roundIndex, roundArguments, sutAdapter, sutContext) {
        await super.initializeWorkloadModule(workerIndex, totalWorkers, roundIndex, roundArguments, sutAdapter, sutContext);
        // Se crea seller1 si no existe (el error "exists" se ignora)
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
