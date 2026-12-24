const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { BASE_DIR, ensureDirs, writeAtomicText } = require('./storage');

const TOTP_VAULT_FILE = path.join(BASE_DIR, 'totp.local.json');
const BASE32_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

function decodeBase32(input) {
  if (!input) return null;
  let s = String(input).trim();
  const uriMatch = s.match(/[?&]secret=([A-Z2-7=%]+)/i);
  if (uriMatch) s = decodeURIComponent(uriMatch[1]);
  const clean = s.replace(/[\s\-=]/g, '').toUpperCase();
  if (!clean || !/^[A-Z2-7]+$/.test(clean)) return null;
  const out = [];
  let buffer = 0;
  let bitsLeft = 0;
  for (const ch of clean) {
    const val = BASE32_ALPHABET.indexOf(ch);
    if (val < 0) return null;
    buffer = (buffer << 5) | val;
    bitsLeft += 5;
    if (bitsLeft >= 8) {
      bitsLeft -= 8;
      out.push((buffer >> bitsLeft) & 0xff);
    }
  }
  return out.length ? Buffer.from(out) : null;
}

function generateTotp(secret, { digits = 6, period = 30, unixTime = null } = {}) {
  const key = decodeBase32(secret);
  if (!key) return null;
  const now = unixTime !== null ? Number(unixTime) : Math.floor(Date.now() / 1000);
  const counter = Math.floor(now / period);
  const remaining = period - (now % period);
  const buf = Buffer.alloc(8);
  buf.writeBigUInt64BE(BigInt(counter), 0);
  const hmac = crypto.createHmac('sha1', key).update(buf).digest();
  const offset = hmac[hmac.length - 1] & 0x0f;
  const binary =
    ((hmac[offset] & 0x7f) << 24) |
    ((hmac[offset + 1] & 0xff) << 16) |
    ((hmac[offset + 2] & 0xff) << 8) |
    (hmac[offset + 3] & 0xff);
  const code = String(binary % (10 ** digits)).padStart(digits, '0');
  const display = digits === 6 ? `${code.slice(0, 3)} ${code.slice(3)}` : code;
  return { code, display, remaining, period };
}

function getTotpEntries() {
  ensureDirs();
  if (!fs.existsSync(TOTP_VAULT_FILE)) return [];
  try {
    const list = JSON.parse(fs.readFileSync(TOTP_VAULT_FILE, 'utf8'));
    if (!Array.isArray(list)) return [];
    return list
      .filter((x) => x && x.name && x.secret)
      .sort((a, b) => a.name.localeCompare(b.name));
  } catch {
    return [];
  }
}

function saveTotpEntry(name, secret) {
  const cleanName = String(name || '').replace(/[\x00-\x1f]/g, '').trim();
  if (!cleanName) throw new Error('Tên tài khoản không hợp lệ.');
  if (!decodeBase32(secret)) throw new Error('Secret Key Base32 không hợp lệ.');
  const list = getTotpEntries().filter((x) => x.name.toLowerCase() !== cleanName.toLowerCase());
  list.push({ name: cleanName, secret: String(secret).trim() });
  writeAtomicText(TOTP_VAULT_FILE, JSON.stringify(list), 0o600);
  return list;
}

function removeTotpEntry(name) {
  const list = getTotpEntries().filter((x) => x.name.toLowerCase() !== String(name || '').toLowerCase());
  writeAtomicText(TOTP_VAULT_FILE, JSON.stringify(list), 0o600);
  return list;
}

module.exports = {
  decodeBase32,
  generateTotp,
  getTotpEntries,
  saveTotpEntry,
  removeTotpEntry
};
