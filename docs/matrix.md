# Matrix email pilot

Matrix setup requires Python 3 and the Fedora package `python3-pyyaml`.
Set `MATRIX_ENABLED=yes` in the private DEN+ settings and run
`sudo den-plus setup`, then `sudo den start`. The private homepage links to
Element at `https://matrix.<DOMAIN>/`. Matrix federation and public registration
are disabled.

The pilot runs Synapse, Element Web and Matrimail. Data, bridge credentials and
Matrix keys live under `/srv/den/matrix`, included in DEN's coordinated backup.
The three containers run in the DEN Compose project and stop during backup.

## DNS and first account

DEN's VPN DNS receives the Matrix hostname automatically. If LAN DNS uses the
independent AdGuard instance, add a DNS rewrite for `matrix.<DOMAIN>` to the
DEN LAN IP in AdGuard before opening Element. This does not change public DNS.

Create the initial `admin` account once on DEN:

```sh
sudo docker exec -it den-matrix-synapse-1 register_new_matrix_user \
  -u admin -a -c /data/homeserver.yaml http://localhost:8008
```

Choose its password at the prompt. Sign in through the homepage link, or use
Element X on a phone with the server `https://matrix.<DOMAIN>`. Remote access
requires WireGuard. Element X's mobile notification delivery can depend on
the app build and external push services.

## Connect Gmail

Create a Google app password for the pilot account. In Element, start an
encrypted direct chat with `@emailbot:matrix.<DOMAIN>`, send
`!matrimail login`, and follow the prompts. Enter the app password only when
prompted, not as part of the command. Matrimail attempts to redact the password
message; the bridge and server still process the credential.
The advertised quick command also works, but separate replies avoid placing
both credentials in one message. Matrimail attempts to redact either form.

Choose the folders to monitor. Test a new incoming email, a reply, an attachment
and a restart before relying on the bridge. Matrimail creates a room for each
email thread. Its own documentation describes a Gmail OAuth option, but that
requires separate Google OAuth configuration.

This pilot does not alter BASM. Matrimail's SMTP implementation uses STARTTLS
on port 587 and does not currently match BASM's documented port 465 implicit
TLS; BASM Stalwart is not supported by this configuration.

Email is not automatically end-to-end encrypted merely because the Matrix
room is encrypted. The bridge reads the message and sends ordinary email.
Existing providers remain the mail hosts; Matrix copies are not a complete
mailbox archive.

The bridge image builds [Matrimail source at the pinned revision](https://github.com/Leicas/matrimail/tree/4684f5e22cccbcbd1dad4695ef7b0d4922a33ba4)
with the [DEN+ quick-login patch](../templates/matrimail-quick-login.patch).
The image is built during setup if missing; subsequent starts use the local image.

## Troubleshooting

```sh
sudo docker logs den-matrix-matrimail-1
sudo docker logs den-matrix-synapse-1
```

If Element cannot resolve the hostname on LAN, check the AdGuard rewrite.
If the bot is unavailable, check the bridge logs and the Matrix container
health. Do not delete the Matrix data directory to resolve a startup error.
