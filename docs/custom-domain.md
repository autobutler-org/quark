# Custom Domain for Remote Access

You can point a subdomain you already own — such as `home.mydomain.com` — at your Quark's Tailscale MagicDNS address so your household has a memorable address for remote access instead of a raw `100.x.x.x` tailnet IP or an auto-assigned `*.ts.net` name.

## How it works (tailnet-only)

In v1, a custom domain is a **tailnet-only vanity address**:

- Your Quark is **not** exposed to the public internet (no port forwarding, no Tailscale Funnel).
- You create a DNS `CNAME` record at your domain registrar pointing your subdomain (for example `home.mydomain.com`) to your Quark's private MagicDNS hostname (`quark-xxxxxxxx.your-tailnet.ts.net`).
- Only devices already joined to your household's private remote-access tailnet can resolve that `CNAME` to a reachable address and connect to your Quark.

### Why a subdomain is required

Standard DNS does not allow a `CNAME` record at a bare apex (root) domain such as `mydomain.com` alongside required `NS` and `SOA` records. Pick a subdomain instead — for example `home.mydomain.com`, `cloud.mydomain.com`, or `quark.mydomain.com`.

Quark also rejects single-label hostnames, IP addresses, `localhost`, `.local` names, `.ts.net` names, schemes (`https://`), ports, and paths.

## Step-by-step setup

### 1. Turn on Remote Access

1. Sign in as an admin and open **Quark admin > Network**.
2. Make sure **Remote access** is turned on and connected.
3. Once connected, Quark discovers its MagicDNS hostname (`*.ts.net`) automatically.

### 2. Save your subdomain in Quark

1. Under **Custom domain**, enter your subdomain (for example `home.mydomain.com`) and select **Save**.
2. Quark displays the exact `CNAME` record to create:

   | Field | Value |
   | --- | --- |
   | **Type** | `CNAME` |
   | **Name / Host** | `home.mydomain.com` (or just `home` at providers that append your domain automatically) |
   | **Target / Value** | Your Quark's MagicDNS hostname (shown in the card, e.g. `quark-1234abcd.tailnet.ts.net`) |
   | **TTL** | Automatic or default (e.g. 5 minutes / 300 seconds) |

### 3. Add the CNAME record at your DNS provider

Every domain registrar uses slightly different labels for the same fields:

- **Cloudflare:** Open **DNS > Records > Add record**. Choose `CNAME`, set **Name** to `home`, set **Target** to your Quark's MagicDNS hostname, and set **Proxy status** to **DNS only** (gray cloud). Do not enable the orange proxy cloud — Cloudflare cannot reach a private tailnet node.
- **Namecheap:** Open **Domain List > Manage > Advanced DNS > Add New Record**. Choose `CNAME Record`, set **Host** to `home`, and set **Value** to your Quark's MagicDNS hostname.
- **Squarespace / Google Domains:** Open **DNS > DNS Settings > Custom records**. Choose `CNAME`, set **Host** to `home`, and set **Data** to your Quark's MagicDNS hostname.
- **Porkbun:** Open **Domain Management > DNS**. Choose `CNAME`, set **Host** to `home`, and set **Answer** to your Quark's MagicDNS hostname.
- **AWS Route 53:** Open your hosted zone and choose **Create record**. Set **Record name** to `home`, **Record type** to `CNAME`, and **Value** to your Quark's MagicDNS hostname.

### 4. Check DNS propagation

1. Return to **Quark admin > Network** and select **Check DNS**.
2. DNS changes usually propagate within a few minutes, though some providers take up to an hour.
3. Quark checks the live `CNAME` record on demand each time you view the card or select **Check DNS**, so if your DNS record changes later, Quark reflects the current state immediately:
   - **Verified** — DNS returns a `CNAME` pointing to your Quark's MagicDNS hostname.
   - **DNS not propagated yet** — No `CNAME` record was returned yet (wait a few minutes and check again).
   - **Mismatch** — DNS returned a `CNAME` pointing to a different hostname than your Quark's MagicDNS target.

## TLS and security notes

- **Private tailnet transport:** Traffic between your devices and your Quark continues to travel inside the encrypted WireGuard tailnet. Keeping custom domains tailnet-only avoids exposing your Quark to internet scanners and credential-stuffing traffic.
- **Certificates in v1:** Tailscale's built-in certificate minting only covers `*.ts.net` names, not arbitrary third-party domains. In v1, Quark keeps its existing tailnet transport and self-signed certificate; the custom domain is a DNS naming convenience on your tailnet rather than a publicly trusted CA certificate.
- **Future follow-ups:** Automated public TLS certificates for custom domains (via ACME `DNS-01` challenges) and optional public exposure (such as Tailscale Funnel) carry a substantially larger security surface and are tracked separately from v1.
