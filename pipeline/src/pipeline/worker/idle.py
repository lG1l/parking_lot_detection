"""GPU 자동 꺼짐 (10-마, D-364·D-365). AWS 모드에서만 쓴다.

할 일 없이 "GPU 자동 꺼짐 대기 시간"(01장 1.6)이 지나면 워커가 OS 종료 명령을 부른다.
GPU 인스턴스는 OS를 종료하면 "중지"가 된다 (infra의 instance_initiated_shutdown_behavior).
"한 번 더 확인"(SQS·DB)과 시계를 다시 세는 일은 main.py의 고리 한 바퀴가 한다.
"""

import subprocess

# 대기 시간(분)을 담은 환경변수 이름 (마-2). 0이면 끄지 않는다
ENV_NAME = "GPU_IDLE_SHUTDOWN_MINUTES"

# sudo로 부르는 종료 명령 (마-1). deploy/install.sh가 sudoers에 이 글자 그대로 허용한다.
# 한 글자라도 다르면 GPU에서 sudo가 거절하므로 테스트가 두 곳을 맞춰 본다
SHUTDOWN_COMMAND = ("/usr/sbin/shutdown", "-h", "now")

# sudo -n: 비밀번호를 묻지 않는다. 허용되지 않은 명령이면 기다리지 않고 바로 실패한다
SUDO = ("sudo", "-n")

SECONDS_PER_MINUTE = 60


class IdleSettingError(Exception):
    """대기 시간 값이 없거나 0 이상의 정수가 아닐 때."""


def read_idle_minutes(value: str | None) -> int:
    """환경변수 값을 분으로 읽는다. 없거나 0 이상의 정수가 아니면 변수 이름이 든 오류다 (마-2)."""
    # isdecimal은 0~9로만 된 글자일 때 참이다. "-1"·"1.5"·"abc"·""는 거짓이다
    if value is None or not value.isdecimal():
        raise IdleSettingError(f"{ENV_NAME}은 0 이상의 정수여야 합니다 (0이면 끄지 않는다)")
    return int(value)


def idle_too_long(idle_minutes: int, idle_since: float, now: float) -> bool:
    """빈손이 이어진 시간(now - idle_since, 초)이 대기 시간을 넘었는가. 값이 0이면 늘 거짓이다."""
    if idle_minutes == 0:
        return False
    return now - idle_since >= idle_minutes * SECONDS_PER_MINUTE


def run_shutdown() -> bool:
    """OS 종료 명령을 부른다. 명령이 성공(종료 코드 0)하면 참이다.

    subprocess.run은 다른 프로그램을 띄우고 끝날 때까지 기다린 뒤 종료 코드를 돌려준다.
    """
    try:
        return subprocess.run([*SUDO, *SHUTDOWN_COMMAND], check=False).returncode == 0
    except OSError:
        # sudo 자체를 띄우지 못했다 (예: 명령이 없다)
        return False
