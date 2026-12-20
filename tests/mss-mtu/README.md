# TCP MSS/MTU tests

Tests for the behaviour described in [#43](https://github.com/newsnowlabs/docker-ingress-routing-daemon/issues/43): the TCP MSS advertised by DIRD-configured service containers, and whether full-sized segments survive when PMTU discovery does not.

The Docker Swarm test requires root on a disposable host or VM. The namespace lab supports root and unprivileged Linux users.

## `lab.sh` / `run-matrix.sh`

`lab.sh` builds a four-namespace lab with no Docker dependency:

```
client  203.0.113.10                      MTU $CLIENT_MTU (default 1500)
   |
lb      203.0.113.1 | 10.0.0.2 (ingress)  ingress_sbox analogue: DNAT without SNAT, TOS 2 towards the ingress subnet
   |                                      lb's side of the client link: MTU 1500
srv     eth0 10.0.0.5  (ingress)          MTU $OVERLAY_MTU (default 1450)
        eth1 172.18.0.3 (default route)   MTU 1500 (docker_gwbridge analogue)
   |
gw      172.18.0.1
```

It extracts DIRD's own `log()` and `route_ingress()` functions from the script under test and runs them against the `srv` namespace (with `docker inspect` stubbed), so the container-side rules, sysctls and routes are exactly those DIRD would apply.

The client connects and records its `TCP_MAXSEG`. Linux derives this value from the MSS that the SYN-ACK advertises. The client then sends 3000 bytes and reads the server's 4000-byte reply, which reports the bytes received, the accepted socket's fwmark and its own `TCP_MAXSEG`. The server also records the bytes it received before it replies, so the lab reports the request direction even if the reply stalls. With `blackhole`, `lb` drops the ICMP 'fragmentation needed' messages that it generates. This simulates a PMTUD black hole.

`run-matrix.sh` runs `lab.sh` against three versions of DIRD: the pre-fix version, the fix as proposed in #43, and the working tree. It uses ingress MTUs of 1450, 1500, 1550 and 8950, and client MTUs of 1500 and 9000. For each case, it asserts these results:

- the client MSS;
- the bytes that the server records it received;
- whether the client receives the reply;
- the socket mark, where the case gives an expected mark.

Run the matrix:

```sh
sudo tests/mss-mtu/run-matrix.sh [<pre-fix-ref> [<proposal-ref>]]
```

On Linux hosts that permit unprivileged user and network namespaces, run either command without sudo:

```sh
tests/mss-mtu/lab.sh --userns ./docker-ingress-routing-daemon blackhole
tests/mss-mtu/run-matrix.sh --userns
```

One case forces a SYN-cookie handshake. The cases for the fix also check the accepted socket mark. For a jumbo default interface, it tests both an explicit MTU and a locked MTU on the default route, checking the installed policy route and data transfer.

A run as root and a run with `--userns` both require util-linux (`unshare` and `nsenter`), iproute2, iptables, ethtool and Python 3. `run-matrix.sh` also requires git. The lab holds each namespace open with a process and uses a private xtables lock. Each invocation creates its own topology without mounting anything under /run. In a sandbox, the command needs permission to create namespaces and configure networking inside them.

The lab has these limitations:

- It does not use IPVS or VXLAN.
- `lb` does the DNAT and the TOS marking in one namespace. Docker does them across the host and `ingress_sbox`.
- The jumbo-client cases model a silent drop at a 1500-byte hop. The client's veth link to `lb` drops each packet larger than 1500 bytes without an ICMP message. The lab turns off segmentation offload on the client's interface, because a veth link passes an offloaded packet of any size.

## `ingress-mtu.sh`

Requires a single-node swarm (`docker swarm init`) with the `busybox:1.36` image available. The script takes one or more `com.docker.network.driver.mtu` values. For each value, it recreates the `ingress` network and starts a test service. Then it reports the MTUs of the ingress interfaces in the service container, in `ingress_sbox` and in the ingress overlay namespace:

```sh
sudo RESTART_DOCKERD=1 tests/mss-mtu/ingress-mtu.sh default 1450 1500 1550 1600 9000
```

**Warning:** Run `ingress-mtu.sh` only on a swarm that serves no traffic. It removes and recreates the swarm's `ingress` network.
