#!/usr/bin/env python3
import datetime
import json
import os
import pathlib
import tempfile
import unittest
from unittest import mock

import rhythm_memory as rm


def _write_jsonl(path: pathlib.Path, records: list) -> None:
    lines = [json.dumps(r, ensure_ascii=False) for r in records]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


class RhythmMemoryTests(unittest.TestCase):
    def test_day_task_segments_reattributes_async_auto_tag_without_double_count(self):
        records = [
            {
                "ts": "2026-12-25T10:00:00+08:00",
                "event": "paused_meeting",
                "task_tag": "常规专注",
                "payload": {"work_elapsed_s": "900", "reason": "mic_sustained"},
            },
            {
                "ts": "2026-12-25T10:45:00+08:00",
                "event": "break_started",
                "task_tag": "常规专注",
                "payload": {"work_elapsed_s": "2700", "app_seconds": json.dumps({"Cursor": 2400, "Terminal": 300})},
            },
            # Async AI tagging completes 3s after break_started -> must re-attribute, NOT double count!
            {
                "ts": "2026-12-25T10:45:03+08:00",
                "event": "auto_task_tagged",
                "task_tag": "摄像头功耗优化",
                "payload": {"tag": "摄像头功耗优化", "duration_s": "2700", "source": "ai"},
            },
            # Pre-tagged segment before closing event
            {
                "ts": "2026-12-25T15:20:00+08:00",
                "event": "auto_task_tagged",
                "task_tag": "文档评审",
                "payload": {"tag": "文档评审", "duration_s": "1800", "source": "heuristic"},
            },
            {
                "ts": "2026-12-25T15:20:10+08:00",
                "event": "auto_reset_natural_break",
                "task_tag": "常规专注",
                "payload": {"work_elapsed_s": "1800"},
            },
        ]
        entries, stats = rm.compute_day_task_segments(records)
        bill = rm.aggregate_task_time_bill(entries)
        self.assertEqual(len(entries), 2)
        self.assertEqual(stats["auto_tagged_segments"], 2)
        self.assertEqual(bill[0]["tag"], "摄像头功耗优化")
        self.assertEqual(bill[0]["minutes"], 45.0)
        self.assertEqual(bill[0]["share_pct"], 60.0)
        self.assertEqual(bill[1]["tag"], "文档评审")
        self.assertEqual(bill[1]["minutes"], 30.0)
        self.assertEqual(bill[1]["share_pct"], 40.0)

    def test_mid_focus_interim_and_final_segment_deduplication(self):
        records = [
            # Segment 1: 10m interim (600s) -> 25m interim (1500s) -> 45m break_started (2700s) -> final async (2700s) + stale late interim (2400s)
            {
                "ts": "2026-12-28T10:10:00+08:00",
                "event": "auto_task_tagged",
                "task_tag": "摄像头功耗初探",
                "payload": {
                    "tag": "摄像头功耗初探",
                    "duration_s": "600",
                    "segment_id": "seg-alpha",
                    "is_interim": "true",
                    "trigger": "mid_focus_periodic",
                    "source": "ai",
                },
            },
            {
                "ts": "2026-12-28T10:25:00+08:00",
                "event": "auto_task_tagged",
                "task_tag": "摄像头功耗优化",
                "payload": {
                    "tag": "摄像头功耗优化",
                    "duration_s": "1500",
                    "segment_id": "seg-alpha",
                    "is_interim": "true",
                    "trigger": "mid_focus_periodic",
                    "source": "ai",
                },
            },
            {
                "ts": "2026-12-28T10:45:00+08:00",
                "event": "break_started",
                "task_tag": "摄像头功耗优化",
                "payload": {"work_elapsed_s": "2700", "segment_id": "seg-alpha"},
            },
            {
                "ts": "2026-12-28T10:45:02+08:00",
                "event": "auto_task_tagged",
                "task_tag": "FreeWindow能耗调优",
                "payload": {
                    "tag": "FreeWindow能耗调优",
                    "duration_s": "2700",
                    "segment_id": "seg-alpha",
                    "is_interim": "false",
                    "trigger": "break_started",
                    "source": "ai",
                    "canonical_task_id": "task-fw",
                    "canonical_task_title": "FreeWindow AI 架构升级",
                    "canonical_project": "FreeWindowNext",
                },
            },
            # Out-of-order stale interim arriving after final MUST be ignored
            {
                "ts": "2026-12-28T10:45:03+08:00",
                "event": "auto_task_tagged",
                "task_tag": "迟到增量标签",
                "payload": {
                    "tag": "迟到增量标签",
                    "duration_s": "2400",
                    "segment_id": "seg-alpha",
                    "is_interim": "true",
                    "trigger": "mid_focus_periodic",
                },
            },
            # Segment 2: Ongoing mid-focus segment (600s interim -> 1500s interim -> 1800s paused_meeting, no closing event yet)
            {
                "ts": "2026-12-28T14:10:00+08:00",
                "event": "auto_task_tagged",
                "task_tag": "文档评审",
                "payload": {
                    "tag": "文档评审",
                    "duration_s": "600",
                    "segment_id": "seg-beta",
                    "is_interim": "true",
                    "trigger": "mid_focus_periodic",
                },
            },
            {
                "ts": "2026-12-28T14:25:00+08:00",
                "event": "auto_task_tagged",
                "task_tag": "方案文档评审",
                "payload": {
                    "tag": "方案文档评审",
                    "duration_s": "1500",
                    "segment_id": "seg-beta",
                    "is_interim": "true",
                    "trigger": "mid_focus_periodic",
                },
            },
            {
                "ts": "2026-12-28T14:30:00+08:00",
                "event": "paused_meeting",
                "task_tag": "方案文档评审",
                "payload": {"work_elapsed_s": "1800", "reason": "mic_sustained"},
            },
        ]
        entries, stats = rm.compute_day_task_segments(records)
        bill = rm.aggregate_task_time_bill(entries)

        # Strictly 2 segments: 2700s (45m) + 1800s (30m), NEVER 600+1500+2700=4800s!
        self.assertEqual(len(entries), 2)
        self.assertEqual(stats["total_segments"], 2)
        self.assertEqual(stats["auto_tagged_segments"], 2)
        self.assertEqual(bill[0]["canonical_task_id"], "task-fw")
        self.assertEqual(bill[0]["tag"], "FreeWindow AI 架构升级")
        self.assertEqual(bill[0]["minutes"], 45.0)
        self.assertEqual(bill[0]["sessions"], 1)
        self.assertEqual(bill[0]["share_pct"], 60.0)
        self.assertEqual(bill[1]["tag"], "方案文档评审")
        self.assertEqual(bill[1]["minutes"], 30.0)
        self.assertEqual(bill[1]["sessions"], 1)
        self.assertEqual(bill[1]["share_pct"], 40.0)

        # Defense-in-depth: direct duplicate segment_id entries passed into aggregate_task_time_bill also deduplicate
        direct_bill = rm.aggregate_task_time_bill([
            {"tag": "初版", "seconds": 600, "segment_id": "seg-dup", "is_interim": True, "auto_tagged": True},
            {"tag": "中版", "seconds": 1500, "segment_id": "seg-dup", "is_interim": True, "auto_tagged": True},
            {"tag": "最终版", "seconds": 2700, "segment_id": "seg-dup", "is_interim": False, "auto_tagged": True},
        ])
        self.assertEqual(len(direct_bill), 1)
        self.assertEqual(direct_bill[0]["tag"], "最终版")
        self.assertEqual(direct_bill[0]["minutes"], 45.0)
        self.assertEqual(direct_bill[0]["sessions"], 1)

    def test_aggregate_rhythm_window_four_dimensions_and_utc_z_timestamps(self):
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td)
            # Day 1: morning deep focus (09-10 local) + afternoon meeting/switch burst (14-15 local) + evening posture alerts (17-18)
            day1 = [
                {
                    "ts": "2026-12-24T10:15:00+08:00",
                    "event": "break_started",
                    "task_tag": "摄像头功耗优化",
                    "payload": {"work_elapsed_s": "2700", "app_seconds": json.dumps({"Cursor": 2500, "Safari": 200})},
                },
                {
                    "ts": "2026-12-24T14:10:00+08:00",
                    "event": "paused_meeting",
                    "task_tag": "文档评审",
                    "payload": {"reason": "mic_sustained", "front_app": "企业微信", "work_elapsed_s": "600"},
                },
                {
                    "ts": "2026-12-24T14:25:00+08:00",
                    "event": "paused_meeting",
                    "task_tag": "文档评审",
                    "payload": {"reason": "mic_sustained", "front_app": "企业微信", "work_elapsed_s": "900"},
                },
                {"ts": "2026-12-24T14:30:00+08:00", "event": "window_snap", "task_tag": "文档评审", "payload": {"app": "Chrome"}},
                {"ts": "2026-12-24T14:31:00+08:00", "event": "window_snap", "task_tag": "文档评审", "payload": {"app": "Cursor"}},
                {"ts": "2026-12-24T14:32:00+08:00", "event": "focus_other_display", "task_tag": "文档评审", "payload": {"target_app": "WeCom"}},
                {"ts": "2026-12-24T17:40:00+08:00", "event": "posture_alert", "task_tag": "常规专注", "payload": {"issue": "slouching"}},
                {"ts": "2026-12-24T17:55:00+08:00", "event": "posture_alert", "task_tag": "常规专注", "payload": {"issue": "too_close"}},
            ]
            # Day 2: includes legacy UTC 'Z' timestamp (02:00Z == 10:00+08:00)
            day2 = [
                {
                    "ts": "2026-12-25T02:00:00Z",
                    "event": "break_started",
                    "task_tag": "节律记忆开发",
                    "payload": {"work_elapsed_s": "2700", "app_seconds": json.dumps({"Cursor": 2600, "Terminal": 100})},
                },
                {
                    "ts": "2026-12-25T14:15:00+08:00",
                    "event": "paused_meeting",
                    "task_tag": "文档评审",
                    "payload": {"reason": "mic_sustained", "front_app": "企业微信"},
                },
                {"ts": "2026-12-25T17:30:00+08:00", "event": "posture_alert", "task_tag": "节律记忆开发", "payload": {"issue": "slouching"}},
            ]
            _write_jsonl(logs_dir / "2026-12-24.jsonl", day1)
            _write_jsonl(logs_dir / "2026-12-25.jsonl", day2)

            stats = rm.aggregate_rhythm_window(
                logs_dir=logs_dir,
                days=14,
                end_date=datetime.date(2026, 12, 25),
            )
            self.assertEqual(stats["days_analyzed"], 2)
            self.assertEqual(stats["completed_full_focus_cycles"], 2)
            self.assertIn(9, stats["best_focus_hours"])
            self.assertIn(14, stats["target_high_interrupt_hours"])
            self.assertEqual(stats["top_interrupt_sources"][0]["source"], "会议/占麦(mic_sustained)")
            self.assertEqual(stats["top_interrupt_sources"][0]["count"], 3)
            self.assertIn(17, stats["posture_risk_hours"])
            self.assertEqual(stats["posture_issue_counts"]["slouching"], 2)
            tags = [row["tag"] for row in stats["project_time_bill"]]
            self.assertIn("摄像头功耗优化", tags)
            self.assertIn("节律记忆开发", tags)

    def test_build_ai_payload_hy4_no_think_and_fallback(self):
        sample_stats = {
            "window_days": 14,
            "days_analyzed": 5,
            "total_focus_minutes": 320.0,
            "completed_full_focus_cycles": 6,
            "best_focus_hours": [9, 10],
            "target_high_interrupt_hours": [14, 15],
            "top_interrupt_sources": [{"source": "会议/占麦(mic_sustained)", "count": 5, "peak_hours": [14]}],
            "posture_risk_hours": [17],
            "posture_issue_counts": {"slouching": 3},
            "project_time_bill": [{"tag": "摄像头功耗优化", "minutes": 180.0, "sessions": 4, "share_pct": 56.3}],
            "top_app_minutes": [["Cursor", 240.0]],
        }
        payload_hy4 = rm.build_rhythm_ai_payload(sample_stats, "hy4")
        payload_gpt = rm.build_rhythm_ai_payload(sample_stats, "gpt-4o-mini")
        self.assertEqual(payload_hy4.get("reasoning_effort"), "no_think")
        self.assertNotIn("reasoning_effort", payload_gpt)

        # Verify fallback without API key produces concrete morning_tip & insights
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": ""}, clear=False):
            with mock.patch.object(rm, "read_keychain_api_key_interactive_only", return_value=""):
                out, meta = rm.synthesize_rhythm_insights(sample_stats, {"openAIModel": "hy4"})
        self.assertFalse(meta["used_ai"])
        self.assertEqual(meta["error_kind"], "no_api_key")
        self.assertTrue(len(out["morning_tip"]) >= 10)
        self.assertEqual(len(out["rhythm_insights"]), 3)

    def test_refresh_rhythm_memory_dry_run_vs_write_and_ai_mock(self):
        class FakeResp:
            status = 200

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

            def read(self):
                return json.dumps({
                    "choices": [{
                        "finish_reason": "stop",
                        "message": {
                            "content": json.dumps({
                                "morning_tip": "上午9-11点留给深度开发，14点前后先静音IM减少切屏。",
                                "rhythm_insights": [
                                    "09:00-11:00 是最佳深度专注窗口。",
                                    "14:00-15:00 占麦与会议打断最集中。",
                                    "摄像头功耗优化占主要专注时长。",
                                ],
                                "next_day_strategy": "上午连续推进核心开发，下午会议前收起无关标签，17点注意抬头伸展。",
                            }, ensure_ascii=False)
                        },
                    }]
                }).encode("utf-8")

        class FakeOpener:
            def open(self, req, timeout=None):
                return FakeResp()

        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            logs_dir = root / "logs"
            logs_dir.mkdir()
            _write_jsonl(logs_dir / "2026-12-25.jsonl", [
                {
                    "ts": "2026-12-25T10:00:00+08:00",
                    "event": "break_started",
                    "task_tag": "摄像头功耗优化",
                    "payload": {"work_elapsed_s": "2700"},
                }
            ])
            out_json = root / "rhythm-memory.json"
            out_md = root / "rhythm-memory.md"
            cfg = {"openAIApiKey": "test-key", "openAIBaseURL": "https://tokenlink.woa.com/openapi/v1", "openAIModel": "hy4"}

            with mock.patch("urllib.request.build_opener", return_value=FakeOpener()):
                # 1) --dry-run MUST NOT write files
                dry_res = rm.refresh_rhythm_memory(
                    days=14,
                    end_date=datetime.date(2026, 12, 25),
                    logs_dir=logs_dir,
                    output_json=out_json,
                    output_md=out_md,
                    dry_run=True,
                    cfg=cfg,
                )
                self.assertTrue(dry_res["memory"]["used_ai"])
                self.assertFalse(out_json.exists())
                self.assertFalse(out_md.exists())
                self.assertIn("上午9-11点留给深度开发", dry_res["markdown"])

                # 2) Non-dry-run writes 0600 JSON + MD
                real_res = rm.refresh_rhythm_memory(
                    days=14,
                    end_date=datetime.date(2026, 12, 25),
                    logs_dir=logs_dir,
                    output_json=out_json,
                    output_md=out_md,
                    dry_run=False,
                    cfg=cfg,
                )
                self.assertTrue(real_res["memory"]["used_ai"])
                self.assertTrue(out_json.exists())
                self.assertTrue(out_md.exists())
                self.assertEqual(os.stat(out_json).st_mode & 0o777, 0o600)
                self.assertEqual(os.stat(out_md).st_mode & 0o777, 0o600)
                loaded = json.loads(out_json.read_text(encoding="utf-8"))
                self.assertEqual(loaded["morning_tip"], "上午9-11点留给深度开发，14点前后先静音IM减少切屏。")

    def test_single_screen_switches_and_e2e_noise_filtering(self):
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td) / "logs"
            logs_dir.mkdir(parents=True)
            events = [
                # E2E noise must NOT inflate switches or top apps
                {"ts": "2026-12-28T10:05:00+08:00", "event": "window_snap", "task_tag": "常规专注", "payload": {"app": "e2e_helper"}},
                {"ts": "2026-12-28T10:05:01+08:00", "event": "focus_other_display", "task_tag": "常规专注", "payload": {"target_app": "e2e_helper"}},
                {"ts": "2026-12-28T10:05:02+08:00", "event": "quick_switch_pick", "task_tag": "常规专注", "payload": {"target_app": "e2e_helper"}},
                # Mid-cycle snapshot + closing cycle (must not double-count app_switches)
                {
                    "ts": "2026-12-28T10:30:00+08:00",
                    "event": "paused_away",
                    "task_tag": "AI深度协作",
                    "payload": {
                        "work_elapsed_s": "1200",
                        "app_switches": "10",
                        "app_switch_pairs": json.dumps({"ChatGPT -> Grok Build": 6, "e2e_helper -> ChatGPT": 4}, ensure_ascii=False),
                        "app_seconds": json.dumps({"ChatGPT": 900, "e2e_helper": 15}, ensure_ascii=False),
                    },
                },
                {
                    "ts": "2026-12-28T10:55:00+08:00",
                    "event": "break_started",
                    "task_tag": "AI深度协作",
                    "payload": {
                        "work_elapsed_s": "2700",
                        "app_switches": "28",
                        "app_switch_pairs": json.dumps({"ChatGPT -> Grok Build": 12, "Grok Build -> ChatGPT": 10}, ensure_ascii=False),
                        "app_seconds": json.dumps({"ChatGPT": 1600, "Grok Build": 1100, "e2e_helper": 15}, ensure_ascii=False),
                    },
                },
            ]
            (logs_dir / "2026-12-28.jsonl").write_text(
                "\n".join(json.dumps(e, ensure_ascii=False) for e in events) + "\n",
                encoding="utf-8",
            )
            stats = rm.aggregate_rhythm_window(
                logs_dir=logs_dir,
                days=7,
                end_date=datetime.date(2026, 12, 28),
            )
            self.assertEqual(stats["filtered_e2e_records"], 3)
            self.assertEqual(stats["cross_screen_switches_total"], 0)
            self.assertEqual(stats["single_screen_app_switches_total"], 28)
            self.assertNotIn("e2e_helper", [a[0] for a in stats["top_app_minutes"]])
            self.assertEqual(stats["top_app_switch_pairs"][0], ["ChatGPT -> Grok Build", 12])
            self.assertIn(10, stats["target_high_interrupt_hours"])

            md = rm.render_rhythm_markdown({**stats, "generated_at": "2026-12-28T21:30:00+08:00", "used_ai": False, "morning_tip": "测试策略"})
            self.assertIn("单屏 App 切换 28 次", md)
            self.assertIn("跨屏热键切窗 0 次", md)
            self.assertIn("ChatGPT -> Grok Build(12)", md)

    def test_four_category_time_bill_unpolluted_focus_and_meeting_dedup(self):
        records = [
            # Cycle 1: 45m total = 35m Cursor deep focus + 10m WeCom/Mail comms
            {
                "ts": "2026-12-26T10:35:00+08:00",
                "event": "comms_mode_exited",
                "task_tag": "常规专注",
                "payload": {
                    "app": "企业微信",
                    "duration_s": "600",
                    "reason": "returned_to_work",
                    "app_seconds": json.dumps({"企业微信": 420, "Mail": 180}),
                },
            },
            {
                "ts": "2026-12-26T10:45:00+08:00",
                "event": "break_started",
                "task_tag": "常规专注",
                "payload": {
                    "work_elapsed_s": "2700",
                    "deep_focus_seconds": "2100",
                    "comms_seconds": "600",
                    "app_seconds": json.dumps({"Cursor": 2100}),
                },
            },
            {
                "ts": "2026-12-26T10:45:02+08:00",
                "event": "auto_task_tagged",
                "task_tag": "核心引擎重构",
                "payload": {"tag": "核心引擎重构", "duration_s": "2100", "source": "ai"},
            },
            # Mandatory 5m break completed
            {
                "ts": "2026-12-26T10:50:00+08:00",
                "event": "break_completed",
                "task_tag": "核心引擎重构",
                "payload": {"cycles": "1"},
            },
            # Post-break 10m buffer ended early at 6m (4m comms + 2m Cursor early-return ramp)
            {
                "ts": "2026-12-26T10:56:00+08:00",
                "event": "post_break_buffer_ended",
                "task_tag": "核心引擎重构",
                "payload": {"duration_s": "360", "reason": "returned_to_work", "comms_seconds": "240"},
            },
            # Meeting 1 (30m): BOTH paused_meeting->resumed AND post_meeting_capture -> MUST NOT double count!
            {
                "ts": "2026-12-26T14:00:00+08:00",
                "event": "paused_meeting",
                "task_tag": "核心引擎重构",
                "payload": {"reason": "meeting_window", "front_app": "TencentMeeting"},
            },
            {
                "ts": "2026-12-26T14:30:00+08:00",
                "event": "post_meeting_capture",
                "task_tag": "核心引擎重构",
                "payload": {"meeting_app": "TencentMeeting", "duration_s": "1800", "duration_min": "30"},
            },
            {
                "ts": "2026-12-26T14:30:05+08:00",
                "event": "resumed_working",
                "task_tag": "核心引擎重构",
                "payload": {"work_elapsed_s": "600"},
            },
            # Meeting 2 (10m): legacy paused_meeting without post_meeting_capture -> counted via fallback
            {
                "ts": "2026-12-26T15:00:00+08:00",
                "event": "paused_meeting",
                "task_tag": "核心引擎重构",
                "payload": {"reason": "mic_sustained", "front_app": "企业微信"},
            },
            {
                "ts": "2026-12-26T15:10:00+08:00",
                "event": "resumed_working",
                "task_tag": "核心引擎重构",
                "payload": {"work_elapsed_s": "600"},
            },
            # Daytime natural break (10m) after pure-comms 45m cycle (deep_focus_seconds=0 -> no fake focus entry)
            {
                "ts": "2026-12-26T16:10:00+08:00",
                "event": "auto_reset_natural_break",
                "task_tag": "常规专注",
                "payload": {
                    "work_elapsed_s": "2700",
                    "deep_focus_seconds": "0",
                    "comms_seconds": "2700",
                    "paused_s": "600",
                },
            },
            # Overnight gap (10h) -> MUST NOT inflate daytime break bill
            {
                "ts": "2026-12-26T23:50:00+08:00",
                "event": "auto_reset_natural_break",
                "task_tag": "常规专注",
                "payload": {"work_elapsed_s": "0", "paused_s": "36000"},
            },
        ]

        entries, _ = rm.compute_day_task_segments(records)
        task_bill = rm.aggregate_task_time_bill(entries)
        # Only 35m deep focus (NOT 45m, and NOT polluted by the pure-comms cycle)
        self.assertEqual(len(entries), 1)
        self.assertEqual(task_bill[0]["tag"], "核心引擎重构")
        self.assertEqual(task_bill[0]["minutes"], 35.0)

        four = rm.compute_day_four_category_bill(records, task_entries=entries)
        by_key = four["by_key"]
        self.assertEqual(by_key["deep_focus"]["minutes"], 35.0)
        self.assertEqual(by_key["comms"]["minutes"], 14.0)  # 10m comms_mode + 4m post_break_buffer comms
        self.assertEqual(by_key["meeting"]["minutes"], 40.0)  # 30m capture (deduped) + 10m legacy paused_meeting
        self.assertEqual(by_key["break"]["minutes"], 15.0)  # 5m mandatory + 10m daytime natural (overnight excluded)
        self.assertEqual(four["total_minutes"], 104.0)
        self.assertEqual(four["breakdown"]["post_break_buffer_early_returns"], 1)
        self.assertEqual(four["breakdown"]["top_comms_apps"][0], ["企业微信", 7.0])

        # Also verify cross-day window aggregation + markdown rendering
        with tempfile.TemporaryDirectory() as td:
            logs_dir = pathlib.Path(td)
            _write_jsonl(logs_dir / "2026-12-26.jsonl", records)
            stats = rm.aggregate_rhythm_window(
                logs_dir=logs_dir,
                days=7,
                end_date=datetime.date(2026, 12, 26),
            )
            self.assertEqual(stats["four_category_time_bill"]["by_key"]["comms"]["minutes"], 14.0)
            self.assertEqual(stats["four_category_time_bill"]["by_key"]["meeting"]["minutes"], 40.0)
            md = rm.render_rhythm_markdown({**stats, "morning_tip": "测试策略", "rhythm_insights": []})
            self.assertIn("## 4. 四分类时间账单（深度专注 / 沟通协作 / 会议 / 休息）", md)
            self.assertIn("| 深度专注 | 35.0 |", md)
            self.assertIn("| 沟通协作 | 14.0 |", md)
            self.assertIn("| 会议 | 40.0 |", md)
            self.assertIn("| 休息 | 15.0 |", md)
            self.assertIn("| 核心引擎重构 | 35.0 |", md)


if __name__ == "__main__":
    unittest.main()
