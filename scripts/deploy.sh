#!/usr/bin/env bash
# deploy.sh — Deploy the Nutrics marketing site (static HTML/CSS/assets) to the
# shared Nutrics EC2 box (Amazon Linux 2023).
# Usage: runs from .github/workflows/deploy.yml on every push to main (or
# Actions -> Deploy website -> Run workflow). The box only accepts SSH from a
# GitHub Actions runner whose IP the workflow has just allowed, so running this
# from a laptop times out on port 22.
# Prerequisites:
#   - In Actions: SSH_KEY_FILE (from the EC2_SSH_KEY secret) and SSH_KNOWN_HOSTS
#     (scripts/known_hosts, the box's pinned host keys) are set by the workflow.
#     Elsewhere: PEM key at ../nutrics/.pvt/nutrics-n2026.pem (or NUTRICS_PEM).
#   - nutrics.ca and www.nutrics.ca A records pointing at $EC2_HOST, or the
#     certbot step will fail.
#
# Same box as the PWA/API (see ../nutrics/scripts/deploy.sh); this adds a second
# nginx server block keyed on server_name, so the two sites don't interact.
# There is no build step - the site is served exactly as it is in the repo.

set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
PEM_KEY="${SSH_KEY_FILE:-${NUTRICS_PEM:-$REPO/../nutrics/.pvt/nutrics-n2026.pem}}"
EC2_USER="ec2-user"
EC2_HOST="15.223.48.150"
DOMAIN="nutrics.ca"
WWW_DOMAIN="www.nutrics.ca"
STATIC_DIR="/home/$EC2_USER/nutrics-website"
SSH_OPTS="-i $PEM_KEY -o BatchMode=yes -o ConnectTimeout=15"
if [ -n "${SSH_KNOWN_HOSTS:-}" ]; then
  # Pinned host keys: a box that answers with a different key is refused.
  SSH_OPTS="$SSH_OPTS -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$SSH_KNOWN_HOSTS"
else
  SSH_OPTS="$SSH_OPTS -o StrictHostKeyChecking=accept-new"
fi

ssh_run() { ssh $SSH_OPTS "$EC2_USER@$EC2_HOST" "$@"; }
scp_put() { scp $SSH_OPTS "$1" "$EC2_USER@$EC2_HOST:$2"; }

if [ ! -f "$PEM_KEY" ]; then
  echo "Missing PEM key at $PEM_KEY - set NUTRICS_PEM to its location." >&2
  exit 1
fi

# ── 1. Preflight: DNS must already resolve to this box ────────────────────────
# Certbot's HTTP-01 challenge hits the domain from Let's Encrypt's side, so a
# half-propagated record burns a rate-limited issuance attempt for nothing.
echo "[1/4] Checking DNS..."
for host in "$DOMAIN" "$WWW_DOMAIN"; do
  command -v dig > /dev/null || { echo "  dig not installed - skipping DNS check"; break; }
  resolved="$(dig +short "$host" A | tail -1)"
  if [ "$resolved" != "$EC2_HOST" ]; then
    echo "  WARNING: $host resolves to '${resolved:-nothing}', expected $EC2_HOST." >&2
    echo "  TLS for that name will fail until the A record is in place." >&2
  else
    echo "  $host -> $resolved"
  fi
done

# ── 2. Sync the site ──────────────────────────────────────────────────────────
echo "[2/4] Syncing site to $EC2_HOST..."
ssh_run "mkdir -p $STATIC_DIR"
rsync -az --delete \
  --exclude '.git' \
  --exclude '.github' \
  --exclude '.gitignore' \
  --exclude '.DS_Store' \
  --exclude 'scripts' \
  -e "ssh $SSH_OPTS" \
  "$REPO/" "$EC2_USER@$EC2_HOST:$STATIC_DIR/"

# ── 3. Nginx server block ─────────────────────────────────────────────────────
# Regenerated in full on every deploy, then certbot is re-run - it detects the
# still-valid cert and re-wires the HTTPS block/redirect onto whatever we wrote
# here, so this stays idempotent across reruns (same pattern as the API deploy).
echo "[3/4] Configuring nginx + TLS..."
cat > /tmp/nutrics-website.nginx.conf << EOF
server {
    listen 80;
    server_name $DOMAIN $WWW_DOMAIN;

    root $STATIC_DIR;
    index index.html;
    error_page 404 /404.html;

    # One host for search engines and link previews: the apex 301s to www,
    # which every canonical URL and the sitemap use. Certbot copies this into
    # the HTTPS block it derives from this one.
    if (\$host = $DOMAIN) {
        return 301 https://$WWW_DOMAIN\$request_uri;
    }

    # index.html is the whole site - never let a client cache a stale copy.
    location = /index.html {
        add_header Cache-Control "no-cache";
    }

    # The investors page was retired; send old links home rather than
    # silently serving index.html under the investors URL.
    location ~ ^/investors(\.html)?\$ {
        return 301 /;
    }

    # The one public deck URL. scripts/publish-deck.sh puts the latest version
    # here; no-cache makes browsers revalidate, so a new deck shows up at once.
    location = /guides/nutrics-deck.pdf {
        add_header Cache-Control "no-cache";
    }

    # Every versioned or retired deck link (V5 … V8.10 and later) lands on the
    # one URL instead of a stale copy or the index.html fallback.
    location ~ ^/guides/(nutrics-deck-base|Nutrics-Deck-V[0-9][0-9.]*(-Public)?|Nutrics_MaRS_Pitch_Deck)\.pdf\$ {
        return 301 /guides/nutrics-deck.pdf;
    }

    # Short link printed on the brand ambassadors' QR codes (nutrics/scripts/launch-qr.sh):
    # /taste?a=jane -> the launch catalogue vote in the web app, keeping the ambassador.
    # 302, not 301: browsers must not cache it, so it can point elsewhere after the vote.
    location = /taste {
        return 302 https://app.nutrics.ca/launch\$is_args\$args;
    }

    # Short links in every email signature (nutrics-public-files/build_signatures.py).
    # Signatures link here, never to the profiles, so a handle change is one edit
    # below plus a deploy, not every person re-pasting. 302 so browsers don't cache it.
    location = /instagram {
        return 302 https://www.instagram.com/nutrics.ca;
    }
    location = /facebook {
        return 302 https://www.facebook.com/nutrics.ca;
    }

    # Fingerprint-free filenames, so keep this short enough that a deploy is
    # visible within the day without re-fetching 8MB of video every visit.
    location /assets/ {
        add_header Cache-Control "public, max-age=86400";
    }

    # Extra routes owned by other repos, e.g. /admins/ → the internal team site
    # (nutric-business-model/deploy). Matches nothing until that is deployed.
    include /etc/nginx/nutrics-website.d/*.conf;

    # Pages, CSS and JS: no-cache makes browsers revalidate (a cheap 304 when
    # unchanged), so a deploy shows up at once instead of after a heuristic
    # cache expiry. /partners serves partners.html, matching the canonical
    # URLs. Unknown paths get a real 404 (404.html); serving index.html with a
    # 200 there made Google see every typo URL as a duplicate homepage.
    location / {
        add_header Cache-Control "no-cache";
        try_files \$uri \$uri.html \$uri/ =404;
    }

    # Old .html links (partners.html, team.html, ...) 301 to the clean URLs
    # the canonicals use, so each page has one indexable address. Rep links
    # (partners.html?business=...) keep their query string.
    location ~ ^/(partners|team|privacy|terms)\.html\$ {
        return 301 /\$1\$is_args\$args;
    }
}
EOF
scp_put /tmp/nutrics-website.nginx.conf /tmp/nutrics-website.nginx.conf
ssh_run "
  set -e  # a failed nginx -t must stop the reload
  sudo mv /tmp/nutrics-website.nginx.conf /etc/nginx/conf.d/nutrics-website.conf
  sudo nginx -t
  sudo systemctl enable nginx
  sudo systemctl reload nginx
  sudo chmod o+x /home/$EC2_USER
  sudo chmod -R o+rX $STATIC_DIR
"

echo "  [3b] Certbot TLS..."
for _attempt in 1 2 3; do
  ssh_run "sudo certbot --nginx -d $DOMAIN -d $WWW_DOMAIN --non-interactive --agree-tos \
    -m webmaster@$DOMAIN --redirect 2>&1 | tail -5" && break
  echo "  [3b] Certbot attempt $_attempt failed (lock?), retrying in 10s..."
  sleep 10
done || true

# ── 4. Health check ───────────────────────────────────────────────────────────
echo "[4/4] Health check..."
sleep 2
APEX_STATUS=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 "https://$DOMAIN/" \
  || curl -s -o /dev/null -w "%{http_code} (http)" --max-time 5 "http://$DOMAIN/" \
  || echo "unreachable")
WWW_STATUS=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 "https://$WWW_DOMAIN/" \
  || echo "unreachable")

echo ""
echo "====================================="
echo "  Deployed to https://$DOMAIN"
echo "  Apex health check: $APEX_STATUS (301 to www is expected)"
echo "  www health check:  $WWW_STATUS"
echo "====================================="
