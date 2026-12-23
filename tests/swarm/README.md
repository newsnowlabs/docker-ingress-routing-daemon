# Swarm tests

`tests/swarm/run` tests `docker-ingress-routing-daemon` on a Docker swarm. Each node of the swarm is a VM that [RunCVM](https://github.com/newsnowlabs/runcvm) runs on the host. Each node has its own kernel, its own `iptables` and its own `dockerd`.

## Requirements

- KVM (`/dev/kvm`).
- Docker, with RunCVM installed. RunCVM registers the `runcvm` runtime.
- Network access to pull the images in `tests/swarm/versions` and to download the Docker static build that `tests/swarm/versions` pins. The tests download nothing after the images are built.

If the host has no KVM or no `runcvm` runtime, the run skips with exit status 77.

## Run the tests

Run the tests from a checkout:

```sh
tests/swarm/run
```

The run tests the daemon in the checkout. It copies the daemon into each node when the run starts.

Use options to select the nodes and the network. `tests/swarm/run --help` lists all the options. For example:

```sh
tests/swarm/run --distro debian:trixie-slim --nodes 3 --mtu 9000 --ingress-mtu 9000
```

### Load-balancer nodes and application nodes

By default, every node is a load-balancer node and runs a task of the service. Use `--lb-nodes <n>` to make only nodes 1 to `<n>` the load-balancer nodes. The daemon on every node then gets only the ingress addresses of those nodes. A node that runs a task of the service is an application node. Add `--no-app-on-lb` to make only the nodes that are not load-balancer nodes application nodes. For example:

```sh
tests/swarm/run --nodes 4 --lb-nodes 2 --no-app-on-lb
```

On a node that is not a load-balancer node, the daemon adds no `ingress_sbox` rules. Docker's ingress mesh on that node still serves requests, but the service sees the node's own ingress address, not the client's address. The run checks this behaviour.

### The daemon's options

By default, the run starts the daemon with `--install --preexisting --iptables-wait-seconds 5` and the load-balancer nodes' ingress addresses. These options of `tests/swarm/run` add or replace options on the daemon's command line:

- `--filter services` adds `--services http --tcp-ports 80 --udp-ports 5353`.
- `--filter ports` adds `--tcp-ports 80`.
- `--no-performance` adds `--no-performance`.
- `--indexed-ids` adds `--indexed-ids`.
- `--iptables-wait` replaces `--iptables-wait-seconds 5` with `--iptables-wait`.

With `--filter`, the run also creates a second service, `other`, published on TCP port 8080. The daemon's options do not name this service or its port. Through each node, the service `other` sees the node's own ingress address. With `--filter services`, the daemon does not configure the containers of `other`. With `--filter ports`, it configures them.

For example:

```sh
tests/swarm/run --nodes 4 --lb-nodes 2 --no-performance --indexed-ids
```

### Path MTU, SYN cookies and iptables

These options test how the daemon sets the MSS and the path MTU of the replies that a task sends:

- `--blackhole` drops the ICMP "fragmentation needed" messages that path MTU discovery needs. Some firewalls drop these messages.
- `--outside-mtu <n>` puts the client behind a router. The router's routes to the client and to the nodes have the MTU `<n>`. Use it with `--mtu 9000 --ingress-mtu 9000` to put a 1500-byte hop between a jumbo-frame client and the nodes.
- `--syncookies` sets `net.ipv4.tcp_syncookies=2` in each task. Each task then answers every connection with a SYN cookie.
- `--iptables legacy` selects the legacy `iptables` back end on each node, for `dockerd` and for the daemon. Use it only with a Debian or Ubuntu node image.

For example:

```sh
tests/swarm/run --mtu 9000 --ingress-mtu 9000 --outside-mtu 1500 --blackhole
```

With `--outside-mtu`, the client is a network namespace in the router container. The client is not on a Docker network of its own. Docker drops a packet that arrives from one bridge network for a container on another.

## What a run does

The run builds three images: the node image, the service image and the client image. It keeps each image, tagged with a hash of its inputs, for later runs. Then the run:

1. Starts a Docker network and the node VMs, and forms a swarm.
2. Creates a global service, `http`, published through the swarm's ingress. The service runs a task on each application node. With `--filter`, the run also creates the service `other`.
3. Starts a client container on the nodes' network. With `--outside-mtu`, the run starts the router and the client behind it.
4. Sends requests from the client through each node, without the daemon, to each published port (see "Published ports"). The service sees addresses in the ingress subnet. The requests reach every task.
5. Starts the daemon on each node with `--preexisting`, and checks the daemon's rules:
   - Only a load-balancer node has `ingress_sbox` rules. These rules match only the ports that the daemon's options name, or all traffic if the options name no ports.
   - The `ingress_sbox` IPVS sysctls are `conn_reuse_mode=0`, `expire_nodest_conn=1` and `expire_quiescent_template=1`. The daemon sets them, unless `--no-performance`. Docker can set the same values itself, so the run also reads the daemon's log for its sysctl step.
   - Each task's policy rules select one routing table for each load-balancer node. The table's number is the last byte of the node's ingress address. With `--indexed-ids`, the numbers are 1 to the number of load-balancer nodes.
   - If a task's ingress MTU is more than its default route MTU, each policy route of the task must have the default route MTU.
6. Sends requests through each node, to each published port. Through a load-balancer node, the service sees the client's own address on each port that the daemon's options cover. On a port that the daemon's options do not cover, and through a node that is not a load-balancer node, the service sees the node's own ingress address. The requests reach every task. Through each load-balancer node, the SYN-ACK must advertise an MSS that fits the path of the task's replies. This MSS is the lower of the task's ingress MTU and its default route MTU, less 40 bytes.
7. Recreates the service's tasks. The daemon configures each new task from its container start event.
8. Sends a large upload and a large download through each load-balancer node. The server's record and the client's record of each transfer have separate checks. With `--syncookies`, the run checks that each task accepted connections with SYN cookies.
9. Runs the daemon with `--uninstall` on each node. The service again sees addresses in the ingress subnet.

## Published ports

The run sends its requests to each of these published ports:

| Port | Service | The task's server |
|---|---|---|
| TCP 80 | `http` | BusyBox `httpd` |
| UDP 5353 | `http` | one `socat` for each IPv4 address of the container except loopback, bound to that address (target port 5000) |
| UDP 5354 | `http` | one `socat` bound to the wildcard address (target port 5001) |
| TCP 8080 | `other` | BusyBox `httpd` (target port 80), with `--filter` only |

A UDP server bound to the wildcard address does not choose the source address of its replies. The kernel chooses the source address from the route to the client. The daemon does not support such a server on a port that the daemon's options cover: see "UDP servers bound to the wildcard address" in the repository's `README.md`. Thus, through a load-balancer node, the run checks UDP 5354 only where the daemon's options do not cover it, and logs that it does not check it elsewhere. Add `--udp-wildcard` to check UDP 5354 through every load-balancer node.

The client sends each UDP request with `socat`, and waits 3 seconds for a reply. After three requests in a row fail, the run sends no more requests through that node to that port.

## Replies and transfers

Each reply from the service, on each port, gives the metadata of the task that answers, as `key=value` fields:

- `hostname`, `task` and `node`: the task container's hostname, and the swarm task and node.
- `remote_addr`: the client address that the task container sees.
- `node_ingress_ip`, `dird_running` and `node_is_lb`: the node's ingress address, whether the daemon runs on the node, and whether the daemon's `--ingress-gateway-ips` includes the node's ingress address. The harness writes these in the file `/run/dird-test/node` on each node, because the daemon runs outside the task container. The harness reads the daemon's command line from `/proc` each time it writes the file.
- `dird_lbs`: the load-balancer addresses that the daemon's policy routes in the task container send replies to. The task reads its own policy rules and routes when it replies.

For each reply, the run checks that this metadata agrees with the node's roles and the daemon's state.

The server records each upload and download under an ID from the request, in `/tmp/transfers/` in the task container. The run reads the server's record separately from the client's result. Thus a stalled reply does not hide whether the request arrived.

## Results

The run writes its results to the directory that `--results` gives:

- `run.log`: the log of the run, with the detail of each step.
- `checks.tsv`: each check, with `PASS` or `FAIL`.
- `params.tsv`: the parameters of the run, and each node's kernel and `iptables` version.
- `dump/`: if the run fails, the state of each node and of the client. The run collects this state before it removes anything.

The exit status is 0 if all checks pass, 1 if a check fails, 2 if the harness has an error, and 77 if the run skips.

## Versions and CI

`tests/swarm/versions` pins each component that the tests install: RunCVM, the Docker Engine on the host, the Docker static build in the nodes, and each image by digest. To use a newer version, change its line.

`tests/swarm/matrix` lists the runs that CI makes. CI runs each line in a job of its own. `.github/workflows/ci.yml` describes when CI runs.

To test the daemon of another branch, tag or commit, run the workflow by hand with the `daemon_ref` input. The run uses the tests of its own branch. For example, `daemon_ref` `main` shows which checks a change to the daemon makes pass. To test another daemon on a local host, give its file with `--daemon`:

```sh
git show main:docker-ingress-routing-daemon >/tmp/dird-main
tests/swarm/run --blackhole --daemon /tmp/dird-main
```
