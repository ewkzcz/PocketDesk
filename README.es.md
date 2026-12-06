# PocketDesk

[简体中文](README.zh.md) · [English](README.md) · [العربية](README.ar.md) · [Français](README.fr.md) · [Русский](README.ru.md) · [日本語](README.ja.md)

**Controla desde tu teléfono Android las herramientas de programación con IA de tu Mac, con la naturalidad de un chat.**

PocketDesk lleva Claude Code, Codex, Pi, DSH y Antigravity a tu teléfono. El trabajo se ejecuta en el ordenador; tú lees la salida en directo, apruebas acciones, revisas cambios y recibes notificaciones desde cualquier lugar.

No se limita a agrupar las ventanas de chat de varios agentes: también lleva al teléfono los archivos, la pantalla, el portapapeles y los documentos del ordenador.

<img src="assets/es/phone-chat.webp" width="260" alt="Chat de PocketDesk en el teléfono">

## 1. Aspectos destacados

1. **Varios agentes locales presentados como contactos** — Claude Code, Codex, Pi, DSH y Antigravity tienen avatar, chat, fijado, silencio y asistentes predefinidos. No es solo varias ventanas de chat en una lista.
2. **Gestiona todos los archivos del ordenador desde el teléfono** — explora espacios de trabajo y todo el disco, busca, sube, edita, mueve, elimina a la papelera y abre o muestra archivos en el ordenador. No se limita a enviar adjuntos.
3. **Controla el ordenador desde cualquier lugar** — ve y opera la pantalla en directo con panel táctil, teclado y atajos; cambia de ventana, busca y abre aplicaciones, envía capturas al teléfono.
4. **Una caja de herramientas completa entre dispositivos** — favoritos, portapapeles (texto, imágenes, archivos; 25 MB cada uno, 200 elementos, fijables), biblioteca de prompts, transferencias y capturas con un toque, compartidos entre teléfono y escritorio.
5. **Los documentos no solo se ven: se les pregunta** — Word, Excel, PowerPoint, PDF, imágenes y escaneos se abren en la app, y cada documento tiene su propio chat de IA; los escaneos pasan por OCR.
6. **El flujo completo del agente** — aprobaciones acción por acción, diffs línea a línea, cola editable, interrupción y reintento, notificaciones de fin y reanudación de sesiones iniciadas en el ordenador.
7. **Modelo, proveedor y skills por sesión** — lee los perfiles de CC Switch del ordenador, sin volver a iniciar sesión ni introducir claves; cada sesión tiene su propia configuración.
8. **Aspecto de app cotidiana, no de herramienta de operaciones** — ocho temas (WeChat, QQ, Codex, Claude, Cursor, IntelliJ IDEA, iOS, GitHub), claro y oscuro, avatar por IA, siete idiomas.
9. **Asistentes predefinidos como contactos listos para usar** — roles integrados de traducción, OCR, pulido, resumen, revisión de código y mejora de prompts que puedes asignar a cualquier agente o crear tú mismo.
10. **Escritorio y teléfono al mismo nivel** — no es un mando para el teléfono más una web en el escritorio; ambos gestionan sesiones, archivos, documentos, favoritos, portapapeles y ajustes de IA.

## 2. En qué se diferencia

| App móvil agregadora multiagente habitual | PocketDesk |
| --- | --- |
| Varias ventanas de chat de agentes en una lista | Los agentes son contactos, con avatar, fijado, silencio y asistentes predefinidos |
| Sobre todo mensajes y respuestas; aprobaciones y diffs superficiales | Aprobaciones, diffs línea a línea, cola editable, interrupción y reintento, notificaciones, reanudación de sesión del escritorio |
| Los archivos se envían como adjuntos; las carpetas del ordenador no se ven | Explorar, buscar, subir, editar, mover, eliminar y papelera en todo el ordenador |
| El ordenador solo ejecuta agentes | Pantalla en directo y panel táctil, atajos de teclado, cambio de ventana, búsqueda de apps, capturas, terminal |
| Tras editar la web, hay que abrir el navegador y buscarla | La app abre sola la página modificada y conserva sesión y caché, con pantalla completa y código fuente |
| Los documentos son adjuntos; preguntar exige copiar y pegar | Chat de IA por documento, OCR para escaneos, Office/PDF/imágenes en su sitio |
| Favoritos, portapapeles y prompts suelen faltar | Los tres, compartidos entre teléfono y escritorio; portapapeles 25 MB, 200 elementos, fijable |
| Interfaz de herramienta para desarrolladores | Ocho temas (WeChat, QQ, Claude y más), avatares de IA, siete idiomas |
| Cambiar de proveedor exige otro inicio de sesión o clave | Lee CC Switch del ordenador y cambia modelo, proveedor y skills por sesión |
| Depende de un relé en la nube o una dirección pública | Local primero, QR en la LAN, Tailscale en remoto, sin IP pública ni redirección de puertos |

## 3. Funciones

### 3.1 Varios agentes

- Compatible con Claude Code, Codex, Pi, DSH y Antigravity, con detección automática de las herramientas instaladas.
- Hay sesiones normales y sesiones sin aprobación; cuando quieras delegar, deja que un agente trabaje sin pausas.
- Retoma una sesión empezada en el ordenador. Los mensajes nuevos del ordenador se completan al abrirla en el teléfono.

### 3.2 Un flujo completo

- **Aprobaciones:** los cambios de archivos y las ejecuciones de comandos llegan como tarjetas al teléfono. Permite, rechaza o permite siempre en esta sesión.
- **Cambios:** cada turno lista los archivos modificados con las líneas añadidas y eliminadas. Abre uno para ver el diff línea a línea. Se incluyen archivos generados por scripts, archivos fuera del espacio de trabajo y cambios de texto dentro de documentos de Office.
- **Notificaciones:** avisos cuando se necesita aprobación o termina una tarea. Si el teléfono está sin conexión, ntfy o Bark pueden entregarlos sin código ni prompts.
- **Cola:** sigue enviando mientras se ejecuta el turno anterior; edita, cancela o fuerza un mensaje en cola.
- **Interrumpir y reintentar:** detén la tarea actual en cualquier momento o vuelve a lanzarla tras un fallo.

### 3.3 Modelo y proveedor por sesión

- Elige un modelo para cada sesión o escribe un nombre de modelo manualmente.
- Cuando se usa CC Switch en el ordenador, las sesiones de Claude Code y Codex pueden cambiar de proveedor por separado, por ejemplo a DeepSeek o a una pasarela. El cambio solo afecta a esa sesión.
- Consulta, activa o desactiva las skills instaladas; las seleccionadas se aplican al siguiente mensaje.

### 3.4 Archivos y transferencias

- **Espacios de trabajo:** añade carpetas del ordenador y explora, busca, crea, sube, edita, mueve y elimina a la papelera desde el teléfono.
- **Este ordenador:** explora y busca en todo el disco, y abre o muestra archivos en el ordenador.
- **Espacio de trabajo del teléfono:** convierte una carpeta del teléfono en un espacio de trabajo que el escritorio también puede gestionar.
- **Transferencias:** envía texto, imágenes y cualquier archivo en ambos sentidos. Los archivos grandes usan fragmentos en paralelo y se reanudan tras un corte de red o un reinicio. Los archivos recibidos se organizan en carpetas por fecha.
- **Capturas:** captura la pantalla del ordenador y envíala al teléfono con un toque.

### 3.5 Control remoto del ordenador

- **Pantalla y panel táctil:** ve la pantalla en directo, desplazamiento con un dedo, toque para clic izquierdo, dos dedos para clic derecho y desplazamiento.
- **Teclado y atajos:** escritura, combinaciones de teclas, copiar y pegar.
- **Ventanas y aplicaciones:** cambia de ventana y de pantalla, busca y abre aplicaciones instaladas.
- **Vista:** horizontal o vertical, zoom y actualización.
- **Terminal:** con la función de terminal activada, usa el terminal del ordenador desde el teléfono.

### 3.6 Documentos e IA documental

| Formato | Capacidades |
| --- | --- |
| Markdown | Lectura con formato, diagramas Mermaid, fórmulas, tablas anchas con desplazamiento horizontal, esquema |
| Word / Excel / PowerPoint | Vista dentro de la app que conserva títulos, tablas, imágenes, hojas y el diseño original |
| PDF / imágenes | Vista dentro de la app; el OCR extrae texto de PDF escaneados e imágenes |
| TXT | Lector de libros: capítulos, paginación, tipografía con serifas y tres colores de fondo |

- Los bloques de código y los diagramas Mermaid se pueden expandir, ampliar y guardar como imagen.
- Cada documento tiene su propio historial de chat. Crea, renombra, cambia o elimina chats, y limita el contexto a 1–50 turnos.
- La IA documental admite Chat Completions, Responses y Anthropic Messages. Escribe un modelo manualmente o elige un perfil de CC Switch.
- Con **Conexión directa al modelo desde el teléfono** activada, el teléfono envía el texto extraído y las preguntas directamente a un endpoint HTTPS. La clave se queda en el teléfono y el historial se sincroniza con el ordenador.

### 3.7 Vista previa automática del frontend

- Cuando un agente modifica HTML o un proyecto frontend, el servidor identifica el punto de entrada e inicia una vista previa.
- Tanto el teléfono como el escritorio la abren dentro de la app, nunca en un navegador externo.
- Las vistas previas usan una dirección estable, así que la sesión, localStorage y el estado de la página sobreviven al cambiar de pestaña.
- Incluye pantalla completa, salida de pantalla completa y cambio entre renderizado y código fuente. Los recursos solo se vuelven a descargar al refrescar explícitamente.

### 3.8 Asistentes predefinidos y herramientas de productividad

- Los asistentes integrados cubren traducción, OCR, pulido, resumen, revisión de código y mejora de prompts. También puedes crear los tuyos.
- Elige un agente instalado en el ordenador; los parámetros se insertan en su prompt de sistema.
- **Favoritos**, **portapapeles** y **biblioteca de prompts** viven en el ordenador y los comparten teléfono y escritorio. El portapapeles admite texto, imágenes y archivos, hasta 25 MB por elemento.
- Fija archivos o carpetas del espacio de trabajo para verlos en el grupo **Gestión de archivos** de la página de chat.

### 3.9 Apariencia, avatares e idiomas

- Ocho estilos de interfaz: WeChat, Codex, QQ, Claude, Cursor, IntelliJ IDEA, iOS y GitHub, cada uno en claro y oscuro.
- Define un avatar distinto para ti y para cada IA.
- Teléfono y escritorio admiten chino simplificado, inglés, árabe, francés, ruso, español y japonés.

## 4. Cómo funciona

Las herramientas de programación con IA siempre se ejecutan en el ordenador y leen o modifican sus archivos; el teléfono envía mensajes, muestra resultados y gestiona las aprobaciones.

- **Servicio de escritorio:** se ejecuta en segundo plano, inicia los agentes a petición, envía respuestas, llamadas de herramientas y cambios al teléfono, y ofrece acceso a archivos y transferencias.
- **App del teléfono:** se conecta al servicio mediante una conexión cifrada. El primer emparejamiento por QR guarda la huella del certificado del ordenador, que se comprueba en cada conexión posterior.
- **Acceso remoto:** se usa la red local cuando ambos dispositivos comparten Wi-Fi. Si no, Tailscale forma una malla privada, conectando directamente cuando es posible y retransmitiendo el tráfico cifrado cuando no.

## 5. Instalación y uso

### 5.1 Plataformas compatibles

| Dispositivo | Plataforma |
| --- | --- |
| Teléfono | Android 8.0 o posterior |
| Ordenador | macOS en Intel o Apple silicon. Windows aún no está adaptado. |

Instala al menos una herramienta de programación con IA compatible en el ordenador. PocketDesk la detecta automáticamente.

### 5.2 Compilar desde el código fuente

Instala Go y Flutter, y ejecuta:

```bash
# App de escritorio para macOS. Salida: server/dist/. Añade --install para instalarla en Aplicaciones.
scripts/package-mac.sh

# APK de Android separados por arquitectura de CPU. Salida: app/build/app/outputs/flutter-apk/
scripts/build-apk.sh
```

### 5.3 Emparejar y empezar

1. Abre PocketDesk en el ordenador y elige **Emparejar un teléfono** para mostrar un código QR.
2. Escanéalo con la app del teléfono y elige **Permitir** en el ordenador.

Para acceso remoto, instala Tailscale en el Mac y en el teléfono e inicia sesión con la misma cuenta.

## 6. Notas

Si Clash Verge usa el modo TUN en el ordenador, desactiva **Use Tailscale DNS settings** en Tailscale.

De lo contrario, las consultas DNS y parte del tráfico pueden saltarse Clash, salir del proxy y exponer tu ubicación de red real.

| Dispositivo | Acción |
| --- | --- |
| Mac | Haz clic en el icono de Tailscale de la barra de menús y desactiva **Use Tailscale DNS settings**. |
| Teléfono Android | Si el teléfono también usa un proxy, desactiva **Use Tailscale DNS** en los ajustes de Tailscale. |

## 7. Comunidad

[LINUX DO](https://linux.do/) es una comunidad para hablar de desarrollo, proyectos de código abierto y herramientas de IA. Gracias a sus miembros por compartir ideas y comentarios sobre herramientas abiertas y flujos de trabajo con Agent.

## 8. Licencia

MIT. Consulta [LICENSE](LICENSE).
