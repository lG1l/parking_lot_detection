import json
import threading

from pipeline.timing import record

SPAN_KEYS = {"k", "name", "tid", "thread", "t0", "t1", "cpu"}


def _read(path) -> list[dict]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


def test_구간과_시점을_적으면_줄_종류와_키가_정한_대로다(tmp_path):
    record.open_record(tmp_path, 1, "stage2", commit="abc1234", consts={"decoders": 3})
    with record.span("stage2"):
        with record.span("dec.chunk", chunk=0) as keys:
            keys["n"] = 5
        record.mark("stage2.ready")
    record.info("video.frames", 300)
    record.close_record()

    lines = _read(tmp_path / "job1.jsonl")
    assert [line["k"] for line in lines] == ["head", "span", "mark", "span", "info"]
    head, inner, mark, outer, info = lines
    assert set(head) == {"k", "wall", "perf", "pid", "job", "kind", "commit", "consts"}
    assert (head["job"], head["kind"], head["commit"]) == (1, "stage2", "abc1234")
    assert set(outer) == SPAN_KEYS
    assert set(inner) == SPAN_KEYS | {"chunk", "n"}
    assert (inner["name"], inner["chunk"], inner["n"]) == ("dec.chunk", 0, 5)
    assert inner["thread"] == threading.current_thread().name
    # 안쪽 구간이 바깥 구간 안에 들어 있다 (그림 도구가 이 포함 관계로 나무를 만든다)
    assert outer["t0"] <= inner["t0"] <= inner["t1"] <= outer["t1"]
    assert set(mark) == {"k", "name", "t", "tid"}
    assert info == {"k": "info", "name": "video.frames", "value": 300}
    assert record.last_error() is None


def test_열지_않고_적으면_파일도_오류도_없다(tmp_path):
    with record.span("stage2") as keys:
        keys["n"] = 1
    record.mark("stage2.ready")
    record.info("video.frames", 300)
    assert list(record.each("st.step", [1, 2])) == [1, 2]
    record.flush()
    record.close_record()

    assert list(tmp_path.iterdir()) == []


def test_반복을_감싸면_항목마다_한_줄이고_끝_알림은_적지_않는다(timing_lines):
    assert list(record.each("st.step", iter("abc"))) == ["a", "b", "c"]

    steps = [line for line in timing_lines() if line["k"] == "span"]
    assert [(line["name"], line["i"]) for line in steps] == [
        ("st.step", 0),
        ("st.step", 1),
        ("st.step", 2),
    ]


def test_반복을_도중에_그만둬도_원래_반복의_정리가_돈다(timing_lines):
    closed = []

    def source():
        try:
            yield from range(10)
        finally:
            closed.append(True)

    wrapped = record.each("st.step", source())
    assert next(wrapped) == 0
    wrapped.close()

    assert closed == [True]


def test_본문의_예외는_그대로_올라가고_구간은_적힌다(timing_lines):
    try:
        with record.span("stage2"):
            raise ValueError("본문 오류")
    except ValueError:
        pass
    else:
        raise AssertionError("예외가 삼켜졌다")

    assert [line["name"] for line in timing_lines() if line["k"] == "span"] == ["stage2"]


def test_같은_작업을_두_번_열면_같은_파일에_이어_쓴다(tmp_path):
    record.open_record(tmp_path, 1, "stage1")
    record.mark("msg.received")
    # 닫지 않고 또 연다: 앞의 것을 쓰고 새로 연다
    record.open_record(tmp_path, 1, "stage2")
    record.mark("stage2.ready")
    record.close_record()

    lines = _read(tmp_path / "job1.jsonl")
    assert [line["k"] for line in lines] == ["head", "mark", "head", "mark"]
    assert [line["kind"] for line in lines if line["k"] == "head"] == ["stage1", "stage2"]


def test_쌓인_줄이_상한을_넘으면_닫기_전에_쓴다(tmp_path, monkeypatch):
    monkeypatch.setattr(record, "FLUSH_LINES", 3)
    record.open_record(tmp_path, 1, "stage2")
    for _ in range(3):
        record.mark("stage2.ready")

    assert len(_read(tmp_path / "job1.jsonl")) == 4
    record.close_record()


def test_쓸_수_없는_폴더로_열어도_예외가_올라오지_않는다(tmp_path):
    blocker = tmp_path / "file"
    blocker.write_text("폴더가 아니다")

    record.open_record(blocker / "timing", 1, "stage2")
    with record.span("stage2"):
        record.mark("stage2.ready")
    record.close_record()

    assert record.last_error() is not None
    assert not record.is_open()


def test_글자로_못_바꾸는_값을_넣어도_예외가_올라오지_않는다(tmp_path):
    record.open_record(tmp_path, 1, "stage2")
    record.info("video.frames", object())
    record.close_record()

    assert "TypeError" in record.last_error()
    # 그 뒤로는 기록만 꺼진다
    record.mark("stage2.ready")
    assert [line["k"] for line in _read(tmp_path / "job1.jsonl")] == ["head"]
