"""AWS 모드의 SQS 대기열 (10-라, D-363 라-4·라-5). folder_queue와 같은 모양의 받기·지우기다.

받기는 메시지와 함께 "영수증 값"(ReceiptHandle)을 주고, 처리가 끝나면 그 값으로 메시지를 지운다.
지우지 않은 메시지는 "SQS 가시성 제한 시간"(01장 1.6) 뒤 다시 오고, 그때마다 받은 횟수가 1씩 는다.
client는 main.py가 만든 boto3 SQS 클라이언트다 (이 파일은 클라이언트를 만들지 않는다).
"""

from pipeline.worker.folder_queue import parse_message

# SQS 긴 폴링 대기 시간 (초, 01장 1.6, D-16). 메시지가 없으면 이만큼 기다렸다가 빈손으로 돌아온다
LONG_POLL_SECONDS = 20

# 받은 횟수를 담은 속성 이름. 받을 때 달라고 해야 함께 온다
RECEIVE_COUNT_ATTRIBUTE = "ApproximateReceiveCount"
# SQS가 메시지를 받아 둔 시각을 담은 속성 이름. 값은 유닉스 밀리초다 (처리 시간 기록에 쓴다, D-449)
SENT_ATTRIBUTE = "SentTimestamp"


def delete_message(client, queue_url: str, receipt_handle: str) -> None:
    """처리가 끝난 메시지를 영수증 값으로 지운다."""
    client.delete_message(QueueUrl=queue_url, ReceiptHandle=receipt_handle)


def receive_one(
    client, queue_url: str, wait_seconds: int = LONG_POLL_SECONDS
) -> tuple[str, int, str, int, float | None] | None:
    """메시지 하나를 받아 (영수증 값, 작업 번호, 종류, 받은 횟수, 보낸 시각)을 준다. 없으면 None이다.

    보낸 시각은 유닉스 초다. 속성이 오지 않았으면 None이다 (기록에만 쓰므로 없어도 처리는 한다).

    한 번에 하나만 받는다. 여러 개를 받으면 나머지가 처리를 기다리다 가시성 제한 시간을 넘겨
    다시 전달된다 (라-4). 본문을 못 읽는 메시지는 한 줄 찍고 지운 뒤 None을 준다.
    """
    response = client.receive_message(
        QueueUrl=queue_url,
        MaxNumberOfMessages=1,
        WaitTimeSeconds=wait_seconds,
        MessageSystemAttributeNames=[RECEIVE_COUNT_ATTRIBUTE, SENT_ATTRIBUTE],
    )
    messages = response.get("Messages", [])
    if not messages:
        return None
    message = messages[0]
    receipt_handle = message["ReceiptHandle"]
    parsed = parse_message(message["Body"])
    if parsed is None:
        # 다시 받아도 못 읽으므로 지운다
        print(f"skipping {message['MessageId']}: unreadable message", flush=True)
        delete_message(client, queue_url, receipt_handle)
        return None
    receive_count = int(message["Attributes"][RECEIVE_COUNT_ATTRIBUTE])
    sent_ms = message["Attributes"].get(SENT_ATTRIBUTE)
    sent_sec = int(sent_ms) / 1000 if sent_ms else None
    return receipt_handle, *parsed, receive_count, sent_sec
