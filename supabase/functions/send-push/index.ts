// EZ POS - Edge Function: sends push notifications through Firebase Cloud Messaging.
// Deploy: supabase functions deploy send-push --no-verify-jwt
// Secrets:  supabase secrets set FCM_SERVICE_ACCOUNT='<the service account JSON>' PUSH_WEBHOOK_SECRET='<a long random string>'
// Trigger:  (1) a Supabase Database Webhook on INSERT into public.notifications, calling this function with the header
//               x-push-secret: <PUSH_WEBHOOK_SECRET>; and (2) optionally a schedule that calls it every few minutes with
//               { "sweep": true } to catch anything the webhook missed. A device that already got a notification is never sent it twice.
// Who gets a push is decided in the database (function push_targets): the event must have push switched on in
// Settings > Alerts, the audience and branch limits apply, and a token FCM reports as invalid is removed.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

const b64url = (data: ArrayBuffer | string) => {
  const bytes = typeof data === 'string' ? new TextEncoder().encode(data) : new Uint8Array(data);
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};

async function accessToken(sa: { client_email: string; private_key: string; token_uri?: string }): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claim = b64url(JSON.stringify({
    iss: sa.client_email,
    scope: 'https://www.googleapis.com/auth/firebase.messaging',
    aud: sa.token_uri ?? 'https://oauth2.googleapis.com/token',
    iat: now,
    exp: now + 3600,
  }));
  const pem = sa.private_key.replace(/-----[A-Z ]+-----/g, '').replace(/\s+/g, '');
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(`${header}.${claim}`));
  const res = await fetch(sa.token_uri ?? 'https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: `${header}.${claim}.${b64url(sig)}` }),
  });
  if (!res.ok) throw new Error('Could not get a Firebase access token');
  return (await res.json()).access_token;
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  if ((req.headers.get('x-push-secret') ?? '') !== (Deno.env.get('PUSH_WEBHOOK_SECRET') ?? '\u0000')) return json({ error: 'Not allowed' }, 401);
  const saRaw = Deno.env.get('FCM_SERVICE_ACCOUNT');
  if (!saRaw) return json({ error: 'FCM_SERVICE_ACCOUNT is not set' }, 500);
  const sa = JSON.parse(saRaw);
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);

  const payload = await req.json().catch(() => ({}));
  let ids: string[] = [];
  if (payload?.record?.id) ids = [payload.record.id];
  else if (payload?.sweep) {
    const { data } = await admin.rpc('push_pending', { p_limit: 50 });
    ids = (data ?? []).map((r: { notification_id: string }) => r.notification_id);
  }
  if (ids.length === 0) return json({ sent: 0 });

  const token = await accessToken(sa);
  let sent = 0, failed = 0;
  for (const id of ids) {
    const { data: targets } = await admin.rpc('push_targets', { p_notification: id });
    for (const t of targets ?? []) {
      const res = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          message: {
            token: t.token,
            notification: { title: t.title, body: t.body ?? '' },
            data: { notification_id: id, event_type: t.event_type ?? '', entity_type: t.entity_type ?? '', entity_id: t.entity_id ?? '' },
            android: { priority: t.severity === 'critical' ? 'HIGH' : 'NORMAL' },
          },
        }),
      });
      if (res.ok) {
        sent++;
        await admin.rpc('push_record', { p_notification: id, p_token_id: t.token_id, p_status: 'sent', p_error: null });
      } else {
        failed++;
        const err = await res.text();
        const gone = res.status === 404 || err.includes('UNREGISTERED') || err.includes('INVALID_ARGUMENT');
        await admin.rpc('push_record', { p_notification: id, p_token_id: t.token_id, p_status: gone ? 'invalid_token' : 'failed', p_error: err.slice(0, 250) });
      }
    }
  }
  return json({ sent, failed });
});
