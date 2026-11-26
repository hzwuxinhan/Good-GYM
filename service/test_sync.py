import base64
import json
import os
import sqlite3
import tempfile
import unittest
import uuid
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import patch

from fastapi.testclient import TestClient

from service.coach import app


class AccountSyncTests(unittest.TestCase):
    def setUp(self):
        self.owner, self.other = str(uuid.uuid4()), str(uuid.uuid4())
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.db = temp.name + "/journal.db"
        self.addCleanup(patch.stopall)
        patch.dict(os.environ, {
            "SYNC_ACCOUNTS_JSON": json.dumps({self.owner:["a1","a2"], self.other:["b"]}),
            "SYNC_DATABASE_PATH": self.db, "COACH_ACCESS_TOKENS":"coach-only",
        }).start()
        self.client = TestClient(app)
        self.addCleanup(self.client.close)

    def event(self, key, base, payload, op=None):
        return {"eventID": op or str(uuid.uuid4()), "entityType":"session", "entityID":key,
                "baseRevision":base, "payload":base64.b64encode(payload.encode()).decode() if payload is not None else None}

    def post(self, events=(), token="a1", account=None, cursor=0):
        return self.client.post("/sync/exchange", headers={"Authorization":"Bearer "+token}, json={
            "accountID":account or self.owner, "cursor":cursor, "events":list(events),
        })

    def test_auth_and_separation(self):
        self.assertEqual(self.client.get("/sync/info").status_code, 401)
        self.assertEqual(self.post(token="coach-only").status_code,401)
        self.assertEqual(self.post(token="b").status_code,403)
        info = self.client.get("/sync/info",headers={"Authorization":"Bearer a1"}).json()
        self.assertEqual(info,{"accountID":self.owner})
        self.post([self.event("s",0,"private")])
        self.assertEqual(self.post(token="b",account=self.other).json()["changes"],[])
        self.assertEqual(self.post(token="a2").json()["changes"][0]["entityID"],"s")
        with patch.dict(os.environ,{"COACH_ACCESS_TOKENS":"a1"}):
            self.assertEqual(self.post().status_code,503)

    def test_replay_is_idempotent_and_deletion_propagates(self):
        event = self.event("s",0,"original")
        first = self.post([event]).json()
        again = self.post([event],token="a2").json()
        self.assertEqual(first,again)
        deletion = self.event("s",1,None)
        deletion.pop("payload")  # Swift's Codable representation of nil
        removed = self.post([deletion],cursor=first["cursor"]).json()
        self.assertEqual(removed["changes"][0]["revision"],2)
        self.assertIsNone(removed["changes"][0]["payload"])
        self.assertEqual(self.post([event],cursor=2).json()["ack"],first["ack"])
        self.assertIsNone(self.post(token="a2").json()["changes"][0]["payload"])
        with sqlite3.connect(self.db) as db:
            self.assertEqual(db.execute("SELECT COUNT(*) FROM sync_heads WHERE payload IS NOT NULL").fetchone()[0],0)

    def test_conflict_resolution_keeps_both_until_explicit_choice(self):
        original = self.event("s",0,"start")
        self.post([original])
        self.post([self.event("s",1,"newer")])
        offline = self.event("s",1,"offline")
        result = self.post([offline],token="a2").json()
        self.assertEqual(result["ack"],[])
        conflict = result["conflicts"][0]
        self.assertEqual(conflict["eventID"],offline["eventID"])
        self.assertEqual(base64.b64decode(conflict["remote"]["payload"]),b"newer")
        fixed = self.post([self.event("s",2,"offline")],cursor=2).json()
        self.assertEqual(fixed["ack"][0]["revision"],3)
        self.assertEqual(self.post([offline]).json()["conflicts"][0]["remote"]["revision"],3)

    def test_invalid_event_rolls_back_whole_batch(self):
        original = self.event("s",0,"original",op="one")
        self.post([original])
        altered = self.event("s",0,"different",op="one")
        response = self.post([self.event("t",0,"midbatch"),altered])
        self.assertEqual(response.status_code,409)
        self.assertEqual([r["entityID"] for r in self.post().json()["changes"]],["s"])
        self.assertEqual(self.post(cursor=100).status_code,409)

    def test_pagination_and_concurrent_writers(self):
        with patch("service.sync.PAGE_ROWS",2):
            self.post([self.event(str(i),0,"item") for i in range(5)])
            cursor, found = 0,[]
            while True:
                batch = self.post(cursor=cursor).json()
                found.extend(r["entityID"] for r in batch["changes"])
                cursor = batch["cursor"]
                if not batch["hasMore"]: break
            self.assertEqual(found,["0","1","2","3","4"])
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda name:self.post([self.event("0",1,name)]).json(), ["one","two"]))
        self.assertEqual(sum(len(r["ack"]) for r in results),1)
        self.assertEqual(sum(len(r["conflicts"]) for r in results),1)


if __name__ == "__main__":
    unittest.main()
