#!/usr/bin/env bash
# demo.sh: demonstração rápida, um papel por terminal.
#
# Num computador só:
#   scripts/demo.sh a
#   scripts/demo.sh b
#   scripts/demo.sh leiloeiro
#   scripts/demo.sh participante
#   scripts/demo.sh espectador-a
#   scripts/demo.sh espectador
#   scripts/demo.sh apagar        apaga sala-1/reacoes com o leilão andando
#
# Em dois computadores (1 = broker A; 2 = broker B e clientes):
#   computador 1:  scripts/demo.sh a <ip-do-computador-2>
#   computador 2:  scripts/demo.sh b
#                  scripts/demo.sh leiloeiro <ip-do-computador-1>
#                  scripts/demo.sh participante <ip-do-computador-1>
#                  scripts/demo.sh espectador-a <ip-do-computador-1>
#                  scripts/demo.sh espectador <ip-do-computador-1>
#
# Portas: A em 7100/TCP e 7101/UDP, B em 7200/TCP e 7201/UDP, canal entre
# brokers em 7102/TCP (no B).
set -euo pipefail
cd "$(dirname "$0")/.."

CRED=config/credentials.plateia.json
OUTRO=${2:-127.0.0.1}
[ -x bin/broker ] && [ -x bin/leilao ] && [ -x bin/sonda ] || { echo "rode make build antes" >&2; exit 1; }

A="$OUTRO:7100"
B="127.0.0.1:7200"

case ${1:-} in
a)
	exec bin/broker -id A -listen :7100 -udp-port 7101 -credentials "$CRED" \
		-peer-id B -peer-admin -peer-addr "$OUTRO:7102" -peer-token demo
	;;
b)
	exec bin/broker -id B -listen :7200 -udp-port 7201 -credentials "$CRED" \
		-peer-id A -peer-listen :7102 -peer-token demo
	;;
leiloeiro)
	exec bin/leilao leiloeiro -brokers "$A,$B" -id leiloeiro -token ensaio-leiloeiro -criar
	;;
participante)
	exec bin/leilao participante -brokers "$A,$B" -id participante-1 -token ensaio-participante-1
	;;
espectador)
	# prefere o B, para os eventos do participante cruzarem os dois brokers
	exec bin/leilao espectador -brokers "$B,$A" -id espectador-b -token ensaio-espectador-b -resumo 3s
	;;
espectador-a)
	exec bin/leilao espectador -brokers "$A,$B" -id espectador-a -token ensaio-espectador-a -resumo 3s
	;;
apagar)
	exec bin/sonda apagar -brokers "$A,$B" -id sonda-a -token ensaio-sonda-a -topico sala-1/reacoes
	;;
*)
	sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
	exit 2
	;;
esac
