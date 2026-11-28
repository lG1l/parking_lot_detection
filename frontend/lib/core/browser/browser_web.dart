import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui' show Size;

import 'package:web/web.dart' as web;

import 'browser.dart';

Browser createBrowser() => _WebBrowser();

class _WebFile implements PickedFile {
  _WebFile(this.file);

  final web.File file;
  String? _objectUrl;

  @override
  String get name => file.name;

  @override
  int get size => file.size;

  @override
  String get objectUrl => _objectUrl ??= web.URL.createObjectURL(file);
}

class _WebBrowser implements Browser {
  @override
  Future<PickedFile?> pickFile(List<String> extensions) {
    final input = web.HTMLInputElement()
      ..type = 'file'
      ..accept = extensions.map((e) => '.$e').join(',');
    final done = Completer<PickedFile?>();
    input.onchange = (web.Event _) {
      final f = input.files?.item(0);
      if (!done.isCompleted) done.complete(f == null ? null : _WebFile(f));
    }.toJS;
    input.addEventListener(
      'cancel',
      (web.Event _) {
        if (!done.isCompleted) done.complete(null);
      }.toJS,
    );
    input.click();
    return done.future;
  }

  @override
  Future<int> putFile(
    String url,
    PickedFile file, {
    Map<String, String> headers = const {},
    void Function(int sent, int total)? onProgress,
  }) {
    final done = Completer<int>();
    final xhr = web.XMLHttpRequest()..open('PUT', url);
    headers.forEach((name, value) => xhr.setRequestHeader(name, value));
    if (onProgress != null) {
      xhr.upload.onprogress = (web.ProgressEvent e) {
        onProgress(e.loaded, e.total);
      }.toJS;
    }
    void finish(int status) {
      if (!done.isCompleted) done.complete(status);
    }

    xhr.onload = (web.Event _) {
      finish(xhr.status);
    }.toJS;
    xhr.onerror = (web.Event _) {
      finish(0);
    }.toJS;
    xhr.onabort = (web.Event _) {
      finish(0);
    }.toJS;
    xhr.send((file as _WebFile).file);
    return done.future;
  }

  @override
  Future<Size?> imageNaturalSize(String url) {
    final done = Completer<Size?>();
    final img = web.HTMLImageElement();
    img.onload = (web.Event _) {
      if (!done.isCompleted) {
        done.complete(Size(img.naturalWidth.toDouble(), img.naturalHeight.toDouble()));
      }
    }.toJS;
    img.onerror = (web.Event _) {
      if (!done.isCompleted) done.complete(null);
    }.toJS;
    img.src = url;
    return done.future;
  }

  @override
  void log(String message) => web.console.log(message.toJS);

  @override
  void goTo(String url) => web.window.location.assign(url);

  /// 푸시 Service Worker. Flutter Service Worker("/")와 scope를 나눈다 (D-358).
  static const _pushWorker = '/push/push_sw.js';
  static const _pushScope = '/push/';

  bool get _pushSupported =>
      web.window.isSecureContext && web.window.has('Notification') && web.window.navigator.has('serviceWorker');

  @override
  String pushPermission() => _pushSupported ? web.Notification.permission : 'unsupported';

  @override
  Future<Map<String, dynamic>?> subscribePush(String publicKey, {required bool ask}) async {
    if (!_pushSupported) return null;
    try {
      var permission = web.Notification.permission;
      if (permission == 'default' && ask) permission = (await web.Notification.requestPermission().toDart).toDart;
      if (permission != 'granted') return null;
      final container = web.window.navigator.serviceWorker;
      final reg = await container.register(_pushWorker.toJS, web.RegistrationOptions(scope: _pushScope)).toDart;
      // 처음 등록하면 설치가 끝나야 구독할 수 있다. 오래 걸리면 포기한다
      for (var i = 0; reg.active == null && i < 50; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (reg.active == null) return null;
      final sub = await reg.pushManager
          .subscribe(web.PushSubscriptionOptionsInit(userVisibleOnly: true, applicationServerKey: publicKey.toJS))
          .toDart;
      final json = sub.toJSON().dartify();
      return json is Map ? Map<String, dynamic>.from(json.map((k, v) => MapEntry('$k', v))) : null;
    } catch (e) {
      log('push subscribe failed: $e');
      return null;
    }
  }

  StreamController<String>? _opens;

  @override
  Stream<String> get pushOpens {
    final existing = _opens;
    if (existing != null) return existing.stream;
    final c = _opens = StreamController<String>.broadcast();
    if (_pushSupported) {
      web.window.navigator.serviceWorker.addEventListener(
        'message',
        (web.MessageEvent e) {
          final data = e.data.dartify();
          if (data is Map && data['type'] == 'push-open' && data['url'] is String) c.add(data['url'] as String);
        }.toJS,
      );
    }
    return c.stream;
  }

  /// Flutter 웹은 앱이 쌓은 기록마다 state에 serialCount(첫 기록 0)를 붙인다.
  /// 0보다 크면 앱 안에 이전 화면이 있다. 주소를 바로 열었으면 0이다.
  @override
  bool historyBack() {
    final state = web.window.history.state.dartify();
    final serial = state is Map ? state['serialCount'] : null;
    if (serial is! num || serial <= 0) return false;
    web.window.history.back();
    return true;
  }

  // localStorage는 사생활 보호 창 등에서 막혀 예외가 날 수 있다. 읽기는 null, 쓰기는 무시한다.
  @override
  String? readLocal(String key) {
    try {
      return web.window.localStorage.getItem(key);
    } catch (_) {
      return null;
    }
  }

  @override
  void writeLocal(String key, String value) {
    try {
      web.window.localStorage.setItem(key, value);
    } catch (_) {}
  }
}
