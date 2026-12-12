"""워커가 쓰는 DB 코드 (D-361 나-2, D-362). 로컬·AWS 모드가 같은 코드를 쓴다.

SQL은 backend의 가짜 워커(backend/local/fake_worker.py)가 쓰는 것과 같은 자리·값·순서다.
상태를 바꾸는 UPDATE는 모두 "지금 상태가 맞을 때만" 바꾸는 조건부 UPDATE다 (04장 4.4).
"""

import json

from sqlalchemy import Connection, Engine, Row, create_engine, text


def make_engine(database_url: str) -> Engine:
    """DB 연결을 만드는 엔진. 주소는 backend와 같은 postgresql+psycopg://… 꼴이다."""
    return create_engine(database_url)


def read_job(engine: Engine, job_id: int) -> Row | None:
    """작업 행의 상태·영상 번호·원본 키·입력을 마친 시각·두 목록의 묶음 번호. 작업 행이 없으면 None이다."""
    with engine.connect() as conn:
        return conn.execute(
            text(
                "SELECT j.status, j.video_id, v.s3_key, j.input_completed_at, "
                "j.current_batch_no, j.current_failed_batch_no FROM analysis_jobs j "
                "JOIN videos v ON v.id = j.video_id WHERE j.id = :j"
            ),
            {"j": job_id},
        ).one_or_none()


def has_gpu_work(engine: Engine) -> bool:
    """GPU가 필요한 작업이 하나라도 있는가 (D-365 마-3). 자동 꺼짐이 끄기 전에 본다.

    조건은 backend가 GPU를 켜는 조건(backend/app/periodic.py의 _waiting_for_gpu)과 같아야 한다.
    다르면 워커가 끄자마자 backend가 다시 켠다.
    """
    with engine.connect() as conn:
        return conn.execute(
            text(
                "SELECT EXISTS (SELECT 1 FROM analysis_jobs "
                "WHERE status IN ('queued', 'stills_running', 'still_masking', 'stage2_running', "
                "'batch_running') "
                "   OR (status = 'stage1_done' AND input_completed_at IS NOT NULL))"
            )
        ).scalar_one()


def fail_job(
    engine: Engine, job_id: int, from_status: str, failure_kind: str, error_message: str
) -> bool:
    """맡은 상태(from_status)일 때만 failed로 바꾸고 종류와 이유를 적는다 (전이 13, D-363 라-6).

    그사이 다른 쪽이 상태를 바꿨으면(예: 관리자가 finished로 닫음) 0행이라 False고 아무것도 덮어쓰지 않는다.
    """
    with engine.begin() as conn:
        moved = conn.execute(
            text(
                "UPDATE analysis_jobs SET status = 'failed', failure_kind = :k, "
                "error_message = :m, updated_at = now() WHERE id = :j AND status = :s"
            ),
            {"k": failure_kind, "m": error_message, "j": job_id, "s": from_status},
        ).rowcount
    return moved == 1


def start_stage1(engine: Engine, job_id: int) -> bool:
    """queued → stills_running (전이 2). 다른 쪽이 먼저 바꿨으면 0행이라 False다."""
    # engine.begin()은 묶음 안의 SQL을 한 트랜잭션으로 실행하고, 오류가 나면 모두 되돌린다
    with engine.begin() as conn:
        moved = conn.execute(
            text(
                "UPDATE analysis_jobs SET status = 'stills_running', stage1_started_at = now(), "
                "updated_at = now() WHERE id = :j AND status = 'queued'"
            ),
            {"j": job_id},
        ).rowcount  # rowcount는 UPDATE가 바꾼 행 수다
    return moved == 1


def write_stage1_result(
    engine: Engine,
    job_id: int,
    video_id: int,
    video_info: dict,
    masked_key: str,
    detections: list[dict],
) -> bool:
    """stills_running → still_review (전이 3)과 1단계 결과를 한 트랜잭션으로 쓴다.

    stage1_done으로 바꾸지 않는다. 관리자가 정지 장면을 검수한 뒤에 넘어간다 (D-459).

    상태가 바뀐 경우(1행)에만 영상 정보와 정지 장면 행을 쓴다. 바뀌지 않았으면 False다.
    video_info는 duration_sec·fps·width·height를 가진다.
    """
    with engine.begin() as conn:
        moved = conn.execute(
            text(
                "UPDATE analysis_jobs SET status = 'still_review', stage1_ended_at = now(), "
                "updated_at = now() WHERE id = :j AND status = 'stills_running'"
            ),
            {"j": job_id},
        ).rowcount
        if moved != 1:
            return False
        conn.execute(
            text(
                "UPDATE videos SET duration_sec = :duration_sec, fps = :fps, "
                "width = :width, height = :height WHERE id = :v"
            ),
            {"v": video_id, **video_info},
        )
        conn.execute(
            text(
                "INSERT INTO still_frames (analysis_job_id, t_sec, masked_s3_key, detections) "
                "VALUES (:j, 0.0, :k, CAST(:d AS jsonb)) ON CONFLICT (analysis_job_id) DO NOTHING"
            ),
            {"j": job_id, "k": masked_key, "d": json.dumps(detections)},
        )
    return True


# ---- 관리자 검수 박스 더 가리기 (D-459·D-461) ----
def read_review_boxes(engine: Engine, job_id: int) -> list[list[int]]:
    """관리자가 검수에서 그린 박스 목록 (still_frames.review_boxes). 원본 픽셀 [x1, y1, x2, y2]다."""
    with engine.connect() as conn:
        return conn.execute(
            text("SELECT review_boxes FROM still_frames WHERE analysis_job_id = :j"), {"j": job_id}
        ).scalar_one()


def write_still_mask_result(engine: Engine, job_id: int, masked_key: str) -> bool:
    """still_masking → stage1_done (전이 19)과 정지 장면 키 바꾸기를 한 트랜잭션으로 한다.

    상태가 바뀐 경우(1행)에만 키를 바꾼다. 바뀌지 않았으면 False고 아무것도 바꾸지 않는다.
    """
    with engine.begin() as conn:
        moved = conn.execute(
            text(
                "UPDATE analysis_jobs SET status = 'stage1_done', updated_at = now() "
                "WHERE id = :j AND status = 'still_masking'"
            ),
            {"j": job_id},
        ).rowcount
        if moved != 1:
            return False
        conn.execute(
            text("UPDATE still_frames SET masked_s3_key = :k WHERE analysis_job_id = :j"),
            {"j": job_id, "k": masked_key},
        )
    return True


# ---- 2단계 (D-362) ----
def read_inputs(engine: Engine, job_id: int) -> tuple[dict, dict]:
    """사용자가 넣은 차량 선택과 파손 입력의 payload 둘. 입력을 마친 작업에만 부른다."""
    with engine.connect() as conn:
        vehicle = conn.execute(
            text("SELECT payload FROM vehicle_selections WHERE analysis_job_id = :j"), {"j": job_id}
        ).scalar_one()
        damage = conn.execute(
            text("SELECT payload FROM damage_inputs WHERE analysis_job_id = :j"), {"j": job_id}
        ).scalar_one()
    return vehicle, damage


def start_stage2(engine: Engine, job_id: int) -> bool:
    """stage1_done → stage2_running (전이 7). 다른 쪽이 먼저 바꿨으면 0행이라 False다."""
    with engine.begin() as conn:
        moved = conn.execute(
            text(
                "UPDATE analysis_jobs SET status = 'stage2_running', stage2_started_at = now(), "
                "updated_at = now() WHERE id = :j AND status = 'stage1_done'"
            ),
            {"j": job_id},
        ).rowcount
    return moved == 1


def number_next_batch(
    conn: Connection, job_id: int, list_kind: str, batch_size: int, crop_bbox: list[int]
) -> bool:
    """한 목록에서 번호 없는 후보를 순위순으로 batch_size개 골라 다음 묶음 번호를 매기고 pending 클립 행을 만든다.

    남은 후보가 없으면 아무것도 하지 않고 False다. 부르는 쪽의 트랜잭션 안에서 돈다.
    """
    top = conn.execute(
        text(
            "SELECT coalesce(max(batch_no), 0) FROM candidates "
            "WHERE analysis_job_id = :j AND list_kind = :k"
        ),
        {"j": job_id, "k": list_kind},
    ).scalar_one()
    rows = conn.execute(
        text(
            "SELECT id FROM candidates WHERE analysis_job_id = :j "
            "AND list_kind = :k AND batch_no IS NULL ORDER BY rank LIMIT :n"
        ),
        {"j": job_id, "k": list_kind, "n": batch_size},
    ).all()
    for row in rows:
        conn.execute(
            text("UPDATE candidates SET batch_no = :b WHERE id = :c"), {"b": top + 1, "c": row.id}
        )
        conn.execute(
            text("INSERT INTO candidate_clips (candidate_id, crop_bbox) VALUES (:c, :box)"),
            {"c": row.id, "box": crop_bbox},
        )
    return bool(rows)


def insert_candidates(
    engine: Engine,
    job_id: int,
    rows: list[dict],
    crop_bbox: list[int],
    ready_batches: int,
    batch_size: int,
) -> None:
    """후보를 줄 순서대로 넣고, 목록마다 처음 ready_batches개 묶음에 번호와 pending 클립 행을 만든다.

    모두 한 트랜잭션이다 (다-3, 다-4). 줄 순서대로 넣어야 id 오름차순이 후보 번호순이 된다.
    vlm_pass1은 넣지 않아 NULL이다 (1차 호출이 없다, D-343).
    """
    with engine.begin() as conn:
        for row in rows:
            conn.execute(
                text(
                    "INSERT INTO candidates (analysis_job_id, start_sec, end_sec, track_ids, "
                    "motion_ranges, likely_moments, vlm_score, list_kind, rank) "
                    "VALUES (:j, :start_sec, :end_sec, :track_ids, CAST(:motion_ranges AS jsonb), "
                    "CAST(:likely_moments AS jsonb), :vlm_score, :list_kind, :rank)"
                ),
                {
                    **row,
                    "j": job_id,
                    "motion_ranges": json.dumps(row["motion_ranges"]),
                    "likely_moments": json.dumps(row["likely_moments"]),
                },
            )
        for list_kind in ("main", "parse_failed"):
            for _ in range(ready_batches):
                number_next_batch(conn, job_id, list_kind, batch_size, crop_bbox)


def candidate_ids(engine: Engine, job_id: int) -> list[int]:
    """그 작업의 후보 id를 오름차순으로. 이 순서(1부터)가 후보 번호다 (다-3)."""
    with engine.connect() as conn:
        return list(
            conn.execute(
                text("SELECT id FROM candidates WHERE analysis_job_id = :j ORDER BY id"),
                {"j": job_id},
            ).scalars()
        )


def take_pending_clips(engine: Engine, job_id: int) -> list[Row]:
    """그 작업의 pending 클립 행을 모두 running으로 바꾸고 (id, candidate_id)를 id순으로 준다 (다-5).

    RETURNING은 UPDATE가 바꾼 행의 값을 바로 돌려준다. 다른 쪽이 먼저 잡은 행은 오지 않는다.
    """
    with engine.begin() as conn:
        rows = conn.execute(
            text(
                "UPDATE candidate_clips SET status = 'running' WHERE status = 'pending' "
                "AND candidate_id IN (SELECT id FROM candidates WHERE analysis_job_id = :j) "
                "RETURNING id, candidate_id"
            ),
            {"j": job_id},
        ).all()
    return sorted(rows, key=lambda row: row.id)


def reset_running_clips(engine: Engine, job_id: int) -> int:
    """그 작업의 running 클립 행을 pending으로 되돌리고 되돌린 수를 준다 (D-363 라-7).

    워커가 하나라 다시 받았을 때 running으로 남은 클립은 죽은 처리의 것이다. done은 건드리지 않는다.
    """
    with engine.begin() as conn:
        return conn.execute(
            text(
                "UPDATE candidate_clips SET status = 'pending' WHERE status = 'running' "
                "AND candidate_id IN (SELECT id FROM candidates WHERE analysis_job_id = :j)"
            ),
            {"j": job_id},
        ).rowcount


def finish_clip(engine: Engine, clip_id: int, masked_key: str) -> None:
    """클립 행 하나를 running → done으로 바꾸고 마스킹본 키를 쓴다."""
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE candidate_clips SET status = 'done', masked_s3_key = :k "
                "WHERE id = :c AND status = 'running'"
            ),
            {"k": masked_key, "c": clip_id},
        )


def finish_stage2_ready(engine: Engine, job_id: int) -> bool:
    """stage2_running → ready (전이 8). 후보가 있는 목록만 묶음 번호 1을 쓴다 (다-6)."""
    with engine.begin() as conn:
        moved = conn.execute(
            text(
                "UPDATE analysis_jobs SET status = 'ready', stage2_ended_at = now(), "
                "current_batch_no = (SELECT 1 FROM candidates WHERE analysis_job_id = :j "
                "AND list_kind = 'main' LIMIT 1), "
                "current_failed_batch_no = (SELECT 1 FROM candidates WHERE analysis_job_id = :j "
                "AND list_kind = 'parse_failed' LIMIT 1), "
                "updated_at = now() WHERE id = :j AND status = 'stage2_running'"
            ),
            {"j": job_id},
        ).rowcount
    return moved == 1


def finish_stage2_exhausted(engine: Engine, job_id: int) -> bool:
    """stage2_running → exhausted (전이 14). 후보가 0건일 때다."""
    with engine.begin() as conn:
        moved = conn.execute(
            text(
                "UPDATE analysis_jobs SET status = 'exhausted', stage2_ended_at = now(), "
                "updated_at = now() WHERE id = :j AND status = 'stage2_running'"
            ),
            {"j": job_id},
        ).rowcount
    return moved == 1


# ---- 다음 묶음 (04장 4.4, D-362 다-7) ----
def number_ahead(engine: Engine, job_id: int, batch_size: int, crop_bbox: list[int]) -> bool:
    """두 목록을 각각 "지금 보는 묶음보다 한 묶음 앞"까지 번호 매긴다. 하나라도 매겼으면 True다.

    FOR UPDATE는 이 트랜잭션이 끝날 때까지 작업 행을 잠근다. 같은 메시지가 두 번 와도 묶음이 겹치지 않는다.
    이미 한 묶음 앞서 있는 목록, 후보가 없는 목록(묶음 번호 NULL)은 건너뛴다.
    """
    with engine.begin() as conn:
        job = conn.execute(
            text(
                "SELECT status, current_batch_no, current_failed_batch_no "
                "FROM analysis_jobs WHERE id = :j FOR UPDATE"
            ),
            {"j": job_id},
        ).one()
        if job.status not in ("ready", "batch_running"):
            return False
        current = {"main": job.current_batch_no, "parse_failed": job.current_failed_batch_no}
        made = False
        for list_kind, batch_no in current.items():
            if batch_no is None:
                continue
            top = conn.execute(
                text(
                    "SELECT coalesce(max(batch_no), 0) FROM candidates "
                    "WHERE analysis_job_id = :j AND list_kind = :k"
                ),
                {"j": job_id, "k": list_kind},
            ).scalar_one()
            if top >= batch_no + 1:
                continue
            made |= number_next_batch(conn, job_id, list_kind, batch_size, crop_bbox)
    return made


def count_running_clips(engine: Engine, job_id: int) -> int:
    """그 작업에서 running에 남은 클립 행의 수. 앞선 처리가 만들다 멈춘 것이다."""
    with engine.connect() as conn:
        return conn.execute(
            text(
                "SELECT count(*) FROM candidate_clips c JOIN candidates d ON d.id = c.candidate_id "
                "WHERE d.analysis_job_id = :j AND c.status = 'running'"
            ),
            {"j": job_id},
        ).scalar_one()


def finish_batch(engine: Engine, job_id: int) -> bool:
    """batch_running → ready (전이 11). 두 목록의 지금 보는 묶음 클립이 모두 만들어졌을 때만 바뀐다."""
    with engine.begin() as conn:
        moved = conn.execute(
            text(
                "UPDATE analysis_jobs j SET status = 'ready', updated_at = now() "
                "WHERE j.id = :j AND j.status = 'batch_running' AND NOT EXISTS ("
                "SELECT 1 FROM candidate_clips c JOIN candidates d ON d.id = c.candidate_id "
                "WHERE d.analysis_job_id = j.id AND c.status IN ('pending', 'running') "
                "AND d.batch_no = CASE d.list_kind WHEN 'main' THEN j.current_batch_no "
                "ELSE j.current_failed_batch_no END)"
            ),
            {"j": job_id},
        ).rowcount
    return moved == 1
