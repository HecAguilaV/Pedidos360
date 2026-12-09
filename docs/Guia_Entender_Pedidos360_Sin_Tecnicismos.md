# Pedidos360 — Guía Práctica para Entender Todo por Detrás (Sin Tecnicismos)

> **Cómo usar esta guía:** En lugar de teoría abstracta, está organizada por **«¿Qué pasa paso a paso cuando hago X?»**. Si entiendes estos 7 flujos reales y la tabla de diagnóstico rápido, podrás responder cualquier pregunta del docente con seguridad y demostrar cada parte en vivo.

---

## 1. El Mapa General en 10 Segundos

```text
[ Celular / PC ]
   ├──(1) Pide la página web (HTTPS) ──────▶ API Gateway FRONTEND  (<FRONTEND_API_ID>) ──▶ Nginx (:80 en EC2)
   ├──(2) Compra / pide datos (HTTPS+JWT) ─▶ API Gateway BACKEND   (<BACKEND_API_ID>) ──▶ Lambda JWT ──▶ 8 Microservicios (:8081–:8088)
   │                                                                                  ├── PostgreSQL (tablas SQL)
   │                                                                                  ├── RabbitMQ HA (2 nodos: tareas)
   │                                                                                  ├── Kafka HA (3 brokers: eventos)
   │                                                                                  └── DynamoDB (4 tablas en AWS)
   │                                                                                           │ (DynamoDB Streams)
   └──(3) Recibe cambios sin F5 (WSS) ◀──── API Gateway WEBSOCKET (<WS_API_ID>) ◀── Lambda Streams
```

---

## 2. Flujo 1: ¿Qué pasa paso a paso cuando un cliente compra y paga con Webpay?

1. **Cliente hace clic en «Pagar con Webpay Plus»:**
   - El navegador envía `POST /api/v1/pedidos` al **API Gateway Backend** (`<BACKEND_API_ID>`).
   - El **Lambda Authorizer** (`pedidos360-jwt-authorizer`) verifica que tu token JWT de **AWS Cognito** sea válido. Si es válido, deja pasar a **`pedidos-service` (`:8081`)**.
2. **Se crea la orden (`PENDIENTE_WEBPAY`) y se avisa a RabbitMQ:**
   - `pedidos-service` guarda la orden en **PostgreSQL** y publica un mensaje **`orden.creada`** al Exchange **`orders.exchange`** de **RabbitMQ**.
   - **RabbitMQ reparte ese aviso automáticamente a 4 servicios en paralelo** (cada uno en su propia cola):
     - **`productos-service` (`:8082`)** → descuenta el stock.
     - **`carrito-service` (`:8083`)** → vacía tu carrito.
     - **`envios-service` (`:8085`)** → genera tu guía de despacho (`TRACK-2026-XXXXX`).
     - **`notifications-service` (`:8084`)** → manda un correo avisando que el pedido está pendiente de pago.
3. **Se inicia el pago en Transbank Webpay Plus:**
   - El navegador llama a **`pagos-service` (`:8086`)** (`POST /webpay/iniciar`).
   - **`pagos-service` revisa primero el Antifraude** (publica el intento en Kafka `payment-attempts`). Si llevas ≤ 3 intentos en 60s, crea la transacción en **Transbank** y te redirige a la pantalla de Webpay.
4. **Pagas en Transbank y vuelves a la tienda:**
   - Transbank devuelve un `token_ws` a tu navegador (`/pedidos?token_ws=...`).
   - El navegador llama a `POST /api/v1/pagos/webpay/commit`.
   - **`pagos-service`** confirma con Transbank y publica **`pago.procesado`** (`APROBADO` o `RECHAZADO`) en **RabbitMQ** (`payments.direct.exchange`).
   - **`pedidos-service`** cambia la orden a **`PAGADO`** y **`notifications-service`** envía la **Boleta Electrónica por Gmail**.

---

## 3. Flujo 2: ¿Qué pasa cuando pauso un microservicio en la Consola TI?

En **Consola TI → Topología RabbitMQ** puedes pausar el **listener (consumidor)** de servicios como `productos-service` o `pagos-service`.

- **¿Se cae la página o se bloquea Webpay si pauso `productos-service`?**
  - **NO.** Pausar `productos-service` **solo detiene su lector de mensajes de RabbitMQ** (cola `stock-decrement.queue`). La tienda sigue cargando y Webpay sigue funcionando.
- **¿Entonces qué SÍ pasa cuando está pausado?**
  - Cuando haces una compra, el mensaje de descuento de stock **queda haciendo fila en RabbitMQ** (`Ready: 1, 2, 3...`), **sin perderse**. El stock del producto aún no baja.
  - Cuando vuelves a hacer clic en **Reanudar**, `productos-service` despierta, lee toda la fila acumulada en milisegundos y descuenta el stock pendiente.
  - **Para qué sirve en el examen:** Demuestra **desacoplamiento y tolerancia a fallos (Unidad 2)**: si un servicio se detiene temporalmente, las ventas no se pierden gracias a las colas durables de RabbitMQ.

---

## 4. Flujo 3: ¿Qué pasa cuando haces clic en un producto? (WebSockets en AWS + 4 Tablas de DynamoDB)

```text
1. Clic en Monitor 27 UHD
2. productos-service envía evento a Kafka (tópico: interacciones-user)
3. analytics-service lee de Kafka y guarda 1 fila en DynamoDB (Pedidos360_Interacciones)
   y actualiza el Top-3 por recencia en DynamoDB (Pedidos360_Recomendaciones)
4. DynamoDB Streams detecta la fila nueva y dispara la Lambda "pedidos360-ws-streams"
5. La Lambda consulta "ConexionesWebSocket" para ver qué navegadores están abiertos ahora
6. La Lambda empuja el JSON por AWS API Gateway WebSocket (wss://<WS_API_ID>.../prod)
7. Tu navegador recibe el aviso y sube Monitor 27 UHD al #1 sin refrescar (F5)
```

### ¿Para qué sirve cada una de las 4 tablas de DynamoDB?
| Tabla DynamoDB | Qué guarda (en simple) | ¿Dispara Stream? |
| :--- | :--- | :---: |
| **`Pedidos360_Interacciones`** | Historial de cada clic, carrito o compra que llega desde Kafka. | **Sí** |
| **`Pedidos360_Recomendaciones`** | El Top-3 más reciente de cada usuario (cambia al instante al #1). | No |
| **`Pedidos360_AlertasFraude`** | Historial de cada bloqueo antifraude detectado (>3 intentos en 60s). | **Sí** |
| **`ConexionesWebSocket`** | **No guarda historial.** Es la «libreta de teléfonos en vivo»: 1 fila por cada pestaña conectada ahora mismo. Al abrir pestaña la Lambda `mensajero` inserta 1 fila (`$connect`); al cerrarla la borra (`$disconnect`). Por eso normalmente verás solo 1 o 2 filas. | No |

---

## 5. Flujo 4: Antifraude — Cómo Funciona y Cómo Probar Que NO Es Hardcodeado

- **Dónde vive:** En **`pagos-service` (`:8086`)** (`AntifraudVelocityService`).
- **Qué hace:** Cuenta los intentos de pago de un mismo usuario/tarjeta en una **ventana de 60 segundos**.
  - Intentos 1, 2 y 3 → pasan (`HTTP 200`).
  - Intento 4 dentro de 60s → **`HTTP 429 Too Many Requests`**, bloquea al usuario, publica en Kafka (`payment-attempts` y `fraud-alerts`), guarda en DynamoDB (`Pedidos360_AlertasFraude`) y enciende el banner rojo global.

### 4 pruebas independientes frente al docente de que es 100% real:
1. **F12 → Network (Red):** Al presionar *«Probar Antifraude (4 Ventanas Reales)»* se ven **4 peticiones HTTP reales** a `<BACKEND_API_ID>.../api/v1/pagos/antifraude/validar`: 3 respuestas **`200`** y la 4.ª **`429`**.
2. **Kafka-UI (`:8090`):** El botón del modal abre directo `Topics → fraud-alerts → Messages` (y en `payment-attempts` se ven los 4 intentos con partición y offset reales).
3. **AWS DynamoDB:** En `Pedidos360_AlertasFraude` aparece la fila recién guardada en la nube.
4. **Desbloqueo sincronizado:** El Admin presiona **Desbloquear** en Consola TI → en ~2.5 segundos el banner rojo desaparece solo en la pestaña del cliente sin refrescar.

---

## 6. Flujo 5: RabbitMQ (2 Nodos, Exchange, DLX y `.dlq`) vs. Kafka (3 Brokers, `Topics` y `.DLT`)

### RabbitMQ HA (2 nodos: `:15672` y `:15673`) — «Oficina de correos de tareas»
- **Por qué 2 nodos:** Alta Disponibilidad (clúster HA). Si cae el nodo 1, el nodo 2 sigue atendiendo sin perder pedidos.
- **Exchange:** El repartidor central que distribuye un evento (`orden.creada`) a todas las colas interesadas.
- **DLX (*Dead Letter Exchange*) y colas `.dlq` (*Dead Letter Queue*):** Todas las colas tienen un gemelo `.dlq` que funciona como **«buzón de cartas devueltas»**. Si un mensaje falla al procesarse, el DLX lo desvía a su `.dlq` para que **jamás se pierda** y el equipo de TI pueda revisarlo y reprocesarlo.

### Apache Kafka HA (3 brokers + Kafka-UI `:8090`) — «Libro de registro en tiempo real (10 días)»
A diferencia de RabbitMQ (que borra el mensaje al entregarse), Kafka **guarda los eventos 10 días** (`retention.ms = 864000000`) para que varios servicios los lean en paralelo.

| Tópico en Kafka-UI | Qué guarda | Quién lo usa |
| :--- | :--- | :--- |
| **`interacciones-user`** | Vistas de producto, carrito y compras. | **Analytics** (Top-3 + DynamoDB) y **Cupones**. |
| **`payment-attempts`** | Cada intento de pago individual (1, 2, 3, 4...). | **Pagos** (contador antifraude). |
| **`fraud-alerts`** | Solo alertas al superar 3 intentos en 60s. | **Analytics** (DynamoDB + WebSocket) y **Cupones**. |
| **`*.DLT`** *(los 4 con `.DLT`)* | **Dead Letter Topics** (equivalente a `.dlq` en Kafka). | Guarda mensajes con error para reprocesarlos en Consola TI. |

*(En **Consumers**, **`Lag = 0`** significa que los servicios leen al día sin atraso).*

---

## 7. Flujo 6: Los 3 AWS API Gateways, Lambda Authorizer, Cognito, EC2 y Elastic IP

- **3 API Gateways separados:**
  1. **Frontend (`<FRONTEND_API_ID>`):** Entrega solo la web Angular desde Nginx `:80` (público, sin `/api`).
  2. **Backend (`<BACKEND_API_ID>`):** 54 rutas explícitas (`GET/POST/PUT/DELETE`) directo a `:8081–:8088` con CORS nativo.
  3. **WebSocket (`<WS_API_ID>`):** Canal `wss://.../prod` para empujar cambios en vivo.
- **Cuándo se dispara el Lambda Authorizer (`pedidos360-jwt-authorizer`):** Solo en rutas **privadas** (`/pedidos`, `/carrito`, admin, etc.). Verifica la firma del JWT contra **AWS Cognito** (clientes) o **Microsoft Entra ID** (Admin/Despachador) antes de tocar tu EC2.
- **EC2 (`t3.large`) + Elastic IP (`<ELASTIC_IP>`):** En la EC2 corren los contenedores Docker Compose. La **Elastic IP** es una IP fija que **no cambia** cuando el entorno académico AWS Academy apaga y vuelve a encender la instancia entre sesiones.

---

## 8. Diagnóstico Rápido: «Si pasa X, el culpable es Y»

| Qué ves en pantalla | Quién lo causó y por qué | Cómo se resuelve |
| :--- | :--- | :--- |
| **Productos no cargan (`401`) y Carrito/Pedidos dan `403`** | Tu token JWT de **Cognito venció** (dura 1 hora). Lambda rechaza privadas (`403`) y Spring Security rechaza públicas si va un `Bearer` vencido (`401`). | Clic en **Cerrar sesión** y volver a entrar. |
| **Webpay dice «Intente pagar con otra tarjeta»** | Respuesta directa de **Transbank** (por usar tarjeta de rechazo, datos/clave erróneos o rechazo en el banco simulado). *No es culpa de `productos-service`.* | Usar tarjeta de aprobación **`4051 8856 0044 6623`**, Venc `12/28`, CVV `123`, RUT `11.111.111-1`, Clave `123` y botón **Aceptar**. |
| **Compré, pero el stock no bajó** | El listener de `productos-service` está **pausado** en Consola TI (el mensaje está esperando en RabbitMQ). | Ir a **Consola TI → RabbitMQ → Reanudar** `productos-service`. |
| **Top-3 no se actualiza solo tras encender el Lab hoy** | Cuando el Learner Lab se apaga, AWS puede dejar los 2 triggers de DynamoDB Streams en `Disabled`. | En **AWS Lambda → `pedidos360-ws-streams` → Triggers**, activar ambos triggers a **`Enabled`**. |
| **Botón de pago devuelve `429` y sale banner rojo** | Se activó la regla **Antifraude** (>3 intentos en 60s). | En **Consola TI → Antifraude → Desbloquear** (el banner del cliente desaparece solo en ~2.5s). |
| **La página da `503`/`504` después de 4 horas** | El temporizador del Learner Lab detuvo tu EC2 (no se borra nada). | Presionar **Start Lab** y verificar que la EC2 esté *Running*. |

---

## 9. Glosario Sencillo (En 1 Línea)

| Término | Explicación sencilla |
| :--- | :--- |
| **API Gateway** | Puerta principal HTTPS/WSS en AWS que dirige cada petición al servicio correcto. |
| **Lambda** | Código pequeño sin servidor que AWS ejecuta solo cuando ocurre un evento (validar JWT o empujar WebSocket). |
| **JWT / PKCE** | Pase digital firmado con tu usuario/rol y método seguro de login para navegadores. |
| **Cognito / Entra ID** | Identidad en la nube: Cognito para clientes; Entra ID para personal interno (Admin/Despachador). |
| **EC2 / Elastic IP** | Servidor virtual Docker en AWS con dirección IP pública fija. |
| **RabbitMQ / Exchange** | Mensajería de tareas confiables (stock, boletas, envíos) y su repartidor central. |
| **DLX / DLQ / DLT** | Buzones de emergencia en RabbitMQ (`.dlq`) y Kafka (`.DLT`) para no perder mensajes fallidos. |
| **Kafka / Topic / Lag** | Historial de eventos (10 días), carpetas de eventos y atraso de lectura (`0` = al día). |
| **DynamoDB + Streams** | Base NoSQL en AWS que dispara avisos automáticos a Lambda al insertar filas. |
| **WebSocket (`wss://`)** | Canal abierto cifrado para actualizar la web al instante sin apretar F5. |
| **AMI / Terraform / CloudFormation** | Foto completa de la EC2 (AMI) y plantillas de código (IaC) para recrear AWS automáticamente. |
