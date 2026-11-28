// 분석 완료 웹 푸시용 Service Worker (D-358, D-370). 07장 3.9.
// Flutter의 flutter_service_worker.js는 "/" scope에 등록되고 활성화되면 스스로 등록을 지운다.
// 같은 scope에 두면 푸시 구독까지 함께 지워져서, 이 파일은 /push/ 아래에 두고 scope도 /push/로 좁힌다.
// 푸시 내용은 {"title", "body", "url"}이다 (05장 "푸시 내용"). 사건·파일 이름은 들어 있지 않다.

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

self.addEventListener('push', (event) => {
  let data = {};
  try {
    data = event.data ? event.data.json() : {};
  } catch (_) {
    data = {};
  }
  const title = data.title || '알림';
  event.waitUntil(
    self.registration.showNotification(title, {
      body: data.body || '',
      icon: '/icons/Icon-192.png',
      badge: '/icons/Icon-192.png',
      data: { url: data.url || '/' },
    }),
  );
});

// 알림을 누르면 영상 상태 화면을 연다. 이 서비스의 탭이 열려 있으면 그 탭을 앞으로 가져와
// 앱에 주소를 알리고(앱이 라우터로 옮긴다), 없으면 새 탭을 연다.
// 열린 탭은 이 Service Worker가 제어하지 않아(scope가 다르다) navigate()를 쓸 수 없다.
self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const url = new URL((event.notification.data && event.notification.data.url) || '/', self.location.origin).href;
  event.waitUntil(
    (async () => {
      const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
      for (const client of windows) {
        if (new URL(client.url).origin === self.location.origin) {
          await client.focus();
          client.postMessage({ type: 'push-open', url });
          return;
        }
      }
      await self.clients.openWindow(url);
    })(),
  );
});
