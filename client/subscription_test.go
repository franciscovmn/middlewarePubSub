package client

import (
	"sync"
	"testing"
	"time"

	"github.com/franciscovmn/middlewarePubSub/topic"
)

// drain espera a goroutine da fila aplicar a política aos eventos já
// colocados e lê o que ela oferecer até a fila ficar parada.
func drain(q *eventQueue) []uint64 {
	time.Sleep(20 * time.Millisecond)
	var seqs []uint64
	for {
		select {
		case e := <-q.ch:
			seqs = append(seqs, e.Sequence)
		case <-time.After(50 * time.Millisecond):
			return seqs
		}
	}
}

func TestEphemeralQueueDropsOldest(t *testing.T) {
	q := newEventQueue(topic.DefaultPolicy(topic.KindEphemeral))
	const total = topic.EphemeralQueueCapacity + 10
	for seq := uint64(1); seq <= total; seq++ {
		q.push(Event{Sequence: seq})
	}

	got := drain(q)
	if len(got) != topic.EphemeralQueueCapacity {
		t.Fatalf("fila com %d eventos, esperado %d", len(got), topic.EphemeralQueueCapacity)
	}
	if got[0] != 11 || got[len(got)-1] != total {
		t.Fatalf("restaram %d..%d, esperado 11..%d", got[0], got[len(got)-1], total)
	}
	if q.droppedCount() != 10 {
		t.Fatalf("descartados = %d, esperado 10", q.droppedCount())
	}
}

func TestStateQueueReplacesPending(t *testing.T) {
	q := newEventQueue(topic.DefaultPolicy(topic.KindState))
	for seq := uint64(1); seq <= 3; seq++ {
		q.push(Event{Sequence: seq})
	}
	got := drain(q)
	if len(got) != 1 || got[0] != 3 {
		t.Fatalf("fila de estado = %v, esperado [3]", got)
	}
	if q.droppedCount() != 2 {
		t.Fatalf("descartados = %d, esperado 2", q.droppedCount())
	}
}

func TestQueueCloseDiscardsAndCloses(t *testing.T) {
	q := newEventQueue(topic.DefaultPolicy(topic.KindEphemeral))
	q.push(Event{Sequence: 1})
	q.push(Event{Sequence: 2})
	q.close()

	if _, ok := <-q.ch; ok {
		t.Fatal("eventos pendentes deveriam ser descartados no fechamento")
	}
	q.push(Event{Sequence: 3})
	q.close()
}

func TestQueueConcurrentPushAndRead(t *testing.T) {
	q := newEventQueue(topic.Policy{QueueCapacity: 4})
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for seq := uint64(1); seq <= 10000; seq++ {
			q.push(Event{Sequence: seq})
		}
		q.close()
	}()

	var last uint64
	for e := range q.ch {
		if e.Sequence <= last {
			t.Fatalf("ordem violada: %d depois de %d", e.Sequence, last)
		}
		last = e.Sequence
	}
	wg.Wait()
}

func TestQueueDiscardsEventExpiredBeforeRead(t *testing.T) {
	q := newEventQueue(topic.DefaultPolicy(topic.KindEphemeral))
	defer q.close()
	now := time.Now()
	q.push(Event{Sequence: 1, Deadline: now.Add(30 * time.Millisecond)})
	q.push(Event{Sequence: 2, Deadline: now.Add(time.Hour)})
	time.Sleep(60 * time.Millisecond)

	got := drain(q)
	if len(got) != 1 || got[0] != 2 {
		t.Fatalf("entregues %v, esperado [2]", got)
	}
	if q.droppedCount() != 1 {
		t.Fatalf("descartados = %d, esperado 1", q.droppedCount())
	}
}

func TestQueueDiscardsEventExpiredWhileOffered(t *testing.T) {
	q := newEventQueue(topic.DefaultPolicy(topic.KindState))
	defer q.close()
	q.push(Event{Sequence: 1, Deadline: time.Now().Add(20 * time.Millisecond)})
	time.Sleep(50 * time.Millisecond)
	select {
	case e := <-q.ch:
		t.Fatalf("evento %d entregue depois da validade", e.Sequence)
	default:
	}
	if q.droppedCount() != 1 {
		t.Fatalf("descartados = %d, esperado 1", q.droppedCount())
	}
	q.push(Event{Sequence: 2, Deadline: time.Now().Add(time.Hour)})
	select {
	case e := <-q.ch:
		if e.Sequence != 2 {
			t.Fatalf("entregue %d, esperado 2", e.Sequence)
		}
	case <-time.After(time.Second):
		t.Fatal("evento válido não entregue")
	}
}

func TestQueueCountsAcceptedAndDroppedUnderConcurrentRead(t *testing.T) {
	q := newEventQueue(topic.Policy{QueueCapacity: 4})
	const total = 20000
	var lidos uint64
	fim := make(chan struct{})
	go func() {
		defer close(fim)
		for range q.ch {
			lidos++
		}
	}()
	for seq := uint64(1); seq <= total; seq++ {
		q.push(Event{Sequence: seq, Deadline: time.Now().Add(time.Hour)})
	}
	time.Sleep(50 * time.Millisecond)
	descartados := q.droppedCount()
	q.close()
	<-fim
	if lidos+descartados != total {
		t.Fatalf("lidos %d + descartados %d != %d", lidos, descartados, total)
	}
}
