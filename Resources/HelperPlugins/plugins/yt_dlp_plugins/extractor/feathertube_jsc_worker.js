// A long-lived challenge solver for the warm resolver (feathertube_serve.py). It runs under yt-dlp's own
// Deno sandbox flags with no permissions: it reads one JSON request per line on stdin and writes one JSON
// line per answer. `prefix` (yt-dlp's solver library and core, constant per helper version) is loaded once
// as a module; each request then only calls `jsc` with that request's player and challenges.
const encoder = new TextEncoder();
const decoder = new TextDecoder();
let loaded = null;

async function writeAll(bytes) {
  let offset = 0;
  while (offset < bytes.length) offset += await Deno.stdout.write(bytes.subarray(offset));
}

function base64(text) {
  const bytes = encoder.encode(text);
  let binary = '';
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}

async function handle(line) {
  let request;
  try {
    request = JSON.parse(line);
    if (typeof request.prefix === 'string' && request.prefix !== loaded) {
      globalThis.__featherTubeJSC = undefined;
      await import('data:text/javascript;base64,' + base64(request.prefix + '\n;globalThis.__featherTubeJSC = typeof jsc === "function" ? jsc : jsc.default;\n'));
      loaded = request.prefix;
    }
    if (typeof globalThis.__featherTubeJSC !== 'function') throw new Error('solver not loaded');
    return JSON.stringify({ ok: true, output: globalThis.__featherTubeJSC(request.data) });
  } catch (error) {
    return JSON.stringify({ ok: false, error: `${error}` });
  }
}

let pending = '';
for await (const chunk of Deno.stdin.readable) {
  pending += decoder.decode(chunk, { stream: true });
  let newline;
  while ((newline = pending.indexOf('\n')) >= 0) {
    const line = pending.slice(0, newline);
    pending = pending.slice(newline + 1);
    if (line.trim()) await writeAll(encoder.encode(await handle(line) + '\n'));
  }
}
