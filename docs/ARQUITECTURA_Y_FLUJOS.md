# Pedidos360 — Arquitectura y Flujos del Sistema

Este documento describe el comportamiento interno de **Pedidos360** a través de sus flujos principales *end-to-end*, la separación de responsabilidades entre sus servicios en AWS y una guía breve de diagnóstico operativo.

---

## 1. Vista General del Tráfico

```text
[ Cliente Web (Angular 22 SPA) ]
   ├──(1) Archivos estáticos (HTTPS) ──────▶ API Gateway FRONTEND  ──▶ Nginx (:80 en EC2, sin proxy /api)
   ├──(2) Operaciones REST (HTTPS + JWT) ──▶ API Gateway BACKEND   ──▶ Lambda Dual Authorizer (RS256)
   │                                                                     └──▶ 8 Microservicios (:8081–:8088)
   │                                                                           ├── PostgreSQL 16 (OLTP)
   │                                                                           ├── RabbitMQ HA (2 nodos: coreografía)
   │                                                                           ├── Kafka HA (3 brokers: streaming)
   │                                                                           └── Amazon DynamoDB (4 tablas)
   │                                                                                    │ (DynamoDB Streams)
   └──(3) Eventos en tiempo real (WSS) ◀─── API Gateway WEBSOCKET ◀── Lambda Streams ◀──┘
```

---

## 2. Flujo de Compra y Pago con Transbank Webpay Plus

1. **Creación de orden (`POST /api/v1/pedidos`):**
   - El cliente envía la solicitud al **API Gateway Backend**.
   - En rutas privadas, el **Lambda Dual Authorizer** (`pedidos360-jwt-authorizer`) valida la firma RS256 del token JWT contra **AWS Cognito** (clientes) o **Microsoft Entra ID** (staff) antes de reenviar la petición a `pedidos-service` (`:8081`).
2. **Persistencia inicial y coreografía en RabbitMQ:**
   - `pedidos-service` registra la orden en PostgreSQL con estado `PENDIENTE_WEBPAY` y publica el evento `orden.creada` en el exchange `orders.exchange`.
   - RabbitMQ distribuye el evento a las colas independientes de cuatro consumidores:
     - `productos-service` (`:8082`): descuenta stock.
     - `carrito-service` (`:8083`): limpia el carrito del usuario.
     - `envios-service` (`:8085`): crea la orden de despacho con guía `TRACK-2026-XXXXX`.
     - `notifications-service` (`:8084`): envía correo de confirmación de orden pendiente de pago.
3. **Inicio de transacción en Webpay Plus (`POST /api/v1/pagos/webpay/iniciar`):**
   - `pagos-service` (`:8086`) evalúa primero la regla antifraude registrando el intento en el tópico Kafka `payment-attempts`.
   - Si el usuario registra hasta 3 intentos dentro de la ventana de 60 segundos, se crea la transacción en Transbank Webpay Plus (entorno de integración) y el frontend redirige al formulario de pago.
4. **Confirmación (`POST /api/v1/pagos/webpay/commit`):**
   - Al retornar con `token_ws`, `pagos-service` confirma el resultado con Transbank y publica `pago.procesado` (`APROBADO` o `RECHAZADO`) en `payments.direct.exchange`.
   - `pedidos-service` actualiza el estado de la orden a `PAGADO` (o `PAGO_RECHAZADO`) y `notifications-service` emite la boleta HTML por SMTP cuando el pago es aprobado.

---

## 3. Desacoplamiento y Tolerancia a Fallos en RabbitMQ

Desde la **Consola TI** es posible pausar y reanudar el *listener* AMQP de microservicios específicos (por ejemplo, `productos-service` sobre `stock-decrement.queue`):

- **Comportamiento durante la pausa:** la API HTTP, el catálogo y el flujo de Webpay continúan operando con normalidad. Los mensajes de descuento de stock permanecen encolados de forma durable en RabbitMQ (`Ready`), sin pérdida de datos.
- **Comportamiento al reanudar:** el consumidor procesa la cola acumulada y regulariza el stock pendiente.
- **Manejo de errores:** cada cola cuenta con un *Dead Letter Exchange* (DLX) y una *Dead Letter Queue* (`.dlq`) asociada para aislar mensajes que fallan reiteradamente y permitir su inspección posterior.

---

## 4. Analítica en Tiempo Real y Push Serverless (Kafka + DynamoDB Streams + WebSocket)

El seguimiento de interacciones de usuario (vistas de producto, carrito y compras) fluye de manera asíncrona hasta el navegador sin requerir *polling*:

```text
1. El usuario consulta un producto en el catálogo
2. productos-service publica el evento en Kafka (tópico: interacciones-user)
3. analytics-recommendations-service consume el evento, persiste el registro en
   DynamoDB (Pedidos360_Interacciones) y actualiza el Top-3 (Pedidos360_Recomendaciones)
4. DynamoDB Streams (NEW_IMAGE) dispara la función Lambda pedidos360-ws-streams
5. La Lambda consulta las conexiones activas en la tabla ConexionesWebSocket
6. La Lambda invoca PostToConnection sobre AWS API Gateway WebSocket (wss://.../prod)
7. El frontend recibe el evento y actualiza la vista en vivo
```

### Modelo de tablas en Amazon DynamoDB

| Tabla | Propósito | DynamoDB Stream |
| :--- | :--- | :---: |
| `Pedidos360_Interacciones` | Registro de eventos de navegación, carrito y compra provenientes de Kafka. | Habilitado (`NEW_IMAGE`) |
| `Pedidos360_Recomendaciones` | Top-3 de productos recientes por usuario. | No |
| `Pedidos360_AlertasFraude` | Historial de bloqueos antifraude generados al superar el umbral de intentos. | Habilitado (`NEW_IMAGE`) |
| `ConexionesWebSocket` | Estado efímero de conexiones activas (`$connect` inserta el `connectionId`; `$disconnect` lo elimina). | No |

---

## 5. Control Antifraude por Ventana de Tiempo

La validación de velocidad de intentos de pago reside en `pagos-service` (`AntifraudVelocityService`):

- **Regla:** contabiliza intentos por entidad en una ventana deslizante de **60 segundos**.
- **Respuesta:** los primeros 3 intentos retornan `HTTP 200`; a partir del 4.º intento dentro de la ventana, el servicio responde `HTTP 429 Too Many Requests`, bloquea temporalmente la entidad, publica el evento en `payment-attempts` y `fraud-alerts`, registra la alerta en `Pedidos360_AlertasFraude` y notifica por WebSocket.
- **Verificación operativa:**
  1. En las herramientas de red del navegador (`POST /api/v1/pagos/antifraude/validar`) se observan 3 respuestas `200` seguidas de `429`.
  2. En **Kafka-UI** (`:8090`) se registran los eventos en `payment-attempts` y `fraud-alerts` con partición y offset.
  3. En **Amazon DynamoDB** (`Pedidos360_AlertasFraude`) se persiste la alerta.
  4. Al ejecutar el desbloqueo administrativo desde la Consola TI, el estado del cliente se sincroniza automáticamente sin recargar la página.

---

## 6. Separación entre Mensajería (RabbitMQ) y Streaming (Kafka)

### RabbitMQ HA (2 nodos: `:15672` / `:15673`)
Se utiliza para **coreografía transaccional y tareas confiables** donde cada mensaje representa una acción de negocio que debe procesarse al menos una vez con ACK explícito (`orden.creada`, `pago.procesado`, descuento de stock, envío de correo y despacho).

### Apache Kafka HA (3 brokers, `RF=3`, retención 10 días + Kafka-UI `:8090`)
Se reserva exclusivamente para **streaming de eventos y analítica en tiempo real**, permitiendo que múltiples *consumer groups* lean el mismo flujo de forma independiente:

| Tópico | Contenido | Consumidores |
| :--- | :--- | :--- |
| `interacciones-user` | Vistas de catálogo, carrito y compras. | `analytics-recommendations-service` y `cupones-service`. |
| `payment-attempts` | Registro de intentos de pago individuales. | `pagos-service` (evaluación antifraude). |
| `fraud-alerts` | Alertas emitidas al superar 3 intentos en 60s. | `analytics-recommendations-service` y `cupones-service`. |
| `*.DLT` (3 tópicos) | *Dead Letter Topics* para mensajes con error de deserialización o procesamiento. | Inspección y reprocesamiento desde la Consola TI. |

---

## 7. Capa de Borde en AWS (3 API Gateways Separados)

1. **API Gateway Frontend (`pedidos360-frontend-api`):** enruta tráfico HTTPS hacia Nginx (`:80`) para servir la SPA Angular. Mantiene `/{proxy+}` únicamente para el *routing* interno del frontend; Nginx no realiza *reverse proxy* hacia el backend.
2. **API Gateway Backend (`pedidos360-backend-api`):** expone **84 rutas explícitas por método y recurso** (sin rutas comodín `{proxy+}`) directamente hacia los puertos `:8081`–`:8088`, con CORS nativo y autorización delegada al **Lambda Dual Authorizer** en endpoints privados.
3. **API Gateway WebSocket (`pedidos360-websocket-api`):** gestiona `$connect`, `$disconnect` y `$default` sobre `wss://`, permitiendo notificaciones en vivo sobre HTTPS sin errores de *Mixed Content*.

---

## 8. Autenticación Federada Multi-Cloud (Microsoft Entra ID + AWS Cognito)

La seguridad se diseñó con separación estricta entre identidades corporativas y clientes finales, integrando dos proveedores de identidad (IDaaS) en nubes distintas (**Microsoft Azure** y **AWS**):

| Perfil | Proveedor IDaaS | Flujo en Frontend | Roles / Alcance |
| :--- | :--- | :--- | :--- |
| **Staff operativo** | **Microsoft Entra ID** (Azure) | OAuth 2.0 / OIDC con **PKCE** (`@azure/msal-angular`) | `Administrador` (catálogo, Consola TI, Kafka/RabbitMQ, cupones) y `Despachador` (gestión de envíos y estados logísticos). |
| **Clientes** | **AWS Cognito** (User Pool) | OAuth 2.0 / OIDC con **PKCE** + registro y `ForgotPassword` | `Usuario` (navegación, carrito, checkout Webpay Plus, historial de órdenes y seguimiento). |

### Validación en dos capas (*Defense in Depth*)
1. **Borde AWS (`pedidos360-jwt-authorizer`, Lambda Java 21):** antes de alcanzar la instancia EC2, inspecciona el *issuer* (`iss`) del token `Bearer`, obtiene las llaves públicas (**JWKS**) de Microsoft Entra ID o de AWS Cognito según corresponda y verifica la firma criptográfica **RS256**, la audiencia y la expiración.
2. **Microservicios (Spring Security `oauth2-resource-server`):** cada servicio valida nuevamente los *claims* del JWT para aplicar control de acceso por rol y aislamiento de datos por propietario (por ejemplo, impidiendo que un cliente consulte órdenes o carritos de otro usuario).

---

## 9. Diagnóstico Operativo Rápido

| Síntoma observado | Causa probable | Acción recomendada |
| :--- | :--- | :--- |
| `401` / `403` tras un periodo de uso | Expiración del token JWT de AWS Cognito (validez de 1 hora). | Cerrar sesión y autenticarse nuevamente. |
| Rechazo en pantalla de Webpay Plus | Validación del entorno de integración de Transbank (tarjeta de rechazo o datos inválidos). | Utilizar la tarjeta de prueba de aprobación provista en la interfaz de integración. |
| La orden se crea pero el stock no disminuye | El consumidor AMQP de `productos-service` se encuentra pausado. | Reanudar el listener desde **Consola TI → RabbitMQ**. |
| Eventos en vivo no llegan tras reiniciar una sesión de AWS Academy | Al detener y reiniciar el entorno sandbox, los *Event Source Mappings* de DynamoDB Streams pueden quedar deshabilitados. | Verificar en AWS Lambda (`pedidos360-ws-streams`) que los triggers de DynamoDB estén en estado `Enabled`. |
| `HTTP 429` al intentar pagar | Se activó el bloqueo por velocidad antifraude (`>3` intentos en 60s). | Liberar la entidad desde **Consola TI → Antifraude → Desbloquear**. |
| `503` / `504` al acceder a las APIs | La instancia EC2 del entorno AWS Academy se detuvo al finalizar la sesión temporal. | Iniciar la sesión de laboratorio y confirmar que los contenedores Docker estén activos. |
