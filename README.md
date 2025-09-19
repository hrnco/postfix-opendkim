# SMTP + OpenDKIM in Docker

Minimal Docker setup of **Postfix (SMTP server)** with **OpenDKIM** support.  
The goal is to provide a lightweight and ready-to-use container for sending e-mails with full **DKIM, SPF and DMARC** support.

---

## Why this project exists

Running “boxed” all-in-one mailserver solutions that include everything in one package (e.g. Postfix/Exim + Dovecot + SpamAssassin + ClamAV and many other containers) is often **unnecessarily heavy on CPU, RAM and maintenance**.

In many projects this is overkill, because:
- IMAP/POP3 mailboxes are better handled by **cloud services** (Google Workspace, Outlook, Proton, …)
- most applications only need a **simple and reliable way to send transactional e-mails** (sign-ups, password resets, notifications)

➡️ This project was created exactly for that purpose: to provide a **small, efficient SMTP server** (Postfix + OpenDKIM) dedicated solely to sending mail from applications inside Docker.

---

## What this project is (and what it is not)

This setup provides a **fully functional SMTP server for sending e-mails** (MTA – Mail Transfer Agent).  
It accepts messages from your applications for outbound delivery and **sends them directly** to recipient mail servers (e.g. Gmail, Outlook, Yahoo). Messages are signed with DKIM and aligned with SPF/DMARC.

⚠️ However, it is **not a full mail server** in the sense of hosting user mailboxes.  
This server:
- does **not provide IMAP/POP3** access,
- does **not store incoming e-mails**,
- its sole purpose is to **send outgoing mail from your applications** within the Docker network.

---

## Features
- Postfix running in foreground
- OpenDKIM milter (TCP socket)
- Automatic DKIM key management
- **User-friendly DNS wizard**  
  (checks A, MX, SPF, DKIM, DMARC records until they are properly configured)
- Debug mode with extended logging
- Low CPU and RAM footprint
- Easy integration with `docker-compose`

---

## Recommended usage – Best practice

For maximum security and reliability:

- run Postfix + OpenDKIM in a **Docker network dedicated to a single project**
- use this SMTP server **only internally** (between your applications and the container)
- **do not expose port 25 publicly** – delivery happens directly from inside Docker

This ensures:
- safe e-mail sending from your applications,
- an isolated service not accessible from the outside,
- you avoid the overhead of maintaining “boxed” all-in-one mailserver stacks.

---

## Quick Start

### 1. create compose.yml
```bash
services:

services:

  postfix:
    image: hrnco/postfix
    container_name: postfix
    restart: unless-stopped
    ports:
      - "${BIND_IP:-127.0.0.1}:${HOST_PORT:-11125}:25"
    networks: [mailnet]
    env_file:
      - .env
    depends_on:
      opendkim:
        condition: service_healthy

  opendkim:
    image: hrnco/opendkim
    container_name: opendkim
    restart: unless-stopped
    networks: [mailnet]
    env_file:
      - .env
    volumes:
      - ./config/dkim/keys:/etc/opendkim/keys
      - ./config/dkim/keys:/keys-ro:ro
    expose:
      - "8891"

networks:
  mailnet:
    driver: bridge
```
### 2. create .env
```bash
PF_HOSTNAME=example.com
PF_ORIGIN=example.com
PF_HELO=example.com

# Optional for containers
#PF_DEBUG=0
#PF_MYNETWORKS="127.0.0.0/8 [::1]/128 172.16.0.0/12 10.0.0.0/8"
#PF_TLS_LEVEL=may
#DKIM_DEBUG=0
#DKIM_DIR=/etc/opendkim
#DKIM_KEYS_RO=/keys-ro
#DKIM_KEYS_RT=/run/opendkim/keys
#DKIM_PORT=8891
#DKIM_LISTEN_IP=0.0.0.0
#DKIM_USER=opendkim
#DKIM_GROUP=opendkim

# Optional for compose.yml
#BIND_IP=127.0.0.1
#HOST_PORT=11125

```
### 3. run containers
```bash
docker-compose up -d
```

### 4. generate certificate
```bash
docker compose exec opendkim generate_domainkey example.com [server public ip] 
```
#### Wizard starting
![Alt text](docs/images/generate_before.png)

#### Wizard after finish
![Alt text](docs/images/generate_after.png)

### 5. Restart opendkim server
```bash
docker compose restart opendkim 
```

### 6. Using the SMTP server
The SMTP server listens on port **11125**, which is not publicly exposed, but can be accessed locally or within the internal Docker network.  

Example of sending a test e-mail using `nc` (netcat):  

```bash
(
echo "HELO localhost"
echo "MAIL FROM:<test@example.com>"
echo "RCPT TO:<you@example.com>"
echo "DATA"
echo "Subject: Test mail"
echo
echo "This is a test message from the SMTP server."
echo "."
echo "QUIT"
) | nc localhost 11125
yaml
Copy code
```