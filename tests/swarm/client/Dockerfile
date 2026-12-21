# The client: curl and, for UDP, socat, run in a container on the nodes' network or behind the
# router, so that the address the service sees for it is its own address on that network, and
# tcpdump, to read the MSS that the service's SYN-ACK advertises. The router runs the same image.

ARG BASE
FROM ${BASE}
RUN apk add --no-cache curl iproute2 socat iptables tcpdump
CMD ["sleep", "infinity"]
