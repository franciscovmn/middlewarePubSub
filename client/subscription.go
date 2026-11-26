package client

import (
	"context"
	"sync"
	"time"

	"github.com/franciscovmn/middlewarePubSub/topic"
)

type Event struct {
	Topic    string
	Ref      topic.Ref
	Session  uint64 // sessão do publicador
	Sequence uint64
	Payload  []byte
	// Deadline é a validade do evento convertida para o relógio local.
	Deadline time.Time
}

// Subscription entrega os eventos de um tópico. A fila segue a política do
// tópico: no efêmero, 256 eventos descartando o mais antigo; no de estado,
// um evento, com a nova versão substituindo a pendente. Um evento cuja
// validade termina antes de a aplicação lê-lo é descartado.
type Subscription struct {
	client *Client
	info   topic.Info
	queue  *eventQueue

	mu    sync.Mutex
	ended bool
	err   error
}

func newSubscription(c *Client, info topic.Info) *Subscription {
	return &Subscription{client: c, info: info, queue: newEventQueue(info.Policy)}
}

func (s *Subscription) Topic() topic.Info { return s.info }

// Events é fechado quando a inscrição termina; Err informa o motivo.
func (s *Subscription) Events() <-chan Event { return s.queue.ch }

// Err é nil enquanto a inscrição está ativa, inclusive durante a troca de
// broker, ou se ela terminou por Unsubscribe. Nos demais casos indica o
// motivo: ErrTopicDeleted, ErrTopicRecreated (detectado na restauração),
// ErrConnectionLost (reconexão esgotada) ou ErrClosed.
func (s *Subscription) Err() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.err
}

// Dropped conta os eventos descartados por fila cheia ou por vencerem antes
// da leitura.
func (s *Subscription) Dropped() uint64 { return s.queue.droppedCount() }

// Unsubscribe remove a inscrição e descarta os eventos ainda não lidos.
// Chamar após o fim da inscrição não tem efeito.
func (s *Subscription) Unsubscribe(ctx context.Context) error {
	s.mu.Lock()
	ended := s.ended
	s.mu.Unlock()
	if ended {
		return nil
	}
	return s.client.unsubscribe(ctx, s)
}

func (s *Subscription) isEnded() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.ended
}

func (s *Subscription) finish(err error) {
	s.mu.Lock()
	if s.ended {
		s.mu.Unlock()
		return
	}
	s.ended = true
	s.err = err
	s.mu.Unlock()
	s.queue.close()
}

// eventQueue aplica a política de fila e entrega os eventos por um canal
// sem buffer. Uma goroutine oferece o evento da frente à aplicação até ela
// lê-lo ou até a validade dele acabar, quando ele é descartado. O evento em
// oferta conta na capacidade: com a fila cheia, o mais antigo sai para dar
// lugar ao novo, e, com capacidade 1, isso equivale a substituir o pendente.
type eventQueue struct {
	ch     chan Event
	wake   chan struct{}
	done   chan struct{}
	exited chan struct{}
	cap    int

	mu       sync.Mutex
	items    []Event
	held     bool // a goroutine está oferecendo um evento
	dropHeld bool // o evento em oferta foi descartado pela política de fila
	closed   bool
	dropped  uint64
}

func newEventQueue(p topic.Policy) *eventQueue {
	capacity := p.QueueCapacity
	if capacity < 1 {
		capacity = 1
	}
	q := &eventQueue{
		ch:     make(chan Event),
		wake:   make(chan struct{}, 1),
		done:   make(chan struct{}),
		exited: make(chan struct{}),
		cap:    capacity,
	}
	go q.run()
	return q
}

func (q *eventQueue) push(e Event) {
	q.mu.Lock()
	if q.closed {
		q.mu.Unlock()
		return
	}
	n := len(q.items)
	if q.held && !q.dropHeld {
		n++
	}
	if n >= q.cap {
		if q.held && !q.dropHeld {
			q.dropHeld = true
		} else {
			q.items[0] = Event{}
			q.items = q.items[1:]
		}
		q.dropped++
	}
	q.items = append(q.items, e)
	q.mu.Unlock()
	select {
	case q.wake <- struct{}{}:
	default:
	}
}

func vencido(e Event, now time.Time) bool {
	return !e.Deadline.IsZero() && !now.Before(e.Deadline)
}

func (q *eventQueue) run() {
	defer close(q.exited)
	defer close(q.ch)
	var ev Event
	timer := time.NewTimer(time.Hour)
	timer.Stop()
	defer timer.Stop()
	for {
		q.mu.Lock()
		if q.held && q.dropHeld {
			q.held, q.dropHeld = false, false
		}
		if !q.held {
			now := time.Now()
			for len(q.items) > 0 && vencido(q.items[0], now) {
				q.items[0] = Event{}
				q.items = q.items[1:]
				q.dropped++
			}
			if len(q.items) > 0 {
				ev = q.items[0]
				q.items[0] = Event{}
				q.items = q.items[1:]
				q.held = true
			}
		}
		held := q.held
		q.mu.Unlock()

		if !held {
			select {
			case <-q.wake:
				continue
			case <-q.done:
				return
			}
		}
		var expire <-chan time.Time
		if !ev.Deadline.IsZero() {
			timer.Reset(time.Until(ev.Deadline))
			expire = timer.C
		}
		select {
		case q.ch <- ev:
			q.mu.Lock()
			if q.dropHeld {
				// Lido antes de a goroutine ver o descarte: não conta.
				q.dropped--
			}
			q.held, q.dropHeld = false, false
			q.mu.Unlock()
		case <-expire:
			q.mu.Lock()
			if !q.dropHeld {
				q.dropped++
			}
			q.held, q.dropHeld = false, false
			q.mu.Unlock()
		case <-q.wake:
		case <-q.done:
			return
		}
		// Com Go 1.23, Stop garante que o canal do timer não guarda valor.
		timer.Stop()
	}
}

// close descarta os eventos não lidos e fecha o canal. Ao retornar, nenhum
// evento é mais entregue.
func (q *eventQueue) close() {
	q.mu.Lock()
	if q.closed {
		q.mu.Unlock()
		return
	}
	q.closed = true
	q.items = nil
	q.mu.Unlock()
	close(q.done)
	<-q.exited
}

func (q *eventQueue) droppedCount() uint64 {
	q.mu.Lock()
	defer q.mu.Unlock()
	return q.dropped
}
