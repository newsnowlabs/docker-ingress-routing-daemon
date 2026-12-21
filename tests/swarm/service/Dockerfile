# The service the tests publish through the swarm's ingress: BusyBox httpd, with CGI scripts that
# report the task's metadata and the client address the container sees, count the bytes of an
# upload, and send a body of a requested size; and socat, which answers each UDP datagram with the
# same metadata (see /www/udp-reply). Alpine's BusyBox has no httpd applet: busybox-extras has it.
# iproute2 lets the scripts read the container's policy rules and routes.

ARG BASE
FROM ${BASE}
RUN apk add --no-cache busybox-extras iproute2 socat
COPY lib/ /www/lib/
COPY cgi-bin/ /www/cgi-bin/
COPY start udp-reply /www/
EXPOSE 80 5000/udp 5001/udp
CMD ["/www/start"]
