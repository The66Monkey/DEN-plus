# Private LAMP site

The LAMP service uses Apache with PHP 8.3 and serves files from
`/srv/den/lamp/www`. It is enabled by default; set `LAMP_ENABLED=no` to
disable it. Run `sudo den-plus setup`, then `sudo den start` to apply the
updated core composition. DEN routes `https://lamp.<DOMAIN>` through its
private LAN/VPN access policy. Replace the generated welcome page with your
site files.

The site directory is included in DEN backups. This module provides Apache and
PHP only; it does not provision a database or create application credentials.

For the HTTPS certificate, the `lamp` hostname must resolve publicly when DEN
uses HTTP ACME validation. Core DEN's `dns-desec` challenge can issue the
certificate without publishing an address for the site. DEN generates the VPN
DNS record. For LAN clients, add an exact `lamp.<DOMAIN>` rewrite to DEN's LAN
IP in the LAN DNS resolver; public DNS is not managed by the add-on.
