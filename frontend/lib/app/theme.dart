import 'package:flutter/material.dart';

// 색 코드는 여기 한 번만 적는다. 색상표는 와이어프레임 캔버스를 따른다 (D-190).
// design_car 시안 (어두운 유리): 화면 바탕은 아주 어둡게 덮은 밤 주차장 사진(PageGlow)이고,
// 요소는 흰색을 옅게 깐 유리 판에 담는다. 그래서 글자·선 색은 어두운 바탕 기준의 밝은 색이다.
// 밝은 구역이 있는 이용 안내만 예전 밝은 색([appLightTheme], light* 상수)을 쓴다.
const pointColor = Color(0xFFF08BC4); // 강조 글자 · 확인 완료 · 후보 선택 가능. 어두운 바탕에서 밝은 분홍 (약 8:1)
const inkColor = Color(0xFFEEEAF6); // 모든 글자. 어두운 바탕과 약 15:1
const subColor = Color(0xFFA9A3BE); // 보조 글자 (약 7.5:1)
const progressColor = Color(0xFF8E97AA); // 업로드 중 · 대기 중 · 분석 중
const lineColor = Color(0x1FFFFFFF); // 테두리 · 구분선 · 종료됨. 흰색 12%
const offWhiteColor = Color(0xFFFBF8FC); // 진한(분홍·어두운) 바탕 위 글자
const glassFillColor = Color(0x0FFFFFFF); // 유리 판 바탕. 흰색 6%
const pointLightColor = Color(0x33C92A85); // 분홍 20%. 내가 보낸 채팅 말풍선 바탕 (D-297)
const failColor = Color(0xFFFF9A9A); // 분석 실패 · 오류 글자. 어두운 바탕에서 밝은 빨강 (약 8:1)
const surfaceColor = Color(0xFF1D1A26); // 대화상자 · 메뉴 등 떠 있는 판 (불투명)

// 화면 겉모습 "새 컨셉" (D-305).
const whiteColor = Color(0xFFFFFFFF); // 흰색 (분홍 버튼 위 글자 등)
const pillColor = Color(0xFFC92A85); // 주요 버튼 바탕. 이용 안내 첫 화면 분홍 (흰 글자와 약 5.1:1, design_car)
const dangerColor = Color(0xFFC53030); // 위험 버튼 바탕. 흰 글자와 5.47:1. 글자로 쓸 때는 [failColor]
const hairColor = Color(0x38FFFFFF); // 입력칸 밑줄 · 막힌 버튼 테두리. 흰색 22%
const accentLineColor = Color(0x73C92A85); // 구역 머리선 · 목록 머리 아래선. 분홍 45% (예전 검은 선 대신, design_car)
const focusLineColor = Color(0xFFE06AAE); // 입력칸 포커스 · 탭 밑줄 · 단계 막대. 밝은 분홍, 글자가 아닌 표시로만

// 이용 안내(밝은 구역)에서 쓰는 예전 밝은 색
const lightInkColor = Color(0xFF1E1B2E);
const lightSubColor = Color(0xFF5B5670);
const lightPointColor = Color(0xFF8A1F5E);
const lightLineColor = Color(0xFFE6DCEC);
const lightHairColor = Color(0xFFD5C8DF);

// 보조 아이콘·상태 점 + 글자 (D-305). 어두운 유리 위에서 글자로 읽히게 밝게 잡았다
const doneChipColor = Color(0xFFA9B4C6); // 연필 아이콘 등
const actionStatusColor = Color(0xFFF48FC8); // 내가 할 일(후보 선택 가능 등). 밝은 분홍
const waitingStatusColor = Color(0xFFAEB8CC); // 기다리는 중(대기·분석·업로드 중 등). 밝은 회청
const failChipColor = Color(0xFFF09A9A); // 분석 실패·업로드 확인 안 됨 점·글자. 밝은 빨강

// 색상표 밖의 보조 회색. 작은 안내 글자, 입력칸 테두리, 막힌 버튼.
const noteColor = Color(0xFF9C96B0); // 어두운 바탕에서 약 6:1
// 정지 장면 위 표시 (D-190, D-237): 고른 차량 노랑, 파손 부위 주황, 바닥 점 테두리 흰색, 고른 파손 변 빨강
const vehicleColor = Color(0xFFFACC15);
const damageColor = Color(0xFFC2410C);
const floorEdgeColor = Color(0xFFFFFFFF); // 바닥 모서리 점 테두리
// 고른 변은 형광 선으로 그린다 (D-295): 파손 변은 빨간 형광, 차 앞쪽 변은 초록 형광 (D-212)
const chosenEdgeColor = Color(0xFFFF2D3D);
const frontEdgeColor = Color(0xFF22E55F);
// 바닥 네 모서리 점·연결선은 밝은 파랑에 옅은 빛 번짐, 드래그 중인 파손 부위는 빨간 네 모서리만 (D-237)
const cornerColor = Color(0xFF3D8BFF);
const damageDragColor = failChipColor;
const _disabledTextColor = Color(0x66FFFFFF); // 막힌 버튼 글자 (막힌 것은 접근성 대비 기준 밖)

/// 앱 글꼴 이름. 화면에서 글꼴을 직접 적을 때도 이 상수를 쓴다 (바꿀 때 여기 한 줄과 pubspec.yaml만 고친다).
const appFontFamily = 'GmarketSans';

// 모서리 둥글기: 버튼·입력칸 / 대화상자 / 카드·상태 칩
const pillRadius = 999.0; // 알약 버튼
const _dialogRadius = 26.0;
const cardRadius = 16.0;
const stillRadius = 24.0; // 정지 장면·영상 상자 (D-305)

// design_venom 시안: 밝은 살구·라벤더에서 짙은 남보라로 넘어가는 스크롤 이야기 (레퍼런스 design_reference/venom.mp4).
// 아직 info 화면에만 쓴다.
const venomLilacColor = Color(0xFFF2E8F3); // 밝은 바탕 왼쪽 위
const venomPeachColor = Color(0xFFFBEDE6); // 밝은 바탕 오른쪽 아래
const venomInkColor = Color(0xFF1E1B2E); // 밝은 바탕 글자. 약 15:1
const venomInkSubColor = Color(0xFF5B5670); // 밝은 바탕 보조 글자. 약 6.5:1
const venomNightColor = Color(0xFF17162A); // 어두운 바탕
const venomNightTextColor = Color(0xFFEEEAF6); // 어두운 바탕 글자. 약 15:1
const venomNightSubColor = Color(0xFFA9A3BE); // 어두운 바탕 보조 글자. 약 7.5:1
const venomAccentColor = Color(0xFF7B3F96); // 강조 보라 (밝은 바탕 글자·버튼). 밝은 바탕과 약 6:1, 흰 글자와 약 8:1
const venomAccentPinkColor = Color(0xFFB0679C); // 그라데이션 끝 모브
const venomAccentLightColor = Color(0xFFC59BE0); // 어두운 바탕 위 강조 글자. 약 7.8:1

// design_car: 첫 화면은 design_pic(어두운 실사 배경 + 분홍), 그 아래 스크롤 장면은 design_venom(보라).
const picTextColor = Color(0xFFF7F5F2); // 사진 위 글자. 약 18:1
const picSubColor = Color(0xFFBDB6B0); // 사진 위 보조 글자. 약 10:1
const picLineColor = Color(0x24FFFFFF); // 선 · 유리 테두리
const picAccentColor = Color(0xFFC92A85); // 분홍 버튼 바탕. 흰 글자와 약 5.1:1
const picAccentLightColor = Color(0xFFF472B6); // 어두운 바탕 위 분홍 글자. 약 7.6:1

/// 카드 아래 옅은 그림자 (캔버스 `box-shadow`).
const cardShadow = [
  BoxShadow(color: Color(0x0F2D3748), offset: Offset(0, 1), blurRadius: 3),
  BoxShadow(color: Color(0x0A2D3748), offset: Offset(0, 1), blurRadius: 2),
];

/// 앱 전체 겉모습을 정하는 곳. 화면은 색을 역할 이름(colorScheme.xxx)이나 위 상수로만 쓴다.
// 핫 리로드에도 바뀐 색이 바로 보이도록 쓸 때마다 만든다 (앱 맨 위에서 한 번 쓰는 값이라 비용은 작다)
ThemeData get appTheme => _buildTheme(dark: true);

/// 이용 안내처럼 밝은 구역이 있는 화면의 예전 밝은 테마.
ThemeData get appLightTheme => _buildTheme(dark: false);

ThemeData _buildTheme({required bool dark}) {
  final ink = dark ? inkColor : lightInkColor;
  final sub = dark ? subColor : lightSubColor;
  final line = dark ? lineColor : lightLineColor;
  final hair = dark ? hairColor : lightHairColor;
  final surface = dark ? surfaceColor : whiteColor;
  final colorScheme = ColorScheme.fromSeed(
    seedColor: pillColor,
    brightness: dark ? Brightness.dark : Brightness.light,
    dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    primary: dark ? pillColor : lightPointColor,
    onPrimary: offWhiteColor,
    secondary: sub,
    onSecondary: dark ? surfaceColor : offWhiteColor,
    tertiary: pillColor,
    onTertiary: offWhiteColor,
    error: dark ? failColor : const Color(0xFF93000A),
    onError: dark ? surfaceColor : offWhiteColor,
    surface: surface,
    onSurface: ink,
    onSurfaceVariant: sub,
    surfaceContainerLowest: surface,
    surfaceContainerLow: surface,
    surfaceContainer: surface,
    surfaceContainerHigh: surface,
    surfaceContainerHighest: dark ? const Color(0xFF2A2634) : lightLineColor,
    outline: dark ? const Color(0x59FFFFFF) : const Color(0xFF8F8F8B),
    outlineVariant: line,
    inverseSurface: dark ? const Color(0xFF2A2634) : lightInkColor,
    onInverseSurface: offWhiteColor,
  );
  final base = ThemeData(colorScheme: colorScheme, fontFamily: appFontFamily);

  final textTheme = _textTheme(
    base.textTheme.apply(bodyColor: ink, displayColor: ink),
    note: dark ? noteColor : const Color(0xFF555555),
  );
  final pillShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(pillRadius));
  const buttonText = TextStyle(fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: 0);
  const buttonSize = Size(0, 44);
  const buttonPadding = EdgeInsets.symmetric(horizontal: 20);
  final disabledText = dark ? _disabledTextColor : const Color(0xFFA0AEC0);
  final disabledBg = dark ? glassFillColor : whiteColor;
  // 테두리형 버튼 선: 어두운 바탕에서는 흰 선을 조금 옅게 (흰 글자보다 튀지 않게)
  final outlineSide = dark ? const Color(0x73FFFFFF) : lightInkColor;

  return base.copyWith(
    textTheme: textTheme,
    scaffoldBackgroundColor: dark ? const Color(0xFF0D0B12) : whiteColor,
    dividerColor: line,
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            shape: pillShape,
            minimumSize: buttonSize,
            padding: buttonPadding,
            textStyle: buttonText,
            backgroundColor: pillColor,
            foregroundColor: whiteColor,
            disabledBackgroundColor: disabledBg,
            disabledForegroundColor: disabledText,
            disabledMouseCursor: SystemMouseCursors.forbidden,
          ).copyWith(
            side: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.disabled) ? BorderSide(color: hair, width: 1.5) : null,
            ),
          ),
    ),
    // 테두리형 버튼은 투명 바탕에 1.5px 선. 막히면 옅은 선
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(pillShape),
        minimumSize: const WidgetStatePropertyAll(buttonSize),
        padding: const WidgetStatePropertyAll(buttonPadding),
        textStyle: const WidgetStatePropertyAll(buttonText),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? disabledText : ink),
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled) ? disabledBg : Colors.transparent,
        ),
        side: WidgetStateProperty.resolveWith(
          (s) => BorderSide(color: s.contains(WidgetState.disabled) ? hair : outlineSide, width: 1.5),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: pillShape,
        minimumSize: buttonSize,
        textStyle: buttonText,
        foregroundColor: dark ? pointColor : pillColor,
      ),
    ),
    cardTheme: CardThemeData(
      color: dark ? glassFillColor : offWhiteColor,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cardRadius),
        side: BorderSide(color: line),
      ),
    ),
    // 입력칸은 밑줄만 (D-305). 칸 이름은 위 작은 소제목이라 라벨은 화면이 따로 둔다
    inputDecorationTheme: InputDecorationTheme(
      filled: false,
      contentPadding: const EdgeInsets.symmetric(vertical: 12),
      hintStyle: TextStyle(color: dark ? noteColor : null),
      border: UnderlineInputBorder(borderSide: BorderSide(color: hair, width: 1.5)),
      enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: hair, width: 1.5)),
      focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: focusLineColor, width: 2)),
      errorBorder: const UnderlineInputBorder(borderSide: BorderSide(color: dangerColor, width: 1.5)),
      focusedErrorBorder: const UnderlineInputBorder(borderSide: BorderSide(color: dangerColor, width: 2)),
      errorStyle: TextStyle(color: dark ? failColor : dangerColor),
    ),
    // 탭은 분홍 밑줄 2px (D-305)
    tabBarTheme: TabBarThemeData(
      indicatorColor: focusLineColor,
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: line,
      labelColor: ink,
      unselectedLabelColor: sub,
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius)),
      side: BorderSide.none,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      elevation: 24,
      shadowColor: Colors.black,
      // design_car: 크게 둥근 판에 옅은 흰 테두리, 위 가운데 빛나는 아이콘(DialogBadge)과 어울리게 넉넉한 여백
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_dialogRadius),
        side: BorderSide(color: dark ? const Color(0x24FFFFFF) : lightLineColor),
      ),
      barrierColor: dark ? const Color(0xB3000000) : null,
      titleTextStyle: textTheme.titleMedium?.copyWith(fontSize: 20, fontWeight: FontWeight.w700),
      contentTextStyle: textTheme.bodyLarge?.copyWith(fontSize: 15, height: 1.65, color: sub),
      actionsPadding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: dark ? focusLineColor : lightPointColor,
      circularTrackColor: line,
      linearTrackColor: line,
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? pillColor : null),
      checkColor: const WidgetStatePropertyAll(offWhiteColor),
      side: BorderSide(color: dark ? const Color(0x8CFFFFFF) : lightSubColor, width: 1.5),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? focusLineColor : sub),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: dark ? const Color(0xFF2A2634) : lightInkColor,
      contentTextStyle: const TextStyle(color: offWhiteColor, fontFamily: appFontFamily),
    ),
    popupMenuTheme: PopupMenuThemeData(color: surface),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF2A2634) : lightInkColor,
        borderRadius: BorderRadius.circular(6),
      ),
      textStyle: const TextStyle(color: offWhiteColor, fontSize: 12),
    ),
  );
}

/// 크기는 Material 3 기본 그대로. 굵기만 정하고 자간은 0으로 둔다
/// (기본 자간은 영문 기준이라 한글이 벌어져 보인다).
TextTheme _textTheme(TextTheme t, {required Color note}) {
  TextStyle? w(TextStyle? s, FontWeight weight) => s?.copyWith(fontWeight: weight, letterSpacing: 0);
  return t.copyWith(
    displayLarge: w(t.displayLarge, FontWeight.w400),
    displayMedium: w(t.displayMedium, FontWeight.w400),
    displaySmall: w(t.displaySmall, FontWeight.w400),
    headlineLarge: w(t.headlineLarge, FontWeight.w600),
    headlineMedium: w(t.headlineMedium, FontWeight.w600),
    headlineSmall: w(t.headlineSmall, FontWeight.w600),
    titleLarge: w(t.titleLarge, FontWeight.w600),
    titleMedium: w(t.titleMedium, FontWeight.w600),
    titleSmall: w(t.titleSmall, FontWeight.w600),
    bodyLarge: w(t.bodyLarge, FontWeight.w400),
    bodyMedium: w(t.bodyMedium, FontWeight.w400),
    bodySmall: w(t.bodySmall, FontWeight.w400)?.copyWith(color: note, fontSize: 13),
    labelLarge: w(t.labelLarge, FontWeight.w500),
    labelMedium: w(t.labelMedium, FontWeight.w500),
    labelSmall: w(t.labelSmall, FontWeight.w500),
  );
}
