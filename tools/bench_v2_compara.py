#!/usr/bin/env python3
"""
Compara duas rodadas do bench_v2 com a CPU compilada de formas diferentes, nos mesmos gráficos:
por padrão, RV32I (multiplicação por software, __mulsi3, como no artigo) e RV32IM (instrução mul).

A NPU é a mesma nas duas rodadas; o que muda é a referência na CPU. Cada speedup é calculado contra a NPU da
própria rodada (os ciclos da NPU variam poucos por cento entre as rodadas, porque o código de controle da NPU,
que roda na CPU, sai compilado de outro jeito).

Uso:
    python3 tools/bench_v2_compara.py build/bench_v2_extensao_m/rv32i/bench_v2.csv \\
                                      build/bench_v2_extensao_m/rv32im/bench_v2.csv \\
                                      --out build/bench_v2_extensao_m

Figuras (PNG 400 dpi e PDF):
    figura_m_eficiencia  GEMM 4x4 no formato de figura_v2_eficiencia do artigo, com as duas CPUs em (b) e (c)
    figura_m_conv2d      idem para a Conv2D 3x3 (figura_v2_conv2d)
    figura_m_densa       idem para a densa, lote 1 (figura_v2_densa)
    figura_m_cpu         ciclos por MAC da CPU por tamanho e o efeito da esparsidade
    figura_m_camadas     camadas da CNN do MNIST: CPU RV32I, CPU RV32IM e NPU
"""

import argparse
import csv
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bench_v2 import PE_PEAK, _save, _sparse_at, _style, _sweep  # noqa: E402  (mesmo estilo do artigo)

# Paleta categórica de referência (posições 1-3, validadas juntas para daltonismo)
COR_I   = "#f47230"   # CPU RV32I (laranja)
COR_IM  = "#257de0"   # CPU RV32IM (azul)
COR_NPU = "#00b894"   # NPU (verde-água)
TEXTO   = "#191919"


def carrega(path):
    with open(path) as f:
        return list(csv.DictReader(f))


def chave(r):
    return (r["experimento"], r["camada"], r["mecanismos"], r["k"], r["n"], r["in_w"], r["esparsidade"])


def varredura(rows, exp, camada, xkey, esparsidade=0):
    pts = [r for r in rows if r["experimento"] == exp and r["camada"] == camada
           and float(r["esparsidade"]) == esparsidade and float(r["ciclos_cpu"] or 0)]
    return sorted(pts, key=lambda r: float(r[xkey]))


def fmt(v):
    """ 7477.4 -> '7.477', 532.7 -> '533', 3.9 -> '3,9' (milhar com ponto, decimal com vírgula). """
    if v >= 100:
        return f"{v:,.0f}".replace(",", ".")
    return f"{v:.1f}".replace(".", ",")


def rotulo_fim(ax, x, y, texto, cor, dy=0):
    ax.annotate(texto, xy=(x, y), xytext=(6, dy), textcoords="offset points", ha="left", va="center",
                fontsize=9.5, fontweight="bold", color=TEXTO,
                bbox=dict(boxstyle="round,pad=0.15", fc="white", ec=cor, lw=1.2))


# ============================================================================== Figuras no formato do artigo
def _fim(ax, x, y, texto, cor, dy=0):
    ax.annotate(texto, xy=(x, y), xytext=(-8, dy), textcoords="offset points", ha="right", va="center",
                fontsize=10, fontweight="bold", color=cor)


def triplet_m(path, ri, rm, nome_i, nome_im, exp, base, opt, xkey, xlabel, xlog2, titles,
              extra_ceiling=None, xticks=False, gain_pos=None, legenda_b=None):
    """ Mesmos três painéis de _triplet (bench_v2.py), com a CPU RV32IM ao lado da RV32I em (b) e (c).
    (a) e as barras da NPU em (c) vêm da rodada RV32I (as do artigo); cada speedup usa a NPU da própria rodada. """
    import numpy as np
    plt = _style()
    c_base, c_opt = "#ff9800", "#2ca02c"
    c_sp_opt = "#673ab7"
    x_b, tp_b, sp_b, _ = _sweep(ri, exp, base, xkey)
    x_o, tp_o, sp_o, _ = _sweep(ri, exp, opt, xkey)
    _, _, sp_bm, _ = _sweep(rm, exp, base, xkey)
    _, _, sp_om, _ = _sweep(rm, exp, opt, xkey)
    sparse_i = _sparse_at(ri, exp, base, opt, xkey, x_o[-1])
    sparse_m = _sparse_at(rm, exp, base, opt, xkey, x_o[-1])
    tick = x_o if xticks else None
    teto = float(PE_PEAK)
    emp_b, emp_o = tp_b.max(), tp_o.max()
    fig, (ax1, ax2, ax3) = plt.subplots(1, 3, figsize=(18, 5.5))

    # ------------------------------------------------------------- (a) Eficiência e muro da memória (igual ao artigo)
    ax1.axhline(y=teto, color="#d32f2f", linestyle="--", linewidth=2, label="Teto Sistólico (16 MACs/ciclo)")
    if extra_ceiling:
        ax1.axhline(y=extra_ceiling[0], color="#757575", linestyle=":", linewidth=1.8, label=extra_ceiling[1])
    ax1.axhline(y=emp_o, color=c_opt, linestyle="-.", linewidth=1.5, alpha=0.8, label=f"Teto Empírico Otimizado (~{emp_o:.2f})")
    ax1.axhline(y=emp_b, color=c_base, linestyle="-.", linewidth=1.5, alpha=0.8, label=f"Teto Empírico Base (~{emp_b:.2f})")
    ax1.fill_between(x_o, emp_o, teto, color="#ef9a9a", alpha=0.2, hatch="\\\\")
    ax1.fill_between(x_o, emp_b, emp_o, color="#a5d6a7", alpha=0.25)
    ax1.plot(x_b, tp_b, marker="s", markersize=6, linewidth=2, linestyle="--", color=c_base, label="NPU Base")
    ax1.plot(x_o, tp_o, marker="^", markersize=6, linewidth=2.5, color=c_opt, label="NPU Otimizada")
    xm = x_o[len(x_o) // 2 - 1]
    ax1.text(xm, (emp_o + teto) / 2, "Inanição Restante", color="#c62828", fontsize=10, fontweight="bold",
             ha="center", va="center", bbox=dict(boxstyle="round,pad=0.2", fc="white", ec="none", alpha=0.8))
    gx, gfrac = gain_pos if gain_pos else (xm, 0.5)
    ax1.text(gx, emp_b + (emp_o - emp_b) * gfrac, f"Ganho das Otimizações ({emp_o / emp_b:.1f}×)", color="#2e7d32",
             fontsize=10, fontweight="bold", ha="center", va="center",
             bbox=dict(boxstyle="round,pad=0.2", fc="white", ec="none", alpha=0.8))
    for ax in (ax1, ax2):
        if xlog2: ax.set_xscale("log", base=2)
        if tick is not None: ax.set_xticks(tick); ax.set_xticklabels([str(int(t)) for t in tick])
        ax.set_xlabel(xlabel)
    ax1.set_ylim(0, teto * 1.1)
    ax1.set_ylabel("Vazão Sustentada (MACs úteis/ciclo)")
    ax1.set_title(titles[0], pad=12, fontweight="bold")
    ax1.legend(loc="upper center", bbox_to_anchor=(0.5, -0.14), ncol=2, fontsize=8.5, frameon=False)

    # ------------------------------------------------------------- (b) Aceleração sobre as duas CPUs (escala log)
    series = ((x_o, sp_o, c_sp_opt, "-", "o", True, f"NPU Otimizada / CPU {nome_i}", 0),
              (x_b, sp_b, c_base, "--", "s", True, f"NPU Base / CPU {nome_i}", 0),
              (x_o, sp_om, c_sp_opt, ":", "o", False, f"NPU Otimizada / CPU {nome_im}", 0),
              (x_b, sp_bm, c_base, ":", "s", False, f"NPU Base / CPU {nome_im}", 0))
    for xs, ys, cor, ls, mk, cheio, nome, dy in series:
        ax2.plot(xs, ys, marker=mk, markersize=5 if cheio else 6, linewidth=1.8, linestyle=ls, color=cor, label=nome,
                 markerfacecolor=cor if cheio else "white", markeredgecolor=cor, markeredgewidth=1.4)
        _fim(ax2, xs[-1], ys[-1], f"{ys[-1]:,.0f}×".replace(",", "."), cor, 10)
    ax2.set_yscale("log")
    ax2.set_ylabel("Ganho Relativo ($Speedup$, escala log)")
    ax2.set_title(titles[1], pad=12, fontweight="bold")
    ax2.legend(**(legenda_b or {"loc": "upper left"}), fontsize=8.5)

    # ------------------------------------------------------------- (c) Impacto da esparsidade, com as duas CPUs
    labels = [f"CPU {nome_i}", f"CPU {nome_im}", "NPU Base", "NPU Otimizada"]
    dense = [sparse_i["cpu"][0], sparse_m["cpu"][0], sparse_i["base"][0], sparse_i["opt"][0]]
    spars = [sparse_i["cpu"][1], sparse_m["cpu"][1], sparse_i["base"][1], sparse_i["opt"][1]]
    x = np.arange(len(labels)); width = 0.36
    r1 = ax3.bar(x - width / 2, dense, width, label="Densa (0% Zeros)", color="#9eaebf", edgecolor="#2c3e50", linewidth=1.2, hatch="///")
    r2 = ax3.bar(x + width / 2, spars, width, label="Esparsa (80% Zeros)", color="#f5cba7", edgecolor="#e67e22", linewidth=1.2, hatch="\\\\\\")
    for rect in list(r1) + list(r2):
        h = rect.get_height()
        txt = (f"{h / 1e6:.1f} M" if h >= 1e6 else f"{h / 1e3:.0f} k" if h >= 1e4 else f"{int(h):,}").replace(",", ".")
        txt = txt.replace(".", ",") if ("M" in txt or "k" in txt) else txt
        ax3.annotate(txt, xy=(rect.get_x() + rect.get_width() / 2, h), xytext=(0, 4), textcoords="offset points",
                     ha="center", va="bottom", fontsize=8, fontweight="bold")
    ax3.set_yscale("log"); ax3.set_ylim(top=max(dense + spars) * 10)
    ax3.set_ylabel("Ciclos de Clock")
    ax3.set_title(f"{titles[2]} ({titles[3]})", pad=12, fontweight="bold")
    ax3.set_xticks(x); ax3.set_xticklabels(labels, fontsize=9.5)
    ax3.legend(loc="upper right", fontsize=9.5)

    fig.tight_layout(); fig.subplots_adjust(wspace=0.25)
    _save(fig, path)


def figs_artigo(ri, rm, nome_i, nome_im, out):
    xo = _sweep(ri, "E6", "GEMM 4x4 (otimizada)", "k")[0]
    triplet_m(os.path.join(out, "figura_m_eficiencia.png"), ri, rm, nome_i, nome_im, "E6",
              "GEMM 4x4 (original)", "GEMM 4x4 (otimizada)", "k", "Dimensão da Matriz ($K$)", True,
              ("(a) Eficiência da NPU e Muro da Memória", "(b) Aceleração Arquitetural", "(c) Impacto da Esparsidade",
               f"$K={int(xo[-1])}$"))
    xo = _sweep(ri, "E7", "Conv2D 3x3 (otimizada)", "in_w")[0]
    triplet_m(os.path.join(out, "figura_m_conv2d.png"), ri, rm, nome_i, nome_im, "E7",
              "Conv2D 3x3 (base)", "Conv2D 3x3 (otimizada)", "in_w", "Dimensão da Imagem ($N \\times N$)", False,
              ("(a) Conv2D 3×3: Eficiência da NPU", "(b) Conv2D 3×3: Aceleração", "(c) Conv2D: Esparsidade",
               f"${int(xo[-1])}\\times{int(xo[-1])}$"),
              xticks=True, gain_pos=(xo[len(xo) * 2 // 3], 0.3),
              legenda_b={"loc": "lower left", "bbox_to_anchor": (0.0, 0.08)})   # faixa livre entre 4× e 54×
    xo = _sweep(ri, "E7", "Densa lote 1 (otimizada)", "k")[0]
    triplet_m(os.path.join(out, "figura_m_densa.png"), ri, rm, nome_i, nome_im, "E7",
              "Densa lote 1 (base)", "Densa lote 1 (otimizada)", "k", "Entradas da Camada ($K$)", True,
              ("(a) Densa (lote 1): Eficiência da NPU", "(b) Densa (lote 1): Aceleração", "(c) Densa: Esparsidade",
               f"$K={int(xo[-1])}$"),
              extra_ceiling=(4.0, "Teto do Modo Normal (1 linha útil: 4 MACs/ciclo)"))


# ===================================================================================================== Figura 2
def fig_cpu(ri, rm, nome_i, nome_im, out):
    plt = _style()
    fig, (ax1, ax2, ax3) = plt.subplots(1, 3, figsize=(18, 5.2))

    # (a) Ciclos por MAC da CPU, GEMM 4x4 (E6)
    for rows, cor, nome, mk, dy in ((ri, COR_I, nome_i, "o", 0), (rm, COR_IM, nome_im, "s", 0)):
        pts = varredura(rows, "E6", "GEMM 4x4 (otimizada)", "k")
        xs = [float(p["k"]) for p in pts]
        cpm = [float(p["ciclos_cpu"]) / float(p["macs_uteis"]) for p in pts]
        ax1.plot(xs, cpm, marker=mk, markersize=6, linewidth=2, color=cor, label=f"CPU {nome}",
                 markeredgecolor="white", markeredgewidth=1)
        rotulo_fim(ax1, xs[-1], cpm[-1], f"{fmt(cpm[-1])}", cor, dy)
    ax1.set_xscale("log", base=2); ax1.set_yscale("log")
    xs = [float(p["k"]) for p in varredura(rm, "E6", "GEMM 4x4 (otimizada)", "k")]
    ax1.set_xticks(xs); ax1.set_xticklabels([str(int(x)) for x in xs], fontsize=9)
    ax1.set_xlim(right=xs[-1] * 1.9); ax1.set_ylim(20, 2000)
    ax1.set_xlabel("Dimensão da matriz ($K$)")
    ax1.set_ylabel("Ciclos da CPU por MAC")
    ax1.set_title("(a) Custo de um MAC na CPU (GEMM 4×4)", pad=12, fontweight="bold")
    ax1.legend(loc="upper right", fontsize=9.5)

    # (b, c) Ciclos x fração de ativações nulas (E4)
    for ax, camada, titulo in ((ax2, "densa 256->16 (lote 1)", "(b) Densa 256→16: esparsidade"),
                               (ax3, "conv 28x28/3x3/2", "(c) Conv 28×28: esparsidade")):
        def serie(rows, campo):
            pts = sorted([r for r in rows if r["experimento"] == "E4" and r["camada"] == camada],
                         key=lambda r: float(r["esparsidade"]))
            return [float(p["esparsidade"]) for p in pts], [float(p[campo]) for p in pts]
        for (xs, ys), cor, nome, mk, ls in ((serie(ri, "ciclos_cpu"), COR_I, f"CPU {nome_i}", "o", "-"),
                                            (serie(rm, "ciclos_cpu"), COR_IM, f"CPU {nome_im}", "s", "-"),
                                            (serie(rm, "ciclos_med"), COR_NPU, "NPU otimizada", "D", "-")):
            ax.plot(xs, ys, marker=mk, markersize=6, linewidth=2, linestyle=ls, color=cor, label=nome,
                    markeredgecolor="white", markeredgewidth=1)
            rotulo_fim(ax, xs[-1], ys[-1], f"{ys[-1] / 1e3:.0f} k".replace(".", ",") if ys[-1] >= 1e4
                       else f"{int(ys[-1]):,}".replace(",", "."), cor)
        ax.set_yscale("log"); ax.set_ylim(500, 1e7)
        ax.set_xticks([0, 50, 80, 95]); ax.set_xlim(-4, 112)
        ax.set_xlabel("Fração de ativações nulas (%)")
        ax.set_ylabel("Ciclos de clock")
        ax.set_title(titulo, pad=12, fontweight="bold")
        ax.legend(loc="center left", bbox_to_anchor=(0.0, 0.42), fontsize=9.5)   # faixa livre entre CPU e NPU

    fig.suptitle("CPU com e sem a extensão M: custo por MAC e dependência dos dados", fontweight="bold", y=1.02)
    fig.tight_layout()
    _save(fig, os.path.join(out, "figura_m_cpu.png"))


# ===================================================================================================== Figura 3
def fig_camadas(ri, rm, nome_i, nome_im, out):
    import numpy as np
    plt = _style()
    idx_i = {chave(r): r for r in ri}

    def melhor(rows, exp, camada):
        pts = [r for r in rows if r["experimento"] == exp and r["camada"] == camada and float(r["ciclos_cpu"] or 0)]
        return min(pts, key=lambda r: float(r["ciclos_med"]))

    casos = [("Conv 3×3, passo 2", "E3", "conv 28x28/3x3/2 (CNN)"),
             ("Densa 676→12", "E3", "densa 676->12 (CNN)"),
             ("CNN completa", "E5", "CNN conv 28x28/3x3/2 + densa 676->12")]
    lab, cpu_i, cpu_im, npu, sp_i, sp_im = [], [], [], [], [], []
    for nome, exp, camada in casos:
        m = melhor(rm, exp, camada)
        i = idx_i[chave(m)]                                          # mesma configuração na rodada RV32I
        lab.append(nome)
        cpu_i.append(float(i["ciclos_cpu"])); cpu_im.append(float(m["ciclos_cpu"])); npu.append(float(m["ciclos_med"]))
        sp_i.append(float(i["ciclos_cpu"]) / float(i["ciclos_med"]))
        sp_im.append(float(m["ciclos_cpu"]) / float(m["ciclos_med"]))

    fig, ax = plt.subplots(figsize=(10, 5.6))
    x = np.arange(len(casos)); w = 0.26
    grupos = ((cpu_i, f"CPU {nome_i}", COR_I, -w), (cpu_im, f"CPU {nome_im}", COR_IM, 0), (npu, "NPU otimizada", COR_NPU, w))
    for vals, nome, cor, dx in grupos:
        barras = ax.bar(x + dx, vals, w - 0.03, label=nome, color=cor, edgecolor="white", linewidth=1)
        for b in barras:
            h = b.get_height()
            txt = (f"{h / 1e6:.2f} M" if h >= 1e6 else f"{h / 1e3:.0f} k" if h >= 1e4 else f"{int(h):,}").replace(".", ",")
            ax.annotate(txt.replace(",", ".") if "k" not in txt and "M" not in txt else txt,
                        xy=(b.get_x() + b.get_width() / 2, h), xytext=(0, 3), textcoords="offset points",
                        ha="center", va="bottom", fontsize=8.5, color=TEXTO)
    for xi, a, b in zip(x, sp_i, sp_im):
        ax.text(xi, max(cpu_i) * 9, f"Speedup: {fmt(a)}× → {fmt(b)}×", ha="center", fontsize=10, fontweight="bold", color=TEXTO)
    ax.set_yscale("log"); ax.set_ylim(100, max(cpu_i) * 40)
    ax.set_xticks(x); ax.set_xticklabels(lab)
    ax.set_ylabel("Ciclos de clock")
    ax.set_title(f"CNN do MNIST na placa: CPU {nome_i}, CPU {nome_im} e NPU", pad=12, fontweight="bold")
    ax.legend(loc="upper center", bbox_to_anchor=(0.5, -0.08), ncol=3, fontsize=9.5, frameon=False)
    fig.tight_layout()
    _save(fig, os.path.join(out, "figura_m_camadas.png"))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv_i", help="CSV da rodada sem a extensão M (ISA=rv32i)")
    ap.add_argument("csv_im", help="CSV da rodada com a extensão M (ISA=rv32im)")
    ap.add_argument("--out", default=".", help="diretório das figuras")
    ap.add_argument("--nomes", default="RV32I,RV32IM", help="rótulos das duas rodadas")
    a = ap.parse_args()
    nome_i, nome_im = a.nomes.split(",")
    ri, rm = carrega(a.csv_i), carrega(a.csv_im)
    os.makedirs(a.out, exist_ok=True)
    figs_artigo(ri, rm, nome_i, nome_im, a.out)
    fig_cpu(ri, rm, nome_i, nome_im, a.out)
    fig_camadas(ri, rm, nome_i, nome_im, a.out)
    print(f"Figuras: {a.out}/figura_m_*.png")


if __name__ == "__main__":
    main()
