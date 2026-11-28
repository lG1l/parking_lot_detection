// 가입 화면의 입력 규칙과 안내 문구 (D-356, 08장 8.2). 서버(`app/kakao.py` SignupBody)와 같은 규칙이다.

/// 아이디: 영소문자·숫자 4~20자.
String? loginIdError(String id) {
  if (id.isEmpty) return '아이디를 입력하세요';
  if (!RegExp(r'^[a-z0-9]{4,20}$').hasMatch(id)) return '영문 소문자와 숫자로 4~20자를 입력하세요';
  return null;
}

/// 이름: 앞뒤 공백을 뺀 1~20자, 제어 문자 없음.
String? nameError(String name) {
  final t = name.trim();
  if (t.isEmpty) return '이름을 입력하세요';
  if (name.length > 20) return '20자 이내로 입력하세요';
  if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) return '쓸 수 없는 문자가 있습니다';
  return null;
}

/// 비밀번호: 대문자·소문자·숫자·특수문자 중 2종류 이상이면 10자, 3종류 이상이면 8자 이상.
/// 출력 가능한 ASCII 64자까지, 아이디와 같으면 안 된다.
String? passwordError(String password, String loginId) {
  if (password.isEmpty) return '비밀번호를 입력하세요';
  if (!RegExp(r'^[\x20-\x7e]*$').hasMatch(password)) return '영문·숫자·특수문자만 쓸 수 있습니다';
  if (password.length > 64) return '64자 이내로 입력하세요';
  if (password == loginId) return '아이디와 다른 비밀번호를 입력하세요';
  final kinds = [r'[A-Z]', r'[a-z]', r'[0-9]', r'[^A-Za-z0-9]'].where((k) => RegExp(k).hasMatch(password)).length;
  final ok = (kinds >= 3 && password.length >= 8) || (kinds == 2 && password.length >= 10);
  return ok ? null : passwordRule;
}

const passwordRule = '2종류 이상 조합이면 10자, 3종류 이상 조합이면 8자 이상 입력하세요';

/// 비밀번호 칸 아래 늘 보이는 규칙 안내.
const passwordHelp = '영문 대문자·소문자·숫자·특수문자 중 2종류 이상이면 10자, 3종류 이상이면 8자 이상';

String? confirmError(String confirm, String password) {
  if (confirm.isEmpty) return '비밀번호를 한 번 더 입력하세요';
  return confirm == password ? null : '비밀번호가 서로 다릅니다';
}

/// 역할을 고를 때 보이는 책임 안내 (08장 8.2).
const roleNotice = '역할은 사실대로 골라 주세요. 사실과 다르게 골라 생긴 책임은 가입한 사람에게 있습니다.';

/// 가입 시작(35번)·카카오 콜백(36번, 주소의 `error=`)이 돌려준 code의 안내.
String signupErrorMessage(String code) => switch (code) {
  'LOGIN_ID_TAKEN' => '이미 쓰고 있는 아이디입니다. 다른 아이디를 입력하세요.',
  'KAKAO_ALREADY_USED' => '이 카카오 계정으로 이미 가입한 계정이 있습니다. 카카오 계정 하나로 계정 하나만 만들 수 있습니다.',
  'KAKAO_EXPIRED' => '인증 시간이 지났습니다. 처음부터 다시 가입해 주세요.',
  'KAKAO_CANCELLED' => '카카오 인증을 취소했습니다. 가입하려면 다시 인증해 주세요.',
  'KAKAO_FAILED' => '카카오 인증에 실패했습니다. 잠시 후 다시 시도해 주세요.',
  'KAKAO_NOT_CONFIGURED' => '지금은 가입할 수 없습니다. 잠시 후 다시 시도해 주세요.',
  'TOO_MANY_ATTEMPTS' => '시도가 너무 많습니다. 잠시 후 다시 시도해 주세요.',
  'VALIDATION_FAILED' => '입력값이 올바르지 않습니다. 다시 확인해 주세요.',
  _ => '일시적인 시스템 오류가 발생했습니다. 잠시 후 다시 시도해 주세요.',
};
