import os
import unittest
from unittest.mock import AsyncMock, patch

import httpx
from fastapi.testclient import TestClient

from service.coach import Decision, app, provider_info


class CoachTurnTests(unittest.TestCase):
    def setUp(self):
        env = {
            "COACH_ACCESS_TOKENS": "device-a,device-b",
            "COACH_PROVIDER_API_KEY": "fake-in-test",
            "COACH_MODEL": "fixture-model",
            "COACH_PROVIDER_BASE_URL": "https://provider.example/v1",
        }
        self.addCleanup(patch.stopall)
        patch.dict(os.environ, env).start()
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.headers = {"Authorization": "Bearer device-a"}
        self.item = {"id": "s1", "exercise": "弯举", "reps": 9, "weightKg": 8.5, "rir": 3}
        self.turn = {"question": "下一组怎么安排？", "evidence": [self.item], "providerID": provider_info()["providerID"]}
        self.decision = Decision(intent="load", advice="keep_load", evidenceIDs=["s1"], action="keep")

    def send(self, decision=None, body=None):
        model = AsyncMock(return_value=decision or self.decision)
        with patch("service.coach.ask_provider", model):
            result = self.client.post("/coach/turn", json=self.turn if body is None else body, headers=self.headers)
        return result, model

    def test_opt_in_identity_and_auth(self):
        self.assertEqual(self.client.get("/coach/info").status_code, 401)
        info = self.client.get("/coach/info", headers=self.headers)
        self.assertEqual(info.json()["provider"], "provider.example")
        self.assertNotIn("fake-in-test", info.text)
        self.assertEqual(info.headers["cache-control"], "no-store")
        self.turn["providerID"] = "old-destination"
        result, model = self.send()
        self.assertEqual(result.status_code, 409)
        model.assert_not_awaited()

    def test_beijing_token_plan_never_receives_backend_traffic(self):
        token_plan = "https://token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        for base, token in [(token_plan, "placeholder"), ("https://dashscope.aliyuncs.com/compatible-mode/v1", "sk-sp-fixture-only")]:
            with patch.dict(os.environ, {"COACH_PROVIDER_BASE_URL": base, "COACH_PROVIDER_API_KEY": token}):
                reply, provider = self.send()
                self.assertEqual(reply.status_code, 503)
                provider.assert_not_awaited()

    def test_valid_response_and_exact_proposal(self):
        result, _ = self.send()
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.json()["proposal"], {"evidenceID":"s1", "exercise":"弯举","reps":9,"weightKg":8.5,"action":"keep","sourceReps":9,"sourceWeightKg":8.5,"sourceRIR":3,"equipmentStepKg":None})
        self.assertIn("8.5 kg", result.json()["answer"])
        self.assertIn("自评还能做 3 次", result.json()["answer"])

    def test_no_unknown_citations_even_for_other_authenticated_device(self):
        self.assertEqual(self.send()[0].status_code, 200)
        self.headers = {"Authorization":"Bearer device-b"}
        self.turn["evidence"] = []
        result, _ = self.send()
        self.assertEqual(result.status_code, 502)
        self.assertNotIn("弯举", result.text)

    def test_unavailable_rir_never_yields_proposal(self):
        self.item["rir"] = None
        self.assertIsNone(self.send()[0].json()["proposal"])
        self.item["rir"] = 1
        self.assertIsNone(self.send()[0].json()["proposal"])

    def test_rules_derive_reps_and_load_with_reliable_source(self):
        self.item.update(weightKg=20, equipmentStepKg=1)
        for action, expected_reps, expected_weight in [("keep", 9, 20), ("raise_load", 9, 21), ("add_rep", 10, 20)]:
            decision = self.decision.model_copy(update={"action": action})
            proposal = self.send(decision)[0].json()["proposal"]
            self.assertEqual((proposal["reps"], proposal["weightKg"]), (expected_reps, expected_weight))
            self.assertEqual((proposal["sourceReps"], proposal["sourceWeightKg"], proposal["sourceRIR"]), (9, 20, 3))
        self.item["rir"] = 1
        for action, expected_reps, expected_weight in [("lower_load", 9, 19), ("remove_rep", 8, 20)]:
            proposal = self.send(self.decision.model_copy(update={"action": action}))[0].json()["proposal"]
            self.assertEqual((proposal["reps"], proposal["weightKg"]), (expected_reps, expected_weight))
        self.assertIsNone(self.send(self.decision.model_copy(update={"action": "raise_load"}))[0].json()["proposal"])
        self.item.update(rir=3, equipmentStepKg=3)
        self.assertIsNone(self.send(self.decision.model_copy(update={"action": "raise_load"}))[0].json()["proposal"])
        self.item["equipmentStepKg"] = None
        reply = self.send(self.decision.model_copy(update={"action": "raise_load"}))[0].json()
        self.assertIsNone(reply["proposal"])
        self.assertIn("最小重量档位", reply["answer"])

    def test_adaptive_reply_places_only_real_facts_in_slots(self):
        followup = "你更想保持同样的节奏，还是把注意力放在这组的控制感上？"
        decision = self.decision.model_copy(update={"action": None, "draft": "{{e1}}\n" + followup})
        reply = self.send(decision)[0].json()
        self.assertIn("日志记录 9 次", reply["answer"])
        self.assertIn(followup, reply["answer"])
        for unsafe in ("可以直接做 40 次。", "先纠正你的膝内扣。", "{{e2}}"):
            invalid = decision.model_copy(update={"draft": "{{e1}}\n" + unsafe})
            reply = self.send(invalid)[0].json()
            self.assertNotIn(unsafe, reply["answer"])

    def test_cadence_is_an_interval_between_counts(self):
        sample = {"repIndex": 4, "actualInterval": 2.2, "targetInterval": 3.0, "tolerance": 0.45,
                  "source": "camera_rule", "assessment": "too_fast"}
        self.item["observation"] = {"sampledFrames":70, "observableFrames":63, "cues":[],
                                    "cameraReps":6, "manualReps":3, "cadence":[sample]}
        d = Decision(intent="technique", evidenceIDs=["s1"], advice="rhythm")
        answer = self.send(d)[0].json()["answer"]
        self.assertIn("上一次自动计数相隔 2.2 秒", answer)
        self.assertIn("手补 3 次", answer)
        self.assertNotIn("下放", answer)
        sample["assessment"] = "within_target"
        self.assertEqual(self.send(d)[0].status_code,422)

    def test_technique_only_reports_observed_coverage_and_cues(self):
        decision = Decision(intent="technique", advice="camera", evidenceIDs=["s1"])
        self.assertIn("没有动作观测", self.send(decision)[0].json()["answer"])
        self.item["observation"] = {"sampledFrames": 20, "observableFrames": 14, "cues": ["下一次放慢节奏"]}
        text = self.send(decision)[0].json()["answer"]
        self.assertIn("14/20", text)
        self.assertIn("下一次放慢节奏", text)
        self.item["observation"]["observableFrames"] = 30
        self.assertEqual(self.send(decision)[0].status_code, 422)

    def test_private_input_never_echoed_in_validation_errors(self):
        self.turn["evidence"].append(self.item)
        result, model = self.send()
        self.assertEqual(result.status_code, 422)
        self.assertNotIn(self.turn["question"], result.text)
        model.assert_not_awaited()

    def test_reported_pain_pauses_without_using_model_or_proposing_weight(self):
        self.turn["question"] = "我起身时膝盖疼，还加重吗？"
        result, model = self.send()
        self.assertIn("暂停", result.json()["answer"])
        self.assertIsNone(result.json()["proposal"])
        model.assert_not_awaited()
        self.turn["question"] = "没有疼痛，下一组安排呢？"
        self.assertEqual(self.send()[0].status_code, 200)

    def test_real_provider_request_contract_with_transport_double(self):
        seen = []
        def mock_handler(request):
            seen.append(request)
            self.assertEqual(request.url.path, "/v1/chat/completions")
            self.assertEqual(request.headers["authorization"], "Bearer fake-in-test")
            self.assertNotIn("device-a", request.content.decode())
            payload = {"choices":[{"message":{"content":self.decision.model_dump_json()}}]}
            return httpx.Response(200, json=payload)
        upstream = httpx.AsyncClient(transport=httpx.MockTransport(mock_handler))
        with patch("service.coach.httpx.AsyncClient", return_value=upstream):
            response = self.client.post("/coach/turn", json=self.turn, headers=self.headers)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(seen), 1)

    def test_malformed_provider_response_fails_closed(self):
        def mock_handler(_request):
            return httpx.Response(200, json={"choices":[{"message":{"content":'{"invented":"10 kg"}'}}]})
        upstream = httpx.AsyncClient(transport=httpx.MockTransport(mock_handler))
        with patch("service.coach.httpx.AsyncClient", return_value=upstream):
            response = self.client.post("/coach/turn", json=self.turn, headers=self.headers)
        self.assertEqual(response.status_code, 502)
        self.assertNotIn("10 kg", response.text)


if __name__ == "__main__":
    unittest.main()
