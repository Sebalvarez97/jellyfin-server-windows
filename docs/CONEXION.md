# Conectarse al servidor

Cómo ven Jellyfin y piden cosas en Seerr las personas de la casa, en casa y afuera. La primera parte es para quien administra el servidor y la segunda, para cada persona que lo usa.

```
 EN CASA (misma red Wi-Fi)                    AFUERA (datos móviles, otra casa)
 ─────────────────────────                    ─────────────────────────────────
 celu / tele ──► http://<IP-de-la-PC>:8096     celu con Tailscale ══ red privada cifrada ══► PC
                                               https://<pc>.<tailnet>.ts.net:8920
                                               (nada queda publicado en internet)

                                               tele de otra casa, sin Tailscale ──► zrok, a demanda
```

## Direcciones

`<IP-de-la-PC>` es la IP fija de la PC en la red de la casa: `IpServidor` en `config.local.json`, por ejemplo `192.168.1.50`. `<pc>.<tailnet>.ts.net` es el nombre de la PC en Tailscale y aparece en la consola de Tailscale, en *Machines*.

| Para qué | En casa | Afuera, con Tailscale |
|---|---|---|
| Ver (Jellyfin) | `http://<IP-de-la-PC>:8096` | `https://<pc>.<tailnet>.ts.net:8920` |
| Pedir (Seerr) | `http://<IP-de-la-PC>:5055` | `https://<pc>.<tailnet>.ts.net:5443` |
| Panel del servidor (solo el administrador) | Icono en la bandeja de la PC | `https://<pc>.<tailnet>.ts.net:8443` |

Las direcciones de Tailscale también andan en casa. Para no tener dos, cada persona puede usar siempre esas.

---

## Para el administrador

### 1. Un usuario de Jellyfin para cada persona

Cada persona necesita su usuario, así Jellyfin le guarda **lo visto y en qué minuto quedó**, sin mezclarlo con el de los demás. No conviene compartir el usuario administrador.

1. Jellyfin → menú ☰ → **Panel de control** → **Usuarios** → **+**.
2. Nombre y contraseña. La contraseña la elige la persona o se la das y la cambia después en su perfil.
3. Tildá **Habilitar el acceso a todas las bibliotecas**, o elegí cuáles, y tocá **Crear**.
4. En el usuario recién creado, pestaña **Perfil**, dejá destildado **Permitir que este usuario administre el servidor**. Si hace falta, en **Control parental** se pone una calificación máxima.

Para que pueda pedir películas y series:

5. Seerr → **Usuarios** → **Importar usuarios de Jellyfin** → elegí el nuevo. Entra a Seerr con el mismo usuario y contraseña de Jellyfin.
6. Por defecto solo puede **pedir**: cada pedido espera que lo apruebes vos. Si querés que se aprueben solos, Seerr → el usuario → **Permisos** → *Aprobar automáticamente*.

### 2. Acceso desde afuera con Tailscale

Tailscale arma una red privada entre la PC y los celulares, sin abrir puertos (sirve aunque el proveedor de internet use CGNAT). El instalador no lo instala:

1. En la PC: `winget install Tailscale.Tailscale` o desde tailscale.com/download, e iniciá sesión con tu cuenta.
2. Para que la PC siga conectada aunque nadie haya iniciado sesión en Windows: `tailscale up --unattended`.
3. Si lo instalaste **después** del instalador del servidor, en Jellyfin → Panel de control → **Redes** → *Redes LAN* agregá `100.64.0.0/10` y reiniciá Jellyfin. Si estaba antes, el instalador ya lo hizo.

Para sumar a alguien:

| | **Compartirle solo la PC** (recomendado) | **Invitarlo a tu red** |
|---|---|---|
| Dónde | Consola de Tailscale → **Machines** → la PC → `⋯` → **Share** → copiar el link | Consola → **Users** → **Invite users** |
| Qué ve | Solo la PC del servidor | Todos tus dispositivos |
| Cuenta | La suya propia de Tailscale (gratis) | Pasa a ser usuario de tu red |

Le mandás el link, la persona lo abre y toca **Accept** con su cuenta. Desde la PC se comprueba con `tailscale status`: su dispositivo aparece como compartido.

Al compartir la PC, la persona llega a todo lo que la PC muestra por Tailscale: Jellyfin, Seerr y las demás apps que tengas, por ejemplo Immich. Cada app le pide su propio usuario. Si querés que llegue solo a Jellyfin y Seerr, en la consola → **Access controls** agregá:

```json
"hosts": { "servidor": "<IP-100.x-de-la-PC>" },
"grants": [
  { "src": ["autogroup:member"], "dst": ["*"], "ip": ["*"] },
  { "src": ["autogroup:shared"], "dst": ["servidor"], "ip": ["tcp:8096", "tcp:8920", "tcp:5055", "tcp:5443"] }
]
```

La primera regla te mantiene el acceso a todo; la segunda deja a los invitados solo con Jellyfin y Seerr.

### 3. HTTPS para Jellyfin y Seerr (una sola vez)

iPhone y Chrome en Android pueden bloquear las direcciones `http://`. Con `tailscale serve` quedan en `https://` con certificado válido, y solo para tu red de Tailscale. Hace falta tener **HTTPS** activado en la consola (DNS → *Enable HTTPS*). Después, en la PC, con tu usuario y sin administrador:

```powershell
& 'C:\Program Files\Tailscale\tailscale.exe' serve --bg --https=8920 http://127.0.0.1:8096
& 'C:\Program Files\Tailscale\tailscale.exe' serve --bg --https=5443 http://127.0.0.1:5055
& 'C:\Program Files\Tailscale\tailscale.exe' serve status
```

Quedan activos aunque reinicies la PC. Para sacarlos: `serve --https=8920 off`.

Por Tailscale, Jellyfin da calidad completa, porque trata la red de Tailscale como de casa (paso 2.3).

### 4. Que la PC no se desconecte de Tailscale

La clave de cada dispositivo vence a los 180 días. Para la PC del servidor conviene que no venza: consola → **Machines** → la PC → `⋯` → **Disable key expiry**. A los celulares dejales el vencimiento.

### 5. Una tele de otra casa, sin Tailscale

Para eso está zrok **a demanda**: en el panel, fila "Túnel Jellyfin" → **Prender 24 h**. Da una dirección pública `https://<nombre>.shares.zrok.io` que se apaga sola. Mientras está prendido, Jellyfin queda en internet, así que conviene que cada usuario tenga una contraseña fuerte. Detalles en [ARQUITECTURA.md](ARQUITECTURA.md), sección Seguridad.

---

## Para cada persona

### Qué instalar

| Dispositivo | Para ver | Para afuera de casa |
|---|---|---|
| iPhone / iPad | **Swiftfin** (reproduce más formatos sin convertir) o **Jellyfin Mobile**, de la App Store | **Tailscale**, de la App Store |
| Android | **Jellyfin**, de Play Store | **Tailscale**, de Play Store |
| Android TV / Google TV / Fire TV | **Jellyfin** de la tienda de la tele | Tailscale para Android TV, si la tele sale de casa |
| Samsung (Tizen) / LG (webOS) | Jellyfin de la tienda, si está para tu modelo | No hay Tailscale: en casa usá la IP, y afuera zrok a demanda |
| Compu | El navegador, con la dirección de arriba | Tailscale para Windows o Mac |

### Primera vez

1. **Tailscale** (solo para usarlo afuera): iniciá sesión con tu cuenta, abrí el link que te pasó el administrador y tocá **Accept**.
2. **Jellyfin**: en la app, *Agregar servidor*, poné la dirección de la tabla de arriba y entrá con tu usuario.
3. **Seerr** (para pedir): abrilo en el navegador con tu usuario de Jellyfin. En el celular podés agregarlo a la pantalla de inicio (iPhone: Compartir → *Agregar a inicio*; Android: ⋮ → *Agregar a la pantalla principal*).

### Una tele para varias personas

Jellyfin guarda lo visto y el minuto **de cada usuario**. Para que cada uno siga su serie, la tele tiene que estar con el usuario de quien está mirando. Las apps de Samsung y LG guardan un solo usuario a la vez. La de Android TV puede guardar varios, y se cambia desde el ícono de usuario.

Para cambiar de usuario sin escribir la contraseña con el control remoto, usá **Quick Connect** (viene activado: Panel de control → General → *Habilitar Quick Connect*):

```
 TELE                                         CELULAR de quien va a ver
 1. Ícono de usuario → Cerrar sesión
 2. En el login: "Quick Connect"
    muestra un código de 6 números ────────► 3. App de Jellyfin → tu perfil → Quick Connect
                                                → escribís el código → Autorizar
 4. La tele entra con tu usuario: "Continuar viendo" muestra tu capítulo y tu minuto
```

- La tele **queda con el último usuario**, aunque la apagues: el código solo hace falta cuando cambia quién mira.
- No conviene sacarles la contraseña a los usuarios para entrar con un toque: si alguna vez prendés zrok, Jellyfin queda en internet.

### Que Tailscale no se corte

- **iPhone**: app de Tailscale → **Settings** → activá **VPN On Demand**.
- **Android**: Ajustes → Batería → Tailscale → **Sin restricciones**. Si no, el ahorro de batería apaga la VPN.

---

## Si no conecta

| Síntoma | Qué pasa | Qué hacer |
|---|---|---|
| En casa, el celular dice "unreachable" con la IP de la PC, pero el router sí abre | El celular no encuentra la PC en la red (el access point o el router filtran la difusión ARP) | En la PC: `powershell -File <Raiz>\Red-Visible.ps1 -UnaVez`. Para que no vuelva a pasar: `Instalar-RedVisible.bat`. Ver [PROBLEMAS.md](PROBLEMAS.md) |
| Afuera no conecta | Tailscale apagado en el celular, o la invitación sin aceptar | Abrí la app de Tailscale: tiene que decir *Connected* y mostrar la PC |
| iPhone: la app no conecta con `http://` | iOS bloquea direcciones sin cifrar | Usá la `https://…:8920` (paso 3 del administrador) |
| Afuera se ve en baja calidad | Jellyfin cree que es una conexión remota | Las redes locales de Jellyfin tienen que incluir `100.64.0.0/10` (paso 2.3 del administrador) |
| "Usuario o contraseña incorrectos" en Seerr | El usuario no está importado en Seerr | Paso 1.5 del administrador |
