'use strict';

const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

/**
 * Registers a fresh buyer account per transaction (write-only, no dependency on prior
 * ledger state, no shared "hot" key across workers) - a baseline write-throughput
 * measurement for the marketplace chaincode.
 */
class RegisterAccountWorkload extends WorkloadModuleBase {
    constructor() {
        super();
        this.txIndex = 0;
        // Unique per process launch so re-running the benchmark against the same,
        // already-populated ledger never collides with IDs from a previous run.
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
