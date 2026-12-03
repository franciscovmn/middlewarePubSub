#!/usr/bin/env bash
# ciclo-de-vida.sh: ensaio do ciclo de vida dos tópicos em execução, com os
# brokers A e B e o leilão na sala-2. Em sequência:
# cria os tópicos (dois deles pelo B, que repassa ao A), publica sem
# inscritos, inscreve os espectadores, apaga um tópico com inscritos e
# publicação em andamento, consulta, recria com nova geração, inscreve e
# remove a inscrição. Cada etapa deixa uma marca na linha do tempo. Os
# registros ficam em ensaios/resultados/<data>-ciclo-de-vida/.
#
# Em dois computadores, o computador 1 roda só o broker A, com
# scripts/duas-maquinas.sh a <ip-do-computador-2>, e este roteiro roda no
# computador 2 com A_REMOTO=<ip-do-computador-1>[:porta]. Ele sobe só o
# broker B, nas portas PORTA, PORTA_UDP e PORTA_PAR (padrão 7000, 7001 e
# 7002), e começa apagando os tópicos da sala-2 que tenham sobrado de uma
# execução anterior com o mesmo A.
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C

info() { printf 'ciclo: %s\n' "$*" >&2; }
[ -x bin/broker ] && [ -x bin/leilao ] && [ -x bin/sonda ] || { info "rode make build antes"; exit 1; }

DIR="ensaios/resultados/$(date -u +%Y%m%dT%H%M%SZ)-ciclo-de-vida"
mkdir -p "$DIR"
CRED=config/credentials.ensaio.json
A_REMOTO=${A_REMOTO:-}
if [ -n "$A_REMOTO" ]; then
	A=$A_REMOTO
	case $A in *:*) ;; *) A="$A:7000" ;; esac
	PORTA=${PORTA:-7000}
	PORTA_UDP=${PORTA_UDP:-7001}
	PORTA_PAR=${PORTA_PAR:-7002}
else
	A=127.0.0.1:7340
	PORTA=7330
	PORTA_UDP=7331
	PORTA_PAR=7332
fi
B=127.0.0.1:$PORTA
PIDS=""
parar() {
	# shellcheck disable=SC2086
	[ -n "$PIDS" ] && kill $PIDS 2>/dev/null || true
	wait 2>/dev/null || true
}
trap parar EXIT

marcar() { info "$1"; bin/sonda marcar -texto "$1" 2>>"$DIR/marcas.log"; }
sonda() { # comando broker identidade argumentos
	local cmd=$1 broker=$2 id=$3
	shift 3
	bin/sonda "$cmd" -brokers "$broker" -id "$id" -token "ensaio-$id" "$@" 2>>"$DIR/$id.log" || true
}
leilao() { # papel id brokers argumentos
	local papel=$1 id=$2 brokers=$3
	shift 3
	bin/leilao "$papel" -sala sala-2 -brokers "$brokers" -id "$id" -token "ensaio-$id" -resumo 2s "$@" 2>"$DIR/$id.log" &
	PIDS="$PIDS $!"
}

bin/broker -id B -listen ":$PORTA" -udp-port "$PORTA_UDP" -credentials "$CRED" \
	-peer-id A -peer-listen ":$PORTA_PAR" -peer-token ensaio-par 2>"$DIR/b.log" &
PIDS="$PIDS $!"
if [ -n "$A_REMOTO" ]; then
	info "broker B em :$PORTA; esperando o broker A ($A) conectar na porta $PORTA_PAR"
else
	bin/broker -id A -listen :7340 -udp-port 7341 -credentials "$CRED" \
		-peer-id B -peer-admin -peer-addr "127.0.0.1:$PORTA_PAR" -peer-token ensaio-par 2>"$DIR/a.log" &
	PIDS="$PIDS $!"
fi
limite=$((SECONDS + 120))
until grep -q 'enlace: ativo' "$DIR/b.log" 2>/dev/null; do
	[ $SECONDS -lt $limite ] || { info "o broker A não conectou em 120 s; confira o IP, as portas e o firewall"; exit 1; }
	sleep 0.5
done

if [ -n "$A_REMOTO" ]; then
	# Com o A de uma execução anterior, a sala-2 pode já existir.
	for t in lances reacoes placar; do
		sonda apagar "$A" sonda-a -topico "sala-2/$t"
	done
fi

marcar "1. criar os tópicos (lances e reações pelo B, placar pelo A)"
sonda criar "$B" sonda-b -topico sala-2/lances
sonda criar "$B" sonda-b -topico sala-2/reacoes
sonda criar "$A" sonda-a -topico sala-2/placar -tipo estado

marcar "2. publicar sem inscritos"
leilao participante participante-1 "$A,$B" -lances 5 -reacoes 5 -rajada 0
sleep 5

marcar "3. inscrever os espectadores (espectador-a no A, espectador-b no B)"
leilao espectador espectador-a "$A,$B"
leilao espectador espectador-b "$B,$A"
sleep 6

marcar "4. apagar sala-2/reacoes com inscritos e publicação em andamento"
sonda apagar "$A" sonda-a -topico sala-2/reacoes
sonda consultar "$B" sonda-b -topico sala-2/reacoes
sleep 6

marcar "5. recriar sala-2/reacoes"
sonda criar "$B" sonda-b -topico sala-2/reacoes
sonda consultar "$A" sonda-a -topico sala-2/reacoes
sleep 6

marcar "6. inscrever em sala-2/reacoes e remover a inscrição"
sonda inscrever "$B" sonda-b -topico sala-2/reacoes
sleep 4

marcar "fim do ensaio"
parar
trap - EXIT
scripts/linha-do-tempo.sh "$DIR" >/dev/null 2>&1 || true
info "registros em $DIR"
