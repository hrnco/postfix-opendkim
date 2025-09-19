#!/bin/sh
set -eu

mkdir -p /run/opendkim "$DKIM_DIR" "$DKIM_KEYS_RT"
chown "$DKIM_USER:$DKIM_GROUP" /run/opendkim || true
chmod 0755 /run/opendkim || true

# Create default TrustedHosts if missing
if [ ! -f "$DKIM_DIR/TrustedHosts" ]; then
  cat > "$DKIM_DIR/TrustedHosts" <<'EOF'
127.0.0.1
localhost
::1
# Docker networks
172.16.0.0/12
10.0.0.0/8
192.168.0.0/16
EOF
fi

# Always overwrite KeyTable/SigningTable (we generate them below)
: > "$DKIM_DIR/KeyTable"
: > "$DKIM_DIR/SigningTable"

# opendkim.conf (TCP socket)
cat > "$DKIM_DIR/opendkim.conf" <<EOF
Syslog                  Yes
SyslogSuccess           Yes
LogWhy                  Yes
UMask                   002
Mode                    sv
OversignHeaders         From
Canonicalization        relaxed/simple
MinimumKeyBits          1024
Selector                default
Socket                  inet:${DKIM_PORT}@${DKIM_LISTEN_IP}
UserID                  ${DKIM_USER}:${DKIM_GROUP}
KeyTable                ${DKIM_DIR}/KeyTable
SigningTable            ${DKIM_DIR}/SigningTable
ExternalIgnoreList      ${DKIM_DIR}/TrustedHosts
InternalHosts           ${DKIM_DIR}/TrustedHosts
MilterDebug             3
ResolverTracing         Yes
EOF

# Copy keys from read-only mount to runtime and normalize
if [ -d "$DKIM_KEYS_RO" ]; then
  echo ">> Copying DKIM keys from $DKIM_KEYS_RO to $DKIM_KEYS_RT"
  rm -rf "${DKIM_KEYS_RT:?}/"* 2>/dev/null || true
  cp -R "$DKIM_KEYS_RO/." "$DKIM_KEYS_RT/" 2>/dev/null || true
fi

# Remove a trailing dot in directory names if present
for d in "$DKIM_KEYS_RT"/*; do
  [ -d "$d" ] || continue
  base="$(basename -- "$d")"
  norm="${base%.}"
  [ "$base" = "$norm" ] || mv -f "$d" "$DKIM_KEYS_RT/$norm"
done

chown -R "$DKIM_USER:$DKIM_GROUP" "$DKIM_KEYS_RT" || true
find "$DKIM_KEYS_RT" -type d -exec chmod 0755 {} + || true
find "$DKIM_KEYS_RT" -type f -name '*.private' -exec chmod 600 {} + || true

# Generate KeyTable/SigningTable
choose_selector() {
  dom="$1"
  if [ -f "$DKIM_KEYS_RT/$dom/default.private" ]; then
    echo default; return 0
  fi
  first="$(ls -1 "$DKIM_KEYS_RT/$dom"/*.private 2>/dev/null | head -n1 || true)"
  [ -n "$first" ] && { basename "$first" .private; return 0; }
  return 1
}

found=0
for dom in $(ls -1 "$DKIM_KEYS_RT" 2>/dev/null | sort || true); do
  [ -d "$DKIM_KEYS_RT/$dom" ] || continue
  any=0
  for keyfile in "$DKIM_KEYS_RT/$dom/"*.private; do
    [ -f "$keyfile" ] || continue
    sel="$(basename "$keyfile" .private)"
    printf "%s._domainkey.%s %s:%s:%s\n" "$sel" "$dom" "$dom" "$sel" "$keyfile" >> "$DKIM_DIR/KeyTable"
    any=1
    found=$((found+1))
  done
  if [ "$any" -eq 1 ]; then
    sel="$(choose_selector "$dom" || true)"
    if [ -n "${sel:-}" ]; then
      printf "%s %s._domainkey.%s\n" "$dom" "$sel" "$dom" >> "$DKIM_DIR/SigningTable"
      echo ">> Added DKIM for domain: $dom (selector for signing: $sel)"
    fi
  fi
done

chown "$DKIM_USER:$DKIM_GROUP" "$DKIM_DIR/KeyTable" "$DKIM_DIR/SigningTable" || true
chmod 0640 "$DKIM_DIR/KeyTable" "$DKIM_DIR/SigningTable" || true

[ "$found" -gt 0 ] || echo "!! Warning: No *.private keys found in $DKIM_KEYS_RT"

# DEBUG mode: stream syslog to stdout + sanity checks
if [ "$DKIM_DEBUG" = "1" ] || [ "$DKIM_DEBUG" = "true" ]; then
  echo ">> DKIM_DEBUG=1: enabling verbose logging to stdout"
  # start syslog to stdout (if not already running)
  pgrep syslogd >/dev/null 2>&1 || (command -v busybox >/dev/null 2>&1 && busybox syslogd -n -O /dev/stdout &) || true

  echo ">> KeyTable:"     ; sed -n '1,200p' "$DKIM_DIR/KeyTable"     || true
  echo ">> SigningTable:" ; sed -n '1,200p' "$DKIM_DIR/SigningTable" || true
  echo ">> TrustedHosts:" ; sed -n '1,200p' "$DKIM_DIR/TrustedHosts" || true

  if command -v opendkim-testkey >/dev/null 2>&1; then
    echo ">> DNS checks for public keys (opendkim-testkey):"
    awk '{print $1}' "$DKIM_DIR/KeyTable" | while read -r keyname; do
      sel="${keyname%%._domainkey.*}"
      dom="${keyname#*._domainkey.}"
      echo "  - $sel._domainkey.$dom"
      opendkim-testkey -d "$dom" -s "$sel" -vvv 2>&1 || true
    done
  fi
fi

normalize_table() {
  f="$1"
  [ -f "$f" ] || return 0

  has_cr=0
  if LC_ALL=C grep -q $'\r' "$f"; then has_cr=1; fi

  tmp="$(mktemp)"
  # 1) drop CR at end of line (DOS -> Unix)
  # 2) trim trailing spaces/tabs
  # 3) remove trailing empty lines
  awk '{
    sub(/\r$/,"");
    sub(/[ \t]+$/,"");
    print
  }' "$f" > "$tmp"

  # Ensure exactly one trailing LF and no trailing blank lines
  awk '{
    lines[NR]=$0
  } END {
    n=NR
    while (n>0 && lines[n] ~ /^[[:space:]]*$/) n--
    for (i=1; i<=n; i++) print lines[i]
    print ""
  }' "$tmp" > "$f"

  rm -f "$tmp"

  if [ "$has_cr" -eq 1 ]; then
    echo ">> normalize_table: removed CR (CRLF -> LF) in ${f}"
  fi
}

normalize_table "${DKIM_DIR}/SigningTable"
normalize_table "${DKIM_DIR}/KeyTable"
normalize_table "${DKIM_DIR}/TrustedHosts"

echo ">> Starting OpenDKIM..."
exec opendkim -f -x "$DKIM_DIR/opendkim.conf" -l
