"""Kill switch: desliga o pipeline quando o orçamento estoura ou o uso foge do normal.

Acionado pelo SNS (AWS Budgets em 100% ou alarme do CloudWatch). Cada passo é
idempotente, então as novas tentativas do SNS são seguras.
"""
import os

GLUE_ACTIVE_RUNS = ("STARTING", "RUNNING", "WAITING")
GLUE_ACTIVE_SESSIONS = ("PROVISIONING", "READY")


def throttle_lambda(client, function_name: str) -> None:
    # Concorrência reservada 0 = nenhuma execução nova, nem pelo EventBridge.
    client.put_function_concurrency(
        FunctionName=function_name, ReservedConcurrentExecutions=0
    )


def disable_schedule(client, rule: str) -> None:
    client.disable_rule(Name=rule)


def disable_workgroup(client, workgroup: str) -> None:
    client.update_work_group(WorkGroup=workgroup, State="DISABLED")


def _pages(call, key: str, **kwargs):
    token = None
    while True:
        response = call(**kwargs, **({"NextToken": token} if token else {}))
        yield from response.get(key, [])
        token = response.get("NextToken")
        if not token:
            return


def stop_glue(client, prefix: str) -> None:
    for job in _pages(client.get_jobs, "Jobs"):
        if not job["Name"].startswith(prefix):
            continue
        runs = client.get_job_runs(JobName=job["Name"])["JobRuns"]
        active = [r["Id"] for r in runs if r["JobRunState"] in GLUE_ACTIVE_RUNS]
        if active:
            client.batch_stop_job_run(JobName=job["Name"], JobRunIds=active)
    # Sessões interativas cobram enquanto ficam abertas: para todas da conta.
    for session in _pages(client.list_sessions, "Sessions"):
        if session["Status"] in GLUE_ACTIVE_SESSIONS:
            client.stop_session(Id=session["Id"])


def run(clients: dict, config: dict) -> list[str]:
    steps = {
        "lambda": lambda: throttle_lambda(clients["lambda"], config["function"]),
        "schedule": lambda: disable_schedule(clients["events"], config["rule"]),
        "athena": lambda: disable_workgroup(clients["athena"], config["workgroup"]),
        "glue": lambda: stop_glue(clients["glue"], config["glue_prefix"]),
    }
    done, errors = [], []
    for name, step in steps.items():
        try:
            step()
            done.append(name)
        except Exception as error:  # um passo com erro não impede os outros
            errors.append(f"{name}: {error}")
    print({"done": done, "errors": errors})
    if errors:
        raise RuntimeError("; ".join(errors))
    return done


def lambda_handler(event, context):
    import boto3  # já incluído no runtime da Lambda

    clients = {name: boto3.client(name) for name in ("lambda", "events", "athena", "glue")}
    config = {
        "function": os.environ["INGESTION_FUNCTION"],
        "rule": os.environ["SCHEDULE_RULE"],
        "workgroup": os.environ["WORKGROUP"],
        "glue_prefix": os.environ["GLUE_PREFIX"],
    }
    return {"stopped": run(clients, config)}
