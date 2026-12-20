# Portafolio de IA aplicada

Portafolio de Andrés Gatica Hernández, Arquitecto de Soluciones en TIER1. Incluye experiencia, certificaciones (NVIDIA, Huawei Cloud, Hitachi Vantara) y tres simuladores que corren en el navegador, sin dependencias ni build:

- **Asistente RAG**: busca en documentos internos (ficticios), arma el prompt con el contexto top-k y responde citando fuentes, o dice que no sabe cuando no hay contexto suficiente.
- **Automatización tipo n8n**: clasifica correos con un LLM y los deriva a respuesta automática (RAG), ticket en Jira o lead en HubSpot, con reintentos y error workflow.
- **LLM routing tipo LiteLLM**: reparte tráfico entre varios modelos con distintas estrategias de routing, reintentos y cooldown, y genera el `config.yaml` equivalente.

Las integraciones, latencias y costos son simulados.

## Ver en línea

https://pizzaconpalta.github.io/portafolio-ia/

## Ejecutar localmente

Abre `index.html` en el navegador. No necesita servidor.
