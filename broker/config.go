// Package broker atende o canal de controle dos clientes (porta 7000/TCP):
// autenticação, tópicos, inscrições, resultados de admissão e diagnóstico.
package broker

import (
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"time"

	"github.com/franciscovmn/middlewarePubSub/diagnostics"
	"github.com/franciscovmn/middlewarePubSub/internal/contract"
	"github.com/franciscovmn/middlewarePubSub/peer"
)

const (
	DefaultControlPort       = 7000
	DefaultEventPort         = 7001
	DefaultHeartbeatInterval = time.Second
	DefaultHeartbeatTimeout  = 5 * time.Second
	DefaultWriteTimeout      = time.Second
	DefaultResultQueue       = 4096
	// DefaultDispatchRate é cerca do dobro da distribuição medida em cada
	// broker com 100 espectadores na carga de referência do leilão (D91).
	DefaultDispatchRate  = 10000
	DefaultDispatchBurst = 10000
	// DefaultEventRate e DefaultEventBurst formam a cota de eventos por
	// identidade; a rajada deixa passar à fila do publicador rajadas de
	// reações sobre a carga normal do leilão (D92).
	DefaultEventRate  = 50
	DefaultEventBurst = 100
)

type Credential struct {
	Token string
	Admin bool
}

type Config struct {
	ID string
	// EventPort é a porta UDP anunciada no HelloReply.
	EventPort   uint16
	Credentials map[string]Credential
	// RestrictTopicAdmin limita CreateTopic e DeleteTopic a identidades
	// administrativas.
	RestrictTopicAdmin bool

	HeartbeatInterval time.Duration
	// HeartbeatTimeout é o silêncio do cliente, incluindo a espera pelo
	// Hello, que encerra a conexão.
	HeartbeatTimeout time.Duration
	// WriteTimeout encerra a conexão de um cliente que deixa de ler o canal
	// de controle.
	WriteTimeout time.Duration
	// ResultQueue limita as mensagens enviadas por iniciativa do broker
	// aguardando escrita em cada conexão.
	ResultQueue int
	// DispatchRate e DispatchBurst limitam datagramas de saída por segundo
	// e a rajada inicial permitida pelo token bucket.
	DispatchRate  int
	DispatchBurst int
	// EventRate e EventBurst formam a cota de eventos por identidade,
	// aplicada na admissão; o excesso recebe LIMIT_EXCEEDED.
	EventRate  int
	EventBurst int

	Stats        contract.StatsSource
	Limiter      contract.CommandLimiter
	EventLimiter interface {
		AllowEvents(identity string, bytes int) bool
	}

	// Peer configura o canal com o outro broker; nil opera sem par. O
	// identificador local é ID.
	Peer *peer.Config

	// Logger recebe os registros do broker e, se Peer.Logger for nil, do
	// enlace. Nil usa slog.Default().
	Logger *slog.Logger
}

var ErrInvalidConfig = errors.New("broker: configuração inválida")

func (c Config) withDefaults() (Config, error) {
	if c.ID == "" {
		return c, fmt.Errorf("%w: ID vazio", ErrInvalidConfig)
	}
	if len(c.Credentials) == 0 {
		return c, fmt.Errorf("%w: nenhuma credencial", ErrInvalidConfig)
	}
	if c.HeartbeatInterval < 0 || c.HeartbeatTimeout < 0 || c.WriteTimeout < 0 || c.ResultQueue < 0 || c.DispatchRate < 0 || c.DispatchBurst < 0 || c.EventRate < 0 || c.EventBurst < 0 {
		return c, fmt.Errorf("%w: valores negativos", ErrInvalidConfig)
	}
	if c.EventPort == 0 {
		c.EventPort = DefaultEventPort
	}
	if c.HeartbeatInterval == 0 {
		c.HeartbeatInterval = DefaultHeartbeatInterval
	}
	if c.HeartbeatTimeout == 0 {
		c.HeartbeatTimeout = DefaultHeartbeatTimeout
	}
	if c.HeartbeatInterval >= c.HeartbeatTimeout {
		return c, fmt.Errorf("%w: intervalo de heartbeat deve ser menor que o limite de silêncio", ErrInvalidConfig)
	}
	if c.WriteTimeout == 0 {
		c.WriteTimeout = DefaultWriteTimeout
	}
	if c.ResultQueue == 0 {
		c.ResultQueue = DefaultResultQueue
	}
	if c.DispatchRate == 0 {
		c.DispatchRate = DefaultDispatchRate
	}
	if c.DispatchBurst == 0 {
		c.DispatchBurst = DefaultDispatchBurst
	}
	if c.EventRate == 0 {
		c.EventRate = DefaultEventRate
	}
	if c.EventBurst == 0 {
		c.EventBurst = DefaultEventBurst
	}
	if c.Stats == nil {
		c.Stats = diagnostics.New()
	}
	if c.Limiter == nil {
		c.Limiter = diagnostics.NewCommandLimiter(20, 50)
	}
	if c.EventLimiter == nil {
		c.EventLimiter = newEventLimiter(diagnostics.NewTokenLimiter(c.EventRate, c.EventBurst), diagnostics.NewTokenLimiter(64*1024, 64*1024))
	}
	if c.Logger == nil {
		c.Logger = slog.Default()
	}
	c.Logger = c.Logger.With("broker", c.ID)
	return c, nil
}

type credentialEntry struct {
	Identity string `json:"identity"`
	Token    string `json:"token"`
	Admin    bool   `json:"admin"`
}

// LoadCredentials lê um arquivo JSON com uma lista de objetos
// {"identity", "token", "admin"}.
func LoadCredentials(path string) (map[string]Credential, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var entries []credentialEntry
	if err := json.Unmarshal(data, &entries); err != nil {
		return nil, fmt.Errorf("broker: credenciais em %s: %w", path, err)
	}
	creds := make(map[string]Credential, len(entries))
	for i, e := range entries {
		if e.Identity == "" || e.Token == "" {
			return nil, fmt.Errorf("broker: credencial %d sem identidade ou token", i)
		}
		if _, dup := creds[e.Identity]; dup {
			return nil, fmt.Errorf("broker: identidade %q repetida", e.Identity)
		}
		creds[e.Identity] = Credential{Token: e.Token, Admin: e.Admin}
	}
	return creds, nil
}
