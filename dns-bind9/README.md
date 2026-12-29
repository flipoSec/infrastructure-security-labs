# DNS server with BIND9: build, attack, harden

I built a DNS server, left one setting open on purpose, copied the whole zone from Kali, then closed it and checked the result in the logs.

![Before and after the fix](screenshots/00-before-after.png)

## Contents

- [Lab network](#lab-network)
- [Files](#files)
- [How to rebuild it](#how-to-rebuild-it)
- [Tests](#tests)
- [The problem: open zone transfer](#the-problem-open-zone-transfer)
- [The fix](#the-fix)
- [Detection in the logs](#detection-in-the-logs)
- [Recursion: from the root to google.com](#recursion-from-the-root-to-googlecom)
- [Cache](#cache)
- [Problems I solved](#problems-i-solved)

## Lab network

| Machine | Role | Address |
|---|---|---|
| Ubuntu Server 24.04, BIND 9.18 | DNS server | `192.168.50.129` (host-only), `192.168.60.128` (NAT) |
| Kali Linux | Client, then attacker | `192.168.50.128` (host-only) |

The server manages the zone `lab.local` and its reverse zone. For other names, it searches the internet for the lab machines.

## Files

| File | Where it goes | What it does |
|---|---|---|
| [named.conf.options](configs/named.conf.options) | `/etc/bind/` | Global settings and query log |
| [named.conf.local](configs/named.conf.local) | `/etc/bind/` | The two zones, hardened |
| [named.conf.local.vulnerable](configs/named.conf.local.vulnerable) | - | The first version, open on purpose |
| [db.lab.local](configs/zones/db.lab.local) | `/etc/bind/zones/` | Names to addresses |
| [db.192.168.50](configs/zones/db.192.168.50) | `/etc/bind/zones/` | Addresses to names |
| [60-nat.yaml](configs/60-nat.yaml) | `/etc/netplan/` | Second network card, for internet access |

## How to rebuild it

Run these commands on the server, from this folder. Change the addresses in the files if your network is different.

```bash
sudo apt update
sudo apt install -y bind9 bind9-utils bind9-dnsutils

sudo mkdir -p /etc/bind/zones /var/log/named
sudo chown bind:bind /var/log/named

sudo cp configs/named.conf.options configs/named.conf.local /etc/bind/
sudo cp configs/zones/db.* /etc/bind/zones/

# Check before starting
sudo named-checkconf
sudo named-checkzone lab.local /etc/bind/zones/db.lab.local
sudo named-checkzone 50.168.192.in-addr.arpa /etc/bind/zones/db.192.168.50

sudo systemctl restart named
```

If the server has a second network card for the internet (here `ens37`):

```bash
sudo cp configs/60-nat.yaml /etc/netplan/
sudo chmod 600 /etc/netplan/60-nat.yaml
sudo netplan apply
```

## Tests

From Kali:

```bash
dig @192.168.50.129 www.lab.local          # 192.168.50.129
dig @192.168.50.129 lab.local MX +short    # 10 mail.lab.local.
dig @192.168.50.129 -x 192.168.50.129 +short   # ns1.lab.local.
```

![Kali asks for www.lab.local](screenshots/01-client-query.png)

## The problem: open zone transfer

A zone transfer (AXFR) is a full copy of the zone. It exists for backup DNS servers. With `allow-transfer { any; };`, everybody can ask for this copy:

```bash
dig axfr lab.local @192.168.50.129
```

![dig receives the whole zone](screenshots/04-zone-transfer-dig.png)

One request gave all the names and addresses of the network. `dnsrecon` gives the same result ([screenshot](screenshots/05-zone-transfer-dnsrecon.png)).

In Wireshark, the filter `dns.qry.type == 252` shows the request and the answer:

![The transfer in Wireshark](screenshots/06-zone-transfer-wireshark.png)

## The fix

In both zones:

```
allow-transfer { none; };
```

If there is a backup server, write its address in place of `none`. My file after the change: [screenshot](screenshots/07-fix-allow-transfer-none.png).

> On BIND 9.18, deleting this line does not close the door: without it, the transfer is still open to everybody. Since BIND 9.20, the default is closed.

The same attack after the fix:

![The transfer is refused](screenshots/08-zone-transfer-refused.png)

## Detection in the logs

The query log shows who asked. The service log shows that the server refused:

```bash
sudo grep AXFR /var/log/named/query.log
sudo journalctl -u named | grep denied
```

![Refused transfers in the log](screenshots/09-log-denied.png)

An AXFR request from a machine that is not a backup DNS server is a good reason for an alert.

## Recursion: from the root to google.com

When Kali asks for `google.com`, my server does not know the answer ([the query](screenshots/11-recursion-query.png)). It must ask other servers, one after the other. I captured this on the NAT card:

```bash
sudo tcpdump -i ens37 -nn port 53 -w recursion.pcap
```

This Wireshark filter keeps only the three steps ([full capture](screenshots/12-recursion-wireshark.png)):

```
(dns.qry.name == "com" || dns.qry.name == "google.com") && dns.qry.type in {1, 2}
```

![The three steps together](screenshots/15-recursion-all-steps.png)

| Step | Packets | Who answers | What the answer says |
|---|---|---|---|
| 1. Root | 2, 4 | `192.5.5.241` (f.root-servers.net) | The names of the `.com` servers |
| 2. TLD (`.com`) | 38, 39 | `192.42.93.30` (g.gtld-servers.net) | The names of the Google DNS servers |
| 3. Authoritative | 40, 41 | `216.239.32.10` (ns1.google.com) | `google.com` is `192.178.25.110` |

Packets 2 and 4 are 12 seconds before the others: the server already had the list of the `.com` servers in its cache when it asked about `google.com`.

### Step 1: the root server

```
dns.qry.name == "com" && dns.qry.type == 2
```

![Question to the root server](screenshots/16-recursion-root.png)

The question is only `com`, not `google.com`. BIND does not send the full name to the root server (QNAME minimization).

### Step 2: the .com server

```
dns.qry.name == "google.com" && !(ip.addr == 216.239.32.0/20)
```

![Questions to the .com servers](screenshots/17-recursion-tld.png)

`216.239.32.0/20` is the network of the Google DNS servers, so this filter shows everything that did **not** go to Google. Packets 42 and 43 are the DNSSEC check: there is no DS record, so `google.com` is not signed.

### Step 3: the authoritative server

```
dns.qry.name == "google.com" && ip.addr == 216.239.32.0/20
```

![Answer of the Google DNS server](screenshots/18-recursion-authoritative.png)

## Cache

The second time, the answer comes from the cache: 408 ms, then 0 ms.

![Cache test](screenshots/13-cache-test.png)

## Problems I solved

| Problem | Cause | Fix |
|---|---|---|
| `unexpected end of input` at line 7 ([screenshot](screenshots/14-zone-file-error.png)) | A missing space between the two names of the SOA record, at line **2** | `ns1.lab.local. admin.lab.local. (` |
| Reverse lookup gives `NXDOMAIN` ([before](screenshots/02-reverse-lookup-before.png), [after](screenshots/03-reverse-lookup-after.png)) | The PTR record had `10`, but the server is `.129` | Correct the record, increase the serial, `rndc reload` |
| `Network is unreachable` for internet names | The server had only a host-only card | Add a NAT card ([60-nat.yaml](configs/60-nat.yaml)) |
