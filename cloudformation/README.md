# Pedidos360 — Infraestructura como Código con AWS CloudFormation

Este directorio contiene la plantilla oficial nativa de AWS (**AWS CloudFormation**) para aprovisionar el ecosistema completo de **Pedidos360** en cualquier cuenta de AWS o nuevo Learner Lab.

## ¿Cuál es la opción oficial de AWS para IaC?

AWS ofrece **dos opciones oficiales** complementarias:

| Herramienta | Tipo | Cuándo usarla |
| :--- | :--- | :--- |
| **AWS CloudFormation** *(este directorio)* | Declarativa en **YAML / JSON** (motor base nativo de AWS). | Estándar oficial directo de AWS, sin dependencias locales, estado gestionado por AWS (sin archivo `terraform.tfstate`) y soporte nativo de rollback automático. Ideal para stacks de < 50 recursos o entregas académicas/empresariales puramente AWS. |
| **AWS CDK (Cloud Development Kit)** | Imperativa en **TypeScript / Python / Java**, que **compila a CloudFormation**. | Cuando tienes equipos grandes, lógica condicional compleja o constructos reutilizables (L2/L3) en el mismo lenguaje de tu aplicación. |
| **Terraform** (`../terraform`) | Declarativa **multi-cloud** (HCL de HashiCorp). | Cuando necesitas gestionar varios proveedores en un mismo código (por ejemplo **AWS + Microsoft Azure Entra ID** en el mismo proyecto). |

---

## Qué aprovisiona `pedidos360-stack.yaml`

1. **Red y Cómputo:** Security Group (`80`, `8081-8088`, `8090`, `15672-15673`, `22`), EC2 `t3.large` (IMDSv2 obligatorio, disco `gp3` cifrado de 30 GB, `LabInstanceProfile`) y Elastic IP fija.
2. **Persistencia NoSQL + Streams:** 4 tablas Amazon DynamoDB (`Interacciones`, `Recomendaciones`, `AlertasFraude`, `ConexionesWebSocket`) con `DeletionPolicy: Retain` y **DynamoDB Streams (`NEW_IMAGE`)** habilitados.
3. **Identidad:** AWS Cognito User Pool + Hosted UI Domain + App Client SPA (OAuth 2.0 PKCE).
4. **3 AWS API Gateways separados:**
   - **Frontend HTTP API:** `GET /` y `ANY /{proxy+}` hacia Nginx `:80` (sin proxy `/api`).
   - **Backend HTTP API:** rutas explícitas por método + CORS nativo hacia `:8081-:8088`.
   - **WebSocket API (`wss://`):** `$connect`, `$disconnect`, `$default` en stage `prod`.
5. **Serverless WebSocket (Python 3.12 inline):** Lambdas `ws-mensajero` y `ws-streams` + 2 `EventSourceMapping` conectados a los DynamoDB Streams.

---

## Validación y Despliegue con AWS CLI

### 1. Validar sintaxis y esquema en el servicio de AWS CloudFormation
```bash
aws --profile aws-dev --region us-east-1 cloudformation validate-template \
  --template-body file://pedidos360-stack.yaml
```

### 2. Desplegar el stack completo (ejemplo en un lab limpio)
```bash
aws --profile aws-dev --region us-east-1 cloudformation deploy \
  --stack-name pedidos360-prod \
  --template-file pedidos360-stack.yaml \
  --parameter-overrides \
    LabRoleArn=arn:aws:iam::<ACCOUNT_ID>:role/LabRole \
    VpcId=<VPC_ID> \
    SubnetId=<SUBNET_ID> \
    CognitoDomainPrefix=pedidos360-lab-<UNICO>
```

### 3. Ver URLs generadas (Outputs)
```bash
aws --profile aws-dev --region us-east-1 cloudformation describe-stacks \
  --stack-name pedidos360-prod \
  --query 'Stacks[0].Outputs' --output table
```
