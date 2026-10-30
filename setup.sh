#!/usr/bin/env bash
# Reproduce the JupyterLab service (fixed token, whole-filesystem access, terminals, Altair/hvPlot
# extensions, sample WCVP notebooks) on a fresh Ubuntu VM. Run as the user that should own the
# service (needs sudo), from anywhere:   ./setup.sh
# Re-running is safe. Options are environment variables; see README.md.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_NAME="$(id -un)"
HOME_DIR="$HOME"
VENV="${VENV:-$HOME_DIR/.venv}"
IP="${IP:-127.0.0.1}"
PORT="${PORT:-8888}"
BASE_URL="${BASE_URL:-/lab/}"
WCVP_URL="${WCVP_URL:-https://sftp.kew.org/pub/data-repositories/WCVP/wcvp.zip}"
WCVP_DIR="$HOME_DIR/analytics-stack/wcvp"
NB_DIR="$HOME_DIR/notebooks"
CONF="$HOME_DIR/.jupyter/jupyter_server_config.py"

log() { printf '\n==> %s\n' "$*"; }
[[ $EUID -ne 0 ]] || { echo "Run as the service user (not root); the script uses sudo where needed." >&2; exit 1; }
[[ $BASE_URL == /*/ ]] || { echo "BASE_URL must start and end with '/', e.g. /lab/" >&2; exit 1; }

log "System packages"
missing=()
for p in python3-venv python3-pip curl unzip; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
if ((${#missing[@]})); then sudo apt-get update -qq && sudo apt-get install -y -qq "${missing[@]}"; fi

log "Python environment: $VENV"
[[ -x $VENV/bin/python ]] || python3 -m venv "$VENV"
"$VENV/bin/pip" install -q --upgrade pip
"$VENV/bin/pip" install -q -r "$HERE/requirements.txt"
"$VENV/bin/jupyter" labextension list 2>&1 | grep -E 'enabled|disabled' || true

log "Jupyter config: $CONF"
mkdir -p "$HOME_DIR/.jupyter"
# Token: $JUPYTER_TOKEN, else keep the one already configured, else generate one.
TOKEN="${JUPYTER_TOKEN:-}"
[[ -n $TOKEN || ! -f $CONF ]] || TOKEN="$(grep -oP "IdentityProvider.token = '\K[^']+" "$CONF" || true)"
[[ -n $TOKEN ]] || TOKEN="$("$VENV/bin/python" -c 'import secrets; print(secrets.token_urlsafe(24))')"
[[ ! -f $CONF ]] || cp "$CONF" "$CONF.bak.$(date +%s)"
sed -e "s|__IP__|$IP|; s|__PORT__|$PORT|; s|__BASE_URL__|$BASE_URL|g; s|__TOKEN__|$TOKEN|" \
    -e "s|__PREFERRED_DIR__|${NB_DIR#/}|" "$HERE/config/jupyter_server_config.py" > "$CONF"
chmod 600 "$CONF"
if [[ -n ${JUPYTER_PASSWORD:-} ]]; then
  # Stored as an argon2 hash in jupyter_server_config.json; the token keeps working too.
  JUPYTER_PASSWORD="$JUPYTER_PASSWORD" "$VENV/bin/python" - "$HOME_DIR/.jupyter/jupyter_server_config.json" <<'EOF'
import json, os, sys
from jupyter_server.auth import passwd
p = sys.argv[1]
cfg = json.load(open(p)) if os.path.exists(p) else {}
cfg.setdefault('IdentityProvider', {})['hashed_password'] = passwd(os.environ['JUPYTER_PASSWORD'])
json.dump(cfg, open(p, 'w'), indent=2)
os.chmod(p, 0o600)
EOF
  echo "Password set."
fi
mkdir -p "$HOME_DIR/.jupyter/lab/user-settings"
cp -r "$HERE/config/user-settings/." "$HOME_DIR/.jupyter/lab/user-settings/"

log "Notebooks: $NB_DIR"
mkdir -p "$NB_DIR"
for nb in "$HERE"/notebooks/*.ipynb; do
  dest="$NB_DIR/$(basename "$nb")"
  if [[ -e $dest && ${FORCE_NOTEBOOKS:-0} != 1 ]]; then echo "keep existing $dest"; else cp "$nb" "$dest"; echo "copied $dest"; fi
done

if [[ ${SKIP_DATA:-0} == 1 ]]; then
  log "WCVP data: skipped (SKIP_DATA=1)"
elif [[ -f $WCVP_DIR/wcvp.duckdb && ${REFRESH_DATA:-0} != 1 ]]; then
  log "WCVP data: $WCVP_DIR/wcvp.duckdb exists (REFRESH_DATA=1 to re-download)"
else
  log "WCVP data: downloading $WCVP_URL"
  mkdir -p "$WCVP_DIR"
  curl -fSL --progress-bar -o "$WCVP_DIR/wcvp.zip" "$WCVP_URL"
  unzip -o -q "$WCVP_DIR/wcvp.zip" -d "$WCVP_DIR" && rm "$WCVP_DIR/wcvp.zip"
  # CSVs are '|'-delimited with no quote character. Build into a temp file, then swap in.
  "$VENV/bin/python" - "$WCVP_DIR" <<'EOF'
import os, sys, duckdb
d = sys.argv[1]
tmp = f'{d}/wcvp.duckdb.tmp'
if os.path.exists(tmp):
    os.remove(tmp)
con = duckdb.connect(tmp)
for t in ['names', 'distribution']:
    con.execute(f"CREATE TABLE wcvp_{t} AS SELECT * FROM read_csv('{d}/wcvp_{t}.csv', delim='|', quote='', header=true, sample_size=-1)")
    rows = con.execute(f'SELECT count(*) FROM wcvp_{t}').fetchone()[0]
    lines = sum(1 for _ in open(f'{d}/wcvp_{t}.csv', 'rb')) - 1
    assert rows == lines, f'wcvp_{t}: {rows} rows loaded but CSV has {lines} data lines'
    print(f'wcvp_{t}: {rows:,} rows')
con.close()
os.replace(tmp, f'{d}/wcvp.duckdb')
EOF
fi

if [[ ${SKIP_SYSTEMD:-0} == 1 ]]; then
  log "systemd: skipped (SKIP_SYSTEMD=1). Start manually with:"
  echo "  $VENV/bin/jupyter lab --config=$CONF"
else
  log "systemd: jupyterlab.service"
  sed -e "s|__USER__|$USER_NAME|; s|__HOME__|$HOME_DIR|g; s|__VENV__|$VENV|g" \
      -e "s|__IP__|$IP|; s|__PORT__|$PORT|; s|__BASE_URL__|$BASE_URL|" \
      "$HERE/config/jupyterlab.service" | sudo tee /etc/systemd/system/jupyterlab.service >/dev/null
  sudo systemctl daemon-reload
  sudo systemctl enable jupyterlab.service >/dev/null
  sudo systemctl restart jupyterlab.service
  for _ in $(seq 30); do
    code="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: token $TOKEN" "http://127.0.0.1:$PORT${BASE_URL}api/status" || true)"
    [[ $code == 200 ]] && break; sleep 1
  done
  [[ $code == 200 ]] && echo "JupyterLab is up (api/status 200)." \
    || { echo "JupyterLab did not answer; see: journalctl -u jupyterlab -n 50" >&2; exit 1; }
fi

log "Done"
cat <<EOF
Local URL : http://127.0.0.1:$PORT${BASE_URL}
Token     : $TOKEN    (stored in $CONF)
Next      : add config/nginx-lab.conf to the site's nginx server block (see README.md),
            then open https://<your-domain>${BASE_URL}
EOF
