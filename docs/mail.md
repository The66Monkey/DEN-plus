# Inbuxa mail

DEN+ runs the inbuxa mail server, its separate administration console and
webmail by default. Set `INBUXA_ENABLED=no` in the private DEN+ settings to
disable them. Run `sudo den-plus setup`, then `sudo den start` to apply the
updated Compose overlay.

The server data and configuration live under `/srv/den/mail/inbuxa/`; generated
webmail secrets live in the root-only
`/srv/den/plus/deployment/private/inbuxa.env`. DEN backups include both. This
is a fresh inbuxa deployment; it does not migrate Stalwart data or settings.

## Initial setup

The server's bootstrap listener is bound to loopback at `INBUXA_SETUP_PORT`
(default `18082`). On the server, start a temporary inbuxa Admin container:

```sh
docker run -d --rm --name inbuxa-admin-setup \
  -e API_BASE_URL=http://localhost:18082 \
  -p 127.0.0.1:18083:8080 \
  registry.coffeylabs.org/inbuxa/inbuxa-admin:latest
```

From the computer with the browser, open an SSH tunnel to both loopback ports:

```sh
ssh -N -L 18082:127.0.0.1:18082 -L 18083:127.0.0.1:18083 \
  <server-user>@<server-address>
```

Open `http://localhost:18083`, sign in with the temporary `admin` credentials
from the inbuxa server log, and complete first boot. Set the server hostname to
`mx.<DOMAIN>`, add `<DOMAIN>` as a mail domain, enable TLS certificates, and
create the permanent administrator and first mailbox. Stop the temporary
container after setup:

```sh
docker rm -f inbuxa-admin-setup
```

The installed console is at `https://admin.<DOMAIN>` and the webmail is at
`https://webmail.<DOMAIN>`. The admin route is private to the LAN/VPN; webmail
is available through the public HTTPS edge.

## Traefik and TLS

DEN+ sends TLS for `mx.<DOMAIN>` and the mail service-discovery names through
Traefik unchanged, with PROXY protocol v2 to the inbuxa server on port 8443.
Configure an inbuxa HTTPS listener on `0.0.0.0:8443` to accept PROXY protocol
v2 only from `172.31.254.2` with the default proxy subnet. This matches inbuxa's
documented nginx `--proxy snippets` topology; DEN+ supplies the equivalent
Traefik route.
The server needs its own certificate for mail protocols and its public HTTPS
listener. Traefik terminates TLS for the admin and webmail containers.

The isolated proxy network defaults to `172.31.254.0/29`. If it overlaps the
LAN, TV subnet, a host route or another Docker network, set
`INBUXA_PROXY_SUBNET` to an unused private IPv4 /29 before setup. The trusted
proxy address is the subnet's second host address (network address + 2).
If changing a subnet on an existing installation, stop DEN and disconnect and
remove its old `den-plus-mail-proxy` Docker network before applying the new
setting; update the inbuxa trusted-proxy configuration to match.

On installations with the independent DEN edge, `den-plus-inbuxa-edge.timer`
checks its connection to the isolated mail proxy network every 30 seconds.
After an edge recreation, mail HTTPS may be unavailable until the next check.
Check failures with `journalctl -u den-plus-inbuxa-edge.service`.

## DNS, ports and delivery

Publish DNS-only A records for `mx.<DOMAIN>`, `admin.<DOMAIN>` and
`webmail.<DOMAIN>` to the server's public IPv4 address. The admin hostname
still requires the DEN+ private middleware, so use the LAN or VPN to access
it. Keep `autoconfig`, `autodiscover`, `mta-sts` and `ua-auto-config` pointed at
`mx.<DOMAIN>`. Publish the MX record and the SPF, DKIM and DMARC values shown
by inbuxa Admin; merge them with existing records rather than adding duplicate
SPF records. With manual DNS management, publish new DKIM selectors when
inbuxa rotates its keys and retain the old selectors during the transition.
The `mta-sts.<DOMAIN>` HTTPS certificate must cover that hostname as well as
the mail host.

DEN+ publishes TCP 25 (SMTP), 465 (authenticated submission) and 993 (IMAPS)
on the configured bind addresses. Change `SMTP_PORT`, `SMTP_BIND_ADDRESS`,
`MAILBOX_SUBMISSION_PORT`, `MAILBOX_IMAPS_PORT` or `MAILBOX_BIND_ADDRESS` in
the private settings to use different host bindings. The first-run port is
always loopback-only. Forward public TCP 25 and 443 to DEN; forward 465 and 993
only when remote mail clients need them. Residential providers may block TCP
25, and reverse DNS (PTR) is controlled by the public-address owner.

DEN+ setup adds the configured mail bindings to DEN's network guard. An
independent edge also needs the reconnection timer described above. After
changing mail bindings, run `sudo den-plus setup` and `sudo den start`.

Configure clients with `mx.<DOMAIN>`, IMAP port 993 using SSL/TLS, and SMTP
port 465 using SSL/TLS and mailbox authentication. Verify inbound delivery,
authenticated submission, TLS, and rejection of unauthenticated relay.

Upstream setup reference: <https://docs.inbuxa.org/install/>.
