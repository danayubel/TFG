'use strict';

const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

/**
 * Pure read-only query workload (ListOpenOffers). No secondary index exists in this
 * chaincode - every call does a full scan of the world state filtering by key prefix
 * (see ANALYSIS.md, "Puntos críticos a conocer" #3) - so this is the workload to run
 * again after createOffer.js has built up a large number of offers, to see query
 * latency degrade with ledger size and put a number on that documented limitation.
 */
class ListOpenOffersWorkload extends WorkloadModuleBase {
    async submitTransaction() {
        // ListOpenOffers has no role/MSP restriction in the chaincode, so any identity
        // works here.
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
