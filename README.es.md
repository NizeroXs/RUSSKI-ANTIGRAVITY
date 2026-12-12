<div align="center">

<h2>🍎 ¿Usas macOS o 🐧 Linux?</h2>

<p>
  <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">
    <img src="https://img.shields.io/badge/Descargar_para_macOS-SourceForge-0071E3?style=for-the-badge&logo=apple&logoColor=white" alt="Open Antigravity Patcher by AvenCores (SourceForge)" height="38">
  </a>
</p>

<p><sub><strong>🍎 macOS (Open Antigravity Patcher by AvenCores):</strong> el original en GitHub no está disponible actualmente (404), descárgalo en <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">SourceForge</a>.<br>Alternativas para Mac: <a href="https://github.com/RendeRR/antigravity-patcher">RendeRR</a> · <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher">QNIX-Dev</a> · <a href="https://github.com/pdnczone/open-antigravity-patcher">pdnczone</a> · <a href="https://github.com/cu-e/antigravity-region-fix">cu-e</a> · <a href="https://github.com/etosheartem/ag-repatch">ag-repatch</a></sub></p>

<p><sub><strong>🐧 Linux (los parcheadores más sencillos para omitir la restricción regional):</strong><br>
• <a href="https://github.com/dalroot/antigravity-cleaner"><strong>dalroot/antigravity-cleaner</strong></a> — binario listo para usar sin dependencias o instalación con un solo comando (<code>curl -fsSL https://raw.githubusercontent.com/dalroot/antigravity-cleaner/main/install.sh | bash</code>)<br>
• <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher"><strong>QNIX-Dev/eligibility-antigravity-patcher</strong></a> — script sencillo en Python sin bibliotecas de terceros (encuentra Antigravity automáticamente en el sistema)<br>
• <a href="https://github.com/RendeRR/antigravity-patcher"><strong>RendeRR/antigravity-patcher</strong></a> — un único script de Python (<code>python3 antigravity_patcher.py patch</code>)</sub></p>

</div>

<sub><em>Los proyectos indicados para macOS y Linux son desarrollos independientes de terceros.</em></sub>

<hr>

# Parche regional y traducción al ruso de Antigravity

[Русский](README.md) · [English](README.en.md) · [Беларуская](README.be.md) · [简体中文](README.zh-CN.md) · [فارسی](README.fa.md) · [العربية](README.ar.md) · [Español](README.es.md) · [한국어](README.ko.md) · [မြန်မာ](README.my.md) · [پښتو](README.ps.md)

Este paquete es compatible con **Antigravity App 2.40.0** en **Windows 10 y Windows 11 (x64)**. Puedes instalar solo el parche regional (`Patch`) o junto con la traducción al ruso de la interfaz (`Patch-RU`). El instalador tiene diseño **iOS 27 Liquid Glass** sobre un fondo OLED con planeta, detecta automáticamente la ubicación de Antigravity al iniciar (y muestra un menú para elegir la carpeta manualmente si no se encuentra) y admite reinstalación, cambio de variante (`Patch` ↔ `Patch-RU`) y reversión completa.

> **Para usuarios en países no admitidos:** normalmente se necesita una VPN funcional. En la lista oficial de Antigravity no figuran Rusia, Bielorrusia, China continental, Irán, Siria, Afganistán, Corea del Norte, Myanmar ni Cuba. Google verifica el país de la cuenta y la ubicación; el funcionamiento de la cuenta y las respuestas de los modelos dependen de la comprobación de Google. [Lista de Google](https://antigravity.google/docs/faq).

## Patrocinador

🌐 VPN para Gemini, NotebookLM y Antigravity. El servicio ofrece listas blancas (allowlists), múltiples servidores y soporte para cambiar la región de Epic Games Store. Su funcionamiento con Antigravity y los servicios mencionados ha sido verificado y está garantizado.

- [Abrir el bot de Telegram](https://t.me/Geodema_bot?start=p_aa8d022b)
- [Abrir el sitio de la VPN](https://magnit.help/paa8d022b)

## Qué archivo descargar

En **Assets** de cada versión hay **cuatro** archivos disponibles para **Windows 10 / 11**:

| Sistema | Solo parche regional | Parche e idioma ruso |
| --- | --- | --- |
| Windows 11 / 10 (x86-64 / AMD64) | `Antigravity-Patch-2.40.0-Windows-x64.zip` | `Antigravity-Patch-RU-2.40.0-Windows-x64.zip` |

No se requieren dependencias adicionales: todo lo necesario está incluido en el archivo ZIP.

## Instalación

1. Abre la [página de versiones](https://github.com/NizeroXs/antigravity-ru-patcher/releases/latest).
2. Descarga el archivo de **solo parche** (`Patch`) o **parche con traducción al ruso** (`Patch-RU`).
3. Cierra Antigravity.
4. **Extrae todo el ZIP** en una carpeta separada (clic derecho en el ZIP → **Extraer todo**).
5. Ejecuta **УСТАНОВИТЬ.vbs** desde la carpeta extraída. El instalador detectará automáticamente la carpeta de Antigravity (si no se encuentra, mostrará un menú para seleccionarla manualmente, o puedes usar **Выбрать…**). Pulsa **Установить**.
6. Cuando aparezca el mensaje de éxito, inicia Antigravity.

Google no incluye a Rusia, Bielorrusia ni Cuba entre los países admitidos. La VPN y este parche no son métodos oficiales y el acceso depende de las comprobaciones de cuenta y servicio de Google. [Preguntas frecuentes de Antigravity](https://antigravity.google/docs/faq).

## Restaurar los archivos originales

Cierra Antigravity, vuelve a abrir **УСТАНОВИТЬ.vbs** desde la carpeta extraída y pulsa **Восстановить**. Se usan copias de seguridad completas de los archivos originales creadas al instalar.

## Compatibilidad y verificación

- Los nombres de modelos (`Claude`, `Opus`, `Sonnet`, `Gemini`) se mantienen en inglés y se usa **«Оркестратор»**. El acceso a la cuenta y modelos **no está garantizado**.
- La herramienta integrada [`installer/Conflicts.ps1`](installer/Conflicts.ps1) (botón **«Старые моды…»**) detecta rastros conocidos de antiguos parches (AG Unlocker / reglas DNS NRPT / `AG_LS_PROXY` / bloque marcado de `hosts`), solicita confirmación explícita y crea copias de seguridad antes de eliminar nada; nunca toca VPN ni ajustes sin verificar.
- El parche en 2.40.0 sustituye **30 apariciones** de `ineligible` en `language_server.exe` por una cadena de igual longitud (no un único byte; algunas afectan a cuotas y planes, con posibles efectos aún no estudiados por completo); `Patch-RU` añade el diccionario y motor de traducción a `app.asar`. Sitios externos, complementos de terceros y mensajes del servidor pueden seguir en inglés.

## Créditos

Consulta la [página rusa](README.md#благодарности-и-исходные-проекты) para conocer los proyectos de origen, autores y licencias. Los textos de las licencias están en `localization/upstream`.
