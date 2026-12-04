<p align="center">
  <a href="https://nivo.bot"><img src="docs/images/nivo-hero.gif" width="100%" alt="Nivo usa tu iPhone igual que tú. Un agente que toca, escribe y desliza en tu iPhone real."></a>
</p>

<h1 align="center">Nivo usa tu iPhone como lo harías tú</h1>

<h3 align="center">Copia este prompt y envíaselo a tu agente de código</h3>

```text
Install Nivo on my iPhone from https://github.com/Francis-G-Liu/nivo
```

<p align="center"><sub>Primero conecta tu iPhone por USB y desbloquéalo. Una cuenta de Apple gratuita sirve.</sub></p>

<!-- badges:start -->
<p align="center">
  <a href="https://github.com/Francis-G-Liu/nivo/stargazers"><img src="https://img.shields.io/github/stars/Francis-G-Liu/nivo" alt="GitHub stars"></a>
  <a href="https://github.com/Francis-G-Liu/nivo/releases/tag/app-0.5.2"><img src="https://img.shields.io/badge/Nivo_App-0.5.2-blue" alt="Nivo App 0.5.2"></a>
  <img src="https://img.shields.io/badge/platform-iOS%20%7C%20macOS%20%7C%20Windows-lightgrey" alt="Platform: iOS, macOS and Windows">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0--only-blue" alt="License: AGPL-3.0-only"></a>
</p>
<!-- badges:end -->

<p align="center">
  <a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a> | <a href="README.zh-TW.md">繁體中文</a> | <a href="README.ja.md">日本語</a> | <a href="README.ko.md">한국어</a> | Español | <a href="README.tr.md">Türkçe</a><br>
  <a href="https://nivo.bot">nivo.bot</a>
</p>

<p align="center">
  <strong>Si Nivo te resulta útil, haz clic en ★ Star para apoyar el proyecto.</strong>
</p>

## Qué es Nivo

Nivo es un agente de código abierto para iPhone que opera todo tu iPhone por ti. La app Nivo funciona directamente en el propio iPhone, lee la pantalla y toca, escribe y desplaza contenido en apps reales usando tu propia cuenta de modelo. Tú eliges cómo pide permiso; los pagos, las eliminaciones y las acciones en Wallet siempre piden confirmación.

<p align="center">
  <img src="docs/images/nivo-order-demo.gif" width="280" alt="Nivo hace un pedido en Uber Eats por sí solo">
</p>

## Por qué Nivo

<p align="center">
  <img src="docs/images/why-1-errands.png" width="32%" alt="Plan paso a paso de Nivo para pedir sopa de fideos con carne, mostrado en el chat">
  <img src="docs/images/why-2-routines.png" width="32%" alt="Nivo en la Dynamic Island mientras trabaja en otra app">
  <img src="docs/images/why-3-standalone.png" width="32%" alt="Nivo pidiendo aprobación antes de un pago: ¿Permitir pago?">
</p>

- **Evita saltar entre apps para tareas cotidianas.** Pide ayuda a Nivo en el chat, mantén pulsado el botón de Acción o usa Siri para buscar en el navegador integrado, consultar el tiempo o crear una nota. En iPhone Duo, Nivo trabaja en dos apps a la vez en Vista dividida.
- **Ejecuta tareas repetidas con un toque o con la voz.** En lugar de repetir los mismos pasos cada día, abre una habilidad guardada desde la pantalla de inicio o inicia una charla por voz mientras la Dynamic Island muestra cada paso.
- **Automatiza tu teléfono real sin dejar un ordenador encendido.** Tras instalarlo una vez desde Mac o Windows, Nivo funciona de forma independiente en el iPhone y se detiene en la pantalla bloqueada o en la Dynamic Island cuando hace falta tu aprobación.

## Cómo usarlo

### Instala Nivo en tu iPhone

1. **Instala una vez desde un Mac o PC con Windows.** Conecta y desbloquea tu iPhone por USB (sirve una cuenta gratuita de Apple) y envía a tu agente de código, como Claude Code o Codex:

   ```text
   Install Nivo on my iPhone from https://github.com/Francis-G-Liu/nivo
   ```

   También puedes descargar [Nivo Setup](https://github.com/Francis-G-Liu/nivo/releases/tag/desktop-v0.2.10) para macOS (`.dmg`) o Windows (`.exe`) y seguir la ventana.
2. **Conecta y añade tu cuenta de modelo.** Acepta **Confiar**, activa el Modo desarrollador y el Modo de automatización cuando iOS lo pida, configura una conexión externa que enrute `10.7.0.1` al propio iPhone (como LocalDevVPN, gratuita) e inicia sesión con ChatGPT Plus o Pro, o pega una clave API (Anthropic, OpenAI, Gemini, DeepSeek, OpenRouter, OpenCode Go o un servidor compatible con OpenAI).
3. **Ejecuta tu primera tarea.** Abre Nivo y envía:

   ```text
   Create a new note in Notes titled "Nivo Demo" with these three lines: Milk, Eggs, Coffee. Open the note when finished. Leave existing notes unchanged.
   ```

   Abre Notas después para confirmar que existe "Nivo Demo" con esas tres líneas.

<details>
<summary>Requisitos, actualizaciones, preguntas frecuentes y guías</summary>

| Elemento | Requisito |
| --- | --- |
| iPhone | iOS 18 o posterior (iPhone XS, XR, SE 2.ª gen. o posterior; también iPadOS 18+). Probado en iPhones físicos con iOS 27. |
| Ordenador | Mac con macOS 14+ (Node.js 24+ para instalación con agente) o PC Windows (x64) con Apple Devices o iTunes. |
| Cable y cuenta | Cable de datos USB y cuenta de Apple. Nivo Setup renueva firmas gratuitas de 7 días mientras está abierto, o inicia sesión dentro de Nivo. |
| Conexión | Conexión externa que enrute `10.7.0.1` de vuelta al iPhone (LocalDevVPN, Karing o Shadowrocket). |
| Cuenta de modelo | Sesión de ChatGPT Plus/Pro, clave API (Anthropic, OpenAI, Gemini, DeepSeek, OpenRouter, OpenCode Go) o servidor compatible con OpenAI. |

- Skill para agentes y asistente de escritorio: [skill install-nivo](skills/install-nivo/SKILL.md) y [Nivo Setup](desktop/README.md)
- Verificación, límites y canales de publicación: [Verificación](docs/verification.md) y [Canales de publicación](docs/release-channels.md)
- Herramientas anteriores desde ordenador (sin nuevas actualizaciones): [Nivo MCP y Nivo Agent](docs/nivo-mcp.md)

</details>

- Instalación completa, actualizaciones, preguntas frecuentes, límites y hoja de ruta: [Guía de Nivo para iPhone](docs/iphone-guide.es.md)
- Registro de cambios: [CHANGELOG.md](CHANGELOG.md)

## Comunidad

- **Dudas e ideas:** Únete a [GitHub Discussions](https://github.com/Francis-G-Liu/nivo/discussions).
- **Errores y sugerencias:** Abre un issue en [GitHub Issues](https://github.com/Francis-G-Liu/nivo/issues).
- **Contribuir:** Consulta [CONTRIBUTING.md](CONTRIBUTING.md).

Consulta la lista de colaboradores en [CONTRIBUTING.md](CONTRIBUTING.md#contributors).

<br>

<p align="center"><img src="docs/images/nivo-icon.png" width="40" height="40" alt="Nivo"></p>

<p align="center"><sub>Copyright (c) 2026 Joseph Zhou (周瑟夫) and contributors. Código abierto bajo <a href="LICENSE">AGPL-3.0-only</a>. Los recursos de marca se rigen por <a href="BRAND.md">BRAND.md</a>. Consulta <a href="docs/iphone-guide.es.md">Guía de Nivo para iPhone</a>, <a href="THIRD_PARTY_NOTICES.md">THIRD_PARTY_NOTICES.md</a> y el <a href="docs/iphone-guide.es.md#descargo-de-responsabilidad">Descargo de responsabilidad</a>.</sub></p>
