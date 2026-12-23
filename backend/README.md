# Ambientes reales del portafolio

Backend que reemplaza las simulaciones del portafolio por servicios reales:

| Servicio | Qué hace | Expuesto a internet |
|---|---|---|
| **Caddy** | HTTPS automático y entrada única | Sí (80 y 443) |
| **API de demos** (FastAPI) | Endpoints públicos, límites por visitante, RAG | Sí, en `DOMAIN` |
| **LiteLLM** + Postgres | Proxy de modelos, reintentos, respaldo y tope de 5 USD cada 30 días | No |
| **Qdrant** | Base vectorial del RAG | No |
| **n8n** | Flujo de soporte: clasificar, derivar, responder | Solo el editor, en `N8N_DOMAIN` |

```
Portafolio (GitHub Pages)
   │  fetch
   ▼
Caddy ──► API de demos ──► LiteLLM ──► Gemini (y Groq de respaldo)
              │   │
              │   └──► Qdrant (documentos de Nortia)
              └──► n8n ──► LiteLLM / API interna de RAG
```

## Costos y límites

- **Modelos:** la capa gratis de Gemini cubre el demo. LiteLLM corta todo al llegar a **5 USD en 30 días**. Como calcula el costo con los precios de pago, en la capa gratis ese tope funciona como un límite conservador de uso.
- **Visitantes:** 6 pruebas por minuto y 40 por día por IP, más 400 por día en total. Todo se configura en `.env`.
- **Servidor:** un VPS de 4 GB de RAM con Ubuntu 24.04. Su costo es aparte del presupuesto de modelos.
- La capa gratis de Gemini puede usar los datos para mejorar los productos de Google. Por eso el demo solo usa documentos ficticios.

## Despliegue paso a paso

### 1. Claves de los proveedores
- Gemini: crea una clave en https://aistudio.google.com/apikey
- Groq (opcional, respaldo): https://console.groq.com/keys

### 2. Servidor
1. Crea un VPS con Ubuntu 24.04 y 4 GB de RAM (Hetzner, DigitalOcean o similar).
2. En el firewall, abre solo el puerto de SSH (22, o el que uses), 80 y 443.
3. Conéctate por SSH e instala Docker:
   ```bash
   curl -fsSL https://get.docker.com | sh
   ```

### Opción rápida: script de instalación
En el VPS:
```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/PizzaConPalta/portafolio-ia.git
cd portafolio-ia/backend
sudo bash setup.sh
```
El script instala Docker, detecta el puerto de SSH y activa el firewall (`SKIP_UFW=1` lo omite), completa lo que falte en `.env`, levanta todo, importa el flujo de n8n y crea su cuenta de dueño antes de publicar el editor. Puedes ejecutarlo de nuevo sin perder datos. Los pasos 3 a 5 de abajo hacen lo mismo a mano.

### 3. Código y configuración
```bash
git clone https://github.com/PizzaConPalta/portafolio-ia.git
cd portafolio-ia/backend
cp .env.example .env
# Genera los secretos internos:
for k in LITELLM_MASTER_KEY LITELLM_SALT_KEY; do sed -i "s|^$k=.*|$k=sk-$(openssl rand -hex 32)|" .env; done
for k in POSTGRES_PASSWORD N8N_ENCRYPTION_KEY INTERNAL_TOKEN; do sed -i "s|^$k=.*|$k=$(openssl rand -hex 32)|" .env; done
nano .env   # completa DOMAIN, N8N_DOMAIN, GEMINI_API_KEY y GROQ_API_KEY
```
Sin dominio propio, usa sslip.io con la IP del VPS escrita con guiones. Por ejemplo, para la IP `203.0.113.10`:
```
DOMAIN=api.203-0-113-10.sslip.io
N8N_DOMAIN=n8n.203-0-113-10.sslip.io
```

### 4. Levantar todo
```bash
docker compose up -d --build
docker compose ps
curl https://$(grep ^DOMAIN= .env | cut -d= -f2)/health
```
`/health` debe responder `"litellm": "ok"`. El primer arranque de LiteLLM tarda uno o dos minutos porque prepara la base de datos.

### 5. n8n
1. Con `setup.sh` la cuenta ya existe: entra con `N8N_OWNER_EMAIL` y `N8N_OWNER_PASSWORD` del `.env`. Si lo hiciste a mano, **apenas levantes el servidor** entra a `https://N8N_DOMAIN` y crea la cuenta de dueño. Hasta que lo hagas, cualquiera que llegue a esa URL podría crearla.
2. Importa y activa el flujo:
   ```bash
   docker compose exec n8n n8n import:workflow --input=/import/soporte.json
   docker compose exec n8n n8n update:workflow --id=SoporteIA0000001 --active=true
   docker compose restart n8n
   ```
3. En el editor vas a ver el flujo **«Soporte con IA: clasificar y derivar correos»**. Jira, Slack, HubSpot y Gmail son nodos de código simulados: reemplázalos por los nodos reales cuando tengas credenciales de prueba.

### 6. Conectar el portafolio
En `index.html` (en la raíz del repo), pon la URL de la API en esta línea:
```html
<meta name="demo-api" content="https://api.203-0-113-10.sslip.io">
```
Sube el cambio. GitHub Pages lo publica en uno o dos minutos y cada simulador muestra **«Conectado a modelos reales»**. Si el backend se cae o se acaba la cuota, el portafolio vuelve solo a la simulación.

## Operación

```bash
docker compose logs -f api litellm n8n   # registros
docker compose pull && docker compose up -d   # actualizar imágenes
```
- Para ver el gasto de LiteLLM, abre un túnel SSH (`ssh -L 4000:localhost:4000` y agrega `ports: ["127.0.0.1:4000:4000"]` al servicio litellm) y entra a `http://localhost:4000/ui` con la `LITELLM_MASTER_KEY`.
- Si Google o Groq retiran un modelo, cambia `CHAT_*_MODEL` en `.env` y corre `docker compose up -d`.
- La imagen de LiteLLM está fijada a una versión probada (1.115.0). Para cambiarla, define `LITELLM_IMAGE` en `.env`.

## Seguridad

- LiteLLM, Qdrant y Postgres no tienen puertos públicos.
- Los webhooks de n8n están bloqueados desde internet; solo la API los llama por la red interna, con `INTERNAL_TOKEN`.
- La API solo acepta llamadas desde el origen del portafolio (CORS), limita el largo de cada texto y aplica cuotas por IP.
- `.env` está en `.gitignore`: nunca lo subas.

## Pruebas

```bash
cd api
pip install -r requirements.txt pytest
pytest -q
```
Las pruebas simulan LiteLLM y n8n y usan Qdrant en memoria, así que no gastan cuota.
