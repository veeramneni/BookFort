import { getServiceAccount, getVertexAccessToken } from './google_auth.ts';

export const ART_STYLES: Record<string, string> = {
  watercolor:
    "classic children's picture-book watercolor illustration, soft translucent washes, gentle pencil outlines, warm natural light, paper texture, cozy and whimsical",
  crayon:
    'hand-drawn crayon and colored-pencil illustration on white paper, visible waxy strokes, bright cheerful colors, charming slightly imperfect lines',
  comic:
    'bold kid-friendly comic book illustration, clean confident ink outlines, flat vibrant colors with simple cel shading, dynamic and energetic',
  papercut:
    'layered paper cut-out collage illustration, textured craft paper, soft drop shadows between layers, handmade feel, rich colors',
  clay:
    'soft 3D claymation style, characters and sets sculpted from smooth modeling clay, rounded friendly shapes, studio lighting',
  inkwash:
    'classic pen-and-ink illustration with light watercolor wash, expressive linework, timeless storybook feel',
};

export const SAFETY_RULES =
  'Audience: children ages 5-13. Friendly, gentle, age-appropriate: no gore, no weapons used to hurt, no real people, no corporate logos or trademarks, no text or letters.';

export const TEXT_SAFETY_RULES =
  'Audience: children ages 5-13. Friendly, gentle, age-appropriate: no gore, no graphic violence, no weapons used to hurt real people, no hate, no bullying, no self-harm, no sexual content, and no personal contact info.';

function endpointUrl(model: string): string {
  const sa = getServiceAccount();
  const project = Deno.env.get('GCP_PROJECT') ?? sa?.project_id ?? '';
  const location = Deno.env.get('VERTEX_LOCATION') ?? 'global';
  const host = location === 'global'
    ? 'aiplatform.googleapis.com'
    : `${location}-aiplatform.googleapis.com`;
  return `https://${host}/v1/projects/${project}/locations/${location}/publishers/google/models/${model}:generateContent`;
}

export async function vertexGenerateJson<T>(opts: {
  system: string;
  prompt: string;
  schema: Record<string, unknown>;
  temperature?: number;
  thinkingLevel?: 'MINIMAL' | 'LOW' | 'MEDIUM' | 'HIGH';
}): Promise<T> {
  const model = Deno.env.get('VERTEX_TEXT_MODEL') ?? 'gemini-3.8-flash';
  const token = await getVertexAccessToken();
  let lastError = 'Vertex text request failed';
  for (let attempt = 0; attempt < 3; attempt++) {
    const res = await fetch(endpointUrl(model), {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: opts.system }] },
        contents: [{ role: 'user', parts: [{ text: opts.prompt }] }],
        generationConfig: {
          temperature: opts.temperature ?? 0.5,
          responseMimeType: 'application/json',
          responseSchema: opts.schema,
          thinkingConfig: { thinkingLevel: opts.thinkingLevel ?? 'LOW' },
        },
      }),
    });
    if (res.ok) {
      const json = await res.json();
      const parts = (json?.candidates?.[0]?.content?.parts ?? []) as Array<{
        text?: string;
        thought?: boolean;
      }>;
      const text = parts
        .filter((p) => !p.thought)
        .map((p) => p.text ?? '')
        .join('')
        .trim();
      if (!text) {
        lastError = `Vertex text returned empty content: ${JSON.stringify(json?.candidates?.[0]?.finishReason ?? 'unknown')}`;
        if (attempt < 2) {
          await new Promise((r) => setTimeout(r, 400 * (attempt + 1)));
          continue;
        }
        throw new Error(lastError);
      }
      // Strip markdown code fences if a model occasionally wraps JSON in ```json ... ```
      const cleaned = text.startsWith('```')
        ? text.replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/, '').trim()
        : text;
      return JSON.parse(cleaned) as T;
    }
    const errText = await res.text();
    lastError = `Vertex text error ${res.status}: ${errText}`;
    if ((res.status === 429 || res.status >= 500) && attempt < 2) {
      await new Promise((r) => setTimeout(r, 500 * (attempt + 1)));
      continue;
    }
    throw new Error(lastError);
  }
  throw new Error(lastError);
}

export async function vertexGenerateImage(opts: {
  prompt: string;
  references?: Array<{ mimeType: string; data: string }>;
}): Promise<{ bytes: Uint8Array; mimeType: string }> {
  const model = Deno.env.get('VERTEX_IMAGE_MODEL') ?? 'gemini-nano-banana-3';
  const token = await getVertexAccessToken();
  const payload = JSON.stringify({
    contents: [
      {
        role: 'user',
        parts: [
          ...(opts.references ?? []).map((r) => ({
            inlineData: { mimeType: r.mimeType, data: r.data },
          })),
          { text: opts.prompt },
        ],
      },
    ],
    generationConfig: {
      responseModalities: ['IMAGE'],
      imageConfig: { aspectRatio: '1:1' },
      thinkingConfig: { thinkingLevel: 'MINIMAL' },
    },
  });

  let lastError = 'Vertex image request failed';
  for (let attempt = 0; attempt < 3; attempt++) {
    const res = await fetch(endpointUrl(model), {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: payload,
    });
    if (res.ok) {
      const json = await res.json();
      const parts = (json?.candidates?.[0]?.content?.parts ?? []) as Array<{
        inlineData?: { data: string; mimeType?: string };
        thought?: boolean;
      }>;
      for (const p of parts) {
        if (!p.thought && p.inlineData?.data) {
          const bin = atob(p.inlineData.data);
          const bytes = new Uint8Array(bin.length);
          for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
          return {
            bytes,
            mimeType: p.inlineData.mimeType ?? 'image/png',
          };
        }
      }
      lastError = 'Vertex returned no image';
      if (attempt < 2) {
        await new Promise((r) => setTimeout(r, 1500 * (attempt + 1)));
        continue;
      }
      throw new Error(lastError);
    }
    const errText = await res.text();
    lastError = `Vertex image error ${res.status}: ${errText}`;
    if ((res.status === 429 || res.status >= 500) && attempt < 2) {
      await new Promise((r) => setTimeout(r, 2000 * (attempt + 1)));
      continue;
    }
    throw new Error(lastError);
  }
  throw new Error(lastError);
}

function pcm16ToWav(pcmBytes: Uint8Array, sampleRate = 24000): Uint8Array {
  const header = new ArrayBuffer(44);
  const view = new DataView(header);
  const writeStr = (offset: number, str: string) => {
    for (let i = 0; i < str.length; i++) {
      view.setUint8(offset + i, str.charCodeAt(i));
    }
  };
  writeStr(0, 'RIFF');
  view.setUint32(4, 36 + pcmBytes.byteLength, true);
  writeStr(8, 'WAVE');
  writeStr(12, 'fmt ');
  view.setUint32(16, 16, true); // PCM chunk size
  view.setUint16(20, 1, true); // PCM format = 1
  view.setUint16(22, 1, true); // Mono = 1 channel
  view.setUint32(24, sampleRate, true);
  view.setUint32(28, sampleRate * 2, true); // byte rate
  view.setUint16(32, 2, true); // block align
  view.setUint16(34, 16, true); // bits per sample
  writeStr(36, 'data');
  view.setUint32(40, pcmBytes.byteLength, true);

  const wav = new Uint8Array(44 + pcmBytes.byteLength);
  wav.set(new Uint8Array(header), 0);
  wav.set(pcmBytes, 44);
  return wav;
}

export function getVertexTtsModel(): string {
  return Deno.env.get('VERTEX_TTS_MODEL') ?? 'gemini-3.8-flash-tts';
}

export async function vertexGenerateSpeech(opts: {
  text: string;
  voiceName?: string;
}): Promise<{ wavBytes: Uint8Array; base64Wav: string }> {
  const model = getVertexTtsModel();
  const token = await getVertexAccessToken();
  const res = await fetch(endpointUrl(model), {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      contents: [
        {
          role: 'user',
          parts: [
            {
              text: `Read this children's picture-book page in a warm, expressive, cozy storyteller voice: ${opts.text}`,
            },
          ],
        },
      ],
      generationConfig: {
        responseModalities: ['AUDIO'],
        speechConfig: {
          voiceConfig: {
            prebuiltVoiceConfig: {
              voiceName: opts.voiceName ?? 'Puck',
            },
          },
        },
      },
    }),
  });
  if (!res.ok) {
    throw new Error(`Vertex TTS error ${res.status}: ${await res.text()}`);
  }
  const json = await res.json();
  const inline = json?.candidates?.[0]?.content?.parts?.[0]?.inlineData as
    | { data?: string; mimeType?: string }
    | undefined;
  if (!inline?.data) {
    throw new Error('Vertex TTS returned no audio data');
  }
  const bin = atob(inline.data);
  const rawBytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) rawBytes[i] = bin.charCodeAt(i);

  const mime = (inline.mimeType ?? '').toLowerCase();
  const wavBytes = mime.includes('wav') ? rawBytes : pcm16ToWav(rawBytes, 24000);
  let wavBin = '';
  for (const b of wavBytes) wavBin += String.fromCharCode(b);
  return { wavBytes, base64Wav: btoa(wavBin) };
}

