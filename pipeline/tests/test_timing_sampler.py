"""자원 표본기(D-449 마)의 /proc 글자 해석. 실제 /proc는 읽지 않는다 (Mac에 없다)."""

from pipeline.timing import sampler

# /proc/stat. 맨 위 cpu 줄은 전체 합이고 그 아래가 코어별이다
STAT_TEXT = """cpu  300 0 100 4000 10 0 5 0 0 0
cpu0 200 0 60 2000 4 0 3 0 0 0
cpu1 100 0 40 2000 6 0 2 0 0 0
intr 12345 0 0
ctxt 999
"""

WORKER_PID = 4400


def _stat(number, name, parent, user, system):
    """`stat` 한 줄. 상태 뒤로 부모 pid가 1번째, 사용자·시스템 틱이 11·12번째다."""
    return f"{number} ({name}) S {parent} 1 1 0 -1 4194304 10 0 0 0 {user} {system} 0 0 20 0 9 0\n"


def test_parse_cores_skips_total_line():
    assert sampler.parse_cores(STAT_TEXT) == {
        "cpu0": [200, 0, 60, 2000, 4, 0, 3, 0, 0, 0],
        "cpu1": [100, 0, 40, 2000, 6, 0, 2, 0, 0, 0],
    }


def test_parse_stat_with_space_and_parens_in_name():
    # 이름에 빈칸과 닫는 괄호가 들어 있어도 마지막 ")"에서 자른다
    text = _stat(4411, "a b) S 9 (x", WORKER_PID, 250, 30)
    assert sampler.parse_stat(text) == (4411, "a b) S 9 (x", WORKER_PID, 250, 30)


def test_make_sample_matches_line_format():
    sample = sampler.make_sample(
        1796700000.5,
        5120.25,
        WORKER_PID,
        STAT_TEXT,
        [_stat(4400, "python", 1, 500, 80), _stat(4411, "python", 1, 250, 30)],
        [
            _stat(1, "systemd", 0, 9, 9),
            _stat(WORKER_PID, "python", 1, 750, 110),
            _stat(4500, "ffmpeg", WORKER_PID, 120, 15),
        ],
        "Name:\tpython\nVmRSS:\t  2048000 kB\n",
    )
    assert sample == {
        "wall": 1796700000.5,
        "perf": 5120.25,
        "cores": sampler.parse_cores(STAT_TEXT),
        "threads": {"4400": [500, 80], "4411": [250, 30]},
        # 부모가 워커인 프로세스만 남는다
        "children": [{"pid": 4500, "name": "ffmpeg", "ticks": [120, 15]}],
        "rss_kb": 2048000,
    }


def test_main_rejects_bad_arguments(capsys):
    assert sampler.main(["abc", "folder"]) == 2
    assert "사용법" in capsys.readouterr().out
