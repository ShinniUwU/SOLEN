#!/usr/bin/env bash
# shellcheck shell=bash
# Built-in 5-row block font (no figlet needed).
#
#   solen_bigtext_width TEXT        -> prints the rendered width in columns
#   solen_bigtext TEXT [CHAR]       -> prints 5 rows; CHAR is the fill (default █)
#   solen_bigtext_slim TEXT         -> same letters squeezed into 3 rows of half-blocks
#
# Covers a-z, 0-9, '-', '.', '_' and space; anything else renders as a space.
# Letters are drawn uppercase.

# Each glyph is 5 rows joined with '|'; '#' marks a filled cell.
_solen_glyph() {
  case "$1" in
    a | A) echo ' ### |#   #|#####|#   #|#   #' ;;
    b | B) echo '#### |#   #|#### |#   #|#### ' ;;
    c | C) echo ' ####|#    |#    |#    | ####' ;;
    d | D) echo '#### |#   #|#   #|#   #|#### ' ;;
    e | E) echo '#####|#    |#### |#    |#####' ;;
    f | F) echo '#####|#    |#### |#    |#    ' ;;
    g | G) echo ' ####|#    |#  ##|#   #| ####' ;;
    h | H) echo '#   #|#   #|#####|#   #|#   #' ;;
    i | I) echo '###| # | # | # |###' ;;
    j | J) echo '  ###|   # |   # |#  # | ##  ' ;;
    k | K) echo '#   #|#  # |###  |#  # |#   #' ;;
    l | L) echo '#    |#    |#    |#    |#####' ;;
    m | M) echo '#   #|## ##|# # #|#   #|#   #' ;;
    n | N) echo '#   #|##  #|# # #|#  ##|#   #' ;;
    o | O) echo ' ### |#   #|#   #|#   #| ### ' ;;
    p | P) echo '#### |#   #|#### |#    |#    ' ;;
    q | Q) echo ' ### |#   #|# # #|#  # | ## #' ;;
    r | R) echo '#### |#   #|#### |#  # |#   #' ;;
    s | S) echo ' ####|#    | ### |    #|#### ' ;;
    t | T) echo '#####|  #  |  #  |  #  |  #  ' ;;
    u | U) echo '#   #|#   #|#   #|#   #| ### ' ;;
    v | V) echo '#   #|#   #|#   #| # # |  #  ' ;;
    w | W) echo '#   #|#   #|# # #|## ##|#   #' ;;
    x | X) echo '#   #| # # |  #  | # # |#   #' ;;
    y | Y) echo '#   #| # # |  #  |  #  |  #  ' ;;
    z | Z) echo '#####|   # |  #  | #   |#####' ;;
    0) echo ' ### |#  ##|# # #|##  #| ### ' ;;
    1) echo ' # |## | # | # |###' ;;
    2) echo ' ### |#   #|  ## | #   |#####' ;;
    3) echo '#### |    #| ### |    #|#### ' ;;
    4) echo '#   #|#   #|#####|    #|    #' ;;
    5) echo '#####|#    |#### |    #|#### ' ;;
    6) echo ' ### |#    |#### |#   #| ### ' ;;
    7) echo '#####|    #|   # |  #  |  #  ' ;;
    8) echo ' ### |#   #| ### |#   #| ### ' ;;
    9) echo ' ### |#   #| ####|    #| ### ' ;;
    -) echo '   |   |###|   |   ' ;;
    .) echo ' | | | |#' ;;
    _) echo '     |     |     |     |#####' ;;
    *) echo '   |   |   |   |   ' ;;
  esac
}

solen_bigtext_width() {
  local text="$1" i g w=0
  for ((i = 0; i < ${#text}; i++)); do
    g="$(_solen_glyph "${text:i:1}")"
    g="${g%%|*}"
    w=$((w + ${#g} + 1))
  done
  ((w > 0)) && w=$((w - 1))
  echo "$w"
}

solen_bigtext() {
  local text="$1" fill="${2:-█}" i r g row
  local -a rows=("" "" "" "" "")
  local -a parts
  for ((i = 0; i < ${#text}; i++)); do
    g="$(_solen_glyph "${text:i:1}")"
    IFS='|' read -r -a parts <<< "$g"
    for r in 0 1 2 3 4; do
      ((i > 0)) && rows[r]+=" "
      rows[r]+="${parts[r]}"
    done
  done
  for r in 0 1 2 3 4; do
    row="${rows[r]//#/$fill}"
    # drop trailing spaces so narrow terminals don't wrap on blanks
    printf '%s\n' "${row%"${row##*[! ]}"}"
  done
}

solen_bigtext_slim() {
  local -a rows
  local r c out a b
  mapfile -t rows < <(solen_bigtext "$1" "#")
  rows[5]=""
  for r in 0 2 4; do
    out=""
    for ((c = 0; c < ${#rows[r]} || c < ${#rows[r + 1]}; c++)); do
      a="${rows[r]:c:1}"
      b="${rows[r + 1]:c:1}"
      if [[ "$a" == "#" && "$b" == "#" ]]; then
        out+="█"
      elif [[ "$a" == "#" ]]; then
        out+="▀"
      elif [[ "$b" == "#" ]]; then
        out+="▄"
      else
        out+=" "
      fi
    done
    printf '%s\n' "${out%"${out##*[! ]}"}"
  done
}
