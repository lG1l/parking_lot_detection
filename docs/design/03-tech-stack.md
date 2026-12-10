# 03. 기술 스택과 저장소 구조

> 마지막 수정: 2026-11-14
> 표시: 🚧 미정 · ⚠️ 확인 필요 · 🔐 멘토 승인 필요

## 3.1 기술 스택

| 영역 | 선택 | 이유 | 담당 | 근거 |
|---|---|---|---|---|
| 프론트엔드 | Flutter (Web 빌드), Dart | 팀 선택. PC 웹 브라우저 기준 (PRD 4장) | 팀원 1 | D-8 |
| 백엔드 | Python, FastAPI | 비전·VLM 파이프라인과 같은 언어. API 문서(Swagger) 자동 생성 | 팀원 2 | D-7 |
| 채팅 전달 | WebSocket (FastAPI 내장, `websockets` 패키지) | 상대가 보낸 메시지를 지연 없이 보인다. 보내기와 조회는 HTTP API | 팀원 2 | D-286 |
| 객체탐지 | YOLO11m-seg. 1단계 정지 장면 차량 탐지와 2단계 채널 A·내 차 영역에 같은 모델을 쓴다 (시작값, U-06 실측으로 조정) | 차·사람 탐지, 정지 장면의 차량 다각형, 내 차 영역 | 팀장 | D-4, D-196, D-221, D-260 |
| 추적 | ByteTrack (`trackers` 2.6.1 고정) | 탐지 결과를 이어 트랙을 만든다. `supervision` 0.31.0부터 ByteTrack이 빠졌다. `opencv-python`을 함께 설치하므로 OpenCV를 직접 빌드하면(D-198) 충돌을 막아야 한다 | 팀장 | D-4, D-196, D-200 |
| 비식별화 | 사람 탐지 + 번호판 탐지 후 모자이크 (모델은 UrbanAnonymizer D-FINE-X 1408, D-406) | PRD 3.1 | 팀장 | |
| 영상 처리 | FFmpeg, OpenCV, PyNvVideoCodec | 디코딩, 청크 분할, 클립 자르기, H.264 인코딩. OpenCV는 기본 pip 패키지로 시작하고, MOG2가 너무 느리면 GPU용으로 직접 빌드한다. PyNvVideoCodec 2.2.4는 AWS 모드에서 영상 분석의 청크와 비식별화의 클립 구간을 NVDEC으로 푸는 데 쓴다 (MIT. 리눅스 x86_64에서만 설치된다) | 팀장 | D-198, D-444, D-446 |
| VLM | 학교 대체 LLM API (NxtCloud LLM Gateway, OpenAI 호환). 모델은 `bedrock-gpt-6.1-sol` 하나다 (D-408. 테스트 영상 두 입력을 `bedrock-gpt-6-luna`와 견줘 확정했다) | PRD 3.4. GPU 워커가 호출한다. 학교가 Bedrock 직접 권한 대신 준다 | 팀장 | D-6, D-14, D-276, D-375, D-408 |
| DB | PostgreSQL 16 (백엔드 EC2에 apt로 직접 설치, 로컬은 Docker `postgres:16`) | 백엔드와 GPU 워커가 함께 접속해야 한다. 추가 비용 없음 | 팀원 2 | D-17, D-144 |
| 작업 대기열 | AWS SQS 표준 대기열 1개 | 백엔드 → GPU 워커 작업 전달. 재전달 기본 제공, 무료 범위. DLQ는 두지 않는다 | 팀원 2, 팀장 | D-16, D-56 |
| 파일 저장소 | AWS S3 (비공개) | 업로드·재생 모두 presigned URL로 직접 | 팀장, 팀원 2 | D-9, D-18 |
| AWS 호출 | boto3 (AWS 공식 Python SDK) | GPU 켜기, S3 읽기·쓰기, presigned URL 발급, SQS 넣기·꺼내기. VLM 호출은 boto3로 하지 않는다(D-276). 자격 증명은 코드에 넣지 않고 EC2 IAM 역할에서 자동으로 받는다 | 팀장, 팀원 2 | |
| 서버 | EC2: 백엔드(CPU) 1대 + GPU 1대 | | 팀장, 팀원 2 | D-10 |
| 서버 OS·AMI | 백엔드: Ubuntu 24.04 LTS. GPU: AWS Deep Learning Base AMI (Ubuntu 22.04) | GPU: NVIDIA 드라이버·CUDA가 미리 설치되어 있다. AMI 사용료 없음 | 팀장, 팀원 2 | 백엔드: D-144, GPU: D-21 |
| 인프라 코드 | Terraform 1.16 (AWS provider 6.x) | | 팀원 2 | D-149 |
| CI/CD | GitHub Actions | | 팀원 2 | D-13, D-150 |

## 3.2 스택별 주의사항

### Flutter Web

- 영상은 브라우저의 `<video>` 태그로 재생한다(`video_player` 패키지 대신 직접 써서 다운로드 메뉴를 숨긴다, D-180). 브라우저가 재생할 수 있는 형식이어야 하므로 후보 클립은 **H.264 코덱 MP4**로 만든다. (06장 조건)
- 기본 주소 형식이 `/#/경로`라서 새로고침해도 404가 나지 않는다.
- 로컬에서 `flutter run -d chrome`으로 개발하면 프론트와 API의 포트가 다르다. API에는 CORS(출처가 다른 서버로의 요청을 브라우저가 막는 규칙)를 켜지 않고, Flutter 개발 서버가 `/api/` 요청을 백엔드로 넘기게 한다(`frontend/web_dev_config.yaml`). 브라우저가 백엔드로 직접 보내는 로컬 파일 URL(`/_local/*`)에만 S3와 같은 CORS를 붙인다. 배포 환경은 같은 출처라 필요 없다. (D-164)
- 단, 브라우저에서 S3로 직접 업로드할 때는 출처가 달라 **S3 버킷에 CORS 설정**이 필요하다. 데모는 허용 출처 `*`, 메서드 `PUT`만 허용한다. (D-18, D-22)
- 첫 로딩이 수 MB로 무겁지만 데모에는 문제없다.
- 키보드 조작(PRD 4장 접근성)은 Focus·Shortcuts 위젯으로 따로 구현해야 한다.

### YOLO (Ultralytics 라이브러리를 쓸 경우)

- Ultralytics 라이브러리는 AGPL-3.0 라이선스다. 학교 프로젝트에는 문제없지만, 실서비스화할 때는 라이선스를 다시 검토해야 한다. 그래서 저장소 코드도 AGPL-3.0으로 공개한다(루트 `LICENSE`, 모델별 라이선스는 README "라이선스" 장, D-367).
- ByteTrack을 추적기로 내장 지원하지만 쓰지 않는다. 외부 탐지 결과를 넣을 수 없고 상태 저장이 어렵다 (D-196).

### 글꼴 (GmarketSans, 예전 Pretendard)

- 앱 글꼴은 G마켓 산스(`frontend/assets/fonts/new_font/`, Light·Medium·Bold)다 (D-431). 굵기가 세 가지라 400은 Medium, 600·800은 Bold로 보인다. ⚠️ 라이선스 원문 파일이 글꼴 옆에 없다. 배포 조건을 확인하고 원문을 함께 둔다.
- Pretendard는 SIL OFL 1.1 라이선스다. 파일은 `assets/fonts/pretendard/`에 라이선스 파일(`LICENSE.txt`)과 함께 그대로 두었다(되돌릴 때 다시 등록). (D-184)

### VLM (학교 대체 LLM API)

- 학교는 Bedrock 직접 권한 대신 별도 LLM API(NxtCloud LLM Gateway)를 준다. VLM 호출을 구현할 때는 사용 가이드 <https://bedrock.nxtcloud.kr/guide/>를 따른다. 가이드 요약은 [02장 2.9](02-architecture.md#29-aws-서비스와-권한)의 「학교 대체 LLM API: 사용 가이드」에 있다. (D-276)
- **호출 방식**: OpenAI 호환 HTTP API로 부른다(`POST /v1/chat/completions`). boto3·Bedrock Converse API는 쓰지 않는다. 키는 `Authorization: Bearer` 헤더로 보내고, 코드·문서에 쓰지 않고 환경변수로 받는다. GPU `pipeline/.env`의 키 값은 팀원 2가 넣는다(D-366 바-7. D-277을 바꿨다). SDK는 `openai` 파이썬 SDK이고(`base_url`만 학교 주소로 바꾼다) 환경변수 이름은 `LLM_API_KEY`다. `pipeline/.env.example`에 이름만 적고, 실행할 때 `uv run --env-file .env`로 읽는다 (D-343). 학교 API가 사진 한도로 거절한 요청만 다시 보내는 OpenAI API의 키는 `OPENAI_API_KEY`다(팀장 개인 키. 없으면 다시 보내지 않는다, D-385).
- **오류 처리**: 아래와 같이 한다. 다시 보내는 횟수와 대기 시간은 01장 1.6의 상수다 (D-454).

  | 응답 | 뜻 (가이드) | 처리 |
  |---|---|---|
  | 429 | 너무 빨리 보냄 | "VLM 429 대기 시간"만큼 쉬고 그 자리에서 다시 보낸다 (장애, 06장 6.6, D-454) |
  | 500·502·504, 타임아웃 | 일시 오류 | 쉬지 않고 그 자리에서 다시 보낸다 (장애, 06장 6.6, D-454) |
  | 422 `budget_exceeded` | 한도 소진 | 다시 보내도 안 되므로 재시도하지 않고 작업을 `failed`로 바꾼다 |
  | 401 키 오류, 400 `Invalid model name` | 설정 잘못 | 재시도하지 않고 작업을 `failed`로 바꾼다 |

- ⚠️ 이미지 입력, 한 요청의 이미지 장수, 점수를 정해진 형식으로 받는 방법, 분당 한도 수치는 가이드에 없다. 실제 호출로 확인한다 (C-18). 동시 호출 수는 이 한도에 묶인다. (D-19)
- 영상을 직접 입력받는 모델과 이미지(프레임) 여러 장만 받는 모델이 있다. 지금 설계는 프레임 여러 장을 보낸다 (D-73).

### PostgreSQL

- 설치 절차와 자주 하는 실수는 [11장 D-17](11-decisions.md#d-17-db는-백엔드-ec2에-postgresql을-직접-설치한다)에 있다. 요약: `listen_addresses`와 `pg_hba.conf`를 고치지 않으면 GPU 워커가 접속하지 못한다. 5432 포트는 GPU EC2 보안 그룹에만 연다.
- 접속 주소(연결 문자열)와 비밀번호는 환경변수로 받는다. 저장소에 커밋하지 않는다.
- 백엔드 EC2를 삭제하면 데이터가 사라진다. 중지·시작은 괜찮다.

### SQS

- 반드시 지킬 규칙 6가지(가시성 제한 시간 연장, 중복 전달 대비, 처리 후 삭제, 보관 기간 14일, 실패 처리, 메시지에는 작업 ID만)는 [11장 D-16](11-decisions.md#d-16-작업-전달은-sqs-작업-상태는-db)에 있다.
- 워커는 긴 폴링(`WaitTimeSeconds=20`)으로 꺼낸다. 빈 응답이 줄어 요청 수와 비용이 준다.
- 로컬 개발은 간단한 가짜 작업 실행기로 대체한다(D-115, 10장). AWS에서는 boto3로 SQS를 사용하며 설정으로 선택한다. 구체 실행 명령은 U-03에서 정한다.

## 3.3 저장소 구조

모노레포(저장소 하나)로 관리하고 담당별로 폴더를 나눈다. (D-118)

```
parking_lot_detection/
├── frontend/            Flutter 앱                                     (팀원 1)
├── backend/             FastAPI API 서버, 가짜 워커                     (팀원 2)
├── pipeline/            분석 파이프라인 Python 패키지                    (팀장)
│                        객체탐지·추적, 룰, VLM 점수, 비식별화, 원본 시간 계산
├── evaluation/          KPI 평가 스크립트 (pipeline 패키지를 가져다 씀)   (팀장)
│   ├── kaggle/          후보 검출·VLM 정렬 KPI (Kaggle RC카 공용 입력)   (팀장)
│   └── deidentify/      비식별화 KPI (ChokePoint·AGH, D-372), GPU EC2에서 잼   (팀원 2, D-381)
├── infra/               Terraform 코드                                 (팀원 2)
├── .github/workflows/   CI/CD 워크플로                                  (팀원 2)
├── fixtures/            공유 테스트 자료(합성·샘플 영상·이미지·JSON)      (D-122)
├── local_storage/       실행 중 생성 파일 전용. git에 올리지 않음        (D-121)
└── docs/                PRD, 설계 문서
```

- `pipeline/`을 별도 패키지로 두는 이유: GPU 워커와 평가 스크립트가 **같은 코드**를 쓰게 하기 위해서다. 평가와 서비스가 서로 다른 코드를 쓰면 KPI 수치가 서비스 성능을 대변하지 못한다.
- 백엔드는 `pipeline/`을 쓰지 않는다. 분석을 하지 않기 때문이다. (D-14)
- GPU 워커 실행 진입점(SQS에서 작업을 꺼내 `pipeline`을 호출하고, 자동 꺼짐을 처리하는 코드)은 `pipeline/` 안에 두되, AWS 없이 호출할 수 있는 분석 함수와 구분한다. (D-118)
- 저장소는 하나여도 실행 환경은 폴더별로 분리한다. 백엔드 환경에 비전용 패키지를 설치하지 않는다. (D-118)
- 각 폴더 안의 구조는 담당자가 해당 장(04~09장)을 작성할 때 정한다.
- `frontend/`는 07장 화면 단위로 나눈다: `lib/app/`(주소 표·테마), `lib/core/`(API 호출·모델·공통 위젯), `lib/features/`(화면별 폴더). 라우팅은 go_router, 상태 관리는 Riverpod. 자세한 구조와 주소 목록은 D-179.
- `backend/`는 `app/`(API)과 `local/`(로컬 가짜 워커)로 나눈다. `local/`은 `app/`의 DB 코드를 가져다 쓰고, `app/`은 `local/`을 import하지 않는다. CI 테스트로 확인한다. (D-162)
- 우리 코드가 실행 중 만드는 파일(로컬 모드의 S3 대신 파일, 실험·평가 출력, 로그)은 `local_storage/` 밖에 만들지 않는다. 가상환경·도구 캐시·빌드 산출물은 각 도구의 기본 위치를 쓰고 `.gitignore`로 막는다. 구조는 10장. (D-121)

## 3.4 버전과 개발 도구

- Python 3.12, 패키지 관리는 uv. `backend/`와 `pipeline/`이 각자 `pyproject.toml`·`uv.lock`을 둔다. (D-119)
- 백엔드 EC2는 Ubuntu 24.04 LTS, PostgreSQL은 16이다. 메이저 버전만 고정한다. (D-144)
- `backend/`의 포맷터·린터는 Ruff 하나로 한다. `backend/pyproject.toml`의 dev 의존성에 넣어 `uv.lock`으로 버전을 고정하고, `uv run ruff format`(모양 맞추기)과 `uv run ruff check --fix`(실수 찾기·import 정리)로 실행한다. CI는 `ruff format --check`와 `ruff check`로 검사만 한다. (D-148)
- Terraform은 `~> 1.16.0`(1.16.x만), AWS provider는 `~> 6.0`(6.x만)으로 범위를 적고, `terraform init`이 만드는 `infra/.terraform.lock.hcl`을 커밋해 provider 정확한 버전을 고정한다. 올릴 때는 `terraform init -upgrade` → `terraform plan` 확인 → lock 파일 커밋. (D-149)
- GitHub Actions에서 빌려 쓰는 액션은 큰 번호 태그로 적는다(`actions/checkout@v7`, `astral-sh/setup-uv@v10.3.0`. setup-uv는 큰 번호 태그가 없어 정확한 버전을 적는다). `hashicorp/setup-terraform@v4`를 쓰면 `terraform_version: 1.16.5`를 함께 적는다. (D-150)
- DB 마이그레이션은 Alembic으로 한다. `backend/pyproject.toml` 의존성에 넣어 `uv.lock`으로 버전을 고정한다. 변경은 `op.execute`에 SQL로 직접 쓰고 자동 생성(autogenerate)은 쓰지 않는다. (D-151)
- `backend/`의 DB 코드는 SQLAlchemy `text()`로 SQL을 직접 쓰고 값은 파라미터로 바인딩한다. ORM 모델은 만들지 않는다. 쓰기는 `engine.begin()` 안에서 하고, 외부 호출(S3·SQS·EC2)은 커밋한 뒤 블록 밖에서 한다. 단 D-46 대상 API(5.4의 7·11·13번)의 SQS 보내기는 블록 안에서 하고 실패하면 롤백한다. Ruff에 `S608`·`PGH004`를 더하고, `# noqa: S608`은 허용 목록 값을 넣은 줄에만 쓴다. (D-156)
- `backend/` API는 동기(`def`)로 짜고 `async def`는 쓰지 않는다. DB 엔진은 `create_engine("postgresql+psycopg://...")`(psycopg 3)이다. boto3·bcrypt는 그대로 부른다. (D-157)
- `pipeline/`의 포맷터·린터도 Ruff 하나로 한다. `backend/`와 같은 방식이다(dev 의존성에 넣어 `uv.lock`으로 고정, 같은 명령). `pipeline/` 폴더를 만들 때 적용한다. CI 워크플로에 더하는 일은 👤 팀원 2 결정 필요. (D-271)
- Flutter 버전은 🚧 (U-03, 10장 문답 후 결정). Flutter는 3.38 이상이어야 한다(D-164 개발 서버 프록시)
