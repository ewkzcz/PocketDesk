# PocketDesk

[简体中文](README.zh.md) · [English](README.md) · [العربية](README.ar.md) · [Français](README.fr.md) · [Русский](README.ru.md) · [日本語](README.ja.md)

**En pocas palabras:** usa desde un teléfono Android las herramientas de programación con IA que se ejecutan en tu Mac, con una interfaz de chat.

**Conexión:** red local o acceso remoto mediante Tailscale.

**Funciones principales:**

1. Usa Claude Code, Codex, Pi y DSH desde el teléfono.
2. Cambia de proveedor, modelo y skill con los perfiles de CC Switch que ya existen en el ordenador.
3. Explora archivos y carpetas del ordenador, lee documentos y haz ediciones sencillas.
4. Transfiere archivos entre dispositivos y envía una captura del ordenador con un toque.
5. Lee Markdown, Mermaid, PPT, DOCX, fórmulas y tablas anchas en la aplicación.
6. Usa asistentes predefinidos, favoritos, portapapeles y biblioteca de prompts.
7. Elige un tema y un avatar distinto para ti y cada IA.

El acceso remoto usa Tailscale. Si Clash Verge está en modo TUN, desactiva **Use Tailscale DNS settings** en Tailscale para que el tráfico DNS permanezca dentro del proxy.

<img src="assets/es/phone-sessions.webp" width="240" alt="Lista de chats"> <img src="assets/es/phone-chat.webp" width="240" alt="Chat, cambios y aprobaciones"> <img src="assets/es/phone-preset.webp" width="240" alt="Asistente predefinido">

## 1. Cómo funciona

### 1.1 Ordenador y teléfono

Las herramientas de programación con IA se ejecutan en el ordenador y allí leen o modifican los archivos. El teléfono envía mensajes, muestra resultados y gestiona las solicitudes de aprobación.

- **Servicio de escritorio:** permanece activo en segundo plano. Inicia Claude Code, Codex, Pi o DSH cuando se solicita, transmite respuestas, llamadas a herramientas y cambios, y ofrece acceso y transferencia de archivos.
- **Aplicación móvil:** se comunica con el servicio de escritorio mediante una conexión cifrada. El emparejamiento guarda la huella del certificado del ordenador y la comprueba en las conexiones siguientes.

### 1.2 Acceso remoto

Si ambos dispositivos están en la misma Wi-Fi, se conectan por la red local. En redes distintas, Tailscale los conecta mediante una red virtual privada.

Tailscale asigna direcciones estables `100.x.x.x` y cifra el tráfico con WireGuard. Se conecta directamente cuando puede. Si necesita un relé, este solo transmite datos cifrados. PocketDesk no necesita IP pública, abrir puertos del router ni un servidor alojado.

Instala Tailscale en ambos dispositivos, inicia sesión con la misma cuenta y déjalo activo.

| Dispositivo | Descarga |
| --- | --- |
| Teléfono Android | [Tailscale para Android](https://github.com/tailscale/tailscale-android) o busca Tailscale en Google Play |
| Mac | [Tailscale para Mac](https://tailscale.com/download/mac) |

Consulta el estado en **Yo → Conexión remota**.

## 2. Capturas de pantalla

Las capturas usan datos de demostración. Los proveedores, direcciones IP y nombres de equipos están anonimizados o sustituidos. Se muestran con el tema oscuro de Claude.

### 2.1 Chats y sesiones

El menú «+» permite crear sesiones con herramientas instaladas, sesiones sin aprobación, terminales y asistentes predefinidos. También permite reanudar una sesión del ordenador, capturar su pantalla o emparejar un teléfono.

<img src="assets/es/phone-sessions.webp" width="240" alt="Lista de chats"> <img src="assets/es/phone-new-menu.webp" width="240" alt="Menú para crear chats"> <img src="assets/es/phone-chat.webp" width="240" alt="Chat, cambios y aprobaciones">

El panel de entrada incluye fotos, cámara, archivos, prompts, selección de modelo y proveedor, y Skills. Escribe una barra para ver los comandos disponibles.

<img src="assets/es/phone-chat-panel.webp" width="240" alt="Panel de entrada"> <img src="assets/es/phone-chat-slash.webp" width="240" alt="Comandos slash"> <img src="assets/es/phone-diff.webp" width="240" alt="Diferencias línea por línea">

Cada sesión puede tener nombre, notificaciones, modelo, proveedor, skills y carpeta de trabajo propios.

<img src="assets/es/phone-settings.webp" width="240" alt="Ajustes de sesión"> <img src="assets/es/phone-provider.webp" width="240" alt="Selección de proveedor"> <img src="assets/es/phone-skills.webp" width="240" alt="Skills">

### 2.2 Contactos y asistentes predefinidos

Contactos muestra las herramientas de IA instaladas y los asistentes incluidos. Elige un Agent, configura sus parámetros y empieza a conversar. Puedes editar los prompts predefinidos o restaurarlos.

<img src="assets/es/phone-contacts.webp" width="240" alt="Contactos"> <img src="assets/es/phone-preset.webp" width="240" alt="Parámetros y prompt del asistente"> <img src="assets/es/phone-preset-chat.webp" width="240" alt="Chat con asistente predefinido">

### 2.3 Descubrir

Archivos, transferencias, portapapeles, favoritos, prompts y capturas del ordenador están agrupados en **Descubrir**.

<img src="assets/es/phone-discover.webp" width="240" alt="Descubrir"> <img src="assets/es/phone-files.webp" width="240" alt="Archivos del espacio de trabajo"> <img src="assets/es/phone-file-menu.webp" width="240" alt="Acciones de archivo">

<img src="assets/es/phone-transfer.webp" width="240" alt="Transferencias"> <img src="assets/es/phone-clip.webp" width="240" alt="Portapapeles"> <img src="assets/es/phone-fav.webp" width="240" alt="Favoritos">

<img src="assets/es/phone-prompt.webp" width="240" alt="Biblioteca de prompts">

### 2.4 Documentos

<img src="assets/es/phone-docx.webp" width="240" alt="Vista previa de Word"> <img src="assets/es/phone-xlsx.webp" width="240" alt="Vista previa de Excel">

<img src="assets/es/phone-md.webp" width="240" alt="Lector Markdown"> <img src="assets/es/phone-md-outline.webp" width="240" alt="Esquema Markdown">

### 2.5 Conexión y ajustes

<img src="assets/es/phone-me.webp" width="240" alt="Yo"> <img src="assets/es/phone-computers.webp" width="240" alt="Ordenadores emparejados"> <img src="assets/es/phone-remote.webp" width="240" alt="Conexión remota">

<img src="assets/es/phone-security.webp" width="240" alt="Seguridad"> <img src="assets/es/phone-transfer-settings.webp" width="240" alt="Ajustes de transferencia"> <img src="assets/es/phone-terminal.webp" width="240" alt="Terminal">

<img src="assets/es/phone-mermaid.webp" width="240" alt="Diagrama Mermaid en un chat">

### 2.6 Apariencia y temas

Elige uno de los ocho estilos en **Yo → Apariencia**.

<img src="assets/es/phone-appearance.webp" width="240" alt="Estilos de apariencia">

### 2.7 Aplicación de escritorio

<img src="assets/es/desktop-chat.webp" width="800" alt="Chat de escritorio">

<img src="assets/es/desktop-mermaid.webp" width="800" alt="Diagrama Mermaid de escritorio">

<img src="assets/es/desktop-new-menu.webp" width="800" alt="Menú para crear chats en escritorio">

La aplicación de escritorio también incluye contactos, asistentes predefinidos y una caja de herramientas con portapapeles, favoritos, prompts y archivos del espacio de trabajo.

<img src="assets/es/desktop-preset.webp" width="800" alt="Asistente predefinido de escritorio">

<img src="assets/es/desktop-clip.webp" width="800" alt="Portapapeles de escritorio">

<img src="assets/es/desktop-fav.webp" width="800" alt="Favoritos de escritorio">

<img src="assets/es/desktop-prompt.webp" width="800" alt="Prompts de escritorio">

<img src="assets/es/desktop-workspace.webp" width="800" alt="Archivos del espacio de trabajo en escritorio">

Usa el menú contextual para archivos y carpetas. El terminal se ejecuta directamente en el ordenador.

<img src="assets/es/desktop-file-menu.webp" width="800" alt="Menú contextual de archivo">

<img src="assets/es/desktop-terminal.webp" width="800" alt="Terminal de escritorio">

### 2.8 Ajustes de escritorio

<img src="assets/es/desktop-settings-overview.webp" width="800" alt="Resumen de ajustes">

<img src="assets/es/desktop-settings-permissions.webp" width="800" alt="Permisos">

<img src="assets/es/desktop-settings-pair.webp" width="800" alt="Emparejamiento">

<img src="assets/es/desktop-settings-transfer.webp" width="800" alt="Transferencias">

<img src="assets/es/desktop-settings-security.webp" width="800" alt="Seguridad">

<img src="assets/es/desktop-settings-appearance.webp" width="800" alt="Apariencia y temas">

## 3. Funciones

### 3.1 Usa varias herramientas de programación con IA

| Herramienta | Funciones |
| --- | --- |
| Claude Code | Chat, aprobación de cada acción, selección de modelo y proveedor, skills y reanudación de sesiones del ordenador |
| Codex | Las mismas funciones de sesión que Claude Code |
| Pi | Chat, aprobación de comandos desde el teléfono y selección de modelo |
| DSH (DeepSeek Harness) | Chat y selección de modelo |

También puedes crear sesiones sin aprobación. Claude Code omite las confirmaciones. Codex funciona sin aprobaciones y sin su sandbox.

### 3.2 Sigue el trabajo desde el teléfono

- **Tarjetas de aprobación:** permite o rechaza cambios de archivos y comandos, o elige **Permitir siempre en esta sesión**.
- **Cambios de este turno:** consulta archivos modificados y líneas añadidas o eliminadas. Abre un archivo para ver las diferencias línea por línea. Se incluyen cambios de comandos, scripts, archivos fuera del espacio de trabajo y texto en Word, PowerPoint y Excel.
- **Notificaciones:** recibe avisos cuando se necesita aprobación o termina una tarea. Al abrir el aviso se muestra la sesión. Si el teléfono está desconectado, ntfy o Bark puede enviar alertas sin incluir código ni prompts.

### 3.3 Cambia modelos y proveedores por sesión

- Elige un modelo para cada sesión o escribe uno manualmente.
- Si el ordenador usa [CC Switch](https://github.com/farion1231/cc-switch), las sesiones de Claude Code y Codex pueden elegir un proveedor, como DeepSeek o una pasarela. PocketDesk lee el perfil guardado de CC Switch y lo aplica solo a esa sesión, sin cambiar los ajustes globales.
- Consulta, activa o desactiva skills instalados de Claude Code y Codex. Los seleccionados se usan con el siguiente mensaje.
- Reanuda en el teléfono sesiones de Claude Code o Codex del ordenador. Los mensajes nuevos del ordenador se sincronizan al abrir la sesión.

### 3.4 Explora los archivos del ordenador

- **Espacio de trabajo:** añade carpetas para explorar, buscar, subir, crear y editar archivos desde el teléfono.
- **Este ordenador:** busca archivos en los discos del ordenador.
- **Teléfono:** añade una carpeta del teléfono como espacio de trabajo que también se puede administrar desde el escritorio.

### 3.5 Lee documentos en el teléfono

| Formato | Vista |
| --- | --- |
| Markdown | Lectura con formato, diagramas Mermaid, tablas anchas con desplazamiento horizontal y fórmulas |
| PowerPoint | Conserva el diseño, fuentes y colores del original |
| Word y Excel | Vista integrada con títulos, tablas, imágenes y hojas |
| PDF e imágenes | Vista integrada |
| TXT | Lector de libros con capítulos, paginación, tipografía serif y tres colores de página |

Los bloques de código y diagramas Mermaid de los chats se pueden representar, ampliar, acercar y guardar como imágenes.

Fija archivos desde su visor o carpetas desde la lista. Los elementos fijados aparecen en **Gestión de archivos** en la página de chats. Abre el archivo o entra en la carpeta. Agrupa chats por proyecto o fecha, ordénalos por última modificación y consulta el nombre del proyecto y el resumen del mensaje.

El documento se abre sin el chat. Selecciona **Preguntar a este documento** para abrir su página de chat de IA independiente y vuelve al documento cuando quieras. Cada documento tiene su propio historial. Crea, renombra, cambia o elimina chats y establece un límite de 1 a 50 turnos.

Configura Document AI en **Yo → Document AI** en el teléfono, **Ajustes → Document AI** en el ordenador o en el menú del chat del documento. Escribe un modelo o elige un perfil de CC Switch y confirma antes de aplicarlo. Se admiten Chat Completions, Responses y Anthropic Messages. Con **Conectar al modelo desde el teléfono**, el teléfono envía el texto extraído y la pregunta directamente a un endpoint HTTPS. La clave permanece en el teléfono y el historial se sincroniza con el ordenador. Las respuestas se muestran a medida que llegan y el razonamiento devuelto se puede desplegar por separado. Las imágenes y documentos escaneados necesitan texto extraíble.

### 3.6 Conéctate al ordenador

- **Red local:** empareja mediante un código QR con ambos dispositivos en la misma Wi-Fi.
- **Tailscale:** instálalo en ambos dispositivos e inicia sesión con la misma cuenta. PocketDesk prueba primero la red local y luego Tailscale.
- **Dirección manual:** introduce la dirección de conexión del ordenador.

El emparejamiento comprueba la huella del certificado del ordenador. La aplicación la verifica en cada conexión. Puedes activar el desbloqueo por huella o rostro.

### 3.7 Transfiere archivos

Envía texto, imágenes y archivos entre el teléfono y el ordenador. Las transferencias grandes usan fragmentos paralelos y se reanudan tras un corte de red o el reinicio de la aplicación. Los archivos recibidos se organizan en carpetas por fecha.

En el menú del Asistente de transferencia, elige **Borrar historial de transferencias** para borrar los registros de chat de todos los dispositivos emparejados. Los archivos ya enviados o recibidos se conservan.

### 3.8 Pestañas principales

| Pestaña | Funciones |
| --- | --- |
| Mensajes | Lista de chats y menú «+» para crear sesiones |
| Contactos | Herramientas de IA (Claude Code, Codex, Pi y DSH) y asistentes predefinidos |
| Descubrir | Archivos, transferencias, portapapeles, favoritos, prompts y capturas del ordenador |
| Yo | Conexión con el ordenador, espacios de trabajo, seguridad, apariencia y registros |

### 3.9 Contactos y asistentes predefinidos

Los asistentes predefinidos incluyen un prompt de sistema que puede usar cualquier Agent. Los asistentes incluidos cubren traducción, OCR, edición, resumen, revisión de código y mejora de prompts. También puedes crear los tuyos.

- **Elegir Agent:** selecciona un Agent instalado en el ordenador antes de empezar el chat.
- **Parámetros:** los valores se insertan en el prompt y se envían antes de tu mensaje en cada turno.
- **OCR:** envía una imagen o escaneo en el chat. El Agent lo lee y devuelve el texto reconocido.

### 3.10 Favoritos, portapapeles y prompts

Estos elementos se guardan en el ordenador y se comparten entre el teléfono y el escritorio. Los cambios se sincronizan entre ambos.

- **Favoritos:** guarda un mensaje o añade un elemento manualmente. Busca, fija y renombra elementos.
- **Portapapeles:** mueve texto, imágenes y archivos entre dispositivos. Cada elemento puede ocupar hasta 25 MB. Se conservan los 200 más recientes y los fijados. En el escritorio, pega una imagen o arrastra un archivo.
- **Prompts:** guarda y organiza prompts, y añade uno al campo de chat desde el menú «+».

### 3.11 Temas, avatares e idiomas

Elige WeChat, Codex, QQ, Claude, Glacier Glass, Aurora, Neo-Brutalism o Paper. Cada estilo tiene modo claro y oscuro. Define un avatar para ti y otro para cada IA.

En **Apariencia**, las aplicaciones móvil y de escritorio admiten chino simplificado, inglés, árabe, francés, ruso, español y japonés.

## 4. Instalación y uso

### 4.1 Plataformas compatibles

| Dispositivo | Plataforma |
| --- | --- |
| Teléfono | Android 8.0 o posterior |
| Ordenador | macOS Intel y Apple silicon. Windows aún no está adaptado. |

Instala en el ordenador al menos una herramienta de IA compatible. PocketDesk detecta Claude Code, Codex, Pi y DSH automáticamente.

### 4.2 Compilar desde el código fuente

Instala Go y Flutter, y ejecuta:

```bash
# Aplicación macOS. Salida: server/dist/. Añade --install para instalarla en Applications.
scripts/package-mac.sh

# APK de Android separados por arquitectura de CPU. Salida: app/build/app/outputs/flutter-apk/
scripts/build-apk.sh
```

### 4.3 Emparejar y empezar

1. Abre PocketDesk en el ordenador y elige **Emparejar un teléfono** para mostrar un código QR.
2. Escanéalo con la aplicación del teléfono y pulsa **Permitir** en el ordenador.

Para el acceso remoto, instala Tailscale en el Mac y en el teléfono e inicia sesión con la misma cuenta.

## 5. Notas

Si Clash Verge usa el modo TUN, desactiva **Use Tailscale DNS settings** en Tailscale del ordenador.

Si no lo haces, las consultas DNS y parte del tráfico pueden evitar Clash y salir del proxy residencial, exponiendo tu ubicación de red real.

| Dispositivo | Acción |
| --- | --- |
| Mac | Pulsa el icono de Tailscale en la barra de menús y desactiva **Use Tailscale DNS settings**. |
| Android | Si el teléfono también usa un proxy, desactiva **Use Tailscale DNS** en los ajustes de Tailscale. |

## 6. Comunidad

[LINUX DO](https://linux.do/) es una comunidad para hablar de desarrollo, proyectos de código abierto y herramientas de IA. Gracias a sus miembros por compartir ideas y comentarios sobre herramientas abiertas y flujos de trabajo con Agent.

## 7. Licencia

MIT. Consulta [LICENSE](LICENSE).
