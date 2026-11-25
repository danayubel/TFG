'use strict';

const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

/**
 * Consulta de solo lectura (ListOpenOffers). No hay índices secundarios: cada
 * llamada recorre todas las ofertas (rango de claves offer:), así que la latencia
 * crece con el número de ofertas.
 */
class ListOpenOffersWorkload extends WorkloadModuleBase {
    async submitTransaction() {
        // ListOpenOffers no tiene restricción de rol ni de MSP
        await this.sutAdapter.sendRequests({
            contractId: 'energy',
            contractFunction: 'Contract:ListOpenOffers',
            invokerIdentity: 'ClientAdmin',
            invokerMspId: 'ClientMSP',
            contractArguments: [],
            readOnly: true,
        });
    }
}

function createWorkloadModule() {
    return new ListOpenOffersWorkload();
}

module.exports.createWorkloadModule = createWorkloadModule;
