import sys
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parents[1] / "src" / "ingestion"))
import handler

NOW = datetime(2026, 12, 8, 12, 30, 0, tzinfo=timezone.utc)


class FakeS3:
    def __init__(self):
        self.objects = {}

    def put_object(self, **kwargs):
        self.objects[kwargs["Key"]] = kwargs["Body"]


def test_build_key():
    assert handler.build_key("matches", "2026", NOW) == (
        "bronze/matches/season=2026/ingestion_date=2026-12-08/123000.json"
    )


def test_run_writes_every_endpoint(monkeypatch):
    monkeypatch.setattr(handler, "fetch", lambda *args: b"{}")
    s3 = FakeS3()
    keys = handler.run(s3, "bucket", "2026", "token", NOW)
    assert len(keys) == len(handler.ENDPOINTS)
    assert set(keys) == set(s3.objects)
