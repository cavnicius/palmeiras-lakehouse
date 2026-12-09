import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parents[1] / "src" / "killswitch"))
import killswitch

CONFIG = {
    "function": "palmeiras-lakehouse-ingestion",
    "rule": "palmeiras-lakehouse-weekly",
    "workgroup": "palmeiras-lakehouse",
    "glue_prefix": "palmeiras-lakehouse",
}


class Recorder:
    """Cliente falso: registra as chamadas e devolve respostas fixas."""

    def __init__(self, responses=None, fail=False):
        self.calls = []
        self.responses = responses or {}
        self.fail = fail

    def __getattr__(self, name):
        def call(**kwargs):
            if self.fail:
                raise RuntimeError("negado")
            self.calls.append((name, kwargs))
            return self.responses.get(name, {})

        return call


def make_clients(**overrides):
    clients = {
        "lambda": Recorder(),
        "events": Recorder(),
        "athena": Recorder(),
        "glue": Recorder(
            {
                "get_jobs": {"Jobs": [{"Name": "palmeiras-lakehouse-silver"}, {"Name": "outro"}]},
                "get_job_runs": {
                    "JobRuns": [
                        {"Id": "r1", "JobRunState": "RUNNING"},
                        {"Id": "r2", "JobRunState": "SUCCEEDED"},
                    ]
                },
                "list_sessions": {
                    "Sessions": [
                        {"Id": "s1", "Status": "READY"},
                        {"Id": "s2", "Status": "STOPPED"},
                    ]
                },
            }
        ),
    }
    clients.update(overrides)
    return clients


def test_run_stops_everything():
    clients = make_clients()
    assert killswitch.run(clients, CONFIG) == ["lambda", "schedule", "athena", "glue"]
    assert clients["lambda"].calls == [
        ("put_function_concurrency",
         {"FunctionName": CONFIG["function"], "ReservedConcurrentExecutions": 0})
    ]
    assert clients["events"].calls == [("disable_rule", {"Name": CONFIG["rule"]})]
    assert clients["athena"].calls == [
        ("update_work_group", {"WorkGroup": CONFIG["workgroup"], "State": "DISABLED"})
    ]
    glue = clients["glue"].calls
    assert ("batch_stop_job_run",
            {"JobName": "palmeiras-lakehouse-silver", "JobRunIds": ["r1"]}) in glue
    assert ("get_job_runs", {"JobName": "outro"}) not in glue
    assert ("stop_session", {"Id": "s1"}) in glue
    assert ("stop_session", {"Id": "s2"}) not in glue


def test_one_failure_does_not_block_the_others():
    clients = make_clients(events=Recorder(fail=True))
    with pytest.raises(RuntimeError, match="schedule"):
        killswitch.run(clients, CONFIG)
    assert clients["lambda"].calls and clients["athena"].calls and clients["glue"].calls
