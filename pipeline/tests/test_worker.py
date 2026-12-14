"""pipeline 워커(10-나·10-다, D-361·D-362)의 폴더 큐와 상태별 분기. 영상·모델·DB 없이 돈다."""

import json
import time
from pathlib import Path
from types import SimpleNamespace

import boto3
import cv2
import httpx
import numpy as np
import openai
import pytest
from moto import mock_aws
from sqlalchemy.exc import SQLAlchemyError

from pipeline import still
from pipeline.deidentify.clips import ClipError
from pipeline.still import StillError
from pipeline.timing import record
from pipeline.vlm.call import KEY_ENV
from pipeline.vlm.frames import load_clips
from pipeline.vlm.score import read_answers
from pipeline.worker import folder_queue, idle, main, memory, paths, s3_store, sqs_queue, stage2

# 가짜 SQS·S3를 만들 리전. moto 안에서만 쓰므로 실제 AWS로 나가지 않는다
REGION = "ap-northeast-2"


@pytest.fixture(autouse=True)
def _no_commit_wait(monkeypatch):
    """받은 뒤 쉬는 시간을 없앤다. 테스트에는 기다릴 backend가 없다."""
    monkeypatch.setattr(main, "COMMIT_WAIT_SECONDS", 0)


@pytest.mark.parametrize(
    ("content", "expected"),
    [
        ('{"job_id": 42, "kind": "stage1"}', (42, "stage1")),
        ('{"job_id": 42, "kind": "still_mask"}', (42, "still_mask")),
        ('{"job_id": 42, "kind"', None),  # 깨진 JSON
        ('{"job_id": "42", "kind": "stage1"}', None),  # 작업 번호가 글자
        ('{"job_id": 42, "kind": "stage9"}', None),  # 없는 종류
    ],
)
def test_parse_message(content, expected):
    assert folder_queue.parse_message(content) == expected


def _timing(storage):
    """처리 시간 기록을 켠 값. 기록 폴더는 로컬 모드의 자리다."""
    return main.Timing(paths.timing_dir(storage), "abc1234")


def _timing_record(storage, job_id=42):
    """워커가 남긴 기록 파일의 (전체 글자, 줄 이름 목록). 경로·키가 기록에 없는 것도 확인한다."""
    # 기록기가 오류로 스스로 꺼지지 않았다
    assert record.last_error() is None
    text = (paths.timing_dir(storage) / f"job{job_id}.jsonl").read_text()
    assert str(storage) not in text
    assert "videos/" not in text
    lines = [json.loads(line) for line in text.splitlines()]
    return lines, [line.get("name") for line in lines]


def test_read_timing_by_env(tmp_path, monkeypatch):
    # 설정이 "1"일 때만 켠다. 없으면 꺼짐이다
    monkeypatch.delenv(main.TIMING_ENV, raising=False)
    assert main.read_timing(tmp_path) is None
    monkeypatch.setenv(main.TIMING_ENV, "1")
    assert main.read_timing(tmp_path).folder == tmp_path


def test_start_sampler_failure_keeps_worker_running(tmp_path, monkeypatch):
    """표본기를 못 켜도 예외가 올라오지 않는다 (D-449 마). 끄기도 None이면 아무 일도 안 한다."""

    def fail(command):
        raise OSError("없는 실행 파일")

    monkeypatch.setattr(main.subprocess, "Popen", fail)
    assert main.start_sampler(tmp_path) is None
    main.stop_sampler(None)


def test_start_sampler_passes_worker_pid_and_folder(tmp_path, monkeypatch):
    commands = []
    monkeypatch.setattr(main.subprocess, "Popen", lambda command: commands.append(command))
    main.start_sampler(tmp_path)
    assert commands[0][1:] == [
        "-m",
        "pipeline.timing.sampler",
        str(main.os.getpid()),
        str(tmp_path),
    ]


def _put(queue_dir, name, job_id, kind):
    (queue_dir / name).write_text(f'{{"job_id": {job_id}, "kind": "{kind}"}}')


def test_take_oldest_takes_any_kind(tmp_path):
    _put(tmp_path, "100-5-stage2.json", 5, "stage2")
    _put(tmp_path, "200-5-stage1.json", 5, "stage1")
    _put(tmp_path, "300-5-next_batch.json", 5, "next_batch")
    _put(tmp_path, ".tmp.json", 5, "stage1")

    taken_path, job_id, kind = folder_queue.take_oldest(tmp_path)

    # 종류를 가리지 않고 가장 오래된 것을 가져간다 (다-1)
    assert (job_id, kind) == (5, "stage2")
    assert taken_path == tmp_path / "taken" / "100-5-stage2.json"
    assert taken_path.is_file()
    # 나머지 셋은 큐에 그대로다
    left = sorted(p.name for p in tmp_path.iterdir() if p.is_file())
    assert left == [".tmp.json", "200-5-stage1.json", "300-5-next_batch.json"]


def test_take_oldest_empty_broken_and_delete(tmp_path):
    # 빈 큐
    assert folder_queue.take_oldest(tmp_path) is None

    # 깨진 JSON 파일은 taken/에 남고 가져간 것은 없다
    (tmp_path / "1-7-stage1.json").write_text("{broken")
    assert folder_queue.take_oldest(tmp_path) is None
    assert (tmp_path / "taken" / "1-7-stage1.json").is_file()
    assert not (tmp_path / "1-7-stage1.json").exists()

    # 가져간 메시지 지우기
    _put(tmp_path, "2-8-stage1.json", 8, "stage1")
    taken_path, _, _ = folder_queue.take_oldest(tmp_path)
    folder_queue.delete_message(taken_path)
    assert not taken_path.exists()


def test_keys_and_paths():
    storage = Path("/x")
    assert main.raw_video_path(storage, "videos/7/original.mp4") == Path(
        "/x/raw/videos/7/original.mp4"
    )
    key = main.masked_still_key(7)
    assert key == "videos/7/stills/0.jpg"
    assert main.masked_path(storage, key) == Path("/x/masked/videos/7/stills/0.jpg")
    assert main.masked_review_still_key(7, 2) == "videos/7/stills/0_r2.jpg"
    assert main.job_dir(storage, 42) == Path("/x/scratch/pipeline/worker/jobs/42")


# (작업 상태, 정지 장면이 오류를 내는지, 정지 장면을 부른 횟수, 결과 쓰기 횟수, 메시지가 지워지는지)
@pytest.mark.parametrize(
    ("status", "still_fails", "still_calls", "result_writes", "deleted"),
    [
        (None, False, 0, 0, True),  # 작업 행 없음
        ("queued", False, 1, 1, True),
        ("stills_running", False, 1, 1, True),
        ("stage1_done", False, 0, 0, True),
        ("queued", True, 1, 0, False),  # 알려진 오류: 메시지를 taken/에 남긴다
    ],
)
def test_poll_once_by_status(
    tmp_path, monkeypatch, status, still_fails, still_calls, result_writes, deleted
):
    calls = {"still": 0, "write": 0}

    def fake_read_job(engine, job_id):
        if status is None:
            return None
        return SimpleNamespace(status=status, video_id=7, s3_key="videos/7/original.mp4")

    def fake_still_job(video_path, weights_path, model_dir, out_dir, models=None):
        calls["still"] += 1
        if still_fails:
            raise StillError("가짜 오류")
        still_dir = Path(out_dir) / main.DIR_STILL
        still_dir.mkdir(parents=True)
        (still_dir / main.DETECTIONS_NAME).write_text(json.dumps([{"det_id": 1}]))
        (still_dir / main.MASKED_STILL_NAME).write_bytes(b"jpg")

    def fake_write(engine, job_id, video_id, video_info, masked_key, detections):
        calls["write"] += 1
        return True

    monkeypatch.setattr(main.db, "read_job", fake_read_job)
    monkeypatch.setattr(main.db, "start_stage1", lambda engine, job_id: True)
    monkeypatch.setattr(main.db, "write_stage1_result", fake_write)
    monkeypatch.setattr(main, "run_still_job", fake_still_job)
    monkeypatch.setattr(main, "read_video_info", lambda video_path: {})

    queue = main.queue_dir(tmp_path)
    queue.mkdir(parents=True)
    _put(queue, "1-42-stage1.json", 42, "stage1")

    assert main.poll_once(None, tmp_path, "w.pt", "models") is True

    assert calls == {"still": still_calls, "write": result_writes}
    assert (queue / "taken" / "1-42-stage1.json").exists() is not deleted
    assert not (queue / "1-42-stage1.json").exists()
    if result_writes:
        assert main.masked_path(tmp_path, main.masked_still_key(7)).read_bytes() == b"jpg"


# ---- 관리자 검수 박스 더 가리기 (D-459·D-461·D-462) ----
# (작업 상태, 1단계 파일이 있는지, 결과 쓰기 횟수, 메시지가 지워지는지)
@pytest.mark.parametrize(
    ("status", "still_exists", "result_writes", "deleted"),
    [
        (None, True, 0, True),  # 작업 행 없음
        ("still_masking", True, 1, True),
        ("still_review", True, 0, True),  # 맡는 상태가 아니다
        ("stage1_done", True, 0, True),  # 이미 처리했다
        ("still_masking", False, 0, False),  # 알려진 오류: 메시지를 taken/에 남긴다
    ],
)
def test_poll_once_still_mask_by_status(
    tmp_path, monkeypatch, status, still_exists, result_writes, deleted
):
    writes = []
    boxes = [[120, 40, 180, 95], [10, 10, 30, 20]]

    def fake_read_job(engine, job_id):
        return None if status is None else SimpleNamespace(status=status, video_id=7)

    monkeypatch.setattr(main.db, "read_job", fake_read_job)
    monkeypatch.setattr(main.db, "read_review_boxes", lambda engine, job_id: boxes)
    monkeypatch.setattr(
        main.db, "write_still_mask_result", lambda engine, job_id, key: writes.append(key) or True
    )

    source = main.masked_path(tmp_path, main.masked_still_key(7))
    image = np.random.default_rng(0).integers(0, 256, (200, 300, 3), dtype=np.uint8)
    if still_exists:
        source.parent.mkdir(parents=True)
        cv2.imwrite(str(source), image)
        before = source.read_bytes()
    queue = main.queue_dir(tmp_path)
    queue.mkdir(parents=True)
    _put(queue, "1-42-still_mask.json", 42, "still_mask")

    assert main.poll_once(None, tmp_path, "w.pt", "models") is True

    assert writes == ["videos/7/stills/0_r2.jpg"] * result_writes
    assert (queue / "taken" / "1-42-still_mask.json").exists() is not deleted
    target = main.masked_path(tmp_path, "videos/7/stills/0_r2.jpg")
    assert target.exists() is bool(result_writes)
    if result_writes:
        # 1단계 파일은 그대로 두고 새 파일을 쓴다 (D-461)
        assert source.read_bytes() == before
        first = target.read_bytes()
        # 다시 받아 두 번 돌려도 결과가 같다
        _put(queue, "2-42-still_mask.json", 42, "still_mask")
        assert main.poll_once(None, tmp_path, "w.pt", "models") is True
        assert target.read_bytes() == first


def test_blur_review_boxes_changes_only_expanded_box():
    image = np.random.default_rng(0).integers(0, 256, (200, 300, 3), dtype=np.uint8)
    blurred = image.copy()

    still.blur_review_boxes(blurred, [[120, 40, 180, 95]])

    # 폭 60·높이 55의 10%(올림)만큼 키운 [114, 34, 186, 101] 안만 바뀐다 (06장 6.3의 예)
    inside = np.zeros(image.shape[:2], dtype=bool)
    inside[34:101, 114:186] = True
    assert np.array_equal(blurred[~inside], image[~inside])
    assert not np.array_equal(blurred[inside], image[inside])
    # 세기는 키우기 전 박스의 짧은 변 55 × 0.5 = 27.5다
    expected = image.copy()
    expected[34:101, 114:186] = cv2.GaussianBlur(image[34:101, 114:186].copy(), (0, 0), 27.5)
    assert np.array_equal(blurred, expected)


def test_blur_review_boxes_clips_to_frame():
    image = np.random.default_rng(0).integers(0, 256, (100, 100, 3), dtype=np.uint8)
    blurred = image.copy()

    # 프레임 모서리에 붙은 박스: 키운 부분이 프레임 밖으로 나가면 자른다
    still.blur_review_boxes(blurred, [[0, 0, 20, 20], [80, 80, 100, 100]])

    inside = np.zeros(image.shape[:2], dtype=bool)
    inside[0:22, 0:22] = True
    inside[78:100, 78:100] = True
    assert np.array_equal(blurred[~inside], image[~inside])
    assert not np.array_equal(blurred[inside], image[inside])


def test_mask_review_boxes_missing_still(tmp_path):
    with pytest.raises(StillError):
        still.mask_review_boxes(str(tmp_path / "0.jpg"), [], str(tmp_path / "0_r0.jpg"))


# ---- 모델을 한 번 열어 넘기기 (D-445) ----
def test_handle_message_passes_same_models_to_every_kind(monkeypatch):
    seen = {}
    models = object()
    monkeypatch.setattr(main, "handle_stage1", lambda *args: seen.update(stage1=args[-1]))
    monkeypatch.setattr(main.stage2, "handle_stage2", lambda *args: seen.update(stage2=args[-1]))
    monkeypatch.setattr(
        main.stage2, "handle_next_batch", lambda *args: seen.update(next_batch=args[-1])
    )
    # still_mask는 모델을 쓰지 않는다. 받는 것은 모드다
    monkeypatch.setattr(main, "handle_still_mask", lambda *args: seen.update(still_mask=args[-1]))
    for kind in ("stage1", "stage2", "next_batch", "still_mask"):
        main.handle_message(None, None, 42, kind, "w.pt", "models", models=models)
    assert seen == {
        "stage1": models,
        "stage2": models,
        "next_batch": models,
        "still_mask": main.LOCAL_MODE,
    }


def test_open_worker_models_gives_none_when_models_do_not_open(monkeypatch):
    # 못 열어도 워커는 죽지 않는다. 작업이 전처럼 스스로 열다가 알려진 오류로 멈춘다
    def fail(weights_path, model_dir):
        raise StillError("YOLO 가중치 파일이 없습니다: w.pt")

    monkeypatch.setattr(main, "open_models", fail)
    assert main.open_worker_models("w.pt", "models") is None


def test_stage2_passes_models_to_analysis_and_masking(tmp_path, monkeypatch, timing_lines):
    seen = {}
    models = object()
    job = SimpleNamespace(video_id=7, s3_key="videos/7/original.mp4")

    def fake_analysis_job(video_path, input_path, weights_path, out_dir, models=None):
        seen["analysis"] = models

    def fake_masking_job(video_path, input_path, model_dir, out_dir, numbers, models=None):
        seen["masking"] = models
        source = stage2.clip_source_path(Path(out_dir), numbers[0])
        source.parent.mkdir(parents=True)
        source.write_bytes(b"mp4")

    monkeypatch.setattr(stage2, "run_analysis_job", fake_analysis_job)
    monkeypatch.setattr(stage2, "run_masking_job", fake_masking_job)
    clip = SimpleNamespace(id=1, candidate_id=5)
    monkeypatch.setattr(stage2.db, "take_pending_clips", lambda engine, job_id: [clip])
    monkeypatch.setattr(stage2.db, "candidate_ids", lambda engine, job_id: [5])
    monkeypatch.setattr(stage2.db, "finish_clip", lambda engine, clip_id, key: None)

    stage2.run_analysis(tmp_path, 42, job, {}, {}, "w.pt", models)
    assert stage2.make_clips(None, tmp_path, 42, job, "models", models=models) == 1
    assert seen == {"analysis": models, "masking": models}
    # 처리 시간 기록: 분석, 클립 만들기(n = 클립 수), 클립별 올리기(clip = 후보 번호)
    spans = {line["name"]: line for line in timing_lines()}
    assert set(spans) == {"stage2.analysis", "stage2.clips", "deid.upload"}
    assert (spans["stage2.clips"]["n"], spans["deid.upload"]["clip"]) == (1, 1)


# ---- stage2 (10-다, D-362) ----
def test_write_input_json(tmp_path):
    vehicle = {"det_id": 3, "bbox": [1, 2, 3, 4]}
    damage = {"parts": ["앞 범퍼"], "photo": None}

    input_path = stage2.write_input_json(tmp_path / "job", vehicle, damage)

    # 두 payload를 바꾸지 않고 그대로 묶는다 (다-2)
    assert input_path == tmp_path / "job" / "input.json"
    assert json.loads(input_path.read_text()) == {"vehicle": vehicle, "damage": damage}


def _candidate_line(start_sec, end_sec):
    return {
        "start_sec": start_sec,
        "end_sec": end_sec,
        "track_ids": [4],
        "motion_ranges": [[start_sec, end_sec]],
        "likely_moments": [start_sec],
    }


def _score_line(start_sec, end_sec, vlm_score, list_kind, rank):
    return {
        "start_sec": start_sec,
        "end_sec": end_sec,
        "vlm_score": vlm_score,
        "reason": "이유",
        "list_kind": list_kind,
        "rank": rank,
    }


def test_merge_rows():
    candidates = [_candidate_line(10.0, 20.0), _candidate_line(30.0, 40.0)]
    scores = [
        _score_line(10.0, 20.0, 7, "main", 1),
        _score_line(30.0, 40.0, None, "parse_failed", 1),
    ]

    rows = stage2.merge_rows(candidates, scores)

    assert rows == [
        {**_candidate_line(10.0, 20.0), "vlm_score": 7, "list_kind": "main", "rank": 1},
        {**_candidate_line(30.0, 40.0), "vlm_score": None, "list_kind": "parse_failed", "rank": 1},
    ]
    # reason과 vlm_pass1은 넣지 않는다 (다-3)
    assert all("reason" not in row and "vlm_pass1" not in row for row in rows)


def test_merge_rows_mismatch():
    candidates = [_candidate_line(10.0, 20.0), _candidate_line(30.0, 40.0)]
    with pytest.raises(stage2.ResultError):  # 줄 수가 다르다
        stage2.merge_rows(candidates, [_score_line(10.0, 20.0, 7, "main", 1)])
    with pytest.raises(stage2.ResultError):  # 구간이 다르다
        stage2.merge_rows(candidates[:1], [_score_line(10.0, 21.0, 7, "main", 1)])


def test_clip_number_and_paths():
    # 후보 id [41, 42, 43] 가운데 43은 세 번째 후보다. 클립 행 id는 7, 영상은 9번이다
    number = stage2.candidate_number([41, 42, 43], 43)
    assert number == 3
    assert stage2.clip_source_path(Path("/job"), number) == Path("/job/7_clips/c03.mp4")
    assert paths.masked_clip_key(9, 7) == "videos/9/clips/7.mp4"


# (작업 상태, 입력을 마쳤는지, 키가 있는지, 분석을 부른 횟수, 끝 전이, 메시지가 지워지는지)
@pytest.mark.parametrize(
    ("status", "input_done", "has_key", "analysis_calls", "ended", "deleted"),
    [
        (None, False, True, 0, None, True),  # 작업 행 없음
        ("stage1_done", False, True, 0, None, True),  # 입력 전
        ("stage1_done", True, False, 0, None, False),  # 키 없음: 시작하지 않고 남긴다
        ("stage2_running", True, True, 0, None, False),  # 앞서 멈춘 작업: 다시 돌리지 않는다
        ("stage1_done", True, True, 1, "exhausted", True),  # 후보 0건
        ("ready", True, True, 0, None, True),  # 그 밖의 상태
    ],
)
def test_poll_once_stage2_by_status(
    tmp_path, monkeypatch, status, input_done, has_key, analysis_calls, ended, deleted
):
    calls = {"analysis": 0, "start": 0, "ended": None}

    def fake_read_job(engine, job_id):
        if status is None:
            return None
        return SimpleNamespace(
            status=status,
            video_id=7,
            s3_key="videos/7/original.mp4",
            input_completed_at="2026-01-01" if input_done else None,
        )

    def fake_start(engine, job_id):
        calls["start"] += 1
        return True

    def fake_analysis_job(video_path, input_path, weights_path, out_dir, models=None):
        # 후보가 하나도 없는 분석 결과: 두 파일이 모두 비어 있다
        calls["analysis"] += 1
        for folder, name in (
            (stage2.DIR_CANDIDATES, stage2.CANDIDATES_NAME),
            (stage2.DIR_SCORES, stage2.SCORES_NAME),
        ):
            (Path(out_dir) / folder).mkdir(parents=True)
            (Path(out_dir) / folder / name).write_text("")

    def fake_exhausted(engine, job_id):
        calls["ended"] = "exhausted"
        return True

    monkeypatch.setattr(stage2.db, "read_job", fake_read_job)
    monkeypatch.setattr(stage2.db, "start_stage2", fake_start)
    monkeypatch.setattr(stage2.db, "read_inputs", lambda engine, job_id: ({}, {}))
    monkeypatch.setattr(stage2.db, "finish_stage2_exhausted", fake_exhausted)
    monkeypatch.setattr(stage2, "run_analysis_job", fake_analysis_job)
    if has_key:
        monkeypatch.setenv(KEY_ENV, "test-key")
    else:
        monkeypatch.delenv(KEY_ENV, raising=False)

    queue = main.queue_dir(tmp_path)
    queue.mkdir(parents=True)
    _put(queue, "1-42-stage2.json", 42, "stage2")

    assert main.poll_once(None, tmp_path, "w.pt", "models") is True

    assert calls == {"analysis": analysis_calls, "start": analysis_calls, "ended": ended}
    # 처리 시간 기록을 켜지 않았으면 폴더도 생기지 않는다 (D-449 가)
    assert not paths.timing_dir(tmp_path).exists()
    assert (queue / "taken" / "1-42-stage2.json").exists() is not deleted
    assert not (queue / "1-42-stage2.json").exists()


@pytest.mark.parametrize("status", [None, "stage2_running", "finished"])
def test_poll_once_next_batch_other_status(tmp_path, monkeypatch, status):
    # 작업 행이 없거나 ready·batch_running이 아니면 아무것도 하지 않고 메시지를 지운다
    def fake_read_job(engine, job_id):
        return None if status is None else SimpleNamespace(status=status)

    def must_not_run(*args):
        raise AssertionError("다음 묶음을 준비하면 안 된다")

    monkeypatch.setattr(stage2.db, "read_job", fake_read_job)
    monkeypatch.setattr(stage2, "run_next_batch", must_not_run)

    queue = main.queue_dir(tmp_path)
    queue.mkdir(parents=True)
    _put(queue, "1-42-next_batch.json", 42, "next_batch")

    assert main.poll_once(None, tmp_path, "w.pt", "models") is True
    assert not (queue / "taken" / "1-42-next_batch.json").exists()
    assert not (queue / "1-42-next_batch.json").exists()


@mock_aws
def test_sqs_receive_and_delete():
    client = boto3.client("sqs", region_name=REGION)
    # 가시성 제한 시간 0초: 지우지 않은 메시지가 곧바로 다시 온다
    queue_url = client.create_queue(QueueName="q", Attributes={"VisibilityTimeout": "0"})[
        "QueueUrl"
    ]
    client.send_message(QueueUrl=queue_url, MessageBody='{"job_id": 42, "kind": "stage1"}')

    _, job_id, kind, receive_count, sent_sec = sqs_queue.receive_one(client, queue_url, 0)
    assert (job_id, kind, receive_count) == (42, "stage1", 1)
    # 보낸 시각은 유닉스 초다 (밀리초 그대로면 1000배 크다)
    assert abs(sent_sec - time.time()) < 60

    # 지우지 않고 다시 받으면 받은 횟수가 는다
    receipt_handle, _, _, receive_count, _ = sqs_queue.receive_one(client, queue_url, 0)
    assert receive_count == 2

    sqs_queue.delete_message(client, queue_url, receipt_handle)
    assert sqs_queue.receive_one(client, queue_url, 0) is None


@mock_aws
def test_sqs_unreadable_message_is_deleted():
    client = boto3.client("sqs", region_name=REGION)
    queue_url = client.create_queue(QueueName="q", Attributes={"VisibilityTimeout": "0"})[
        "QueueUrl"
    ]
    client.send_message(QueueUrl=queue_url, MessageBody='{"job_id": 42, "kind"')

    assert sqs_queue.receive_one(client, queue_url, 0) is None
    # 지워졌으므로 가시성 제한 시간이 0초여도 다시 오지 않는다
    assert sqs_queue.receive_one(client, queue_url, 0) is None


def _s3_store():
    """가짜 버킷 셋(p-raw·p-masked·p-analysis)을 만들고 저장소 설정을 준다. mock_aws 안에서만 부른다."""
    client = boto3.client("s3", region_name=REGION)
    for suffix in ("-raw", "-masked", "-analysis"):
        client.create_bucket(
            Bucket="p" + suffix, CreateBucketConfiguration={"LocationConstraint": REGION}
        )
    return s3_store.S3Store(client, "p")


@mock_aws
def test_prepare_raw(tmp_path):
    store = _s3_store()
    key = "videos/9/raw.mp4"
    local = paths.raw_video_path(tmp_path, key)

    # 버킷에 없으면 따로 갈리는 오류를 낸다
    with pytest.raises(s3_store.RawObjectMissing):
        s3_store.prepare_raw(store, tmp_path, key)
    assert not local.exists()

    store.client.put_object(Bucket="p-raw", Key=key, Body=b"video")
    s3_store.prepare_raw(store, tmp_path, key)
    assert local.read_bytes() == b"video"

    # 로컬에 있으면 다시 받지 않는다 (버킷의 내용이 바뀌어도 그대로다)
    store.client.put_object(Bucket="p-raw", Key=key, Body=b"changed")
    s3_store.prepare_raw(store, tmp_path, key)
    assert local.read_bytes() == b"video"


@mock_aws
def test_prepare_masked(tmp_path):
    store = _s3_store()
    key = "videos/7/stills/0.jpg"
    store.client.put_object(Bucket="p-masked", Key=key, Body=b"bucket")

    # 없으면 가린 결과 버킷에서 받는다
    s3_store.prepare_masked(store, tmp_path, key)
    path = paths.masked_path(tmp_path, key)
    assert path.read_bytes() == b"bucket"

    # 이미 있으면 다시 받지 않는다 (1단계가 올리기 전에 둔 파일이다)
    path.write_bytes(b"local")
    s3_store.prepare_masked(store, tmp_path, key)
    assert path.read_bytes() == b"local"

    # 버킷에도 없으면 알려진 오류다
    with pytest.raises(s3_store.S3_ERRORS):
        s3_store.prepare_masked(store, tmp_path, "videos/9/stills/0.jpg")


@mock_aws
def test_upload_masked(tmp_path):
    store = _s3_store()
    key = "videos/9/clips/7.mp4"
    local = paths.masked_path(tmp_path, key)
    local.parent.mkdir(parents=True)
    local.write_bytes(b"clip")

    s3_store.upload_masked(store, tmp_path, key)
    assert store.client.get_object(Bucket="p-masked", Key=key)["Body"].read() == b"clip"


@mock_aws
def test_resume_file_upload_and_fetch(tmp_path):
    store = _s3_store()
    key = s3_store.candidates_key(9)
    assert key == "videos/9/candidates.jsonl"
    source = tmp_path / "candidates.jsonl"
    source.write_text("line\n")

    s3_store.upload_resume_file(store, source, key)
    fetched = tmp_path / "job" / "candidates.jsonl"
    assert s3_store.fetch_resume_file(store, key, fetched) is True
    assert fetched.read_text() == "line\n"

    # 없는 키는 거짓이고 파일이 생기지 않는다
    missing = tmp_path / "job" / "answers.jsonl"
    assert s3_store.fetch_resume_file(store, s3_store.answers_key(9), missing) is False
    assert not missing.exists()


def test_s3_store_local_mode_does_nothing(tmp_path):
    # 로컬 모드(store 없음): 준비·올리기는 아무 일도 하지 않고 가져오기는 늘 거짓이다
    s3_store.prepare_raw(None, tmp_path, "videos/9/raw.mp4")
    s3_store.prepare_masked(None, tmp_path, "videos/9/stills/0.jpg")
    s3_store.upload_masked(None, tmp_path, "videos/9/clips/7.mp4")
    s3_store.upload_resume_file(None, tmp_path / "none.jsonl", "videos/9/candidates.jsonl")
    assert s3_store.fetch_resume_file(None, "videos/9/candidates.jsonl", tmp_path / "x") is False
    assert list(tmp_path.iterdir()) == []


# ---- 이어서 하기 (10-라, D-363 라-7·라-9·라-12·라-13) ----
RAW_KEY = "videos/7/original.mp4"


def _resume_setup(monkeypatch, status, candidate_ids, analysis_error=None, fake_write=True):
    """stage2 처리의 분석·점수·결과 쓰기·클립·DB를 가짜로 바꾸고 부른 순서를 적는 목록을 준다.

    analysis_error를 주면 가짜 분석이 on_detected를 부른 뒤 그 오류로 끝난다.
    fake_write를 끄면 결과 쓰기(write_results)는 진짜를 쓴다.
    """
    calls = []

    def fake_analysis(
        video_path, input_path, weights_path, out_dir, on_answer, use_saved, on_detected, models
    ):
        # 불리는 순간 작업 폴더에 답 파일이 있는지도 적는다 (탐지 전에 가져오는지 보려는 것이다)
        answers_path = Path(out_dir) / stage2.DIR_SCORES / stage2.ANSWERS_NAME
        calls.append(f"analysis(use_saved={use_saved}, answers={answers_path.is_file()})")
        path = Path(out_dir) / stage2.DIR_CANDIDATES / stage2.CANDIDATES_NAME
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(_candidate_line(50.0, 60.0)) + "\n")
        tracks_path = Path(out_dir) / stage2.DIR_TRACKS / stage2.TRACKS_NAME
        tracks_path.parent.mkdir(parents=True, exist_ok=True)
        tracks_path.write_text("tracks\n")
        on_detected()
        if analysis_error is not None:
            raise analysis_error

    def fake_score(video_path, input_path, out_dir, on_answer, use_saved):
        calls.append(f"score(use_saved={use_saved})")

    def fake_make_clips(*args):
        calls.append("clips")
        return 1

    job = SimpleNamespace(
        status=status, video_id=7, s3_key=RAW_KEY, input_completed_at="2026-01-01"
    )
    monkeypatch.setattr(stage2.db, "read_job", lambda engine, job_id: job)
    monkeypatch.setattr(stage2.db, "start_stage2", lambda engine, job_id: True)
    monkeypatch.setattr(stage2.db, "read_inputs", lambda engine, job_id: ({"v": 1}, {"d": 2}))
    monkeypatch.setattr(stage2.db, "candidate_ids", lambda engine, job_id: candidate_ids)
    monkeypatch.setattr(
        stage2.db, "reset_running_clips", lambda engine, job_id: calls.append("reset")
    )
    monkeypatch.setattr(
        stage2.db, "finish_stage2_ready", lambda engine, job_id: calls.append("ready")
    )
    monkeypatch.setattr(
        stage2.db,
        "insert_candidates",
        lambda *args: calls.append(f"insert_candidates(batches={args[4]})"),
    )
    monkeypatch.setattr(
        stage2.db, "number_ahead", lambda *args: calls.append("number_ahead") or True
    )
    monkeypatch.setattr(
        stage2.db, "finish_batch", lambda engine, job_id: calls.append("finish_batch")
    )
    monkeypatch.setattr(stage2, "clip_crop_bbox", lambda video_path, input_path: [0, 0, 2, 2])
    monkeypatch.setattr(stage2, "run_analysis_job", fake_analysis)
    monkeypatch.setattr(stage2, "run_score_job", fake_score)
    if fake_write:
        monkeypatch.setattr(stage2, "write_results", lambda *args: calls.append("write_results"))
    monkeypatch.setattr(stage2, "make_clips", fake_make_clips)
    monkeypatch.setenv(KEY_ENV, "test-key")
    return calls


@mock_aws
def test_resume_stage2_from_empty_bucket(tmp_path, monkeypatch):
    # 켬·후보 행 없음·버킷 비어 있음: 분석(저장된 답 쓰기 켬) → 결과 쓰기. 후보 목록은 분석 안에서 올린다
    store = _s3_store()
    store.client.put_object(Bucket="p-raw", Key=RAW_KEY, Body=b"video")
    calls = _resume_setup(monkeypatch, "stage1_done", [])
    mode = s3_store.Mode(store, resume=True)

    def handle():
        return stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models", mode)

    # 실제 AWS 실행이 지나는 길이다. 처리 시간 기록을 연 채로 돈다
    assert main.timed_message(_timing(tmp_path), 42, "stage2", None, handle) is True

    assert calls == ["analysis(use_saved=True, answers=False)", "write_results"]
    _, names = _timing_record(tmp_path)
    assert {"msg", "stage2", "stage2.prepare", "stage2.analysis"} <= set(names)
    assert paths.raw_video_path(tmp_path, RAW_KEY).read_bytes() == b"video"
    _assert_detected_uploaded(store)


def _assert_detected_uploaded(store):
    """가짜 분석이 쓴 후보 목록과 트랙 결과가 분석 결과 버킷에 있다."""
    uploaded = store.client.get_object(Bucket="p-analysis", Key=s3_store.candidates_key(7))
    assert json.loads(uploaded["Body"].read()) == _candidate_line(50.0, 60.0)
    uploaded = store.client.get_object(Bucket="p-analysis", Key=s3_store.tracks_key(7))
    assert uploaded["Body"].read() == b"tracks\n"


@mock_aws
def test_resume_stage2_fetches_answers_before_detection(tmp_path, monkeypatch):
    # 켬·버킷에 답 파일만 있음(후보 목록 없음): 분석이 불리는 순간 작업 폴더에 그 답이 있다 (D-436 결정 6)
    store = _s3_store()
    store.client.put_object(Bucket="p-raw", Key=RAW_KEY, Body=b"video")
    answer = json.dumps({"start_sec": 50.0, "end_sec": 60.0, "vlm_score": 7, "reason": "이유"})
    store.client.put_object(Bucket="p-analysis", Key=s3_store.answers_key(7), Body=answer + "\n")
    calls = _resume_setup(monkeypatch, "stage2_running", [])
    mode = s3_store.Mode(store, resume=True)

    assert stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models", mode) is True

    assert calls == ["analysis(use_saved=True, answers=True)", "write_results"]
    out_dir = paths.job_dir(tmp_path, 42)
    assert read_answers(str(out_dir / stage2.DIR_SCORES)) == {(50.0, 60.0): (7, "이유")}
    _assert_detected_uploaded(store)


@mock_aws
def test_resume_stage2_vlm_error_keeps_detection_in_bucket(tmp_path, monkeypatch):
    # 분석이 후보 파일을 쓴 뒤 VLM 오류로 끝난다: 결과 쓰기는 없고 버킷에 탐지 결과가 남는다 (D-436 결정 5)
    store = _s3_store()
    store.client.put_object(Bucket="p-raw", Key=RAW_KEY, Body=b"video")
    error = _status_error(openai.RateLimitError, 429)
    calls = _resume_setup(monkeypatch, "stage1_done", [], analysis_error=error)
    mode = s3_store.Mode(store, resume=True)

    with pytest.raises(stage2.StoppedError, match="분석"):
        stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models", mode)

    assert calls == ["analysis(use_saved=True, answers=False)"]
    _assert_detected_uploaded(store)

    # 다시 받으면 버킷의 후보 목록으로 탐지를 건너뛰고 점수만 부른다.
    # VLM API 오류는 이제 바로 failed라 재전달되지 않는다 (D-454). 이 길은 워커가 도중에 죽었을 때 탄다
    calls.clear()
    job = SimpleNamespace(
        status="stage2_running", video_id=7, s3_key=RAW_KEY, input_completed_at="2026-01-01"
    )
    monkeypatch.setattr(stage2.db, "read_job", lambda engine, job_id: job)
    assert stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models", mode) is True
    assert calls == ["score(use_saved=True)", "write_results"]


@mock_aws
def test_resume_stage2_from_saved_files(tmp_path, monkeypatch):
    # 켬·후보 행 없음·버킷에 후보 목록과 답 한 줄: 탐지를 부르지 않고 두 파일을 내려받아 점수를 부른다
    store = _s3_store()
    store.client.put_object(Bucket="p-raw", Key=RAW_KEY, Body=b"video")
    candidates = "".join(
        json.dumps(line) + "\n"
        for line in (_candidate_line(12.0, 22.0), _candidate_line(30.0, 40.0))
    )
    answer = json.dumps({"start_sec": 12.0, "end_sec": 22.0, "vlm_score": 7, "reason": "이유"})
    store.client.put_object(Bucket="p-analysis", Key=s3_store.candidates_key(7), Body=candidates)
    store.client.put_object(Bucket="p-analysis", Key=s3_store.answers_key(7), Body=answer + "\n")
    store.client.put_object(Bucket="p-analysis", Key=s3_store.tracks_key(7), Body=b"tracks\n")
    calls = _resume_setup(monkeypatch, "stage2_running", [])
    mode = s3_store.Mode(store, resume=True)

    assert stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models", mode) is True

    assert calls == ["score(use_saved=True)", "write_results"]
    out_dir = paths.job_dir(tmp_path, 42)
    candidates_path = out_dir / stage2.DIR_CANDIDATES / stage2.CANDIDATES_NAME
    assert load_clips(str(candidates_path)) == [(12.0, 22.0), (30.0, 40.0)]
    assert read_answers(str(out_dir / stage2.DIR_SCORES)) == {(12.0, 22.0): (7, "이유")}
    assert (out_dir / stage2.DIR_TRACKS / stage2.TRACKS_NAME).read_text() == "tracks\n"
    # input.json은 DB의 값으로 다시 쓴다
    assert json.loads((out_dir / stage2.INPUT_NAME).read_text()) == {
        "vehicle": {"v": 1},
        "damage": {"d": 2},
    }


@mock_aws
@pytest.mark.parametrize("status", ["stage1_done", "stage2_running"])
def test_resume_stage2_with_candidate_rows(tmp_path, monkeypatch, status):
    # 켬·후보 행 있음: 탐지·점수·후보 넣기를 부르지 않고 클립 되돌리기 → 클립 만들기 → ready.
    # 그 뒤 이어서 다음 묶음: 남은 클립 → 번호 매기기 → 새 클립 → 전이 11 (D-439)
    store = _s3_store()
    store.client.put_object(Bucket="p-raw", Key=RAW_KEY, Body=b"video")
    store.client.put_object(Bucket="p-analysis", Key=s3_store.candidates_key(7), Body=b"")
    store.client.put_object(Bucket="p-analysis", Key=s3_store.tracks_key(7), Body=b"tracks\n")
    calls = _resume_setup(monkeypatch, status, [41, 42])
    mode = s3_store.Mode(store, resume=True)

    def handle():
        return stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models", mode)

    # 고리가 하듯 처리 시간 기록을 연 채로 돈다
    assert main.timed_message(_timing(tmp_path), 42, "stage2", None, handle) is True

    assert calls == ["reset", "clips", "ready", *NEXT_BATCH_CALLS]
    _, names = _timing_record(tmp_path)
    assert {"msg", "stage2", "stage2.prepare", "stage2.ready"} <= set(names)
    assert "msg.sent" not in names
    tracks_path = paths.job_dir(tmp_path, 42) / stage2.DIR_TRACKS / stage2.TRACKS_NAME
    assert tracks_path.read_text() == "tracks\n"


@mock_aws
def test_resume_clips_stops_when_tracks_are_nowhere(tmp_path):
    # 후보 목록은 버킷에 있는데 트랙 결과가 버킷에도 작업 폴더에도 없으면 알려진 오류로 멈춘다
    store = _s3_store()
    store.client.put_object(Bucket="p-analysis", Key=s3_store.candidates_key(7), Body=b"")
    job = SimpleNamespace(video_id=7)

    with pytest.raises(stage2.StoppedError, match="트랙 결과 파일"):
        stage2.require_candidates(tmp_path, 42, job, s3_store.Mode(store, resume=True))


# run_next_batch가 부르는 순서: 남은 클립 → 번호 매기기 → 새 클립 → 전이 11 (04장 4.4)
NEXT_BATCH_CALLS = ["clips", "number_ahead", "clips", "finish_batch"]


def _write_result_files(storage):
    """작업 폴더에 후보 한 줄짜리 후보 목록·점수 파일을 쓴다 (분석이 끝난 모양)."""
    out_dir = paths.job_dir(storage, 42)
    for folder, name, line in (
        (stage2.DIR_CANDIDATES, stage2.CANDIDATES_NAME, _candidate_line(50.0, 60.0)),
        (stage2.DIR_SCORES, stage2.SCORES_NAME, _score_line(50.0, 60.0, 7, "main", 1)),
    ):
        (out_dir / folder).mkdir(parents=True, exist_ok=True)
        (out_dir / folder / name).write_text(json.dumps(line) + "\n")


def _fail_second_clips(monkeypatch, calls):
    """클립 만들기가 첫 번째(묶음 1)는 되고 두 번째(묶음 2)부터 알려진 오류로 멈추게 한다."""

    def fake_make_clips(*args):
        if "clips" in calls:
            raise stage2.StoppedError("클립", ClipError("인코딩 실패"))
        calls.append("clips")
        return 1

    monkeypatch.setattr(stage2, "make_clips", fake_make_clips)


def test_write_results_readies_batch1_then_prepares_batch2(tmp_path, monkeypatch, timing_lines):
    # 묶음 1에만 번호를 매겨 클립을 만들고 ready로 바꾼 뒤, 이어서 다음 묶음을 준비한다 (D-439)
    calls = _resume_setup(monkeypatch, "stage2_running", [], fake_write=False)
    _write_result_files(tmp_path)
    job = SimpleNamespace(video_id=7, s3_key=RAW_KEY)

    stage2.write_results(None, tmp_path, 42, job, "models")

    assert calls == ["insert_candidates(batches=1)", "clips", "ready", *NEXT_BATCH_CALLS]
    lines = timing_lines()
    assert [line["name"] for line in lines] == ["candidates", "stage2.db", "stage2.ready"]
    assert lines[0]["value"] == 1


def test_stage2_local_keeps_message_when_batch2_fails(tmp_path, monkeypatch):
    # 로컬: ready까지 간 뒤 묶음 2의 클립 만들기가 멈춘다. ready는 이미 불렸고 메시지를 남긴다
    calls = _resume_setup(monkeypatch, "stage1_done", [], fake_write=False)
    monkeypatch.setattr(stage2, "run_analysis", lambda *args: None)
    _fail_second_clips(monkeypatch, calls)
    _write_result_files(tmp_path)

    assert stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models") is False

    assert calls == ["insert_candidates(batches=1)", "clips", "ready"]


@mock_aws
def test_stage2_aws_raises_when_batch2_fails(tmp_path, monkeypatch):
    # AWS: 같은 경우에 오류가 올라가 메시지가 다시 전달된다. ready는 이미 불렸다
    store = _s3_store()
    store.client.put_object(Bucket="p-raw", Key=RAW_KEY, Body=b"video")
    store.client.put_object(Bucket="p-analysis", Key=s3_store.candidates_key(7), Body=b"")
    store.client.put_object(Bucket="p-analysis", Key=s3_store.tracks_key(7), Body=b"tracks\n")
    calls = _resume_setup(monkeypatch, "stage2_running", [41, 42])
    _fail_second_clips(monkeypatch, calls)
    mode = s3_store.Mode(store, resume=True)

    def handle():
        return stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models", mode)

    with pytest.raises(stage2.StoppedError, match="클립"):
        main.timed_message(_timing(tmp_path), 42, "stage2", None, handle)

    assert calls == ["reset", "clips", "ready"]
    # 예외로 끝나도 기록 파일은 남고, 그때까지의 구간이 들어 있다 (D-449 라)
    _, names = _timing_record(tmp_path)
    assert {"msg", "stage2", "stage2.ready"} <= set(names)


@mock_aws
@pytest.mark.parametrize("status", ["ready", "batch_running"])
def test_stage2_aws_resumes_next_batch_after_ready(tmp_path, monkeypatch, status):
    # AWS: ready·batch_running에서 다시 받은 stage2 메시지는 분석·후보 넣기 없이 다음 묶음 준비를 잇는다 (D-439).
    # 로컬 모드는 지운다 (test_poll_once_stage2_by_status의 ready 줄)
    store = _s3_store()
    store.client.put_object(Bucket="p-raw", Key=RAW_KEY, Body=b"video")
    store.client.put_object(Bucket="p-analysis", Key=s3_store.candidates_key(7), Body=b"")
    store.client.put_object(Bucket="p-analysis", Key=s3_store.tracks_key(7), Body=b"tracks\n")
    calls = _resume_setup(monkeypatch, status, [41, 42])
    mode = s3_store.Mode(store, resume=True)

    assert stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models", mode) is True

    assert calls == ["reset", *NEXT_BATCH_CALLS]


def test_resume_off_keeps_stopped_job(tmp_path, monkeypatch):
    # 끔(로컬)·stage2_running: 아무것도 부르지 않고 메시지를 남긴다 (지금 그대로)
    calls = _resume_setup(monkeypatch, "stage2_running", [41])

    assert stage2.handle_stage2(None, tmp_path, 42, "w.pt", "models") is False

    assert calls == []


# ---- 오류 종류 가르기 (D-363 라-6) ----
_REQUEST = httpx.Request("POST", "http://test.invalid")


def _status_error(error_class, status_code):
    """API가 그 상태 코드로 답했을 때 openai가 올리는 오류."""
    response = httpx.Response(status_code, request=_REQUEST)
    return error_class("테스트", response=response, body=None)


@pytest.mark.parametrize(
    ("error", "receive_count", "expected"),
    [
        (s3_store.RawObjectMissing("없음"), 1, "input_error"),
        (main.VideoInfoError("못 읽음"), 1, "input_error"),
        (_status_error(openai.AuthenticationError, 401), 1, "vlm_outage"),
        (_status_error(openai.BadRequestError, 400), 1, "vlm_outage"),
        (openai.APITimeoutError(request=_REQUEST), 1, "vlm_outage"),
        (_status_error(openai.RateLimitError, 429), 1, "vlm_outage"),
        (openai.APITimeoutError(request=_REQUEST), main.RESUME_LIMIT, "vlm_outage"),
        (ClipError("인코딩 실패"), 1, None),
        (ClipError("인코딩 실패"), main.RESUME_LIMIT, "worker_died"),
    ],
)
def test_failure_kind_for(error, receive_count, expected):
    # None은 "다시 돌린다"다. 입력 오류와 VLM API 오류는 첫 차례에 바로 failed다 (D-454)
    assert main.failure_kind_for(error, receive_count) == expected


# ---- AWS 모드의 고리 (D-363 라-4·라-5·라-6) ----
def _sqs_queue_with(body, received_before=0):
    """가시성 제한 시간 0초인 가짜 대기열에 메시지 하나를 넣는다. 미리 받아 받은 횟수를 올려 둘 수 있다."""
    client = boto3.client("sqs", region_name=REGION)
    queue_url = client.create_queue(QueueName="q", Attributes={"VisibilityTimeout": "0"})[
        "QueueUrl"
    ]
    client.send_message(QueueUrl=queue_url, MessageBody=body)
    for _ in range(received_before):
        sqs_queue.receive_one(client, queue_url, 0)
    return client, queue_url


def _poll_aws(client, queue_url, tmp_path, mode, timing=None):
    return main.poll_aws_once(
        None, tmp_path, client, queue_url, "w.pt", "models", mode, 0, timing=timing
    )


@mock_aws
@pytest.mark.parametrize(("handled", "left"), [(True, False), (False, True)])
def test_poll_aws_once_deletes_only_when_handled(tmp_path, monkeypatch, handled, left):
    client, queue_url = _sqs_queue_with('{"job_id": 42, "kind": "stage2"}')
    monkeypatch.setattr(main, "handle_message", lambda *args: handled)
    monkeypatch.setattr(main, "clean_job_files", lambda *args: None)

    assert _poll_aws(client, queue_url, tmp_path, s3_store.Mode(resume=True)) is True

    # 처리가 거짓이면 지우지 않아 다시 온다 (라-5)
    assert (sqs_queue.receive_one(client, queue_url, 0) is not None) is left


@mock_aws
def test_poll_aws_once_fails_job_over_limit(tmp_path, monkeypatch):
    # 상한만큼 받고도 지워지지 않은 메시지다. 이번이 상한 다음 차례다
    client, queue_url = _sqs_queue_with('{"job_id": 42, "kind": "stage1"}', main.RESUME_LIMIT)
    failed = []
    monkeypatch.setattr(
        main.db, "read_job", lambda engine, job_id: SimpleNamespace(status="stills_running")
    )
    monkeypatch.setattr(main.db, "fail_job", lambda engine, *args: failed.append(args[:3]) or True)
    monkeypatch.setattr(main, "handle_message", lambda *args: pytest.fail("처리를 불렀다"))

    assert _poll_aws(client, queue_url, tmp_path, s3_store.Mode(resume=True)) is True

    assert failed == [(42, "stills_running", "worker_died")]
    assert sqs_queue.receive_one(client, queue_url, 0) is None


# (메시지 종류, 작업 상태, failed로 바꾼 상태. None이면 바꾸지 않는다)
@mock_aws
@pytest.mark.parametrize(
    ("kind", "status", "failed_from"),
    [
        ("still_mask", "still_masking", "still_masking"),
        ("stage2", "stage2_running", "stage2_running"),
        ("stage2", "batch_running", "batch_running"),  # 묶음 2를 기다리는 중이었다
        ("stage2", "ready", None),  # 묶음 1은 볼 수 있어야 한다
        ("next_batch", "ready", None),
    ],
)
def test_poll_aws_once_over_limit_by_status(tmp_path, monkeypatch, kind, status, failed_from):
    # 상한을 넘긴 메시지: 맡은 상태면 failed, ready면 그대로 둔다. 어느 쪽이든 처리 없이 지운다 (D-439)
    body = json.dumps({"job_id": 42, "kind": kind})
    client, queue_url = _sqs_queue_with(body, main.RESUME_LIMIT)
    failed = []

    def fake_fail_job(engine, job_id, from_status, failure_kind, message):
        # 진짜와 같이 그 상태일 때만 바꾼다
        if from_status != status:
            return False
        failed.append(from_status)
        return True

    monkeypatch.setattr(main.db, "read_job", lambda engine, job_id: SimpleNamespace(status=status))
    monkeypatch.setattr(main.db, "fail_job", fake_fail_job)
    monkeypatch.setattr(main, "handle_message", lambda *args: pytest.fail("처리를 불렀다"))

    assert _poll_aws(client, queue_url, tmp_path, s3_store.Mode(resume=True)) is True

    assert failed == ([] if failed_from is None else [failed_from])
    assert sqs_queue.receive_one(client, queue_url, 0) is None


@mock_aws
def test_poll_aws_once_still_mask_reads_and_writes_masked_bucket(tmp_path, monkeypatch):
    # 워커 디스크에 1단계 파일이 없다. 가린 결과 버킷에서 받아 박스를 흐리고 새 키로 올린다 (D-461)
    client, queue_url = _sqs_queue_with('{"job_id": 42, "kind": "still_mask"}')
    store = _s3_store()
    image = np.random.default_rng(0).integers(0, 256, (200, 300, 3), dtype=np.uint8)
    encoded = cv2.imencode(".jpg", image)[1].tobytes()
    store.client.put_object(Bucket="p-masked", Key="videos/7/stills/0.jpg", Body=encoded)
    writes = []
    monkeypatch.setattr(
        main.db,
        "read_job",
        lambda engine, job_id: SimpleNamespace(status="still_masking", video_id=7),
    )
    monkeypatch.setattr(main.db, "read_review_boxes", lambda engine, job_id: [[120, 40, 180, 95]])
    monkeypatch.setattr(
        main.db, "write_still_mask_result", lambda engine, job_id, key: writes.append(key) or True
    )

    assert _poll_aws(client, queue_url, tmp_path, s3_store.Mode(store, resume=True)) is True

    assert writes == ["videos/7/stills/0_r1.jpg"]
    uploaded = store.client.get_object(Bucket="p-masked", Key="videos/7/stills/0_r1.jpg")
    assert uploaded["Body"].read() != encoded
    # 1단계 파일은 버킷에 그대로 남는다
    kept = store.client.get_object(Bucket="p-masked", Key="videos/7/stills/0.jpg")
    assert kept["Body"].read() == encoded
    assert sqs_queue.receive_one(client, queue_url, 0) is None


@mock_aws
def test_poll_aws_once_keeps_message_on_upload_error(tmp_path, monkeypatch):
    # 가린 결과 버킷이 없어 올리기가 실패한다. 첫 차례라 다시 돌린다: DB를 쓰지 않고 메시지를 남긴다
    client, queue_url = _sqs_queue_with('{"job_id": 42, "kind": "stage1"}')
    s3_client = boto3.client("s3", region_name=REGION)
    s3_client.create_bucket(
        Bucket="p-raw", CreateBucketConfiguration={"LocationConstraint": REGION}
    )
    s3_client.put_object(Bucket="p-raw", Key=RAW_KEY, Body=b"video")
    writes = []

    def fake_still_job(video_path, weights_path, model_dir, out_dir, models=None):
        still_dir = Path(out_dir) / main.DIR_STILL
        still_dir.mkdir(parents=True)
        (still_dir / main.DETECTIONS_NAME).write_text("[]")
        (still_dir / main.MASKED_STILL_NAME).write_bytes(b"jpg")

    monkeypatch.setattr(
        main.db,
        "read_job",
        lambda engine, job_id: SimpleNamespace(status="queued", video_id=7, s3_key=RAW_KEY),
    )
    monkeypatch.setattr(main.db, "start_stage1", lambda engine, job_id: True)
    monkeypatch.setattr(main.db, "write_stage1_result", lambda *args: writes.append(args))
    monkeypatch.setattr(main.db, "fail_job", lambda *args: pytest.fail("failed로 바꿨다"))
    monkeypatch.setattr(main, "run_still_job", fake_still_job)
    monkeypatch.setattr(main, "read_video_info", lambda video_path: {})
    mode = s3_store.Mode(s3_store.S3Store(s3_client, "p"), resume=True)

    assert _poll_aws(client, queue_url, tmp_path, mode, _timing(tmp_path)) is True

    assert writes == []
    # 처리 시간 기록: 올리다 멈췄어도 그때까지의 줄이 남는다 (D-449 라)
    lines, names = _timing_record(tmp_path)
    assert lines[0]["kind"] == "stage1"
    assert lines[0]["commit"] == "abc1234"
    assert {"msg.received", "msg.sent", "msg", "stage1", "stage1.fetch", "stage1.still"} <= set(
        names
    )
    assert "stage1.db" not in names
    # 원본은 내려받았고, 메시지는 남아 받은 횟수 2로 다시 온다
    assert paths.raw_video_path(tmp_path, RAW_KEY).read_bytes() == b"video"
    assert sqs_queue.receive_one(client, queue_url, 0)[3] == 2


# ---- 자동 꺼짐 (10-마, D-365 마-2·마-3·마-4) ----
@pytest.mark.parametrize(("value", "expected"), [("15", 15), ("0", 0)])
def test_read_idle_minutes(value, expected):
    assert idle.read_idle_minutes(value) == expected


@pytest.mark.parametrize("value", [None, "abc", "-1", "1.5"])
def test_read_idle_minutes_bad_value(value):
    with pytest.raises(idle.IdleSettingError, match=idle.ENV_NAME):
        idle.read_idle_minutes(value)


def _loop_once(polls, gpu_work, idle_minutes, now, shutdown_ok=True):
    """고리 한 바퀴를 가짜 받기·DB·종료 명령·시계로 돈다. 빈손은 0초에 시작했다.

    polls는 받기가 차례로 줄 답이다 (참 = 메시지를 처리했다).
    (새로 센 시각, 끝낼지, 받기를 부른 횟수, 종료 명령을 부른 횟수)를 준다.
    """
    answers = iter(polls)
    calls = {"poll": 0, "shutdown": 0}

    def poll():
        calls["poll"] += 1
        return next(answers)

    def shutdown():
        calls["shutdown"] += 1
        return shutdown_ok

    idle_since, stop = main.aws_loop_once(
        poll, lambda: gpu_work, shutdown, lambda: now, idle_minutes, 0.0
    )
    return idle_since, stop, calls["poll"], calls["shutdown"]


@pytest.mark.parametrize(
    ("polls", "gpu_work", "idle_minutes", "now", "expected"),
    [
        # 대기 시간 전이다. 한 번 더 받지 않고 시계도 그대로다
        ([False], False, 1, 30.0, (0.0, False, 1, 0)),
        # 대기 시간이 지났고 한 번 더 봐도 없다. 종료 명령을 한 번 부르고 끝낸다
        ([False, False], False, 1, 61.0, (0.0, True, 2, 1)),
        # 한 번 더 받기에 메시지가 왔다. 처리하고 시계를 다시 센다
        ([False, True], False, 1, 61.0, (61.0, False, 2, 0)),
        # DB에 GPU가 필요한 작업이 있다. 끄지 않고 시계를 다시 센다
        ([False, False], True, 1, 61.0, (61.0, False, 2, 0)),
        # 값이 0이면 얼마를 쉬어도 끄지 않는다
        ([False], False, 0, 3600.0, (0.0, False, 1, 0)),
        # 메시지를 처리했다. 시계를 지금부터 다시 센다
        ([True], False, 1, 61.0, (61.0, False, 1, 0)),
    ],
)
def test_aws_loop_once(polls, gpu_work, idle_minutes, now, expected):
    assert _loop_once(polls, gpu_work, idle_minutes, now) == expected


def test_aws_loop_once_right_after_message():
    # 61초에 처리가 끝나 시계를 다시 셌다. 그 뒤 빈손 30초째(91초)에는 끄지 않는다
    calls = []
    idle_since, stop = main.aws_loop_once(
        lambda: False, lambda: False, lambda: calls.append(1) or True, lambda: 91.0, 1, 61.0
    )
    assert (idle_since, stop, calls) == (61.0, False, [])


def test_aws_loop_once_shutdown_fails(capsys):
    # 종료 명령이 실패했다. 끝내지 않고 오류 줄을 찍고 시계를 다시 센다 (마-4)
    assert _loop_once([False, False], False, 1, 61.0, shutdown_ok=False) == (61.0, False, 2, 1)
    assert "오류: 종료 명령" in capsys.readouterr().out


def test_install_sudoers_matches_shutdown_command():
    # 설치 스크립트가 sudoers에 허용하는 명령과 워커가 부르는 명령은 글자가 같아야 한다.
    # 다르면 GPU에서 sudo가 거절해 자동 꺼짐이 되지 않는다 (마-1)
    script = Path(__file__).parents[1] / "deploy" / "install.sh"
    allowed = [
        line.split("NOPASSWD: ")[1].split('"')[0]
        for line in script.read_text(encoding="utf-8").splitlines()
        if "NOPASSWD: " in line
    ]
    assert allowed == [" ".join(idle.SHUTDOWN_COMMAND)]


def test_poll_waits_for_backend_commit(tmp_path, monkeypatch):
    # 받은 메시지는 쉰 뒤에 처리한다. 메시지가 없으면 쉬지 않는다
    calls = []
    monkeypatch.setattr(main, "COMMIT_WAIT_SECONDS", 1)
    monkeypatch.setattr(main.time, "sleep", lambda seconds: calls.append(("sleep", seconds)))
    monkeypatch.setattr(main, "handle_message", lambda *a, **k: calls.append(("handle",)) or True)
    assert main.poll_once(None, tmp_path, "w", "m") is False
    assert calls == []
    queue = paths.queue_dir(tmp_path)
    queue.mkdir(parents=True)
    (queue / "1-42-still_mask.json").write_text('{"job_id": 42, "kind": "still_mask"}')
    assert main.poll_once(None, tmp_path, "w", "m") is True
    assert calls == [("sleep", 1), ("handle",)]


# ---- 작업 파일 지우기와 메모리 기준 재시작 (D-472) ----
def _job_files(storage: Path, job_id: int, video_id: int) -> list[Path]:
    """그 작업이 디스크에 두는 파일 3종(원본, 작업 폴더의 파일, 가린 파일)을 만들어 준다."""
    files = [
        main.raw_video_path(storage, f"videos/{video_id}/original.mp4"),
        main.job_dir(storage, job_id) / "candidates" / "candidates.jsonl",
        main.masked_path(storage, main.masked_still_key(video_id)),
    ]
    for file in files:
        file.parent.mkdir(parents=True)
        file.write_bytes(b"x")
    return files


def test_clean_job_files_removes_only_that_job(tmp_path, monkeypatch):
    mine = _job_files(tmp_path, 42, 7)
    others = _job_files(tmp_path, 43, 8)
    monkeypatch.setattr(
        main.db, "read_job", lambda engine, job_id: SimpleNamespace(video_id=7, s3_key=RAW_KEY)
    )

    main.clean_job_files(None, tmp_path, 42)

    assert not any(file.exists() for file in mine)
    assert not main.job_dir(tmp_path, 42).exists()
    assert all(file.exists() for file in others)
    # 이미 비어 있어도 오류 없이 지나간다
    main.clean_job_files(None, tmp_path, 42)


@pytest.mark.parametrize(
    ("kind", "result", "cleaned"),
    [
        ("stage2", True, True),
        ("next_batch", True, True),
        ("stage2", False, False),  # 남긴 메시지는 다시 전달된다. 이어서 할 때 파일을 쓴다
        ("stage2", ClipError("멈춤"), False),  # failed로 바뀐 작업의 파일은 남긴다
        ("stage1", True, False),  # 곧바로 2단계가 같은 원본을 쓴다
        ("still_mask", True, False),
    ],
)
def test_handle_aws_message_cleans_after_stage2_and_next_batch(
    tmp_path, monkeypatch, kind, result, cleaned
):
    calls = []

    def fake_handle(*args):
        if isinstance(result, Exception):
            raise result
        return result

    monkeypatch.setattr(main, "handle_message", fake_handle)
    monkeypatch.setattr(main, "fail_job", lambda *args: None)
    monkeypatch.setattr(
        main, "clean_job_files", lambda engine, storage, job_id: calls.append(job_id)
    )

    main.handle_aws_message(None, tmp_path, 42, kind, 1, "w.pt", "models", None)

    assert calls == ([42] if cleaned else [])


def test_memory_parse_total_kb():
    assert memory.parse_total_kb("MemTotal:       16000000 kB\nMemFree: 1 kB\n") == 16000000
    assert memory.parse_total_kb("MemFree: 1 kB\n") is None


def test_memory_over_limit():
    total_kb = 16_000_000
    assert memory.over_limit(int(total_kb * memory.RESTART_RATIO) + 1, total_kb) is True
    assert memory.over_limit(int(total_kb * memory.RESTART_RATIO), total_kb) is False


def test_memory_should_restart_by_usage(monkeypatch):
    # /proc가 없어 값을 못 읽으면(Mac) 다시 시작하지 않는다
    monkeypatch.setattr(memory, "read_usage", lambda: None)
    assert memory.should_restart() is False
    monkeypatch.setattr(memory, "read_usage", lambda: (9_000_000, 16_000_000))
    assert memory.should_restart() is True
    monkeypatch.setattr(memory, "read_usage", lambda: (3_000_000, 16_000_000))
    assert memory.should_restart() is False


@pytest.mark.parametrize("error", [PermissionError("권한 없음"), SQLAlchemyError("DB 끊김")])
def test_handle_aws_message_survives_clean_error(tmp_path, monkeypatch, error):
    # 지우다 오류가 나도 워커가 죽지 않고 메시지를 지우게 True를 준다
    def fail_clean(*args):
        raise error

    monkeypatch.setattr(main, "handle_message", lambda *args: True)
    monkeypatch.setattr(main, "clean_job_files", fail_clean)

    assert main.handle_aws_message(None, tmp_path, 42, "stage2", 1, "w.pt", "models", None) is True
