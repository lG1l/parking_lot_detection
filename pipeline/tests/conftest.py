"""여러 테스트 파일이 함께 쓰는 fixture."""

import json

import pytest

from pipeline.timing import record


@pytest.fixture
def timing_lines(tmp_path_factory):
    """처리 시간 기록기를 연 채로 테스트를 돌린다 (D-449).

    계측 코드는 기록기가 열려 있어야 줄 만들기·쓰기까지 지나간다. 테스트가 끝나면
    기록기가 오류로 꺼지지 않았는지 확인한다. 돌려주는 함수는 지금까지의 기록 줄(head 제외)을 읽는다.
    """
    folder = tmp_path_factory.mktemp("timing")
    record.open_record(folder, 1, "test")

    def read_lines() -> list[dict]:
        record.flush()
        text = (folder / "job1.jsonl").read_text(encoding="utf-8")
        lines = [json.loads(line) for line in text.splitlines()]
        # 맨 앞 head 줄에는 이름이 없다. 이름으로 찾기 쉽게 구간·시점·값 줄만 돌려준다
        return [line for line in lines if line["k"] != "head"]

    yield read_lines
    record.close_record()
    assert record.last_error() is None
