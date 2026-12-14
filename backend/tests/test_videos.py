import json

import pytest
from sqlalchemy import text

from app.db import get_engine
from tests.conftest import make_client
from tests.test_auth import make_user


def sql(query, **params):
    with get_engine().begin() as conn:
        return conn.execute(text(query), params)


def user_id(login_id):
    return sql("SELECT id FROM users WHERE login_id = :l", l=login_id).scalar_one()


def setup_case(admin="admin1", victim="victim1"):
    """관리자·피해자 계정과 둘을 묶은(수락까지 한) 사건을 만들고 사건 번호를 준다."""
    return sql(
        "INSERT INTO cases (admin_user_id, victim_user_id, accepted_at) "
        "VALUES (:a, :v, now()) RETURNING id",
        a=make_user(login_id=admin, role="admin"),
        v=make_user(login_id=victim, role="victim"),
    ).scalar_one()


def sign_in(client, login_id):
    r = client.post("/api/auth/login", json={"login_id": login_id, "password": "demo-password"})
    assert r.status_code == 200
    return client


@pytest.fixture
def case():
    return setup_case()


@pytest.fixture
def admin(client, case):
    return sign_in(client, "admin1")


@pytest.fixture
def victim(case):
    return sign_in(make_client(), "victim1")


def add_video(
    case_id, name="a.mp4", status=None, completed_days_ago=0, created_minutes_ago=0, **job
):
    """영상 행을 직접 만든다. status가 있으면 업로드를 마친 영상이고 작업 행도 만든다.
    열람 API(12·13·14·15·17번)를 바로 부를 수 있게 관리·감독 안내 동의도 1행 남긴다 (D-205)."""
    video_id = sql(
        "INSERT INTO videos (case_id, s3_key, original_filename, created_at, "
        "upload_completed_at) VALUES (:c, 'k', :n, now() - make_interval(mins => :m), "
        "CASE WHEN CAST(:s AS text) IS NULL THEN NULL ELSE now() - make_interval(days => :d) END) "
        "RETURNING id",
        c=case_id,
        n=name,
        m=created_minutes_ago,
        s=status,
        d=completed_days_ago,
    ).scalar_one()
    sql(
        "INSERT INTO viewing_agreements (video_id, user_id, requested_ip) "
        "SELECT :v, admin_user_id, '127.0.0.1' FROM cases WHERE id = :c",
        v=video_id,
        c=case_id,
    )
    if status is None:
        return video_id, None
    job_id = sql(
        "INSERT INTO analysis_jobs (video_id, status, failure_kind, user_retry_count, "
        "input_completed_at) VALUES (:v, :s, :f, :r, CASE WHEN :i THEN now() END) RETURNING id",
        v=video_id,
        s=status,
        f=job.get("failure_kind"),
        r=job.get("retries", 0),
        i=job.get("input_done", False),
    ).scalar_one()
    return video_id, job_id


def add_still(job_id, video_id, detections=None):
    detections = (
        [{"det_id": 1, "bbox": [1, 2, 3, 4], "conf": 0.9, "polygon": [[1, 2], [3, 2], [3, 4]]}]
        if detections is None
        else detections
    )
    sql(
        "INSERT INTO still_frames (analysis_job_id, t_sec, masked_s3_key, detections) "
        "VALUES (:j, 0.0, :k, CAST(:d AS jsonb))",
        j=job_id,
        k=f"videos/{video_id}/stills/0.jpg",
        d=json.dumps(detections),
    )


# ---- 8번 목록 ----


def test_list_requires_login(client):
    assert client.get("/api/videos").status_code == 401


def test_list_only_my_cases_newest_first(admin, victim, case):
    add_video(case, "old.mp4", "finished", created_minutes_ago=300)
    add_video(case, "new.mp4", "queued", created_minutes_ago=5)
    add_video(setup_case("admin2", "victim2"), "theirs.mp4", "queued")
    for client in (admin, victim):
        body = client.get("/api/videos").json()
        assert [v["original_filename"] for v in body] == ["new.mp4", "old.mp4"]
        assert (body[0]["status"], body[0]["case_id"]) == ("queued", case)


def test_list_computed_statuses_and_expiry(admin, case):
    me = case
    add_video(me, "up.mp4", created_minutes_ago=5)  # 작업 행 없음, 30분 안
    add_video(me, "failed-upload.mp4", created_minutes_ago=31)
    add_video(me, "done.mp4", "queued", completed_days_ago=2)
    by_name = {v["original_filename"]: v for v in admin.get("/api/videos").json()}
    assert by_name["up.mp4"]["status"] == "uploading"
    assert by_name["up.mp4"]["view_expires_at"] is None
    assert by_name["failed-upload.mp4"]["status"] == "upload_failed"
    assert by_name["done.mp4"]["view_expires_at"].endswith("+09:00")
    assert by_name["up.mp4"]["status_changed_at"] is None
    # created_at + 30분 (D-334)
    assert by_name["failed-upload.mp4"]["status_changed_at"] is not None


def test_status_changed_at_moves_only_when_status_changes(admin, case):
    """updated_at만 바뀌면 그대로이고, status가 바뀌면 갱신된다 (D-334)"""
    _, job = add_video(case, "a.mp4", "queued")
    sql(
        "UPDATE analysis_jobs SET status_changed_at = now() - interval '1 hour' WHERE id = :j",
        j=job,
    )
    before = admin.get("/api/videos").json()[0]["status_changed_at"]
    sql("UPDATE analysis_jobs SET updated_at = now() WHERE id = :j", j=job)  # 주기 재전송처럼
    assert admin.get("/api/videos").json()[0]["status_changed_at"] == before
    sql("UPDATE analysis_jobs SET status = 'stills_running' WHERE id = :j", j=job)
    assert admin.get("/api/videos").json()[0]["status_changed_at"] > before


def test_masked_deleted_counts_expired_before_purge(admin, case):
    """열람기한이 지났으면 파기 작업 전이어도 8·9번 모두 true (D-187)"""
    me = case
    fresh, _ = add_video(me, "fresh.mp4", "finished", completed_days_ago=2)
    late, _ = add_video(me, "late.mp4", "finished", completed_days_ago=31)
    purged, _ = add_video(me, "purged.mp4", "finished", completed_days_ago=2)
    sql("UPDATE videos SET masked_deleted_at = now() WHERE id = :v", v=purged)
    up = add_video(me, "up.mp4", created_minutes_ago=5)[0]  # 업로드 완료 전
    by_name = {v["original_filename"]: v for v in admin.get("/api/videos").json()}
    assert {n: v["masked_deleted"] for n, v in by_name.items()} == {
        "fresh.mp4": False,
        "late.mp4": True,
        "purged.mp4": True,
        "up.mp4": False,
    }
    for vid, expected in ((fresh, False), (late, True), (purged, True), (up, False)):
        assert admin.get(f"/api/videos/{vid}").json()["masked_deleted"] is expected


# ---- 9번 상태 ----


def test_detail_not_found_for_missing_and_foreign(admin, victim):
    foreign, _ = add_video(setup_case("admin2", "victim2"), status="queued")
    for vid in (foreign, 9999):
        for client in (admin, victim):
            r = client.get(f"/api/videos/{vid}")
            assert r.status_code == 404
            assert r.json()["error"]["code"] == "VIDEO_NOT_FOUND"
        # 역할보다 사건 소속을 먼저 본다: 관리자도 403이 아니라 404
        assert admin.get(f"/api/videos/{vid}/still").status_code == 404


def test_victim_detail_has_progress_and_failure_but_no_candidates(victim, case):
    exhausted, _ = add_video(case, status="exhausted")
    failed, _ = add_video(case, status="failed", failure_kind="vlm_outage")
    body = victim.get(f"/api/videos/{exhausted}").json()
    assert body["status"] == "exhausted"
    assert {"candidate_total", "candidate_unavailable"}.isdisjoint(body)
    body = victim.get(f"/api/videos/{failed}").json()
    assert (body["error_kind"], body["can_retry"], body["retry_left"]) == ("temporary", True, 3)


def test_admin_sees_still_in_any_state(admin, case):
    for status in ("still_review", "still_masking", "stage1_done", "finished"):
        vid, job = add_video(case, status=status)
        add_still(job, vid)
        assert admin.get(f"/api/videos/{vid}/still").status_code == 200


def test_victim_sees_still_only_after_review(victim, case):
    for status, input_done, code in (
        ("still_review", False, 409),
        ("still_masking", False, 409),
        ("failed", False, 409),  # 박스를 가리다 실패
        ("stage1_done", False, 200),
        ("failed", True, 200),  # 입력 뒤 2단계에서 실패
        ("finished", True, 200),
    ):
        vid, job = add_video(case, status=status, input_done=input_done)
        add_still(job, vid)
        r = victim.get(f"/api/videos/{vid}/still")
        assert r.status_code == code, (status, input_done)
        if code == 409:
            assert r.json()["error"]["code"] == "INVALID_STATE"


def test_queue_ahead_counts_earlier_jobs(admin, case):
    me = case
    add_video(me, status="queued", created_minutes_ago=30)
    add_video(me, status="stills_running", created_minutes_ago=20)
    mine, _ = add_video(me, status="queued", created_minutes_ago=10)
    add_video(me, status="queued", created_minutes_ago=1)  # 나보다 늦게 섰다
    body = admin.get(f"/api/videos/{mine}").json()
    assert body["queue_ahead"] == 2
    assert body["input_done"] is False
    assert {"error_kind", "can_retry", "candidate_total"}.isdisjoint(body)


def test_queue_ahead_only_when_waiting(admin, case):
    me = case
    waiting, _ = add_video(me, status="stage1_done", input_done=True)
    not_yet, _ = add_video(me, status="stage1_done")
    running, _ = add_video(me, status="stills_running")
    assert admin.get(f"/api/videos/{waiting}").json()["queue_ahead"] == 0
    assert "queue_ahead" not in admin.get(f"/api/videos/{not_yet}").json()
    assert "queue_ahead" not in admin.get(f"/api/videos/{running}").json()


def test_exhausted_reports_candidate_counts(admin, case):
    me = case
    vid, job = add_video(me, status="exhausted")
    assert admin.get(f"/api/videos/{vid}").json()["candidate_total"] == 0
    for verdict in ("not_found", "unavailable", "unavailable"):
        sql(
            "INSERT INTO candidates (analysis_job_id, start_sec, end_sec, track_ids, motion_ranges, "
            "likely_moments, verdict) VALUES (:j, 0, 30, '{1}', '[]', '[]', :v)",
            j=job,
            v=verdict,
        )
    body = admin.get(f"/api/videos/{vid}").json()
    assert (body["candidate_total"], body["candidate_unavailable"]) == (3, 2)


@pytest.mark.parametrize(
    ("failure_kind", "retries", "days_ago", "kind", "can_retry", "retry_left"),
    [
        ("input_error", 0, 0, "file", False, 3),
        ("input_error", 0, 40, "file", False, 3),  # 파일 문제가 만료보다 먼저
        ("vlm_outage", 0, 0, "temporary", True, 3),
        ("vlm_outage", 3, 0, "temporary", False, 0),
        ("vlm_outage", 0, 31, "expired", False, 3),
        ("vlm_parse_rate", 1, 0, "service", True, 2),
        ("worker_died", 3, 0, "service", False, 0),
    ],
)
def test_failed_error_kind(
    admin, case, failure_kind, retries, days_ago, kind, can_retry, retry_left
):
    vid, _ = add_video(
        case,
        status="failed",
        failure_kind=failure_kind,
        retries=retries,
        completed_days_ago=days_ago,
    )
    body = admin.get(f"/api/videos/{vid}").json()
    assert (body["error_kind"], body["can_retry"], body["retry_left"]) == (
        kind,
        can_retry,
        retry_left,
    )
    assert "error_message" not in body


def test_failed_with_deleted_raw_is_expired(admin, case):
    vid, _ = add_video(case, status="failed", failure_kind="vlm_outage")
    sql("UPDATE videos SET raw_deleted_at = now() WHERE id = :v", v=vid)
    body = admin.get(f"/api/videos/{vid}").json()
    assert (body["error_kind"], body["can_retry"], body["raw_deleted"]) == ("expired", False, True)


# ---- 10번 정지 장면 ----


def test_still_not_ready_states(victim, case):
    me = case
    uploading, _ = add_video(me)
    queued, _ = add_video(me, status="queued")
    for vid in (uploading, queued):
        r = victim.get(f"/api/videos/{vid}/still")
        assert (r.status_code, r.json()["error"]["code"]) == (409, "INVALID_STATE")


def test_still_expired_checked_before_missing(victim, case):
    me = case
    old, _ = add_video(me, status="queued", completed_days_ago=31)  # 장면도 없다
    deleted, _ = add_video(me, status="finished")
    sql("UPDATE videos SET masked_deleted_at = now() WHERE id = :v", v=deleted)
    for vid in (old, deleted):
        r = victim.get(f"/api/videos/{vid}/still")
        assert (r.status_code, r.json()["error"]["code"]) == (409, "MASKED_EXPIRED")


def test_still_ok_hides_conf_and_url_works(victim, case, tmp_path):
    from tests.conftest import STORAGE

    vid, job = add_video(case, status="stage1_done")
    add_still(
        job,
        vid,
        [{"det_id": 1, "bbox": [1, 2, 3, 4], "conf": 0.9, "polygon": [[1, 2], [3, 2], [3, 4]]}],
    )
    path = STORAGE / "masked" / f"videos/{vid}/stills/0.jpg"
    path.parent.mkdir(parents=True)
    path.write_bytes(b"0123456789")
    body = victim.get(f"/api/videos/{vid}/still").json()
    assert body["detections"] == [
        {"det_id": 1, "bbox": [1, 2, 3, 4], "polygon": [[1, 2], [3, 2], [3, 4]]}
    ]
    assert body["t_sec"] == 0.0
    url = body["image_url"].removeprefix("http://localhost:8000")
    r = victim.get(url)
    assert (r.status_code, r.content) == (200, b"0123456789")
    ranged = victim.get(url, headers={"Range": "bytes=2-4"})
    assert (ranged.status_code, ranged.content) == (206, b"234")


def test_still_empty_detections_is_200(victim, case):
    vid, job = add_video(case, status="stage1_done")
    add_still(job, vid, [])
    r = victim.get(f"/api/videos/{vid}/still")
    assert (r.status_code, r.json()["detections"]) == (200, [])


# ---- /_local/masked ----


def test_masked_route_rejects_bad_signature_and_raw(admin):
    from app import storage
    from tests.conftest import STORAGE

    (STORAGE / "masked/videos/1").mkdir(parents=True)
    (STORAGE / "masked/videos/1/a.jpg").write_bytes(b"x")
    (STORAGE / "raw/videos/1").mkdir(parents=True)
    (STORAGE / "raw/videos/1/original.mp4").write_bytes(b"secret")
    url = storage.make_view_url("videos/1/a.jpg", _soon())
    assert admin.get(url.replace("http://localhost:8000", "")).status_code == 200
    assert admin.get(url.replace("http://localhost:8000", "")[:-3] + "000").status_code == 403
    # 다른 영역의 서명은 쓸 수 없다 (raw를 읽는 라우트도 없다)
    assert admin.get("/_local/raw/videos/1/original.mp4").status_code == 405


def test_masked_path_cannot_escape_area():
    # HTTP 클라이언트가 ../를 미리 정리해서, 라우트가 쓰는 함수를 직접 확인한다
    from app import local_routes
    from app.errors import ApiError

    with pytest.raises(ApiError) as caught:
        local_routes._area_path("masked", "../raw/videos/1/original.mp4")
    assert caught.value.status == 403


def test_masked_route_rejects_expired_signature(admin):
    import time

    from app import storage

    exp = int(time.time()) - 1
    sig = storage._signature("GET", "masked", "videos/1/a.jpg", exp)
    assert admin.get(f"/_local/masked/videos/1/a.jpg?exp={exp}&sig={sig}").status_code == 403


def _soon():
    from datetime import datetime, timedelta

    return datetime.now().astimezone() + timedelta(days=1)


def test_view_url_is_capped_by_view_expiry():
    from datetime import datetime, timedelta

    from app import storage

    short = datetime.now().astimezone() + timedelta(seconds=60)
    exp = int(storage.make_view_url("k", short).split("exp=")[1].split("&")[0])
    assert exp - datetime.now().timestamp() <= 61


# ---- 열람 기록 (05장 5.1) ----


def logs():
    return [tuple(r) for r in sql("SELECT action, user_id, video_id FROM access_logs ORDER BY id")]


def test_still_view_is_logged_only_on_success(victim, case):
    vid, job = add_video(case, status="stage1_done")
    victim.get(f"/api/videos/{vid}/still")  # 409, 장면이 없다
    assert [a for a, *_ in logs() if a == "view_still"] == []
    add_still(job, vid)
    victim.get(f"/api/videos/{vid}/still")
    assert ("view_still", user_id("victim1"), vid) in logs()


# ---- 41번 정지 장면 검수 ----


def under_review(case_id, status="still_review"):
    vid, job = add_video(case_id, status=status)
    add_still(job, vid)
    sql("UPDATE videos SET width = 1920, height = 1080 WHERE id = :v", v=vid)
    still = sql("SELECT id FROM still_frames WHERE analysis_job_id = :j", j=job).scalar_one()
    return vid, job, still


def review(client, vid, still, boxes):
    return client.post(
        f"/api/videos/{vid}/still/review", json={"still_frame_id": still, "boxes": boxes}
    )


def job_status(job):
    return sql("SELECT status FROM analysis_jobs WHERE id = :j", j=job).scalar_one()


def test_review_no_boxes_goes_to_stage1_done(admin, case):
    from tests.test_uploads import queue_files

    vid, job, still = under_review(case)
    r = review(admin, vid, still, [])
    assert (r.status_code, r.json()) == (200, {"status": "stage1_done"})
    assert job_status(job) == "stage1_done"
    assert queue_files() == []
    assert ("review_still", user_id("admin1"), vid) in logs()


def test_review_boxes_saved_and_queued(admin, case):
    from tests.test_uploads import queue_files

    vid, job, still = under_review(case)
    boxes = [[0, 0, 1920, 1080], [120, 40, 180, 95]]
    r = review(admin, vid, still, boxes)
    assert (r.status_code, r.json()) == (200, {"status": "still_masking"})
    assert job_status(job) == "still_masking"
    assert sql("SELECT review_boxes FROM still_frames").scalar_one() == boxes
    assert [json.loads(f.read_text()) for f in queue_files()] == [
        {"job_id": job, "kind": "still_mask"}
    ]


def test_review_sends_after_commit(case, monkeypatch):
    """D-471: 넣을 때 이미 커밋돼 있다. 넣기에 실패해도 상태는 남고 500이다."""
    vid, job, still = under_review(case)
    seen = []

    def boom(job_id, kind):
        seen.append((job_status(job_id), kind))  # 다른 연결에서 읽는다
        raise RuntimeError("queue down")

    monkeypatch.setattr("app.jobs.send_job", boom)
    client = sign_in(make_client(raise_server_exceptions=False), "admin1")
    assert review(client, vid, still, [[1, 1, 2, 2]]).status_code == 500
    assert seen == [("still_masking", "still_mask")]
    assert job_status(job) == "still_masking"


def test_review_twice_is_409(admin, case):
    vid, job, still = under_review(case)
    assert review(admin, vid, still, [[1, 1, 2, 2]]).status_code == 200
    r = review(admin, vid, still, [])
    assert (r.status_code, r.json()["error"]["code"]) == (409, "INVALID_STATE")
    assert job_status(job) == "still_masking"
    assert sql("SELECT review_boxes FROM still_frames").scalar_one() == [[1, 1, 2, 2]]


@pytest.mark.parametrize(
    "boxes",
    [
        [[10, 10, 10, 20]],  # x1 == x2
        [[-1, 0, 10, 10]],
        [[0, 0, 1921, 10]],  # 영상 밖
        [[0, 0, 10, 1081]],
        [[0, 0, 10]],
        [[0, 0, 10, 10.5]],
        [["0", 0, 10, 10]],
        [[0, 0, 1, 1]] * 21,
    ],
)
def test_review_rejects_bad_boxes(admin, case, boxes):
    vid, job, still = under_review(case)
    r = review(admin, vid, still, boxes)
    assert (r.status_code, r.json()["error"]["code"]) == (422, "VALIDATION_FAILED")
    assert job_status(job) == "still_review"


def test_review_rejects_other_videos_still(admin, case):
    vid, job, _ = under_review(case)
    _, _, other = under_review(case)
    r = review(admin, vid, other, [])
    assert (r.status_code, r.json()["error"]["code"]) == (422, "VALIDATION_FAILED")
    assert job_status(job) == "still_review"


def test_review_is_admin_only_and_checks_expiry(admin, victim, case):
    vid, job, still = under_review(case)
    r = review(victim, vid, still, [])
    assert (r.status_code, r.json()["error"]["code"]) == (403, "ROLE_NOT_ALLOWED")
    sql("UPDATE videos SET masked_deleted_at = now() WHERE id = :v", v=vid)
    r = review(admin, vid, still, [])
    assert (r.status_code, r.json()["error"]["code"]) == (409, "MASKED_EXPIRED")
    assert job_status(job) == "still_review"


def test_review_foreign_video_is_404(case):
    vid, _, still = under_review(case)
    setup_case("admin2", "victim2")
    other = sign_in(make_client(), "admin2")
    r = review(other, vid, still, [])
    assert (r.status_code, r.json()["error"]["code"]) == (404, "VIDEO_NOT_FOUND")
