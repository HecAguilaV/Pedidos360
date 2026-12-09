# Pedidos360 — Arquitectura Cloud Native & Event-Driven (Portfolio Hub)

> **Autoría:** Desarrollado **individualmente** por **Héctor Águila** ([`@HecAguilaV`](https://github.com/HecAguilaV)) como solución integral del proyecto semestral **Pedidos360** (*Desarrollo Cloud Native I* — Duoc UC).

Este repositorio funciona como **hub de entrada** del ecosistema **Pedidos360**: concentra la visión arquitectónica completa, los diagramas, la **Infraestructura como Código (Terraform y AWS CloudFormation)**, la documentación técnica y la colección de pruebas **Postman**.

El código fuente de la aplicación permanece en sus **repositorios originales e independientes** (estructura *polyrepo*) para conservar su historial de commits, releases por tags y límites de despliegue sin copias que puedan desactualizarse:

| Repositorio / Carpeta | Rol en el ecosistema | Fuente |
| :--- | :--- | :--- |
| **Pedidos360** *(este repo)* | Hub de arquitectura, IaC (`terraform/`, `cloudformation/`), documentación y colección Postman | [HecAguilaV/Pedidos360](https://github.com/HecAguilaV/Pedidos360) |
| **pedidos360-backend** | 8 microservicios Spring Boot 3.4.3 (Java 21), Lambda Dual Authorizer, Lambdas WebSocket (Python 3.12) y Docker Compose HA (`v3.2.2`) | [HecAguilaV/pedidos360-backend](https://github.com/HecAguilaV/pedidos360-backend) |
| **pedidos360-frontend** | Angular 22 SPA, autenticación federada (Microsoft Entra ID + AWS Cognito), Consola TI, `/ws-live` y tests Vitest (`v3.5.3`) | [HecAguilaV/pedidos360-frontend](https://github.com/HecAguilaV/pedidos360-frontend) |

---

## 1. Arquitectura General del Sistema

```mermaid
flowchart TD
    User["Navegador Web (Cliente / Despachador / Administrador)"]

    subgraph Edge["Borde AWS (3 API Gateways Separados) & Identidad"]
        APIGW_F["AWS API Gateway Frontend HTTP (SPA Routing)"]
        APIGW_B["AWS API Gateway Backend HTTP (84 rutas explícitas, sin {proxy+})"]
        APIGW_W["AWS API Gateway WebSocket (wss://.../prod)"]
        LambdaAuth["AWS Lambda Dual Authorizer (Java 21 · RS256 JWKS)"]
        LambdaMsg["AWS Lambda pedidos360-ws-mensajero (Python 3.12)"]
        LambdaStr["AWS Lambda pedidos360-ws-streams (Python 3.12)"]
        Entra["Microsoft Entra ID (Staff · OAuth2 PKCE)"]
        Cognito["AWS Cognito (Clientes · OAuth2 PKCE + ForgotPassword)"]
    end

    subgraph EC2["AWS EC2 t3.large (Docker Compose HA)"]
        Nginx["Nginx (:80) — Angular 22 SPA estática (sin proxy /api)"]

        subgraph MS["8 Microservicios Spring Boot 3.4.3 (Java 21)"]
            Ped["pedidos-service (:8081)"]
            Prod["productos-service (:8082)"]
            Cart["carrito-service (:8083)"]
            Notif["notifications-service (:8084)"]
            Env["envios-service (:8085)"]
            Pag["pagos-service (:8086) — Webpay & Antifraude"]
            Ana["analytics-recommendations-service (:8087) — Top-3 & Kafka Admin"]
            Cup["cupones-service (:8088) — Cupones v1"]
        end

        PG[("PostgreSQL 16 (:5432 · OLTP)")]
        Rabbit["RabbitMQ HA (2 nodos + DLX/DLQ)"]
        Kafka["Apache Kafka HA (3 brokers RF=3, 3 tópicos analíticos + .DLT)"]
    end

    subgraph CloudExt["Servicios Cloud & Externos"]
        DDB[("Amazon DynamoDB (4 tablas + Streams NEW_IMAGE)")]
        Webpay["Transbank Webpay Plus (Integración)"]
        SMTP["Gmail SMTP (Boletas HTML)"]
    end

    User -->|HTTPS SPA| APIGW_F --> Nginx
    User -->|HTTPS REST + JWT| APIGW_B
    User <-->|WSS Tiempo Real| APIGW_W
    APIGW_B -->|Valida JWT| LambdaAuth
    LambdaAuth -.->|JWKS| Entra & Cognito
    APIGW_B -->|Directo :8081-:8088| Ped & Prod & Cart & Notif & Env & Pag & Ana & Cup
    APIGW_W -->|$connect / $disconnect| LambdaMsg --> DDB
    DDB -->|DynamoDB Streams| LambdaStr -->|PostToConnection| APIGW_W
    Ped & Prod & Cart & Env & Pag & Cup --> PG
    Ana --> DDB
    Ped & Prod & Cart & Notif & Env & Pag & Cup <--> Rabbit
    Prod & Cart & Ped & Pag & Ana & Cup <--> Kafka
    Pag -->|Inicio / Commit| Webpay
    Notif -->|Envío boleta| SMTP
```

---

## 2. Decisiones Clave de Arquitectura

- **3 API Gateways independientes (separación de responsabilidades):**
  - **Frontend HTTP API:** sirve la SPA Angular desde Nginx (`:80`) con `/{proxy+}` solo para rutas de cliente Angular. Nginx no actúa como reverse proxy hacia `/api`.
  - **Backend HTTP API:** define **84 rutas explícitas por método y recurso** (cero rutas comodín `{proxy+}`), apuntando directo a `:8081`–`:8088` y protegiendo endpoints privados con **Lambda Dual Authorizer**.
  - **WebSocket API (`wss://`):** canal serverless 100% AWS (`$connect`/`$disconnect` + `DynamoDB Streams` `NEW_IMAGE` + `PostToConnection`) que evita errores de *Mixed Content* y elimina polling en vistas en vivo (`/ws-live`, `/ti-console`, recomendaciones).
- **Seguridad federada por perfil (IDaaS):**
  - **Microsoft Entra ID** para roles operativos (`Administrador`, `Despachador`).
  - **AWS Cognito** para clientes (`Usuario`), incluyendo registro y `ForgotPassword`.
  - Ambos emisores validados criptográficamente (RS256/JWKS) en el borde y en cada microservicio.
- **Separación estricta entre Mensajería (RabbitMQ) y Streaming Analítico (Kafka):**
  - **RabbitMQ HA (2 nodos + DLQ):** coreografía transaccional de negocio (`orden.creada`, descuento de stock, vaciado de carrito, despacho, confirmación `pago.procesado`, boleta SMTP y redención de cupones).
  - **Apache Kafka HA (3 brokers, `RF=3`, retención 10 días + `.DLT`):** enfocado estrictamente en streaming y analítica en tiempo real con **3 tópicos principales**: `interacciones-user` (clickstream + recomendaciones Top-3 + sugerencia de cupones), `payment-attempts` y `fraud-alerts` (detección antifraude `>3` intentos en 60s → HTTP `429` y bloqueo preventivo).
- **Persistencia políglota:**
  - **PostgreSQL 16 (OLTP):** integridad relacional para órdenes, productos, carrito, pagos, envíos y cupones.
  - **Amazon DynamoDB (NoSQL + Streams):** almacenamiento de eventos de analítica, recomendaciones, alertas de fraude y conexiones WebSocket activas.

---

## 3. Estado Real de Infraestructura e IaC (Transparencia Técnica)

> **Entorno de despliegue:** La solución se desplegó y verificó en vivo sobre **AWS Academy (Learner Lab)**, un entorno **académico/sandbox de sesiones temporales** (no es un servicio de producción permanente). Al tratarse de un laboratorio efímero, las URLs e IPs mostradas durante las demos no permanecen activas de forma indefinida y se omiten o parametrizan en este repositorio.

| Capa / Artefacto | Estado | Detalle preciso |
| :--- | :--- | :--- |
| **EC2 `t3.large` + Docker Compose HA** | **Desplegado y probado en vivo** (AWS Academy) | 8 microservicios Spring Boot, Angular/Nginx, PostgreSQL 16, RabbitMQ HA (2 nodos) y Kafka HA (3 brokers + Kafka-UI). |
| **3 AWS API Gateways + Lambdas + Cognito + DynamoDB Streams** | **Desplegado y probado en vivo** (AWS Academy) | Backend API con 84 rutas explícitas (sin `{proxy+}`), Lambda Dual Authorizer Java 21, Lambdas WebSocket Python 3.12, 4 tablas DynamoDB (`NEW_IMAGE`), Cognito PKCE y Entra ID. |
| **Terraform (`./terraform`)** | **Escrito como blueprint reproducible** | Modela la arquitectura completa (EC2, VPC/SG, EIP, DynamoDB + Streams, Cognito, 3 API Gateways con 84 rutas explícitas y Lambdas) usando `data` sources para roles de AWS Academy (`LabRole` / `LabInstanceProfile`). No se ejecutó `terraform apply` sobre la cuenta ya aprovisionada para evitar colisión con recursos existentes. |
| **AWS CloudFormation (`./cloudformation`)** | **Escrito y validado con AWS CLI** | Plantilla YAML nativa (`pedidos360-stack.yaml`) validada mediante `aws cloudformation validate-template`, lista para aprovisionar un laboratorio limpio con `cloudformation deploy`. |

---

## 4. Contenido de este Hub

```text
Pedidos360/
├── README.md                                          # Visión global y mapa del ecosistema (este archivo)
├── terraform/                                         # Blueprint IaC reproducible en Terraform (HCL)
│   ├── README.md                                      # Guía de uso, variables y notas AWS Academy
│   ├── providers.tf / variables.tf / outputs.tf       # Configuración base y salidas
│   ├── network_ec2.tf                                 # Security Group, EC2 t3.large, EIP y user_data
│   ├── dynamodb_cognito.tf                            # Tablas DynamoDB + Streams y Cognito User Pool
│   ├── lambda_apigw.tf                                # API GW Frontend/Backend (84 rutas) + Dual Authorizer
│   ├── websocket.tf                                   # API GW WebSocket + Lambdas + EventSourceMappings
│   └── terraform.tfvars.example                       # Plantilla segura sin secretos
├── cloudformation/                                    # Plantilla oficial nativa AWS CloudFormation
│   ├── README.md                                      # Comandos de validación y despliegue
│   └── pedidos360-stack.yaml                          # Stack declarativo completo en YAML
├── PostmanCollection/
│   └── Pedidos360_Postman_Collection.json             # Suite de pruebas API parametrizada (sin IPs/tokens)
└── docs/
    └── Guia_Entender_Pedidos360_Sin_Tecnicismos.md    # Explicación conceptual de flujos y arquitectura
```

---

## 5. Navegación Rápida

- **Código Backend, Microservicios y Lambdas:** [HecAguilaV/pedidos360-backend](https://github.com/HecAguilaV/pedidos360-backend)
- **Código Frontend Angular 22 y Tests:** [HecAguilaV/pedidos360-frontend](https://github.com/HecAguilaV/pedidos360-frontend)
- **Guía Terraform:** [`terraform/README.md`](./terraform/README.md)
- **Guía AWS CloudFormation:** [`cloudformation/README.md`](./cloudformation/README.md)
- **Colección Postman:** [`PostmanCollection/Pedidos360_Postman_Collection.json`](./PostmanCollection/Pedidos360_Postman_Collection.json)
- **Guía conceptual:** [`docs/Guia_Entender_Pedidos360_Sin_Tecnicismos.md`](./docs/Guia_Entender_Pedidos360_Sin_Tecnicismos.md)

---

## 6. Seguridad y Gestión de Secretos

- Este repositorio **no versiona** llaves privadas (`*.pem`, `*.key`), archivos `.env`, estados `*.tfstate` ni archivos `terraform.tfvars` con credenciales reales.
- Todas las contraseñas, tokens de prueba, credenciales SMTP y secretos de proveedores de identidad se inyectan exclusivamente en tiempo de despliegue mediante variables de entorno o archivos locales excluidos en `.gitignore`.
