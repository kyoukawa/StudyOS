"""Unit tests for tools/studyui_gen.py (pure Python stdlib)."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from tools.studyui_gen import (  # noqa: E402
    compile_latex,
    compile_markdown,
    main,
    validate_studyui_node,
)


def _walk_nodes(node: dict) -> list[dict]:
    result = [node]
    for key in ("children", "left", "right"):
        for child in node.get(key, []):
            result.extend(_walk_nodes(child))
    return result


class TestStudyUIGen(unittest.TestCase):
    def test_compile_markdown_full_widgets(self) -> None:
        md = """# 高三数学导数专题

> [!TIP] 核心思路
> 构造差函数利用单调性求解。

## 公式回顾

$$
f'(x) = \\frac{1}{x} - a
$$

- [ ] 核对定义域 x > 0
- [x] 复习极值点偏移

1. 求导确定驻点
2. 分类讨论参数范围

| 条件 | 结论 |
| --- | --- |
| a <= 0 | 单调递增 |
| a > 0 | 先减后增 |

极值点偏移常构造方法为 {{对称差函数}}。

下列哪项正确？
A. 仅在 x<0 有意义
B. 需先确定定义域
C. 无须讨论参数
答案：B
解析：对数函数要求真数为正。
"""
        doc = compile_markdown(
            md,
            target_key="math_derivative_01",
            target_page=3,
            revision=2,
        )
        self.assertEqual(doc["schemaVersion"], 2)
        self.assertEqual(doc["title"], "高三数学导数专题")
        self.assertEqual(doc["targetDocumentKey"], "math_derivative_01")
        self.assertEqual(doc["targetPage"], 3)
        self.assertEqual(doc["revision"], 2)
        self.assertEqual(validate_studyui_node(doc), [])

        nodes = _walk_nodes(doc)
        types = {n["type"] for n in nodes}
        for expected in ("callout", "collapse", "formula", "checklist", "steps", "table", "fillBlank", "quiz", "stepper", "noteArea", "button"):
            self.assertIn(expected, types, f"Missing widget type: {expected}")

        jump_buttons = [n for n in nodes if n["type"] == "button"]
        self.assertTrue(jump_buttons)
        action = jump_buttons[0]["actions"][0]
        self.assertEqual(action["type"], "jumpToPage")
        self.assertEqual(action["page"], 3)
        self.assertEqual(action["pageIndex"], 2)

        quizzes = [n for n in nodes if n["type"] == "quiz"]
        self.assertEqual(quizzes[0]["answerKey"], "B")
        self.assertEqual(len(quizzes[0]["options"]), 3)

    def test_compile_latex_handout(self) -> None:
        tex = r"""
\documentclass{article}
\title{力学能量守恒讲义}
\begin{document}
\maketitle
% comment should be ignored
\section{动量与能量}
\begin{theorem}
系统不受外力时总动量守恒。
\end{theorem}
\begin{equation}
E_k = \frac{1}{2}mv^2
\end{equation}
\begin{enumerate}
\item 选取研究对象
\item 列写守恒方程
\end{enumerate}
\begin{itemize}
\item 检查摩擦力做功
\item 核对参考系
\end{itemize}
\begin{problem}
质量为 \textbf{m} 的滑块从高 h 处静止滑下。
\end{problem}
\end{document}
"""
        doc = compile_latex(
            tex,
            target_key="physics_energy",
            target_page=5,
            revision=4,
        )
        self.assertEqual(doc["schemaVersion"], 2)
        self.assertEqual(doc["title"], "力学能量守恒讲义")
        self.assertEqual(doc["targetDocumentKey"], "physics_energy")
        self.assertEqual(doc["targetPage"], 5)
        self.assertEqual(doc["revision"], 4)
        self.assertEqual(validate_studyui_node(doc), [])

        types = {n["type"] for n in _walk_nodes(doc)}
        for expected in ("callout", "formula", "steps", "checklist", "collapse", "stepper", "noteArea", "button"):
            self.assertIn(expected, types)

        # Ensure % comment stripped
        serialized = json.dumps(doc, ensure_ascii=False)
        self.assertNotIn("comment should be ignored", serialized)
        self.assertIn("质量为 m", serialized)

    def test_validate_failures(self) -> None:
        self.assertTrue(validate_studyui_node(["not", "an", "object"]))
        self.assertTrue(validate_studyui_node({"schemaVersion": 2}))  # missing type
        self.assertTrue(validate_studyui_node({"type": "vstack", "schemaVersion": 0}))
        self.assertTrue(validate_studyui_node({"type": "vstack", "targetPage": 0}))
        self.assertTrue(validate_studyui_node({"type": "vstack", "revision": -1}))
        self.assertTrue(
            validate_studyui_node({
                "type": "button",
                "actions": [{"type": "jumpToPage"}],
            })
        )
        self.assertTrue(
            validate_studyui_node({
                "type": "checklist",
                "items": [{"bad": True}],
            })
        )
        self.assertTrue(
            validate_studyui_node({
                "type": "vstack",
                "style": {"colorToken": "neonPink"},
            })
        )

    def test_cli_compile_unicode_and_validate_exit_codes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            md_path = tmp_path / "语文古诗文.md"
            out_path = tmp_path / "语文古诗文_第2页.studyui.json"
            md_path.write_text("# 古诗文默写\n\n- [ ] 背诵《滕王阁序》\n", encoding="utf-8")

            rc = main([
                "--input", str(md_path),
                "--output", str(out_path),
                "--title", "语文古诗文 · 必背篇目",
                "--target-key", "chinese_poems",
                "--target-page", "2",
                "--revision", "3",
                "--validate",
            ])
            self.assertEqual(rc, 0)
            self.assertTrue(out_path.is_file())

            data = json.loads(out_path.read_text(encoding="utf-8"))
            self.assertEqual(data["title"], "语文古诗文 · 必背篇目")
            self.assertEqual(data["targetDocumentKey"], "chinese_poems")
            self.assertEqual(data["targetPage"], 2)
            self.assertEqual(data["revision"], 3)

            # Standalone --validate pass
            self.assertEqual(main(["--validate", str(out_path)]), 0)

            # --input file.json --validate pass
            self.assertEqual(main(["--input", str(out_path), "--validate"]), 0)

            # Invalid JSON file fails with exit code 1
            bad_path = tmp_path / "bad.studyui.json"
            bad_path.write_text('{"schemaVersion": "wrong", "type": ""}', encoding="utf-8")
            self.assertEqual(main(["--validate", str(bad_path)]), 1)

            # Missing syntax JSON fails with exit code 1
            broken_path = tmp_path / "broken.studyui.json"
            broken_path.write_text("{not valid json", encoding="utf-8")
            self.assertEqual(main(["--validate", str(broken_path)]), 1)

            # Missing input fails with exit code 2
            self.assertEqual(main(["--input", str(tmp_path / "missing.md")]), 2)

            # Unsupported extension fails with exit code 2
            txt_bad = tmp_path / "notes.docx"
            txt_bad.write_text("binary", encoding="utf-8")
            self.assertEqual(main(["--input", str(txt_bad)]), 2)

            # Invalid --target-page fails with exit code 2
            self.assertEqual(main(["--input", str(md_path), "--target-page", "0"]), 2)


if __name__ == "__main__":
    unittest.main()
