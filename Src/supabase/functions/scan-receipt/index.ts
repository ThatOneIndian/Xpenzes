// Runs OCR on a receipt image server-side so the OCR.space API key never ships in the app.
// Deploy:  supabase functions deploy scan-receipt
// Secret:  supabase secrets set OCR_SPACE_API_KEY=your_key
// Supabase verifies the caller's JWT by default, so only signed-in users can call this.

const OCR_URL = 'https://api.ocr.space/parse/image';
const MAX_BASE64_LENGTH = 7_000_000; // ~5 MB image

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });

const runOcr = async (apiKey: string, dataUri: string, engine: '1' | '2'): Promise<string> => {
  const form = new FormData();
  form.append('apikey', apiKey);
  form.append('base64Image', dataUri);
  form.append('language', 'eng');
  form.append('isTable', 'true');
  form.append('scale', 'true');
  form.append('OCREngine', engine);

  const response = await fetch(OCR_URL, { method: 'POST', body: form });
  if (!response.ok) throw new Error(`OCR service returned status ${response.status}`);

  const result = await response.json();
  if (result?.IsErroredOnProcessing) {
    const msg = Array.isArray(result.ErrorMessage)
      ? result.ErrorMessage.join(', ')
      : String(result.ErrorMessage || 'OCR processing error');
    throw new Error(msg);
  }
  return (result?.ParsedResults?.[0]?.ParsedText || '').trim();
};

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);

  const apiKey = Deno.env.get('OCR_SPACE_API_KEY');
  if (!apiKey) return json({ error: 'OCR is not configured on the server' }, 500);

  let base64Image: string | undefined;
  try {
    ({ base64Image } = await req.json());
  } catch {
    return json({ error: 'Invalid JSON body' }, 400);
  }
  if (typeof base64Image !== 'string' || base64Image.length === 0) {
    return json({ error: 'base64Image is required' }, 400);
  }
  if (base64Image.length > MAX_BASE64_LENGTH) {
    return json({ error: 'Image is too large' }, 413);
  }

  const clean = base64Image.replace(/^data:image\/\w+;base64,/, '');
  const dataUri = `data:image/jpeg;base64,${clean}`;

  try {
    let text: string;
    try {
      // Engine 2 handles receipts and numbers better; fall back to engine 1
      text = await runOcr(apiKey, dataUri, '2');
    } catch {
      text = await runOcr(apiKey, dataUri, '1');
    }
    return json({ text });
  } catch (err) {
    return json({ error: err instanceof Error ? err.message : 'OCR failed' }, 502);
  }
});
