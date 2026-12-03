#!/usr/bin/env python3
"""Apply unified diff patches to a pinned upstream remote-harness-mcp checkout (stdlib-only)."""

from __future__ import annotations

import argparse
import json
import pathlib
import re
from typing import Dict, List, Tuple

_HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


def _parse_patch(patch_text: str) -> List[Tuple[str, List[Tuple[int, int, int, int, List[str]]]]]:
    lines = patch_text.replace("\r\n", "\n").splitlines()
    files: List[Tuple[str, List[Tuple[int, int, int, int, List[str]]]]] = []
    idx = 0
    current_rel: str | None = None
    current_hunks: List[Tuple[int, int, int, int, List[str]]] = []

    def _flush() -> None:
        nonlocal current_rel, current_hunks
        if current_rel is not None:
            files.append((current_rel, current_hunks))
        current_rel = None
        current_hunks = []

    while idx < len(lines):
        line = lines[idx]
        if line.startswith("diff --git "):
            _flush()
            idx += 1
            continue
        if line.startswith("--- "):
            idx += 1
            continue
        if line.startswith("+++ "):
            target = line[4:].strip()
            if target.startswith("b/"):
                target = target[2:]
            current_rel = target
            idx += 1
            continue
        m = _HUNK_RE.match(line)
        if m:
            old_start = int(m.group(1))
            old_count = int(m.group(2)) if m.group(2) is not None else 1
            new_start = int(m.group(3))
            new_count = int(m.group(4)) if m.group(4) is not None else 1
            idx += 1
            body: List[str] = []
            while idx < len(lines):
                nxt = lines[idx]
                if nxt.startswith("diff --git ") or _HUNK_RE.match(nxt):
                    break
                if nxt.startswith((" ", "-", "+", "\\")):
                    body.append(nxt)
                    idx += 1
                else:
                    break
            current_hunks.append((old_start, old_count, new_start, new_count, body))
            continue
        idx += 1
    _flush()
    return files


def _apply_hunks(
    target_path: pathlib.Path,
    hunks: List[Tuple[int, int, int, int, List[str]]],
) -> None:
    if not target_path.is_file():
        raise FileNotFoundError(f"Target file missing: {target_path}")
    raw_bytes = target_path.read_bytes()
    has_crlf = b"\r\n" in raw_bytes
    text = raw_bytes.decode("utf-8")
    had_trailing_nl = text.endswith("\n")
    norm_text = text.replace("\r\n", "\n")
    file_lines = norm_text[:-1].split("\n") if had_trailing_nl else (norm_text.split("\n") if norm_text else [])

    offset = 0
    out_trailing_nl = had_trailing_nl
    for old_start, old_count, _new_start, _new_count, body in hunks:
        expected_old: List[str] = []
        replacement: List[str] = []
        old_no_nl = False
        new_no_nl = False
        last_tag = ""
        for entry in body:
            if entry.startswith("\\"):
                if last_tag == "-":
                    old_no_nl = True
                elif last_tag == "+":
                    new_no_nl = True
                elif last_tag == " ":
                    old_no_nl = True
                    new_no_nl = True
                continue
            tag = entry[0]
            content = entry[1:]
            last_tag = tag
            if tag == " ":
                expected_old.append(content)
                replacement.append(content)
            elif tag == "-":
                expected_old.append(content)
            elif tag == "+":
                replacement.append(content)

        if len(expected_old) != old_count:
            raise ValueError(
                f"Hunk old_count mismatch in {target_path}: expected {old_count}, got {len(expected_old)}"
            )
        start_idx = max(0, (old_start - 1) + offset)
        actual_slice = file_lines[start_idx : start_idx + old_count]
        if actual_slice != expected_old:
            raise ValueError(
                f"Patch context mismatch in {target_path} at line {old_start}:\n"
                f"  expected[0]: {expected_old[:2]}\n"
                f"  actual[0]:   {actual_slice[:2]}"
            )
        file_lines[start_idx : start_idx + old_count] = replacement
        offset += len(replacement) - old_count
        if new_no_nl:
            out_trailing_nl = False
        elif old_no_nl and not new_no_nl:
            out_trailing_nl = True

    joined = "\n".join(file_lines)
    if out_trailing_nl or (file_lines and had_trailing_nl):
        joined += "\n"
    if has_crlf:
        joined = joined.replace("\n", "\r\n")
    target_path.write_bytes(joined.encode("utf-8"))


def apply_all(target_dir: pathlib.Path, patches_dir: pathlib.Path) -> Dict[str, object]:
    pin_file = patches_dir / "UPSTREAM_PIN.json"
    if pin_file.is_file():
        pin = json.loads(pin_file.read_text(encoding="utf-8"))
        patch_names = list(pin.get("patches") or [])
    else:
        patch_names = sorted(p.name for p in patches_dir.glob("*.patch"))
    if not patch_names:
        raise FileNotFoundError(f"No patches found in {patches_dir}")

    updated_files: List[str] = []
    for patch_name in patch_names:
        patch_path = patches_dir / patch_name
        parsed = _parse_patch(patch_path.read_text(encoding="utf-8"))
        for rel_path, hunks in parsed:
            _apply_hunks(target_dir / rel_path, hunks)
            if rel_path not in updated_files:
                updated_files.append(rel_path)

    return {
        "ok": True,
        "patches_applied": patch_names,
        "files_updated": updated_files,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Apply pinned Gemini-MyLocalPC patches.")
    parser.add_argument("--target", required=True, help="Extracted upstream directory")
    parser.add_argument(
        "--patches-dir",
        default=str(pathlib.Path(__file__).resolve().parent.parent / "patches"),
        help="Directory containing .patch files and UPSTREAM_PIN.json",
    )
    args = parser.parse_args()
    summary = apply_all(pathlib.Path(args.target).resolve(), pathlib.Path(args.patches_dir).resolve())
    print(json.dumps(summary, ensure_ascii=False))


if __name__ == "__main__":
    main()
