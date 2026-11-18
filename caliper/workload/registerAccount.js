'use strict';

const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

/**
 * Registra una cuenta compradora nueva por transacción. Es la medida base de
 * escritura: no hay ninguna clave compartida entre transacciones.
 */
class RegisterAccountWorkload extends WorkloadModuleBase {
    constructor() {
        super();
        this.txIndex = 0;
        // Sufijo aleatorio para no repetir IDs entre ejecuciones
        this.runId = Math.random().toString(36).slice(2, 8);
    }

    async submitTransaction() {
        this.txIndex++;
        const accountId = `bench-acct-${this.runId}-r${this.roundIndex}-w${this.workerIndex}-${this.txIndex}`;
        await this.sutAdapter.sendRequests({
            contractId: 'energy',
            contractFunction: 'Contract:RegisterAccount',
            invokerIdentity: 'BuyerAdmin',
            invokerMspId: 'BuyerMSP',
            contractArguments: [accountId, 'buyer', '1000'],
            readOnly: false,
        });
    }
}

function createWorkloadModule() {
    return new RegisterAccountWorkload();
}

module.exports.createWorkloadModule = createWorkloadModule;
