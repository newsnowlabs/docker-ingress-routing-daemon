# The client: curl, run in a container on the nodes' network, so that the address the service
# sees for it is its own address on that network.

ARG BASE
FROM ${BASE}
RUN apk add --no-cache curl iproute2 iptables
CMD ["sleep", "infinity"]
