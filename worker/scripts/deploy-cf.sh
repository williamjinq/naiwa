#!/usr/bin/env bash
# One-shot deploy: creates the D1 database and R2 bucket if needed, applies the schema, deploys the Worker.
# Secrets are not touched here; set them with `npx wrangler secret put <NAME>` (see .dev.vars.example).
set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f wrangler.toml ]; then
  echo "No wrangler.toml yet; copying wrangler.example.toml. Review its [vars] (APPLE_BUNDLE_ID, LLM_*) before the next deploy."
  cp wrangler.example.toml wrangler.toml
fi

echo "Checking Cloudflare authentication..."
npx wrangler whoami >/dev/null || {
  echo "Not logged in. Run: npx wrangler login"
  exit 1
}

DB_NAME=$(python3 -c "
import re
m = re.search(r'database_name\s*=\s*\"([^\"]+)\"', open('wrangler.toml').read())
print(m.group(1) if m else 'naiwa-db')
")
echo "Ensuring D1 database '$DB_NAME' exists..."
DB_ID=$(npx wrangler d1 list --json | python3 -c "
import sys, json
for db in json.load(sys.stdin):
    if db.get('name') == '$DB_NAME':
        print(db['uuid'])
        break
")

if [ -z "$DB_ID" ]; then
  echo "Creating D1 database '$DB_NAME'..."
  DB_ID=$(npx wrangler d1 create "$DB_NAME" | python3 -c "
import sys, re
m = re.search(r'database_id\"?\s*[=:]\s*\"([0-9a-f-]+)\"', sys.stdin.read())
if m:
    print(m.group(1))
")
fi

if [ -z "$DB_ID" ]; then
  echo "Failed to resolve D1 database_id"
  exit 1
fi

echo "Binding D1 database_id ($DB_ID) in wrangler.toml..."
python3 - << PY
import re
from pathlib import Path
p = Path("wrangler.toml")
p.write_text(re.sub(r'database_id\s*=\s*"[^"]*"', 'database_id = "$DB_ID"', p.read_text()))
PY

BUCKET=$(python3 -c "
import re
m = re.search(r'bucket_name\s*=\s*\"([^\"]+)\"', open('wrangler.toml').read())
print(m.group(1) if m else '')
")
if [ -n "$BUCKET" ]; then
  echo "Ensuring R2 bucket '$BUCKET' exists..."
  npx wrangler r2 bucket create "$BUCKET" 2>/dev/null || true
fi

echo "Applying D1 schema..."
npx wrangler d1 execute DB --remote --file=schema.sql

echo "Deploying the Naiwa Worker..."
npx wrangler deploy
