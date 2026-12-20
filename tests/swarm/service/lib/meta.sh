# Functions for the service's CGI scripts. httpd does not run this file as a CGI script: it is
# outside cgi-bin.

# query_param NAME: print the value of NAME in the query string, if it is made only of letters,
# digits, '.', '_' and '-'.
query_param() {
  echo "$QUERY_STRING" | tr '&' '\n' | sed -n "s/^$1=\([A-Za-z0-9._-]*\)$/\1/p" | head -n 1
}

# meta: print, as key=value fields, the task that answers and what it knows of the daemon:
# - hostname, task, node: the container's hostname, and the swarm task and node that it runs as;
# - node_ingress_ip, dird_running, node_is_lb: the node's ingress address, whether the daemon
#   runs on the node, and whether the daemon's --ingress-gateway-ips includes the node's ingress
#   address. They come from the file /run/dird-test/node, which the harness writes on each node,
#   because the daemon runs on the node, outside the container;
# - dird_lbs: the gateway of each table that a fwmark policy rule of the container selects, i.e.
#   the load balancers that the daemon's routes send replies to, read from the container's own
#   network namespace ('none' if there is no such rule).
meta() {
  f=/run/dird-test/node
  node_ingress_ip=$(sed -n 's/^node_ingress_ip=//p' "$f" 2>/dev/null)
  dird_running=$(sed -n 's/^dird_running=//p' "$f" 2>/dev/null)
  cmdline=$(sed -n 's/^dird_cmdline=//p' "$f" 2>/dev/null)
  lbs=
  # shellcheck disable=SC2086
  set -- $cmdline
  while [ $# -gt 0 ]; do
    case "$1" in
      --ingress-gateway-ips) lbs="$lbs ${2:-}"; [ $# -gt 1 ] && shift ;;
    esac
    shift
  done
  node_is_lb=0
  for ip in $(echo "$lbs" | tr ',' ' '); do
    [ -n "$node_ingress_ip" ] && [ "$ip" = "$node_ingress_ip" ] && node_is_lb=1
  done
  dird_lbs=
  for t in $(ip rule show | sed -n 's/.* fwmark [^ ]* lookup \([^ ]*\).*/\1/p'); do
    gw=$(ip route show table "$t" | sed -n 's/^default via \([^ ]*\).*/\1/p' | head -n 1)
    dird_lbs="$dird_lbs${dird_lbs:+,}${gw:-none}"
  done
  echo "hostname=$(hostname) task=${DIRD_TEST_TASK:-unknown} node=${DIRD_TEST_NODE:-unknown}" \
    "node_ingress_ip=${node_ingress_ip:-unknown} dird_running=${dird_running:-unknown}" \
    "node_is_lb=$node_is_lb dird_lbs=${dird_lbs:-none}"
}
