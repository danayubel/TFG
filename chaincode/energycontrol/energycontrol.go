package main
package contractapi

import (
	"encoding/json"
	"fmt"

	"github.com/hyperledger/fabric-contract-api-go/v2/metadata"
)

// SmartContract provides functions for controlling the energy transactions
type SmartContract struct {
	contractapi.Contract
}

// EnergyTransaction describes the details of an energy transaction
type EnergyTransaction struct {
	Sender     string `json:"sender"`
	Receiver   string `json:"receiver"`
	EnergyType string `json:"energyType"`
	Tokens     int    `json:"tokens"`
}

// UserBalance keeps track of the token balance for each user
type UserBalance struct {
	Balance int `json:"balance"`
}

// SetTransaction creates a new energy transaction
func (s *SmartContract) SetTransaction(ctx contractapi.TransactionContextInterface, sender string, receiver string, energyType string, kwh int) error {
	// Calculating the cost in tokens
	tokens := kwh * 2

	// Fetch the balance of the sender
	senderBalanceBytes, err := ctx.GetStub().GetState(sender)
	if err != nil {
		return fmt.Errorf("failed to get sender balance: %w", err)
	}
	if senderBalanceBytes == nil {
		return fmt.Errorf("sender %s does not exist", sender)
	}

	// Unmarshal the balance
	var senderBalance UserBalance
	err = json.Unmarshal(senderBalanceBytes, &senderBalance)
	if err != nil {
		return fmt.Errorf("failed to unmarshal sender balance: %w", err)
	}

	// Check if sender has enough tokens
	if senderBalance.Balance < tokens {
		return fmt.Errorf("sender %s does not have enough tokens", sender)
	}

	// Fetch the balance of the receiver
	receiverBalanceBytes, err := ctx.GetStub().GetState(receiver)
	if err != nil {
		return fmt.Errorf("failed to get receiver balance: %w", err)
	}
	var receiverBalance UserBalance
	if receiverBalanceBytes == nil {
		receiverBalance = UserBalance{Balance: 0}
	} else {
		// Unmarshal the balance
		err = json.Unmarshal(receiverBalanceBytes, &receiverBalance)
		if err != nil {
			return fmt.Errorf("failed to unmarshal receiver balance: %w", err)
		}
	}

	// Update balances
	senderBalance.Balance -= tokens
	receiverBalance.Balance += tokens

	// Marshal and put state for sender
	senderBalanceBytes, err = json.Marshal(senderBalance)
	if err != nil {
		return fmt.Errorf("failed to marshal sender balance: %w", err)
	}
	err = ctx.GetStub().PutState(sender, senderBalanceBytes)
	if err != nil {
		return fmt.Errorf("failed to put state for sender: %w", err)
	}

	// Marshal and put state for receiver
	receiverBalanceBytes, err = json.Marshal(receiverBalance)
	if err != nil {
		return fmt.Errorf("failed to marshal receiver balance: %w", err)
	}
	err = ctx.GetStub().PutState(receiver, receiverBalanceBytes)
	if err != nil {
		return fmt.Errorf("failed to put state for receiver: %w", err)
	}

	// Create the energy transaction
	energyTransaction := EnergyTransaction{
		Sender:     sender,
		Receiver:   receiver,
		EnergyType: energyType,
		Tokens:     tokens,
	}

	energyTransactionBytes, err := json.Marshal(energyTransaction)
	if err != nil {
		return fmt.Errorf("failed to marshal energy transaction: %w", err)
	}

	transactionID := ctx.GetStub().GetTxID()
	err = ctx.GetStub().PutState(transactionID, energyTransactionBytes)
	if err != nil {
		return fmt.Errorf("failed to put state for energy transaction: %w", err)
	}

	return nil
}

// QueryTransaction returns the energy transaction details
