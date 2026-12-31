const CACHE='footballino-shell-v1';
self.addEventListener('install',event=>{self.skipWaiting()});
self.addEventListener('activate',event=>{event.waitUntil(self.clients.claim())});
self.addEventListener('push',event=>{
 let data={title:'Footballino',body:'پیام جدیدی دریافت کردی.',url:'./dashboard-v18-loader-fix.html'};
 try{if(event.data)data={...data,...event.data.json()}}catch(_){if(event.data)data.body=event.data.text()}
 event.waitUntil(self.registration.showNotification(data.title||'Footballino',{
  body:data.body||'پیام جدیدی دریافت کردی.',
  icon:'./icon-192.png',
  badge:'./icon-192.png',
  tag:data.tag||'footballino-push',
  data:{url:data.url||'./dashboard-v18-loader-fix.html',conversationId:data.conversationId||null},
  vibrate:[120,60,120],
  dir:'rtl',
  lang:'fa'
 }));
});
self.addEventListener('notificationclick',event=>{
 event.notification.close();
 const data=event.notification.data||{};
 event.waitUntil((async()=>{
  const all=await clients.matchAll({type:'window',includeUncontrolled:true});
  for(const client of all){if('focus' in client){await client.focus();if(data.conversationId)client.postMessage({type:'FOOTBALLINO_OPEN_CONVERSATION',conversationId:data.conversationId});return}}
  await clients.openWindow(data.url||'./dashboard-v18-loader-fix.html');
 })());
});