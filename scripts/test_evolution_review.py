#!/usr/bin/env python3
import datetime
import io
import json
import os
import pathlib
import tempfile
import unittest
import urllib.error
from unittest import mock

import evolution_review as er


def _write_jsonl(path: pathlib.Path, records: list) -> None:
    lines = [json.dumps(r, ensure_ascii=False) for r in records]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


class EvolutionReviewTests(unittest.TestCase):
    def test_parse_jsonl_ignores_corrupt_and_non_dict_lines(self):
        with tempfile.TemporaryDirectory() as td:
            p = pathlib.Path(td) / "2026-12-25.jsonl"
            p.write_text(
                "\n".join([
                    '{"event":"app_started","payload":{"ax_trusted":"true"}}',
                    "",
                    "{broken json",
                    '["a list, not a dict"]',
                    '{"event":"window_snap","payload":{"app":"Cursor"}}',
                ]) + "\n",
                encoding="utf-8",
            )
            recs = er.parse_jsonl(p)
            self.assertEqual(len(recs), 2)
            self.assertEqual([r["event"] for r in recs], ["app_started", "window_snap"])

    def test_ai_feature_metrics_rates_and_auto_backoff(self):
        records = [
            # workspace_nl_layout: 4 exposed, 3 acted (avg latency 2.0s), 1 ignored, 1 overridden (12s) -> healthy keep
            {"event": "feature_exposed", "payload": {"feature": "workspace_nl_layout", "trigger": "qs", "context": "1"}},
            {"event": "feature_acted", "payload": {"feature": "workspace_nl_layout", "action": "apply", "latency_s": "1.0"}},
            {"event": "feature_exposed", "payload": {"feature": "workspace_nl_layout", "trigger": "qs", "context": "2"}},
            {"event": "feature_acted", "payload": {"feature": "workspace_nl_layout", "action": "apply", "latency_s": 3.0}},
            {"event": "feature_overridden", "payload": {"feature": "workspace_nl_layout", "override": "drag", "within_s": "12.0"}},
            {"event": "feature_exposed", "payload": {"feature": "workspace_nl_layout", "trigger": "qs", "context": "3"}},
            {"event": "feature_ignored", "payload": {"feature": "workspace_nl_layout", "reason": "dismissed"}},
            {"event": "feature_exposed", "payload": {"feature": "workspace_nl_layout", "trigger": "qs", "context": "4"}},
            {"event": "feature_acted", "payload": {"feature": "workspace_nl_layout", "action": "apply", "latency_s": "2.0"}},
            # workspace_scene_nudge: 3 consecutive ignores -> auto_backoff_triggered
            {"event": "feature_exposed", "payload": {"feature": "workspace_scene_nudge", "trigger": "t1"}},
            {"event": "feature_ignored", "payload": {"feature": "workspace_scene_nudge", "reason": "timeout"}},
            {"event": "feature_exposed", "payload": {"feature": "workspace_scene_nudge", "trigger": "t2"}},
            {"event": "feature_ignored", "payload": {"feature": "workspace_scene_nudge", "reason": "auto_faded"}},
            {"event": "feature_exposed", "payload": {"feature": "workspace_scene_nudge", "trigger": "t3"}},
            {"event": "feature_ignored", "payload": {"feature": "workspace_scene_nudge", "reason": "dismissed"}},
            # auto_task_tagger: 2 ignores then acted -> streak resets, no backoff
            {"event": "feature_exposed", "payload": {"feature": "auto_task_tagger", "trigger": "c1"}},
            {"event": "feature_ignored", "payload": {"feature": "auto_task_tagger", "reason": "timeout"}},
            {"event": "feature_exposed", "payload": {"feature": "auto_task_tagger", "trigger": "c2"}},
            {"event": "feature_ignored", "payload": {"feature": "auto_task_tagger", "reason": "timeout"}},
            {"event": "feature_exposed", "payload": {"feature": "auto_task_tagger", "trigger": "c3"}},
            {"event": "feature_acted", "payload": {"feature": "auto_task_tagger", "action": "kept", "latency_s": "0.5"}},
        ]
        ai = er.summarize_ai_features(records)
        self.assertEqual(len(ai), 11)

        nl = ai["workspace_nl_layout"]
        self.assertEqual(nl["exposed"], 4)
        self.assertEqual(nl["acted"], 3)
        self.assertEqual(nl["ignored"], 1)
        self.assertEqual(nl["overridden"], 1)
        self.assertAlmostEqual(nl["adoption_rate"], 0.75)
        self.assertAlmostEqual(nl["ignore_rate"], 0.25)
        self.assertAlmostEqual(nl["override_rate"], 0.25)
        self.assertAlmostEqual(nl["avg_acted_latency_s"], 2.0)
        self.assertAlmostEqual(nl["avg_override_within_s"], 12.0)
        self.assertFalse(nl["auto_backoff_triggered"])

        nudge = ai["workspace_scene_nudge"]
        self.assertEqual(nudge["consecutive_ignores"], 3)
        self.assertTrue(nudge["auto_backoff_triggered"])
        self.assertEqual(nudge["backoff_reason"], "consecutive_ignores")
        self.assertEqual(nudge["ignore_reasons"], {"timeout": 1, "auto_faded": 1, "dismissed": 1})

        tagger = ai["auto_task_tagger"]
        self.assertEqual(tagger["consecutive_ignores"], 0)
        self.assertEqual(tagger["max_consecutive_ignores"], 2)
        self.assertFalse(tagger["auto_backoff_triggered"])

    def test_zero_usage_detection_and_verdict_thresholds(self):
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td)
            # Provide 5 earlier active baseline days (Dec 19-23) + 2 active recent days (Dec 24-25) = 7 full active days
            # so full-sample deprecation vs tune vs keep verdicts are exercised accurately.
            for d_str in ("2026-12-19", "2026-12-21", "2026-12-22", "2026-12-23"):
                _write_jsonl(logs_dir / f"{d_str}.jsonl", [
                    {"event": "app_started", "payload": {"ax_trusted": "true"}},
                    {"event": "resumed_working", "payload": {"work_elapsed_s": "600"}},
                    {"event": "window_snap", "payload": {"app": "Cursor"}},
                    {"event": "window_snap", "payload": {"app": "Safari"}},
                    {"event": "paused_away", "payload": {"work_elapsed_s": "600"}},
                ])
            # Baseline active day (Dec 20): flow_natural_break had activity, recent 2 active days none -> should be 调优
            _write_jsonl(logs_dir / "2026-12-20.jsonl", [
                {"event": "app_started", "payload": {"ax_trusted": "true"}},
                {"event": "resumed_working", "payload": {"work_elapsed_s": "900"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
                {"event": "feature_exposed", "payload": {"feature": "flow_natural_break", "trigger": "45m"}},
                {"event": "feature_acted", "payload": {"feature": "flow_natural_break", "action": "grace", "latency_s": "1.0"}},
            ])
            # Recent active day 1 (Dec 24):
            _write_jsonl(logs_dir / "2026-12-24.jsonl", [
                {"event": "app_started", "payload": {"ax_trusted": "true"}},
                {"event": "resumed_working", "payload": {"work_elapsed_s": "600"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
                {"event": "focus_other_display", "payload": {"target_app": "Cursor"}},
                {"event": "paused_away", "payload": {"work_elapsed_s": "600"}},
            ])
            # Recent active day 2 (2026-12-25):
            # - hotkey_window_mgmt: snaps -> 保留
            # - quick_switcher: 6 opened, 0 picked, 6 cancelled -> 调优 (low efficiency)
            # - forced_break: 2 started, 1 escaped (50%) -> 调优 (low efficiency)
            # - posture_monitor: 1 calibrated, 1 alert -> 保留
            # - break_context_handoff: 4 exposed, 3 acted (75%), 1 ignored, 0 overridden -> 保留
            # - flow_drift_nudge: 4 exposed, 0 acted, 4 ignored -> 建议下线 (auto backoff + 0% adoption)
            # - workspace_nl_layout: 3 exposed, 1 acted, 2 overridden (66.7%) -> 建议下线
            # - morning_rhythm_tip: 0 in 2 active days and 0 in 7 active days with precondition met -> 建议下线 & in zero_usage_features
            _write_jsonl(logs_dir / "2026-12-25.jsonl", [
                {"event": "app_started", "payload": {"ax_trusted": "true"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
                {"event": "window_snap", "payload": {"app": "Safari"}},
                {"event": "focus_other_display", "payload": {"target_app": "Cursor"}},
                {"event": "layout_restored", "payload": {"count": "2"}},
                *[{"event": "quick_switch_opened", "payload": {"window_count": "5"}} for _ in range(6)],
                *[{"event": "quick_switch_cancelled", "payload": {"window_count": "5"}} for _ in range(6)],
                {"event": "break_started", "payload": {"work_elapsed_s": "2700"}},
                {"event": "break_escape", "payload": {"remaining_s": "200"}},
                {"event": "break_started", "payload": {"work_elapsed_s": "2700"}},
                {"event": "break_completed", "payload": {"cycles": "1"}},
                {"event": "posture_calibrated", "payload": {}},
                {"event": "posture_alert", "payload": {"issue": "slouching"}},
                # break_context_handoff -> 保留
                {"event": "feature_exposed", "payload": {"feature": "break_context_handoff", "trigger": "break_end"}},
                {"event": "feature_acted", "payload": {"feature": "break_context_handoff", "action": "click", "latency_s": "2.0"}},
                {"event": "feature_exposed", "payload": {"feature": "break_context_handoff", "trigger": "break_end"}},
                {"event": "feature_acted", "payload": {"feature": "break_context_handoff", "action": "click", "latency_s": "3.0"}},
                {"event": "feature_exposed", "payload": {"feature": "break_context_handoff", "trigger": "break_end"}},
                {"event": "feature_acted", "payload": {"feature": "break_context_handoff", "action": "click", "latency_s": "1.5"}},
                {"event": "feature_exposed", "payload": {"feature": "break_context_handoff", "trigger": "break_end"}},
                {"event": "feature_ignored", "payload": {"feature": "break_context_handoff", "reason": "auto_faded"}},
                # flow_drift_nudge -> 建议下线
                *sum([
                    [
                        {"event": "feature_exposed", "payload": {"feature": "flow_drift_nudge", "trigger": "drift"}},
                        {"event": "feature_ignored", "payload": {"feature": "flow_drift_nudge", "reason": "timeout"}},
                    ]
                    for _ in range(4)
                ], []),
                # workspace_nl_layout -> 建议下线 (high override rate)
                {"event": "feature_exposed", "payload": {"feature": "workspace_nl_layout", "trigger": "qs"}},
                {"event": "feature_acted", "payload": {"feature": "workspace_nl_layout", "action": "apply", "latency_s": "1.2"}},
                {"event": "feature_overridden", "payload": {"feature": "workspace_nl_layout", "override": "drag", "within_s": "8.0"}},
                {"event": "feature_exposed", "payload": {"feature": "workspace_nl_layout", "trigger": "qs"}},
                {"event": "feature_overridden", "payload": {"feature": "workspace_nl_layout", "override": "drag", "within_s": "5.0"}},
                {"event": "feature_exposed", "payload": {"feature": "workspace_nl_layout", "trigger": "qs"}},
                {"event": "feature_ignored", "payload": {"feature": "workspace_nl_layout", "reason": "dismissed"}},
            ])

            summary = er.build_evolution_summary(
                logs_dir=logs_dir,
                end_date=datetime.date(2026, 12, 25),
                days=2,
                baseline_days=7,
            )
            self.assertEqual(summary["active_days_analyzed"], 2)
            self.assertEqual(summary["baseline_active_days_analyzed"], 7)
            by_id = {v["id"]: v for v in summary["verdicts"]}

            self.assertEqual(by_id["hotkey_window_mgmt"]["verdict"], er.VERDICT_KEEP)
            self.assertEqual(by_id["quick_switcher"]["verdict"], er.VERDICT_TUNE)
            self.assertTrue(by_id["quick_switcher"]["is_low_efficiency"])
            self.assertEqual(by_id["forced_break"]["verdict"], er.VERDICT_TUNE)
            self.assertEqual(by_id["posture_monitor"]["verdict"], er.VERDICT_KEEP)
            self.assertEqual(by_id["break_context_handoff"]["verdict"], er.VERDICT_KEEP)
            self.assertEqual(by_id["flow_drift_nudge"]["verdict"], er.VERDICT_DEPRECATE)
            self.assertEqual(by_id["workspace_nl_layout"]["verdict"], er.VERDICT_DEPRECATE)
            self.assertEqual(by_id["flow_natural_break"]["verdict"], er.VERDICT_TUNE)
            self.assertEqual(by_id["morning_rhythm_tip"]["verdict"], er.VERDICT_DEPRECATE)

            zero_ids = {z["id"] for z in summary["zero_usage_features"]}
            self.assertIn("morning_rhythm_tip", zero_ids)
            self.assertIn("flow_natural_break", zero_ids)
            self.assertNotIn("break_context_handoff", zero_ids)

            low_ids = {x["id"] for x in summary["low_efficiency_features"]}
            self.assertIn("quick_switcher", low_ids)
            self.assertIn("flow_drift_nudge", low_ids)

    def test_active_day_selection_skips_weekend_background_and_low_event_days(self):
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td)
            # Sunday 12-27: background script log only (must be skipped!)
            _write_jsonl(logs_dir / "2026-12-27.jsonl", [
                {"event": "openai_advice_result", "payload": {"caller": "evolution_review", "used_ai": "true"}},
            ])
            # Saturday 12-26: no log file (must be skipped!)
            # Friday 12-25: 6 real user events -> active day #2
            _write_jsonl(logs_dir / "2026-12-25.jsonl", [
                {"event": "app_started", "payload": {"ax_trusted": "true"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
                {"event": "window_snap", "payload": {"app": "Safari"}},
                {"event": "focus_other_display", "payload": {"target_app": "Cursor"}},
                {"event": "resumed_working", "payload": {"work_elapsed_s": "600"}},
                {"event": "paused_away", "payload": {"work_elapsed_s": "600"}},
                {"event": "openai_advice_result", "payload": {"caller": "nightly_review"}},
            ])
            # Thursday 12-24: only 3 real user events (< 5) + 4 background events -> must be skipped!
            _write_jsonl(logs_dir / "2026-12-24.jsonl", [
                {"event": "app_started", "payload": {"ax_trusted": "true"}},
                {"event": "paused_away", "payload": {"work_elapsed_s": "60"}},
                {"event": "resumed_working", "payload": {"work_elapsed_s": "60"}},
                *[{"event": "openai_advice_result", "payload": {"caller": "nightly_review"}} for _ in range(4)],
            ])
            # Wednesday 12-23: 5 real user events -> active day #1
            _write_jsonl(logs_dir / "2026-12-23.jsonl", [
                {"event": "app_started", "payload": {"ax_trusted": "true"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
                {"event": "resumed_working", "payload": {"work_elapsed_s": "1200"}},
                {"event": "paused_away", "payload": {"work_elapsed_s": "1200"}},
            ])

            summary = er.build_evolution_summary(
                logs_dir=logs_dir,
                end_date=datetime.date(2026, 12, 27),
                days=2,
                baseline_days=7,
            )
            self.assertEqual(summary["active_days_analyzed"], 2)
            self.assertEqual(summary["active_dates"], ["2026-12-23", "2026-12-25"])
            self.assertEqual(summary["skipped_inactive_dates"], ["2026-12-24", "2026-12-26", "2026-12-27"])
            rw = summary["recent_window"]
            self.assertEqual(rw["skipped_reasons"]["2026-12-27"], "background_only")
            self.assertEqual(rw["skipped_reasons"]["2026-12-26"], "no_log")
            self.assertEqual(rw["skipped_reasons"]["2026-12-24"], "below_threshold")

            md = er.render_markdown(summary, ai_text=None, ai_meta={"used_ai": False, "model": "hy4", "error_kind": "no_api_key", "latency_ms": 0})
            self.assertIn("active_days_analyzed=2/2", md)
            self.assertIn("`2026-12-23`、`2026-12-25`", md)
            self.assertIn("跳过无活跃日：`2026-12-24`、`2026-12-26`、`2026-12-27`", md)

    def test_sample_insufficiency_protection_for_few_active_days_and_unmet_preconditions(self):
        # Case A: Only 1 active day when days=2 -> NO feature may be deprecated
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td)
            _write_jsonl(logs_dir / "2026-12-25.jsonl", [
                {"event": "app_started", "payload": {"ax_trusted": "true"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
                {"event": "resumed_working", "payload": {"work_elapsed_s": "300"}},
                {"event": "paused_away", "payload": {"work_elapsed_s": "300"}},
                {"event": "resumed_working", "payload": {"work_elapsed_s": "400"}},
            ])
            summary_short = er.build_evolution_summary(
                logs_dir=logs_dir,
                end_date=datetime.date(2026, 12, 27),
                days=2,
                baseline_days=7,
            )
            self.assertEqual(summary_short["active_days_analyzed"], 1)
            self.assertEqual(summary_short["verdict_counts"][er.VERDICT_DEPRECATE], 0)
            self.assertGreater(summary_short["verdict_counts"][er.VERDICT_INSUFFICIENT_SAMPLE], 0)
            by_id_short = {v["id"]: v for v in summary_short["verdicts"]}
            self.assertEqual(by_id_short["flow_natural_break"]["verdict"], er.VERDICT_INSUFFICIENT_SAMPLE)
            self.assertEqual(by_id_short["break_context_handoff"]["verdict"], er.VERDICT_INSUFFICIENT_SAMPLE)

        # Case B: Full 7 active days, but break_started == 0 and paused_meeting == 0
        # -> break_context_handoff / flow_natural_break / post_meeting_capture get 样本不足 / 继续观察,
        # while morning_rhythm_tip (precondition met, 0/0 across 7 active days) and
        # flow_drift_nudge (4 exposed, 4 ignored) STILL get 建议下线!
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td)
            for idx in range(7):
                d_str = (datetime.date(2026, 12, 19) + datetime.timedelta(days=idx)).isoformat()
                recs = [
                    {"event": "app_started", "payload": {"ax_trusted": "true"}},
                    {"event": "window_snap", "payload": {"app": "Cursor"}},
                    {"event": "window_snap", "payload": {"app": "Safari"}},
                    {"event": "resumed_working", "payload": {"work_elapsed_s": "900"}},
                    {"event": "paused_away", "payload": {"work_elapsed_s": "900"}},
                ]
                if idx == 6:
                    for _ in range(4):
                        recs.append({"event": "feature_exposed", "payload": {"feature": "flow_drift_nudge", "trigger": "drift"}})
                        recs.append({"event": "feature_ignored", "payload": {"feature": "flow_drift_nudge", "reason": "timeout"}})
                _write_jsonl(logs_dir / f"{d_str}.jsonl", recs)

            summary_precond = er.build_evolution_summary(
                logs_dir=logs_dir,
                end_date=datetime.date(2026, 12, 25),
                days=2,
                baseline_days=7,
            )
            self.assertEqual(summary_precond["active_days_analyzed"], 2)
            self.assertEqual(summary_precond["baseline_active_days_analyzed"], 7)
            by_id = {v["id"]: v for v in summary_precond["verdicts"]}
            self.assertEqual(by_id["flow_natural_break"]["verdict"], er.VERDICT_INSUFFICIENT_SAMPLE)
            self.assertEqual(by_id["break_context_handoff"]["verdict"], er.VERDICT_INSUFFICIENT_SAMPLE)
            self.assertEqual(by_id["post_meeting_capture"]["verdict"], er.VERDICT_INSUFFICIENT_SAMPLE)
            self.assertEqual(by_id["workspace_nl_layout"]["verdict"], er.VERDICT_INSUFFICIENT_SAMPLE)
            self.assertEqual(by_id["morning_rhythm_tip"]["verdict"], er.VERDICT_DEPRECATE)
            self.assertEqual(by_id["flow_drift_nudge"]["verdict"], er.VERDICT_DEPRECATE)

    def test_prompt_payload_hy4_no_think_max_tokens_and_proxy_bypass(self):
        with tempfile.TemporaryDirectory() as td:
            summary = er.build_evolution_summary(pathlib.Path(td), datetime.date(2026, 12, 25), days=2, baseline_days=7)

        for model in ("hy4", "hy4-flash", "Hy4.1-flash", "tokenhub#hy4", "hunyuan-3"):
            payload = er.build_evolution_prompt_payload(summary, model)
            self.assertEqual(payload["reasoning_effort"], "no_think", msg=model)
            self.assertEqual(payload["max_tokens"], 65536)
            self.assertIn("前置行为验收标准", payload["messages"][0]["content"])
            self.assertIn("自动下线门槛", payload["messages"][0]["content"])

        for model in ("gpt-4o-mini", "claude-sonnet-4.6", "tones#gemini-4-hydrogen"):
            payload = er.build_evolution_prompt_payload(summary, model)
            self.assertNotIn("reasoning_effort", payload, msg=model)
            self.assertEqual(payload["max_tokens"], 65536)

        self.assertTrue(er.should_bypass_proxy("https://tokenlink.woa.com/openapi/v1/chat/completions"))
        self.assertTrue(er.should_bypass_proxy("http://127.0.0.1:8080/v1"))
        self.assertFalse(er.should_bypass_proxy("https://api.openai.com/v1/chat/completions"))
        self.assertEqual(er.OPENAI_EVOLUTION_TIMEOUT_SECONDS, 60)

    def test_request_ai_and_offline_fallback_never_leaks_api_key(self):
        with tempfile.TemporaryDirectory() as td:
            summary = er.build_evolution_summary(pathlib.Path(td), datetime.date(2026, 12, 25), days=2, baseline_days=7)

        secret_key = "sk-super-secret-do-not-leak-99999"

        # 1. Offline / network error graceful fallback
        with mock.patch.object(er, "_open_url_direct_if_needed", side_effect=urllib.error.URLError("offline")):
            text, meta = er.request_ai_evolution_review(
                summary,
                {"openAIApiKey": secret_key, "openAIBaseURL": "https://tokenlink.woa.com/openapi/v1", "openAIModel": "hy4"},
            )
        self.assertIsNone(text)
        self.assertFalse(meta["used_ai"])
        self.assertEqual(meta["error_kind"], "network_error")
        self.assertTrue(meta["proxy_bypassed"])

        md = er.render_markdown(summary, ai_text=text, ai_meta=meta)
        self.assertIn("离线降级", md)
        self.assertIn("全量功能量化裁决表", md)
        self.assertIn("零使用与低效功能清单", md)
        self.assertIn("前置行为验收标准", md)
        self.assertIn("自动下线门槛", md)
        self.assertNotIn(secret_key, md)
        self.assertNotIn(secret_key, json.dumps(meta))

        # 2. Successful HTTP 200 path with proxy bypass & timeout=60
        class FakeResp:
            status = 200
            def __enter__(self): return self
            def __exit__(self, *args): return False
            def read(self):
                return json.dumps({
                    "choices": [{"finish_reason": "stop", "message": {"content": "### A. 裁决复核\n一切正常。\n### C. 提案\n1. 示例"}}]
                }).encode("utf-8")

        captured = {}
        def fake_open(req, timeout=None):
            captured["url"] = req.full_url
            captured["timeout"] = timeout
            captured["body"] = json.loads(req.data.decode("utf-8"))
            return FakeResp()

        with mock.patch.object(er, "_open_url_direct_if_needed", side_effect=fake_open):
            ok_text, ok_meta = er.request_ai_evolution_review(
                summary,
                {"openAIApiKey": secret_key, "openAIBaseURL": "https://tokenlink.woa.com/openapi/v1", "openAIModel": "hy4"},
            )
        self.assertTrue(ok_meta["used_ai"])
        self.assertEqual(ok_meta["http_status"], 200)
        self.assertEqual(ok_meta["finish_reason"], "stop")
        self.assertEqual(captured["timeout"], 60)
        self.assertEqual(captured["body"]["max_tokens"], 65536)
        self.assertEqual(captured["body"]["reasoning_effort"], "no_think")
        self.assertIn("裁决复核", ok_text)

    def test_cli_dry_run_does_not_write_and_non_dry_run_writes_0600(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            logs_dir = root / "logs"
            reviews_dir = root / "reviews"
            cfg_file = root / "next-config.json"
            logs_dir.mkdir()
            _write_jsonl(logs_dir / "2026-12-25.jsonl", [
                {"event": "app_started", "payload": {"ax_trusted": "true"}},
                {"event": "window_snap", "payload": {"app": "Cursor"}},
            ])
            cfg_file.write_text(json.dumps({"openAIModel": "hy4"}), encoding="utf-8")

            # Dry-run: no file written
            buf = io.StringIO()
            with mock.patch.dict(os.environ, {"OPENAI_API_KEY": ""}, clear=False), \
                 mock.patch.object(er, "read_keychain_api_key_interactive_only", return_value=""), \
                 mock.patch("sys.stdout", buf):
                rc = er.main([
                    "--days", "2",
                    "--baseline-days", "7",
                    "--date", "2026-12-25",
                    "--logs-dir", str(logs_dir),
                    "--reviews-dir", str(reviews_dir),
                    "--config", str(cfg_file),
                    "--dry-run",
                ])
            self.assertEqual(rc, 0)
            self.assertFalse((reviews_dir / "evolution-2026-12-25.md").exists())
            self.assertIn("# FreeWindowNext AI 进化复盘报告（2026-12-25）", buf.getvalue())

            # Real write: creates 0600 file in 0700 dir
            buf2 = io.StringIO()
            with mock.patch.dict(os.environ, {"OPENAI_API_KEY": ""}, clear=False), \
                 mock.patch.object(er, "read_keychain_api_key_interactive_only", return_value=""), \
                 mock.patch("sys.stdout", buf2):
                rc2 = er.main([
                    "--days", "2",
                    "--baseline-days", "7",
                    "--date", "2026-12-25",
                    "--logs-dir", str(logs_dir),
                    "--reviews-dir", str(reviews_dir),
                    "--config", str(cfg_file),
                ])
            self.assertEqual(rc2, 0)
            out_file = reviews_dir / "evolution-2026-12-25.md"
            self.assertTrue(out_file.exists())
            self.assertEqual(os.stat(out_file).st_mode & 0o777, 0o600)
            self.assertEqual(os.stat(reviews_dir).st_mode & 0o777, 0o700)
            parsed = json.loads(buf2.getvalue())
            self.assertEqual(parsed["status"], "ok")
            self.assertFalse(parsed["dry_run"])

    def test_e2e_helper_noise_filtered_from_window_and_summaries(self):
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td) / "logs"
            logs_dir.mkdir(parents=True)
            records = [
                {"ts": "2026-12-25T10:00:00+08:00", "event": "window_snap", "task_tag": "常规专注", "payload": {"app": "e2e_helper", "preset": "left_half"}},
                {"ts": "2026-12-25T10:00:01+08:00", "event": "focus_other_display", "task_tag": "常规专注", "payload": {"target_app": "e2e_helper"}},
                {"ts": "2026-12-25T10:00:02+08:00", "event": "feature_exposed", "task_tag": "常规专注", "payload": {"feature": "busy_intent_classifier", "context": "active:e2e_helper"}},
                {"ts": "2026-12-25T10:10:00+08:00", "event": "window_snap", "task_tag": "编码", "payload": {"app": "Cursor", "preset": "right_half"}},
                {"ts": "2026-12-25T10:15:00+08:00", "event": "feature_exposed", "task_tag": "编码", "payload": {"feature": "break_context_handoff", "trigger": "resumed_working"}},
            ]
            (logs_dir / "2026-12-25.jsonl").write_text(
                "\n".join(json.dumps(r, ensure_ascii=False) for r in records) + "\n",
                encoding="utf-8",
            )
            loaded, days_with_logs, per_day = er.load_window_records(logs_dir, ["2026-12-25"])
            self.assertEqual(len(loaded), 2)
            self.assertEqual(days_with_logs, ["2026-12-25"])
            self.assertEqual(per_day["2026-12-25"], 2)

            # Direct calls with raw unfiltered records must also strip e2e_helper noise
            base_summary = er.summarize_base_features(records, window_days=1, active_days=1)
            self.assertEqual(base_summary["hotkey_window_mgmt"]["total_actions"], 1)
            ai_summary = er.summarize_ai_features(records)
            self.assertEqual(ai_summary["busy_intent_classifier"]["exposed"], 0)
            self.assertEqual(ai_summary["break_context_handoff"]["exposed"], 1)

    def test_comms_buffer_features_and_four_category_bill_in_evolution_review(self):
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td)
            _write_jsonl(logs_dir / "2026-12-26.jsonl", [
                {"ts": "2026-12-26T10:30:00+08:00", "event": "comms_mode_exited", "payload": {"app": "企业微信", "duration_s": "600", "reason": "returned_to_work"}},
                {"ts": "2026-12-26T10:45:00+08:00", "event": "break_started", "payload": {"work_elapsed_s": "2700", "deep_focus_seconds": "2100", "comms_seconds": "600"}},
                {"ts": "2026-12-26T10:50:00+08:00", "event": "break_completed", "payload": {"cycles": "1"}},
                {"ts": "2026-12-26T10:55:00+08:00", "event": "post_break_buffer_ended", "payload": {"duration_s": "300", "reason": "returned_to_work", "comms_seconds": "180"}},
                {"ts": "2026-12-26T14:30:00+08:00", "event": "post_meeting_capture", "payload": {"meeting_app": "TencentMeeting", "duration_s": "1800"}},
                # post_break_comms_buffer telemetry (3 exposed, 3 acted -> 保留)
                {"event": "feature_exposed", "payload": {"feature": "post_break_comms_buffer", "trigger": "break_completed"}},
                {"event": "feature_acted", "payload": {"feature": "post_break_comms_buffer", "action": "returned_to_work", "latency_s": "300"}},
                {"event": "feature_exposed", "payload": {"feature": "post_break_comms_buffer", "trigger": "break_completed"}},
                {"event": "feature_acted", "payload": {"feature": "post_break_comms_buffer", "action": "returned_to_work", "latency_s": "240"}},
                {"event": "feature_exposed", "payload": {"feature": "post_break_comms_buffer", "trigger": "break_completed"}},
                {"event": "feature_acted", "payload": {"feature": "post_break_comms_buffer", "action": "used_full_buffer", "latency_s": "600"}},
                # comms_mode_classifier telemetry (3 exposed, 3 acted -> 保留)
                {"event": "feature_exposed", "payload": {"feature": "comms_mode_classifier", "trigger": "comms_dwell_120s"}},
                {"event": "feature_acted", "payload": {"feature": "comms_mode_classifier", "action": "isolated_comms_session", "latency_s": "600"}},
                {"event": "feature_exposed", "payload": {"feature": "comms_mode_classifier", "trigger": "comms_dwell_120s"}},
                {"event": "feature_acted", "payload": {"feature": "comms_mode_classifier", "action": "isolated_comms_session", "latency_s": "480"}},
                {"event": "feature_exposed", "payload": {"feature": "comms_mode_classifier", "trigger": "comms_dwell_120s"}},
                {"event": "feature_acted", "payload": {"feature": "comms_mode_classifier", "action": "isolated_comms_session", "latency_s": "360"}},
            ])
            summary = er.build_evolution_summary(
                logs_dir=logs_dir,
                end_date=datetime.date(2026, 12, 26),
                days=2,
                baseline_days=7,
            )
            by_id = {v["id"]: v for v in summary["verdicts"]}
            self.assertEqual(by_id["post_break_comms_buffer"]["verdict"], er.VERDICT_KEEP)
            self.assertEqual(by_id["comms_mode_classifier"]["verdict"], er.VERDICT_KEEP)

            recent_four = summary["four_category_time_bill"]["recent"]["by_key"]
            self.assertEqual(recent_four["deep_focus"]["minutes"], 35.0)
            self.assertEqual(recent_four["comms"]["minutes"], 13.0)
            self.assertEqual(recent_four["meeting"]["minutes"], 30.0)
            self.assertEqual(recent_four["break"]["minutes"], 5.0)

            md = er.render_markdown(
                summary,
                ai_text=None,
                ai_meta={"used_ai": False, "error_kind": "no_api_key", "model": "hy4", "http_status": None, "latency_ms": 0},
            )
            self.assertIn("四分类时间账单对照", md)
            self.assertIn("休后清消息缓冲窗", md)
            self.assertIn("全天沟通协作态识别", md)

    def test_p0_triage_morning_planner_and_rule_events_compatible(self):
        records = [
            {"event": "cycle_intention_shown", "payload": {"candidate_ids": "t1,t2", "candidate_labels": "任务A,任务B"}},
            {"event": "morning_planner_confirmed", "payload": {"queue_count": "6", "active_task_id": "t1"}},
            {"event": "cycle_intention_selected", "payload": {"selected_ids": "t1", "selected_labels": "任务A"}},
            {"event": "cycle_intention_auto_continued", "payload": {"continued_id": "t1", "continued_label": "任务A"}},
            {"event": "task_triage_action", "payload": {"action": "complete", "task_id": "t2"}},
            {"event": "task_triage_action", "payload": {"action": "snooze_today", "task_id": "t3"}},
            {"event": "task_triage_action", "payload": {"action": "archive", "task_id": "t4"}},
            {"event": "task_rule_saved", "payload": {"rule_id": "r1", "kind": "git_repo_root"}},
            {"event": "feature_exposed", "payload": {"feature": "morning_rhythm_tip", "trigger": "morning_priority_planner"}},
            {"event": "feature_acted", "payload": {"feature": "morning_rhythm_tip", "action": "morning_planner_confirmed"}},
            {"event": "feature_overridden", "payload": {"feature": "auto_task_tagger", "override": "triage_archive"}},
        ]
        ci = er.summarize_cycle_intention(records)
        self.assertEqual(ci["morning_planner_confirmed"], 1)
        self.assertEqual(ci["auto_continued"], 1)
        self.assertEqual(ci["rules_saved"], 1)
        self.assertEqual(ci["triage_actions"], {"complete": 1, "snooze_today": 1, "archive": 1})
        ai = er.summarize_ai_features(records)
        self.assertEqual(len(ai), 11)
        self.assertEqual(ai["morning_rhythm_tip"]["acted"], 1)
        self.assertEqual(ai["auto_task_tagger"]["overridden"], 1)


if __name__ == "__main__":
    unittest.main()
