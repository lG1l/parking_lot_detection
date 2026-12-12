"""처리 시간 그림 도구 (D-449). 팀장 Mac에서 돈다.

실행: `python -m pipeline.timing.figure <압축 파일> <out.html>`

모으기 명령(`collect.py`)이 만든 압축 파일을 읽어 HTML 하나를 만든다. 계산(겹친 구간 펴기,
누적 틱 → 사용률, `dmon` 원문 해석)은 여기 Python에서 하고, HTML 안의 스크립트는 그리기만 한다.

- 1단계(`stage1` 메시지)는 그리지 않는다 (팀장 결정 2026-12-08). 1단계에 딸린 검수 박스 가리기
  (`still_mask` 메시지)도 그리지 않는다. 2단계와 다음 묶음 메시지만 다룬다.
- 시간축은 유닉스 시각 하나다. 구간의 `perf` 값은 `head`의 `wall`·`perf` 쌍으로 바꾼다
  (워커가 다시 켜지면 `perf`가 다시 시작하고, 표본기와 같은 시계인지는 확인하지 않았다).
- HTML에는 숫자와 구간·스레드 이름만 넣는다. 파일 이름·경로는 넣지 않는다 (D-449 바).
"""

import itertools
import json
import sys
import tarfile
from collections import defaultdict
from pathlib import Path

from pipeline.timing.collect import split_runs
from pipeline.timing.sampler import GPU_PREFIX, SAMPLER_PREFIX

# 그리지 않는 메시지 종류
SKIPPED_KINDS = ("stage1", "still_mask")

# 구간의 분류. 스레드 줄의 색이 이것으로 갈린다. 표에 없는 이름은 일함이다
WORK, WAIT, BLOCK, LIMIT, CALL = 0, 1, 2, 3, 4
CATEGORY_OF = {
    "q.wait": WAIT,
    "dec.order_wait": WAIT,
    "deid.frame_wait": WAIT,
    "deid.prepare_wait": WAIT,
    "vlm.collect": WAIT,
    "q.put": BLOCK,
    # 디코더가 다 풀어 둔 청크를 뒤에서 안 가져가 자리가 없는 것이다
    "dec.slot_wait": BLOCK,
    "vlm.slot_wait": LIMIT,
    # 호출 스레드가 VLM의 답을 기다린 시간이다. 이 컴퓨터가 일한 시간이 아니다
    "vlm.call": CALL,
}

# 맨 위 전체 막대에 쓰는 워커 주 스레드의 구간과 화면에 찍는 이름
PHASE_LABELS = {
    "msg": "메시지 처리의 그 밖",
    "stage2": "2단계의 그 밖",
    "stage2.prepare": "준비",
    "stage2.analysis": "영상 분석 (탐지 → 후보 확정)",
    "vlm.collect": "VLM 남은 답 기다림",
    "stage2.db": "결과 쓰기",
    "stage2.clips": "클립 만들기의 그 밖",
    "deid.detect": "비식별화 탐지",
    "deid.track": "비식별화 추적",
    "deid.mask": "비식별화 가리기",
    "deid.upload": "클립 올리기",
}
QUEUE_WAIT = "받기 전 기다림"
BETWEEN = "메시지 사이"

# `nvidia-smi dmon`의 열 이름 → 화면에 찍는 이름. 모르는 열은 원래 이름 그대로 그린다
GPU_LABELS = {
    "sm": "GPU 계산",
    "mem": "GPU 메모리 대역",
    "enc": "GPU 인코더",
    "dec": "GPU 디코더",
    "fb": "GPU 메모리",
}
# 값이 %인 열 (세로축을 100으로 잡는다)
GPU_PERCENT = {"sm", "mem", "enc", "dec", "jpg", "ofa"}
# 장치 번호라 곡선으로 그리지 않는 열
GPU_SKIPPED = {"gpu"}

# 스레드·자식 프로세스 곡선은 CPU를 많이 쓴 것부터 이만큼만 그린다
TOP_THREADS = 8
TOP_CHILDREN = 4

# /proc/stat의 코어 줄에서 "일하지 않은 시간"의 자리: idle 3, iowait 4.
# guest 8·guest_nice 9는 user·nice에 이미 들어 있어 한 번 더 세지 않게 뺀다
_NOT_BUSY = (3, 4, 8, 9)


# ---- 겹친 구간 펴기 ----
def flatten(spans: list[tuple[float, float, str]]) -> list[tuple[float, float, str]]:
    """한 스레드의 (시작, 끝, 이름) 구간들을 겹치지 않는 조각으로 편다.

    구간 안에 구간이 들어 있으면 그 시간은 가장 안쪽 구간의 것이다. 그래서 조각을 이름별로
    더하면 "그 구간에서 안쪽 구간을 뺀 시간"이 나온다. 어떤 구간에도 안 덮인 시간은 조각이 없다.
    """
    pieces = []
    open_spans = []  # (끝, 이름), 바깥 구간부터
    cursor = 0.0

    def emit(until: float) -> float:
        if until > cursor:
            pieces.append((cursor, until, open_spans[-1][1]))
        return max(cursor, until)

    # 같은 때 시작했으면 긴 것이 바깥이다
    for t0, t1, name in sorted(spans, key=lambda span: (span[0], -span[1])):
        while open_spans and open_spans[-1][0] <= t0:
            cursor = emit(open_spans[-1][0])
            open_spans.pop()
        cursor = emit(t0) if open_spans else t0
        open_spans.append((t1, name))
    while open_spans:
        cursor = emit(open_spans[-1][0])
        open_spans.pop()
    return pieces


def fill_phases(items: list[tuple[float, float, str]]) -> list[tuple[float, float, str]]:
    """전체 막대의 조각들을 처음부터 끝까지 빈틈 없이 잇는다 → 조각 길이의 합 = 전체.

    빈틈은 "메시지 사이"로 채운다. 앞 조각과 겹친 부분은 잘라 낸다 (앞 메시지를 처리하는
    동안 다음 메시지가 이미 대기열에 와 있으면 "받기 전 기다림"이 그만큼 짧게 그려진다).
    이웃한 같은 이름의 조각은 하나로 합친다.
    """
    out = []
    cursor = None
    for t0, t1, label in sorted(items):
        if cursor is not None and t0 > cursor:
            out.append((cursor, t0, BETWEEN))
        t0 = t0 if cursor is None else max(t0, cursor)
        if t1 <= t0:
            continue
        if out and out[-1][2] == label and out[-1][1] == t0:
            out[-1] = (out[-1][0], t1, label)
        else:
            out.append((t0, t1, label))
        cursor = t1
    return out


# ---- 누적 틱 → 사용률 ----
def percent(ticks: float, seconds: float, clk_tck: int) -> float:
    """늘어난 틱 수 → 코어 1개를 100으로 본 사용률(%)."""
    return ticks / (seconds * clk_tck) * 100


def busy_ticks(core: list[int]) -> int:
    """`/proc/stat` 코어 한 줄의 누적값에서 일한 틱만 더한다."""
    return sum(value for index, value in enumerate(core) if index not in _NOT_BUSY)


def sample_rates(before: dict, after: dict, clk_tck: int) -> dict | None:
    """이웃한 표본 두 줄의 차이 → 그 사이의 사용률.

    두 줄 사이를 1초로 가정하지 않고 실제 시각 차이로 나눈다. 한쪽 줄에만 있는
    스레드·자식 프로세스(새로 생겼거나 끝난 것)는 건너뛴다.
    """
    seconds = after["wall"] - before["wall"]
    if seconds <= 0:
        return None
    cores = {
        name: percent(busy_ticks(ticks) - busy_ticks(before["cores"][name]), seconds, clk_tck)
        for name, ticks in after["cores"].items()
        if name in before["cores"]
    }
    threads = {
        tid: percent(sum(ticks) - sum(before["threads"][tid]), seconds, clk_tck)
        for tid, ticks in after["threads"].items()
        if tid in before["threads"]
    }
    old_children = {child["pid"]: child for child in before["children"]}
    children = {
        f"{child['name']} ({child['pid']})": percent(
            sum(child["ticks"]) - sum(old_children[child["pid"]]["ticks"]), seconds, clk_tck
        )
        for child in after["children"]
        if child["pid"] in old_children
    }
    return {
        "wall": after["wall"],
        "seconds": seconds,
        "cores": cores,
        "threads": threads,
        "children": children,
        "rss_kb": after.get("rss_kb"),
    }


def file_rates(lines: list[dict]) -> list[dict]:
    """표본 파일 하나의 줄들 → 사용률 줄들. 첫 줄은 초당 틱 수가 든 머리 줄이다."""
    if not lines or "clk_tck" not in lines[0]:
        return []
    samples = [line for line in lines[1:] if "cores" in line]
    rates = []
    for before, after in itertools.pairwise(samples):
        rate = sample_rates(before, after, lines[0]["clk_tck"])
        if rate is not None:
            rates.append(rate)
    return rates


# ---- dmon 원문 해석 ----
def _number(text: str) -> float | None:
    try:
        return float(text)
    except ValueError:
        return None


def parse_dmon(text: str) -> list[tuple[float, dict[str, float]]]:
    """표본기가 받은 `nvidia-smi dmon` 원문 → (받은 유닉스 초, {열 이름: 값}) 목록.

    줄 맨 앞은 표본기가 붙인 시각이다. 열은 자리가 아니라 `#`으로 시작하는 이름 줄로 맞춘다.
    이름 줄은 중간에 되풀이되고 그 아래에 단위 줄이 따라온다. 값이 `-`이거나 숫자가 아닌
    칸(dmon이 찍은 시각 등)은 뺀다. 이름 줄을 보기 전의 줄과 칸 수가 안 맞는 줄은 버린다.
    """
    rows = []
    names = None
    for line in text.splitlines():
        parts = line.split()
        wall = _number(parts[0]) if parts else None
        if wall is None or len(parts) < 2:
            continue
        if parts[1].startswith("#"):
            header = " ".join(parts[1:]).lstrip("#").split()
            # 이름 줄에는 `gpu` 열이 있다. 없으면 단위 줄이다
            if "gpu" in header:
                names = header
            continue
        if names is None or len(parts) - 1 != len(names):
            continue
        values = {}
        for name, value_text in zip(names, parts[1:], strict=True):
            value = _number(value_text)
            if value is not None:
                values[name] = value
        rows.append((wall, values))
    return rows


# ---- 압축 파일 읽기 ----
def _parse_jsonl(text: str) -> list[dict]:
    """JSONL 글자의 줄들. 쓰는 도중에 모아 끝 줄이 잘렸으면 그 줄은 버린다."""
    lines = []
    for line in text.splitlines():
        try:
            lines.append(json.loads(line))
        except ValueError:
            continue
    return lines


def load_archive(path: Path) -> tuple[list[dict], list[list[dict]], list[str]]:
    """압축 파일 → (기록 줄, 표본 파일별 줄, GPU 파일별 원문). 디스크에 풀지 않고 읽는다."""
    record_lines, sampler_files, gpu_texts = [], [], []
    with tarfile.open(path) as tar:
        for member in sorted(tar.getmembers(), key=lambda member: member.name):
            file = tar.extractfile(member)
            if file is None:
                continue
            text = file.read().decode("utf-8", errors="replace")
            name = Path(member.name).name
            if name.startswith(SAMPLER_PREFIX):
                sampler_files.append(_parse_jsonl(text))
            elif name.startswith(GPU_PREFIX):
                gpu_texts.append(text)
            elif name.startswith("job"):
                record_lines += _parse_jsonl(text)
    return record_lines, sampler_files, gpu_texts


# ---- HTML에 넣을 값 만들기 ----
def _wall_spans(runs: list[tuple[dict, list[dict]]]) -> list[dict]:
    """그릴 메시지들의 구간 줄. `t0`·`t1`을 유닉스 시각으로 바꾸고 워커 pid를 붙인다."""
    spans = []
    for head, lines in runs:
        offset = head["wall"] - head["perf"]
        for line in lines:
            if line.get("k") == "span":
                moved = {"t0": line["t0"] + offset, "t1": line["t1"] + offset}
                spans.append({**line, **moved, "pid": head.get("pid")})
    return spans


def _queue_waits(runs: list[tuple[dict, list[dict]]]) -> list[tuple[float, float, str]]:
    """메시지마다 (보낸 시각, 받은 시각, "받기 전 기다림"). 보낸 시각은 AWS 모드에만 있다."""
    waits = []
    for head, lines in runs:
        offset = head["wall"] - head["perf"]
        sent = [line["value"] for line in lines if line.get("name") == "msg.sent"]
        got = [line["t"] + offset for line in lines if line.get("name") == "msg.received"]
        if sent and got and got[0] > sent[0]:
            waits.append((sent[0], got[0], QUEUE_WAIT))
    return waits


def _phases(spans: list[dict], waits: list[tuple[float, float, str]]) -> list[tuple]:
    """전체 막대의 조각. 워커 주 스레드(`msg` 구간을 적은 스레드)의 단계 구간을 편 것이다."""
    main_threads = {(span["pid"], span["tid"]) for span in spans if span["name"] == "msg"}
    stage_spans = [
        (span["t0"], span["t1"], span["name"])
        for span in spans
        if (span["pid"], span["tid"]) in main_threads and span["name"] in PHASE_LABELS
    ]
    pieces = [(t0, t1, PHASE_LABELS[name]) for t0, t1, name in flatten(stage_spans)]
    return fill_phases(pieces + waits)


def _thread_order(label: str) -> tuple[int, str]:
    """스레드 줄을 놓는 순서: 워커 주 → 디코더 → 단계 → 나머지."""
    for rank, prefix in enumerate(("MainThread", "decoder-", "stage-")):
        if label.startswith(prefix):
            return rank, label
    return 3, label


def _lanes(spans: list[dict], origin: float, names: list[str]) -> list[dict]:
    """스레드마다 한 줄. 조각은 (시작 ms, 끝 ms, 이름 번호) 세 배열로 넣는다.

    실제 기록은 구간이 수십만 개라 조각마다 dict를 만들면 HTML이 수십 MB가 된다.
    """
    name_id = {name: index for index, name in enumerate(names)}
    by_thread = defaultdict(list)
    for span in spans:
        key = (span["pid"], span["tid"], span["thread"])
        by_thread[key].append((span["t0"], span["t1"], span["name"]))
    lanes = []
    for (_, _, label), thread_spans in by_thread.items():
        sums = [0.0] * (CALL + 1)
        by_name = defaultdict(float)
        starts, ends, name_ids = [], [], []
        for t0, t1, name in flatten(thread_spans):
            sums[CATEGORY_OF.get(name, WORK)] += t1 - t0
            by_name[name] += t1 - t0
            start, end = round((t0 - origin) * 1000), round((t1 - origin) * 1000)
            # 1ms보다 짧아 같은 값으로 떨어진 조각은 그리지 않는다 (합계에는 위에서 더했다)
            if end > start:
                starts.append(start)
                ends.append(end)
                name_ids.append(name_id[name])
        top_names = sorted(by_name, key=by_name.get, reverse=True)[:3]
        lanes.append(
            {
                "label": label,
                "desc": " · ".join(top_names),
                "sums": [round(value, 3) for value in sums],
                "s": starts,
                "e": ends,
                "n": name_ids,
            }
        )
    lanes.sort(key=lambda lane: (_thread_order(lane["label"]), lane["s"][:1]))
    return lanes


def _name_table(spans: list[dict]) -> list[list]:
    """구간 이름별 [이름, 줄 수, 길이 합, 안쪽 구간을 뺀 시간, CPU 합]."""
    rows = defaultdict(lambda: [0, 0.0, 0.0, 0.0])
    by_thread = defaultdict(list)
    for span in spans:
        row = rows[span["name"]]
        row[0] += 1
        row[1] += span["t1"] - span["t0"]
        row[3] += span.get("cpu", 0.0)
        by_thread[(span["pid"], span["tid"])].append((span["t0"], span["t1"], span["name"]))
    for thread_spans in by_thread.values():
        for t0, t1, name in flatten(thread_spans):
            rows[name][2] += t1 - t0
    return [[name, row[0], *(round(value, 3) for value in row[1:])] for name, row in rows.items()]


def _series(label: str, desc: str, unit: str, top: float | None, points: list[tuple]) -> dict:
    """곡선 하나. 점은 (ms, 값)이고 값이 None이면 선을 거기서 끊는다."""
    return {
        "label": label,
        "desc": desc,
        "unit": unit,
        "max": top,
        "t": [round(t) for t, _ in points],
        "v": [None if value is None else round(value, 2) for _, value in points],
    }


def _keyed_points(rates: list[dict | None], origin: float, group: str, key: str) -> list[tuple]:
    """사용률 줄들에서 한 스레드·자식 프로세스의 점들. 그 줄에 없으면 None(끊김)이다."""
    points = []
    for rate in rates:
        if rate is None:
            points.append((points[-1][0] if points else 0, None))
        else:
            points.append(((rate["wall"] - origin) * 1000, rate[group].get(key)))
    return points


def _top_keys(rates: list[dict | None], group: str, count: int) -> list[str]:
    """CPU 시간(사용률 × 그 사이 시간)을 많이 쓴 순서로 스레드·자식 프로세스를 고른다."""
    used = defaultdict(float)
    for rate in rates:
        if rate is not None:
            for key, value in rate[group].items():
                used[key] += value * rate["seconds"]
    return sorted(used, key=used.get, reverse=True)[:count]


def _cpu_series(sampler_files: list[list[dict]], spans: list[dict], span: tuple) -> list[dict]:
    """표본 파일들 → CPU 합계·코어별·메모리·스레드별·자식 프로세스별 곡선."""
    origin, end = span
    rates = []
    for lines in sampler_files:
        inside = [rate for rate in file_rates(lines) if origin <= rate["wall"] <= end]
        if inside:
            # 표본 파일이 바뀌는 자리(워커가 다시 켜졌다)에서는 선을 잇지 않는다
            rates += [None, *inside] if rates else inside
    if not rates:
        return []

    def points(value_of) -> list[tuple]:
        return [
            (0, None) if rate is None else ((rate["wall"] - origin) * 1000, value_of(rate))
            for rate in rates
        ]

    cores = sorted({name for rate in rates if rate for name in rate["cores"]})
    full = f"코어 {len(cores)}개 = {len(cores) * 100}%"
    series = [
        _series("CPU 합계", full, "%", len(cores) * 100, points(lambda r: sum(r["cores"].values())))
    ]
    for core in cores:
        series.append(_series(core, "", "%", 100, points(lambda r, c=core: r["cores"].get(c))))
    memory = points(lambda r: None if r["rss_kb"] is None else r["rss_kb"] / 1024 / 1024)
    series.append(_series("워커 메모리", "RSS", "GB", None, memory))
    # 스레드 번호의 이름은 기록의 구간 줄에서 찾는다. 없으면 OpenCV·torch 등이 만든 스레드다
    thread_names = {str(item["tid"]): item["thread"] for item in spans}
    for tid in _top_keys(rates, "threads", TOP_THREADS):
        label = thread_names.get(tid, f"스레드 {tid}")
        desc = "코어 1개 = 100%" if tid in thread_names else "기록에 이름이 없는 스레드"
        series.append(_series(label, desc, "%", 100, _keyed_points(rates, origin, "threads", tid)))
    for child in _top_keys(rates, "children", TOP_CHILDREN):
        points_of_child = _keyed_points(rates, origin, "children", child)
        series.append(_series(child, "자식 프로세스", "%", None, points_of_child))
    return series


def _gpu_series(gpu_texts: list[str], span: tuple[float, float]) -> list[dict]:
    """GPU 원문들 → 열마다 곡선 하나. 아는 열을 먼저, 모르는 열은 원래 이름으로 뒤에 놓는다."""
    origin, end = span
    rows = []
    for text in gpu_texts:
        inside = [row for row in parse_dmon(text) if origin <= row[0] <= end]
        if inside:
            rows += [None, *inside] if rows else inside
    columns = []
    for row in rows:
        for name in row[1] if row else ():
            if name not in columns and name not in GPU_SKIPPED:
                columns.append(name)
    columns.sort(key=lambda name: name not in GPU_LABELS)
    series = []
    for name in columns:
        points = [
            (0, None) if row is None else ((row[0] - origin) * 1000, row[1].get(name))
            for row in rows
        ]
        percent_column = name in GPU_PERCENT
        series.append(
            _series(
                GPU_LABELS.get(name, name),
                f"dmon의 {name} 열",
                "%" if percent_column else "",
                100 if percent_column else None,
                points,
            )
        )
    return series


def build_data(
    record_lines: list[dict], sampler_files: list[list[dict]], gpu_texts: list[str]
) -> dict:
    """기록·표본·GPU 원문 → HTML에 넣을 값. 시각은 모두 "그림의 시작부터 몇 ms"다."""
    all_runs = split_runs(record_lines)
    runs = [run for run in all_runs if run[0].get("kind") not in SKIPPED_KINDS]
    spans = _wall_spans(runs)
    phases = _phases(spans, _queue_waits(runs))
    starts = [span["t0"] for span in spans] + [phase[0] for phase in phases]
    ends = [span["t1"] for span in spans] + [phase[1] for phase in phases]
    origin, end = (min(starts), max(ends)) if starts else (0.0, 0.0)

    names = sorted({span["name"] for span in spans})
    phase_labels = list(dict.fromkeys(label for _, _, label in phases))
    heads = [head for head, _ in runs]
    # 영상 정보는 1단계 메시지에 적혀 있어서 값 줄은 모든 메시지에서 찾는다. 보낸 시각은 뺀다
    infos = {}
    for _, lines in all_runs:
        for line in lines:
            if line.get("k") == "info" and line.get("name") != "msg.sent":
                infos[line["name"]] = line.get("value")
    return {
        "job": heads[0].get("job") if heads else None,
        "kinds": [head.get("kind") for head in heads],
        "commit": heads[-1].get("commit", "") if heads else "",
        "consts": heads[-1].get("consts", {}) if heads else {},
        "infos": infos,
        "end": round((end - origin) * 1000),
        "phaseLabels": phase_labels,
        "phases": [
            [round((t0 - origin) * 1000), round((t1 - origin) * 1000), phase_labels.index(label)]
            for t0, t1, label in phases
        ],
        "phaseSeconds": [
            round(sum(t1 - t0 for t0, t1, label in phases if label == wanted), 3)
            for wanted in phase_labels
        ],
        "names": names,
        "cats": [CATEGORY_OF.get(name, WORK) for name in names],
        "lanes": _lanes(spans, origin, names),
        "table": sorted(_name_table(spans), key=lambda row: -row[2]),
        "gpu": _gpu_series(gpu_texts, (origin, end)),
        "cpu": _cpu_series(sampler_files, spans, (origin, end)),
    }


def make_html(data: dict) -> str:
    """값을 HTML 글자 안에 넣는다. `</`는 스크립트를 끝내지 못하게 바꿔 둔다."""
    text = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
    return _PAGE.replace("__DATA__", text)


def make_figure(archive: Path, out_path: Path) -> dict:
    """압축 파일 하나로 HTML 하나를 만든다. 넣은 값을 돌려준다."""
    data = build_data(*load_archive(archive))
    out_path.write_text(make_html(data), encoding="utf-8")
    return data


def main(args: list[str]) -> int:
    if len(args) != 2:
        print("사용법: python -m pipeline.timing.figure <압축 파일> <out.html>")
        return 2
    data = make_figure(Path(args[0]), Path(args[1]))
    if not data["lanes"]:
        print("⚠️ 그릴 구간이 없습니다 (2단계·다음 묶음 메시지의 기록이 비어 있다)")
        return 1
    print(f"작업 {data['job']} — 메시지 {len(data['kinds'])}개, 스레드 줄 {len(data['lanes'])}개")
    print(f"그림: {args[1]}")
    return 0


# 브라우저가 그리는 쪽. 값은 위에서 다 계산했고 여기서는 보이는 범위를 화면 칸으로 나눠 칠만 한다.
# 바깥 글꼴·스크립트를 부르지 않는다 (파일 하나로 열린다).
_PAGE = """<!DOCTYPE html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>처리 시간 그림</title>
<style>
:root{
  --bg:#f4f6f9; --panel:#ffffff; --track:#eef1f6; --ink:#1a2130; --ink2:#586275; --line:#dde2ea;
  --work:#2457c5; --wait:#c3ccda; --block:#e08a1e; --limit:#6d4fd6; --call:#12806a;
  --p0:#2457c5; --p1:#12806a; --p2:#6d4fd6; --p3:#c9781a; --p4:#c2477a; --p5:#3d8fb8;
  --p6:#7a9a2e; --p7:#a05a3c; --quiet:#b4bccb;
  --num:ui-monospace,Menlo,Consolas,monospace;
}
@media (prefers-color-scheme: dark){
  :root{
    color-scheme:dark;
    --bg:#11141a; --panel:#191e27; --track:#222935; --ink:#e7ebf2; --ink2:#99a4b6; --line:#2c3441;
    --work:#6f9bff; --wait:#3d4759; --block:#f0a640; --limit:#a593f5; --call:#4cc5a6;
    --p0:#6f9bff; --p1:#4cc5a6; --p2:#a593f5; --p3:#f0a640; --p4:#ec7fab; --p5:#6cc0e6;
    --p6:#a9c95a; --p7:#d08a68; --quiet:#4a5466;
  }
}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font-size:15px;line-height:1.6;
  font-family:"Apple SD Gothic Neo","Malgun Gothic",system-ui,sans-serif}
main{max-width:1280px;margin:0 auto;padding:28px 16px 64px;display:flex;flex-direction:column;gap:20px}
h1{font-size:26px;font-weight:600;margin:0}
h2{font-size:17px;font-weight:600;margin:0}
p{margin:0}
section{background:var(--panel);border:1px solid var(--line);border-radius:10px;padding:20px;
  display:flex;flex-direction:column;gap:12px}
.note{color:var(--ink2);font-size:13px;max-width:90ch}
.num{font-family:var(--num);font-variant-numeric:tabular-nums}
.total{font-family:var(--num);font-size:36px;font-weight:500}
.keys{display:flex;flex-wrap:wrap;gap:6px 18px;font-size:13px;color:var(--ink2)}
.keys span{display:inline-flex;align-items:center;gap:6px}
.sw{width:14px;height:14px;border-radius:3px;display:inline-block;flex:none}
.scroll{overflow-x:auto}
.wide{min-width:900px}
.lane{display:grid;grid-template-columns:200px minmax(0,1fr) 170px;gap:14px;align-items:center;
  padding:6px 0;border-top:1px solid var(--line)}
.lane.plain{border-top:0}
.lane .name{font-weight:500;font-size:14px;line-height:1.4;overflow-wrap:anywhere}
.lane .desc{font-size:12px;color:var(--ink2);line-height:1.4;overflow-wrap:anywhere}
.lane .sum{font-family:var(--num);font-size:12px;color:var(--ink2);line-height:1.5}
canvas{display:block;width:100%;background:var(--track);border-radius:4px;cursor:crosshair}
canvas.axis{background:none;cursor:default}
table{border-collapse:collapse;width:100%;font-size:13px}
th,td{text-align:left;padding:6px 10px;border-top:1px solid var(--line)}
th{font-weight:500;color:var(--ink2);border-top:0;white-space:nowrap}
td.num,th.num{text-align:right;white-space:nowrap}
button{font:inherit;font-size:13px;padding:3px 12px;border:1px solid var(--line);border-radius:6px;
  background:var(--track);color:var(--ink);cursor:pointer}
#bar{position:sticky;top:0;z-index:2;background:var(--panel);border:1px solid var(--line);
  border-radius:10px;padding:8px 16px;display:flex;flex-wrap:wrap;gap:8px 16px;align-items:center;
  font-size:13px}
#brush{position:fixed;display:none;background:var(--work);opacity:.2;pointer-events:none;z-index:3}
</style>
</head>
<body>
<main>
<header>
  <h1>처리 시간 그림</h1>
  <p class="note" id="about"></p>
</header>
<div id="bar">
  <span>보는 범위 <b class="num" id="range"></b></span>
  <button id="reset">전체 보기</button>
  <span class="note">그림 위에서 가로로 끌면 그 범위를 확대합니다. 두 번 누르면 전체로 돌아갑니다.</span>
</div>
<section>
  <h2>전체</h2>
  <div><span>총 소요시간 </span><span class="total" id="total"></span></div>
  <p class="note">2단계와 다음 묶음 메시지만 그립니다. 조각의 합이 총 소요시간입니다 (받기 전 기다림과 메시지 사이의 빈 시간도 들어갑니다). 옅은 띠는 지금 보는 범위입니다.</p>
  <div class="scroll"><div class="wide" id="phases"></div></div>
  <div class="scroll"><table id="phasetable"></table></div>
</section>
<section>
  <h2>스레드</h2>
  <div class="keys" id="catkeys"></div>
  <p class="note">가로는 실제로 흐른 시간입니다. 화면의 한 칸(1픽셀)마다 그 시간을 무엇에 썼는지 비율로 쌓습니다.
  아무 색도 없는 자리는 어떤 구간에도 들지 않은 시간입니다.
  워커 주 스레드는 다른 스레드가 끝나기를 기다리는 시간도 단계 구간 안이라 일함 색으로 그려집니다. 실제로 일했는지는 아래 자원 곡선의 스레드 CPU로 봅니다.</p>
  <div class="scroll"><div class="wide" id="lanes"></div></div>
</section>
<section>
  <h2>스레드별 합계</h2>
  <p class="note">일함이 대부분이고 기다림·막힘이 거의 없는 줄이 병목 후보입니다.</p>
  <div class="scroll"><table id="lanetable"></table></div>
</section>
<section>
  <h2>자원 사용</h2>
  <p class="note">표본은 1초마다 한 점입니다. 위의 스레드 줄과 같은 시간축입니다. 오른쪽 숫자는 보는 범위의 평균과 최대입니다.</p>
  <div class="scroll"><div class="wide" id="res"></div></div>
</section>
<section>
  <h2>구간 합계</h2>
  <p class="note">"안쪽 구간을 뺀 시간"은 그 구간 안에서 더 잘게 잰 구간에 들지 않은 시간입니다.
  단계 구간(msg, stage2 등)에서는 이것이 "설명 안 된 시간"입니다.</p>
  <div class="scroll"><table id="nametable"></table></div>
</section>
</main>
<div id="brush"></div>
<script>
(function(){
var D=__DATA__;
var CATS=[['일함','--work'],['앞 기다림','--wait'],['뒤 막힘','--block'],
  ['VLM 상한 기다림','--limit'],['VLM 답 기다림','--call']];
var STACK=[0,4,1,3,2]; // 아래부터 쌓는 순서
var QUIET=['받기 전 기다림','메시지 사이'];
var v0=0,v1=Math.max(D.end,1),draws=[];
function css(n){return getComputedStyle(document.documentElement).getPropertyValue(n).trim()}
function el(t,c,x){var e=document.createElement(t);if(c)e.className=c;if(x!=null)e.textContent=x;return e}
function fmt(s){var m=Math.floor(s/60);return(m?m+'분 ':'')+(s-m*60).toFixed(1)+'초'}
function clock(ms){var s=ms/1000,m=Math.floor(s/60);return m+':'+(s-m*60<10?'0':'')+(s-m*60).toFixed(1)}
function pct(a,b){return b?Math.round(a/b*100)+'%':'-'}
function phaseColor(i){return QUIET.indexOf(D.phaseLabels[i])>=0?css('--quiet'):css('--p'+(i%8))}
function setup(cv){var r=cv.getBoundingClientRect(),d=window.devicePixelRatio||1;
  cv.width=Math.max(1,Math.round(r.width*d));cv.height=Math.round(r.height*d);
  var g=cv.getContext('2d');g.setTransform(d,0,0,d,0,0);g.clearRect(0,0,r.width,r.height);
  return{g:g,w:r.width,h:r.height}}
function lane(host,name,desc,height,plain){
  var r=el('div','lane'+(plain?' plain':'')),l=el('div'),c=el('canvas'),s=el('div','sum');
  c.style.height=height+'px';l.append(el('div','name',name));if(desc)l.append(el('div','desc',desc));
  r.append(l,c,s);host.append(r);return{cv:c,sum:s}}
function sumLine(host,key,text){var d=el('div');d.append(el('b',null,key+' '),document.createTextNode(text));host.append(d)}

// 시간축
function axis(host){
  var L=lane(host,'','',20,true);L.cv.className='axis';
  draws.push(function(){var c=setup(L.cv),g=c.g,span=v1-v0,steps=[100,200,500,1000,2000,5000,10000,30000,60000,120000,300000,600000,1800000],step=steps[steps.length-1];
    for(var i=0;i<steps.length;i++)if(span/steps[i]<=10){step=steps[i];break}
    g.fillStyle=css('--ink2');g.font='11px '+css('--num');g.textBaseline='middle';
    for(var t=Math.ceil(v0/step)*step;t<=v1;t+=step){var x=(t-v0)/span*c.w;g.fillRect(x,0,1,4);
      g.textAlign=x<20?'left':x>c.w-20?'right':'center';g.fillText(clock(t),x,12)}})}

// 끌어서 확대. full이면 그 그림은 늘 전체 범위를 그린다
function zoomable(cv,full){
  var brush=document.getElementById('brush'),x0=null;
  cv.addEventListener('mousedown',function(e){x0=e.clientX;e.preventDefault()});
  window.addEventListener('mousemove',function(e){if(x0===null)return;var r=cv.getBoundingClientRect();
    var a=Math.max(r.left,Math.min(x0,e.clientX)),b=Math.min(r.right,Math.max(x0,e.clientX));
    brush.style.cssText='display:block;left:'+a+'px;top:'+r.top+'px;width:'+(b-a)+'px;height:'+r.height+'px'});
  window.addEventListener('mouseup',function(e){if(x0===null)return;var r=cv.getBoundingClientRect();
    var a=(Math.min(x0,e.clientX)-r.left)/r.width,b=(Math.max(x0,e.clientX)-r.left)/r.width;
    var px=Math.abs(e.clientX-x0);x0=null;brush.style.display='none';if(px<5)return;
    a=Math.max(0,a);b=Math.min(1,b);var lo=full?0:v0,span=full?D.end:v1-v0;
    if((b-a)*span<2)return;view(lo+a*span,lo+b*span)});
  cv.addEventListener('dblclick',function(){view(0,D.end)})}
function view(a,b){v0=a;v1=Math.max(b,a+1);redraw()}
function redraw(){document.getElementById('range').textContent=clock(v0)+' ~ '+clock(v1)+' ('+fmt((v1-v0)/1000)+')';
  draws.forEach(function(f){f()})}

// 전체 막대
(function(){
  var host=document.getElementById('phases'),L=lane(host,'워커 주 스레드','받기 전 기다림 + 단계',44,true);
  zoomable(L.cv,true);
  draws.push(function(){var c=setup(L.cv),g=c.g,end=Math.max(D.end,1);
    D.phases.forEach(function(p){g.fillStyle=phaseColor(p[2]);var x=p[0]/end*c.w;g.fillRect(x,0,Math.max((p[1]-p[0])/end*c.w,0.5),c.h)});
    g.fillStyle='rgba(128,128,128,.28)';g.fillRect(0,0,v0/end*c.w,c.h);g.fillRect(v1/end*c.w,0,c.w,c.h)});
  var total=D.phaseSeconds.reduce(function(a,b){return a+b},0);
  document.getElementById('total').textContent=fmt(total);
  sumLine(L.sum,'조각 합',fmt(total));sumLine(L.sum,'처음~끝',fmt(D.end/1000));
  var tb=document.getElementById('phasetable');
  tb.innerHTML='<thead><tr><th></th><th>조각</th><th class="num">시간</th><th class="num">비율</th></tr></thead>';
  var body=el('tbody');tb.append(body);
  D.phaseLabels.forEach(function(name,i){var tr=el('tr'),td=el('td'),sw=el('span','sw');sw.style.background=phaseColor(i);td.append(sw);
    tr.append(td,el('td',null,name),el('td','num',fmt(D.phaseSeconds[i])),el('td','num',pct(D.phaseSeconds[i],total)));body.append(tr)});
  var tr=el('tr');tr.append(el('td'),el('td',null,'합'),el('td','num',fmt(total)),el('td','num','100%'));body.append(tr)})();

// 스레드 줄
(function(){
  var keys=document.getElementById('catkeys');
  CATS.forEach(function(c){var s=el('span'),sw=el('span','sw');sw.style.background='var('+c[1]+')';s.append(sw,document.createTextNode(c[0]));keys.append(s)});
  var host=document.getElementById('lanes');axis(host);
  var NC=CATS.length;
  D.lanes.forEach(function(T){
    var L=lane(host,T.label,T.desc,46);zoomable(L.cv,false);
    var all=T.sums.reduce(function(a,b){return a+b},0);
    T.sums.forEach(function(v,i){if(v>0)sumLine(L.sum,CATS[i][0],fmt(v)+' ('+pct(v,all)+')')});
    function first(t){var lo=0,hi=T.s.length;while(lo<hi){var m=(lo+hi)>>1;if(T.e[m]<=t)lo=m+1;else hi=m}return lo}
    draws.push(function(){var c=setup(L.cv),g=c.g,W=Math.max(1,Math.floor(c.w)),per=(v1-v0)/W,acc=new Float64Array(W*NC);
      for(var i=first(v0);i<T.s.length&&T.s[i]<v1;i++){
        var cat=D.cats[T.n[i]],a=Math.max(T.s[i],v0),b=Math.min(T.e[i],v1),x=Math.floor((a-v0)/per);
        while(a<b&&x<W){var z=Math.min(b,v0+(x+1)*per);if(z>a){acc[x*NC+cat]+=z-a;a=z}x++}}
      var colors=CATS.map(function(k){return css(k[1])});
      for(var x2=0;x2<W;x2++){var y=c.h;for(var k=0;k<NC;k++){var cat2=STACK[k],hh=Math.min(1,acc[x2*NC+cat2]/per)*c.h;
        if(hh>0){g.fillStyle=colors[cat2];g.fillRect(x2,y-hh,1,hh);y-=hh}}}});
    L.cv.addEventListener('mousemove',function(e){var r=L.cv.getBoundingClientRect(),t=v0+(e.clientX-r.left)/r.width*(v1-v0),i=first(t);
      L.cv.title=clock(t)+(i<T.s.length&&T.s[i]<=t?' · '+D.names[T.n[i]]+' ('+((T.e[i]-T.s[i])/1000).toFixed(3)+'초)':' · 구간 없음')})});
  var tb=document.getElementById('lanetable');
  tb.innerHTML='<thead><tr><th>스레드</th>'+CATS.map(function(c){return '<th class="num">'+c[0]+'</th>'}).join('')+'<th class="num">일함 비율</th></tr></thead>';
  var body=el('tbody');tb.append(body);
  D.lanes.forEach(function(T){var tr=el('tr'),all=T.sums.reduce(function(a,b){return a+b},0);tr.append(el('td',null,T.label));
    T.sums.forEach(function(v){tr.append(el('td','num',v>0?fmt(v):'없음'))});tr.append(el('td','num',pct(T.sums[0],all)));body.append(tr)})})();

// 자원 곡선
(function(){
  var host=document.getElementById('res');
  if(!D.gpu.length&&!D.cpu.length){host.append(el('p','note','⚠️ 표본이 없습니다 (로컬 모드의 기록이거나 표본 파일이 비어 있습니다).'));return}
  axis(host);
  D.gpu.concat(D.cpu).forEach(function(S){
    var top=S.max;if(top==null){top=0;S.v.forEach(function(v){if(v!=null&&v>top)top=v});top=top||1}
    var L=lane(host,S.label,S.desc,54);zoomable(L.cv,false);
    draws.push(function(){var c=setup(L.cv),g=c.g,span=v1-v0,open=false,n=0,sum=0,mx=0,lastX=0;
      var line=css('--work');g.strokeStyle=line;g.lineWidth=1.5;g.fillStyle=line;
      function close(){if(open){g.stroke();g.lineTo(lastX,c.h);g.closePath()}open=false}
      for(var i=0;i<S.t.length;i++){var v=S.v[i];
        if(v==null){close();continue}
        var x=(S.t[i]-v0)/span*c.w,y=c.h-2-Math.min(v/top,1)*(c.h-6);
        if(S.t[i]>=v0&&S.t[i]<=v1){n++;sum+=v;if(v>mx)mx=v}
        if(!open){g.beginPath();g.moveTo(x,y);open=true}else g.lineTo(x,y);lastX=x}
      close();
      g.fillStyle=css('--ink2');g.font='10px '+css('--num');g.textBaseline='top';g.textAlign='left';
      g.fillText((Math.round(top*10)/10)+S.unit,4,2);
      L.sum.textContent='';
      if(n){sumLine(L.sum,'평균',(sum/n).toFixed(1)+S.unit);sumLine(L.sum,'최대',mx.toFixed(1)+S.unit)}
      else sumLine(L.sum,'표본','없음')})})})();

// 구간 합계 표와 머리말
(function(){
  var tb=document.getElementById('nametable');
  tb.innerHTML='<thead><tr><th>구간 이름</th><th class="num">줄 수</th><th class="num">길이 합</th><th class="num">안쪽 구간을 뺀 시간</th><th class="num">CPU 시간</th><th class="num">줄당 평균</th></tr></thead>';
  var body=el('tbody');tb.append(body);
  D.table.forEach(function(r){var tr=el('tr');
    tr.append(el('td','num',r[0]),el('td','num',String(r[1])),el('td','num',fmt(r[2])),el('td','num',fmt(r[3])),el('td','num',fmt(r[4])),el('td','num',r[2]/r[1]<1?(r[2]/r[1]*1000).toFixed(1)+'ms':fmt(r[2]/r[1])));
    tr.firstChild.style.textAlign='left';body.append(tr)});
  var parts=['작업 '+D.job,'메시지 '+D.kinds.length+'개 ('+D.kinds.join(', ')+')','커밋 '+(D.commit||'모름')];
  Object.keys(D.infos).forEach(function(k){parts.push(k+' '+JSON.stringify(D.infos[k]))});
  Object.keys(D.consts).forEach(function(k){parts.push(k+'='+D.consts[k])});
  document.getElementById('about').textContent=parts.join(' · ')})();

document.getElementById('reset').addEventListener('click',function(){view(0,D.end)});
window.addEventListener('resize',redraw);
redraw();
})();
</script>
</body>
</html>
"""


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
