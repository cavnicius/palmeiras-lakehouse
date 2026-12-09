"""Ingestão bronze: grava no S3 o JSON bruto do Brasileirão (football-data.org)."""
import json
import os
import urllib.request
from datetime import datetime, timezone

BASE_URL = "https://api.football-data.org/v4/competitions/BSA"
ENDPOINTS = ("matches", "standings")


def fetch(endpoint: str, season: str, token: str) -> bytes:
    request = urllib.request.Request(
        f"{BASE_URL}/{endpoint}?season={season}",
        headers={"X-Auth-Token": token},
    )
    # Erros HTTP propagam: a execução falha e aparece nas métricas da Lambda.
    with urllib.request.urlopen(request, timeout=20) as response:
        body = response.read()
    json.loads(body)  # não grava resposta que não seja JSON
    return body


def build_key(endpoint: str, season: str, now: datetime) -> str:
    return (
        f"bronze/{endpoint}/season={season}/"
        f"ingestion_date={now:%Y-%m-%d}/{now:%H%M%S}.json"
    )


def run(s3, bucket: str, season: str, token: str, now: datetime) -> list[str]:
    keys = []
    for endpoint in ENDPOINTS:
        key = build_key(endpoint, season, now)
        s3.put_object(
            Bucket=bucket,
            Key=key,
            Body=fetch(endpoint, season, token),
            ContentType="application/json",
        )
        keys.append(key)
    return keys


def lambda_handler(event, context):
    import boto3  # já incluído no runtime da Lambda

    token = boto3.client("ssm").get_parameter(
        Name=os.environ["TOKEN_PARAMETER"], WithDecryption=True
    )["Parameter"]["Value"]
    keys = run(
        boto3.client("s3"),
        os.environ["BUCKET"],
        os.environ.get("SEASON", "2026"),
        token,
        datetime.now(timezone.utc),
    )
    return {"written": keys}
