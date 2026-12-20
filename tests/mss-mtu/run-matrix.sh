#!/bin/bash
# Runs lab.sh across DIRD versions, ingress MTUs and client MTUs, and checks the results.
# See https://github.com/newsnowlabs/docker-ingress-routing-daemon/issues/43
#
# Requires: root or --userns, iproute2, iptables, python3, git; run on a disposable host or VM.
#
# Usage: run-matrix.sh [--userns] [<pre-fix-ref> [<proposal-ref>]]
#
#   <pre-fix-ref>   - DIRD before any fix                     (default: v4.3.0 commit 41af82c)
#   <proposal-ref>  - DIRD with only the fix proposed in #43  (default: 49a90f9)
#   The working-tree script is tested as the full fix.

LAB_OPTS=()
if [[ ${1:-} == --userns ]]; then
  LAB_OPTS+=(--userns)
  shift
fi
HERE=$(dirname "$(realpath "$0")")
REPO=$(git -C "$HERE" rev-parse --show-toplevel)
BASE_REF="${1:-41af82c}"
PROPOSAL_REF="${2:-49a90f9}"

TMP=$(mktemp -d) || exit 1
trap 'rm -rf -- "$TMP"' EXIT
git -C "$REPO" show "$BASE_REF:docker-ingress-routing-daemon" > "$TMP/base" || exit 1
git -C "$REPO" show "$PROPOSAL_REF:docker-ingress-routing-daemon" > "$TMP/proposal" || exit 1
cp "$REPO/docker-ingress-routing-daemon" "$TMP/fixed" || exit 1

PASS=0 FAIL=0

# field <name> <line>: print the value of the field <name>=<value> in <line>.
field() {
  awk -v k="$1=" '{ for (i = 1; i <= NF; i++) if (index($i, k) == 1) { print substr($i, length(k) + 1); exit } }' <<< "$2"
}

# check <description> <version> <overlay-mtu> <client-mtu> <blackhole|-> <lbrule|-> <expected client_mss> <expected server_received> <expected reply> [<expected mark>]
#   <expected server_received> is the number of request bytes the server records that it received.
#   <expected reply> is "report" if the client receives the whole reply with the server's report,
#   or "none" if the client receives no byte of the reply. The two directions are checked
#   independently: the server records its count before it replies.
check() {
  local DESC="$1" V="$2" OMTU="$3" CMTU="$4" BH="$5" RULE="$6" EMSS="$7" ERECV="$8" EREPLY="$9" EMARK="${10:-}"
  [ "$BH" = "-" ] && BH=""
  [ "$RULE" = "-" ] && RULE=""
  local OUT
  if ! OUT=$(OVERLAY_MTU=$OMTU CLIENT_MTU=$CMTU LBRULE="$RULE" "$HERE/lab.sh" "${LAB_OPTS[@]}" "$TMP/$V" $BH 2>&1); then
    ((FAIL+=1))
    printf 'FAIL  %s\n%s\n' "$DESC" "$OUT"
    return
  fi
  local RES=$(echo "$OUT" | grep '^RESULT')
  local MSS=$(field client_mss "$RES")
  local SRECV=$(field server_received "$RES")
  local REPORT=$(field received "$RES")
  local REPLY=$(field reply "$RES")
  local MARK=$(field mark "$RES")
  local GOT_REPLY
  if [[ $REPORT != "?" && -n $REPORT ]]; then GOT_REPLY=report
  elif [[ $REPLY == 0 ]]; then GOT_REPLY=none
  else GOT_REPLY="partial($REPLY bytes)"; fi
  local OK=1
  [ "$MSS" = "$EMSS" ] || { echo "Expected client_mss $EMSS, got ${MSS:-nothing}"; OK=0; }
  [ "$SRECV" = "$ERECV" ] || { echo "Expected the server to receive $ERECV bytes, got ${SRECV:-nothing}"; OK=0; }
  [ "$GOT_REPLY" = "$EREPLY" ] || { echo "Expected reply: $EREPLY, got $GOT_REPLY"; OK=0; }
  [ -n "$EMARK" ] && [ "$MARK" != "$EMARK" ] && { echo "Expected mark $EMARK, got ${MARK:-nothing}"; OK=0; }
  if [[ -n ${EXPECTED_ROUTE_MTU:-} ]] && ! grep -Eq "^default .* mtu (lock )?$EXPECTED_ROUTE_MTU( |$)" <<< "$OUT"; then
    echo "Expected MTU $EXPECTED_ROUTE_MTU on the policy route"
    OK=0
  fi
  if [ $OK = 1 ]; then ((PASS+=1)); echo "PASS  $DESC"; else ((FAIL+=1)); echo "FAIL  $DESC"; fi
  printf "      version=%-8s ingress_mtu=%-4s client_mtu=%-4s %-9s => %s\n" $V $OMTU $CMTU "${BH:-pmtud-ok}" "${RES#RESULT }"
  echo "$OUT" | grep -E 'Capping' | sed 's/^/      /'
}

echo "### Issue #43 reproduction: unfixed DIRD advertises an MSS derived from the 1500-MTU default route"
check "unfixed, working PMTUD: oversized segments recovered via ICMP"         base 1450 1500 -         - 1448 3000 report
check "unfixed, PMTUD black hole: client->server data stalls"                  base 1450 1500 blackhole - 1448 0 report

echo "### Load-balancer TCPMSS rules on the unfixed DIRD"
check "clamping only incoming SYNs does not help client->server"               base 1450 1500 blackhole "-t mangle -A PREROUTING -i l0 -p tcp --dport 80 --syn -j TCPMSS --set-mss 1360" 1448 0 report
check "clamping outgoing SYN-ACKs (by service source port) works around it"    base 1450 1500 blackhole "-A FORWARD -p tcp -m multiport --sports 80 -m tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1410" 1398 3000 report

echo "### Fix as proposed in #43 (tcp_fwmark_accept + SYN MARK)"
check "proposal, 1450 ingress: MSS derived from ingress route"                 proposal 1450 1500 blackhole - 1398 3000 report 2
check "proposal, 1550 ingress, jumbo client: advertised MSS 1498 exceeds the client path, server->client reply stalls" proposal 1550 9000 blackhole - 1498 3000 none

echo "### Full fix (proposal + policy route MTU cap)"
for O in 1450 1500 1550 8950; do
  for C in 1500 9000; do
    case $O in 1450) E=1398;; *) E=1448;; esac
    check "fixed, ingress $O, client $C, PMTUD black hole"                   fixed $O $C blackhole - $E 3000 report 2
  done
done

echo "### Handshake and route metric regressions"
FORCE_SYNCOOKIES=1 check "accepted socket inherits mark with SYN cookies" fixed 1450 1500 blackhole - 1398 3000 report 2
for metric in 1500 "lock 1500"; do
  DEFAULT_IF_MTU=9000 DEFAULT_ROUTE_MTU="$metric" EXPECTED_ROUTE_MTU=1500 \
    check "default route mtu $metric caps the jumbo policy route" fixed 8950 9000 blackhole - 1448 3000 report 2
done

echo
echo "Passed: $PASS  Failed: $FAIL"
[ $FAIL = 0 ]
