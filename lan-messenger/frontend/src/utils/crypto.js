const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

function toBase64(bytes) {
  let binary = '';
  const len = bytes.byteLength;
  for (let i = 0; i < len; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary);
}

function fromBase64(base64) {
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

export function isCryptoAvailable() {
  return typeof window !== 'undefined' && Boolean(window.crypto && window.crypto.subtle);
}

async function deriveAesKey(passphrase, saltBytes) {
  const keyMaterial = await window.crypto.subtle.importKey(
    'raw',
    textEncoder.encode(passphrase),
    'PBKDF2',
    false,
    ['deriveKey']
  );
  return window.crypto.subtle.deriveKey(
    {
      name: 'PBKDF2',
      salt: saltBytes,
      iterations: 60_000,
      hash: 'SHA-256',
    },
    keyMaterial,
    { name: 'AES-GCM', length: 256 },
    false,
    ['encrypt', 'decrypt']
  );
}

export async function encryptBytes(plainBytes, passphrase) {
  if (!isCryptoAvailable()) {
    throw new Error('WebCrypto is unavailable in this browser context (use HTTPS, localhost, or the mobile app).');
  }
  const salt = window.crypto.getRandomValues(new Uint8Array(16));
  const iv = window.crypto.getRandomValues(new Uint8Array(12));
  const key = await deriveAesKey(passphrase, salt);
  const cipherBuffer = await window.crypto.subtle.encrypt(
    { name: 'AES-GCM', iv },
    key,
    plainBytes
  );
  return {
    ciphertext: toBase64(new Uint8Array(cipherBuffer)),
    iv: toBase64(iv),
    salt: toBase64(salt),
  };
}

export async function decryptBytes(ciphertextB64, ivB64, saltB64, passphrase) {
  if (!isCryptoAvailable()) {
    throw new Error('WebCrypto unavailable');
  }
  const salt = fromBase64(saltB64);
  const iv = fromBase64(ivB64);
  const cipherBytes = fromBase64(ciphertextB64);
  const key = await deriveAesKey(passphrase, salt);
  const plainBuffer = await window.crypto.subtle.decrypt(
    { name: 'AES-GCM', iv },
    key,
    cipherBytes
  );
  return new Uint8Array(plainBuffer);
}

export async function encryptText(plaintext, passphrase) {
  return encryptBytes(textEncoder.encode(plaintext), passphrase);
}

export async function decryptText(ciphertextB64, ivB64, saltB64, passphrase) {
  const bytes = await decryptBytes(ciphertextB64, ivB64, saltB64, passphrase);
  return textDecoder.decode(bytes);
}

