# iMac Monitor

Usa un **iMac de finales de 2015** (Intel) como monitor de un **Mac mini M4**.

| Equipo | App | Qué hace |
|---|---|---|
| Mac mini M4 | **Monitor Emisor** (barra de menús) | Crea una pantalla virtual (o duplica la principal), la captura a 60 fps y la comprime en HEVC/H.264 con el Media Engine del M4 |
| iMac 2015 | **Monitor Receptor** (pantalla completa) | Recibe el vídeo por la red y lo decodifica por hardware con mínima latencia |

## Por qué hace falta una app

El «Modo de pantalla de destino» (Target Display Mode), que permitía usar un iMac como monitor
con un cable, solo existe en iMac de 2009 a mediados de 2014. **El iMac de finales de 2015 no lo
tiene**, y tampoco puede recibir AirPlay a Mac (requiere iMac 2019 o posterior). Por eso la imagen
se envía como vídeo comprimido por la red, igual que hacen Luna Display o Duet.

## Requisitos

- **Mac mini M4** con macOS 14 Sonoma o posterior y las *Command Line Tools* (`xcode-select --install`)
  o Xcode, solo para compilar.
- **iMac finales de 2015** con macOS 14 Sonoma o posterior, instalado con **OpenCore Legacy Patcher**
  (por ejemplo **26 Tahoe**). Las herramientas de compilación actuales del Mac mini ya no permiten generar
  la versión Intel para macOS 12–13 (ver [iMac con Tahoe y OCLP](#imac-con-macos-tahoe-26-y-opencore-legacy-patcher)).
- Una conexión entre los dos, de mejor a peor:
  1. **Cable Thunderbolt** (puente Thunderbolt): cable Thunderbolt 4 en el mini + adaptador
     Apple *Thunderbolt 3 (USB-C) a Thunderbolt 2* + cable Thunderbolt 2 al iMac. Unos 10 Gb/s y la menor
     latencia. macOS crea solo la interfaz «Puente Thunderbolt».
  2. **Cable Ethernet** directo entre los dos o a través del router (1 Gb/s, de sobra).
  3. **Wi-Fi**: funciona, pero con más latencia y cortes; usa la calidad «Baja».

## Compilar (en el Mac mini)

```bash
cd imac2015
```

```bash
./build.sh
```

Genera en `build/`:

- `Monitor Emisor.app`: cópiala a `/Aplicaciones` del Mac mini.
- `Monitor Receptor.zip`: la app del iMac (binario universal Intel + Apple Silicon, macOS 14+).
  Pásala al iMac por AirDrop, un USB o una carpeta compartida y descomprímela en `/Aplicaciones`.

Las apps llevan una firma local (ad-hoc). En macOS 15 o posterior (también Tahoe en el iMac),
el clic derecho ▸ Abrir ya no basta: abre la app una vez, cierra el aviso y ve a *Ajustes del Sistema ▸
Privacidad y seguridad ▸ «Monitor Receptor» se ha bloqueado ▸ Abrir igualmente*. O, más rápido, quita la
cuarentena en el Terminal del iMac:

```bash
xattr -dr com.apple.quarantine "/Applications/Monitor Receptor.app"
```

## Uso

1. **En el iMac** abre *Monitor Receptor*. Se pone a pantalla completa y muestra «Esperando al Mac mini»
   con su nombre y sus direcciones IP.
2. **En el Mac mini** abre *Monitor Emisor*. Aparece un icono de pantalla en la barra de menús.
   - La primera vez macOS pide **Grabación de pantalla** y **Red local**: acepta los dos. Si rechazaste
     alguno, actívalo en *Ajustes del Sistema ▸ Privacidad y seguridad* y vuelve a abrir el Emisor.
3. El Emisor encuentra el iMac solo (Bonjour) y se conecta. Si no lo encuentra, usa
   **Conectar por dirección IP…** con la IP que muestra el iMac.
4. En modo **Pantalla extendida** el iMac aparece en *Ajustes del Sistema ▸ Pantallas* como un monitor
   más, con su resolución Retina (2560×1440 puntos = 5120×2880 píxeles en el de 27"). Ahí puedes
   colocarlo a la izquierda o derecha, o hacerlo pantalla principal.

### Menú del Emisor

| Opción | Efecto |
|---|---|
| iMac disponibles | Receptores encontrados en la red; haz clic para conectar |
| Conectar por dirección IP… | Conexión manual (puerto TCP 52100) |
| Modo ▸ Pantalla extendida | El iMac es un monitor adicional (o el único, si el mini no tiene otro) |
| Modo ▸ Duplicar la pantalla principal | El iMac muestra lo mismo que el monitor principal del mini |
| Calidad | Baja 15 · Media 35 · Alta 70 · Máxima 150 Mb/s (para 5K; se ajusta al tamaño del panel) |
| Usar siempre H.264 | Si el iMac muestra la imagen mal o en negro con HEVC |
| Resolución reducida | Envía como mucho 2560 px de ancho: menos carga si el iMac va justo (p. ej. con OCLP) |
| Conectar automáticamente | Se conecta al iniciar y reconecta cada 3 s si se corta |
| Abrir al iniciar sesión | Arranca el Emisor con el Mac mini |

### Teclas en el Receptor

- **⌘F**: entrar o salir de pantalla completa
- **⌘Q**: salir

El Receptor impide que el iMac apague la pantalla o entre en reposo mientras está abierto.

### Usar el Mac mini sin ningún otro monitor

Es posible: con *Abrir al iniciar sesión* y *Conectar automáticamente* activados, al encender el mini el
Emisor crea la pantalla virtual y el iMac pasa a ser su único monitor. Además:

- Activa el inicio de sesión automático del mini (*Ajustes del Sistema ▸ Usuarios y grupos*): el Emisor
  solo funciona con la sesión iniciada.
- Conecta el teclado y el ratón al **Mac mini** (el iMac solo muestra la imagen; no reenvía su teclado).
- Para la primera configuración sin monitor, desde el iMac puedes usar *Compartir pantalla* (Finder ▸
  Ir ▸ Conectarse al servidor ▸ `vnc://ip-del-mini`) tras activar *Compartir pantalla* en el mini.

## iMac con macOS Tahoe 26 y OpenCore Legacy Patcher

Apple no admite Tahoe en el iMac de 2015; con OpenCore Legacy Patcher (OCLP) se instala igualmente y el
Receptor funciona en él (está compilado para macOS 14 o posterior y tiene versión Intel nativa). Tenlo en
cuenta:

1. **Parches de raíz de OCLP aplicados.** El Receptor muestra el vídeo con Metal y decodificación por
   hardware. Sin los *Post-Install Root Patches* de OCLP para la gráfica, todo va por software y no
   aguanta 60 fps. Tras cada actualización de macOS, vuelve a aplicarlos desde la app de OCLP.
2. **Comprueba qué decodifica el iMac.** La pantalla de espera del Receptor muestra la versión de macOS y
   «decodificación por hardware: HEVC sí/no, H.264 sí/no». El Emisor decide según eso:
   - HEVC sí → HEVC a la resolución completa del panel.
   - Solo H.264 → H.264 a 3840×2160.
   - Ninguno → H.264 a 2560 px de ancho, que la CPU del iMac puede decodificar.

   Con OCLP, macOS a veces dice que hay HEVC por hardware pero lo decodifica mal (imagen negra o con
   bloques). En ese caso activa *Calidad ▸ Usar siempre H.264*, y si sigue a tirones, *Resolución reducida*.
3. **Permiso de Red local en el iMac.** Tahoe pide permiso también a la app que recibe: acepta el aviso
   «Monitor Receptor quiere encontrar dispositivos en tu red local». Si lo rechazaste: *Ajustes del Sistema ▸
   Privacidad y seguridad ▸ Red local*.
4. **AirPlay a Mac no sustituye a esta app.** Aunque el iMac tenga Tahoe, macOS limita el receptor AirPlay
   por modelo (iMac de 2019 o posterior), así que no aparece como destino de «Duplicar pantalla».
5. **Ajustes de energía.** El Receptor ya evita el reposo mientras está abierto. Si además quieres que el
   iMac no se duerma con la app cerrada: *Ajustes del Sistema ▸ Pantalla de bloqueo*.

## Resolución y códec

Al conectar, el Receptor informa de su panel y de si decodifica HEVC por hardware:

| iMac finales de 2015 | Panel | Códec | Vídeo enviado |
|---|---|---|---|
| 27" Retina 5K (Skylake) | 5120×2880 | HEVC si el iMac lo decodifica por hardware | 5120×2880 |
| 27" sin HEVC por hardware, o «Usar siempre H.264» | 5120×2880 | H.264 | 3840×2160 (escalado) |
| 21,5" Retina 4K (Broadwell) | 4096×2304 | H.264 | 3840×2160 (escalado) |
| 21,5" 1080p | 1920×1080 | H.264 | 1920×1080 |

La pantalla virtual siempre usa la resolución completa del iMac, así que las ventanas tienen el mismo
tamaño que en un monitor real.

## Cómo funciona

```
Mac mini M4                                           iMac 2015
┌──────────────────────────┐                          ┌───────────────────────────┐
│ CGVirtualDisplay         │                          │ NWListener :52100         │
│   (monitor virtual)      │                          │   + anuncio Bonjour       │
│        │                 │     TCP sin Nagle        │        │                  │
│ ScreenCaptureKit 60 fps  │ ◀── hello (resolución) ──│        │                  │
│        │                 │                          │        ▼                  │
│ VideoToolbox HEVC/H.264  │ ── parámetros + vídeo ──▶│ AVSampleBufferDisplayLayer│
│   tiempo real, sin       │                          │   (decodifica por HW y    │
│   fotogramas B           │ ◀── pedir fotograma clave│    muestra al instante)   │
└──────────────────────────┘                          └───────────────────────────┘
```

- **Protocolo** (`Sources/Shared/Protocol.swift`): cabecera de 5 bytes (tipo + longitud) y mensajes
  `hello`, `streamConfig`, `parameterSets`, `frame` y `requestKeyframe`.
- **Baja latencia**: codificador en tiempo real sin reordenación de fotogramas, TCP sin Nagle, y en el
  Receptor cada fotograma se muestra al decodificarse (`DisplayImmediately`), sin búfer.
- **Congestión**: si hay más de 3 fotogramas pendientes de enviar, el Emisor descarta fotogramas y fuerza
  uno clave, de modo que la imagen se recupera sin artefactos en lugar de acumular retraso.
- **Pantalla quieta**: ScreenCaptureKit solo entrega fotogramas cuando algo cambia; al conectar, el Emisor
  recodifica el último fotograma como clave para que el iMac nunca se quede en negro.

## Problemas frecuentes

| Síntoma | Solución |
|---|---|
| El Emisor no encuentra el iMac | Comprueba que estén en la misma red y que el Receptor esté abierto. Usa *Conectar por dirección IP…*. En el mini, *Ajustes ▸ Privacidad y seguridad ▸ Red local* debe permitir «Monitor Emisor» |
| «Falta el permiso de Grabación de pantalla» | Actívalo en *Privacidad y seguridad ▸ Grabación de pantalla y audio del sistema*. Cada recompilación cambia la firma ad-hoc y puede pedir el permiso otra vez: quita la entrada antigua y vuelve a añadirla |
| Imagen negra o con bloques de colores | Activa *Calidad ▸ Usar siempre H.264* |
| Va a tirones con el iMac en Tahoe/OCLP | Revisa que los parches de raíz de OCLP estén aplicados y activa *Resolución reducida* |
| Imagen entrecortada | Baja la calidad, o usa cable Ethernet o Thunderbolt en lugar de Wi-Fi |
| El cortafuegos del iMac pregunta si aceptar conexiones | Pulsa *Permitir* (puerto TCP 52100) |
| La pantalla virtual sale con una resolución borrosa | *Ajustes ▸ Pantallas ▸ iMac (…)*: elige la resolución «predeterminada» |

## Limitaciones

- No transmite audio: el sonido sigue saliendo por el Mac mini (puedes conectar altavoces al mini).
- No reenvía el teclado ni el ratón del iMac al mini.
- La pantalla virtual usa una API privada de macOS (`CGVirtualDisplay`, la misma que DeskPad o
  BetterDisplay). Una versión futura de macOS podría cambiarla o retirarla. En ese caso
  queda el modo *Duplicar la pantalla principal*, que solo usa API públicas.

## Estructura

```
imac2015/
├── build.sh                      compila, firma y empaqueta las dos apps
├── Resources/                    Info.plist de cada app
└── Sources/
    ├── Shared/                   protocolo y canal de mensajes TCP (Network.framework)
    ├── Sender/                   Emisor: pantalla virtual, captura, codificador, menú
    └── Receiver/                 Receptor: servidor, ensamblado de fotogramas, vista a pantalla completa
```
