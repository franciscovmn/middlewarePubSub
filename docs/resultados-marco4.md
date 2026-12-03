# Resultados

As primeiras seções são anteriores às D91, D92 e D93 e foram medidas com os
valores da época: limite de distribuição de 320 datagramas por segundo,
rajada da cota de 20 eventos e fila única para os eventos do par. Os ensaios
de 01/12/2026, ao final, cobrem falha de host em duas máquinas, escala da
plateia, latência, rajadas e ciclo de vida.

## Execuções locais do Marco 4

Execuções feitas em 20/11/2026 no Windows, com brokers, publisher e subscriber
no mesmo host. Os dados de carga e gráficos brutos estão em
`ensaios/resultados/marco4-nominal-final` e
`ensaios/resultados/marco4-saturacao-final` (diretório ignorado pelo Git).

## Carga e limites por identidade

| Cenário | Alvo | Entregues/solicitados | Admitidos | Limitados | Vazão de solicitações | Latência média / p95 / p99 |
|---|---:|---:|---:|---:|---:|---:|
| Nominal | 20 eventos/s | 40/40 | 40 | 0 | 18,59 eventos/s | 0,044 / 0,052 / 1,000 ms |
| Saturação | 200 eventos/s | 69/200 | 69 | 131 | 167,29 solicitações/s | 0,008 / 0,029 / 0,036 ms |

No cenário saturado, a cota aceitou 69 eventos em aproximadamente 1,2 s e
rejeitou 131 com `LIMIT_EXCEEDED` (`rate_limited=131`). Isso corresponde à
rajada inicial mais a reposição de 50 eventos/s. Os dois cenários tiveram
zero descarte da fila do subscriber. O heap Go alocado cresceu 414.864 bytes
na execução nominal e 484.800 bytes na saturada. CPU de usuário foi
0,015625 s na nominal; na saturada ficou abaixo da resolução reportada pelo
contador do Windows (0,000000 s), portanto não deve ser interpretada como
custo zero.

## MTU

A interface Wi-Fi informa MTU configurada de 1500 bytes. A sonda IPv4 com DF
até o gateway `192.168.1.1` recebeu resposta para payload ICMP de até 1472
bytes, estimando MTU do caminho até esse gateway em 1500 bytes e payload UDP
IPv4 de até 1472 bytes sem fragmentação. A varredura do middleware aceitou
todos os tamanhos testados entre 0 e 1024 bytes. A medição até o gateway não
estabelece a MTU de um caminho até outro host ou broker.

## RTT/2 e failover

Com atraso de 30 ms em cada sentido no TCP do enlace entre brokers, o RTT
observado foi 61,098 ms. O encaminhamento descontou 30,549 ms do TTL, em
linha com RTT/2. Com publicação contínua e encerramento do broker ativo, a
lacuna observada entre o último evento anterior e o primeiro posterior foi
40,366 ms (20,008 ms até a falha e 20,358 ms entre a falha e o primeiro
evento após reconexão).

## Limites e gargalos observados

- A cota de eventos por identidade é o limite claro no cenário de 200/s;
  latência de admissão não foi o gargalo nesses ensaios locais.
- A carga, CPU e heap são medidos no processo de teste local, que contém os
  dois clientes e o broker; não representam três hosts ou a implantação
  isolada em produção.
- O teste de RTT injeta atraso no enlace TCP de metadados. A sonda de MTU
  alcança somente o gateway. A falha testada é encerramento de processo, não
  perda física de host ou partição de rede.
- O cenário de saturação não excedeu a fila do subscriber, então não mediu
  descarte por consumidor lento.

## Ensaios de carga com o leilão em contêineres

Execuções feitas em 26/11/2026 com `scripts/carga.sh`, no Docker de uma
máquina virtual Linux com 6 CPUs sobre o macOS, com um núcleo por broker
(`A_CPUS=1`, `B_CPUS=1`). A carga de referência é o leilão sem as sondas:
o leiloeiro, que publica o placar a cada 100 ms e acompanha os lances;
quatro participantes com 20 lances e 4 reações por segundo cada, sem
rajadas, durante 60 s; e dois espectadores, inscritos nos três tópicos. Os
participantes ímpares, o leiloeiro e o espectador-a preferem o A; os pares
e o espectador-b preferem o B. Cada espectador recebe, portanto, metade dos
publicadores pelo encaminhamento entre brokers. O limite de distribuição é
o padrão da época, 320 datagramas por segundo por broker (D87). Os datagramas são
contados com `iptables` em cada contêiner, numa janela de 30 s; a CPU, com
`docker stats`. Os registros ficam em
`ensaios/resultados/<data>-carga-<nome>` (diretório ignorado pelo Git).

| Ensaio | Datagramas UDP/s (A / B) | CPU (A / B) | Lances: latência média, perda | Reações: latência média, perda |
|---|---:|---:|---:|---:|
| Dois brokers | 320 / 211 | 1,9% a 2,4% / 1,4% a 2,1% | 0,66 ms, 0% | 0,68 ms, 0% |
| Um broker | 368 / - | 2,5% a 5,6% / - | 100,5 ms, 1,7% | 110,0 ms, 5,1% |
| Consumidor lento no espectador-b | 327 / 215 | 1,7% a 2,7% / 1,6% a 2,6% | espectador-a: 0,5 ms, 0% | espectador-a: 0,6 ms, 0% |

Latências e perdas são do espectador-a, média ponderada pelos eventos
recebidos; a perda vem das lacunas na sequência de cada publicador.

**Encaminhamento entre A e B.** Com dois brokers, os dois espectadores
receberam os 1.199 lances de cada um dos quatro participantes, sem perda,
tanto os publicados no próprio broker quanto os encaminhados pelo par. A
maior latência observada foi 26,2 ms.

**Benefício do segundo broker.** Com a mesma carga num só broker (A, sem
par configurado), o A precisa enviar 368 datagramas por segundo, acima do
limite de 320. Os eventos passam a esperar na fila de distribuição: a
latência média dos lances sobe de 0,7 ms para 100 ms, com máxima de
294 ms. A fila de cada publicador recusa eventos novos quando o mais
antigo já gastou metade da validade (D88), e cada participante recebeu de
32 a 34 OVERLOADED. Toda perda observada nos espectadores corresponde a
um desses OVERLOADED: nenhum evento admitido expirou em silêncio. Com dois
brokers, cada um atende só os seus clientes, e o mais carregado fica em
320 datagramas por segundo. A CPU não foi o gargalo: ficou abaixo de 6%
em todos os ensaios. O ganho vem da divisão do limite de distribuição
entre os brokers. Figura:
[carga-topologia.svg](figuras/carga-topologia.svg).

Antes da D88, o mesmo ensaio teve latência média de 217 ms, máximas perto
da validade de 500 ms e 12,4% das reações expiradas na fila do broker, sem
aviso ao publicador.

**Consumidor lento.** Com o espectador-b atrasado em 50 ms por evento, a
fila da inscrição dele descartou 3.596 eventos, por fila cheia ou por
vencerem antes da leitura (D89). Ele recebeu 26% dos lances, com latência
média de 537 ms; o valor inclui os 50 ms de atraso aplicados depois da
leitura, e todo lance foi lido dentro da validade. Antes da D89, a
biblioteca entregava eventos vencidos, e a latência média nesse
espectador chegava a 3,2 s. O espectador-a, nos mesmos brokers e com a
mesma carga, não teve descarte, e a latência ficou em 0,5 ms; os brokers
enviaram os mesmos datagramas por segundo que no ensaio de referência. O
consumidor lento não afeta o broker nem os outros consumidores, porque a
fila fica na biblioteca cliente (D85).

## Justiça do rodízio entre publicadores

Para saturar a distribuição, o ensaio de justiça baixa o limite para 150
datagramas por segundo e usa cinco participantes só com lances: quatro a
10 por segundo e o participante-5 a 45 por segundo. O participante-5
publica no A, junto com o participante-1, o participante-3 e o leiloeiro.

O primeiro ensaio revelou dois defeitos no escalonador, já corrigidos:

- um publicador que esvaziava a fila e voltava a publicar entrava no fim
  da lista do rodízio, onde podia ficar sob o cursor e ser atendido de
  novo antes dos outros. Os publicadores leves, que chegam o tempo todo,
  furavam assim a vez do pesado, que quase não era atendido: a fila dele
  enchia até 1.024 eventos e expirava inteira;
- um evento vencido na frente da fila de um publicador gastava a vez dele
  no rodízio.

Lances entregues ao espectador-a, com as correções e a D88:

| Publicador | Broker | Taxa pedida | Entregues ao espectador-a | Perda |
|---|---|---:|---:|---:|
| participante-1 | A | 10/s | 9,9/s | 0,5% |
| participante-3 | A | 10/s | 10,0/s | 0% |
| participante-5 | A | 45/s | 8,1/s | 82% |
| participante-2 | B, encaminhado | 10/s | 4,1/s | 59% |
| participante-4 | B, encaminhado | 10/s | 4,5/s | 54% |

Figura: [carga-justica.svg](figuras/carga-justica.svg).

Os publicadores leves do próprio broker ficam protegidos do pesado, que é o
objetivo do rodízio. O participante-5 recebeu OVERLOADED em 1.597 dos
2.699 lances: a D88 corta o excesso na admissão, e os lances admitidos
saem antes de vencer. Ele passou de 5,7 para 8,1 eventos entregues por
segundo. Com o A no limite, a latência dos publicadores leves no A ficou
entre 190 e 230 ms.

Os eventos vindos do par entram no A numa única fila, a do broker B
(D90). Os dois publicadores encaminhados dividem essa vez do rodízio e
perdem cerca de metade dos lances no espectador-a, enquanto no
espectador-b, que está no B, não perdem nada. A sobra que o rodízio daria
ao participante-5 e ao par, cerca de 14 eventos por segundo cada, não é
alcançada: parte dos eventos ainda expira na espera pela cota de
datagramas de cada inscrito.

Com a D93, os eventos do par entram numa fila por publicador de origem. O
ensaio foi repetido num só computador (`scripts/plateia.sh` com
`DISTRIBUICAO=150 PARTICIPANTES=5 LANCES=10 REACOES=0 PESADO=5
PESADO_LANCES=45`), antes e depois da mudança, com os lances recebidos pelo
espectador conectado ao A:

| Publicador | Broker | Fila única (D90) | Fila por origem (D93) |
|---|---|---|---|
| participante-1 | A, local | 10,0/s, 0% | 8,6/s, 14% |
| participante-2 | B, encaminhado | 4,5/s, 55% | 8,6/s, 15% |
| participante-3 | A, local | 10,0/s, 0% | 8,6/s, 15% |
| participante-4 | B, encaminhado | 3,4/s, 66% | 8,5/s, 15% |
| participante-5 (pesado) | A, local | 7,2/s, 84% | 5,8/s, 87% |

A capacidade do A passa a ser dividida por publicador, sem depender do
broker em que ele está. Os publicadores leves recebem a mesma vazão, e o
pesado continua com a menor.

## Lacuna de eventos no failover

A lacuna de eventos por fluxo no failover do UDP foi medida com o leilão no
cenário 8 (`docs/ensaios.md`). Com o broker encerrado
(`kill -9` ou parada), não houve lacuna acima da cadência dos fluxos. Com o
broker travado ou isolado, a lacuna foi de 4,6 s a 5,2 s, com os eventos
desse período perdidos. O valor local de 40,366 ms acima é de uma falha de
processo com um único publicador.

Gráficos produzidos pelos ensaios:

- Nominal: [marco4-nominal.svg](figuras/marco4-nominal.svg).
- Saturação: [marco4-saturacao.svg](figuras/marco4-saturacao.svg).
- Um broker contra dois: [carga-topologia.svg](figuras/carga-topologia.svg).
- Justiça: [carga-justica.svg](figuras/carga-justica.svg).

Os testes automatizados do projeto passaram com `go test ./... -count=1`.

## Falha de host em duas máquinas

Ensaios de 01/12/2026 com o broker A num notebook Windows e o broker B com
todos os clientes num Mac, na mesma rede Wi-Fi (`scripts/duas-maquinas.sh`,
seção 5 de `docs/ensaios.md`). As falhas do A foram injetadas no Windows; as
do B e os cortes de rede, no Mac. As lacunas usam só o relógio do Mac. Os
ensaios foram feitos antes das D91 a D93; a carga ficava abaixo do limite de
distribuição da época.

![Maior lacuna de eventos por tipo de falha](figuras/falhas-duas-maquinas.svg)

| Falha | Como os clientes detectam | Troca de broker | Maior lacuna |
|---|---|---|---|
| Wi-Fi do A desligado | 5 s de silêncio | 1 a 2 ms | 5,1 a 5,2 s |
| A desligado pelo menu | conexão encerrada, imediata | cerca de 2 ms | nenhuma |
| A sem energia | 5 s de silêncio | 1,3 ms | 5,2 s |
| A suspenso | 5 s de silêncio | 1,4 a 2,6 ms | 5,0 a 5,2 s |
| B encerrado (`kill -9`) | conexão encerrada, imediata | 15 a 25 ms | um evento (0,4 s) |
| B travado (`SIGSTOP`) | 5 s de silêncio | 15 a 25 ms | 5,1 a 5,4 s |
| Corte de rede de 2 s | não detectado, sem troca | | 2,1 a 2,4 s |
| Corte de rede de 4 s | os 5 s se completam logo após a volta da rede, e todos trocam | 0,5 a 1,9 ms | 4,4 a 4,7 s |
| Corte de rede de 7 s | 5 s de silêncio, ainda durante o corte | 1,3 a 1,8 ms | 4,8 a 5,2 s |
| Partição só do enlace A-B | enlace cai em 5 s | clientes não trocam | 101 s, a duração da partição |

A troca de broker é rápida; a lacuna vem da detecção. Quando o sistema
operacional fecha a conexão, os clientes passam ao outro broker na hora.
Quando o computador some da rede sem avisar, esperam o limite de silêncio de
5 s. O B encerrado ou travado custa mais na troca porque o novo broker, o A,
está do outro lado da rede.

Na partição só do enlace, cada broker continua atendendo os seus clientes, e
os fluxos que atravessavam de um para o outro param até o enlace voltar, 1,4 s
depois do fim da partição. Depois que o A volta de uma falha, o
encaminhamento é retomado sem perda; os clientes que trocaram não retornam
sozinhos.

## Escala da plateia

`scripts/plateia.sh`, num só Mac, com um núcleo por broker, quatro
participantes com 20 lances e 4 reações por segundo cada, o placar a cada
100 ms (106 eventos por segundo para cada espectador) e janela de 30 s.

![Perda de lances conforme a plateia cresce](figuras/plateia-perda.svg)

| Espectadores | Limite | Perda de lances | p50 | p99 | CPU por broker |
|---:|---|---:|---:|---:|---:|
| 10 | 320 | 55,5% | não medido | não medido | 4 a 5% |
| 30 | 320 | 84,7% | não medido | não medido | 3 a 4% |
| 2 | 320 | 0% | 0,34 ms | 1,00 ms | 2% |
| 10 | 10.000 | 0% | 0,59 ms | 1,62 ms | 3% |
| 30 | 100.000 | 0% | 1,44 ms | 4,18 ms | 5 a 6% |
| 100 | 10.000 | 0% | 2,71 ms | 11,12 ms | 11% |
| 200 | 10.000 | 5,4% | 29,81 ms | 303,72 ms | 13% |

O limite de 320 era o gargalo, e não a CPU: motivou a D91. Com 200
espectadores, cada broker precisa de cerca de 10.700 datagramas por segundo,
acima do limite novo; os publicadores passam a receber `OVERLOADED` e a
latência sobe.

![Distribuição da latência dos lances](figuras/latencia-lances.svg)

As medidas são pela interface local e com os espectadores disputando a CPU do
mesmo computador. Na rede, soma-se o caminho: no Wi-Fi das duas máquinas, os
eventos que passavam pelo A tinham latência média de cerca de 6 a 11 ms.

## Rajadas

Dois espectadores e a carga de referência, com cada participante somando uma
rajada de reações a cada 10 s.

| Rajada por participante | Rajada da cota | Limite de distribuição | Reações perdidas | p99 das reações |
|---:|---:|---:|---:|---:|
| 20 | 20 | 320 | 3,3% | não medido |
| 50 | 20 | 320 | 35,6% | não medido |
| 50 | 100 | 10.000 | 0% | 2,1 ms |
| 100 | 100 | 10.000 | 1,4% | 11,7 ms |

A perda é a recusa na admissão (`LIMIT_EXCEEDED`): o que é admitido sai sem
perda. Os lances não perdem nada em nenhum dos casos. Os valores novos são os
da D92.

## Ciclo de vida dos tópicos

`scripts/ciclo-de-vida.sh`, com os brokers A e B e o leilão em andamento:

| Etapa | Resultado observado |
|---|---|
| criar pelo B | o pedido é repassado ao A e o tópico aparece nos dois |
| publicar sem inscritos | `NO_SUBSCRIBERS` ao publicador |
| apagar com inscritos | as inscrições encerram com `client: tópico apagado`; o publicador recebe `TOPIC_NOT_FOUND`; os outros tópicos seguem |
| recriar o mesmo nome | geração 2; o publicador passa a usá-la e os espectadores se inscrevem de novo |
| remover a inscrição | o broker deixa de contar o inscrito |

## Gráficos dos ensaios de 01/12

`scripts/graficos-ensaios.py` gera as figuras desta parte a partir de
`docs/figuras/dados`.
