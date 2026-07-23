package main

// Minimal in-memory fakes for shim.ChaincodeStubInterface and cid.ClientIdentity,
// enough to unit-test the Contract's business logic without a live Fabric network.
//
// Both fakes embed the real interface (as a nil value) so the struct satisfies the
// full interface automatically; only the handful of methods the chaincode actually
// calls are overridden with real in-memory behavior. Any other method would panic
// on a nil-interface call if it were ever invoked — which the contract never does.

import (
	"fmt"
	"sort"
	"strings"

	"github.com/golang/protobuf/ptypes/timestamp"
	"github.com/hyperledger/fabric-chaincode-go/pkg/cid"
	"github.com/hyperledger/fabric-chaincode-go/shim"
	"github.com/hyperledger/fabric-protos-go/ledger/queryresult"
)

// ---- shared ledger (state persists across the several "transactions" a test issues) ----

type historyEntry struct {
	txID     string
	value    []byte
	isDelete bool
	seconds  int64
}

type FakeLedger struct {
	state   map[string][]byte
	history map[string][]historyEntry
	txSeq   int
}

func NewFakeLedger() *FakeLedger {
	return &FakeLedger{state: map[string][]byte{}, history: map[string][]historyEntry{}}
}

// NewStub starts a new simulated transaction against this ledger (fresh TxID/timestamp,
// same underlying state) - mirrors how a fresh stub is handed to the chaincode per Fabric invocation.
func (l *FakeLedger) NewStub() *FakeStub {
	l.txSeq++
	return &FakeStub{ledger: l, txID: fmt.Sprintf("tx%04d", l.txSeq), seconds: 1700000000 + int64(l.txSeq)}
}

// ---- stub ----

type FakeStub struct {
	shim.ChaincodeStubInterface
	ledger      *FakeLedger
	txID        string
	seconds     int64
	lastEventNm string
	lastEventPl []byte
}

func (s *FakeStub) GetTxID() string { return s.txID }

func (s *FakeStub) GetState(key string) ([]byte, error) {
	return s.ledger.state[key], nil
}

func (s *FakeStub) PutState(key string, value []byte) error {
	s.ledger.state[key] = value
	s.ledger.history[key] = append([]historyEntry{{txID: s.txID, value: append([]byte(nil), value...), seconds: s.seconds}}, s.ledger.history[key]...)
	return nil
}

func (s *FakeStub) DelState(key string) error {
	delete(s.ledger.state, key)
	s.ledger.history[key] = append([]historyEntry{{txID: s.txID, isDelete: true, seconds: s.seconds}}, s.ledger.history[key]...)
	return nil
}

func (s *FakeStub) GetStateByRange(startKey, endKey string) (shim.StateQueryIteratorInterface, error) {
	keys := make([]string, 0, len(s.ledger.state))
	for k := range s.ledger.state {
		if (startKey == "" || k >= startKey) && (endKey == "" || k < endKey) {
			keys = append(keys, k)
		}
	}
	sort.Strings(keys)
	kvs := make([]*queryresult.KV, 0, len(keys))
	for _, k := range keys {
		kvs = append(kvs, &queryresult.KV{Key: k, Value: s.ledger.state[k]})
	}
	return &fakeStateIterator{kvs: kvs}, nil
}

func (s *FakeStub) GetHistoryForKey(key string) (shim.HistoryQueryIteratorInterface, error) {
	entries := s.ledger.history[key]
	mods := make([]*queryresult.KeyModification, 0, len(entries))
	for _, e := range entries {
		mods = append(mods, &queryresult.KeyModification{
			TxId:      e.txID,
			Value:     e.value,
			IsDelete:  e.isDelete,
			Timestamp: &timestamp.Timestamp{Seconds: e.seconds},
		})
	}
	return &fakeHistoryIterator{mods: mods}, nil
}

func (s *FakeStub) GetTxTimestamp() (*timestamp.Timestamp, error) {
	return &timestamp.Timestamp{Seconds: s.seconds}, nil
}

func (s *FakeStub) SetEvent(name string, payload []byte) error {
	s.lastEventNm, s.lastEventPl = name, payload
	return nil
}

// ---- iterators ----

type fakeStateIterator struct {
	kvs []*queryresult.KV
	idx int
}

func (it *fakeStateIterator) HasNext() bool { return it.idx < len(it.kvs) }
func (it *fakeStateIterator) Close() error  { return nil }
func (it *fakeStateIterator) Next() (*queryresult.KV, error) {
	if !it.HasNext() {
		return nil, fmt.Errorf("no more items")
	}
	kv := it.kvs[it.idx]
	it.idx++
	return kv, nil
}

type fakeHistoryIterator struct {
	mods []*queryresult.KeyModification
	idx  int
}

func (it *fakeHistoryIterator) HasNext() bool { return it.idx < len(it.mods) }
func (it *fakeHistoryIterator) Close() error  { return nil }
func (it *fakeHistoryIterator) Next() (*queryresult.KeyModification, error) {
	if !it.HasNext() {
		return nil, fmt.Errorf("no more items")
	}
	m := it.mods[it.idx]
	it.idx++
	return m, nil
}

// ---- client identity ----

type FakeClientIdentity struct {
	cid.ClientIdentity
	mspID string
}

func (f *FakeClientIdentity) GetMSPID() (string, error) { return f.mspID, nil }

// ---- test-only helpers ----

// errContains checks that err is non-nil and its message contains want (case-insensitive
// substring). Used everywhere instead of exact string matching so tests don't get brittle.
func errContains(err error, want string) bool {
	if err == nil {
		return false
	}
	return strings.Contains(strings.ToLower(err.Error()), strings.ToLower(want))
}
