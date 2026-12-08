"""처리 시간 기록기 (D-449).

파이프라인 코드가 구간(시작·끝)과 시점을 여기에 적는다. 워커가 설정을 켰을 때만
`open_record`로 열고, 열지 않으면 아래 함수들은 아무 일도 하지 않는다.

지키는 것:
- 기록기 안에서 난 오류는 밖으로 올리지 않는다 (D-449 라). 이유를 찍고 기록만 끈다.
  감싼 본문에서 난 예외는 건드리지 않고 그대로 올린다.
- 경로·S3 키·화면을 넣지 않는다 (D-449 바). 부르는 쪽이 숫자와 구간 이름만 넘긴다.
- `pipeline`의 다른 모듈을 import하지 않는다. 계측 지점이 이 모듈을 import하므로 돌아 물린다.
"""

import json
import os
import threading
import time
from pathlib import Path

# 쌓인 줄이 이 수를 넘으면 파일에 쓴다. 결과에 영향이 없는 값이다.
FLUSH_LINES = 2000

# 디코더·단계·MOG2·VLM 스레드가 동시에 적으므로 줄 추가와 쓰기를 한 잠금으로 묶는다.
_lock = threading.Lock()
_path: Path | None = None  # None이면 닫혀 있다
_lines: list[dict] = []
_error: str | None = None


def is_open() -> bool:
    return _path is not None


def last_error() -> str | None:
    """마지막으로 연 뒤 기록기가 오류로 꺼졌으면 그 이유다."""
    return _error


def _fail(error: Exception) -> None:
    """기록을 끈다. 잠금을 쥔 채 부른다."""
    global _path, _error
    _error = f"{type(error).__name__}: {error}"
    _path = None
    _lines.clear()
    print(f"[timing] 기록기 오류로 기록을 끈다: {_error}", flush=True)


def _write() -> None:
    """쌓인 줄을 파일 끝에 붙인다. 잠금을 쥔 채 부른다."""
    if _path is None or not _lines:
        return
    text = "".join(json.dumps(line, ensure_ascii=False) + "\n" for line in _lines)
    _lines.clear()
    with _path.open("a", encoding="utf-8") as file:
        file.write(text)


def _add(line: dict) -> None:
    with _lock:
        if _path is None:
            return
        try:
            _lines.append(line)
            if len(_lines) >= FLUSH_LINES:
                _write()
        except Exception as error:  # noqa: BLE001 — 기록기 오류는 올리지 않는다 (D-449 라)
            _fail(error)


def open_record(
    folder: Path, job_id: int, kind: str, commit: str = "", consts: dict | None = None
) -> None:
    """작업의 기록 파일을 열고 `head` 줄을 적는다. 이미 열려 있으면 앞의 것을 닫고 연다.

    같은 작업은 같은 파일에 이어 쓴다 (1단계·2단계·다음 묶음 메시지).
    """
    global _path, _error
    close_record()
    with _lock:
        _error = None
        try:
            folder.mkdir(parents=True, exist_ok=True)
            _path = folder / f"job{job_id}.jsonl"
            _lines.append(
                {
                    "k": "head",
                    "wall": time.time(),
                    "perf": time.perf_counter(),
                    "pid": os.getpid(),
                    "job": job_id,
                    "kind": kind,
                    "commit": commit,
                    "consts": consts or {},
                }
            )
            _write()
        except Exception as error:  # noqa: BLE001 — 기록기 오류는 올리지 않는다 (D-449 라)
            _fail(error)


def flush() -> None:
    """쌓인 줄을 지금 쓴다 (워커 단계가 바뀔 때)."""
    with _lock:
        try:
            _write()
        except Exception as error:  # noqa: BLE001 — 기록기 오류는 올리지 않는다 (D-449 라)
            _fail(error)


def close_record() -> None:
    """쌓인 줄을 쓰고 닫는다. 닫힌 뒤에 끝난 구간은 버려진다."""
    global _path
    with _lock:
        try:
            _write()
        except Exception as error:  # noqa: BLE001 — 기록기 오류는 올리지 않는다 (D-449 라)
            _fail(error)
        _path = None


class span:
    """`with span("이름", chunk=3) as keys:` — 본문이 돈 구간을 한 줄 적는다.

    끝나야 아는 값은 본문에서 `keys["n"] = …`로 붙인다. 본문의 예외는 그대로 올라가고
    그때도 줄은 적는다. 구간을 연 채로 `yield`를 넘기지 않는다 (기다린 시간이 섞인다).
    """

    __slots__ = ("cpu0", "keys", "name", "t0")

    def __init__(self, name: str, **keys) -> None:
        self.name = name
        self.keys = keys
        self.t0 = None

    def __enter__(self) -> dict:
        if _path is not None:
            self.cpu0 = time.thread_time()
            self.t0 = time.perf_counter()
        return self.keys

    def __exit__(self, *exc) -> bool:
        if self.t0 is not None:
            _add_span(self.name, self.t0, self.cpu0, self.keys)
        return False


def _add_span(name: str, t0: float, cpu0: float, keys: dict) -> None:
    t1 = time.perf_counter()
    thread = threading.current_thread()
    _add(
        {
            "k": "span",
            "name": name,
            "tid": thread.native_id,
            "thread": thread.name,
            "t0": t0,
            "t1": t1,
            "cpu": time.thread_time() - cpu0,
            **keys,
        }
    )


def each(name: str, items, **keys):
    """반복을 감싸 "다음 것 받기"마다 구간을 한 줄 적는다 (`i`는 몇 번째인지).

    받은 것을 넘겨주는 동안(받는 쪽이 일하는 동안)은 구간 밖이다. 끝을 알리는 마지막
    호출은 적지 않아서 줄 수가 항목 수와 같다.
    """
    iterator = iter(items)
    index = 0
    try:
        while True:
            opened = _path is not None
            if opened:
                cpu0 = time.thread_time()
                t0 = time.perf_counter()
            try:
                item = next(iterator)
            except StopIteration:
                return
            if opened:
                _add_span(name, t0, cpu0, {**keys, "i": index})
            index += 1
            yield item
    finally:
        # 받는 쪽이 도중에 그만둬도 원래 반복의 정리(finally)가 돌게 한다.
        close = getattr(iterator, "close", None)
        if close is not None:
            close()


def mark(name: str) -> None:
    """시점 하나를 적는다."""
    if _path is None:
        return
    _add({"k": "mark", "name": name, "t": time.perf_counter(), "tid": threading.get_native_id()})


def info(name: str, value) -> None:
    """알게 된 값 하나를 적는다 (영상 길이, 후보 수 등)."""
    if _path is None:
        return
    _add({"k": "info", "name": name, "value": value})
