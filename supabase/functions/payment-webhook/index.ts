// EZ POS - Edge Function: a payment gateway reports that a customer paid a payment link.
// Deploy: supabase functions deploy payment-webhook --no-verify-jwt
//
// Request: POST with a JSON body and a header  x-signature: <hex HMAC-SHA256 of the raw body, keyed with the business signing key>
//   { "reference": "<payment link token>", "provider": "bkash", "provider_ref": "<gateway transaction id>", "amount": 2000 }
// The signing key is created in Settings > Online payments. The link token travels as the gateway's merchant reference.
// Unknown link and bad signature get the same answer, so nothing is revealed about which links exist.
// The payment is recorded by the database function settle_payment_link_system, which books it once however often it is called.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

const enc = new TextEncoder();
const hex = (buf: ArrayBuffer) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('');

async function sha256Hex(text: string): Promise<string> {
  return hex(await crypto.subtle.digest('SHA-256', enc.encode(text)));
}

async function hmacHex(key: string, message: string): Promise<string> {
  const k = await crypto.subtle.importKey('raw', enc.encode(key), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return hex(await crypto.subtle.sign('HMAC', k, enc.encode(message)));
}

function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  const raw = await req.text();
  let body: { reference?: string; provider?: string; provider_ref?: string; amount?: number };
  try {
    body = JSON.parse(raw);
  } catch {
    return json({ error: 'Invalid request' }, 400);
  }
  const reference = String(body.reference ?? '');
  const signature = (req.headers.get('x-signature') ?? '').toLowerCase();
  if (!reference || !signature) return json({ error: 'Invalid request' }, 401);

  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const hash = await sha256Hex(reference);
  const { data: link } = await admin.from('payment_links').select('business_id').eq('token_hash', hash).maybeSingle();
  const { data: secret } = link
    ? await admin.from('integration_secrets').select('secret').eq('business_id', link.business_id).eq('kind', 'payment').maybeSingle()
    : { data: null };
  const expected = secret ? await hmacHex(secret.secret, raw) : '';
  if (!link || !secret || !safeEqual(expected, signature)) return json({ error: 'Invalid request' }, 401);

  const amount = Number(body.amount);
  if (!Number.isFinite(amount) || amount <= 0) return json({ error: 'Invalid amount' }, 400);

  const { data, error } = await admin.rpc('settle_payment_link_system', {
    p_token: reference,
    p_provider: String(body.provider ?? 'gateway').slice(0, 40),
    p_provider_ref: String(body.provider_ref ?? '').slice(0, 80),
    p_amount: amount,
  });
  if (error) return json({ error: 'Could not record the payment' }, 500);
  // ok:false with reason amount_mismatch / no_account means the payment waits for a person to confirm it
  return json(data);
});
