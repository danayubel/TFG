'use strict';

const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

const POOL_SIZE = 5;
const OFFER_KWH = 1000000; // suficiente para que ninguna oferta se agote durante la ronda
const PRICE_CENTS = 10;

/**
 * Compra 1 kWh, por turnos, de un conjunto de 5 ofertas creadas al inicio.
 * Cada worker usa su propia cuenta compradora (bench-buyer-w<n>), pero todas las
 * compras pagan a la misma cuenta vendedora (seller1). Con control de tasa fijo,
 * Caliper envía sin esperar a que confirmen las anteriores, así que varias
 * transacciones leen la misma versión de esas cuentas y la mayoría se invalida
 * con MVCC_READ_CONFLICT. La contención se busca a propósito.
 */
class BuyFromOfferWorkload extends WorkloadModuleBase {
    constructor() {
        super();
        this.txIndex = 0;
        this.offerIds = [];
        this.buyerId = '';
        // Sufijo por ejecución: las ofertas de una ejecución anterior pueden estar canceladas
        // (la app cancela las ofertas abiertas al arrancar)
        this.runId = Math.random().toString(36).slice(2, 8);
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

        // Solo se ignora "exists"; cualquier otro error tiene que salir aquí y no en mitad de la ronda
        for (let i = 0; i < POOL_SIZE; i++) {
            const offerId = `bench-pool-${this.runId}-w${this.workerIndex}-${i}`;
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

// Ignora solo el error "exists" (normal si se repite la prueba sobre el mismo ledger)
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
