#!/usr/bin/env bash
# Converte figuras TikZ de docs/assets/fontes-tikz/ em SVG para a documentação.
#
# Uso: scripts/tikz_svg.sh <nome> [<nome> ...]     (ex.: scripts/tikz_svg.sh soc_v2 csr_file)
#
# Cada <nome>.tex é um tikzpicture (sem preâmbulo). O script o envolve num documento standalone com a fonte
# do artigo (mathptmx), compila com pdflatex e gera docs/assets/figuras/<nome>.svg com dvisvgm (texto em
# contornos, sem depender de fontes no navegador). Requer: pdflatex (TeX Live com tikz) e dvisvgm.
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
for N in "$@"; do
    FONTE="$RAIZ/docs/assets/fontes-tikz/$N.tex"
    [ -f "$FONTE" ] || { echo "não existe: $FONTE" >&2; exit 1; }
    cat > "$TMP/$N.tex" <<TEX
\documentclass[tikz,border=6pt]{standalone}
\usepackage[T1]{fontenc}
\usepackage[utf8]{inputenc}
\usepackage[portuguese]{babel}
\usepackage{mathptmx}
\usepackage{amsmath}
\usetikzlibrary{arrows.meta,positioning,calc,fit,backgrounds,decorations.pathreplacing,patterns,shapes.geometric}
% Paleta do tema da documentação (docs/stylesheets), para as figuras que usam as cores pelo nome
\definecolor{marinho}{HTML}{14213D}
\definecolor{azul}{HTML}{1F5FA8}
\definecolor{verde}{HTML}{2E8B57}
\definecolor{laranja}{HTML}{E07B1A}
\definecolor{laranjaesc}{HTML}{A8550D}
\definecolor{vermelho}{HTML}{C0392B}
\definecolor{corpo}{HTML}{3A4555}
\begin{document}
\input{$FONTE}
\end{document}
TEX
    if ! (cd "$TMP" && pdflatex -interaction=nonstopmode -halt-on-error "$N.tex" > "$N.log" 2>&1); then
        grep -A3 "^!" "$TMP/$N.log" >&2; exit 1
    fi
    dvisvgm --pdf --no-fonts --exact-bbox -o "$RAIZ/docs/assets/figuras/$N.svg" "$TMP/$N.pdf" > /dev/null 2>&1
    echo ">>> docs/assets/figuras/$N.svg"
done
