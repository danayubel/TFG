package main

import (
	"encoding/json"
	"fmt"

	"github.com/hyperledger/fabric-contract-api-go/tree/main/contractapi"
)

// SmartContract provides functions for control the food
// luego crearemos funciones de esta estructura
type SmartContract struct {
	contractapi.Contract
}

// Food describes basic details of what makes up a food
type Energy struct {
	//Los atributos tienen que ir siempre en mayuscula en golang
	Supplier string `json:"supplier"`
	Variety  string `json:"variety"`
}

func (s *SmartContract) Set(ctx contractapi.TransactionContextInterface, energyId string, supplier string, variety string) error {

	//Validaciones de sintaxis

	//validaciones de negocio

	energy := Energy{
		Supplier: supplier,
		Variety:  variety,
	}

	energyAsBytes, err := json.Marshal(energy) //para convertir en byte la structura food
	if err != nil {
		fmt.Printf("Marshal error: %s", err.Error())
		return err
	}

	return ctx.GetStub().PutState(energyId, energyAsBytes) //putstate permite guardar en el ledger
}

func (s *SmartContract) Query(ctx contractapi.TransactionContextInterface, energyId string) (*Energy, error) {

	energyAsBytes, err := ctx.GetStub().GetState(energyId)

	if err != nil {
		return nil, fmt.Errorf("Failed to read from world state. %s", err.Error())
	}

	if energyAsBytes == nil {
		return nil, fmt.Errorf("%s does not exist", energyId)
	}

	energy := new(Energy)

	err = json.Unmarshal(energyAsBytes, energy)
	if err != nil {
		return nil, fmt.Errorf("Unmarshal error. %s", err.Error())
	}

	return energy, nil
}

func main() {
	//en golang no tenemos que declarar la variable para darle un valor
	chaincode, err := contractapi.NewChaincode(new(SmartContract))

	if err != nil {
		fmt.Printf("Error create energycontrol chaincode: %s", err.Error())
		return
	}

	if err := chaincode.Start(); err != nil {
		fmt.Printf("Error starting energycontrol chaincode: %s", err.Error())
	}
}
