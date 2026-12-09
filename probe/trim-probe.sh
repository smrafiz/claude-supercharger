#!/usr/bin/env bash
# Throwaway probe (KNOWN-ISSUES #10): why did the anchored regex trim tear a multibyte char on Windows Git Bash?
# Prints facts only; never fails. Bytes are built with printf -v, never as literals.
set +e
hex()  { printf '%s' "$1" | od -An -tx1 | tr -s ' \n' '  '; }
old()  { local v="$1"; v="${v%"${v##*[![:space:]]}"}"; R=$v; }
anch() { local v="$1" rx='[^[:space:]][[:space:]]*$'; if [[ $v =~ $rx ]]; then v="${v:0:${#v}-${#BASH_REMATCH[0]}+1}"; fi; R=$v; }
# Trailing [[:space:]] run removed, result in _SC_RT. Doubling, then bisection, over tail slices.
_sc_rtrim_into() {
  local _rt_v="$1" _rt_n=${#1} _rt_lo=0 _rt_hi=0 _rt_k=1 _rt_m
  case "$_rt_v" in *[[:space:]]) ;; *) _SC_RT=$_rt_v; return 0 ;; esac
  while :; do
    if [ "$_rt_k" -gt "$_rt_n" ]; then _rt_hi=$((_rt_n + 1)); break; fi
    case "${_rt_v:_rt_n-_rt_k}" in *[![:space:]]*) _rt_hi=$_rt_k; break ;; esac
    _rt_lo=$_rt_k; _rt_k=$((_rt_k * 2))
  done
  while [ $((_rt_hi - _rt_lo)) -gt 1 ]; do
    _rt_m=$(( (_rt_lo + _rt_hi) / 2 ))
    case "${_rt_v:_rt_n-_rt_m}" in *[![:space:]]*) _rt_hi=$_rt_m ;; *) _rt_lo=$_rt_m ;; esac
  done
  _SC_RT=${_rt_v:0:_rt_n-_rt_lo}
  return 0
}
newt() { _sc_rtrim_into "$1"; R=$_SC_RT; }
facts() {
  local v a b r1 r2 g1 g2 f o an n s rx='[^[:space:]][[:space:]]*$'
  printf -v v 'x\302\240 '; printf -v a '\240'; printf -v b '\302\240'
  echo "-- ctx: $1 | LC_ALL=${LC_ALL-unset} LANG=${LANG-unset}"
  echo "   len(x NBSP sp)=${#v}   (4=byte units, 3=char units)"
  if [[ $v =~ $rx ]]; then echo "   anchored match=[$(hex "${BASH_REMATCH[0]}")] len=${#BASH_REMATCH[0]}"; else echo "   anchored: no match"; fi
  echo "   slice v:0:2=[$(hex "${v:0:2}")] v:1:1=[$(hex "${v:1:1}")] last=[$(hex "${v:${#v}-1}")]"
  if [[ $a =~ ^[[:space:]]$ ]]; then r1=yes; else r1=no; fi
  case "$a" in [[:space:]]) g1=yes ;; *) g1=no ;; esac
  if [[ $b =~ ^[[:space:]]$ ]]; then r2=yes; else r2=no; fi
  case "$b" in [[:space:]]) g2=yes ;; *) g2=no ;; esac
  echo "   byte A0: regex-space=$r1 glob-space=$g1 | NBSP: regex-space=$r2 glob-space=$g2"
  for f in 'x\302\240 ' '\303\251 ' 'x\342\200\203 ' 'x\343\200\200 ' 'x\302\205 ' 'x\377  ' \
           '\377x\302\240 ' '\377x\343\200\200 ' 'x\240 ' 'x\r\n' 'x \t\v\f' '' '   '; do
    printf -v v "$f"; old "$v"; o=$R; anch "$v"; an=$R; newt "$v"; n=$R
    if [ "$o" = "$n" ]; then s=same; else s=DIFF; fi
    echo "   row '$f': old=[$(hex "$o")] anchored=[$(hex "$an")] new=[$(hex "$n")] $s"
  done
}
echo "== BASH_VERSION=$BASH_VERSION BASH=$BASH uname=$(uname -srm) OSTYPE=$OSTYPE"
locale 2>&1 | sed 's/^/   locale: /'
echo "   utf8 locales: $(locale -a 2>/dev/null | grep -iE 'utf-?8' | head -6 | tr '\n' ' ')"
facts inherited
cfn() { local LC_ALL=C; facts 'local LC_ALL=C in a function'; }; cfn
for L in C POSIX C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do ( export LC_ALL=$L; facts "export LC_ALL=$L" ); done
mk() { local s="$1"; while [ ${#s} -lt "$2" ]; do s=$s$s; done; S=${s:0:$2}; }
TIMEFORMAT='%3U+%3S'
for L in C C.UTF-8 en_US.UTF-8; do (
  export LC_ALL=$L
  for N in 8000 32000 64000; do
    mk ' ' $N; sp=$S; printf -v t '\t'; mk "$t" $N; tb=$S; mk ' a' $N; alt=$S
    t1=$( { time newt "cat$sp"; } 2>&1 ); t2=$( { time newt "cat$tb"; } 2>&1 )
    t3=$( { time newt "cat${sp}x"; } 2>&1 ); t4=$( { time newt "$alt"; } 2>&1 ); t5=$( { time newt "$sp"; } 2>&1 )
    echo "TIME $L N=$N new: trail-sp=$t1 trail-tab=$t2 mid=$t3 alt=$t4 allsp=$t5"
  done
  mk ' ' 8000; t0=$( { time old "cat$S"; } 2>&1 ); echo "TIME $L N=8000 old trail-sp=$t0"
); done
exit 0
