# VidBee

VidBee's web and API containers are disabled by default. The core DEN release
must support `addon-vpn-hook` before VidBee can be enabled.

Set `VIDBEE_ENABLED=yes` in `/srv/den/plus/deployment/.env`, then run:

```bash
sudo den-plus setup
sudo den start
sudo den-plus check
```

Open `https://vidbee.<DOMAIN>` on the LAN or home VPN. VidBee has no separate
DEN account; DEN's private HTTPS route permits same-origin application requests.
The `vidbee` hostname must resolve publicly for HTTP ACME validation; DNS
challenge does not require a public address. DEN generates the home-VPN DNS
record. For LAN clients, add an exact `vidbee.<DOMAIN>` rewrite to DEN's LAN IP
in the LAN DNS resolver.

Downloaded files use `/srv/den/downloads/complete`, the same completed folder
as qBittorrent and its Jellyfin mount. VidBee's queue, settings and database
are stored under `/srv/den/vidbee`; DEN backups include both paths.

When `QBITTORRENT_VPN_ENABLED=yes`, VidBee's API shares the torrent VPN and
stays stopped if its profile is missing or the VPN cannot start. When the VPN
setting is `no`, VidBee uses the normal DEN connection. `sudo den torrent-vpn`
stops VidBee before a mode change and restores previously running VidBee
containers after a successful change. A failed change leaves them stopped;
retry the VPN command. Apply settings changes with `sudo den-plus setup` and
`sudo den start`.

If DEN+ online retrieval is enabled, stop DEN+, set `RAG_WEB_ENABLED=no`, and
run `sudo den-plus setup` before turning off the torrent VPN. Online retrieval
does not use a direct-network fallback. Run `sudo den-plus start` after the
VPN change.

To disable VidBee, set `VIDBEE_ENABLED=no`, then run the same setup and start
commands. Downloads and the VidBee database remain in place.
