#!/usr/bin/env sh
set -e

# --------------------- Colors ---------------------
RESET="\e[0m"; BOLD="\e[1m"; GRAY="\e[90m"; GREEN="\e[32m"; YELLOW="\e[33m"
CYAN="\e[36m"; MAGENTA="\e[35m"; BLUE="\e[94m"; RED="\e[31m"

# --------------------- Args -----------------------
usage() {
  echo "Usage: $0 <domain> <ip> [--recreate-key] [--delay <sec>] [--resolver <ip>]"
  exit 1
}

DOMAIN="${1:?Usage: $0 <domain> <ip>}"
IP="${2:?Usage: $0 <domain> <ip>}"
shift 2

RECREATE_KEY="false"
DELAY=20
RESOLVER="1.1.1.1"

while [ $# -gt 0 ]; do
  case "$1" in
    --recreate-key) RECREATE_KEY="true" ;;
    --delay) shift; DELAY="${1:?--delay requires a value}" ;;
    --resolver) shift; RESOLVER="${1:?--resolver requires IP}" ;;
    *) echo -e "${RED}Unknown parameter: $1${RESET}"; usage ;;
  esac
  shift
done

RUF_MAIL="dmarc-reports@$DOMAIN"

# --------------------- Constants/dirs --------------
DKIM_DIR="/etc/opendkim"
KEYS_BASE="$DKIM_DIR/keys"
DOMAIN_DIR="$KEYS_BASE/$DOMAIN"

# --------------------- Utils ----------------------
fqdn() { printf "%s." "${1%.}"; }     # ensure single trailing dot

# --------------------- DKIM key -------------------
EXISTS="no"
if [ -f "$DOMAIN_DIR/default.txt" ]; then
  EXISTS="yes"
fi

if [ "$EXISTS" = "yes" ] && [ "$RECREATE_KEY" != "true" ]; then
  echo -e "${YELLOW}DKIM key already exists – using existing one.${RESET}"
else
  echo -e "${CYAN}Generating DKIM key... (recreate=${RECREATE_KEY})${RESET}"
  rm -rf "$DOMAIN_DIR"
  mkdir -p "$DOMAIN_DIR"
  opendkim-genkey -b 2048 -s default -d "$DOMAIN" -D "$DOMAIN_DIR"
  if id opendkim >/dev/null 2>&1; then
    chown -R opendkim:opendkim "$DOMAIN_DIR"
    chmod 640 "$DOMAIN_DIR"/default.private || true
  fi
fi

EXPECTED_DKIM_RAW="$(
  awk -F'"' '{for(i=2;i<NF;i+=2) printf "%s",$i} END{print ""}' "$DOMAIN_DIR/default.txt"
)"
EXPECTED_DKIM="$(printf '%s' "$EXPECTED_DKIM_RAW" | tr -d '\r\n\" ')"

# ------------------ DNS readers -------------------
get_a_actual() { dig +short A "$1" @"$RESOLVER" | tr -d '\r' | paste -sd ',' -; }
get_mx_actual() {
  dig +short MX "$1" @"$RESOLVER" \
    | awk '{printf "%s %s\n",$1,$2}' \
    | tr -d '\r'
}
get_txt_actual_norm() { dig +short TXT "$1" @"$RESOLVER" | tr -d '\r\n\" '; }
get_txt_actual_human() { dig +short TXT "$1" @"$RESOLVER" | tr -d '\r'; }

# ------------------ Printer -----------------------
print_compact() {
  local TYPE="$1" NAME="$2" EXPECTED="$3" ACTUAL="$4" OK="$5"
  local STATUS_COLOR="$RED" STATUS_WORD="waiting"
  [ "$OK" = "yes" ] && STATUS_COLOR="$GREEN" && STATUS_WORD="ok"

  echo -e "${BOLD}STATUS:${RESET} ${STATUS_COLOR}${STATUS_WORD}${RESET} - ${BOLD}ADD RECORD${RESET} ${MAGENTA}${TYPE}${RESET} ${BOLD}WITH NAME${RESET} \"${BLUE}$(fqdn "$NAME")${RESET}\""
  echo -e "${GREEN}EXPECTED VALUE:${RESET} ${EXPECTED:-<none>}"
  echo -e "${GREEN}ACTUAL VALUE:${RESET} ${ACTUAL:-<none>}"
  echo
}

# ----------------- Expected defs ------------------
EXPECTED_A_NAME="$DOMAIN"
EXPECTED_A_VALUE="$IP"

EXPECTED_MX_NAME="$DOMAIN"
EXPECTED_MX_VALUE="$(fqdn "$DOMAIN")"

EXPECTED_SPF_NAME="$DOMAIN"
EXPECTED_SPF_VALUE="v=spf1 ip4:$IP include:_spf.mx.cloudflare.net -all"

EXPECTED_DKIM_NAME="default._domainkey.$DOMAIN"
EXPECTED_DKIM_VALUE="$EXPECTED_DKIM_RAW"

EXPECTED_DMARC_NAME="_dmarc.$DOMAIN"
EXPECTED_DMARC_VALUE="v=DMARC1; p=quarantine; rua=mailto:$RUF_MAIL; ruf=mailto:$RUF_MAIL; fo=1"

# ----------------- Verify & refresh loop ----------
all_ok="no"
while [ "$all_ok" != "yes" ]; do
  ACTUAL_A="$(get_a_actual "$EXPECTED_A_NAME" 2>/dev/null || true)"
  ACTUAL_MX="$(get_mx_actual "$EXPECTED_MX_NAME" 2>/dev/null || true)"
  ACTUAL_SPF_NORM="$(get_txt_actual_norm "$EXPECTED_SPF_NAME" 2>/dev/null || true)"
  ACTUAL_DKIM_NORM="$(get_txt_actual_norm "$EXPECTED_DKIM_NAME" 2>/dev/null || true)"
  ACTUAL_DMARC_NORM="$(get_txt_actual_norm "$EXPECTED_DMARC_NAME" 2>/dev/null || true)"

  ACTUAL_SPF_HUMAN="$(get_txt_actual_human "$EXPECTED_SPF_NAME" 2>/dev/null || true)"
  ACTUAL_DKIM_HUMAN="$(get_txt_actual_human "$EXPECTED_DKIM_NAME" 2>/dev/null || true)"
  ACTUAL_DMARC_HUMAN="$(get_txt_actual_human "$EXPECTED_DMARC_NAME" 2>/dev/null || true)"

  EXP_SPF_NORM="$(printf '%s' "$EXPECTED_SPF_VALUE" | tr -d '\r\n\" ')"
  EXP_DKIM_NORM="$(printf '%s' "$EXPECTED_DKIM_VALUE" | tr -d '\r\n\" ')"
  EXP_DMARC_NORM="$(printf '%s' "$EXPECTED_DMARC_VALUE" | tr -d '\r\n\" ')"

  OK_A="no"; [ -n "$ACTUAL_A" ] && [ "$ACTUAL_A" = "$EXPECTED_A_VALUE" ] && OK_A="yes"

  OK_MX="no"
  if [ -n "$ACTUAL_MX" ]; then
    if echo "$ACTUAL_MX" | awk '{print $2}' | sed 's/\.$//' \
      | grep -qx "$(echo "$EXPECTED_MX_VALUE" | sed 's/\.$//')"; then
      OK_MX="yes"
    fi
  fi

  OK_SPF="no";   [ -n "$ACTUAL_SPF_NORM"   ] && [ "$ACTUAL_SPF_NORM"   = "$EXP_SPF_NORM"   ] && OK_SPF="yes"
  OK_DKIM="no";  [ -n "$ACTUAL_DKIM_NORM"  ] && [ "$ACTUAL_DKIM_NORM"  = "$EXP_DKIM_NORM"  ] && OK_DKIM="yes"
  OK_DMARC="no"; [ -n "$ACTUAL_DMARC_NORM" ] && [ "$ACTUAL_DMARC_NORM" = "$EXP_DMARC_NORM" ] && OK_DMARC="yes"

  clear 2>/dev/null || true
  echo -e "${BOLD}=== DNS SYNC (COMPACT) ===${RESET}\n"

  print_compact "A" "$EXPECTED_A_NAME" "$EXPECTED_A_VALUE" "$ACTUAL_A" "$OK_A"
  print_compact "MX" "$EXPECTED_MX_NAME" "$EXPECTED_MX_VALUE" "$ACTUAL_MX" "$OK_MX"
  print_compact "TXT (SPF)" "$EXPECTED_SPF_NAME" "$EXPECTED_SPF_VALUE" "$ACTUAL_SPF_HUMAN" "$OK_SPF"
  print_compact "TXT (DKIM)" "$EXPECTED_DKIM_NAME" "$EXPECTED_DKIM_VALUE" "$ACTUAL_DKIM_HUMAN" "$OK_DKIM"
  print_compact "TXT (DMARC)" "$EXPECTED_DMARC_NAME" "$EXPECTED_DMARC_VALUE" "$ACTUAL_DMARC_HUMAN" "$OK_DMARC"

  if [ "$OK_A$OK_MX$OK_SPF$OK_DKIM$OK_DMARC" = "yesyesyesyesyes" ]; then
    all_ok="yes"
    break
  fi

  s="$DELAY"
  while [ "$s" -gt 0 ]; do
    printf "\rRefresh in %s s (resolver %s)..." "$s" "$RESOLVER"
    sleep 1; s=$((s-1))
  done
  printf "\n"
done

echo
echo -e "${GREEN}✅ All DNS records are in sync.${RESET}"
echo -e "${GRAY}TIP: create an alias/forward for mailbox '${RUF_MAIL}' to the address where you want to receive DMARC reports.${RESET}"
