# NPM Nginx Proxy Manager

Name: npm
Description: nginx proxy manager

## logs

```sh
ssh -t srv-nas-pi "sudo docker container logs nginx-proxy --follow"
```

## config

- data is in `/pool0/storage/compose/npm/data`
- letsencrypt in `/pool0/storage/compose/npm/letsencrypt`

## Proxy Hosts

<img width="1297" height="702" alt="image" src="https://github.com/user-attachments/assets/3f33aa66-2e42-4a26-a8ae-317bf71d3e58" />


## Certificates

<img width="2624" height="980" alt="image" src="https://github.com/user-attachments/assets/80e97d06-a7ef-4486-99ce-6b0cbed739e1" />

### Internal certificates from step-ca

Hosts on the LAN (`npm.kingma`, `lyrion.kingma`, ...) use certificates issued by the local [step-ca](https://smallstep.com/docs/step-ca/) at `https://ca.kingma:9000`. NPM has no ACME client for a private CA, so these are **Custom Certificates**: issued with `step`, uploaded once, then renewed in place by a systemd service.

#### Issue (from a bootstrapped workstation)

The ACME provisioner needs port 80 and a name allowed by the CA policy, so the JWK provisioner `admin` is used instead (no challenge, password prompt):

```sh
step ca provisioner list    # note the JWK provisioner name
step ca certificate npm.kingma npm.crt npm.key \
  --provisioner admin \
  --not-after 2160h         # 90 days, capped by maxTLSCertDuration in ca.json
```

`npm.crt` contains leaf and intermediate. Verify with `step certificate inspect npm.crt --short`.

#### Add to NPM

1. SSL Certificates > Add SSL Certificate > Custom
2. Name `npm.kingma`, Certificate `npm.crt`, Certificate Key `npm.key`, Intermediate empty
3. Proxy Host for the admin UI: domain `npm.kingma`, scheme `http`, forward `192.168.111.11` port `81`, Websockets Support on
4. SSL tab: select the certificate, Force SSL

On the LAN NPM publishes the standard TLS port `443` (`192.168.111.11:443`, see `compose.yaml`), so the admin UI is reached at `https://npm.kingma`. Port 81 stays plain HTTP. The OMV web UI no longer uses 443, it moved to `8443`.

The DMZ side (`192.168.0.11`) is unchanged: the router forwards WAN 443 to `9443` and WAN 80 to `9080`, so these two ports stay non-standard there. There is no route between the two networks (see below).

The root CA must be in the client trust store (`/etc/step/root_ca.crt` on the server; for Arch/Fedora based clients copy it to the p11-kit anchors and run `sudo update-ca-trust`).

#### Renewal

NPM only auto-renews Let's Encrypt certificates, so custom ones are renewed by `step ca renew --daemon`. NPM keeps uploaded certificates as `data/custom_ssl/npm-<id>/fullchain.pem` and `privkey.pem` (`<id>` is the certificate ID in NPM). The daemon renews these files in place and reloads nginx in the container.

`npm-cert-renew@.service` is a template, the instance name is the NPM certificate ID. Find the ID by subject:

```sh
for d in /pool0/storage/compose/npm/data/custom_ssl/npm-*; do
  echo "$d: $(step certificate inspect $d/fullchain.pem --short | grep Subject)"
done
```

Install and enable one instance per certificate:

```sh
sudo install -m 0644 npm-cert-renew@.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now npm-cert-renew@<id>
journalctl -u 'npm-cert-renew@*' -n 20
```

Test once by hand (renews immediately and reloads nginx):

```sh
sudo /usr/local/bin/step ca renew --force \
  --ca-url https://ca.kingma:9000 --root /etc/step/root_ca.crt \
  --exec "/usr/bin/docker exec nginx-proxy nginx -s reload" \
  /pool0/storage/compose/npm/data/custom_ssl/npm-<id>/fullchain.pem \
  /pool0/storage/compose/npm/data/custom_ssl/npm-<id>/privkey.pem
```

Notes:

- Without `--renew-period` the daemon renews at about two thirds of the certificate lifetime (about day 60 of 90).
- `step ca renew` authenticates with the current certificate. If it has expired, issue a new one with `step ca certificate` (JWK provisioner) and upload it again.
- The files are overwritten behind NPM's back: the expiry date in the UI stays at the original date, and the `<id>` changes if the certificate is deleted and re-added in the UI.

### Add another host using the local CA

Example: a new service `<name>.kingma` that NPM proxies over TLS with a certificate from step-ca. Replace `<name>` and `<id>` throughout.

**Shortcut:** after the DNS entry (step 1), [`npm-step-proxy.sh`](npm-step-proxy.sh) does steps 2 to 4 in one run on srv-nas-pi: it issues the certificate, uploads it, creates the proxy host and enables `npm-cert-renew@<id>`. Needs `step`, `curl` and `jq`; run `./npm-step-proxy.sh -h` for all options.

```sh
./npm-step-proxy.sh -d <name>.kingma -H <backend-ip> -p <port>
```

**Access list:** NPM serves every proxy host on all its listeners, including the WAN forward (`192.168.0.11:9443`). A host without an access list is reachable from the internet by anyone who sends its `Host` header, even if DNS only knows the name in the LAN. The script therefore attaches the NPM access list `LAN only` to every host it creates (`-a <list>` for another one) and stops before creating anything if that list does not exist. `-a none` creates a public host on purpose. Create the list once under Access Lists: allow `192.168.111.0/26`, deny all, no authorization. When adding a host by hand (step 3), select it on the Access tab.

**Checking existing hosts:** hosts created by hand or before the script may have no access list. `npm-lan-only.sh` attaches the list to every proxy host whose names all end in `.kingma`. It is a dry run unless `-y` is given, saves the current hosts to a JSON file first, skips hosts that already have a list (`-f` replaces it) and never touches the public names. `-c` creates the list when it does not exist.

```bash
./npm-lan-only.sh -e <admin e-mail>        # shows what would change; asks for the password
./npm-lan-only.sh -e <admin e-mail> -y     # applies it
```

Test from outside the LAN (the WAN address from the router page) that the hosts now answer 403:

```bash
curl -sk -o /dev/null -w '%{http_code}\n' --resolve npm.kingma:443:<wan-ip> https://npm.kingma/
```

#### 1. DNS entry

The local nameserver is `net-ns` (`192.168.111.2`, dnsmasq, domain `kingma`, also the DHCP server for `192.168.111.0/26`). dnsmasq serves `/etc/hosts` on net-ns, but that file is generated: do not edit it. The local names live in `/etc/hosts.base`. All names that NPM proxies are listed there on the lines for srv-nas-pi, the host that runs NPM. Add the new name to one of them:

```sh
# /etc/hosts.base on net-ns
192.168.111.11 lyrion.kingma npm.kingma router.kingma ha.kingma monitor.kingma pi-nas.kingma <name>.kingma
```

Then, as user `j` on net-ns, rebuild `/etc/hosts`:

```sh
cd ~ && ./update-hosts
```

`update-hosts` copies `/etc/hosts.base`, appends the current [StevenBlack/hosts](https://github.com/StevenBlack/hosts) blocklist, moves the result to `/etc/hosts` and reloads dnsmasq (SIGHUP, which re-reads `/etc/hosts`). A direct edit of `/etc/hosts` works until the next run of `update-hosts`, then it is gone.

The blocklist is appended without the names that `/etc/hosts.base` defines itself, so an entry there overrides a block: `click.discord.com` is listed in `hosts.base` with its real addresses and would otherwise also resolve to `0.0.0.0`. To unblock a name, add it to `hosts.base` with its address (IP first, then the name) and run `update-hosts`.

A name must point only to `192.168.111.11`. If it is also on another line of `/etc/hosts.base`, or is the name of a DHCP reservation in `/etc/dnsmasq.hosts.conf` (MAC, name, IP), dnsmasq returns both addresses and clients may try the wrong one first. Remove or comment out the old entry. Example: `pi-nas` had a `.33` line in `hosts.base` and reservations for `.33` and `.44` from its time on the LAN.

Find all entries for a name before you change anything:

```sh
grep -n '<name>' /etc/hosts.base /etc/dnsmasq.hosts.conf
```

srv-nas-pi has two NICs in two networks with separate ISPs:

| Network | Range | srv-nas-pi | Used for |
|---------|-------|------------|----------|
| internal (home/LAN) | `192.168.111.0/26` | `192.168.111.11` | local clients, NPM admin |
| DMZ (office ISP) | `192.168.0.0/24` | `192.168.0.11` | public services, port forwards in the main README |

There is no route between the two networks, so local clients must resolve names to `192.168.111.11`, not `192.168.0.11`. The name points to NPM, not to the backend: NPM forwards to the real backend address in step 3.

Check from a client:

```sh
dig +short @192.168.111.2 <name>.kingma    # must print only 192.168.111.11
getent hosts <name>.kingma                 # same result through the client's resolver
```

#### 2. Certificate

On a workstation bootstrapped to the CA (`step ca bootstrap`), issue the certificate with the JWK provisioner `admin`:

```sh
step ca certificate <name>.kingma <name>.crt <name>.key \
  --provisioner admin \
  --not-after 2160h
step certificate inspect <name>.crt --short    # SAN and validity
```

Add `--san <other-name>` for further names. `<name>.crt` contains leaf and intermediate.

#### 3. NPM entry

1. SSL Certificates > Add SSL Certificate > Custom: name `<name>.kingma`, Certificate `<name>.crt`, Certificate Key `<name>.key`, Intermediate empty.
2. Proxy Hosts > Add: domain `<name>.kingma`, scheme and forward hostname/IP/port of the backend, Websockets Support if the app needs it.
3. SSL tab: select the new certificate, enable Force SSL and HTTP/2 (not for Netgear switches, see [below](#login-loop-on-netgear-switches-http2)).
4. Access tab: select `LAN only` unless the host is meant to be public (see above).

Delete the local copies of `<name>.key` after the upload, NPM holds the key now.

#### 4. Auto renew

Find the NPM certificate ID of the new certificate (the newest `npm-<id>` directory, confirmed by its subject):

```sh
for d in /pool0/storage/compose/npm/data/custom_ssl/npm-*; do
  echo "$d: $(sudo step certificate inspect $d/fullchain.pem --short | grep Subject)"
done
```

Enable one instance of the template unit (see [Renewal](#renewal)) for that ID:

```sh
sudo systemctl enable --now npm-cert-renew@<id>
systemctl status npm-cert-renew@<id>
```

The unit file is installed once, per-host work is only the `enable` line.

#### 5. Test

```sh
# name resolves to srv-nas-pi
getent hosts <name>.kingma

# TLS chain is trusted (root CA in the client trust store) and the backend answers
curl -I https://<name>.kingma

# certificate served by NPM: subject, issuer, dates
echo | openssl s_client -connect <name>.kingma:443 -servername <name>.kingma 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates

# renewal path: forces one renewal and reloads nginx
sudo /usr/local/bin/step ca renew --force \
  --ca-url https://ca.kingma:9000 --root /etc/step/root_ca.crt \
  --exec "/usr/bin/docker exec nginx-proxy nginx -s reload" \
  /pool0/storage/compose/npm/data/custom_ssl/npm-<id>/fullchain.pem \
  /pool0/storage/compose/npm/data/custom_ssl/npm-<id>/privkey.pem
```

After the forced renewal, "Valid from" in the `openssl s_client` output must show the current time. If `curl` reports a certificate problem, the root CA is missing in the client trust store. If it cannot connect, check the DNS record and that port `443` on `192.168.111.11` is reachable (`sudo ss -tlnp | grep ':443 '` on srv-nas-pi must show `docker-proxy`, not nginx of OMV).

### Login loop on Netgear switches (HTTP/2)

`switch.kingma` (Netgear GS308Ev4, `http://192.168.111.1`) must have **HTTP/2 Support off** on the SSL tab of its proxy host. With HTTP/2 on, the password is accepted but the browser lands on the login page again.

Cause: HTTP/2 header names are lowercase and nginx passes `cookie:` on as it is. The switch only recognises `Cookie:`, so it never sees the session. Over HTTP/1.1 the browser sends `Cookie:` and nginx leaves it unchanged. Other Netgear Plus switches are reported to behave the same.

- `npm-step-proxy.sh` always enables HTTP/2. Turn it off by hand after creating or recreating a host for such a switch.
- `proxy_set_header Cookie $http_cookie;` on the Advanced tab has no effect: the generated `location /` has its own `proxy_set_header` lines, so nginx does not inherit the one from the server level.
