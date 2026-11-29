# ergo-setup

Public installer for the Ergo test server. **No code and no secrets live here.**
The Ergo code stays in the private repository; this script only installs system packages,
makes a read-only deploy key and then fetches Ergo from the private repository once RD has
approved that key.

Run once, as root, on the Hetzner server:

    curl -fsSL https://raw.githubusercontent.com/ptplrajesh-bit/ergo-setup/main/install.sh | bash

Source of truth: `deploy/hetzner/install.sh` in the private repository (this file is a copy).
