"""처리 시간 기록을 모은다 (D-449). EC2에서 사람이 친다.

실행: `python -m pipeline.timing.collect [작업 번호]`

홈의 `timing/`에서 작업 하나의 기록 파일과, 그 시각에 걸친 표본·GPU 파일을
`timing_job<번호>.tar.gz` 하나로 묶고 한 화면 요약을 찍는다. 번호를 안 주면 가장 최근 작업이다.
요약은 "기록이 비지 않았는지"를 현장에서 보려는 것이다. 그림은 `figure.py`가 그린다.

가벼운 모듈만 import한다 (EC2에서 워커가 도는 중에도 친다).
"""

import json
import sys
import tarfile
import time
from collections import defaultdict
from pathlib import Path

from pipeline.timing.sampler import GPU_PREFIX, GPU_SUFFIX, SAMPLER_PREFIX, SAMPLER_SUFFIX

# 워커 단계 구간. 요약에서 줄이 없으면 "⚠️ 없음"으로 찍는다
STAGE_NAMES = ("msg", "stage1", "stage2", "deid.detect", "deid.track", "deid.mask")


def read_jsonl(path: Path) -> list[dict]:
    """JSONL 파일의 줄들. 쓰는 도중에 읽어 끝 줄이 잘렸으면 그 줄은 버린다."""
    lines = []
    for text in path.read_text(encoding="utf-8").splitlines():
        try:
            lines.append(json.loads(text))
        except ValueError:
            continue
    return lines


def split_runs(lines: list[dict]) -> list[tuple[dict, list[dict]]]:
    """기록 줄을 `head` 줄마다 끊는다 → (head, 그 뒤 줄들) 목록.

    한 작업 파일에 메시지 여러 개가 이어 붙고, 사이에 워커가 다시 켜지면 `perf` 값이
    처음부터 다시 시작한다. 그래서 시각 계산과 포함 관계는 이 단위 안에서만 한다.
    """
    runs = []
    for line in lines:
        if line.get("k") == "head":
            runs.append((line, []))
        elif runs:
            runs[-1][1].append(line)
    return runs


def child_seconds(spans: list[dict]) -> list[float]:
    """구간마다 "바로 아래 자식 구간들의 길이 합"을 준다 (spans와 같은 순서).

    같은 스레드에서 구간 안에 든 구간이 자식이다. 층은 기록에 없어서 시작·끝의 포함 관계로
    찾는다. 줄은 끝난 순서로 적혀 자식이 부모보다 먼저 나오므로 시작 순으로 다시 세운다.
    스레드는 이름이 아니라 번호로 가른다 (`stage-0`이 분석과 비식별화에 둘 다 있다).
    """
    sums = [0.0] * len(spans)
    by_thread = defaultdict(list)
    for index, span in enumerate(spans):
        by_thread[span["tid"]].append(index)
    for indexes in by_thread.values():
        # 같은 때 시작했으면 긴 것이 부모다
        indexes.sort(key=lambda i: (spans[i]["t0"], -spans[i]["t1"]))
        open_parents = []
        for index in indexes:
            span = spans[index]
            while open_parents and spans[open_parents[-1]]["t1"] < span["t1"]:
                open_parents.pop()
            if open_parents:
                sums[open_parents[-1]] += span["t1"] - span["t0"]
            open_parents.append(index)
    return sums


def name_totals(runs: list[tuple[dict, list[dict]]]) -> dict[str, dict]:
    """구간 이름별 {줄 수, 길이 합, 자식 길이 합}. 길이 합 − 자식 합 = 설명 안 된 시간."""
    totals = defaultdict(lambda: {"count": 0, "seconds": 0.0, "children": 0.0})
    for _, lines in runs:
        spans = [line for line in lines if line.get("k") == "span"]
        for span, child_sum in zip(spans, child_seconds(spans), strict=True):
            total = totals[span["name"]]
            total["count"] += 1
            total["seconds"] += span["t1"] - span["t0"]
            total["children"] += child_sum
    return dict(totals)


def wall_range(runs: list[tuple[dict, list[dict]]]) -> tuple[float, float] | None:
    """기록이 걸친 유닉스 시각 범위. `head`의 `wall`·`perf` 쌍으로 `perf` 값을 바꾼다."""
    walls = []
    for head, lines in runs:
        walls.append(head["wall"])
        for line in lines:
            for key in ("t0", "t1", "t"):
                if key in line:
                    walls.append(head["wall"] + line[key] - head["perf"])
    return (min(walls), max(walls)) if walls else None


def _started_at(path: Path, prefix: str, suffix: str) -> float | None:
    """표본·GPU 파일 이름에 든 시작 시각. 이름이 규칙과 다르면 None이다."""
    text = path.name.removeprefix(prefix).removesuffix(suffix)
    return float(text) if text.isdigit() else None


def files_in_range(folder: Path, prefix: str, suffix: str, span: tuple[float, float]) -> list[Path]:
    """시작(이름)부터 마지막으로 쓴 때(파일 수정 시각)까지가 기록의 시각 범위와 겹치는 파일들."""
    found = []
    for path in sorted(folder.glob(f"{prefix}*{suffix}")):
        started = _started_at(path, prefix, suffix)
        if started is not None and started <= span[1] and path.stat().st_mtime >= span[0]:
            found.append(path)
    return found


def latest_job_id(folder: Path) -> int | None:
    """기록 파일이 가장 나중에 쓰인 작업의 번호. 기록이 하나도 없으면 None이다."""
    jobs = []
    for path in folder.glob("job*.jsonl"):
        number = path.stem.removeprefix("job")
        if number.isdigit():
            jobs.append((path.stat().st_mtime, int(number)))
    return max(jobs)[1] if jobs else None


def _count_text(count: int, unit: str = "줄") -> str:
    return f"{count}{unit}" if count else "⚠️ 없음"


def _line_count(paths: list[Path]) -> int:
    return sum(len(path.read_text(encoding="utf-8").splitlines()) for path in paths)


def _sample_count(paths: list[Path]) -> int:
    """표본 줄만 센다. 파일 첫 줄(머리 줄)은 표본이 아니라서, 표본이 하나도 없으면 0이 된다."""
    return sum(max(len(path.read_text(encoding="utf-8").splitlines()) - 1, 0) for path in paths)


def _last_gpu_text(paths: list[Path], now: float) -> str:
    """GPU 파일의 마지막 줄이 몇 초 전에 적혔는지. 줄 맨 앞이 표본기가 붙인 유닉스 초다."""
    for path in reversed(paths):
        lines = path.read_text(encoding="utf-8").splitlines()
        if lines:
            try:
                return f"마지막 줄 {now - float(lines[-1].split()[0]):.0f}초 전"
            except (ValueError, IndexError):
                return "마지막 줄의 시각을 못 읽음"
    return ""


def make_summary(
    job_id: int,
    runs: list[tuple[dict, list[dict]]],
    sampler_files: list[Path],
    gpu_files: list[Path],
    now: float,
) -> str:
    """한 화면 요약 글자. 줄 수가 0인 항목은 "⚠️ 없음"으로 찍는다."""
    totals = name_totals(runs)
    kinds = ", ".join(head.get("kind", "?") for head, _ in runs)
    out = [f"작업 {job_id} — 메시지 {len(runs)}개 ({kinds})", "", "[워커 단계]"]
    for name in STAGE_NAMES:
        total = totals.get(name)
        if total is None:
            out.append(f"  {name:<14} ⚠️ 없음")
            continue
        unexplained = total["seconds"] - total["children"]
        out.append(
            f"  {name:<14} {total['count']:>4}줄 {total['seconds']:>9.1f}초"
            f"  (설명 안 된 시간 {unexplained:.1f}초)"
        )
    out += ["", "[구간 이름별]"]
    if not totals:
        out.append("  ⚠️ 없음")
    for name in sorted(totals):
        total = totals[name]
        out.append(f"  {name:<18} {total['count']:>7}줄 {total['seconds']:>10.1f}초")
    out += [
        "",
        "[자원 표본]",
        f"  CPU·메모리 파일 {len(sampler_files)}개, {_count_text(_sample_count(sampler_files))}",
        f"  GPU 파일 {len(gpu_files)}개, {_count_text(_line_count(gpu_files))}"
        f" {_last_gpu_text(gpu_files, now)}".rstrip(),
    ]
    return "\n".join(out)


def make_archive(folder: Path, job_id: int, files: list[Path]) -> Path:
    """파일들을 `timing_job<번호>.tar.gz` 하나로 묶는다. 안에는 폴더 없이 파일 이름만 둔다."""
    archive = folder / f"timing_job{job_id}.tar.gz"
    with tarfile.open(archive, "w:gz") as tar:
        for path in files:
            tar.add(path, arcname=path.name)
    return archive


def collect(folder: Path, job_id: int | None) -> tuple[str, Path] | None:
    """작업 하나의 (요약 글자, 압축 파일 경로). 그 작업의 기록이 없으면 None이다."""
    if job_id is None:
        job_id = latest_job_id(folder)
    record_path = folder / f"job{job_id}.jsonl"
    if job_id is None or not record_path.exists():
        return None
    runs = split_runs(read_jsonl(record_path))
    span = wall_range(runs)
    sampler_files = gpu_files = []
    if span is not None:
        sampler_files = files_in_range(folder, SAMPLER_PREFIX, SAMPLER_SUFFIX, span)
        gpu_files = files_in_range(folder, GPU_PREFIX, GPU_SUFFIX, span)
    summary = make_summary(job_id, runs, sampler_files, gpu_files, time.time())
    archive = make_archive(folder, job_id, [record_path, *sampler_files, *gpu_files])
    return summary, archive


def main(args: list[str]) -> int:
    if len(args) > 1 or (args and not args[0].isdigit()):
        print("사용법: python -m pipeline.timing.collect [작업 번호]")
        return 2
    # AWS 모드의 워커가 기록을 두는 자리와 같다 (worker/paths.py의 aws_timing_dir)
    folder = Path.home() / "timing"
    result = collect(folder, int(args[0]) if args else None)
    if result is None:
        print(f"기록이 없습니다: {folder}")
        return 1
    summary, archive = result
    print(summary)
    print(f"\n압축 파일: {archive} ({archive.stat().st_size / 1024:.0f} KB)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
