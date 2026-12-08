// ============================================================================
//  SAMENI VPN — Cloudflare Worker (VLESS روی WebSocket)
//  کد کاملاً شفاف و کوتاه است؛ هیچ آدرس یا کد خارجی داخلش نیست.
//
//  ۱) خط UUID را با UUID مخصوص خودتان عوض کنید (uuidgenerator.net)
//  ۲) Deploy بزنید
//  ۳) لینک اتصال را طبق راهنما بسازید
// ============================================================================
import { connect } from 'cloudflare:sockets';

const UUID = 'PUT-YOUR-OWN-UUID-HERE';
// اختیاری: برای سایت‌هایی که خودشان پشت Cloudflare هستند (مثلاً "ip.example.com" یا "1.2.3.4:443")
const PROXY_IP = '';

// ───────────── توابع کمکی ─────────────
function toUuid(b) {
  const h = [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

function parseVless(buf, uuid) {
  if (buf.byteLength < 24) return { error: 'short' };
  const version = buf[0];
  if (toUuid(buf.subarray(1, 17)) !== uuid) return { error: 'uuid' };
  let p = 18 + buf[17];
  const cmd = buf[p++];
  if (cmd !== 1 && cmd !== 2) return { error: 'cmd' };
  const port = (buf[p] << 8) | buf[p + 1];
  p += 2;
  const atype = buf[p++];
  let address;
  if (atype === 1) {
    address = buf.subarray(p, p + 4).join('.');
    p += 4;
  } else if (atype === 2) {
    const len = buf[p++];
    address = new TextDecoder().decode(buf.subarray(p, p + len));
    p += len;
  } else if (atype === 3) {
    const g = [];
    for (let i = 0; i < 8; i++) g.push(((buf[p + i * 2] << 8) | buf[p + i * 2 + 1]).toString(16));
    address = g.join(':');
    p += 16;
  } else {
    return { error: 'atype' };
  }
  if (p > buf.byteLength) return { error: 'short' };
  return { version, isUDP: cmd === 2, port, address, dataStart: p };
}

function concat(a, b) {
  const o = new Uint8Array(a.byteLength + b.byteLength);
  o.set(a, 0);
  o.set(b, a.byteLength);
  return o;
}

function decodeEarly(h) {
  if (!h) return null;
  try {
    const s = atob(h.replace(/-/g, '+').replace(/_/g, '/'));
    return Uint8Array.from(s, (c) => c.charCodeAt(0));
  } catch (_) {
    return null;
  }
}

// ───────────── اتصال WebSocket ─────────────
function handleWS(request, uuid, proxyIP) {
  const [client, server] = Object.values(new WebSocketPair());
  server.accept();

  const st = { writer: null, socket: null, udp: false, udpBuf: new Uint8Array(0), res: null, resSent: false };
  let chain = Promise.resolve();

  const closeAll = () => {
    try { st.socket && st.socket.close(); } catch (_) {}
    try { server.close(); } catch (_) {}
  };

  const sendToClient = (chunk) => {
    if (server.readyState !== 1) return;
    if (!st.resSent) {
      st.resSent = true;
      server.send(concat(st.res, chunk));
    } else {
      server.send(chunk);
    }
  };

  const pipeRemote = async (sock) => {
    let got = false;
    try {
      await sock.readable.pipeTo(
        new WritableStream({
          write(chunk) {
            got = true;
            sendToClient(chunk);
          },
        })
      );
    } catch (_) {}
    return got;
  };

  const dial = async (host, port) => {
    const s = connect({ hostname: host, port });
    await s.opened;
    return s;
  };

  const startTcp = async (h, payload) => {
    let sock = null;
    try { sock = await dial(h.address, h.port); } catch (_) {}
    let usedProxy = false;
    const useProxy = async () => {
      if (!proxyIP || usedProxy) return null;
      usedProxy = true;
      const [ph, pp] = proxyIP.split(':');
      try { return await dial(ph, pp ? Number(pp) : h.port); } catch (_) { return null; }
    };
    if (!sock) sock = await useProxy();
    if (!sock) return closeAll();

    const attach = async (s) => {
      st.socket = s;
      st.writer = s.writable.getWriter();
      if (payload.byteLength) await st.writer.write(payload);
    };
    await attach(sock);

    // خواندن پاسخ در پس‌زمینه تا پکیج‌های بعدی کلاینت متوقف نشوند
    (async () => {
      let got = await pipeRemote(sock);
      if (!got && !usedProxy) {
        const s2 = await useProxy();
        if (s2) {
          await attach(s2);
          got = await pipeRemote(s2);
        }
      }
      closeAll();
    })().catch(closeAll);
  };

  // فقط DNS روی UDP پشتیبانی می‌شود (از طریق DoH کلادفلر)
  const handleUdp = async (data) => {
    st.udpBuf = concat(st.udpBuf, data);
    while (st.udpBuf.byteLength >= 2) {
      const len = (st.udpBuf[0] << 8) | st.udpBuf[1];
      if (st.udpBuf.byteLength < 2 + len) break;
      const pkt = st.udpBuf.slice(2, 2 + len);
      st.udpBuf = st.udpBuf.slice(2 + len);
      try {
        const r = await fetch('https://cloudflare-dns.com/dns-query', {
          method: 'POST',
          headers: { 'content-type': 'application/dns-message' },
          body: pkt,
        });
        const ans = new Uint8Array(await r.arrayBuffer());
        const out = new Uint8Array(2 + ans.byteLength);
        out[0] = (ans.byteLength >> 8) & 0xff;
        out[1] = ans.byteLength & 0xff;
        out.set(ans, 2);
        sendToClient(out);
      } catch (_) {}
    }
  };

  const onChunk = async (chunk) => {
    if (st.udp) return handleUdp(chunk);
    if (st.writer) return st.writer.write(chunk);
    if (st.res) return; // اتصال در حال برقراری است
    const h = parseVless(chunk, uuid);
    if (h.error) return closeAll();
    st.res = new Uint8Array([h.version, 0]);
    const payload = chunk.subarray(h.dataStart);
    if (h.isUDP) {
      if (h.port !== 53) return closeAll();
      st.udp = true;
      return handleUdp(payload);
    }
    return startTcp(h, payload);
  };

  const enqueue = (chunk) => {
    chain = chain.then(() => onChunk(chunk)).catch(closeAll);
  };

  const early = decodeEarly(request.headers.get('sec-websocket-protocol'));
  if (early && early.byteLength) enqueue(early);

  server.addEventListener('message', (e) => {
    if (e.data instanceof ArrayBuffer) enqueue(new Uint8Array(e.data));
  });
  server.addEventListener('close', closeAll);
  server.addEventListener('error', closeAll);

  return new Response(null, { status: 101, webSocket: client });
}

export default {
  async fetch(request, env) {
    const uuid = String((env && env.UUID) || UUID).toLowerCase();
    const proxyIP = String((env && env.PROXY_IP) || PROXY_IP);
    if (request.headers.get('Upgrade') !== 'websocket') {
      return new Response('<h1>It works</h1>', { headers: { 'content-type': 'text/html; charset=utf-8' } });
    }
    return handleWS(request, uuid, proxyIP);
  },
};
