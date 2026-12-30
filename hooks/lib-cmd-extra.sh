#!/usr/bin/env bash
# Claude Supercharger — second reading of a command (add only)
# Helper: not a registered hook. Sourced by cmd-normalize.sh (sc_extra_into) only when a command holds something the released
# splitter can misread. It prints segments the released reading missed; the caller judges those in a
# separate pass, after its own verdict (sc_extra_pass). A second reading of the raw command, as the shell reads it: quotes,
# escapes, $( ), ${ }, (( )), [[ ]], arrays, comments, heredocs, case arms. One awk pass, linear;
# steps and output are capped at 8 x the input length, new segments at 300 (16 rm, 80 git).
#
# stdin: the length of the released segments, a newline, those segments, the raw command. stdout: `K` (read) or `C` (a cap was
# hit, so the reading is incomplete), then one missed segment per line.
#   - A line counts only when the shell reaches its end with every quote closed: bash refuses to run
#     an unclosed line, so quoted prose in one is never split.
#   - Heredoc bodies are data, except when a shell reads them (`E="a b" bash <<X`).
#   - Text run by trap, eval, sh -c, find -exec, backticks is read the same way, three levels deep.
# No quote character inside the program: \047 \042 \140 \134 (bash 3.2 quoting trap). No regex
# intervals and no length(array): mawk and busybox awk. Chunks of 256: substr() on the whole text
# is O(length) per call in BWK awk.
_SC_XS_AWK='function ch(i,  k) {
  if (i > n) return ""
  if (i < cb || i > ce) { k = int((i - 1) / 256); K = T[k]; cb = k * 256 + 1; ce = cb + 255 }
  return substr(K, i - cb + 1, 1)
}
function piece(a, b,  r, k, x, y) {
  if (b > n) b = n
  if (a < 1 || a > b) return ""
  for (k = int((a - 1) / 256); k * 256 < b; k++) {
    x = a - k * 256; if (x < 1) x = 1
    y = b - k * 256; if (y > 256) y = 256
    r = r substr(T[k], x, y - x + 1)
  }
  return r
}
# First position >= i of the one-character string q, 0 when there is none.
function find(i, q,  k, x, p) {
  if (i > n) return 0
  k = int((i - 1) / 256); x = i - k * 256
  for (; k * 256 < n; k++) {
    steps += 4
    p = index(substr(T[k], x), q); if (p) return k * 256 + x + p - 1
    x = 1
  }
  return 0
}
function newcmd() {
  st[sp] = 0; ws[sp] = 0; cs[sp] = "0"; cw[sp] = ""; sk[sp] = 0; as[sp] = 0; eq[sp] = 0; cb1[sp] = 0; ex[sp] = 0; tm[sp] = 0; cp[sp] = 0; na1[sp] = 0; gr[sp] = 0; br[sp] = 0
  no[sp] = ++cno
}
function push(t) {
  ty[++sp] = t; dep[sp] = 0
  if (t == "T") { cd[sp] = 0; pt[sp] = 0; gd[sp] = 0; pid[sp] = ++npid; newcmd() }
}
function indq() { return ty[sp] == "D" || (ty[sp] == "V" && vd[sp]) }
# A `$` at i: returns the next position to read.
function dollar(i,  d, w, q) {
  d = ch(i + 1)
  if (d == "(") {
    if (ch(i + 2) == "(" && !((i + 1) in na)) { push("M"); mp[sp] = i + 1; cl[sp] = ")"; return i + 3 }
    push("T"); return i + 2
  }
  if (d == "[") { push("M"); mp[sp] = 0; cl[sp] = "]"; return i + 2 }
  if (d == "{") {
    q = indq(); push("V"); vd[sp] = q; w = piece(i + 2, i + 300)
    if (match(w, /^[!#]?([A-Za-z_][A-Za-z0-9_]*|[0-9]+|[@*#?$!-])(\[[^]]*\])?/)) w = RLENGTH; else w = 0
    # In "${x:-..}" a single quote is plain text; after % # / ^ , it quotes.
    vl[sp] = (q && index("%#/^,", ch(i + 2 + w)) == 0)
    return i + 2 + w
  }
  if (d == SQ && !indq()) {
    for (i += 2; i <= n; i++) {
      steps++; d = ch(i)
      if (d == BS) i++
      else if (d == SQ) return i + 1
    }
    bad = 1; return i
  }
  return (d == "$") ? i + 2 : i + 1
}
function unq(s,  r, i, c, q, m) {
  m = length(s); if (m > 4096) { cap = 1; return "" }
  steps += m
  for (i = 1; i <= m; i++) {
    c = substr(s, i, 1)
    if (q == SQ) { if (c == SQ) q = ""; else r = r c }
    else if (c == BS) {
      i++; c = substr(s, i, 1)
      if (c == "\n") continue
      r = r ((q == DQ && index("$\140\042\134", c) == 0) ? BS c : c)
    }
    else if (c == q) q = ""
    else if (q == "" && (c == SQ || c == DQ)) q = c
    else r = r c
  }
  return r
}
# Text that runs as a command of its own (trap, eval, -c, -exec, backticks, a heredoc fed to a shell).
function later(s) {
  if (s == "" || noq) return
  if (gen >= 3) { cap = 1; return }
  bytes += length(s); bq[++nb] = "Q" s
}
# The end trims below are loops over blocks of 256. A regex such as `X+$` or `X*Y` is tried from every start
# position by BWK awk: quadratic on a long run of X (30000 digits took 24 s).
# s without its trailing run of the characters that re (".*[^set]") does not end on.
function rcut(s, re,  l, t, u, a) {
  l = length(s)
  while (l > 0) {
    a = (l > 256) ? l - 255 : 1
    t = substr(s, a, l - a + 1); u = t; sub(re, "", u)
    l -= length(u)
    if (length(u) < length(t)) break
  }
  return substr(s, 1, l)
}
# R[1..m] joined with g, pairwise, so that many pieces are not copied once each.
function join(R, m, g,  h, j) {
  for (; m > 1; m = h) {
    h = 0
    for (j = 1; j <= m; j += 2) R[++h] = (j < m) ? R[j] g R[j + 1] : R[j]
  }
  return (m == 1) ? R[1] : ""
}
# `2>&1` and the like, with the digits and the one space before them.
function nodup(s,  P, m, j) {
  if (!gsub(/[<>]&[0-9-]+/, "\001", s)) return s
  m = split(s, P, "\001")
  for (j = 1; j < m; j++) { P[j] = rcut(P[j], ".*[^0-9]"); sub(/ $/, "", P[j]) }
  return join(P, m, "")
}
# CRs before a newline.
function nocr(s,  R, m, k, t, j, c, r, nl, l) {
  if (!index(s, "\r")) return s
  l = length(s); m = int((l + 255) / 256); nl = 0
  for (k = m; k >= 1; k--) {
    t = substr(s, (k - 1) * 256 + 1, 256); r = ""
    for (j = length(t); j >= 1; j--) {
      c = substr(t, j, 1)
      if (c == "\r" && nl) continue
      nl = (c == "\n"); r = c r
    }
    R[k] = r
  }
  return join(R, m, "")
}
function key(s,  t) {
  sub(/\n.*/, "", s); gsub(/[ \t\r]+/, " ", s)
  if (s ~ /[<>]/) {
    s = nodup(s); gsub(/ ?&>>? ?[^ ]+/, "", s)
    t = rcut(s, ".*[^<>]"); if (t != s) { s = rcut(t, ".*[^0-9]"); sub(/ $/, "", s) }
  }
  sub(/^ /, "", s); sub(/ $/, "", s)
  return s
}
# A group ends: a heredoc after it is read by the commands inside it.
function gclose() { if (gd[sp] > 0) gr[sp] = gs[sp, gd[sp]--] }
function bname(w) {
  gsub(/["\047\\]/, "", w); sub(/^.*\//, "", w)
  return w
}
# The word that ends at e. Finds where the command word starts, past NAME=value, keywords and wrappers.
function endword(e,  a, w, f, b) {
  a = ws[sp]; if (!a) return
  ws[sp] = 0; f = cs[sp]
  if (as[sp]) { as[sp] = 0; eq[sp] = 0; if (sk[sp]) { sk[sp] = 0; return } if (f == "0" || f == "W") { st[sp] = 0; return } }
  eq[sp] = 0
  if (f == "x") return
  w = piece(a, (e - a > 200) ? a + 200 : e)
  if (sk[sp] && f != "w") { sk[sp] = 0; return }
  if (f == "f1") { cs[sp] = "f2"; return }
  if (f == "f2") { if (w == "do" || w == "{") { cs[sp] = "0"; st[sp] = 0 } else cs[sp] = "x"; return }
  if (f == "c1") { cs[sp] = "c2"; return }
  if (f == "c2") { if (w == "in") { cd[sp]++; pt[sp] = 1 } cs[sp] = "x"; return }
  if (f == "fn") { cs[sp] = "0"; st[sp] = 0; return }
  if (f == "0" || f == "W") {
    if (w ~ /^([0-9]*|[{][A-Za-z_][A-Za-z0-9_]*[}])[<>]/ || w ~ /^&>/) {
      # A here-string or heredoc before the command word: the shared stripper leaves those, so start after it.
      if (!st[sp] && w !~ /<</ && w !~ /^[{]/) st[sp] = a
      if (w ~ /^([0-9&]*|[{][A-Za-z_][A-Za-z0-9_]*[}])[<>]+[|&]?$/) sk[sp] = 1
      return
    }
  }
  if (f == "0") {
    if (tm[sp] && w == "-p") { st[sp] = 0; return }
    if (w ~ /^(if|then|elif|else|do|while|until|time|!|[{]|[}]|fi|done|coproc)$/) {
      st[sp] = 0
      if (w == "time") tm[sp] = 1
      else if (w == "coproc") cp[sp] = 1
      else if (w ~ /^(if|while|until|[{])$/) gs[sp, ++gd[sp]] = no[sp]
      else if (w ~ /^([}]|fi|done)$/) gclose()
      return
    }
    if (w == "for" || w == "select") { cs[sp] = "f1"; gs[sp, ++gd[sp]] = no[sp]; return }
    if (w == "case") { cs[sp] = "c1"; return }
    if (w == "function") { cs[sp] = "fn"; return }
    if (w == "esac") { if (cd[sp] > 0) cd[sp]--; cs[sp] = "x"; return }
    if (w == "[[") { cs[sp] = "x"; push("K"); re[sp] = 0; return }
  }
  if (f == "W") {
    if (w ~ /^-/) {
      if (wn[sp] == "env" && w ~ /^(-S|--split-string)/) { cs[sp] = "x"; return }
      if (index(OPTS, " " wn[sp] ":" w " ")) sk[sp] = 1
      return
    }
    if (w ~ /^[0-9.][0-9smhdx.+-]*$/ && wn[sp] ~ /^(timeout|nice|ionice|chrt|taskset)$/) return
    st[sp] = 0; f = "0"
  }
  if (f == "0") {
    b = bname(w)
    if (e - a <= 200 && index(WRAP, " " b " ")) { cs[sp] = "W"; wn[sp] = b; if (!st[sp]) st[sp] = a; return }
    cs[sp] = "w"; if (!st[sp]) st[sp] = a
    cw[sp] = b; ca[sp] = a; cz[sp] = e; ar[sp] = 0
    if (b ~ /^(bash|sh|zsh|dash|ksh|ash)$/) shp[pid[sp]] = no[sp]
    return
  }
  # An argument.
  b = cw[sp]
  if (cp[sp] && w == "{") { newcmd(); gs[sp, ++gd[sp]] = no[sp]; return }
  if (w !~ /^[-+]/) na1[sp]++
  if ((b == "source" || b == ".") && w == "/dev/stdin") shp[pid[sp]] = no[sp]
  if (b == "trap") { if (w !~ /^-/ && !ar[sp]) { ar[sp] = 1; later(unq(piece(a, e))) } }
  else if (b == "eval") { if (!ar[sp] && w != "--") ar[sp] = a }
  else if (b == "find") { if (w ~ /^-(exec|execdir|ok|okdir)$/) ex[sp] = e + 1; else if (ex[sp] && (w == "+" || w == "\134;" || w == "\047;\047" || w == "\042;\042")) { later(piece(ex[sp], a - 1)); ex[sp] = 0 } }
  else if (b ~ /^(bash|sh|zsh|dash|ksh|ash|su|runuser|flock)$/) {
    if (cb1[sp] == 1 && w ~ /^[-+]/) return
    if (b ~ /^(su|runuser|flock)$/ && !cb1[sp]) {
      if (w ~ /^-c["\047]/) { cb1[sp] = 2; later(unq(piece(a + 2, e))); return }
      if (w ~ /^--command=/) { cb1[sp] = 2; later(unq(piece(a + 10, e))); return }
    }
    if (cb1[sp] == 1) { cb1[sp] = 2; later(unq(piece(a, e))) }
    else if (!cb1[sp] && (w ~ /^-[A-Za-z]*c[A-Za-z]*$/ || w == "--command")) cb1[sp] = 1
  }
}
# The simple command that ends at e (l = end of the text the release splitter saw: with the comment).
function endcmd(e, l,  s, k, a) {
  endword(e)
  if (cs[sp] == "w" && st[sp]) {
    a = st[sp]
    if (cw[sp] ~ /^(bash|sh|zsh|dash|ksh|ash)$/ && !na1[sp] && !cb1[sp]) bare = no[sp]
    if (cw[sp] == "eval" && ar[sp]) later(unq(piece(ar[sp], e)))
    if (a == ca[sp] && cw[sp] ~ /^[A-Za-z0-9_.+-]+$/) s = cw[sp] piece(cz[sp] + 1, e); else s = piece(a, e)
    bytes += length(s)
    k = key(s)
    if (k != "" && !(k in seen) && !(l > e && (noq || piece(e + 1, l) !~ /[\047\042]/) && (key(piece(a, l)) in seen))) {
      gsub(/[\\]\n/, "", s); gsub(/[\n\r]/, " ", s); gsub(/  +/, " ", s); s = rcut(s, ".*[^ \t]")
      bq[++nb] = "S" s
    }
  }
  newcmd()
}
# A complete line of the shell: what was found on it counts.
function commit(  j, s, k) {
  for (j = 1; j <= nb; j++) {
    s = substr(bq[j], 2)
    if (substr(bq[j], 1, 1) == "Q") { if (s in inq) continue; inq[s] = 1; if (nq < 200) { q[++nq] = s; qg[nq] = gen + 1 } else cap = 1; continue }
    k = key(s); if (k in seen) continue
    seen[k] = 1
    # The rules fork for each rm (~60 ms CPU) and git (~12 ms) segment: 16 and 80 extra ones, not 300.
    if (nout < 300 && (s !~ /^rm[ \t]/ || ++nrm <= 16) && (s !~ /^git[ \t]/ || ++ngit <= 80)) out[++nout] = s; else cap = 1
  }
  nb = 0
}
function heredoc(i,  j, d, c, t) {
  j = i + 2; t = 0
  if (ch(j) == "-") { t = 1; j++ }
  while (ch(j) == " " || ch(j) == "\t") j++
  for (; j <= n; j++) {
    steps++; c = ch(j)
    if (index(" \t\n;&|<>()", c)) break
    if (c == SQ || c == DQ) { for (j++; j <= n && ch(j) != c; j++) { steps++; d = d ch(j) } }
    else if (c == BS) { j++; d = d ch(j) }
    else if (c != "$" || (ch(j + 1) != SQ && ch(j + 1) != DQ)) d = d c
  }
  if (d == "") return j
  hd[++nh] = d; hl[nh] = length(d); ht[nh] = t; hn[nh] = no[sp]; hp[nh] = pid[sp]; hg[nh] = (cs[sp] == "w") ? 0 : gr[sp]
  return j
}
# i is the newline: skips the bodies, returns the position of the last newline read.
function bodies(i,  h, b, e, l) {
  for (h = 1; h <= nh; h++) {
    b = i + 1
    while (1) {
      if (i >= n) { e = n; break }
      e = find(i + 1, "\n"); if (!e) e = n + 1
      steps++
      if (e - i - 1 <= hl[h] + 64) {
        l = piece(i + 1, e - 1); if (ht[h]) sub(/^\t+/, "", l)
        if (l == hd[h]) { if (shp[hp[h]] >= hn[h] || (hg[h] && bare >= hg[h])) later(piece(b, i - 1)); i = e; break }
      }
      i = e
    }
    if (i >= n) break
  }
  nh = 0
  return i
}
function scan(  i, c, d, t, p, j) {
  n = length(txt); cb = 1; ce = 0; sp = 0; nb = 0; nh = 0; bad = 0
  for (i = 0; i * 256 < n; i++) T[i] = substr(txt, i * 256 + 1, 256)
  push("T"); i = 1
  while (i <= n) {
    if (++steps > lim || bytes > lim) { cap = 1; return }
    c = ch(i); t = ty[sp]
    if (t == "D") {
      if (c == BS) i += 2
      else if (c == DQ) { sp--; i++ }
      else if (c == "$") i = dollar(i)
      else if (c == BT) { push("B"); mp[sp] = i; i++ }
      else i++
      continue
    }
    if (t == "B") {
      if (c == BS) i += 2
      else { if (c == BT) { p = piece(mp[sp] + 1, i - 1); gsub(/[\\]\140/, BT, p); later(p); sp-- } i++ }
      continue
    }
    if (t == "T" && !ws[sp] && !index(" \t\n;|&()#", c)) { ws[sp] = i; if (!st[sp] && cs[sp] == "w") st[sp] = i }
    if (c == BS) { i += 2; continue }
    if (c == SQ) {
      if (t == "V" && vl[sp]) { i++; continue }
      i = find(i + 1, SQ); if (!i) return
      i++; continue
    }
    if (c == DQ) { push("D"); i++; continue }
    if (c == BT) { push("B"); mp[sp] = i; i++; continue }
    if (c == "$") { i = dollar(i); if (bad) return; continue }
    if (t == "V") { if (c == "}") sp--; i++; continue }
    if (t == "G") { if (c == "(") dep[sp]++; else if (c == ")" && --dep[sp] < 0) sp--; i++; continue }
    if (t == "M") {
      if (cl[sp] == "]") { if (c == "[") dep[sp]++; else if (c == "]" && --dep[sp] < 0) sp--; i++; continue }
      if (c == "(") dep[sp]++
      else if (c == ")" && --dep[sp] < 0) {
        # Not `))`: this was `( (cmd); cmd )`. Read it again as subshells.
        if (ch(i + 1) == ")") { sp--; i += 2; if (ty[sp] == "T" && cs[sp] == "f1") cs[sp] = "f2"; continue }
        i = mp[sp]; na[i] = 1; sp--; push("T"); i++; continue
      }
      i++; continue
    }
    d = (i == 1) ? " " : ch(i - 1)
    if (c == "#" && index(" \t\n;|&()", d) && !(t == "K" && re[sp])) {
      j = find(i, "\n"); if (!j) j = n + 1
      if (t == "T" && !pt[sp]) { endcmd(i - 1, j - 1); cs[sp] = "x" }
      i = j; continue
    }
    if (t == "A") { if (c == ")") sp--; i++; continue }
    if (t == "K") {
      if (c == "]" && ch(i + 1) == "]" && index(" \t\n", d)) { sp--; i += 2; continue }
      if (c == "=" && ch(i + 1) == "~") re[sp] = 1
      else if (c == "&" || c == "|") re[sp] = 0
      else if (c == "(" && (re[sp] || index("@?*+!", d))) push("G")
      i++; continue
    }
    # t == "T": a command line.
    if (c == " " || c == "\t") {
      if (pt[sp]) { if (ws[sp] && piece(ws[sp], ws[sp] + 4) ~ /^esac[ \t]/) { pt[sp] = 0; cd[sp]--; cs[sp] = "x" } ws[sp] = 0 }
      else endword(i - 1)
      i++; continue
    }
    if (pt[sp]) {
      if (c == ")") { if (ws[sp] && piece(ws[sp], i) == "esac)") { pt[sp] = 0; cd[sp]--; ws[sp] = 0; continue } pt[sp] = 0; newcmd() }
      else if (index("\n;&|", c)) {
        if (ws[sp] && piece(ws[sp], i - 1) == "esac") { pt[sp] = 0; cd[sp]--; newcmd(); continue }
        ws[sp] = 0; if (c == "\n" && nh) i = bodies(i)
      }
      i++; continue
    }
    if (c == "=" && !eq[sp]) {
      eq[sp] = i
      if (index("0W", cs[sp]) && !sk[sp] && piece(ws[sp], i) ~ /^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?[+]?=$/) as[sp] = 1
      i++; continue
    }
    if (c == "[" && ws[sp] && br[sp] != ws[sp] && cs[sp] ~ /^[0W]$/ && !eq[sp]) {
      # `A[0 + 1]=`: the index may hold spaces. Only the first `[` of a word can follow a bare name.
      br[sp] = ws[sp]
      if (piece(ws[sp], i - 1) ~ /^[A-Za-z_][A-Za-z0-9_]*$/) {
        j = index(piece(i, i + 199), "]"); if (j) j += i - 1
        if (j && (ch(j + 1) == "=" || (ch(j + 1) == "+" && ch(j + 2) == "="))) { i = j + 1; continue }
      }
    }
    if (c == "(") {
      if (d == "<" || d == ">") { push("T"); i++; continue }
      if (as[sp] && eq[sp] == i - 1) { push("A"); i++; continue }
      if (ws[sp]) {
        for (j = i + 1; ch(j) == " "; j++) steps++
        if (ch(j) == ")" && (cs[sp] == "0" || cs[sp] == "fn")) { newcmd(); i = j + 1; continue }
        push("G"); i++; continue
      }
      if (ch(i + 1) == "(" && !(i in na) && (cs[sp] == "0" || cs[sp] == "f1")) {
        if (cs[sp] == "0") cs[sp] = "x"
        push("M"); mp[sp] = i; cl[sp] = ")"; i += 2; continue
      }
      if (cs[sp] == "0" || (cp[sp] && cs[sp] == "w")) { cs[sp] = "x"; gs[sp, ++gd[sp]] = cno + 1; push("T") } else push("G")
      i++; continue
    }
    if (c == ")") { endcmd(i - 1, 0); if (sp > 1) { sp--; if (ty[sp] == "T" && cs[sp] == "x") gclose() } i++; continue }
    if (c == "\n") {
      endcmd(i - 1, 0); pid[sp] = ++npid
      if (nh) i = bodies(i)
      if (sp == 1) commit()
      i++; continue
    }
    if (c == "<" && ch(i + 1) == "<") {
      if (ch(i + 2) == "<") { if (!ws[sp]) ws[sp] = i; i += 3; continue }
      i = heredoc(i); continue
    }
    if (c == "&" && (d == ">" || d == "<" || ch(i + 1) == ">")) { if (!ws[sp]) ws[sp] = i; i++; continue }
    if (c == "|" && d == ">") { i++; continue }
    if (c == ";" || c == "&" || c == "|") {
      endcmd(i - 1, 0); d = ch(i + 1)
      if (c == ";" && cd[sp] > 0 && (d == ";" || d == "&")) { pt[sp] = 1; i += 2; if (ch(i) == "&") i++; pid[sp] = ++npid; continue }
      if (c != "|" || d == "|") pid[sp] = ++npid
      i += (d == c || (c == "|" && d == "&")) ? 2 : 1
      continue
    }
    i++
  }
  if (sp == 1) { endcmd(n, 0); commit() }
}
BEGIN {
  RS = "\001"; SQ = "\047"; DQ = "\042"; BT = "\140"; BS = "\134"
  WRAP = " sudo command builtin exec env doas nohup setsid nice ionice timeout stdbuf chrt taskset xargs busybox caffeinate xcrun arch chronic unbuffer proxychains proxychains4 "
  OPTS = " exec:-a sudo:-u sudo:-g sudo:-C sudo:-D sudo:-h sudo:-p sudo:-r sudo:-t sudo:-T sudo:-U sudo:--user sudo:--group sudo:--host sudo:--prompt sudo:--chdir sudo:--chroot sudo:--close-from sudo:--role sudo:--type sudo:--other-user sudo:--command-timeout env:-u env:--unset env:-C env:--chdir env:-P nice:-n ionice:-c ionice:-n ionice:-p timeout:-s timeout:--signal timeout:-k timeout:--kill-after stdbuf:-i stdbuf:-o stdbuf:-e chrt:-p taskset:-c taskset:-p xargs:-n xargs:-P xargs:-d xargs:-a xargs:-E xargs:-s xargs:-L xargs:-I xargs:--max-procs xargs:--max-args xargs:--delimiter xargs:--arg-file xargs:--max-chars caffeinate:-t caffeinate:-w xcrun:--sdk xcrun:--toolchain proxychains:-f proxychains4:-f "
}
{ rec[NR] = $0 }
END {
  all = join(rec, NR, " ")
  j = index(all, "\n"); m = substr(all, 1, j - 1) + 0
  src = substr(all, j + 1 + m); m = split(substr(all, j + 1, m), a, "\n")
  for (j = 1; j <= m; j++) seen[key(a[j])] = 1
  src = nocr(src)
  lim = 8 * length(src) + 8000
  txt = src; gen = 0; scan()
  for (qi = 1; qi <= nq && !cap; qi++) { txt = q[qi]; gen = qg[qi]; delete na; scan() }
  print (cap ? "C" : "K")
  for (j = 1; j <= nout; j++) print out[j]
}
'
