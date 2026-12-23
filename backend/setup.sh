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

say "2/6 Firewall (SSH, 80 y 443)"
# SSH no siempre usa el 22: se abren los puertos reales antes de activar ufw para no perder el acceso.
if [ "${SKIP_UFW:-0}" = 1 ]; then
  echo "SKIP_UFW=1: no se toca el firewall."
elif command -v ufw >/dev/null 2>&1; then
  SSH_PORTS=$( { sshd -T 2>/dev/null | awk '$1=="port"{print $2}'; echo "${SSH_CONNECTION:-}" | awk '{print $4}'; } | grep -E '^[0-9]+$' | sort -u || true)
  if [ -z "$SSH_PORTS" ]; then
    warn "No pude detectar el puerto de SSH: no activo ufw para no dejarte fuera."
  else
    for p in $SSH_PORTS 80 443; do ufw allow "$p/tcp" >/dev/null; done
    ufw --force enable >/dev/null
    echo "ufw activo. SSH en: $(echo $SSH_PORTS)"
  fi
else
  echo "ufw no está instalado: revisa que el firewall del proveedor permita SSH, 80 y 443."
fi

say "3/6 Configuración (.env)"
# Completa solo lo que falte: un .env a medias también sirve.
[ -f .env ] || cp .env.example .env
chmod 600 .env
get_kv(){ sed -n "s/^$1=//p" .env | tail -n1 | sed -E 's/(^|[[:space:]]+)#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//'; }
set_kv(){
  local k="$1" v="$2"; v=${v//\\/\\\\}; v=${v//|/\\|}; v=${v//&/\\&}
  if grep -q "^$k=" .env; then sed -i "s|^$k=.*|$k=$v|" .env; else printf '%s=%s\n' "$k" "$2" >> .env; fi
}
ask(){ # ask VARIABLE "pregunta" [valor por defecto]
  local v=""
  if [ -t 0 ]; then
    if [ -n "${3:-}" ]; then read -rp "$2 [$3]: " v; else read -rsp "$2 (no se muestra al escribir): " v; echo; fi
  fi
  v=${v:-${3:-}}
  [ -z "$v" ] || set_kv "$1" "$v"
}
if [ -z "$(get_kv DOMAIN)" ] || [ -z "$(get_kv N8N_DOMAIN)" ]; then
  IP=$(curl -4fsS --max-time 5 https://api.ipify.org || hostname -I | awk '{print $1}')
  DASH=${IP//./-}
  [ -n "$(get_kv DOMAIN)" ] || ask DOMAIN "Dominio para la API" "api.$DASH.sslip.io"
  [ -n "$(get_kv N8N_DOMAIN)" ] || ask N8N_DOMAIN "Dominio para n8n" "n8n.$DASH.sslip.io"
fi
[ -n "$(get_kv GEMINI_API_KEY)" ] || ask GEMINI_API_KEY "Clave de Gemini"
[ -n "$(get_kv GEMINI_API_KEY)" ] || { echo "Falta GEMINI_API_KEY en .env: es obligatoria."; exit 1; }
[ -n "$(get_kv GROQ_API_KEY)" ] || ask GROQ_API_KEY "Clave de Groq (opcional, Enter para omitir)"
for k in LITELLM_MASTER_KEY LITELLM_SALT_KEY; do
  case "$(get_kv $k)" in ""|sk-) set_kv "$k" "sk-$(openssl rand -hex 32)";; esac
done
for k in POSTGRES_PASSWORD N8N_ENCRYPTION_KEY INTERNAL_TOKEN; do
  [ -n "$(get_kv $k)" ] || set_kv "$k" "$(openssl rand -hex 32)"
done
[ -n "$(get_kv N8N_OWNER_EMAIL)" ] || set_kv N8N_OWNER_EMAIL admin@portafolio.example
[ -n "$(get_kv N8N_OWNER_PASSWORD)" ] || set_kv N8N_OWNER_PASSWORD "Np1$(openssl rand -hex 16)"
DOMAIN=$(get_kv DOMAIN); N8N_DOMAIN=$(get_kv N8N_DOMAIN)
echo ".env completo."

say "4/6 Levantando los servicios internos (la primera vez tarda unos minutos)"
docker compose up -d --build postgres litellm qdrant api n8n

wait_n8n(){
  for _ in $(seq 1 45); do
    docker compose exec -T n8n wget -qO- http://127.0.0.1:5678/rest/settings 2>/dev/null | grep -q showSetupOnFirstLoad && return 0
    sleep 2
  done
  echo "n8n no arrancó. Revisa con: docker compose logs --tail=50 n8n"; return 1
}

say "5/6 n8n: flujo y cuenta de dueño (antes de abrirlo a internet)"
wait_n8n
if docker compose exec -T n8n n8n list:workflow 2>/dev/null | grep -q SoporteIA0000001; then
  echo "El flujo ya estaba importado."
else
  docker compose exec -T n8n n8n import:workflow --input=/import/soporte.json
fi
docker compose exec -T n8n n8n update:workflow --id=SoporteIA0000001 --active=true
docker compose restart n8n >/dev/null
wait_n8n
docker compose exec -T -e OE="$(get_kv N8N_OWNER_EMAIL)" -e OP="$(get_kv N8N_OWNER_PASSWORD)" n8n node -e '
const base = "http://127.0.0.1:5678/rest/";
(async () => {
  const s = (await (await fetch(base + "settings")).json()).data;
  if (!s.userManagement.showSetupOnFirstLoad) return console.log("La cuenta de dueño ya existe.");
  const r = await fetch(base + "owner/setup", { method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ email: process.env.OE, password: process.env.OP, firstName: "Admin", lastName: "Portafolio" }) });
  if (!r.ok) { console.error("No se pudo crear la cuenta de dueño:", r.status, await r.text()); process.exit(1); }
  console.log("Cuenta de dueño creada.");
})().catch(e => { console.error(e); process.exit(1); });'

say "6/6 Caddy: publicando https://$DOMAIN"
docker compose up -d caddy
ok=0
for _ in $(seq 1 60); do
  if curl -fsS --max-time 5 "https://$DOMAIN/health" 2>/dev/null | grep -q '"litellm":"ok"'; then ok=1; break; fi
  sleep 5
done
if [ "$ok" != 1 ]; then
  warn "La API todavía no responde. Revisa con: docker compose logs --tail=50 caddy litellm api"
  exit 1
fi
curl -fsS "https://$DOMAIN/health"

cat <<EOF


Listo.
  API de los demos:  https://$DOMAIN/health
  Editor de n8n:     https://$N8N_DOMAIN
                     (usuario y clave: N8N_OWNER_EMAIL y N8N_OWNER_PASSWORD en .env)

Para conectar el portafolio, pon https://$DOMAIN en la meta "demo-api" de index.html.
EOF
