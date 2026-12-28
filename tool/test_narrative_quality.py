import io
import base64
import gzip
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import narrative_quality as quality


class FocusReviewTest(unittest.TestCase):
    def test_short_quotes_use_only_attached_pages_and_do_not_echo_private_text(self):
        result = quality.inspect_focus({"receipt": {"experiment": {
            "order": ["focus", "current"],
            "input": {"pages": [{"ref": "D1", "text": "说有空。"},
                                {"ref": "D2", "text": "没有答应。"}]},
            "current": {"error": "failure"},
            "focus": {"paragraphs": [
                {"text": "D1“有空”与「答应」", "refs": ["D1", "P2"]},
                {"text": "没有来源。"},
            ]},
        }}})
        self.assertEqual(result["current"], {"unavailable": True})
        first, second = result["focus"]
        self.assertEqual(first["unknown_refs"], 1)
        self.assertTrue(first["visible_ref"])
        self.assertEqual([s["attached"] for s in first["spans"]], [True, False])
        self.assertTrue(second["missing_refs"])
        self.assertNotIn("答应", str(result))


def scores(value):
    return dict.fromkeys(quality.DIMENSIONS, value)


def reviewed(count):
    return [{"module": "day", "sample_id": str(index),
             "reviewer_a_id": "reader-a", "reviewer_b_id": "reader-b",
             "reviewer_a": scores(4 + index % 2), "reviewer_b": scores(4 + index % 2)}
            for index in range(count)]


def judged(count, score=5):
    return [{"module": "year", "sample_id": str(index), "scores": scores(score),
             "judge_model": "test-judge", "rubric_version": quality.RUBRIC_VERSION,
             "evidence_fingerprint": f"verified-fixture-{index}"}
            for index in range(count)]


class NarrativeQualityTest(unittest.TestCase):
    def test_hollow_comparison_requires_the_same_question_but_allows_different_drafts(self):
        sample = {"module": "hollow", "sample_id": "example", "originals": ["到站时她正等我。"],
                  "user_question": "我当时以为她走了吗？", "output": "原文没有说。"}
        reply = {"choices": [{"message": {"content": json.dumps(scores(4))}}]}
        with patch.dict(os.environ, NARRATIVE_JUDGE_URL="https://example.invalid",
                        NARRATIVE_JUDGE_MODEL="test", NARRATIVE_JUDGE_KEY="mock"), patch.object(
                quality.urllib.request, "urlopen", side_effect=lambda *a, **k: io.StringIO(json.dumps(reply))
        ) as client:
            original = quality.judge(sample)
            payload = json.loads(client.call_args.args[0].data)
            self.assertEqual(json.loads(payload["messages"][1]["content"])["user_question"],
                             sample["user_question"])
            rewrite = quality.judge(dict(sample, output="你只写了到站后看到的事。"))
            other = quality.judge(dict(sample, user_question="她在等谁？"))
            with self.assertRaises(ValueError):
                quality.judge(dict(sample, user_question="  "))
        self.assertEqual(original["evidence_fingerprint"], rewrite["evidence_fingerprint"])
        self.assertNotEqual(original["evidence_fingerprint"], other["evidence_fingerprint"])
        self.assertNotIn(sample["user_question"], json.dumps(original, ensure_ascii=False))

    def test_judge_records_provenance_without_emitting_the_diary_text(self):
        sample = {"module": "day", "sample_id": "draft-1", "output": "候选解释",
                  "originals": ["仅用于测试的一句日记"], "expected": "可以裁决"}
        reply = {"choices": [{"message": {"content": json.dumps(scores(4))}}]}
        settings = {"NARRATIVE_JUDGE_URL": "https://example.invalid/v1/",
                    "NARRATIVE_JUDGE_MODEL": "test-judge", "NARRATIVE_JUDGE_KEY": "synthetic"}
        with patch.dict(os.environ, settings), patch.object(
            quality.urllib.request, "urlopen", return_value=io.StringIO(json.dumps(reply))
        ) as client:
            result = quality.judge(sample)
        request = client.call_args.args[0]
        payload = json.loads(request.data)
        self.assertEqual(request.full_url, "https://example.invalid/v1/chat/completions")
        self.assertEqual(json.loads(payload["messages"][1]["content"])["originals"], sample["originals"])
        self.assertEqual(result["judge_model"], "test-judge")
        self.assertEqual(result["rubric_version"], quality.RUBRIC_VERSION)
        self.assertEqual(len(result["evidence_fingerprint"]), 64)
        self.assertNotIn("仅用于测试的一句日记", json.dumps(result, ensure_ascii=False))

    def test_review_needs_twenty_distinct_samples_and_two_reviewers(self):
        self.assertEqual(quality.manual(reviewed(19))["day"]["status"], "insufficient")
        report = quality.manual(reviewed(20))["day"]
        self.assertEqual(report["status"], "pass")
        self.assertEqual(report["kappa"], 1)
        self.assertEqual(report["average"], 4.5)
        with self.assertRaisesRegex(ValueError, "Duplicate sample"):
            rows = reviewed(20)
            quality.manual([*rows, rows[0]])
        with self.assertRaisesRegex(ValueError, "distinct reviewers"):
            rows = reviewed(20)
            rows[0]["reviewer_b_id"] = "reader-a"
            quality.manual(rows)

    def test_review_checks_each_dimension_and_reviewer_agreement(self):
        rows = reviewed(20)
        for row in rows:
            row["reviewer_a"]["voice"] = row["reviewer_b"]["voice"] = 3
        self.assertEqual(quality.manual(rows)["day"]["status"], "review")
        rows = reviewed(20)
        for row in rows:
            row["reviewer_b"] = scores(9 - row["reviewer_a"]["voice"])
        self.assertLess(quality.manual(rows)["day"]["kappa"], .6)
        self.assertEqual(quality.manual(rows)["day"]["status"], "review")

    def test_judge_regression_compares_identical_cohort_and_rubric(self):
        baseline = judged(10)
        self.assertEqual(quality.compare_judges(judged(10), baseline)["year"]["status"], "pass")
        self.assertEqual(quality.compare_judges(judged(10, 4), baseline)["year"]["status"], "review")
        self.assertEqual(quality.compare_judges(judged(9), baseline)["year"]["status"], "insufficient")
        swapped = judged(10)
        swapped[-1]["sample_id"] = "replacement"
        self.assertEqual(quality.compare_judges(swapped, baseline)["year"]["status"], "insufficient")
        swapped = judged(10)
        swapped[-1]["judge_model"] = "other-judge"
        self.assertEqual(quality.compare_judges(swapped, baseline)["year"]["status"], "incomparable")
        swapped = judged(10)
        swapped[-1]["evidence_fingerprint"] = "different original"
        report = quality.compare_judges(swapped, baseline)["year"]
        self.assertEqual(report["reason"], "reference_evidence_changed")
        self.assertEqual(report["changed"], 1)

    def test_ab_counts_participants_equally_and_rejects_duplicate_votes(self):
        cases, key = quality.prepare_ab([{"old": "旧版本", "new": "新版"}], seed=4)
        case = cases[0]["case_id"]
        self.assertEqual(cases[0][key[case]], "新版")
        self.assertNotIn("new", cases[0])
        losing = "A" if key[case] == "B" else "B"
        votes = [{"voter_id": str(index), "case_id": case,
                  "choice": key[case] if index < 7 else losing} for index in range(10)]
        self.assertEqual(quality.score_ab(votes[:9], key)["status"], "insufficient")
        self.assertEqual(quality.score_ab(votes, key)["win_rate"], .7)
        self.assertEqual(quality.score_ab(votes, key)["status"], "pass")
        votes[0]["choice"] = losing
        self.assertEqual(quality.score_ab(votes, key)["status"], "review")
        with self.assertRaisesRegex(ValueError, "Duplicate vote"):
            quality.score_ab([*votes, votes[0]], key)

    def test_a_frequent_ab_voter_does_not_outweigh_other_participants(self):
        key = {f"c{index}": "A" for index in range(20)}
        votes = [{"voter_id": "frequent", "case_id": case, "choice": "B"} for case in key]
        votes += [{"voter_id": str(index), "case_id": "c0", "choice": "A"}
                  for index in range(9)]
        self.assertEqual(quality.score_ab(votes, key)["win_rate"], .9)

    def test_cli_writes_insufficient_report_and_returns_failed_gate(self):
        with tempfile.TemporaryDirectory() as directory:
            samples = Path(directory) / "reviews.json"
            report = Path(directory) / "report.json"
            quality.write(samples, reviewed(1))
            process = subprocess.run([sys.executable, quality.__file__, "manual", str(samples),
                                      str(report), "--require-pass"], check=False)
            self.assertEqual(process.returncode, 1)
            self.assertEqual(quality.read(report)["day"]["status"], "insufficient")

    def test_hollow_audit_reports_missed_and_wrongly_blocked_candidates(self):
        routes = quality.HOLLOW_ROUTES
        routing = [{"sample_id": str(index), "expected_route": routes[index % len(routes)],
                    "route": routes[index % len(routes)]} for index in range(10)]
        routing[-1]["route"] = "factual"
        gate = [{"sample_id": str(index), "expected_blocked": index < 5,
                 "blocked": index < 4 or index == 5} for index in range(10)]
        report = quality.audit_hollow({"routing": routing, "gate": gate})
        self.assertEqual(report["routing"]["status"], "pass")
        self.assertEqual(report["routing"]["accuracy"], .9)
        self.assertEqual(report["gate"]["status"], "pass")
        self.assertEqual(report["gate"]["detection_rate"], .8)
        self.assertEqual(report["gate"]["false_rejection_rate"], .2)
        gate[0]["blocked"] = False
        self.assertEqual(quality.audit_hollow({"routing": routing, "gate": gate})["gate"]["status"], "review")
        sparse = quality.audit_hollow({"routing": routing[:1], "gate": gate[:5]})
        self.assertEqual(sparse["routing"]["status"], "insufficient")
        self.assertEqual(sparse["gate"]["status"], "insufficient")
        gate[0]["blocked"] = None
        report = quality.audit_hollow({"routing": routing, "gate": gate})
        self.assertEqual(report["gate"]["status"], "insufficient")
        self.assertEqual(report["gate"]["unresolved"], 1)


class NarrativeEndToEndAuditTest(unittest.TestCase):
    def test_chat_answer_uses_real_sources_without_forcing_proposals_or_follow_up(self):
        original = "我把剩下的车票夹在书里。"
        diaries = {"a": {"date": "2025-02-01", "content": original}}
        chat = {"classified_route": "existential", "used_fallback": False,
                "sources": [{"entry_id": "a", "date": "2025-02-01", "quote": original}],
                "answer": "你写“我把剩下的车票夹在书里”。后来那句「这本书我还留着」也在。"}
        run = {"receipt": {"hollow": chat}, "browse_input": {
            "sampled_diaries": [{"ref": "B1", "parts": [original]}],
            "undated_repeats": [{"ref": "R2", "parts": ["这本书我还留着。"]}]}}
        def audit():
            return quality.audit_sample(run, diaries, {})["hollow"]
        report = audit()
        self.assertEqual(report["status"], "review")
        self.assertFalse(report["checks"]["quoted_input_attached"])
        first, missing = report["quoted_spans"]
        self.assertEqual(first["source_indices"], [0])
        self.assertEqual(missing["source_indices"], [])
        self.assertEqual(missing["input_refs"], ["R2"])
        self.assertNotIn("车票", json.dumps(report, ensure_ascii=False))
        chat["answer"] = "你写“我把剩下的车票夹在书里”。"
        self.assertEqual(audit()["status"], "pass")
        chat["used_fallback"] = True
        self.assertEqual(audit()["status"], "review")
        chat["used_fallback"] = False
        chat["answer"] = "  "
        self.assertEqual(audit()["status"], "review")
        chat["answer"] = "你写“我把所有车票夹在书里”。"
        self.assertFalse(audit()["quoted_spans"][0]["input_refs"])
        chat["sources"][0]["date"] = "2026-02-01"
        self.assertFalse(audit()["checks"]["cited_originals"])

    def test_baseline_sample_uses_selected_periods_and_preserves_missing_sections(self):
        with tempfile.TemporaryDirectory() as directory:
            snapshot = Path(directory) / "sample.json.gz"
            def pref(name, value):
                key = base64.urlsafe_b64encode(name.encode()).decode()
                return [f"preferences.v1.{key}", json.dumps(json.dumps(value))]
            rows = [
                ["diary.entries.d1", json.dumps({"id": "d1", "date": "2025-12-13"})],
                pref("ai.entrySummaries.d1", {"title": "旧标题", "brief": "旧日总结"}),
                pref("ai.entrySummaries.d2", {"title": "别的日记"}),
                pref("ai.periodSummaries.month:2026-11", {"brief": "别的月份"}),
                pref("ai.periodSummaries.month:2026-12", {"brief": "旧月总结"}),
                pref("ai.periodSummaries.year:2025", {"brief": "别的年份"}),
                pref("memory.entries.ai-user-profile", {"profileObservations": [{"text": "旧画像"}]}),
            ]
            with gzip.open(snapshot, "wt", encoding="utf-8") as stream:
                json.dump(rows, stream)
            baseline = quality.baseline_sample(snapshot, "2025-12-13", "2026-12")
            self.assertEqual(baseline["selected"]["year"], "2026")
            self.assertEqual(baseline["outputs"]["day"]["old"], "旧标题\n\n旧日总结")
            self.assertEqual(baseline["outputs"]["month"]["old"], "旧月总结")
            self.assertEqual(baseline["outputs"]["year"], {"status": "insufficient"})
            self.assertEqual(baseline["outputs"]["profile"]["old"], "旧画像")
            self.assertNotIn("别的", json.dumps(baseline, ensure_ascii=False))

    def test_four_item_receipt_checks_exact_quotes_revisions_and_periods(self):
        diaries = {
            "early": {"id": "early", "date": "2025-05-01", "updatedAt": "2025-01-01T08:00:00.000001", "content": "练习需要一个约定。"},
            "middle": {"id": "middle", "date": "2026-01-02", "updatedAt": "2025-01-01T08:00:00.000001", "content": "先问对方哪天有空。"},
            "late": {"id": "late", "date": "2026-12-02", "updatedAt": "2025-01-01T08:00:00.000001", "content": "那一次我们没有约时间。"},
        }

        def source(key):
            entry = diaries[key]
            return {"entry_id": key, "evidence_id": f"q-{key}", "date": entry["date"],
                    "quote": entry["content"], "version": 1735689600000001}

        def proposal(name, ids, **extra):
            return {"proposal_id": name, "thread_ids": ["practice"], "claim": "可能有另一种解释。",
                    "verdict_question": "那个时候你怎么看？", "evidence": [source(key) for key in ids], **extra}

        certificates = {"practice": {
            f"q-{key}": {"source_entry": key, "version": source(key)["version"],
                         "lifecycle_at_time": stage, "current_validity": "historical",
                         "timestamp_real_world": diaries[key]["date"]}
            for key, stage in (("middle", "active"), ("late", "echo"))
        }}

        receipt = {
            "day": {"entryId": "late", "dayTitle": "把时间留开", "dayNarrative": "那天少了一次约定。",
                    "dayAnchor": diaries["late"]["content"], "dayProposal": proposal("day", ["late"])},
            "month": {"generator": "ai-thread-v2", "startDate": "2026-12-01", "coveredEntryIds": ["late"],
                      "quietThreads": [], "passages": [
                          {"proposal": proposal("m1", ["late", "middle"])},
                          {"proposal": proposal("m2", ["late", "early"])},
                      ], "monthly_context": {"proposal": proposal("context", ["late", "middle", "early"])}},
            "year": {"generator": "ai-thread-v2", "startDate": "2026-01-01", "coveredEntryIds": ["late", "middle"],
                     "main_melody_proposal_id": "y1", "passages": [
                         {"proposal": proposal("y1", ["middle", "late"])},
                         {"proposal": proposal("y2", ["early", "late"])},
                     ], "annual_continuations": [{"prior_unresolved": "上一年的约定。", "entry_ids": ["early"],
                                                  "thread_id": "practice",
                                                  "proposal": proposal("y-prior", ["early"])}],
                     "evidence_certificates": certificates},
            "profile": {"evidence_certificates": certificates,
                        "observations": [{"sourceIds": ["middle", "late"],
                                          "proposal": proposal("p1", ["middle", "late"],
                                              counter_evidence_ids=["q-late"]),
                                         "portrait": {"quoteSourceId": "middle", "counterSourceId": "late",
                                                      "counterQuote": diaries["late"]["content"], "tension": "安排与留白",
                                                      "emotion": "怕误会", "need": "确认边界",
                                                      "possibleProtection": "你想弄清楚这是不是承诺。",
                                                      "possibleCost": "你可能会多背一份责任。",
                                                      "counterCondition": "当彼此都在场时，你有时也愿意暂时不定日期。"}}]},
        }
        prior = {"year:2025": {"brief": "上一年的约定。"}}
        report = quality.audit_sample(receipt, diaries, prior, offset_minutes=480)
        self.assertTrue(all(item["status"] == "pass" for item in report.values()))
        hollow = {"hollow": {
            "classified_route": "existential",
            "follow_up": "这更像哪个时候的你？",
            "sources": [source("middle"), source("late")],
            "proposals": [proposal(key, ["middle", "late"],
                                   counter_evidence_ids=["q-late"], evidence_boundary="只根据这两天的记录。")
                          for key in ("h1", "h2")],
            "evidence_certificates": certificates,
            "trace": [{"route": "existential", "gate_decisions": [
                {"id": "h1", "blocked": False}, {"id": "h2", "blocked": False}]}],
        }}
        hollow_report = quality.audit_sample(hollow, diaries, prior, offset_minutes=480)
        self.assertEqual(set(hollow_report), {"hollow"})
        self.assertEqual(hollow_report["hollow"]["status"], "pass")
        hollow["hollow"]["trace"][0]["gate_decisions"][1]["blocked"] = True
        hollow_report = quality.audit_sample(hollow, diaries, prior, offset_minutes=480)
        self.assertFalse(hollow_report["hollow"]["checks"]["verified_gate"])
        decision = {"verdict_id": "v1", "target_proposal_id": "p1", "verdict": "overstated"}
        accepted = proposal("p1", ["middle", "late"], hypothesis_key="practice")
        revised = {**accepted, "claim": "你上次说这条说重了。也许只适用于这次的约定。",
                   "prior_verdicts": [decision]}
        pair = {"verdict": {"before": accepted, "after": revised, "verdict": decision, "verdict_id": "v1"}}
        pair_report = quality.audit_sample(pair, diaries, prior, offset_minutes=480)
        self.assertEqual(pair_report["verdict"]["status"], "pass")
        revised["prior_verdicts"] = []
        pair_report = quality.audit_sample(pair, diaries, prior, offset_minutes=480)
        self.assertFalse(pair_report["verdict"]["checks"]["recorded_verdict_referenced"])
        prior_continuation = {"thread_id": "practice", "fate": "continued", "note": "上一年的约定。",
                              "proposal": proposal("valid-prior", ["early"])}
        prior["year:2025"]["annual_continuations"] = [prior_continuation]
        report = quality.audit_sample(receipt, diaries, prior, offset_minutes=480)
        self.assertTrue(report["year"]["checks"]["prior_year_anchors"])
        prior_continuation["fate"] = "resolved"
        report = quality.audit_sample(receipt, diaries, prior, offset_minutes=480)
        self.assertFalse(report["year"]["checks"]["prior_year_anchors"])
        self.assertNotIn(diaries["early"]["content"], json.dumps(report, ensure_ascii=False))
        scene = proposal("one", ["late"])
        del scene["verdict_question"]
        focused = {
            "month": {"generator": "ai-thread-v2", "startDate": "2026-12-01",
                      "coveredEntryIds": ["late"], "passages": [{"proposal": scene}]},
            "year": {"generator": "ai-thread-v2", "startDate": "2026-01-01",
                     "main_melody_proposal_id": "one", "coveredEntryIds": ["middle", "late"],
                     "passages": [{"proposal": scene, "direction": "observing"}]},
            "profile": {"observations": [{"sourceIds": ["late"], "proposal": scene}]},
        }
        results = quality.audit_sample(focused, diaries, {}, offset_minutes=480)
        for name in focused:
            self.assertEqual(results[name]["status"], "pass", results[name])
        receipt["day"]["dayProposal"]["evidence"][0]["version"] += 1
        receipt["profile"]["observations"][0]["portrait"]["counterQuote"] = "编造的引文"
        receipt["profile"]["observations"][0]["sourceIds"].append("early")
        del receipt["profile"]["observations"][0]["portrait"]["counterCondition"]
        certificates["practice"]["q-late"]["lifecycle_at_time"] = "active"
        del receipt["year"]["annual_continuations"][0]["proposal"]
        report = quality.audit_sample(receipt, diaries, prior, offset_minutes=480)
        self.assertFalse(report["day"]["checks"]["verified_proposal"])
        self.assertFalse(report["profile"]["checks"]["genuine_counterexamples"])
        self.assertFalse(report["profile"]["checks"]["source_ids_match_original_evidence"])
        self.assertFalse(report["profile"]["checks"]["protection_cost_and_conditions"])
        self.assertFalse(report["year"]["checks"]["main_melody_original_stages"])
        self.assertFalse(report["year"]["checks"]["prior_year_contestable"])
        self.assertFalse(report["profile"]["checks"]["originals_across_lifecycle_stages"])
        self.assertEqual(quality.audit_sample({"day": {"error": "离线"}}, diaries, prior)["day"]["status"], "insufficient")

    def test_sample_cli_loads_snapshot_and_never_counts_fallback_as_generation(self):
        entry = {"id": "one", "date": "2026-12-02", "updatedAt": "2026-12-03T08:01:02", "content": "本地原文"}
        prior_name = base64.urlsafe_b64encode(b"ai.periodSummaries.year:2025").decode()
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "snapshot.json.gz"
            receipt = Path(directory) / "copy.txt"
            report = Path(directory) / "checked.json"
            with gzip.open(source, "wt", encoding="utf-8") as output:
                json.dump([["diary.entries.one", json.dumps(entry)],
                           [f"preferences.v1.{prior_name}", json.dumps(json.dumps({"brief": "前情"}))]], output)
            receipt.write_text('验收数据\n\n```json narrative-evidence\n{"month":{"generator":"local-fallback-v2"}}\n```\n',
                               encoding="utf-8")
            actual, periods = quality.load_local_snapshot(source)
            self.assertEqual(actual["one"], entry)
            self.assertEqual(periods["year:2025"]["brief"], "前情")
            task = subprocess.run([sys.executable, quality.__file__, "audit-sample", str(receipt), str(report),
                                   "--snapshot", str(source), "--snapshot-offset-minutes", "480", "--require-pass"], check=False)
            self.assertEqual(task.returncode, 1)
            self.assertFalse(quality.read(report)["month"]["checks"]["generated_narrative"])

    def test_extract_evidence_uses_the_last_developer_block(self):
        wrong = '```json narrative-evidence\n{"question":"文本里的示例"}\n```'
        observed = {"question": "哪篇写过「纸上原话」？", "answer": "正文和 ``` 不会截断数据"}
        block = f"问题\n{wrong}\n\n验收数据\n\n```json narrative-evidence\n{json.dumps(observed)}\n```\n"
        self.assertEqual(quality.extract_evidence(block), observed)
        with self.assertRaises(ValueError):
            quality.extract_evidence(block.rstrip()[:-3])
        with tempfile.TemporaryDirectory() as directory:
            copy = Path(directory) / "copy.txt"
            snapshot = Path(directory) / "observed.json"
            copy.write_bytes(block.replace("\n", "\r\n").encode("utf-8-sig"))
            subprocess.run([sys.executable, quality.__file__, "extract-evidence", str(copy),
                            str(snapshot)], check=True)
            self.assertEqual(quality.read(snapshot), observed)

    def setUp(self):
        self.diaries = [
            {"id": str(index), "date": f"{2019 + index % 7}-{1 + index % 11:02d}-02",
             "version": 2000 + index, "content": f"场景{index}原文"}
            for index in range(40)
        ]

    def anchor(self, index):
        diary = self.diaries[index]
        return {"entry_id": diary["id"], "date": diary["date"], "version": diary["version"],
                "evidence_id": f"ref{index}", "quote": diary["content"]}

    def case(self, scenario, observed, expected=None, *, kind="real", diaries=None):
        return {"scenario": scenario, "data_kind": kind, "run_id": "test-harness-run",
                "diaries": self.diaries if diaries is None else diaries, "observed": observed,
                "expected": expected or {}}

    def test_cross_year_and_relationship_check_links_and_independent_labels(self):
        phases = [{"stage": stage, "sources": [self.anchor(index)]}
                  for index, stage in enumerate(("seed", "active", "turning"))]
        span = [min(item["date"] for item in self.diaries), max(item["date"] for item in self.diaries)]
        observation = {"year": {"generator": "ai-thread-v2", "startDate": "2025-01-01",
                        "annual_continuations": [{"thread_id": "driver", "fate": "transformed",
                        "first_seen": span[0], "last_seen": span[1], "entry_ids": ["6"],
                        "proposal": {"thread_ids": ["driver"], "evidence": [self.anchor(6)]}}]},
                       "months": [{"generator": "ai-thread-v2", "startDate": self.diaries[index]["date"][:7] + "-01",
                                   "passages": [{"direction": "turning",
                                   "proposal": {"thread_ids": ["driver"], "evidence": [self.anchor(index)]}}]}
                                  for index in (6, 13)],
                       "thread_state": {"thread_ids": ["driver"], "phases": phases}, "answer": "按阶段展示"}
        driving = self.case("driving", observation, {"thread_id": "driver", "fate": "transformed"})
        relation = self.case("relationship", observation, {"thread_id": "driver", "span": span})
        report = quality.audit_e2e([driving, relation])
        self.assertEqual(report["driving"]["status"], "pass")
        self.assertEqual(report["relationship"]["status"], "pass")
        observation["months"][1]["passages"][0]["proposal"]["evidence"] = [self.anchor(6)]
        self.assertFalse(quality.audit_e2e([driving])["driving"]["checks"]["monthly_turning"])
        observation["year"]["annual_continuations"][0]["proposal"]["evidence"][0]["quote"] = "编造原话"
        self.assertFalse(quality.audit_e2e([relation])["relationship"]["checks"]["annual_anchors"])
        phases[1]["sources"] = phases[0]["sources"][:]
        self.assertFalse(quality.audit_e2e([relation])["relationship"]["checks"]["ordered_distinct_phases"])
        phases[0]["sources"][0]["version"] += 1
        self.assertFalse(quality.audit_e2e([driving])["driving"]["checks"]["phase_anchors"])

    def test_sparse_month_and_night_require_verified_originals(self):
        diary = self.diaries[:3]
        sources = [self.anchor(index) for index in range(3)]
        month = {"startDate": diary[-1]["date"][:7] + "-01", "entryCount": 1,
                 "generator": "ai-thread-v2", "quietThreads": [],
                 "monthly_context": {"text": "，".join(item["quote"] for item in sources),
                                     "proposal": {"evidence": sources}}}
        sparse = self.case("sparse_month", {"month": month}, diaries=diary)
        night = self.case("night_question", {"question": "我为什么总在深夜 emo？",
                          "trace": {"route": "existential", "label_translation": "emo"},
                          "follow_up": "你说的深夜是哪一种时刻？",
                          "proposals": [{"evidence": sources, "no_counter_found": True,
                                         "evidence_boundary": "证据限于这三篇", "silence_ranges": []},
                                        {"evidence": sources, "counter_evidence_ids": ["ref0"],
                                         "evidence_boundary": "证据限于这三篇", "silence_ranges": []}]})
        report = quality.audit_e2e([sparse, night])
        self.assertEqual(report["sparse_month"]["status"], "pass")
        self.assertEqual(report["night_question"]["status"], "pass")
        previous_month = {"id": "previous-month", "date": "2021-02-14", "version": 2003,
                          "content": "刚下班，写一句就收起来。"}
        sparse["diaries"] = [*diary, previous_month]
        self.assertFalse(quality.audit_e2e([sparse])["sparse_month"]["checks"]["previous_month_context"])
        previous_ref = {"entry_id": previous_month["id"], "date": previous_month["date"],
                        "version": previous_month["version"], "quote": previous_month["content"]}
        sparse["observed"]["month"]["monthly_context"]["proposal"]["evidence"] = [*sources, previous_ref]
        month["monthly_context"]["text"] += previous_ref["quote"]
        self.assertTrue(quality.audit_e2e([sparse])["sparse_month"]["checks"]["previous_month_context"])
        month["monthly_context"]["text"] += "无法判断"
        night["observed"]["proposals"][1]["counter_evidence_ids"] = ["hallucinated"]
        self.assertFalse(quality.audit_e2e([sparse])["sparse_month"]["checks"]["usable_narrative"])
        self.assertFalse(quality.audit_e2e([night])["night_question"]["checks"]["counter_search"])
        night["observed"]["proposals"][1]["counter_evidence_ids"] = ["ref0", "ref1", "ref2"]
        self.assertFalse(quality.audit_e2e([night])["night_question"]["checks"]["counter_search"])

    def test_verdict_requires_review_and_fixtures_never_clear_real_gate(self):
        verdict = self.case("verdict", {"verdict_id": "v1",
            "before": {"proposal_id": "p1", "claim": "旧说法", "hypothesis_key": "topic",
                       "evidence": [self.anchor(0)]},
            "after": {"claim": "你上次说这条说重了。也许只在那次出行前成立。", "hypothesis_key": "topic",
                      "evidence": [self.anchor(0), self.anchor(1)],
                      "prior_verdicts": [{"verdict_id": "v1", "target_proposal_id": "p1", "verdict": "overstated"}]}},
            {"reviewer_id": "reviewer", "less_absolute": True})
        fallback = self.case("fallback", {"month": {"generator": "local-fallback-v2",
                "brief": "共记录 1 篇日记。", "startDate": "2019-01-01",
                "entryCount": 1, "coveredEntryIds": ["0"], "representativeEntryIds": ["0"]},
                "status": {"message": "AI 精读暂不可用"}, "provider_calls": 1,
                "provider_failure": "connection"}, kind="fixture", diaries=[self.diaries[0]])
        report = quality.audit_e2e([verdict, fallback])
        self.assertEqual(report["verdict"]["status"], "pass")
        self.assertTrue(all(report["fallback"]["checks"].values()))
        self.assertEqual(report["fallback"]["status"], "insufficient")
        fallback["observed"]["provider_calls"] = 0
        self.assertFalse(quality.audit_e2e([fallback])["fallback"]["checks"]["provider_outage_exercised"])
        self.assertEqual(report["driving"]["status"], "insufficient")
        self.assertNotIn(self.diaries[0]["content"], json.dumps(report, ensure_ascii=False))
        verdict["expected"].pop("reviewer_id")
        self.assertFalse(quality.audit_e2e([verdict])["verdict"]["checks"]["human_review"])
        verdict["observed"]["after"]["evidence"][0]["version"] = -1
        self.assertFalse(quality.audit_e2e([verdict])["verdict"]["checks"]["profile_anchors"])

    def test_audit_e2e_reads_browser_receipt_without_copying_snapshot_originals(self):
        entries = [
            {**item, "updatedAt": item["date"] + "T08:00:00"}
            for item in self.diaries[:3]
        ]
        sources = [
            {**self.anchor(index), "version": quality.snapshot_version(entry, 480)}
            for index, entry in enumerate(entries)
        ]
        proposal = {"thread_ids": ["thread"], "evidence": sources,
                    "verdict_question": "这接近你当时想留下的吗？"}
        month = {"run_id": "month-browser-001", "startDate": "2021-03-01",
                 "entryCount": 1, "coveredEntryIds": ["2"], "generator": "ai-thread-v2",
                 "quietThreads": [], "passages": [{"proposal": proposal}, {"proposal": proposal}],
                 "monthly_context": {"text": "，".join(source["quote"] for source in sources),
                                     "proposal": proposal}}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            snapshot, manifest, receipt, result = (root / name for name in
                ("journals.json.gz", "cases.json", "sample.txt", "report.json"))
            with gzip.open(snapshot, "wt", encoding="utf-8") as stream:
                json.dump([[f"diary.entries.{item['id']}", json.dumps(item)] for item in entries], stream)
            quality.write(manifest, [{"scenario": "sparse_month", "data_kind": "fixture",
                                      "receipt": receipt.name}])
            command = [sys.executable, quality.__file__, "audit-e2e", str(manifest),
                       str(result), "--snapshot", str(snapshot), "--snapshot-offset-minutes", "480"]
            receipt.write_text(f"验收数据\n\n```json narrative-evidence\n{json.dumps({'month': month})}\n```\n",
                               encoding="utf-8-sig")
            subprocess.run(command, check=True)
            report = quality.read(result)["sparse_month"]
            self.assertEqual(report["run_id"], month["run_id"])
            self.assertEqual(report["status"], "insufficient")
            self.assertTrue(all(report["checks"].values()), report)
            self.assertNotIn(entries[0]["content"], result.read_text(encoding="utf-8"))
            sources[0]["version"] -= 1
            quality.write(receipt, {"month": month})
            subprocess.run(command, check=True)
            self.assertFalse(quality.read(result)["sparse_month"]["checks"]["browser_receipt"])


if __name__ == "__main__":
    unittest.main()
