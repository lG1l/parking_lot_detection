#!/usr/bin/env bash
# GPU 워커 EC2(DLAMI, Ubuntu) 첫 설치 (D-365). 여러 번 돌려도 결과가 같다.
#   curl -LsSfO https://raw.githubusercontent.com/lG1l/parking_lot_detection/main/pipeline/deploy/install.sh
#   sudo bash install.sh
# 다시 돌리면 코드를 최신 main으로 맞춘다. pipeline/.env는 건드리지 않는다 (마-7).
# 워커를 시작하지는 않는다. 끝에 찍히는 순서대로 .env를 쓴 뒤 시작한다 (D-128).
set -euo pipefail

APP_USER=ubuntu
APP_DIR=/home/ubuntu/app
MODEL_DIR=/home/ubuntu/models
REPO_URL=https://github.com/lG1l/parking_lot_detection.git
UV_VERSION=0.12.5
SERVICE=pipeline-worker
SUDOERS_FILE=/etc/sudoers.d/$SERVICE

# 모델 둘 (마-8). 크기: yolo11m-seg.pt 45,400,152바이트, model.pth 251,845,413바이트
YOLO_URL=https://github.com/ultralytics/assets/releases/download/v8.3.0/yolo11m-seg.pt
DEID_REPO_URL=https://github.com/mkturkcan/urbananonymizer.git
# Mac에서 확인한 것과 같은 커밋으로 고정한다
DEID_COMMIT=14f08141cf09b7775adc1d42a3d2f948edce15da
DEID_WEIGHTS=dfine_x_1408/model.pth
# 가중치는 Hugging Face에 있다. 주소의 긴 글자는 그쪽 저장소의 커밋이다 (바뀌지 않게 고정)
DEID_WEIGHTS_URL=https://huggingface.co/mehmetkeremturkcan/UrbanAnonymizer/resolve/ef59b5eae1f2805e19b112cdfa75ff55e5b693fe/$DEID_WEIGHTS

step() { echo "== $*"; }
# 일반 계정으로 명령을 돌린다. -i는 로그인 셸이라 uv가 든 PATH가 잡힌다
as_app() { sudo -iu "$APP_USER" "$@"; }

# 파일이 없을 때만 받는다. 임시 이름으로 받고 끝나면 이름을 바꿔, 받다 끊긴 반쪽 파일이 남지 않게 한다
fetch() {
  local url=$1 dest=$2
  if [[ -f $dest ]]; then
    echo "이미 있다: $dest"
    return
  fi
  as_app curl -fL --retry 3 -o "$dest.part" "$url"
  as_app mv "$dest.part" "$dest"
}

step "1/9 root로 실행했는지 본다"
[[ $EUID -eq 0 ]] || { echo "sudo로 실행한다" >&2; exit 1; }

step "2/9 ffmpeg·git·curl (없을 때만 apt로 깐다)"
if ! command -v ffmpeg >/dev/null || ! command -v git >/dev/null || ! command -v curl >/dev/null; then
  apt-get update
  apt-get install -y ffmpeg git curl
fi

step "3/9 uv $UV_VERSION 설치 (D-119, Python 3.12는 uv sync가 받는다)"
if [[ "$(as_app uv --version 2>/dev/null)" != "uv $UV_VERSION"* ]]; then
  as_app bash -c "curl -LsSf https://astral.sh/uv/$UV_VERSION/install.sh | sh"
fi

step "4/9 저장소를 $APP_DIR에 받는다 (있으면 최신 main으로 맞춘다)"
if [[ ! -d $APP_DIR/.git ]]; then
  as_app git clone --quiet "$REPO_URL" "$APP_DIR"
fi
as_app git -C "$APP_DIR" fetch --quiet origin main
# 서버에서 고친 코드는 사라진다. .env는 git이 보지 않는 파일이라 그대로 남는다
as_app git -C "$APP_DIR" reset --quiet --hard origin/main
as_app git -C "$APP_DIR" log -1 --format='%h %s'

step "5/9 의존성 설치 (잠금 파일대로, 개발용은 뺀다)"
as_app bash -c "cd $APP_DIR/pipeline && uv sync --frozen --no-dev"

step "6/9 모델 둘을 $MODEL_DIR에 받는다 (있으면 건너뛴다)"
as_app mkdir -p "$MODEL_DIR"
fetch "$YOLO_URL" "$MODEL_DIR/yolo11m-seg.pt"
if [[ ! -d $MODEL_DIR/urbananonymizer/.git ]]; then
  as_app git clone --quiet "$DEID_REPO_URL" "$MODEL_DIR/urbananonymizer"
fi
as_app git -C "$MODEL_DIR/urbananonymizer" checkout --quiet "$DEID_COMMIT"
fetch "$DEID_WEIGHTS_URL" "$MODEL_DIR/urbananonymizer/$DEID_WEIGHTS"

step "7/9 종료 명령 한 줄만 sudo로 허용한다 (마-1)"
# 아래 명령은 워커가 부르는 것(worker/idle.py의 SHUTDOWN_COMMAND)과 글자가 같아야 한다. 테스트가 맞춰 본다
sudoers_tmp=$(mktemp)
echo "$APP_USER ALL=(root) NOPASSWD: /usr/sbin/shutdown -h now" > "$sudoers_tmp"
# 문법이 틀린 sudoers 파일이 제자리에 놓이면 sudo 전체가 막힌다. 검사를 지난 것만 옮긴다
visudo -cf "$sudoers_tmp"
install -m 0440 -o root -g root "$sudoers_tmp" "$SUDOERS_FILE"
rm -f "$sudoers_tmp"

step "8/9 자동 실행 서비스 등록 (부팅 때 켜진다. 지금 시작하지는 않는다)"
cp "$APP_DIR/pipeline/deploy/$SERVICE.service" /etc/systemd/system/
systemctl daemon-reload
systemctl enable "$SERVICE.service"

step "9/9 완료. 다음에 할 일"
cat <<EOF
  1) $APP_DIR/pipeline/.env 를 쓴다 (이름은 같은 폴더의 .env.example, 소유 $APP_USER, 권한 600)
  2) 시작:      sudo systemctl start $SERVICE
  3) 상태:      systemctl status $SERVICE
  4) 로그:      journalctl -u $SERVICE -f
  .env를 고친 뒤: sudo systemctl restart $SERVICE
EOF
