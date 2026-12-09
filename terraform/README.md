# Pedidos360 — Infraestructura como Código (AWS + Terraform)

> **Repositorios de Aplicación:** [pedidos360-backend](https://github.com/HecAguilaV/pedidos360-backend) · [pedidos360-frontend](https://github.com/HecAguilaV/pedidos360-frontend)

Definición **Terraform (IaC)** para aprovisionar de forma automatizada y reproducible la infraestructura AWS de la plataforma **Pedidos360** en un laboratorio limpio (AWS Academy Learner Lab, AWS Builder Labs o cuenta AWS estándar), sin modificar el código fuente de los microservicios ni del frontend.

Este bloque forma parte del ecosistema académico desarrollado para *Desarrollo Cloud Native I* (Duoc UC), pensado tanto para recrear el entorno en minutos en nuevos laboratorios como para documentar el diseño de infraestructura en la nube.

---

## 1. Stack de Infraestructura Aprovisionado

- **Terraform `>= 1.5`:** providers `hashicorp/aws (~> 5.0)` y `hashicorp/random (~> 3.6)`.
- **Cómputo y Red (`network_ec2.tf`):**
  - `aws_security_group`: apertura acotada a puertos `22` (SSH), `80` (Nginx SPA), `8081-8088` (microservicios directos para el Backend API Gateway), `8090` (Kafka-UI) y `15672`/`15673` (RabbitMQ Cluster HA).
  - `aws_eip` + `aws_instance`: **EC2 Amazon Linux 2023** (`t3.large` por defecto, `30 GiB gp3`, IMDSv2 requerido) con `LabInstanceProfile` para acceso directo a DynamoDB sin llaves estáticas.
  - `templates/user_data.sh.tftpl`: instala Docker + Compose v2, crea **Swap de 4 GB**, clona ambos repositorios, ejecuta `NON_INTERACTIVE=1 ./configure-lab.sh` y levanta los contenedores en modo HA.
- **NoSQL + Streams e Identidad (`dynamodb_cognito.tf`):**
  - `aws_dynamodb_table` (`PAY_PER_REQUEST`): `Pedidos360_Interacciones` (con DynamoDB Stream `NEW_IMAGE`), `Pedidos360_Recomendaciones` y `Pedidos360_AlertasFraude` (con DynamoDB Stream `NEW_IMAGE`).
  - `aws_cognito_user_pool` + `domain` + `app client SPA`: flujo OAuth 2.0 Authorization Code + PKCE con callbacks dinámicos apuntando al **Frontend API Gateway**.
- **Edge HTTP APIs Separados y Seguridad (`lambda_apigw.tf`):**
  - `aws_lambda_function`: `pedidos360-jwt-authorizer` (`java21`, `512 MB`, `15s`) validando JWT RS256 de **Microsoft Entra ID** y **AWS Cognito**.
  - **2 HTTP API Gateways separados:** `pedidos360-frontend-api` (`GET /` y `ANY /{proxy+}` → Nginx `:80`) y `pedidos360-backend-api` (54 rutas explícitas por método + CORS nativo → `:8081-:8088` con `lambda-dual-authorizer`).
- **WebSocket Serverless (`websocket.tf`):**
  - `aws_dynamodb_table.conexiones_websocket` (`ConexionesWebSocket`), `aws_apigatewayv2_api.websocket_api` (`wss://.../prod`), Lambdas `pedidos360-ws-mensajero` y `pedidos360-ws-streams` (Python 3.12) y los 2 `aws_lambda_event_source_mapping` conectados a los DynamoDB Streams.

---

## 2. Diagrama de Aprovisionamiento y Dependencias

```mermaid
flowchart TD
    TF["Terraform Apply (variables + terraform.tfvars)"]

    subgraph Capa1["1. Red, Identidad y Datos Independientes"]
        EIP["aws_eip (IP fija reservada)"]
        SG["aws_security_group (80, 8081-8088, 8090, 15672-15673)"]
        DDB["4 Tablas DynamoDB + Streams NEW_IMAGE"]
        Pool["AWS Cognito User Pool + Hosted UI"]
    end

    subgraph Capa2["2. Borde HTTPS (3 API Gateways) y Lambdas"]
        LambdaAuth["Lambda Dual Authorizer (Java 21)"]
        APIGW_F["API Gateway Frontend HTTP (Nginx :80)"]
        APIGW_B["API Gateway Backend HTTP (54 rutas :8081-:8088)"]
        APIGW_W["API Gateway WebSocket (wss://) + Lambdas WS"]
        Client["Cognito App Client (callbacks -> Frontend API GW)"]
    end

    subgraph Capa3["3. Cómputo y Bootstrap Automático"]
        EC2["EC2 Amazon Linux 2023 + LabInstanceProfile"]
        UserData["user_data.sh (Docker + Swap 4G + configure-lab.sh)"]
        Stack["Contenedores HA (3 Kafka + 3 ZK + 2 RabbitMQ + 8 MS + PG + Nginx)"]
    end

    TF --> EIP & SG & DDB & Pool
    Pool --> LambdaAuth
    EIP --> APIGW_F
    EIP & LambdaAuth --> APIGW_B
    DDB & APIGW_B --> APIGW_W
    Pool & APIGW_F --> Client
    EIP & SG & APIGW_F & Client --> EC2
    EC2 --> UserData --> Stack
```

---

## 3. Estructura del Proyecto

| Archivo | Propósito |
|---|---|
| [providers.tf](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/providers.tf) | Versiones de Terraform/providers y `default_tags` globales (`Project = "Pedidos360"`). |
| [variables.tf](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/variables.tf) | Parámetros de región, instancia (`t3.large`/`t3.medium`), roles IAM, repositorios y secretos sensibles. |
| [network_ec2.tf](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/network_ec2.tf) | VPC/Subnets por defecto, Security Group (`80`, `8081-8088`, `8090`, `15672-15673`), EIP, EC2 y asociación. |
| [dynamodb_cognito.tf](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/dynamodb_cognito.tf) | Creación iterativa (`for_each`) de las 3 tablas DynamoDB analíticas (con Streams `NEW_IMAGE`) y Cognito User Pool. |
| [lambda_apigw.tf](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/lambda_apigw.tf) | `lambda-dual-authorizer` y los 2 HTTP API Gateways separados (Frontend SPA + Backend 54 rutas). |
| [websocket.tf](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/websocket.tf) | Tabla `ConexionesWebSocket`, API Gateway WebSocket (`wss://`), Lambdas `mensajero`/`streams` y Event Source Mappings. |
| [outputs.tf](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/outputs.tf) | Exporta `frontend_https_url`, `backend_https_url`, `websocket_wss_url`, Elastic IP, Kafka-UI, RabbitMQ UI e IDs de Cognito. |
| [templates/user_data.sh.tftpl](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/templates/user_data.sh.tftpl) | Script de arranque en la EC2 que deja la pila levantada sin intervención manual. |
| [terraform.tfvars.example](file:///Users/user/Desktop/Cloud_Native_I/Pedidos360/terraform/terraform.tfvars.example) | Plantilla de configuración local (el archivo `terraform.tfvars` real está ignorado por `.gitignore`). |

---

## 4. Requisitos Previos

1. **Terraform `>= 1.5`** instalado en tu equipo (o ejecutado desde **AWS CloudShell**).
2. **Credenciales AWS activas** en tu sesión de terminal (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` si es laboratorio temporal).
3. **JAR compilado del Lambda Authorizer** (se compila una sola vez):
   ```bash
   cd ../pedidos360-backend/lambda-dual-authorizer
   docker run --rm -v "$PWD":/workspace -w /workspace maven:3.9-eclipse-temurin-21-alpine mvn clean package -B
   ```

---

## 5. Uso Rápido (`init` → `apply` → `destroy`)

```bash
# 1. Crear archivo local de variables (nunca se sube a Git)
cp terraform.tfvars.example terraform.tfvars
# Completar entra_tenant_id, entra_client_id y opcionalmente SMTP/claves

# 2. Inicializar providers
terraform init

# 3. Previsualizar recursos a crear sin modificar AWS
terraform plan

# 4. Aprovisionar toda la infraestructura
terraform apply
```

### Pasos posteriores al `apply`
1. **Registrar la nueva URL en Microsoft Entra ID:** copia el valor del output `public_https_url` y agrega `<public_https_url>` y `<public_https_url>/login` en **Azure Portal → App registrations → Authentication → SPA** (Azure es externo a AWS y no se altera con este provider).
2. **Esperar el primer build en la EC2 (~5–7 min):** el script `user_data` compila las imágenes Docker en el primer arranque. Puedes seguir el avance por **EC2 Instance Connect** o SSH:
   ```bash
   sudo tail -f /var/log/pedidos360-bootstrap.log
   ```
3. **Limpiar el laboratorio al terminar:**
   ```bash
   terraform destroy
   ```

---

## 6. Consideraciones en AWS Builder Labs vs. Learner Lab

- **Roles IAM existentes:** en laboratorios académicos suele estar bloqueado `iam:CreateRole`. Este módulo reutiliza `var.iam_instance_profile_name` (`LabInstanceProfile`) y `var.lambda_role_name` (`LabRole`) vía `data` sources.
- **Instancia reducida:** si la cuenta de AWS Academy restringe `t3.large`, se puede ajustar `instance_type = "t3.medium"` en `terraform.tfvars`; el `Swap` de 4 GB configurado en `user_data` absorbe los picos de arranque de los contenedores.
- **No aplicar sobre un entorno ya aprovisionado manualmente:** si ya existen las tablas `Pedidos360_*` o recursos creados fuera de Terraform sin `terraform import`, `apply` fallará por colisión de nombres. Úsalo siempre sobre una cuenta o laboratorio limpio.

---

<div align="center">

*Nota: diseñado para aprovisionamiento reproducible en laboratorios AWS (Learner Lab / Builder Labs) manteniendo fuera del control de versiones todo estado y secreto local.*

**Héctor Aguila** · [GitHub](https://github.com/HecAguilaV) · [Backend](https://github.com/HecAguilaV/pedidos360-backend) · [Frontend](https://github.com/HecAguilaV/pedidos360-frontend)

</div>
