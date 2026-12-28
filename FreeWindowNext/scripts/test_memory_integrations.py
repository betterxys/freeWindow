#!/usr/bin/env python3
import datetime
import json
import os
import pathlib
import tempfile
import unittest
import urllib.error
import urllib.request
from unittest import mock

import memory_integrations as mi
import nightly_review as nr
import rhythm_memory as rm


class MemoryIntegrationTests(unittest.TestCase):
    def _build_fake_memory_hub(self, root: pathlib.Path) -> pathlib.Path:
        state_dir = root / "state"
        rules_dir = root / "app" / "memory_hub"
        state_dir.mkdir(parents=True, exist_ok=True)
        rules_dir.mkdir(parents=True, exist_ok=True)
        tasks_path = state_dir / "tasks.json"
        rules_path = rules_dir / "task_rules.json"

        tasks_path.write_text(json.dumps({
            "task-closed": {
                "id": "task-closed",
                "title": "历史已归档任务",
                "project": "legacy",
                "status": "CLOSED",
                "updated_at": "2026-12-25T20:00:00+08:00",
            },
            "task-excluded": {
                "id": "task-excluded",
                "title": "排除的运维杂项",
                "project": "ops-noise",
                "status": "OPEN",
                "updated_at": "2026-12-25T19:00:00+08:00",
            },
            "task-fw": {
                "id": "task-fw",
                "title": "FreeWindow AI 架构升级",
                "project": "freewindow-next",
                "project_label": "FreeWindowNext",
                "status": "OPEN",
                "aliases": ["freewindow-next", "摄像头功耗优化"],
                "next_step": "验证 sk-secret1234567890abcd 脱敏并完成发布",
                "updated_at": "2026-12-24T10:00:00+08:00",
            },
            "task-eval": {
                "id": "task-eval",
                "title": "评测集验收管线",
                "project": "eval-pipeline",
                "project_label": "评测体系",
                "status": "OPEN",
                "aliases": ["eval-pipeline"],
                "next_step": "补齐边界样本",
                "updated_at": "2026-12-25T18:00:00+08:00",
            },
        }, ensure_ascii=False), encoding="utf-8")

        rules_path.write_text(json.dumps({
            "focus": [
                {"status": "priority", "ids": ["task-fw"], "match": ["freewindow-next"]},
                {"status": "excluded", "ids": ["task-excluded"], "match": ["ops-noise"]},
            ]
        }, ensure_ascii=False), encoding="utf-8")
        return tasks_path

    def test_memory_hub_loader_filters_ranks_sanitizes_and_degrades(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            tasks_path = self._build_fake_memory_hub(root)
            active = mi.load_memory_hub_tasks(tasks_file=tasks_path, limit=30)
            self.assertEqual([t["id"] for t in active], ["task-fw", "task-eval"])
            self.assertEqual(active[0]["personal_focus"], "priority")
            self.assertEqual(active[0]["project"], "FreeWindowNext")
            self.assertIn("[REDACTED]", active[0]["next_step"])
            self.assertNotIn("sk-secret1234567890abcd", active[0]["next_step"])

            # Missing & malformed JSON degrade silently
            self.assertEqual(mi.load_memory_hub_tasks(tasks_file=root / "missing.json"), [])
            bad = root / "bad.json"
            bad.write_text("{broken json", encoding="utf-8")
            self.assertEqual(mi.load_memory_hub_tasks(tasks_file=bad), [])
            self.assertEqual(mi.load_memory_hub_task_index(tasks_file=bad), {})

    def test_canonical_task_id_bill_aggregation_in_rhythm_and_nightly(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            tasks_path = self._build_fake_memory_hub(root)
            records = [
                {
                    "ts": "2026-12-25T10:45:00+08:00",
                    "event": "break_started",
                    "task_tag": "常规专注",
                    "payload": {"work_elapsed_s": "2700"},
                },
                {
                    "ts": "2026-12-25T10:45:03+08:00",
                    "event": "auto_task_tagged",
                    "task_tag": "FreeWindow架构",
                    "payload": {
                        "tag": "FreeWindow架构",
                        "duration_s": "2700",
                        "source": "ai",
                        "canonical_task_id": "task-fw",
                        "canonical_task_title": "FreeWindow AI 架构升级",
                        "canonical_project": "FreeWindowNext",
                        "tag_match_source": "memory_hub_ai",
                    },
                },
                # Second segment with a different display tag but same canonical_task_id -> MUST merge!
                {
                    "ts": "2026-12-25T14:30:00+08:00",
                    "event": "auto_task_tagged",
                    "task_tag": "FreeWindow单测",
                    "payload": {
                        "tag": "FreeWindow单测",
                        "duration_s": "1800",
                        "source": "heuristic",
                        "canonical_task_id": "task-fw",
                        "tag_match_source": "memory_hub_heuristic",
                    },
                },
                {
                    "ts": "2026-12-25T14:30:05+08:00",
                    "event": "auto_reset_natural_break",
                    "task_tag": "常规专注",
                    "payload": {"work_elapsed_s": "1800"},
                },
                # Unmatched segment keeps its automatic tag
                {
                    "ts": "2026-12-25T16:00:00+08:00",
                    "event": "break_started",
                    "task_tag": "临时排障脚本",
                    "payload": {"work_elapsed_s": "900"},
                },
            ]

            summary = nr.summarize_records("2026-12-25", records, memory_hub_tasks_file=tasks_path)
            bill = summary["task_time_bill"]
            self.assertEqual(len(bill), 2)
            self.assertEqual(bill[0]["canonical_task_id"], "task-fw")
            self.assertEqual(bill[0]["tag"], "FreeWindow AI 架构升级")
            self.assertEqual(bill[0]["canonical_project"], "FreeWindowNext")
            self.assertEqual(bill[0]["minutes"], 75.0)
            self.assertEqual(bill[0]["sessions"], 2)
            self.assertEqual(bill[1]["tag"], "临时排障脚本")
            self.assertNotIn("canonical_task_id", bill[1])

            md = nr.render_markdown(summary)
            self.assertIn("FreeWindow AI 架构升级（FreeWindowNext）", md)

            logs_dir = root / "logs"
            logs_dir.mkdir()
            (logs_dir / "2026-12-25.jsonl").write_text(
                "\n".join(json.dumps(r, ensure_ascii=False) for r in records) + "\n",
                encoding="utf-8",
            )
            rhythm_stats = rm.aggregate_rhythm_window(
                logs_dir=logs_dir,
                days=7,
                end_date=datetime.date(2026, 12, 25),
                memory_hub_tasks_file=tasks_path,
            )
            self.assertEqual(rhythm_stats["project_time_bill"][0]["canonical_task_id"], "task-fw")
            self.assertEqual(rhythm_stats["memory_hub_active_tasks_count"], 2)
            self.assertGreater(rhythm_stats["auto_tag_stats"]["canonical_coverage_pct"], 60.0)

    def test_proxy_bypass_policy_for_local_and_woa(self):
        self.assertTrue(mi.should_bypass_proxy("http://127.0.0.1:18888/v1/default/banks/personal/memories/recall"))
        self.assertTrue(mi.should_bypass_proxy("http://localhost:28888/v1/default/banks/personal/memories/recall"))
        self.assertTrue(mi.should_bypass_proxy("https://tokenlink.woa.com/openapi/v1/chat/completions"))
        self.assertFalse(mi.should_bypass_proxy("https://api.openai.com/v1/chat/completions"))

        seen = {}

        class FakeResp:
            status = 200
            def __enter__(self): return self
            def __exit__(self, *a): return False
            def read(self): return b"{}"

        class FakeOpener:
            def open(self, req, timeout=None):
                seen["via"] = "direct_opener"
                seen["timeout"] = timeout
                return FakeResp()

        def fake_build_opener(*handlers):
            seen["proxies"] = handlers[0].proxies
            return FakeOpener()

        req_woa = urllib.request.Request("https://tokenlink.woa.com/openapi/v1/chat/completions", method="POST")
        with mock.patch("urllib.request.build_opener", side_effect=fake_build_opener):
            mi.open_url_with_proxy_policy(req_woa, timeout=45)
        self.assertEqual(seen["via"], "direct_opener")
        self.assertEqual(seen["proxies"], {})
        self.assertEqual(seen["timeout"], 45)

    def test_hindsight_rest_recall_success_and_sanitization(self):
        captured = {}

        class FakeResp:
            status = 200
            def __enter__(self): return self
            def __exit__(self, *a): return False
            def read(self):
                return json.dumps({
                    "results": [
                        {
                            "id": "m1",
                            "text": "本周已将 FreeWindowNext 升级到 Phase 2，测试账号 alice@corp.com token=sk-secret9876543210。",
                            "type": "experience",
                        }
                    ]
                }, ensure_ascii=False).encode("utf-8")

        class FakeOpener:
            def open(self, req, timeout=None):
                captured["url"] = req.full_url
                captured["auth"] = req.headers.get("Authorization")
                captured["timeout"] = timeout
                captured["body"] = json.loads(req.data.decode("utf-8"))
                return FakeResp()

        env = {
            "HINDSIGHT_BASE_URL": "http://127.0.0.1:28888",
            "HINDSIGHT_BANK": "personal",
            "HINDSIGHT_API_TOKEN": "hs-secret-token-xyz",
        }
        snippets, meta = mi.recall_hindsight(
            "FreeWindowNext 近期进展",
            env=env,
            config_paths=[],
            opener_factory=lambda: FakeOpener(),
        )
        self.assertEqual(captured["url"], "http://127.0.0.1:28888/v1/default/banks/personal/memories/recall")
        self.assertEqual(captured["auth"], "Bearer hs-secret-token-xyz")
        self.assertEqual(captured["timeout"], 2.5)
        self.assertEqual(captured["body"]["budget"], "low")
        self.assertEqual(captured["body"]["max_tokens"], 400)
        self.assertTrue(meta["hindsight_used"])
        self.assertEqual(meta["hindsight_hits"], 1)
        self.assertEqual(len(snippets), 1)
        self.assertIn("[EMAIL]", snippets[0])
        self.assertIn("[REDACTED]", snippets[0])
        self.assertNotIn("sk-secret9876543210", snippets[0])
        self.assertNotIn("hs-secret-token-xyz", json.dumps(meta))

    def test_hindsight_timeout_disconnect_and_nightly_injection(self):
        class TimeoutOpener:
            def open(self, req, timeout=None):
                raise TimeoutError("timed out")

        snippets, meta = mi.recall_hindsight(
            "FreeWindowNext",
            env={"HINDSIGHT_BASE_URL": "http://127.0.0.1:18888", "HINDSIGHT_API_TOKEN": "tok"},
            config_paths=[],
            opener_factory=lambda: TimeoutOpener(),
        )
        self.assertEqual(snippets, [])
        self.assertFalse(meta["hindsight_used"])
        self.assertEqual(meta["hindsight_error_kind"], "timeout")

        class ConnRefusedOpener:
            def open(self, req, timeout=None):
                raise urllib.error.URLError("Connection refused")

        snippets2, meta2 = mi.recall_hindsight(
            "FreeWindowNext",
            env={"HINDSIGHT_BASE_URL": "http://127.0.0.1:18888", "HINDSIGHT_API_TOKEN": "tok"},
            config_paths=[],
            opener_factory=lambda: ConnRefusedOpener(),
        )
        self.assertEqual(snippets2, [])
        self.assertFalse(meta2["hindsight_used"])
        self.assertEqual(meta2["hindsight_error_kind"], "network_error")

        # Verify nightly_review.collect_hindsight_review_context issues at most 2 recalls and injects into payload
        call_count = {"n": 0}

        class GoodOpener:
            def open(self, req, timeout=None):
                call_count["n"] += 1
                class R:
                    status = 200
                    def __enter__(self): return self
                    def __exit__(self, *a): return False
                    def read(self):
                        return json.dumps({"results": [{"text": f"进展片段 {call_count['n']}"}]}).encode("utf-8")
                return R()

        sample_summary = {
            "date": "2026-12-25",
            "task_time_bill": [
                {"tag": "FreeWindow AI 架构升级", "canonical_project": "FreeWindowNext", "minutes": 90.0, "sessions": 2, "share_pct": 60.0},
                {"tag": "评测集验收管线", "canonical_project": "评测体系", "minutes": 45.0, "sessions": 1, "share_pct": 30.0},
                {"tag": "第三任务", "minutes": 15.0, "sessions": 1, "share_pct": 10.0},
            ],
        }
        hs_ctx, hs_meta = nr.collect_hindsight_review_context(
            sample_summary,
            cfg={},
            env={"HINDSIGHT_BASE_URL": "http://127.0.0.1:18888", "HINDSIGHT_API_TOKEN": "tok"},
            config_paths=[],
            opener_factory=lambda: GoodOpener(),
        )
        self.assertEqual(call_count["n"], 2)
        self.assertTrue(hs_meta["hindsight_used"])
        self.assertEqual(hs_meta["hindsight_hits"], 2)
        self.assertEqual(hs_meta["query_source"], "day_tasks")
        payload = nr.build_openai_review_payload(sample_summary, "hy4", hindsight_context=hs_ctx)
        user_json = json.loads(payload["messages"][1]["content"])
        self.assertIn("hindsight_context", user_json)
        self.assertEqual(len(user_json["hindsight_context"]), 2)
        self.assertEqual(payload["max_tokens"], 65536)

    def test_hindsight_query_source_priority_and_memory_hub_fallback(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            tasks_path = self._build_fake_memory_hub(root)
            captured_queries = []

            class RecordingOpener:
                def open(self, req, timeout=None):
                    body = json.loads(req.data.decode("utf-8"))
                    captured_queries.append((req.full_url, timeout, body["query"]))

                    class R:
                        status = 200
                        def __enter__(self): return self
                        def __exit__(self, *a): return False
                        def read(self):
                            return json.dumps({
                                "results": [{"text": f"关于 {body['query'][:16]} 的近期进展"}]
                            }, ensure_ascii=False).encode("utf-8")
                    return R()

            env = {"HINDSIGHT_BASE_URL": "http://127.0.0.1:18888", "HINDSIGHT_API_TOKEN": "tok"}

            # 1) top_apps takes precedence over Memory Hub fallback when dev app >= 10m
            captured_queries.clear()
            top_app_summary = {
                "date": "2026-12-25",
                "task_time_bill": [{"tag": "常规专注", "minutes": 20.0, "sessions": 1, "share_pct": 100.0}],
                "top_app_minutes": [["Cursor", 18], ["Safari", 5]],
            }
            ctx_app, meta_app = nr.collect_hindsight_review_context(
                top_app_summary,
                cfg={},
                env=env,
                config_paths=[],
                opener_factory=lambda: RecordingOpener(),
                memory_hub_tasks_file=tasks_path,
            )
            self.assertEqual(meta_app["query_source"], "top_apps")
            self.assertTrue(meta_app["hindsight_used"])
            self.assertEqual(len(captured_queries), 1)
            self.assertIn("Cursor", captured_queries[0][2])

            # 2) memory_hub_fallback fires when day tasks are only "常规专注" and no dev app >= 10m (12-25 case!)
            captured_queries.clear()
            empty_day_summary = {
                "date": "2026-12-25",
                "task_time_bill": [{"tag": "常规专注", "minutes": 8.0, "sessions": 1, "share_pct": 100.0}],
                "top_app_minutes": [["Cursor", 6], ["Safari", 2]],
            }
            ctx_fb, meta_fb = nr.collect_hindsight_review_context(
                empty_day_summary,
                cfg={},
                env=env,
                config_paths=[],
                opener_factory=lambda: RecordingOpener(),
                memory_hub_tasks_file=tasks_path,
            )
            self.assertEqual(meta_fb["query_source"], "memory_hub_fallback")
            self.assertTrue(meta_fb["hindsight_used"])
            self.assertEqual(meta_fb["hindsight_queries"], 2)
            self.assertEqual(meta_fb["hindsight_hits"], 2)
            self.assertIsNone(meta_fb["hindsight_error_kind"])
            self.assertEqual(len(ctx_fb), 2)
            # First query must be the personal_focus priority task ("task-fw")
            self.assertIn("FreeWindow AI 架构升级", captured_queries[0][2])
            self.assertEqual(captured_queries[0][1], 2.5)
            self.assertIn("评测集验收管线", captured_queries[1][2])

            # 3) none when Memory Hub file is missing and day has no queryable topics
            ctx_none, meta_none = nr.collect_hindsight_review_context(
                empty_day_summary,
                cfg={},
                env=env,
                config_paths=[],
                opener_factory=lambda: RecordingOpener(),
                memory_hub_tasks_file=root / "missing-tasks.json",
            )
            self.assertEqual(ctx_none, [])
            self.assertFalse(meta_none["hindsight_used"])
            self.assertEqual(meta_none["query_source"], "none")
            self.assertEqual(meta_none["hindsight_error_kind"], "no_query_topics")

    def test_memory_hub_14d_hard_ttl_date_parsing_and_derived_fallback(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            state_dir = root / "state"
            derived_dir = state_dir / "derived"
            derived_dir.mkdir(parents=True, exist_ok=True)
            tasks_path = state_dir / "tasks.json"
            ref_day = datetime.date(2026, 12, 28)

            # All tasks in tasks.json are >14d November zombies with non-ISO updated_at ("未定", "12:18", "11-30")
            tasks_path.write_text(json.dumps({
                "ZOMBIE-UNDEF": {
                    "id": "ZOMBIE-UNDEF",
                    "title": "旧任务未定",
                    "project": "legacy",
                    "status": "OPEN",
                    "updated_at": "未定",
                    "source_day": "2026-11-24",
                    "due": "11-30",
                },
                "ZOMBIE-TIME": {
                    "id": "ZOMBIE-TIME",
                    "title": "旧任务纯时间",
                    "project": "legacy",
                    "status": "OPEN",
                    "updated_at": "12:18",
                    "source_day": "2026-11-27",
                    "due": "11-27",
                },
                "TASK-BUS-1202": {
                    "id": "TASK-BUS-1202",
                    "title": "合版班车 1202 分工与执行流程，14:00 会议对齐",
                    "project": "bus",
                    "status": "OPEN",
                    "updated_at": "11-30",
                    "source_day": "2026-11-30",
                    "due": "12-02",
                },
                "OVERDUE-STALE": {
                    "id": "OVERDUE-STALE",
                    "title": "过期超7天任务",
                    "project": "ops",
                    "status": "OPEN",
                    "updated_at": "2026-12-16",
                    "source_day": "2026-12-16",
                    "due": "2026-12-17",
                },
            }, ensure_ascii=False), encoding="utf-8")

            # Without derived files, 100% of zombies are filtered out -> [] (and fallback queries -> [])
            self.assertEqual(mi.load_memory_hub_tasks(tasks_file=tasks_path, reference_date=ref_day), [])
            self.assertEqual(
                mi.build_memory_hub_fallback_queries(tasks_file=tasks_path, max_queries=2)
                if datetime.date.today() == ref_day else [],
                [],
            )

            # Add weekend insufficient_evidence shells + Friday 2026-12-25 valid derived file
            for wk in ("2026-12-26", "2026-12-27"):
                (derived_dir / f"{wk}.json").write_text(json.dumps({
                    "reasoning_effort": "insufficient_evidence",
                    "result": {"priorities": [], "candidates": [], "blockers": [], "task_observations": []},
                }, ensure_ascii=False), encoding="utf-8")

            (derived_dir / "2026-12-25.json").write_text(json.dumps({
                "reasoning_effort": "high",
                "result": {
                    "priorities": [
                        {
                            "task_id": "TASK-BUS-1202",
                            "next_step": "核实 12-30 与 01-07 两批班车排期",
                            "why": "按 7 天顺延需要核对",
                        }
                    ],
                    "candidates": [
                        {"title": "RSI 坑位核实", "next_step": "确认先看合版还是搜索坑位"},
                    ],
                    "blockers": [
                        {"text": "分组资料库搜索已发预发；仍待回归确认。"},
                    ],
                    "task_observations": [],
                },
            }, ensure_ascii=False), encoding="utf-8")

            fresh = mi.load_memory_hub_tasks(tasks_file=tasks_path, reference_date=ref_day, limit=10)
            ids = [t["id"] for t in fresh]
            self.assertIn("TASK-BUS-1202", ids)
            self.assertNotIn("ZOMBIE-UNDEF", ids)
            self.assertNotIn("ZOMBIE-TIME", ids)
            self.assertNotIn("OVERDUE-STALE", ids)
            bus_item = next(t for t in fresh if t["id"] == "TASK-BUS-1202")
            self.assertIn("12-30", bus_item["title"])
            self.assertNotIn("1202", bus_item["title"])
            self.assertTrue(any(t.get("derived_kind") == "candidate" and t["title"] == "RSI 坑位核实" for t in fresh))
            self.assertTrue(any(t.get("derived_kind") == "blocker" and "分组资料库搜索已发预发" in t["title"] for t in fresh))


if __name__ == "__main__":
    unittest.main()
