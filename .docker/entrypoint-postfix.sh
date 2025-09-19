#!/bin/sh
set -eu

adduser -S -D -H postfix 2>/dev/null || true

# -------------------------
# Postfix – basic configuration
# -------------------------
postconf -e "myhostname = ${PF_HOSTNAME}"
postconf -e "myorigin = ${PF_ORIGIN}"
postconf -e "inet_interfaces = all"
postconf -e "inet_protocols = all"
postconf -e "mydestination = "
postconf -e "relayhost = "
postconf -e "mynetworks = ${PF_MYNETWORKS}"
postconf -e "smtpd_relay_restrictions = permit_mynetworks,reject_unauth_destination"
postconf -e "smtp_tls_security_level = ${PF_TLS_LEVEL}"
postconf -e "smtp_tls_loglevel = 1"
postconf -e "smtp_helo_name = ${PF_HELO}"

# DKIM milter → TCP to the second container (compose service "opendkim")
postconf -e "milter_default_action = accept"
postconf -e "milter_protocol = 6"
postconf -e "smtpd_milters = inet:opendkim:8891"
postconf -e "non_smtpd_milters = inet:opendkim:8891"

# -------------------------
# DEBUG MODE
# -------------------------
if [ "${PF_DEBUG}" = "1" ] || [ "${PF_DEBUG}" = "true" ] || [ "${PF_DEBUG}" = "yes" ]; then
  echo ">> DEBUG: enabling extensive logging & sanity checks"

  # 1) Syslog to docker stdout (visible in `docker logs`)
  if ! pgrep -x syslogd >/dev/null 2>&1; then
    if command -v busybox >/dev/null 2>&1; then
      busybox syslogd -n -O /dev/stdout &
      sleep 0.3
      echo ">> DEBUG: syslogd started → stdout"
    fi
  fi

  # 2) Verbose TLS/milter logs + useful timeouts
  postconf -e "smtp_tls_loglevel = 2"
  postconf -e "smtpd_tls_loglevel = 2"
  postconf -e "smtp_tls_note_starttls_offer = yes"
  postconf -e "milter_connect_timeout = 10s"
  postconf -e "milter_command_timeout = 30s"
  postconf -e "milter_content_timeout = 30s"

  # 3) Verbose mode for selected postfix services (master.cf overrides)
  postconf -Me "smtp/inet=smtp inet n       -       n       -       -       smtpd -v"
  postconf -Me "pickup/fifo=pickup fifo n   -       n       60      1       pickup -v"
  postconf -Me "cleanup/unix=cleanup unix n -       n       -       0       cleanup -v"
  postconf -Me "qmgr/fifo=qmgr fifo n       -       n       300     1       qmgr -v"
  postconf -Me "smtp/unix=smtp unix -       -       n       -       -       smtp -v"

  # 4) Quick environment summary (useful for debugging)
  echo ">> DEBUG: environment summary"
  echo "   HOSTNAME: $(hostname -f || hostname || echo n/a)"
  echo "   IPs: $(ip -o -4 addr show 2>/dev/null | awk '{print $4}' | paste -sd, - 2>/dev/null || echo n/a)"
  echo "   route: $(ip route show default 2>/dev/null | tr '\n' ' ' || echo n/a)"
  echo "   DNS: "; cat /etc/resolv.conf || true

  # 5) Check reachability of DKIM milter (compose service name)
  if command -v nc >/dev/null 2>&1; then
    if nc -z -w 2 opendkim 8891; then
      echo ">> DEBUG: opendkim:8891 reachable"
    else
      echo "!! DEBUG: opendkim:8891 NOT reachable (check network/service name)"
    fi
  fi

  # 6) Print important parts of configuration
  echo ">> DEBUG: postconf -n (milter + tls)"
  postconf -n | grep -E "^(myhostname|myorigin|smtp_helo_name|milter|smtpd_milters|non_smtpd_milters|smtp_tls|smtpd_tls)" || true
fi

# -------------------------
# START POSTFIX (foreground)
# -------------------------
exec /usr/sbin/postfix start-fg
