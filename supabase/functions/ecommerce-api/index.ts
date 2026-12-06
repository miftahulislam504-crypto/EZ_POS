// EZ POS - Edge Function: the API an online shop uses.
// Deploy: supabase functions deploy ecommerce-api --no-verify-jwt
// Key: create a sales channel in Settings > Sales channels and send its key in the  x-api-key  header.
//
//   GET  /ecommerce-api/catalog?limit=500&offset=0   products with live available stock at the channel's branch
//   POST /ecommerce-api/orders                       one order; it becomes an ordinary sale
//        { "external_id": "WC-1001",
//          "customer": { "name": "...", "phone": "...", "email": "...", "address": "..." },
//          "items": [ { "sku": "ABC-1", "quantity": 2, "unit_price": 1500 } ],     // sku, barcode or product_id
//          "paid": true, "payment_reference": "BK123", "note": "..." }
// The same external_id sent twice returns the first result and makes no second sale.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  const key = req.headers.get('x-api-key') ?? '';
  if (!key) return json({ error: 'Missing x-api-key header.' }, 401);
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const url = new URL(req.url);
  const route = url.pathname.replace(/^.*\/ecommerce-api/, '') || '/';

  if (req.method === 'GET' && route === '/catalog') {
    const limit = Math.min(Math.max(parseInt(url.searchParams.get('limit') ?? '500', 10) || 500, 1), 1000);
    const offset = Math.max(parseInt(url.searchParams.get('offset') ?? '0', 10) || 0, 0);
    const { data, error } = await admin.rpc('channel_catalog', { p_key: key, p_limit: limit, p_offset: offset });
    if (error) return json({ error: error.message.includes('Invalid API key') ? 'Invalid API key.' : 'Could not read the catalogue.' }, error.message.includes('Invalid API key') ? 401 : 500);
    return json({ products: data, limit, offset });
  }

  if (req.method === 'POST' && route === '/orders') {
    let order: unknown;
    try {
      order = await req.json();
    } catch {
      return json({ error: 'Send a JSON body.' }, 400);
    }
    const { data, error } = await admin.rpc('channel_import_order', { p_key: key, p: order });
    if (error) {
      const bad = error.message.includes('Invalid API key');
      return json({ error: bad ? 'Invalid API key.' : error.message.includes('external_id') ? 'external_id is required.' : 'Could not read the order.' }, bad ? 401 : 400);
    }
    // ok:false carries the reason (unknown product, not enough stock, ...); the order is kept as failed in EZ POS
    return json(data, data?.ok === false ? 422 : 200);
  }

  return json({ error: 'Not found.' }, 404);
});
