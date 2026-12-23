#!/usr/bin/env bash
# Instala y levanta los ambientes reales del portafolio en un VPS Ubuntu.
# Uso (en el VPS):  sudo bash setup.sh
set -euo pipefail
cd "$(dirname "$0")"

say(){ printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn(){ printf '\n\033[1;33m!!  %s\033[0m\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "Ejecuta este script con sudo."; exit 1; }

say "1/6 Docker"
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh
fi
docker compose version >/dev/null

say "2/6 Firewall (puertos 22, 80 y 443)"
if command -v ufw >/dev/null 2>&1; then
  ufw allow 22/tcp >/dev/null; ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null
  ufw --force enable >/dev/null
  echo "ufw activo."
else
  echo "ufw no está instalado: revisa que el firewall del proveedor permita 22, 80 y 443."
fi

say "3/6 Configuración (.env)"
if [ -f .env ]; then
  echo ".env ya existe: se mantiene."
else
  cp .env.example .env
  IP=$(curl -fsS --max-time 5 https://api.ipify.org || hostname -I | awk '{print $1}')
  DASH=${IP//./-}
  read -rp "Dominio para la API [api.$DASH.sslip.io]: " D;  D=${D:-api.$DASH.sslip.io}
  read -rp "Dominio para n8n  [n8n.$DASH.sslip.io]: " N;   N=${N:-n8n.$DASH.sslip.io}
  read -rsp "Clave de Gemini (no se muestra al escribir): " G; echo
  [ -n "$G" ] || { echo "La clave de Gemini es obligatoria."; rm -f .env; exit 1; }
  read -rsp "Clave de Groq (opcional, Enter para omitir): " Q; echo
  set_kv(){ local k="$1" v="$2"; v=${v//\\/\\\\}; v=${v//|/\\|}; v=${v//&/\\&}; sed -i "s|^$k=.*|$k=$v|" .env; }
  set_kv DOMAIN "$D"; set_kv N8N_DOMAIN "$N"
  set_kv GEMINI_API_KEY "$G"; set_kv GROQ_API_KEY "$Q"
  for k in LITELLM_MASTER_KEY LITELLM_SALT_KEY; do set_kv "$k" "sk-$(openssl rand -hex 32)"; done
  for k in POSTGRES_PASSWORD N8N_ENCRYPTION_KEY INTERNAL_TOKEN; do set_kv "$k" "$(openssl rand -hex 32)"; done
  chmod 600 .env
  unset G Q
fi
DOMAIN=$(grep '^DOMAIN=' .env | cut -d= -f2)
N8N_DOMAIN=$(grep '^N8N_DOMAIN=' .env | cut -d= -f2)

say "4/6 Levantando los servicios (la primera vez tarda unos minutos)"
docker compose up -d --build

say "5/6 Esperando a que la API responda en https://$DOMAIN/health"
ok=0
for i in $(seq 1 60); do
  if curl -fsS --max-time 5 "https://$DOMAIN/health" 2>/dev/null | grep -q '"litellm":"ok"'; then ok=1; break; fi
  sleep 5
done
if [ "$ok" = 1 ]; then
  echo "API lista: $(curl -fsS "https://$DOMAIN/health")"
else
  warn "La API todavía no responde. Revisa con: docker compose logs --tail=50 caddy litellm api"
fi

say "6/6 Flujo de n8n"
if docker compose exec -T n8n n8n list:workflow 2>/dev/null | grep -q SoporteIA0000001; then
  echo "El flujo ya estaba importado."
else
  docker compose exec -T n8n n8n import:workflow --input=/import/soporte.json
fi
docker compose exec -T n8n n8n update:workflow --id=SoporteIA0000001 --active=true || true
docker compose restart n8n >/dev/null

cat <<EOF

Listo.
  API de los demos:  https://$DOMAIN/health
  Editor de n8n:     https://$N8N_DOMAIN

EOF
warn "Entra AHORA a https://$N8N_DOMAIN y crea la cuenta de dueño de n8n."
echo "Después, pásale a Claude esta URL para conectar el portafolio: https://$DOMAIN"
