"""모으기 명령(D-449)의 합계 계산·요약·압축 파일. 가짜 기록 폴더로 돈다."""

import json
import tarfile
import time

from pipeline.timing import collect


def _span(name, t0, t1, tid=1):
    return {"k": "span", "name": name, "tid": tid, "thread": "t", "t0": t0, "t1": t1, "cpu": 0.0}


def test_child_seconds_by_containment():
    # 줄은 끝난 순서라 자식이 먼저 나온다. 부모 0~10초, 자식 0~3초·5~9초 (같은 스레드)
    spans = [_span("child", 0, 3), _span("child", 5, 9), _span("parent", 0, 10)]
    assert collect.child_seconds(spans) == [0.0, 0.0, 7.0]
    totals = collect.name_totals([({}, spans)])
    assert totals["parent"]["seconds"] - totals["parent"]["children"] == 3.0


def test_child_seconds_separates_threads_and_levels():
    spans = [
        _span("a", 0, 10),
        _span("b", 1, 5),
        _span("c", 2, 3),  # b의 자식이다. a에는 더하지 않는다
        _span("other", 0, 10, tid=2),  # 다른 스레드는 포함 관계가 없다
        _span("alone", 20, 21),  # 부모가 없는 구간이 있어도 돈다
    ]
    assert collect.child_seconds(spans) == [4.0, 1.0, 0.0, 0.0, 0.0]


def _write_folder(folder, job_id=1):
    """기록 파일(메시지 2개), 표본 파일, GPU 파일, 시각이 안 겹치는 옛 표본 파일을 만든다."""
    now = time.time()
    lines = [
        {"k": "head", "wall": now - 100, "perf": 50.0, "job": job_id, "kind": "stage1"},
        _span("stage1.still", 51, 55),
        _span("stage1", 50, 56),
        _span("msg", 50, 57),
        # 워커가 다시 켜져 perf가 처음부터 다시 시작한 메시지
        {"k": "head", "wall": now - 50, "perf": 5.0, "job": job_id, "kind": "stage2"},
        {"k": "mark", "name": "stage2.ready", "t": 9.0, "tid": 1},
        _span("stage2", 5, 10),
    ]
    text = "".join(json.dumps(line) + "\n" for line in lines)
    # 쓰는 도중에 모아서 끝 줄이 잘린 경우
    (folder / f"job{job_id}.jsonl").write_text(text + '{"k": "span", "na', encoding="utf-8")
    started = int(now - 120)
    (folder / f"sampler_{started}.jsonl").write_text('{"clk_tck": 100}\n{"wall": 1}\n')
    (folder / f"gpu_{started}.txt").write_text(f"{now - 2:.3f} 12:00:00 0 35 20 0 0 1200 5\n")
    (folder / f"sampler_{int(now + 1000)}.jsonl").write_text("{}\n")  # 기록보다 뒤에 시작했다
    return now


def test_collect_makes_summary_and_archive(tmp_path):
    _write_folder(tmp_path)
    summary, archive = collect.collect(tmp_path, None)

    assert "작업 1 — 메시지 2개 (stage1, stage2)" in summary
    # stage1 6초 가운데 자식 4초를 뺀 2초가 설명 안 된 시간이다
    assert "stage1            1줄       6.0초  (설명 안 된 시간 2.0초)" in summary
    assert "deid.mask      ⚠️ 없음" in summary
    assert "CPU·메모리 파일 1개, 1줄" in summary
    assert "GPU 파일 1개, 1줄 마지막 줄 2초 전" in summary

    assert archive == tmp_path / "timing_job1.tar.gz"
    with tarfile.open(archive) as tar:
        names = sorted(tar.getnames())
    # 폴더 없이 파일 이름만 들어 있고, 시각이 안 겹치는 표본 파일은 빠진다
    assert len(names) == 3
    assert names[1] == "job1.jsonl"
    assert all(name.endswith((".jsonl", ".txt")) for name in names)

    # 다시 모아도 앞서 만든 압축 파일이 안에 들어가지 않는다
    _, archive = collect.collect(tmp_path, 1)
    with tarfile.open(archive) as tar:
        assert len(tar.getnames()) == 3


def test_collect_marks_missing_samples(tmp_path):
    (tmp_path / "job7.jsonl").write_text('{"k": "head", "wall": 10.0, "perf": 1.0, "kind": "x"}\n')
    summary, _ = collect.collect(tmp_path, 7)
    assert "CPU·메모리 파일 0개, ⚠️ 없음" in summary
    assert "GPU 파일 0개, ⚠️ 없음" in summary
    assert "[구간 이름별]\n  ⚠️ 없음" in summary


def test_collect_without_record(tmp_path):
    assert collect.collect(tmp_path, None) is None
    assert collect.collect(tmp_path, 3) is None
