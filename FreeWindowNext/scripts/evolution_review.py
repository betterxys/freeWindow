#!/usr/bin/env python3
"""
FreeWindowNext 48-Hour AI Evolution Review & Behavior Verdict Engine (Workstream A)
- Aggregates recent N days (default: 2) vs baseline M days (default: 7) from ~/.freewindow/logs/*.jsonl
- Evaluates both base features (hotkeys/window mgmt, QuickSwitcher, PetHUD, forced break, posture)
  and all 11 AI-Native v2 features (`feature_exposed`, `feature_acted`, `feature_ignored`, `feature_overridden`)
- Connects directly to TokenLink `hy4` (auto `reasoning_effort: "no_think"`, `max_tokens: 65536`, 60s timeout,
  automatic proxy bypass for `*.woa.com`), with graceful offline local rule-based fallback
- Writes `~/.freewindow/reviews/evolution-YYYY-MM-DD.md` (0600) or prints without writing on `--dry-run`
- NEVER echoes any API key and NEVER modifies source code or app config automatically.
"""

import argparse
import collections
import datetime
import json
import os
import pathlib
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import memory_integrations  # noqa: E402
import rhythm_memory  # noqa: E402

BASE_DIR = pathlib.Path.home() / ".freewindow"
LOGS_DIR = BASE_DIR / "logs"
REVIEWS_DIR = BASE_DIR / "reviews"
CONFIG_FILE = BASE_DIR / "next-config.json"
INTENTION_FEEDBACK_FILE = BASE_DIR / "intention-feedback.json"

OPENAI_EVOLUTION_MAX_TOKENS = 65536
OPENAI_EVOLUTION_TIMEOUT_SECONDS = 60
FULL_FOCUS_THRESHOLD_SECONDS = 2695
DEFAULT_BACKOFF_IGNORE_THRESHOLD = 3
DEFAULT_BACKOFF_OVERRIDE_THRESHOLD = 3
MIN_ACTIVE_DAY_USER_EVENTS = 5
DEFAULT_MAX_LOOKBACK_DAYS = 30

BACKGROUND_ONLY_EVENTS = {
    "openai_advice_result",
}
BACKGROUND_SCRIPT_CALLERS = {
    "nightly_review",
    "rhythm_memory",
    "evolution_review",
}

VERDICT_KEEP = "保留"
VERDICT_TUNE = "调优"
VERDICT_INSUFFICIENT_SAMPLE = "样本不足 / 继续观察"
VERDICT_DEPRECATE = "建议下线"

AI_FEATURE_CATALOG = [
    ("flow_natural_break", "自然断点宽限", "逃出率与推迟率下降 >= 30%"),
    ("flow_drift_nudge", "漂移拉回轻提醒", "曝光后 60s 回主应用比例 >= 50%，< 25% 降频/下线"),
    ("break_context_handoff", "休息前后上下文接续", "休完 20s 内接续原主窗口比例 >= 60%"),
    ("auto_task_tagger", "自动任务打标", "覆盖率 >= 85% 且人工修改率 < 15%"),
    ("morning_rhythm_tip", "早间节律策略", "每日首次开工仅曝光 1 次，高打断时段切屏率下降"),
    ("workspace_scene_nudge", "主动双屏归位建议", "采纳率 >= 35%，连续忽略 3 次自动静默退避"),
    ("workspace_nl_layout", "QuickSwitcher 自然语言排布", "执行成功率 >= 90%，30s 内手拖覆写率 < 20%"),
    ("busy_intent_classifier", "意图级忙碌判断", "AI 口述误暂停趋近 0%，真实会议 <= 5s 暂停"),
    ("post_meeting_capture", "会后轻量记录", "会议 >= 3m 自动归档，轻提示零打扰"),
    ("post_break_comms_buffer", "休后清消息缓冲窗", "休后 10m 自适应缓冲，2m 回归主工作零点击提前切入，采纳率 >= 50%"),
    ("comms_mode_classifier", "全天沟通协作态识别", "连续 2m 沟通自动独立记账且豁免漂移，护眼底线不放松"),
]

AI_FEATURE_LABELS = {fid: label for fid, label, _ in AI_FEATURE_CATALOG}
AI_FEATURE_GOALS = {fid: goal for fid, _, goal in AI_FEATURE_CATALOG}

BASE_FEATURE_CATALOG = [
    ("hotkey_window_mgmt", "热键切屏与窗口排布"),
    ("quick_switcher", "QuickSwitcher 快速切窗"),
    ("pet_hud", "桌宠与自动专注计时"),
    ("forced_break", "强制休息 / 逃出 / 推迟"),
    ("posture_monitor", "坐姿与距离提醒"),
]

FEATURE_EVENT_KINDS = {
    "feature_exposed",
    "feature_acted",
    "feature_ignored",
    "feature_overridden",
}

CYCLE_CLOSING_EVENTS = {
    "break_started",
    "auto_reset_natural_break",
    "app_terminated",
}


def secure_write(path: pathlib.Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(content, encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(path)
    os.chmod(path, 0o600)


def harden_launchd_logs(reviews_dir: pathlib.Path = REVIEWS_DIR) -> None:
    for name in ("launchd.stdout.log", "launchd.stderr.log"):
        p = reviews_dir / name
        if p.exists():
            try:
                os.chmod(p, 0o600)
            except OSError:
                pass


def load_config(config_file: pathlib.Path = CONFIG_FILE) -> dict:
    if not config_file.exists():
        return {}
    try:
        data = json.loads(config_file.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def read_keychain_api_key_interactive_only() -> str:
    if os.environ.get("XPC_SERVICE_NAME") or not sys.stdin.isatty():
        return ""
    try:
        res = subprocess.run(
            ["security", "find-generic-password", "-s", "com.freewindow.next", "-a", "openai_api_key", "-w"],
            capture_output=True,
            text=True,
            timeout=2,
        )
        if res.returncode == 0:
            return (res.stdout or "").strip()
    except Exception:
        pass
    return ""


def resolve_api_key(cfg: dict) -> str:
    return (
        (cfg.get("openAIApiKey") or "").strip()
        or (os.environ.get("OPENAI_API_KEY") or "").strip()
        or read_keychain_api_key_interactive_only()
    )


def requires_no_think_reasoning_effort(model: str) -> bool:
    normalized = (model or "").strip().lower()
    if not normalized:
        return False
    return any(seg.startswith(("hy4", "hunyuan")) for seg in normalized.split("#") if seg)


def should_bypass_proxy(url: str) -> bool:
    try:
        host = (urllib.parse.urlparse(url).hostname or "").lower()
    except Exception:
        return False
    return host.endswith(".woa.com") or host in ("woa.com", "localhost", "127.0.0.1")


def _safe_int(val, default: int = 0) -> int:
    try:
        return int(float(val))
    except Exception:
        return default


def _safe_float(val, default: float = 0.0) -> float:
    try:
        f = float(val)
        return f if (f == f and f not in (float("inf"), float("-inf"))) else default
    except Exception:
        return default


def parse_jsonl(log_path: pathlib.Path) -> list:
    records = []
    if not log_path.exists():
        return records
    for raw_line in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
            if isinstance(obj, dict):
                records.append(obj)
        except Exception:
            continue
    return records


def date_window(end_date: datetime.date, days: int) -> list:
    count = max(1, int(days))
    return [(end_date - datetime.timedelta(days=delta)).isoformat() for delta in range(count - 1, -1, -1)]


def is_real_user_event(record: dict) -> bool:
    if not isinstance(record, dict):
        return False
    ev = str(record.get("event") or "").strip()
    if not ev:
        return False
    if ev in BACKGROUND_ONLY_EVENTS:
        return False
    payload = record.get("payload") if isinstance(record.get("payload"), dict) else {}
    caller = str(payload.get("caller") or "").strip()
    if caller in BACKGROUND_SCRIPT_CALLERS:
        return False
    return True


def count_real_user_events(records: list) -> int:
    return sum(1 for r in records if is_real_user_event(r))


def load_window_records(logs_dir: pathlib.Path, dates: list) -> tuple:
    """Returns (all_records_ordered, days_with_logs_list, per_day_counts), filtering E2E smoke test noise."""
    all_records = []
    days_with_logs = []
    per_day_counts = {}
    for ds in dates:
        p = logs_dir / f"{ds}.jsonl"
        raw_recs = parse_jsonl(p)
        recs, _ = memory_integrations.filter_e2e_noise_records(raw_recs)
        per_day_counts[ds] = len(recs)
        if recs:
            days_with_logs.append(ds)
            all_records.extend(recs)
    return all_records, days_with_logs, per_day_counts


def select_active_days(
    logs_dir: pathlib.Path,
    end_date: datetime.date,
    target_active_days: int,
    max_lookback_days: int = DEFAULT_MAX_LOOKBACK_DAYS,
    min_user_events: int = MIN_ACTIVE_DAY_USER_EVENTS,
) -> dict:
    """
    Walks backwards from `end_date` up to `max_lookback_days` calendar days to pick the
    most recent `target_active_days` active desktop days (days with >= `min_user_events`
    real user events, excluding no-log days and background-script-only days).
    """
    target = max(1, int(target_active_days))
    lookback = max(int(max_lookback_days), target)
    threshold = max(1, int(min_user_events))

    active_dates_rev = []
    active_records_by_date = {}
    scanned_meta = {}
    earliest_any_log_date = None

    for delta in range(lookback):
        ds = (end_date - datetime.timedelta(days=delta)).isoformat()
        recs = parse_jsonl(logs_dir / f"{ds}.jsonl")
        total_cnt = len(recs)
        user_cnt = count_real_user_events(recs)
        if total_cnt > 0:
            earliest_any_log_date = ds
        if user_cnt >= threshold:
            active_dates_rev.append(ds)
            active_records_by_date[ds] = recs
            scanned_meta[ds] = {"total": total_cnt, "user": user_cnt, "active": True, "skip_reason": None}
            if len(active_dates_rev) >= target:
                break
        else:
            if total_cnt == 0:
                reason = "no_log"
            elif user_cnt == 0:
                reason = "background_only"
            else:
                reason = "below_threshold"
            scanned_meta[ds] = {"total": total_cnt, "user": user_cnt, "active": False, "skip_reason": reason}

    active_dates = list(reversed(active_dates_rev))
    all_records = []
    for ds in active_dates:
        all_records.extend(active_records_by_date[ds])

    if active_dates:
        span_start = active_dates[0]
        if earliest_any_log_date and earliest_any_log_date < span_start and len(active_dates) < target:
            span_start = earliest_any_log_date
    elif earliest_any_log_date:
        fallback_start = (end_date - datetime.timedelta(days=target - 1)).isoformat()
        span_start = min(earliest_any_log_date, fallback_start)
    else:
        span_start = (end_date - datetime.timedelta(days=target - 1)).isoformat()

    span_start_date = datetime.date.fromisoformat(span_start)
    span_days = (end_date - span_start_date).days + 1
    span_dates = [(span_start_date + datetime.timedelta(days=i)).isoformat() for i in range(span_days)]

    skipped_inactive_dates = []
    skipped_reasons = {}
    per_day_event_counts = {}
    per_day_user_event_counts = {}
    for ds in span_dates:
        info = scanned_meta.get(ds) or {"total": 0, "user": 0, "active": False, "skip_reason": "no_log"}
        per_day_event_counts[ds] = info["total"]
        per_day_user_event_counts[ds] = info["user"]
        if not info["active"]:
            skipped_inactive_dates.append(ds)
            skipped_reasons[ds] = info["skip_reason"]

    return {
        "records": all_records,
        "target_active_days": target,
        "active_days_analyzed": len(active_dates),
        "active_dates": active_dates,
        "skipped_inactive_dates": skipped_inactive_dates,
        "skipped_reasons": skipped_reasons,
        "start_date": active_dates[0] if active_dates else span_dates[0],
        "end_date": active_dates[-1] if active_dates else end_date.isoformat(),
        "calendar_span_start": span_dates[0],
        "calendar_span_end": end_date.isoformat(),
        "lookback_calendar_days": len(scanned_meta),
        "per_day_event_counts": per_day_event_counts,
        "per_day_user_event_counts": per_day_user_event_counts,
    }


def summarize_base_features(records: list, window_days: int, active_days: int) -> dict:
    records, _ = memory_integrations.filter_e2e_noise_records(records)
    counts = collections.Counter()
    meeting_reasons = collections.Counter()
    posture_issues = collections.Counter()
    ax_trusted = None
    closing_focus_seconds = 0
    max_mid_cycle_focus_seconds = 0
    completed_full_focus_cycles = 0

    for r in records:
        ev = str(r.get("event") or "unknown")
        counts[ev] += 1
        payload = r.get("payload") if isinstance(r.get("payload"), dict) else {}

        if ev in ("app_started", "ax_trust_changed") and "ax_trusted" in payload:
            raw_ax = str(payload.get("ax_trusted")).lower()
            if raw_ax in ("true", "false"):
                ax_trusted = raw_ax == "true"

        if ev == "paused_meeting":
            meeting_reasons[str(payload.get("reason") or "unknown")] += 1

        if ev == "posture_alert":
            posture_issues[str(payload.get("issue") or "unknown")] += 1

        elapsed = _safe_int(payload.get("work_elapsed_s"), 0)
        if ev == "break_started" and elapsed >= FULL_FOCUS_THRESHOLD_SECONDS:
            completed_full_focus_cycles += 1

        if ev in CYCLE_CLOSING_EVENTS:
            closing_focus_seconds += max(0, elapsed)
            max_mid_cycle_focus_seconds = 0
        elif elapsed > max_mid_cycle_focus_seconds:
            max_mid_cycle_focus_seconds = elapsed

    effective_focus_minutes = round((closing_focus_seconds + max_mid_cycle_focus_seconds) / 60.0, 1)

    hotkey_total = (
        counts["focus_other_display"]
        + counts["window_snap"]
        + counts["layout_saved"]
        + counts["layout_restored"]
    )
    qs_opened = counts["quick_switch_opened"]
    qs_pick = counts["quick_switch_pick"]
    qs_cancelled = counts["quick_switch_cancelled"]
    qs_pick_rate = round(min(1.0, qs_pick / qs_opened), 4) if qs_opened > 0 else 0.0
    qs_cancel_rate = round(min(1.0, qs_cancelled / qs_opened), 4) if qs_opened > 0 else 0.0

    break_started = counts["break_started"]
    break_completed = counts["break_completed"]
    break_escape = counts["break_escape"]
    pre_break_warning = counts["pre_break_warning"]
    pre_break_snooze = counts["pre_break_snooze"]
    break_events_total = break_started + break_completed + break_escape + pre_break_snooze + pre_break_warning
    escape_rate = round(min(1.0, break_escape / break_started), 4) if break_started > 0 else 0.0
    completion_rate = round(min(1.0, break_completed / break_started), 4) if break_started > 0 else 0.0
    snooze_denom = max(pre_break_warning, break_started + pre_break_snooze)
    snooze_rate = round(min(1.0, pre_break_snooze / snooze_denom), 4) if snooze_denom > 0 else 0.0

    pet_events_total = (
        counts["app_started"]
        + counts["task_tag_changed"]
        + counts["paused_dnd"]
        + counts["paused_meeting"]
        + counts["paused_away"]
        + counts["resumed_working"]
        + counts["auto_reset_natural_break"]
    )

    posture_calibrated = counts["posture_calibrated"]
    posture_alerts = counts["posture_alert"]

    denom_days = max(1, active_days or window_days)

    return {
        "total_events": len(records),
        "window_days": window_days,
        "active_days": active_days,
        "ax_trusted": ax_trusted,
        "hotkey_window_mgmt": {
            "total_actions": hotkey_total,
            "daily_avg_actions": round(hotkey_total / denom_days, 2),
            "focus_other_display": counts["focus_other_display"],
            "focus_other_display_empty": counts["focus_other_display_empty"],
            "window_snap": counts["window_snap"],
            "layout_saved": counts["layout_saved"],
            "layout_restored": counts["layout_restored"],
            "hotkey_conflict": counts["hotkey_conflict"],
            "cross_screen_thrash_alert": counts["cross_screen_thrash_alert"],
            "ax_trusted": ax_trusted,
        },
        "quick_switcher": {
            "opened": qs_opened,
            "picked": qs_pick,
            "cancelled": qs_cancelled,
            "pick_rate": qs_pick_rate,
            "cancel_rate": qs_cancel_rate,
            "daily_avg_opened": round(qs_opened / denom_days, 2),
        },
        "pet_hud": {
            "total_events": pet_events_total,
            "app_started": counts["app_started"],
            "task_tag_changed": counts["task_tag_changed"],
            "paused_dnd": counts["paused_dnd"],
            "paused_meeting": counts["paused_meeting"],
            "paused_away": counts["paused_away"],
            "resumed_working": counts["resumed_working"],
            "auto_reset_natural_break": counts["auto_reset_natural_break"],
            "completed_full_focus_cycles": completed_full_focus_cycles,
            "effective_focus_minutes": effective_focus_minutes,
            "meeting_reasons": dict(meeting_reasons),
        },
        "forced_break": {
            "total_events": break_events_total,
            "pre_break_warning": pre_break_warning,
            "pre_break_snooze": pre_break_snooze,
            "break_started": break_started,
            "break_completed": break_completed,
            "break_escape": break_escape,
            "completed_full_focus_cycles": completed_full_focus_cycles,
            "escape_rate": escape_rate,
            "snooze_rate": snooze_rate,
            "completion_rate": completion_rate,
        },
        "posture_monitor": {
            "calibrated": posture_calibrated,
            "alerts": posture_alerts,
            "total_events": posture_calibrated + posture_alerts,
            "issues": dict(posture_issues),
        },
    }


def summarize_ai_features(
    records: list,
    ignore_backoff_threshold: int = DEFAULT_BACKOFF_IGNORE_THRESHOLD,
    override_backoff_threshold: int = DEFAULT_BACKOFF_OVERRIDE_THRESHOLD,
) -> dict:
    # Seed all 11 canonical features so zero-usage ones are always tracked explicitly.
    buckets = {}
    for fid, label, _ in AI_FEATURE_CATALOG:
        buckets[fid] = {
            "id": fid,
            "name": label,
            "exposed": 0,
            "acted": 0,
            "ignored": 0,
            "overridden": 0,
            "ignore_reasons": collections.Counter(),
            "consecutive_ignores": 0,
            "max_consecutive_ignores": 0,
            "consecutive_overrides": 0,
            "acted_latencies": [],
            "override_withins": [],
        }

    records, _ = memory_integrations.filter_e2e_noise_records(records)
    for r in records:
        ev = str(r.get("event") or "")
        if ev not in FEATURE_EVENT_KINDS:
            continue
        payload = r.get("payload") if isinstance(r.get("payload"), dict) else {}
        fid = str(payload.get("feature") or "").strip()
        if not fid:
            continue
        if fid not in buckets:
            buckets[fid] = {
                "id": fid,
                "name": AI_FEATURE_LABELS.get(fid, fid),
                "exposed": 0,
                "acted": 0,
                "ignored": 0,
                "overridden": 0,
                "ignore_reasons": collections.Counter(),
                "consecutive_ignores": 0,
                "max_consecutive_ignores": 0,
                "consecutive_overrides": 0,
                "acted_latencies": [],
                "override_withins": [],
            }
        b = buckets[fid]
        if ev == "feature_exposed":
            b["exposed"] += 1
        elif ev == "feature_acted":
            b["acted"] += 1
            b["consecutive_ignores"] = 0
            b["consecutive_overrides"] = 0
            if "latency_s" in payload:
                b["acted_latencies"].append(max(0.0, _safe_float(payload.get("latency_s"), 0.0)))
        elif ev == "feature_ignored":
            b["ignored"] += 1
            b["consecutive_ignores"] += 1
            b["max_consecutive_ignores"] = max(b["max_consecutive_ignores"], b["consecutive_ignores"])
            reason = str(payload.get("reason") or "timeout")
            b["ignore_reasons"][reason] += 1
        elif ev == "feature_overridden":
            b["overridden"] += 1
            b["consecutive_overrides"] += 1
            b["consecutive_ignores"] = 0
            if "within_s" in payload:
                b["override_withins"].append(max(0.0, _safe_float(payload.get("within_s"), 0.0)))

    summaries = {}
    for fid, b in buckets.items():
        exposed = b["exposed"]
        acted = b["acted"]
        ignored = b["ignored"]
        overridden = b["overridden"]
        outcomes = acted + ignored + overridden
        denom = exposed if exposed > 0 else outcomes

        adoption_rate = round(min(1.0, acted / denom), 4) if denom > 0 else 0.0
        ignore_rate = round(min(1.0, ignored / denom), 4) if denom > 0 else 0.0
        override_rate = round(min(1.0, overridden / denom), 4) if denom > 0 else 0.0

        avg_latency = round(sum(b["acted_latencies"]) / len(b["acted_latencies"]), 2) if b["acted_latencies"] else None
        avg_override = round(sum(b["override_withins"]) / len(b["override_withins"]), 2) if b["override_withins"] else None

        ignore_backoff = b["consecutive_ignores"] >= ignore_backoff_threshold
        override_backoff = b["consecutive_overrides"] >= override_backoff_threshold
        backoff_reason = None
        if ignore_backoff:
            backoff_reason = "consecutive_ignores"
        elif override_backoff:
            backoff_reason = "consecutive_overrides"

        summaries[fid] = {
            "id": fid,
            "name": b["name"],
            "exposed": exposed,
            "acted": acted,
            "ignored": ignored,
            "overridden": overridden,
            "total_interactions": exposed + outcomes,
            "adoption_rate": adoption_rate,
            "ignore_rate": ignore_rate,
            "override_rate": override_rate,
            "ignore_reasons": dict(b["ignore_reasons"]),
            "avg_acted_latency_s": avg_latency,
            "avg_override_within_s": avg_override,
            "consecutive_ignores": b["consecutive_ignores"],
            "max_consecutive_ignores": b["max_consecutive_ignores"],
            "consecutive_overrides": b["consecutive_overrides"],
            "auto_backoff_triggered": ignore_backoff or override_backoff,
            "backoff_reason": backoff_reason,
            "acceptance_goal": AI_FEATURE_GOALS.get(fid, ""),
        }
    return summaries


def _pct(rate: float) -> str:
    return f"{rate * 100:.1f}%"


_SECRET_LABEL_RE = re.compile(
    r"(sk-[A-Za-z0-9_\-]{8,}|ghp_[A-Za-z0-9]{10,}|Bearer\s+\S+|https?://\S+|\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b)",
    re.IGNORECASE,
)


def _sanitize_short_label(text: str, max_len: int = 24) -> str:
    cleaned = " ".join(str(text or "").replace("\r", " ").replace("\n", " ").split())
    if not cleaned:
        return ""
    cleaned = _SECRET_LABEL_RE.sub("", cleaned).strip(" -|/:;,")
    if len(cleaned) > max_len:
        cleaned = cleaned[:max_len].strip()
    return cleaned


def _split_csv(raw: str) -> list:
    if not raw:
        return []
    return [part.strip() for part in str(raw).split(",") if part.strip()]


def _extract_hour(payload: dict, ts_str: str) -> str:
    raw_hour = payload.get("hour")
    if raw_hour is not None and str(raw_hour).strip() != "":
        try:
            h = int(str(raw_hour).strip()) % 24
            return str(h)
        except ValueError:
            pass
    if ts_str:
        try:
            dt = datetime.datetime.fromisoformat(str(ts_str).replace("Z", "+00:00"))
            return str(dt.hour)
        except ValueError:
            pass
    return ""


def summarize_cycle_intention(records: list) -> dict:
    shown = 0
    selected = 0
    rejected = 0
    skipped = 0
    auto_continued = 0
    morning_planner_confirmed = 0
    triage_actions = collections.Counter()
    rules_saved = 0
    drift_count = 0
    drift_total_seconds = 0
    custom_goal_rejections = 0
    alignment_counts = collections.Counter()
    item_selected = collections.Counter()
    item_rejected = collections.Counter()
    item_labels = {}

    for r in records:
        ev = str(r.get("event") or "")
        payload = r.get("payload") if isinstance(r.get("payload"), dict) else {}
        if ev == "cycle_intention_shown":
            shown += 1
            c_ids = _split_csv(payload.get("candidate_ids", ""))
            c_labels = _split_csv(payload.get("candidate_labels", ""))
            for cid, lbl in zip(c_ids, c_labels):
                safe = _sanitize_short_label(lbl)
                if safe and cid not in item_labels:
                    item_labels[cid] = safe
        elif ev == "cycle_intention_selected":
            selected += 1
            s_ids = _split_csv(payload.get("selected_ids", ""))
            s_labels = _split_csv(payload.get("selected_labels", ""))
            for idx, cid in enumerate(s_ids):
                item_selected[cid] += 1
                if idx < len(s_labels):
                    safe = _sanitize_short_label(s_labels[idx])
                    if safe:
                        item_labels[cid] = safe
        elif ev == "cycle_intention_rejected":
            rejected += 1
            if str(payload.get("has_custom_goal", "")).lower() == "true":
                custom_goal_rejections += 1
            r_ids = _split_csv(payload.get("shown_ids", ""))
            r_labels = _split_csv(payload.get("shown_labels", ""))
            for idx, cid in enumerate(r_ids):
                item_rejected[cid] += 1
                if idx < len(r_labels):
                    safe = _sanitize_short_label(r_labels[idx])
                    if safe and cid not in item_labels:
                        item_labels[cid] = safe
        elif ev == "cycle_intention_skipped":
            skipped += 1
        elif ev == "cycle_intention_auto_continued":
            auto_continued += 1
        elif ev == "morning_planner_confirmed":
            morning_planner_confirmed += 1
        elif ev == "task_triage_action":
            act = str(payload.get("action") or "unknown").strip().lower()
            triage_actions[act] += 1
        elif ev == "task_rule_saved":
            rules_saved += 1
        elif ev == "cycle_intention_drift":
            drift_count += 1
            drift_total_seconds += max(0, _safe_int(payload.get("drift_seconds"), 0))
        elif ev == "cycle_intention_outcome":
            align = str(payload.get("alignment") or "unplanned").strip().lower()
            if align not in ("aligned", "partial", "deviated", "unplanned"):
                align = "unplanned"
            alignment_counts[align] += 1

    decisions_total = selected + rejected + skipped
    denom = shown if shown > 0 else decisions_total
    adoption_rate = round(min(1.0, selected / denom), 4) if denom > 0 else 0.0
    rejection_rate = round(min(1.0, rejected / denom), 4) if denom > 0 else 0.0
    skip_rate = round(min(1.0, skipped / denom), 4) if denom > 0 else 0.0

    aligned = alignment_counts["aligned"]
    partial = alignment_counts["partial"]
    deviated = alignment_counts["deviated"]
    unplanned = alignment_counts["unplanned"]
    planned_outcomes = aligned + partial + deviated
    outcomes_total = planned_outcomes + unplanned
    alignment_rate = round(min(1.0, (aligned + 0.5 * partial) / planned_outcomes), 4) if planned_outcomes > 0 else 0.0

    top_adopted = [
        {"id": cid, "label": item_labels.get(cid, cid), "selected": count}
        for cid, count in item_selected.most_common(5)
    ]
    top_rejected = [
        {"id": cid, "label": item_labels.get(cid, cid), "rejected": count}
        for cid, count in item_rejected.most_common(5)
    ]

    return {
        "shown": shown,
        "selected": selected,
        "rejected": rejected,
        "skipped": skipped,
        "auto_continued": auto_continued,
        "morning_planner_confirmed": morning_planner_confirmed,
        "triage_actions": dict(triage_actions),
        "rules_saved": rules_saved,
        "custom_goal_rejections": custom_goal_rejections,
        "adoption_rate": adoption_rate,
        "rejection_rate": rejection_rate,
        "skip_rate": skip_rate,
        "drift_count": drift_count,
        "drift_total_seconds": drift_total_seconds,
        "outcomes_total": outcomes_total,
        "planned_outcomes": planned_outcomes,
        "aligned_outcomes": aligned,
        "partial_outcomes": partial,
        "deviated_outcomes": deviated,
        "unplanned_outcomes": unplanned,
        "alignment_rate": alignment_rate,
        "top_adopted_items": top_adopted,
        "top_rejected_items": top_rejected,
    }


def build_cycle_intention_insights(recent_ci: dict, baseline_ci: dict) -> list:
    insights = []
    if recent_ci["shown"] == 0 and baseline_ci["shown"] == 0 and recent_ci["drift_count"] == 0:
        insights.append("当前统计窗口内尚无开局焦点推荐样本；开启「开局焦点推荐」后将自动采集采纳率、负反馈率与对齐度。")
        return insights

    src = recent_ci if recent_ci["shown"] >= 3 else baseline_ci
    src_label = "近窗口" if recent_ci["shown"] >= 3 else "基线窗口"

    if src["shown"] >= 3:
        if src["rejection_rate"] >= 0.35:
            top_rej = "、".join(x["label"] for x in src["top_rejected_items"][:3]) or "部分历史候选"
            insights.append(
                f"{src_label}「都不准」负反馈率偏高（{_pct(src['rejection_rate'])}，{src['rejected']}/{src['shown']}），"
                f"高频被拒项为 {top_rej}，建议运行权重校准对高频被拒任务降权并清理过期 Memory Hub 活跃任务。"
            )
        elif src["adoption_rate"] >= 0.55 and src["rejection_rate"] < 0.20:
            insights.append(
                f"{src_label}推荐命中率健康：采纳率 {_pct(src['adoption_rate'])}、「都不准」率仅 {_pct(src['rejection_rate'])}，当前推荐特征权重有效。"
            )
        else:
            insights.append(
                f"{src_label}推荐采纳率 {_pct(src['adoption_rate'])}、跳过率 {_pct(src['skip_rate'])}、「都不准」率 {_pct(src['rejection_rate'])}，可继续积累反馈样本并通过权重校准微调。"
            )

    if src["planned_outcomes"] >= 2:
        if src["alignment_rate"] >= 0.70:
            insights.append(
                f"计划 vs 实际对齐度良好（{_pct(src['alignment_rate'])}，对齐 {src['aligned_outcomes']}/{src['planned_outcomes']} 轮），开局锁定焦点有助于稳住单轮目标。"
            )
        else:
            insights.append(
                f"计划 vs 实际对齐度偏低（{_pct(src['alignment_rate'])}，偏离 {src['deviated_outcomes']}/{src['planned_outcomes']} 轮），建议检查中途打断源或拆小单轮焦点粒度。"
            )

    if recent_ci["drift_count"] >= 3:
        insights.append(
            f"近窗口累计触发 {recent_ci['drift_count']} 次偏离微提示（约 {round(recent_ci['drift_total_seconds'] / 60.0, 1)} 分钟），桌宠轻提示正在捕捉离题漂移。"
        )
    return insights


def calibrate_intention_feedback(
    logs_dir: pathlib.Path,
    end_date: datetime.date,
    days: int = 14,
    feedback_file: pathlib.Path = INTENTION_FEEDBACK_FILE,
    dry_run: bool = False,
) -> dict:
    """Rebuilds and calibrates ~/.freewindow/intention-feedback.json from historical JSONL telemetry.
    Only stores aggregated counts, task IDs, sanitized short labels, hourly affinities and calibrated weights.
    """
    window_dates = date_window(end_date, max(1, days))
    total_shown = 0
    total_selected = 0
    total_rejected = 0
    total_skipped = 0

    items = {}
    weighted_sel = collections.defaultdict(float)
    weighted_rej = collections.defaultdict(float)
    weighted_skip = collections.defaultdict(float)

    def _ensure_item(cid: str, label: str = "") -> dict:
        entry = items.get(cid)
        safe_label = _sanitize_short_label(label)
        if entry is None:
            entry = {
                "id": cid,
                "label": safe_label or _sanitize_short_label(cid),
                "shown_count": 0,
                "selected_count": 0,
                "rejected_count": 0,
                "skipped_count": 0,
                "hourly_selected": {},
                "hourly_rejected": {},
                "calibrated_weight": 0.0,
                "last_selected_at": None,
                "last_rejected_at": None,
            }
            items[cid] = entry
        elif safe_label:
            entry["label"] = safe_label
        return entry

    for day_str in window_dates:
        log_path = logs_dir / f"{day_str}.jsonl"
        if not log_path.exists():
            continue
        day_date = datetime.date.fromisoformat(day_str)
        age_days = max(0, (end_date - day_date).days)
        decay = 0.5 ** (age_days / 7.0)

        for r in parse_jsonl(log_path):
            ev = str(r.get("event") or "")
            if not ev.startswith("cycle_intention_"):
                continue
            payload = r.get("payload") if isinstance(r.get("payload"), dict) else {}
            ts_str = str(r.get("ts") or "")
            hour_key = _extract_hour(payload, ts_str)

            if ev == "cycle_intention_shown":
                total_shown += 1
                c_ids = _split_csv(payload.get("candidate_ids", ""))
                c_labels = _split_csv(payload.get("candidate_labels", ""))
                for idx, cid in enumerate(c_ids):
                    lbl = c_labels[idx] if idx < len(c_labels) else ""
                    entry = _ensure_item(cid, lbl)
                    entry["shown_count"] += 1
            elif ev == "cycle_intention_selected":
                total_selected += 1
                s_ids = _split_csv(payload.get("selected_ids", ""))
                s_labels = _split_csv(payload.get("selected_labels", ""))
                for idx, cid in enumerate(s_ids):
                    lbl = s_labels[idx] if idx < len(s_labels) else ""
                    entry = _ensure_item(cid, lbl)
                    entry["selected_count"] += 1
                    weighted_sel[cid] += decay
                    if hour_key:
                        entry["hourly_selected"][hour_key] = entry["hourly_selected"].get(hour_key, 0) + 1
                    if ts_str:
                        entry["last_selected_at"] = ts_str
            elif ev == "cycle_intention_rejected":
                total_rejected += 1
                r_ids = _split_csv(payload.get("shown_ids", ""))
                r_labels = _split_csv(payload.get("shown_labels", ""))
                for idx, cid in enumerate(r_ids):
                    lbl = r_labels[idx] if idx < len(r_labels) else ""
                    entry = _ensure_item(cid, lbl)
                    entry["rejected_count"] += 1
                    weighted_rej[cid] += decay
                    if hour_key:
                        entry["hourly_rejected"][hour_key] = entry["hourly_rejected"].get(hour_key, 0) + 1
                    if ts_str:
                        entry["last_rejected_at"] = ts_str
                custom_lbl = _sanitize_short_label(payload.get("custom_label", ""))
                if custom_lbl and custom_lbl != "常规专注":
                    custom_id = f"tag:{custom_lbl}"
                    entry = _ensure_item(custom_id, custom_lbl)
                    entry["selected_count"] += 1
                    weighted_sel[custom_id] += decay * 0.8
                    if hour_key:
                        entry["hourly_selected"][hour_key] = entry["hourly_selected"].get(hour_key, 0) + 1
                    if ts_str:
                        entry["last_selected_at"] = ts_str
            elif ev == "cycle_intention_skipped":
                total_skipped += 1
                k_ids = _split_csv(payload.get("shown_ids", ""))
                for cid in k_ids:
                    entry = _ensure_item(cid, "")
                    entry["skipped_count"] += 1
                    weighted_skip[cid] += decay

    for cid, entry in items.items():
        w_sel = weighted_sel[cid]
        w_rej = weighted_rej[cid]
        w_skip = weighted_skip[cid]
        raw_weight = (w_sel * 2.5 - w_rej * 5.0 - w_skip * 0.4) / (1.0 + 0.15 * (w_sel + w_rej))
        entry["calibrated_weight"] = round(max(-18.0, min(14.0, raw_weight)), 2)

    profile = {
        "schema_version": 1,
        "updated_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
        "total_shown": total_shown,
        "total_selected": total_selected,
        "total_rejected": total_rejected,
        "total_skipped": total_skipped,
        "items": items,
    }

    written = False
    if not dry_run and (total_shown > 0 or total_selected > 0 or total_rejected > 0 or total_skipped > 0):
        secure_write(feedback_file, json.dumps(profile, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
        written = True

    return {
        "written": written,
        "feedback_file": str(feedback_file),
        "window_days": len(window_dates),
        "items_calibrated": len(items),
        "profile": profile,
    }


def evaluate_base_verdicts(
    recent_base: dict,
    baseline_base: dict,
    target_recent_days: int = None,
    target_baseline_days: int = None,
) -> list:
    verdicts = []
    req_recent = target_recent_days if target_recent_days is not None else recent_base["window_days"]
    req_baseline = target_baseline_days if target_baseline_days is not None else baseline_base["window_days"]
    recent_active = recent_base["active_days"]
    baseline_active = baseline_base["active_days"]
    insufficient_recent = recent_active < req_recent
    insufficient_baseline = baseline_active < req_baseline

    # 1. Hotkey & Window Management
    rh = recent_base["hotkey_window_mgmt"]
    bh = baseline_base["hotkey_window_mgmt"]
    if bh["total_actions"] == 0 and rh["total_actions"] == 0:
        if insufficient_recent or insufficient_baseline:
            v = VERDICT_INSUFFICIENT_SAMPLE
            ev = f"有效活跃天不足（近 {recent_active}/{req_recent}、基线 {baseline_active}/{req_baseline} 活跃天），窗口操作暂为 0 次（ax_trusted={rh['ax_trusted']}）"
            rec = "等待累积完整活跃天样本后再评估；同时确认辅助功能权限与热键注册正常。"
        else:
            v = VERDICT_DEPRECATE
            ev = f"近 {recent_active} 个活跃天与 {baseline_active} 个基线活跃天均为 0 次切屏/排布（ax_trusted={rh['ax_trusted']}）"
            rec = "先排查辅助功能权限与热键注册；若确认长期不需要窗口快捷键则精简下线。"
        zero, low = True, False
    elif rh["ax_trusted"] is False or rh["hotkey_conflict"] > 0:
        v = VERDICT_TUNE
        ev = f"近 {recent_active} 个活跃天操作 {rh['total_actions']} 次，但存在 ax_trusted={rh['ax_trusted']} 或热键冲突 {rh['hotkey_conflict']} 次"
        rec = "优先解决辅助功能权限与热键冲突，避免切窗失灵。"
        zero, low = rh["total_actions"] == 0, True
    elif rh["total_actions"] == 0 and bh["total_actions"] > 0:
        v = VERDICT_TUNE
        ev = f"近 {recent_active} 个活跃天 0 次操作（基线 {baseline_active} 活跃天 {bh['total_actions']} 次）"
        rec = "核查近期为何未触发切窗快捷键（是否改用鼠标或热键记忆成本高）。"
        zero, low = True, False
    elif rh["total_actions"] >= 3:
        v = VERDICT_KEEP
        ev = (
            f"近 {recent_active} 个活跃天 {rh['total_actions']} 次（snap {rh['window_snap']} / 跨屏 {rh['focus_other_display']} / "
            f"布局存恢 {rh['layout_saved']}+{rh['layout_restored']}，活跃日均 {rh['daily_avg_actions']} 次；基线 {baseline_active} 活跃天 {bh['total_actions']} 次）"
        )
        rec = "高频刚需核心能力，继续保持低延迟与双屏稳定性。"
        zero, low = False, False
    else:
        v = VERDICT_TUNE
        ev = f"近 {recent_active} 个活跃天仅 {rh['total_actions']} 次操作（基线 {bh['total_actions']} 次）"
        rec = "使用频次偏低，评估高频场景是否缺少顺手快捷键或自动归位建议。"
        zero, low = False, True
    verdicts.append({
        "id": "hotkey_window_mgmt",
        "name": "热键切屏与窗口排布",
        "category": "base",
        "verdict": v,
        "evidence": ev,
        "recommendation": rec,
        "is_zero_usage": zero,
        "is_low_efficiency": low,
    })

    # 2. QuickSwitcher
    rq = recent_base["quick_switcher"]
    bq = baseline_base["quick_switcher"]
    if bq["opened"] == 0 and rq["opened"] == 0:
        if insufficient_recent or insufficient_baseline:
            v = VERDICT_INSUFFICIENT_SAMPLE
            ev = f"有效活跃天不足（近 {recent_active}/{req_recent}、基线 {baseline_active}/{req_baseline} 活跃天），QuickSwitcher 暂为 0 次打开"
            rec = "累积完整活跃天样本后再评估入口留存。"
        else:
            v = VERDICT_DEPRECATE
            ev = f"近 {recent_active} 个活跃天与 {baseline_active} 个基线活跃天均打开 0 次"
            rec = "长期零使用，若无自然语言排布等新价值则建议精简入口。"
        zero, low = True, False
    elif rq["opened"] > 0 and rq["picked"] == 0:
        v = VERDICT_TUNE
        ev = f"近 {recent_active} 个活跃天打开 {rq['opened']} 次、选中 0 次、取消 {rq['cancelled']} 次（取消率 {_pct(rq['cancel_rate'])}）"
        rec = "打开频次存在但 0 转化，急需排查候选排序、模糊匹配、E2E 烟测日志占比或误触热键问题。"
        zero, low = False, True
    elif rq["opened"] >= 5 and rq["pick_rate"] < 0.15:
        v = VERDICT_INSUFFICIENT_SAMPLE if insufficient_recent else VERDICT_DEPRECATE
        ev = f"近 {recent_active} 个活跃天打开 {rq['opened']} 次仅选中 {rq['picked']} 次（采纳率 {_pct(rq['pick_rate'])}，取消率 {_pct(rq['cancel_rate'])}）"
        rec = (
            "活跃天数未满统计窗口，继续观察真实工作天转化后再决定去留。"
            if insufficient_recent
            else "极低转化且高取消摩擦，建议彻底重做或下线独立面板。"
        )
        zero, low = False, True
    elif rq["opened"] > 0 and rq["pick_rate"] >= 0.40:
        v = VERDICT_KEEP
        ev = f"近 {recent_active} 个活跃天打开 {rq['opened']} 次、选中 {rq['picked']} 次（采纳率 {_pct(rq['pick_rate'])}；基线选中率 {_pct(bq['pick_rate'])}）"
        rec = "切换转化良好，可在此入口自然承载自然语言双屏排布。"
        zero, low = False, False
    else:
        v = VERDICT_TUNE
        ev = f"近 {recent_active} 个活跃天打开 {rq['opened']} 次、选中 {rq['picked']} 次（基线打开 {bq['opened']} 次、选中 {bq['picked']} 次）"
        rec = "优化默认高亮项与输入检索体验，提升一次命中率。"
        zero, low = rq["opened"] == 0, rq["opened"] > 0
    verdicts.append({
        "id": "quick_switcher",
        "name": "QuickSwitcher 快速切窗",
        "category": "base",
        "verdict": v,
        "evidence": ev,
        "recommendation": rec,
        "is_zero_usage": zero,
        "is_low_efficiency": low,
    })

    # 3. PetHUD & Auto Focus
    rp = recent_base["pet_hud"]
    bp = baseline_base["pet_hud"]
    if bp["total_events"] == 0 and rp["total_events"] == 0:
        if insufficient_recent or insufficient_baseline:
            v = VERDICT_INSUFFICIENT_SAMPLE
            ev = f"有效活跃天不足（近 {recent_active}/{req_recent}、基线 {baseline_active}/{req_baseline} 活跃天），暂无桌宠/自动计时事件"
            rec = "等待真实工作天日志累积后再评估。"
        else:
            v = VERDICT_DEPRECATE
            ev = f"近 {baseline_active} 个基线活跃天无桌宠/自动计时事件"
            rec = "检查开机自启与桌宠可见性；若长期不启用则精简。"
        zero, low = True, False
    elif rp["paused_meeting"] >= 15 and rp["effective_focus_minutes"] < 30.0:
        v = VERDICT_TUNE
        ev = (
            f"近 {recent_active} 个活跃天有效专注仅 {rp['effective_focus_minutes']}m、"
            f"完整 45m 周期 {rp['completed_full_focus_cycles']} 次，但 paused_meeting 达 {rp['paused_meeting']} 次"
            f"（来源：{json.dumps(rp['meeting_reasons'], ensure_ascii=False)}）"
        )
        rec = "开会/占麦暂停频次异常偏高，直接打断计时并闪隐桌宠；需尽快接入意图级忙碌判断并核查 60s 占麦防抖生效情况。"
        zero, low = False, True
    elif rp["total_events"] > 0:
        v = VERDICT_KEEP
        ev = (
            f"近 {recent_active} 个活跃天状态事件 {rp['total_events']} 条，有效专注 {rp['effective_focus_minutes']}m，"
            f"完整 45m 周期 {rp['completed_full_focus_cycles']} 次，开会暂停 {rp['paused_meeting']} 次 / 离席 {rp['paused_away']} 次"
        )
        rec = "桌宠与自动计时持续工作，继续跟踪 45m 完整专注周期产出。"
        zero, low = False, False
    else:
        v = VERDICT_TUNE
        ev = f"近 {recent_active} 个活跃天无活动事件（基线 {bp['total_events']} 条）"
        rec = "确认常驻实例运行状态。"
        zero, low = True, False
    verdicts.append({
        "id": "pet_hud",
        "name": "桌宠与自动专注计时",
        "category": "base",
        "verdict": v,
        "evidence": ev,
        "recommendation": rec,
        "is_zero_usage": zero,
        "is_low_efficiency": low,
    })

    # 4. Forced Break / Escape / Snooze
    rb = recent_base["forced_break"]
    bb = baseline_base["forced_break"]
    if bb["total_events"] == 0 and rb["total_events"] == 0:
        if rp["total_events"] == 0 and bp["total_events"] == 0:
            if insufficient_recent or insufficient_baseline:
                v = VERDICT_INSUFFICIENT_SAMPLE
                rec = "活跃天样本尚未补齐，等待真实工作天日志后再评估休息模块。"
            else:
                v = VERDICT_DEPRECATE
                rec = "连续完整基线活跃天零运行与零休息触发，若无实际使用建议下线。"
        else:
            v = VERDICT_TUNE
            rec = "应用在运行但连续未触达 45m 休息（有效专注被暂停/重置打断），需核查专注中断根因并引入自然断点宽限。"
        ev = f"近 {recent_active} 个活跃天与基线 {baseline_active} 个活跃天休息事件均为 0 次"
        zero, low = True, False
    elif rb["break_started"] > 0 and (rb["escape_rate"] >= 0.50 or rb["snooze_rate"] >= 0.60):
        v = VERDICT_TUNE
        ev = (
            f"近 {recent_active} 个活跃天开始休息 {rb['break_started']} 次，逃出 {rb['break_escape']} 次（逃出率 {_pct(rb['escape_rate'])}），"
            f"推迟 {rb['pre_break_snooze']} 次（推迟率 {_pct(rb['snooze_rate'])}）"
        )
        rec = "固定 45m 强切休息存在明显打断摩擦，重点通过自然断点宽限（+10m 软窗）降低逃出与推迟率。"
        zero, low = False, True
    elif rb["total_events"] > 0:
        v = VERDICT_KEEP
        ev = (
            f"近 {recent_active} 个活跃天开始休息 {rb['break_started']} 次、完成 {rb['break_completed']} 次（完成率 {_pct(rb['completion_rate'])}），"
            f"逃出率 {_pct(rb['escape_rate'])}，推迟率 {_pct(rb['snooze_rate'])}"
        )
        rec = "休息执行节奏健康，保持零死锁逃出底线。"
        zero, low = False, False
    else:
        v = VERDICT_TUNE
        ev = f"近 {recent_active} 个活跃天 0 次休息事件（基线 {bb['total_events']} 次）"
        rec = "近期未触达完整专注周期，观察是否有高频会议或离席打断。"
        zero, low = True, False
    verdicts.append({
        "id": "forced_break",
        "name": "强制休息 / 逃出 / 推迟",
        "category": "base",
        "verdict": v,
        "evidence": ev,
        "recommendation": rec,
        "is_zero_usage": zero,
        "is_low_efficiency": low,
    })

    # 5. Posture Monitor
    rpos = recent_base["posture_monitor"]
    bpos = baseline_base["posture_monitor"]
    if bpos["total_events"] == 0 and rpos["total_events"] == 0:
        v = VERDICT_INSUFFICIENT_SAMPLE if (insufficient_recent or insufficient_baseline) else VERDICT_TUNE
        ev = f"近 {baseline_active} 个活跃天坐姿校准 0 次、提醒 0 次"
        rec = "确认用户是否开启插电 20s 摄像头检测及完成标准坐姿校准；待活跃样本充足后再评估是否降级为纯可选模块。"
        zero, low = True, False
    elif rpos["alerts"] >= 8:
        v = VERDICT_TUNE
        ev = f"近 {recent_active} 个活跃天触发坐姿提醒 {rpos['alerts']} 次（类型：{json.dumps(rpos['issues'], ensure_ascii=False)}），校准 {rpos['calibrated']} 次"
        rec = "提醒频次偏高，建议重新校准基线或检查显示器高度与抖动防抖阈值。"
        zero, low = False, True
    else:
        v = VERDICT_KEEP
        ev = f"近 {recent_active} 个活跃天校准 {rpos['calibrated']} 次、提醒 {rpos['alerts']} 次（类型：{json.dumps(rpos['issues'], ensure_ascii=False)}；基线提醒 {bpos['alerts']} 次）"
        rec = "间歇检测与提醒克制有效，保持插电 20s 与开麦 0 秒释放红线。"
        zero, low = False, False
    verdicts.append({
        "id": "posture_monitor",
        "name": "坐姿与距离提醒",
        "category": "base",
        "verdict": v,
        "evidence": ev,
        "recommendation": rec,
        "is_zero_usage": zero,
        "is_low_efficiency": low,
    })

    return verdicts


def _check_ai_feature_precondition(fid: str, recent_base: dict, baseline_base: dict) -> tuple:
    """
    Returns (precondition_met: bool, detail_if_unmet: str).
    Checks whether prerequisite user/runtime events occurred in the analyzed active window
    so features without any trigger opportunity are never falsely marked for deprecation.
    """
    if not recent_base and not baseline_base:
        return True, ""

    src = baseline_base or recent_base
    rb = (recent_base or {}).get("forced_break") or {}
    bb = src.get("forced_break") or {}
    rp = (recent_base or {}).get("pet_hud") or {}
    bp = src.get("pet_hud") or {}
    rq = (recent_base or {}).get("quick_switcher") or {}
    bq = src.get("quick_switcher") or {}
    rh = (recent_base or {}).get("hotkey_window_mgmt") or {}
    bh = src.get("hotkey_window_mgmt") or {}

    break_started = max(rb.get("break_started", 0), bb.get("break_started", 0))
    break_completed = max(rb.get("break_completed", 0), bb.get("break_completed", 0))
    pre_break_warning = max(rb.get("pre_break_warning", 0), bb.get("pre_break_warning", 0))
    paused_meeting = max(rp.get("paused_meeting", 0), bp.get("paused_meeting", 0))
    qs_opened = max(rq.get("opened", 0), bq.get("opened", 0))
    hotkey_actions = max(rh.get("total_actions", 0), bh.get("total_actions", 0))
    effective_focus_min = max(rp.get("effective_focus_minutes", 0.0), bp.get("effective_focus_minutes", 0.0))
    natural_resets = max(rp.get("auto_reset_natural_break", 0), bp.get("auto_reset_natural_break", 0))
    pet_events = max(rp.get("total_events", 0), bp.get("total_events", 0))

    if fid == "flow_natural_break":
        if break_started == 0 and pre_break_warning == 0:
            return False, "前置触发事件未发生（break_started=0, pre_break_warning=0）"
    elif fid == "break_context_handoff":
        if break_started == 0 or break_completed == 0:
            return False, f"前置触发事件未发生（break_started={break_started}, break_completed={break_completed}）"
    elif fid in ("post_meeting_capture", "busy_intent_classifier"):
        if paused_meeting == 0:
            return False, "前置触发事件未发生（paused_meeting=0）"
    elif fid == "workspace_nl_layout":
        if qs_opened == 0:
            return False, "前置触发事件未发生（quick_switch_opened=0）"
    elif fid == "workspace_scene_nudge":
        if hotkey_actions == 0:
            return False, "前置触发事件未发生（窗口排布/切屏动作=0）"
    elif fid == "auto_task_tagger":
        if effective_focus_min < 10.0 and break_started == 0 and natural_resets == 0:
            return False, f"前置触发事件未发生（有效专注 {effective_focus_min}m < 10m 且 break_started=0）"
    elif fid == "flow_drift_nudge":
        if effective_focus_min < 10.0:
            return False, f"前置触发事件未发生（有效专注 {effective_focus_min}m < 10m）"
    elif fid == "morning_rhythm_tip":
        if pet_events == 0:
            return False, "前置触发事件未发生（无活跃开工事件）"

    return True, ""


def evaluate_ai_verdicts(
    recent_ai: dict,
    baseline_ai: dict,
    recent_days: int,
    baseline_days: int,
    recent_base: dict = None,
    baseline_base: dict = None,
    recent_active_days: int = None,
    baseline_active_days: int = None,
) -> list:
    verdicts = []
    r_active = recent_active_days if recent_active_days is not None else recent_days
    b_active = baseline_active_days if baseline_active_days is not None else baseline_days
    insufficient_recent_days = r_active < recent_days
    insufficient_baseline_days = b_active < baseline_days

    # Preserve canonical order first, then any extra discovered IDs
    ordered_ids = [fid for fid, _, _ in AI_FEATURE_CATALOG]
    for fid in sorted(set(recent_ai.keys()) | set(baseline_ai.keys())):
        if fid not in ordered_ids:
            ordered_ids.append(fid)

    for fid in ordered_ids:
        r = recent_ai[fid]
        b = baseline_ai[fid]
        r_exp = r["exposed"]
        b_exp = b["exposed"]
        r_total = r["total_interactions"]
        b_total = b["total_interactions"]

        # Choose primary sample for rate evaluation: prefer recent when >=3 exposures, else fall back to baseline
        eval_src = r if r_exp >= 3 else (b if b_exp >= 3 else r)
        eval_label = f"近{r_active}活跃天" if eval_src is r else f"基线{b_active}活跃天"
        precond_met, precond_reason = _check_ai_feature_precondition(fid, recent_base, baseline_base)

        if r_total == 0 and b_total == 0:
            reasons = []
            if insufficient_recent_days:
                reasons.append(f"近窗活跃天不足({r_active}/{recent_days})")
            if insufficient_baseline_days:
                reasons.append(f"基线活跃天不足({b_active}/{baseline_days})")
            if not precond_met and precond_reason:
                reasons.append(precond_reason)

            if reasons:
                v = VERDICT_INSUFFICIENT_SAMPLE
                ev = f"零曝光/零交互（0/0），但{'；'.join(reasons)}"
                rec = "当前有效活跃样本或前置触发机会尚未满足，继续观察并在真实工作天累积样本后再评估去留。"
                zero, low = True, False
            else:
                v = VERDICT_DEPRECATE
                ev = f"近 {r_active} 个活跃天与基线 {b_active} 个活跃天均零曝光/零交互（0/0，前置条件已发生）"
                rec = "已满足完整活跃天样本与前置触发条件但持续零触发，建议下线或合并入口；若尚未接线请补齐埋点。"
                zero, low = True, False
        elif r_total == 0 and b_total > 0:
            if insufficient_recent_days or not precond_met:
                v = VERDICT_INSUFFICIENT_SAMPLE
                detail = precond_reason if (not precond_met and precond_reason) else f"近窗活跃天不足({r_active}/{recent_days})"
                ev = f"近窗零触发（{detail}），基线 {b_active} 活跃天曝光 {b_exp} 次（采纳率 {_pct(b['adoption_rate'])}）"
                rec = "近期缺乏足够活跃样本或前置触发机会，继续观察。"
            else:
                v = VERDICT_TUNE
                ev = f"近 {r_active} 个活跃天零触发，但基线 {b_active} 活跃天曝光 {b_exp} 次（采纳率 {_pct(b['adoption_rate'])}，忽略率 {_pct(b['ignore_rate'])}）"
                rec = "检查是否因触发条件过严或自动退避静默导致近期失活。"
            zero, low = True, False
        elif r["auto_backoff_triggered"]:
            if eval_src["adoption_rate"] < 0.20 or eval_src["override_rate"] >= 0.40:
                if insufficient_recent_days:
                    v = VERDICT_INSUFFICIENT_SAMPLE
                    rec = f"已触发自动退避（{r['backoff_reason']}），但活跃天数未满 {recent_days} 天（{r_active}/{recent_days}），暂继续观察并收紧触发条件。"
                else:
                    v = VERDICT_DEPRECATE
                    rec = f"已触发自动退避（{r['backoff_reason']}），且采纳率仅 {_pct(eval_src['adoption_rate'])} / 覆写率 {_pct(eval_src['override_rate'])}，建议下线或彻底重写触发逻辑。"
            else:
                v = VERDICT_TUNE
                rec = f"已触发自动退避（{r['backoff_reason']}，连续忽略 {r['consecutive_ignores']} / 连续覆写 {r['consecutive_overrides']}），需降低曝光频次并收紧高置信度触发条件。"
            ev = (
                f"近 {r_active} 活跃天曝光 {r_exp} / 采纳 {r['acted']}({_pct(r['adoption_rate'])}) / "
                f"忽略 {r['ignored']}({_pct(r['ignore_rate'])}) / 覆写 {r['overridden']}({_pct(r['override_rate'])})，"
                f"触发自动退避({r['backoff_reason']})"
            )
            zero, low = False, True
        elif eval_src["exposed"] >= 3 or eval_src["total_interactions"] >= 3:
            adopt = eval_src["adoption_rate"]
            ign = eval_src["ignore_rate"]
            ovr = eval_src["override_rate"]
            if (adopt < 0.15 and ign >= 0.70) or ovr >= 0.40:
                if insufficient_recent_days:
                    v = VERDICT_INSUFFICIENT_SAMPLE
                    rec = f"当前低采纳/高摩擦，但有效活跃天未满 {recent_days} 天（{r_active}/{recent_days}），先继续观察并调优，满样本再决定是否下线。"
                else:
                    v = VERDICT_DEPRECATE
                    rec = "低采纳高摩擦（高忽略或高覆写），继续保留只会制造打扰，建议下线或回退为手动触发。"
                low = True
            elif adopt >= 0.35 and ovr < 0.20 and ign < 0.60:
                v = VERDICT_KEEP
                rec = "真实行为采纳率健康且逆向覆写率低，继续保留并按基线观察长期留存。"
                low = False
            else:
                v = VERDICT_TUNE
                rec = "处于中间区间，建议结合忽略原因与响应延迟优化触发时机、文案或默认动作。"
                low = True
            ev = (
                f"{eval_label} 曝光 {eval_src['exposed']} / 采纳 {eval_src['acted']}({_pct(adopt)}) / "
                f"忽略 {eval_src['ignored']}({_pct(ign)}) / 覆写 {eval_src['overridden']}({_pct(ovr)})"
                f"（近窗曝光 {r_exp}，基线曝光 {b_exp}）"
            )
            zero = False
        else:
            # Small non-zero sample (1-2 exposures)
            if r["override_rate"] >= 0.50:
                v = VERDICT_TUNE
                rec = "小样本下即出现高频逆向覆写，需尽快排查准确性。"
                low = True
            elif r["adoption_rate"] >= 0.50 and r["override_rate"] == 0.0:
                v = VERDICT_KEEP
                rec = "小样本正向采纳良好，保持当前策略继续积累活跃天样本。"
                low = False
            else:
                v = VERDICT_INSUFFICIENT_SAMPLE if insufficient_recent_days else VERDICT_TUNE
                rec = "样本量偏小（<3 次曝光），继续观察并检查触发条件是否过窄。"
                low = False
            ev = (
                f"近 {r_active} 活跃天小样本：曝光 {r_exp} / 采纳 {r['acted']}({_pct(r['adoption_rate'])}) / "
                f"忽略 {r['ignored']}({_pct(r['ignore_rate'])}) / 覆写 {r['overridden']}({_pct(r['override_rate'])})"
            )
            zero = False

        verdicts.append({
            "id": fid,
            "name": r["name"],
            "category": "ai",
            "verdict": v,
            "evidence": ev,
            "recommendation": rec,
            "is_zero_usage": zero,
            "is_low_efficiency": low,
            "is_insufficient_sample": v == VERDICT_INSUFFICIENT_SAMPLE,
            "acceptance_goal": r.get("acceptance_goal", ""),
        })
    return verdicts


def summarize_window_four_category_bill(logs_dir: pathlib.Path, dates: list) -> dict:
    day_bills = []
    for ds in dates:
        recs = parse_jsonl(logs_dir / f"{ds}.jsonl")
        if recs:
            day_bills.append(rhythm_memory.compute_day_four_category_bill(recs))
    return rhythm_memory.aggregate_four_category_time_bill(day_bills)


def build_evolution_summary(
    logs_dir: pathlib.Path,
    end_date: datetime.date,
    days: int = 2,
    baseline_days: int = 7,
    max_lookback_days: int = DEFAULT_MAX_LOOKBACK_DAYS,
    min_user_events: int = MIN_ACTIVE_DAY_USER_EVENTS,
) -> dict:
    effective_baseline_days = max(days, baseline_days)
    recent_sel = select_active_days(
        logs_dir=logs_dir,
        end_date=end_date,
        target_active_days=days,
        max_lookback_days=max_lookback_days,
        min_user_events=min_user_events,
    )
    baseline_sel = select_active_days(
        logs_dir=logs_dir,
        end_date=end_date,
        target_active_days=effective_baseline_days,
        max_lookback_days=max(max_lookback_days, effective_baseline_days * 3),
        min_user_events=min_user_events,
    )

    recent_records = recent_sel["records"]
    baseline_records = baseline_sel["records"]

    recent_base = summarize_base_features(recent_records, days, recent_sel["active_days_analyzed"])
    baseline_base = summarize_base_features(baseline_records, effective_baseline_days, baseline_sel["active_days_analyzed"])

    recent_ai = summarize_ai_features(recent_records)
    baseline_ai = summarize_ai_features(baseline_records)

    recent_four_bill = summarize_window_four_category_bill(logs_dir, recent_sel["active_dates"])
    baseline_four_bill = summarize_window_four_category_bill(logs_dir, baseline_sel["active_dates"])

    recent_ci = summarize_cycle_intention(recent_records)
    baseline_ci = summarize_cycle_intention(baseline_records)
    ci_insights = build_cycle_intention_insights(recent_ci, baseline_ci)

    base_verdicts = evaluate_base_verdicts(
        recent_base,
        baseline_base,
        target_recent_days=days,
        target_baseline_days=effective_baseline_days,
    )
    ai_verdicts = evaluate_ai_verdicts(
        recent_ai,
        baseline_ai,
        recent_days=days,
        baseline_days=effective_baseline_days,
        recent_base=recent_base,
        baseline_base=baseline_base,
        recent_active_days=recent_sel["active_days_analyzed"],
        baseline_active_days=baseline_sel["active_days_analyzed"],
    )
    all_verdicts = base_verdicts + ai_verdicts

    zero_usage = [
        {"id": v["id"], "name": v["name"], "category": v["category"], "verdict": v["verdict"], "evidence": v["evidence"]}
        for v in all_verdicts
        if v["is_zero_usage"]
    ]
    low_efficiency = [
        {"id": v["id"], "name": v["name"], "category": v["category"], "verdict": v["verdict"], "evidence": v["evidence"]}
        for v in all_verdicts
        if v["is_low_efficiency"]
    ]

    verdict_counts = collections.Counter(v["verdict"] for v in all_verdicts)

    return {
        "review_date": end_date.isoformat(),
        "active_days_analyzed": recent_sel["active_days_analyzed"],
        "active_dates": recent_sel["active_dates"],
        "skipped_inactive_dates": recent_sel["skipped_inactive_dates"],
        "baseline_active_days_analyzed": baseline_sel["active_days_analyzed"],
        "baseline_active_dates": baseline_sel["active_dates"],
        "baseline_skipped_inactive_dates": baseline_sel["skipped_inactive_dates"],
        "recent_window": {
            "days": days,
            "target_active_days": days,
            "active_days": recent_sel["active_days_analyzed"],
            "active_days_analyzed": recent_sel["active_days_analyzed"],
            "active_dates": recent_sel["active_dates"],
            "skipped_inactive_dates": recent_sel["skipped_inactive_dates"],
            "skipped_reasons": recent_sel["skipped_reasons"],
            "start_date": recent_sel["start_date"],
            "end_date": recent_sel["end_date"],
            "calendar_span_start": recent_sel["calendar_span_start"],
            "calendar_span_end": recent_sel["calendar_span_end"],
            "lookback_calendar_days": recent_sel["lookback_calendar_days"],
            "per_day_event_counts": recent_sel["per_day_event_counts"],
            "per_day_user_event_counts": recent_sel["per_day_user_event_counts"],
            "total_events": len(recent_records),
        },
        "baseline_window": {
            "days": effective_baseline_days,
            "target_active_days": effective_baseline_days,
            "active_days": baseline_sel["active_days_analyzed"],
            "active_days_analyzed": baseline_sel["active_days_analyzed"],
            "active_dates": baseline_sel["active_dates"],
            "skipped_inactive_dates": baseline_sel["skipped_inactive_dates"],
            "skipped_reasons": baseline_sel["skipped_reasons"],
            "start_date": baseline_sel["start_date"],
            "end_date": baseline_sel["end_date"],
            "calendar_span_start": baseline_sel["calendar_span_start"],
            "calendar_span_end": baseline_sel["calendar_span_end"],
            "lookback_calendar_days": baseline_sel["lookback_calendar_days"],
            "per_day_event_counts": baseline_sel["per_day_event_counts"],
            "per_day_user_event_counts": baseline_sel["per_day_user_event_counts"],
            "total_events": len(baseline_records),
        },
        "four_category_time_bill": {
            "recent": recent_four_bill,
            "baseline": baseline_four_bill,
        },
        "base_features": {
            "recent": recent_base,
            "baseline": baseline_base,
        },
        "ai_features": {
            "recent": recent_ai,
            "baseline": baseline_ai,
        },
        "cycle_intention": {
            "recent": recent_ci,
            "baseline": baseline_ci,
            "insights": ci_insights,
        },
        "verdicts": all_verdicts,
        "verdict_counts": {
            VERDICT_KEEP: verdict_counts[VERDICT_KEEP],
            VERDICT_TUNE: verdict_counts[VERDICT_TUNE],
            VERDICT_INSUFFICIENT_SAMPLE: verdict_counts[VERDICT_INSUFFICIENT_SAMPLE],
            VERDICT_DEPRECATE: verdict_counts[VERDICT_DEPRECATE],
        },
        "zero_usage_features": zero_usage,
        "low_efficiency_features": low_efficiency,
        "auto_code_changes_applied": False,
    }


def build_evolution_prompt_payload(summary: dict, model: str) -> dict:
    # Build a compact, strictly desensitized JSON input for hy4 (no raw titles, no paths, no secrets).
    compact_input = {
        "review_date": summary["review_date"],
        "active_days_analyzed": summary["active_days_analyzed"],
        "active_dates": summary["active_dates"],
        "skipped_inactive_dates": summary["skipped_inactive_dates"],
        "recent_window": summary["recent_window"],
        "baseline_window": summary["baseline_window"],
        "four_category_time_bill": summary.get("four_category_time_bill"),
        "base_features": summary["base_features"],
        "ai_features": summary["ai_features"],
        "cycle_intention": summary.get("cycle_intention", {}),
        "rule_verdicts": [
            {
                "id": v["id"],
                "name": v["name"],
                "category": v["category"],
                "verdict": v["verdict"],
                "evidence": v["evidence"],
            }
            for v in summary["verdicts"]
        ],
        "zero_usage_features": summary["zero_usage_features"],
        "low_efficiency_features": summary["low_efficiency_features"],
    }
    system_prompt = (
        "你是 FreeWindowNext 每 48 小时运行一次的 AI 产品进化复盘官。"
        "你只依据用户提供的真实脱敏行为统计 JSON 做客观裁决，拒绝主观猜测，绝不建议自动改代码。"
        "统计窗口已按「活跃天」聚合（自动跳过无日志日、周末空窗与纯后台脚本日志日）；"
        "当有效活跃天不足或功能前置触发事件未发生时，必须尊重样本不足保护，使用 `样本不足 / 继续观察`，不得误判为 `建议下线`。"
        "请用简洁、信息密度高的中文 Markdown 输出以下 3 个严格分节（不要重复输出文件级大标题）：\n"
        "### A. 行为裁决复核与深度洞察\n"
        f"- 对全部基础功能（{len(BASE_FEATURE_CATALOG)} 项）与 AI 功能（{len(AI_FEATURE_CATALOG)} 项）逐类复核裁决（严格使用 `保留` / `调优` / `样本不足 / 继续观察` / `建议下线` 四选一），"
        "必须引用近 N 个活跃天 vs 基线活跃天的真实数据（曝光、采纳率、忽略率、覆写率、使用频次、取消率、暂停频次等）。\n"
        "- 若某 AI 功能零曝光，需明确区分「样本不足/前置事件未发生」与「满样本且有触发机会但零价值」。\n"
        "### B. 零使用与低效功能根因诊断\n"
        "- 针对 `zero_usage_features` 与 `low_efficiency_features` 逐条指出最可能的交互/触发摩擦点与最小改动验证路径。\n"
        "### C. 下一周期 AI 进化脑暴提案（3–5 条）\n"
        "- 提出 3 到 5 条高杠杆、默认零输入主动运行的 AI 原生进化提案（必须紧扣当前真实日志暴露的痛点）。\n"
        "- **每条提案必须强制包含以下 4 个字段**：\n"
        "  1. **痛点与数据依据**\n"
        "  2. **主动零输入方案**\n"
        "  3. **前置行为验收标准**（具体可埋点量化指标，如采纳率 >= X%、覆写率 < Y%）\n"
        "  4. **自动下线门槛**（具体时间/样本窗口 + 失败阈值，触发即在下次 48h 复盘建议下线）\n"
        "保持结构清晰、直击重点、自然收尾。"
    )
    payload = {
        "model": model,
        "temperature": 0.3,
        "max_tokens": OPENAI_EVOLUTION_MAX_TOKENS,
        "messages": [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": json.dumps(compact_input, ensure_ascii=False)},
        ],
    }
    if requires_no_think_reasoning_effort(model):
        payload["reasoning_effort"] = "no_think"
    return payload


def _open_url_direct_if_needed(req: urllib.request.Request, timeout: int):
    if should_bypass_proxy(req.full_url):
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        return opener.open(req, timeout=timeout)
    return urllib.request.urlopen(req, timeout=timeout)


def request_ai_evolution_review(summary: dict, cfg: dict) -> tuple:
    base = (cfg.get("openAIBaseURL") or "https://tokenlink.woa.com/openapi/v1").strip().rstrip("/")
    default_model = "hy4" if should_bypass_proxy(base) else "gpt-4o-mini"
    model = (cfg.get("openAIModel") or default_model).strip() or default_model
    started = time.monotonic()
    api_key = resolve_api_key(cfg)

    if not api_key:
        return None, {
            "used_ai": False,
            "latency_ms": int((time.monotonic() - started) * 1000),
            "http_status": None,
            "finish_reason": None,
            "error_kind": "no_api_key",
            "model": model,
            "proxy_bypassed": should_bypass_proxy(base),
        }

    endpoint = f"{base}/chat/completions"
    payload = build_evolution_prompt_payload(summary, model)
    req = urllib.request.Request(
        endpoint,
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {api_key}",
        },
        method="POST",
    )
    proxy_bypassed = should_bypass_proxy(endpoint)

    try:
        with _open_url_direct_if_needed(req, timeout=OPENAI_EVOLUTION_TIMEOUT_SECONDS) as resp:
            status = getattr(resp, "status", 200)
            data = json.loads(resp.read().decode("utf-8"))
            first_choice = data["choices"][0]
            finish_reason = first_choice.get("finish_reason")
            text = (first_choice["message"].get("content") or "").strip()
            ms = int((time.monotonic() - started) * 1000)
            if not text:
                return None, {
                    "used_ai": False,
                    "latency_ms": ms,
                    "http_status": status,
                    "finish_reason": finish_reason,
                    "error_kind": "empty_content",
                    "model": model,
                    "proxy_bypassed": proxy_bypassed,
                }
            return text, {
                "used_ai": True,
                "latency_ms": ms,
                "http_status": status,
                "finish_reason": finish_reason,
                "error_kind": None,
                "model": model,
                "proxy_bypassed": proxy_bypassed,
            }
    except urllib.error.HTTPError as e:
        ms = int((time.monotonic() - started) * 1000)
        kind = "http_auth" if e.code in (401, 403) else ("http_rate_limit" if e.code == 429 else f"http_{e.code}")
        return None, {
            "used_ai": False,
            "latency_ms": ms,
            "http_status": e.code,
            "finish_reason": None,
            "error_kind": kind,
            "model": model,
            "proxy_bypassed": proxy_bypassed,
        }
    except TimeoutError:
        ms = int((time.monotonic() - started) * 1000)
        return None, {
            "used_ai": False,
            "latency_ms": ms,
            "http_status": None,
            "finish_reason": None,
            "error_kind": "timeout",
            "model": model,
            "proxy_bypassed": proxy_bypassed,
        }
    except urllib.error.URLError as e:
        ms = int((time.monotonic() - started) * 1000)
        kind = "timeout" if isinstance(e.reason, TimeoutError) else "network_error"
        return None, {
            "used_ai": False,
            "latency_ms": ms,
            "http_status": None,
            "finish_reason": None,
            "error_kind": kind,
            "model": model,
            "proxy_bypassed": proxy_bypassed,
        }
    except Exception:
        ms = int((time.monotonic() - started) * 1000)
        return None, {
            "used_ai": False,
            "latency_ms": ms,
            "http_status": None,
            "finish_reason": None,
            "error_kind": "parse_or_unknown_error",
            "model": model,
            "proxy_bypassed": proxy_bypassed,
        }


def build_local_fallback_proposals(summary: dict) -> list:
    recent_base = summary["base_features"]["recent"]
    rq = recent_base["quick_switcher"]
    rp = recent_base["pet_hud"]
    rb = recent_base["forced_break"]
    proposals = []

    if rq["opened"] > 0 and rq["pick_rate"] < 0.35:
        proposals.append({
            "title": "QuickSwitcher 意图排序与自然语言排布合一",
            "pain": f"近 {recent_base['window_days']} 天 QuickSwitcher 打开 {rq['opened']} 次仅选中 {rq['picked']} 次（取消率 {_pct(rq['cancel_rate'])}），说明纯标题检索转化低。",
            "design": "默认按近期跨屏切换频率与当前任务锚点应用置顶候选，并支持直接键入自然语言排布（如「左代码右文档」）即时预览执行。",
            "acceptance": "QuickSwitcher 选中/执行率 >= 45%，自然语言排布执行后 30 秒内手动重拖覆写率 < 20%。",
            "deprecation": "上线 7 天且累计打开 >= 10 次后，若综合转化率仍 < 20% 或覆写率 >= 40%，自动建议下线独立面板。",
        })

    if rp["paused_meeting"] >= 10:
        proposals.append({
            "title": "多模态意图级忙碌判断（双向音频 + 前台窗口融合）",
            "pain": f"近 {recent_base['window_days']} 天 paused_meeting 达 {rp['paused_meeting']} 次而有效专注仅 {rp['effective_focus_minutes']}m，存在短语音口述误暂停风险。",
            "design": "融合 CoreAudio 麦克风输入 + 音频输出活跃度 + 前台窗口标题，精准区分口述输入与真实会议；摄像头继续保持 0 秒硬释放红线。",
            "acceptance": "AI 语音口述场景误触发 `paused_meeting` 降至接近 0%，真实会议 <= 5 秒暂停，日均完整 45m 周期数提升。",
            "deprecation": "连续 7 天若真实会议漏判 >= 2 次或用户手动覆写率 >= 30%，回退至纯窗口 + 60s 占麦规则并下线分类器。",
        })

    if rb["break_started"] == 0 or rb["escape_rate"] >= 0.30 or rb["snooze_rate"] >= 0.40:
        proposals.append({
            "title": "心流自然断点休息宽限（45m–55m 软窗口）",
            "pain": f"近 {recent_base['window_days']} 天休息触发 {rb['break_started']} 次（逃出率 {_pct(rb['escape_rate'])}，推迟率 {_pct(rb['snooze_rate'])}），死板固定计时易在深度编辑中打断。",
            "design": "处于 Deep Flow 临近 45m 时自动进入最多 +10m 宽限窗，捕获切应用或 8s 停顿后平滑进入休息（55m 硬封顶保健康）。",
            "acceptance": "强制休息逃出率与推迟率较 7 天基线下降 >= 30%，自然断点采纳率 >= 50%。",
            "deprecation": "连续 7 天且曝光 >= 5 次后，若逃出+推迟率下降不足 10% 或连续忽略/覆写 3 次，建议下线宽限逻辑恢复固定 45m。",
        })

    proposals.append({
        "title": "高频双屏布局自动聚类与克制一键归位",
        "pain": f"近 {recent_base['window_days']} 天手动窗口排布/切屏共 {recent_base['hotkey_window_mgmt']['total_actions']} 次，重复手工排窗存在可自动化空间。",
        "design": "后台聚类历史双屏布局模板；当锚点应用打开且窗口重叠凌乱时弹出轻建议一键归位，连续忽略 3 次自动静默退避。",
        "acceptance": "主动归位建议采纳率 >= 35%，归位后 30 秒内手动重拖覆写率 < 20%。",
        "deprecation": "7 天内曝光 >= 6 次但采纳率 < 15% 或连续 2 次触发 3 连忽略退避，直接建议下线主动弹窗。",
    })

    if len(proposals) < 4:
        proposals.append({
            "title": "休息前后零输入上下文接续卡片",
            "pain": "强制休息结束后回到桌面容易遗忘休息前正在排查的问题，导致前 1–2 分钟无效切窗。",
            "design": "休息前自动捕获主工作窗口与近 5 分钟脱敏应用轨迹，休完由桌宠展示 45s 自动淡出的可点击接续卡片。",
            "acceptance": "休完 20 秒内点击接续或回到原主工作窗口的比例 >= 60%。",
            "deprecation": "连续 7 天且曝光 >= 5 次，若 20 秒回主窗口比例 < 30% 且卡片点击+正向停留极低，建议下线。",
        })

    return proposals[:5]


def render_local_fallback_section(summary: dict, ai_meta: dict) -> str:
    reason = ai_meta.get("error_kind") or "unknown"
    lines = [
        f"> **说明**：当前为本地规则版离线降级报告（AI 调用未成功：`{reason}`，model=`{ai_meta.get('model')}`）。待网络/密钥恢复后下次 48h 周期将自动切换为 `hy4` 深度分析。",
        "",
        "### A. 行为裁决复核摘要（本地规则版）",
    ]
    vc = summary["verdict_counts"]
    lines.append(
        f"- 全部 **{len(summary['verdicts'])}** 项功能裁决分布："
        f"**{VERDICT_KEEP} {vc[VERDICT_KEEP]} 项** / **{VERDICT_TUNE} {vc[VERDICT_TUNE]} 项** / "
        f"**{VERDICT_INSUFFICIENT_SAMPLE} {vc.get(VERDICT_INSUFFICIENT_SAMPLE, 0)} 项** / "
        f"**{VERDICT_DEPRECATE} {vc[VERDICT_DEPRECATE]} 项**。"
    )
    for v in summary["verdicts"]:
        if v["verdict"] != VERDICT_KEEP:
            lines.append(f"- **[{v['verdict']}] {v['name']}（`{v['id']}`）**：{v['evidence']}。建议：{v['recommendation']}")

    lines.extend(["", "### B. 零使用与低效功能根因诊断（本地规则版）"])
    if summary["zero_usage_features"]:
        lines.append("- **零使用清单**：" + "、".join(f"{x['name']}(`{x['id']}`)" for x in summary["zero_usage_features"]))
    else:
        lines.append("- **零使用清单**：无")
    if summary["low_efficiency_features"]:
        for x in summary["low_efficiency_features"]:
            lines.append(f"- **低效告警 · {x['name']}（`{x['id']}`）**：{x['evidence']}")
    else:
        lines.append("- **低效告警**：当前窗口内未检出高摩擦低效项")

    lines.extend(["", "### C. 下一周期 AI 进化脑暴提案（本地规则版，含验收标准与下线门槛）"])
    for idx, prop in enumerate(build_local_fallback_proposals(summary), start=1):
        lines.extend([
            f"{idx}. **{prop['title']}**",
            f"   - **痛点与数据依据**：{prop['pain']}",
            f"   - **主动零输入方案**：{prop['design']}",
            f"   - **前置行为验收标准**：{prop['acceptance']}",
            f"   - **自动下线门槛**：{prop['deprecation']}",
        ])
    return "\n".join(lines)


def render_markdown(summary: dict, ai_text: str, ai_meta: dict) -> str:
    rw = summary["recent_window"]
    bw = summary["baseline_window"]
    vc = summary["verdict_counts"]

    if ai_meta.get("used_ai"):
        engine_line = (
            f"`{ai_meta.get('model')}`（HTTP `{ai_meta.get('http_status')}`，"
            f"finish=`{ai_meta.get('finish_reason')}`，耗时 `{ai_meta.get('latency_ms')}ms`，"
            f"直连绕代理=`{str(bool(ai_meta.get('proxy_bypassed'))).lower()}`）"
        )
    else:
        engine_line = (
            f"离线降级 · 本地规则版（目标模型 `{ai_meta.get('model')}`，"
            f"原因=`{ai_meta.get('error_kind')}`，HTTP=`{ai_meta.get('http_status')}`，"
            f"耗时 `{ai_meta.get('latency_ms')}ms`）"
        )

    def _fmt_dates(dates_list: list) -> str:
        return "、".join(f"`{d}`" for d in dates_list) if dates_list else "无"

    recent_active_str = _fmt_dates(rw.get("active_dates") or [])
    recent_skipped_str = _fmt_dates(rw.get("skipped_inactive_dates") or [])
    baseline_active_str = _fmt_dates(bw.get("active_dates") or [])
    baseline_skipped_str = _fmt_dates(bw.get("skipped_inactive_dates") or [])

    lines = [
        f"# FreeWindowNext AI 进化复盘报告（{summary['review_date']}）",
        "",
        f"- **近窗活跃天（`active_days_analyzed={rw['active_days_analyzed']}/{rw['target_active_days']}`）**：纳入 {recent_active_str}（共 {rw['total_events']} 条事件；跳过无活跃日：{recent_skipped_str}）",
        f"- **基线活跃天（`active_days_analyzed={bw['active_days_analyzed']}/{bw['target_active_days']}`）**：纳入 {baseline_active_str}（共 {bw['total_events']} 条事件；跳过无活跃日：{baseline_skipped_str}）",
        f"- **裁决汇总**：{VERDICT_KEEP} **{vc[VERDICT_KEEP]}** | {VERDICT_TUNE} **{vc[VERDICT_TUNE]}** | {VERDICT_INSUFFICIENT_SAMPLE} **{vc.get(VERDICT_INSUFFICIENT_SAMPLE, 0)}** | {VERDICT_DEPRECATE} **{vc[VERDICT_DEPRECATE]}**（绝不自动改代码，需人工确认）",
        f"- **复盘引擎**：{engine_line}",
    ]

    four_bill = summary.get("four_category_time_bill") or {}
    recent_four = four_bill.get("recent") or {}
    baseline_four = four_bill.get("baseline") or {}
    if recent_four.get("total_seconds", 0) > 0 or baseline_four.get("total_seconds", 0) > 0:
        lines.extend([
            "",
            f"### 四分类时间账单对照（近 {rw['days']} 天 vs 近 {bw['days']} 天基线）",
            "",
            "| 类别 | 近 N 天时长（占比） | 基线时长（占比） |",
            "|---|---:|---:|",
        ])
        r_by = recent_four.get("by_key") or {}
        b_by = baseline_four.get("by_key") or {}
        for key, label in rhythm_memory.FOUR_CATEGORY_SPECS:
            rm_item = r_by.get(key) or {"minutes": 0.0, "share_pct": 0.0}
            bm_item = b_by.get(key) or {"minutes": 0.0, "share_pct": 0.0}
            lines.append(
                f"| {label} | {rm_item['minutes']}m ({rm_item['share_pct']}%) | {bm_item['minutes']}m ({bm_item['share_pct']}%) |"
            )

    lines.extend([
        "",
        "## 一、全量功能量化裁决表（保留 / 调优 / 样本不足 / 建议下线）",
        "",
        "| 类别 | 功能 | 裁决 | 行为证据（近 N 活跃天 vs 基线活跃天） | 建议动作 |",
        "|---|---|---|---|---|",
    ])
    for v in summary["verdicts"]:
        cat_label = "基础" if v["category"] == "base" else "AI"
        ev_cell = v["evidence"].replace("|", "\\|")
        rec_cell = v["recommendation"].replace("|", "\\|")
        lines.append(f"| {cat_label} | {v['name']} (`{v['id']}`) | **{v['verdict']}** | {ev_cell} | {rec_cell} |")

    lines.extend([
        "",
        "### AI 功能埋点细项表（近 N 天）",
        "",
        "| AI 功能 | 曝光 | 采纳(率) | 忽略(率) | 覆写(率) | 连续忽略/覆写 | 自动退避 |",
        "|---|---:|---:|---:|---:|---:|---|",
    ])
    recent_ai = summary["ai_features"]["recent"]
    for fid, _, _ in AI_FEATURE_CATALOG:
        m = recent_ai[fid]
        backoff_str = f"是 (`{m['backoff_reason']}`)" if m["auto_backoff_triggered"] else "否"
        lines.append(
            f"| {m['name']} (`{fid}`) | {m['exposed']} | {m['acted']} ({_pct(m['adoption_rate'])}) | "
            f"{m['ignored']} ({_pct(m['ignore_rate'])}) | {m['overridden']} ({_pct(m['override_rate'])}) | "
            f"{m['consecutive_ignores']} / {m['consecutive_overrides']} | {backoff_str} |"
        )
    for fid in sorted(recent_ai.keys()):
        if fid not in AI_FEATURE_LABELS:
            m = recent_ai[fid]
            backoff_str = f"是 (`{m['backoff_reason']}`)" if m["auto_backoff_triggered"] else "否"
            lines.append(
                f"| {m['name']} (`{fid}`) | {m['exposed']} | {m['acted']} ({_pct(m['adoption_rate'])}) | "
                f"{m['ignored']} ({_pct(m['ignore_rate'])}) | {m['overridden']} ({_pct(m['override_rate'])}) | "
                f"{m['consecutive_ignores']} / {m['consecutive_overrides']} | {backoff_str} |"
            )

    ci_block = summary.get("cycle_intention") or {}
    ci_recent = ci_block.get("recent") or {}
    ci_base = ci_block.get("baseline") or {}
    ci_insights = ci_block.get("insights") or []
    if (
        ci_recent.get("shown", 0) > 0
        or ci_base.get("shown", 0) > 0
        or ci_recent.get("drift_count", 0) > 0
        or ci_base.get("drift_count", 0) > 0
    ):
        lines.extend([
            "",
            "### 开局焦点推荐准确度与对齐洞察",
            "",
            "| 统计窗口 | 推荐曝光 | 采纳率 | 「都不准」负反馈率 | 跳过率 | 计划 vs 实际对齐度 | 偏离微提示次数 |",
            "|---|---:|---:|---:|---:|---:|---:|",
            (
                f"| 近 {rw['days']} 天 | {ci_recent.get('shown', 0)} | {_pct(ci_recent.get('adoption_rate', 0.0))} "
                f"| {_pct(ci_recent.get('rejection_rate', 0.0))} | {_pct(ci_recent.get('skip_rate', 0.0))} "
                f"| {_pct(ci_recent.get('alignment_rate', 0.0))} ({ci_recent.get('aligned_outcomes', 0)}/{ci_recent.get('planned_outcomes', 0)}) "
                f"| {ci_recent.get('drift_count', 0)} |"
            ),
            (
                f"| 基线 {bw['days']} 天 | {ci_base.get('shown', 0)} | {_pct(ci_base.get('adoption_rate', 0.0))} "
                f"| {_pct(ci_base.get('rejection_rate', 0.0))} | {_pct(ci_base.get('skip_rate', 0.0))} "
                f"| {_pct(ci_base.get('alignment_rate', 0.0))} ({ci_base.get('aligned_outcomes', 0)}/{ci_base.get('planned_outcomes', 0)}) "
                f"| {ci_base.get('drift_count', 0)} |"
            ),
        ])
        for note in ci_insights:
            lines.append(f"- {note}")

    lines.extend(["", "## 二、零使用与低效功能清单", ""])
    if summary["zero_usage_features"]:
        lines.append("### 零使用功能")
        for item in summary["zero_usage_features"]:
            lines.append(f"- **[{item['verdict']}] {item['name']}（`{item['id']}`）**：{item['evidence']}")
    else:
        lines.append("### 零使用功能\n- 无")

    lines.append("")
    if summary["low_efficiency_features"]:
        lines.append("### 低效 / 高摩擦功能")
        for item in summary["low_efficiency_features"]:
            lines.append(f"- **[{item['verdict']}] {item['name']}（`{item['id']}`）**：{item['evidence']}")
    else:
        lines.append("### 低效 / 高摩擦功能\n- 无")

    lines.extend(["", "## 三、AI 深度复盘与下一周期进化脑暴提案", ""])
    if ai_text:
        lines.append(ai_text)
    else:
        lines.append(render_local_fallback_section(summary, ai_meta))

    return "\n".join(lines) + "\n"


def append_jsonl_event(
    event: str,
    payload: dict,
    task_tag: str = "进化复盘",
    logs_dir: pathlib.Path = LOGS_DIR,
    now: datetime.datetime = None,
) -> None:
    now_local = now or datetime.datetime.now().astimezone()
    day_str = now_local.strftime("%Y-%m-%d")
    logs_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(logs_dir, 0o700)
    log_path = logs_dir / f"{day_str}.jsonl"
    record = {
        "event": event,
        "memory_hub_ready": True,
        "payload": {str(k): str(v) for k, v in payload.items()},
        "source": "freewindow-next",
        "task_tag": task_tag,
        "ts": now_local.isoformat(timespec="milliseconds"),
    }
    line = json.dumps(record, ensure_ascii=False, sort_keys=True) + "\n"
    fd = os.open(str(log_path), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        os.write(fd, line.encode("utf-8"))
    finally:
        os.close(fd)
    os.chmod(log_path, 0o600)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="FreeWindowNext 48-hour AI evolution review")
    parser.add_argument("--days", type=int, default=2, help="Recent lookback window in days (default: 2)")
    parser.add_argument("--baseline-days", type=int, default=7, help="Baseline comparison window in days (default: 7)")
    parser.add_argument("--date", help="Reference end date YYYY-MM-DD (default: local today)")
    parser.add_argument("--logs-dir", type=pathlib.Path, default=LOGS_DIR, help="Path to JSONL logs directory")
    parser.add_argument("--reviews-dir", type=pathlib.Path, default=REVIEWS_DIR, help="Path to output reviews directory")
    parser.add_argument("--config", type=pathlib.Path, default=CONFIG_FILE, help="Path to next-config.json")
    parser.add_argument("--feedback-file", type=pathlib.Path, default=None, help="Path to intention-feedback.json for weight calibration")
    parser.add_argument("--calibrate-feedback", action="store_true", help="Rebuild and calibrate intention-feedback.json weights from recent logs")
    parser.add_argument("--calibration-days", type=int, default=14, help="Lookback days for intention feedback calibration (default: 14)")
    parser.add_argument("--dry-run", action="store_true", help="Run full analysis and print output without writing files")
    parser.add_argument("--json", dest="as_json", action="store_true", help="Print structured JSON output to stdout")
    args = parser.parse_args(argv)

    if args.days < 1:
        parser.error("--days must be >= 1")
    if args.baseline_days < 1:
        parser.error("--baseline-days must be >= 1")

    if args.date:
        end_date = datetime.date.fromisoformat(args.date)
    else:
        end_date = datetime.datetime.now().astimezone().date()

    cfg = load_config(args.config)
    summary = build_evolution_summary(
        logs_dir=args.logs_dir,
        end_date=end_date,
        days=args.days,
        baseline_days=args.baseline_days,
    )
    ai_text, ai_meta = request_ai_evolution_review(summary, cfg)
    summary["ai_review_meta"] = ai_meta
    md_content = render_markdown(summary, ai_text=ai_text, ai_meta=ai_meta)
    report_path = args.reviews_dir / f"evolution-{end_date.isoformat()}.md"

    calibration_result = None
    if args.calibrate_feedback or args.feedback_file is not None:
        target_feedback_file = args.feedback_file or INTENTION_FEEDBACK_FILE
        calibration_result = calibrate_intention_feedback(
            logs_dir=args.logs_dir,
            end_date=end_date,
            days=max(1, args.calibration_days),
            feedback_file=target_feedback_file,
            dry_run=args.dry_run,
        )
        summary["intention_feedback_calibration"] = {
            "written": calibration_result["written"],
            "feedback_file": calibration_result["feedback_file"],
            "window_days": calibration_result["window_days"],
            "items_calibrated": calibration_result["items_calibrated"],
        }

    if not args.dry_run:
        args.reviews_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(args.reviews_dir, 0o700)
        harden_launchd_logs(args.reviews_dir)
        secure_write(report_path, md_content)
        telemetry_payload = {
            "used_ai": str(bool(ai_meta.get("used_ai"))).lower(),
            "latency_ms": str(ai_meta.get("latency_ms", 0)),
            "model": str(ai_meta.get("model", "")),
            "caller": "evolution_review",
            "review_date": end_date.isoformat(),
            "days": str(args.days),
            "baseline_days": str(args.baseline_days),
            "active_days_analyzed": str(summary["active_days_analyzed"]),
        }
        if ai_meta.get("http_status") is not None:
            telemetry_payload["http_status"] = str(ai_meta["http_status"])
        if ai_meta.get("finish_reason"):
            telemetry_payload["finish_reason"] = str(ai_meta["finish_reason"])
        if ai_meta.get("error_kind"):
            telemetry_payload["error_kind"] = str(ai_meta["error_kind"])
        append_jsonl_event("openai_advice_result", telemetry_payload, logs_dir=args.logs_dir)

    if args.as_json or not args.dry_run:
        result = {
            "status": "ok",
            "dry_run": args.dry_run,
            "review_date": end_date.isoformat(),
            "active_days_analyzed": summary["active_days_analyzed"],
            "active_dates": summary["active_dates"],
            "skipped_inactive_dates": summary["skipped_inactive_dates"],
            "report": str(report_path),
            "used_ai": bool(ai_meta.get("used_ai")),
            "http_status": ai_meta.get("http_status"),
            "model": ai_meta.get("model"),
            "latency_ms": ai_meta.get("latency_ms"),
            "error_kind": ai_meta.get("error_kind"),
            "verdict_counts": summary["verdict_counts"],
            "zero_usage_count": len(summary["zero_usage_features"]),
            "low_efficiency_count": len(summary["low_efficiency_features"]),
        }
        if args.as_json:
            result["summary"] = summary
            result["markdown"] = md_content
        print(json.dumps(result, ensure_ascii=False))
    else:
        print(md_content, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
