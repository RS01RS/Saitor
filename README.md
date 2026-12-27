# Saitor server installer

This repository holds only the installer and a password-locked package.
No readable source code is stored here.

Install on Ubuntu 22.04 / 24.04 (x86_64):

    curl -fsSL https://cdn.jsdelivr.net/gh/RS01RS/saitor@main/setup.sh | sudo bash

The installer asks for the package password once and keeps it on the server
(root only) for later updates (`sudo saitor-update`).

Also here: `site/` holds the public Saitor website and the Android app for download
(installed to /var/www/saitor-site, the app at /download/saitor.apk).

Domains (asked on first install; change later with `sudo saitor-domains`):
api.saitor.ir for the app server, saitor.ir for the website, siteor.ir redirected to it.
SSL certificates: `sudo saitor-web` (run again once the domains point to the server).
