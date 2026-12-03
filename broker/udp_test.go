package broker

import (
	"testing"
	"time"

	"github.com/franciscovmn/middlewarePubSub/internal/eventwire"
)

func TestForwardedTTLSubtractsHalfRTT(t *testing.T) {
	if got := forwardedTTL(500*time.Millisecond, 80*time.Millisecond); got != 460*time.Millisecond {
		t.Fatalf("TTL após RTT/2=%v", got)
	}
	if got := forwardedTTL(20*time.Millisecond, 80*time.Millisecond); got != 0 {
		t.Fatalf("TTL deveria expirar, obtido %v", got)
	}
}

// TestPeerPublishersShareRoundRobinWithLocal confere que dois publicadores
// do par têm cada um a própria vez no rodízio, como um publicador local.
func TestPeerPublishersShareRoundRobinWithLocal(t *testing.T) {
	s := eventwire.NewFairScheduler()
	e := eventwire.QueuedEvent{Payload: []byte{1}, Deadline: time.Now().Add(time.Second)}
	for i := 0; i < 3; i++ {
		s.Enqueue("ana", e)
		s.Enqueue(peerQueue(7), e)
		s.Enqueue(peerQueue(8), e)
	}
	turnos := map[string]int{}
	for i := 0; i < 6; i++ {
		id, _, ok := s.Next(eventwire.DispatchTurnBytes)
		if !ok {
			t.Fatal("fila vazia antes do esperado")
		}
		turnos[id]++
	}
	if turnos["ana"] != 2 || turnos[peerQueue(7)] != 2 || turnos[peerQueue(8)] != 2 {
		t.Fatalf("turnos em duas voltas = %v", turnos)
	}
}

// TestDispatchBucketAllowsBurstThenPaces confere que a rajada sai sem
// espera e que, esgotada, o envio segue a taxa configurada.
func TestDispatchBucketAllowsBurstThenPaces(t *testing.T) {
	b := &Broker{cfg: Config{DispatchRate: 200, DispatchBurst: 10}, stopDispatch: make(chan struct{})}
	bucket := dispatchBucket{tokens: 10, updated: time.Now()}

	start := time.Now()
	for i := 0; i < 10; i++ {
		if !b.waitDispatchToken(&bucket) {
			t.Fatal("rajada recusada")
		}
	}
	if d := time.Since(start); d > 20*time.Millisecond {
		t.Fatalf("rajada de 10 levou %v", d)
	}

	start = time.Now()
	for i := 0; i < 20; i++ {
		b.waitDispatchToken(&bucket)
	}
	if d := time.Since(start); d < 80*time.Millisecond || d > 300*time.Millisecond {
		t.Fatalf("20 envios a 200/s levaram %v, esperado cerca de 100 ms", d)
	}

	close(b.stopDispatch)
	bucket.tokens = 0
	if b.waitDispatchToken(&bucket) {
		t.Fatal("espera deveria terminar com o broker encerrado")
	}
}
