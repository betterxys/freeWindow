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

        def fake_urlopen(req, timeout=None):
            captured["timeout"] = timeout
            captured["body"] = json.loads(req.data.decode("utf-8"))
            return FakeResp()

        with mock.patch("urllib.request.urlopen", side_effect=fake_urlopen):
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


if __name__ == "__main__":
    unittest.main()
