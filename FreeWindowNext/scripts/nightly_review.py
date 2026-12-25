#!/usr/bin/env python3
"""
FreeWindowNext Local Nightly Log Review & Catch-Up Analyzer (B6)
- Reads ~/.freewindow/logs/YYYY-MM-DD.jsonl
- Generates structured daily usage & optimization suggestions in ~/.freewindow/reports/YYYY-MM-DD.{md,json} (0600)
- Idempotent catch-up (14-day lookback) + automatic next-day finalization of post-21:30 events
- Unified API key priority with Swift app (next-config.json 0600 -> OPENAI_API_KEY env -> Keychain only if interactive TTY)
- NEVER modifies any source code or app configuration automatically!
"""

import argparse
import collections
import datetime
import json
import os
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.request

BASE_DIR = pathlib.Path.home() / ".freewindow"
LOGS_DIR = BASE_DIR / "logs"
REPORTS_DIR = BASE_DIR / "reports"
CONFIG_FILE = BASE_DIR / "next-config.json"
STATE_FILE = REPORTS_DIR / ".processed_dates.json"

WINDOW_ACTION_EVENTS = {
    "focus_other_display",
    "quick_switch_pick",
    "window_snap",
    "layout_saved",
    "layout_restored",
}
BREAK_EVENTS = {
    "break_started",
    "break_completed",
    "break_escape",
    "pre_break_snooze",
}
CYCLE_CLOSING_EVENTS = {
    "break_started",
    "auto_reset_natural_break",
    "app_terminated",
}
FULL_FOCUS_THRESHOLD_SECONDS = 2695


def secure_write(path: pathlib.Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(content, encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(path)
    os.chmod(path, 0o600)


def harden_launchd_logs(reports_dir: pathlib.Path = REPORTS_DIR) -> None:
    for name in ("launchd.stdout.log", "launchd.stderr.log"):
        p = reports_dir / name
        if p.exists():
            try:
                os.chmod(p, 0o600)
            except OSError:
                pass


def load_state(state_file: pathlib.Path = STATE_FILE) -> dict:
    """Returns mapping date_str -> {'line_count': int, 'finalized': bool}."""
    if not state_file.exists():
        return {}
    try:
        data = json.loads(state_file.read_text(encoding="utf-8"))
    except Exception:
        return {}
    meta = {}
    raw_meta = data.get("processed_meta")
    if isinstance(raw_meta, dict):
        for ds, info in raw_meta.items():
            if isinstance(info, dict):
                meta[ds] = {
                    "line_count": int(info.get("line_count", 0)),
                    "finalized": bool(info.get("finalized", True)),
                }
    # Backward compatibility with legacy {"processed_dates": [...]}
    for ds in data.get("processed_dates", []):
        if ds not in meta:
            meta[ds] = {"line_count": 0, "finalized": True}
    return meta


def save_state(meta: dict, state_file: pathlib.Path = STATE_FILE) -> None:
    payload = {
        "processed_dates": sorted(meta.keys()),
        "processed_meta": {k: meta[k] for k in sorted(meta.keys())},
    }
    secure_write(state_file, json.dumps(payload, indent=2, ensure_ascii=False) + "\n")


def load_config(config_file: pathlib.Path = CONFIG_FILE) -> dict:
    if not config_file.exists():
        return {}
    try:
        return json.loads(config_file.read_text(encoding="utf-8"))
    except Exception:
        return {}


def parse_jsonl(log_path: pathlib.Path) -> list:
    records = []
    if not log_path.exists():
        return records
    for line in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            records.append(json.loads(line))
        except Exception:
            continue
    return records


def count_nonempty_lines(log_path: pathlib.Path) -> int:
    if not log_path.exists():
        return 0
    return sum(1 for ln in log_path.read_text(encoding="utf-8", errors="replace").splitlines() if ln.strip())


def append_jsonl_event(
    event: str,
    payload: dict,
    task_tag: str = "常规专注",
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
    flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND
    fd = os.open(str(log_path), flags, 0o600)
    try:
        os.write(fd, line.encode("utf-8"))
    finally:
        os.close(fd)
    os.chmod(log_path, 0o600)


def _safe_int(val, default: int = 0) -> int:
    try:
        return int(float(val))
    except Exception:
        return default


def _parse_app_seconds(raw) -> dict:
    if not raw:
        return {}
    if isinstance(raw, dict):
        return {str(k): _safe_int(v) for k, v in raw.items() if _safe_int(v) > 0}
    if isinstance(raw, str):
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                return {str(k): _safe_int(v) for k, v in parsed.items() if _safe_int(v) > 0}
        except Exception:
            return {}
    return {}


def summarize_records(day_str: str, records: list) -> dict:
    event_counts = collections.Counter()
    task_tags = collections.Counter()
    apps_targeted = collections.Counter()
    meeting_reasons = collections.Counter()
    app_seconds_closing = collections.Counter()
    latest_mid_cycle_app_seconds = {}
    closing_focus_seconds = 0
    max_mid_cycle_focus_seconds = 0
    completed_full_focus_cycles = 0
    ax_trusted = None

    for r in records:
        ev = r.get("event", "unknown")
        event_counts[ev] += 1
        tag = r.get("task_tag")
        if tag:
            task_tags[tag] += 1
        payload = r.get("payload") or {}

        app = payload.get("app") or payload.get("target_app")
        if app:
            apps_targeted[app] += 1

        if ev in ("app_started", "ax_trust_changed") and "ax_trusted" in payload:
            val = str(payload["ax_trusted"]).lower()
            if val in ("true", "false"):
                ax_trusted = (val == "true")

        if ev == "paused_meeting":
            reason = payload.get("reason") or "unknown"
            meeting_reasons[reason] += 1

        elapsed = _safe_int(payload.get("work_elapsed_s"), 0)
        app_sec_map = _parse_app_seconds(payload.get("app_seconds"))

        if ev == "break_started" and elapsed >= FULL_FOCUS_THRESHOLD_SECONDS:
            completed_full_focus_cycles += 1

        if ev in CYCLE_CLOSING_EVENTS:
            closing_focus_seconds += max(0, elapsed)
            for k, v in app_sec_map.items():
                app_seconds_closing[k] += v
            latest_mid_cycle_app_seconds = {}
            max_mid_cycle_focus_seconds = 0
        else:
            if elapsed > max_mid_cycle_focus_seconds:
                max_mid_cycle_focus_seconds = elapsed
            if app_sec_map:
                latest_mid_cycle_app_seconds = app_sec_map

    effective_focus_seconds = closing_focus_seconds + max_mid_cycle_focus_seconds
    total_app_seconds = collections.Counter(app_seconds_closing)
    for k, v in latest_mid_cycle_app_seconds.items():
        total_app_seconds[k] += v

    top_app_minutes = [
        [name, max(1, round(secs / 60.0))]
        for name, secs in total_app_seconds.most_common(8)
        if secs > 0
    ]

    window_actions_total = sum(event_counts[e] for e in WINDOW_ACTION_EVENTS)
    break_events_total = sum(event_counts[e] for e in BREAK_EVENTS)
    active_used = (
        window_actions_total >= 1
        or break_events_total >= 1
        or effective_focus_seconds >= 600
    )

    suggestions = []
    if ax_trusted is False:
        suggestions.append("⚠️ 辅助功能权限未开启（ax_trusted=false），跨屏切窗与排布全程不可用，请在「系统设置 -> 隐私与安全性 -> 辅助功能」勾选 FreeWindowNext。")
    if window_actions_total == 0:
        suggestions.append("当日跨屏切窗与排布使用 0 次，请检查辅助功能权限、热键冲突或快捷键触达体验。")
    if break_events_total == 0 and effective_focus_seconds < 600:
        suggestions.append("当日未产生有效专注周期或休息记录（累计有效专注不足 10 分钟），尚无法确认番茄钟已真正投入使用。")
    if not active_used and not suggestions:
        suggestions.append("当日有效使用记录不足，请检查 FreeWindowNext 是否正常开机启动或存在使用摩擦。")
    if event_counts["hotkey_conflict"] > 0:
        suggestions.append("检测到快捷键冲突事件，建议在偏好设置检查冲突热键。")
    if event_counts["break_escape"] >= 2:
        suggestions.append(f"当日紧急退出强制休息 {event_counts['break_escape']} 次，可评估是否调整专注时长或提前善用 15 秒推迟按钮。")
    if event_counts["pre_break_snooze"] >= 3:
        suggestions.append(f"当日推迟休息 {event_counts['pre_break_snooze']} 次，说明 45 分钟周期或开会检测可能偏敏感，可复盘具体时段。")
    if event_counts["posture_alert"] >= 3:
        suggestions.append(f"当日坐姿/距离提醒 {event_counts['posture_alert']} 次，建议检查外接显示器高度或重新校准标准坐姿。")
    if not suggestions:
        suggestions.append("当日运行平稳，窗口切换与自动番茄钟节奏健康，继续保持。")

    return {
        "date": day_str,
        "total_events": len(records),
        "actually_used": active_used,
        "ax_trusted": ax_trusted,
        "window_actions_total": window_actions_total,
        "break_events_total": break_events_total,
        "completed_full_focus_cycles": completed_full_focus_cycles,
        "effective_focus_minutes": round(effective_focus_seconds / 60.0, 1),
        "event_counts": dict(event_counts),
        "meeting_reasons": dict(meeting_reasons),
        "top_task_tags": task_tags.most_common(5),
        "top_window_apps": apps_targeted.most_common(5),
        "top_app_minutes": top_app_minutes,
        "local_suggestions": suggestions,
        "auto_code_changes_applied": False,
    }


def read_keychain_api_key_interactive_only() -> str:
    # Avoid triggering macOS Keychain GUI authorization popups or hanging in launchd background jobs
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
    # Unified priority with Swift OpenAIAdvisorClient: next-config.json (0600) -> OPENAI_API_KEY env -> interactive Keychain
    return (
        (cfg.get("openAIApiKey") or "").strip()
        or (os.environ.get("OPENAI_API_KEY") or "").strip()
        or read_keychain_api_key_interactive_only()
    )


OPENAI_REVIEW_MAX_TOKENS = 65536
OPENAI_REVIEW_TIMEOUT_SECONDS = 45


def requires_no_think_reasoning_effort(model: str) -> bool:
    normalized = (model or "").strip().lower()
    if not normalized:
        return False
    return any(seg.startswith(("hy4", "hunyuan")) for seg in normalized.split("#") if seg)


def build_openai_review_payload(summary: dict, model: str) -> dict:
    payload = {
        "model": model,
        "temperature": 0.3,
        "max_tokens": OPENAI_REVIEW_MAX_TOKENS,
        "messages": [
            {
                "role": "system",
                "content": (
                    "你是 FreeWindow 本地日报分析师。请结合以下脱敏统计 JSON（含今日完整 45 分钟专注次数 completed_full_focus_cycles 等），输出完整、深入、具体可执行的中文晚间复盘："
                    "先简明概括当日专注节奏、完整 45 分钟专注次数与关键异常（直接引用统计数据），再给出 3 条左右高价值、可落地的明日优化建议"
                    "（供用户确认后再执行，绝不自动改动代码）。结构清晰、直击重点、自然收尾，避免空泛套话。"
                ),
            },
            {"role": "user", "content": json.dumps(summary, ensure_ascii=False)},
        ],
    }
    if requires_no_think_reasoning_effort(model):
        payload["reasoning_effort"] = "no_think"
    return payload


def optional_openai_review(summary: dict, cfg: dict) -> tuple:
    model = (cfg.get("openAIModel") or "gpt-4o-mini").strip() or "gpt-4o-mini"
    started = time.monotonic()
    api_key = resolve_api_key(cfg)
    if not api_key:
        return None, {
            "used_ai": False,
            "latency_ms": int((time.monotonic() - started) * 1000),
            "http_status": None,
            "error_kind": "no_api_key",
            "model": model,
        }

    base = (cfg.get("openAIBaseURL") or "https://api.openai.com/v1").rstrip("/")
    payload = build_openai_review_payload(summary, model)
    req = urllib.request.Request(
        f"{base}/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {api_key}"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=OPENAI_REVIEW_TIMEOUT_SECONDS) as resp:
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
                }
            return text, {
                "used_ai": True,
                "latency_ms": ms,
                "http_status": status,
                "finish_reason": finish_reason,
                "error_kind": None,
                "model": model,
            }
    except urllib.error.HTTPError as e:
        ms = int((time.monotonic() - started) * 1000)
        kind = "http_auth" if e.code in (401, 403) else ("http_rate_limit" if e.code == 429 else f"http_{e.code}")
        return None, {"used_ai": False, "latency_ms": ms, "http_status": e.code, "error_kind": kind, "model": model}
    except TimeoutError:
        ms = int((time.monotonic() - started) * 1000)
        return None, {"used_ai": False, "latency_ms": ms, "http_status": None, "error_kind": "timeout", "model": model}
    except urllib.error.URLError as e:
        ms = int((time.monotonic() - started) * 1000)
        kind = "timeout" if isinstance(e.reason, TimeoutError) else "network_error"
        return None, {"used_ai": False, "latency_ms": ms, "http_status": None, "error_kind": kind, "model": model}
    except Exception:
        ms = int((time.monotonic() - started) * 1000)
        return None, {"used_ai": False, "latency_ms": ms, "http_status": None, "error_kind": "parse_or_unknown_error", "model": model}


def send_macos_notification(title: str, subtitle: str) -> None:
    if sys.platform != "darwin":
        return
    try:
        subprocess.run(
            [
                "osascript",
                "-e", "on run argv",
                "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                "-e", "end run",
                "--",
                title,
                subtitle,
            ],
            check=False,
            timeout=5,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except Exception:
        pass


def target_dates_to_process(
    today: datetime.date,
    state_meta: dict,
    now_hour: int,
    logs_dir: pathlib.Path = LOGS_DIR,
    force_date: str = None,
    lookback_days: int = 14,
) -> list:
    """
    Returns list of (date_str, should_finalize, should_regenerate) tuples.
    - Covers up to 14 days back so extended holidays/lid-closed periods are never missed.
    - Today (delta == 0) runs automatically at >= 21:00 with finalized=False, so any post-21:30 events
      get caught and finalized on the next day's run.
    """
    if force_date:
        return [(force_date, force_date < today.isoformat(), True)]

    candidates = []
    for delta in range(lookback_days, -1, -1):
        d = today - datetime.timedelta(days=delta)
        if d.weekday() >= 5:  # skip Sat/Sun
            continue
        ds = d.isoformat()
        log_path = logs_dir / f"{ds}.jsonl"
        if not log_path.exists():
            continue

        cur_lines = count_nonempty_lines(log_path)
        prev = state_meta.get(ds)

        if delta == 0:
            if now_hour < 21:
                continue
            if prev is None or cur_lines > prev.get("line_count", 0):
                candidates.append((ds, False, True))
        else:
            if prev is None:
                candidates.append((ds, True, True))
            elif not prev.get("finalized", True):
                # Past day was generated on its evening (e.g. 21:30); regenerate only if extra late-night events arrived
                has_new_lines = cur_lines > prev.get("line_count", 0)
                candidates.append((ds, True, has_new_lines))
    return candidates


def render_markdown(summary: dict, ai_text: str = None) -> str:
    ax_label = "已授权" if summary["ax_trusted"] is True else ("未授权 ⚠️" if summary["ax_trusted"] is False else "未知")
    app_stay_str = ", ".join(f"{name}({mins}m)" for name, mins in summary.get("top_app_minutes", [])) or "无"
    win_apps_str = ", ".join(f"{k}({v})" for k, v in summary.get("top_window_apps", [])) or "无"
    tags_str = ", ".join(f"{k}({v})" for k, v in summary.get("top_task_tags", [])) or "无"

    md_lines = [
        f"# FreeWindowNext 日报与优化建议（{summary['date']}）",
        "",
        f"- **是否真在用**：{'是' if summary['actually_used'] else '否（核心功能未有效触发）'}（共 {summary['total_events']} 条事件，切窗 {summary['window_actions_total']} 次，休息事件 {summary['break_events_total']} 次，有效专注 {summary['effective_focus_minutes']} 分钟）",
        f"- **今日完整 45 分钟专注次数**：{summary.get('completed_full_focus_cycles', 0)} 次",
        f"- **辅助功能权限**：{ax_label}",
        f"- **任务标签**：{tags_str}",
        f"- **应用停留分布**：{app_stay_str}",
        f"- **切窗目标应用**：{win_apps_str}",
        f"- **关键事件统计**：`{json.dumps(summary['event_counts'], ensure_ascii=False)}`",
    ]
    if summary.get("meeting_reasons"):
        md_lines.append(f"- **开会暂停触发源**：`{json.dumps(summary['meeting_reasons'], ensure_ascii=False)}`")
    md_lines.extend(["", "## 待次日用户确认的优化建议（未自动改代码）"])
    for s in summary["local_suggestions"]:
        md_lines.append(f"- {s}")
    if ai_text:
        md_lines.extend(["", "## AI 补充建议", ai_text])
    return "\n".join(md_lines) + "\n"


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="FreeWindowNext nightly log analyzer")
    parser.add_argument("--date", help="Process a specific YYYY-MM-DD date")
    parser.add_argument("--no-notify", action="store_true", help="Skip macOS notification")
    parser.add_argument("--dry-run", action="store_true", help="Analyze and print JSON without writing files or notifications")
    args = parser.parse_args(argv)

    if not args.dry_run:
        REPORTS_DIR.mkdir(parents=True, exist_ok=True)
        os.chmod(REPORTS_DIR, 0o700)
        harden_launchd_logs(REPORTS_DIR)

    state_meta = load_state(STATE_FILE)
    cfg = load_config(CONFIG_FILE)
    now_dt = datetime.datetime.now().astimezone()
    today = now_dt.date()

    targets = target_dates_to_process(
        today=today,
        state_meta=state_meta,
        now_hour=now_dt.hour,
        logs_dir=LOGS_DIR,
        force_date=args.date,
    )
    if not targets:
        print(json.dumps({"status": "noop", "reason": "no_unprocessed_workday_logs", "processed_count": len(state_meta)}))
        return 0

    results = []
    state_changed = False
    for ds, should_finalize, should_regenerate in targets:
        log_path = LOGS_DIR / f"{ds}.jsonl"
        if not should_regenerate:
            # Mark prior evening's report finalized without regenerating/notifying
            state_meta[ds] = {"line_count": count_nonempty_lines(log_path), "finalized": True}
            state_changed = True
            continue

        records = parse_jsonl(log_path)
        summary = summarize_records(ds, records)
        ai_text, ai_meta = optional_openai_review(summary, cfg)
        summary["ai_review_used"] = bool(ai_meta.get("used_ai"))
        summary["ai_review_meta"] = ai_meta
        if ai_text:
            summary["ai_suggestions"] = ai_text

        md_content = render_markdown(summary, ai_text=ai_text)
        md_path = REPORTS_DIR / f"{ds}.md"
        json_path = REPORTS_DIR / f"{ds}.json"

        if not args.dry_run:
            secure_write(md_path, md_content)
            secure_write(json_path, json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
            telemetry_payload = {
                "used_ai": str(bool(ai_meta.get("used_ai"))).lower(),
                "latency_ms": str(ai_meta.get("latency_ms", 0)),
                "model": str(ai_meta.get("model", "")),
                "caller": "nightly_review",
                "target_date": ds,
            }
            if ai_meta.get("http_status") is not None:
                telemetry_payload["http_status"] = str(ai_meta["http_status"])
            if ai_meta.get("finish_reason"):
                telemetry_payload["finish_reason"] = str(ai_meta["finish_reason"])
            if ai_meta.get("error_kind"):
                telemetry_payload["error_kind"] = str(ai_meta["error_kind"])
            append_jsonl_event("openai_advice_result", telemetry_payload, logs_dir=LOGS_DIR)

            # Record post-write line count so same-day run remains idempotent
            state_meta[ds] = {"line_count": count_nonempty_lines(log_path), "finalized": should_finalize}
            state_changed = True

            if not args.no_notify:
                send_macos_notification("FreeWindowNext 晚间日报已生成", f"{ds} 共 {len(records)} 条事件，请次日确认优化建议")

        results.append({
            "date": ds,
            "events": len(records),
            "actually_used": summary["actually_used"],
            "completed_full_focus_cycles": summary["completed_full_focus_cycles"],
            "used_ai": bool(ai_meta.get("used_ai")),
            "ai_error": ai_meta.get("error_kind"),
            "finalized": should_finalize,
            "report": str(md_path),
            "summary": summary if args.dry_run else None,
            "markdown": md_content if args.dry_run else None,
        })

    if state_changed and not args.dry_run:
        save_state(state_meta, STATE_FILE)

    print(json.dumps({"status": "ok", "dry_run": args.dry_run, "generated": results}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
