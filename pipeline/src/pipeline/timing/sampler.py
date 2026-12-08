"""자원 표본기 (D-449 마). 워커와 따로 도는 프로세스다.

실행: `python -m pipeline.timing.sampler <워커 pid> <폴더>` (설정이 켜진 AWS 모드의 워커가 켠다)

1초마다 `/proc`에서 코어별 CPU, 워커의 스레드별 CPU, 워커가 띄운 자식 프로세스의 CPU,
워커 메모리를 읽어 한 줄 적는다. GPU는 `nvidia-smi dmon`을 길게 띄워 그 출력 원문을
줄마다 받은 시각과 함께 적는다. 누적값을 그대로 적고, 사용률 계산은 그림 도구가 한다.

지키는 것:
- 경로·명령 인자를 적지 않는다 (D-449 바). 자식 프로세스는 `stat`의 이름만 적는다.
- 가벼운 모듈만 import한다. torch·cv2가 딸려 오면 재려는 워커의 CPU를 표본기가 먹는다.
- 워커가 사라지면 스스로 끝난다 (서비스가 워커를 멈출 때는 워커가 표본기를 끄지 못한다).
"""

import json
import os
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

# 표본 사이 간격 (초)
SAMPLE_SEC = 1.0

# 표본 파일 이름. 모으기 명령(collect.py)이 같은 규칙으로 찾는다
SAMPLER_PREFIX = "sampler_"
SAMPLER_SUFFIX = ".jsonl"
GPU_PREFIX = "gpu_"
GPU_SUFFIX = ".txt"

# ⚠️ T4에서 확인하지 않은 옵션이다 (AWS 검증 A1에서 본다).
# -s um: 사용률(계산·메모리·인코더·디코더)과 메모리 사용량, -o T: 줄마다 시각. 간격은 기본값(1초)이다
DMON_COMMAND = ["nvidia-smi", "dmon", "-s", "um", "-o", "T"]

PROC = Path("/proc")


# ---- /proc 글자를 값으로 바꾸기 (Mac 테스트는 여기만 돈다) ----
def parse_cores(stat_text: str) -> dict[str, list[int]]:
    """`/proc/stat` 글자 → 코어 이름별 누적 틱 목록 (user, nice, system, idle, …).

    맨 위의 `cpu` 줄(전체 합)은 뺀다. 코어별 줄을 더하면 나온다.
    """
    cores = {}
    for line in stat_text.splitlines():
        parts = line.split()
        if parts and parts[0].startswith("cpu") and parts[0] != "cpu":
            cores[parts[0]] = [int(value) for value in parts[1:]]
    return cores


def parse_stat(stat_text: str) -> tuple[int, str, int, int, int]:
    """프로세스·스레드의 `stat` 글자 → (번호, 이름, 부모 pid, 사용자 틱, 시스템 틱).

    이름은 괄호 안에 있고 빈칸·괄호가 들어갈 수 있어서 **마지막 `)`**에서 자른다.
    그 뒤 필드는 상태부터 센다: 상태 0, 부모 pid 1, …, 사용자 틱 11, 시스템 틱 12 (proc(5)).
    """
    head, _, tail = stat_text.rpartition(")")
    number, _, name = head.partition("(")
    fields = tail.split()
    return int(number), name, int(fields[1]), int(fields[11]), int(fields[12])


def parse_rss_kb(status_text: str) -> int | None:
    """`/proc/<pid>/status` 글자 → 실제 메모리 사용량(kB). 줄이 없으면 None이다."""
    for line in status_text.splitlines():
        if line.startswith("VmRSS:"):
            return int(line.split()[1])
    return None


def make_sample(
    wall: float,
    perf: float,
    worker_pid: int,
    stat_text: str,
    thread_stats: list[str],
    process_stats: list[str],
    status_text: str,
) -> dict:
    """읽은 글자들로 표본 한 줄을 만든다.

    thread_stats는 워커의 스레드들, process_stats는 이 컴퓨터의 모든 프로세스의 `stat` 글자다.
    그 가운데 부모가 워커인 것만 자식 줄로 남긴다 (ffmpeg, 표본기 자신).
    """
    threads = {}
    for text in thread_stats:
        tid, _, _, user, system = parse_stat(text)
        threads[str(tid)] = [user, system]
    children = []
    for text in process_stats:
        pid, name, parent, user, system = parse_stat(text)
        if parent == worker_pid:
            children.append({"pid": pid, "name": name, "ticks": [user, system]})
    return {
        "wall": wall,
        "perf": perf,
        "cores": parse_cores(stat_text),
        "threads": threads,
        "children": children,
        "rss_kb": parse_rss_kb(status_text),
    }


# ---- /proc 읽기 (EC2에서만 돈다) ----
def _read_stats(paths) -> list[str]:
    """`stat` 파일들을 읽는다. 읽는 사이에 사라진 스레드·프로세스는 건너뛴다."""
    texts = []
    for path in paths:
        try:
            texts.append(path.read_text())
        except OSError:
            continue
    return texts


def read_sample(worker_pid: int) -> dict:
    """지금의 표본 한 줄을 `/proc`에서 읽어 만든다."""
    worker = PROC / str(worker_pid)
    return make_sample(
        time.time(),
        time.perf_counter(),
        worker_pid,
        (PROC / "stat").read_text(),
        _read_stats(worker.glob("task/*/stat")),
        _read_stats(PROC.glob("[0-9]*/stat")),
        (worker / "status").read_text(),
    )


def _copy_gpu_lines(process: subprocess.Popen, path: Path) -> None:
    """`nvidia-smi dmon`이 내는 줄마다 받은 시각(유닉스 초)을 앞에 붙여 적는다. 원문은 그대로 둔다."""
    with path.open("a", encoding="utf-8") as file:
        for line in process.stdout:
            file.write(f"{time.time():.3f} {line}")
            file.flush()


def start_gpu(path: Path) -> subprocess.Popen | None:
    """`nvidia-smi dmon`을 띄우고 출력을 받는 스레드를 켠다. `nvidia-smi`가 없으면 None이다."""
    try:
        process = subprocess.Popen(
            DMON_COMMAND, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True
        )
    except OSError as error:
        print(f"[sampler] nvidia-smi를 못 켰다. GPU 파일은 건너뛴다: {error}", flush=True)
        return None
    threading.Thread(target=_copy_gpu_lines, args=(process, path), daemon=True).start()
    return process


def _stop_on_sigterm(signum, frame) -> None:
    # 워커가 끌 때 SIGTERM이 온다. 예외로 바꿔야 finally가 돌아 nvidia-smi도 꺼진다
    raise SystemExit(0)


def run(worker_pid: int, folder: Path) -> int:
    """워커가 살아 있는 동안 1초마다 표본을 적는다."""
    signal.signal(signal.SIGTERM, _stop_on_sigterm)
    folder.mkdir(parents=True, exist_ok=True)
    started = int(time.time())
    gpu = start_gpu(folder / f"{GPU_PREFIX}{started}{GPU_SUFFIX}")
    try:
        path = folder / f"{SAMPLER_PREFIX}{started}{SAMPLER_SUFFIX}"
        with path.open("a", encoding="utf-8") as file:
            first = {"clk_tck": os.sysconf("SC_CLK_TCK"), "pid": worker_pid, "wall": time.time()}
            file.write(json.dumps(first) + "\n")
            file.flush()
            while (PROC / str(worker_pid)).exists():
                try:
                    line = json.dumps(read_sample(worker_pid))
                except (OSError, ValueError, IndexError) as error:
                    # 표본 하나를 못 읽어도 고리는 계속 돈다 (워커가 막 끝난 순간 등)
                    print(f"[sampler] 표본 하나를 건너뛴다: {error}", flush=True)
                else:
                    # 줄마다 바로 쓴다. 모으는 순간 끝부분이 빠지지 않게
                    file.write(line + "\n")
                    file.flush()
                time.sleep(SAMPLE_SEC)
    finally:
        if gpu is not None:
            gpu.terminate()
    return 0


def main(args: list[str]) -> int:
    if len(args) != 2 or not args[0].isdigit():
        print("사용법: python -m pipeline.timing.sampler <워커 pid> <폴더>")
        return 2
    return run(int(args[0]), Path(args[1]))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
