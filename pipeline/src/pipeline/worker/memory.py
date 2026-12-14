"""워커의 메모리 사용량을 보고 다시 시작할지 정한다 (D-472).

워커는 한 프로세스로 작업을 연달아 처리한다. 작업마다 메모리를 조금씩 못 돌려주면 쌓여서
서버가 굳는다. 작업이 끝날 때마다 사용량을 보고, 기준을 넘으면 워커가 스스로 끝나 서비스가 다시 켠다.
`/proc`가 없는 곳(Mac)에서는 값을 못 읽어 다시 시작하지 않는다.
"""

from pathlib import Path

from pipeline.timing.sampler import parse_rss_kb

PROC = Path("/proc")

# 워커가 서버 전체 메모리의 이 비율을 넘게 쓰면 다시 시작한다
RESTART_RATIO = 0.5

# 이 종료 코드로 끝나면 서비스(Restart=on-failure)가 워커를 다시 켠다. 0이면 켜지 않는다
RESTART_EXIT_CODE = 3

KB_PER_MB = 1024


def parse_total_kb(meminfo_text: str) -> int | None:
    """`/proc/meminfo` 글자 → 서버 전체 메모리(kB). 줄이 없으면 None이다."""
    for line in meminfo_text.splitlines():
        if line.startswith("MemTotal:"):
            return int(line.split()[1])
    return None


def read_usage() -> tuple[int, int] | None:
    """(워커의 실제 메모리 사용량, 서버 전체 메모리)를 kB로 준다. 못 읽으면 None이다."""
    try:
        rss_kb = parse_rss_kb((PROC / "self" / "status").read_text())
        total_kb = parse_total_kb((PROC / "meminfo").read_text())
    except OSError:
        return None
    if rss_kb is None or total_kb is None:
        return None
    return rss_kb, total_kb


def over_limit(rss_kb: int, total_kb: int) -> bool:
    """워커의 사용량이 기준(서버 전체 메모리 × RESTART_RATIO)을 넘었는가."""
    return rss_kb > total_kb * RESTART_RATIO


def should_restart() -> bool:
    """사용량을 한 줄 찍고, 기준을 넘었으면 참을 준다."""
    usage = read_usage()
    if usage is None:
        return False
    rss_kb, total_kb = usage
    print(f"메모리: 워커 {rss_kb // KB_PER_MB}MB / 서버 {total_kb // KB_PER_MB}MB", flush=True)
    return over_limit(rss_kb, total_kb)
