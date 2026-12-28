#!/usr/bin/env python3
import datetime
import json
import os
import pathlib
import tempfile
import unittest

import nightly_review as nr


class NightlyReviewTests(unittest.TestCase):
    def test_actually_used_false_when_zero_actions_and_ax_untrusted(self):
        records = [
            {"event": "app_started", "task_tag": "常规专注", "payload": {"ax_trusted": "false"}},
            {"event": "paused_away", "task_tag": "常规专注", "payload": {"work_elapsed_s": "120"}},
            {"event": "resumed_working", "task_tag": "常规专注", "payload": {"work_elapsed_s": "120"}},
        ]
        summary = nr.summarize_records("2026-12-24", records)
        self.assertFalse(summary["actually_used"])
        self.assertIs(summary["ax_trusted"], False)
        self.assertTrue(any("ax_trusted=false" in s for s in summary["local_suggestions"]))
        self.assertFalse(any("当日运行平稳" in s for s in summary["local_suggestions"]))

    def test_actually_used_true_and_app_seconds_aggregated_without_double_count(self):
        records = [
            {"event": "app_started", "task_tag": "编码", "payload": {"ax_trusted": "true"}},
            {"event": "focus_other_display", "task_tag": "编码", "payload": {"target_app": "Cursor"}},
            {"event": "paused_meeting", "task_tag": "编码", "payload": {"reason": "mic", "work_elapsed_s": "600", "app_seconds": json.dumps({"Cursor": 500, "Safari": 100})}},
            {"event": "break_started", "task_tag": "编码", "payload": {"work_elapsed_s": "2700", "app_seconds": json.dumps({"Cursor": 2100, "Safari": 600})}},
        ]
        summary = nr.summarize_records("2026-12-25", records)
        self.assertTrue(summary["actually_used"])
        self.assertIs(summary["ax_trusted"], True)
        self.assertEqual(summary["window_actions_total"], 1)
        self.assertEqual(summary["break_events_total"], 1)
        self.assertEqual(summary["completed_full_focus_cycles"], 1)
        self.assertEqual(summary["effective_focus_minutes"], 45.0)
        self.assertEqual(summary["meeting_reasons"], {"mic": 1})
        self.assertEqual(summary["top_app_minutes"], [["Cursor", 35], ["Safari", 10]])

    def test_completed_full_focus_cycles_threshold_and_markdown_render(self):
        records = [
            # Manual break preview (< 2695s) -> MUST NOT count
            {"event": "break_started", "task_tag": "编码", "payload": {"work_elapsed_s": "120"}},
            # Rounding edge 2695s -> counts
            {"event": "break_started", "task_tag": "编码", "payload": {"work_elapsed_s": "2695"}},
            # Emergency escape during break -> still counts the completed 45m focus above
            {"event": "break_escape", "task_tag": "编码", "payload": {"remaining_s": "200"}},
            # Snoozed 15m then finished 60m -> counts
            {"event": "pre_break_snooze", "task_tag": "编码", "payload": {"added_s": "900", "work_elapsed_s": "2690"}},
            {"event": "break_started", "task_tag": "编码", "payload": {"work_elapsed_s": "3600"}},
            {"event": "break_completed", "task_tag": "编码", "payload": {"cycles": "1"}},
            # Just below threshold (2694s) -> MUST NOT count
            {"event": "break_started", "task_tag": "编码", "payload": {"work_elapsed_s": "2694"}},
        ]
        summary = nr.summarize_records("2026-12-25", records)
        self.assertEqual(summary["completed_full_focus_cycles"], 2)
        md = nr.render_markdown(summary)
        self.assertIn("今日完整 45 分钟专注次数**：2 次", md)
        payload = nr.build_openai_review_payload(summary, "hy4")
        self.assertIn('"completed_full_focus_cycles": 2', payload["messages"][1]["content"])
        self.assertEqual(nr.OPENAI_REVIEW_MAX_TOKENS, 65536)
        self.assertEqual(nr.OPENAI_REVIEW_TIMEOUT_SECONDS, 45)

    def test_catchup_14_days_and_post_2130_finalization(self):
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td)
            # 10 days ago workday (2026-12-15 Tue) never processed -> must catch up!
            (logs_dir / "2026-12-15.jsonl").write_text('{"event":"app_started"}\n', encoding="utf-8")
            # Yesterday (2026-12-24 Thu) processed at 21:30 with 2 lines (not finalized), now has 4 lines -> must regenerate & finalize!
            (logs_dir / "2026-12-24.jsonl").write_text('{"e":1}\n{"e":2}\n{"e":3}\n{"e":4}\n', encoding="utf-8")
            # Today (2026-12-25 Fri) at 14:00 -> must NOT run yet
            (logs_dir / "2026-12-25.jsonl").write_text('{"e":1}\n', encoding="utf-8")

            state = {
                "2026-12-24": {"line_count": 2, "finalized": False},
            }
            targets = nr.target_dates_to_process(
                today=datetime.date(2026, 12, 25),
                state_meta=state,
                now_hour=14,
                logs_dir=logs_dir,
            )
            self.assertEqual(
                targets,
                [
                    ("2026-12-15", True, True),
                    ("2026-12-24", True, True),
                ],
            )

            # After 21:00 today, today becomes eligible with finalized=False
            targets_evening = nr.target_dates_to_process(
                today=datetime.date(2026, 12, 25),
                state_meta={"2026-12-15": {"line_count": 1, "finalized": True}, "2026-12-24": {"line_count": 4, "finalized": True}},
                now_hour=21,
                logs_dir=logs_dir,
            )
            self.assertEqual(targets_evening, [("2026-12-25", False, True)])

    def test_resolve_api_key_priority(self):
        old = os.environ.get("OPENAI_API_KEY")
        try:
            os.environ["OPENAI_API_KEY"] = "env-key"
            self.assertEqual(nr.resolve_api_key({"openAIApiKey": "cfg-key"}), "cfg-key")
            self.assertEqual(nr.resolve_api_key({}), "env-key")
        finally:
            if old is None:
                os.environ.pop("OPENAI_API_KEY", None)
            else:
                os.environ["OPENAI_API_KEY"] = old

    def test_build_openai_review_payload_reasoning_effort(self):
        sample = {"date": "2026-12-25", "actually_used": True}
        for model in ("hy4.1-flash", "hy4-flash", "Hy4", "tokenhub#hy4-flash", "hunyuan-3"):
            payload = nr.build_openai_review_payload(sample, model)
            self.assertEqual(payload.get("reasoning_effort"), "no_think", msg=model)
            self.assertEqual(payload["model"], model)
            self.assertEqual(payload["max_tokens"], nr.OPENAI_REVIEW_MAX_TOKENS)
            self.assertEqual(payload["max_tokens"], 65536)
        for model in ("gpt-4o-mini", "deepseek-v4-flash", "claude-sonnet-4.6", "tones#gemini-4-hydrogen"):
            payload = nr.build_openai_review_payload(sample, model)
            self.assertNotIn("reasoning_effort", payload, msg=model)
            self.assertEqual(payload["max_tokens"], 65536)

    def test_optional_openai_review_timeout_and_finish_reason(self):
        from unittest import mock

        class FakeResp:
            status = 200

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

            def read(self):
                return json.dumps({
                    "choices": [{"finish_reason": "stop", "message": {"content": "完整中文复盘建议。"}}]
                }).encode("utf-8")

        captured = {}

        class FakeOpener:
            def open(self, req, timeout=None):
                captured["timeout"] = timeout
                captured["url"] = req.full_url
                captured["body"] = json.loads(req.data.decode("utf-8"))
                return FakeResp()

        def fake_build_opener(*handlers):
            captured["handlers"] = handlers
            return FakeOpener()

        with mock.patch("urllib.request.build_opener", side_effect=fake_build_opener):
            text, meta = nr.optional_openai_review(
                {"date": "2026-12-25"},
                {"openAIApiKey": "test-key", "openAIBaseURL": "https://tokenlink.woa.com/openapi/v1", "openAIModel": "hy4"},
            )

        self.assertEqual(text, "完整中文复盘建议。")
        self.assertTrue(meta["used_ai"])
        self.assertEqual(meta["http_status"], 200)
        self.assertEqual(meta["finish_reason"], "stop")
        self.assertEqual(captured["timeout"], nr.OPENAI_REVIEW_TIMEOUT_SECONDS)
        self.assertGreaterEqual(captured["timeout"], 15)
        self.assertEqual(captured["body"]["max_tokens"], nr.OPENAI_REVIEW_MAX_TOKENS)
        self.assertEqual(captured["body"]["reasoning_effort"], "no_think")
        self.assertEqual(len(captured["handlers"]), 1)
        self.assertEqual(captured["handlers"][0].proxies, {})

    def test_task_time_bill_and_rhythm_context_in_prompt_and_markdown(self):
        records = [
            {
                "ts": "2026-12-25T10:45:00+08:00",
                "event": "break_started",
                "task_tag": "常规专注",
                "payload": {"work_elapsed_s": "2700", "app_seconds": json.dumps({"Cursor": 2400})},
            },
            {
                "ts": "2026-12-25T10:45:02+08:00",
                "event": "auto_task_tagged",
                "task_tag": "摄像头功耗优化",
                "payload": {"tag": "摄像头功耗优化", "duration_s": "2700", "source": "ai"},
            },
            {
                "ts": "2026-12-25T15:30:00+08:00",
                "event": "auto_task_tagged",
                "task_tag": "文档评审",
                "payload": {"tag": "文档评审", "duration_s": "1800", "source": "heuristic"},
            },
            {
                "ts": "2026-12-25T15:30:05+08:00",
                "event": "auto_reset_natural_break",
                "task_tag": "常规专注",
                "payload": {"work_elapsed_s": "1800"},
            },
        ]
        summary = nr.summarize_records("2026-12-25", records)
        self.assertEqual(len(summary["task_time_bill"]), 2)
        self.assertEqual(summary["task_time_bill"][0]["tag"], "摄像头功耗优化")
        self.assertEqual(summary["task_time_bill"][0]["minutes"], 45.0)
        self.assertEqual(summary["task_time_bill"][1]["tag"], "文档评审")

        with tempfile.TemporaryDirectory() as td:
            mem_file = pathlib.Path(td) / "rhythm-memory.json"
            mem_file.write_text(json.dumps({
                "generated_at": "2026-12-24T21:35:00+08:00",
                "window_days": 14,
                "days_analyzed": 7,
                "best_focus_hours": [9, 10],
                "target_high_interrupt_hours": [14, 15],
                "posture_risk_hours": [17],
                "top_interrupt_sources": [{"source": "会议/占麦(mic_sustained)", "count": 4, "peak_hours": [14]}],
                "project_time_bill": [{"tag": "摄像头功耗优化", "minutes": 180.0, "sessions": 4, "share_pct": 60.0}],
                "morning_tip": "上午9-11点留给深度开发，14-16点静音IM减少切屏。",
            }, ensure_ascii=False), encoding="utf-8")

            ctx = nr.load_rhythm_memory_context(mem_file)
            self.assertIsNotNone(ctx)
            self.assertEqual(ctx["best_focus_hours"], [9, 10])

            payload = nr.build_openai_review_payload(summary, "hy4", rhythm_context=ctx)
            self.assertEqual(payload["max_tokens"], 65536)
            self.assertEqual(nr.OPENAI_REVIEW_TIMEOUT_SECONDS, 45)
            user_json = json.loads(payload["messages"][1]["content"])
            self.assertIn("rhythm_memory_context", user_json)
            self.assertEqual(user_json["rhythm_memory_context"]["target_high_interrupt_hours"], [14, 15])
            self.assertIn("task_time_bill", user_json)

            md = nr.render_markdown(summary, rhythm_context=ctx)
            self.assertIn("## 按自动任务标签拆解的时间账单", md)
            self.assertIn("| 摄像头功耗优化 | 45.0 | 1 | 60.0% |", md)
            self.assertIn("| 文档评审 | 30.0 | 1 | 40.0% |", md)
            self.assertIn("跨天个人节律趋势参考", md)
            self.assertIn("上午9-11点留给深度开发", md)

    def test_nightly_task_time_bill_deduplicates_mid_focus_interim_tags(self):
        records = [
            {
                "ts": "2026-12-28T09:10:00+08:00",
                "event": "auto_task_tagged",
                "task_tag": "代码开发调试",
                "payload": {"tag": "代码开发调试", "duration_s": "600", "segment_id": "seg-101", "is_interim": "true"},
            },
            {
                "ts": "2026-12-28T09:25:00+08:00",
                "event": "auto_task_tagged",
                "task_tag": "双屏布局调试",
                "payload": {"tag": "双屏布局调试", "duration_s": "1500", "segment_id": "seg-101", "is_interim": "true"},
            },
            {
                "ts": "2026-12-28T09:45:00+08:00",
                "event": "break_started",
                "task_tag": "双屏布局调试",
                "payload": {"work_elapsed_s": "2700", "segment_id": "seg-101"},
            },
            {
                "ts": "2026-12-28T09:45:02+08:00",
                "event": "auto_task_tagged",
                "task_tag": "双屏布局调试",
                "payload": {"tag": "双屏布局调试", "duration_s": "2700", "segment_id": "seg-101", "is_interim": "false"},
            },
        ]
        summary = nr.summarize_records("2026-12-28", records)
        self.assertEqual(len(summary["task_time_bill"]), 1)
        self.assertEqual(summary["task_time_bill"][0]["tag"], "双屏布局调试")
        self.assertEqual(summary["task_time_bill"][0]["minutes"], 45.0)
        self.assertEqual(summary["task_time_bill"][0]["sessions"], 1)

    def test_nightly_main_refreshes_rhythm_memory_only_when_not_dry_run(self):
        from unittest import mock

        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            logs_dir = root / "logs"
            reports_dir = root / "reports"
            logs_dir.mkdir()
            reports_dir.mkdir()
            (logs_dir / "2026-12-25.jsonl").write_text(
                json.dumps({
                    "ts": "2026-12-25T10:45:00+08:00",
                    "event": "break_started",
                    "task_tag": "摄像头功耗优化",
                    "payload": {"work_elapsed_s": "2700"},
                }, ensure_ascii=False) + "\n",
                encoding="utf-8",
            )
            cfg_file = root / "next-config.json"
            cfg_file.write_text(json.dumps({"openAIModel": "hy4"}), encoding="utf-8")
            state_file = reports_dir / ".processed_dates.json"
            mem_json = root / "rhythm-memory.json"
            mem_md = root / "rhythm-memory.md"

            with mock.patch.object(nr, "LOGS_DIR", logs_dir), \
                 mock.patch.object(nr, "REPORTS_DIR", reports_dir), \
                 mock.patch.object(nr, "CONFIG_FILE", cfg_file), \
                 mock.patch.object(nr, "STATE_FILE", state_file), \
                 mock.patch.object(nr, "RHYTHM_MEMORY_FILE", mem_json), \
                 mock.patch.object(nr, "RHYTHM_MEMORY_MD_FILE", mem_md), \
                 mock.patch.dict(os.environ, {"OPENAI_API_KEY": "", "HINDSIGHT_DISABLED": "1"}, clear=False), \
                 mock.patch.object(nr, "read_keychain_api_key_interactive_only", return_value=""), \
                 mock.patch.object(nr.rhythm_memory, "read_keychain_api_key_interactive_only", return_value=""):
                # Dry-run: must NOT write rhythm-memory files
                rc_dry = nr.main(["--date", "2026-12-25", "--no-notify", "--dry-run"])
                self.assertEqual(rc_dry, 0)
                self.assertFalse(mem_json.exists())
                self.assertFalse(mem_md.exists())

                # Real run: must write report AND refresh rhythm-memory.{json,md}
                rc_real = nr.main(["--date", "2026-12-25", "--no-notify"])
                self.assertEqual(rc_real, 0)
                self.assertTrue((reports_dir / "2026-12-25.md").exists())
                self.assertTrue(mem_json.exists())
                self.assertTrue(mem_md.exists())
                mem_data = json.loads(mem_json.read_text(encoding="utf-8"))
                self.assertEqual(mem_data["project_time_bill"][0]["tag"], "摄像头功耗优化")

    def test_single_screen_app_switches_and_e2e_noise_filtering(self):
        records = [
            {"ts": "2026-12-28T10:00:00+08:00", "event": "app_started", "task_tag": "常规专注", "payload": {"ax_trusted": "true"}},
            # Synthetic E2E smoke test noise that MUST be filtered out
            {"ts": "2026-12-28T10:01:00+08:00", "event": "window_snap", "task_tag": "常规专注", "payload": {"app": "e2e_helper", "preset": "left_half"}},
            {"ts": "2026-12-28T10:01:02+08:00", "event": "focus_other_display", "task_tag": "常规专注", "payload": {"target_app": "e2e_helper"}},
            # Mid-cycle snapshot (should NOT be double-counted with closing break_started)
            {
                "ts": "2026-12-28T10:30:00+08:00",
                "event": "paused_away",
                "task_tag": "AI深度协作",
                "payload": {
                    "work_elapsed_s": "1200",
                    "app_switches": "14",
                    "app_switch_pairs": json.dumps({"ChatGPT -> 企业微信": 7, "e2e_helper -> ChatGPT": 2}, ensure_ascii=False),
                    "app_seconds": json.dumps({"ChatGPT": 800, "e2e_helper": 10}, ensure_ascii=False),
                },
            },
            # Closing cycle event
            {
                "ts": "2026-12-28T11:10:00+08:00",
                "event": "break_started",
                "task_tag": "AI深度协作",
                "payload": {
                    "work_elapsed_s": "2700",
                    "app_switches": "42",
                    "app_switch_pairs": json.dumps({"ChatGPT -> 企业微信": 18, "企业微信 -> ChatGPT": 16, "e2e_helper -> ChatGPT": 3}, ensure_ascii=False),
                    "app_seconds": json.dumps({"ChatGPT": 1500, "Grok Build": 900, "e2e_helper": 12}, ensure_ascii=False),
                },
            },
            # Ongoing second segment mid-cycle snapshot
            {
                "ts": "2026-12-28T11:40:00+08:00",
                "event": "paused_away",
                "task_tag": "AI深度协作",
                "payload": {
                    "work_elapsed_s": "600",
                    "app_switches": "8",
                    "app_switch_pairs": json.dumps({"ChatGPT -> Google Chrome": 5}, ensure_ascii=False),
                    "app_seconds": json.dumps({"ChatGPT": 400, "Google Chrome": 200}, ensure_ascii=False),
                },
            },
        ]
        summary = nr.summarize_records("2026-12-28", records)
        # E2E records stripped -> window_actions_total must be 0, filtered_e2e_records == 2
        self.assertEqual(summary["filtered_e2e_records"], 2)
        self.assertEqual(summary["window_actions_total"], 0)
        # Single-screen app switches = 42 (closing) + 8 (ongoing mid-cycle) = 50 (NO double count with earlier 14!)
        self.assertEqual(summary["single_screen_app_switches"], 50)
        # e2e_helper stripped from top_app_minutes & top_app_switch_pairs
        app_names = [a[0] for a in summary["top_app_minutes"]]
        self.assertNotIn("e2e_helper", app_names)
        self.assertIn("ChatGPT", app_names)
        pair_names = [p[0] for p in summary["top_app_switch_pairs"]]
        self.assertFalse(any("e2e_helper" in p for p in pair_names))
        self.assertEqual(summary["top_app_switch_pairs"][0], ["ChatGPT -> 企业微信", 18])

        md = nr.render_markdown(summary)
        self.assertIn("单屏 App 切换 50 次", md)
        self.assertIn("跨屏热键切窗 0 次", md)
        self.assertIn("高频单屏切换路径", md)
        self.assertIn("ChatGPT -> 企业微信(18)", md)
        self.assertTrue(any("单屏应用切换" in s for s in summary["local_suggestions"]))

    def test_four_category_time_bill_in_nightly_summary_prompt_and_markdown(self):
        records = [
            {
                "ts": "2026-12-26T10:20:00+08:00",
                "event": "comms_mode_exited",
                "task_tag": "编码",
                "payload": {"app": "企业微信", "duration_s": "600", "reason": "returned_to_work"},
            },
            {
                "ts": "2026-12-26T10:45:00+08:00",
                "event": "break_started",
                "task_tag": "编码",
                "payload": {
                    "work_elapsed_s": "2700",
                    "deep_focus_seconds": "2100",
                    "comms_seconds": "600",
                    "app_seconds": json.dumps({"Cursor": 2100}),
                },
            },
            {
                "ts": "2026-12-26T10:45:03+08:00",
                "event": "auto_task_tagged",
                "task_tag": "沟通缓冲研发",
                "payload": {"tag": "沟通缓冲研发", "duration_s": "2100", "source": "ai"},
            },
            {
                "ts": "2026-12-26T10:50:00+08:00",
                "event": "break_completed",
                "task_tag": "沟通缓冲研发",
                "payload": {"cycles": "1"},
            },
            {
                "ts": "2026-12-26T11:00:00+08:00",
                "event": "post_break_buffer_ended",
                "task_tag": "沟通缓冲研发",
                "payload": {"duration_s": "600", "reason": "timeout", "comms_seconds": "600"},
            },
            {
                "ts": "2026-12-26T14:30:00+08:00",
                "event": "post_meeting_capture",
                "task_tag": "沟通缓冲研发",
                "payload": {"meeting_app": "TencentMeeting", "duration_s": "1200"},
            },
        ]
        summary = nr.summarize_records("2026-12-26", records)
        four = summary["four_category_time_bill"]
        self.assertEqual(four["by_key"]["deep_focus"]["minutes"], 35.0)
        self.assertEqual(four["by_key"]["comms"]["minutes"], 20.0)
        self.assertEqual(four["by_key"]["meeting"]["minutes"], 20.0)
        self.assertEqual(four["by_key"]["break"]["minutes"], 5.0)
        self.assertEqual(summary["task_time_bill"][0]["tag"], "沟通缓冲研发")
        self.assertEqual(summary["task_time_bill"][0]["minutes"], 35.0)

        md = nr.render_markdown(summary)
        self.assertIn("## 四分类时间账单（深度专注 / 沟通协作 / 会议 / 休息）", md)
        self.assertIn("| 深度专注 | 35.0 |", md)
        self.assertIn("| 沟通协作 | 20.0 |", md)
        self.assertIn("| 会议 | 20.0 |", md)
        self.assertIn("| 休息 | 5.0 |", md)
        self.assertIn("## 按自动任务标签拆解的时间账单", md)
        self.assertIn("| 沟通缓冲研发 | 35.0 | 1 | 100.0% |", md)

        payload = nr.build_openai_review_payload(summary, "hy4")
        user_json = json.loads(payload["messages"][1]["content"])
        self.assertIn("four_category_time_bill", user_json)
        self.assertEqual(user_json["four_category_time_bill"]["by_key"]["comms"]["minutes"], 20.0)


if __name__ == "__main__":
    unittest.main()
