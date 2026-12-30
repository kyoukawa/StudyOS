#!/usr/bin/env python3
"""StudyUI v2 handout compiler CLI (pure Python 3 stdlib).

Compiles Markdown (.md) or LaTeX (.tex) study handouts into validated
`.studyui.json` schema v2 documents with interactive callouts, collapsible
sections, formulas, steps, checklists, quizzes, cloze blanks, self-score
stepper, Apple Pencil note area, and `jumpToPage` navigation anchors.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import sys
from typing import Any

VALID_COLOR_TOKENS = frozenset({
    "background", "surface", "muted", "accent", "success",
    "warning", "danger", "ink", "secondary", "clear",
})
VALID_ACTION_TYPES = frozenset({
    "setState", "toggleState", "jumpToAnchor", "jumpToPage",
    "openURL", "copyText", "resetState", "triggerAI",
})

_MD_HEADING_RE = re.compile(r"^(#{1,4})\s+(.+?)\s*$")
_MD_CHECKLIST_RE = re.compile(r"^[-*]\s+\[([ xX])\]\s+(.+?)\s*$")
_MD_ORDERED_RE = re.compile(r"^(\d+)[\.、)]\s+(.+?)\s*$")
_MD_UNORDERED_RE = re.compile(r"^[-*+]\s+(.+?)\s*$")
_MD_CALLOUT_TAG_RE = re.compile(r"^\[!(TIP|WARNING|IMPORTANT|NOTE|CAUTION)\]\s*(.*)$", re.IGNORECASE)
_MD_QUIZ_OPTION_RE = re.compile(r"^([A-F])[\.、．\)）]\s*(.+?)\s*$")
_MD_QUIZ_ANSWER_RE = re.compile(r"^(?:答案|Answer)\s*[:：]\s*([A-F])\b", re.IGNORECASE)
_MD_QUIZ_EXPLAIN_RE = re.compile(r"^(?:解析|Explanation)\s*[:：]\s*(.+)$", re.IGNORECASE)
_MD_HR_RE = re.compile(r"^(?:-{3,}|\*{3,}|_{3,})$")
_MD_TABLE_SEP_RE = re.compile(r"^\|?[\s:\-|]+\|[\s:\-|]*$")

_TEX_CMD_RE = re.compile(r"\\(title|section|subsection|subsubsection)\*?\{([^{}]+)\}")
_TEX_ENV_START_RE = re.compile(r"\\begin\{(equation\*?|align\*?|gather\*?|itemize|enumerate|quote|callout|theorem|proof|solution|problem|exercise|example)\}")
_TEX_INLINE_FORMAT_RE = re.compile(r"\\(?:textbf|textit|emph|underline|texttt)\{([^{}]*)\}")
_TEX_ITEM_RE = re.compile(r"\\item\b(?:\[[^\]]*\])?\s*")
_TEX_COMMENT_RE = re.compile(r"(?<!\\)%.*$")


def _slug_id(seed: str, page: int | None = None) -> str:
    ascii_part = re.sub(r"[^a-zA-Z0-9]+", "-", seed).strip("-").lower()[:24]
    digest = hashlib.sha256(seed.encode("utf-8")).hexdigest()[:8]
    base = f"{ascii_part}-{digest}" if ascii_part else f"card-{digest}"
    return f"{base}-p{page}" if page is not None else base


def _strip_tex_inline(text: str) -> str:
    out = text.strip()
    for _ in range(3):
        updated = _TEX_INLINE_FORMAT_RE.sub(r"\1", out)
        if updated == out:
            break
        out = updated
    out = out.replace(r"\%", "%").replace(r"\&", "&").replace(r"\_", "_").replace(r"\#", "#")
    out = out.replace("\\\\", "\n").strip()
    return out


def _split_md_table_row(line: str) -> list[str]:
    stripped = line.strip()
    if stripped.startswith("|"):
        stripped = stripped[1:]
    if stripped.endswith("|"):
        stripped = stripped[:-1]
    return [cell.strip() for cell in stripped.split("|")]


def _make_base_envelope(
    *,
    card_id: str,
    title: str,
    children: list[dict[str, Any]],
    target_key: str | None,
    target_page: int | None,
    revision: int,
    state: dict[str, Any] | None = None,
) -> dict[str, Any]:
    doc: dict[str, Any] = {
        "schemaVersion": 2,
        "id": card_id,
        "type": "vstack",
        "title": title,
        "revision": max(1, int(revision)),
        "updatedAt": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
        "state": state if state is not None else {"selfScore": 0},
        "children": children,
    }
    if target_key:
        doc["targetDocument"] = target_key
        doc["targetDocumentKey"] = target_key
    if target_page is not None:
        doc["targetPage"] = max(1, int(target_page))
    return doc


def _append_standard_footer(
    children: list[dict[str, Any]],
    card_id: str,
    target_page: int | None,
) -> None:
    if target_page is not None:
        jump_btn = {
            "id": f"{card_id}-jump",
            "type": "button",
            "title": f"跳回原页 P{target_page}",
            "icon": "arrow.uturn.backward.circle",
            "variant": "secondary",
            "actions": [
                {
                    "type": "jumpToPage",
                    "page": target_page,
                    "pageIndex": target_page - 1,
                }
            ],
        }
        children.insert(1 if children else 0, jump_btn)

    children.append({
        "id": f"{card_id}-score",
        "type": "stepper",
        "title": "掌握度自评",
        "bind": "selfScore",
        "value": 0,
        "min": 0,
        "max": 10,
        "step": 1,
        "unit": "分",
    })
    children.append({
        "id": f"{card_id}-note",
        "type": "noteArea",
        "title": "随堂演算与批注",
        "placeholder": "在此用 Apple Pencil 推导、圈画易错点…",
        "noteHeight": 160,
    })


def compile_markdown(
    source: str,
    *,
    title: str | None = None,
    target_key: str | None = None,
    target_page: int | None = None,
    revision: int = 1,
    source_name: str = "handout.md",
) -> dict[str, Any]:
    """Compile a Markdown handout into a StudyUI v2 JSON dict."""
    lines = source.splitlines()
    inferred_title: str | None = None
    body_nodes: list[dict[str, Any]] = []
    counter = 0

    def next_id(prefix: str) -> str:
        nonlocal counter
        counter += 1
        return f"{prefix}-{counter}"

    i = 0
    current_collapse: dict[str, Any] | None = None

    def emit(node: dict[str, Any]) -> None:
        if current_collapse is not None:
            current_collapse.setdefault("children", []).append(node)
        else:
            body_nodes.append(node)

    while i < len(lines):
        raw = lines[i]
        stripped = raw.strip()

        if not stripped:
            i += 1
            continue

        # Display math $$ ... $$
        if stripped.startswith("$$"):
            if stripped.endswith("$$") and len(stripped) > 4:
                expr = stripped[2:-2].strip()
                i += 1
            else:
                math_lines: list[str] = []
                first_inner = stripped[2:].strip()
                if first_inner:
                    math_lines.append(first_inner)
                i += 1
                while i < len(lines):
                    cur = lines[i].strip()
                    if cur.endswith("$$"):
                        tail = cur[:-2].strip()
                        if tail:
                            math_lines.append(tail)
                        i += 1
                        break
                    math_lines.append(lines[i].rstrip())
                    i += 1
                expr = "\n".join(math_lines).strip()
            if expr:
                emit({
                    "id": next_id("formula"),
                    "type": "formula",
                    "title": "公式",
                    "text": expr,
                })
            continue

        # Horizontal rule
        if _MD_HR_RE.match(stripped):
            current_collapse = None
            body_nodes.append({"id": next_id("div"), "type": "divider"})
            i += 1
            continue

        # Headings
        hm = _MD_HEADING_RE.match(stripped)
        if hm:
            level = len(hm.group(1))
            heading_text = hm.group(2).strip()
            if level == 1 and inferred_title is None:
                inferred_title = heading_text
                i += 1
                continue
            if level == 2:
                current_collapse = {
                    "id": next_id("sec"),
                    "type": "collapse",
                    "title": heading_text,
                    "isExpandedByDefault": True,
                    "children": [],
                }
                body_nodes.append(current_collapse)
            else:
                emit({
                    "id": next_id("h"),
                    "type": "text",
                    "text": heading_text,
                    "textStyle": "title",
                })
            i += 1
            continue

        # Blockquote / Callout
        if stripped.startswith(">"):
            quote_lines: list[str] = []
            while i < len(lines) and lines[i].strip().startswith(">"):
                quote_lines.append(lines[i].strip()[1:].strip())
                i += 1
            if quote_lines:
                tag_match = _MD_CALLOUT_TAG_RE.match(quote_lines[0])
                if tag_match:
                    kind = tag_match.group(1).lower()
                    callout_title = tag_match.group(2).strip() or {
                        "tip": "核心提示",
                        "warning": "易错警示",
                        "important": "重点结论",
                        "note": "补充说明",
                        "caution": "注意事项",
                    }.get(kind, "提示")
                    text_body = "\n".join(quote_lines[1:]).strip() or callout_title
                    emit({
                        "id": next_id("callout"),
                        "type": "warning" if kind in ("warning", "caution") else "callout",
                        "title": callout_title,
                        "text": text_body,
                    })
                else:
                    joined = "\n".join(quote_lines).strip()
                    if any(joined.startswith(prefix) for prefix in ("提示：", "提示:", "注意：", "注意:", "易错：", "易错:", "核心：", "核心:")):
                        emit({
                            "id": next_id("callout"),
                            "type": "callout",
                            "title": "关键提醒",
                            "text": joined,
                        })
                    else:
                        emit({
                            "id": next_id("quote"),
                            "type": "quote",
                            "text": joined,
                        })
            continue

        # Markdown table
        if "|" in stripped and i + 1 < len(lines) and _MD_TABLE_SEP_RE.match(lines[i + 1].strip()):
            headers = _split_md_table_row(stripped)
            i += 2
            rows: list[list[str]] = []
            while i < len(lines) and "|" in lines[i].strip() and lines[i].strip():
                rows.append(_split_md_table_row(lines[i]))
                i += 1
            emit({
                "id": next_id("table"),
                "type": "table",
                "headers": headers,
                "rows": rows,
            })
            continue

        # Checklist block
        if _MD_CHECKLIST_RE.match(stripped):
            items: list[dict[str, Any]] = []
            while i < len(lines):
                cm = _MD_CHECKLIST_RE.match(lines[i].strip())
                if not cm:
                    break
                items.append({
                    "id": next_id("chk"),
                    "text": cm.group(2).strip(),
                    "checked": cm.group(1).lower() == "x",
                })
                i += 1
            emit({
                "id": next_id("checklist"),
                "type": "checklist",
                "title": "核查清单",
                "items": items,
            })
            continue

        # Ordered list -> steps
        if _MD_ORDERED_RE.match(stripped):
            steps: list[dict[str, Any]] = []
            while i < len(lines):
                om = _MD_ORDERED_RE.match(lines[i].strip())
                if not om:
                    break
                steps.append({
                    "tag": f"步骤 {om.group(1)}",
                    "title": om.group(2).strip(),
                })
                i += 1
            emit({
                "id": next_id("steps"),
                "type": "steps",
                "title": "分步要点",
                "steps": steps,
            })
            continue

        # Unordered list -> checklist (interactive)
        if _MD_UNORDERED_RE.match(stripped):
            items = []
            while i < len(lines):
                um = _MD_UNORDERED_RE.match(lines[i].strip())
                if not um or _MD_CHECKLIST_RE.match(lines[i].strip()):
                    break
                items.append({
                    "id": next_id("li"),
                    "text": um.group(1).strip(),
                    "checked": False,
                })
                i += 1
            emit({
                "id": next_id("checklist"),
                "type": "checklist",
                "title": "要点自查",
                "items": items,
            })
            continue

        # Cloze line {{blank}}
        if "{{" in stripped and "}}" in stripped:
            emit({
                "id": next_id("cloze"),
                "type": "fillBlank",
                "title": "填空自测",
                "text": stripped,
            })
            i += 1
            continue

        # Quiz block detection: stem line followed by A./B. options
        if i + 2 < len(lines) and _MD_QUIZ_OPTION_RE.match(lines[i + 1].strip()):
            stem = stripped
            options: list[dict[str, str]] = []
            answer_key: str | None = None
            explanation: str | None = None
            j = i + 1
            while j < len(lines):
                cur = lines[j].strip()
                if not cur:
                    j += 1
                    continue
                opt_m = _MD_QUIZ_OPTION_RE.match(cur)
                if opt_m:
                    options.append({"key": opt_m.group(1).upper(), "text": opt_m.group(2).strip()})
                    j += 1
                    continue
                ans_m = _MD_QUIZ_ANSWER_RE.match(cur)
                if ans_m:
                    answer_key = ans_m.group(1).upper()
                    j += 1
                    continue
                exp_m = _MD_QUIZ_EXPLAIN_RE.match(cur)
                if exp_m:
                    explanation = exp_m.group(1).strip()
                    j += 1
                    continue
                break
            if len(options) >= 2:
                quiz_node: dict[str, Any] = {
                    "id": next_id("quiz"),
                    "type": "quiz",
                    "text": stem,
                    "options": options,
                }
                if answer_key:
                    quiz_node["answerKey"] = answer_key
                if explanation:
                    quiz_node["explanation"] = explanation
                emit(quiz_node)
                i = j
                continue

        # Paragraph
        para_lines = [stripped]
        i += 1
        while i < len(lines):
            nxt = lines[i].strip()
            if (
                not nxt
                or nxt.startswith(("#", ">", "$$", "|"))
                or _MD_HR_RE.match(nxt)
                or _MD_CHECKLIST_RE.match(nxt)
                or _MD_ORDERED_RE.match(nxt)
                or _MD_UNORDERED_RE.match(nxt)
                or ("{{" in nxt and "}}" in nxt)
            ):
                break
            para_lines.append(nxt)
            i += 1
        emit({
            "id": next_id("text"),
            "type": "text",
            "text": "\n".join(para_lines),
            "textStyle": "body",
        })

    resolved_title = (title or "").strip() or inferred_title or Path(source_name).stem
    card_id = _slug_id(target_key or resolved_title, target_page)
    children: list[dict[str, Any]] = [
        {"id": f"{card_id}-title", "type": "text", "text": resolved_title, "textStyle": "title"},
        *body_nodes,
    ]
    _append_standard_footer(children, card_id, target_page)
    return _make_base_envelope(
        card_id=card_id,
        title=resolved_title,
        children=children,
        target_key=target_key,
        target_page=target_page,
        revision=revision,
    )


def compile_latex(
    source: str,
    *,
    title: str | None = None,
    target_key: str | None = None,
    target_page: int | None = None,
    revision: int = 1,
    source_name: str = "handout.tex",
) -> dict[str, Any]:
    """Compile a LaTeX handout into a StudyUI v2 JSON dict."""
    # Extract \begin{document}...\end{document} if present
    doc_match = re.search(r"\\begin\{document\}([\s\S]*?)\\end\{document\}", source)
    # Still scan full source for \title{...}
    title_match = re.search(r"\\title\{([^{}]+)\}", source)
    inferred_title = _strip_tex_inline(title_match.group(1)) if title_match else None

    body = doc_match.group(1) if doc_match else source
    cleaned_lines = [_TEX_COMMENT_RE.sub("", line) for line in body.splitlines()]
    text = "\n".join(cleaned_lines)

    body_nodes: list[dict[str, Any]] = []
    counter = 0

    def next_id(prefix: str) -> str:
        nonlocal counter
        counter += 1
        return f"{prefix}-{counter}"

    current_collapse: dict[str, Any] | None = None

    def emit(node: dict[str, Any]) -> None:
        if current_collapse is not None:
            current_collapse.setdefault("children", []).append(node)
        else:
            body_nodes.append(node)

    pos = 0
    length = len(text)
    paragraph_buf: list[str] = []

    def flush_paragraph() -> None:
        nonlocal paragraph_buf
        raw = "\n".join(line.strip() for line in paragraph_buf if line.strip())
        paragraph_buf = []
        raw = raw.replace(r"\maketitle", "").strip()
        if not raw:
            return
        cleaned = _strip_tex_inline(raw)
        if cleaned:
            emit({
                "id": next_id("text"),
                "type": "text",
                "text": cleaned,
                "textStyle": "body",
            })

    while pos < length:
        # Display math \[ ... \]
        if text.startswith(r"\[", pos):
            flush_paragraph()
            end_idx = text.find(r"\]", pos + 2)
            if end_idx == -1:
                expr = text[pos + 2:].strip()
                pos = length
            else:
                expr = text[pos + 2:end_idx].strip()
                pos = end_idx + 2
            if expr:
                emit({"id": next_id("formula"), "type": "formula", "title": "公式", "text": expr})
            continue

        # Display math $$ ... $$
        if text.startswith("$$", pos):
            flush_paragraph()
            end_idx = text.find("$$", pos + 2)
            if end_idx == -1:
                expr = text[pos + 2:].strip()
                pos = length
            else:
                expr = text[pos + 2:end_idx].strip()
                pos = end_idx + 2
            if expr:
                emit({"id": next_id("formula"), "type": "formula", "title": "公式", "text": expr})
            continue

        # Environments
        env_m = _TEX_ENV_START_RE.match(text, pos)
        if env_m:
            flush_paragraph()
            env_name = env_m.group(1)
            end_tag = f"\\end{{{env_name}}}"
            end_idx = text.find(end_tag, env_m.end())
            if end_idx == -1:
                inner = text[env_m.end():].strip()
                pos = length
            else:
                inner = text[env_m.end():end_idx].strip()
                pos = end_idx + len(end_tag)

            base_env = env_name.rstrip("*")
            if base_env in ("equation", "align", "gather"):
                if inner:
                    emit({"id": next_id("formula"), "type": "formula", "title": "公式", "text": inner})
            elif base_env == "itemize":
                parts = [_strip_tex_inline(p) for p in _TEX_ITEM_RE.split(inner)]
                items = [{"id": next_id("chk"), "text": p, "checked": False} for p in parts if p]
                if items:
                    emit({"id": next_id("checklist"), "type": "checklist", "title": "要点清单", "items": items})
            elif base_env == "enumerate":
                parts = [_strip_tex_inline(p) for p in _TEX_ITEM_RE.split(inner)]
                steps = [{"tag": f"步骤 {idx + 1}", "title": p} for idx, p in enumerate(p for p in parts if p)]
                if steps:
                    emit({"id": next_id("steps"), "type": "steps", "title": "分步推导", "steps": steps})
            elif base_env in ("quote", "callout", "theorem"):
                label = {"theorem": "核心定理", "callout": "关键提示", "quote": "摘录"}.get(base_env, "提示")
                cleaned = _strip_tex_inline(inner)
                if cleaned:
                    emit({"id": next_id("callout"), "type": "callout", "title": label, "text": cleaned})
            elif base_env in ("problem", "exercise", "example", "proof", "solution"):
                label = {
                    "problem": "例题",
                    "exercise": "练习",
                    "example": "示例",
                    "proof": "证明",
                    "solution": "解答",
                }.get(base_env, "内容")
                cleaned = _strip_tex_inline(inner)
                if cleaned:
                    emit({
                        "id": next_id("collapse"),
                        "type": "collapse",
                        "title": label,
                        "text": cleaned,
                        "isExpandedByDefault": base_env in ("problem", "exercise", "example"),
                    })
            continue

        # Commands: \title, \section, \subsection, \subsubsection
        cmd_m = _TEX_CMD_RE.match(text, pos)
        if cmd_m:
            flush_paragraph()
            cmd = cmd_m.group(1)
            arg = _strip_tex_inline(cmd_m.group(2))
            pos = cmd_m.end()
            if cmd == "title":
                if inferred_title is None:
                    inferred_title = arg
            elif cmd == "section":
                current_collapse = {
                    "id": next_id("sec"),
                    "type": "collapse",
                    "title": arg,
                    "isExpandedByDefault": True,
                    "children": [],
                }
                body_nodes.append(current_collapse)
            else:
                emit({"id": next_id("h"), "type": "text", "text": arg, "textStyle": "title"})
            continue

        # Consume to end of line
        nl = text.find("\n", pos)
        if nl == -1:
            line = text[pos:]
            pos = length
        else:
            line = text[pos:nl]
            pos = nl + 1

        if not line.strip():
            flush_paragraph()
        else:
            paragraph_buf.append(line)

    flush_paragraph()

    resolved_title = (title or "").strip() or inferred_title or Path(source_name).stem
    card_id = _slug_id(target_key or resolved_title, target_page)
    children: list[dict[str, Any]] = [
        {"id": f"{card_id}-title", "type": "text", "text": resolved_title, "textStyle": "title"},
        *body_nodes,
    ]
    _append_standard_footer(children, card_id, target_page)
    return _make_base_envelope(
        card_id=card_id,
        title=resolved_title,
        children=children,
        target_key=target_key,
        target_page=target_page,
        revision=revision,
    )


def compile_file(
    input_path: Path,
    *,
    title: str | None = None,
    target_key: str | None = None,
    target_page: int | None = None,
    revision: int = 1,
) -> dict[str, Any]:
    """Compile a .md or .tex file based on extension."""
    source = input_path.read_text(encoding="utf-8")
    suffix = input_path.suffix.lower()
    if suffix == ".tex":
        return compile_latex(
            source,
            title=title,
            target_key=target_key,
            target_page=target_page,
            revision=revision,
            source_name=input_path.name,
        )
    if suffix in (".md", ".markdown", ".txt"):
        return compile_markdown(
            source,
            title=title,
            target_key=target_key,
            target_page=target_page,
            revision=revision,
            source_name=input_path.name,
        )
    raise ValueError(f"Unsupported input format: {input_path.suffix} (expected .md or .tex)")


def _validate_state_value(value: Any, path: str, errors: list[str]) -> None:
    if isinstance(value, (str, bool, int, float)):
        return
    if isinstance(value, list) and all(isinstance(x, str) for x in value):
        return
    errors.append(f"{path}: invalid state value type {type(value).__name__}")


def validate_studyui_node(data: Any, path: str = "$") -> list[str]:
    """Validate a decoded StudyUI v1/v2 JSON node tree. Returns list of error messages."""
    errors: list[str] = []
    if not isinstance(data, dict):
        return [f"{path}: root must be a JSON object"]

    node_type = data.get("type")
    if not isinstance(node_type, str) or not node_type.strip():
        errors.append(f"{path}.type: must be a non-empty string")

    if "id" in data and (not isinstance(data["id"], str) or not data["id"].strip()):
        errors.append(f"{path}.id: must be a non-empty string")

    if "schemaVersion" in data:
        sv = data["schemaVersion"]
        if not isinstance(sv, int) or isinstance(sv, bool) or sv < 1:
            errors.append(f"{path}.schemaVersion: must be a positive integer")

    if "targetPage" in data:
        tp = data["targetPage"]
        if not isinstance(tp, int) or isinstance(tp, bool) or tp < 1:
            errors.append(f"{path}.targetPage: must be an integer >= 1")

    if "revision" in data:
        rev = data["revision"]
        if not isinstance(rev, int) or isinstance(rev, bool) or rev < 1:
            errors.append(f"{path}.revision: must be an integer >= 1")

    if "targetDocumentKey" in data and not isinstance(data["targetDocumentKey"], str):
        errors.append(f"{path}.targetDocumentKey: must be a string")

    if "state" in data:
        st = data["state"]
        if not isinstance(st, dict):
            errors.append(f"{path}.state: must be an object")
        else:
            for k, v in st.items():
                if not isinstance(k, str):
                    errors.append(f"{path}.state: keys must be strings")
                else:
                    _validate_state_value(v, f"{path}.state.{k}", errors)

    if "style" in data:
        style = data["style"]
        if not isinstance(style, dict):
            errors.append(f"{path}.style: must be an object")
        elif "colorToken" in style and style["colorToken"] not in VALID_COLOR_TOKENS:
            errors.append(f"{path}.style.colorToken: invalid token {style['colorToken']!r}")

    if "actions" in data:
        actions = data["actions"]
        if not isinstance(actions, list):
            errors.append(f"{path}.actions: must be an array")
        else:
            for idx, act in enumerate(actions):
                ap = f"{path}.actions[{idx}]"
                if not isinstance(act, dict):
                    errors.append(f"{ap}: must be an object")
                    continue
                atype = act.get("type")
                if not isinstance(atype, str) or atype not in VALID_ACTION_TYPES:
                    errors.append(f"{ap}.type: invalid action type {atype!r}")
                elif atype == "jumpToPage":
                    page = act.get("page")
                    page_idx = act.get("pageIndex")
                    has_page = isinstance(page, int) and not isinstance(page, bool) and page >= 1
                    has_idx = isinstance(page_idx, int) and not isinstance(page_idx, bool) and page_idx >= 0
                    if not (has_page or has_idx):
                        errors.append(f"{ap}: jumpToPage requires page >= 1 or pageIndex >= 0")

    if node_type == "checklist" and "items" in data:
        items = data["items"]
        if not isinstance(items, list):
            errors.append(f"{path}.items: must be an array")
        else:
            for idx, item in enumerate(items):
                if not isinstance(item, dict) or not isinstance(item.get("id"), str) or not isinstance(item.get("text"), str):
                    errors.append(f"{path}.items[{idx}]: must have string id and text")

    if node_type == "quiz" and "options" in data:
        options = data["options"]
        if not isinstance(options, list):
            errors.append(f"{path}.options: must be an array")
        else:
            for idx, opt in enumerate(options):
                if not isinstance(opt, dict) or not isinstance(opt.get("key"), str) or not isinstance(opt.get("text"), str):
                    errors.append(f"{path}.options[{idx}]: must have string key and text")

    if node_type in ("steps", "timeline") and "steps" in data:
        steps = data["steps"]
        if not isinstance(steps, list):
            errors.append(f"{path}.steps: must be an array")
        else:
            for idx, step in enumerate(steps):
                if not isinstance(step, dict) or not isinstance(step.get("title"), str):
                    errors.append(f"{path}.steps[{idx}]: must have string title")

    for list_key in ("children", "left", "right"):
        if list_key in data:
            val = data[list_key]
            if not isinstance(val, list):
                errors.append(f"{path}.{list_key}: must be an array")
            else:
                for idx, child in enumerate(val):
                    errors.extend(validate_studyui_node(child, f"{path}.{list_key}[{idx}]"))

    if "pages" in data:
        pages = data["pages"]
        if not isinstance(pages, dict):
            errors.append(f"{path}.pages: must be an object")
        else:
            for pkey, pnode in pages.items():
                errors.extend(validate_studyui_node(pnode, f"{path}.pages.{pkey}"))

    return errors


def validate_file(json_path: Path) -> list[str]:
    """Read and validate a .studyui.json file."""
    try:
        raw = json_path.read_text(encoding="utf-8")
    except OSError as exc:
        return [f"cannot read file: {exc}"]
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as exc:
        return [f"invalid JSON: {exc}"]
    return validate_studyui_node(parsed)


def _default_output_path(input_path: Path) -> Path:
    stem = input_path.stem
    return input_path.with_name(f"{stem}.studyui.json")


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Compile Markdown/LaTeX handouts into validated StudyUI v2 .studyui.json cards."
    )
    parser.add_argument("--input", dest="input_path", help="Input .md, .tex, or .studyui.json path")
    parser.add_argument("--output", dest="output_path", help="Output .studyui.json path (use '-' for stdout)")
    parser.add_argument("--title", help="Override card title")
    parser.add_argument("--target-key", dest="target_key", help="Target document logical key")
    parser.add_argument("--target-page", dest="target_page", type=int, help="Target 1-based PDF page number")
    parser.add_argument("--revision", type=int, default=1, help="Card revision integer (default: 1)")
    parser.add_argument(
        "--validate",
        nargs="?",
        const=True,
        default=False,
        help="Validate compiled output (flag) or an existing .studyui.json path",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)

    # Standalone validation: --validate <file>
    if isinstance(args.validate, str):
        target = Path(args.validate)
        errors = validate_file(target)
        if errors:
            for err in errors:
                print(f"ERROR: {err}", file=sys.stderr)
            return 1
        print(f"OK: {target} is valid StudyUI JSON")
        return 0

    if not args.input_path:
        print("ERROR: --input is required (or pass --validate <file.studyui.json>)", file=sys.stderr)
        return 2

    input_path = Path(args.input_path)
    if not input_path.is_file():
        print(f"ERROR: input file not found: {input_path}", file=sys.stderr)
        return 2

    # Validate-only mode via --input file.studyui.json --validate (no --output)
    if args.validate is True and not args.output_path and input_path.suffix.lower() == ".json":
        errors = validate_file(input_path)
        if errors:
            for err in errors:
                print(f"ERROR: {err}", file=sys.stderr)
            return 1
        print(f"OK: {input_path} is valid StudyUI JSON")
        return 0

    if args.target_page is not None and args.target_page < 1:
        print("ERROR: --target-page must be >= 1", file=sys.stderr)
        return 2
    if args.revision < 1:
        print("ERROR: --revision must be >= 1", file=sys.stderr)
        return 2

    try:
        doc = compile_file(
            input_path,
            title=args.title,
            target_key=args.target_key,
            target_page=args.target_page,
            revision=args.revision,
        )
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    errors = validate_studyui_node(doc)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    rendered = json.dumps(doc, ensure_ascii=False, indent=2) + "\n"
    if args.output_path == "-":
        sys.stdout.write(rendered)
        return 0

    output_path = Path(args.output_path) if args.output_path else _default_output_path(input_path)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(rendered, encoding="utf-8")

    if args.validate is True:
        disk_errors = validate_file(output_path)
        if disk_errors:
            for err in disk_errors:
                print(f"ERROR: {err}", file=sys.stderr)
            return 1
        print(f"OK: wrote and validated {output_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
