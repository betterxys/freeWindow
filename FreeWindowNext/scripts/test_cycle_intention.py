#!/usr/bin/env python3
"""Unit tests for cycle intention telemetry review & feedback weight calibration."""

import datetime
import json
import os
import pathlib
import stat
import sys
import tempfile
import unittest

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import evolution_review
import nightly_review


def _write_jsonl(path: pathlib.Path, records: list) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as fh:
        for rec in records:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")


def _rec(day: str, hhmm: str, event: str, task_tag: str = "常规专注", payload: dict = None) -> dict:
    return {
        "ts": f"{day}T{hhmm}:00.000+08:00",
        "source": "freewindow-next",
        "event": event,
        "task_tag": task_tag,
        "memory_hub_ready": True,
        "payload": payload or {},
    }


class TestCycleIntentionReviewAndCalibration(unittest.TestCase):
    def test_nightly_review_summarizes_cycle_intention_and_renders_markdown(self):
        day = "2026-12-28"
        records = [
            _rec(day, "09:00", "cycle_intention_shown", payload={
                "candidate_count": "3",
                "candidate_ids": "t-p0,t-p1,t-p2",
                "candidate_labels": "修复登录,接口压测,文档整理",
                "hour": "9",
            }),
            _rec(day, "09:00", "cycle_intention_selected", task_tag="修复登录", payload={
                "selected_count": "1",
                "selected_ids": "t-p0",
                "selected_labels": "修复登录",
                "shown_ids": "t-p0,t-p1,t-p2",
                "hour": "9",
            }),
            _rec(day, "09:30", "cycle_intention_drift", task_tag="修复登录", payload={
                "drift_seconds": "195",
                "reason": "off_focus_app",
            }),
            _rec(day, "09:45", "cycle_intention_outcome", task_tag="修复登录", payload={
                "decision_kind": "selected",
                "alignment": "aligned",
                "work_elapsed_s": "2700",
                "drift_count": "1",
                "drift_seconds": "195",
            }),
            # Two rejections -> high rejection rate (2/4 = 50% >= 40%)
            _rec(day, "10:30", "cycle_intention_shown", payload={
                "candidate_count": "3",
                "candidate_ids": "t-old,t-p1,t-p2",
                "candidate_labels": "旧遗留任务,接口压测,文档整理",
                "hour": "10",
            }),
            _rec(day, "10:30", "cycle_intention_rejected", task_tag="临时排障", payload={
                "has_custom_goal": "true",
                "custom_label": "临时排障",
                "shown_ids": "t-old,t-p1,t-p2",
                "shown_labels": "旧遗留任务,接口压测,文档整理",
                "hour": "10",
            }),
            _rec(day, "11:15", "cycle_intention_outcome", task_tag="临时排障", payload={
                "decision_kind": "rejected",
                "alignment": "partial",
                "work_elapsed_s": "2700",
            }),
            _rec(day, "14:00", "cycle_intention_shown", payload={
                "candidate_count": "3",
                "candidate_ids": "t-old,t-p1,t-p2",
                "candidate_labels": "旧遗留任务,接口压测,文档整理",
                "hour": "14",
            }),
            _rec(day, "14:00", "cycle_intention_rejected", task_tag="常规专注", payload={
                "has_custom_goal": "false",
                "custom_label": "",
                "shown_ids": "t-old,t-p1,t-p2",
                "shown_labels": "旧遗留任务,接口压测,文档整理",
                "hour": "14",
            }),
            _rec(day, "15:00", "cycle_intention_shown", payload={
                "candidate_count": "3",
                "candidate_ids": "t-p0,t-p1,t-p2",
                "candidate_labels": "修复登录,接口压测,文档整理",
                "hour": "15",
            }),
            _rec(day, "15:00", "cycle_intention_skipped", task_tag="常规专注", payload={
                "reason": "user_skip",
                "shown_ids": "t-p0,t-p1,t-p2",
                "hour": "15",
            }),
            _rec(day, "15:20", "cycle_intention_drift", task_tag="修复登录", payload={"drift_seconds": "185", "reason": "off_focus_app"}),
            _rec(day, "15:35", "cycle_intention_drift", task_tag="修复登录", payload={"drift_seconds": "220", "reason": "off_focus_workspace"}),
            _rec(day, "15:45", "cycle_intention_outcome", task_tag="修复登录", payload={
                "decision_kind": "selected",
                "alignment": "deviated",
                "work_elapsed_s": "2700",
            }),
        ]

        summary = nightly_review.summarize_records(day, records, memory_hub_tasks_file=pathlib.Path("/nonexistent/tasks.json"))
        ci = summary["cycle_intention_stats"]
        self.assertEqual(ci["shown"], 4)
        self.assertEqual(ci["selected"], 1)
        self.assertEqual(ci["rejected"], 2)
        self.assertEqual(ci["skipped"], 1)
        self.assertAlmostEqual(ci["adoption_rate"], 0.25, places=4)
        self.assertAlmostEqual(ci["rejection_rate"], 0.5, places=4)
        self.assertAlmostEqual(ci["skip_rate"], 0.25, places=4)
        self.assertEqual(ci["drift_count"], 3)
        self.assertEqual(ci["drift_total_seconds"], 600)
        self.assertEqual(ci["planned_outcomes"], 3)
        self.assertEqual(ci["aligned_outcomes"], 1)
        self.assertEqual(ci["partial_outcomes"], 1)
        self.assertEqual(ci["deviated_outcomes"], 1)
        self.assertAlmostEqual(ci["alignment_rate"], 0.5, places=4)

        suggestions_joined = "\n".join(summary["local_suggestions"])
        self.assertIn("都不准", suggestions_joined)
        self.assertIn("焦点偏离微提示", suggestions_joined)

        md = nightly_review.render_markdown(summary, ai_text=None)
        self.assertIn("## 开局焦点推荐与对齐统计", md)
        self.assertIn("25.0%", md)
        self.assertIn("50.0%", md)

    def test_evolution_review_computes_accuracy_insights_and_renders_section(self):
        with tempfile.TemporaryDirectory() as tmp:
            logs_dir = pathlib.Path(tmp) / "logs"
            day1 = "2026-12-27"
            day2 = "2026-12-28"
            _write_jsonl(logs_dir / f"{day1}.jsonl", [
                _rec(day1, "08:55", "app_started", payload={"ax_trusted": "true"}),
                _rec(day1, "09:00", "cycle_intention_shown", payload={
                    "candidate_ids": "t-good,t-bad,t-mid",
                    "candidate_labels": "核心引擎,过时需求,接口测试",
                    "hour": "9",
                }),
                _rec(day1, "09:00", "cycle_intention_selected", task_tag="核心引擎", payload={
                    "selected_ids": "t-good",
                    "selected_labels": "核心引擎",
                    "shown_ids": "t-good,t-bad,t-mid",
                    "hour": "9",
                }),
                _rec(day1, "09:45", "break_started", task_tag="核心引擎", payload={"work_elapsed_s": "2700"}),
                _rec(day1, "09:45", "cycle_intention_outcome", task_tag="核心引擎", payload={
                    "decision_kind": "selected",
                    "alignment": "aligned",
                    "work_elapsed_s": "2700",
                }),
            ])
            _write_jsonl(logs_dir / f"{day2}.jsonl", [
                _rec(day2, "10:00", "cycle_intention_shown", payload={
                    "candidate_ids": "t-good,t-bad,t-mid",
                    "candidate_labels": "核心引擎,过时需求,接口测试",
                    "hour": "10",
                }),
                _rec(day2, "10:00", "cycle_intention_selected", task_tag="核心引擎", payload={
                    "selected_ids": "t-good",
                    "selected_labels": "核心引擎",
                    "shown_ids": "t-good,t-bad,t-mid",
                    "hour": "10",
                }),
                _rec(day2, "10:45", "cycle_intention_outcome", task_tag="核心引擎", payload={
                    "decision_kind": "selected",
                    "alignment": "aligned",
                    "work_elapsed_s": "2700",
                }),
                _rec(day2, "14:00", "cycle_intention_shown", payload={
                    "candidate_ids": "t-bad,t-mid,t-good",
                    "candidate_labels": "过时需求,接口测试,核心引擎",
                    "hour": "14",
                }),
                _rec(day2, "14:00", "cycle_intention_selected", task_tag="核心引擎", payload={
                    "selected_ids": "t-good",
                    "selected_labels": "核心引擎",
                    "shown_ids": "t-bad,t-mid,t-good",
                    "hour": "14",
                }),
                _rec(day2, "14:45", "cycle_intention_outcome", task_tag="核心引擎", payload={
                    "decision_kind": "selected",
                    "alignment": "aligned",
                    "work_elapsed_s": "2700",
                }),
            ])

            summary = evolution_review.build_evolution_summary(
                logs_dir=logs_dir,
                end_date=datetime.date(2026, 12, 28),
                days=2,
                baseline_days=7,
            )
            # Ensure existing 9 AI feature catalog remains untouched
            self.assertEqual(len(summary["ai_features"]["recent"]), len(evolution_review.AI_FEATURE_CATALOG))
            ci_recent = summary["cycle_intention"]["recent"]
            self.assertEqual(ci_recent["shown"], 3)
            self.assertEqual(ci_recent["selected"], 3)
            self.assertEqual(ci_recent["rejected"], 0)
            self.assertAlmostEqual(ci_recent["adoption_rate"], 1.0, places=4)
            self.assertAlmostEqual(ci_recent["alignment_rate"], 1.0, places=4)
            self.assertTrue(any("命中率健康" in line for line in summary["cycle_intention"]["insights"]))

            md = evolution_review.render_markdown(
                summary,
                ai_text=None,
                ai_meta={"used_ai": False, "error_kind": "no_api_key", "model": "hy4", "latency_ms": 1},
            )
            self.assertIn("### 开局焦点推荐准确度与对齐洞察", md)
            self.assertIn("100.0%", md)

    def test_calibrate_intention_feedback_weights_redaction_and_permissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            logs_dir = pathlib.Path(tmp) / "logs"
            fb_file = pathlib.Path(tmp) / "intention-feedback.json"
            day_old = "2026-12-20"
            day_new = "2026-12-28"

            _write_jsonl(logs_dir / f"{day_old}.jsonl", [
                _rec(day_old, "09:00", "cycle_intention_shown", payload={
                    "candidate_ids": "t-win,t-lose",
                    "candidate_labels": "稳定性优化,废弃迁移 sk-secret123456789",
                    "hour": "9",
                }),
                _rec(day_old, "09:00", "cycle_intention_rejected", payload={
                    "has_custom_goal": "false",
                    "shown_ids": "t-lose",
                    "shown_labels": "废弃迁移 sk-secret123456789",
                    "hour": "9",
                }),
            ])
            _write_jsonl(logs_dir / f"{day_new}.jsonl", [
                _rec(day_new, "10:00", "cycle_intention_shown", payload={
                    "candidate_ids": "t-win,t-lose",
                    "candidate_labels": "稳定性优化,废弃迁移",
                    "hour": "10",
                }),
                _rec(day_new, "10:00", "cycle_intention_selected", payload={
                    "selected_ids": "t-win",
                    "selected_labels": "稳定性优化",
                    "shown_ids": "t-win,t-lose",
                    "hour": "10",
                }),
                _rec(day_new, "11:00", "cycle_intention_selected", payload={
                    "selected_ids": "t-win",
                    "selected_labels": "稳定性优化",
                    "shown_ids": "t-win,t-lose",
                    "hour": "11",
                }),
                _rec(day_new, "14:00", "cycle_intention_rejected", payload={
                    "has_custom_goal": "true",
                    "custom_label": "应急回归 test@example.com",
                    "shown_ids": "t-lose",
                    "shown_labels": "废弃迁移",
                    "hour": "14",
                }),
                _rec(day_new, "15:00", "cycle_intention_rejected", payload={
                    "has_custom_goal": "false",
                    "shown_ids": "t-lose",
                    "shown_labels": "废弃迁移",
                    "hour": "15",
                }),
            ])

            # 1) dry_run must NOT create file
            dry_res = evolution_review.calibrate_intention_feedback(
                logs_dir=logs_dir,
                end_date=datetime.date(2026, 12, 28),
                days=14,
                feedback_file=fb_file,
                dry_run=True,
            )
            self.assertFalse(dry_res["written"])
            self.assertFalse(fb_file.exists())

            # 2) real run writes 0600 JSON compatible with Swift IntentionFeedbackProfile
            res = evolution_review.calibrate_intention_feedback(
                logs_dir=logs_dir,
                end_date=datetime.date(2026, 12, 28),
                days=14,
                feedback_file=fb_file,
                dry_run=False,
            )
            self.assertTrue(res["written"])
            self.assertTrue(fb_file.exists())
            mode = stat.S_IMODE(os.stat(fb_file).st_mode)
            self.assertEqual(mode, 0o600)

            raw_text = fb_file.read_text(encoding="utf-8")
            self.assertNotIn("sk-secret123456789", raw_text)
            self.assertNotIn("test@example.com", raw_text)

            profile = json.loads(raw_text)
            self.assertEqual(profile["schema_version"], 1)
            self.assertEqual(profile["total_selected"], 2)
            self.assertEqual(profile["total_rejected"], 3)
            items = profile["items"]
            self.assertGreater(items["t-win"]["calibrated_weight"], 0.0)
            self.assertLess(items["t-lose"]["calibrated_weight"], 0.0)
            self.assertEqual(items["t-win"]["hourly_selected"].get("10"), 1)
            self.assertEqual(items["t-lose"]["hourly_rejected"].get("14"), 1)
            self.assertIn("tag:应急回归", items)

    def test_evolution_cli_calibrate_feedback_flag_writes_only_target_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            logs_dir = pathlib.Path(tmp) / "logs"
            reviews_dir = pathlib.Path(tmp) / "reviews"
            fb_file = pathlib.Path(tmp) / "intention-feedback.json"
            cfg_file = pathlib.Path(tmp) / "missing-config.json"
            day = "2026-12-28"
            _write_jsonl(logs_dir / f"{day}.jsonl", [
                _rec(day, "09:00", "cycle_intention_shown", payload={
                    "candidate_ids": "t-1,t-2",
                    "candidate_labels": "核心修复,旧文档",
                    "hour": "9",
                }),
                _rec(day, "09:00", "cycle_intention_selected", task_tag="核心修复", payload={
                    "selected_ids": "t-1",
                    "selected_labels": "核心修复",
                    "shown_ids": "t-1,t-2",
                    "hour": "9",
                }),
            ])
            rc = evolution_review.main([
                "--date", day,
                "--logs-dir", str(logs_dir),
                "--reviews-dir", str(reviews_dir),
                "--config", str(cfg_file),
                "--feedback-file", str(fb_file),
                "--calibrate-feedback",
                "--json",
            ])
            self.assertEqual(rc, 0)
            self.assertTrue(fb_file.exists())
            data = json.loads(fb_file.read_text(encoding="utf-8"))
            self.assertGreater(data["items"]["t-1"]["calibrated_weight"], 0.0)


if __name__ == "__main__":
    unittest.main()
