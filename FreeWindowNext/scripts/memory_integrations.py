#!/usr/bin/env python3
"""
Read-only Memory Hub & Hindsight integration helpers for FreeWindowNext scripts.

Strict safety & isolation guarantees:
- Strictly READ-ONLY against Memory Hub state/tasks.json and Hindsight REST recall API.
- NEVER writes to Memory Hub, NEVER calls Hindsight `retain`, NEVER logs or prints tokens/raw private text.
- Explicit ProxyHandler({}) direct connection for localhost / 127.0.0.1 / ::1 / *.woa.com.
- Silent degradation on missing files, malformed JSON, connection refusal, HTTP errors, or 2.5s timeout.
"""

import datetime
import json
import os
import pathlib
import re
import socket
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Callable, Dict, List, Optional, Tuple

DEFAULT_MEMORY_HUB_TASKS_PATH = (
    pathlib.Path.home() / "Library" / "Application Support" / "MemoryHub" / "state" / "tasks.json"
)
DEFAULT_HINDSIGHT_BASE_URL = "http://127.0.0.1:18888"
DEFAULT_HINDSIGHT_BANK = "personal"
DEFAULT_HINDSIGHT_TIMEOUT_SECONDS = 2.5
DEFAULT_HINDSIGHT_MAX_TOKENS = 400
DEFAULT_HINDSIGHT_BUDGET = "low"

INACTIVE_TASK_STATUSES = {
    "CLOSED",
    "DONE",
    "COMPLETED",
    "ARCHIVED",
    "CANCELLED",
    "CANCELED",
}

_SECRET_PATTERNS = [
    (re.compile(r"sk-[A-Za-z0-9_\-]{8,}"), "[REDACTED]"),
    (re.compile(r"gh[pousr]_[A-Za-z0-9_]{10,}"), "[REDACTED]"),
    (re.compile(r"(?i)bearer\s+[A-Za-z0-9._\-]{8,}"), "Bearer [REDACTED]"),
    (re.compile(r"(?i)(token|api[_-]?key|secret|password|passwd|auth)\s*[:=]\s*[^\s&;,\"']{4,}"), r"\1=[REDACTED]"),
    (re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"), "[EMAIL]"),
    (re.compile(r"https?://[^\s)\]>\"']+"), "[URL]"),
    (re.compile(r"/Users/[^/\s]+"), "/Users/[USER]"),
    (re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b"), "[IP]"),
]

E2E_NOISE_APP_NAMES = {
    "e2e_helper",
    "fw_e2e_helper",
    "fw-e2e-helper",
}

E2E_NOISE_APP_FIELDS = (
    "app",
    "target_app",
    "front_app",
    "source_app",
    "from_app",
    "to_app",
)


def is_e2e_noise_app_name(name: Any) -> bool:
    if not name or not isinstance(name, str):
        return False
    lower = name.strip().lower()
    if not lower:
        return False
    if lower in E2E_NOISE_APP_NAMES:
        return True
    return lower.startswith(("e2e_helper", "fw-e2e-helper", "fw_e2e_helper"))


def is_e2e_noise_record(record: Any) -> bool:
    """Returns True when a JSONL event originates from E2E smoke test helpers (e.g. `e2e_helper`)."""
    if not isinstance(record, dict):
        return False
    tag = str(record.get("task_tag") or "").strip().lower()
    if tag in ("e2e_smoke", "e2e_helper") or is_e2e_noise_app_name(tag):
        return True
    payload = record.get("payload")
    if not isinstance(payload, dict):
        return False
    for field in E2E_NOISE_APP_FIELDS:
        if is_e2e_noise_app_name(payload.get(field)):
            return True
    source = str(payload.get("source") or "").strip().lower()
    if source in ("e2e_smoke", "e2e_helper"):
        return True
    context = str(payload.get("context") or "").strip().lower()
    if "e2e_helper" in context or "fw-e2e-helper" in context:
        return True
    return False


def filter_e2e_noise_records(records: List[dict]) -> Tuple[List[dict], int]:
    """Filters out synthetic E2E smoke test records; returns (clean_records, filtered_count)."""
    clean: List[dict] = []
    filtered = 0
    for rec in records:
        if is_e2e_noise_record(rec):
            filtered += 1
        else:
            clean.append(rec)
    return clean, filtered


def strip_e2e_noise_from_app_map(app_map: Dict[str, int]) -> Dict[str, int]:
    if not isinstance(app_map, dict):
        return {}
    return {
        str(k): int(v)
        for k, v in app_map.items()
        if not is_e2e_noise_app_name(k) and isinstance(v, (int, float)) and int(v) > 0
    }


def parse_app_switch_pairs(raw: Any) -> Dict[str, int]:
    """Parses aggregated `app_switch_pairs` JSON/dict (`\"AppA -> AppB\": count`), stripping E2E noise."""
    if not raw:
        return {}
    parsed: Any = raw
    if isinstance(raw, str):
        try:
            parsed = json.loads(raw)
        except Exception:
            return {}
    if not isinstance(parsed, dict):
        return {}
    clean: Dict[str, int] = {}
    for pair_key, val in parsed.items():
        try:
            cnt = int(float(val))
        except Exception:
            continue
        if cnt <= 0:
            continue
        pair_str = str(pair_key).strip()
        if not pair_str:
            continue
        parts = [p.strip() for p in pair_str.split("->")]
        if any(is_e2e_noise_app_name(p) for p in parts):
            continue
        clean[pair_str] = clean.get(pair_str, 0) + cnt
    return clean


def sanitize_text(text: Any, max_len: int = 120) -> str:
    if not text or not isinstance(text, str):
        return ""
    s = text.replace("\r", " ").replace("\n", " ").replace("\t", " ")
    for pat, repl in _SECRET_PATTERNS:
        s = pat.sub(repl, s)
    s = re.sub(r"\s+", " ", s).strip()
    if max_len > 0 and len(s) > max_len:
        s = s[:max_len].rstrip(" ，、,;；") + "…"
    return s


def should_bypass_proxy(url: str) -> bool:
    try:
        parsed = urllib.parse.urlparse(url)
        host = (parsed.hostname or "").strip().lower()
    except Exception:
        return False
    if not host:
        return False
    if host in ("127.0.0.1", "localhost", "::1"):
        return True
    if host == "woa.com" or host.endswith(".woa.com"):
        return True
    return False


def open_url_with_proxy_policy(
    req: urllib.request.Request,
    timeout: float,
    opener_factory: Optional[Callable[[], Any]] = None,
):
    """
    Opens `req` while explicitly bypassing system/environment HTTP proxies for
    localhost / 127.0.0.1 / ::1 / *.woa.com via ProxyHandler({}).
    """
    if opener_factory is not None:
        return opener_factory().open(req, timeout=timeout)
    if should_bypass_proxy(req.full_url):
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        return opener.open(req, timeout=timeout)
    return urllib.request.urlopen(req, timeout=timeout)


def resolve_memory_hub_tasks_path(tasks_file: Optional[pathlib.Path] = None) -> pathlib.Path:
    if tasks_file is not None:
        return pathlib.Path(tasks_file)
    override = (os.environ.get("FREEWINDOW_MEMORY_HUB_TASKS_PATH") or "").strip()
    if override:
        return pathlib.Path(override).expanduser()
    return DEFAULT_MEMORY_HUB_TASKS_PATH


def _load_focus_rules(tasks_path: pathlib.Path, today_iso: Optional[str] = None) -> List[dict]:
    root = tasks_path.parent.parent
    candidates = [
        root / "app" / "memory_hub" / "task_rules.json",
        root / "config" / "task-rules.json",
    ]
    today = today_iso or datetime.datetime.now().astimezone().date().isoformat()
    rules: List[dict] = []
    for p in candidates:
        try:
            if not p.exists():
                continue
            raw = json.loads(p.read_text(encoding="utf-8"))
            if not isinstance(raw, dict):
                continue
            focus_list = raw.get("focus")
            if not isinstance(focus_list, list):
                continue
            for item in focus_list:
                if not isinstance(item, dict):
                    continue
                status = str(item.get("status") or "").strip().lower()
                if not status:
                    continue
                effective_on = str(item.get("effective_on") or "").strip()
                expires_on = str(item.get("expires_on") or "").strip()
                if effective_on and today < effective_on:
                    continue
                if expires_on and today > expires_on:
                    continue
                rules.append({
                    "status": status,
                    "ids": [str(x).strip().lower() for x in (item.get("ids") or []) if str(x).strip()],
                    "match": [str(x).strip().lower() for x in (item.get("match") or []) if str(x).strip()],
                })
        except Exception:
            continue
    return rules


def _resolve_personal_focus(
    task_id: str,
    title: str,
    project: str,
    aliases: List[str],
    inline_focus: Any,
    rules: List[dict],
) -> Optional[str]:
    if isinstance(inline_focus, bool):
        return "priority" if inline_focus else None
    if isinstance(inline_focus, str) and inline_focus.strip():
        return inline_focus.strip().lower()

    haystack = " ".join([task_id, title, project] + aliases).lower()
    tid_lower = task_id.lower()
    for rule in rules:
        if tid_lower in rule["ids"] or any(m in haystack for m in rule["match"]):
            return rule["status"]
    return None


def _parse_task_items(raw: Any) -> List[Tuple[str, dict]]:
    items: List[Tuple[str, dict]] = []
    if isinstance(raw, dict):
        if isinstance(raw.get("tasks"), list):
            for entry in raw["tasks"]:
                if isinstance(entry, dict):
                    tid = str(entry.get("id") or "").strip()
                    if tid:
                        items.append((tid, entry))
        elif isinstance(raw.get("tasks"), dict):
            for k, v in raw["tasks"].items():
                if isinstance(v, dict):
                    tid = str(v.get("id") or k).strip()
                    if tid:
                        items.append((tid, v))
        else:
            for k, v in raw.items():
                if isinstance(v, dict):
                    tid = str(v.get("id") or k).strip()
                    if tid:
                        items.append((tid, v))
    elif isinstance(raw, list):
        for entry in raw:
            if isinstance(entry, dict):
                tid = str(entry.get("id") or "").strip()
                if tid:
                    items.append((tid, entry))
    return items


DEFAULT_MAX_TASK_AGE_DAYS = 14
DEFAULT_OVERDUE_GRACE_DAYS = 7

_FULL_DATE_RE = re.compile(r"^(20\d{2})-(\d{2})-(\d{2})(?:$|[T\s])")
_PURE_TIME_RE = re.compile(r"^\d{1,2}:\d{2}(?::\d{2})?$")
_MONTH_DAY_RE = re.compile(r"^(\d{1,2})-(\d{1,2})(?:\s+(\d{1,2}):(\d{2}))?$")


def _parse_full_date(raw: Any) -> Optional[datetime.date]:
    if not raw or not isinstance(raw, str):
        return None
    s = raw.strip()
    if not s:
        return None
    m = _FULL_DATE_RE.match(s)
    if not m:
        return None
    try:
        return datetime.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    except ValueError:
        return None


def _parse_month_day(
    raw: Any,
    anchor_date: Optional[datetime.date],
    reference_date: datetime.date,
    allow_future_roll_forward: bool = False,
) -> Optional[datetime.date]:
    if not raw or not isinstance(raw, str):
        return None
    s = raw.strip()
    if not s or _PURE_TIME_RE.match(s):
        return None
    m = _MONTH_DAY_RE.match(s)
    if not m:
        return None
    month = int(m.group(1))
    day = int(m.group(2))
    base_year = (anchor_date or reference_date).year
    try:
        cand = datetime.date(base_year, month, day)
    except ValueError:
        return None
    if allow_future_roll_forward:
        if anchor_date is not None and (anchor_date - cand).days > 180:
            try:
                cand = datetime.date(base_year + 1, month, day)
            except ValueError:
                pass
    else:
        if (cand - reference_date).days > 30:
            try:
                cand = datetime.date(base_year - 1, month, day)
            except ValueError:
                pass
    return cand


def resolve_task_effective_date(
    updated_at: Any,
    source_day: Any = None,
    first_seen: Any = None,
    derived_day: Any = None,
    reference_date: Optional[datetime.date] = None,
) -> Optional[datetime.date]:
    ref = reference_date or datetime.datetime.now().astimezone().date()
    d_derived = _parse_full_date(derived_day)
    d_source = _parse_full_date(source_day)
    d_first = _parse_full_date(first_seen)
    anchor = d_derived or d_source or d_first

    d_upd = _parse_full_date(updated_at)
    if d_upd is None:
        d_upd = _parse_month_day(updated_at, anchor_date=anchor, reference_date=ref, allow_future_roll_forward=False)
    if d_upd is not None and (d_upd - ref).days > 2:
        d_upd = None

    valid = [d for d in (d_derived, d_upd, d_source, d_first) if d is not None]
    return max(valid) if valid else None


def resolve_task_due_date(
    raw_due: Any,
    anchor_date: Optional[datetime.date],
    reference_date: Optional[datetime.date] = None,
) -> Optional[datetime.date]:
    ref = reference_date or datetime.datetime.now().astimezone().date()
    d_full = _parse_full_date(raw_due)
    if d_full is not None:
        return d_full
    return _parse_month_day(raw_due, anchor_date=anchor_date, reference_date=ref, allow_future_roll_forward=True)


def is_task_fresh(
    effective_date: Optional[datetime.date],
    due_date: Optional[datetime.date] = None,
    reference_date: Optional[datetime.date] = None,
    max_age_days: int = DEFAULT_MAX_TASK_AGE_DAYS,
    overdue_grace_days: int = DEFAULT_OVERDUE_GRACE_DAYS,
) -> bool:
    if effective_date is None:
        return False
    ref = reference_date or datetime.datetime.now().astimezone().date()
    age_days = max(0, (ref - effective_date).days)
    if age_days > max(1, int(max_age_days)):
        return False
    if due_date is not None:
        overdue_days = (ref - due_date).days
        if overdue_days > int(overdue_grace_days) and effective_date <= due_date + datetime.timedelta(days=1):
            return False
    return True


def _extract_lead_clause(raw: Any, max_len: int = 30) -> str:
    cleaned = sanitize_text(raw, max_len=100)
    if not cleaned:
        return ""
    for delim in ("；", ";", "。", "，", ","):
        if delim in cleaned:
            head = cleaned.split(delim, 1)[0].strip()
            if 4 <= len(head) <= max_len:
                return head
    return sanitize_text(cleaned, max_len=max_len)


def load_memory_hub_task_index(
    tasks_file: Optional[pathlib.Path] = None,
    reference_date: Optional[datetime.date] = None,
) -> Dict[str, dict]:
    """
    Loads all tasks (including closed ones) keyed by canonical task ID for bill resolution.
    Silently returns {} on missing file, permission errors, or invalid JSON.
    """
    path = resolve_memory_hub_tasks_path(tasks_file)
    try:
        if not path.exists() or not path.is_file():
            return {}
        raw = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return {}

    ref = reference_date or datetime.datetime.now().astimezone().date()
    rules = _load_focus_rules(path, today_iso=ref.isoformat())
    index: Dict[str, dict] = {}
    for tid, obj in _parse_task_items(raw):
        title = sanitize_text(obj.get("title") or tid, max_len=60)
        if not title:
            continue
        project_key = str(obj.get("project") or "").strip()
        project_label = sanitize_text(obj.get("project_label") or project_key, max_len=40)
        status = str(obj.get("status") or "OPEN").strip().upper()
        next_step = sanitize_text(obj.get("next_step") or "", max_len=120) or None
        aliases = [
            sanitize_text(a, max_len=40)
            for a in (obj.get("aliases") or [])
            if isinstance(a, str) and a.strip()
        ]
        raw_updated_at = str(obj.get("updated_at") or "").strip()
        source_day = str(obj.get("source_day") or "").strip()
        first_seen = str(obj.get("first_seen") or "").strip()
        raw_due = str(obj.get("due_date") or obj.get("due") or obj.get("due_on") or "").strip()
        closed_on = str(obj.get("closed_on") or "").strip()
        raw_priority = str(obj.get("priority") or "").strip().lower()
        personal_focus = _resolve_personal_focus(
            tid, title, project_label or project_key, aliases, obj.get("personal_focus"), rules
        )
        eff_date = resolve_task_effective_date(
            updated_at=raw_updated_at,
            source_day=source_day,
            first_seen=first_seen,
            reference_date=ref,
        )
        due_date = resolve_task_due_date(raw_due, anchor_date=eff_date, reference_date=ref)
        eff_iso = eff_date.isoformat() if eff_date else ""
        canonical_updated = raw_updated_at if _parse_full_date(raw_updated_at) else (eff_iso or source_day or first_seen)
        index[tid] = {
            "id": tid,
            "title": title,
            "project": project_label or project_key,
            "project_key": project_key,
            "status": status,
            "closed_on": closed_on,
            "priority": raw_priority,
            "next_step": next_step,
            "aliases": aliases,
            "updated_at": canonical_updated,
            "raw_updated_at": raw_updated_at,
            "source_day": source_day,
            "first_seen": first_seen,
            "due": raw_due,
            "effective_date": eff_iso,
            "is_fresh": is_task_fresh(eff_date, due_date=due_date, reference_date=ref),
            "personal_focus": personal_focus,
        }
    return index


def load_memory_hub_derived_tasks(
    tasks_file: Optional[pathlib.Path] = None,
    reference_date: Optional[datetime.date] = None,
    lookback_days: int = 7,
    max_workdays: int = 2,
    task_index: Optional[Dict[str, dict]] = None,
) -> List[dict]:
    """
    Strictly read-only loader for `<MemoryHub>/state/derived/YYYY-MM-DD.json`.
    Scans recent days in reverse order, skipping weekend / insufficient_evidence empty shells,
    and extracts `priorities`, `candidates`, `blockers`, and `task_observations`.
    """
    path = resolve_memory_hub_tasks_path(tasks_file)
    derived_dir = path.parent / "derived"
    if not derived_dir.exists() or not derived_dir.is_dir():
        return []

    ref = reference_date or datetime.datetime.now().astimezone().date()
    rules = _load_focus_rules(path, today_iso=ref.isoformat())
    idx = task_index if task_index is not None else load_memory_hub_task_index(tasks_file=path, reference_date=ref)

    results: List[dict] = []
    seen_ids = set()
    seen_titles = set()
    valid_days = 0

    for offset in range(max(1, min(14, int(lookback_days)))):
        day_iso = (ref - datetime.timedelta(days=offset)).isoformat()
        fpath = derived_dir / f"{day_iso}.json"
        if not fpath.exists() or not fpath.is_file():
            continue
        try:
            root = json.loads(fpath.read_text(encoding="utf-8"))
        except Exception:
            continue
        if not isinstance(root, dict):
            continue
        if str(root.get("reasoning_effort") or "").strip().lower() == "insufficient_evidence":
            continue
        res = root.get("result")
        if not isinstance(res, dict):
            continue

        priorities = res.get("priorities") if isinstance(res.get("priorities"), list) else []
        candidates = res.get("candidates") if isinstance(res.get("candidates"), list) else []
        blockers = res.get("blockers") if isinstance(res.get("blockers"), list) else []
        observations = res.get("task_observations") if isinstance(res.get("task_observations"), list) else []
        if not (priorities or candidates or blockers or observations):
            continue

        obs_by_id: Dict[str, str] = {}
        for ob in observations:
            if isinstance(ob, dict):
                tid = str(ob.get("task_id") or "").strip()
                txt = sanitize_text(ob.get("text") or "", max_len=120)
                if tid and txt and tid not in obs_by_id:
                    obs_by_id[tid] = txt

        added_today = 0

        def _is_closed_or_excluded(tid: str, title: str, meta: Optional[dict]) -> bool:
            if meta is not None:
                if meta.get("status") in INACTIVE_TASK_STATUSES or meta.get("closed_on"):
                    return True
                if meta.get("personal_focus") == "excluded":
                    return True
            rf = _resolve_personal_focus(tid, title, (meta or {}).get("project", ""), (meta or {}).get("aliases", []), None, rules)
            return rf == "excluded"

        def _resolve_title(tid: str, meta: Optional[dict], next_step: str, obs: str, why: str) -> str:
            if meta and meta.get("title") and meta.get("is_fresh"):
                return meta["title"]
            for candidate_text in (next_step, obs):
                if candidate_text:
                    lead = _extract_lead_clause(candidate_text, max_len=30)
                    if len(lead) >= 4:
                        return lead
            if meta and meta.get("title"):
                return meta["title"]
            return _extract_lead_clause(why, max_len=30) or tid

        for item in priorities:
            if not isinstance(item, dict):
                continue
            tid = str(item.get("task_id") or "").strip()
            if not tid or tid in seen_ids:
                continue
            meta = idx.get(tid)
            ns = sanitize_text(item.get("next_step") or "", max_len=120)
            why = sanitize_text(item.get("why") or "", max_len=120)
            obs = obs_by_id.get(tid, "")
            title = _resolve_title(tid, meta, ns, obs, why)
            if not title or _is_closed_or_excluded(tid, title, meta):
                continue
            seen_ids.add(tid)
            seen_titles.add(title.lower())
            results.append({
                "id": tid,
                "title": title,
                "project": (meta or {}).get("project", ""),
                "project_key": (meta or {}).get("project_key", ""),
                "status": "OPEN",
                "closed_on": "",
                "priority": "p0",
                "next_step": ns or obs or why or None,
                "aliases": (meta or {}).get("aliases", []),
                "updated_at": day_iso,
                "source_day": day_iso,
                "effective_date": day_iso,
                "is_fresh": True,
                "personal_focus": "priority",
                "derived_kind": "priority",
                "derived_day": day_iso,
            })
            added_today += 1

        for item in candidates:
            if not isinstance(item, dict):
                continue
            title = sanitize_text(item.get("title") or "", max_len=60)
            if not title or title.lower() in seen_titles:
                continue
            norm = re.sub(r"\W+", "", title.lower())[:24]
            cid = f"derived-cand:{norm}"
            if cid in seen_ids or _is_closed_or_excluded(cid, title, None):
                continue
            seen_ids.add(cid)
            seen_titles.add(title.lower())
            ns = sanitize_text(item.get("next_step") or "", max_len=120) or None
            results.append({
                "id": cid,
                "title": title,
                "project": "",
                "project_key": "",
                "status": "OPEN",
                "closed_on": "",
                "priority": "p1",
                "next_step": ns,
                "aliases": [title],
                "updated_at": day_iso,
                "source_day": day_iso,
                "effective_date": day_iso,
                "is_fresh": True,
                "personal_focus": None,
                "derived_kind": "candidate",
                "derived_day": day_iso,
            })
            added_today += 1

        for item in blockers:
            if not isinstance(item, dict):
                continue
            raw_txt = sanitize_text(item.get("text") or "", max_len=120)
            if not raw_txt:
                continue
            title = _extract_lead_clause(raw_txt, max_len=28)
            if len(title) < 3 or title.lower() in seen_titles:
                continue
            norm = re.sub(r"\W+", "", title.lower())[:24]
            bid = f"derived-blocker:{norm}"
            if bid in seen_ids or _is_closed_or_excluded(bid, title, None):
                continue
            seen_ids.add(bid)
            seen_titles.add(title.lower())
            results.append({
                "id": bid,
                "title": title,
                "project": "",
                "project_key": "",
                "status": "BLOCKED",
                "closed_on": "",
                "priority": "p1",
                "next_step": raw_txt if raw_txt != title else None,
                "aliases": [title],
                "updated_at": day_iso,
                "source_day": day_iso,
                "effective_date": day_iso,
                "is_fresh": True,
                "personal_focus": None,
                "derived_kind": "blocker",
                "derived_day": day_iso,
            })
            added_today += 1

        for ob in observations:
            if not isinstance(ob, dict):
                continue
            tid = str(ob.get("task_id") or "").strip()
            txt = sanitize_text(ob.get("text") or "", max_len=120)
            if not tid or not txt or tid in seen_ids:
                continue
            meta = idx.get(tid)
            title = _resolve_title(tid, meta, "", txt, "")
            if not title or _is_closed_or_excluded(tid, title, meta):
                continue
            seen_ids.add(tid)
            seen_titles.add(title.lower())
            results.append({
                "id": tid,
                "title": title,
                "project": (meta or {}).get("project", ""),
                "project_key": (meta or {}).get("project_key", ""),
                "status": "OPEN",
                "closed_on": "",
                "priority": "p2",
                "next_step": txt,
                "aliases": (meta or {}).get("aliases", []),
                "updated_at": day_iso,
                "source_day": day_iso,
                "effective_date": day_iso,
                "is_fresh": True,
                "personal_focus": (meta or {}).get("personal_focus"),
                "derived_kind": "observation",
                "derived_day": day_iso,
            })
            added_today += 1

        if added_today > 0:
            valid_days += 1
            if len(results) >= 4 or valid_days >= max(1, int(max_workdays)):
                break

    return results


HIGH_PRIORITY_VALUES = {"p0", "p1", "high", "urgent", "critical", "1", "0"}
FOCUS_PRIORITY_VALUES = {"priority", "high", "focus", "active"}


def load_memory_hub_tasks(
    tasks_file: Optional[pathlib.Path] = None,
    limit: int = 30,
    reference_date: Optional[datetime.date] = None,
    max_age_days: int = DEFAULT_MAX_TASK_AGE_DAYS,
    include_derived: bool = True,
) -> List[dict]:
    """
    Loads fresh active Memory Hub tasks (hard 14-day TTL, excluding closed/archived/excluded),
    merged with recent `state/derived/YYYY-MM-DD.json` items (`priorities`, `candidates`,
    `blockers`, `task_observations`), ranked by:
    personal_focus priority -> explicit high priority -> effective_date desc -> BLOCKED -> id asc.
    """
    ref = reference_date or datetime.datetime.now().astimezone().date()
    index = load_memory_hub_task_index(tasks_file=tasks_file, reference_date=ref)

    fresh_by_id: Dict[str, dict] = {}
    for tid, item in index.items():
        if item["status"] in INACTIVE_TASK_STATUSES:
            continue
        if item.get("closed_on") or item.get("personal_focus") == "excluded":
            continue
        eff_date = _parse_full_date(item.get("effective_date"))
        due_date = resolve_task_due_date(item.get("due"), anchor_date=eff_date, reference_date=ref)
        if not is_task_fresh(eff_date, due_date=due_date, reference_date=ref, max_age_days=max_age_days):
            continue
        fresh_by_id[tid] = item

    merged: List[dict] = []
    merged_ids = set()

    if include_derived:
        derived_items = load_memory_hub_derived_tasks(
            tasks_file=tasks_file,
            reference_date=ref,
            lookback_days=7,
            max_workdays=2,
            task_index=index,
        )
        for ditem in derived_items:
            tid = ditem["id"]
            if tid in fresh_by_id:
                existing = dict(fresh_by_id[tid])
                existing["next_step"] = ditem.get("next_step") or existing.get("next_step")
                existing["derived_kind"] = ditem.get("derived_kind")
                existing["derived_day"] = ditem.get("derived_day")
                newer_iso = max(existing.get("effective_date") or "", ditem.get("effective_date") or "")
                if newer_iso:
                    existing["effective_date"] = newer_iso
                    existing["updated_at"] = newer_iso
                if not existing.get("personal_focus") and ditem.get("personal_focus"):
                    existing["personal_focus"] = ditem["personal_focus"]
                if not existing.get("priority") and ditem.get("priority"):
                    existing["priority"] = ditem["priority"]
                merged.append(existing)
                merged_ids.add(tid)
            else:
                merged.append(ditem)
                merged_ids.add(tid)

    for tid, item in fresh_by_id.items():
        if tid not in merged_ids:
            merged.append(item)
            merged_ids.add(tid)

    if not merged:
        return []

    def sort_key(item: dict):
        pf = str(item.get("personal_focus") or "").strip().lower()
        is_focus = 0 if pf in FOCUS_PRIORITY_VALUES else 1
        prio = str(item.get("priority") or "").strip().lower()
        is_high_prio = 0 if prio in HIGH_PRIORITY_VALUES else 1
        is_blocked = 0 if item.get("status") == "BLOCKED" else 1
        return (is_focus, is_high_prio, is_blocked)

    merged.sort(key=lambda x: x["id"])
    merged.sort(key=lambda x: (x.get("effective_date") or "", x.get("updated_at") or ""), reverse=True)
    merged.sort(key=sort_key)
    return merged[: max(1, int(limit))]


def build_memory_hub_fallback_queries(
    tasks_file: Optional[pathlib.Path] = None,
    max_queries: int = 2,
) -> List[Tuple[str, str]]:
    """
    Builds up to `max_queries` sanitized Hindsight recall `(topic, query)` pairs
    from top active Memory Hub tasks (prioritizing personal_focus / high priority / most recent).
    Strictly read-only; returns [] when Memory Hub is absent or empty.
    """
    target = max(1, int(max_queries))
    tasks = load_memory_hub_tasks(tasks_file=tasks_file, limit=max(6, target * 3))
    if not tasks:
        return []

    queries: List[Tuple[str, str]] = []
    seen = set()
    for task in tasks:
        title = sanitize_text(task.get("title") or "", max_len=48)
        project = sanitize_text(task.get("project") or "", max_len=32)
        if not title and not project:
            continue
        if project and title and project.lower() not in title.lower():
            topic = sanitize_text(f"{project} {title}", max_len=56)
        else:
            topic = title or project
        key = topic.lower()
        if not topic or key in seen:
            continue
        seen.add(key)
        queries.append((topic, f"{topic} 近期进展 下一步 阻塞"))
        if len(queries) >= target:
            break
    return queries


def resolve_hindsight_config(
    cfg: Optional[dict] = None,
    env: Optional[Dict[str, str]] = None,
    config_paths: Optional[List[pathlib.Path]] = None,
) -> dict:
    """
    Resolves read-only Hindsight REST recall settings without ever mutating external files
    or returning secrets in telemetry.
    Priority: env -> FreeWindowNext config -> ~/.hindsight/coding-agent.json -> ~/.hindsight/cursor.json -> defaults.
    """
    e = env if env is not None else os.environ
    app_cfg = cfg if isinstance(cfg, dict) else {}

    enabled = True
    if str(e.get("HINDSIGHT_DISABLED") or "").strip().lower() in ("1", "true", "yes"):
        enabled = False
    elif app_cfg.get("hindsightRecallEnabled") is False:
        enabled = False

    base_url = (e.get("HINDSIGHT_BASE_URL") or "").strip() or (app_cfg.get("hindsightBaseURL") or "").strip()
    bank = (e.get("HINDSIGHT_BANK") or "").strip() or (app_cfg.get("hindsightBank") or "").strip()
    token = (e.get("HINDSIGHT_API_TOKEN") or "").strip()

    paths = config_paths if config_paths is not None else [
        pathlib.Path.home() / ".hindsight" / "coding-agent.json",
        pathlib.Path.home() / ".hindsight" / "cursor.json",
    ]
    for p in paths:
        if base_url and bank and token:
            break
        try:
            if not p.exists():
                continue
            parsed = json.loads(p.read_text(encoding="utf-8"))
            if not isinstance(parsed, dict):
                continue
            if not base_url:
                base_url = str(parsed.get("apiUrl") or parsed.get("hindsightApiUrl") or "").strip()
            if not bank:
                bank = str(parsed.get("bankId") or "").strip()
            if not token:
                token = str(parsed.get("apiToken") or parsed.get("hindsightApiToken") or "").strip()
        except Exception:
            continue

    base_url = (base_url or DEFAULT_HINDSIGHT_BASE_URL).rstrip("/")
    bank = bank or DEFAULT_HINDSIGHT_BANK

    timeout_seconds = DEFAULT_HINDSIGHT_TIMEOUT_SECONDS
    raw_timeout = (e.get("HINDSIGHT_TIMEOUT_SECONDS") or "").strip()
    if raw_timeout:
        try:
            val = float(raw_timeout)
            if 0.2 <= val <= 30.0:
                timeout_seconds = val
        except ValueError:
            pass

    return {
        "enabled": enabled,
        "base_url": base_url,
        "bank": bank,
        "token": token,
        "timeout_seconds": timeout_seconds,
    }


def recall_hindsight(
    query: str,
    cfg: Optional[dict] = None,
    timeout: Optional[float] = None,
    max_tokens: int = DEFAULT_HINDSIGHT_MAX_TOKENS,
    max_snippets: int = 3,
    budget: str = DEFAULT_HINDSIGHT_BUDGET,
    env: Optional[Dict[str, str]] = None,
    config_paths: Optional[List[pathlib.Path]] = None,
    opener_factory: Optional[Callable[[], Any]] = None,
) -> Tuple[List[str], dict]:
    """
    Strictly read-only Hindsight REST recall (`POST /v1/default/banks/{bank}/memories/recall`).
    NEVER calls `retain`. Returns `(sanitized_snippets, sanitized_meta)`.
    """
    started = time.monotonic()
    hs_cfg = resolve_hindsight_config(cfg=cfg, env=env, config_paths=config_paths)
    if not hs_cfg["enabled"]:
        return [], {
            "hindsight_used": False,
            "hindsight_latency_ms": 0,
            "hindsight_hits": 0,
            "hindsight_http_status": None,
            "hindsight_error_kind": "disabled",
        }

    clean_query = sanitize_text(query, max_len=160)
    if not clean_query:
        return [], {
            "hindsight_used": False,
            "hindsight_latency_ms": 0,
            "hindsight_hits": 0,
            "hindsight_http_status": None,
            "hindsight_error_kind": "empty_query",
        }

    effective_timeout = float(timeout) if timeout is not None else float(hs_cfg["timeout_seconds"])
    encoded_bank = urllib.parse.quote(hs_cfg["bank"], safe="")
    url = f"{hs_cfg['base_url']}/v1/default/banks/{encoded_bank}/memories/recall"

    body = {
        "query": clean_query,
        "types": ["experience", "observation"],
        "budget": budget,
        "max_tokens": int(max_tokens),
    }
    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json",
    }
    if hs_cfg["token"]:
        headers["Authorization"] = f"Bearer {hs_cfg['token']}"

    req = urllib.request.Request(
        url,
        data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
        headers=headers,
        method="POST",
    )

    try:
        # Always bypass system proxy for Hindsight REST recall
        if opener_factory is not None:
            opener = opener_factory()
        else:
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(req, timeout=effective_timeout) as resp:
            status = getattr(resp, "status", 200)
            ms = int((time.monotonic() - started) * 1000)
            if not (200 <= int(status) < 300):
                return [], {
                    "hindsight_used": False,
                    "hindsight_latency_ms": ms,
                    "hindsight_hits": 0,
                    "hindsight_http_status": int(status),
                    "hindsight_error_kind": f"http_{status}",
                }
            parsed = json.loads(resp.read().decode("utf-8"))
            results = parsed.get("results") if isinstance(parsed, dict) else None
            if not isinstance(results, list):
                return [], {
                    "hindsight_used": False,
                    "hindsight_latency_ms": ms,
                    "hindsight_hits": 0,
                    "hindsight_http_status": int(status),
                    "hindsight_error_kind": "parse_error",
                }
            snippets: List[str] = []
            seen = set()
            for item in results:
                if not isinstance(item, dict):
                    continue
                raw_text = item.get("text") or ""
                clean = sanitize_text(raw_text, max_len=140)
                if clean and clean not in seen:
                    seen.add(clean)
                    snippets.append(clean)
                if len(snippets) >= max(1, int(max_snippets)):
                    break
            return snippets, {
                "hindsight_used": len(snippets) > 0,
                "hindsight_latency_ms": ms,
                "hindsight_hits": len(snippets),
                "hindsight_http_status": int(status),
                "hindsight_error_kind": None if snippets else "empty_results",
            }
    except urllib.error.HTTPError as e:
        ms = int((time.monotonic() - started) * 1000)
        kind = "http_auth" if e.code in (401, 403) else ("http_rate_limit" if e.code == 429 else f"http_{e.code}")
        return [], {
            "hindsight_used": False,
            "hindsight_latency_ms": ms,
            "hindsight_hits": 0,
            "hindsight_http_status": e.code,
            "hindsight_error_kind": kind,
        }
    except (TimeoutError, socket.timeout):
        ms = int((time.monotonic() - started) * 1000)
        return [], {
            "hindsight_used": False,
            "hindsight_latency_ms": ms,
            "hindsight_hits": 0,
            "hindsight_http_status": None,
            "hindsight_error_kind": "timeout",
        }
    except urllib.error.URLError as e:
        ms = int((time.monotonic() - started) * 1000)
        reason_str = str(getattr(e, "reason", "") or "").lower()
        kind = "timeout" if (isinstance(e.reason, (TimeoutError, socket.timeout)) or "timed out" in reason_str) else "network_error"
        return [], {
            "hindsight_used": False,
            "hindsight_latency_ms": ms,
            "hindsight_hits": 0,
            "hindsight_http_status": None,
            "hindsight_error_kind": kind,
        }
    except Exception:
        ms = int((time.monotonic() - started) * 1000)
        return [], {
            "hindsight_used": False,
            "hindsight_latency_ms": ms,
            "hindsight_hits": 0,
            "hindsight_http_status": None,
            "hindsight_error_kind": "parse_or_unknown_error",
        }
