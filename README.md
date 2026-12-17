# 마스킹 기반 주차장 CCTV 후보선별 서비스

긴 주차장 CCTV 영상에서 **내 차가 파손된 순간일 가능성이 높은 구간을 골라, 얼굴·번호판을 가린 영상으로 보여 주는 웹 서비스**입니다. 대학교 종합설계 과목의 3인 팀 프로젝트이며, PC 웹 시연을 목표로 합니다.

사고 시각을 모르면 피해자는 몇 시간짜리 영상을 처음부터 돌려 봐야 하고, 그 과정에서 다른 사람의 얼굴·번호판이 그대로 노출됩니다. 이 서비스는 사용자가 지정한 차량·파손 위치를 바탕으로 후보 구간을 고르고, VLM이 확인 순서를 정하고, 비식별화한 클립만 보여 줍니다. 사건 여부는 사용자가 직접 판단합니다.

## 주요 기능

| 기능 | 내용 |
|---|---|
| 계정과 사건 | 카카오 인증을 거쳐 관리자·피해자 계정으로 가입합니다. 주차장 관리자가 피해자를 초대해 사건으로 묶습니다 |
| 업로드 | 관리자가 위탁계약에 동의한 뒤 CCTV 영상과 녹화 시작 시각(선택)을 올립니다 |
| 정지 장면 검수 | 첫 장면을 비식별화해 먼저 관리자에게 보여 줍니다. 관리자가 놓친 곳을 박스로 표시하면 그 부분을 더 가린 뒤 피해자에게 넘깁니다 |
| 차량·파손 입력 | 피해자가 정지 장면에서 내 차, 파손 위치, 바닥 네 모서리, 정면 변·파손 변을 지정합니다. 파손 사진·설명은 선택입니다 |
| 후보 선별·정렬 | 객체 탐지·추적·움직임 분석으로 후보 구간을 고르고, VLM 점수로 확인 순서를 정합니다. 점수가 낮다고 후보를 지우지 않습니다 |
| 클립 확인 | 차 주변으로 자르고 얼굴·번호판을 가린 최대 30초 클립을 10개씩 보여 줍니다. 다운로드는 제공하지 않습니다 |
| 사건 지점 고정 | 의심 장면을 여러 개 고정하고, 원본 영상 기준 시간(녹화 시작 시각을 넣었다면 실제 시각)을 확인합니다 |
| 채팅·알림 | 관리자와 피해자가 1:1 채팅을 하고, 분석이 끝나면 웹 푸시 알림을 받습니다 |
| 열람 기한 | 업로드 완료 후 30일 동안 열람할 수 있고, 지난 자료는 주기적으로 정리합니다 |

요구사항별 완료 조건은 [SRS](docs/SRS.md)에 있습니다.

## 이용 흐름

```mermaid
flowchart TD
    A["관리자: 피해자 초대 · 사건 묶기"] --> B["관리자: 위탁계약 동의 → CCTV 업로드"]
    B --> C["1단계: 첫 장면 비식별화 · 차량 탐지"]
    C --> R["관리자: 정지 장면 검수 (놓친 곳 박스 → 추가로 가림)"]
    R --> E["피해자: 내 차 · 파손 위치 · 바닥 네 모서리 · 정면 변 · 파손 변 입력"]
    E --> F["2단계: 후보 선별 · VLM 정렬 · 비식별화 클립"]
    F --> S["관리자: 관리·감독 안내 동의"]
    S --> G["관리자 화면에서 피해자가 후보 클립 확인"]
    G --> H["의심 장면 고정 · 다음 묶음 확인"]
    H --> G
    H --> I["확인 종료 · 고정한 원본 시간 위치 조회"]
    I --> J["피해자 계정에서 사건 시간 다시 보기"]
```

분석 중에 화면을 떠나도 분석은 계속되고, 다른 영상을 새로 올릴 수도 있습니다. 서비스 오류로 분석이 실패하면 저장된 원본·입력·완료 결과는 유지하고 실패한 단계부터 다시 시도합니다.

## 시스템 구조

```mermaid
flowchart LR
    U["브라우저 (관리자 · 피해자)"]
    subgraph CPU["백엔드 EC2"]
        WEB["Flutter Web"]
        API["FastAPI"]
        DB[("PostgreSQL")]
    end
    Q["SQS 작업 대기열"]
    W["GPU EC2 워커"]
    RAW[("S3 원본")]
    MASK[("S3 마스킹본")]
    RESULT[("S3 분석 결과")]
    VLM["VLM API"]
    U --> WEB
    U -->|"입력 · 상태 · 결과 요청"| API
    API --- DB
    API -->|"작업 등록"| Q
    Q --> W
    U -->|"영상 업로드 (임시 URL)"| RAW
    MASK -->|"비식별화 이미지 · 클립 재생"| U
    RAW --> W
    W --> MASK
    W <--> RESULT
    W <--> DB
    W <--> VLM
```

- **웹·API·DB:** 백엔드 EC2 한 대에서 웹 정적 파일, API, PostgreSQL을 운영합니다. API는 계정·권한·상태를 관리하고 영상 분석은 GPU 워커에 맡깁니다.
- **비동기 분석:** API가 SQS로 작업을 넘기고, GPU 워커가 처리하면서 DB에 진행 상태를 적습니다. 할 일이 없으면 GPU 인스턴스는 스스로 꺼집니다.
- **원본 보호:** 원본은 워커만 읽습니다. 브라우저에는 비식별화한 결과만 짧은 유효기간의 임시 URL로 줍니다. S3 버킷은 원본·마스킹본·분석 결과 세 개로 나누고 모두 비공개입니다.

자세한 구성은 [시스템 아키텍처](docs/design/02-architecture.md)를 참고하세요.

## 분석 파이프라인

| 단계 | 처리 |
|---|---|
| 1단계 정지 장면 | 첫 장면에서 차량을 탐지하고 얼굴·번호판을 가려 입력 화면에 보여 줍니다 |
| 후보 탐지 | YOLO 탐지·ByteTrack 추적과 MOG2 움직임 분석으로, 파손 위치 근처에 다가온 물체가 있는 구간을 고릅니다 |
| 유력 시점 | 후보 구간마다 물체가 파손 위치에 가장 가까웠던 시각을 계산합니다 |
| VLM 정렬 | 후보마다 프레임을 골라(유력 시점 주변은 촘촘히) VLM에 보내 0~100점을 받고, 점수 순으로 정렬합니다 |
| 비식별화 | 확인할 묶음의 클립을 차 주변으로 자르고 얼굴·번호판을 탐지·추적해 흐리게 만듭니다 |

자세한 규칙은 [분석 파이프라인](docs/design/06-pipeline.md)에 있습니다.

## 기술 스택

| 영역 | 기술 |
|---|---|
| 웹 | Flutter Web (Dart) |
| API | Python 3.12, FastAPI, Alembic |
| DB | PostgreSQL 16 |
| 영상 분석 | Ultralytics YOLO11m-seg, ByteTrack(`trackers`), OpenCV MOG2, FFmpeg |
| 비식별화 | UrbanAnonymizer (D-FINE-X 1408) 얼굴·번호판 탐지 → 블러 |
| VLM | 학교 LLM API (OpenAI 호환) |
| 인프라 | AWS EC2(CPU·GPU), S3, SQS, CloudFront, Terraform |
| 자동화 | GitHub Actions, uv |

## 저장소 구성

```text
parking_lot_detection/
├── docs/
│   ├── PRD.md            목적·범위·우선순위
│   ├── SRS.md            요구사항·완료 조건
│   └── design/           아키텍처·데이터·API·분석·화면·인증·평가·개발 설계 (01~11장)
├── backend/              FastAPI, DB 마이그레이션, 로컬 가짜 워커(local/), EC2 배포 스크립트(deploy/)
├── frontend/             Flutter Web 앱
├── pipeline/             분석 패키지(src/pipeline/), GPU 워커, GPU 설치 스크립트(deploy/)
├── evaluation/           KPI 평가 입력 자료·도구와 결과
├── infra/                Terraform
├── .github/workflows/    CI, 백엔드 배포
└── fixtures/             공유 테스트 자료 자리
```

## 로컬 실행

GPU·AWS 없이 업로드부터 결과 확인까지 돌려 볼 수 있습니다. S3·SQS는 로컬 폴더로 대신하고, 분석은 미리 준비한 결과를 넣는 가짜 워커나 실제 워커(`APP_MODE=local`)가 맡습니다. 두 워커는 같은 대기열을 보므로 함께 켜지 않습니다.

| 순서 | 할 일 | 위치 |
|---|---|---|
| 1 | `.env.example`을 `.env`로 복사해 채우고, Docker Compose로 DB를 켭니다 | `backend/` |
| 2 | 마이그레이션을 적용하고 테스트 계정(관리자·피해자)을 만듭니다 | `backend/` |
| 3 | API 서버, 워커, 주기 작업을 켭니다 | `backend/`, `pipeline/` |
| 4 | `--dart-define=USE_BACKEND=true`로 프론트를 켜고 `localhost:8080`에 접속합니다 | `frontend/` |

정확한 명령은 [개발 가이드](docs/design/10-dev-guide.md)에 있습니다. 액세스 키·DB 비밀번호·API 키·`.env`는 Git에 올리지 않습니다.

## 테스트

```bash
cd backend && uv run pytest
cd pipeline && uv run pytest
cd frontend && flutter test
```

`main`에 푸시하면 GitHub Actions가 백엔드 검사(ruff, pytest)와 프론트 검사(`flutter analyze`, `flutter test`, 웹 빌드)를 돌립니다.

## 성능 평가 (KPI)

| 지표 | 목표 | 실측 | 평가 자료 |
|---|---|---|---|
| 비식별화 누락률 | 5% 이하 | **0.04%** (34 / 82,573) | 얼굴 ChokePoint, 번호판 AGH |
| 사고 클립 후보 검출 누락률 | 1% 이하 | **0%** (0 / 208) | Kaggle 주차장 충돌 RC카 영상 |
| VLM 정렬 품질 (ROC AUC) | 0.80 이상 | **0.879** | 같은 자료의 충돌·비충돌 클립 |

처리 속도는 GPU EC2(g4dn.xlarge)에서 시연 영상(11분) 분석 약 2분 10초, 클립 10개 비식별화 약 7분 47초를 쟀습니다. 비식별화 5분 목표에는 아직 못 미칩니다. 평가 방법과 조건별 결과는 [KPI 평가 설계](docs/design/09-evaluation.md)에 있습니다.

## 문서

| 내용 | 문서 |
|---|---|
| 목적·범위 | [PRD](docs/PRD.md) |
| 요구사항·완료 조건 | [SRS](docs/SRS.md) |
| 용어·상수 | [01 설계 개요](docs/design/01-overview.md) |
| 시스템 구성·배포 | [02 아키텍처](docs/design/02-architecture.md) |
| 기술 스택 | [03 기술 스택](docs/design/03-tech-stack.md) |
| 데이터·상태 | [04 데이터 모델](docs/design/04-data-model.md) |
| API | [05 API](docs/design/05-api.md) |
| 분석 | [06 분석 파이프라인](docs/design/06-pipeline.md) |
| 화면 | [07 화면](docs/design/07-screens.md) |
| 인증·권한 | [08 인증·권한](docs/design/08-auth.md) |
| 평가 | [09 KPI 평가](docs/design/09-evaluation.md) |
| 개발 환경·CI | [10 개발 가이드](docs/design/10-dev-guide.md) |
| 결정 기록 | [11 결정 기록](docs/design/11-decisions.md) |

## 라이선스

이 저장소의 코드는 [GNU AGPL-3.0](LICENSE)을 따릅니다. AGPL-3.0인 Ultralytics를 라이브러리로 쓰기 때문입니다. 모델 가중치는 저장소에 들어 있지 않고, 설치할 때 원래 배포처에서 내려받습니다.

| 구성 요소 | 쓰는 곳 | 라이선스 |
|---|---|---|
| [Ultralytics](https://github.com/ultralytics/ultralytics), YOLO11m-seg 가중치 | 차량·사람 탐지 | AGPL-3.0 |
| [UrbanAnonymizer](https://github.com/mkturkcan/urbananonymizer) D-FINE-X 1408 가중치 | 얼굴·번호판 탐지 | CC BY-NC 4.0 (비상업 용도만) |
| [trackers](https://github.com/roboflow/trackers) | ByteTrack 추적 | Apache 2.0 |
| [supervision](https://github.com/roboflow/supervision) | 탐지 결과 처리 | MIT |
| [OpenCV](https://opencv.org/) | 움직임 분석, 영상 처리 | Apache 2.0 |
| [FFmpeg](https://ffmpeg.org/) | 클립 인코딩 | LGPL/GPL |
| [Pretendard](https://github.com/orioncactus/pretendard) | 프론트 글꼴 | SIL OFL 1.1 |

비식별화 가중치가 비상업 조건이라 이 서비스는 학교 프로젝트 시연 용도로만 씁니다.
