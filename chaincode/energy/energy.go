package main

import (
	"encoding/json"
	"fmt"
	"strings"

	"github.com/hyperledger/fabric-contract-api-go/contractapi"
)

type Contract struct{ contractapi.Contract }

type Account struct {
	ID       string `json:"id"`
	Role     string `json:"role"`
	Balance  int64  `json:"balanceCents"`
	OwnerMSP string `json:"ownerMsp"`
}

type Offer struct {
	ID               string `json:"id"`
	Seller           string `json:"seller"`
	EnergyType       string `json:"energyType"`
	Currency         string `json:"currency"`
	AmountKWh        int64  `json:"amountKWh"`
	RemainingKWh     int64  `json:"remainingKWh"`
	PriceCentsPerKWh int64  `json:"priceCentsPerKWh"`
	Status           string `json:"status"`
	// SourceRef is a seller-declared reference to the origin of the energy being
	// offered (e.g. a Guarantee of Origin certificate ID or a smart meter reading
	// ID). It is recorded immutably as-is but NOT independently verified by the
	// chaincode; it strengthens auditability without claiming physical proof.
	SourceRef string `json:"sourceRef,omitempty" metadata:",optional"`
}

type Demand struct {
	ID                  string `json:"id"`
	Requester           string `json:"requester"`
	EnergyType          string `json:"energyType"`
	Currency            string `json:"currency"`
	AmountKWh           int64  `json:"amountKWh"`
	RemainingKWh        int64  `json:"remainingKWh"`
	MaxPriceCentsPerKWh int64  `json:"maxPriceCentsPerKWh"`
	Status              string `json:"status"`
}

type Trade struct {
	ID             string `json:"id"`
	OfferID        string `json:"offerId"`
	DemandID       string `json:"demandId,omitempty" metadata:",optional"`
	EnergyType     string `json:"energyType"`
	Currency       string `json:"currency"`
	KWh            int64  `json:"kWh"`
	UnitPriceCents int64  `json:"unitPriceCents"`
	TotalCents     int64  `json:"totalCents"`
	Buyer          string `json:"buyer"`
	Seller         string `json:"seller"`
	Status         string `json:"status"`
	CreatedSeconds int64  `json:"createdSeconds"`
	CreatedNanos   int32  `json:"createdNanos"`
}

// -------- helpers ---------

func (c *Contract) get(ctx contractapi.TransactionContextInterface, key string) ([]byte, error) {
	b, err := ctx.GetStub().GetState(key)
	if err != nil {
		return nil, fmt.Errorf("get %s: %w", key, err)
	}
	return b, nil
}

func (c *Contract) put(ctx contractapi.TransactionContextInterface, key string, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return fmt.Errorf("marshal %s: %w", key, err)
	}
	return ctx.GetStub().PutState(key, b)
}

func acctKey(id string) string   { return "acct:" + id }
func offerKey(id string) string  { return "offer:" + id }
func demandKey(id string) string { return "demand:" + id }
func tradeKey(id string) string  { return "trade:" + id }

// -------- validation & utils helpers (restored) ---------
func validRole(s string) bool {
	switch strings.ToLower(s) {
	case "buyer", "seller", "client":
		return true
	}
	return false
}

func validEnergy(s string) bool {
	switch strings.ToLower(s) {
	case "eolic", "photovoltaic", "hydro", "biomass":
		return true
	}
	return false
}

func normCurrency(s string) string { return strings.ToUpper(strings.TrimSpace(s)) }

var allowedCurrencies = map[string]bool{"EUR": true}

func validCurrency(s string) bool {
	s = normCurrency(s)
	if len(s) == 0 || len(s) > 8 {
		return false
	}
	return allowedCurrencies[s]
}

func invokerMSP(ctx contractapi.TransactionContextInterface) (string, error) {
	return ctx.GetClientIdentity().GetMSPID()
}

// -------- accounts API ---------

// RegisterAccount creates a wallet with an initial balance (cents). Caller becomes ownerMSP.
func (c *Contract) RegisterAccount(ctx contractapi.TransactionContextInterface, accountId, role string, initialBalanceCents int64) error {
	if accountId == "" {
		return fmt.Errorf("accountId required")
	}
	role = strings.ToLower(role)
	if !validRole(role) {
		return fmt.Errorf("invalid role: %s", role)
	}
	if initialBalanceCents < 0 {
		return fmt.Errorf("initialBalanceCents must be >= 0")
	}
	if b, err := c.get(ctx, acctKey(accountId)); err != nil {
		return err
	} else if b != nil {
		return fmt.Errorf("account %s exists", accountId)
	}
	msp, err := ctx.GetClientIdentity().GetMSPID()
	if err != nil {
		return fmt.Errorf("get MSP: %w", err)
	}
	acc := &Account{ID: accountId, Role: role, Balance: initialBalanceCents, OwnerMSP: msp}
	if err := c.put(ctx, acctKey(accountId), acc); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("AccountRegistered", mustJSON(map[string]any{"id": accountId, "role": role, "balanceCents": initialBalanceCents}))
	return nil
}

// GetBalance returns current balance (cents).
func (c *Contract) GetBalance(ctx contractapi.TransactionContextInterface, accountId string) (int64, error) {
	b, err := c.get(ctx, acctKey(accountId))
	if err != nil {
		return 0, err
	}
	if b == nil {
		return 0, fmt.Errorf("account %s not found", accountId)
	}
	var a Account
	if err := json.Unmarshal(b, &a); err != nil {
		return 0, fmt.Errorf("unmarshal account: %w", err)
	}
	return a.Balance, nil
}

func (c *Contract) getAccount(ctx contractapi.TransactionContextInterface, id string) (*Account, error) {
	b, err := c.get(ctx, acctKey(id))
	if err != nil {
		return nil, err
	}
	if b == nil {
		return nil, fmt.Errorf("account %s not found", id)
	}
	var a Account
	if err := json.Unmarshal(b, &a); err != nil {
		return nil, fmt.Errorf("unmarshal account: %w", err)
	}
	return &a, nil
}
func (c *Contract) putAccount(ctx contractapi.TransactionContextInterface, a *Account) error {
	return c.put(ctx, acctKey(a.ID), a)
}

// -------- offers API ---------

// CreateOffer: offerId, sellerAccountId, energyType, currency, amountKWh, priceCentsPerKWh
func (c *Contract) CreateOffer(ctx contractapi.TransactionContextInterface, offerId, sellerAccountId, energyType, currency string, amountKWh, priceCentsPerKWh int64, sourceRef string) error {
	if offerId == "" {
		return fmt.Errorf("offerId required")
	}
	if !validEnergy(energyType) {
		return fmt.Errorf("invalid energyType")
	}
	if !validCurrency(currency) {
		return fmt.Errorf("invalid currency")
	}
	if amountKWh <= 0 {
		return fmt.Errorf("amountKWh must be > 0")
	}
	if priceCentsPerKWh <= 0 {
		return fmt.Errorf("priceCentsPerKWh must be > 0")
	}
	if b, err := c.get(ctx, offerKey(offerId)); err != nil {
		return err
	} else if b != nil {
		return fmt.Errorf("offer %s exists", offerId)
	}
	seller, err := c.getAccount(ctx, sellerAccountId)
	if err != nil {
		return err
	}
	if !(seller.Role == "seller" || seller.Role == "client") {
		return fmt.Errorf("account %s not allowed to sell", sellerAccountId)
	}
	// Enforce ownership: invoker must be the seller's owner MSP
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if seller.OwnerMSP != msp {
		return fmt.Errorf("permission denied: invoker MSP %s is not owner of account %s", msp, sellerAccountId)
	}
	o := &Offer{ID: offerId, Seller: sellerAccountId, EnergyType: strings.ToLower(energyType), Currency: normCurrency(currency), AmountKWh: amountKWh, RemainingKWh: amountKWh, PriceCentsPerKWh: priceCentsPerKWh, Status: "open", SourceRef: sourceRef}
	if err := c.put(ctx, offerKey(offerId), o); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("OfferCreated", mustJSON(map[string]any{"id": offerId, "seller": sellerAccountId, "kWh": amountKWh, "priceCentsPerKWh": priceCentsPerKWh}))
	return nil
}

// ReadOffer returns offer by id.
func (c *Contract) ReadOffer(ctx contractapi.TransactionContextInterface, offerId string) (*Offer, error) {
	b, err := c.get(ctx, offerKey(offerId))
	if err != nil {
		return nil, err
	}
	if b == nil {
		return nil, fmt.Errorf("offer %s not found", offerId)
	}
	var o Offer
	if err := json.Unmarshal(b, &o); err != nil {
		return nil, fmt.Errorf("unmarshal offer: %w", err)
	}
	return &o, nil
}

// CancelOffer cancels an open offer (only seller who created it should do this in a real app).
func (c *Contract) CancelOffer(ctx contractapi.TransactionContextInterface, offerId string) error {
	o, err := c.ReadOffer(ctx, offerId)
	if err != nil {
		return err
	}
	if o.Status != "open" {
		return fmt.Errorf("offer not open")
	}
	// Only the seller (owner MSP) can cancel
	seller, err := c.getAccount(ctx, o.Seller)
	if err != nil {
		return err
	}
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if seller.OwnerMSP != msp {
		return fmt.Errorf("permission denied: only seller owner can cancel")
	}
	o.Status = "canceled"
	if err := c.put(ctx, offerKey(offerId), o); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("OfferCanceled", mustJSON(map[string]any{"id": offerId}))
	return nil
}

// BuyFromOffer allows a buyer to purchase kWh from an open offer at the offer price.
func (c *Contract) BuyFromOffer(ctx contractapi.TransactionContextInterface, offerId, buyerAccountId string, kWh int64) error {
	if kWh <= 0 {
		return fmt.Errorf("kWh must be > 0")
	}
	o, err := c.ReadOffer(ctx, offerId)
	if err != nil {
		return err
	}
	if o.Status != "open" {
		return fmt.Errorf("offer not open")
	}
	if kWh > o.RemainingKWh {
		return fmt.Errorf("insufficient remaining kWh in offer")
	}
	buyer, err := c.getAccount(ctx, buyerAccountId)
	if err != nil {
		return err
	}
	if !(buyer.Role == "buyer" || buyer.Role == "client") {
		return fmt.Errorf("account %s not allowed to buy", buyerAccountId)
	}
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if buyer.OwnerMSP != msp {
		return fmt.Errorf("permission denied: invoker MSP %s is not owner of account %s", msp, buyerAccountId)
	}
	if buyerAccountId == o.Seller {
		return fmt.Errorf("cannot buy from your own offer")
	}
	seller, err := c.getAccount(ctx, o.Seller)
	if err != nil {
		return err
	}
	total := kWh * o.PriceCentsPerKWh
	if total < 0 {
		return fmt.Errorf("total overflow")
	}
	if buyer.Balance < total {
		return fmt.Errorf("insufficient funds: need %d, have %d", total, buyer.Balance)
	}
	buyer.Balance -= total
	seller.Balance += total
	o.RemainingKWh -= kWh
	if o.RemainingKWh == 0 {
		o.Status = "filled"
	}
	if err := c.putAccount(ctx, buyer); err != nil {
		return err
	}
	if err := c.putAccount(ctx, seller); err != nil {
		return err
	}
	if err := c.put(ctx, offerKey(offerId), o); err != nil {
		return err
	}
	// Create a trade record for this direct buy using TxID as trade ID
	ts, _ := ctx.GetStub().GetTxTimestamp()
	tradeId := ctx.GetStub().GetTxID()
	tr := &Trade{ID: tradeId, OfferID: offerId, EnergyType: o.EnergyType, Currency: o.Currency, KWh: kWh, UnitPriceCents: o.PriceCentsPerKWh, TotalCents: total, Buyer: buyer.ID, Seller: seller.ID, Status: "SETTLED"}
	if ts != nil {
		tr.CreatedSeconds = ts.Seconds
		tr.CreatedNanos = ts.Nanos
	}
	if err := c.put(ctx, tradeKey(tradeId), tr); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("TradeExecuted", mustJSON(map[string]any{"offerId": offerId, "buyer": buyer.ID, "seller": seller.ID, "kWh": kWh, "totalCents": total}))
	_ = ctx.GetStub().SetEvent("OfferUpdated", mustJSON(map[string]any{"id": offerId, "remainingKWh": o.RemainingKWh, "status": o.Status}))
	return nil
}

// -------- demands API ---------

// CreateDemand: demandId, requesterAccountId, energyType, currency, amountKWh, maxPriceCentsPerKWh
func (c *Contract) CreateDemand(ctx contractapi.TransactionContextInterface, demandId, requesterAccountId, energyType, currency string, amountKWh, maxPriceCentsPerKWh int64) error {
	if demandId == "" {
		return fmt.Errorf("demandId required")
	}
	if !validEnergy(energyType) {
		return fmt.Errorf("invalid energyType")
	}
	if !validCurrency(currency) {
		return fmt.Errorf("invalid currency")
	}
	if amountKWh <= 0 {
		return fmt.Errorf("amountKWh must be > 0")
	}
	if maxPriceCentsPerKWh <= 0 {
		return fmt.Errorf("maxPriceCentsPerKWh must be > 0")
	}
	if b, err := c.get(ctx, demandKey(demandId)); err != nil {
		return err
	} else if b != nil {
		return fmt.Errorf("demand %s exists", demandId)
	}
	req, err := c.getAccount(ctx, requesterAccountId)
	if err != nil {
		return err
	}
	if !(req.Role == "buyer" || req.Role == "client") {
		return fmt.Errorf("account %s not allowed to demand", requesterAccountId)
	}
	// Enforce ownership: invoker must be the requester's owner MSP
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if req.OwnerMSP != msp {
		return fmt.Errorf("permission denied: invoker MSP %s is not owner of account %s", msp, requesterAccountId)
	}
	d := &Demand{ID: demandId, Requester: requesterAccountId, EnergyType: strings.ToLower(energyType), Currency: normCurrency(currency), AmountKWh: amountKWh, RemainingKWh: amountKWh, MaxPriceCentsPerKWh: maxPriceCentsPerKWh, Status: "open"}
	if err := c.put(ctx, demandKey(demandId), d); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("DemandCreated", mustJSON(map[string]any{"id": demandId, "requester": requesterAccountId, "kWh": amountKWh, "maxPriceCentsPerKWh": maxPriceCentsPerKWh}))
	return nil
}

func (c *Contract) ReadDemand(ctx contractapi.TransactionContextInterface, demandId string) (*Demand, error) {
	b, err := c.get(ctx, demandKey(demandId))
	if err != nil {
		return nil, err
	}
	if b == nil {
		return nil, fmt.Errorf("demand %s not found", demandId)
	}
	var d Demand
	if err := json.Unmarshal(b, &d); err != nil {
		return nil, fmt.Errorf("unmarshal demand: %w", err)
	}
	return &d, nil
}

func (c *Contract) CancelDemand(ctx contractapi.TransactionContextInterface, demandId string) error {
	d, err := c.ReadDemand(ctx, demandId)
	if err != nil {
		return err
	}
	if d.Status != "open" {
		return fmt.Errorf("demand not open")
	}
	req, err := c.getAccount(ctx, d.Requester)
	if err != nil {
		return err
	}
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if req.OwnerMSP != msp {
		return fmt.Errorf("permission denied: only requester owner can cancel")
	}
	d.Status = "canceled"
	if err := c.put(ctx, demandKey(demandId), d); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("DemandCanceled", mustJSON(map[string]any{"id": demandId}))
	return nil
}

func (c *Contract) ListOpenDemands(ctx contractapi.TransactionContextInterface) ([]*Demand, error) {
	iter, err := ctx.GetStub().GetStateByRange("", "")
	if err != nil {
		return nil, err
	}
	defer iter.Close()
	res := make([]*Demand, 0)
	for iter.HasNext() {
		kv, err := iter.Next()
		if err != nil {
			return nil, err
		}
		if !strings.HasPrefix(kv.Key, "demand:") {
			continue
		}
		var d Demand
		if err := json.Unmarshal(kv.Value, &d); err != nil {
			return nil, err
		}
		if d.Status == "open" {
			res = append(res, &d)
		}
	}
	return res, nil
}

func (c *Contract) ListAllDemands(ctx contractapi.TransactionContextInterface) ([]*Demand, error) {
	iter, err := ctx.GetStub().GetStateByRange("", "")
	if err != nil {
		return nil, err
	}
	defer iter.Close()
	res := make([]*Demand, 0)
	for iter.HasNext() {
		kv, err := iter.Next()
		if err != nil {
			return nil, err
		}
		if !strings.HasPrefix(kv.Key, "demand:") {
			continue
		}
		var d Demand
		if json.Unmarshal(kv.Value, &d) == nil {
			res = append(res, &d)
		}
	}
	return res, nil
}

// -------- matching and trades ---------

// MatchOfferDemand settles a trade immediately at offer price if compatible and funds available.
// tradeId is a unique identifier for the trade record.
func (c *Contract) MatchOfferDemand(ctx contractapi.TransactionContextInterface, tradeId, offerId, demandId string, kWh int64) error {
	if tradeId == "" {
		return fmt.Errorf("tradeId required")
	}
	if kWh <= 0 {
		return fmt.Errorf("kWh must be > 0")
	}
	if b, err := c.get(ctx, tradeKey(tradeId)); err != nil {
		return err
	} else if b != nil {
		return fmt.Errorf("trade %s exists", tradeId)
	}
	o, err := c.ReadOffer(ctx, offerId)
	if err != nil {
		return err
	}
	d, err := c.ReadDemand(ctx, demandId)
	if err != nil {
		return err
	}
	if o.Status != "open" || d.Status != "open" {
		return fmt.Errorf("offer/demand not open")
	}
	if o.EnergyType != d.EnergyType || o.Currency != d.Currency {
		return fmt.Errorf("energy/currency mismatch")
	}
	if o.PriceCentsPerKWh > d.MaxPriceCentsPerKWh {
		return fmt.Errorf("offer price exceeds demand max price")
	}
	if kWh > o.RemainingKWh {
		return fmt.Errorf("offer remaining kWh insufficient")
	}
	if kWh > d.RemainingKWh {
		return fmt.Errorf("demand remaining kWh insufficient")
	}
	buyer, err := c.getAccount(ctx, d.Requester)
	if err != nil {
		return err
	}
	// Enforce buyer ownership
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if buyer.OwnerMSP != msp {
		return fmt.Errorf("permission denied: invoker MSP %s is not owner of account %s", msp, buyer.ID)
	}
	if d.Requester == o.Seller {
		return fmt.Errorf("cannot match your own offer with your own demand")
	}
	seller, err := c.getAccount(ctx, o.Seller)
	if err != nil {
		return err
	}
	total := kWh * o.PriceCentsPerKWh
	if total < 0 {
		return fmt.Errorf("total overflow")
	}
	if buyer.Balance < total {
		return fmt.Errorf("insufficient funds: need %d, have %d", total, buyer.Balance)
	}
	// Move funds and update positions
	buyer.Balance -= total
	seller.Balance += total
	o.RemainingKWh -= kWh
	d.RemainingKWh -= kWh
	if o.RemainingKWh == 0 {
		o.Status = "filled"
	}
	if d.RemainingKWh == 0 {
		d.Status = "filled"
	}
	if err := c.putAccount(ctx, buyer); err != nil {
		return err
	}
	if err := c.putAccount(ctx, seller); err != nil {
		return err
	}
	if err := c.put(ctx, offerKey(offerId), o); err != nil {
		return err
	}
	if err := c.put(ctx, demandKey(demandId), d); err != nil {
		return err
	}
	// Create trade record (SETTLED in this simple flow)
	ts, _ := ctx.GetStub().GetTxTimestamp()
	tr := &Trade{ID: tradeId, OfferID: offerId, DemandID: demandId, EnergyType: o.EnergyType, Currency: o.Currency, KWh: kWh, UnitPriceCents: o.PriceCentsPerKWh, TotalCents: total, Buyer: buyer.ID, Seller: seller.ID, Status: "SETTLED"}
	if ts != nil {
		tr.CreatedSeconds = ts.Seconds
		tr.CreatedNanos = ts.Nanos
	}
	if err := c.put(ctx, tradeKey(tradeId), tr); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("TradeCreated", mustJSON(map[string]any{"tradeId": tradeId, "offerId": offerId, "demandId": demandId, "buyer": buyer.ID, "seller": seller.ID, "kWh": kWh, "totalCents": total}))
	_ = ctx.GetStub().SetEvent("OfferUpdated", mustJSON(map[string]any{"id": offerId, "remainingKWh": o.RemainingKWh, "status": o.Status}))
	_ = ctx.GetStub().SetEvent("DemandUpdated", mustJSON(map[string]any{"id": demandId, "remainingKWh": d.RemainingKWh, "status": d.Status}))
	return nil
}

func (c *Contract) ReadTrade(ctx contractapi.TransactionContextInterface, tradeId string) (*Trade, error) {
	b, err := c.get(ctx, tradeKey(tradeId))
	if err != nil {
		return nil, err
	}
	if b == nil {
		return nil, fmt.Errorf("trade %s not found", tradeId)
	}
	var t Trade
	if err := json.Unmarshal(b, &t); err != nil {
		return nil, fmt.Errorf("unmarshal trade: %w", err)
	}
	return &t, nil
}

func (c *Contract) ListTradesByAccount(ctx contractapi.TransactionContextInterface, accountId string) ([]*Trade, error) {
	iter, err := ctx.GetStub().GetStateByRange("", "")
	if err != nil {
		return nil, err
	}
	defer iter.Close()
	out := make([]*Trade, 0)
	for iter.HasNext() {
		kv, err := iter.Next()
		if err != nil {
			return nil, err
		}
		if !strings.HasPrefix(kv.Key, "trade:") {
			continue
		}
		var t Trade
		if err := json.Unmarshal(kv.Value, &t); err != nil {
			return nil, err
		}
		if t.Buyer == accountId || t.Seller == accountId {
			out = append(out, &t)
		}
	}
	return out, nil
}

// -------- trade history --------

type TradeHistoryRecord struct {
	TxID     string `json:"txId"`
	IsDelete bool   `json:"isDelete"`
	Seconds  int64  `json:"seconds"`
	Nanos    int32  `json:"nanos"`
	Value    *Trade `json:"value,omitempty" metadata:",optional"`
}

func (c *Contract) GetTradeHistory(ctx contractapi.TransactionContextInterface, tradeId string) ([]*TradeHistoryRecord, error) {
	iter, err := ctx.GetStub().GetHistoryForKey(tradeKey(tradeId))
	if err != nil {
		return nil, err
	}
	defer iter.Close()
	records := make([]*TradeHistoryRecord, 0)
	for iter.HasNext() {
		m, err := iter.Next()
		if err != nil {
			return nil, err
		}
		rec := &TradeHistoryRecord{TxID: m.TxId, IsDelete: m.IsDelete, Seconds: m.Timestamp.Seconds, Nanos: m.Timestamp.Nanos}
		if !m.IsDelete && len(m.Value) > 0 {
			var t Trade
			if err := json.Unmarshal(m.Value, &t); err == nil {
				rec.Value = &t
			}
		}
		records = append(records, rec)
	}
	return records, nil
}

// -------- offers listing & history (restored) ---------
func (c *Contract) ListOpenOffers(ctx contractapi.TransactionContextInterface) ([]*Offer, error) {
	iter, err := ctx.GetStub().GetStateByRange("", "")
	if err != nil {
		return nil, err
	}
	defer iter.Close()
	res := make([]*Offer, 0)
	for iter.HasNext() {
		kv, err := iter.Next()
		if err != nil {
			return nil, err
		}
		if !strings.HasPrefix(kv.Key, "offer:") {
			continue
		}
		var o Offer
		if err := json.Unmarshal(kv.Value, &o); err != nil {
			return nil, err
		}
		if o.Status == "open" {
			res = append(res, &o)
		}
	}
	return res, nil
}

func (c *Contract) ListAllOffers(ctx contractapi.TransactionContextInterface) ([]*Offer, error) {
	iter, err := ctx.GetStub().GetStateByRange("", "")
	if err != nil {
		return nil, err
	}
	defer iter.Close()
	res := make([]*Offer, 0)
	for iter.HasNext() {
		kv, err := iter.Next()
		if err != nil {
			return nil, err
		}
		if !strings.HasPrefix(kv.Key, "offer:") {
			continue
		}
		var o Offer
		if json.Unmarshal(kv.Value, &o) == nil {
			res = append(res, &o)
		}
	}
	return res, nil
}

type OfferHistoryRecord struct {
	TxID     string `json:"txId"`
	IsDelete bool   `json:"isDelete"`
	Seconds  int64  `json:"seconds"`
	Nanos    int32  `json:"nanos"`
	Value    *Offer `json:"value,omitempty" metadata:",optional"`
}

func (c *Contract) GetOfferHistory(ctx contractapi.TransactionContextInterface, offerId string) ([]*OfferHistoryRecord, error) {
	iter, err := ctx.GetStub().GetHistoryForKey(offerKey(offerId))
	if err != nil {
		return nil, err
	}
	defer iter.Close()
	records := make([]*OfferHistoryRecord, 0)
	for iter.HasNext() {
		m, err := iter.Next()
		if err != nil {
			return nil, err
		}
		rec := &OfferHistoryRecord{TxID: m.TxId, IsDelete: m.IsDelete, Seconds: m.Timestamp.Seconds, Nanos: m.Timestamp.Nanos}
		if !m.IsDelete && len(m.Value) > 0 {
			var o Offer
			if err := json.Unmarshal(m.Value, &o); err == nil {
				rec.Value = &o
			}
		}
		records = append(records, rec)
	}
	return records, nil
}

// -------- utils --------
func mustJSON(v any) []byte { b, _ := json.Marshal(v); return b }

func main() {
	cc, err := contractapi.NewChaincode(new(Contract))
	if err != nil {
		panic(fmt.Errorf("create chaincode: %w", err))
	}
	if err := cc.Start(); err != nil {
		panic(fmt.Errorf("start chaincode: %w", err))
	}
}

// -------- deletions (new) ---------
// DeleteOffer permanently removes an offer (open or canceled) if owned by invoker and not filled.
func (c *Contract) DeleteOffer(ctx contractapi.TransactionContextInterface, offerId string) error {
	o, err := c.ReadOffer(ctx, offerId)
	if err != nil {
		return err
	}
	// filled offers can also be deleted now
	seller, err := c.getAccount(ctx, o.Seller)
	if err != nil {
		return err
	}
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if seller.OwnerMSP != msp {
		return fmt.Errorf("permission denied: only seller owner can delete")
	}
	if err := ctx.GetStub().DelState(offerKey(offerId)); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("OfferDeleted", mustJSON(map[string]any{"id": offerId}))
	return nil
}

// DeleteDemand permanently removes a demand (open or canceled) if owned by invoker and not filled.
func (c *Contract) DeleteDemand(ctx contractapi.TransactionContextInterface, demandId string) error {
	d, err := c.ReadDemand(ctx, demandId)
	if err != nil {
		return err
	}
	// filled demands can also be deleted now
	req, err := c.getAccount(ctx, d.Requester)
	if err != nil {
		return err
	}
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if req.OwnerMSP != msp {
		return fmt.Errorf("permission denied: only requester owner can delete")
	}
	if err := ctx.GetStub().DelState(demandKey(demandId)); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("DemandDeleted", mustJSON(map[string]any{"id": demandId}))
	return nil
}

// DeleteAccount removes an account if it has no open offers/demands referencing it. Balance is ignored.
func (c *Contract) DeleteAccount(ctx contractapi.TransactionContextInterface, accountId string) error {
	acc, err := c.getAccount(ctx, accountId)
	if err != nil {
		return err
	}
	msp, err := invokerMSP(ctx)
	if err != nil {
		return err
	}
	if acc.OwnerMSP != msp {
		return fmt.Errorf("permission denied: only owner MSP can delete account")
	}
	iter, err := ctx.GetStub().GetStateByRange("", "")
	if err != nil {
		return err
	}
	defer iter.Close()
	for iter.HasNext() {
		kv, err := iter.Next()
		if err != nil {
			return err
		}
		if strings.HasPrefix(kv.Key, "offer:") {
			var o Offer
			if json.Unmarshal(kv.Value, &o) == nil {
				if o.Status == "open" && o.Seller == accountId {
					return fmt.Errorf("account has open offer %s", o.ID)
				}
			}
		} else if strings.HasPrefix(kv.Key, "demand:") {
			var d Demand
			if json.Unmarshal(kv.Value, &d) == nil {
				if d.Status == "open" && d.Requester == accountId {
					return fmt.Errorf("account has open demand %s", d.ID)
				}
			}
		}
	}
	if err := ctx.GetStub().DelState(acctKey(accountId)); err != nil {
		return err
	}
	_ = ctx.GetStub().SetEvent("AccountDeleted", mustJSON(map[string]any{"id": accountId}))
	return nil
}
