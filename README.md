# middlewarePubSub

Middleware Publish/Subscribe em Go com dois brokers (A e B), feito para a
disciplina de Programação Distribuída (IFPB). A especificação está em
`docs/Etapa1-middlewarePubSub.pdf`.

Portas de cada broker:

- 7000/TCP: comandos dos clientes (sessão, tópicos, inscrições);
- 7001/UDP: eventos;
- 7002/TCP: canal entre os brokers.

Comandos e sincronização entre os brokers usam TCP; os eventos usam UDP,
com cabeçalho binário fixo de 34 bytes e até 1.024 bytes de conteúdo. Um
evento só é encaminhado ao outro broker quando ele tem inscritos no tópico.

## Organização

| Pasta | Conteúdo |
|---|---|
| `proto` | mensagens Protobuf (cliente e broker, broker e broker) |
| `internal/wire` | enquadramento por tamanho das mensagens no TCP |
| `internal/eventwire` | cabeçalho UDP dos eventos, filas limitadas e rodízio entre publicadores |
| `topic` | tópicos, gerações e catálogo versionado |
| `peer` | canal entre brokers: snapshot, replicação e heartbeat |
| `broker` | servidor do broker: TCP de comandos, UDP de eventos, cotas e encaminhamento ao par |
| `client` | biblioteca cliente, com troca de broker em caso de falha |
| `diagnostics` | contadores, cotas por identidade e dados do GetStats |
| `cmd/broker` | executável do broker |
| `cmd/leilao` | aplicação de exemplo: leiloeiro, participante e espectador |
| `cmd/sonda` | sonda dos ensaios de falha (canal de controle) |
| `cmd/ensaio` | ensaio de carga local com TCP e UDP reais |
| `scripts` | roteiros dos ensaios de falha, carga, plateia e medição de MTU |
| `docs` | decisões de implementação, ensaios e resultados |

## Compilar e testar

Requer Go 1.23. Para regenerar o Protobuf, também `protoc` e
`protoc-gen-go`.

```
make build      # bin/broker, bin/sonda e bin/leilao
make test       # go test -race ./...
make proto      # regenera internal/pb
```

## Executar os dois brokers

Copie `config/credentials.example.json` para `config/credentials.json` e
troque os tokens. Depois, em dois terminais:

```
# B espera o A no canal entre brokers
bin/broker -id B -listen :7100 -udp-port 7101 -peer-id A -peer-listen :7002 -peer-token segredo

# A disca o B
bin/broker -id A -peer-id B -peer-admin -peer-addr 127.0.0.1:7002 -peer-token segredo
```

`bin/broker -h` lista as demais opções. Sem `-peer-id`, o broker roda
sozinho.

No macOS, a porta 7000 costuma estar ocupada pelo Receptor AirPlay. Desative
o receptor nos Ajustes do Sistema ou use outra porta no A (`-listen :7200`).

## Leilão

A aplicação de exemplo segue o cenário da seção 2 do documento: uma sala
com os tópicos `sala-1/lances`, `sala-1/reacoes` e `sala-1/placar`. Em
terminais separados, com os brokers rodando:

```
bin/leilao leiloeiro    -brokers 127.0.0.1:7000,127.0.0.1:7100 -id leiloeiro -token <token> -criar
bin/leilao participante -brokers 127.0.0.1:7000,127.0.0.1:7100 -id participante-1 -token <token>
bin/leilao espectador   -brokers 127.0.0.1:7100,127.0.0.1:7000 -id espectador-1 -token <token>
```

O leiloeiro cria os tópicos, acompanha os lances e publica o placar a cada
100 ms. O participante envia lances acima do placar e reações, com rajadas.
O espectador registra, a cada 5 s, o que recebeu de cada publicador:
eventos, perdas, latência e lacunas. `bin/leilao <papel> -h` lista as
taxas e os demais parâmetros.

## Biblioteca cliente

O pacote `client` é o que as aplicações usam. Ele fala com um broker por
vez, mantém o canal TCP de comandos e o UDP de eventos e passa ao outro
broker da lista quando o atual falha. `go doc -all ./client` traz a
referência completa.

### Exemplo completo

Com os dois brokers rodando e uma identidade das credenciais:

```go
package main

import (
    "context"
    "errors"
    "fmt"
    "log"
    "time"

    "github.com/franciscovmn/middlewarePubSub/client"
    "github.com/franciscovmn/middlewarePubSub/topic"
)

func main() {
    ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
    defer cancel()

    c, err := client.Dial(ctx, client.Config{
        Brokers:  []string{"127.0.0.1:7000", "127.0.0.1:7100"},
        Identity: "leiloeiro",
        Token:    "ensaio-leiloeiro",
    })
    if err != nil {
        log.Fatal(err)
    }
    defer c.Close()

    _, err = c.CreateTopic(ctx, topic.Spec{Name: "sala-9/lances", Kind: topic.KindEphemeral})
    if err != nil && !errors.Is(err, client.ErrTopicExists) {
        log.Fatal(err)
    }

    sub, err := c.Subscribe(ctx, "sala-9/lances")
    if err != nil {
        log.Fatal(err)
    }

    p, err := c.Publish("sala-9/lances", []byte("100"), 0) // 0: validade do tópico
    if err != nil {
        log.Fatal(err)
    }
    status, err := p.Wait(ctx)
    if err != nil {
        log.Fatal(err)
    }
    fmt.Println(status) // ACCEPTED

    select {
    case ev := <-sub.Events():
        fmt.Println(ev.Topic, ev.Sequence, string(ev.Payload))
    case <-ctx.Done():
        log.Fatal(ctx.Err())
    }

    if err := sub.Unsubscribe(ctx); err != nil {
        log.Fatal(err)
    }
    p, err = c.Publish("sala-9/lances", []byte("110"), 0)
    if err != nil {
        log.Fatal(err)
    }
    status, _ = p.Wait(ctx)
    fmt.Println(status) // NO_SUBSCRIBERS

    if err := c.DeleteTopic(ctx, "sala-9/lances"); err != nil {
        log.Fatal(err)
    }
}
```

A saída é `ACCEPTED`, o evento recebido (`sala-9/lances 1 100`) e
`NO_SUBSCRIBERS`.

### Conexão

`client.Dial(ctx, cfg)` autentica no primeiro broker disponível da lista.
`Brokers`, `Identity` e `Token` são obrigatórios; `Close` encerra o cliente.

| Campo de `Config` | Padrão | Uso |
|---|---|---|
| `Brokers` | | endereços TCP de comandos, em ordem de preferência |
| `Identity`, `Token` | | credenciais cadastradas no broker |
| `PublishTimeout` | 1 s | prazo para o resultado de uma publicação |
| `HeartbeatTimeout` | 5 s | silêncio do broker que caracteriza falha |
| `MaxPending` | 4096 | publicações sem resultado ao mesmo tempo |
| `DataPlane` | porta UDP livre | transporte dos eventos |
| `ReconnectTimeout` | sem limite | quanto tentar reconectar antes de desistir |
| `ReconnectBackoffMin`, `ReconnectBackoffMax` | 100 ms, 5 s | espera entre tentativas |
| `OnReconnect` | | chamada após cada troca de broker |
| `Logger` | `slog.Default()` | registros de falha e reconexão |

Para fixar a porta UDP (por exemplo, para liberá-la no firewall):

```go
dp, err := client.ListenUDPDataPlane(":7300")
// Config{..., DataPlane: dp}
```

### Tópicos

```go
info, err := c.CreateTopic(ctx, topic.Spec{Name: "sala-1/placar", Kind: topic.KindState})
info, err = c.LookupTopic(ctx, "sala-1/placar")
err = c.DeleteTopic(ctx, "sala-1/placar")
```

O nome tem de 1 a 128 bytes entre `a-z`, `0-9`, `_`, `-` e `/`. `MaxTTL`
zero usa a validade do tipo.

| Tipo | Validade padrão | Fila de cada inscrição |
|---|---|---|
| `topic.KindEphemeral` (lances, reações) | 500 ms | 256 eventos, descarta o mais antigo |
| `topic.KindState` (placar) | 2 s | 1 evento, a versão nova substitui a pendente |

Apagar um tópico encerra as inscrições dele com `ErrTopicDeleted`. Recriar
o mesmo nome gera uma nova geração: eventos e inscrições da anterior não
valem para a nova.

### Publicar

`Publish(tópico, conteúdo, validade)` envia por UDP e retorna sem esperar.
Validade zero usa a do tópico, e o conteúdo tem até 1.024 bytes.
`Wait(ctx)` no valor devolvido entrega o resultado de admissão; `Done` e
`Sequence` permitem acompanhar várias publicações sem bloquear.

| Resultado | Significado |
|---|---|
| `ACCEPTED` | admitido, com destino local ou remoto; não confirma entrega |
| `NO_SUBSCRIBERS` | ninguém inscrito neste broker nem no par; o evento é descartado |
| `TOPIC_NOT_FOUND` | tópico inexistente ou geração antiga |
| `LIMIT_EXCEEDED` | cota da identidade excedida |
| `OVERLOADED` | fila do publicador cheia ou atrasada |
| `INVALID_SIZE`, `INVALID_TTL` | conteúdo ou validade fora do permitido |
| `UNAVAILABLE` | não foi possível confirmar os inscritos do outro broker |
| `UNKNOWN` | sem resposta dentro de `PublishTimeout` |

`Publish` devolve erro, sem resultado de admissão, quando o cliente está
reconectando (`ErrReconnecting`), há `MaxPending` publicações pendentes
(`ErrTooManyPending`) ou o cliente foi encerrado (`ErrClosed`). Não há
retransmissão: cabe à aplicação decidir se publica de novo.

Cotas padrão por identidade: 50 eventos/s com rajada de 100 (opções
`-cota-eventos` e `-cota-rajada` do broker) e 64 KiB/s de datagramas. Os
comandos têm cota de 20 por segundo com rajada de 50.

### Inscrever e remover a inscrição

```go
sub, err := c.Subscribe(ctx, "sala-1/lances")
for ev := range sub.Events() {
    // ev.Topic, ev.Sequence, ev.Payload, ev.Deadline
}
// o canal fechou: sub.Err() informa o motivo
```

`Subscribe` retorna depois que o outro broker confirma o interesse.
`Unsubscribe(ctx)` remove a inscrição e descarta o que não foi lido; nesse
caso `Err` é nil. Os outros motivos de encerramento são `ErrTopicDeleted`,
`ErrTopicRecreated`, `ErrConnectionLost` e `ErrClosed`. `Dropped` conta os
eventos perdidos por fila cheia ou por vencerem antes da leitura. Há uma
inscrição por tópico em cada cliente (`ErrAlreadySubscribed`).

### Falha de broker

A troca é transparente: o cliente mantém a sessão, conecta ao próximo
broker, troca o destino UDP e restaura as inscrições sem fechar o canal de
`Events`. Os eventos publicados durante a troca se perdem. `OnReconnect`
recebe de qual broker para qual foi a troca, o tempo (`Gap`) e quantas
inscrições foram restauradas; `BrokerID` informa o broker atual. O cliente
não volta sozinho ao broker preferido.

### Erros e diagnóstico

Os comandos devolvem erros comparáveis com `errors.Is`: `ErrUnauthenticated`,
`ErrForbidden`, `ErrInvalidArgument`, `ErrTopicExists`, `ErrTopicNotFound`,
`ErrUnavailable`, `ErrLimitExceeded` e `ErrBroker`. `Stats(ctx)`, restrito a
identidades administrativas, devolve os contadores e medidores do broker.

## Ensaios

| Roteiro | O que mostra | Precisa de Docker |
|---|---|---|
| `scripts/plateia.sh <n>` | n espectadores: taxa, perda, p50 a p99,9, CPU | não |
| `RAJADA=50 scripts/plateia.sh 2` | rajadas bufferizadas | não |
| `scripts/plateia.sh` com `PESADO` (seção 8 de `docs/ensaios.md`) | justiça entre publicadores | não |
| `scripts/ciclo-de-vida.sh` | criar, apagar com inscritos, recriar, remover inscrição | não |
| `scripts/duas-maquinas.sh` | falha de host em dois computadores | não |
| `scripts/ensaio.sh cenario <n>` | falhas de broker e de rede em contêineres (`make imagem` antes) | sim |
| `scripts/carga.sh <nome>` | carga com o leilão em contêineres | sim |
| `go run ./cmd/ensaio` | carga local com TCP e UDP reais | não |

Os roteiros que não usam Docker pedem `make build` antes. `plateia.sh` e
`ciclo-de-vida.sh` também rodam em dois computadores, com `A_REMOTO`.
Comandos avulsos de tópicos e contadores saem de `bin/sonda` (`criar`,
`apagar`, `consultar`, `inscrever`, `stats`).

Procedimentos estão em `docs/ensaios.md`, resultados em
`docs/resultados-marco4.md` e decisões em `docs/decisoes.md`.
