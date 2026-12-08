"""그림 도구(D-449)의 계산과 HTML 만들기. 가짜 기록 폴더로 돈다."""

import json
import time

from pipeline.timing import collect, figure


def _span(name, t0, t1, tid=1, thread="MainThread"):
    return {"k": "span", "name": name, "tid": tid, "thread": thread, "t0": t0, "t1": t1, "cpu": 0.5}


def _sample(wall, core_user, thread_user):
    """표본 한 줄. 코어 값은 /proc/stat 순서(user nice system idle iowait …)다."""
    return {
        "wall": wall,
        "perf": 0.0,
        "cores": {"cpu0": [core_user, 0, 0, 1000, 0, 0, 0, 0, 0, 0]},
        "threads": {"1": [thread_user, 0]},
        "children": [{"pid": 77, "name": "ffmpeg", "ticks": [thread_user, 0]}],
        "rss_kb": 2 * 1024 * 1024,
    }


def test_core_rate_from_two_samples():
    # 1초 사이에 한 코어가 50틱 늘었다. 초당 100틱이면 사용률 50%다
    rate = figure.sample_rates(_sample(10.0, 100, 0), _sample(11.0, 150, 25), clk_tck=100)
    assert rate["cores"] == {"cpu0": 50.0}
    assert rate["threads"] == {"1": 25.0}
    assert rate["children"] == {"ffmpeg (77)": 25.0}


def test_rate_uses_real_gap_and_skips_new_threads():
    after = _sample(12.0, 150, 0)
    after["threads"]["9"] = [500, 0]  # 앞 줄에 없던 스레드
    rate = figure.sample_rates(_sample(10.0, 100, 0), after, clk_tck=100)
    # 2초 사이의 50틱이라 25%다
    assert rate["cores"] == {"cpu0": 25.0}
    assert "9" not in rate["threads"]


def test_idle_ticks_are_not_busy():
    before, after = _sample(10.0, 100, 0), _sample(11.0, 100, 0)
    after["cores"]["cpu0"][3] += 100  # idle만 늘었다
    assert figure.sample_rates(before, after, clk_tck=100)["cores"] == {"cpu0": 0.0}


def test_flatten_gives_inner_span_its_time():
    pieces = figure.flatten([(2, 5, "child"), (0, 10, "parent"), (20, 21, "alone")])
    assert pieces == [
        (0, 2, "parent"),
        (2, 5, "child"),
        (5, 10, "parent"),
        (20, 21, "alone"),
    ]


def test_fill_phases_has_no_gap_or_overlap():
    # 두 번째 메시지의 "받기 전 기다림"은 첫 메시지와 겹친 3초가 잘린다
    phases = figure.fill_phases([(0, 10, "a"), (7, 12, "받기 전 기다림"), (15, 20, "a")])
    assert phases == [
        (0, 10, "a"),
        (10, 12, "받기 전 기다림"),
        (12, 15, "메시지 사이"),
        (15, 20, "a"),
    ]


DMON = """\
100.0 #Time        gpu    sm   mem   enc   dec    fb  bar1  newcol
100.0 #HH:MM:SS    Idx     %     %     %     %    MB    MB     x
101.0 12:00:01       0    35    20     0     -  1200     5     7
깨진 줄
102.0 12:00:02       0    40
103.0 #Time        gpu    sm   mem   enc   dec    fb  bar1  newcol
103.5 12:00:03       0    90    30     0     0  1300     5     8
"""


def test_parse_dmon_reads_columns_by_name():
    rows = figure.parse_dmon(DMON)
    assert [wall for wall, _ in rows] == [101.0, 103.5]
    # `-`와 dmon이 찍은 시각은 빠지고, 모르는 열(newcol)은 그대로 읽는다
    assert rows[0][1] == {
        "gpu": 0,
        "sm": 35,
        "mem": 20,
        "enc": 0,
        "fb": 1200,
        "bar1": 5,
        "newcol": 7,
    }
    assert rows[1][1]["dec"] == 0


def test_parse_dmon_without_header_gives_nothing():
    assert figure.parse_dmon("101.0 12:00:01 0 35 20 0 0 1200 5\n") == []


def _record_lines(now):
    """1단계 메시지 하나와 2단계 메시지 하나. 2단계는 now-50초에 시작해 20초 걸렸다."""
    return [
        {"k": "head", "wall": now - 100, "perf": 50.0, "pid": 1, "job": 3, "kind": "stage1"},
        _span("stage1", 50, 56),
        _span("msg", 50, 57),
        {"k": "head", "wall": now - 50, "perf": 5.0, "pid": 1, "job": 3, "kind": "stage2"},
        {"k": "info", "name": "msg.sent", "value": now - 54},
        {"k": "mark", "name": "msg.received", "t": 5.0, "tid": 1},
        _span("q.wait", 8, 9, tid=2, thread="stage-1"),
        _span("yolo", 9, 12, tid=2, thread="stage-1"),
        _span("q.put", 12, 13, tid=2, thread="stage-1"),
        _span("stage2.analysis", 7, 15),
        _span("deid.mask", 16, 19),
        _span("stage2.clips", 15, 20),
        _span("stage2", 6, 22),
        _span("msg", 5, 25),
    ]


def test_build_data_skips_stage1_and_phases_sum_to_total():
    now = 1_000_000.0
    data = figure.build_data(_record_lines(now), [], [])

    assert data["kinds"] == ["stage2"]
    assert "stage1" not in data["names"]
    # 받기 전 4초 + 메시지 20초. 조각 합이 전체와 같다
    assert data["end"] == 24_000
    assert sum(data["phaseSeconds"]) == 24.0
    seconds = dict(zip(data["phaseLabels"], data["phaseSeconds"], strict=True))
    assert seconds["받기 전 기다림"] == 4.0
    assert seconds["영상 분석 (탐지 → 후보 확정)"] == 8.0
    # stage2 16초에서 분석 8초·클립 5초를 뺀 3초가 설명 안 된 시간이다
    assert seconds["2단계의 그 밖"] == 3.0

    labels = [lane["label"] for lane in data["lanes"]]
    assert labels == ["MainThread", "stage-1"]
    # 일함 3초, 앞 기다림 1초, 뒤 막힘 1초
    assert data["lanes"][1]["sums"][:3] == [3.0, 1.0, 1.0]
    table = {row[0]: row for row in data["table"]}
    assert table["stage2"][1:4] == [1, 16.0, 3.0]


def test_two_messages_fill_the_gap_between():
    now = 1_000_000.0
    lines = _record_lines(now)
    # 다음 묶음 메시지. 워커가 다시 켜져 perf가 처음부터 다시 시작했고, 앞 메시지가 끝난 지 30초 뒤에 왔다
    lines += [
        {"k": "head", "wall": now, "perf": 2.0, "pid": 9, "job": 3, "kind": "next_batch"},
        {"k": "info", "name": "msg.sent", "value": now - 1},
        {"k": "mark", "name": "msg.received", "t": 2.0, "tid": 1},
        _span("deid.mask", 3, 7),
        _span("msg", 2, 8),
    ]
    data = figure.build_data(lines, [], [])

    assert data["kinds"] == ["stage2", "next_batch"]
    # 처음(보낸 시각 now-54) ~ 끝(now+6) = 60초. 조각 합이 그것과 같다
    assert data["end"] == 60_000
    assert sum(data["phaseSeconds"]) == 60.0
    seconds = dict(zip(data["phaseLabels"], data["phaseSeconds"], strict=True))
    assert seconds["메시지 사이"] == 29.0
    assert seconds["받기 전 기다림"] == 5.0
    assert seconds["비식별화 가리기"] == 7.0
    # 워커가 다시 켜져 pid가 바뀌면 주 스레드 줄이 따로 생긴다
    assert [lane["label"] for lane in data["lanes"]].count("MainThread") == 2


def test_collect_then_figure(tmp_path):
    now = time.time()
    lines = _record_lines(now)
    (tmp_path / "job3.jsonl").write_text("".join(json.dumps(line) + "\n" for line in lines))
    started = int(now - 120)
    samples = [{"clk_tck": 100, "pid": 1, "wall": now - 120}]
    samples += [_sample(now - 50 + second, 50 * second, 10 * second) for second in range(20)]
    (tmp_path / f"sampler_{started}.jsonl").write_text(
        "".join(json.dumps(line) + "\n" for line in samples)
    )
    gpu = "".join(
        f"{now - 50 + second:.3f} {text}\n"
        for second, text in enumerate(
            ["#Time gpu sm mem fb newcol", "#HH:MM:SS Idx % % MB x"]
            + [f"12:00:{second:02d} 0 {second * 4} 10 1200 3" for second in range(18)]
        )
    )
    (tmp_path / f"gpu_{started}.txt").write_text(gpu)

    summary, archive = collect.collect(tmp_path, 3)
    # 요약의 줄 수가 넣은 줄 수와 같다 (표본은 머리 줄을 뺀 20줄, GPU는 원문 20줄)
    assert "CPU·메모리 파일 1개, 20줄" in summary
    assert "GPU 파일 1개, 20줄" in summary

    out = tmp_path / "out.html"
    assert figure.main([str(archive), str(out)]) == 0
    html = out.read_text(encoding="utf-8")
    assert html.startswith("<!DOCTYPE html>")
    assert "__DATA__" not in html
    # 파일 이름·경로는 HTML에 넣지 않는다 (D-449 바)
    assert str(tmp_path) not in html
    assert "job3.jsonl" not in html

    data = figure.build_data(*figure.load_archive(archive))
    by_label = {series["label"]: series for series in data["gpu"] + data["cpu"]}
    assert by_label["GPU 계산"]["v"][:3] == [0, 4, 8]
    assert "newcol" in by_label  # 모르는 열도 원래 이름으로 그린다
    # 코어는 초당 50틱 → 50%, 주 스레드는 초당 10틱 → 10%
    assert set(by_label["cpu0"]["v"]) == {50.0}
    assert set(by_label["MainThread"]["v"]) == {10.0}
    assert by_label["워커 메모리"]["v"][0] == 2.0
