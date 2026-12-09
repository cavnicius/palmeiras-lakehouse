# Onde o Palmeiras perdeu o Brasileirão 2026?

Lakehouse na AWS com dados do [football-data.org](https://www.football-data.org).

## Status
- [x] Ingestão bronze (EventBridge + Lambda + S3)
- [ ] Silver e gold (dbt + Athena + Iceberg)
- [ ] Orquestração e alertas (Step Functions + SNS)
- [ ] Dashboard (Streamlit)

## Como rodar
Pré-requisitos: AWS CLI configurada, Terraform 1.5+ e uma chave gratuita do football-data.org.

1. Guarde a chave no Parameter Store (fora do código e do state):

       aws ssm put-parameter --region us-east-1 --type SecureString \
         --name /palmeiras/football-data-token --value "SUA_CHAVE"

2. Suba a infraestrutura (crie antes `infra/terraform.tfvars` com `alert_email` e `admin_user`):

       cd infra
       terraform init
       terraform apply

3. Execute a primeira ingestão e confira:

       aws lambda invoke --region us-east-1 \
         --function-name palmeiras-lakehouse-ingestion /dev/stdout
       aws s3 ls s3://$(terraform output -raw bucket)/bronze/ --recursive

## Decisões
- **Bronze imutável:** cada execução grava um arquivo novo, o que permite reprocessar.
- **Só biblioteca padrão e boto3:** a Lambda não precisa de layer.
- **Sem Redshift, MWAA ou Kinesis:** o volume não justifica o custo.
- **Custo limitado em camadas:** limite de 100 MB por consulta no Athena, alarmes de uso
  e orçamento de US$ 5 que acionam um kill switch (Lambda) e bloqueiam novas execuções via IAM.
