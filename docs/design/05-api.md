# 05. API 명세

> **D-204(2026-11-01, 팀장): 관리자 주도 흐름으로 바꾼다. 4·5번을 없애고, 6·7·16번은 쿠키 인증 관리자 전용으로 바꾸며, 21·22·23번을 더한다. 주소와 필드 이름은 👤 팀원 2가 정한다.**
>
> **D-210(2026-11-01, 팀장): 피해자 계정이 끝 상태에서 사건 지점 시간만 보는 25번을 더한다.**

> **D-111: 보류·목록 이동은 종료나 다음 묶음 처리가 아니다. 기존 작업을 유지한 채 새 영상 접수를 허용하며 재진입 시 최신 상태를 조회한다. 분석 정지·재개 API는 두지 않는다.**

> **D-221(2026-11-03, 팀장): 10번 `detections`에 `polygon`을 더한다. 11번은 바뀌지 않는다.**

> **D-245·D-246(2026-11-12): 12번 SQL 예시에서 `judged_at_sec`를 뺐다. 응답에 쓰지 않던 값이고, `candidates`에서 없어질 칸이다. 응답 형식은 바뀌지 않는다. `start_sec`·`end_sec`는 `candidates`에서 읽는다 (D-280).**

> **D-290(2026-11-15): 채팅 API 29~33번을 5.12에 더한다. 초안이다.**

> 마지막 수정: 2026-11-15
> 표시: 🔐 멘토 승인 필요
>
> 5.2의 엔드포인트 21개를 모두 썼다. 근거가 되는 결정은 **모두 확정**이다(2026-10-09, D-135). **D-36은 D-65로, D-49의 수정 허용 구간은 D-66으로, D-34는 D-98로 대체됐다.** 14·15번과 새 17번은 D-80(여러 장면 고정, [확인 끝내기])에 맞춰 바뀌었다. 이 장을 전제로 백엔드·프론트 구현을 시작한다. 정리된 항목은 [5.10](#510-이-장에서-정리된-항목)에 모아 두었다. 프론트에서 화면·기능 요구사항을 뽑을 때는 [5.11](#511-전체-그림)의 요약부터 본다.

> **D-67~D-75(2026-09-27, 팀장)를 반영했다.** 11번은 입력이 항상 1단계 뒤에 들어오므로 저장하면 곧바로 2단계 작업을 넣고 GPU를 켠다(D-81). 요청은 탐지 상황·텍스트 설명·사진 키가 더해진 `schema_version` 4이고, 사진은 새 18번이 주는 presigned URL로 올린다(D-83). 9번은 입력을 마치고 2단계를 기다릴 때도 `queue_ahead`를 준다(D-81). 12·13번은 `current_batch_no`로 지금 보여줄 묶음을 가린다(D-82). D-81·D-82는 확정이다(2026-10-09). 입력 버전 4와 사진 저장 방식은 D-92를 따른다.

> **D-93·D-98(2026-10-06, 팀장)을 반영했다.** 11번 요청은 내 차 바닥 네 모서리와 파손 변이 더해진 `schema_version` 5다(D-34 대체). 12·13번은 `list`로 후보군·파싱 실패 목록을 가리고, 응답의 `lists`에 두 목록의 마지막 묶음·남은 후보 수·다 넘겼는지를 함께 준다. `exhausted`는 두 목록을 모두 다 넘겼을 때다. 형식과 규칙은 D-99다(확정, 2026-10-09).

## 5.1 공통 규칙

**주소**

- 모든 API는 `/api/`로 시작한다. 프론트와 같은 출처라 프론트는 상대경로로 부른다. (D-11)
- 업로드 뒤의 API는 `/api/videos/{video_id}/...` 모양이다. 프론트는 `case_id`와 `video_id`만 안다. `job_id`(`analysis_jobs.id`)는 SQS·워커 안에서만 쓴다. (D-39)

**인증**

| 대상 | 방법 | 실패 |
|---|---|---|
| 로그인(1번)·가입(35·36번)·비밀번호 재설정 시작(38번)을 뺀 모든 API | 세션 쿠키 (D-30) | 401 `UNAUTHENTICATED` |

- **역할**: 계정은 관리자·피해자 두 종류이고, API마다 부를 수 있는 역할이 정해져 있다 (5.2, [08장 8.7](08-auth.md#87-다른-사건-접근과-역할-차단)). 맞지 않으면 403 `ROLE_NOT_ALLOWED`다 (D-204).
- `/api/videos/{video_id}/...`는 요청마다 영상의 사건(`videos.case_id` → `cases`)에 로그인한 계정이 묶여 있는지 확인한다. 아니면 없는 영상과 똑같이 404 `VIDEO_NOT_FOUND`를 돌려준다. `video_id`는 순서대로 매기는 번호라 추측할 수 있기 때문이다 (D-39, D-204).
- **안내 동의**: 12·13·14·15·17번은 해당 영상에 `agreed_at`이 30분 안인 `viewing_agreements` 행이 있어야 처리한다. 없으면 403 `SUPERVISION_AGREEMENT_REQUIRED`다. 받은 화면은 안내창을 다시 띄우고, 동의 뒤 같은 요청을 다시 보낸다 (D-204, D-205).

**요청·응답 값**

- 요청과 성공 응답 본문은 JSON 객체 그대로다. `{"data": ...}` 같은 감싸기는 하지 않는다.
- 원본 시간은 영상 시작부터의 초(`double`)다. 이름은 `_sec`로 끝난다. (04장 4.7)
- 좌표는 원본 해상도 기준 픽셀 정수 배열 `[x1, y1, x2, y2]`다. (04장)
- 시각은 시간대가 붙은 ISO 8601 문자열이다. 예: `"2026-09-18T14:03:00+09:00"`

**에러 응답** (D-38)

실패하면 HTTP 상태 번호와 함께 항상 아래 모양을 돌려준다.

```json
{"error": {"code": "VIDEO_NOT_FOUND", "message": "video 17 not found"}}
```

| 키 | 뜻 |
|---|---|
| `code` | 대문자 스네이크 표기의 영문 코드. **프론트는 이 값으로만 경우를 나눈다.** 한 번 정한 코드는 바꾸지 않는다 |
| `message` | 개발자용 영문 설명. 언제든 바뀔 수 있으며 프론트는 비교하지 않는다 |

- 사용자에게 보여줄 한국어 문구는 07장에 `code`별로 있다.
- FastAPI의 `HTTPException`과 입력 검증 실패(`RequestValidationError`)도 예외 처리기에서 이 모양으로 바꾼다.

공통 코드:

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 401 | `UNAUTHENTICATED` | 세션 쿠키가 없거나 만료됨 | 로그인 화면으로 |
| 403 | `ROLE_NOT_ALLOWED` | 계정 역할로는 부를 수 없는 API | 역할에 맞는 첫 화면으로 |
| 403 | `SUPERVISION_AGREEMENT_REQUIRED` | 관리·감독 안내 동의 없이 열람 API를 부름 | 안내창을 띄운다 |
| 404 | `VIDEO_NOT_FOUND` | 영상이 없거나 다른 사건의 영상 | 목록으로 |
| 409 | `INVALID_STATE` | 지금 분석 상태(04장 4.3)에서는 할 수 없는 요청. `message`에 현재 상태를 적는다 | 상태를 다시 조회해 화면을 새로 그린다 |
| 422 | `VALIDATION_FAILED` | 요청 값이 규칙에 어긋남. `message`에 어느 값인지 적는다 | 입력을 다시 받는다 |
| 500 | `INTERNAL_ERROR` | 서버 오류 | 잠시 후 다시 시도 안내 |

- 화면이 따로 안내해야 하는 경우는 엔드포인트별 코드를 더한다. 예: 파일 형식의 `UNSUPPORTED_FILE_TYPE`·`FILE_TOO_LARGE`, 로그인의 `LOGIN_FAILED`. 사건·업로드 코드는 5.4에 모아 두었다. 원본 파기 뒤 [다음]을 막는 `RAW_EXPIRED`(13번, D-52)와 마스킹본 파기 뒤 열람을 막는 `MASKED_EXPIRED`(10·12·14·15번, D-57, D-64, D-92)도 여기에 속한다.
- 409는 되도록 `INVALID_STATE` 하나로 둔다. 대부분 상태가 이미 바뀐 경우라, 프론트는 다시 조회하기만 하면 맞는 화면이 나온다.

**presigned URL** (D-41)

| 용도 | 유효 시간 | 발급 시점 | 만료되면 |
|---|---|---|---|
| 업로드용 (원본 버킷 PUT) | 01장 1.6 (15분) | 업로드 URL 발급 API. 관리자가 [업로드]를 누를 때 | 관리자가 다시 [업로드]를 눌러 6번부터 부른다 |
| 재생용 (마스킹본 버킷 GET) | 01장 1.6 (15분) | URL이 들어가는 조회 API(5.2의 10·12·15번: 정지 장면, 후보 묶음, 고정된 사건 지점)를 **부를 때마다 새로 서명** | 재생하려 할 때 S3가 403을 준다. 프론트가 같은 조회 API를 다시 불러 새 URL로 이어 재생한다 |

- URL은 DB에 저장하지 않는다. 서명은 백엔드 안에서 하는 계산이라 AWS 호출도 비용도 없다.
- 재생 URL 재발급 전용 API는 두지 않는다. 만료(S3 403)되면 원래 조회 API를 다시 부른다.
- URL 자체의 만료 시각은 응답에 넣지 않는다. 영상 보관기한 `view_expires_at`은 별도 값이며 8·9번에서 제공한다. 프론트는 시각을 계산하지 않고 403이 나면 다시 조회하기만 한다. 서명 자격 증명 교체로 일찍 만료되는 경우(D-41)도 같은 처리로 해결된다.
- **재생 URL의 유효 시간은 15분과 열람기한(`view_expires_at`)까지 남은 시간 중 짧은 쪽이다** (D-92). 기한 뒤까지 재생되는 URL을 주지 않기 위해서다. 이미 내려받은 바이트를 회수한다는 뜻은 아니다.

**기록을 남기는 API** (D-53)

개인영상정보에 닿는 요청은 성공했을 때 `access_logs`에 한 행씩 남긴다(04장 `access_logs`). 표준 개인정보 보호지침 제44조⑤·제42조가 요구하는 **법정 기록**이므로 끄는 설정을 두지 않는다.

| 엔드포인트 | `action` | 함께 남기는 것 |
|---|---|---|
| 1. 로그인 | `login` | `user_id`, `requested_ip` |
| 24. 초대 전 피해자 확인 | `lookup_invitee` | `user_id`, `requested_ip` |
| 21. 사건 생성·피해자 초대 | `create_case` | `user_id`, `requested_ip` |
| 26. 사건 초대 수락 | `accept_case` | `user_id`, `requested_ip` |
| 23. 관리·감독 안내 동의 | `agree_viewing` | `user_id`, `video_id`, `requested_ip` |
| 10. 정지 장면 조회 | `view_still` | `user_id`, `video_id`, `requested_ip` |
| 12·14·15. 재생 URL이 들어가는 조회·고정 | `view_clip` | `user_id`, `video_id`, `requested_ip` |
| 14. 사건 지점 고정 | `pin_incident` | `user_id`, `video_id`, `requested_ip` |
| 25. 사건 지점 시간 조회 | `view_incident_times` | `user_id`, `video_id`, `requested_ip` |
| (API 아님) 원본 파기 주기 작업 | `delete_raw` | `video_id`. `user_id`·`requested_ip`는 비어 있다 (D-52) |
| (API 아님) 마스킹본·분석 결과 파기 주기 작업 | `delete_masked` | `video_id`. `user_id`·`requested_ip`는 비어 있다 (D-57) |

- **재생 URL을 발급할 때마다 남는다.** 같은 클립을 다시 보면 행이 또 생긴다. 재생 URL은 부를 때마다 새로 서명하므로(D-41) 발급 = 열람으로 본다.
- 기록 쓰기가 실패해도 API는 성공으로 답한다. 남기지 못한 것을 서버 로그에 남긴다. 기록 때문에 열람이 막히면 사용자가 더 손해다.
- 실패한 요청(401·404 등)은 남기지 않는다. 남길 열람이 일어나지 않았기 때문이다.

**서버 로그에 남기지 않는 것** (D-78)

`access_logs`와 별개로, API 서버가 파일·콘솔에 쓰는 로그(접근 로그, 오류 로그)에는 비밀 값과 개인정보를 남기지 않는다. 자세한 규칙은 [08장 8.10](08-auth.md#810-열람-기록-남기기)에 있다.

- 요청·응답 본문을 로그에 쓰지 않는다 (비밀번호, presigned URL)
- 쿠키·`Authorization` 헤더를 쓰지 않는다

**파기와 API의 관계** (D-52, D-57, D-64, D-80)

이용 기한은 **`upload_completed_at` + 30일 하나뿐**이고, **어느 API도 이용 기한을 미루지 않는다.** 사용자의 조작을 세는 값(`last_activity_at`)은 쓰지 않는다 (D-64).

| 이용 차단 시점 | 파기 대상 (실제 삭제는 D-136·D-142) | API에 미치는 영향 |
|---|---|---|
| `upload_completed_at` + 30일 | 세 버킷의 `videos/{video_id}/` 전체 (원본, 트랙, 정지 장면, 모든 후보 클립) | 10·12·14·15번이 409 `MASKED_EXPIRED`, 11·13·18·19번이 409 `RAW_EXPIRED` |

- **열람기한(`view_expires_at`)이 지나면 파기 작업이 아직 돌지 않았어도 막는다** (D-92). 10·12·14·15번은 새 재생 URL을 주지 않고 409 `MASKED_EXPIRED`, 11·13·18·19번은 409 `RAW_EXPIRED`다.
- 파기는 `analysis_jobs.status`를 바꾸지 않는다. 그래서 9번이 `raw_deleted`·`masked_deleted`를 따로 내려준다 (5.5).
- **끝 상태(`finished`·`exhausted`·`failed`)가 돼도 지우지 않는다.** 사용자가 여러 장면을 고정할 수 있어, 30일까지는 정지 장면과 고정한 사건 지점을 볼 수 있다. 일반 후보 묶음 조회는 `ready`·`batch_running`에서만 허용한다(12번, D-80).

**SQS에 작업을 넣는 API** (7·11·13·19·41번, D-471)

작업을 SQS에 넣는 API는 모두 아래 순서를 따른다.

```
트랜잭션 시작
  DB 쓰기 (상태 변경, 행 생성 등)
커밋
SQS SendMessage  → 실패하면 500 INTERNAL_ERROR. DB는 커밋된 채로 두고 D-56 재전송이 다시 넣는다
GPU EC2 켜기 요청
```

- **커밋한 뒤에 넣는 이유는 워커가 바뀐 상태를 읽게 하기 위해서다.** 커밋 전에 넣으면 GPU가 켜져 있을 때 워커가 메시지를 먼저 받아 바뀌기 전 상태를 읽고, "맡을 상태가 아니다"로 보고 메시지를 지운다. 그러면 작업이 D-56 재전송(10분)까지 멈춘다 (D-471).
- **"DB에는 작업이 있는데 SQS에는 메시지가 없는" 상태는 D-56이 고친다.** 넣기에 실패하거나 넣기 전에 서버가 죽으면 그 상태가 되고, 10분 뒤 재전송이 다시 넣는다. `ready`에서 넣는 `next_batch`는 D-56 대상이 아니지만 사용자가 [다음]을 누르면 13번이 다시 넣는다 (D-99).
- **GPU 켜기가 거부되거나 실패해도 API는 성공으로 답한다.** 작업은 이미 SQS에 들어갔고, 백엔드의 5초 주기 점검이 "작업은 있는데 GPU가 꺼져 있음"을 찾아 다시 켠다 (D-42). 사용자에게는 대기 시간이 조금 늘어나는 것 말고 달라지는 것이 없다.

## 5.2 엔드포인트 목록

인증 방법은 5.1의 표를 따른다. "전이"는 04장 4.3 전이 표의 번호다.

**계정** (세션 쿠키. 1·35·36·38은 로그인 전에 부른다. 계정은 가입 화면이나 스크립트로 만든다, D-356)

| # | 메서드·주소 | 하는 일 | 관련 |
|---|---|---|---|
| 1 | `POST /api/auth/login` | 로그인. 세션 쿠키를 내려준다 | D-30 |
| 2 | `POST /api/auth/logout` | 로그아웃. `sessions` 행을 지운다 | D-30 |
| 3 | `GET /api/auth/me` | 지금 로그인한 사용자. 프론트가 처음 열릴 때 로그인 여부를 확인한다 | |
| 35 | `POST /api/auth/signup/start` | 가입 시작. 입력을 검사·보관하고 카카오 인증 주소를 돌려준다 | D-356 |
| 36 | `GET /api/auth/kakao/callback` | 카카오가 돌려보내는 주소. 가입이면 계정을 만들고, 비밀번호 바꾸기면 그 계정으로 다시 로그인시킨다 | D-356, D-357 |
| 37 | `PUT /api/auth/password` | 새 비밀번호 저장. 카카오 재인증 뒤 10분 안에만 받는다 | D-357 |
| 38 | `POST /api/auth/password-reset/start` | 비밀번호 바꾸기·재설정 시작. 카카오 인증 주소를 돌려준다 | D-357 |

**사건** (세션 쿠키)

| # | 메서드·주소 | 하는 일 | 역할 | 관련 |
|---|---|---|---|---|
| 24 | `GET /api/users/lookup?login_id=` | 초대할 피해자 확인. 아이디와 가린 이름 | 관리자 | D-206 |
| 21 | `POST /api/cases` | 피해자 계정을 초대해 사건을 만든다. 피해자가 26번으로 수락해야 묶인다 | 관리자 | D-204, D-233 |
| 22 | `GET /api/cases` | 내가 묶이거나 초대받은 사건 목록. 수락 여부 포함. 내가 삭제한 사건은 뺀다 | 두 계정 | D-204, D-233, D-239 |
| 26 | `POST /api/cases/{case_id}/accept` | 사건 초대 수락 | 피해자 | D-233 |
| 27 | `PATCH /api/cases/{case_id}` | 사건 이름 수정. 내 쪽 이름만 바꾼다 | 두 계정 | D-237, D-240 |
| 28 | `DELETE /api/cases/{case_id}` | 사건 삭제. 내 쪽에서만 숨긴다 | 두 계정 | D-237, D-239 |

**업로드** (관리자, 세션 쿠키. 자기 사건만)

| # | 메서드·주소 | 하는 일 | 관련 |
|---|---|---|---|
| 6 | `POST /api/cases/{case_id}/uploads/presign` | 위탁계약 동의, 파일 이름·크기(5GB, 확장자)를 검사하고 업로드용 presigned URL을 발급한다. `videos` 행 생성. **GPU는 켜지 않는다** | D-18, D-22, D-41, D-43, D-62, D-147, D-204 |
| 16 | `POST /api/videos/{video_id}/upload/warmup` | GPU EC2 켜기. 브라우저가 업로드 **남은 예상 시간이 임계(기본 3분) 이하**가 될 때 1회 부른다 | D-62 |
| 7 | `POST /api/videos/{video_id}/upload/complete` | 업로드 완료 알림. `analysis_jobs` 행을 만들고(`queued`) 1단계 작업을 SQS에 넣는다 | 전이 1 |

**영상과 분석** (세션 쿠키. 요청마다 사건 소속을 확인하고 다른 사건의 영상은 404. 피해자는 수락 전 사건의 영상도 404. 내가 삭제한 사건의 영상도 404. 역할은 아래 표)

| 역할 | API |
|---|---|
| 두 계정 | 8·9·25. 피해자에게는 8·9번의 진행도와 25번의 사건 지점 시간만 준다 |
| 피해자 | 10(관리자 검수 뒤)·18·11 |
| 관리자 | 10·41 (정지 장면 검수), 23·12·13·14·15·20·17·19 |

| # | 메서드·주소 | 하는 일 | 관련 |
|---|---|---|---|
| 8 | `GET /api/videos` | 내 영상 목록과 각 상태 | |
| 9 | `GET /api/videos/{video_id}` | 상태 한 건. **화면이 주기적으로 조회하는 대상**이다. "앞에 N건", 입력을 마쳤는지(`input_done`) 포함 | 4.5, U-18, D-47, D-49 |
| 10 | `GET /api/videos/{video_id}/still` | 정지 장면(원본 영상 시작 장면 1장, 1단계에서 만들어 둔 것)과 재생용 URL (5.6). 피해자는 관리자 검수가 끝난 뒤(`stage1_done`부터)만 | D-41, D-48, D-459 |
| 41 | `POST /api/videos/{video_id}/still/review` | 관리자의 정지 장면 검수. [이상 없음]이거나, 비식별화가 빠진 곳에 그린 박스 (5.6) | 전이 17·18, D-459, D-460 |
| 18 | `POST /api/videos/{video_id}/input/photo` | 파손 사진 업로드용 presigned URL 발급. 사진을 넣을 때만 11번 전에 부른다 (5.7) | D-41, D-83 |
| 11 | `PUT /api/videos/{video_id}/input` | 차량·파손 부위 입력 저장. **한 번만 받는다** — 두 번째 요청은 409다. 저장하면 2단계 작업을 넣고 GPU를 켠다 (5.7) | 전이 7, D-25, D-65, D-66, D-83, D-98, D-99 |
| 23 | `POST /api/videos/{video_id}/viewing-agreement` | 열람 화면에 들어갈 때 관리·감독 안내에 동의한다. 동의할 때마다 1행 더한다 | D-204 |
| 12 | `GET /api/videos/{video_id}/batch` | 한 목록(`?list=`)의 묶음 후보 클립과 재생용 URL, 두 목록의 남은 후보 수. `?batch_no=`로 이전 묶음 | D-37, D-41, D-79, D-82, D-93, D-99 |
| 13 | `POST /api/videos/{video_id}/batch/next` | [다음] = 한 목록의 묶음 전체 "못 찾음" | 전이 10·12, D-37, D-82, D-99 |
| 14 | `POST /api/videos/{video_id}/pin` | 사건 지점 고정. 여러 개 가능, 상태는 바뀌지 않는다 | D-35, D-79, D-80 |
| 15 | `GET /api/videos/{video_id}/pin` | 고정된 사건 지점 목록과 재생용 URL, 원본 기준 시작·끝 시간 | D-32, D-80 |
| 25 | `GET /api/videos/{video_id}/incident-times` | 고정된 사건 지점의 원본 기준 시작·끝 시간만. 재생 URL은 없고, 끝 상태에서만 값이 있다 | D-210 |
| 20 | `DELETE /api/videos/{video_id}/pin/{candidate_clip_id}` | 사건 지점 고정 해제. [확인 끝내기] 전까지만 | D-181 |
| 17 | `POST /api/videos/{video_id}/finish` | [확인 끝내기]. 후보 확인을 끝낸다 | 전이 9·15, D-80 |
| 19 | `POST /api/videos/{video_id}/retry` | [분석 다시 시도]. `failed` 작업을 실패한 단계로 되돌리고 SQS에 넣는다. 작업당 3번까지 (5.5) | 전이 16, D-112 |

- 피해자 계정이 영상을 올리는 API는 없다. 업로드는 6·7·16번뿐이고 관리자 계정만 부른다 (D-204).
- 4·5번은 D-204로 없앴다. 다른 번호를 밀지 않으려고 비워 둔다.
- 16번은 번호만 뒤에 붙었고 부르는 순서는 6번과 7번 사이다. 기존 번호를 밀지 않으려고 이렇게 뒀다.
- 고정 해제는 20번이다 (D-181). 번호는 끝에 붙었고, 14번 뒤에 부른다.
- 17번은 16번 뒤에 새로 더해 번호가 끝에 붙었다. 18번도 같은 이유로 끝에 붙었고, 부르는 순서는 10번과 11번 사이다. 19번도 끝에 붙었고, 9번이 `failed`와 `can_retry: true`를 줄 때만 부른다.
- 25번도 끝에 붙었다. 피해자 계정이 15번 대신 부른다.
- 26번도 끝에 붙었다.

**채팅** (세션 쿠키. 두 계정 모두 부른다. 수락한 사건이 있는 두 계정 사이만 된다, D-287. 초안, 5.12)

| # | 메서드·주소 | 하는 일 | 관련 |
|---|---|---|---|
| 29 | `GET /api/chats` | 대화 목록. 상대별 마지막 메시지와 안 읽은 수, 전체 합 | D-285, D-289 |
| 30 | `GET /api/chats/{peer_user_id}/messages` | 메시지 조회. 최근 50개, `before_id`·`after_id`로 앞뒤 | D-288 |
| 31 | `POST /api/chats/{peer_user_id}/messages` | 메시지 보내기. 저장한 뒤 WebSocket으로 전달한다 | D-286 |
| 32 | `PUT /api/chats/{peer_user_id}/read` | 읽음 처리 | D-289 |
| 34 | `PUT /api/chats/{peer_user_id}/notices-seen` | 알림 본 시각 저장 | D-338 |
| 33 | `GET /api/chats/ws` (WebSocket) | 새 메시지 받기. 서버에서 화면으로만 보낸다 | D-286 |

**웹 푸시** (세션 쿠키. 두 계정 모두 부른다, D-358. 5.13)

| # | 메서드·주소 | 하는 일 | 관련 |
|---|---|---|---|
| 39 | `GET /api/push/public-key` | VAPID 공개 키. 브라우저가 구독을 만들 때 쓴다 | D-358 |
| 40 | `PUT /api/push/subscription` | 이 세션의 웹 푸시 구독 저장 | D-358 |

## 5.3 계정 API

계정은 가입 화면(35·36번, 카카오 인증)이나 스크립트로 만든다. 로그인은 어느 쪽이든 아이디·비밀번호로 한다 (D-356, D-204).

### 1. `POST /api/auth/login` 로그인

요청

```json
{"login_id": "demo", "password": "demo-password"}
```

성공: `200`

```http
Set-Cookie: sid=Jx3k...(랜덤 문자열); HttpOnly; Path=/; Max-Age=604800
```

```json
{"id": 1, "login_id": "demo", "name": "시연용", "role": "admin"}
```

- `sessions` 행을 새로 만든다. 행에는 토큰의 SHA-256 해시를 넣고(D-59), 평문 토큰을 쿠키 `sid`로 내려준다. 유효 시간은 01장 1.6(7일, 연장 없음)이고 `Max-Age`도 같은 값이다.
- 쿠키 속성: `HttpOnly`는 켜고, `Secure`는 배포(`APP_MODE=aws`)에서만 켠다 (D-340). `SameSite`는 `Lax`다 (D-60, [08장 8.5](08-auth.md#85-로그인-세션과-쿠키)).
- 비밀번호는 bcrypt 해시로 확인한다 (D-58, [08장 8.3](08-auth.md#83-비밀번호-저장-d-58)).
- 이미 로그인한 상태에서 다시 불러도 에러가 아니다. 새 세션을 만든다.
- 같은 계정으로 여러 브라우저에서 동시에 로그인할 수 있다. 세션은 브라우저마다 한 행이다.
- 응답 본문은 3번 `GET /api/auth/me`와 같다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 401 | `LOGIN_FAILED` | 아이디가 없거나 비밀번호가 틀림. **둘을 구분하지 않는다.** 어느 쪽이 틀렸는지 알려주면 아이디가 있는지 확인하는 데 쓰일 수 있다 |
| 422 | `VALIDATION_FAILED` | `login_id`나 `password`가 없거나 빈 문자열 |
| 429 | `TOO_MANY_ATTEMPTS` | 같은 IP·같은 아이디로 15분에 실패 5회, 또는 같은 IP로 15분에 실패 30회. 15분 동안 막고 `Retry-After`(초)를 준다. 성공하면 그 IP·아이디의 실패 수를 지운다 (D-356) |

- `LOGIN_FAILED`는 공통 코드 `UNAUTHENTICATED`와 다르다. `UNAUTHENTICATED`를 받으면 프론트는 로그인 화면으로 보내지만, 로그인 화면에서 받은 `LOGIN_FAILED`는 "아이디 또는 비밀번호가 틀렸다"는 안내를 보여준다.

### 2. `POST /api/auth/logout` 로그아웃

요청 본문 없음.

성공: `204` (본문 없음)

```http
Set-Cookie: sid=; HttpOnly; Path=/; Max-Age=0
```

- 쿠키의 세션 행을 지우고 쿠키도 지운다. 이 브라우저의 세션만 끝난다. 같은 계정의 다른 브라우저 세션은 그대로다.
- 그 세션으로 연 채팅 WebSocket 연결(33번)을 닫는다 (D-290).
- **쿠키가 없거나 이미 만료된 세션이어도 `204`로 답한다.** 로그아웃의 목적(이 브라우저가 로그아웃 상태가 됨)은 이미 이뤄졌기 때문이다. 5.1의 "그 밖의 모든 API는 쿠키가 없으면 401" 규칙의 예외다.

### 3. `GET /api/auth/me` 내 정보

요청 본문 없음. 세션 쿠키로 인증한다.

성공: `200`

```json
{"id": 1, "login_id": "demo", "name": "시연용", "role": "admin"}
```

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 401 | `UNAUTHENTICATED` | 쿠키가 없거나, 세션 행이 없거나, 만료됨 |

- 프론트는 처음 열릴 때 이 API를 불러 로그인 여부를 확인한다. `200`이면 영상 목록으로, `401`이면 로그인 화면으로 간다.
- `role`은 `admin` 또는 `victim`이다. 프론트는 이 값으로 첫 화면을 나눈다 (D-204).
- `password_hash`는 어떤 응답에도 넣지 않는다.

### 35. `POST /api/auth/signup/start` 가입 시작

요청

```json
{"login_id": "parkadmin1", "password": "Parking2026!", "name": "김관리", "role": "admin"}
```

성공: `200`

```http
Set-Cookie: oauth_state=<43자>; HttpOnly; Path=/api/auth/kakao; Max-Age=600; SameSite=Lax
```

```json
{"authorize_url": "https://kauth.kakao.com/oauth/authorize?client_id=...&redirect_uri=...&response_type=code&state=<43자>"}
```

- 입력 규칙은 D-356 5번이다. 비밀번호를 bcrypt로 해시해 `kakao_pending`에 `purpose=signup`으로 넣는다(10분). 평문 `state`는 쿠키와 `authorize_url`에만 있다.
- 프론트는 `authorize_url`로 페이지를 옮긴다(새 창이 아니다).
- `oauth_state`의 `Secure`는 `sid`와 같은 규칙이다 (배포에서만).
- `oauth_state`의 `Path`는 콜백(36번)에만 붙도록 `/api/auth/kakao`로 좁힌다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 409 | `LOGIN_ID_TAKEN` | 이미 있는 아이디 |
| 422 | `VALIDATION_FAILED` | 입력 규칙에 어긋남 |
| 429 | `TOO_MANY_ATTEMPTS` | 같은 IP로 35·38번을 합쳐 1시간에 20회 초과. `Retry-After`(초) |
| 503 | `KAKAO_NOT_CONFIGURED` | 서버에 카카오 키가 없음(로컬에서 키를 넣지 않은 경우). 프론트는 "지금은 가입할 수 없습니다"를 보인다 |

### 36. `GET /api/auth/kakao/callback?code=&state=` 카카오 콜백

카카오가 브라우저를 이 주소로 돌려보낸다. JSON이 아니라 **페이지 이동(302)**으로 답한다. 대기 행(`kakao_pending`)의 `purpose`로 나눈다.

- 가입(`signup`) 성공: `users` 행을 만들고 `sid` 쿠키(1번과 같음)를 내린 뒤 `/`로 보낸다.
- 비밀번호 바꾸기(`reset`) 성공: 회원번호로 찾은 계정의 세션을 모두 지운다(채팅 WebSocket도 닫는다, D-290과 같다). 그다음 `password_reset_until = now + 10분`인 새 `sid`를 내리고 새 비밀번호 화면으로 보낸다.
- 두 경우 모두 `oauth_state` 쿠키를 지우고 `access_logs`에 `login`을 남긴다.
- 실패: 주소에 `error=<code>`를 붙여 보낸다 (예: `/#/signup?error=KAKAO_ALREADY_USED`). 보내는 곳은 다음과 같다.
  - 가입이면 가입 화면 `/#/signup`
  - 재설정이면, 로그인 중에 시작했을 때(대기 행에 `user_id` 있음) [설정] 화면, 아니면 로그인 화면 `/#/login`
  - `state`가 `oauth_state` 쿠키와 다르거나 대기 행을 찾지 못했으면 로그인 화면 `/#/login`
- 화면 주소는 프론트 라우트와 같아야 한다. 팀원 1이 다른 주소를 고르면 이 줄과 백엔드 상수(`app/kakao.py`)를 같이 바꾼다.

| `code` | 언제 |
|---|---|
| `KAKAO_EXPIRED` | `state`가 쿠키와 다르거나, `kakao_pending`에 없거나, 10분이 지남. 처음부터 다시 |
| `KAKAO_CANCELLED` | 카카오 동의 화면에서 취소함(카카오가 `error`를 붙여 돌려보냄) |
| `KAKAO_FAILED` | code 교환이나 회원번호 조회가 실패함 |
| `KAKAO_ALREADY_USED` | (가입) 그 카카오 계정으로 이미 만든 계정이 있음 |
| `LOGIN_ID_TAKEN` | (가입) 35번 뒤에 다른 사람이 같은 아이디로 먼저 가입함 |
| `KAKAO_NOT_LINKED` | (재설정) 그 카카오 계정으로 가입한 계정이 없거나, 로그인 중인 계정의 카카오 계정이 아님 |

- `state`가 맞으면 `kakao_pending` 행을 **먼저 지운다**. 뒤에서 실패해도 같은 `state`로 다시 시도할 수 없다.
- code 교환은 백엔드가 카카오와 직접 한다. client secret을 쓴다 (D-356 7번).

### 37. `PUT /api/auth/password` 새 비밀번호 저장

요청

```json
{"new_password": "NewPass2026!"}
```

성공: `204` (본문 없음)

- 새 비밀번호 규칙은 D-356 5번이다. 해시는 bcrypt (D-58).
- 이 세션의 `password_reset_until`이 지금보다 뒤일 때만 받는다. 바꾸면 그 값을 비운다.
- 다른 세션은 36번이 이미 모두 지웠다.
- 새 비밀번호 화면은 3번으로 아이디를 보인다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 401 | `UNAUTHENTICATED` | 로그인하지 않음 |
| 403 | `PASSWORD_RESET_REQUIRED` | 카카오 재인증 세션이 아니거나 10분이 지남. 38번부터 다시 |
| 422 | `VALIDATION_FAILED` | 새 비밀번호가 규칙에 어긋남 |

### 38. `POST /api/auth/password-reset/start` 비밀번호 바꾸기·재설정 시작

요청 본문 없음. 로그인 전(로그인 화면 [비밀번호 재설정])과 로그인 상태([설정] 화면 [비밀번호 변경]) 모두 부른다.

성공: `200`. 응답과 `oauth_state` 쿠키는 35번과 같다.

- `kakao_pending`에 `purpose=reset` 행을 넣는다. 세션 쿠키가 유효하면 그 계정 id를 `user_id`에 적는다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 429 | `TOO_MANY_ATTEMPTS` | 같은 IP로 35·38번을 합쳐 1시간에 20회 초과. `Retry-After`(초) |

## 5.4 사건·업로드 API

관리자 계정이 부르는 순서는 아래와 같다. 모두 세션 쿠키로 인증한다 (D-204).

```
관리자 브라우저                                              S3 원본 버킷
24. GET /api/users/lookup?login_id=…   아이디·가린 이름 확인창 (D-206)
21. POST /api/cases   피해자 초대 → case_id
위탁계약 동의 체크, 파일 고르기 (확장자·5GB는 프론트가 먼저 막는다)
[업로드]
6. POST /api/cases/{case_id}/uploads/presign → upload_url, video_id
PUT upload_url (파일 본문) ─────────────────────────────→  original.mp4
   남은 시간 <= 3분이 되면
16. POST /api/videos/{video_id}/upload/warmup   GPU 켜기 (D-62)
7. POST /api/videos/{video_id}/upload/complete  → 분석 대기열에 들어감
```

### 24. `GET /api/users/lookup?login_id=victim1` 초대할 피해자 확인

관리자 계정만 부른다. 초대 화면에서 [초대]를 누르면 먼저 불러, 확인창에 아이디와 가린 이름을 보인다. 확인창에서 [초대]를 한 번 더 누르면 21번을 부른다 (D-206).

성공: `200`

```json
{"login_id": "victim1", "masked_name": "홍*동"}
```

- 이름은 첫 글자와 끝 글자만 남기고 가운데를 `*`로 가린다. 두 글자 이름은 끝 글자를 가린다 (홍길동 → 홍*동, 이순 → 이*, 남궁민수 → 남**수).
- `access_logs`에 `lookup_invitee`를 남긴다. 가린 이름도 개인정보다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 422 | `INVITEE_INVALID` | 없는 아이디이거나 피해자 계정이 아님. 21번과 같은 코드다 |

### 21. `POST /api/cases` 사건 생성·피해자 초대

관리자 계정만 부른다.

요청

```json
{"victim_login_id": "victim1", "case_name": "홍길동 11/5"}
```

성공: `201`

```json
{"id": 3, "victim_name": "홍*동", "created_at": "2026-11-01T14:03:00+09:00"}
```

- `cases` 행을 만들고 끝난다. 사건은 피해자가 26번으로 수락할 때까지 수락 대기다. 수락 전에도 관리자는 6번으로 영상을 올릴 수 있다 (D-233).
- `victim_name`은 이 피해자가 이 관리자의 사건을 한 번도 수락하지 않았으면 24번과 같은 가린 이름이다. 한 번이라도 수락했으면 실명이다. 아이디만으로 피해자 실명을 알아내지 못하게 하기 위해서다 (D-206, D-437).
- 같은 피해자를 다시 초대하면 새 사건이 생긴다. 사고가 또 났을 수 있기 때문이다.
- `case_name`은 필수다. 앞뒤 공백을 지운 뒤 1~50자이고 NUL 문자는 안 된다. 관리자 쪽 이름이 된다. 피해자 쪽 이름은 연결한 날(한국 시간)로 `"2026-11-11 연결"`처럼 정한다 (D-240).

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 422 | `INVITEE_INVALID` | 없는 아이디이거나 피해자 계정이 아님. 두 경우를 같은 코드로 돌려줘, 응답으로 관리자 계정인지 드러나지 않게 한다 |
| 422 | `VALIDATION_FAILED` | `case_name`이 없거나 규칙에 어긋남 |

### 22. `GET /api/cases` 사건 목록

두 계정 모두 부른다. 요청 본문 없음. 로그인한 계정이 묶인 사건만 최근순으로 준다. 피해자에게는 수락 전 사건도 준다. [알림] 화면이 초대 목록으로 쓴다 (D-233). 내가 삭제한 사건은 빼고 준다 (D-239).

성공: `200`

```json
{"items": [{"id": 3, "admin_name": "주차장 관리자", "victim_name": "홍길동", "case_name": "홍길동 11/5", "created_at": "2026-11-01T14:03:00+09:00", "accepted_at": null, "peer_user_id": 5, "notices_seen_at": null}]}
```

- `accepted_at`은 수락 시각이고, 수락 전에는 `null`이다.
- `victim_name`은 관리자가 부르면 21번과 같은 규칙을 따른다. 이 피해자가 이 관리자의 사건을 한 번도 수락하지 않았으면 가린 이름(`"홍*동"`)이다. 한 번이라도 수락했으면 같은 피해자의 모든 사건에서 실명이다. 채팅 화면이 상대별로 사건을 묶을 때 같은 사람의 이름이 사건마다 달라지지 않게 하기 위해서다. 피해자가 부르면 항상 실명이다 (D-206, D-437).
- `peer_user_id`는 상대 계정 번호다. 관리자에게는 피해자 계정, 피해자에게는 관리자 계정이다. 29번의 `peer_user_id`와 같은 값이라, 채팅 화면이 이름이 같은 계정을 구분해 사건을 상대별로 묶는 데 쓴다 (C-19).
- `case_name`은 부른 계정이 붙인 이름이다. 상대 계정의 이름은 주지 않는다. 이름이 없는 옛 사건은 `null`이다 (D-240).
- `notices_seen_at`은 이 사건 상대의 알림을 내가 어디까지 봤는지다(34번, `chat_reads`). 본 적이 없으면 `null`이다. 메뉴 배지가 본 알림을 빼고 세는 데 쓴다 (D-338).

### 26. `POST /api/cases/{case_id}/accept` 사건 초대 수락

피해자 계정만 부른다. 요청 본문 없음. [알림] 화면의 [수락]이 부른다 (D-233).

성공: `204`

- `accepted_at`을 지금 시각으로 찍는다. 이미 수락한 사건이면 아무것도 바꾸지 않고 `204`다.
- 처음 수락할 때만 `access_logs`에 `accept_case`를 남긴다.
- 거절·취소는 없다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 403 | `ROLE_NOT_ALLOWED` | 관리자 계정 |
| 404 | `CASE_NOT_FOUND` | 사건이 없거나 내가 초대받은 사건이 아님 |

### 27. `PATCH /api/cases/{case_id}` 사건 이름 수정

두 계정 모두 부른다. 사건 목록의 연필이 부른다 (D-237).

요청

```json
{"case_name": "B2주차장 사고"}
```

성공: `200`. 22번 항목과 같은 모양

- 부른 계정의 이름 칸만 바꾼다. 상대 계정의 이름은 그대로다 (D-240).
- 이름 규칙은 21번과 같다.
- `access_logs`에 남기지 않는다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 422 | `VALIDATION_FAILED` | `case_name`이 없거나 규칙에 어긋남 |
| 404 | `CASE_NOT_FOUND` | 사건이 없음, 내 사건이 아님, 이미 삭제함, 피해자가 아직 수락하지 않음 |

### 28. `DELETE /api/cases/{case_id}` 사건 삭제

두 계정 모두 부른다. 요청 본문 없음. 사건 목록의 휴지통이 부른다 (D-237).

성공: `204`

- 부른 계정의 `admin_deleted_at` 또는 `victim_deleted_at`만 찍는다. 상대 계정에는 그대로 보인다 (D-239).
- 그 뒤 내 쪽에서는 없는 사건이다. 22번·8번 목록에서 빠지고, 그 사건의 영상 API와 업로드(6·7·16번)는 404다.
- 분석 중이어도 지울 수 있다. 분석은 멈추지 않는다.
- 데이터를 지우지 않는다. 업로드 완료 30일 뒤 파기를 그대로 따른다 (D-64). 되돌리는 기능은 없다.
- `access_logs`에 남기지 않는다. 영상정보를 열람·이용·파기하는 행동이 아니다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `CASE_NOT_FOUND` | 사건이 없음, 내 사건이 아님, 이미 삭제함, 피해자가 아직 수락하지 않음 |

### 23. `POST /api/videos/{video_id}/viewing-agreement` 관리·감독 안내 동의

관리자 계정만 부른다. 열람 화면에 들어갈 때마다 안내창에서 체크하고 부른다 (D-204). 후보 확인 화면에서 끝내고 바로 결과·완료 화면으로 갈 때는 안내창을 다시 띄우지 않아 이 API도 부르지 않는다 (D-226).

요청

```json
{"confirm_supervision": true}
```

성공: `204` (본문 없음)

- `viewing_agreements`에 1행 더하고 `access_logs`에 `agree_viewing`을 남긴다. 부를 때마다 행이 는다.
- 서버는 12·13·14·15·17번에서 해당 영상에 30분 안에 더한 행이 있는지 본다 (5.1, D-205).
- `confirm_supervision`이 `true`가 아니면 422 `VALIDATION_FAILED`다.

### 6. `POST /api/cases/{case_id}/uploads/presign` 업로드 URL 발급

요청

```json
{"filename": "CH03_20260917_000000.mp4", "size_bytes": 1837260800,
 "recording_started_at": "2026-09-17T00:00:00+09:00",
 "agreement": {"version": "2026-11-01",
               "confirm_signage": true,
               "confirm_disclosure_judged": true,
               "confirm_reconsignment": true}}
```

성공: `200`

```json
{"video_id": 17,
 "upload_url": "https://<prefix>-raw.s3.ap-northeast-2.amazonaws.com/videos/17/original.mp4?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=...&X-Amz-Expires=900&X-Amz-Signature=..."}
```

백엔드가 하는 일 (순서대로)

1. 요청 값을 검사한다. 아래 "실패" 표. **위탁계약 동의(`agreement`)도 여기서 본다(D-147).**
2. 사건이 있고 로그인한 관리자의 사건인지 확인한다.
3. 한 트랜잭션에서 `videos` 행을 만들고(`case_id`·`original_filename`·`size_bytes`·`recording_started_at`, S3 키 `videos/{video_id}/original.{ext}`), **`upload_agreements` 행을 넣는다(받은 `video_id`, 체크 3개, 버전, 요청 IP)**.
4. 커밋한다.
5. 업로드용 presigned URL을 서명한다. 원본 버킷 `PutObject`, 유효 시간은 01장 1.6(15분)이다 (D-41).
   **`If-None-Match: *`를 서명에 넣는다** (D-100). S3는 키에 객체가 없을 때만 받으므로, URL이 새도 먼저 올라간 파일을 덮어쓸 수 없다.
6. **GPU는 켜지 않는다** (D-62). 업로드가 15분을 넘으면 여기서 켠 GPU가 할 일 없이 15분치 요금만 태우고 꺼진다. 대신 브라우저가 업로드 막바지에 16번을 부른다.

- `agreement`는 관리자가 동의 화면에서 체크한 값이다. 프론트는 [동의하고 영상 선택하기]를 누를 때 이 값을 기억했다가 6번에 싣는다. 동의 기록은 S3 업로드보다 먼저 저장된다 (D-147).
- `ext`는 `filename`의 마지막 `.` 뒤를 소문자로 바꾼 것이다. `CH03.MP4` → `mp4`.
- `recording_started_at`은 **선택**이다. 영상 첫 프레임의 실제 녹화 시각으로, 관리자가 DVR에서 내보낼 때 고른 시작 시각이다. 없으면 키를 빼거나 `null`로 보낸다. 시간대가 붙은 ISO 8601 문자열이다(5.1) (D-85).
- 업로드가 중간에 끊기면 관리자가 같은 사건에서 다시 6번부터 부른다. 새 영상 행이 생기고, 끊긴 행은 `upload_completed_at`이 빈 채 남는다. 프론트는 첫 요청을 보낸 뒤 버튼을 막는다.
- 응답의 `video_id`로 7·16번을 부른다 (D-204).

프론트가 `upload_url`로 올리는 방법

- **HTTP `PUT`으로, 요청 본문에 파일 바이트를 그대로** 보낸다. `multipart/form-data`(폼 전송)로 감싸면 S3에 폼 내용이 통째로 저장돼 영상 파일이 깨진다.
- 서명에 `Content-Type`을 넣지 않는다. 그래서 브라우저가 어떤 `Content-Type`을 붙여도 서명이 맞는다. 다만 브라우저가 이 헤더를 붙이므로 버킷 CORS가 `Content-Type` 헤더를 허용해야 한다 (D-22).
- **PUT에 `If-None-Match: *` 헤더를 붙인다.** 서명에 들어 있어서 빼면 S3가 서명 불일치(`403`)로 거절한다. 버킷 CORS가 이 헤더를 허용해야 한다 (D-100).
- S3가 `200`을 주면 업로드가 끝난 것이다. 그 뒤 7번을 부른다.
- S3가 `412`(이미 파일이 있음) 또는 `409`(동시에 올라와 충돌)를 주면 7번을 부르지 않는다. 화면은 "업로드가 거절됐습니다. 다시 올려 주세요"를 보여준다. URL이 새어 다른 파일이 먼저 올라갔을 수 있다.
- 업로드 도중 15분이 지나도 괜찮다. S3는 요청이 **시작될 때만** 만료를 본다 (D-41).
- **멀티파트로 바꿀 때**: 데모는 단일 PUT이라 파일 한 개당 최대 5GB다. 실제 운영에서 그보다 큰 영상을 받으려면 이 6번이 "조각마다 URL 발급 + 완료 알림" 세 API로 늘어난다. 더하거나 바꿀 것의 목록은 [11장 D-22](11-decisions.md#d-22-업로드는-단일-put으로-구현하고-실제-운영에서는-멀티파트로-바꾼다)에 있다. 4·5·7번과 이 장의 다른 API는 그대로다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `CASE_NOT_FOUND` | 사건이 없거나 다른 관리자의 사건 |
| 422 | `UNSUPPORTED_FILE_TYPE` | `filename`의 확장자가 `.mp4` `.avi` `.mkv` `.mov`가 아님. 확장자가 없는 경우도 포함 (D-43) |
| 422 | `FILE_TOO_LARGE` | `size_bytes`가 5GB(01장 1.6)보다 큼 (D-22) |
| 422 | `VALIDATION_FAILED` | `filename`이 비었거나 `size_bytes`가 0 이하. `recording_started_at`이 시간대 없는 문자열이거나 지금보다 뒤 |
| 422 | `AGREEMENT_REQUIRED` | `agreement`가 없거나, 체크가 하나라도 `true`가 아니거나, `version`이 지금 계약 문구 버전과 다름. 기준 버전은 백엔드 `AGREEMENT_VERSION`(`backend/app/uploads.py`)이다 (D-147) |

- 확장자와 크기는 프론트가 먼저 막는다(07장). 여기서 다시 막는 것은 프론트를 거치지 않은 요청 때문이다.
- 크기는 브라우저가 알려준 값이다. 실제로 더 큰 파일을 보내도 S3가 단일 PUT 5GB 한도에서 거절한다.
- 422를 돌려줄 때는 아무 행도 만들지 않는다. 관리자는 다른 파일을 골라 다시 시도할 수 있다.

### 7. `POST /api/videos/{video_id}/upload/complete` 업로드 완료 알림

요청 본문 없음. 브라우저가 S3 `PUT`에서 `200`을 받은 뒤 부른다.

성공: `204` (본문 없음)

백엔드가 하는 일 (D-471)

```
트랜잭션 시작
  1) UPDATE videos SET upload_completed_at = now()
      WHERE id = :video_id AND upload_completed_at IS NULL
     → 0행이면 이미 완료 알림을 처리했다. 커밋하고 204 (아래 "두 번 불러도 된다")
  2) INSERT analysis_jobs (video_id, status='queued')  → job_id    (전이 1)
커밋
3) SQS에 {"job_id": 42, "kind": "stage1"} 넣기
   → 실패하면 500 INTERNAL_ERROR. 작업은 queued로 남고 D-56이 다시 넣는다
4) GPU EC2 켜기 요청. 실패해도 204 (D-42)
```

- **두 번 불러도 된다.** 응답을 받기 전에 네트워크가 끊겨 프론트가 다시 불러도, 1)에서 0행이 나와 작업을 또 만들지 않는다. `analysis_jobs.video_id`의 UNIQUE(04장)도 한 번 더 막는다.
- 4)에서도 GPU 켜기를 요청하는 이유: 브라우저가 16번을 부르지 못했거나(창을 닫음, 자바스크립트 오류) 16번으로 켠 GPU가 그사이 꺼졌을 수 있다. 켜기가 실패해도 이제는 작업이 있으므로 5초 점검(D-42)이 켠다.
- **S3에 파일이 정말 올라왔는지 백엔드가 확인하지 않는다.** 백엔드 역할에는 원본 버킷을 읽는 권한이 없다(불변 조건 1). 파일 없이 완료 알림만 오면 워커가 1단계에서 원본을 열지 못해 실패로 끝난다 (06장).

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 영상이 없거나 다른 사건의 영상 |
| 500 | `INTERNAL_ERROR` | SQS에 넣지 못함. 작업은 만들어졌고 D-56이 다시 넣는다. 프론트가 다시 불러도 204다 |

### 16. `POST /api/videos/{video_id}/upload/warmup` GPU 켜기

요청 본문 없음. 브라우저가 **업로드 남은 예상 시간이 임계(기본 3분, 01장 1.6) 이하가 되는 순간 한 번만** 부른다 (D-62).

성공: `204` (본문 없음)

```
남은시간 = (전체 크기 - 업로드된 크기) / 현재 업로드 속도
남은시간 <= 임계 이고 아직 부르지 않았다면 → 16번 1회 호출
```

백엔드가 하는 일

1. 영상이 로그인한 관리자의 사건에 속하는지 확인한다.
2. 그 영상에 `analysis_jobs` 행이 이미 있으면(업로드 완료 뒤) 켜지 않고 `204`를 돌려준다.
3. GPU EC2 켜기를 요청한다.
4. `204`를 돌려준다. **켜기가 거부되거나 실패해도 `204`다** (5.1, D-42).

- **여러 번 불러도 된다.** 켜기는 여러 번 불러도 결과가 같다. 백엔드는 호출 횟수를 세지 않는다. 한 번만 부르는 것은 프론트의 일이다.
- **업로드 완료(7번) 뒤에는 켜지 않는다** (D-62). 이 조건이 없으면 끝난 업로드로 GPU를 켤 수 있다.
- **부르지 않아도 동작한다.** 이 호출은 부팅 시간을 업로드 시간 뒤에 숨기기 위한 최적화다. 창을 닫거나 오류로 못 부르면 7번의 켜기 요청과 5초 점검(D-42)이 켠다. 사용자는 업로드 뒤 부팅 2~3분을 더 기다릴 뿐이다.
- 진행률은 단일 PUT이면 `XMLHttpRequest`의 `progress` 이벤트로 얻는다. `fetch`로는 업로드 진행률을 볼 수 없다. 멀티파트로 바꾸면 완료된 파트 수로 계산한다 (D-22).
- 이 API는 DB를 고치지 않는다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 영상이 없거나 다른 사건의 영상 |

## 5.5 영상 목록·상태 조회·분석 재시도 API

세션 쿠키로 인증하고, 요청마다 사건 소속을 확인한다. 다른 사건의 영상은 404 `VIDEO_NOT_FOUND`다 (D-39, D-204).

8·9번은 두 계정이 함께 부른다. **피해자 계정의 응답에는 진행도만 넣고 후보·결과 필드는 넣지 않는다** (D-204). 피해자가 볼 수 있는 결과는 25번의 사건 지점 시간뿐이다 (D-210). 진행도 4단계(업로드 중·사용자 입력 중·영상분석 중·완료)는 프론트가 `status`로 나눈다 (07장 2.5).

**상태 값** (D-47)

화면이 보는 `status`는 `analysis_jobs.status`(04장 4.3)에 **백엔드가 만들어 주는 두 값**을 더한 것이다. 두 값은 DB에 저장하지 않고 조회할 때 계산한다.

| `status` | 언제 나오나 |
|---|---|
| `uploading` | 작업 행이 없고, URL 발급(6번)으로부터 01장 1.6(30분)이 지나지 않음. **관리자가 올리는 중** |
| `upload_failed` | 작업 행이 없고, URL 발급으로부터 30분이 지남. **완료 알림이 오지 않은 영상** |
| 그 밖 | `analysis_jobs.status` 값 그대로 (`queued` … `failed`) |

```sql
CASE WHEN j.status IS NOT NULL                                  THEN j.status
     WHEN v.created_at > now() - interval '30 minutes'          THEN 'uploading'
     ELSE 'upload_failed'
END
```

- 작업 행은 7번(완료 알림)이 `upload_completed_at`과 **한 트랜잭션**으로 만든다 (D-46). 그래서 "업로드는 끝났는데 작업 행이 없는" 중간 상태는 조회에 잡히지 않는다.
- `upload_failed`는 **되돌아갈 수 있다.** 느린 회선이라 30분을 넘겼을 뿐이라면, 뒤늦게 7번이 도착하는 순간 같은 영상이 `queued`로 보인다. 저장하는 값이 아니라 계산하는 값이기 때문이다.
- **화면은 이 값을 "실패"로 단정하지 않는다.** 백엔드는 원본 버킷을 읽을 수 없어 파일이 올라왔는지 모른다. 문구는 07장에 있다 (D-47).
- `uploading`·`upload_failed` 영상은 10~15번을 부를 수 없다. 부르면 409 `INVALID_STATE`다.

### 8. `GET /api/videos` 내 사건의 영상 목록

요청 본문 없음.

성공: `200`

```json
[
  {"video_id": 18, "original_filename": "CH03_0919.mp4", "status": "uploading",
   "masked_deleted": false, "created_at": "2026-09-20T14:05:00+09:00", "view_expires_at": null,
   "status_changed_at": null},
  {"video_id": 17, "original_filename": "CH01_0918.mp4", "status": "queued",
   "masked_deleted": false, "created_at": "2026-09-19T09:12:00+09:00", "view_expires_at": "2026-10-19T10:00:00+09:00",
   "status_changed_at": "2026-09-19T10:00:05+09:00"},
  {"video_id": 12, "original_filename": "CH01_0915.mp4", "status": "finished",
   "masked_deleted": true, "created_at": "2026-09-15T20:41:00+09:00", "view_expires_at": "2026-10-15T21:00:00+09:00",
   "status_changed_at": "2026-09-16T11:30:00+09:00"}
]
```

- 내가 묶인 사건의 영상만 나온다(`videos.case_id` → `cases`). 피해자에게는 수락한 사건의 영상만 나온다 (D-238). 내가 삭제한 사건의 영상은 나오지 않는다 (D-239). 최신순(`created_at` 내림차순)이다. 항목에 `case_id`를 함께 준다 (D-204).
- `view_expires_at`은 열람기한이다. 업로드 완료 시각(`upload_completed_at`) + 30일을 시간대가 붙은 ISO 8601로 주고, 완료 전에는 `null`이다. `created_at`은 URL 발급 시각이라 계산에 쓰지 않는다. 예시의 완료 시각은 각각 9월 19일 10:00, 9월 15일 21:00이다 (D-92).
- `status_changed_at`은 `status`가 지금 값으로 바뀐 시각이다. 채팅 화면이 영상 상태 알림을 채팅과 시각순으로 섞는 데 쓴다. 작업 행이 없으면 `upload_failed`는 `created_at` + 30분, `uploading`은 `null`이다 (D-334)
- `masked_deleted`는 마스킹본을 더 볼 수 없는지다. `masked_deleted_at`이 차 있거나 `view_expires_at`이 지났으면 `true`다. 목록이 "종료됨" 칩을 고르는 데 쓴다 (D-187).
- **"앞에 N건"(`queue_ahead`)은 목록에 넣지 않는다.** 영상마다 세는 조회라 목록에서 한꺼번에 하면 무거워진다 (D-19). 대기 순서는 영상을 연 뒤 9번에서 본다.
- 페이지 나누기는 두지 않는다. 한 사람의 영상이 몇 건뿐인 데모 규모다. 실제 운영에서 늘어나면 `limit`·`cursor`를 더한다.

실패: 공통 코드(401 `UNAUTHENTICATED`)만 있다.

### 9. `GET /api/videos/{video_id}` 영상 하나의 상태

요청 본문 없음. **분석이 끝날 때까지 화면이 주기적으로 부르는 API**다. 주기는 5초다 (D-138, D-19).

성공: `200`

```json
{"video_id": 17, "original_filename": "CH01_0918.mp4", "status": "queued",
 "queue_ahead": 2,
 "input_done": false,
 "candidate_total": 0,
 "candidate_unavailable": 0,
 "raw_deleted": false,
 "masked_deleted": false,
 "created_at": "2026-09-19T09:12:00+09:00",
 "duration_sec": 86400.0,
 "view_expires_at": "2026-10-19T10:00:00+09:00"}
```

| 키 | 언제 들어가나 |
|---|---|
| `queue_ahead` | `status`가 `queued`일 때, 그리고 `stage1_done`이면서 `input_done`이 `true`일 때(입력을 마치고 2단계를 기다리는 중). 나보다 먼저 줄에 섰고 아직 GPU 차례가 끝나지 않은 작업 수다 (04장 4.5, D-81) |
| `input_done` | 항상. 차량·파손 부위 입력이 저장됐는지(`analysis_jobs.input_completed_at`이 차 있는지)다. 저장하지 않고 조회할 때 본다 |
| `candidate_total` | `status`가 `exhausted`일 때만. 지금까지 만들어진 후보 총 수다. `0`이면 후보가 한 번도 만들어지지 않았다는 뜻이다 (04장 `candidates`를 세서 계산한다) |
| `candidate_unavailable` | `status`가 `exhausted`일 때만. 클립을 끝내 만들지 못한 후보 수(`verdict = 'unavailable'`). 화면이 `candidate_total`과 비교해 "일부 열람 불가 / 전부 열람 불가" 문구를 고른다 (D-109) |
| `raw_deleted` | 항상. 원본 영상**과 트랙 파일**이 파기됐는지(`videos.raw_deleted_at`이 차 있는지)다. 저장하지 않고 조회할 때 본다 (D-52, D-64) |
| `masked_deleted` | 항상. 마스킹본을 더 볼 수 없는지다. `masked_deleted_at`이 차 있거나 `view_expires_at`이 지났으면 `true`다. 조회할 때 계산한다 (D-57, D-64, D-187) |
| `duration_sec` | 워커가 1단계에서 채운 뒤부터. 그 전에는 `null` |
| `error_kind` | `status`가 `failed`일 때만. 사용자용 실패 분류. `file` · `expired` · `temporary` · `service` 중 하나이고, 고르는 순서는 아래 표다 (D-112) |
| `can_retry` | `status`가 `failed`일 때만. [분석 다시 시도]를 보여줄지. 19번이 요청을 받아 주는 조건과 같다 (D-112) |
| `retry_left` | `status`가 `failed`일 때만. 남은 사용자 재시도 횟수 `3 - user_retry_count` (D-112) |
| `view_expires_at` | 항상. 8번과 같은 값이다. 업로드가 끝나기 전에는 `null`이다. 후보 확인·결과 화면도 이 값을 쓴다 (D-92) |
| 그 밖 | 항상 |

- **실패 이유(`error_message`)는 돌려주지 않는다.** 워커가 남기는 영문 개발자용 문구라 사용자에게 보여줄 것이 아니다. 대신 사용자용 분류 `error_kind`와 재시도 가능 여부 `can_retry`·`retry_left`를 준다. 화면 문구는 07장이 `error_kind`별로 정한다. 모든 실패에 재업로드를 요구하지 않는다. 내부 오류는 개발자가 DB에서 본다 (D-112).
- **`error_kind`는 저장하지 않고 조회할 때 계산한다.** 04장 `analysis_jobs.failure_kind`와 파기·기한을 보고 아래 표의 위에서부터 처음 맞는 것을 고른다. 기한은 시간이 지나면 저절로 바뀌므로 저장하면 어긋난다.

  | 순서 | 조건 | `error_kind` | `can_retry` |
  |---|---|---|---|
  | 1 | `failure_kind = 'input_error'` (코덱 불량·길이 0·원본 없음) | `file` — 파일 확인 후 관리자가 같은 사건에 다시 올리기 | `false` |
  | 2 | `raw_deleted`이거나 `view_expires_at`이 지남 | `expired` — 다시 시도할 수 없음 | `false` |
  | 3 | `failure_kind = 'vlm_outage'` | `temporary` — "일시적인 서비스 문제로…" | `retry_left > 0` |
  | 4 | `failure_kind`가 `vlm_parse_rate`·`worker_died` | `service` — "서비스 문제로…" | `retry_left > 0` (D-173) |

  - 파일 문제를 만료보다 먼저 본다. 파일이 깨졌으면 기한과 관계없이 "파일을 확인하고 새로 올리라"가 맞는 안내다.
  - `temporary`·`service`인데 `can_retry`가 `false`면 화면은 버튼 없이 문의 안내를 보인다 (D-145 10번).
- **`input_done`이 따로 있는 이유**: `stage1_done`은 "입력을 기다리는 중"과 "입력을 받아 2단계 작업을 넣어 둔 중" 둘 다에서 나온다(5.7). 화면이 `status` 하나만 보면 이미 입력한 사용자에게 입력 화면을 다시 보여주게 된다. 두 값을 함께 보고 입력 화면을 열지 정한다 (D-49, 07장). **D-66 뒤로는 이 값이 "고칠 수 있는지"와 같다** — `true`면 어느 상태든 11번이 409다.
- **`raw_deleted`·`masked_deleted`가 따로 있는 이유**: 업로드 완료에서 30일이 지나면 원본, 트랙 파일, 마스킹본이 한 번에 파기된다(D-52, D-57, D-64, D-80). 파기해도 `status`는 바뀌지 않으므로, 화면이 `masked_deleted`를 보고 "보관 기간이 끝나 삭제되었습니다"를 보여준다 (07장). 10·12·15번은 `masked_deleted`를, 13번은 `raw_deleted`를 보고 요청을 막는다(후보 클립은 원본에서 잘라내기 때문이다).
  - `raw_deleted`는 파기 작업이 돈 뒤에 `true`가 되고, `masked_deleted`는 기한이 지나는 즉시 `true`가 된다. 그 사이에는 `masked_deleted`만 `true`다 (D-187).
  - `status`에 `expired` 같은 값을 더하지 않은 이유는 D-52에 적었다. 상태 목록·전이 표·KPI 집계를 건드리지 않기 위해서다.
- **`candidate_total`이 따로 있는 이유**: `exhausted`는 "사용자가 후보를 전부 넘겼다"(전이 12)와 "후보가 0건이었다"(전이 14) 둘 다에서 나온다. 앞은 "모든 후보를 확인했습니다", 뒤는 "후보 구간이 탐지되지 않았습니다"여야 한다(PRD 3.5·3.6). `exhausted`일 때 12번은 409라 화면이 빈 배열로 알아낼 수도 없다. 그래서 여기서 구분값을 준다 (D-50, 07장).
- 이 API는 무거운 일을 하지 않는다. 읽는 것은 `videos` 1행, `analysis_jobs` 1행, `queue_ahead`를 줄 때 count 1번, `exhausted`일 때 count 1번뿐이다 (D-19).
- 2단계는 오래 걸린다. 그동안 진행률이나 예상 끝나는 시간은 주지 않고 단계 안내와 `queue_ahead`만 준다 (D-174). 끝나면 8번의 상태 변화로 [채팅]에 채팅 알림이 오고, 알림을 허용한 브라우저에는 웹 푸시가 간다 (D-358, D-455).

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 |

### 19. `POST /api/videos/{video_id}/retry` 분석 다시 시도

요청 본문 없음. 9번이 `status: "failed"`, `can_retry: true`를 줄 때 화면이 [분석 다시 시도]로 부른다. 입력·완료된 후보·고정은 그대로 두고 **실패한 단계부터** 다시 한다 (D-112).

성공: `202`

```json
{"status": "stage1_done", "retry_left": 2}
```

**백엔드가 하는 일** (전이 16, D-112)

```
트랜잭션 시작
  1) SELECT ... FROM analysis_jobs WHERE video_id = :video_id FOR UPDATE
     → status가 failed가 아니면 롤백하고 409 INVALID_STATE
  2) 9번 표대로 error_kind를 계산한다
     → expired면 롤백하고 409 RAW_EXPIRED
     → file이면 롤백하고 409 RETRY_NOT_ALLOWED
  3) user_retry_count >= 3이면 롤백하고 409 RETRY_LIMIT_REACHED
  4) 04장 4.3 "재시도로 되돌릴 상태" 표로 :next_status와 메시지 kind를 정한다
  5) UPDATE analysis_jobs
        SET status = :next_status,
            user_retry_count = user_retry_count + 1,
            failure_kind = NULL, error_message = NULL,
            updated_at = now()
      WHERE id = :job_id AND status = 'failed' AND user_retry_count < 3
커밋
6) SQS에 {"job_id", "kind"}를 넣고 GPU를 켠다
   → 넣지 못하면 500 INTERNAL_ERROR. 상태 변경과 횟수 +1은 남는다
```

- **상태 되돌리기와 횟수 +1이 한 UPDATE다.** 1)의 `FOR UPDATE`로 행을 잠그므로, 두 탭이 동시에 눌러도 한쪽은 1)에서 이미 바뀐 상태를 보고 409 `INVALID_STATE`를 받는다. 횟수는 한 번만 오른다.
- **거절·중복 요청은 횟수를 쓰지 않는다.** 2)·3)에서 거절하면 롤백한다. 응답을 못 받아 다시 보낸 요청도 이미 `failed`가 아니라서 409 `INVALID_STATE`가 되고, 화면은 9번을 다시 불러 대기 화면으로 간다.
- **SQS에 넣지 못해도 상태 변경과 횟수 +1은 남는다** (D-471). D-56(10분 뒤 다시 넣기)이 다시 넣고, 이때 횟수를 더 쓰지 않는다. `ready`로 되돌린 작업은 D-56 대상이 아니지만 사용자가 [다음]을 누르면 13번이 다시 넣는다 (D-99).
- **원본을 읽지 않는다.** 백엔드 코드는 원본 버킷을 읽지 않는다 (D-230). 기한·파기는 DB로 보고, 원본이 실제로 없으면 워커가 다시 `failed`(`input_error`)로 바꾼다.
- GPU를 항상 켜는 이유는 11번과 같다. 실패한 뒤 GPU가 유휴로 꺼졌을 수 있다.

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 409 | `INVALID_STATE` | `failed`가 아님. 다른 탭이 먼저 접수했거나 다시 보낸 요청 | 9번을 다시 불러 화면을 새로 그린다 |
| 409 | `RAW_EXPIRED` | 원본이 파기됐거나 열람기한이 지남 | 9번을 다시 불러 화면을 새로 그린다 |
| 409 | `RETRY_NOT_ALLOWED` | 파일 문제라 다시 해도 같다 | 9번을 다시 불러 화면을 새로 그린다(파일 확인·재업로드 안내) |
| 409 | `RETRY_LIMIT_REACHED` | 이 작업의 사용자 재시도 3번을 다 썼다 | 9번을 다시 불러 화면을 새로 그린다(문의 안내) |
| 500 | `INTERNAL_ERROR` | SQS에 넣지 못함. 재시도는 접수됐고 D-56이 다시 넣는다 | 9번을 다시 불러 화면을 새로 그린다 |

## 5.6 정지 장면 조회 API

차량 선택 화면이 쓰는 이미지다. 장면은 1단계에서 미리 만들어 두므로(D-48) 이 API는 **DB를 읽고 URL에 서명만 한다.** GPU를 켜지 않는다.

### 10. `GET /api/videos/{video_id}/still` 정지 장면 조회

**차량 선택 화면을 열 때 한 번 부른다.** 정지 장면은 **원본 영상 시작 장면 1장**이고 다른 시점으로 넘기는 기능이 없으므로(D-48), 이 API도 값 하나만 준다.

응답 `200`

```json
{
  "still_frame_id": 305,
  "t_sec": 0.0,
  "image_url": "https://<prefix>-masked.s3.ap-northeast-2.amazonaws.com/videos/17/stills/0.jpg?X-Amz-Algorithm=...",
  "detections": [
    {"det_id": 1, "bbox": [810, 440, 960, 620],
     "polygon": [[812, 441], [958, 445], [956, 618], [814, 615]]},
    {"det_id": 2, "bbox": [950, 435, 1120, 625],
     "polygon": [[952, 438], [1118, 440], [1116, 622], [953, 620]]}
  ]
}
```

| 키 | 뜻 |
|---|---|
| `still_frame_id` | `still_frames` 행 번호. 사용자가 고른 차량과 그린 사각형을 저장할 때 11번에 그대로 보낸다 (5.7) |
| `t_sec` | 원본 시간(초). 시작 장면이라 `0.0`이다 (04장 4.7) |
| `image_url` | 마스킹본 버킷의 JPG에 서명한 재생용 URL. 유효 시간 15분 (D-41). **언제나 `still_frames.masked_s3_key`에 서명한다** (D-461) |
| `detections` | **이 장면에서 탐지된 차량 목록** (D-65). 평소에는 그리지 않고, 사용자가 차를 누르면 화면이 그 `polygon`을 칠한다. 고른 `det_id`를 11번에 보낸다 (D-221) |

- `detections`의 `bbox`는 `[x1, y1, x2, y2]`, `polygon`은 `[x, y]` 점 목록이고 모두 원본 해상도 기준 픽셀이다. `polygon`은 표시와 고르기 전용이다 (D-221). `still_frames.detections`를 그대로 내려 주되 **`conf`는 빼고 준다** — 화면이 쓰지 않고, 신뢰도를 보여 주면 사용자가 판단할 일이 늘어난다 (D-65).
- `detections`가 **빈 배열이면 탐지가 0건이다.** 화면은 **재업로드 안내**를 보여준다 — 본인 차량을 찾지 못했을 때의 기존 안내와 같은 화면이다 (07장). 차량을 드래그하는 폴백은 두지 않는다 (D-65). 이 경우도 200이고, 409를 주지 않는다.

- **장면은 항상 1장이다.** 작업 1건에 `still_frames` 행이 1개다(04장, `analysis_job_id` UNIQUE). 영상 길이와 관계없다.
- 이미지는 **원본 해상도 그대로** 저장한다. 11번에서 보내는 드래그 좌표가 원본 해상도 기준 픽셀이기 때문이다 (5.1). 화면이 축소해 보여주더라도 프론트가 `<img>`의 `naturalWidth`·`naturalHeight`로 원본 크기를 알 수 있어, 응답에 해상도를 따로 넣지 않는다.
- URL은 저장하지 않고 부를 때마다 새로 서명한다. 오래 열어 둬 만료되면(S3가 403) **이 API를 다시 부른다** (D-41).
- **키를 만들어 서명하지 않는다** (D-461). 관리자 검수로 더 가리면 키가 `stills/0_r2.jpg`처럼 바뀌고, 같은 폴더의 `stills/0.jpg`에는 놓친 얼굴·번호판이 남아 있다. `masked_s3_key`가 아닌 키에 서명하면 검수 전 장면이 나간다.
- **확장**: 여러 시점 장면이 필요해지면 응답을 `{"stills": [...]}` 배열로 바꾸고, 첫 원소를 처음 보여줄 장면으로 둔다. 절차는 [11장 D-48 "되살릴 방법"](11-decisions.md#d-48-차량-선택용-정지-장면은-원본-영상-시작-장면-1장만-만든다).

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 (D-39) | 목록으로 |
| 409 | `MASKED_EXPIRED` | 보관 기간 30일이 지나 마스킹본이 파기됐다 (D-57, D-64). `message`에 파기 시각을 적는다 | 9번을 다시 불러 화면을 새로 그린다 |
| 409 | `INVALID_STATE` | 정지 장면이 아직 없다. `message`에 현재 상태를 적는다 | 상태를 다시 조회해(9번) 대기 화면을 보여준다 |

- **`MASKED_EXPIRED`를 `INVALID_STATE`보다 먼저 본다.** `videos` 행은 5.1의 소유자 확인에서 이미 읽으므로 조회가 늘지 않는다. 없는 키에 서명해 주면 브라우저가 S3의 404 XML을 받는다.
- 순서는 ① 열람기한이 지났거나 `masked_deleted_at`이 차 있으면 409 `MASKED_EXPIRED` ② `still_frames` 행이 없으면 409 `INVALID_STATE` ③ 그 밖에는 200이다. 끝 상태에서도 30일까지는 200이다 (D-80).
- `INVALID_STATE`가 되는 상태는 `uploading`·`upload_failed`(작업 행이 아직 없음, D-47), `queued`·`stills_running`(장면이 아직 없음)이다.
- **피해자는 관리자 검수가 끝난 뒤에만 받는다** (D-459). ② 다음에 피해자 계정이면 **상태가 `stage1_done`이거나 `input_completed_at`이 차 있을 때만** 200이고, 그 밖에는 409 `INVALID_STATE`다. 장면 행은 `still_review`에서 이미 있으므로 행이 있는지가 아니라 상태로 막는다. 막을 상태를 나열하지 않고 허용할 조건을 적는 이유: `still_masking`에서 `failed`가 되면 "검수 전 상태" 목록에 걸리지 않아 검수 전 장면이 나간다. 관리자 계정은 장면 행이 있으면 상태와 관계없이 받는다 (D-460).

### 41. `POST /api/videos/{video_id}/still/review` 정지 장면 검수

**관리자만 부른다** (D-459, D-460). 관리자는 10번으로 받은 마스킹된 정지 장면을 보고, 이상이 없으면 [이상 없음]을, 얼굴·번호판이 가려지지 않은 곳이 있으면 그 자리에 박스를 그려 제출한다. 박스를 받으면 워커가 그 자리를 더 가리고, 가리면 바로 `stage1_done`이 된다(전이 19). 검수는 한 번만 한다. 피해자는 [이상 없음]이 눌리거나 가리기가 끝난 뒤에야 정지 장면을 본다.

요청

```json
{"still_frame_id": 305, "boxes": [[120, 40, 180, 95], [1500, 700, 1620, 740]]}
```

| 키 | 뜻 |
|---|---|
| `still_frame_id` | 10번이 준 값. 이 영상의 장면이 아니면 422 |
| `boxes` | 더 가릴 박스. 원본 해상도 픽셀 `[x1, y1, x2, y2]`. **빈 배열이면 [이상 없음]**이다 |

성공: `200`

```json
{"status": "still_masking"}
```

- `boxes`가 `[]`이면 전이 17(`still_review` → `stage1_done`)이다. 응답의 `status`는 `stage1_done`이다.
- 박스가 있으면 `still_frames.review_boxes`에 저장하고 전이 18(`still_review` → `still_masking`)로 바꾼 뒤 `still_mask` 작업을 SQS에 넣고 GPU를 켠다. 워커가 1단계 마스킹본에 박스를 칠한다 (04장 `still_frames`).
- 두 경우 모두 `UPDATE ... WHERE status = 'still_review'` 한 트랜잭션에서 한다. 0행이면 409 `INVALID_STATE`다. 두 번 눌러도 한 번만 처리된다 (04장 4.4).
- `still_mask`는 커밋한 뒤에 넣는다 (5.1, D-471). 넣기에 실패하면 500 `INTERNAL_ERROR`이고, `still_masking`으로 남은 작업은 D-56이 다시 넣는다.
- `access_logs`에 `review_still`을 남긴다.

검증 (모두 422 `VALIDATION_FAILED`)

- 박스마다 정수 4개이고 `0 <= x1 < x2 <= width`, `0 <= y1 < y2 <= height`다. `width`·`height`는 `videos`의 영상 크기다.
- 박스는 **20개**를 넘지 않는다 (시작값). 요청 하나로 워커 작업을 키우지 못하게 한다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 403 | `ROLE_NOT_ALLOWED` | 피해자 계정 |
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 |
| 409 | `MASKED_EXPIRED` | 마스킹본이 파기됐다 (10번과 같다) |
| 409 | `INVALID_STATE` | `still_review`가 아니다. `message`에 현재 상태를 적는다 |
| 422 | `VALIDATION_FAILED` | 위 검증에 걸렸다 |

## 5.7 차량·파손 부위 입력 저장 API

사용자가 **고른 차량**(`det_id`)과 **파손 입력**(탐지 상황, 파손 부위 사각형, 내 차 바닥 네 모서리와 파손 변, 텍스트 설명, 사진)을 한 요청으로 받아 저장한다. 파손이 차의 어느 변에 있는지는 사용자가 고른다 (D-98).

- 차량은 10번이 내려 준 `detections`에서 고른다. 백엔드가 그 `det_id`의 `bbox`를 찾아 함께 저장한다 (D-65). 탐지와 맞추는 계산은 없다.
- **입력은 한 번만 받는다.** `input_completed_at`이 차 있으면 상태를 가리지 않고 409다. 화면이 저장 전에 확인창을 띄운다 (D-66, 07장).
- 사진을 넣을 때는 **18번으로 URL을 받아 S3에 먼저 올리고**, 받은 `photo_key`를 11번에 담는다. 사진은 JSON 본문에 넣지 않는다 (D-83).
  - 올리기가 실패하면 화면은 사진을 다시 올릴지, 사진 없이 저장할지 고르게 한다. 올리지 못한 사진의 키를 11번에 담지 않는다 (D-92).
  - 올린 사진을 다시 보는 URL은 주지 않는다. 입력 화면의 미리보기는 브라우저가 고른 로컬 파일을 쓴다 (D-92).

### 18. `POST /api/videos/{video_id}/input/photo` 파손 사진 업로드 URL 발급

요청

```json
{"filename": "IMG_0012.HEIC", "size_bytes": 3200000}
```

성공: `200`

```json
{"upload_url": "https://<prefix>-raw.s3.ap-northeast-2.amazonaws.com/videos/17/inputs/photo.heic?X-Amz-Algorithm=AWS4-HMAC-SHA256&...&X-Amz-Expires=900&X-Amz-Signature=...",
 "photo_key": "videos/17/inputs/photo.heic"}
```

- **먼저 기한을 본다.** 원본이 파기됐거나 열람기한이 지났으면 409 `RAW_EXPIRED`다 (D-102). 11번과 같은 검사다.
- **입력을 저장하기 전의 `stage1_done`에서만 받는다.** 그 밖의 상태이거나 `input_completed_at`이 차 있으면 409 `INVALID_STATE`다. 행을 잠글 필요는 없다. 늦게 발급돼도 11번이 이미 저장을 마쳤으면 올린 사진은 쓰이지 않고 30일에 함께 지워진다.
- 키는 `videos/{video_id}/inputs/photo.{ext}`다 (04장 4.9). `ext`는 `filename`의 마지막 `.` 뒤를 소문자로 바꾼 것이다. 원본 버킷 `PutObject`, 유효 시간은 01장 1.6(15분)과 `view_expires_at`까지 남은 시간 중 짧은 쪽이다 (D-41, D-102).
- **다시 부르면 같은 키의 URL을 새로 준다.** 사용자가 사진을 바꾸면 덮어쓴다. 확장자가 달라 키가 달라지면 앞 파일은 쓰이지 않고 남았다가 30일에 함께 지워진다. DB에는 아무것도 쓰지 않는다.
- 올리는 방법은 6번과 같다. **HTTP `PUT`으로 본문에 파일 바이트를 그대로** 보낸다.
- 서명에 `ContentLength`를 넣어, 알려준 크기와 다른 파일은 S3가 거절하게 한다. 20MB 제한을 S3에서도 지키기 위해서다.
- 새 IAM 권한은 필요 없다. 백엔드는 이미 원본 버킷에 `PutObject` 권한이 있다 (02장, 08장).

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 |
| 409 | `INVALID_STATE` | 입력을 받는 상태가 아니거나 입력이 이미 있다 |
| 409 | `RAW_EXPIRED` | 원본이 파기됐거나 열람기한이 지남 (D-102) |
| 422 | `UNSUPPORTED_FILE_TYPE` | 확장자가 `.jpg` `.jpeg` `.png` `.heic`가 아님. 확장자가 없는 경우도 포함 (01장 1.6) |
| 422 | `FILE_TOO_LARGE` | `size_bytes`가 20MB(01장 1.6)보다 큼 |
| 422 | `VALIDATION_FAILED` | `filename`이 비었거나 `size_bytes`가 0 이하 |

### 11. `PUT /api/videos/{video_id}/input` 차량·파손 부위 저장

요청

```json
{
  "still_frame_id": 305,
  "schema_version": 6,
  "vehicle": {"det_id": 1},
  "damage": {
    "visible": true,
    "damage_bbox": [940, 470, 1000, 610],
    "floor_corners": [[700, 640], [1010, 650], [960, 520], [760, 515]],
    "front_edge": 2,
    "damage_edges": [0],
    "description": "조수석 뒷문 아래가 긁혔어요",
    "photo_key": "videos/17/inputs/photo.heic"
  }
}
```

| 키 | 뜻 |
|---|---|
| `still_frame_id` | 어느 정지 장면 위에서 골랐는지. 10번 응답의 값을 그대로 보낸다 |
| `schema_version` | 아래 두 객체의 형식 번호. 지금은 `6`이다 (D-25, D-99, D-208) |
| `vehicle` | 사용자가 고른 차량. `{"det_id": N}` 하나다. 백엔드가 `bbox`를 채워 `vehicle_selections.payload`에 저장한다 (04장) |
| `damage` | `damage_inputs.payload`에 **그대로** 저장할 객체 (04장). `description`·`photo_key`는 선택이라 없으면 키를 뺀다 |

`vehicle`은 이 한 형태뿐이다. **차량 사각형을 직접 보내는 경로는 없다** (D-65).

성공: `200`

```json
{"status": "stage1_done", "input_done": true}
```

- `status`는 저장 뒤의 상태다. 화면은 이 값으로 다시 그리고 9번을 따로 부르지 않아도 된다. 상태는 워커가 2단계 메시지를 꺼낼 때 `stage2_running`으로 바뀐다 (전이 7).
- **PUT인 이유**: 같은 요청을 다시 보내도 DB가 바뀌지 않는다. 두 번째부터는 409다(아래 "상태별로 하는 일", D-66).

**`schema_version` 6의 검증 규칙** (D-25, D-65, D-92, D-99, D-208, D-231)

DB는 `payload`의 내용을 검사하지 않는다. 아래를 백엔드(Pydantic)가 검사하고, 하나라도 어긋나면 **아무것도 저장하지 않고** 422 `VALIDATION_FAILED`를 돌려준다. `message`에 어느 값이 왜 틀렸는지 적는다.

| # | 검사 | 어긋나면 |
|---|---|---|
| 1 | `schema_version`이 `6`이다 | 422. 모르는 형식을 저장하면 2단계 룰이 읽지 못한다 |
| 2 | `vehicle`은 `det_id` 키 하나, `damage`는 `visible`·`damage_bbox`·`floor_corners`·`front_edge`·`damage_edges`·`description`·`photo_key` 밖의 키를 갖지 않는다 (`extra="forbid"`) | 422. 오타 난 키가 조용히 저장되는 것을 막는다 |
| 3 | `det_id`가 **이 `still_frame_id`의 `detections`에 있다** | 422. 없는 차량을 고를 수 없다. 이 검사가 D-29의 "맞추는 기준"을 대신한다 |
| 4 | `det_id`는 정수다 | 422 |
| 5 | `visible`은 참/거짓 값이고 반드시 있다 | 422 |
| 6 | `visible`과 관계없이 `damage_bbox`가 있고, **정수 4개** `[x1, y1, x2, y2]`이며 `0 <= x1 < x2 <= width`, `0 <= y1 < y2 <= height` | 422 |
| 7 | (비워 둔다) `damage_bbox`가 고른 차량 `bbox` 안에 있는지는 검사하지 않는다. 영상 프레임 범위는 6번이 본다 (D-231) | — |
| 8 | `still_frame_id`가 **이 작업의** `still_frames` 행이다 | 422 |
| 9 | `description`이 있으면 문자열이고 1~500자다 (01장 1.6) | 422 |
| 10 | `photo_key`가 있으면 **이 영상의 사진 키** `videos/{video_id}/inputs/photo.{ext}`(18번이 준 값)와 같다 | 422. 남의 파일이나 원본 영상 키를 가리키지 못하게 한다 |
| 11 | `floor_corners`가 반드시 있고 **정수 점 4개** `[[x, y], ...]`이며, 점마다 `0 <= x <= width`, `0 <= y <= height`다. 같은 점이 두 번 나오지 않는다 | 422 |
| 12 | 네 모서리를 찍은 순서대로 이은 사각형의 **마주 보는 변이 서로 만나지 않는다**(변 0과 2, 변 1과 3). 볼록한지는 보지 않는다 | 422. 꼬인 사각형은 차의 바닥으로 읽을 수 없다 |
| 13 | `damage_edges`가 반드시 있고 0~3의 정수 1개, 또는 서로 다른 2개다. 2개면 번호 차이가 1 또는 3(이웃한 변)이다 | 422. 두 변은 모서리 파손일 때만 고르므로 이웃해야 한다 (D-98) |
| 14 | `front_edge`가 반드시 있고 0~3의 정수 하나다. `damage_edges`와 겹쳐도 된다 | 422. 범위 밖 번호는 워커가 없는 변을 읽게 된다 (D-194, D-208) |

- `visible=false`의 사각형은 실제로 보이는 파손 표면이 아니라, CCTV에 보이지 않더라도 파손 부위가 있는 영상 좌표상의 위치다. 파손이 있을 자리에 작은 사각형을 드래그해 입력한다 (D-92, D-165).
- 좌표는 원본 해상도 기준 픽셀이다 (5.1). 정지 장면 이미지도 원본 해상도로 저장하므로(5.6) 프론트는 화면 좌표를 이미지 원본 크기로 되돌려 보낸다.
- **해상도 범위를 검사한다.** `videos.width`·`height`를 기준으로 두 경우 모두 검사한다. 프론트는 이미지 표시 배율과 여백을 제거해 원본 픽셀 좌표로 변환한다.
- **7번은 번호만 남긴다.** 다른 물체에 가려지면 탐지 `bbox`가 차를 덜 감싸서, 가려진 쪽의 파손 위치를 입력할 수 없게 되기 때문이다. 8~14번은 07장과 프론트 코드가 번호로 가리키므로 당기지 않는다 (D-231).
- **11~14번의 변 번호는 찍은 순서로 정한다.** 변 i는 `floor_corners[i]`에서 `floor_corners[(i+1) % 4]`까지다(04장). 화면에 안 보이는 모서리는 사용자가 짐작해 찍으므로 볼록한지는 검사하지 않는다 (D-98, D-99).
- 8번은 남의 작업의 장면 번호를 저장하지 않기 위한 검사다. `still_frame_id`는 `video_id`와 달리 주소에 없지만 순차 번호라 추측할 수 있다 (D-39와 같은 이유).
- **10번은 S3에 파일이 있는지 보지 않는다.** 키 모양만 본다. 사용자가 올리다 실패했으면 워커가 사진을 읽지 못하고 사진 없이 진행한다 (06장 6.6 "없으면 뺀다").
- **저장하는 값은 `vehicle_selections`에 `{"det_id": N, "bbox": [...]}`, `damage_inputs`에 `damage` 그대로다** (04장). `bbox`는 백엔드가 3번에서 찾은 탐지 결과를 복사한 것이다. 룰은 `bbox`만 읽는다 (D-65). 두 행 모두 `schema_version` 6으로 저장한다.
- 형식이 바뀌면 `schema_version`을 올리고 이 표에 새 번호의 규칙을 더한다. 저장된 옛 데이터는 버린다 (D-25).

**상태별로 하는 일** (전이 7, D-66, D-81)

| 지금 `status` | 입력이 이미 있나 | 하는 일 |
|---|---|---|
| `stage1_done` | 없음 | 두 행을 만들고 `input_completed_at`을 찍는다. **2단계 작업을 SQS에 넣고 GPU를 켠다** (전이 7). 상태는 워커가 바꾼다 |
| 아무 상태 | **있음** | 409 `INVALID_STATE`. 입력은 한 번뿐이다 (D-66) |
| 그 밖 | 없음 | 409 `INVALID_STATE` |

- **입력은 한 번만 받는다. 저장한 뒤에는 고칠 수 없다** (D-66). `input_completed_at`이 차 있으면 상태를 가리지 않고 거절한다.
- 대신 **화면이 저장 전에 확인창**을 띄운다. 고른 차량과 그린 파손 부위를 다시 보여주고 "저장한 뒤에는 고칠 수 없습니다"를 알린다 (07장).
- `PUT`이지만 같은 요청을 두 번 보내면 두 번째는 409다. 되풀이해도 **DB가 바뀌지 않는다**는 뜻에서는 그대로다.
- 화면은 9번 응답의 `input_done`이 `true`면 입력 화면을 열지 않는다 (5.5, 07장). [다시 입력] 버튼은 없다.
- **GPU를 항상 켜는 이유**: 입력은 정지 장면이 나온 뒤 사용자가 언제든 하므로, 그사이 GPU가 유휴로 꺼졌을 수 있다(D-15). 이미 켜져 있으면 켜기 요청은 아무 일도 하지 않는다.

**백엔드가 하는 일** (D-471)

```
트랜잭션 시작
  0) 원본이 파기됐거나(videos.raw_deleted_at이 차 있음) 열람기한이 지났으면
     롤백하고 409 RAW_EXPIRED                                           (D-92, D-102)
  1) SELECT status, input_completed_at FROM analysis_jobs
      WHERE video_id = :video_id FOR UPDATE          -- 행을 잠근다
     → input_completed_at이 차 있으면 롤백하고 409 INVALID_STATE (D-66)
     → status가 stage1_done이 아니면 롤백하고 409 INVALID_STATE (message에 현재 상태)
  2) SELECT detections FROM still_frames WHERE id = :still_frame_id AND analysis_job_id = :job_id
     → 행이 없으면 422 (검증 8)
     → det_id를 보냈는데 detections에 없으면 422 (검증 3). 있으면 그 bbox를 꺼낸다
  3) INSERT INTO vehicle_selections (..., payload) VALUES (..., :payload)   -- 덮어쓰기 없음 (D-66)
  4) INSERT INTO damage_inputs ...  (같은 방법)
  5) UPDATE analysis_jobs SET input_completed_at = now(), updated_at = now()
      WHERE id = :job_id
커밋
6) SQS에 {"job_id": 42, "kind": "stage2"} 넣기 → 실패하면 500 INTERNAL_ERROR. 입력은 남고 D-56이 다시 넣는다
7) GPU EC2 켜기를 요청한다. 실패해도 200이다 (D-15, D-42)
```

- 0)은 **입력 화면을 열어 둔 채 기한을 넘긴 경우**를 막는다. 막지 않으면 2단계가 SQS에 들어가고, 원본이 없어 워커가 `failed`로 바꾼다. 그러면 사용자는 "기간 끝"이 아니라 "분석 실패"를 보게 된다 (D-102).
- 1)의 `FOR UPDATE`는 **같은 입력이 동시에 두 번 오는 경우**를 막는다(저장 버튼 두 번 누름, 탭 두 개). 잠그지 않으면 둘 다 "입력 없음"을 보고 2단계 작업을 두 번 넣는다. 잠그면 나중 요청은 `input_completed_at`이 찬 것을 보고 409가 된다.
- 두 입력을 **한 트랜잭션에서** 쓰므로 "차량만 저장되고 파손 부위가 없는" 행이 남지 않는다 (D-36).
- 2)가 **탐지와 맞추는 계산을 대신한다.** 사용자가 고른 번호가 실제 탐지 결과에 있는지만 보면 되므로 겹침 비율 같은 기준이 없다 (D-65).
- `ON CONFLICT`가 필요 없다. 1)에서 이미 입력이 있으면 거절하므로 3)·4)의 INSERT는 항상 새 행이다 (D-66). UNIQUE 제약과 부딪히면 그것은 경합이고, `FOR UPDATE`가 막는다.
- 저장된 입력을 **돌려주는 API는 두지 않는다.** 저장한 뒤에는 고칠 수 없으므로 다시 그릴 일이 없다 (D-66).

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 409 | `INVALID_STATE` | 입력이 이미 있거나(D-66) 입력을 받는 상태가 아니다. `message`에 어느 쪽인지와 현재 상태를 적는다 | 상태를 다시 조회해(9번) 화면을 새로 그린다 |
| 409 | `RAW_EXPIRED` | 원본이 파기됐거나 열람기한이 지남 (D-102) | 9번을 다시 불러 화면을 새로 그린다 |
| 422 | `VALIDATION_FAILED` | 위 검증 규칙에 어긋남 | 다시 그리게 한다 |
| 500 | `INTERNAL_ERROR` | SQS에 넣지 못함. 입력은 저장됐고 D-56이 다시 넣는다 | 상태를 다시 조회해(9번) 화면을 새로 그린다 |

## 5.8 후보 묶음 조회·[다음] API

후보 묶음(최대 10건, 01장 1.6)을 보여주고, [다음] 한 번으로 묶음 전체를 "못 찾음"으로 넘긴다 (D-37). 이미 넘긴 이전 묶음도 다시 불러 볼 수 있다 (D-79).

후보는 **두 목록**으로 나뉜다. 점수가 나온 후보는 후보군 목록(`main`), VLM의 답이 요구한 형식이 아니라 파싱이 3번 실패한 후보는 파싱 실패 목록(`parse_failed`)이다. 화면은 두 목록을 탭으로 오가며 따로 넘긴다. 묶음 번호와 남은 후보 수도 목록마다 따로 센다 (D-93, D-99).

### 12. `GET /api/videos/{video_id}/batch` 묶음 조회

요청 본문 없음. **후보 확인 화면을 열 때, [이전]·[다음]으로 묶음을 옮길 때, 재생 URL이 만료됐을 때 부른다** (D-41, D-79).

| 쿼리 | 뜻 |
|---|---|
| `list` (선택) | 볼 목록. `main`(후보군) 또는 `parse_failed`(파싱 실패). 빼면 `main` |
| `batch_no` (선택) | 그 목록에서 볼 묶음 번호. 빼면 그 목록의 `latest_batch_no`를 준다. 1 이상 `latest_batch_no` 이하만 받는다 |

성공: `200`

```json
{
  "list": "main",
  "batch_no": 1,
  "unavailable": 0,
  "candidates": [
    {"candidate_clip_id": 1187, "rank": 1,
     "start_sec": 13235.0, "end_sec": 13265.0,
     "clip_url": "https://<prefix>-masked.s3.ap-northeast-2.amazonaws.com/videos/17/clips/1187.mp4?X-Amz-Algorithm=..."},
    {"candidate_clip_id": 1188, "rank": 2,
     "start_sec": 51102.0, "end_sec": 51132.0,
     "clip_url": "https://<prefix>-masked.s3.ap-northeast-2.amazonaws.com/videos/17/clips/1188.mp4?X-Amz-Algorithm=..."}
  ],
  "lists": {
    "main":         {"latest_batch_no": 1, "remaining": 20, "done": false, "unavailable": 0, "total": 30},
    "parse_failed": {"latest_batch_no": 1, "remaining": 0,  "done": false, "unavailable": 0, "total": 3}
  }
}
```

| 키 | 뜻 |
|---|---|
| `list` | 이 응답이 담은 목록. 요청의 `list`와 같다 |
| `batch_no` | 이 응답이 담은 묶음 번호. 목록마다 1부터 |
| `unavailable` | 이 묶음에서 클립을 끝내 만들지 못해 볼 수 없는 후보 수. 이 후보들은 `candidates`에 넣지 않는다 (D-109) |
| `candidate_clip_id` | 고정할 때 14번에 보내는 번호 (D-35) |
| `rank` | 목록별 순위. `main`은 점수순, `parse_failed`는 `start_sec` 오름차순이며 배열은 `rank` 순이다(D-177) |
| `vlm_score` | 후보의 VLM 점수(0~100). 사용자에게 그대로 보인다. `parse_failed` 목록에서는 `null`이다 |
| `start_sec`·`end_sec` | 클립이 원본 영상의 어느 구간인지 (04장 4.7) |
| `clip_url` | 마스킹본 클립의 재생용 URL. 유효 시간 15분 (D-41) |
| `lists` | 두 목록의 요약. 키는 `main`·`parse_failed`이고 늘 둘 다 들어 있다. 화면은 보고 있지 않은 탭의 상태도 여기서 본다 (D-99) |
| `lists.*.latest_batch_no` | 그 목록에서 볼 수 있는 마지막 묶음 번호. 미리 준비해 둔 다음 묶음은 여기에 들지 않는다 (D-82). 목록이 비어 있으면 `null` |
| `lists.*.remaining` | 그 목록에서 [다음 묶음 받기]를 누르면 더 볼 수 있는 후보 수. 어느 묶음을 보든 같은 값이다. `0`이면 마지막 묶음까지 왔다 |
| `lists.*.done` | 그 목록의 후보를 끝까지 다 넘겼는지(`unseen` 후보가 0개). 다 넘겨도 묶음 번호는 그대로라(D-99) `remaining`이 `0`인 것만으로는 "마지막 묶음을 아직 안 넘김"과 구분되지 않는다. 비어 있는 목록도 `true`다 |
| `lists.*.unavailable` | 그 목록 전체에서 열람 불가인 후보 수 (D-109) |
| `lists.*.total` | 그 목록의 전체 후보 수(열람 불가 포함). 후보는 2단계 끝에 모두 만들어지므로 [다음]을 눌러도 바뀌지 않는다. 목록이 비어 있으면 `0`. 화면은 탭 숫자로 쓴다 (C-20, 07장) |

- **[다음 묶음 받기]는 `status`가 `ready`이고, 보고 있는 묶음이 그 목록의 `latest_batch_no`이고, 그 목록의 `done`이 `false`일 때 보인다.** 13번에는 그 목록과 묶음 번호를 보낸다 (D-82, D-99).
- **종료를 위한 예외(D-203)**: `status = ready`인데 두 목록의 `done`이 모두 `true`인 경우에도, 현재 보고 있는 목록의 최신 묶음에는 [다음 묶음 받기]를 표시한다. 전부 열람 불가이면 `unseen`이 없어 `done`이 먼저 `true`가 되기 때문이다. 동일한 13번에 `list`·`batch_no`를 보내 기존 처리로 `exhausted`까지 진행한다. 응답이 아직 `ready`이면 갱신된 최신 묶음에서 같은 규칙을 적용한다. 새 종료 API나 자동 종료 전이는 추가하지 않는다.
- **VLM 점수는 `vlm_score`로 돌려준다.** `main` 배열은 점수순이고, `parse_failed` 배열은 영상 시간순이다(D-177). 점수는 접촉 근거의 강도이며 사고 확률이 아니다(PRD 3.4). KPI 집계(09장)는 DB에서 읽는다.
- **후보 번호(`candidates.id`)도 돌려주지 않는다.** 고정 API가 클립 번호만 받기 때문이다 (D-35).
- 클립은 본인 차량 주변을 크롭한 16:9 영상이다(D-70, D-175). 크롭 영역(`candidate_clips.crop_bbox`)은 응답에 넣지 않는다 (D-176).
- 후보 하나에 클립이 여러 개면(다시 만든 경우, D-32) **가장 최근 것 하나**를 준다.

```sql
SELECT DISTINCT ON (d.id)
       d.rank, c.id AS clip_id, d.start_sec, d.end_sec, c.masked_s3_key
  FROM candidates d
  JOIN candidate_clips c ON c.candidate_id = d.id AND c.status = 'done'
 WHERE d.analysis_job_id = :job_id
   AND d.list_kind = :list
   AND d.batch_no = :batch_no   -- 쿼리의 batch_no, 없으면 그 목록의 latest_batch_no
 ORDER BY d.id, c.id DESC;      -- 후보마다 가장 최근 클립 1개. 바깥에서 rank로 다시 정렬한다
```

- **열람 불가 후보(`unavailable`)는 `candidates` 배열에 넣지 않고 `unavailable`로 수만 알린다 (D-109).** 묶음이 10건이 아니라 9건으로 보일 수 있고, 화면은 "이 묶음에 열람 불가 N건"을 보인다. 묶음 전체가 열람 불가이면 배열이 비어 있을 수 있다.
- `remaining`은 그 목록에서 지금 보여주는 묶음 뒤에 남은 후보 수다. 미리 준비해 둔 묶음과 아직 묶음에 들어가지 않은 후보를 함께 센다. 이번 묶음의 후보는 세지 않는다 (D-82). `done`은 그 목록에 `unseen` 후보가 하나도 없는지다. `total`은 판단과 상관없이 그 목록의 후보를 모두 센다. 두 목록을 한 번에 센다.

```sql
SELECT list_kind,
       count(*) FILTER (WHERE verdict = 'unseen'
                          AND (batch_no IS NULL OR batch_no > CASE list_kind
                          WHEN 'main' THEN :current_batch_no
                          ELSE :current_failed_batch_no END)) AS remaining,
       count(*) FILTER (WHERE verdict = 'unseen') AS unseen,           -- 0이면 done
       count(*) FILTER (WHERE verdict = 'unavailable') AS unavailable, -- D-109
       count(*) AS total                                               -- C-20
  FROM candidates
 WHERE analysis_job_id = :job_id
 GROUP BY list_kind;               -- 행이 없는 목록은 remaining 0, done true, total 0
```

- **후보가 0건인 작업에는 이 API를 부를 수 없다.** 후보가 0건이면 워커가 `ready`를 거치지 않고 바로 `exhausted`로 보내므로(04장 전이 14), 이 API는 409를 돌려준다. 화면은 9번의 `status`와 `candidate_total`을 보고 "후보 구간이 탐지되지 않았다"를 띄운다. 사건이 없다는 뜻이 아니다 (PRD 3.5, D-50).
- **후보군 목록은 후보가 1건이라도 있으면 비지 않는다.** 파싱 실패가 30%를 넘으면 작업이 `failed`가 되므로(04장 전이 13) 모든 후보가 파싱 실패 목록으로 갈 수 없다. 파싱 실패 목록은 보통 비어 있고, 그때 `list=parse_failed`로 부르면 422다. 화면은 `lists.parse_failed.latest_batch_no`가 `null`인 것을 보고 탭을 어떻게 보일지 정한다 (07장).

**부를 수 있는 상태와 `latest_batch_no`** (D-79)

| `status` | 부를 수 있나 | `latest_batch_no` |
|---|---|---|
| `ready` | 예 | 그 목록의 지금 묶음 번호. `main`은 `current_batch_no`, `parse_failed`는 `current_failed_batch_no` |
| `batch_running` | 예. [다음]을 누른 목록은 이전 묶음만 | [다음]을 누른 목록은 지금 묶음 번호 − 1. 이미 넘긴 묶음 중 마지막이다. 만드는 중인 묶음은 클립이 덜 만들어져 보여주지 않는다. 다른 목록은 지금 묶음 번호 그대로다 |
| 그 밖 | 아니오. 409 `INVALID_STATE`. 끝 상태(`finished`·`exhausted`)에서는 후보 확인을 받지 않고, 고정한 사건 지점은 15번으로 본다 (D-80) | |

- `batch_running`일 때 어느 목록이 만드는 중인지는 따로 저장하지 않는다. 목록마다 지금 묶음의 클립 중 `pending`·`running`이 있거나 지금 묶음 번호가 매겨진 후보가 아직 없으면 만드는 중으로 보고 1을 뺀다(13번의 "준비됐다"와 같은 기준). 후보에 번호를 매기고 클립 행을 만드는 일은 워커가 [다음] 뒤에 하므로, 그 사이에도 빈 묶음을 보여주지 않는다 (D-169). `ready`에서는 두 목록의 지금 묶음이 늘 준비돼 있어 이 조회를 하지 않는다.
- `max(batch_no)`를 쓰면 안 된다. 워커가 항상 한 묶음 앞서 번호를 매겨 두므로(D-68) 준비 중인 묶음이 보이게 된다. `analysis_jobs.current_batch_no`·`current_failed_batch_no`가 목록별 "지금 보여주는 묶음"이라 행 하나만 읽으면 된다 (04장, D-82, D-99).
- **이전 묶음을 볼 때도 `access_logs`에 `view_clip`을 남긴다.** 재생 URL을 발급하는 것은 같기 때문이다 (08장).

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 409 | `MASKED_EXPIRED` | 보관 기간이 끝나 마스킹본이 파기됐거나 열람기한이 지났다(D-57, D-92). `message`에 파기 시각을 적는다 | 보관 기간 종료 화면으로 전환한다. 9번을 재조회해도 만료 상태를 유지한다 |
| 409 | `INVALID_STATE` | 위 표에서 부를 수 없는 상태(분석 중, 끝 상태, 후보 0건). `message`에 현재 상태를 적는다 | 상태를 다시 조회해(9번) 맞는 화면으로 간다 |
| 422 | `VALIDATION_FAILED` | `list`가 `main`·`parse_failed`가 아니거나, 그 목록이 비었거나, `batch_no`가 1보다 작거나 그 목록의 `latest_batch_no`보다 큼 | 쿼리 없이 다시 불러 후보군 목록의 마지막 묶음을 연다 |

### 13. `POST /api/videos/{video_id}/batch/next` [다음] (묶음 전체 "못 찾음")

요청

```json
{"list": "main", "batch_no": 1}
```

성공: `200`

```json
{"status": "ready",
 "lists": {
   "main":         {"latest_batch_no": 2, "remaining": 10, "done": false, "unavailable": 0, "total": 30},
   "parse_failed": {"latest_batch_no": 1, "remaining": 0,  "done": false, "unavailable": 0, "total": 3}}}
```

- **보통 `ready`가 온다.** 워커가 다음 묶음을 미리 만들어 두므로 곧바로 12번으로 다음 묶음을 연다 (D-68). 준비가 끝나기 전에 누르면(2단계가 묶음 1 뒤에 `ready`가 되므로 묶음 2를 가리는 중일 때를 포함한다, D-439) `batch_running`이 오고, 화면은 9번으로 `ready`가 될 때까지 기다린다.
- **`lists`는 12번과 같은 형식이다.** 넘긴 목록에 남은 후보가 없었으면 그 목록의 `done`이 `true`가 된다. 다른 목록에 `unseen` 후보가 남았으면 `status`는 `ready` 그대로이고, 화면은 그 탭에 "이 목록은 다 확인했다"를 보여준다 (D-99, 07장).
- 두 목록 모두 남은 후보가 없으면 `status`가 `exhausted`다. 화면은 "후보 전부 확인 완료"를 보여준다 (PRD 3.6).
- **요청에 지금 보고 있는 목록과 묶음 번호를 함께 보낸다.** `list`는 빼면 422다. 잘못된 목록의 묶음을 "못 찾음"으로 넘기지 않기 위해서다. 화면이 오래돼 이미 다음 묶음으로 넘어간 뒤에 [다음]을 누르면, 사용자가 보지도 않은 묶음이 "못 찾음"이 된다. 번호가 다르면 409로 막는다.
- **화면은 그 목록의 마지막 묶음(`batch_no` = `latest_batch_no`)을 보고 `status`가 `ready`일 때만 이 API를 부른다.**
  - [다음 ▶]: 그 목록의 `done`이 `false`이고 `remaining`이 1 이상이면 확인창 없이 부른다. 이전 묶음을 보는 중에 [다음 ▶]은 이미 받은 묶음으로 옮기는 것일 뿐 이 API를 부르지 않는다 (07장, D-79, D-190).
  - [확인 끝내기]: 그 목록의 `remaining`이 `0`인 마지막 페이지에서는 [다음 ▶]을 막고, 이 버튼이 확인창 뒤 이 API를 부른다 (17번, D-225).
  - 예외: 두 목록의 `done`이 모두 `true`인데 `status`가 `ready`면 [다음 ▶]이 확인창 뒤 이 API를 불러 `exhausted`로 끝낸다 (D-203).
- **마지막 페이지에서 보낼 때는 늘 확인창을 띄우고, 다른 목록의 `done`에 따라 문구가 다르다.** 다른 목록도 `done`이면 넘긴 뒤 `exhausted`(끝 상태)가 되어 더는 [찾음]을 누를 수 없다고 알린다. 다른 목록에 볼 후보가 남았으면 이 목록만 끝난다고 알린다 (D-79, D-80, D-99, D-225, 07장).

**백엔드가 하는 일** (전이 10·12, D-37, D-82, D-471)

```
트랜잭션 시작
  0) 원본이 파기됐거나(videos.raw_deleted_at이 차 있음) 열람기한이 지났으면
     롤백하고 409 RAW_EXPIRED                                           (D-52, D-92)
  1) SELECT status, current_batch_no, current_failed_batch_no FROM analysis_jobs
      WHERE video_id = :video_id FOR UPDATE
     → ready가 아니면 롤백하고 409 INVALID_STATE
     → 요청의 batch_no(= n)가 그 목록의 묶음 번호(main은 current_batch_no,
       parse_failed는 current_failed_batch_no)와 다르면 롤백하고 409 INVALID_STATE
  2) UPDATE candidates SET verdict = 'not_found', verdict_at = now()
      WHERE analysis_job_id = :job_id AND list_kind = :list
        AND batch_no = :n AND verdict = 'unseen'
  3) 그 목록의 묶음 n+1을 본다
     있고 준비됐다     → 그 목록의 묶음 번호 = n+1. 상태는 ready 그대로
     만드는 중이거나,
     없는데 그 목록에 번호 없는 후보가 남았다
                       → 그 목록의 묶음 번호 = n+1, status = 'batch_running'   (전이 10)
     둘 다 아니다      → 작업에 unseen 후보가 없으면 status = 'exhausted'      (전이 12)
                         남았으면 상태도 묶음 번호도 그대로 둔다               (D-99)
     (바꿀 때는 updated_at = now())
커밋
4) 그 목록에 번호 없는 후보(batch_no IS NULL)가 남았거나, 3)에서 상태를 batch_running으로 바꿨으면
     SQS에 {"job_id": 42, "kind": "next_batch"} 넣기 → 실패하면 500 INTERNAL_ERROR
     (batch_running은 D-56이, ready로 남은 미리 만들기는 다음 [다음]이 다시 넣는다)
5) 4)를 했으면 GPU EC2 켜기를 요청한다. 실패해도 200이다 (D-42)
```

- **"준비됐다"는 묶음 n+1 후보의 클립 중 `pending`·`running`이 하나도 없다는 뜻이다.** `failed`는 준비된 것으로 본다. 다시 시도할 클립은 새 `pending` 행으로 생기므로 그동안은 준비 안 된 것으로 보인다 (D-109). 워커는 후보에 `batch_no`를 매기는 트랜잭션에서 `pending` 클립 행을 함께 만들므로, 번호가 매겨졌는데 클립 행이 없는 순간은 없다 (04장 4.4).
- 4)는 3)의 결과와 상관없이 한다. 묶음 n+1이 준비됐으면 워커는 n+2를 만들고, n+1이 아직이면 워커가 그 목록은 "이미 앞서 있음"으로 보고 건너뛴다. 워커는 그 전에 `pending` 클립부터 마저 만든다(04장 4.4, D-99). 메시지가 남아도 해가 없게 해 두어, 백엔드가 워커의 진행을 따지지 않아도 된다.
- **D-439 차**: 3)에서 `batch_running`으로 바꾼 경우에는 번호 없는 후보가 없어도 `next_batch`를 넣는다 (e783658).
- `batch_running`에서 `ready`로 되돌리는 것은 워커다(전이 11). 두 목록의 지금 묶음(`current_batch_no`·`current_failed_batch_no`)에 `pending`·`running` 클립이 없고 `status = 'batch_running'`일 때만 바꾼다(04장 4.4, D-168).

- 2)의 `verdict_at`은 묶음 후보 전부가 같은 값이다 (04장 `candidates`). **열람 불가 후보는 `unseen`이 아니어서 2)가 바꾸지 않는다.** `unseen`만 세므로 `exhausted`에 이르는 데에도 걸리지 않는다 (D-109).
- 같은 묶음 번호로 요청이 동시에 두 번 와도 1)의 `FOR UPDATE`와 `WHERE status = 'ready'` 조건 때문에 한쪽만 처리된다. 다른 쪽은 409를 받고 다시 조회한다. 프론트는 첫 요청을 보낸 뒤 버튼을 막는다.
  - 다 넘긴 목록은 묶음 번호가 그대로라, 같은 요청을 다시 보내면 409가 아니라 200이 온다. 2)가 바꾸는 행이 없어 결과는 같다.
- **0)이 필요한 이유는 프론트를 믿을 수 없기 때문이다.** 화면은 9번의 `raw_deleted`를 보고 버튼을 감추지만, 그 값은 마지막 조회 시점의 것이다. 화면을 열어 둔 사이에 원본이 파기되면 낡은 화면에 버튼이 남아 있다. 서버가 막지 않으면 SQS에 작업이 들어가고, 워커가 원본을 찾지 못해 `failed`가 된다 — 보관 기간이 지난 것이 "분석 실패"로 보인다.
  - 이 검사에 추가 조회는 없다. `videos` 행은 소유자 확인(5.1)을 위해 이미 읽은 상태다.
- `next_batch` 메시지에 묶음 번호와 목록을 넣지 않는다. 워커가 목록마다 `max(batch_no) + 1`을 계산한다 (04장 4.6).
- 응답의 `lists`는 커밋 뒤 12번과 같은 SQL로 센다.
- [다음]을 누르면 보통 다음 묶음이 바로 나온다. 미리 만든 묶음이 준비되기 전에 누르면(`ready` 직후 묶음 2가 끝나기 전 포함, D-439) `batch_running`이 되고, 그동안 클립을 비식별화하고 GPU가 꺼져 있었으면 부팅이 더해진다. 화면은 9번으로 `ready`가 될 때까지 기다린다 (07장).

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 409 | `INVALID_STATE` | `ready`가 아니거나, 보낸 `batch_no`가 그 목록의 지금 묶음이 아님. `message`에 현재 상태와 묶음 번호를 적는다 | 12번을 다시 불러 화면을 새로 그린다 |
| 409 | `RAW_EXPIRED` | 원본이 파기됐거나 열람기한이 지나(D-52, D-92) 다음 묶음을 만들 수 없음. `message`에 파기 시각을 적는다 | 보관 기간 종료 화면으로 전환한다. DB 파기 표시가 아직 없어도 만료 상태를 유지한다 |
| 422 | `VALIDATION_FAILED` | `list`가 없거나 `main`·`parse_failed`가 아님. `batch_no`가 없거나 1보다 작음 | |
| 500 | `INTERNAL_ERROR` | SQS에 넣지 못함. 넘긴 결과는 저장됐다 | 12번을 다시 불러 화면을 새로 그린다 |

## 5.9 사건 지점 고정·확인 끝내기 API

"찾음"은 `pinned_incidents` 행 하나로만 기록한다. 파일을 복사하지 않는다 (D-32, D-35). **한 작업에서 여러 장면을 고정할 수 있고**, 고정해도 상태는 바뀌지 않는다. 사용자가 [확인 끝내기] ([17번](#17-post-apivideosvideo_idfinish-확인-끝내기))를 누르면 끝난다 (D-80). 해제는 [확인 끝내기] 전까지 [20번](#20-delete-apivideosvideo_idpincandidate_clip_id-고정-해제)으로 할 수 있다 (D-181).

### 14. `POST /api/videos/{video_id}/pin` 사건 지점 고정

요청

```json
{"candidate_clip_id": 1187}
```

- 12번 응답의 `candidate_clip_id`를 그대로 보낸다. 후보 번호는 받지 않는다. 두 번호를 따로 받으면 서로 다른 후보를 가리킬 수 있기 때문이다 (D-35).
- 화면은 확인창 없이 바로 보낸다. 고정 뒤에는 [확인 끝내기] 전까지 20번으로 해제할 수 있다 (D-181, D-190, 07장).

성공: `200` — 본문은 **15번과 같다**(이 작업의 고정 목록 전체). 화면이 이어서 15번을 부르지 않아도 "확정됨" 표시를 그릴 수 있다.

**백엔드가 하는 일** (D-35, D-79, D-80)

```
0) 열람기한이 지났거나 masked_deleted_at이 차 있으면 409 MASKED_EXPIRED   (D-92)
1) 클립 확인: 이 작업의 클립인가, status가 done인가 (04장 pinned_incidents의 쿼리)
   → 없으면 404 CLIP_NOT_FOUND
2) INSERT ... SELECT ... WHERE status IN ('ready', 'batch_running')
   ON CONFLICT (analysis_job_id, candidate_clip_id) DO NOTHING   (04장의 쿼리)
   → 0행이면 상태를 다시 읽는다
      - ready·batch_running이면 이미 고정한 클립이다 → 200 (새 행 없이)
      - 그 밖이면 409 INVALID_STATE
```

- **상태를 바꾸지 않는다.** 행 하나를 넣을 뿐이라 트랜잭션을 따로 묶지 않는다. 2)의 SELECT에 `FOR SHARE`를 붙여 17번·13번과 순서를 정한다(직렬화). 고정이 먼저면 고정을 포함한 채로 끝나고, 끝내기가 먼저면 409 `INVALID_STATE`다 (04장 `pinned_incidents`, D-101).
- **같은 클립을 두 번 고르면 200이다.** 버튼을 빠르게 두 번 누른 경우라 에러로 알릴 이유가 없다. `access_logs`의 `pin_incident`는 새 행이 생겼을 때만 남긴다. 응답에 재생 URL이 클립마다 나가므로 `view_clip`도 15번처럼 응답의 클립마다 한 행씩 남긴다 (D-170).
- 1)의 확인이 빠지면 남의 클립 번호로 고정해 그 재생 URL을 받을 수 있다. FK는 클립이 있는지만 볼 뿐 어느 작업의 것인지는 보지 않는다 (D-35).
- **이전 묶음의 클립으로도 고정된다**(`verdict`가 `not_found`여도 막지 않는다). [다음]으로 넘긴 뒤에 이전 묶음에 사건이 있었다는 것을 깨닫는 경우를 위해서다 (D-79).
  - `batch_running`(다음 묶음을 만드는 중)에도 고정된다. 상태가 바뀌지 않으므로 만들던 묶음도 그대로 이어진다.
  - 끝 상태(`finished`·`exhausted`)에서는 고정할 수 없다. 그래서 화면이 마지막 묶음을 넘기기 전과 [확인 끝내기] 전에 확인창을 띄운다 (D-79, D-80, 07장).
- SQS에 넣지 않고 GPU도 켜지 않는다.

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 404 | `CLIP_NOT_FOUND` | 이 작업의 클립이 아니거나, 없거나, `status`가 `done`이 아님 | 12번을 다시 불러 화면을 새로 그린다 |
| 409 | `MASKED_EXPIRED` | 열람기한이 지나 재생 URL을 줄 수 없다(D-92). 고정하지 않는다 | 보관 기간 종료 화면으로 전환한다. 9번을 재조회해도 만료 상태를 유지한다 |
| 409 | `INVALID_STATE` | `ready`·`batch_running`이 아님(분석 중이거나 끝 상태). `message`에 현재 상태를 적는다 | 상태를 다시 조회한다(9번) |
| 422 | `VALIDATION_FAILED` | `candidate_clip_id`가 없거나 정수가 아님 | |

### 15. `GET /api/videos/{video_id}/pin` 고정된 사건 지점 조회

요청 본문 없음. 후보 확인 화면에서 "확정됨" 표시를 그릴 때, 결과 화면을 열 때, 재생 URL이 만료됐을 때 부른다 (D-41).

성공: `200` — 고정한 순서(`pinned_at` 오름차순)의 배열

```json
[
  {"candidate_clip_id": 1187,
   "start_sec": 13235.0, "end_sec": 13265.0,
   "est_start_at": "2026-09-17T03:40:35+09:00", "est_end_at": "2026-09-17T03:41:05+09:00",
   "clip_url": "https://<prefix>-masked.s3.ap-northeast-2.amazonaws.com/videos/17/clips/1187.mp4?X-Amz-Algorithm=...",
   "pinned_at": "2026-09-20T15:20:11+09:00"},
  {"candidate_clip_id": 1244,
   "start_sec": 40120.0, "end_sec": 40150.0,
   "est_start_at": "2026-09-17T11:08:40+09:00", "est_end_at": "2026-09-17T11:09:10+09:00",
   "clip_url": "https://<prefix>-masked.s3.ap-northeast-2.amazonaws.com/videos/17/clips/1244.mp4?X-Amz-Algorithm=...",
   "pinned_at": "2026-09-20T15:31:40+09:00"}
]
```

| 키 | 뜻 |
|---|---|
| `start_sec`·`end_sec` | **경찰에게 넘길 값.** 고정한 클립이 원본 영상의 어느 구간인지 (PRD 3.6, 불변 조건 7) |
| `est_start_at`·`est_end_at` | 추정 실제 시각. `recording_started_at + start_sec`·`+ end_sec`. 관리자가 녹화 시작 시각을 넣지 않았으면 `null`이다 (D-85) |
| `clip_url` | 마스킹본 클립의 재생용 URL. 유효 시간 15분 (D-41) |

- 두 `*_sec` 값은 모두 원본 영상 시작부터의 초다. `03:40:35` 같은 표시 형식은 07장에서 정한다.
- **`est_*_at`은 추정값이다.** 관리자가 입력한 시각이 맞고 영상이 중간에 끊기지 않았을 때만 맞는다. 움직임 감지 녹화나 이어 붙인 파일은 빈 시간이 빠져 어긋난다. 그래서 화면은 경과 시간(`start_sec`·`end_sec`)을 늘 함께 보여주고, 실제 시각에는 "관리자 입력 기준 추정"을 붙인다 (D-85).
- 값은 고정한 클립 행에서 읽는다. `pinned_incidents`에는 복사해 두지 않는다 (D-32, 04장의 JOIN 쿼리).
- **다운로드 링크는 주지 않는다.** `clip_url`은 `<video>`가 재생하는 URL이고, 화면에 다운로드 버튼을 두지 않는다 (불변 조건 8, PRD 3.6).
- **고정한 것이 없으면 빈 배열이다.** 상태를 가리지 않는다. `exhausted`여도 그 전에 고정한 것이 있으면 나온다.
- 재생 URL을 여러 개 발급하므로 `access_logs`에 `view_clip`을 클립마다 한 행씩 남긴다 (08장).
- **업로드 완료에서 30일이 지나면 클립이 파기돼 이 API도 409가 된다** (D-57). 고정 결과를 볼 수 있는 기간은 30일이다. 끝 상태가 돼도 그 전에는 지우지 않는다 (D-80).

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 409 | `MASKED_EXPIRED` | 보관 기간이 끝나 클립이 파기됐거나 열람기한이 지났다(D-57, D-92). `message`에 파기 시각을 적는다 | 보관 기간 종료 화면으로 전환한다. 9번을 재조회해도 만료 상태를 유지한다 |

### 25. `GET /api/videos/{video_id}/incident-times` 사건 지점 시간 조회

요청 본문 없음. 피해자가 경찰에 넘길 시간을 피해자 계정에서 다시 볼 때 부른다. 관리자 계정도 부를 수 있다 (D-210).

성공: `200` — 고정한 순서(`pinned_at` 오름차순)의 배열

```json
[
  {"start_sec": 13235.0, "end_sec": 13265.0,
   "est_start_at": "2026-09-17T03:40:35+09:00", "est_end_at": "2026-09-17T03:41:05+09:00",
   "pinned_at": "2026-09-20T15:20:11+09:00"}
]
```

키의 뜻은 15번과 같다.

- **`clip_url`·`candidate_clip_id`는 없다.** 15번과 따로 둔 이유다. 응답 모델에 이 두 키 칸이 아예 없어 피해자에게 재생 URL이 나갈 길이 없다. 15번에 키가 늘어도 여기는 바뀌지 않는다.
- **끝 상태(`finished`·`exhausted`)에서만 값을 준다.** 그 전에는 빈 배열이다. [확인 끝내기] 전에는 고정을 풀 수 있어(20번) 목록이 바뀌기 때문이다. 409로 거절하지 않으므로 화면은 상태를 따로 가리지 않아도 된다. `exhausted`에 고정이 없으면 역시 빈 배열이다.
- **안내 동의(23번)를 검사하지 않는다.** 재생 URL을 주지 않아 열람 API(D-205)가 아니다.
- `access_logs`에 `view_incident_times`를 1행 남긴다.
- **업로드 완료 30일이 지나면 409다.** 시간 값은 DB에 남지만, 열람기한을 15번과 같게 둔다 (D-57, D-92).

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 409 | `MASKED_EXPIRED` | 열람기한(업로드 완료 30일)이 지났다. `message`에 파기 시각을 적는다 | 보관 기간 종료 화면으로 전환한다 |

### 20. `DELETE /api/videos/{video_id}/pin/{candidate_clip_id}` 고정 해제

요청 본문 없음. `candidate_clip_id`는 14번에 보냈던 값이다. 화면은 확인창 없이 바로 보낸다 (D-181, D-190, 07장).

성공: `200` — 본문은 **15번과 같다**(해제한 뒤 남은 고정 목록 전체, 비어 있을 수 있다). 화면이 이어서 15번을 부르지 않아도 "확정됨" 표시를 다시 그릴 수 있다.

**백엔드가 하는 일** (D-181)

```
0) 열람기한이 지났거나 masked_deleted_at이 차 있으면 409 MASKED_EXPIRED   (14번과 같다, D-92)
1) 작업 행을 FOR SHARE로 읽어 상태를 확인한다 (14번과 같은 순서 규칙, D-101)
   → ready·batch_running이 아니면 409 INVALID_STATE
2) DELETE FROM pinned_incidents WHERE analysis_job_id = :job AND candidate_clip_id = :clip
   → 0행이어도 200 (고정하지 않았거나 이미 해제함)
```

- 상태를 바꾸지 않고 SQS에 넣지 않는다. 지울 S3 파일도 없다.
- **`analysis_job_id` 조건이 있어야 한다.** 클립 번호만으로 지우면 남의 작업의 고정을 지울 수 있다. 소유 확인은 다른 API와 같이 맨 앞에서 한다.
- [확인 끝내기]가 먼저 커밋됐으면 1)에서 409다. 해제로 고정이 0개가 되면 [확인 끝내기]는 `NO_PINNED_INCIDENTS`로 막히므로 화면은 그 버튼을 숨긴다.
- `view_clip`은 15번처럼 응답의 클립마다 한 행씩 남긴다 (D-170). 접근 로그에 새 유형은 없다.

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 409 | `MASKED_EXPIRED` | 열람기한이 지났다 (D-92) | 9번을 다시 불러 "보관 기간 종료" 안내문으로 바꾼다 |
| 409 | `INVALID_STATE` | `ready`·`batch_running`이 아님. `message`에 현재 상태를 적는다 | 상태를 다시 조회한다(9번) |

### 17. `POST /api/videos/{video_id}/finish` [확인 끝내기]

요청 본문 없음. 사용자가 원하는 장면을 다 고정하고 후보 확인을 끝낼 때 부른다 (D-80).

성공: `200`

```json
{"status": "finished"}
```

**백엔드가 하는 일** (전이 9·15, D-80)

```
트랜잭션 시작
  1) SELECT id, status FROM analysis_jobs
      WHERE video_id = :video_id FOR UPDATE        -- 14번 고정(FOR SHARE)과 줄을 세운다 (D-101)
     → ready·batch_running이 아니면 롤백하고 409 INVALID_STATE
  2) SELECT 1 FROM pinned_incidents WHERE analysis_job_id = :job_id LIMIT 1
     → 없으면 롤백하고 409 NO_PINNED_INCIDENTS                       (D-110)
  3) UPDATE analysis_jobs SET status = 'finished', updated_at = now()
      WHERE id = :job_id
커밋
```

- 화면은 [확인 끝내기]를 늘 보인다. **그 탭의 마지막 페이지가 아니고 고정이 1개 이상일 때** 이 API를 부르고, 보내기 전에 확인창을 띄운다. 마지막 페이지(그 탭의 `latest_batch_no` 묶음, `remaining` 0)에서는 고정과 상관없이 13번으로 그 묶음을 넘긴다. 둘 다 아니면 버튼을 막아 둔다 (D-190, D-225, 07장). **서버도 해당 작업의 고정이 1개 이상인지 검사한다(D-110). 고정 0개면 상태를 변경하지 않고 거절한다(2), `NO_PINNED_INCIDENTS`).**
- `batch_running`에서 부르면 만들던 묶음은 버려진다. 워커의 `batch_running` → `ready`는 조건부 UPDATE라 0행이 되고 메시지를 지우고 끝난다 (04장 4.4). 이미 쓴 GPU 시간은 돌려받지 못한다.
- **파기하지 않는다.** 원본과 마스킹본은 업로드 완료 30일 뒤에 지운다 (D-64, D-80).
- SQS에 넣지 않고 GPU도 켜지 않는다.

실패

| HTTP | `code` | 언제 | 프론트 처리 |
|---|---|---|---|
| 404 | `VIDEO_NOT_FOUND` | 없는 영상이거나 다른 사건의 영상 | 목록으로 |
| 409 | `INVALID_STATE` | `ready`·`batch_running`이 아님(이미 끝남 등). `message`에 현재 상태를 적는다 | 상태를 다시 조회한다(9번) |
| 409 | `NO_PINNED_INCIDENTS` | 해당 작업에 고정이 0개 (D-110) | 화면을 다시 그린다(12번). 고정이 0개라 버튼이 사라진다 |

## 5.10 이 장에서 정리된 항목

| 항목 | 정한 것 |
|---|---|
| 화면 상태 조회 주기 | 5초 (D-138, 01장 1.6) |
| 저장된 입력을 돌려주는 `GET .../input` | 두지 않는다. 저장 뒤 수정이 없다 (D-66) |
| `schema_version` 6의 검증 규칙 | 5.7 (D-99, D-208) |
| 파손이 안 보일 때 받을 위치 입력 | 선택 차량 내부의 원본 화면 좌표 사각형 (D-92, D-165) |
| 통로 쪽/옆면을 사용자가 고를지 | 바닥 네 모서리를 찍고 파손 변을 고른다 (D-98, D-99) |
| 2단계 동안 진행률·예상 시간을 줄지 | 주지 않는다. 단계 안내와 `queue_ahead`만 (D-174) |
| 12번이 크롭 영역(`crop_bbox`)을 줄지 | 주지 않는다 (D-176) |
| 파싱 실패 목록 안의 순서 | 영상 시간순으로 `rank`를 매기고, 12번은 `rank` 순으로 준다 (D-177) |
| 탐지 0건·본인 차 없음일 때의 폴백 | 두지 않는다. 화면이 재업로드 안내를 보여준다 (D-65) |
| 파기 시점 | 끝 상태와 상관없이 업로드 완료 30일 뒤 한 번에 파기한다 (D-64, D-80) |
| 입력 방식 | 탐지된 차량을 고른다. 입력은 한 번만 받고 화면이 저장 전 확인창을 띄운다 (D-65, D-66) |

## 5.11 전체 그림


### 화면 흐름과 부르는 API

```mermaid
flowchart TD
  START(["앱 시작"]) -->|"3. GET /api/auth/me"| CHK{"결과"}
  CHK -->|"401"| LOGIN["로그인 화면"]
  CHK -->|"200"| LIST
  LOGIN -->|"1. POST /api/auth/login"| LIST["사건·영상 목록 화면<br/>22. GET /api/cases · 8. GET /api/videos"]

  LIST -->|"관리자"| LINK["피해자 초대 화면<br/>24. GET /api/users/lookup → 확인창<br/>21. POST /api/cases"]
  LINK --> ADMIN["관리자 업로드 화면<br/>6 · S3 PUT · 16 · 7 (5.4)"]

  LIST --> DETAIL["영상 상태 화면 · 대기 안내<br/>9. GET /api/videos/id<br/>5~10초 주기로 다시 부른다"]
  DETAIL -->|"피해자"| INPUT["차량·파손 부위 입력 화면<br/>10. GET .../still<br/>18. POST .../input/photo → S3 PUT (사진이 있을 때)<br/>11. PUT .../input"]
  INPUT --> DETAIL
  DETAIL -->|"관리자"| AGREE["관리·감독 안내창<br/>23. POST .../viewing-agreement"]
  AGREE --> BATCH["후보 확인 화면<br/>12. GET .../batch"]
  BATCH -->|"탭 바꾸기 = 후보군·파싱 실패<br/>12. GET .../batch?list=parse_failed"| BATCH
  BATCH -->|"이전·다음 = 이미 받은 묶음으로 옮기기<br/>12. GET .../batch?list=…&batch_no=N"| BATCH
  BATCH -->|"다음 묶음 받기 = 묶음 전체 못 찾음"| NEXT["13. POST .../batch/next"]
  NEXT --> DETAIL
  BATCH -->|"찾음 (여러 번)"| PIN["14. POST .../pin"]
  PIN --> BATCH
  BATCH -->|"확인 끝내기"| FIN["17. POST .../finish"]
  FIN --> RES["결과 화면<br/>15. GET .../pin"]
  AGREE --> RES
  DETAIL --> DONE["완료 화면<br/>더 볼 후보 없음"]
  DETAIL -->|"피해자 · 끝 상태"| VTIME["사건 시간 화면<br/>25. GET .../incident-times"]
```

- 관리자 업로드 흐름(6·S3 PUT·16·7)은 [5.4](#54-사건업로드-api)에 순서도가 있다. 입력 화면과 사건 시간 화면은 피해자 계정, 후보·결과 화면은 관리자 계정에서만 연다 (D-204, D-210).
- 14번(고정)의 응답 본문은 15번과 같다. **고정한 뒤 15번을 따로 부르지 않아도 "확정됨" 표시를 그릴 수 있다** (5.9).
- 주소에 쓰는 번호는 `video_id` 하나다. `job_id`는 프론트가 모른다 (D-39).

### 9번 응답으로 화면 고르기

영상 상태 화면은 9번 응답의 `status` 하나만 보지 않는다. 아래 순서로 갈라진다 (D-47, D-49, D-50, D-52, D-57).

```mermaid
flowchart TD
  P["9. GET /api/videos/id"] --> M{"열람기한 경과·만료 오류·masked_deleted"}
  M -->|"true"| EXP["보관 기간 종료 안내<br/>10·12·15를 부르지 않는다"]
  M -->|"false"| ST{"status"}

  ST -->|"uploading"| A["업로드 중 — 아직 열 수 없다"]
  ST -->|"upload_failed"| B["업로드가 확인되지 않음<br/>실패로 단정하지 않는다"]
  ST -->|"queued"| C["대기 중 · 앞에 queue_ahead건"]
  ST -->|"stills_running"| D["정지 장면 준비 중 — 수십 초"]
  ST -->|"still_review"| R["관리자: 검수 화면 (10 → 41)<br/>피해자: 관리자 검수 대기"]
  ST -->|"still_masking"| S["관리자: 표시한 곳을 가리는 중 (끝나면 피해자 입력 가능)<br/>피해자: 관리자 검수 대기"]
  ST -->|"stage1_done"| G{"input_done"}
  G -->|"false"| E["입력 화면 (10 → 18 → 11)<br/>차량 고르기 → 탐지 상황 → 파손 부위 드래그<br/>→ 바닥 네 모서리·파손 변 → 사진·설명(선택) → 확인창"]
  G -->|"true"| H["2단계 대기 · 앞에 queue_ahead건<br/>고칠 수 없다"]
  ST -->|"stage2_running"| I["분석 중"]
  ST -->|"ready"| J["후보 확인 화면 (12)"]
  ST -->|"batch_running"| K["다음 묶음 만드는 중 안내 (드묾)<br/>이전 묶음은 12로 보고 찾음(14)을 쓸 수 있다"]
  ST -->|"finished"| N["결과 화면 (15)"]
  ST -->|"exhausted"| O{"candidate_total"}
  O -->|"1건 이상"| O1["모든 후보를 확인했습니다<br/>고정한 것이 있으면 목록 (15)"]
  O -->|"0건"| O2["후보 구간이 탐지되지 않았습니다<br/>사건 없음으로 쓰지 않는다"]
  ST -->|"failed"| Q["분석 실패 안내<br/>문구는 error_kind로 고른다<br/>can_retry면 [분석 다시 시도] (19)"]
```

9번 응답의 값이 어느 결정에 쓰이는지:

| 키 | 화면이 이 값으로 정하는 것 | 근거 |
|---|---|---|
| `status` | 어느 화면을 보여줄지 | 04장 4.3, 5.5 |
| `queue_ahead` | "앞에 N건" 문구. `queued`일 때와, `stage1_done`이면서 `input_done`이 `true`일 때 온다 | 04장 4.5, D-81 |
| `input_done` | 입력 화면을 열지, 대기 화면을 보여줄지. `true`면 고칠 수 없다 | D-49, D-66 |
| `candidate_total` | `exhausted`의 두 문구 중 어느 쪽인지 | D-50 |
| `candidate_unavailable` | 완료 문구에서 열람 불가 N건을 알릴지, 전부 열람 불가 안내를 보일지 | D-109 |
| `error_kind`·`can_retry`·`retry_left` | `failed`일 때 실패 문구와 [분석 다시 시도] 버튼, "N회 남음" | D-112 |
| `view_expires_at`·`masked_deleted` | 이용기한 경과 또는 파기 표시 시 보관 기간 종료 안내로 대체할지 | D-92, D-142 |
| `duration_sec` | 1단계 전에는 `null`이다. 없을 때의 표시를 정해 둔다 | 5.5 |

- **`masked_deleted`를 `status`보다 먼저 본다.** 파기돼도 `status`는 `finished`·`ready` 그대로라, 상태만 보고 화면을 고르면 10·12·15번에서 409 `MASKED_EXPIRED`를 받는다.
- 목록(8번)에는 `queue_ahead`·`input_done`·`raw_deleted`가 없고, `masked_deleted`만 있다. 목록은 `status`와 `masked_deleted`만 보여주고, 나머지는 영상을 연 뒤 9번에서 본다 (D-19, D-187).

### 화면별 API 호출

| 화면 | 열 때 | 사용자 동작으로 | 주기 조회 |
|---|---|---|---|
| 로그인 | 3 (앱 시작 때 한 번) | 1 로그인, 2 로그아웃 | |
| 영상 목록 | 8 | | 목록을 다시 부르는 시점은 07장에서 정한다 |
| 피해자 초대 | **없음** | 24 [초대] → 확인창 → 21 [초대] | |
| 관리자 업로드 | **없음** | 6 → S3 `PUT` → (남은 시간 3분) 16 → 7 | |
| 관리·감독 안내창 | **없음** | 23 — 체크했을 때 | |
| 영상 상태·대기 | 9 | 19 [분석 다시 시도] (`failed`이고 `can_retry`일 때) | **9번, 5초** (D-138) |
| 차량·파손 부위 입력 | 10 | 18 → S3 `PUT` (사진을 넣을 때), 11 | 9 |
| 후보 확인 | 12, 15 ("확정됨" 표시) | 12 탭 바꾸기 (`?list=`), [이전]·[다음] (`?batch_no=`), 13 [다음 묶음 받기], 14 [찾음], 17 [확인 끝내기] | 9 |
| 완료 (`exhausted`) | 9, 15 (고정한 것이 있으면 목록) | | |
| 결과 (`finished`) | 15 | | |
| 사건 시간 (피해자, 끝 상태) | 25 | | |
| 메뉴 배지 (채팅) | 29 (메뉴를 이동할 때) | | |
| 알림 (채팅) | 29, 33 연결 | 30 상대를 고를 때·위로 스크롤(`?before_id=`), 31 [보내기], 32 대화를 보인 뒤 | 없음. 33번이 끊겼다 다시 이어지면 30 (`?after_id=`) |
| 알림 허용 (로그인 뒤, 시점은 07장) | 39 | 브라우저 허용 → 구독 → 40 | |

- **주기 조회는 9번 하나뿐이다.** 끝 상태(`finished`·`exhausted`·`failed`)에서는 멈춘다. 19번이 접수되면 다시 시작한다. 사용자가 움직여야만 바뀌는 상태(`ready`)에서도 멈출지는 07장에서 정한다. 다른 API를 주기적으로 부르지 않는다 (D-19).

### 에러 `code` 한눈에 보기

프론트는 HTTP 번호가 아니라 `code`로만 경우를 나눈다. `message`는 개발자용이라 화면에 그대로 쓰지 않는다 (5.1, D-38). 한국어 문구는 07장에 `code`별로 있다.

| `code` | HTTP | 나오는 API | 프론트가 하는 일 |
|---|---|---|---|
| `UNAUTHENTICATED` | 401 | 로그인을 뺀 모든 API | 로그인 화면으로 |
| `LOGIN_FAILED` | 401 | 1 | "아이디 또는 비밀번호가 틀렸다" 안내. 로그인 화면에 머문다 |
| `TOO_MANY_ATTEMPTS` | 429 | 1·35·38 | `Retry-After`만큼 기다리라고 안내. 입력값은 그대로 둔다 |
| `LOGIN_ID_TAKEN` | 409 | 35 | "이미 쓰는 아이디" 안내. 아이디 칸으로 |
| `KAKAO_NOT_CONFIGURED` | 503 | 35 | "지금은 가입할 수 없습니다" 안내. 가입 화면에 머문다 |
| `PASSWORD_RESET_REQUIRED` | 403 | 37 | "다시 카카오 인증을 해 달라" 안내. 38번부터 다시 |
| (36번 `error=`) | 302 | 36 | 보내진 화면(가입·로그인·설정)에서 코드별 안내 (36번 표) |
| `ROLE_NOT_ALLOWED` | 403 | 역할이 정해진 API (5.2) | 역할에 맞는 첫 화면으로 (5.1) |
| `SUPERVISION_AGREEMENT_REQUIRED` | 403 | 12·13·14·15·17 | 관리·감독 안내창을 다시 띄운다 (5.1, D-205) |
| `CASE_NOT_FOUND` | 404 | 6 | 사건·영상 목록으로 |
| `VIDEO_NOT_FOUND` | 404 | 9~15·17·18·19·20 | 목록으로 |
| `INVALID_STATE` | 409 | 7·10·11·12·13·14·16·17·18·19·20 | 9번을 다시 불러 화면을 새로 그린다 |
| `NO_PINNED_INCIDENTS` | 409 | 17 | 12번을 다시 불러 화면을 새로 그린다 (D-110) |
| `RETRY_NOT_ALLOWED` | 409 | 19 | 9번을 다시 불러 화면을 새로 그린다. 파일 확인·재업로드 안내가 나온다 (D-112) |
| `RETRY_LIMIT_REACHED` | 409 | 19 | 9번을 다시 불러 화면을 새로 그린다. 버튼 없이 문의 안내가 나온다 (D-112) |
| `VALIDATION_FAILED` | 422 | 1·6·11·12·13·14·18·30·31·32·40 | 입력을 다시 받는다. 12번이면 쿼리 없이 다시 부른다 |
| `INVITEE_INVALID` | 422 | 21·24 | 아이디를 다시 받는다 (D-206) |
| `AGREEMENT_REQUIRED` | 422 | 6 | 동의 화면으로 돌아간다. 버전이 달랐으면 새로고침해 새 문구를 보인다 (D-147) |
| `INTERNAL_ERROR` | 500 | 7·11·13·19·41 | SQS에 넣지 못함. DB 변경은 남고 D-56이 다시 넣는다. 상태를 다시 불러 화면을 새로 그린다 (D-471) |
| `UNSUPPORTED_FILE_TYPE` | 422 | 6·18 | 다른 파일을 고르게 한다. 프론트가 먼저 막는다 (D-43, D-83) |
| `FILE_TOO_LARGE` | 422 | 6·18 | 같다. 5GB(6번)·20MB(18번)는 프론트가 먼저 막는다 (D-22, D-83) |
| `CLIP_NOT_FOUND` | 404 | 14 | 12번(결과 화면이면 15번)을 다시 불러 화면을 새로 그린다 |
| `RAW_EXPIRED` | 409 | 11·13·18·19 | 보관 기간 종료 화면으로 전환하고 만료 상태를 유지한다 |
| `MASKED_EXPIRED` | 409 | 10·12·14·15 | 보관 기간 종료(30일) 안내로 전환하고 만료 상태를 유지한다(D-92, D-142) |
| `CHAT_NOT_FOUND` | 404 | 30·31·32 | 29번을 다시 불러 대화 목록을 새로 그린다 (D-287) |
| `CHAT_RATE_LIMITED` | 429 | 31 | 입력한 글을 그대로 두고 잠시 뒤 다시 보내게 한다 (D-290) |

- **409는 대부분 "화면이 낡았다"는 뜻이다.** 서버 상태가 이미 바뀌었으니 다시 조회해 그리기만 하면 맞는 화면이 나온다 (5.1).
- 화면이 낡아 생기는 409는 막을 수 없다. 버튼을 감춰 두더라도 감춘 뒤 상태가 바뀔 수 있으므로, **에러를 받았을 때 다시 그리는 경로를 화면마다 둔다.**

### 지켜야 할 규칙

| 규칙 | 근거 |
|---|---|
| API는 상대경로 `/api/...`로 부른다. 백엔드 주소를 코드에 넣지 않는다 | D-11 |
| S3 업로드는 `PUT`에 파일 바이트를 그대로 싣는다. `multipart/form-data`로 감싸면 영상이 깨진다. 파손 사진(18번)도 같다 | 5.4, 5.7 |
| 재생·이미지 URL이 만료돼 S3가 403을 주면 그 화면의 조회 API(10·12·15)를 다시 불러 이어 재생한다. 만료 시각을 계산하지 않는다 | D-41 |
| 드래그 좌표는 원본 해상도 기준 픽셀 정수 `[x1, y1, x2, y2]`로, 바닥 네 모서리는 정수 점 `[x, y]` 4개를 찍은 순서대로 보낸다. 화면이 축소해 보여주면 `naturalWidth`·`naturalHeight`로 되돌린다 | 5.6, 5.7 |
| 본인 차량은 이미지에서 **차 안쪽을 눌러 고르고**, 10번의 `polygon`으로 누른 차를 칠한다. 평소에는 그리지 않고, 차량을 드래그하지 않는다 | D-65, D-221, 5.6 |
| 파손 부위 사각형은 보임·안 보임 모두 고른 차량의 `bbox` 밖으로 나가도 받는다. 영상 화면 밖만 백엔드가 422로 거절한다 | D-231, 5.7 |
| 바닥 네 모서리는 꼬이지 않게(마주 보는 변이 만나지 않게) 찍게 하고, 파손 변은 1개 또는 이웃한 2개만 고르게 한다. 어긋나면 백엔드가 422로 거절한다 | D-98, D-99, 5.7 |
| 고르기와 드래그 사이에는 서버를 부르지 않는다. 11번 한 번으로 같이 저장한다. 사진만 18번으로 먼저 올리고 받은 `photo_key`를 11번에 담는다 | D-36, D-83 |
| 텍스트 설명은 500자, 사진은 20MB·`.jpg` `.jpeg` `.png` `.heic`까지다. 프론트가 먼저 막는다 | 01장 1.6, D-83 |
| **저장 전에 확인창을 띄운다. 저장 뒤에는 고칠 수 없고 [다시 입력]은 없다.** `input_done`이 `true`면 입력 화면을 열지 않는다 | D-66 |
| 6·13·14·17·19번은 보내는 즉시 버튼을 막는다. 두 번 눌러도 한쪽만 처리된다(14번은 두 번째도 200) | 5.4, 5.5, 5.8, 5.9 |
| 고정(14번)과 해제(20번)는 확인창 없이 바로 보낸다. 해제는 [확인 끝내기] 전까지만 된다 | D-40, D-181, D-190 |
| [확인 끝내기]는 늘 보인다. 그 탭의 마지막 페이지면 [13번](#13-post-apivideosvideo_idbatchnext-다음-묶음-전체-못-찾음), 아니면 고정이 1개 이상일 때 [17번](#17-post-apivideosvideo_idfinish-확인-끝내기)을 부르고, 둘 다 아니면 막아 둔다. 누르기 전에 확인창을 띄운다 | D-80, D-190, D-225 |
| [다음 ▶]은 그 탭의 `latest_batch_no` 묶음을 보고 `done`이 `false`, `remaining`이 1 이상일 때 [13번](#13-post-apivideosvideo_idbatchnext-다음-묶음-전체-못-찾음)을 부른다. 두 탭의 `done`이 모두 `true`인데 `ready`면 확인창 뒤 13번으로 끝낸다. 이전 묶음 사이를 오가거나 탭을 바꿀 때는 12번만 부른다 | 5.8, D-79, D-99, D-190, D-203 |
| 마지막 묶음을 13번으로 넘길 때는 늘 확인창을 띄운다. 다른 탭에 볼 후보가 남았으면 그 탭만 끝나고 작업은 끝나지 않는다 | 5.8, D-99, D-225 |
| 다운로드 버튼을 두지 않는다. `clip_url`은 `<video>` 재생용이다 | 불변 조건 8 |
| 후보 번호·실패 이유 원문(`error_message`)은 API가 주지 않는다. 화면에도 없다. 실패는 `error_kind`로만 나눈다. VLM 점수(`vlm_score`)는 후보마다 보인다 | 5.8, 5.5 |

## 5.12 채팅 API (초안)

알림 화면의 1:1 채팅이 부른다 (D-284). **초안이다.** 숫자(50개, 1000자, 10초에 10개, 연결 3개)는 구현하면서 바뀔 수 있다. (D-290)

- 두 계정 모두 부른다. 주소의 `peer_user_id`는 상대 계정의 `users.id`다. 프론트는 29번에서 받는다.
- 29~32번은 요청마다 로그인한 계정과 상대 계정 사이에 수락한 사건이 있는지 확인한다. 없으면 없는 계정과 똑같이 404 `CHAT_NOT_FOUND`다 (D-287).
- 메시지 한 건은 어느 API에서나 아래 모양이다.

```json
{"id": 121, "mine": false, "body": "영상 언제 올라오나요?", "created_at": "2026-11-15T14:03:00+09:00"}
```

| 키 | 뜻 |
|---|---|
| `id` | `chat_messages.id`. 클수록 나중에 보낸 것이다 |
| `mine` | 부른 계정이 보낸 메시지면 `true` |
| `body` | 본문. 서버는 가공하지 않고 저장한 그대로 준다 |
| `created_at` | 보낸 시각 |

- 30일이 지난 메시지는 어느 API도 주지 않는다 (D-288).
- **메시지는 `chat_messages`에 저장된다.** 33번은 화면이 열려 있는 동안 바로 띄우는 통로일 뿐이다. 상대가 접속해 있지 않아도 31번은 저장하고, 상대는 다음에 29·30번으로 받는다.

### 29. `GET /api/chats` 대화 목록

요청 본문 없음. 수락한 사건이 있는 상대를 모두 준다. 마지막 메시지가 최근인 순서이고, 메시지가 없는 상대는 뒤에 온다.

성공: `200`

```json
{"items": [{"peer_user_id": 12, "peer_name": "홍길동",
            "last_message": {"id": 121, "mine": false, "body": "영상 언제 올라오나요?", "created_at": "2026-11-15T14:03:00+09:00"},
            "unread": 3}],
 "unread_total": 3}
```

- `last_message`는 메시지가 없으면 `null`이다.
- `unread`는 상대가 보낸 메시지 중 내 읽은 위치보다 뒤인 것의 개수다. `unread_total`은 그 합이다 (D-289).
- 메뉴 배지는 메뉴를 이동할 때 이 API의 `unread_total`로 센다. 할 일 수(D-243)와 합칠지는 07장에서 정한다 (C-19).

### 30. `GET /api/chats/{peer_user_id}/messages` 메시지 조회

요청 본문 없음.

| 쿼리 | 주는 것 |
|---|---|
| 없음 | 최근 50개 |
| `?before_id=120` | `id`가 120보다 작은 것 중 최근 50개. 위로 스크롤할 때 |
| `?after_id=121` | `id`가 121보다 큰 것 중 앞에서부터 50개. 33번이 끊겼다 다시 이어진 뒤 빠진 메시지를 채울 때 |
| `&limit=` | 개수. 1~100, 기본 50 |

성공: `200`. `items`는 `id` 오름차순이다.

```json
{"items": [{"id": 120, "mine": true, "body": "네 확인했습니다", "created_at": "2026-11-15T14:01:00+09:00"},
           {"id": 121, "mine": false, "body": "영상 언제 올라오나요?", "created_at": "2026-11-15T14:03:00+09:00"}],
 "has_more": true}
```

- `has_more`는 같은 방향으로 더 있는지다. `after_id`로 불렀는데 `true`면 마지막 `id`로 다시 부른다.
- `before_id`와 `after_id`를 같이 주면 422다.
- 읽은 위치는 바꾸지 않는다. 읽음 처리는 32번이다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `CHAT_NOT_FOUND` | 상대 계정이 없거나 수락한 사건이 없음 |
| 422 | `VALIDATION_FAILED` | 쿼리 값이 정수가 아니거나 범위 밖, `before_id`와 `after_id`를 같이 줌 |

### 31. `POST /api/chats/{peer_user_id}/messages` 메시지 보내기

요청

```json
{"body": "네 내일 올리겠습니다"}
```

- `body`는 앞뒤 공백을 떼고 1~1000자다.

성공: `201`. 저장한 메시지 한 건을 준다(`mine`은 `true`).

- `chat_messages`에 저장한 뒤, 상대와 나의 33번 연결에 보낸다. 연결이 없으면 건너뛴다.
- 전달에 실패해도 `201`이다. 메시지는 저장돼 있다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `CHAT_NOT_FOUND` | 상대 계정이 없거나 수락한 사건이 없음 |
| 422 | `VALIDATION_FAILED` | `body`가 없거나 비었거나 1000자 초과 |
| 429 | `CHAT_RATE_LIMITED` | 최근 10초 동안 내가 보낸 메시지가 10개 이상. 상대를 가리지 않고 계정이 보낸 전체를 `chat_messages`에서 센다 |

### 32. `PUT /api/chats/{peer_user_id}/read` 읽음 처리

프론트가 대화를 화면에 보인 뒤, 보인 메시지 중 가장 큰 `id`로 부른다.

요청

```json
{"last_read_message_id": 121}
```

성공: `204`

- `chat_reads`의 내 행을 넣거나 바꾼다. 지금 값보다 작거나 같으면 바꾸지 않고 `204`다 (D-289).
- 이 대화의 가장 큰 메시지 `id`보다 큰 값이 오면 그 `id`로 낮춰 저장한다.
- 대화에 메시지가 하나도 없거나 0 이하의 값이 오면 아무것도 저장하지 않고 `204`다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `CHAT_NOT_FOUND` | 상대 계정이 없거나 수락한 사건이 없음 |
| 422 | `VALIDATION_FAILED` | `last_read_message_id`가 없거나 정수가 아님 |

### 34. `PUT /api/chats/{peer_user_id}/notices-seen` 알림 본 시각 저장

프론트가 상대와의 대화를 화면에 그린 뒤, 그 상대 사건의 알림 카드 중 가장 늦은 카드 시각으로 부른다 (D-338).

요청

```json
{"seen_at": "2026-11-18T14:03:00+09:00"}
```

성공: `204`

- `chat_reads` 내 행의 `notices_seen_at`을 넣거나 바꾼다. 지금 값보다 이르거나 같으면 바꾸지 않는다.
- 지금보다 늦은 시각이 오면 지금 시각으로 낮춰 저장한다.
- 서버 시각이 아니라 받은 시각을 쓴다. 화면을 그린 뒤 생긴 알림을 본 것으로 치지 않기 위해서다.
- 32번과 달리 수락 전 사건의 상대도 된다(피해자가 초대 알림을 본다).

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 404 | `CHAT_NOT_FOUND` | 상대 계정이 없거나 나와 묶인 사건이 없음 |
| 422 | `VALIDATION_FAILED` | `seen_at`이 없거나 시간대가 있는 시각이 아님 |

### 33. `GET /api/chats/ws` 새 메시지 받기 (WebSocket)

알림 화면을 열 때 연결하고 화면을 떠날 때 닫는다. 주소는 페이지와 같은 서버의 `ws://(서버)/api/chats/ws`다. HTTPS를 쓰면 `wss://`다.

- 연결할 때 세션 쿠키(`sid`)와 `Origin` 헤더를 검사한다 (D-286). 브라우저가 둘 다 스스로 싣는다.
- `Origin`의 주소(호스트와 포트)가 요청의 `Host` 헤더와 같아야 한다. 서비스 주소를 설정값으로 두지 않는다. `Origin`이 없으면 거절한다.
- 로컬 모드(`APP_MODE=local`)에서는 `Origin`이 `localhost`·`127.0.0.1`이면 포트가 달라도 받는다. Flutter 개발 서버가 다른 포트에서 돌기 때문이다. 배포 모드에서는 받지 않는다.
- **서버에서 화면으로만 보낸다.** 화면이 보낸 내용은 서버가 읽지 않고 버린다. 보내기는 31번이다.
- 연결 하나로 모든 상대의 메시지를 받는다.

서버가 보내는 것은 한 종류다.

```json
{"type": "message", "peer_user_id": 12,
 "message": {"id": 121, "mine": false, "body": "영상 언제 올라오나요?", "created_at": "2026-11-15T14:03:00+09:00"}}
```

- `peer_user_id`는 받는 쪽에서 본 대화 상대다. 내가 보낸 메시지도 내 연결들에 온다(`mine`이 `true`). 다른 탭에 반영하려는 것이다. 프론트는 `id`가 이미 있는 메시지를 버린다.
- 프론트는 모르는 `type`을 무시한다.

연결을 끊을 때는 HTTP 응답 대신 닫는 코드로 알린다. 세션이나 `Origin`이 틀려도 서버는 연결을 먼저 수락한 뒤 곧바로 닫는다. 수락 전에 거절하면 브라우저가 닫는 코드를 1006으로만 보여 주기 때문이다.

| 닫는 코드 | 언제 | 프론트가 하는 일 |
|---|---|---|
| 4401 | 세션 쿠키가 없거나 만료, 또는 로그아웃(2번) | 로그인 화면으로. 다시 연결하지 않는다 |
| 4403 | `Origin`이 접속한 주소(`Host`)와 다르거나 없음 | 다시 연결하지 않는다 |
| 4408 | 같은 계정의 연결이 3개를 넘어 가장 오래된 연결을 닫음 | 다시 연결하지 않는다. "다른 창에서 열렸다"는 안내는 07장에서 정한다 |
| 그 밖 (네트워크 끊김, 서버 재시작) | | 몇 초 뒤 다시 연결하고, 30번을 `?after_id=(마지막으로 받은 id)`로 불러 빠진 메시지를 채운다 |

## 5.13 웹 푸시 API

로그인한 브라우저가 알림을 허용하면 구독을 등록한다. 보내는 쪽은 주기 작업이다(02장 2.2, D-358). 알림을 허용해 달라고 묻는 시점은 07장에서 정한다.

### 39. `GET /api/push/public-key` VAPID 공개 키

성공: `200`

```json
{"public_key": "BNcRd...(base64url 87자)"}
```

- 브라우저의 `pushManager.subscribe({applicationServerKey})`에 넣는 값이다. 공개 키라 비밀이 아니다.
- 서버에 VAPID 키가 설정되지 않았으면 `{"public_key": null}`이다. 프론트는 알림 허용을 묻지 않는다.

### 40. `PUT /api/push/subscription` 구독 저장

요청: 브라우저의 `PushSubscription.toJSON()` 그대로

```json
{
  "endpoint": "https://fcm.googleapis.com/fcm/send/dXk...",
  "keys": {"p256dh": "BOr...(base64url)", "auth": "k2...(base64url)"}
}
```

성공: `204` (본문 없음)

- `endpoint`가 이미 있으면 그 행의 `session_id`를 지금 세션으로 바꾼다. 없으면 새로 만든다 (04장 `push_subscriptions`).
- 로그아웃(2번)이나 비밀번호 바꾸기(36번)로 세션이 지워지면 구독도 함께 지워진다. 구독을 지우는 API는 따로 두지 않는다.
- **`endpoint` 검사**: `https://`이고, 호스트가 다음 중 하나일 때만 받는다. `fcm.googleapis.com`, `updates.push.services.mozilla.com`, `*.notify.windows.com`, `web.push.apple.com`. 서버가 이 주소로 요청을 보내므로 내부 주소를 넣지 못하게 막는다 (SSRF, 08장).
- `p256dh`는 디코딩해 65바이트, `auth`는 16바이트여야 한다.

실패

| HTTP | `code` | 언제 |
|---|---|---|
| 401 | `UNAUTHENTICATED` | 로그인하지 않음 |
| 422 | `VALIDATION_FAILED` | `endpoint`가 허용한 푸시 서버가 아님, 키 길이가 틀림 |

### 푸시 내용 (서버 → Service Worker)

주기 작업이 보내는 푸시의 본문이다. Service Worker는 `title`·`body`로 알림을 띄우고, 알림을 누르면 `url`을 연다 (D-358).

```json
{"title": "분석이 끝났습니다", "body": "결과를 확인해 주세요.", "url": "/#/videos/123"}
```

| 일 | 받는 사람 | `title` | `body` |
|---|---|---|---|
| `done` | 관리자 | 분석이 끝났습니다 | 결과를 확인해 주세요. |
| `done` | 피해자 | 분석이 끝났습니다 | 관리자와 함께 결과를 확인할 수 있습니다. |
| `failed` | 관리자 | 영상을 분석하지 못했습니다 | 영상 상태 화면에서 다시 시도해 주세요. |
| `failed` | 피해자 | 영상을 분석하지 못했습니다 | 관리자가 다시 시도할 수 있습니다. |
| `upload_unconfirmed` | 관리자 | 업로드가 확인되지 않습니다 | 같은 사건에 다시 올려 주세요. |
| `still_review` | 관리자 | 정지 장면을 검수해 주세요 | 검수를 마쳐야 피해자가 차량을 입력할 수 있습니다. |

- `url`은 영상 상태 화면이다. 열린 탭이 있으면 그 탭을 이 주소로 옮기고, 없으면 새 탭을 연다.
- 사건 이름·파일 이름은 넣지 않는다. 영상 번호는 `url`에만 있고 알림 화면에는 보이지 않는다.

## 관련 결정·조건

- 불변 조건 1(원본 재생 URL 미노출), 8(다운로드 기능 없음): [02장 2.4](02-architecture.md#24-이중-경로와-불변-조건)
- 프론트와 API는 같은 출처이며 프론트는 상대경로 `/api/...`로 호출한다: D-11
- API는 분석을 하지 않는다: D-14
- 작업 전달은 SQS, 상태는 DB: D-16
- presigned URL 직접 업로드: D-18 / 단일 PUT과 멀티파트 전환: D-22
- 관리자·피해자 계정 분리, 사건 초대, 링크 폐지, 열람 안내창: D-204 (D-28 대체, D-45 일부 대체) / 초대 전 아이디·가린 이름 확인: D-206 / 수락 전 21·22번 가린 이름: D-437
- 차량·파손 부위 입력: D-29 → **탐지된 차량을 고르고 그 안에서 파손 부위 드래그: D-65** / 바닥 네 모서리와 파손 변: D-98, 형식 D-99 (D-34 대체) / 한 번에 저장: D-36
- 후보마다 [찾음]만, 묶음 단위 [다음]이 "못 찾음": D-37
- 이전 묶음으로 돌아가 보고 고정할 수 있다(다음 묶음 만드는 중 포함, 끝 상태에서는 불가): D-79
- 고정은 클립 행 참조, 고정 API의 작업 소유 확인: D-32, D-35
- **여러 장면 고정, [확인 끝내기]로 `finished`: D-80**
- 고정 해제는 [확인 끝내기] 전까지 (20번): D-181
- 에러 응답 형식: D-38
- presigned URL 유효 시간과 재생 URL 재발급: D-41
- GPU 켜기 실패 대비 5초 주기 점검: D-42 / GPU는 업로드 남은 시간이 임계 이하일 때 켠다(6번이 아니라 16번): D-62
- 업로드 허용 형식(확장자·코덱): D-43
- 주소는 `video_id` 하나, 다른 사건의 영상은 404: D-39, D-204
- 회원가입 없음(계정은 스크립트로): D-44 / 업로드는 사건의 관리자 계정으로만: D-204
- SQS에 넣는 API는 커밋한 뒤에 넣고, 실패하면 500·D-56 재전송: D-471 (D-46 변경)
- 1단계는 정지 장면만, 입력 뒤 곧바로 2단계와 GPU 켜기, 2단계 대기에도 `queue_ahead`: D-67, **D-81**
- 한 묶음 앞서 준비, `current_batch_no`로 지금 묶음을 가림: D-68, **D-82**
- 파싱 실패 목록은 별도 탭, 목록별 묶음 번호와 `lists`, 두 목록을 다 넘기면 `exhausted`: D-93, **D-99**
- 열람기한(`view_expires_at`), 기한 뒤 열람·분석 차단, 사진 업로드 실패 처리: D-92
- 탐지 상황·사진·텍스트 입력, 사진은 18번 presigned PUT: D-72, **D-83** / 클립 크롭: D-70, **D-84**
- 녹화 시작 시각(6번, 선택)과 추정 실제 시각(15번): **D-85**
- 피해자 계정의 사건 지점 시간 조회(25번, 재생 URL 없음, 끝 상태부터, 30일까지): **D-210**
- 대기 상태에 멈춘 작업은 5초 점검이 SQS에 다시 넣는다(DLQ·재시도 상한 없음): D-56
- 업로드 중·업로드 실패 상태는 조회할 때 계산: D-47
- 정지 장면은 시작 장면 1장, 1단계에서 만든다: D-48
- 입력 수정은 1단계가 끝나기 전까지, 상태 조회에 `input_done`: D-49 → **입력은 한 번만, 저장 전 확인창: D-66**
- 후보 0건이면 `exhausted`로 보내고 `candidate_total`로 구분: D-50
- 클립은 총 3번까지 시도하고, 끝내 실패한 후보는 `verdict = 'unavailable'`(열람 불가): D-109 (D-51 대체)
- 원본·트랙 파기와 `raw_deleted`·`RAW_EXPIRED`: D-52, D-64 / 열람·파기 기록: D-53
- 마스킹본 파기와 `masked_deleted`·`MASKED_EXPIRED`: D-57 / 파기 시점은 업로드 완료 30일 뒤 하나: D-64, D-80
- 부하 대응(무거운 일 금지, 조회 주기, 무상태): D-19, [02장 2.12](02-architecture.md#212-부하-대응)
- 분석 완료·실패, 업로드 확인 안 됨, 정지 장면 검수 필요를 웹 푸시로 알림, 구독은 세션에 묶음, `endpoint`는 알려진 푸시 서버만: D-358, D-463
