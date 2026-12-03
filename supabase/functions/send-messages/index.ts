// EZ POS - send-messages (Phase 3). Delivers the customer messages waiting in message_outbox (SMS, WhatsApp, email).
//
// NOT TESTED against any provider. It was written without access to provider accounts. Test each channel with one
// message to your own phone before relying on it.
//
// Call it from the app ("Send now") with the user's session, or on a schedule with the service role key.
// A signed-in user only sends messages of their own business. The service role sends everything that is due.
//
// Secrets (supabase secrets set NAME=value). Only set the ones for channels you use.
//   SMS_URL_TEMPLATE   Gateway URL with {to} {message} {sender} {key} placeholders, called with GET,
//                      for example: https://gateway.example/api/send?api_key={key}&to={to}&from={sender}&text={message}
//   SMS_API_KEY        Value for {key}
//   WHATSAPP_TOKEN     Meta WhatsApp Cloud API access token
//   WHATSAPP_PHONE_ID  Phone number id of the WhatsApp business number
//   RESEND_API_KEY     Resend API key for email
//   EMAIL_FROM         Sender address for email, for example "Shop <orders@yourshop.com>"
//
// WhatsApp note: free text messages only reach customers who wrote to you in the last 24 hours. Messages to other
// customers need a template approved by Meta; this function sends plain text and will report such messages as failed.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

type Msg = {
  id: string; business_id: string; channel: "sms" | "whatsapp" | "email";
  recipient: string; subject: string | null; body: string;
};

async function sendSms(m: Msg, sender: string): Promise<string> {
  const tpl = Deno.env.get("SMS_URL_TEMPLATE");
  if (!tpl) throw new Error("SMS gateway is not configured (SMS_URL_TEMPLATE).");
  const url = tpl
    .replace("{to}", encodeURIComponent(m.recipient))
    .replace("{message}", encodeURIComponent(m.body))
    .replace("{sender}", encodeURIComponent(sender))
    .replace("{key}", encodeURIComponent(Deno.env.get("SMS_API_KEY") ?? ""));
  const res = await fetch(url);
  const text = await res.text();
  if (!res.ok) throw new Error(`SMS gateway answered ${res.status}: ${text.slice(0, 200)}`);
  return text.slice(0, 100);
}

async function sendWhatsapp(m: Msg): Promise<string> {
  const token = Deno.env.get("WHATSAPP_TOKEN");
  const phone = Deno.env.get("WHATSAPP_PHONE_ID");
  if (!token || !phone) throw new Error("WhatsApp is not configured (WHATSAPP_TOKEN, WHATSAPP_PHONE_ID).");
  const res = await fetch(`https://graph.facebook.com/v20.0/${phone}/messages`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({ messaging_product: "whatsapp", to: m.recipient, type: "text", text: { body: m.body } }),
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(`WhatsApp answered ${res.status}: ${JSON.stringify(json).slice(0, 200)}`);
  return json?.messages?.[0]?.id ?? "";
}

async function sendEmail(m: Msg): Promise<string> {
  const key = Deno.env.get("RESEND_API_KEY");
  const from = Deno.env.get("EMAIL_FROM");
  if (!key || !from) throw new Error("Email is not configured (RESEND_API_KEY, EMAIL_FROM).");
  const res = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({ from, to: [m.recipient], subject: m.subject ?? "Message", text: m.body }),
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(`Email provider answered ${res.status}: ${JSON.stringify(json).slice(0, 200)}`);
  return json?.id ?? "";
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const url = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const admin = createClient(url, serviceKey);

  const bearer = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
  let business: string | null = null;
  if (bearer !== serviceKey) {
    const { data: u, error } = await admin.auth.getUser(bearer);
    if (error || !u.user) return new Response(JSON.stringify({ error: "Not signed in." }), { status: 401, headers: cors });
    const { data: member } = await admin.from("business_members").select("business_id, role").eq("user_id", u.user.id).eq("is_active", true).maybeSingle();
    if (!member) return new Response(JSON.stringify({ error: "No business." }), { status: 403, headers: cors });
    business = member.business_id;
  }

  const { data: batch, error: claimError } = await admin.rpc("claim_outbox", { p_business: business, p_limit: 50 });
  if (claimError) return new Response(JSON.stringify({ error: claimError.message }), { status: 500, headers: cors });

  const senders = new Map<string, string>();
  let sent = 0, failed = 0;
  for (const m of (batch ?? []) as Msg[]) {
    try {
      if (!senders.has(m.business_id)) {
        const { data: s } = await admin.from("messaging_settings").select("sender_name").eq("business_id", m.business_id).maybeSingle();
        senders.set(m.business_id, s?.sender_name ?? "");
      }
      const ref = m.channel === "sms" ? await sendSms(m, senders.get(m.business_id) ?? "")
        : m.channel === "whatsapp" ? await sendWhatsapp(m) : await sendEmail(m);
      await admin.rpc("complete_outbox", { p_id: m.id, p_status: "sent", p_ref: ref, p_error: null });
      sent++;
    } catch (e) {
      await admin.rpc("complete_outbox", { p_id: m.id, p_status: "failed", p_ref: null, p_error: String(e.message ?? e) });
      failed++;
    }
  }
  return new Response(JSON.stringify({ claimed: (batch ?? []).length, sent, failed }), { headers: { ...cors, "Content-Type": "application/json" } });
});
