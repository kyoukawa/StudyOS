# StudyUI `.studyui.json` Schema Reference (v2.0)

StudyOS supports **Server-Driven UI (SDUI)** via declarative `.studyui.json` files. Any agent or script can generate or update interactive study cards, dual-column classroom sheets, recitation drills, and checklists **without recompiling or reinstalling the iPadOS IPA**.

The PDF reading / `CATiledLayer` / 240Hz native vector ink engine (`StudyInkCanvasView`, SINK v2 storage) is decoupled from StudyUI; `noteArea` widgets simply embed the same engine.

> **v2.0 is a strict superset of v1.** Every existing `.studyui.json` (no `schemaVersion`, or `schemaVersion: 1`) decodes and renders identically. v2 adds optional document routing fields (`targetDocumentKey`, `targetPage`, `revision`), the `jumpToPage` action, an in-app one-tap generator and a zero-dependency Python compiler. See [section 8](#8-v20-additions).

---

## 1. Design Constraints (X iOS Minimalist Rounded Aesthetic)

All built-in widgets and style tokens follow strict anti-AI-slop rules:

| Dimension | Default Parameter / Rule |
| :--- | :--- |
| **Color Ratio** | **60-30-10** low-saturation palette (neutral background / subtle surface & hairline / single restrained accent `#1D4ED8` / `#2563EB`) |
| **Contrast** | **WCAG AA**: body text ≥ 4.5:1, headings/large text ≥ 3:1 (avoid harsh `#000000` on `#FFFFFF`) |
| **Touch Targets** | Interactive controls ≥ **44×44 pt** on iPadOS |
| **Typography** | Left-aligned default; Chinese body line-height **1.6–1.8**; serif optional for quotes/passage titles |
| **Spacing & Shape** | 8pt grid (`padding: 14–16`, `spacing: 10–12`), subtle rounded corners (`10–16 pt`), **hairline** `0.75 pt` dividers, **capsule** action buttons |
| **Negative Constraints** | NO neon/cyber gradients, NO heavy drop shadows, NO double borders, NO decorative badge clutter |

---

## 2. Top-Level Document Fields

```json
{
  "schemaVersion": 1,
  "id": "unique-card-id",
  "type": "vstack",
  "title": "高三上语文统练 12",
  "state": {
    "activeTab": "prompt",
    "showHint": false,
    "selfScore": 0
  },
  "children": [ ... ]
}
```

- `schemaVersion` *(int, optional, default `1`)*: Forward-compatibility version tag (`2` for v2 cards). Older IPAs never crash on newer versions.
- `id` *(string, recommended)*: Stable card identifier (also used as prefix for persisted ink notes and `state` persistence).
- `targetDocumentKey`, `targetPage`, `revision` *(optional, v2)*: Companion-card routing and hot-update tracking, see [section 8](#8-v20-additions).
- `type` *(string, required)*: Node type name. Unknown future types gracefully render a subtle fallback notice without crashing.
- `title` *(string, optional)*: Display title in card switcher menu and headers.
- `state` *(object, optional)*: Initial page-level key-value dictionary (`string`, `bool`, `number`, or `string[]`). Persisted locally per `docID` via `UserDefaults` for checklist/flashcard mastery/self-score continuity.

---

## 3. Unified Style Tokens (`style`)

Every node accepts an optional `style` object:

```json
"style": {
  "padding": 14,
  "spacing": 10,
  "cornerRadius": 12,
  "colorToken": "surface",
  "fontScale": 1.0,
  "alignment": "leading",
  "lineHeight": 1.65,
  "hidden": false
}
```

| Field | Type | Values / Default |
| :--- | :--- | :--- |
| `padding` | number | Inner padding in pt (default varies by node, e.g. `14` on `card`) |
| `spacing` | number | Stack/grid spacing in pt (default `10`–`12`) |
| `cornerRadius` | number | Corner radius in pt (default `12` for cards, `10` for sub-panels) |
| `colorToken` | string | `background`, `surface`, `muted`, `accent`, `success`, `warning`, `danger`, `ink`, `secondary`, `clear` |
| `fontScale` | number | Multiplier relative to base font size (`0.75`–`1.6`, default `1.0`) |
| `alignment` | string | `leading`, `center`, `trailing` |
| `lineHeight` | number | Line height multiplier hint (default `1.65` for Chinese body) |
| `hidden` | bool | Static hide toggle |

---

## 4. State, Conditional Rendering (`when` / `bind`) & Actions (`actions`)

### Conditional Visibility (`when`)
Any node may include a `when` rule to show/hide dynamically from page `state`:

```json
"when": {
  "key": "activeTab",
  "eq": "answer"
}
```

Supported operators: `eq`, `neq`, `isTrue`, `isFalse`, `gt`, `lt`, `gte`, `lte`.

### State Binding (`bind`)
Interactive widgets (`tabs`, `segmented`, `checklist`, `flashcard`, `fillBlank`, `progressBar`, `stepper`, `counter`) accept `"bind": "<stateKey>"` to read/write page state directly.

### Composable Actions (`actions`)
Supported on `button`, `actionRow` items, and optional post-interaction hooks:

```json
"actions": [
  { "type": "setState", "key": "activeTab", "value": "solution" },
  { "type": "toggleState", "key": "showHint" },
  { "type": "jumpToAnchor", "anchorID": "q11" },
  { "type": "openURL", "url": "https://example.com" },
  { "type": "copyText", "text": "核心公式：f'(x) = 1/x - a" },
  { "type": "resetState" },
  { "type": "triggerAI", "prompt": "请讲解这道题的关键突破口" },
  { "type": "jumpToPage", "pageIndex": 2, "page": 3 }
]
```

| Action `type` | Required Fields | Behavior |
| :--- | :--- | :--- |
| `setState` | `key`, `value` | Sets `state[key] = value` (supports string/bool/number) |
| `toggleState` | `key` | Flips boolean `state[key]` |
| `jumpToAnchor` | `anchorID` | Sets `activeAnchor` to scroll/highlight linked passage & card |
| `openURL` | `url` | Opens `http`/`https` link safely |
| `copyText` | `text` | Copies text to iPad pasteboard with toast feedback |
| `resetState` | *(optional `key`)* | Resets one key or entire card state back to JSON defaults |
| `triggerAI` | `prompt` *(optional `text`)* | Copies contextual prompt + notifies toast for quick Gemini handoff |
| `jumpToPage` *(v2)* | `pageIndex` *(0-based)* **or** `page` *(1-based)* | Scrolls the PDF reader to that page (`pageIndex` wins when both are present). Ignored by older IPAs |

---

## 5. Complete Node Type Reference

### 5.1 Layout & Container Primitives

| `type` | Key Fields | Children | Notes |
| :--- | :--- | :--- | :--- |
| `split` | `id`, `left`, `right`, `ratio` | `left[]`, `right[]` | Dual-column independent `ScrollView`s with draggable divider (stacks vertically in compact width) |
| `vstack` | `children`, `style` | `children[]` | Vertical stack |
| `hstack` | `children`, `style` | `children[]` | Horizontal stack |
| `zstack` | `children`, `style` | `children[]` | Overlaid stack |
| `grid` | `columns` (default `2`), `children`, `style` | `children[]` | Adaptive `LazyVGrid` |
| `scroll` | `axis` (`vertical`/`horizontal`), `children`, `maxHeight` | `children[]` | Nested scroll container |
| `card` | `title`, `anchorID`, `children`, `style` | `children[]` | Rounded neutral card with hairline border |
| `spacer` | `minLength` (optional) | — | Flexible or fixed spacer |
| `divider` | `style` | — | Hairline `0.75 pt` separator |
| `badge` / `chip` | `text`, `icon`, `style`, `anchorID` | — | Compact low-saturation pill label |

### 5.2 Existing Study Controls (100% Backward-Compatible)

| `type` | Key Fields | Notes |
| :--- | :--- | :--- |
| `text` | `text`, `textStyle` (`title`/`body`/`serifQuote`) | Clean readable text with generous line spacing |
| `quote` | `text`, `anchorID` | Passage block with left hairline bar; tap toggles anchor highlight |
| `highlight` | `text`, `anchorID` | Dashed accent capsule anchor tag |
| `collapse` | `title`, `text`, `isExpandedByDefault`, `anchorID`, `children` | Accordion card synced with `activeAnchor` and global expand/collapse |
| `quiz` | `text`, `options[]` (`{key,text}`), `answerKey`, `explanation` | Multiple-choice card with instant green/red feedback |
| `noteArea` | `id`, `title`, `placeholder`, `noteHeight` (default `150`) | Embedded dot-grid native vector ink canvas (`StudyInkCanvasView`) persisted per `(docID, nodeID)` as SINK v2 |

### 5.3 New Reusable Study Widgets

| `type` | Key Fields | Notes |
| :--- | :--- | :--- |
| `tabs` / `segmented` | `bind`, `options[]` (`{key,text}`), `children` / `tabs[]` | Pill/segmented switcher (e.g. `题面 / 思路 / 答案 / 范文`) |
| `callout` / `tip` / `warning` / `keyPoint` | `title`, `text`, `icon`, `children` | Tinted left-accent semantic note box (subtle low-saturation fill) |
| `checklist` | `title`, `bind`, `items[]` (`{id,text,checked}`) | Interactive checkable review/dictation items persisted in local state |
| `flashcard` | `title`, `front`, `back`, `bind`, `hint` | Tap-to-flip card with optional "已掌握" mastery toggle |
| `fillBlank` / `cloze` | `title`, `text` (supports `{{blank}}` tokens), `blanks[]`, `bind` | Inline tap-to-reveal blanks for dictation/vocab/formula drill |
| `table` / `kvList` | `title`, `headers[]`, `rows[][]` or `pairs[]` (`{key,value}`) | Clean hairline key-value or comparison table (no heavy gridlines) |
| `progressBar` / `stepper` / `counter` | `title`, `bind`, `value`, `min`, `max`, `step`, `unit` | Review progress bar or self-scoring `-/+` control (≥44pt buttons) |
| `timeline` / `steps` | `title`, `steps[]` (`{title,detail,tag}`) | Numbered step-by-step solution walkthrough |
| `formula` | `title`, `text`, `caption` | Clean monospace/serif display block for equations |
| `image` | `url`, `systemName`, `caption`, `maxHeight` | SF Symbol or safe remote image with graceful placeholder |
| `button` / `actionRow` | `title`, `icon`, `variant` (`primary`/`secondary`/`subtle`), `actions[]`, `items[]` | Capsule buttons (≥44pt height) running composable `actions[]` |

---

## 6. Copy-Ready Examples

### Minimal Card
```json
{
  "schemaVersion": 1,
  "id": "quick-note-01",
  "type": "vstack",
  "title": "导数极值点偏移速记",
  "children": [
    { "id": "t1", "type": "text", "text": "极值点偏移核心三步", "textStyle": "title" },
    { "id": "c1", "type": "callout", "title": "关键思路", "text": "构造对称差函数 F(x) = f(x) - f(2x₀ - x)，利用单调性判断符号。" },
    { "id": "n1", "type": "noteArea", "title": "随堂演算", "placeholder": "在此用 Apple Pencil 演算…", "noteHeight": 160 }
  ]
}
```

### Rich Multi-Widget Classroom Sheet (`tabs`, `quiz`, `flashcard`, `cloze`, `checklist`, `noteArea`)
```json
{
  "schemaVersion": 1,
  "id": "studyui-sdui-demo",
  "type": "vstack",
  "title": "StudyUI 通用复习卡示例",
  "state": { "tab": "drill", "score": 0 },
  "children": [
    {
      "id": "nav",
      "type": "tabs",
      "bind": "tab",
      "options": [
        { "key": "drill", "text": "练习" },
        { "key": "cards", "text": "闪卡" },
        { "key": "notes", "text": "笔记" }
      ]
    },
    {
      "id": "sec-drill",
      "type": "vstack",
      "when": { "key": "tab", "eq": "drill" },
      "children": [
        {
          "id": "cloze-1",
          "type": "fillBlank",
          "title": "默写填空",
          "text": "落霞与孤鹜齐飞，{{秋水共长天一色}}。渔舟唱晚，{{响穷彭蠡之滨}}。"
        },
        {
          "id": "check-1",
          "type": "checklist",
          "title": "自查清单",
          "items": [
            { "id": "k1", "text": "完成导数单调性分类讨论" },
            { "id": "k2", "text": "核对古诗文易错字（蠡 / 鹜）" }
          ]
        },
        {
          "id": "score-1",
          "type": "stepper",
          "title": "本题自评",
          "bind": "score",
          "min": 0,
          "max": 12,
          "step": 1,
          "unit": "分"
        }
      ]
    },
    {
      "id": "sec-cards",
      "type": "vstack",
      "when": { "key": "tab", "eq": "cards" },
      "children": [
        {
          "id": "fc-1",
          "type": "flashcard",
          "title": "重点概念",
          "front": "Highlight Behind Ink 是什么？",
          "back": "在 CATiledLayer 双层渲染中先画荧光笔 (.marker)，再画普通笔 (.pen)，防止荧光笔压糊黑字。"
        }
      ]
    },
    {
      "id": "sec-notes",
      "type": "vstack",
      "when": { "key": "tab", "eq": "notes" },
      "children": [
        { "id": "note-1", "type": "noteArea", "title": "点阵草稿", "placeholder": "在此用 Apple Pencil 记笔记…", "noteHeight": 200 }
      ]
    }
  ]
}
```

---

## 7. Hot-Update Placement & Validation

1. **Validate JSON syntax**:
   ```bash
   python3 -m json.tool my_card.studyui.json > /dev/null
   ```
2. **Place file for automatic discovery**:
   - **Cloud hot-update**: Put `*.studyui.json` anywhere inside your Google Drive library (it is auto-synced next to PDF / Markdown / HTML / TeX and validated before it is cached) or in the mounted library's `StudyOS_Cards/` folder (cache: `Documents/StudyOS_Cards/`).
   - **LAN sync**: `tools/kb_sync_server.py` serves the compound suffix `*.studyui.json` only; plain `.json` files are still rejected.
   - **Refresh in StudyOS**: v2 reloads open companion cards automatically when the card catalog changes (no tap needed). In the classroom view you can still tap the refresh icon (`arrow.clockwise`). Newer modification dates override bundled fallback cards with the same `id`; user state (checked items, scores, tabs) is preserved, see `mergeDefaults` below.
3. **Backward Compatibility**:
   - All legacy `.studyui.json` files (without `schemaVersion`, `state`, `style`, or `when`) decode and render identically.
   - Any unrecognized future node `type` safely falls back to `.unknown` instead of throwing a decode error.

---

## 8. v2.0 Additions

### 8.1 Routing & Revision Fields (all optional)

| Field | Type | Meaning |
| :--- | :--- | :--- |
| `targetDocumentKey` | string | Logical key of the PDF this card accompanies, e.g. `"02_数学/导数专题"`. Compared after normalization (see below). |
| `targetDocument` | string | Legacy / alternative name (file stem or relative path) with the same matching rules. |
| `targetPage` | int (1-based) | Pins the card to one PDF page. Without it the card is document-wide. |
| `revision` | int | Monotonic version counter so tooling can tell which copy is newer. |
| `pages` | object | Optional map `"<1-based page>": <node>` for a multi-page card inside one file. |

Example:

```json
{
  "schemaVersion": 2,
  "id": "deriv-p3",
  "type": "vstack",
  "title": "导数专题 · 第 3 页",
  "targetDocumentKey": "02_数学/导数专题",
  "targetPage": 3,
  "revision": 2,
  "children": [
    { "id": "back", "type": "button", "title": "跳回原页 P3", "actions": [ { "type": "jumpToPage", "pageIndex": 2, "page": 3 } ] }
  ]
}
```

### 8.2 Companion-Card Matching

When a PDF page is shown, StudyOS resolves its companion card in this order and **never falls back to a demo card** (unrelated PDFs get `nil`):

1. A page-level card: file `<name>_p<N>.studyui.json` or `targetPage == N`.
2. A multi-page card whose `pages["N"]` exists.
3. A document-level card matched by `targetDocumentKey` / `targetDocument` / `id` / file stem / `title`.

Both sides are normalized with the same rules used for annotation keys, so `2026-12-29_导数专题_v2_11页.pdf`, `导数专题.pdf` and the key `导数专题` all match the same card: date prefixes, `_v2`-style version suffixes, `_11页` page-count suffixes and `_修订版` / `_最新版` style tags are stripped.

### 8.3 State-Preserving Hot Reload

When a card is updated while it is open, new default `state` keys are merged in (`mergeDefaults`) but any key the user already changed (checked items, flashcard mastery, tab, self-score) is kept. `reset` still returns to the latest JSON defaults.

### 8.4 Generating Cards

- **In-app (offline, <50 ms)**: the companion panel's one-tap menu builds a v2 card from the current page text (and paired `.tex` snippet): headings, numbered problems, formulas and key-point callouts as collapsible sections, plus a checklist, a self-score stepper, a `noteArea` and a `jumpToPage` back-link.
- **In-app (AI)**: the same menu can ask any OpenAI-compatible model (your own key, kept in the system Keychain) for a richer card; the response is validated with the same parser before it is saved.
- **Command line** (Python 3 standard library only):

  ```bash
  python tools/studyui_gen.py --input handout.md --output 导数专题_p3.studyui.json \
    --target-key "02_数学/导数专题" --target-page 3 --revision 2 --validate
  ```

  Markdown / LaTeX headings, callouts, steps, cloze blanks, quizzes, checklists and note areas are compiled into a v2 card.

### 8.5 Compatibility Notes

- v1 renderers ignore the new optional fields and treat `jumpToPage` as an unknown action.
- `schemaVersion` is informational: parsing never fails because of it.
