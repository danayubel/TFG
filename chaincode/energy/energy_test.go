package main

// Pruebas unitarias del chaincode energy. Se ejecutan en memoria contra el stub
// simulado de fakestub_test.go, sin red Fabric:
//
//	go test ./...
//
// TestBuyFromOffer_RejectsSelfTrade y TestMatchOfferDemand_RejectsSelfMatch son
// pruebas de regresión de un fallo encontrado durante el desarrollo: una cuenta
// "client" podía comprarse su propia oferta (o cruzarla con su propia demanda).
// Como comprador y vendedor se leían como dos copias de la misma cuenta y se
// escribían las dos, la segunda escritura pisaba a la primera y el saldo subía.

import (
	"encoding/json"
	"math"
	"testing"

	"github.com/hyperledger/fabric-contract-api-go/contractapi"
)

const (
	buyerMSP  = "BuyerMSP"
	sellerMSP = "SellerMSP"
	clientMSP = "ClientMSP"
)

// ctxAs simula una transacción nueva (con su TxID y marca de tiempo) firmada por mspID.
// Todas las llamadas sobre el mismo FakeLedger comparten el estado.
func ctxAs(l *FakeLedger, mspID string) contractapi.TransactionContextInterface {
	tctx := &contractapi.TransactionContext{}
	tctx.SetStub(l.NewStub())
	tctx.SetClientIdentity(&FakeClientIdentity{mspID: mspID})
	return tctx
}

// newEnv crea un ledger con las tres cuentas de prueba (buyer1, seller1 y client1).
func newEnv(t *testing.T) (*Contract, *FakeLedger) {
	t.Helper()
	c := &Contract{}
	l := NewFakeLedger()
	if err := c.RegisterAccount(ctxAs(l, buyerMSP), "buyer1", "buyer", 100000); err != nil {
		t.Fatalf("seed buyer1: %v", err)
	}
	if err := c.RegisterAccount(ctxAs(l, sellerMSP), "seller1", "seller", 0); err != nil {
		t.Fatalf("seed seller1: %v", err)
	}
	if err := c.RegisterAccount(ctxAs(l, clientMSP), "client1", "client", 100000); err != nil {
		t.Fatalf("seed client1: %v", err)
	}
	return c, l
}

// ---- Cuentas ----

func TestRegisterAccount_Success(t *testing.T) {
	c, l := newEnv(t)
	bal, err := c.GetBalance(ctxAs(l, buyerMSP), "buyer1")
	if err != nil {
		t.Fatalf("GetBalance: %v", err)
	}
	if bal != 100000 {
		t.Fatalf("balance = %d, want 100000", bal)
	}
}

func TestRegisterAccount_Duplicate(t *testing.T) {
	c, l := newEnv(t)
	err := c.RegisterAccount(ctxAs(l, buyerMSP), "buyer1", "buyer", 500)
	if !errContains(err, "exists") {
		t.Fatalf("expected 'exists' error, got %v", err)
	}
}

func TestRegisterAccount_InvalidRole(t *testing.T) {
	c := &Contract{}
	l := NewFakeLedger()
	err := c.RegisterAccount(ctxAs(l, buyerMSP), "x1", "admin", 0)
	if !errContains(err, "invalid role") {
		t.Fatalf("expected invalid role error, got %v", err)
	}
}

func TestRegisterAccount_NegativeBalance(t *testing.T) {
	c := &Contract{}
	l := NewFakeLedger()
	err := c.RegisterAccount(ctxAs(l, buyerMSP), "x1", "buyer", -100)
	if err == nil {
		t.Fatal("expected error for negative initial balance")
	}
}

func TestReadAccount_ReturnsRoleAndOwner(t *testing.T) {
	c, l := newEnv(t)
	a, err := c.ReadAccount(ctxAs(l, buyerMSP), "client1")
	if err != nil {
		t.Fatalf("ReadAccount: %v", err)
	}
	if a.Role != "client" || a.OwnerMSP != clientMSP || a.Balance != 100000 {
		t.Fatalf("unexpected account: %+v", a)
	}
}

func TestGetBalance_NotFound(t *testing.T) {
	c, l := newEnv(t)
	_, err := c.GetBalance(ctxAs(l, buyerMSP), "ghost")
	if !errContains(err, "not found") {
		t.Fatalf("expected not found error, got %v", err)
	}
}

// ---- CreateOffer ----

func TestCreateOffer_Success_WithSourceRef(t *testing.T) {
	c, l := newEnv(t)
	err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, "GO-ES-2026-000123")
	if err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	o, err := c.ReadOffer(ctxAs(l, sellerMSP), "o1")
	if err != nil {
		t.Fatalf("ReadOffer: %v", err)
	}
	if o.SourceRef != "GO-ES-2026-000123" {
		t.Fatalf("SourceRef = %q, want the declared GO reference", o.SourceRef)
	}
	if o.RemainingKWh != 10 || o.Status != "open" {
		t.Fatalf("unexpected offer state: %+v", o)
	}
}

func TestCreateOffer_Success_WithoutSourceRef_OmittedFromJSON(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	o, err := c.ReadOffer(ctxAs(l, sellerMSP), "o1")
	if err != nil {
		t.Fatalf("ReadOffer: %v", err)
	}
	b, _ := json.Marshal(o)
	if jsonHasField(b, "sourceRef") {
		t.Fatalf("expected sourceRef to be omitted from JSON when empty, got %s", b)
	}
}

func TestCreateOffer_Validation(t *testing.T) {
	cases := []struct {
		name           string
		energy, curr   string
		amount, price  int64
		wantErrContain string
	}{
		{"invalid energy", "nuclear", "EUR", 10, 50, "invalid energyType"},
		{"invalid currency", "eolic", "USD", 10, 50, "invalid currency"},
		{"zero amount", "eolic", "EUR", 0, 50, "amountKWh must be > 0"},
		{"negative amount", "eolic", "EUR", -5, 50, "amountKWh must be > 0"},
		{"zero price", "eolic", "EUR", 10, 0, "priceCentsPerKWh must be > 0"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c, l := newEnv(t)
			err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", tc.energy, tc.curr, tc.amount, tc.price, "")
			if !errContains(err, tc.wantErrContain) {
				t.Fatalf("error = %v, want containing %q", err, tc.wantErrContain)
			}
		})
	}
}

func TestCreateOffer_DuplicateID(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("first CreateOffer: %v", err)
	}
	err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, "")
	if !errContains(err, "exists") {
		t.Fatalf("expected 'exists' error on duplicate id, got %v", err)
	}
}

func TestCreateOffer_BuyerAccountNotAllowedToSell(t *testing.T) {
	c, l := newEnv(t)
	err := c.CreateOffer(ctxAs(l, buyerMSP), "o1", "buyer1", "eolic", "EUR", 10, 50, "")
	if !errContains(err, "not allowed to sell") {
		t.Fatalf("expected role rejection, got %v", err)
	}
}

func TestCreateOffer_WrongInvokerMSPRejected(t *testing.T) {
	c, l := newEnv(t)
	// seller1 pertenece a SellerMSP: si firma BuyerMSP se rechaza.
	err := c.CreateOffer(ctxAs(l, buyerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, "")
	if !errContains(err, "permission denied") {
		t.Fatalf("expected permission denied, got %v", err)
	}
}

func TestCancelOffer_OnlyOwnerMSPCanCancel(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.CancelOffer(ctxAs(l, buyerMSP), "o1"); !errContains(err, "permission denied") {
		t.Fatalf("expected permission denied for non-owner cancel, got %v", err)
	}
	if err := c.CancelOffer(ctxAs(l, sellerMSP), "o1"); err != nil {
		t.Fatalf("owner CancelOffer: %v", err)
	}
	o, _ := c.ReadOffer(ctxAs(l, sellerMSP), "o1")
	if o.Status != "canceled" {
		t.Fatalf("status = %q, want canceled", o.Status)
	}
}

func TestDeleteOffer_OnlyOwnerMSPCanDelete(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.DeleteOffer(ctxAs(l, buyerMSP), "o1"); !errContains(err, "permission denied") {
		t.Fatalf("expected permission denied, got %v", err)
	}
	if err := c.DeleteOffer(ctxAs(l, sellerMSP), "o1"); err != nil {
		t.Fatalf("owner DeleteOffer: %v", err)
	}
	if _, err := c.ReadOffer(ctxAs(l, sellerMSP), "o1"); err == nil {
		t.Fatal("expected offer to be gone after delete")
	}
}

// ---- CreateDemand / CancelDemand ----

func TestCreateDemand_Success(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateDemand(ctxAs(l, buyerMSP), "d1", "buyer1", "hydro", "EUR", 5, 100); err != nil {
		t.Fatalf("CreateDemand: %v", err)
	}
	d, err := c.ReadDemand(ctxAs(l, buyerMSP), "d1")
	if err != nil {
		t.Fatalf("ReadDemand: %v", err)
	}
	if d.Status != "open" || d.RemainingKWh != 5 {
		t.Fatalf("unexpected demand state: %+v", d)
	}
}

func TestCreateDemand_SellerAccountNotAllowedToDemand(t *testing.T) {
	c, l := newEnv(t)
	err := c.CreateDemand(ctxAs(l, sellerMSP), "d1", "seller1", "hydro", "EUR", 5, 100)
	if !errContains(err, "not allowed to demand") {
		t.Fatalf("expected role rejection, got %v", err)
	}
}

func TestCancelDemand_OnlyOwnerMSPCanCancel(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateDemand(ctxAs(l, buyerMSP), "d1", "buyer1", "hydro", "EUR", 5, 100); err != nil {
		t.Fatalf("CreateDemand: %v", err)
	}
	if err := c.CancelDemand(ctxAs(l, sellerMSP), "d1"); !errContains(err, "permission denied") {
		t.Fatalf("expected permission denied, got %v", err)
	}
	if err := c.CancelDemand(ctxAs(l, buyerMSP), "d1"); err != nil {
		t.Fatalf("owner CancelDemand: %v", err)
	}
}

// ---- BuyFromOffer ----

func TestBuyFromOffer_Success_PartialFill(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.BuyFromOffer(ctxAs(l, buyerMSP), "o1", "buyer1", 4); err != nil {
		t.Fatalf("BuyFromOffer: %v", err)
	}
	o, _ := c.ReadOffer(ctxAs(l, buyerMSP), "o1")
	if o.RemainingKWh != 6 || o.Status != "open" {
		t.Fatalf("unexpected offer state after partial buy: %+v", o)
	}
	buyerBal, _ := c.GetBalance(ctxAs(l, buyerMSP), "buyer1")
	sellerBal, _ := c.GetBalance(ctxAs(l, buyerMSP), "seller1")
	if buyerBal != 100000-200 { // 4 kWh * 50 cents
		t.Fatalf("buyer balance = %d, want %d", buyerBal, 100000-200)
	}
	if sellerBal != 200 {
		t.Fatalf("seller balance = %d, want 200", sellerBal)
	}
}

func TestBuyFromOffer_Success_FullFill_MarksOfferFilled(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.BuyFromOffer(ctxAs(l, buyerMSP), "o1", "buyer1", 10); err != nil {
		t.Fatalf("BuyFromOffer: %v", err)
	}
	o, _ := c.ReadOffer(ctxAs(l, buyerMSP), "o1")
	if o.RemainingKWh != 0 || o.Status != "filled" {
		t.Fatalf("unexpected offer state after full buy: %+v", o)
	}
	// Debe existir el trade, con el TxID como identificador.
	trades, err := c.ListTradesByAccount(ctxAs(l, buyerMSP), "buyer1")
	if err != nil || len(trades) != 1 {
		t.Fatalf("ListTradesByAccount: trades=%v err=%v", trades, err)
	}
	if trades[0].TotalCents != 500 || trades[0].Status != "SETTLED" {
		t.Fatalf("unexpected trade: %+v", trades[0])
	}
}

// Fabric solo conserva un evento por transacción: la compra debe emitir únicamente
// TradeExecuted, con el nuevo estado de la oferta dentro.
func TestBuyFromOffer_EmitsSingleTradeEvent(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	stub := l.NewStub()
	tctx := &contractapi.TransactionContext{}
	tctx.SetStub(stub)
	tctx.SetClientIdentity(&FakeClientIdentity{mspID: buyerMSP})
	if err := c.BuyFromOffer(tctx, "o1", "buyer1", 10); err != nil {
		t.Fatalf("BuyFromOffer: %v", err)
	}
	if stub.lastEventNm != "TradeExecuted" {
		t.Fatalf("event = %q, want TradeExecuted", stub.lastEventNm)
	}
	var ev map[string]any
	if err := json.Unmarshal(stub.lastEventPl, &ev); err != nil {
		t.Fatalf("event payload: %v", err)
	}
	if ev["offerStatus"] != "filled" || ev["offerRemainingKWh"] != float64(0) {
		t.Fatalf("unexpected event payload: %v", ev)
	}
}

func TestBuyFromOffer_InsufficientRemainingKWh(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 5, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	err := c.BuyFromOffer(ctxAs(l, buyerMSP), "o1", "buyer1", 999)
	if !errContains(err, "insufficient remaining kWh") {
		t.Fatalf("expected insufficient remaining kWh, got %v", err)
	}
}

func TestBuyFromOffer_InsufficientFunds(t *testing.T) {
	c, l := newEnv(t)
	if err := c.RegisterAccount(ctxAs(l, buyerMSP), "poorbuyer", "buyer", 0); err != nil {
		t.Fatalf("seed poorbuyer: %v", err)
	}
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	err := c.BuyFromOffer(ctxAs(l, buyerMSP), "o1", "poorbuyer", 5)
	if !errContains(err, "insufficient funds") {
		t.Fatalf("expected insufficient funds, got %v", err)
	}
}

// Con un precio de 2^62 céntimos, 4 kWh dan 2^64: sin la comprobación previa el producto
// se desborda a 0 y la compra saldría gratis.
func TestBuyFromOffer_RejectsTotalOverflow(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 1<<62, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	err := c.BuyFromOffer(ctxAs(l, buyerMSP), "o1", "buyer1", 4)
	if !errContains(err, "total overflow") {
		t.Fatalf("expected total overflow, got %v", err)
	}
	if bal, _ := c.GetBalance(ctxAs(l, buyerMSP), "buyer1"); bal != 100000 {
		t.Fatalf("buyer balance changed: %d", bal)
	}
}

// Un vendedor con el saldo casi en el máximo no puede recibir un pago que lo desborde.
func TestBuyFromOffer_RejectsSellerBalanceOverflow(t *testing.T) {
	c, l := newEnv(t)
	if err := c.RegisterAccount(ctxAs(l, sellerMSP), "richseller", "seller", math.MaxInt64-10); err != nil {
		t.Fatalf("seed richseller: %v", err)
	}
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "richseller", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	err := c.BuyFromOffer(ctxAs(l, buyerMSP), "o1", "buyer1", 1)
	if !errContains(err, "seller balance overflow") {
		t.Fatalf("expected seller balance overflow, got %v", err)
	}
	if bal, _ := c.GetBalance(ctxAs(l, sellerMSP), "richseller"); bal != math.MaxInt64-10 {
		t.Fatalf("seller balance changed: %d", bal)
	}
}

func TestBuyFromOffer_SellerAccountNotAllowedToBuy(t *testing.T) {
	c, l := newEnv(t)
	if err := c.RegisterAccount(ctxAs(l, sellerMSP), "seller2", "seller", 100000); err != nil {
		t.Fatalf("seed seller2: %v", err)
	}
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	err := c.BuyFromOffer(ctxAs(l, sellerMSP), "o1", "seller2", 1)
	if !errContains(err, "not allowed to buy") {
		t.Fatalf("expected role rejection, got %v", err)
	}
}

func TestBuyFromOffer_WrongInvokerMSPRejected(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	err := c.BuyFromOffer(ctxAs(l, sellerMSP), "o1", "buyer1", 1)
	if !errContains(err, "permission denied") {
		t.Fatalf("expected permission denied, got %v", err)
	}
}

func TestBuyFromOffer_OfferNotOpen(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.CancelOffer(ctxAs(l, sellerMSP), "o1"); err != nil {
		t.Fatalf("CancelOffer: %v", err)
	}
	err := c.BuyFromOffer(ctxAs(l, buyerMSP), "o1", "buyer1", 1)
	if !errContains(err, "not open") {
		t.Fatalf("expected 'not open' error, got %v", err)
	}
}

func TestBuyFromOffer_OfferNotFound(t *testing.T) {
	c, l := newEnv(t)
	err := c.BuyFromOffer(ctxAs(l, buyerMSP), "ghost-offer", "buyer1", 1)
	if !errContains(err, "not found") {
		t.Fatalf("expected not found error, got %v", err)
	}
}

// Regresión del autocomercio: client1 publica una oferta e intenta comprarla.
// Se tiene que rechazar y el saldo no puede cambiar.
func TestBuyFromOffer_RejectsSelfTrade(t *testing.T) {
	c, l := newEnv(t)
	balBefore, err := c.GetBalance(ctxAs(l, clientMSP), "client1")
	if err != nil {
		t.Fatalf("GetBalance: %v", err)
	}
	if err := c.CreateOffer(ctxAs(l, clientMSP), "self-o1", "client1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	err = c.BuyFromOffer(ctxAs(l, clientMSP), "self-o1", "client1", 10)
	if !errContains(err, "cannot buy from your own offer") {
		t.Fatalf("expected self-trade rejection, got %v", err)
	}
	balAfter, err := c.GetBalance(ctxAs(l, clientMSP), "client1")
	if err != nil {
		t.Fatalf("GetBalance: %v", err)
	}
	if balAfter != balBefore {
		t.Fatalf("balance changed from %d to %d on a rejected self-trade", balBefore, balAfter)
	}
	o, _ := c.ReadOffer(ctxAs(l, clientMSP), "self-o1")
	if o.RemainingKWh != 10 || o.Status != "open" {
		t.Fatalf("offer should not change after a rejected self-trade, got %+v", o)
	}
}

// ---- MatchOfferDemand ----

func TestMatchOfferDemand_Success(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "hydro", "EUR", 10, 40, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.CreateDemand(ctxAs(l, buyerMSP), "d1", "buyer1", "hydro", "EUR", 10, 50); err != nil {
		t.Fatalf("CreateDemand: %v", err)
	}
	if err := c.MatchOfferDemand(ctxAs(l, buyerMSP), "trade-1", "o1", "d1", 6); err != nil {
		t.Fatalf("MatchOfferDemand: %v", err)
	}
	o, _ := c.ReadOffer(ctxAs(l, buyerMSP), "o1")
	d, _ := c.ReadDemand(ctxAs(l, buyerMSP), "d1")
	if o.RemainingKWh != 4 {
		t.Fatalf("offer remaining = %d, want 4", o.RemainingKWh)
	}
	if d.RemainingKWh != 4 {
		t.Fatalf("demand remaining = %d, want 4", d.RemainingKWh)
	}
	trade, err := c.ReadTrade(ctxAs(l, buyerMSP), "trade-1")
	if err != nil {
		t.Fatalf("ReadTrade: %v", err)
	}
	if trade.OfferID != "o1" || trade.DemandID != "d1" || trade.TotalCents != 240 {
		t.Fatalf("unexpected trade: %+v", trade)
	}
}

func TestMatchOfferDemand_EnergyTypeMismatch(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "hydro", "EUR", 10, 40, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.CreateDemand(ctxAs(l, buyerMSP), "d1", "buyer1", "biomass", "EUR", 10, 50); err != nil {
		t.Fatalf("CreateDemand: %v", err)
	}
	err := c.MatchOfferDemand(ctxAs(l, buyerMSP), "trade-1", "o1", "d1", 5)
	if !errContains(err, "mismatch") {
		t.Fatalf("expected energy/currency mismatch error, got %v", err)
	}
}

func TestMatchOfferDemand_PriceExceedsMax(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "hydro", "EUR", 10, 90, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.CreateDemand(ctxAs(l, buyerMSP), "d1", "buyer1", "hydro", "EUR", 10, 50); err != nil {
		t.Fatalf("CreateDemand: %v", err)
	}
	err := c.MatchOfferDemand(ctxAs(l, buyerMSP), "trade-1", "o1", "d1", 5)
	if !errContains(err, "exceeds demand max price") {
		t.Fatalf("expected price-exceeds error, got %v", err)
	}
}

func TestMatchOfferDemand_WrongInvokerMSPRejected(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "hydro", "EUR", 10, 40, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.CreateDemand(ctxAs(l, buyerMSP), "d1", "buyer1", "hydro", "EUR", 10, 50); err != nil {
		t.Fatalf("CreateDemand: %v", err)
	}
	// Tiene que firmar el MSP dueño de la demanda (buyer), no el del vendedor.
	err := c.MatchOfferDemand(ctxAs(l, sellerMSP), "trade-1", "o1", "d1", 5)
	if !errContains(err, "permission denied") {
		t.Fatalf("expected permission denied, got %v", err)
	}
}

// Regresión del autocomercio por la vía del emparejamiento: client1 cruza su
// propia oferta con su propia demanda.
func TestMatchOfferDemand_RejectsSelfMatch(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, clientMSP), "self-o1", "client1", "hydro", "EUR", 10, 40, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.CreateDemand(ctxAs(l, clientMSP), "self-d1", "client1", "hydro", "EUR", 10, 50); err != nil {
		t.Fatalf("CreateDemand: %v", err)
	}
	balBefore, _ := c.GetBalance(ctxAs(l, clientMSP), "client1")
	err := c.MatchOfferDemand(ctxAs(l, clientMSP), "self-trade-1", "self-o1", "self-d1", 5)
	if !errContains(err, "cannot match your own offer with your own demand") {
		t.Fatalf("expected self-match rejection, got %v", err)
	}
	balAfter, _ := c.GetBalance(ctxAs(l, clientMSP), "client1")
	if balAfter != balBefore {
		t.Fatalf("balance changed from %d to %d on a rejected self-match", balBefore, balAfter)
	}
}

// ---- Listados e histórico ----

func TestListOpenOffers_OnlyReturnsOpenStatus(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "open1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer open1: %v", err)
	}
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "canceled1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer canceled1: %v", err)
	}
	if err := c.CancelOffer(ctxAs(l, sellerMSP), "canceled1"); err != nil {
		t.Fatalf("CancelOffer: %v", err)
	}
	open, err := c.ListOpenOffers(ctxAs(l, sellerMSP))
	if err != nil {
		t.Fatalf("ListOpenOffers: %v", err)
	}
	if len(open) != 1 || open[0].ID != "open1" {
		t.Fatalf("ListOpenOffers = %+v, want only open1", open)
	}
}

func TestListOpenDemands_OnlyReturnsOpenStatus(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateDemand(ctxAs(l, buyerMSP), "open1", "buyer1", "eolic", "EUR", 10, 50); err != nil {
		t.Fatalf("CreateDemand open1: %v", err)
	}
	if err := c.CreateDemand(ctxAs(l, buyerMSP), "canceled1", "buyer1", "eolic", "EUR", 10, 50); err != nil {
		t.Fatalf("CreateDemand canceled1: %v", err)
	}
	if err := c.CancelDemand(ctxAs(l, buyerMSP), "canceled1"); err != nil {
		t.Fatalf("CancelDemand: %v", err)
	}
	open, err := c.ListOpenDemands(ctxAs(l, buyerMSP))
	if err != nil {
		t.Fatalf("ListOpenDemands: %v", err)
	}
	if len(open) != 1 || open[0].ID != "open1" {
		t.Fatalf("ListOpenDemands = %+v, want only open1", open)
	}
}

func TestGetOfferHistory_TracksCreationAndDeletion(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.DeleteOffer(ctxAs(l, sellerMSP), "o1"); err != nil {
		t.Fatalf("DeleteOffer: %v", err)
	}
	hist, err := c.GetOfferHistory(ctxAs(l, sellerMSP), "o1")
	if err != nil {
		t.Fatalf("GetOfferHistory: %v", err)
	}
	if len(hist) != 2 {
		t.Fatalf("history length = %d, want 2 (create + delete)", len(hist))
	}
	// El más reciente va primero: el registro del borrado no lleva Value.
	if !hist[0].IsDelete || hist[0].Value != nil {
		t.Fatalf("newest record should be the delete with a nil Value, got %+v", hist[0])
	}
	if hist[1].IsDelete || hist[1].Value == nil || hist[1].Value.ID != "o1" {
		t.Fatalf("oldest record should be the creation with a Value, got %+v", hist[1])
	}
}

func TestGetTradeHistory_DirectBuyTradeHasNoDemandID(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.BuyFromOffer(ctxAs(l, buyerMSP), "o1", "buyer1", 10); err != nil {
		t.Fatalf("BuyFromOffer: %v", err)
	}
	trades, err := c.ListTradesByAccount(ctxAs(l, buyerMSP), "buyer1")
	if err != nil || len(trades) != 1 {
		t.Fatalf("ListTradesByAccount: trades=%v err=%v", trades, err)
	}
	hist, err := c.GetTradeHistory(ctxAs(l, buyerMSP), trades[0].ID)
	if err != nil {
		t.Fatalf("GetTradeHistory: %v", err)
	}
	if len(hist) != 1 || hist[0].Value.DemandID != "" {
		t.Fatalf("direct-buy trade should have an empty DemandID, got %+v", hist)
	}
}

// ---- DeleteAccount ----

func TestDeleteAccount_BlockedByOpenOffer(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	err := c.DeleteAccount(ctxAs(l, sellerMSP), "seller1")
	if !errContains(err, "open offer") {
		t.Fatalf("expected open-offer block, got %v", err)
	}
}

func TestDeleteAccount_SucceedsAfterOfferClosed(t *testing.T) {
	c, l := newEnv(t)
	if err := c.CreateOffer(ctxAs(l, sellerMSP), "o1", "seller1", "eolic", "EUR", 10, 50, ""); err != nil {
		t.Fatalf("CreateOffer: %v", err)
	}
	if err := c.CancelOffer(ctxAs(l, sellerMSP), "o1"); err != nil {
		t.Fatalf("CancelOffer: %v", err)
	}
	if err := c.DeleteAccount(ctxAs(l, sellerMSP), "seller1"); err != nil {
		t.Fatalf("DeleteAccount: %v", err)
	}
	if _, err := c.GetBalance(ctxAs(l, sellerMSP), "seller1"); err == nil {
		t.Fatal("expected account to be gone after delete")
	}
}

func TestDeleteAccount_WrongInvokerMSPRejected(t *testing.T) {
	c, l := newEnv(t)
	err := c.DeleteAccount(ctxAs(l, buyerMSP), "seller1")
	if !errContains(err, "permission denied") {
		t.Fatalf("expected permission denied, got %v", err)
	}
}

func jsonHasField(b []byte, field string) bool {
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		return false
	}
	_, ok := m[field]
	return ok
}
