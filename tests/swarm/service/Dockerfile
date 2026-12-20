# The service the tests publish through the swarm's ingress: BusyBox httpd, with CGI scripts that
# report the task's metadata and the client address the container sees, count the bytes of an
# upload, and send a body of a requested size. Alpine's BusyBox has no httpd applet:
# busybox-extras has it. iproute2 lets the scripts read the container's policy rules and routes.

ARG BASE
FROM ${BASE}
RUN apk add --no-cache busybox-extras iproute2
COPY lib/ /www/lib/
COPY cgi-bin/ /www/cgi-bin/
EXPOSE 80
CMD ["busybox-extras", "httpd", "-f", "-p", "80", "-h", "/www"]
