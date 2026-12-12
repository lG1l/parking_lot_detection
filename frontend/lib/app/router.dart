import 'package:go_router/go_router.dart';

import '../features/admin_upload/admin_upload_page.dart';
import '../features/auth/login_page.dart';
import '../features/auth/signup_page.dart';
import '../features/auth/start_page.dart';
import '../features/candidates/candidates_page.dart';
import '../features/cases/case_link_page.dart';
import '../features/damage_input/damage_input_page.dart';
import '../features/info/info_page.dart';
import '../features/notifications/notifications_page.dart';
import '../features/results/results_page.dart';
import '../features/settings/settings_page.dart';
import '../features/still_review/still_review_page.dart';
import '../features/video_status/case_waiting_page.dart';
import '../features/video_status/video_status_page.dart';
import '../features/videos/video_list_page.dart';

// 웹 기본 주소 형식은 /#/경로다 (03장 3.2). 주소 목록은 D-179, 사건 주소는 D-211.
// `/`는 3번으로 로그인 여부를 보고 목록이나 로그인으로 보낸다.
// 모든 경로를 한 단계로 둔다. 중첩하면 go_router가 상위 화면도 함께 만들어
// 목록(8번)이나 상태 화면(9번 주기 조회)이 뒤에서 같이 돈다.
GoRouter createRouter({String initialLocation = '/'}) => GoRouter(
  initialLocation: initialLocation,
  routes: [
    GoRoute(path: '/', builder: (_, _) => const StartPage()),
    GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
    // 회원가입 (D-356). 카카오 콜백(36번)이 실패하면 `?error=<code>`를 붙여 이 주소로 돌려보낸다.
    // 주소를 바꾸면 백엔드 `app/kakao.py`의 SIGNUP_PAGE도 같이 바꾼다
    GoRoute(
      path: '/signup',
      builder: (_, state) => SignupPage(error: state.uri.queryParameters['error']),
    ),
    // 두 계정: 로그인 뒤 첫 화면 이용 안내 (D-235)
    // `?welcome=1`: 카카오 가입을 마치고 처음 들어왔을 때 환영 창 (D-371)
    GoRoute(
      path: '/info',
      builder: (_, state) => InfoPage(welcome: state.uri.queryParameters['welcome'] == '1'),
    ),
    GoRoute(path: '/videos', builder: (_, _) => const VideoListPage()),
    // 피해자 계정: 사건 초대 수락 (D-233)
    GoRoute(path: '/notifications', builder: (_, _) => const NotificationsPage()),
    // 두 계정: 설정 (마이페이지 + 환경설정, D-291). 옛 마이페이지 주소는 설정으로 보낸다
    GoRoute(path: '/mypage', redirect: (_, _) => '/settings'),
    GoRoute(path: '/settings', builder: (_, _) => const SettingsPage()),
    // 관리자 계정: 사건 관계자 연결(21번) → 그 사건의 업로드 (D-204)
    GoRoute(path: '/cases/new', builder: (_, _) => const CaseLinkPage()),
    GoRoute(
      path: '/cases/:caseId/upload',
      builder: (_, state) => AdminUploadPage(caseId: int.parse(state.pathParameters['caseId']!)),
    ),
    // 피해자 계정: 영상이 아직 없는 사건의 업로드 대기 (D-312)
    GoRoute(
      path: '/cases/:caseId/waiting',
      builder: (_, state) => CaseWaitingPage(caseId: int.parse(state.pathParameters['caseId']!)),
    ),
    GoRoute(
      path: '/videos/:videoId',
      builder: (_, state) => VideoStatusPage(
        videoId: state.pathParameters['videoId']!,
        expired: state.uri.queryParameters['expired'] == '1',
        agreed: state.uri.queryParameters['agreed'] == '1',
      ),
    ),
    // 관리자 계정: 정지 장면 검수 (D-459)
    GoRoute(
      path: '/videos/:videoId/review',
      builder: (_, state) => StillReviewPage(videoId: state.pathParameters['videoId']!),
    ),
    GoRoute(
      path: '/videos/:videoId/input',
      builder: (_, state) => DamageInputPage(videoId: state.pathParameters['videoId']!),
    ),
    GoRoute(
      path: '/videos/:videoId/candidates',
      builder: (_, state) => CandidatesPage(videoId: state.pathParameters['videoId']!),
    ),
    GoRoute(
      path: '/videos/:videoId/results',
      builder: (_, state) => ResultsPage(videoId: state.pathParameters['videoId']!),
    ),
  ],
);
