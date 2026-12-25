// Strażnik – powiadomienia push. Niczego nie zapisuje w pamięci przeglądarki, panel zawsze jest świeży z serwera.
self.addEventListener('install', function () { self.skipWaiting(); });
self.addEventListener('activate', function (e) { e.waitUntil(self.clients.claim()); });
self.addEventListener('push', function (e) {
  var m = {};
  try { m = e.data.json(); } catch (x) { m = { title: 'Strażnik', body: 'Nowe powiadomienie' }; }
  e.waitUntil(self.registration.showNotification(m.title || 'Strażnik', { body: m.body || '', icon: 'icon-192.png', badge: 'icon-192.png', tag: m.tag || 'sz', renotify: true, data: { url: m.url || '' } }));
});
self.addEventListener('notificationclick', function (e) {
  var go = String((e.notification.data || {}).url || '');
  if (go.charAt(0) !== '?') go = '';
  e.notification.close();
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(function (list) {
    for (var i = 0; i < list.length; i++) if (list[i].url.indexOf(self.registration.scope) === 0 && list[i].focus) { if (go) list[i].postMessage({ go: go }); return list[i].focus(); }
    return self.clients.openWindow('./' + go);
  }));
});
