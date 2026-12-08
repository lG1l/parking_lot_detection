"""후보 모두를 불러 점수·근거·순위를 점수 파일(scores.jsonl)에 쓴다 (D-344). 명령의 진입점이다.

실행 (pipeline/ 폴더에서. --env-file이 .env의 OPENAI_API_KEY를 환경변수로 넣어 준다):
    uv run --env-file .env python -m pipeline.vlm.score <영상> <입력 JSON> <candidates.jsonl> <출력 폴더>

형식이 틀린 응답은 오류 글을 붙여 다시 부르고, 끝내 실패한 후보는 파싱 실패 목록으로 보낸다 (D-93).
후보마다 호출 하나이고 여러 후보를 동시에 보낸다 (D-410).
후보를 하나씩 맡기고 끝에 모으는 묶음(ScoreRun)은 탐지 도중에 보내는 작업 경로도 쓴다 (D-436).
API 오류(한도 초과·서버 오류·연결 끊김·타임아웃)는 그 호출을 그 자리에서 다시 보낸다 (D-454).
그래도 실패하면 멈추고 점수 파일을 쓰지 않는다 (D-344 다-4).
답이 나온 후보는 끝나는 대로 답 파일(answers.jsonl)에 한 줄씩 덧붙인다. "저장된 답 쓰기"를 켜면
다시 돌 때 답이 있는 후보를 부르지 않는다 (D-363 라-12).
보내는 프레임은 비식별화하지 않은 원본 크롭이다 (불변 조건 3). 팀장의 OpenAI API로 보낸다.
"""

import json
import os
import sys
import threading
import time
from collections.abc import Callable, Iterable
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass

import openai

from pipeline.candidates.s1_base.crop import CropError
from pipeline.candidates.s1_base.inputs import InputError, load_input
from pipeline.candidates.s1_base.preview import video_size
from pipeline.candidates.s1_base.roi import RoiError, build_roi
from pipeline.timing import record
from pipeline.vlm.call import (
    KEY_ENV,
    CallError,
    FormatError,
    Send,
    has_photo,
    make_send,
    parse_score,
)
from pipeline.vlm.frames import CandidateFrames, iter_candidate_frames, load_clips
from pipeline.vlm.request import MODEL, build_request, with_format_error

# VLM 점수 형식 실패 시 최대 호출 수 (01장 1.6). 최초 호출을 포함한다
MAX_FORMAT_CALLS = 3

# VLM API 오류 시 최대 호출 수 (01장 1.6, D-454). 최초 호출을 포함하고, 보내는 호출 하나마다 센다
MAX_API_ERROR_CALLS = 3

# VLM 429 대기 시간 (01장 1.6, D-454). 초. 한도 초과(429)를 받았을 때만 다음 호출 전에 쉰다
RATE_LIMIT_WAIT_SEC = 180

# 다시 보내면 될 수 있는 API 오류 (D-454). 한도 초과(429), 서버 오류(5xx), 연결 끊김·타임아웃이다.
# 인증 실패(401)·요청 거절(400) 같은 그 밖의 4xx는 다시 보내도 같으므로 넣지 않는다
RESEND_ERRORS = (openai.RateLimitError, openai.InternalServerError, openai.APIConnectionError)

# 쉬는 함수. 초를 받는다. 테스트가 실제로 쉬지 않게 바꿔 넣는다
Sleep = Callable[[float], None]

# 동시에 보내는 후보 수 (D-410). 학교 API의 한도는 확인하지 않았다
MAX_CONCURRENT_CALLS = 12

# 점수 파일의 이름 (04장 4.8)
SCORES_NAME = "scores.jsonl"

# VLM 답 파일의 이름 (04장 4.8, D-363 라-12). 후보 하나가 끝날 때마다 한 줄을 덧붙인다
ANSWERS_NAME = "answers.jsonl"

# list_kind의 값 (04장 candidates)
LIST_MAIN = "main"  # 점수가 나온 후보군 목록
LIST_PARSE_FAILED = "parse_failed"  # 끝내 형식이 틀린 파싱 실패 목록

# 답 한 줄을 적은 뒤 부를 함수. 답 파일의 경로를 받는다 (AWS 모드의 워커가 버킷에 올리는 데 쓴다)
OnAnswer = Callable[[str], None]


@dataclass
class CandidateScore:
    score: int | None  # 끝내 실패하면 None. 0점을 주지 않는다 (D-93)
    reason: str | None
    calls: int  # 답을 받은 호출 수
    format_errors: int  # 그 가운데 형식 오류였던 수
    input_tokens: int = 0
    output_tokens: int = 0


def send_with_resend(request: dict, send: Send, sleep: Sleep, label: str = "") -> dict:
    """호출 하나를 보낸다. 다시 보내면 될 수 있는 API 오류면 그 자리에서 다시 보낸다 (D-454).

    "VLM API 오류 시 최대 호출 수"번째에도 오류면 그 오류를 그대로 올린다.
    """
    for attempt in range(1, MAX_API_ERROR_CALLS + 1):
        try:
            return send(request)
        except RESEND_ERRORS as e:
            if attempt == MAX_API_ERROR_CALLS:
                raise
            print(f"{label} · API 오류 {type(e).__name__} · {attempt + 1}번째로 다시 보낸다")
            # 한도 초과는 바로 다시 보내면 또 막히므로 쉰다. 다른 오류는 쉬지 않는다
            if isinstance(e, openai.RateLimitError):
                sleep(RATE_LIMIT_WAIT_SEC)


def score_candidate(
    request: dict, send: Send, label: str = "", sleep: Sleep = time.sleep
) -> CandidateScore:
    """후보 1개를 최대 호출 수까지 부른다. 호출마다 한 줄을 출력한다.

    calls는 답을 받은 호출만 센다. API 오류로 다시 보낸 것은 넣지 않는다 (D-454).
    """
    result = CandidateScore(None, None, 0, 0)
    current = request
    for call_number in range(1, MAX_FORMAT_CALLS + 1):
        response = send_with_resend(current, send, sleep, label)
        result.calls = call_number
        usage = response.get("usage") or {}
        result.input_tokens += usage.get("prompt_tokens") or 0
        result.output_tokens += usage.get("completion_tokens") or 0
        try:
            result.score, result.reason = parse_score(response)
        except FormatError as e:
            result.format_errors += 1
            print(f"{label} · 호출 {call_number} · 형식 오류: {e}")
            # 원래 요청에 붙인다. 가장 최근 오류 하나만 보내기 위해서다 (D-344 다-6)
            current = with_format_error(request, str(e))
            continue
        print(f"{label} · 호출 {call_number} · 점수 {result.score}")
        break
    return result


def read_answers(out_dir: str) -> dict[tuple[float, float], tuple[int | None, str | None]]:
    """답 파일을 읽어 (시작, 끝) → (점수, 근거)로 준다. 파일이 없으면 비어 있다."""
    path = os.path.join(out_dir, ANSWERS_NAME)
    if not os.path.isfile(path):
        return {}
    with open(path, encoding="utf-8") as f:
        rows = [json.loads(line) for line in f if line.strip()]
    return {(r["start_sec"], r["end_sec"]): (r["vlm_score"], r["reason"]) for r in rows}


def append_answer(out_dir: str, start_sec: float, end_sec: float, result: CandidateScore) -> str:
    """후보 하나의 답을 답 파일 끝에 한 줄로 덧붙이고 경로를 돌려준다."""
    path = os.path.join(out_dir, ANSWERS_NAME)
    row = {
        "start_sec": start_sec,
        "end_sec": end_sec,
        "vlm_score": result.score,
        "reason": result.reason,
    }
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(row, ensure_ascii=False) + "\n")
    return path


class ScoreRun:
    """후보를 하나씩 맡아 VLM 스레드에서 부르고, 끝에 번호순 결과를 모아 준다 (D-410, D-436).

    맡기기(submit)는 후보가 생기는 대로 부르고, 모으기(collect)는 다 맡긴 뒤 한 번 부른다.
    답은 호출이 끝나는 대로 답 파일에 적는다. 그래서 답 파일의 줄 순서는 끝난 순서다.
    use_saved가 참이면 답 파일에 답이 있는 후보는 부르지 않고 그 답을 쓴다.
    거짓이면 앞선 실행의 답 파일을 지우고 모두 부른다 (지난 답이 섞이지 않게).
    """

    def __init__(
        self,
        send: Send,
        out_dir: str,
        on_answer: OnAnswer | None = None,
        use_saved: bool = False,
        total: int | None = None,
    ):
        os.makedirs(out_dir, exist_ok=True)
        self._send = send
        self._out_dir = out_dir
        self._on_answer = on_answer
        self._total = total  # 전체 후보 수. 탐지 도중에 맡길 때는 몰라서 None이다
        self._saved = read_answers(out_dir) if use_saved else {}
        if self._saved:
            print(f"저장된 답 {len(self._saved)}개를 읽었다. 구간이 같은 후보는 부르지 않는다")
        if not use_saved and os.path.isfile(os.path.join(out_dir, ANSWERS_NAME)):
            os.remove(os.path.join(out_dir, ANSWERS_NAME))
        self._pool = ThreadPoolExecutor(max_workers=MAX_CONCURRENT_CALLS)
        # 끝나지 않은 후보 수의 상한. 맡긴 후보가 원본 크롭이나 요청을 쥐므로 끝을 둔다 (D-436 결정 3)
        self._slots = threading.Semaphore(MAX_CONCURRENT_CALLS)
        # 답 적기와 on_answer를 한 번에 하나만 한다. 늦게 시작한 올리기가 새 파일을 옛 파일로 덮지 않게
        self._write_lock = threading.Lock()
        self._items: list[
            tuple[int, CandidateScore | Future]
        ] = []  # (후보 번호, 저장된 답 또는 호출)

    def has_saved(self, start_sec: float, end_sec: float) -> bool:
        """이 구간의 답이 저장돼 있어 부르지 않을 후보인가."""
        return (start_sec, end_sec) in self._saved

    def _name(self, number: int) -> str:
        return f"후보 {number}" if self._total is None else f"후보 {number}/{self._total}"

    def submit(
        self,
        number: int,
        start_sec: float,
        end_sec: float,
        frame_count: int,
        make_request: Callable[[], dict],
        path: str | None = None,
    ) -> None:
        """후보 하나를 맡긴다. make_request는 VLM 스레드에서 불린다.

        path는 프레임을 꺼낸 경로다. 처리 시간 기록의 요청 만들기 줄에만 쓴다 (D-449).

        끝나지 않은 후보가 상한이면 하나가 끝날 때까지 기다린다.
        이 묶음은 make_request를 쥐지 않는다. 호출이 끝나면 요청과 그 안의 프레임이 놓인다.
        """
        if self.has_saved(start_sec, end_sec):
            self._items.append((number, CandidateScore(*self._saved[(start_sec, end_sec)], 0, 0)))
            return
        label = f"{self._name(number)} · {start_sec:g}~{end_sec:g}초 · 판정 프레임 {frame_count}장"
        with record.span("vlm.slot_wait", cand=number):
            self._slots.acquire()
        future = self._pool.submit(
            self._call, number, start_sec, end_sec, label, make_request, path
        )
        self._items.append((number, future))

    def _call(
        self,
        number: int,
        start_sec: float,
        end_sec: float,
        label: str,
        make_request: Callable[[], dict],
        path: str | None,
    ) -> CandidateScore:
        """VLM 스레드에서 돈다: 요청 만들기 → 호출 → 답 한 줄 적기."""
        try:
            request_keys = {"cand": number} if path is None else {"cand": number, "path": path}
            with record.span("vlm.request", **request_keys):
                request = make_request()
            with record.span("vlm.call", cand=number):
                result = score_candidate(request, self._send, label)
            # 다른 후보의 답 적기를 기다린 시간도 여기에 든다
            with record.span("vlm.write", cand=number), self._write_lock:
                answers_path = append_answer(self._out_dir, start_sec, end_sec, result)
                if self._on_answer is not None:
                    self._on_answer(answers_path)
            return result
        finally:
            self._slots.release()

    def close(self) -> None:
        """맡긴 호출이 모두 끝나 답이 적힐 때까지 기다린다. 오류는 올리지 않는다."""
        self._pool.shutdown(wait=True)

    def collect(self) -> list[CandidateScore]:
        """모두 끝나기를 기다려 번호순 결과를 준다.

        오류가 난 후보가 있으면 나머지 후보의 답이 적힌 뒤에 첫 오류(번호순)를 올린다.
        """
        self.close()
        results = []
        first_error = None
        for number, item in self._items:
            if isinstance(item, CandidateScore):
                results.append(item)
                continue
            try:
                results.append(item.result())
            except Exception as e:  # noqa: BLE001 - 종류를 가리지 않고 모은 뒤 그대로 다시 올린다
                kind = "API 오류" if isinstance(e, openai.APIError) else "오류"
                print(f"{self._name(number)} · {kind}: {type(e).__name__}")
                first_error = first_error or e
        if first_error is not None:
            raise first_error
        return results


def score_candidates(
    candidates: Iterable[CandidateFrames],
    total: int,
    to_request: Callable[[CandidateFrames], dict],
    send: Send,
    out_dir: str,
    on_answer: OnAnswer | None = None,
    use_saved: bool = False,
) -> list[CandidateScore]:
    """후보를 동시에 부르고 번호순 결과를 준다 (D-363 라-12, D-410). 답은 끝나는 대로 적힌다 (D-436).

    use_saved와 오류 처리는 ScoreRun 그대로다.
    """
    run = ScoreRun(send, out_dir, on_answer, use_saved, total)
    try:
        for candidate in candidates:
            # 요청은 여기서 만든다. 후보가 영상을 읽는 발생기에서 오므로 영상은 이 스레드 하나만 읽는다
            saved = run.has_saved(candidate.start_sec, candidate.end_sec)
            request = None if saved else to_request(candidate)
            run.submit(
                candidate.number,
                candidate.start_sec,
                candidate.end_sec,
                len(candidate.frames),
                lambda request=request: request,
            )
    finally:
        # 후보를 읽다 오류가 나도 이미 맡긴 호출의 답은 적히게 한다
        run.close()
    return run.collect()


def rank_scores(
    clips: list[tuple[float, float]], scores: list[tuple[int | None, str | None]]
) -> list[dict]:
    """후보마다 점수 파일의 한 줄을 만든다. 돌려주는 순서는 후보 번호순 그대로다.

    후보군 목록은 점수 내림차순이고 동점은 start_sec 오름차순이다 (D-344 다-3, D-375).
    파싱 실패 목록은 start_sec 오름차순이다 (D-177).
    """
    rows = []
    for (start, end), (score, reason) in zip(clips, scores):
        kind = LIST_PARSE_FAILED if score is None else LIST_MAIN
        rows.append(
            {
                "start_sec": start,
                "end_sec": end,
                "vlm_score": score,
                "list_kind": kind,
                "rank": 0,
                "reason": reason,
            }
        )
    main = [r for r in rows if r["list_kind"] == LIST_MAIN]
    failed = [r for r in rows if r["list_kind"] == LIST_PARSE_FAILED]
    main.sort(key=lambda r: (-r["vlm_score"], r["start_sec"]))
    failed.sort(key=lambda r: r["start_sec"])
    for ordered in (main, failed):
        for rank, row in enumerate(ordered, start=1):
            row["rank"] = rank
    return rows


def write_scores(out_dir: str, rows: list[dict]) -> str:
    """점수 파일을 쓰고 경로를 돌려준다. 후보가 없어도 빈 파일을 쓴다."""
    os.makedirs(out_dir, exist_ok=True)
    path = os.path.join(out_dir, SCORES_NAME)
    with open(path, "w", encoding="utf-8") as f:
        f.writelines(json.dumps(row, ensure_ascii=False) + "\n" for row in rows)
    return path


def check_no_empty(video_path: str, input_path: str, candidates_path: str) -> None:
    """프레임이 빈 후보가 있으면 CallError를 낸다 (D-344 다-8).

    호출을 시작하기 전에 영상을 한 번 더 읽는다. 중간에 멈추면 그때까지 쓴 호출이 버려지기 때문이다.
    """
    empty = [
        candidate.number
        for candidate in iter_candidate_frames(video_path, input_path, candidates_path)
        if not candidate.frames
    ]
    if empty:
        raise CallError(
            f"프레임이 없는 후보가 있다 (영상이 클립 시작보다 먼저 끝났다): 후보 {empty}"
        )


def print_lists(rows: list[dict]) -> None:
    """후보군 목록과 파싱 실패 목록을 순위순으로 출력한다."""
    numbered = list(enumerate(rows, start=1))  # (후보 번호, 줄)
    for title, kind in (("후보군 목록", LIST_MAIN), ("파싱 실패 목록", LIST_PARSE_FAILED)):
        picked = sorted(
            (p for p in numbered if p[1]["list_kind"] == kind), key=lambda p: p[1]["rank"]
        )
        print(f"\n[{title}] {len(picked)}개")
        for number, row in picked:
            line = f"  {row['rank']}위 · 후보 {number} · {row['start_sec']:g}~{row['end_sec']:g}초"
            if kind == LIST_MAIN:
                line += f" · 점수 {row['vlm_score']} · 근거: {row['reason']}"
            print(line)


def write_ranked(
    clips: list[tuple[float, float]], results: list[CandidateScore], out_dir: str
) -> None:
    """번호순 결과에 순위를 매겨 점수 파일을 쓰고, 두 목록과 호출 수를 출력한다."""
    rows = rank_scores(clips, [(r.score, r.reason) for r in results])
    path = write_scores(out_dir, rows)
    print_lists(rows)
    print(
        f"\n호출 {sum(r.calls for r in results)}회"
        f" (형식 오류 {sum(r.format_errors for r in results)}회)"
        f" · 토큰: 입력 {sum(r.input_tokens for r in results)}"
        f" · 출력 {sum(r.output_tokens for r in results)}"
    )
    print(f"점수 파일 → {path}")


def run_score(
    video_path: str,
    input_path: str,
    candidates_path: str,
    out_dir: str,
    on_answer: OnAnswer | None = None,
    use_saved: bool = False,
) -> None:
    # 후보 목록과 키는 영상을 읽기 전에 본다. 틀린 입력으로 API를 부르지 않기 위해서다
    clips = load_clips(candidates_path)
    if not clips:
        print(f"후보가 없다. 빈 점수 파일을 쓴다 → {write_scores(out_dir, [])}")
        return
    key = os.environ.get(KEY_ENV)
    if not key:
        raise CallError(
            f"{KEY_ENV}가 없다. pipeline/.env에 넣고 'uv run --env-file .env …'로 실행한다"
        )

    width, height = video_size(video_path)
    data = load_input(input_path, width, height)
    crop_rect = build_roi(data, (width, height)).crop.rect
    check_no_empty(video_path, input_path, candidates_path)
    if has_photo(input_path):
        print("파손 사진은 아직 넣지 않는다")

    send = make_send(key)

    print(f"모델: {MODEL} · 후보 {len(clips)}개")
    results = score_candidates(
        iter_candidate_frames(video_path, input_path, candidates_path),
        len(clips),
        lambda candidate: build_request(candidate, data, crop_rect),
        send,
        out_dir,
        on_answer,
        use_saved,
    )

    write_ranked(clips, results, out_dir)


if __name__ == "__main__":
    if len(sys.argv) != 5:
        print(
            "사용법: python -m pipeline.vlm.score <영상> <입력 JSON> <candidates.jsonl> <출력 폴더>"
        )
        sys.exit(2)
    try:
        run_score(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4])
    except (CallError, InputError, CropError, RoiError, FileNotFoundError) as e:
        print(f"오류: {e}")
        sys.exit(1)
    except openai.APIError as e:
        # 인증 실패·요청 거절과, 다시 보내도 실패한 한도·서버 장애·타임아웃이 여기로 온다 (D-454)
        print(f"오류: API 호출 실패 — {type(e).__name__}: {e}")
        sys.exit(1)
