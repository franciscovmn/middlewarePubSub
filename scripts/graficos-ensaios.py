#!/usr/bin/env python3
"""Gera em docs/figuras os SVGs dos ensaios de falha em duas máquinas, de
escala da plateia, de latência e de justiça, a partir de docs/figuras/dados."""
import csv
import html
import math
from pathlib import Path

PASTA = Path(__file__).resolve().parent.parent / "docs" / "figuras"
AZUL, LARANJA, VERDE = "#257de0", "#f47230", "#00b894"
TINTA, TINTA2, GRADE, EIXO = "#191919", "#666666", "#e7e7e7", "#c2c2c2"


def ler(nome):
    with open(PASTA / "dados" / nome, newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f))


def texto(x, y, s, tam=13, cor=TINTA2, ancora="start", peso="normal"):
    return (f'<text x="{x:.1f}" y="{y:.1f}" font-size="{tam}" fill="{cor}" '
            f'text-anchor="{ancora}" font-weight="{peso}">{html.escape(str(s))}</text>')


def linha(x1, y1, x2, y2, cor=GRADE, extra=""):
    return f'<line x1="{x1:.1f}" y1="{y1:.1f}" x2="{x2:.1f}" y2="{y2:.1f}" stroke="{cor}" {extra}/>'


def barra_v(x, y, larg, base, cor):
    """Barra vertical com os cantos de cima arredondados."""
    r = min(4, larg / 2, max(base - y, 0))
    return (f'<path d="M{x:.1f},{base:.1f} V{y + r:.1f} Q{x:.1f},{y:.1f} {x + r:.1f},{y:.1f} '
            f'H{x + larg - r:.1f} Q{x + larg:.1f},{y:.1f} {x + larg:.1f},{y + r:.1f} V{base:.1f} Z" fill="{cor}"/>')


def legenda(x, y, itens):
    partes = []
    for nome, cor in itens:
        partes.append(f'<rect x="{x}" y="{y - 10}" width="12" height="12" rx="2" fill="{cor}"/>')
        partes.append(texto(x + 18, y, nome))
        x += 36 + 7.2 * len(nome)
    return partes


def salvar(nome, larg, alt, titulo, subtitulo, partes):
    corpo = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{larg}" height="{alt}" '
             f'viewBox="0 0 {larg} {alt}" font-family="Helvetica, Arial, sans-serif">',
             f'<rect width="{larg}" height="{alt}" fill="#ffffff"/>',
             texto(24, 30, titulo, 17, TINTA, peso="bold"),
             texto(24, 50, subtitulo, 12.5)] + partes + ["</svg>"]
    (PASTA / nome).write_text("\n".join(corpo) + "\n", encoding="utf-8")


def falhas():
    dados = ler("falhas.csv")
    x0, x1, topo, passo = 190, 700, 78, 30
    base = topo + passo * len(dados)
    escala = lambda v: x0 + (x1 - x0) * v / 6
    partes = []
    for v in range(0, 7):
        partes += [linha(escala(v), topo, escala(v), base), texto(escala(v), base + 18, f"{v} s", 12, ancora="middle")]
    partes.append(linha(escala(5), topo - 6, escala(5), base, TINTA2, 'stroke-dasharray="4 3"'))
    partes.append(texto(escala(5) - 6, topo - 8, "limite de silêncio: 5 s", 11.5, ancora="end"))
    for i, d in enumerate(dados):
        y, v = topo + i * passo + 6, float(d["lacuna_s"])
        partes.append(texto(x0 - 10, y + 13, d["falha"], ancora="end", cor=TINTA))
        if v > 0:
            w = escala(v) - x0
            partes.append(f'<path d="M{x0},{y} H{x0 + w - 4:.1f} q4,0 4,4 v9 q0,4 -4,4 H{x0} Z" fill="{AZUL}"/>')
        rotulo = f"{v:.1f} s".replace(".", ",") if v else "sem lacuna"
        if 0 < escala(5) - escala(v) < 48:
            # fundo branco para a linha do limite não riscar o número
            partes.append(f'<rect x="{escala(v) + 5:.1f}" y="{y + 1}" width="36" height="15" fill="#ffffff"/>')
        partes.append(texto(escala(v) + 8, y + 13, rotulo, 12, TINTA))
    partes.append(linha(x0, topo, x0, base, EIXO))
    salvar("falhas-duas-maquinas.svg", 760, base + 34, "Maior lacuna de eventos por tipo de falha",
           "Broker A num notebook Windows, B e clientes num Mac, mesma rede Wi-Fi", partes)


def barras(nome, titulo, subtitulo, grupos, series, maximo, passo_y, sufixo, eixo_x):
    """Barras agrupadas; grupos é uma lista de (rótulo, valores por série)."""
    larg, x0, x1, topo, base = 760, 56, 736, 100, 330
    escala = lambda v: base - (base - topo) * v / maximo
    partes = legenda(24, 76, [(s, c) for s, c in series])
    v = 0
    while v <= maximo:
        partes += [linha(x0, escala(v), x1, escala(v)), texto(x0 - 8, escala(v) + 4, f"{v}{sufixo}", 12, ancora="end")]
        v += passo_y
    vao = (x1 - x0) / len(grupos)
    larg_barra = 28
    for i, (rotulo, valores) in enumerate(grupos):
        centro = x0 + vao * (i + 0.5)
        inicio = centro - (len(series) * larg_barra + 2 * (len(series) - 1)) / 2
        for j, valor in enumerate(valores):
            x = inicio + j * (larg_barra + 2)
            if valor is None:
                partes.append(texto(x + larg_barra / 2, base - 6, "n/m", 10.5, ancora="middle"))
                continue
            if valor > 0:
                partes.append(barra_v(x, escala(valor), larg_barra, base, series[j][1]))
            partes.append(texto(x + larg_barra / 2, escala(valor) - 6,
                                f"{valor:.1f}".replace(".", ",").replace(",0", ""), 11.5, TINTA, "middle"))
        partes.append(texto(centro, base + 20, rotulo, 12.5, TINTA, "middle"))
    partes.append(linha(x0, base, x1, base, EIXO))
    partes.append(texto((x0 + x1) / 2, base + 42, eixo_x, 12, ancora="middle"))
    salvar(nome, larg, base + 58, titulo, subtitulo, partes)


def plateia():
    grupos = [(d["espectadores"], [float(d[k]) if d[k] else None for k in ("limite_320", "limite_acima_da_carga")])
              for d in ler("plateia.csv")]
    barras("plateia-perda.svg", "Perda de lances conforme a plateia cresce",
           "Percentual de lances perdidos, 106 eventos/s por espectador; n/m: não medido",
           grupos, [("limite de 320 datagramas/s (D87)", LARANJA), ("limite de 10.000 ou mais (D91)", AZUL)],
           100, 20, "%", "espectadores")


def justica():
    grupos = [(d["publicador"], [float(d["fila_unica"]), float(d["fila_por_origem"])]) for d in ler("justica.csv")]
    barras("justica-origem.svg", "Lances entregues por publicador ao espectador do broker A",
           "Eventos por segundo com o A saturado (limite de 150); publicadores leves pedem 10/s, o pesado 45/s",
           grupos, [("fila única do par (D90)", LARANJA), ("fila por origem (D93)", AZUL)],
           12, 2, "", "publicador")


def latencia():
    dados = ler("latencia-lances.csv")
    x0, x1, topo, base = 56, 640, 96, 340
    menor, maior = math.log10(0.1), math.log10(500)
    ex = lambda ms: x0 + (x1 - x0) * (math.log10(max(ms, 0.1)) - menor) / (maior - menor)
    ey = lambda p: base - (base - topo) * p / 100
    series = [("10 espectadores", "n10_ms", AZUL), ("100 espectadores", "n100_ms", LARANJA),
              ("200 espectadores", "n200_ms", VERDE)]
    partes = legenda(24, 74, [(n, c) for n, _, c in series])
    for p in (0, 25, 50, 75, 100):
        partes += [linha(x0, ey(p), x1, ey(p)), texto(x0 - 8, ey(p) + 4, f"{p}%", 12, ancora="end")]
    for ms, r in ((0.1, "0,1"), (1, "1"), (10, "10"), (100, "100"), (500, "500")):
        partes += [linha(ex(ms), topo, ex(ms), base), texto(ex(ms), base + 18, r + " ms", 12, ancora="middle")]
    for nome, chave, cor in series:
        pontos = " ".join(f"{ex(float(d[chave])):.1f},{ey(float(d['percentil'])):.1f}" for d in dados)
        partes.append(f'<polyline points="{pontos}" fill="none" stroke="{cor}" stroke-width="2" stroke-linejoin="round"/>')
        p99 = next(float(d[chave]) for d in dados if d["percentil"] == "99.0")
        partes.append(f'<circle cx="{ex(p99):.1f}" cy="{ey(99):.1f}" r="4.5" fill="{cor}" stroke="#ffffff" stroke-width="2"/>')
    for i, (nome, chave, cor) in enumerate(series):
        p99 = next(float(d[chave]) for d in dados if d["percentil"] == "99.0")
        y = 150 + i * 22
        partes.append(f'<circle cx="662" cy="{y - 4}" r="4.5" fill="{cor}"/>')
        partes.append(texto(674, y, f"p99 {p99:.1f} ms".replace(".", ",") if p99 < 100 else f"p99 {p99:.0f} ms", 12.5, TINTA))
    partes.append(texto((x0 + x1) / 2, base + 40, "latência do lance (escala logarítmica)", 12, ancora="middle"))
    salvar("latencia-lances.svg", 780, base + 56, "Distribuição da latência dos lances",
           "Fração dos lances entregues até cada latência; um núcleo por broker, interface local", partes)


if __name__ == "__main__":
    falhas()
    plateia()
    latencia()
    justica()
