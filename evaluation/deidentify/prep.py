"""비식별화 누락률 측정 준비: 영상과 정답을 측정 도구가 읽는 형태로 만든다 (09장 9.10).

    python3 -I evaluation/deidentify/prep.py chokepoint [시퀀스 ...]   # 예: P1E_S1_C1
    python3 -I evaluation/deidentify/prep.py agh

ChokePoint: jpg 번호가 이어지는 구간마다 무손실 영상을 만들고 프레임마다 jpg와 같은지 확인한다 (D-392).
AGH: 원본 영상은 그대로 쓰고 크기·속도·프레임 수만 확인한다.
두 데이터 모두 정답을 영상 프레임 번호 기준의 jsonl로 정리한다. 채점에서 빼는 라벨은 D-394.
내려받은 파일은 믿지 않는다: tar는 filter="data"로 풀고, 이 스크립트는 표준 라이브러리만 쓴다.
"""

import json
import math
import os
import shutil
import subprocess
import sys
import tarfile
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DATA = os.path.join(ROOT, "local_storage", "evaluation", "deidentify")
WORK = os.path.join(DATA, "work")  # 측정 도구가 만드는 중간 파일. 커밋하지 않는다 (D-398)

CP_DIR = os.path.join(DATA, "chokepoint")
CP_SIZE = (800, 600)
CP_FPS = 30
AGH_DIR = os.path.join(DATA, "agh")
AGH_SIZE = (1280, 720)
AGH_FPS = 25

# 채점할 수 없어 분모에서 빼는 라벨: (시퀀스, 프레임 번호, 사람 id) (D-394)
CP_EXCLUDED = {
    ("P1L_S1_C2", 5625, "0025"),  # 두 눈이 모두 화면 밖
    ("P1L_S1_C3", 0, "0004"),  # 두 눈이 모두 화면 밖
    ("P2E_S3_C1.1", 2119, "0028"),  # 눈이 하나만 있음
    ("P2E_S3_C1.1", 2557, "0012"),  # 눈이 하나만 있음
}


def fail(message: str):
    sys.exit(f"멈춤: {message}")


def run(command: list[str]) -> str:
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        fail(f"{command[0]} 실패: {result.stderr.strip()[-500:]}")
    return result.stdout


def write_jsonl(path: str, rows: list[dict]):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    os.replace(tmp, path)


# ---------- ChokePoint ----------


def cp_frames_dir(seq: str) -> str:
    """시퀀스의 jpg 폴더. 없으면 내려받은 압축에서 푼다.

    압축은 두 겹이다: P1E_S1.tar.xz 안에 카메라별 P1E_S1_C1.tar.xz, 그 안에 시퀀스 폴더.
    P2는 카메라 압축 하나에 .1·.2 두 시퀀스가 들어 있다.
    """
    frames = os.path.join(CP_DIR, "frames")
    folder = os.path.join(frames, seq)
    if os.path.isdir(folder):
        return folder
    camera = seq.split(".")[0]  # P2E_S1_C1.1 → P2E_S1_C1
    session = camera.rsplit("_", 1)[0]  # P2E_S1_C1 → P2E_S1
    outer = os.path.join(CP_DIR, "archives", f"{session}.tar.xz")
    if not os.path.isfile(outer):
        fail(f"압축이 없습니다: {outer}")
    inner_dir = os.path.join(frames, "_inner")
    os.makedirs(inner_dir, exist_ok=True)
    with tarfile.open(outer) as tar:
        tar.extract(f"{camera}.tar.xz", inner_dir, filter="data")
    inner = os.path.join(inner_dir, f"{camera}.tar.xz")
    with tarfile.open(inner) as tar:
        tar.extractall(frames, filter="data")
    os.remove(inner)
    if not os.path.isdir(folder):
        fail(f"{inner}를 풀었는데 {seq} 폴더가 없습니다")
    return folder


def cp_read_gt(seq: str) -> tuple[list[int], list[dict]]:
    """정답 XML에서 프레임 번호 전체와 눈 라벨을 읽는다."""
    path = os.path.join(CP_DIR, "groundtruth", "groundtruth", f"{seq}.xml")
    root = ET.parse(path).getroot()
    numbers, labels = [], []
    for frame in root.iter("frame"):
        number = int(frame.get("number"))
        numbers.append(number)
        for person in frame.iter("person"):
            eyes = {}
            for tag in ("leftEye", "rightEye"):
                eye = person.find(tag)
                if eye is not None:
                    eyes[tag] = [int(eye.get("x")), int(eye.get("y"))]
            labels.append({"src_frame": number, "id": person.get("id"), "eyes": eyes})
    return numbers, labels


def cp_segments(numbers: list[int]) -> list[tuple[int, int]]:
    """번호가 이어지는 구간 (처음, 끝)."""
    numbers = sorted(numbers)
    segments, start = [], numbers[0]
    for prev, cur in zip(numbers, numbers[1:]):
        if cur != prev + 1:
            segments.append((start, prev))
            start = cur
    segments.append((start, numbers[-1]))
    return segments


def frame_md5s(command_input: list[str]) -> list[str]:
    """ffmpeg가 yuvj420p로 푼 프레임마다의 md5. 형식을 바꾸지 않고 담긴 Y·U·V 값 그대로 잰다."""
    out = run(["ffmpeg", "-v", "error", *command_input, "-pix_fmt", "yuvj420p", "-f", "framemd5", "-"])
    return [line.rsplit(",", 1)[1].strip() for line in out.splitlines() if line and not line.startswith("#")]


def cp_make_segment(folder: str, start: int, end: int, out_path: str):
    """jpg 구간 하나를 무손실 영상으로 만들고 프레임마다 jpg와 같은지 확인한다 (D-392).

    확인을 통과해야 이름을 바꿔 놓으므로, 파일이 있으면 확인이 끝난 것이다.
    """
    count = end - start + 1
    jpgs = ["-framerate", str(CP_FPS), "-start_number", str(start),
            "-i", os.path.join(folder, "%08d.jpg"), "-frames:v", str(count)]
    tmp = out_path + ".tmp.mp4"
    run(["ffmpeg", "-y", "-v", "error", *jpgs, "-c:v", "libx264", "-qp", "0", "-pix_fmt", "yuvj420p", tmp])
    expected, got = frame_md5s(jpgs), frame_md5s(["-i", tmp])
    if len(expected) != count or expected != got:
        os.remove(tmp)
        fail(f"{os.path.basename(out_path)}: 영상 프레임이 jpg와 다릅니다 (jpg {len(expected)}장, 영상 {len(got)}장)")
    os.replace(tmp, out_path)


def prep_chokepoint(only: list[str]):
    gt_dir = os.path.join(CP_DIR, "groundtruth", "groundtruth")
    seqs = sorted(name[:-4] for name in os.listdir(gt_dir) if name.endswith(".xml"))
    if only:
        missing = set(only) - set(seqs)
        if missing:
            fail(f"정답 XML이 없는 시퀀스: {sorted(missing)}")
        seqs = only
    total = excluded = 0
    for seq in seqs:
        numbers, labels = cp_read_gt(seq)
        folder = cp_frames_dir(seq)
        jpgs = {int(n[:-4]) for n in os.listdir(folder) if n.endswith(".jpg")}
        with open(os.path.join(folder, "all_file.txt"), encoding="utf-8") as f:
            listed = {int(line.strip()[:-4]) for line in f if line.strip()}
        bg_path = os.path.join(folder, "bg_img.txt")
        if os.path.exists(bg_path):  # P2L_S2_C1.1의 all_file.txt에는 배경 이름 0~99가 섞여 있다 (D-417)
            with open(bg_path, encoding="utf-8") as f:
                listed -= {int(line.strip()[:-4]) for line in f if line.strip()} - jpgs
        if not (set(numbers) == jpgs and listed <= jpgs):
            fail(f"{seq}: 정답 XML 프레임, jpg, all_file.txt가 서로 다릅니다")

        video_dir = os.path.join(WORK, "chokepoint", "videos")
        os.makedirs(video_dir, exist_ok=True)
        where = {}  # 원래 번호 → (구간 영상 이름, 구간 시작 번호)
        for start, end in cp_segments(numbers):
            name = f"{seq}_{start:08d}-{end:08d}.mp4"
            path = os.path.join(video_dir, name)
            if not os.path.exists(path):
                cp_make_segment(folder, start, end, path)
            for n in range(start, end + 1):
                where[n] = (name, start)

        rows = []
        for label in labels:
            key = (seq, label["src_frame"], label["id"])
            if key in CP_EXCLUDED:
                excluded += 1
                continue
            eyes = label["eyes"]
            if len(eyes) != 2 or not all(
                0 <= x < CP_SIZE[0] and 0 <= y < CP_SIZE[1] for x, y in eyes.values()
            ):
                fail(f"{key}: 채점할 수 없는 라벨인데 D-394 목록에 없습니다")
            name, start = where[label["src_frame"]]
            left, right = eyes["leftEye"], eyes["rightEye"]
            rows.append({
                "dataset": "chokepoint",
                "seq": seq,
                "video": name,
                "frame": label["src_frame"] - start,  # 구간 영상 안의 프레임 번호 (0부터), 시각은 frame/30초
                "src_frame": label["src_frame"],
                "id": label["id"],
                "left_eye": left,
                "right_eye": right,
                "size": round(math.dist(left, right), 2),  # 두 눈 사이 거리 (D-397)
            })
        write_jsonl(os.path.join(WORK, "chokepoint", "gt", f"{seq}.jsonl"), rows)
        total += len(rows)
        print(f"{seq}: 구간 영상 {len(set(v[0] for v in where.values()))}개, 라벨 {len(rows)}개")
    print(f"ChokePoint 시퀀스 {len(seqs)}개, 채점 라벨 {total}개, 뺀 라벨 {excluded}개")


# ---------- AGH ----------


def prep_agh():
    video_dir = os.path.join(AGH_DIR, "videos")
    names = sorted(n[:-4] for n in os.listdir(video_dir) if n.endswith(".avi"))
    total = 0
    for name in names:
        path = os.path.join(video_dir, f"{name}.avi")
        info = json.loads(run([
            "ffprobe", "-v", "error", "-select_streams", "v:0", "-count_frames",
            "-show_entries", "stream=width,height,r_frame_rate,nb_read_frames", "-of", "json", path,
        ]))["streams"][0]
        num, den = map(int, info["r_frame_rate"].split("/"))
        if (info["width"], info["height"]) != AGH_SIZE or num / den != AGH_FPS:
            fail(f"{name}: 크기·속도가 다릅니다 ({info})")

        with open(os.path.join(AGH_DIR, "annotations", f"{name}_anno.txt"), encoding="utf-8") as f:
            lines = [line.split() for line in f if line.strip()]
        if len(lines) != int(info["nb_read_frames"]):
            fail(f"{name}: 정답 {len(lines)}줄, 영상 {info['nb_read_frames']}프레임")
        rows = []
        for parts in lines:
            k = int(parts[0][:-4])  # "1.jpg" = 영상의 0번째 프레임
            values = [int(v) for v in parts[1:9]]
            if not any(values):
                continue  # 네 점이 모두 0 = 완전히 가려짐. 정답이 아니다 (D-348)
            points = [values[i : i + 2] for i in range(0, 8, 2)]
            ys = [p[1] for p in points]
            rows.append({
                "dataset": "agh",
                "seq": name,
                "video": f"{name}.avi",
                "frame": k - 1,  # 시각은 frame/25초
                "src_frame": k,
                "points": points,  # 왼쪽 위, 오른쪽 위, 오른쪽 아래, 왼쪽 아래
                "size": max(ys) - min(ys),  # 네 점으로 만든 박스의 높이 (D-397)
            })
        write_jsonl(os.path.join(WORK, "agh", "gt", f"{name}.jsonl"), rows)
        total += len(rows)
    print(f"AGH 영상 {len(names)}개, 채점 라벨 {total}개")


def main():
    if shutil.which("ffmpeg") is None or shutil.which("ffprobe") is None:
        fail("ffmpeg·ffprobe가 없습니다")
    if len(sys.argv) >= 2 and sys.argv[1] == "chokepoint":
        prep_chokepoint(sys.argv[2:])
    elif len(sys.argv) == 2 and sys.argv[1] == "agh":
        prep_agh()
    else:
        fail(__doc__)


if __name__ == "__main__":
    main()
