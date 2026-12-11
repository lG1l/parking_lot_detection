// 01장 1.6 주요 상수 중 화면이 쓰는 값. 백엔드 상수와 같아야 한다.

/// 서비스 이름 (D-182). 로그인 화면·상단 바·브라우저 탭 제목에 쓴다.
const serviceName = '마스킹 기반 주차장 CCTV 후보선별 서비스';

/// 9번 주기 조회 간격 (D-138, D-19).
const pollInterval = Duration(seconds: 5);

/// 관리자 업로드 한도 5GB (D-22). 백엔드 `MAX_UPLOAD_BYTES`와 같다.
const maxUploadBytes = 5 * 1024 * 1024 * 1024;

/// 관리자 업로드 확장자 (D-43).
const uploadExtensions = ['mp4', 'avi', 'mkv', 'mov'];

/// 업로드 남은 시간이 이 값 이하가 되면 16번을 1회 부른다 (D-62).
const warmupThreshold = Duration(minutes: 3);

/// 파손 사진 한도 20MB와 확장자 (D-83).
const maxPhotoBytes = 20 * 1024 * 1024;
const photoExtensions = ['jpg', 'jpeg', 'png', 'heic'];

/// 파손 설명 최대 글자 수 (01장 1.6).
const maxDescriptionLength = 500;

/// 정지 장면 검수에서 더 가릴 박스 최대 개수. 앞 검수의 박스까지 합친 값이다 (D-460).
const maxReviewBoxes = 20;

/// 채팅 메시지 최대 글자 수 (01장 1.6, 05장 31번 초안, D-290).
const maxMessageLength = 1000;

/// 후보 묶음 하나의 최대 후보 수 (01장 1.6). 전체 묶음 수를 셀 때 쓴다.
const batchSize = 10;

/// 사용자 재시도 최대 횟수 (D-112). 문구에만 쓰고 남은 횟수는 서버 값을 쓴다.
const maxUserRetries = 3;

/// 파일 이름의 마지막 `.` 뒤를 소문자로. 없으면 빈 문자열.
String fileExtension(String filename) {
  final dot = filename.lastIndexOf('.');
  if (dot < 0 || dot == filename.length - 1) return '';
  return filename.substring(dot + 1).toLowerCase();
}
