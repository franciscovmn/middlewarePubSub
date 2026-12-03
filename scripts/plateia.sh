#!/usr/bin/env bash
# plateia.sh <espectadores> [nome]: ensaio de escala da plateia. Sobe os
# brokers A e B, o leiloeiro, os participantes e N espectadores, divididos
# entre os dois brokers, e mede numa janela no meio
# da execução o que cada espectador recebe, a perda, a latência, a CPU de
# cada broker e os contadores do GetStats. Cada espectador grava a latência
# de cada evento, e o resumo traz p50, p95, p99 e p99,9 do ensaio inteiro
# por tipo de fluxo. Os registros e o resumo ficam em
# ensaios/resultados/<data>-plateia-<nome>/.
#
# Em dois computadores, o computador 1 roda só o broker A, com
# scripts/duas-maquinas.sh a <ip-do-computador-2>, e este roteiro roda no
# computador 2 com A_REMOTO=<ip-do-computador-1>[:porta]: sobe só o broker B,
# nas portas PORTA, PORTA_UDP e PORTA_PAR (padrão 7000, 7001 e 7002, as do
# duas-maquinas.sh), espera o A conectar e mede tudo com o relógio do
# computador 2. A CPU do A não é medida, e o limite de distribuição do A é o
# que ele recebeu ao iniciar.
#
# Variáveis:
#   A_REMOTO       endereço do broker A em outro computador; vazio sobe o A
#                  aqui
#   DISTRIBUICAO   limite global de datagramas por segundo de cada broker
#                  (padrão 10000, D91); a rajada acompanha o limite
#   CPUS           GOMAXPROCS de cada broker (padrão 1)
#   PARTICIPANTES  quantidade de participantes (padrão 4, no máximo 8)
#   LANCES, REACOES, RAJADA  carga de cada participante (padrão 20, 4, 0)
#   PESADO, PESADO_LANCES    número do participante que publica PESADO_LANCES
#                  lances por segundo, para o ensaio de justiça; o resumo
#                  traz então os lances entregues por publicador
#   DURACAO        segundos de publicação dos participantes (padrão 45)
#   JANELA_INI     segundos até o início da janela de medida (padrão 10)
#   JANELA         duração da janela de medida em segundos (padrão 30)
#
#   scripts/plateia.sh 10
#   A_REMOTO=192.168.0.10 PORTA=7200 scripts/plateia.sh 20
#   DISTRIBUICAO=320 scripts/plateia.sh 30 n30-limite-antigo
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C

N=${1:?uso: plateia.sh <espectadores> [nome]}
A_REMOTO=${A_REMOTO:-}
NOME=${2:-n$N}
DISTRIBUICAO=${DISTRIBUICAO:-10000}
CPUS=${CPUS:-1}
PARTICIPANTES=${PARTICIPANTES:-4}
LANCES=${LANCES:-20}
REACOES=${REACOES:-4}
RAJADA=${RAJADA:-0}
DURACAO=${DURACAO:-45}
JANELA_INI=${JANELA_INI:-10}
JANELA=${JANELA:-30}

info() { printf 'plateia: %s\n' "$*" >&2; }
[ -x bin/broker ] && [ -x bin/leilao ] && [ -x bin/sonda ] || { info "rode make build antes"; exit 1; }

# As credenciais trazem as do ensaio, a identidade administrativa medidor,
# que lê o GetStats, e espectador-1 a espectador-200. O broker A em outro
# computador usa o mesmo arquivo (duas-maquinas.sh).
CRED=config/credentials.plateia.json
[ "$N" -ge 1 ] && [ "$N" -le 200 ] || { info "de 1 a 200 espectadores"; exit 1; }

DIR="ensaios/resultados/$(date -u +%Y%m%dT%H%M%SZ)-plateia-$NOME"
mkdir -p "$DIR"

if [ -n "$A_REMOTO" ]; then
	A=$A_REMOTO
	case $A in *:*) ;; *) A="$A:7000" ;; esac
	PORTA=${PORTA:-7000}
	PORTA_UDP=${PORTA_UDP:-7001}
	PORTA_PAR=${PORTA_PAR:-7002}
else
	A=127.0.0.1:7320
	PORTA=7310
	PORTA_UDP=7311
	PORTA_PAR=7312
fi
B=127.0.0.1:$PORTA
PID_A=""
PIDS=""
parar() {
	# shellcheck disable=SC2086
	[ -n "$PIDS" ] && kill $PIDS 2>/dev/null || true
	wait 2>/dev/null || true
}
trap parar EXIT

esperar() { # arquivo padrão quantidade [segundos]
	local fim=$((SECONDS + ${4:-30})) n
	while n=$(grep -c -- "$2" "$1" 2>/dev/null); [ "${n:-0}" -lt "$3" ]; do
		[ $SECONDS -lt $fim ] || { info "tempo esgotado esperando '$2' em $1"; exit 1; }
		sleep 0.5
	done
}

broker() { # id porta udp argumentos do par
	local id=$1 porta=$2 udp=$3
	shift 3
	GOMAXPROCS=$CPUS bin/broker -id "$id" -listen ":$porta" -udp-port "$udp" -credentials "$CRED" \
		-distribuicao-por-segundo "$DISTRIBUICAO" -distribuicao-rajada "$DISTRIBUICAO" \
		-peer-token ensaio-par "$@" 2>"$DIR/$(echo "$id" | tr AB ab).log" &
	PIDS="$PIDS $!"
}
broker B "$PORTA" "$PORTA_UDP" -peer-id A -peer-listen ":$PORTA_PAR"
PID_B=$!
if [ -n "$A_REMOTO" ]; then
	info "broker B em :$PORTA; esperando o broker A ($A) conectar na porta $PORTA_PAR"
	esperar "$DIR/b.log" 'enlace: ativo' 1 120
else
	broker A 7320 7321 -peer-id B -peer-admin -peer-addr "127.0.0.1:$PORTA_PAR"
	PID_A=$!
	esperar "$DIR/b.log" 'enlace: ativo' 1
fi

leilao() { # papel id brokers argumentos
	local papel=$1 id=$2 brokers=$3
	shift 3
	bin/leilao "$papel" -brokers "$brokers" -id "$id" -token "ensaio-$id" "$@" 2>"$DIR/$id.log" &
	PIDS="$PIDS $!"
}
preferencia() { if [ $(($1 % 2)) -eq 1 ]; then echo "$A,$B"; else echo "$B,$A"; fi; }

leilao leiloeiro leiloeiro "$A,$B" -criar
esperar "$DIR/leiloeiro.log" 'msg=publicações' 1
for i in $(seq 1 "$N"); do
	leilao espectador "espectador-$i" "$(preferencia "$i")" -latencias "$DIR/latencias-espectador-$i.csv"
done
for i in $(seq 1 "$N"); do
	esperar "$DIR/espectador-$i.log" 'msg=inscrito' 3
done
info "$N espectadores inscritos; limite de $DISTRIBUICAO datagramas/s por broker"
PESADO=${PESADO:-0}
for i in $(seq 1 "$PARTICIPANTES"); do
	lances=$LANCES
	[ "$i" -eq "$PESADO" ] && lances=${PESADO_LANCES:?defina PESADO_LANCES}
	leilao participante "participante-$i" "$(preferencia "$i")" \
		-lances "$lances" -reacoes "$REACOES" -rajada "$RAJADA" -duracao "${DURACAO}s"
done

cpu() { [ -n "$1" ] || { echo 0; return; }; ps -o time= -p "$1" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; printf "%.2f", s }'; }
stats() { bin/sonda stats -brokers "$1" -id medidor -token ensaio-medidor 2>&1 | tee -a "$DIR/stats.log" | sed -n 's/.*contadores="\{0,1\}map\[\([^]]*\)\].*/\1/p'; }

sleep "$JANELA_INI"
INI=$(date -u +%Y-%m-%dT%H:%M:%S)
CPU_A0=$(cpu "$PID_A"); CPU_B0=$(cpu "$PID_B")
STATS_A0=$(stats $A); STATS_B0=$(stats $B)
sleep "$JANELA"
FIM=$(date -u +%Y-%m-%dT%H:%M:%S)
CPU_A1=$(cpu "$PID_A"); CPU_B1=$(cpu "$PID_B")
STATS_A1=$(stats $A); STATS_B1=$(stats $B)
info "janela de medida: $INI a $FIM UTC"

sleep $((DURACAO - JANELA_INI - JANELA + 3))
parar
trap - EXIT

delta() { # contadores antes, contadores depois
	awk -v a="$1" -v b="$2" 'BEGIN {
		n = split(a, x, " "); for (i = 1; i <= n; i++) { split(x[i], kv, ":"); v0[kv[1]] = kv[2] }
		n = split(b, y, " "); for (i = 1; i <= n; i++) { split(y[i], kv, ":"); d = kv[2] - v0[kv[1]]; if (d) printf "%s=%d ", kv[1], d }
	}'
}

{
	echo "espectadores=$N participantes=$PARTICIPANTES lances=$LANCES reacoes=$REACOES rajada=$RAJADA"
	echo "limite=$DISTRIBUICAO datagramas/s por broker, GOMAXPROCS=$CPUS, janela=${JANELA}s ($INI a $FIM UTC)"
	[ -z "$A_REMOTO" ] || echo "broker A em outro computador ($A): limite e GOMAXPROCS são os dele"
	awk -v j="$JANELA" -v a0="$CPU_A0" -v a1="$CPU_A1" -v b0="$CPU_B0" -v b1="$CPU_B1" -v remoto="$A_REMOTO" \
		'BEGIN { printf "CPU: A %s, B %.1f%%\n", (remoto != "" ? "não medida" : sprintf("%.1f%%", (a1 - a0) / j * 100)), (b1 - b0) / j * 100 }'
	echo "contadores A: $(delta "$STATS_A0" "$STATS_A1")"
	echo "contadores B: $(delta "$STATS_B0" "$STATS_B1")"
	# Cada resumo cobre 5 s (padrão de -resumo do leilão). A taxa divide pelo
	# número de resumos na janela, e não pela janela, que pode conter um
	# resumo a mais ou a menos.
	LC_ALL=C awk -v ini="time=$INI" -v fim="time=$FIM" -v intervalo=5 '
	function valor(chave) { return match($0, " " chave "=[^ ]*") ? substr($0, RSTART + length(chave) + 2, RLENGTH - length(chave) - 2) : "" }
	$1 >= ini && $1 < fim && / msg=resumo / { nres++ }
	$1 >= ini && $1 < fim && /msg=fluxo/ && / recebidos=/ {
		f = valor("fluxo"); sub(/^[^\/]*\//, "", f)
		r = valor("recebidos") + 0; p = valor("perdidos") + 0
		rec[f] += r; perd[f] += p; soma[f] += r * valor("latencia_media_ms")
		if (valor("latencia_p95_ms") + 0 > p95[f]) p95[f] = valor("latencia_p95_ms") + 0
		if (valor("latencia_max_ms") + 0 > mx[f]) mx[f] = valor("latencia_max_ms") + 0
	}
	END {
		printf "%-8s %22s %8s %10s %13s %10s\n", "fluxo", "recebidos/s/espectador", "perda", "lat. média", "maior p95 5s", "lat. máx."
		for (f in rec) {
			t = rec[f] + perd[f]
			printf "%-8s %22.1f %7.1f%% %8.2f ms %10.2f ms %7.1f ms\n", f, nres ? rec[f] / (nres * intervalo) : 0, t ? perd[f] / t * 100 : 0, rec[f] ? soma[f] / rec[f] : 0, p95[f], mx[f]
		}
	}' "$DIR"/espectador-*.log
	if [ "$PESADO" -gt 0 ]; then
		echo "lances entregues por publicador, por segundo (espectadores ímpares no A, pares no B):"
		for lado in 1 2; do
			LC_ALL=C awk -v ini="time=$INI" -v fim="time=$FIM" -v intervalo=5 -v lado="$lado" '
			function valor(chave) { return match($0, " " chave "=[^ ]*") ? substr($0, RSTART + length(chave) + 2, RLENGTH - length(chave) - 2) : "" }
			function lado_do_arquivo() { split(FILENAME, partes, "espectador-"); return (partes[2] + 0) % 2 == lado % 2 }
			$1 >= ini && $1 < fim && / msg=resumo / && lado_do_arquivo() { nres++ }
			$1 >= ini && $1 < fim && /msg=fluxo/ && /\/lances / && / recebidos=/ {
				if (!lado_do_arquivo()) next
				f = valor("fluxo"); sub(/\/lances$/, "", f)
				rec[f] += valor("recebidos"); perd[f] += valor("perdidos")
			}
			END {
				printf "  espectadores no %s:", (lado == 1 ? "A" : "B")
				for (f in rec) printf " %s=%.1f/s (perda %.0f%%)", f, nres ? rec[f] / (nres * intervalo) : 0, rec[f] + perd[f] ? perd[f] / (rec[f] + perd[f]) * 100 : 0
				printf "\n"
			}' "$DIR"/espectador-*.log
		done
	fi
	echo "percentis do ensaio inteiro, todos os espectadores:"
	python3 - "$DIR" <<'PY'
import csv, glob, sys
lat = {}
for arq in glob.glob(sys.argv[1] + "/latencias-espectador-*.csv"):
    for linha in csv.DictReader(open(arq)):
        lat.setdefault(linha["fluxo"].split("/")[-1], []).append(float(linha["latencia_ms"]))
def p(v, q):
    return v[min(len(v) - 1, max(0, int(len(v) * q + 0.999999) - 1))]
print(f"{'fluxo':8} {'eventos':>8} {'p50':>8} {'p95':>8} {'p99':>8} {'p99,9':>8} {'máx.':>8}  (ms)")
for f in sorted(lat):
    v = sorted(lat[f])
    print(f"{f:8} {len(v):8d} {p(v, .5):8.2f} {p(v, .95):8.2f} {p(v, .99):8.2f} {p(v, .999):8.2f} {v[-1]:8.2f}")
PY
} | tee "$DIR/resumo-plateia.txt"
info "registros em $DIR"
